param(
    [string]$DefaultTenantId = "e24b2132-5bb0-4965-ac7a-82ef0885529b",
    [string]$DefaultSubscriptionId = "5cbff02e-7eb5-44ae-ace9-b40c18bfd588",
    [string]$TfVarsFile = "terraform.tfvars"
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

if (Get-Variable -Name PSNativeCommandUseErrorActionPreference -ErrorAction SilentlyContinue) {
    $PSNativeCommandUseErrorActionPreference = $false
}

$script:LogFile = $null
$script:LogRoot = $null

function Write-Log {
    param([Parameter(Mandatory = $true)][string]$Message)

    $line = "[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message
    Write-Host $line
    if ($script:LogFile) {
        Add-Content -LiteralPath $script:LogFile -Value $line
    }
}

function Read-ValueOrDefault {
    param(
        [Parameter(Mandatory = $true)][string]$Prompt,
        [Parameter(Mandatory = $true)][string]$DefaultValue
    )

    $value = Read-Host "$Prompt [$DefaultValue]"
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $DefaultValue
    }

    return $value.Trim()
}

function Test-CommandAvailable {
    param([Parameter(Mandatory = $true)][string]$Name)

    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw "Required command '$Name' was not found in PATH."
    }
}

function Invoke-LoggedCommand {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][string]$StepName
    )

    Write-Log "${StepName}: $FilePath $($Arguments -join ' ')"
    $exitCode = 0
    try {
        $oldEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        & $FilePath @Arguments 2>&1 | Tee-Object -FilePath $script:LogFile -Append | Out-Host
        $ErrorActionPreference = $oldEap
        $exitCode = $LASTEXITCODE
    } catch {
        if ($null -ne $oldEap) {
            $ErrorActionPreference = $oldEap
        }
        throw "$StepName failed while running native command. See log for details."
    }

    if ($exitCode -ne 0) {
        throw "$StepName failed with exit code $exitCode."
    }
}

function Invoke-LoggedCommandCapture {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][string]$StepName
    )

    Write-Log "${StepName}: $FilePath $($Arguments -join ' ')"
    $output = $null
    $exitCode = 0
    try {
        $oldEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        $output = & $FilePath @Arguments 2>&1
        $ErrorActionPreference = $oldEap
        $output | Tee-Object -FilePath $script:LogFile -Append | Out-Host
        $exitCode = $LASTEXITCODE
    } catch {
        if ($null -ne $oldEap) {
            $ErrorActionPreference = $oldEap
        }
        throw "$StepName failed while running native command. See log for details."
    }

    if ($exitCode -ne 0) {
        throw "$StepName failed with exit code $exitCode."
    }

    return ($output | Out-String)
}

function Invoke-LoggedCommandWithRetry {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][string]$StepName,
        [int]$MaxAttempts = 3,
        [int]$DelaySeconds = 15
    )

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            Invoke-LoggedCommand -FilePath $FilePath -Arguments $Arguments -StepName "$StepName (attempt $attempt/$MaxAttempts)"
            return
        } catch {
            if ($attempt -eq $MaxAttempts) {
                throw
            }

            Write-Log "$StepName attempt $attempt failed. Retrying in $DelaySeconds seconds."
            Start-Sleep -Seconds $DelaySeconds
        }
    }
}

function Test-AzureSessionActive {
    & az account show -o none 2>$null
    return ($LASTEXITCODE -eq 0)
}

function Add-CheckResult {
    param(
        [Parameter(Mandatory = $true)][System.Collections.Generic.List[object]]$Results,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][bool]$Passed,
        [Parameter(Mandatory = $true)][string]$Detail,
        [Parameter(Mandatory = $true)][bool]$Critical
    )

    $status = if ($Passed) { "PASS" } else { "FAIL" }
    Write-Log "Health check [$status] $Name - $Detail"
    $Results.Add([PSCustomObject]@{
        Name     = $Name
        Passed   = $Passed
        Detail   = $Detail
        Critical = $Critical
    }) | Out-Null
}

function Get-OutputValue {
    param(
        [Parameter(Mandatory = $true)]$Outputs,
        [Parameter(Mandatory = $true)][string]$Name
    )

    if ($null -eq $Outputs.$Name) {
        return $null
    }

    return $Outputs.$Name.value
}

function Invoke-PostDeployHealthChecks {
    param([Parameter(Mandatory = $true)][string]$RunId)

    $results = [System.Collections.Generic.List[object]]::new()
    $tfOutputRaw = Invoke-LoggedCommandCapture -FilePath "terraform" -Arguments @("output", "-no-color", "-json") -StepName "Collect Terraform outputs"
    $tfOutputs = $tfOutputRaw | ConvertFrom-Json

    $resourceGroup = Get-OutputValue -Outputs $tfOutputs -Name "resource_group"
    $domainName = Get-OutputValue -Outputs $tfOutputs -Name "domain_name"
    $gatewayFqdn = Get-OutputValue -Outputs $tfOutputs -Name "gateway_fqdn"
    $gatewayPublicIp = Get-OutputValue -Outputs $tfOutputs -Name "gateway_public_ip"
    $dcPrivateIp = Get-OutputValue -Outputs $tfOutputs -Name "dc_private_ip"
    $vmNames = Get-OutputValue -Outputs $tfOutputs -Name "vm_names"
    $dcVmName = $vmNames.dc
    $scoutVmName = $vmNames.scout
    $gatewayVmName = $vmNames.gateway

    if ([string]::IsNullOrWhiteSpace($resourceGroup) -or [string]::IsNullOrWhiteSpace($scoutVmName) -or [string]::IsNullOrWhiteSpace($domainName)) {
        throw "Missing required terraform outputs for post-deploy checks (resource_group, vm_names, domain_name)."
    }

    # 1) Public DNS resolves for gateway FQDN.
    if ([string]::IsNullOrWhiteSpace($gatewayFqdn)) {
        Add-CheckResult -Results $results -Name "Public DNS resolves" -Passed $false -Detail "gateway_fqdn output is empty." -Critical $true
    } else {
        try {
            $dnsAnswer = Resolve-DnsName -Name $gatewayFqdn -Type A -ErrorAction Stop
            $resolvedIps = ($dnsAnswer | Where-Object { $_.IPAddress } | Select-Object -ExpandProperty IPAddress) -join ","
            Add-CheckResult -Results $results -Name "Public DNS resolves" -Passed $true -Detail "Resolved $gatewayFqdn to $resolvedIps" -Critical $true
        } catch {
            Add-CheckResult -Results $results -Name "Public DNS resolves" -Passed $false -Detail $_.Exception.Message -Critical $true
        }
    }

    # 2) Gateway HTTPS reachable from deploy runner.
    if ([string]::IsNullOrWhiteSpace($gatewayFqdn)) {
        Add-CheckResult -Results $results -Name "Gateway TCP 443 reachable" -Passed $false -Detail "gateway_fqdn output is empty." -Critical $true
    } else {
        $tnc = Test-NetConnection -ComputerName $gatewayFqdn -Port 443 -WarningAction SilentlyContinue
        $passed = [bool]$tnc.TcpTestSucceeded
        $detail = if ($passed) {
            "TCP/443 reachable on $gatewayFqdn"
        } else {
            "TCP/443 NOT reachable on $gatewayFqdn"
        }
        Add-CheckResult -Results $results -Name "Gateway TCP 443 reachable" -Passed $passed -Detail $detail -Critical $true
    }

    # 3) DC DNS responds (checked from Scout VM context).
    if ([string]::IsNullOrWhiteSpace($dcPrivateIp)) {
        Add-CheckResult -Results $results -Name "DC DNS responds" -Passed $false -Detail "dc_private_ip output is empty." -Critical $true
    } else {
        $dnsProbeScript = "`$r = Resolve-DnsName -Name '$domainName' -Type A -Server '$dcPrivateIp' -ErrorAction Stop; Write-Output ('DC_DNS_OK=' + `$r[0].IPAddress)"
        try {
            $dnsProbeOutput = Invoke-LoggedCommandCapture -FilePath "az" -Arguments @(
                "vm", "run-command", "invoke",
                "-g", $resourceGroup,
                "-n", $scoutVmName,
                "--command-id", "RunPowerShellScript",
                "--scripts", $dnsProbeScript,
                "--query", "value[0].message",
                "-o", "tsv"
            ) -StepName "Probe DC DNS from Scout VM"

            $passed = $dnsProbeOutput -match "DC_DNS_OK="
            $detail = if ($passed) { $dnsProbeOutput.Trim() } else { "Expected DC_DNS_OK marker was not found." }
            Add-CheckResult -Results $results -Name "DC DNS responds" -Passed $passed -Detail $detail -Critical $true
        } catch {
            Add-CheckResult -Results $results -Name "DC DNS responds" -Passed $false -Detail $_.Exception.Message -Critical $true
        }
    }

    # 4) Scout host domain membership.
    $joinProbeScript = "`$cs = Get-CimInstance Win32_ComputerSystem; Write-Output ('PARTOFDOMAIN=' + `$cs.PartOfDomain); Write-Output ('DOMAIN=' + `$cs.Domain)"
    try {
        $joinProbeOutput = Invoke-LoggedCommandCapture -FilePath "az" -Arguments @(
            "vm", "run-command", "invoke",
            "-g", $resourceGroup,
            "-n", $scoutVmName,
            "--command-id", "RunPowerShellScript",
            "--scripts", $joinProbeScript,
            "--query", "value[0].message",
            "-o", "tsv"
        ) -StepName "Probe Scout domain membership"

        $joined = ($joinProbeOutput -match "PARTOFDOMAIN=True") -and ($joinProbeOutput.ToLowerInvariant() -match ("DOMAIN=" + $domainName.ToLowerInvariant()))
        $detail = if ($joined) { "Scout VM reports joined to $domainName" } else { "Scout VM does not report expected domain membership. Raw: $($joinProbeOutput.Trim())" }
        Add-CheckResult -Results $results -Name "Scout joined domain" -Passed $joined -Detail $detail -Critical $true
    } catch {
        Add-CheckResult -Results $results -Name "Scout joined domain" -Passed $false -Detail $_.Exception.Message -Critical $true
    }

    $outputLogRoot = if ($script:LogRoot) { $script:LogRoot } else { Join-Path (Get-Location).Path "Logs" }
    $handoverFile = Join-Path $outputLogRoot "deploy-$RunId-handover.txt"
    $checkLines = foreach ($check in $results) {
        $status = if ($check.Passed) { "PASS" } else { "FAIL" }
        "- [$status] $($check.Name): $($check.Detail)"
    }

    @(
        "Deployment Handover Report",
        "Run ID: $RunId",
        "Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
        "",
        "Resources",
        "- Resource Group: $resourceGroup",
        "- Domain: $domainName",
        "- DC VM: $dcVmName ($dcPrivateIp)",
        "- Scout VM: $scoutVmName",
        "- Gateway VM: $gatewayVmName",
        "",
        "Endpoints",
        "- Gateway FQDN: $gatewayFqdn",
        "- Gateway Public IP: $gatewayPublicIp",
        "",
        "Validation Checks",
        $checkLines,
        "",
        "Next Actions",
        "1. Install Scout EMS on Scout VM and complete initial wizard.",
        "2. Configure LDAP/LDAPS bind using Scout service account.",
        "3. Install Scout Gateway package and register in Scout Console.",
        "4. Run an external connectivity test from a non-office network."
    ) | Set-Content -LiteralPath $handoverFile -Encoding ASCII

    Write-Log "Handover report written: $handoverFile"

    $criticalFailures = $results | Where-Object { -not $_.Passed -and $_.Critical }
    return [PSCustomObject]@{
        Results          = $results
        HandoverFile     = $handoverFile
        CriticalFailures = $criticalFailures
    }
}

try {
    $scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
    $repoRoot = Split-Path -Path $scriptRoot -Parent
    $logRoot = Join-Path $repoRoot "Logs"
    $script:LogRoot = $logRoot
    New-Item -ItemType Directory -Path $logRoot -Force | Out-Null

    $runId = Get-Date -Format "yyyyMMdd-HHmmss"
    $script:LogFile = Join-Path $logRoot "deploy-$runId.log"
    $transcriptFile = Join-Path $logRoot "deploy-$runId-transcript.log"
    $summaryFile = Join-Path $logRoot "deploy-$runId-summary.txt"

    New-Item -ItemType File -Path $script:LogFile -Force | Out-Null
    Start-Transcript -Path $transcriptFile -Force | Out-Null

    Write-Log "=== Azure Auth + Terraform Helper ==="
    Write-Log "Run ID: $runId"
    Write-Log "Log file: $script:LogFile"
    Write-Log "Transcript: $transcriptFile"

    Test-CommandAvailable -Name "az"
    Test-CommandAvailable -Name "terraform"

    $tenantId = Read-ValueOrDefault -Prompt "Enter Azure Tenant ID" -DefaultValue $DefaultTenantId
    $subscriptionId = Read-ValueOrDefault -Prompt "Enter Azure Subscription ID" -DefaultValue $DefaultSubscriptionId

    $mode = Read-ValueOrDefault -Prompt "Execution mode (plan/apply)" -DefaultValue "plan"
    if ($mode -ne "plan" -and $mode -ne "apply") {
        throw "Invalid mode '$mode'. Use 'plan' or 'apply'."
    }

    $reuseSessionChoice = Read-ValueOrDefault -Prompt "Reuse existing Azure CLI login session? (y/n)" -DefaultValue "y"
    $reuseSession = $reuseSessionChoice.ToLowerInvariant().StartsWith("y")

    if ($reuseSession) {
        if (Test-AzureSessionActive) {
            Write-Log "Using existing Azure CLI authenticated session."
        } else {
            throw "No active Azure CLI login session found. Re-run and choose 'n' for reuse to perform az login."
        }
    } else {
        $deviceCodeChoice = Read-ValueOrDefault -Prompt "Use device-code login? (y/n)" -DefaultValue "y"
        $useDeviceCode = $deviceCodeChoice.ToLowerInvariant().StartsWith("y")

        Write-Log "Signing in to Azure tenant $tenantId"
        if ($useDeviceCode) {
            Invoke-LoggedCommand -FilePath "az" -Arguments @("login", "--tenant", $tenantId, "--use-device-code", "--only-show-errors") -StepName "Azure login"
        } else {
            Invoke-LoggedCommand -FilePath "az" -Arguments @("login", "--tenant", $tenantId, "--only-show-errors") -StepName "Azure login"
        }
    }

    Invoke-LoggedCommand -FilePath "az" -Arguments @("account", "set", "--subscription", $subscriptionId) -StepName "Set Azure subscription"
    Invoke-LoggedCommand -FilePath "az" -Arguments @("account", "show", "--query", "{subscriptionName:name,subscriptionId:id,tenantId:tenantId,user:user.name}", "-o", "table") -StepName "Show Azure context"

    if (-not (Test-Path -LiteralPath $TfVarsFile)) {
        if (Test-Path -LiteralPath "terraform.tfvars.example") {
            Copy-Item -LiteralPath "terraform.tfvars.example" -Destination $TfVarsFile -Force
            Write-Log "Created $TfVarsFile from terraform.tfvars.example"
        } else {
            throw "Neither $TfVarsFile nor terraform.tfvars.example were found."
        }
    }

    Invoke-LoggedCommandWithRetry -FilePath "terraform" -Arguments @("init", "-no-color") -StepName "Terraform init"

    $tfArgs = @(
        "-var", "tenant_id=$tenantId",
        "-var", "subscription_id=$subscriptionId"
    )

    if ($mode -eq "plan") {
        Invoke-LoggedCommand -FilePath "terraform" -Arguments (@("plan", "-no-color") + $tfArgs) -StepName "Terraform plan"
        Write-Log "Deployment helper completed successfully in plan mode."

        @(
            "Status: SUCCESS",
            "Mode: plan",
            "Tenant: $tenantId",
            "Subscription: $subscriptionId",
            "Log file: $script:LogFile",
            "Transcript: $transcriptFile"
        ) | Set-Content -LiteralPath $summaryFile -Encoding ASCII

        Write-Host "`nSummary saved: $summaryFile" -ForegroundColor Green
        Write-Host "Detailed log: $script:LogFile" -ForegroundColor Green
        exit 0
    }

    $confirm = Read-ValueOrDefault -Prompt "Proceed with terraform apply? (yes/no)" -DefaultValue "no"
    if ($confirm.ToLowerInvariant() -ne "yes") {
        Write-Log "Apply cancelled by user."
        @(
            "Status: CANCELLED",
            "Mode: apply",
            "Reason: User cancelled before apply",
            "Log file: $script:LogFile",
            "Transcript: $transcriptFile"
        ) | Set-Content -LiteralPath $summaryFile -Encoding ASCII

        Write-Host "Summary saved: $summaryFile" -ForegroundColor Yellow
        exit 0
    }

    Invoke-LoggedCommand -FilePath "terraform" -Arguments (@("apply", "-no-color") + $tfArgs) -StepName "Terraform apply"
    $health = Invoke-PostDeployHealthChecks -RunId $runId
    if ($health.CriticalFailures.Count -gt 0) {
        $failedNames = ($health.CriticalFailures | ForEach-Object { $_.Name }) -join ", "
        throw "Post-deploy health checks failed: $failedNames"
    }

    Write-Log "Deployment helper completed successfully in apply mode."

    @(
        "Status: SUCCESS",
        "Mode: apply",
        "Tenant: $tenantId",
        "Subscription: $subscriptionId",
        "Handover report: $($health.HandoverFile)",
        "Log file: $script:LogFile",
        "Transcript: $transcriptFile"
    ) | Set-Content -LiteralPath $summaryFile -Encoding ASCII

    Write-Host "`nSummary saved: $summaryFile" -ForegroundColor Green
    Write-Host "Detailed log: $script:LogFile" -ForegroundColor Green
    exit 0
}
catch {
    $err = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($err) -or $err.Length -le 3) {
        $err = "Command failed. Check the detailed deployment log for full error output."
    }
    Write-Log "FAILED: $err"
    Write-Log $_.ScriptStackTrace

    if ($script:LogFile) {
        $summaryFile = [System.IO.Path]::ChangeExtension($script:LogFile, ".summary.txt")
        @(
            "Status: FAILED",
            "Reason: $err",
            "Log file: $script:LogFile"
        ) | Set-Content -LiteralPath $summaryFile -Encoding ASCII
        Write-Host "`nFailure summary saved: $summaryFile" -ForegroundColor Red
        Write-Host "Detailed log: $script:LogFile" -ForegroundColor Red
    }

    exit 1
}
finally {
    try {
        Stop-Transcript | Out-Null
    } catch {
    }
}
