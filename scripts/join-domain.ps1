<#
.SYNOPSIS
  Join a Windows VM to the AD domain. Invoked by Azure CustomScriptExtension
  after the DC is promoted.

.NOTES
  Template vars:
    ${domain_name}    e.g. lab.local
        ${domain_netbios_name}  e.g. LAB
    ${dc_private_ip}  DC private IP used for authoritative DNS/LDAP readiness checks
    ${admin_username} domain admin (same as local admin pre-join)
    ${admin_password} password
        ${scout_ou_root_name}
        ${scout_servers_ou_name}
        ${scout_install_service_sam}
        ${scout_server_local_admins_group_sam}

  Error handling:
    - Retries domain-join up to 10 times with backoff. The DC may be present
      but DNS may not have propagated by the time this script runs.
    - $ErrorActionPreference = 'Stop' for cmdlets, but the retry loop handles
      transient errors explicitly.
    - Idempotent: checks current domain membership before attempting join.
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$logRoot = Join-Path $env:SystemDrive 'elux-lab\Logs'
if (-not (Test-Path -LiteralPath $logRoot)) {
    New-Item -ItemType Directory -Path $logRoot -Force | Out-Null
}

$logPath = Join-Path $logRoot 'scout-domain-join-bootstrap.log'
$failureMarker = Join-Path $logRoot 'scout-domain-join.FAILED'
Start-Transcript -Path $logPath -Append -Force | Out-Null

function Write-Step { param($m); Write-Host "===== [$(Get-Date -Format 'HH:mm:ss')] $m =====" }

function Get-PrincipalSidToken {
    param([Parameter(Mandatory = $true)][string]$Principal)

    $sid = (New-Object System.Security.Principal.NTAccount($Principal)).Translate([System.Security.Principal.SecurityIdentifier]).Value
    return "*$sid"
}

function Ensure-UserRight {
    param(
        [Parameter(Mandatory = $true)][string]$Privilege,
        [Parameter(Mandatory = $true)][string]$Principal
    )

    $cfgPath = Join-Path $env:TEMP "scout-secpol.cfg"
    $dbPath  = Join-Path $env:TEMP "scout-secpol.sdb"
    $sidToken = Get-PrincipalSidToken -Principal $Principal

    secedit /export /cfg $cfgPath | Out-Null
    $lines = Get-Content -LiteralPath $cfgPath

    $lineIndex = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match "^$Privilege\s*=") {
            $lineIndex = $i
            break
        }
    }

    if ($lineIndex -eq -1) {
        $lines += "$Privilege = $sidToken"
    } else {
        $current = $lines[$lineIndex].Split("=", 2)[1].Trim()
        $entries = @()
        if (-not [string]::IsNullOrWhiteSpace($current)) {
            $entries = $current.Split(",") | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" }
        }

        if (-not ($entries -contains $sidToken)) {
            $entries += $sidToken
            $lines[$lineIndex] = "$Privilege = " + ($entries -join ",")
        }
    }

    Set-Content -LiteralPath $cfgPath -Value $lines -Encoding ASCII
    secedit /configure /db $dbPath /cfg $cfgPath /areas USER_RIGHTS | Out-Null
}

function Ensure-LocalAdministratorsMember {
    param([Parameter(Mandatory = $true)][string]$Member)

    $existing = Get-LocalGroupMember -Group "Administrators" -ErrorAction SilentlyContinue |
        Where-Object {
            $_.Name -ieq $Member -or
            $_.SID.Value -ieq (Get-PrincipalSidToken -Principal $Member).TrimStart("*")
        }

    if (-not $existing) {
        Add-LocalGroupMember -Group "Administrators" -Member $Member -ErrorAction Stop
        Write-Step "Added '$Member' to local Administrators"
    } else {
        Write-Step "'$Member' is already a member of local Administrators"
    }
}

try {
    # ---- Idempotency: skip if already joined to the target domain -----------
    $cs = Get-WmiObject Win32_ComputerSystem
    if ($cs.PartOfDomain -and $cs.Domain -ieq '${domain_name}') {
        Write-Step "Already joined to '${domain_name}'. Nothing to do."
        Stop-Transcript | Out-Null
        exit 0
    }

    # ---- Wait for the domain controller DNS and LDAP services ----------------
    Write-Step "Waiting for DNS resolution of '${domain_name}' from DC ${dc_private_ip}"
    $maxAttempts = 40
    $attempt = 0
    $resolved = $false
    while ($attempt -lt $maxAttempts -and -not $resolved) {
        $attempt++
        try {
            $r = Resolve-DnsName -Name '${domain_name}' -Type A -Server '${dc_private_ip}' -ErrorAction Stop
            if ($r) {
                $ips = ($r | Where-Object { $_.IPAddress } | Select-Object -ExpandProperty IPAddress)
                Write-Step "Resolved '${domain_name}' -> $($ips -join ',') on attempt $attempt"
                $resolved = $true
            }
        } catch {
            Write-Host "DNS attempt $attempt/$maxAttempts failed: $($_.Exception.Message). Sleeping 15s."
            Start-Sleep -Seconds 15
        }
    }
    if (-not $resolved) {
        throw "Could not resolve '${domain_name}' after $maxAttempts attempts. Check VNet DNS server points to the DC."
    }

    Write-Step "Waiting for AD DS readiness on ${dc_private_ip} (LDAP + DC discovery)"
    $readyAttempts = 40
    $readyAttempt = 0
    $dcReady = $false
    while ($readyAttempt -lt $readyAttempts -and -not $dcReady) {
        $readyAttempt++

        $ldapUp = $false
        try {
            $ldapProbe = Test-NetConnection -ComputerName '${dc_private_ip}' -Port 389 -WarningAction SilentlyContinue
            $ldapUp = [bool]$ldapProbe.TcpTestSucceeded
        } catch {
            $ldapUp = $false
        }

        $dcDiscoverable = $false
        try {
            & nltest.exe /dsgetdc:${domain_name} | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $dcDiscoverable = $true
            }
        } catch {
            $dcDiscoverable = $false
        }

        if ($ldapUp -and $dcDiscoverable) {
            Write-Step "AD DS readiness confirmed on attempt $readyAttempt"
            $dcReady = $true
            break
        }

        Write-Host "AD readiness attempt $readyAttempt/$readyAttempts failed (LDAP=$ldapUp, Discoverable=$dcDiscoverable). Sleeping 15s."
        Start-Sleep -Seconds 15
    }

    if (-not $dcReady) {
        throw "DC readiness checks did not pass after $readyAttempts attempts."
    }

    # ---- Build credential and join ------------------------------------------
    $secPwd = ConvertTo-SecureString '${admin_password}' -AsPlainText -Force
    $upn    = '${admin_username}@${domain_name}'
    $cred   = New-Object System.Management.Automation.PSCredential($upn, $secPwd)
    $domainDn = ('${domain_name}'.Split('.') | ForEach-Object { "DC=$_" }) -join ','
    $scoutServersOuPath = "OU=${scout_servers_ou_name},OU=${scout_ou_root_name},$domainDn"

    Write-Step "Joining domain '${domain_name}' as '$upn' into '$scoutServersOuPath'"
    $joinAttempts = 20
    $joinAttempt = 0
    $joined = $false
    $lastError = $null
    while ($joinAttempt -lt $joinAttempts -and -not $joined) {
        $joinAttempt++
        try {
            Add-Computer -DomainName '${domain_name}' -Credential $cred -OUPath $scoutServersOuPath -Force -ErrorAction Stop
            $joined = $true
            Write-Step "Join succeeded on attempt $joinAttempt"
        } catch {
            $lastError = $_.Exception.Message
            Write-Host "Join attempt $joinAttempt/$joinAttempts failed: $lastError. Sleeping 30s."
            Start-Sleep -Seconds 30
        }
    }
    if (-not $joined) {
        throw "Domain join failed after $joinAttempts attempts. Last error: $lastError"
    }

    # Delegate local administration on the Scout server to the AD group.
    $localAdminGroupMember = "${domain_netbios_name}\${scout_server_local_admins_group_sam}"
    $scoutInstallService = "${domain_netbios_name}\${scout_install_service_sam}"
    Ensure-LocalAdministratorsMember -Member $localAdminGroupMember

    Write-Step "Applying local security policy rights for Scout service identities"
    Ensure-UserRight -Privilege "SeServiceLogonRight" -Principal $scoutInstallService
    Ensure-UserRight -Privilege "SeBatchLogonRight" -Principal $scoutInstallService
    Ensure-UserRight -Privilege "SeServiceLogonRight" -Principal $localAdminGroupMember
    Ensure-UserRight -Privilege "SeBatchLogonRight" -Principal $localAdminGroupMember

    if (Test-Path -LiteralPath $failureMarker) {
        Remove-Item -LiteralPath $failureMarker -Force -ErrorAction SilentlyContinue
    }

    Write-Step "Domain join complete. Rebooting in 10s."
    shutdown.exe /r /t 10 /c "Domain join reboot" | Out-Null
    Stop-Transcript | Out-Null
    exit 0
}
catch {
    Write-Host "FATAL: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
    'FAILED' | Out-File -FilePath $failureMarker -Force
    Stop-Transcript | Out-Null
    exit 1
}
