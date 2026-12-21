terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  # Partial configuration: the workflow supplies the rest with -backend-config.
  backend "azurerm" {}
}

# Credentials and subscription come from ARM_* environment variables
# (OIDC in GitHub Actions, `az login` locally with ARM_SUBSCRIPTION_ID set).
provider "azurerm" {
  features {}
  resource_provider_registrations = "none"
}
