locals {
  tags = {
    env        = "lab"
    owner      = "platform"
    project    = "azure-landing-zone"
    managed_by = "opentofu"
    deployment = "github-actions"
  }

  subnets = {
    shared     = { vnet = "hub", range = cidrsubnet(var.ranges.hub, 2, 0), delegate = null, endpoints = null }
    apps       = { vnet = "app", range = cidrsubnet(var.ranges.app, 2, 0), delegate = "Microsoft.App/environments", endpoints = null }
    postgresql = { vnet = "data", range = cidrsubnet(var.ranges.data, 3, 0), delegate = "Microsoft.DBforPostgreSQL/flexibleServers", endpoints = ["Microsoft.Storage"] }
  }

  # Without a firewall in the hub, spokes cannot reach each other through it.
  # So app and data have their own direct link, limited to the database port by the rules below.
  links = {
    hub-app  = ["hub", "app"]
    app-hub  = ["app", "hub"]
    hub-data = ["hub", "data"]
    data-hub = ["data", "hub"]
    app-data = ["app", "data"]
    data-app = ["data", "app"]
  }

  # Allowed traffic: direction, protocol, source, destination, ports. Everything else is refused below.
  allow = {
    shared = {}
    apps = {
      in-self          = ["Inbound", "*", local.subnets.apps.range, local.subnets.apps.range, ["*"]]
      in-load-balancer = ["Inbound", "Tcp", "AzureLoadBalancer", local.subnets.apps.range, ["30000-32767"]]
      out-self         = ["Outbound", "*", local.subnets.apps.range, local.subnets.apps.range, ["*"]]
      out-database     = ["Outbound", "Tcp", local.subnets.apps.range, local.subnets.postgresql.range, ["5432"]]
      out-https        = ["Outbound", "Tcp", local.subnets.apps.range, "Internet", ["443"]]
    }
    postgresql = {
      in-self     = ["Inbound", "Tcp", local.subnets.postgresql.range, local.subnets.postgresql.range, ["5432", "6432"]]
      in-apps     = ["Inbound", "Tcp", local.subnets.apps.range, local.subnets.postgresql.range, ["5432"]]
      out-self    = ["Outbound", "Tcp", local.subnets.postgresql.range, local.subnets.postgresql.range, ["5432", "6432"]]
      out-storage = ["Outbound", "Tcp", local.subnets.postgresql.range, "Storage", ["443"]]
      out-entra   = ["Outbound", "Tcp", local.subnets.postgresql.range, "AzureActiveDirectory", ["443"]]
    }
  }
}

data "azurerm_resource_group" "network" {
  name = "rg-lz-network"
}

resource "azurerm_virtual_network" "this" {
  for_each            = var.ranges
  name                = "vnet-lz-${each.key}"
  location            = var.location
  resource_group_name = data.azurerm_resource_group.network.name
  address_space       = [each.value]
  tags                = local.tags
}

resource "azurerm_virtual_network_peering" "this" {
  for_each                  = local.links
  name                      = "to-${each.value[1]}"
  resource_group_name       = data.azurerm_resource_group.network.name
  virtual_network_name      = azurerm_virtual_network.this[each.value[0]].name
  remote_virtual_network_id = azurerm_virtual_network.this[each.value[1]].id
}

resource "azurerm_network_security_group" "this" {
  for_each            = local.subnets
  name                = "nsg-lz-${each.key}"
  location            = var.location
  resource_group_name = data.azurerm_resource_group.network.name
  tags                = local.tags

  dynamic "security_rule" {
    for_each = { for i, k in keys(local.allow[each.key]) : k => i }
    content {
      name                       = security_rule.key
      priority                   = 200 + 10 * security_rule.value
      access                     = "Allow"
      direction                  = local.allow[each.key][security_rule.key][0]
      protocol                   = local.allow[each.key][security_rule.key][1]
      source_port_range          = "*"
      source_address_prefix      = local.allow[each.key][security_rule.key][2]
      destination_address_prefix = local.allow[each.key][security_rule.key][3]
      # Azure accepts "*" only as a single value, not inside a list.
      destination_port_range  = contains(local.allow[each.key][security_rule.key][4], "*") ? "*" : null
      destination_port_ranges = contains(local.allow[each.key][security_rule.key][4], "*") ? null : local.allow[each.key][security_rule.key][4]
    }
  }

  # Last word in both directions. Azure's own default would allow all traffic between the linked networks.
  dynamic "security_rule" {
    for_each = toset(["Inbound", "Outbound"])
    content {
      name                       = "deny-other-${lower(security_rule.key)}"
      priority                   = 4000
      access                     = "Deny"
      direction                  = security_rule.key
      protocol                   = "*"
      source_port_range          = "*"
      destination_port_range     = "*"
      source_address_prefix      = "*"
      destination_address_prefix = "*"
    }
  }
}

resource "azurerm_subnet" "this" {
  for_each                        = local.subnets
  name                            = "snet-${each.key}"
  resource_group_name             = data.azurerm_resource_group.network.name
  virtual_network_name            = azurerm_virtual_network.this[each.value.vnet].name
  address_prefixes                = [each.value.range]
  default_outbound_access_enabled = false

  dynamic "service_endpoint" {
    for_each = each.value.endpoints == null ? [] : each.value.endpoints
    content {
      service = service_endpoint.value
    }
  }

  dynamic "delegation" {
    for_each = each.value.delegate == null ? [] : [each.value.delegate]
    content {
      name = "service"
      service_delegation {
        name    = delegation.value
        actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
      }
    }
  }
}

resource "azurerm_subnet_network_security_group_association" "this" {
  for_each                  = local.subnets
  subnet_id                 = azurerm_subnet.this[each.key].id
  network_security_group_id = azurerm_network_security_group.this[each.key].id
}
