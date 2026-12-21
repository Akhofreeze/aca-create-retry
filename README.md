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
| `.github/workflows/simulate-retry.yml` | **Test only**: simulated retry (4 failures, then success), no Azure |

## Simulation workflow (test only)

`.github/workflows/simulate-retry.yml` is a **simulation, not part of the real process**.
It uses no Azure and no Terraform, only `echo` and exit codes: attempts 1-4 fail (`exit 1`,
red run), attempt 5 succeeds (`exit 0`, green run). After a failure it re-dispatches itself
with the next attempt number.

Use it to check the retry behavior and pipeline statuses before touching Azure:
Actions > "Simulate retry" > Run workflow (inputs: `attempt`, `succeed_at`).
It only runs when started manually, and can be deleted once you no longer need it.

## License

[MIT](LICENSE)
