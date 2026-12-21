# Terraform + GitHub Actions sample

Same goal as `Create-AcaEnvironment.ps1`: create an ACA environment in a capacity-constrained
region by retrying, **without holding a runner while waiting**.

## How it works
- `create-aca-env.yml` does a **single** `terraform apply` (manual run, or called by the schedule).
- `create-aca-env-schedule.yml` has the cron (every 15 min, 00:00–05:59 UTC) and calls it.
  A capacity failure fails that run; the environment stays tainted in state and the next run recreates it.
- On success, the schedule workflow runs `gh workflow disable` **on itself**: the cron stops,
  manual runs of `create-aca-env.yml` stay available.
- State lives in an Azure Storage backend, so each run sees what earlier runs created.
- `concurrency` prevents overlapping applies.

## Layout
- `.github/workflows/create-aca-env.yml` — apply logic (`workflow_dispatch` + `workflow_call`).
- `.github/workflows/create-aca-env-schedule.yml` — cron + self-disable.
- `terraform-github-actions/` — Terraform (`versions.tf`, `variables.tf`, `main.tf`, `outputs.tf`),
  `aca.auto.tfvars` (the target, edit this), `bootstrap-state.sh`.

Terraform variables: `resource_group_name`, `environment_name`, `location`,
`create_resource_group`, `vnet_mode` (`Managed`/`Custom`), `internal_only`,
`vnet_address_space`, `subnet_address_prefix`.

## Setup
1. Run `./terraform-github-actions/bootstrap-state.sh rg-tfstate <uniquestorage>` after `az login`.
   It registers `Microsoft.App`/`Microsoft.Network` and creates the state storage.
2. Create an Entra app registration with a federated credential for this repo
   (subject `repo:<owner>/<repo>:ref:refs/heads/main`). Give it:
   - Contributor on the subscription (or on the target resource group, with `create_resource_group=false`);
   - Storage Blob Data Contributor on the state storage account.
3. Repo secrets: `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`.
4. Repo variables: `TF_STATE_RG`, `TF_STATE_STORAGE`.
5. Edit `terraform-github-actions/aca.auto.tfvars` and push to the default branch.

## Running
- **Retry overnight:** nothing to do, the cron starts on its own. Watch the Actions tab.
- **One attempt now:** Actions > "Create ACA environment" > Run workflow.
- **New cycle (new environment):** edit `aca.auto.tfvars`, push, then
  `gh workflow enable create-aca-env-schedule.yml`. Each environment has its own state key
  (`<environment_name>.tfstate`).

## Local run
```bash
az login
export ARM_SUBSCRIPTION_ID=<id>
cd terraform-github-actions
terraform init -backend-config="resource_group_name=rg-tfstate" \
  -backend-config="storage_account_name=<sa>" -backend-config="container_name=tfstate" \
  -backend-config="key=my-env.tfstate" -backend-config="use_azuread_auth=true"
terraform apply
```

## Limits
- GitHub cron is UTC, may be delayed several minutes, and scheduled workflows are
  disabled after 60 days without repo activity.
- Only `Managed` and `Custom` VNet modes; no existing-subnet mode.
- `environment_name` in `aca.auto.tfvars` must stay a simple `name = "value"` line (read with sed).
- Validated with `terraform fmt`, `terraform validate` and a YAML parse; not run against a real
  Azure subscription or on GitHub.
