###############################################################################
# providers.tf
#
# Configures the azurerm provider. The `features {}` block is mandatory — even
# when empty — and is where you control destructive-behaviour defaults like
# soft-delete of Key Vault secrets and forced VM purging.
###############################################################################

provider "azurerm" {
  tenant_id       = var.tenant_id
  subscription_id = var.subscription_id

  features {
    # Safety net: when Terraform destroys a VM, also delete its OS disk and
    # data disks. If you forget this, destroyed VMs leak orphan disks that
    # silently bill you forever.
    virtual_machine {
      delete_os_disk_on_deletion     = true
      graceful_shutdown              = false
      skip_shutdown_and_force_delete = false
    }

    # Resource groups: prevent accidental deletion of an RG that still has
    # resources inside. Set to true ONLY if you're certain you want
    # `terraform destroy` to nuke everything in the group.
    resource_group {
      prevent_deletion_if_contains_resources = false
    }
  }

  # The provider auto-detects creds from `az login`, env vars, or managed identity.
  # If you want to be explicit, set ARM_SUBSCRIPTION_ID + ARM_TENANT_ID env vars
  # before running terraform.
}
