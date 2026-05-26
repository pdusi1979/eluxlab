###############################################################################
# Copy this file to terraform.tfvars and edit. terraform.tfvars is gitignored.
###############################################################################

# Optional but recommended: pin Terraform to the intended Azure context.
tenant_id       = "e24b2132-5bb0-4965-ac7a-82ef0885529b"
subscription_id = "5cbff02e-7eb5-44ae-ace9-b40c18bfd588"

# Find your public IP with: curl ifconfig.me
admin_source_ip = "203.0.113.45/32"

# Must be globally unique within the region. Pattern: scout-gw-<yourinitials>-<random>
gateway_dns_label = "scout-gw-vdesk-lab01"

# Set to false if you do not need HTTP-01 ACME challenge on port 80.
# allow_http_acme = true

# Optional temporary admin-only maintenance ports on gateway.
# Example: open VNC 5900 only from admin_source_ip.
# gateway_maintenance_ports = [5900]

# Lab admin password requested.
admin_password = "VirtuaDesk@2026"

# Optional overrides
location              = "uksouth"
# address_space       = "10.10.0.0/24"
domain_name           = "vdeluxlab.local"
domain_netbios_name   = "VDELUXLAB"
# ssh_public_key_path = "~/.ssh/id_rsa.pub"
