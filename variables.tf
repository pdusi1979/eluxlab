###############################################################################
# variables.tf
#
# All inputs are typed AND validated. Validation blocks fail at `terraform plan`
# time — before any Azure API call — which is the cheapest place to catch
# mistakes. Compare to discovering a bad CIDR after a 6-minute VM deployment.
###############################################################################

variable "project" {
  description = "Short project name; used as a prefix on all resource names."
  type        = string
  default     = "elux"

  validation {
    # Azure resource names have varied rules; this is the strictest common set.
    condition     = can(regex("^[a-z][a-z0-9-]{2,11}$", var.project))
    error_message = "project must be 3-12 chars, lowercase letters/digits/hyphens, starting with a letter."
  }
}

variable "tenant_id" {
  description = "Azure Entra tenant (Directory) ID used by the provider. Required preflight input."
  type        = string
  default     = null

  validation {
    condition = (
      var.tenant_id != null &&
      can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.tenant_id))
    )
    error_message = "tenant_id is required and must be a valid GUID."
  }
}

variable "subscription_id" {
  description = "Azure subscription ID used by the provider. Required preflight input."
  type        = string
  default     = null

  validation {
    condition = (
      var.subscription_id != null &&
      can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.subscription_id))
    )
    error_message = "subscription_id is required and must be a valid GUID."
  }
}

variable "location" {
  description = "Azure region for all lab resources."
  type        = string
  default     = "uksouth"

  validation {
    # Anti-typo guard. Add regions you actually use.
    condition = contains([
      "centralindia", "southindia", "westindia",
      "eastus", "westeurope", "uksouth"
    ], var.location)
    error_message = "Pick a known region. Add to the allow-list if you need more."
  }
}

variable "admin_source_ip" {
  description = "YOUR public IP in CIDR form, e.g. 49.207.x.x/32. Used to scope RDP/SSH NSG rules."
  type        = string

  validation {
    # Must be a /32 host route. Reject 0.0.0.0/0 outright — common foot-gun.
    condition = (
      can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}/32$", var.admin_source_ip)) &&
      var.admin_source_ip != "0.0.0.0/32"
    )
    error_message = "admin_source_ip must be a /32 (single host) and not 0.0.0.0/32. Run: curl ifconfig.me"
  }
}

variable "admin_username" {
  description = "Local admin / sudo user created on every VM."
  type        = string
  default     = "labadmin"

  validation {
    # Azure disallows these usernames on Windows; rejecting early.
    condition = !contains([
      "admin", "administrator", "root", "guest", "test", "user", "sa", "support"
    ], lower(var.admin_username))
    error_message = "admin_username cannot be a reserved name like 'admin' or 'administrator'."
  }
}

variable "admin_password" {
  description = "Local admin password. If null, a strong one is generated and shown in outputs."
  type        = string
  default     = null
  sensitive   = true

  validation {
    # Azure password complexity: 12-72 chars, 3 of 4 character classes.
    # We enforce only when user supplies one; generated ones are guaranteed valid.
    condition = (
      var.admin_password == null ||
      (
        length(var.admin_password) >= 12 &&
        length(var.admin_password) <= 72 &&
        can(regex("[A-Z]", var.admin_password)) &&
        can(regex("[a-z]", var.admin_password)) &&
        can(regex("[0-9]", var.admin_password)) &&
        can(regex("[^A-Za-z0-9]", var.admin_password))
      )
    )
    error_message = "Password must be 12-72 chars with upper, lower, digit, and symbol."
  }
}

variable "domain_name" {
  description = "AD DS forest root domain (FQDN, lowercase)."
  type        = string
  default     = "vdeluxlab.local"

  validation {
    condition     = can(regex("^[a-z0-9.-]+\\.[a-z]{2,}$", var.domain_name))
    error_message = "domain_name must be a valid FQDN like lab.local or corp.example.com."
  }
}

variable "domain_netbios_name" {
  description = "NetBIOS short name. Must be <=15 chars, uppercase by convention."
  type        = string
  default     = "VDELUXLAB"

  validation {
    condition     = can(regex("^[A-Z][A-Z0-9-]{0,14}$", var.domain_netbios_name))
    error_message = "NetBIOS name must be 1-15 chars, uppercase, start with letter."
  }
}

variable "address_space" {
  description = "VNet CIDR. For this lab, /24 is usually enough."
  type        = string
  default     = "10.10.0.0/24"

  validation {
    condition     = can(cidrhost(var.address_space, 0))
    error_message = "address_space must be a valid CIDR like 10.10.0.0/24."
  }
}

variable "gateway_dns_label" {
  description = "DNS label for the Scout Cloud Gateway public IP. Becomes <label>.<region>.cloudapp.azure.com. Must be globally unique within the region."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,61}[a-z0-9]$", var.gateway_dns_label))
    error_message = "Must be 3-63 chars, lowercase, start with letter, end with letter or digit."
  }
}

variable "allow_http_acme" {
  description = "When true, opens TCP/80 on the DMZ NSG for ACME HTTP-01 certificate challenges."
  type        = bool
  default     = true
}

variable "gateway_maintenance_ports" {
  description = "Optional temporary inbound ports on gateway, restricted to admin_source_ip. Example: [5900]."
  type        = list(number)
  default     = []

  validation {
    condition = alltrue([
      for p in var.gateway_maintenance_ports : p >= 1 && p <= 65535
    ])
    error_message = "gateway_maintenance_ports must contain valid TCP port numbers (1-65535)."
  }
}

variable "ssh_public_key_path" {
  description = "Path to your SSH public key for the Linux gateway VM."
  type        = string
  default     = "~/.ssh/id_rsa.pub"
}

variable "vm_size_dc" {
  description = "VM size for the domain controller. B-series is fine for lab."
  type        = string
  default     = "Standard_B2ms"
}

variable "vm_size_scout" {
  description = "VM size for Scout EMS. Needs more memory than DC."
  type        = string
  default     = "Standard_B4ms"
}

variable "vm_size_sgw" {
  description = "VM size for the Linux gateway. B2ms is a balanced lab default."
  type        = string
  default     = "Standard_B2ms"
}

variable "tags" {
  description = "Tags applied to every resource. Add cost-center / owner here."
  type        = map(string)
  default = {
    project     = "elux-lab"
    environment = "lab"
    managed_by  = "terraform"
  }
}
