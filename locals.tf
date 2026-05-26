###############################################################################
# locals.tf
#
# Computed values used across multiple files. Locals centralise naming so a
# typo in one file can't drift from another.
###############################################################################

locals {
  # Standard naming: <project>-<role>-<env>. Example: elux-dc-lab.
  name_prefix = var.project

  # Resource names — single source of truth.
  rg_name       = "rg-${local.name_prefix}-lab"
  vnet_name     = "vnet-${local.name_prefix}-lab"
  snet_mgmt     = "snet-mgmt"
  snet_dmz      = "snet-dmz"
  nsg_mgmt      = "nsg-mgmt"
  nsg_dmz       = "nsg-dmz"
  pip_gw_name   = "pip-${local.name_prefix}-sgw"
  vm_dc_name    = "elux-DC01"
  vm_scout_name = "elux-Scout01"
  vm_sgw_name   = "elux-scoutGW01"

  # CIDRs derived from the VNet space — split into two equal subnets.
  # With /24 VNet this yields two /26 subnets (good for a compact lab).
  snet_mgmt_cidr = cidrsubnet(var.address_space, 2, 1)
  snet_dmz_cidr  = cidrsubnet(var.address_space, 2, 2)

  # Static IPs — using cidrhost so they track the CIDR if you change it.
  ip_dc    = cidrhost(local.snet_mgmt_cidr, 10) # .10
  ip_scout = cidrhost(local.snet_mgmt_cidr, 20) # .20
  ip_sgw   = cidrhost(local.snet_dmz_cidr, 10)  # .10

  # Choose user-supplied password or generated one.
  effective_admin_password = coalesce(var.admin_password, random_password.admin.result)

  # DSRM password aligned to lab admin password for simplified operations.
  dsrm_password = local.effective_admin_password

  # Unicon Scout AD design defaults.
  scout_ou_root_name             = "UNICON-Scout"
  scout_servers_ou_name          = "Scout Servers"
  scout_service_accounts_ou_name = "Service Accounts"
  scout_admin_groups_ou_name     = "Admin Groups"
  scout_admin_users_ou_name      = "Admin Users"

  scout_admins_group_sam              = "GG_Scout_Admins"
  scout_device_admins_group_sam       = "GG_Scout_Device_Admins"
  scout_server_local_admins_group_sam = "GG_Scout_Server_LocalAdmins"

  scout_bind_service_sam    = "svc_scout_bind"
  scout_install_service_sam = "svc_scout_install"
  scout_admin_user_sam      = "scoutadmin"

  elux_users_ou_name  = "eLux Users"
  elux_test_user1_sam = "eluxuser01"
  elux_test_user2_sam = "eluxuser02"
  elux_test_user3_sam = "eluxuser03"

  # Keep Scout identities aligned to the lab admin password for simplified setup.
  scout_bind_service_password    = local.effective_admin_password
  scout_install_service_password = local.effective_admin_password
  scout_admin_user_password      = local.effective_admin_password

  # Lab test users for device login validation.
  elux_test_user_password = local.effective_admin_password

  # Optional admin-only maintenance port openings on the gateway NSG.
  gateway_maintenance_port_priorities = {
    for idx, p in var.gateway_maintenance_ports : tostring(p) => 300 + idx
  }
}

# Generate a strong admin password when the user didn't supply one.
resource "random_password" "admin" {
  length           = 24
  special          = true
  override_special = "!@#$%^&*()-_=+" # Avoid ` ' " \ which break PowerShell escaping
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 2

  # If you ever change these inputs, force a new password.
  keepers = {
    project = var.project
  }
}

