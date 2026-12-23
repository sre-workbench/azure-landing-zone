locals {
  # One resource group per role. They are free and stay between sessions; what runs inside is temporary.
  zones = toset(["network", "app", "data", "monitor"])

  tags = {
    env        = "lab"
    owner      = "platform"
    project    = "azure-landing-zone"
    managed_by = "opentofu"
  }
}

# ---- Management groups ----
# lab > platform (shared services) and workloads (applications).
# A company would place several subscriptions here; this lab has one, under workloads.
resource "azurerm_management_group" "lab" {
  name         = "mg-lz"
  display_name = "Landing zone lab"
}

resource "azurerm_management_group" "platform" {
  name                       = "mg-lz-platform"
  display_name               = "Platform"
  parent_management_group_id = azurerm_management_group.lab.id
}

resource "azurerm_management_group" "workloads" {
  name                       = "mg-lz-workloads"
  display_name               = "Workloads"
  parent_management_group_id = azurerm_management_group.lab.id
}

resource "azurerm_management_group_subscription_association" "this" {
  management_group_id = azurerm_management_group.workloads.id
  subscription_id     = "/subscriptions/${var.subscription_id}"
}

# ---- Resource groups ----
resource "azurerm_resource_group" "zone" {
  for_each = local.zones
  name     = "rg-lz-${each.key}"
  location = var.location
  tags     = local.tags
}

# ---- Budget ----
# Mails the subscription owners. A budget warns, it does not stop anything.
resource "azurerm_consumption_budget_subscription" "monthly" {
  name            = "budget-lz-monthly"
  subscription_id = "/subscriptions/${var.subscription_id}"
  amount          = var.monthly_budget
  time_grain      = "Monthly"

  time_period {
    start_date = var.budget_start
  }

  dynamic "notification" {
    for_each = { half = [50, "Actual"], most = [80, "Actual"], full = [100, "Forecasted"] }
    content {
      enabled        = true
      operator       = "GreaterThan"
      threshold      = notification.value[0]
      threshold_type = notification.value[1]
      contact_roles  = ["Owner"]
    }
  }
}
