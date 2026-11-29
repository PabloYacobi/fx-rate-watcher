terraform {
  required_version = ">= 1.6"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "azurerm" {
  subscription_id = var.subscription_id

  # scripts/deploy.sh registers the needed resource providers; skip the provider's own attempt.
  resource_provider_registrations = "none"

  features {
    key_vault {
      purge_soft_delete_on_destroy = true # so destroy + redeploy does not collide with soft-deleted vaults
    }
  }
}
