# aca-timed-create-retry

Reliably create an **Azure Container Apps (ACA) environment** in a **capacity-constrained
region** (for example `germanywestcentral`) with **Terraform** and **GitHub Actions**.

Capacity errors are transient, so a scheduled workflow retries one short `terraform apply`
per run until it succeeds, then disables itself. No runner is held while waiting.

See [terraform-github-actions/README.md](terraform-github-actions/README.md) for how it
works, the setup steps and the day-to-day process.

| Path | Purpose |
|---|---|
| `.github/workflows/create-aca-env.yml` | Single apply attempt (manual or called by the schedule) |
| `.github/workflows/create-aca-env-schedule.yml` | Cron retry driver, disables itself on success |
| `terraform-github-actions/` | Terraform code, target config (`aca.auto.tfvars`), state bootstrap script |

## License

[MIT](LICENSE)
