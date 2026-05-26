param(
	[string]$ResourceGroup = "rg-elux-lab",
	[string]$VmName = "elux-scoutGW01"
)

$ErrorActionPreference = "Stop"

function Invoke-Az {
	param(
		[Parameter(Mandatory = $true)][string[]]$Arguments,
		[Parameter(Mandatory = $true)][string]$Step
	)

	Write-Host "`n=== $Step ==="
	& az @Arguments
	if ($LASTEXITCODE -ne 0) {
		throw "Step failed: $Step"
	}
}

if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
	throw "Azure CLI (az) is not installed or not in PATH."
}

$installScript = "sudo apt-get update -y; sudo env DEBIAN_FRONTEND=noninteractive apt-get upgrade -y; sudo apt-get install -y ca-certificates curl gnupg lsb-release apt-transport-https; curl -fsSL https://deb.nodesource.com/setup_lts.x | sudo -E bash -; curl -fsSL https://pgp.mongodb.com/server-8.0.asc | sudo gpg --dearmor -o /usr/share/keyrings/mongodb-server-8.0.gpg; echo deb [ signed-by=/usr/share/keyrings/mongodb-server-8.0.gpg ] https://repo.mongodb.org/apt/ubuntu jammy/mongodb-org/8.0 multiverse | sudo tee /etc/apt/sources.list.d/mongodb-org-8.0.list >/dev/null; sudo apt-get update -y; sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y mongodb-org nginx openvpn nodejs jq moreutils logrotate zip openjdk-17-jre-headless ufw certbot unzip chrony; sudo systemctl daemon-reload; sudo systemctl enable --now mongod; sudo systemctl enable --now nginx; sudo systemctl enable --now chrony; echo INSTALL_DONE"

$verifyScript = "echo CHECK_START; dpkg -s mongodb-org >/dev/null 2>&1 && echo mongodb-org=INSTALLED || echo mongodb-org=MISSING; dpkg -s nginx >/dev/null 2>&1 && echo nginx=INSTALLED || echo nginx=MISSING; dpkg -s openvpn >/dev/null 2>&1 && echo openvpn=INSTALLED || echo openvpn=MISSING; dpkg -s nodejs >/dev/null 2>&1 && echo nodejs=INSTALLED || echo nodejs=MISSING; dpkg -s jq >/dev/null 2>&1 && echo jq=INSTALLED || echo jq=MISSING; dpkg -s moreutils >/dev/null 2>&1 && echo moreutils=INSTALLED || echo moreutils=MISSING; dpkg -s logrotate >/dev/null 2>&1 && echo logrotate=INSTALLED || echo logrotate=MISSING; dpkg -s zip >/dev/null 2>&1 && echo zip=INSTALLED || echo zip=MISSING; mongod --version | head -n 1 || true; node -v || true; nginx -v 2>&1 || true; openvpn --version | head -n 1 || true; jq --version || true; echo CHECK_END"

Invoke-Az -Step "Apply ScoutGW prerequisites" -Arguments @(
	"vm", "run-command", "invoke",
	"-g", $ResourceGroup,
	"-n", $VmName,
	"--command-id", "RunShellScript",
	"--scripts", $installScript,
	"--query", "value[0].message",
	"-o", "tsv"
)

Invoke-Az -Step "Verify installed prerequisites" -Arguments @(
	"vm", "run-command", "invoke",
	"-g", $ResourceGroup,
	"-n", $VmName,
	"--command-id", "RunShellScript",
	"--scripts", $verifyScript,
	"--query", "value[0].message",
	"-o", "tsv"
)

Write-Host "`nCompleted successfully."
Write-Host "Executed one-shot prerequisite rerun for VM '$VmName' in RG '$ResourceGroup'."
