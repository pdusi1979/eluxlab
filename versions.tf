###############################################################################
# versions.tf
#
# Pins Terraform CLI and provider versions. Pinning is the FIRST line of error
# handling: a wrong CLI or provider version is the most common cause of
# "works on my machine" failures and silent behavioural drift between runs.
#
# Why pin tightly:
#   - azurerm 3.x and 4.x have breaking schema changes (e.g. azurerm_virtual_machine
#     vs azurerm_*_virtual_machine, networking interface refactor in 4.0).
#   - Random provider behaviour changed between 3.x and 4.x for keepers.
#   - Without pins, `terraform init` on a teammate's laptop next month silently
#     pulls a newer provider and your apply explodes.
###############################################################################

terraform {
  # If someone runs this with Terraform 1.5 or 2.0, fail BEFORE touching Azure.
  required_version = ">= 1.6.0, < 2.0.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 3.110" # allow 3.110.x and above within 3.x only
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  # Recommended for any non-trivial environment: remote state with locking.
  # Uncomment after you create a storage account + container for state.
  #
  # backend "azurerm" {
  #   resource_group_name  = "rg-tfstate"
  #   storage_account_name = "sttfstateelux"
  #   container_name       = "tfstate"
  #   key                  = "elux-lab.tfstate"
  # }
}
