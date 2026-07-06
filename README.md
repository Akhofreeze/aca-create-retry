# aca-timed-create-retry

Reliably create an **Azure Container Apps (ACA) environment** in a
**capacity-constrained region** by retrying until it succeeds — optionally kicked off
at a scheduled time via the built-in **Windows Task Scheduler**.

## Why this exists

In busy regions (for example **Germany West Central** / `germanywestcentral`), creating
an ACA environment can fail intermittently with transient capacity / "crowding" errors.
Capacity often frees up off-peak. This tool wraps `az containerapp env create` in a
resilient retry loop so you can:

- Keep retrying automatically (`-MaxAttempts`, `-RetryDelaySeconds`) instead of babysitting the CLI.
- **Start the attempts at a chosen time** (e.g. 02:00) when the region is quieter, using Windows Task Scheduler — no extra software or services required.
- Choose how networking is provisioned: fully managed, an existing subnet, or a brand-new custom VNet.

Everything lives in a **single self-contained PowerShell script**, `Create-AcaEnvironment.ps1`.

## Requirements

- **Windows** with **Windows PowerShell 5.1** (built-in) or **PowerShell 7+**.
- **Azure CLI (`az`)** on `PATH`, signed in: `az login` then `az account set --subscription <id>`.
  - Token lifetime: the Azure CLI caches tokens per Windows user and refreshes them
    silently as long as `az` is used at least once every ~90 days. A login done today
    works for a task that runs tomorrow. Conditional Access / MFA policies can force
    earlier re-auth. For fully unattended long-lived automation, prefer a **service
    principal** or **managed identity** (see [Troubleshooting](#troubleshooting)).
- The **`containerapp`** CLI extension — installed automatically on first use if missing.
- Permissions to create the resource group, VNet, and Container Apps environment in the target subscription.

## Quickstart

```powershell
# Sign in (once)
az login
az account set --subscription "<your-subscription>"

# 1) Run now — fully managed VNet, retry up to 20 times, 5 minutes apart
.\Create-AcaEnvironment.ps1 -ResourceGroup rg-aca -EnvironmentName my-env `
    -Location germanywestcentral -MaxAttempts 20 -RetryDelaySeconds 300

# 2) Run now — create a brand-new custom VNet (and the resource group)
.\Create-AcaEnvironment.ps1 -ResourceGroup rg-aca -EnvironmentName my-env `
    -Location germanywestcentral -VnetMode Custom -CreateResourceGroup

# 3) Schedule it — start tonight at 02:00, run whether or not you are logged on
.\Create-AcaEnvironment.ps1 -ResourceGroup rg-aca -EnvironmentName my-env `
    -Location germanywestcentral -MaxAttempts 30 -RetryDelaySeconds 600 `
    -RegisterScheduledTask -StartTime '2026-07-07 02:00' -RunWhetherLoggedOn
```

> If you get an execution-policy error, run the script with:
> `powershell -ExecutionPolicy Bypass -File .\Create-AcaEnvironment.ps1 ...`

## Parameters

| Parameter | Description | Default |
|---|---|---|
| `-ResourceGroup` *(required)* | Target resource group | — |
| `-EnvironmentName` *(required)* | Name of the ACA environment | — |
| `-Location` | Azure region (e.g. `germanywestcentral`, `swedencentral`) | `germanywestcentral` |
| `-VnetMode` | `Managed`, `Existing`, or `Custom` | `Managed` |
| `-InfrastructureSubnetResourceId` | Existing subnet resource ID (required for `Existing`) | — |
| `-VnetName` | VNet name for `Custom` mode | `<EnvironmentName>-vnet` |
| `-SubnetName` | Subnet name for `Custom` mode | `aca-infra-subnet` |
| `-VnetAddressPrefix` | VNet CIDR for `Custom` mode | `10.0.0.0/16` |
| `-SubnetAddressPrefix` | Subnet CIDR for `Custom` mode | `10.0.0.0/23` |
| `-InternalOnly` | No public inbound (requires a VNet) | off |
| `-CreateResourceGroup` | Create the resource group if it doesn't exist | off |
| `-MaxAttempts` | Maximum create attempts | `10` |
| `-RetryDelaySeconds` | Delay between attempts | `300` |
| `-LogFile` | Log file path | `.\logs\<env>-<timestamp>.log` |
| `-RegisterScheduledTask` | Register a scheduled task instead of running now | off |
| `-StartTime` | When the scheduled task starts (with `-RegisterScheduledTask`) | — |
| `-TaskName` | Scheduled task name | `ACA-Create-<env>` |
| `-RunWhetherLoggedOn` | Run even if the user is logged off (S4U, no stored password) | off |

### VNet modes

- **Managed** — ACA creates and manages the network. No VNet inputs needed.
- **Existing** — bring your own subnet via `-InfrastructureSubnetResourceId`. The subnet
  must be delegated to `Microsoft.App/environments`.
- **Custom** — the script creates a VNet + subnet, delegates the subnet to
  `Microsoft.App/environments`, then uses it. A `/23` subnet is used by default, which is
  valid for both workload-profile and consumption-only environments.

## How the script works

The script has **two modes**, selected by `-RegisterScheduledTask`:

- **Direct mode (default)** — runs the create + retry loop immediately.
- **Scheduling mode** (`-RegisterScheduledTask -StartTime '<when>'`) — creates nothing
  now; it registers a one-time Windows Task Scheduler task that re-invokes this same
  script with the same parameters at the given time, then exits.

Direct-mode flow:

1. **Preflight** — verifies `az` is present and signed in, ensures the `containerapp`
   extension, and (with `-CreateResourceGroup`) creates the resource group.
2. **Networking** — resolves the infrastructure subnet based on `-VnetMode`
   (creates/delegates a custom VNet if requested).
3. **Idempotency check** — if the environment already exists and is `Succeeded`, it exits `0` immediately.
4. **Retry loop** — calls `az containerapp env create` up to `-MaxAttempts` times, waiting
   `-RetryDelaySeconds` between tries. Because a transient CLI error can still leave the
   resource healthy, after each failure it re-checks `provisioningState` and treats
   `Succeeded` as done.
5. **Logging** — every run is timestamped to `.\logs\<env>-<timestamp>.log` (console + file).

### Scheduled task management

```powershell
Get-ScheduledTask   -TaskName 'ACA-Create-my-env'
Start-ScheduledTask -TaskName 'ACA-Create-my-env'          # run now to test
Unregister-ScheduledTask -TaskName 'ACA-Create-my-env' -Confirm:$false
```

`-RunWhetherLoggedOn` uses **S4U** logon (runs whether or not the user is signed in,
without storing a password). Without it, the task runs only while the user is logged on.

### Exit codes

| Code | Meaning |
|---|---|
| `0` | Environment created, or already existed and provisioned |
| `1` | Exhausted all attempts without success |
| `2` | Preflight failure (not signed in, missing RG, invalid inputs, etc.) |

## Cleanup

```powershell
# Delete just the environment
az containerapp env delete -n my-env -g rg-aca --yes

# Or delete the whole resource group (environment + custom VNet, etc.)
az group delete -n rg-aca --yes --no-wait
```

## Troubleshooting

- **"Not signed in to Azure" (exit 2)** — run `az login` and `az account set --subscription <id>`.
  For scheduled runs, the *same Windows user* that owns the task must have logged in.
- **Scheduled task doesn't run / auth fails while logged off** — the Azure CLI token cache
  is per-user. Use `-RunWhetherLoggedOn` and ensure that user has a valid `az login`, or
  switch to a service principal:
  `az login --service-principal -u <appId> -p <secret> --tenant <tenantId>`.
- **Execution policy error** — invoke via `powershell -ExecutionPolicy Bypass -File .\Create-AcaEnvironment.ps1 ...`.
- **Subnet too small / delegation errors** — the ACA infrastructure subnet must be
  delegated to `Microsoft.App/environments` and be at least `/27` (`/23` recommended).
  `Custom` mode handles this for you; for `Existing` mode make sure your subnet meets these requirements.
- **"InsufficientCapacity" / crowding errors** — this is exactly what the retry loop is
  for. Increase `-MaxAttempts` / `-RetryDelaySeconds`, or schedule the run off-peak with
  `-RegisterScheduledTask`.
- **See what happened** — read the per-run log under `.\logs\`; it contains every `az`
  command and its output.

## Files

| File | Purpose |
|---|---|
| `Create-AcaEnvironment.ps1` | The tool (create + retry + optional scheduling) |
| `README.md` | This document |
| `LICENSE` | MIT license |
| `.gitignore` | Excludes local run logs |

## License

[MIT](LICENSE)
