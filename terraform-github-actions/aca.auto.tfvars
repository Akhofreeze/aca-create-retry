# Target of the ACA environment (not secret). Read by Terraform automatically and by the workflows.
# Keep one simple `name = "value"` per line: the workflow reads environment_name with sed.
resource_group_name = "rg-aca"
environment_name    = "my-env"
location            = "germanywestcentral"
vnet_mode           = "Managed"
