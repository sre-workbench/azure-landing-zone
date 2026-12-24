data "azurerm_client_config" "current" {}

data "azurerm_resource_group" "zone" {
  for_each = toset(["app", "data", "monitor"])
  name     = "rg-lz-${each.key}"
}

data "azurerm_virtual_network" "this" {
  for_each            = toset(["app", "data"])
  name                = "vnet-lz-${each.key}"
  resource_group_name = "rg-lz-network"
}

data "azurerm_subnet" "this" {
  for_each             = { apps = "app", postgresql = "data" }
  name                 = "snet-${each.key}"
  virtual_network_name = data.azurerm_virtual_network.this[each.value].name
  resource_group_name  = "rg-lz-network"
}

locals {
  tags = {
    env        = "lab"
    owner      = "platform"
    project    = "azure-landing-zone"
    managed_by = "opentofu"
  }

  # Server names are unique in all of Azure. This part is always the same for one subscription, and says nothing about it.
  suffix = nonsensitive(substr(sha256("azure-landing-zone/${var.subscription_id}"), 0, 8))
}

# ---- Logs ----
resource "azurerm_log_analytics_workspace" "this" {
  name                         = "log-lz"
  location                     = var.location
  resource_group_name          = data.azurerm_resource_group.zone["monitor"].name
  sku                          = "PerGB2018"
  retention_in_days            = 30
  daily_quota_gb               = 0.5
  local_authentication_enabled = false
  tags                         = local.tags
}

# ---- Database ----
resource "azurerm_private_dns_zone" "postgresql" {
  name                = "lz.private.postgres.database.azure.com"
  resource_group_name = data.azurerm_resource_group.zone["data"].name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "postgresql" {
  for_each             = data.azurerm_virtual_network.this
  name                 = "to-${each.key}"
  private_dns_zone_id  = azurerm_private_dns_zone.postgresql.id
  virtual_network_id   = each.value.id
  registration_enabled = false
  tags                 = local.tags
}

# This lab is removed after each session, so nothing here blocks a removal.
# tflint-ignore: azurerm_resources_missing_prevent_destroy
resource "azurerm_postgresql_flexible_server" "this" {
  #checkov:skip=CKV_AZURE_136:Lab data. A second region would double the backup cost
  #checkov:skip=CKV2_AZURE_57:The server lives inside the private network, which excludes private endpoints
  name                          = "psql-lz-${local.suffix}"
  location                      = var.location
  resource_group_name           = data.azurerm_resource_group.zone["data"].name
  version                       = "18"
  sku_name                      = var.database_size
  storage_mb                    = 32768
  auto_grow_enabled             = false
  backup_retention_days         = 7
  delegated_subnet_id           = data.azurerm_subnet.this["postgresql"].id
  private_dns_zone_id           = azurerm_private_dns_zone.postgresql.id
  public_network_access_enabled = false
  tags                          = local.tags

  # There is no database password at all.
  authentication {
    active_directory_auth_enabled = true
    password_auth_enabled         = false
    tenant_id                     = data.azurerm_client_config.current.tenant_id
  }

  lifecycle {
    ignore_changes = [zone] # chosen by Azure
  }

  depends_on = [azurerm_private_dns_zone_virtual_network_link.postgresql]
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy
resource "azurerm_postgresql_flexible_server_database" "register" {
  name      = "register"
  server_id = azurerm_postgresql_flexible_server.this.id
  charset   = "UTF8"
  collation = "en_US.utf8"

  # One change to the server at a time.
  depends_on = [azurerm_postgresql_flexible_server_active_directory_administrator.register]
}

# ---- App ----
resource "azurerm_user_assigned_identity" "register" {
  name                = "id-lz-register"
  location            = var.location
  resource_group_name = data.azurerm_resource_group.zone["app"].name
  tags                = local.tags
}

# The app creates its own table, so it signs in as administrator of this small server.
# With more than one app, each would get its own limited role instead.
resource "azurerm_postgresql_flexible_server_active_directory_administrator" "register" {
  server_name         = azurerm_postgresql_flexible_server.this.name
  resource_group_name = data.azurerm_resource_group.zone["data"].name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  object_id           = azurerm_user_assigned_identity.register.principal_id
  principal_name      = azurerm_user_assigned_identity.register.name
  principal_type      = "ServicePrincipal"
}

resource "azurerm_container_app_environment" "this" {
  name                               = "cae-lz"
  location                           = var.location
  resource_group_name                = data.azurerm_resource_group.zone["app"].name
  infrastructure_subnet_id           = data.azurerm_subnet.this["apps"].id
  infrastructure_resource_group_name = "me-lz-app"
  internal_load_balancer_enabled     = false
  zone_redundancy_enabled            = false
  logs_destination                   = "azure-monitor"
  tags                               = local.tags

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }
}

resource "azurerm_monitor_diagnostic_setting" "apps" {
  name                       = "to-log-lz"
  target_resource_id         = azurerm_container_app_environment.this.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category = "ContainerAppConsoleLogs"
  }

  enabled_log {
    category = "ContainerAppSystemLogs"
  }

  lifecycle {
    ignore_changes = [log_analytics_destination_type] # filled in by Azure
  }
}

resource "azurerm_container_app" "register" {
  name                         = "ca-register"
  resource_group_name          = data.azurerm_resource_group.zone["app"].name
  container_app_environment_id = azurerm_container_app_environment.this.id
  workload_profile_name        = "Consumption"
  revision_mode                = "Single"
  tags                         = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.register.id]
  }

  ingress {
    external_enabled           = true
    allow_insecure_connections = false
    target_port                = 8000

    ip_security_restriction {
      name             = "only-my-address"
      action           = "Allow"
      ip_address_range = "${var.allowed_address}/32"
    }

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = 1
    max_replicas = 1

    container {
      name   = "register"
      image  = var.image
      cpu    = 0.25
      memory = "0.5Gi"

      dynamic "env" {
        for_each = {
          AZURE_CLIENT_ID = azurerm_user_assigned_identity.register.client_id
          PGHOST          = azurerm_postgresql_flexible_server.this.fqdn
          PGUSER          = azurerm_user_assigned_identity.register.name
          PGDATABASE      = azurerm_postgresql_flexible_server_database.register.name
          PGSSLMODE       = "verify-full"
          PGSSLROOTCERT   = "/etc/ssl/certs/ca-certificates.crt"
          CHECK_SECONDS   = "30"
        }
        content {
          name  = env.key
          value = env.value
        }
      }

      # Both look at the process, not at the database: then visitors see the app's own message when the database is down.
      liveness_probe {
        transport = "HTTP"
        port      = 8000
        path      = "/healthz"
      }

      readiness_probe {
        transport = "HTTP"
        port      = 8000
        path      = "/healthz"
      }
    }
  }

  depends_on = [azurerm_postgresql_flexible_server_active_directory_administrator.register]
}
