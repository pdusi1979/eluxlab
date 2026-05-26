###############################################################################
# outputs.tf
#
# Surfaced after `terraform apply` for use in subsequent manual steps.
# Sensitive values are marked so they don't print to stdout — retrieve with
# `terraform output -raw admin_password`.
###############################################################################

output "resource_group" {
  value       = azurerm_resource_group.this.name
  description = "Resource group name."
}

output "admin_username" {
  value       = var.admin_username
  description = "Local admin username for all VMs."
}

output "domain_name" {
  value       = var.domain_name
  description = "Active Directory domain FQDN."
}

output "vm_names" {
  value = {
    dc      = azurerm_windows_virtual_machine.dc.name
    scout   = azurerm_windows_virtual_machine.scout.name
    gateway = azurerm_linux_virtual_machine.sgw.name
  }
  description = "VM resource names used in this deployment."
}

output "dc_login_usernames" {
  value = {
    local  = ".\\${var.admin_username}"
    domain = "${var.domain_netbios_name}\\${var.admin_username}"
  }
  description = "Login usernames to access the DC server."
}

output "scout_login_usernames" {
  value = {
    local  = ".\\${var.admin_username}"
    domain = "${var.domain_netbios_name}\\${var.admin_username}"
  }
  description = "Login usernames to access the Scout server."
}

output "admin_password" {
  value       = local.effective_admin_password
  description = "Local admin password. Retrieve with: terraform output -raw admin_password"
  sensitive   = true
}

output "dsrm_password" {
  value       = local.dsrm_password
  description = "DSRM (AD recovery) password. Save it somewhere safe — you cannot recover it."
  sensitive   = true
}

output "scout_ad_ou_root" {
  value       = local.scout_ou_root_name
  description = "Root OU name created for Scout AD objects."
}

output "scout_ad_groups" {
  value = {
    scout_admins              = local.scout_admins_group_sam
    scout_device_admins       = local.scout_device_admins_group_sam
    scout_server_local_admins = local.scout_server_local_admins_group_sam
  }
  description = "AD security groups created for Scout role delegation."
}

output "scout_service_accounts" {
  value = {
    scout_bind_service    = local.scout_bind_service_sam
    scout_install_service = local.scout_install_service_sam
    scout_seed_admin_user = local.scout_admin_user_sam
  }
  description = "AD user accounts created for Scout service/bind/admin usage."
}

output "elux_test_users" {
  value = {
    ou_name = local.elux_users_ou_name
    users = [
      local.elux_test_user1_sam,
      local.elux_test_user2_sam,
      local.elux_test_user3_sam
    ]
  }
  description = "Domain test users for eLux device login validation."
}

output "elux_test_user_password" {
  value       = local.elux_test_user_password
  description = "Password shared by the lab eLux test users."
  sensitive   = true
}

output "scout_bind_service_password" {
  value       = local.scout_bind_service_password
  description = "Password for Scout LDAP bind service account."
  sensitive   = true
}

output "scout_install_service_password" {
  value       = local.scout_install_service_password
  description = "Password for Scout install/service account."
  sensitive   = true
}

output "scout_seed_admin_password" {
  value       = local.scout_admin_user_password
  description = "Password for seed Scout admin user account."
  sensitive   = true
}

output "dc_private_ip" {
  value       = azurerm_network_interface.dc.private_ip_address
  description = "Domain controller internal IP."
}

output "scout_private_ip" {
  value       = azurerm_network_interface.scout.private_ip_address
  description = "Scout EMS server internal IP."
}

output "gateway_private_ip" {
  value       = azurerm_network_interface.sgw.private_ip_address
  description = "Scout Cloud Gateway internal IP."
}

output "gateway_public_ip" {
  value       = azurerm_public_ip.sgw.ip_address
  description = "Public IP of the gateway. Point your DNS A record at this."
}

output "gateway_fqdn" {
  value       = azurerm_public_ip.sgw.fqdn
  description = "Azure-assigned FQDN for the gateway (use this directly or as a CNAME target)."
}

output "rdp_to_dc" {
  value       = "No direct RDP path is provisioned by Terraform. Use Azure Bastion, Point-to-Site VPN, or a Windows jump host in mgmt subnet."
  description = "Connectivity note for DC access."
}

output "ssh_to_gateway" {
  value       = "ssh ${var.admin_username}@${azurerm_public_ip.sgw.ip_address}"
  description = "SSH command for the gateway VM."
}
