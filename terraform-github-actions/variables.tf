variable "resource_group_name" {
  description = "Resource group that holds the ACA environment."
  type        = string
}

variable "environment_name" {
  description = "Name of the ACA environment."
  type        = string
}

variable "location" {
  description = "Azure region."
  type        = string
  default     = "germanywestcentral"
}

variable "create_resource_group" {
  description = "Create the resource group. Set to false to use an existing one."
  type        = bool
  default     = true
}

variable "vnet_mode" {
  description = "Managed = ACA-managed networking. Custom = create a VNet and a delegated subnet."
  type        = string
  default     = "Managed"

  validation {
    condition     = contains(["Managed", "Custom"], var.vnet_mode)
    error_message = "vnet_mode must be \"Managed\" or \"Custom\"."
  }
}

variable "internal_only" {
  description = "No public inbound. Requires vnet_mode = Custom."
  type        = bool
  default     = false

  validation {
    condition     = !var.internal_only || var.vnet_mode == "Custom"
    error_message = "internal_only requires vnet_mode = \"Custom\"."
  }
}

variable "vnet_address_space" {
  description = "VNet CIDR (Custom mode)."
  type        = string
  default     = "10.0.0.0/16"
}

variable "subnet_address_prefix" {
  description = "Infrastructure subnet CIDR (Custom mode). /23 works for workload-profile environments."
  type        = string
  default     = "10.0.0.0/23"
}
