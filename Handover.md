# ELUX Lab - Deployment Handover

## 1. Environment Summary

- Project: ELUX Lab (Terraform on Azure)
- Resource Group: `rg-elux-lab`
- Region: `uksouth`
- VNet: `vnet-elux-lab` (`10.10.0.0/24`)
- Domain: `vdeluxlab.local`
- NetBIOS: `VDELUXLAB`
- Deployment model: DC promotion and AD baseline first, then Scout domain join

## 2. Topology Diagram

```mermaid
flowchart TB
  subgraph Azure[Azure - rg-elux-lab]
    subgraph VNET[vnet-elux-lab 10.10.0.0/24]
      DC[elux-DC01\nDomain: vdeluxlab.local\nIP: 10.10.0.74\nPurpose: Domain Controller, DNS, ADCS]
      SCOUT[elux-Scout01\nDomain: vdeluxlab.local\nIP: 10.10.0.84\nPurpose: Domain-joined Scout host]
      SGW[elux-scoutGW01\nDomain: N/A\nPrivate IP: 10.10.0.138\nPublic IP: 20.117.101.211\nPurpose: External gateway]
    end
  end

  style DC fill:#f8fafc,stroke:#5b7083,stroke-width:2px
  style SCOUT fill:#f8fafc,stroke:#5b7083,stroke-width:2px
  style SGW fill:#f8fafc,stroke:#5b7083,stroke-width:2px
```

## 3. VM Inventory and Purpose

| VM Name | OS | Size | Private IP | Public IP | Power State | Purpose |
|---|---|---|---|---|---|---|
| `elux-DC01` | Windows | Standard_B2ms | `10.10.0.74` | None | Running | Active Directory Domain Controller, DNS, ADCS, OU/User provisioning |
| `elux-Scout01` | Windows | Standard_B4ms | `10.10.0.84` | None | Running | Domain-joined workload host in Scout OU |
| `elux-scoutGW01` | Linux | Standard_B2ms | `10.10.0.138` | `20.117.101.211` | Running | External gateway endpoint |

## 4. Domain and AD Structure

- Forest/Domain: `vdeluxlab.local`
- Verified OU root:
  - `OU=UNICON-Scout,DC=vdeluxlab,DC=local`
- Verified Scout computer DN:
  - `CN=elux-Scout01,OU=Scout Servers,OU=UNICON-Scout,DC=vdeluxlab,DC=local`
- Verified test users:
  - `eluxuser01`
  - `eluxuser02`
  - `eluxuser03`

## 5. Access and Login Details

### 5.1 Administrative Access Paths

- Azure portal / CLI:
  - Browser-based sign-in supported and used during deployment
- RDP to Windows VMs:
  - Allowed from `14.142.9.2/32` only
- SSH to gateway VM:
  - Allowed from `14.142.9.2/32` only

### 5.2 Accounts

- Domain admin/usernames are supplied via Terraform variables (`admin_username`, `admin_password`) and used for VM local admin and domain bootstrap operations.
- Current `terraform.tfvars` includes plaintext secrets. Rotate passwords and migrate to secure secret storage (Key Vault or environment injection) before broader handover.

## 6. NSG and Port Matrix

### 6.1 NSG `nsg-mgmt` (management subnet)

- Inbound allow: VirtualNetwork -> Any
- Inbound allow: `14.142.9.2/32` -> TCP `3389` (RDP)

### 6.2 NSG `nsg-dmz` (gateway subnet)

- Inbound allow: Internet -> TCP `443` (HTTPS)
- Inbound allow: Internet -> TCP `80` (ACME/HTTP)
- Inbound allow: `14.142.9.2/32` -> TCP `22` (SSH)
- Outbound allow: Any -> VirtualNetwork

## 7. Health Check Status (Latest Snapshot)

- DC role and AD availability: Healthy (previous checks: DomainRole=5, NTDS running)
- Scout domain join:
  - `PARTOFDOMAIN=True`
  - `DOMAIN=vdeluxlab.local`
- AD objects:
  - OU root exists
  - Scout computer object exists in expected OU
  - Test users `eluxuser01/02/03` exist
- Gateway external endpoint:
  - DNS resolves: `scout-gw-vdesk-lab01.uksouth.cloudapp.azure.com` -> `20.117.101.211`
  - External TCP/443 check: `False` (currently not reachable from test location)

## 8. Deployment Sequencing Implemented

- `elux-DC01` promotion and AD baseline are executed first.
- `elux-Scout01` domain join is explicitly dependent on DC promotion completion.
- Join logic includes AD readiness checks (LDAP/domain discovery) before join attempts.

## 9. Key Scripts and Responsibilities

- `scripts/promote-dc.ps1`
  - Installs AD DS/ADCS, promotes DC, handles reboot-required continuation, creates OU/users/groups.
- `scripts/join-domain.ps1`
  - Waits for AD readiness, joins domain, enforces local rights/membership steps.
- `scripts/auth-and-deploy.ps1`
  - Operator helper script for auth + terraform deployment flow.

## 10. Known Issues / Risks

1. Gateway port 443 is not reachable externally from current check location despite NSG allow rule.
2. `terraform.tfvars` currently stores plaintext admin password.
3. Effective admin IP in deployment runs was overridden at runtime (`14.142.9.2/32`), while `terraform.tfvars` example/default may still show placeholder values.

## 11. Recommended Next Actions

1. Validate gateway service listener and host firewall on `elux-scoutGW01` (confirm process bound on `:443` and certificate/app config complete).
2. Rotate admin credentials and migrate secret management to Azure Key Vault.
3. Update `terraform.tfvars` for accurate `admin_source_ip` to match operational source.
4. Optionally add a post-deploy validation script that runs domain/object/port checks and writes a timestamped report.

## 12. Quick Operator Runbook

1. Sign in to Azure using browser flow.
2. Run Terraform plan/apply from workspace root.
3. Wait for DC promotion completion.
4. Verify Scout join via run-command (`PartOfDomain=True`).
5. Verify AD OUs/users on DC.
6. Validate gateway DNS and 443 reachability.

---

Document generated from current deployed state and latest validation checks.
