param(
    [string]$ResourceGroup = "rg-elux-lab",
    [string]$VmName        = "elux-scoutgw-01",
    [string]$Fqdn          = "scout-gw-vdesk-lab.uksouth.cloudapp.azure.com",
    [string]$CertEmail     = "",
    [string]$DebPath       = "/opt/scout-staging/scg_1.2409.0-1_amd64.deb",
    [string]$ScoutBackend  = "10.10.0.84",
    [int]$PollIntervalSec  = 20,
    [int]$MaxWaitSec       = 600
)

$ErrorActionPreference = "Stop"

if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw "Azure CLI not found." }

$scriptDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$bashScript = Join-Path $scriptDir "install-sgw-package.sh"
if (-not (Test-Path $bashScript)) { throw "install-sgw-package.sh not found at $bashScript" }

Write-Host "=======================================================" -ForegroundColor Yellow
Write-Host " Scout Cloud Gateway - Automated Package Installer"     -ForegroundColor Yellow
Write-Host "=======================================================" -ForegroundColor Yellow
Write-Host "VM   : $VmName"
Write-Host "FQDN : $Fqdn"
Write-Host "DEB  : $DebPath"
Write-Host ""

function AzRun {
    param([string]$Step, [string]$Cmd)
    Write-Host "=== $Step ===" -ForegroundColor Cyan
    $out = az vm run-command invoke -g $ResourceGroup -n $VmName `
        --command-id RunShellScript --scripts $Cmd `
        --query "value[0].message" -o tsv
    if ($LASTEXITCODE -ne 0) { throw "Failed: $Step" }
    Write-Host $out
    return $out
}

# ---------------------------------------------------------------------------
# PHASE 1 - Upload bash installer via base64 chunks
# ---------------------------------------------------------------------------
Write-Host "=== PHASE 1: Uploading install-sgw-package.sh ===" -ForegroundColor Cyan

$b64       = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($bashScript))
$chunkSize = 2000
$pos       = 0
$chunkNum  = 1

while ($pos -lt $b64.Length) {
    $len  = [Math]::Min($chunkSize, $b64.Length - $pos)
    $part = $b64.Substring($pos, $len)
    $op   = if ($pos -eq 0) { ">" } else { ">>" }
    Write-Host "  Uploading chunk $chunkNum..." -NoNewline
    az vm run-command invoke -g $ResourceGroup -n $VmName `
        --command-id RunShellScript `
        --scripts ("printf '%s' '" + $part + "' " + $op + " /tmp/sgw_b64") `
        --query "value[0].message" -o tsv | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Chunk $chunkNum upload failed" }
    Write-Host " ok"
    $pos += $chunkSize
    $chunkNum++
}

AzRun "Decode script" "base64 -d /tmp/sgw_b64 > /tmp/install-sgw-package.sh; chmod +x /tmp/install-sgw-package.sh; echo DECODED_OK; wc -l /tmp/install-sgw-package.sh" | Out-Null
Write-Host "Script uploaded and decoded." -ForegroundColor Green

# ---------------------------------------------------------------------------
# PHASE 2 - Launch installer in background (avoids az run-command timeout)
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "=== PHASE 2: Launching installer in background ===" -ForegroundColor Cyan

$logFile  = "/var/log/elux-lab/sgw-install-package.log"
$doneFile = "/tmp/sgw-install-done"

$launchCmd = "rm -f " + $doneFile + " " + $doneFile + "-fail; " +
             "mkdir -p /var/log/elux-lab; " +
             "nohup bash /tmp/install-sgw-package.sh '" + $Fqdn + "' '" + $CertEmail + "' '" + $DebPath + "' '" + $ScoutBackend + "' " +
             ">" + $logFile + " 2>&1 " +
             "&& touch " + $doneFile + " " +
             "|| touch " + $doneFile + "-fail &" +
             "echo LAUNCHED; sleep 2; pgrep -fa install-sgw"

AzRun "Launch background installer" $launchCmd | Out-Null
Write-Host "Installer launched in background." -ForegroundColor Green

# ---------------------------------------------------------------------------
# PHASE 3 - Poll log until install complete or timeout
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "=== PHASE 3: Polling progress (max ${MaxWaitSec}s) ===" -ForegroundColor Cyan

$elapsed = 0

while ($elapsed -lt $MaxWaitSec) {
    Start-Sleep -Seconds $PollIntervalSec
    $elapsed += $PollIntervalSec

    $pollCmd = "done=0; fail=0; " +
               "[ -f " + $doneFile + " ] && done=1; " +
               "[ -f " + $doneFile + "-fail ] && fail=1; " +
               "echo STATUS: DONE=\$done FAIL=\$fail ELAPSED=" + $elapsed + "s; " +
               "tail -25 " + $logFile + " 2>/dev/null"

    $output = az vm run-command invoke -g $ResourceGroup -n $VmName `
        --command-id RunShellScript --scripts $pollCmd `
        --query "value[0].message" -o tsv 2>&1

    Write-Host "--- Poll at ${elapsed}s ---" -ForegroundColor DarkGray
    Write-Host $output

    if ($output -match "DONE=1") {
        Write-Host "Installation completed!" -ForegroundColor Green
        break
    }
    if ($output -match "FAIL=1") {
        Write-Host "Installer reported failure. See log: $logFile" -ForegroundColor Red
        break
    }
}

if ($elapsed -ge $MaxWaitSec) {
    Write-Host "WARNING: Timeout reached. Installation may still be running on the VM." -ForegroundColor Yellow
    Write-Host "Manual check: az vm run-command invoke -g $ResourceGroup -n $VmName --command-id RunShellScript --scripts 'tail -50 $logFile' --query 'value[0].message' -o tsv"
}

# ---------------------------------------------------------------------------
# PHASE 4 - Post-install verification
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "=== PHASE 4: Post-install verification ===" -ForegroundColor Cyan

$v = "echo '--- SERVICE ---'; " +
     "systemctl is-active scout-cloud-gateway 2>/dev/null; " +
     "systemctl is-active nginx; " +
     "echo '--- CERT ---'; " +
     "ls /etc/letsencrypt/live/*/fullchain.pem 2>/dev/null; " +
     "echo '--- PORTS ---'; " +
     "ss -ltnp; " +
     "echo '--- DPKG ---'; " +
     "dpkg -l 2>/dev/null | grep -i scout; " +
     "echo '--- SCG LOGS (last 20) ---'; " +
     "journalctl -u scout-cloud-gateway -n 20 --no-pager 2>/dev/null; " +
     "echo '--- END ---'"

AzRun "Verify" $v

$currentPublicIp = az vm show -d -g $ResourceGroup -n $VmName --query "publicIps" -o tsv 2>$null
if (-not $currentPublicIp) { $currentPublicIp = "<unknown>" }

Write-Host ""
Write-Host "=======================================================" -ForegroundColor Green
Write-Host " Run complete!"                                         -ForegroundColor Green
Write-Host " SSH : ssh labadmin@$currentPublicIp"                  -ForegroundColor Green
Write-Host " URL : https://$Fqdn"                                  -ForegroundColor Green
Write-Host "=======================================================" -ForegroundColor Green
