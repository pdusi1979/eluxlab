###############################################################################
# vm-sgw.tf
#
# Linux VM for the Scout Cloud Gateway. SSH-key auth only — no password.
# Bootstrap installs Java + certbot prerequisites. The Scout gateway DEB is
# installed manually post-deploy because it requires a myelux login.
###############################################################################

resource "azurerm_network_interface" "sgw" {
  name                = "nic-${local.vm_sgw_name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags

  ip_configuration {
    name                          = "primary"
    subnet_id                     = azurerm_subnet.dmz.id
    private_ip_address_allocation = "Static"
    private_ip_address            = local.ip_sgw
    public_ip_address_id          = azurerm_public_ip.sgw.id
  }

  depends_on = [azurerm_subnet_network_security_group_association.dmz]
}

resource "azurerm_linux_virtual_machine" "sgw" {
  name                  = local.vm_sgw_name
  resource_group_name   = azurerm_resource_group.this.name
  location              = azurerm_resource_group.this.location
  size                  = var.vm_size_sgw
  admin_username        = var.admin_username
  network_interface_ids = [azurerm_network_interface.sgw.id]
  tags                  = var.tags

  # Password auth disabled — only SSH key.
  disable_password_authentication = true

  admin_ssh_key {
    username   = var.admin_username
    public_key = file(pathexpand(var.ssh_public_key_path))
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "0001-com-ubuntu-server-jammy"
    sku       = "22_04-lts-gen2"
    version   = "latest"
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
    disk_size_gb         = 64
  }

  # cloud-init runs once at first boot. Errors are logged to
  # /var/log/cloud-init-output.log on the VM.
  custom_data = base64encode(file("${path.module}/scripts/install-sgw.sh"))

  timeouts {
    create = "20m"
  }

  lifecycle {
    precondition {
      condition     = fileexists(pathexpand(var.ssh_public_key_path))
      error_message = "SSH public key not found. Generate one with: ssh-keygen -t rsa -b 4096"
    }
    precondition {
      condition     = fileexists("${path.module}/scripts/install-sgw.sh")
      error_message = "scripts/install-sgw.sh not found."
    }
  }
}
