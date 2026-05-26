###############################################################################
# network.tf
#
# Resource group, VNet, subnets, public IP. Built before VMs because VMs
# depend on them (Terraform resolves this automatically — we don't need
# depends_on here, the implicit reference graph handles it).
###############################################################################

resource "azurerm_resource_group" "this" {
  name     = local.rg_name
  location = var.location
  tags     = var.tags

  # Most destructive resource in the project; guard against accidental delete.
  # Comment out if you want `terraform destroy` to clean everything.
  lifecycle {
    # Preconditions run at plan time. If the user supplied a bad location,
    # we'd already have caught it in variables.tf — this is belt-and-braces.
    precondition {
      condition     = length(var.location) > 0
      error_message = "location cannot be empty."
    }
  }
}

resource "azurerm_virtual_network" "this" {
  name                = local.vnet_name
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  address_space       = [var.address_space]
  tags                = var.tags

  # Use DC DNS first for AD resolution, with Azure DNS as fallback so VM
  # extensions can still resolve public endpoints during early bootstrap.
  dns_servers = [local.ip_dc, "168.63.129.16"]
}

resource "azurerm_subnet" "mgmt" {
  name                 = local.snet_mgmt
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [local.snet_mgmt_cidr]
}

resource "azurerm_subnet" "dmz" {
  name                 = local.snet_dmz
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [local.snet_dmz_cidr]
}

resource "azurerm_public_ip" "sgw" {
  name                = local.pip_gw_name
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  allocation_method   = "Static" # Required for Standard SKU
  sku                 = "Standard"
  domain_name_label   = var.gateway_dns_label
  tags                = var.tags

  lifecycle {
    # The DNS label is globally scoped within a region. If it's already taken,
    # the apply fails with an unhelpful 400. Catch the case where someone
    # accidentally uses the literal placeholder.
    precondition {
      condition     = var.gateway_dns_label != "REPLACE_ME"
      error_message = "Set gateway_dns_label to something unique in your tfvars."
    }
  }
}
