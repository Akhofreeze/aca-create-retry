#!/usr/bin/env bash
# Creates the Storage Account used for Terraform remote state and prints the
# GitHub repo variables to set. Run once after `az login`.
# Usage: ./bootstrap-state.sh <resource-group> <storage-account-name> [location]
set -euo pipefail

RG="${1:?resource group}"
SA="${2:?storage account name (globally unique, 3-24 lowercase alphanumerics)}"
LOC="${3:-germanywestcentral}"

# The provider is configured with resource_provider_registrations = "none".
az provider register --namespace Microsoft.App --wait
az provider register --namespace Microsoft.Network --wait

az group create -n "$RG" -l "$LOC" -o none
az storage account create -n "$SA" -g "$RG" -l "$LOC" --sku Standard_LRS \
  --min-tls-version TLS1_2 --allow-blob-public-access false -o none
az storage container create -n tfstate --account-name "$SA" --auth-mode login -o none

echo "Set these GitHub repository variables:"
echo "  TF_STATE_RG=$RG"
echo "  TF_STATE_STORAGE=$SA"
echo "Grant the OIDC app 'Storage Blob Data Contributor' on the storage account."
