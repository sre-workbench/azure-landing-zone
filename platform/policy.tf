# Guardrails, made only of policies that Microsoft maintains (checked 2026-12-23).
locals {
  builtin = "/providers/Microsoft.Authorization/policyDefinitions"

  guardrails = {
    allowed-region = {
      id         = "${local.builtin}/e56962a6-4747-49cd-b67b-bf8b01975c4c"
      parameters = { listOfAllowedLocations = { value = [var.location] } }
    }
    no-public-ip = {
      id         = "${local.builtin}/6c112d4e-5bc7-47ae-a041-ea2d9dccd749"
      parameters = { listOfResourceTypesNotAllowed = { value = ["Microsoft.Network/publicIPAddresses"] } }
    }
    private-postgresql = {
      id         = "${local.builtin}/5e1de0e3-42cb-4ebc-a86d-61d0c619ca48"
      parameters = { effect = { value = "Deny" } }
    }
    private-storage = {
      id         = "${local.builtin}/4fa4b6c0-31ca-4c0d-b10d-24b96f62a751"
      parameters = { effect = { value = "Deny" } }
    }
    tag-env = {
      id         = "${local.builtin}/871b6d14-10aa-478d-b590-94f262ecfa99"
      parameters = { tagName = { value = "env" } }
    }
    tag-owner = {
      id         = "${local.builtin}/871b6d14-10aa-478d-b590-94f262ecfa99"
      parameters = { tagName = { value = "owner" } }
    }
  }
}

resource "azurerm_management_group_policy_set_definition" "guardrails" {
  name                = "lz-guardrails"
  display_name        = "Landing zone guardrails"
  description         = "One region, no public addresses, private data services, required tags."
  policy_type         = "Custom"
  management_group_id = azurerm_management_group.lab.id

  dynamic "policy_definition_reference" {
    for_each = local.guardrails
    content {
      reference_id         = policy_definition_reference.key
      policy_definition_id = policy_definition_reference.value.id
      parameter_values     = jsonencode(policy_definition_reference.value.parameters)
    }
  }
}

# Whole subscription: report only. Other projects in it are measured, never blocked.
resource "azurerm_management_group_policy_assignment" "report" {
  name                 = "lz-guardrails-report"
  display_name         = "Landing zone guardrails (report only)"
  management_group_id  = azurerm_management_group.lab.id
  policy_definition_id = azurerm_management_group_policy_set_definition.guardrails.id
  enforce              = false
}

# Resource groups of the landing zone: enforced.
resource "azurerm_resource_group_policy_assignment" "enforce" {
  for_each             = azurerm_resource_group.zone
  name                 = "lz-guardrails"
  display_name         = "Landing zone guardrails (enforced)"
  resource_group_id    = each.value.id
  policy_definition_id = azurerm_management_group_policy_set_definition.guardrails.id
  enforce              = true

  non_compliance_message {
    content = "Blocked by the landing zone guardrails, see docs/guardrails.md."
  }

  # The definition can only be used here once the subscription sits below the management group.
  depends_on = [azurerm_management_group_subscription_association.this]
}
