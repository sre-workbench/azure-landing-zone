# Runs without Azure: the provider is replaced by a mock.
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = { tenant_id = "00000000-0000-0000-0000-000000000000" }
  }
  mock_data "azurerm_resource_group" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-lz-network" }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/mock/providers/Microsoft.ManagedIdentity/userAssignedIdentities/mock"
      principal_id = "00000000-0000-0000-0000-000000000000"
      client_id    = "00000000-0000-0000-0000-000000000000"
    }
  }
}

override_data {
  target = data.azurerm_role_definition.state["plan"]
  values = {
    permissions = [{ actions = [], not_actions = [], not_data_actions = [], condition = "", condition_version = "", data_actions = ["Microsoft.Storage/storageAccounts/blobServices/containers/blobs/read"] }]
  }
}

override_data {
  target = data.azurerm_role_definition.state["apply"]
  values = {
    permissions = [{ actions = [], not_actions = [], not_data_actions = [], condition = "", condition_version = "", data_actions = [for a in ["delete", "read", "write", "move/action", "add/action"] : "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/${a}"] }]
  }
}

variables {
  subscription_id = "00000000-0000-0000-0000-000000000000"
  state_vault_uri = "https://example.vault.azure.net"
  state_group     = "rg-example"
  state_account   = "examplestate"
  state_container = "example"
  repository      = { owner = "example", owner_id = 1, name = "repo", id = 2 }
}

run "least_rights" {
  assert {
    condition     = azurerm_federated_identity_credential.github["apply"].subject == "repo:example@1/repo@2:environment:azure-network"
    error_message = "Changes must only be possible from the environment with approval."
  }

  assert {
    condition     = azurerm_federated_identity_credential.github["plan"].subject == "repo:example@1/repo@2:ref:refs/heads/main"
    error_message = "Plans must only be possible from the main branch."
  }

  assert {
    condition     = azurerm_role_assignment.network["plan"].role_definition_name == "Reader" && azurerm_role_assignment.state["plan"].role_definition_name == "Storage Blob Data Reader"
    error_message = "The plan identity must not be able to change anything."
  }

  assert {
    condition     = alltrue([for a in azurerm_role_assignment.network : endswith(a.scope, "/resourceGroups/rg-lz-network")])
    error_message = "The pipeline must only reach the network group."
  }

  assert {
    condition     = alltrue([for a in azurerm_role_assignment.state : strcontains(a.condition, "StringEquals 'azure-landing-zone/network.tfstate'")])
    error_message = "The pipeline must only reach its own state file."
  }

  assert {
    condition     = length(regexall("ActionMatches", azurerm_role_assignment.state["plan"].condition)) == 1 && strcontains(azurerm_role_assignment.state["plan"].condition, "blobs/read'")
    error_message = "Azure refuses a condition with actions that a role does not have."
  }

  assert {
    condition     = length(regexall("ActionMatches", azurerm_role_assignment.state["apply"].condition)) == 5
    error_message = "Every action of the writing role must be limited to its own state file."
  }

  assert {
    condition     = alltrue([for a in azurerm_role_assignment.key : endswith(a.scope, "/vaults/example/keys/tofu-state")])
    error_message = "The pipeline must only use the state key."
  }
}

run "switched_off" {
  variables {
    enabled = false
  }

  assert {
    condition     = length(azurerm_federated_identity_credential.github) == 0
    error_message = "Switched off, nothing in GitHub may sign in."
  }
}

run "no_devops_unless_asked" {
  assert {
    condition     = length(azurerm_federated_identity_credential.devops) == 0
    error_message = "Azure DevOps may only sign in while it is switched on."
  }
}

run "devops_switched_on" {
  variables {
    devops = {
      plan  = { issuer = "https://login.example/v2.0", subject = "connection-plan" }
      apply = { issuer = "https://login.example/v2.0", subject = "connection-apply" }
    }
  }

  assert {
    condition     = azurerm_federated_identity_credential.devops["plan"].subject == "connection-plan" && azurerm_federated_identity_credential.devops["apply"].subject == "connection-apply"
    error_message = "Each identity must trust its own service connection."
  }

  assert {
    condition     = length(azurerm_federated_identity_credential.github) == 2
    error_message = "The trust in GitHub must stay."
  }
}
