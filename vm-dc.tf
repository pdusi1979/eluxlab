###############################################################################
# vm-dc.tf
#
# Domain Controller VM. Promotion to a DC is done via a CustomScriptExtension
# that runs scripts/promote-dc.ps1 AFTER the VM is up.
#
# Failure modes handled:
#   - NIC creation race: explicit depends_on the subnet association.
#   - Script failure: PowerShell uses $ErrorActionPreference = 'Stop' and
#     exits non-zero — extension provisioning fails loudly instead of silently.
#   - Reboot loop: promotion requires a reboot. The extension waits for it.
###############################################################################

resource "azurerm_network_interface" "dc" {
  name                = "nic-${local.vm_dc_name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags

  ip_configuration {
    name                          = "primary"
    subnet_id                     = azurerm_subnet.mgmt.id
    private_ip_address_allocation = "Static"
    private_ip_address            = local.ip_dc
  }

  # Ensure NSG is bound before the NIC exists; otherwise the first reboot of
  # the VM can briefly be unfirewalled.
  depends_on = [azurerm_subnet_network_security_group_association.mgmt]
}

resource "azurerm_windows_virtual_machine" "dc" {
  name                  = local.vm_dc_name
  resource_group_name   = azurerm_resource_group.this.name
  location              = azurerm_resource_group.this.location
  size                  = var.vm_size_dc
  admin_username        = var.admin_username
  admin_password        = local.effective_admin_password
  network_interface_ids = [azurerm_network_interface.dc.id]
  patch_mode            = "AutomaticByPlatform"
  tags                  = var.tags

  # Marketplace image. 2022-datacenter-azure-edition is the lighter SKU.
  source_image_reference {
    publisher = "MicrosoftWindowsServer"
    offer     = "WindowsServer"
    sku       = "2025-datacenter-azure-edition"
    version   = "latest"
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
    disk_size_gb         = 128
  }

  # If the VM creation API call hangs, fail after this instead of forever.
  timeouts {
    create = "30m"
    update = "30m"
    delete = "20m"
  }
}

###############################################################################
# CustomScriptExtension: promote to DC, install DNS, install AD CS.
#
# The script is base64-encoded inline so we don't need a storage account to
# host it. PowerShell receives parameters via -Argument; we pass the domain
# names and the DSRM password explicitly.
###############################################################################

resource "azurerm_virtual_machine_run_command" "dc_promote" {
  name               = "promote-dc-rc"
  location           = azurerm_resource_group.this.location
  virtual_machine_id = azurerm_windows_virtual_machine.dc.id

  source {
    script = templatefile("${path.module}/scripts/promote-dc.ps1", {
      domain_name                         = var.domain_name
      netbios_name                        = var.domain_netbios_name
      dsrm_password                       = local.dsrm_password
      admin_password                      = local.effective_admin_password
      scout_ou_root_name                  = local.scout_ou_root_name
      scout_servers_ou_name               = local.scout_servers_ou_name
      scout_service_accounts_ou_name      = local.scout_service_accounts_ou_name
      scout_admin_groups_ou_name          = local.scout_admin_groups_ou_name
      scout_admin_users_ou_name           = local.scout_admin_users_ou_name
      scout_admins_group_sam              = local.scout_admins_group_sam
      scout_device_admins_group_sam       = local.scout_device_admins_group_sam
      scout_server_local_admins_group_sam = local.scout_server_local_admins_group_sam
      scout_bind_service_sam              = local.scout_bind_service_sam
      scout_install_service_sam           = local.scout_install_service_sam
      scout_admin_user_sam                = local.scout_admin_user_sam
      elux_users_ou_name                  = local.elux_users_ou_name
      elux_test_user1_sam                 = local.elux_test_user1_sam
      elux_test_user2_sam                 = local.elux_test_user2_sam
      elux_test_user3_sam                 = local.elux_test_user3_sam
      scout_bind_service_password         = local.scout_bind_service_password
      scout_install_service_password      = local.scout_install_service_password
      scout_admin_user_password           = local.scout_admin_user_password
      elux_test_user_password             = local.elux_test_user_password
    })
  }

  timeouts {
    create = "45m"
  }

  lifecycle {
    precondition {
      condition     = fileexists("${path.module}/scripts/promote-dc.ps1")
      error_message = "scripts/promote-dc.ps1 not found. Check the project structure."
    }
  }
}
