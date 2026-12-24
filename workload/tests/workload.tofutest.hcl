# Runs without Azure: the provider is replaced by a mock.
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = { tenant_id = "00000000-0000-0000-0000-000000000000" }
  }
  mock_data "azurerm_virtual_network" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/mock/providers/Microsoft.Network/virtualNetworks/mock" }
  }
  mock_data "azurerm_subnet" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/mock/providers/Microsoft.Network/virtualNetworks/mock/subnets/mock" }
  }
  mock_resource "azurerm_log_analytics_workspace" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/mock/providers/Microsoft.OperationalInsights/workspaces/mock" }
  }
  mock_resource "azurerm_private_dns_zone" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/mock/providers/Microsoft.Network/privateDnsZones/mock.postgres.database.azure.com" }
  }
  mock_resource "azurerm_postgresql_flexible_server" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/mock/providers/Microsoft.DBforPostgreSQL/flexibleServers/mock" }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/mock/providers/Microsoft.ManagedIdentity/userAssignedIdentities/mock"
      principal_id = "00000000-0000-0000-0000-000000000000"
      client_id    = "00000000-0000-0000-0000-000000000000"
    }
  }
  mock_resource "azurerm_container_app_environment" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/mock/providers/Microsoft.App/managedEnvironments/mock" }
  }
}

variables {
  subscription_id = "00000000-0000-0000-0000-000000000000"
  state_vault_uri = "https://example.vault.azure.net"
  image           = "ghcr.io/example/incident-register@sha256:0000000000000000000000000000000000000000000000000000000000000000"
  allowed_address = "192.0.2.1"
}

run "safe" {
  assert {
    condition     = !azurerm_postgresql_flexible_server.this.public_network_access_enabled && azurerm_postgresql_flexible_server.this.delegated_subnet_id != null
    error_message = "The database must only live in the private network."
  }

  assert {
    condition     = !azurerm_postgresql_flexible_server.this.authentication[0].password_auth_enabled
    error_message = "The database must not accept passwords."
  }

  assert {
    condition     = [for r in azurerm_container_app.register.ingress[0].ip_security_restriction : "${r.action} ${r.ip_address_range}"] == ["Allow 192.0.2.1/32"]
    error_message = "Only one address may open the app."
  }

  assert {
    condition     = !azurerm_container_app.register.ingress[0].allow_insecure_connections
    error_message = "The app must refuse plain HTTP."
  }

  assert {
    condition     = length(azurerm_container_app.register.secret) == 0 && alltrue([for e in azurerm_container_app.register.template[0].container[0].env : !strcontains(lower(e.name), "password")])
    error_message = "The app must not hold any secret."
  }

  assert {
    condition     = startswith(azurerm_postgresql_flexible_server.this.sku_name, "GP_Standard_D2") && azurerm_container_app.register.template[0].max_replicas == 1
    error_message = "The lab must stay at the smallest size."
  }
}

run "large_database_is_refused" {
  command = plan

  variables {
    database_size = "GP_Standard_D16ds_v5"
  }

  expect_failures = [var.database_size]
}

run "tag_is_refused" {
  command = plan

  variables {
    image = "ghcr.io/example/incident-register:latest"
  }

  expect_failures = [var.image]
}
