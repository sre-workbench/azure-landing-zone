# Runs without Azure: the provider is replaced by a mock.
mock_provider "azurerm" {
  mock_resource "azurerm_management_group" {
    defaults = { id = "/providers/Microsoft.Management/managementGroups/mock" }
  }
  mock_resource "azurerm_management_group_policy_set_definition" {
    defaults = { id = "/providers/Microsoft.Management/managementGroups/mock/providers/Microsoft.Authorization/policySetDefinitions/lz-guardrails" }
  }
  mock_resource "azurerm_resource_group" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/mock" }
  }
}

variables {
  subscription_id = "00000000-0000-0000-0000-000000000000"
  state_vault_uri = "https://example.vault.azure.net"
}

run "rules" {
  assert {
    condition     = azurerm_management_group_policy_assignment.report.enforce == false
    error_message = "The assignment for the whole subscription must only report, other projects would break."
  }

  assert {
    condition     = length(azurerm_resource_group_policy_assignment.enforce) == 4 && alltrue([for a in azurerm_resource_group_policy_assignment.enforce : a.enforce])
    error_message = "All four resource groups must be enforced."
  }

  assert {
    condition     = alltrue([for g in azurerm_resource_group.zone : startswith(g.name, "rg-lz-")])
    error_message = "Rules may only be enforced on resource groups of the landing zone."
  }

  assert {
    condition     = azurerm_consumption_budget_subscription.monthly.amount <= 20
    error_message = "The budget of the lab must stay small."
  }
}
