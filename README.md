# eLux Lab — Terraform Deployment

Provisions the Azure infrastructure for a Unicon eLux / Scout Enterprise lab:

- Resource group, VNet, two subnets (mgmt + DMZ), NSGs
- Static public IP with DNS label for the gateway
- **elux-DC01** — Windows Server 2025, promoted to AD DS forest root, DNS, Enterprise Root CA
- **elux-Scout01** — Windows Server 2025, domain-joined, ready for Scout EMS install
- **elux-scoutGW01** — Ubuntu 22.04 in DMZ, prerequisites installed for Scout Cloud Gateway

Scout EMS and Scout Cloud Gateway binaries are **not** installed by Terraform — they require a licensed download from `myelux.unicon.com`. The VMs are left ready for those manual installs.

## Prerequisites

- Terraform `>= 1.6.0, < 2.0.0`
- Azure CLI logged in: `az login` (and `az account set -s <subscription>`)
- An SSH key pair: `ssh-keygen -t rsa -b 4096` (default path `~/.ssh/id_rsa.pub`)
- Your public IP: `curl ifconfig.me`

## Usage

```bash
# 1. Copy the example tfvars and edit it
cp terraform.tfvars.example terraform.tfvars
vi terraform.tfvars   # set admin_source_ip and gateway_dns_label (tenant/subscription prefilled)

# 2. Initialize providers
terraform init

# 3. Preview the plan — fails fast on validation errors, never touches Azure
terraform plan -out=tfplan

# 4. Apply (takes ~20-25 min: DC promotion + reboot + domain join is the long pole)
terraform apply tfplan

# 5. Retrieve credentials
terraform output -raw admin_password
terraform output -raw dsrm_password
terraform output gateway_public_ip
terraform output gateway_fqdn
```

If you run `scripts/auth-and-deploy.ps1` in apply mode, it now performs post-deploy health checks and writes to the repo `Logs/` directory:

- `Logs/deploy-<runid>-handover.txt`
- `Logs/deploy-<runid>-summary.txt`

Health checks include gateway public DNS resolution, gateway TCP 443 reachability, DC DNS resolution from Scout VM, and Scout domain-join status.

## What Terraform validates BEFORE touching Azure

| Check | Where |
|---|---|
| Terraform CLI version | `versions.tf` `required_version` |
| Provider versions | `versions.tf` `required_providers` |
| `admin_source_ip` is a /32 and not 0/0 | `variables.tf` validation |
| `gateway_maintenance_ports` are valid TCP ports (1-65535) | `variables.tf` validation |
| `admin_username` is not a reserved name | `variables.tf` validation |
| Password complexity (when supplied) | `variables.tf` validation |
| Domain name is a valid FQDN | `variables.tf` validation |
| NetBIOS name <=15 chars uppercase | `variables.tf` validation |
| VNet CIDR parses | `variables.tf` validation |
| DNS label format and uniqueness flag | `variables.tf` + `network.tf` precondition |
| Bootstrap script files exist | `vm-*.tf` `lifecycle.precondition` |
| SSH public key exists | `vm-sgw.tf` `lifecycle.precondition` |

## What the bootstrap scripts do (and how they fail safely)

| Script | Runs on | Idempotency | Failure behaviour |
|---|---|---|---|
| `promote-dc.ps1` | elux-DC01 | Checks `DomainRole >= 4` before promoting | `$ErrorActionPreference='Stop'` + try/catch; logs to `%SystemDrive%\elux-lab\Logs\dc-promotion-bootstrap.log`; writes `%SystemDrive%\elux-lab\Logs\dc-promotion.FAILED` on failure; exits non-zero so the extension reports failure to Terraform. Also creates Scout OUs, service accounts, and AD admin groups. |
| `join-domain.ps1` | elux-Scout01 | Checks current domain membership | Retries DNS resolution (20x15s) and domain join (10x30s) before giving up. Joins directly into Scout Servers OU, enforces delegated local admins membership idempotently, and writes `%SystemDrive%\elux-lab\Logs\scout-domain-join.FAILED` on failure. |
| `install-sgw.sh` | elux-scoutGW01 | cloud-init runs once | `set -euo pipefail` + `trap ERR`; retries apt up to 5×; waits up to 3 min for cloud-init lock |

## After `terraform apply`

1. **Save the generated passwords** somewhere safe (`terraform output -raw admin_password` and `dsrm_password`). They are stored in Terraform state — protect that file.
2. RDP to the DC using Azure Bastion, Point-to-Site VPN, or a Windows jump host in the mgmt subnet; then verify AD DS health: `dcdiag /v`.
3. RDP to elux-Scout01 and install Scout EMS using the manual procedure from your runbook.
4. SCP the Scout Cloud Gateway DEB to elux-scoutGW01 and follow `/root/NEXT-STEPS.md` on the VM.
5. Point a public DNS A record at the gateway public IP (or use the Azure-assigned FQDN directly).
6. Obtain a Let's Encrypt certificate on elux-scoutGW01 and configure the gateway.
7. Register the gateway from the Scout Console.
8. Retrieve Scout AD identity bootstrap outputs:
    - `terraform output scout_ad_groups`
    - `terraform output scout_service_accounts`
    - `terraform output -raw scout_bind_service_password`
    - `terraform output -raw scout_install_service_password`
    - `terraform output -raw scout_seed_admin_password`

## Gateway Inbound Port Policy

- Device access should stay on `443` only.
- Port `80` is controlled by `allow_http_acme` (for HTTP-01 ACME challenges).
- Temporary diagnostics ports (for example `5900`) can be enabled via `gateway_maintenance_ports` and are restricted to `admin_source_ip`.

## Tear-down

```bash
terraform destroy
```

This deletes everything — VMs, disks, public IP, NSGs, VNet, RG. Because `delete_os_disk_on_deletion = true` in the provider features block, no orphaned disks are left behind.

## File map

```
elux-lab/
├── versions.tf           # CLI + provider pins
├── providers.tf          # azurerm features {} block
├── variables.tf          # typed inputs with validation
├── locals.tf             # naming, CIDRs, generated passwords
├── network.tf            # RG, VNet, subnets, public IP
├── nsg.tf                # mgmt + DMZ NSGs and rules
├── vm-dc.tf              # DC VM + promote extension
├── vm-scout.tf           # Scout VM + domain-join extension
├── vm-sgw.tf             # Linux gateway VM + cloud-init
├── outputs.tf            # IPs, FQDN, sensitive outputs
├── terraform.tfvars.example
├── .gitignore
└── scripts/
    ├── promote-dc.ps1    # AD DS + AD CS bootstrap
    ├── join-domain.ps1   # Domain join with retries
    └── install-sgw.sh    # Linux gateway prerequisites
```
