data "azurerm_client_config" "current" {}

data "azurerm_resource_group" "network" {
  name = "rg-lz-network"
}

data "azurerm_role_definition" "state" {
  for_each = { plan = "Storage Blob Data Reader", apply = "Storage Blob Data Contributor" }
  name     = each.value

  lifecycle {
    postcondition {
      condition     = length(self.permissions) == 1 && length(self.permissions[0].data_actions) > 0 && length(setsubtract(self.permissions[0].data_actions, local.actions)) == 0
      error_message = "This role can do more with files than the condition knows. Extend the condition first."
    }
  }
}

locals {
  tags = {
    env        = "lab"
    owner      = "platform"
    project    = "azure-landing-zone"
    managed_by = "opentofu"
  }

  repo        = "repo:${var.repository.owner}@${var.repository.owner_id}/${var.repository.name}@${var.repository.id}"
  environment = "azure-network"

  # Two identities. The one that looks can never change anything. The one that changes can only sign in
  # from the GitHub environment, and GitHub only opens that after approval.
  who = {
    plan = {
      subject = "${local.repo}:ref:refs/heads/main"
      network = "Reader"
    }
    apply = {
      subject = "${local.repo}:environment:${local.environment}"
      network = "Network Contributor"
    }
  }

  state_scope = "/subscriptions/${var.subscription_id}/resourceGroups/${var.state_group}/providers"
  container   = "${local.state_scope}/Microsoft.Storage/storageAccounts/${var.state_account}/blobServices/default/containers/${var.state_container}"
  vault_name  = split(".", trimprefix(var.state_vault_uri, "https://"))[0]
  key         = "${local.state_scope}/Microsoft.KeyVault/vaults/${local.vault_name}/keys/${var.state_vault_key}"

  # The container also holds the state of other parts and projects. This condition leaves one file.
  # Azure only accepts actions that the role has, so they are taken from the role as it is in Azure.
  blobs   = "Microsoft.Storage/storageAccounts/blobServices/containers/blobs"
  actions = [for a in ["read", "write", "add/action", "delete", "move/action"] : "${local.blobs}/${a}"]
  limits = { for k, role in data.azurerm_role_definition.state : k => [
    for a in local.actions : endswith(a, "/read") ? "!(ActionMatches{'${a}'} AND NOT SubOperationMatches{'Blob.List'})" : "!(ActionMatches{'${a}'})"
    if contains(role.permissions[0].data_actions, a)
  ] }
  only_network_state = { for k, l in local.limits : k =>
    "((${join(" AND ", l)}) OR (@Resource[${local.blobs}:path] StringEquals 'azure-landing-zone/network.tfstate'))"
  }
}

resource "azurerm_resource_group" "pipeline" {
  name     = "rg-lz-pipeline"
  location = var.location
  tags     = local.tags
}

resource "azurerm_user_assigned_identity" "this" {
  for_each            = local.who
  name                = "id-lz-pipeline-${each.key}"
  location            = var.location
  resource_group_name = azurerm_resource_group.pipeline.name
  tags                = local.tags
}

# The trust in GitHub. There is no password: GitHub proves for each run which repository and which place it comes from.
resource "azurerm_federated_identity_credential" "github" {
  for_each                  = var.enabled ? local.who : {}
  name                      = "github-${each.key}"
  user_assigned_identity_id = azurerm_user_assigned_identity.this[each.key].id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = "https://token.actions.githubusercontent.com"
  subject                   = each.value.subject
}

# The same trust for Azure DevOps, only while scripts/devops.sh has it switched on. Normally there is none.
resource "azurerm_federated_identity_credential" "devops" {
  for_each                  = var.enabled ? var.devops : {}
  name                      = "devops-${each.key}"
  user_assigned_identity_id = azurerm_user_assigned_identity.this[each.key].id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = each.value.issuer
  subject                   = each.value.subject
}

resource "azurerm_role_assignment" "network" {
  for_each             = local.who
  scope                = data.azurerm_resource_group.network.id
  role_definition_name = each.value.network
  principal_id         = azurerm_user_assigned_identity.this[each.key].principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "state" {
  for_each             = local.who
  scope                = local.container
  role_definition_name = data.azurerm_role_definition.state[each.key].name
  principal_id         = azurerm_user_assigned_identity.this[each.key].principal_id
  principal_type       = "ServicePrincipal"
  condition_version    = "2.0"
  condition            = local.only_network_state[each.key]
}

# Use the key to read the encrypted state and plan. Not change, delete or export it.
resource "azurerm_role_assignment" "key" {
  for_each             = local.who
  scope                = local.key
  role_definition_name = "Key Vault Crypto User"
  principal_id         = azurerm_user_assigned_identity.this[each.key].principal_id
  principal_type       = "ServicePrincipal"
}
