###############################################################################
# vm-scout.tf
#
# Scout Enterprise Management Server VM. We deploy the OS, then domain-join it.
# Scout EMS software itself is installed manually because it requires a
# licensed download from myelux.unicon.com.
#
# Failure modes handled:
#   - Domain-join attempted before DC is ready: explicit depends_on the
#     dc_promote extension, which itself doesn't return until promotion finishes.
#   - DNS not yet resolving the new domain: the join script retries.
###############################################################################

resource "azurerm_network_interface" "scout" {
  name                = "nic-${local.vm_scout_name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
  dns_servers         = [local.ip_dc, "168.63.129.16"]

  ip_configuration {
    name                          = "primary"
    subnet_id                     = azurerm_subnet.mgmt.id
    private_ip_address_allocation = "Static"
    private_ip_address            = local.ip_scout
  }

  depends_on = [azurerm_subnet_network_security_group_association.mgmt]
}

resource "azurerm_windows_virtual_machine" "scout" {
  name                  = local.vm_scout_name
  resource_group_name   = azurerm_resource_group.this.name
  location              = azurerm_resource_group.this.location
  size                  = var.vm_size_scout
  admin_username        = var.admin_username
  admin_password        = local.effective_admin_password
  network_interface_ids = [azurerm_network_interface.scout.id]
  tags                  = var.tags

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

  timeouts {
    create = "30m"
  }
}

resource "azurerm_virtual_machine_extension" "scout_join" {
  name                       = "domain-join"
  virtual_machine_id         = azurerm_windows_virtual_machine.scout.id
  publisher                  = "Microsoft.Compute"
  type                       = "CustomScriptExtension"
  type_handler_version       = "1.10"
  auto_upgrade_minor_version = true

  protected_settings = jsonencode({
    commandToExecute = format(
      "powershell -ExecutionPolicy Unrestricted -EncodedCommand %s",
      base64encode(templatefile("${path.module}/scripts/join-domain.ps1", {
        domain_name                         = var.domain_name
        domain_netbios_name                 = var.domain_netbios_name
        admin_username                      = var.admin_username
        admin_password                      = local.effective_admin_password
        scout_ou_root_name                  = local.scout_ou_root_name
        scout_servers_ou_name               = local.scout_servers_ou_name
        scout_install_service_sam           = local.scout_install_service_sam
        scout_server_local_admins_group_sam = local.scout_server_local_admins_group_sam
      }))
    )
  })

  # Hard dependency: DC must be promoted before this VM tries to join.
  depends_on = [azurerm_virtual_machine_extension.dc_promote]

  timeouts {
    create = "30m"
  }

  lifecycle {
    precondition {
      condition     = fileexists("${path.module}/scripts/join-domain.ps1")
      error_message = "scripts/join-domain.ps1 not found."
    }
  }
}
