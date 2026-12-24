terraform {
  required_version = ">= 1.13.0, < 2.0.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "5.16.0"
    }
  }

  # Remote state in Azure Storage, reached with Entra ID only (no account keys).
  # The names are passed by the scripts, so they are not in this repository.
  backend "azurerm" {}

  # State and plan are also encrypted by OpenTofu, with a key that never leaves Azure Key Vault.
  encryption {
    key_provider "azure_vault" "main" {
      vault_uri      = var.state_vault_uri
      vault_key_name = var.state_vault_key
      key_length     = 32
      use_oidc       = var.in_pipeline # GitHub gives the pipeline a short-lived token
      use_cli        = !var.in_pipeline
    }

    method "aes_gcm" "main" {
      keys = key_provider.azure_vault.main
    }

    state {
      method   = method.aes_gcm.main
      enforced = true
    }

    plan {
      method   = method.aes_gcm.main
      enforced = true
    }
  }
}

provider "azurerm" {
  subscription_id = var.subscription_id
  features {}
}
