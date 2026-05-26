<#
.SYNOPSIS
  Promote Windows Server to Domain Controller, install DNS, install AD CS
  Enterprise Root CA. Invoked by Azure CustomScriptExtension.

.NOTES
  Terraform passes these template variables in via templatefile():
    ${domain_name}    e.g. lab.local
    ${netbios_name}   e.g. LAB
    ${dsrm_password}  Directory Services Restore Mode password
    ${admin_password} Local admin (also becomes domain admin after promotion)
        ${scout_ou_root_name}
        ${scout_servers_ou_name}
        ${scout_service_accounts_ou_name}
        ${scout_admin_groups_ou_name}
        ${scout_admin_users_ou_name}
        ${scout_admins_group_sam}
        ${scout_device_admins_group_sam}
        ${scout_server_local_admins_group_sam}
        ${scout_bind_service_sam}
        ${scout_install_service_sam}
        ${scout_admin_user_sam}
        ${elux_users_ou_name}
        ${elux_test_user1_sam}
        ${elux_test_user2_sam}
        ${elux_test_user3_sam}
        ${scout_bind_service_password}
        ${scout_install_service_password}
        ${scout_admin_user_password}
        ${elux_test_user_password}

  Error handling:
    - $ErrorActionPreference = 'Stop' so any cmdlet failure throws.
        - Try/catch wraps the whole script; failure writes a marker file and
            exits with non-zero so the CustomScriptExtension reports failure.
                - All output is teed to %SystemDrive%\elux-lab\Logs\dc-promotion-bootstrap.log for post-mortem.
    - Idempotent: checks for existing forest before promoting.
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'  # Speed up Install-WindowsFeature

# Tee everything to a log so we can see what happened after the fact
$logRoot = Join-Path $env:SystemDrive 'elux-lab\Logs'
if (-not (Test-Path -LiteralPath $logRoot)) {
    New-Item -ItemType Directory -Path $logRoot -Force | Out-Null
}

$logPath = Join-Path $logRoot 'dc-promotion-bootstrap.log'
$failureMarker = Join-Path $logRoot 'dc-promotion.FAILED'
Start-Transcript -Path $logPath -Append -Force | Out-Null

function Write-Step {
    param([string]$Message)
    Write-Host "===== [$(Get-Date -Format 'HH:mm:ss')] $Message ====="
}

function Ensure-Ou {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Path
    )

    $existing = Get-ADOrganizationalUnit -Filter "Name -eq '$Name'" -SearchBase $Path -ErrorAction SilentlyContinue
    if (-not $existing) {
        New-ADOrganizationalUnit -Name $Name -Path $Path -ProtectedFromAccidentalDeletion $false -ErrorAction Stop | Out-Null
    }
}

function Ensure-Group {
    param(
        [Parameter(Mandatory = $true)][string]$SamAccountName,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Description
    )

    $existing = Get-ADGroup -Filter "SamAccountName -eq '$SamAccountName'" -ErrorAction SilentlyContinue
    if (-not $existing) {
        New-ADGroup -Name $Name -SamAccountName $SamAccountName -GroupScope Global -GroupCategory Security -Path $Path -Description $Description -ErrorAction Stop | Out-Null
    }
}

function Ensure-User {
    param(
        [Parameter(Mandatory = $true)][string]$SamAccountName,
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Password,
        [Parameter(Mandatory = $true)][string]$DisplayName,
        [Parameter(Mandatory = $true)][string]$Description,
        [Parameter(Mandatory = $true)][string]$UpnSuffix
    )

    $existing = Get-ADUser -Filter "SamAccountName -eq '$SamAccountName'" -ErrorAction SilentlyContinue
    if (-not $existing) {
        $securePassword = ConvertTo-SecureString $Password -AsPlainText -Force
        New-ADUser `
            -Name $DisplayName `
            -SamAccountName $SamAccountName `
            -UserPrincipalName "$SamAccountName@$UpnSuffix" `
            -DisplayName $DisplayName `
            -Description $Description `
            -Path $Path `
            -Enabled $true `
            -PasswordNeverExpires $true `
            -ChangePasswordAtLogon $false `
            -AccountPassword $securePassword `
            -ErrorAction Stop | Out-Null
    }
}

function Ensure-GroupMember {
    param(
        [Parameter(Mandatory = $true)][string]$GroupSam,
        [Parameter(Mandatory = $true)][string]$MemberSam
    )

    $group = Get-ADGroup -Identity $GroupSam -ErrorAction Stop
    $isMember = Get-ADGroupMember -Identity $group.DistinguishedName -Recursive |
        Where-Object { $_.SamAccountName -eq $MemberSam }
    if (-not $isMember) {
        Add-ADGroupMember -Identity $GroupSam -Members $MemberSam -ErrorAction Stop
    }
}

function Invoke-WithRetry {
    param(
        [Parameter(Mandatory = $true)][scriptblock]$Script,
        [Parameter(Mandatory = $true)][string]$StepName,
        [int]$MaxAttempts = 12,
        [int]$SleepSeconds = 10
    )

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            return & $Script
        } catch {
            if ($attempt -eq $MaxAttempts) {
                throw "$StepName failed after $MaxAttempts attempts. Last error: $($_.Exception.Message)"
            }

            Write-Host "WARN: $StepName attempt $attempt/$MaxAttempts failed: $($_.Exception.Message). Sleeping $($SleepSeconds)s."
            Start-Sleep -Seconds $SleepSeconds
        }
    }
}

$secondPassTaskName = 'eLuxLab-DcBootstrap-SecondPass'

function Register-SecondPassTask {
    param([Parameter(Mandatory = $true)][string]$ScriptPath)

    $action = New-ScheduledTaskAction -Execute 'PowerShell.exe' -Argument "-ExecutionPolicy Unrestricted -File `"$ScriptPath`""
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -RunLevel Highest

    Register-ScheduledTask -TaskName $secondPassTaskName -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
}

function Unregister-SecondPassTask {
    if (Get-ScheduledTask -TaskName $secondPassTaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $secondPassTaskName -Confirm:$false -ErrorAction SilentlyContinue
    }
}

try {
    Write-Step "Starting DC promotion for domain '${domain_name}'"

    # ---- Idempotency check ---------------------------------------------------
    # If the forest already exists, this script has already run. Don't re-promote.
    $alreadyDc = $false
    try {
        $role = (Get-WmiObject Win32_ComputerSystem).DomainRole
        # Roles: 0/1 standalone, 3 member server, 4/5 DC
        if ($role -ge 4) { $alreadyDc = $true }
    } catch {
        # WMI can fail mid-promotion; treat as not-yet
    }

    if ($alreadyDc) {
        Write-Step "Already a domain controller. Skipping promotion."
    } else {
        # ---- Install roles ---------------------------------------------------
        Write-Step "Installing AD-Domain-Services and DNS roles"
        Install-WindowsFeature -Name AD-Domain-Services, DNS, RSAT-AD-Tools, RSAT-DNS-Server `
            -IncludeManagementTools -ErrorAction Stop | Out-Null

        # ---- Promote to forest root -----------------------------------------
        Write-Step "Promoting to forest root domain controller"
        $dsrmSecure = ConvertTo-SecureString '${dsrm_password}' -AsPlainText -Force

        # -NoRebootOnCompletion lets us control the reboot; the extension will
        # reboot the VM and resume after.
        try {
            Install-ADDSForest `
                -DomainName '${domain_name}' `
                -DomainNetbiosName '${netbios_name}' `
                -DomainMode 'WinThreshold' `
                -ForestMode 'WinThreshold' `
                -InstallDns:$true `
                -SafeModeAdministratorPassword $dsrmSecure `
                -NoRebootOnCompletion:$true `
                -Force:$true `
                -ErrorAction Stop | Out-Null
        }
        catch {
            $msg = $_.Exception.Message
            if ($msg -match 'needs to be restarted|Role change is in progress') {
                Write-Step "A reboot is required before AD DS promotion can continue. Scheduling second pass."

                if ([string]::IsNullOrWhiteSpace($PSCommandPath) -or -not (Test-Path -LiteralPath $PSCommandPath)) {
                    throw 'Unable to determine the persisted script path for the post-reboot DC bootstrap pass.'
                }

                Register-SecondPassTask -ScriptPath $PSCommandPath
                shutdown.exe /r /t 10 /c "Pre-promotion reboot for AD DS prerequisites" | Out-Null
                Stop-Transcript | Out-Null
                exit 0
            }

            throw
        }

        if ([string]::IsNullOrWhiteSpace($PSCommandPath) -or -not (Test-Path -LiteralPath $PSCommandPath)) {
            throw 'Unable to determine the persisted script path for the post-reboot DC bootstrap pass.'
        }

        Register-SecondPassTask -ScriptPath $PSCommandPath

        Write-Step "Promotion complete. Rebooting in 10 seconds."
        # Schedule the reboot AFTER we exit so the extension marks success.
        shutdown.exe /r /t 10 /c "AD DS promotion reboot" | Out-Null

        # The DC will come back up as a fully functional DC. AD CS install is
        # done on a second pass (see below — guarded by domain-membership check).
        Stop-Transcript | Out-Null
        exit 0
    }

    # ---- AD CS (only runs on second invocation, after reboot) ---------------
    Write-Step "Checking AD CS installation status"
    $adcsInstalled = (Get-WindowsFeature ADCS-Cert-Authority).Installed
    if (-not $adcsInstalled) {
        Write-Step "Installing AD CS Enterprise Root CA"
        Install-WindowsFeature -Name ADCS-Cert-Authority, ADCS-Web-Enrollment `
            -IncludeManagementTools -ErrorAction Stop | Out-Null

        Install-AdcsCertificationAuthority `
            -CAType EnterpriseRootCA `
            -CACommonName "LAB Root CA" `
            -KeyLength 4096 `
            -HashAlgorithmName SHA256 `
            -ValidityPeriod Years `
            -ValidityPeriodUnits 10 `
            -Force `
            -ErrorAction Stop | Out-Null

        Install-AdcsWebEnrollment -Force -ErrorAction Stop | Out-Null

        # Export the root CA cert to a well-known path so you can scp it later.
        $caCert = Get-ChildItem Cert:\LocalMachine\CA |
                  Where-Object { $_.Subject -like '*LAB Root CA*' } |
                  Select-Object -First 1
        if ($caCert) {
            Export-Certificate -Cert $caCert -FilePath 'C:\lab-root-ca.cer' -Force | Out-Null
            Write-Step "Root CA cert exported to C:\lab-root-ca.cer"
        }
    } else {
        Write-Step "AD CS already installed; skipping"
    }

    # ---- Scout AD baseline: OUs, groups, and delegated accounts ------------
    Write-Step "Configuring Scout AD OU and identity baseline"
    Import-Module ActiveDirectory -ErrorAction Stop

    $domain = Invoke-WithRetry -StepName "Get-ADDomain" -Script { Get-ADDomain -ErrorAction Stop }
    $domainDn = $domain.DistinguishedName
    $upnSuffix = $domain.DNSRoot

    Ensure-Ou -Name '${scout_ou_root_name}' -Path $domainDn
    $scoutRootDn = "OU=${scout_ou_root_name},$domainDn"

    Ensure-Ou -Name '${scout_servers_ou_name}' -Path $scoutRootDn
    Ensure-Ou -Name '${scout_service_accounts_ou_name}' -Path $scoutRootDn
    Ensure-Ou -Name '${scout_admin_groups_ou_name}' -Path $scoutRootDn
    Ensure-Ou -Name '${scout_admin_users_ou_name}' -Path $scoutRootDn
    Ensure-Ou -Name '${elux_users_ou_name}' -Path $domainDn

    $serviceAccountsDn = "OU=${scout_service_accounts_ou_name},$scoutRootDn"
    $adminGroupsDn = "OU=${scout_admin_groups_ou_name},$scoutRootDn"
    $adminUsersDn = "OU=${scout_admin_users_ou_name},$scoutRootDn"
    $eluxUsersDn = "OU=${elux_users_ou_name},$domainDn"

    Ensure-Group -SamAccountName '${scout_admins_group_sam}' -Name '${scout_admins_group_sam}' -Path $adminGroupsDn -Description 'Scout administrators with full management rights.'
    Ensure-Group -SamAccountName '${scout_device_admins_group_sam}' -Name '${scout_device_admins_group_sam}' -Path $adminGroupsDn -Description 'Scout operators for device administration.'
    Ensure-Group -SamAccountName '${scout_server_local_admins_group_sam}' -Name '${scout_server_local_admins_group_sam}' -Path $adminGroupsDn -Description 'Delegated local admins on Scout server nodes.'

    Ensure-User -SamAccountName '${scout_bind_service_sam}' -Path $serviceAccountsDn -Password '${scout_bind_service_password}' -DisplayName 'Scout LDAP Bind Service' -Description 'Read-only LDAP bind account for Scout authentication lookups.' -UpnSuffix $upnSuffix
    Ensure-User -SamAccountName '${scout_install_service_sam}' -Path $serviceAccountsDn -Password '${scout_install_service_password}' -DisplayName 'Scout Install Service' -Description 'Installation and service-management identity for Scout components.' -UpnSuffix $upnSuffix
    Ensure-User -SamAccountName '${scout_admin_user_sam}' -Path $adminUsersDn -Password '${scout_admin_user_password}' -DisplayName 'Scout Platform Administrator' -Description 'Seed admin identity for Scout device management workflows.' -UpnSuffix $upnSuffix
    Ensure-User -SamAccountName '${elux_test_user1_sam}' -Path $eluxUsersDn -Password '${elux_test_user_password}' -DisplayName 'eLux Test User 01' -Description 'Lab test user for eLux device login validation.' -UpnSuffix $upnSuffix
    Ensure-User -SamAccountName '${elux_test_user2_sam}' -Path $eluxUsersDn -Password '${elux_test_user_password}' -DisplayName 'eLux Test User 02' -Description 'Lab test user for eLux device login validation.' -UpnSuffix $upnSuffix
    Ensure-User -SamAccountName '${elux_test_user3_sam}' -Path $eluxUsersDn -Password '${elux_test_user_password}' -DisplayName 'eLux Test User 03' -Description 'Lab test user for eLux device login validation.' -UpnSuffix $upnSuffix

    Ensure-GroupMember -GroupSam '${scout_admins_group_sam}' -MemberSam '${scout_admin_user_sam}'
    Ensure-GroupMember -GroupSam '${scout_device_admins_group_sam}' -MemberSam '${scout_admin_user_sam}'
    Ensure-GroupMember -GroupSam '${scout_server_local_admins_group_sam}' -MemberSam '${scout_install_service_sam}'
    Ensure-GroupMember -GroupSam 'Domain Users' -MemberSam '${elux_test_user1_sam}'
    Ensure-GroupMember -GroupSam 'Domain Users' -MemberSam '${elux_test_user2_sam}'
    Ensure-GroupMember -GroupSam 'Domain Users' -MemberSam '${elux_test_user3_sam}'

    if (Test-Path -LiteralPath $failureMarker) {
        Remove-Item -LiteralPath $failureMarker -Force -ErrorAction SilentlyContinue
    }

    Unregister-SecondPassTask

    Write-Step "Bootstrap finished successfully"
    Stop-Transcript | Out-Null
    exit 0
}
catch {
    # Capture failure details for the operator. The extension will report this
    # script as failed; `terraform apply` will exit non-zero.
    Write-Host "FATAL: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
    'FAILED' | Out-File -FilePath $failureMarker -Force
    Stop-Transcript | Out-Null
    exit 1
}
