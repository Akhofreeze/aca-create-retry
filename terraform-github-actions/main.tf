locals {
  custom = var.vnet_mode == "Custom"
}

resource "azurerm_resource_group" "this" {
  count    = var.create_resource_group ? 1 : 0
  name     = var.resource_group_name
  location = var.location
}

data "azurerm_resource_group" "existing" {
  count = var.create_resource_group ? 0 : 1
  name  = var.resource_group_name
}

locals {
  resource_group_name = var.create_resource_group ? azurerm_resource_group.this[0].name : data.azurerm_resource_group.existing[0].name
}

resource "azurerm_virtual_network" "this" {
  count               = local.custom ? 1 : 0
  name                = "${var.environment_name}-vnet"
  location            = var.location
  resource_group_name = local.resource_group_name
  address_space       = [var.vnet_address_space]
}

resource "azurerm_subnet" "infra" {
  count                = local.custom ? 1 : 0
  name                 = "aca-infra-subnet"
  resource_group_name  = local.resource_group_name
  virtual_network_name = azurerm_virtual_network.this[0].name
  address_prefixes     = [var.subnet_address_prefix]

  delegation {
    name = "aca"

    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

# This is the resource that can fail with capacity errors. A failed create leaves it
# tainted in state, so the next run destroys and recreates it.
resource "azurerm_container_app_environment" "this" {
  name                = var.environment_name
  location            = var.location
  resource_group_name = local.resource_group_name

  infrastructure_subnet_id       = local.custom ? azurerm_subnet.infra[0].id : null
  internal_load_balancer_enabled = local.custom ? var.internal_only : null

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }

  timeouts {
    create = "30m"
  }
}
