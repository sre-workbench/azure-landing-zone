# Runs without Azure: the provider is replaced by a mock.
mock_provider "azurerm" {
  mock_resource "azurerm_virtual_network" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/mock/providers/Microsoft.Network/virtualNetworks/mock" }
  }
  mock_resource "azurerm_subnet" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/mock/providers/Microsoft.Network/virtualNetworks/mock/subnets/mock" }
  }
  mock_resource "azurerm_network_security_group" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/mock/providers/Microsoft.Network/networkSecurityGroups/mock" }
  }
}

variables {
  subscription_id = "00000000-0000-0000-0000-000000000000"
  state_vault_uri = "https://example.vault.azure.net"
}

run "traffic" {
  assert {
    condition     = alltrue([for g in azurerm_network_security_group.this : alltrue([for r in g.security_rule : !contains(coalesce(r.destination_port_ranges, []), "*")])])
    error_message = "Azure refuses * inside a list of ports."
  }

  assert {
    condition     = alltrue([for g in azurerm_network_security_group.this : length([for r in g.security_rule : r if r.access == "Deny" && r.priority == 4000]) == 2])
    error_message = "Every network must end with a refusal in both directions."
  }

  assert {
    condition     = alltrue([for g in azurerm_network_security_group.this : alltrue([for r in g.security_rule : !(r.access == "Allow" && r.direction == "Inbound" && contains(["*", "Internet", "VirtualNetwork"], r.source_address_prefix))])])
    error_message = "No inbound rule may allow the internet or all networks."
  }

  assert {
    condition     = alltrue([for r in azurerm_network_security_group.this["postgresql"].security_rule : r.name != "in-apps" || toset(r.destination_port_ranges) == toset(["5432"])])
    error_message = "The app network may only reach the database port."
  }

  assert {
    condition     = length(azurerm_subnet_network_security_group_association.this) == length(azurerm_subnet.this)
    error_message = "Every subnet needs traffic rules."
  }

  assert {
    condition     = alltrue([for s in azurerm_subnet.this : s.default_outbound_access_enabled == false])
    error_message = "Subnets must not get Azure's default way out."
  }
}
