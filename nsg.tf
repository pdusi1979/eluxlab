###############################################################################
# nsg.tf
#
# Two NSGs: one for the management subnet (internal-only), one for the DMZ
# (internet-facing on 443 with optional 80 for ACME and optional admin-only
# maintenance ports).
#
# NSG rules deny everything inbound by default. We add only what's needed and
# scope source IPs as tightly as possible. The admin-source-ip restriction
# is enforced by a variable validation block so 0.0.0.0/0 is impossible.
###############################################################################

resource "azurerm_network_security_group" "mgmt" {
  name                = local.nsg_mgmt
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tags                = var.tags
}

# Allow all intra-VNet traffic so DC <-> Scout <-> Gateway can talk freely.
resource "azurerm_network_security_rule" "mgmt_allow_vnet" {
  name                        = "AllowVnetInbound"
  priority                    = 100
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "*"
  source_port_range           = "*"
  destination_port_range      = "*"
  source_address_prefix       = "VirtualNetwork"
  destination_address_prefix  = "VirtualNetwork"
  resource_group_name         = azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.mgmt.name
}

# RDP only from your admin IP. Validation in variables.tf already blocks 0/0.
resource "azurerm_network_security_rule" "mgmt_allow_rdp" {
  name                        = "AllowRdpFromAdmin"
  priority                    = 200
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "3389"
  source_address_prefix       = var.admin_source_ip
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.mgmt.name
}

resource "azurerm_subnet_network_security_group_association" "mgmt" {
  subnet_id                 = azurerm_subnet.mgmt.id
  network_security_group_id = azurerm_network_security_group.mgmt.id
}

###############################################################################
# DMZ NSG
###############################################################################

resource "azurerm_network_security_group" "dmz" {
  name                = local.nsg_dmz
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tags                = var.tags
}

# Public HTTPS for the Scout Cloud Gateway.
resource "azurerm_network_security_rule" "dmz_allow_https" {
  name                        = "AllowHttpsFromInternet"
  priority                    = 100
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "443"
  source_address_prefix       = "Internet"
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.dmz.name
}

# HTTP for ACME (Let's Encrypt) cert renewal — only during cert ops.
# If you use DNS-01 challenge, remove this rule.
resource "azurerm_network_security_rule" "dmz_allow_http_acme" {
  count                       = var.allow_http_acme ? 1 : 0
  name                        = "AllowHttpForAcme"
  priority                    = 105
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "80"
  source_address_prefix       = "Internet"
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.dmz.name
}

# Optional temporary maintenance ports (for admin-only diagnostics).
resource "azurerm_network_security_rule" "dmz_allow_maintenance_ports" {
  for_each                    = local.gateway_maintenance_port_priorities
  name                        = "AllowMaintTcp${each.key}FromAdmin"
  priority                    = each.value
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = each.key
  source_address_prefix       = var.admin_source_ip
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.dmz.name
}

# SSH only from admin IP.
resource "azurerm_network_security_rule" "dmz_allow_ssh" {
  name                        = "AllowSshFromAdmin"
  priority                    = 200
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "22"
  source_address_prefix       = var.admin_source_ip
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.dmz.name
}

# SSH to gateway from internal management servers (DC and Scout).
resource "azurerm_network_security_rule" "dmz_allow_ssh_from_mgmt_servers" {
  name                         = "AllowSshFromMgmtServers"
  priority                     = 210
  direction                    = "Inbound"
  access                       = "Allow"
  protocol                     = "Tcp"
  source_port_range            = "*"
  destination_port_range       = "22"
  source_address_prefixes      = [local.ip_dc, local.ip_scout]
  destination_address_prefix   = "*"
  resource_group_name          = azurerm_resource_group.this.name
  network_security_group_name  = azurerm_network_security_group.dmz.name
}

# Gateway needs to reach Scout server on TCP 7220 inside the VNet.
resource "azurerm_network_security_rule" "dmz_allow_vnet_out" {
  name                        = "AllowVnetOutbound"
  priority                    = 100
  direction                   = "Outbound"
  access                      = "Allow"
  protocol                    = "*"
  source_port_range           = "*"
  destination_port_range      = "*"
  source_address_prefix       = "*"
  destination_address_prefix  = "VirtualNetwork"
  resource_group_name         = azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.dmz.name
}

resource "azurerm_subnet_network_security_group_association" "dmz" {
  subnet_id                 = azurerm_subnet.dmz.id
  network_security_group_id = azurerm_network_security_group.dmz.id
}
