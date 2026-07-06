#Requires -Version 5.1
<#
.SYNOPSIS
    Creates an Azure Container Apps (ACA) environment, retrying until it succeeds
    or a maximum number of attempts is reached. Designed for capacity-constrained
    regions (e.g. Germany West Central) where creation can fail intermittently
    because of crowding / transient capacity errors.

    The same script can register itself in the built-in Windows Task Scheduler so
    the (re)try loop starts automatically at a chosen time.

.DESCRIPTION
    Only requirements on the machine:
      * Windows PowerShell 5.1 (built-in) or PowerShell 7+
      * Azure CLI (az) on PATH, already signed in (az login)
    The Container Apps CLI extension is installed automatically if missing.

    VNet options (-VnetMode):
      Managed   : Fully managed VNet. ACA creates and manages networking. (default)
      Existing  : Use an existing subnet. Requires -InfrastructureSubnetResourceId.
      Custom    : Create a new VNet + subnet (delegated to Microsoft.App/environments)
                  and use it. Configure with -VnetName/-SubnetName/-VnetAddressPrefix/
                  -SubnetAddressPrefix.

.EXAMPLE
    # Fully managed VNet, retry up to 20 times, 5 min apart
    .\Create-AcaEnvironment.ps1 -ResourceGroup rg-aca -EnvironmentName my-env `
        -Location germanywestcentral -MaxAttempts 20 -RetryDelaySeconds 300

.EXAMPLE
    # Create a new custom VNet
    .\Create-AcaEnvironment.ps1 -ResourceGroup rg-aca -EnvironmentName my-env `
        -Location germanywestcentral -VnetMode Custom -CreateResourceGroup

.EXAMPLE
    # Use an existing subnet
    .\Create-AcaEnvironment.ps1 -ResourceGroup rg-aca -EnvironmentName my-env `
        -VnetMode Existing -InfrastructureSubnetResourceId /subscriptions/.../subnets/infra

.EXAMPLE
    # Schedule it to start tomorrow at 02:00 (runs whether or not you are logged on)
    .\Create-AcaEnvironment.ps1 -ResourceGroup rg-aca -EnvironmentName my-env `
        -Location germanywestcentral -MaxAttempts 30 -RetryDelaySeconds 600 `
        -RegisterScheduledTask -StartTime '2026-07-07 02:00' -RunWhetherLoggedOn
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ResourceGroup,

    [Parameter(Mandatory = $true)]
    [string]$EnvironmentName,

    # Azure region. Germany West Central = germanywestcentral.
    [string]$Location = 'germanywestcentral',

    [ValidateSet('Managed', 'Existing', 'Custom')]
    [string]$VnetMode = 'Managed',

    # --- VnetMode = Existing ---
    [string]$InfrastructureSubnetResourceId,

    # --- VnetMode = Custom ---
    [string]$VnetName,
    [string]$SubnetName = 'aca-infra-subnet',
    [string]$VnetAddressPrefix = '10.0.0.0/16',
    # /23 is safe for both workload-profile and consumption-only environments.
    [string]$SubnetAddressPrefix = '10.0.0.0/23',

    # Make the environment internal-only (no public inbound). Requires a VNet.
    [switch]$InternalOnly,

    # Create the resource group if it does not already exist.
    [switch]$CreateResourceGroup,

    # --- Retry behaviour ---
    [ValidateRange(1, 1000)]
    [int]$MaxAttempts = 10,

    [ValidateRange(0, 86400)]
    [int]$RetryDelaySeconds = 300,

    # Where to write the run log. Defaults to .\logs\<env>-<timestamp>.log next to the script.
    [string]$LogFile,

    # --- Scheduling (register this script in Windows Task Scheduler) ---
    [switch]$RegisterScheduledTask,
    [datetime]$StartTime,
    [string]$TaskName,
    # If set, the task runs whether or not the user is logged on (S4U, no stored password).
    [switch]$RunWhetherLoggedOn
)

$ErrorActionPreference = 'Stop'
$scriptPath = $PSCommandPath

# --------------------------------------------------------------------------
# Logging
# --------------------------------------------------------------------------
if (-not $LogFile) {
    $logDir = Join-Path (Split-Path -Parent $scriptPath) 'logs'
    if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $LogFile = Join-Path $logDir ("{0}-{1}.log" -f $EnvironmentName, $stamp)
}

function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'OK')]
        [string]$Level = 'INFO'
    )
    $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    switch ($Level) {
        'ERROR' { Write-Host $line -ForegroundColor Red }
        'WARN'  { Write-Host $line -ForegroundColor Yellow }
        'OK'    { Write-Host $line -ForegroundColor Green }
        default { Write-Host $line }
    }
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 } catch { }
}

# --------------------------------------------------------------------------
# az helper: runs az, streams+logs output, returns exit code and text.
# --------------------------------------------------------------------------
function Invoke-Az {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)
    Write-Log ("az " + ($Arguments -join ' '))
    $output = & az @Arguments 2>&1
    $code = $LASTEXITCODE
    foreach ($o in $output) {
        $text = ($o | Out-String).TrimEnd()
        if ($text) { Add-Content -Path $LogFile -Value ("    " + $text) -Encoding UTF8 }
    }
    return [pscustomobject]@{
        ExitCode = $code
        Output   = ($output | Out-String)
    }
}

# ==========================================================================
# MODE 1: Register a scheduled task, then exit.
# ==========================================================================
if ($RegisterScheduledTask) {
    if (-not $StartTime) {
        throw "-StartTime is required when using -RegisterScheduledTask (e.g. -StartTime '2026-07-07 02:00')."
    }
    if (-not $TaskName) { $TaskName = "ACA-Create-$EnvironmentName" }

    # Rebuild the worker arguments from what the caller passed, dropping scheduling-only params.
    $skip = @('RegisterScheduledTask', 'StartTime', 'TaskName', 'RunWhetherLoggedOn')
    $argList = New-Object System.Collections.Generic.List[string]
    foreach ($kvp in $PSBoundParameters.GetEnumerator()) {
        if ($skip -contains $kvp.Key) { continue }
        $val = $kvp.Value
        if ($val -is [switch]) {
            if ($val.IsPresent) { $argList.Add("-$($kvp.Key)") }
        }
        else {
            $argList.Add("-$($kvp.Key)")
            $s = [string]$val
            if ($s -match '[\s"]') { $s = '"' + ($s -replace '"', '\"') + '"' }
            $argList.Add($s)
        }
    }
    $workerArgs = $argList -join ' '
    $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $actionArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`" $workerArgs"

    Write-Log "Registering scheduled task '$TaskName' to start at $StartTime"
    Write-Log "Action: $psExe $actionArgs"

    $action   = New-ScheduledTaskAction -Execute $psExe -Argument $actionArgs
    $trigger  = New-ScheduledTaskTrigger -Once -At $StartTime
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries `
                    -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)

    if ($RunWhetherLoggedOn) {
        # S4U: runs whether or not the user is logged on, without storing a password.
        $principal = New-ScheduledTaskPrincipal -UserId ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name) `
                        -LogonType S4U -RunLevel Limited
    }
    else {
        # Interactive: only runs while the user is logged on.
        $principal = New-ScheduledTaskPrincipal -UserId ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name) `
                        -LogonType Interactive -RunLevel Limited
    }

    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
        -Settings $settings -Principal $principal -Force | Out-Null

    Write-Log "Scheduled task '$TaskName' registered." 'OK'
    Write-Host ""
    Write-Host "Manage it with:" -ForegroundColor Cyan
    Write-Host "  Get-ScheduledTask -TaskName '$TaskName'"
    Write-Host "  Start-ScheduledTask -TaskName '$TaskName'   # run now to test"
    Write-Host "  Unregister-ScheduledTask -TaskName '$TaskName' -Confirm:`$false"
    exit 0
}

# ==========================================================================
# MODE 2: Do the retrying create.
# ==========================================================================
Write-Log "=== ACA environment create ==="
Write-Log "ResourceGroup=$ResourceGroup  Environment=$EnvironmentName  Location=$Location  VnetMode=$VnetMode"
Write-Log "MaxAttempts=$MaxAttempts  RetryDelaySeconds=$RetryDelaySeconds"
Write-Log "Log file: $LogFile"

# ---- Preflight: az present & signed in -----------------------------------
if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    Write-Log "Azure CLI (az) was not found on PATH. Install it from https://aka.ms/azcli" 'ERROR'
    exit 2
}
$acct = Invoke-Az @('account', 'show', '--output', 'json')
if ($acct.ExitCode -ne 0) {
    Write-Log "Not signed in to Azure. Run 'az login' (and 'az account set --subscription <id>') first." 'ERROR'
    exit 2
}
try {
    $sub = ($acct.Output | ConvertFrom-Json)
    Write-Log ("Subscription: {0} ({1})" -f $sub.name, $sub.id)
} catch { }

# ---- Ensure the containerapp extension ------------------------------------
Invoke-Az @('config', 'set', 'extension.use_dynamic_install=yes_without_prompt', '--only-show-errors') | Out-Null
$ext = Invoke-Az @('extension', 'show', '--name', 'containerapp', '--output', 'json', '--only-show-errors')
if ($ext.ExitCode -ne 0) {
    Write-Log "Installing 'containerapp' CLI extension..."
    $add = Invoke-Az @('extension', 'add', '--name', 'containerapp', '--only-show-errors')
    if ($add.ExitCode -ne 0) { Write-Log "Failed to install the containerapp extension." 'ERROR'; exit 2 }
}

# ---- Ensure resource group ------------------------------------------------
$rgShow = Invoke-Az @('group', 'show', '--name', $ResourceGroup, '--output', 'json', '--only-show-errors')
if ($rgShow.ExitCode -ne 0) {
    if ($CreateResourceGroup) {
        Write-Log "Resource group '$ResourceGroup' not found; creating it in $Location."
        $rgCreate = Invoke-Az @('group', 'create', '--name', $ResourceGroup, '--location', $Location, '--only-show-errors')
        if ($rgCreate.ExitCode -ne 0) { Write-Log "Failed to create resource group '$ResourceGroup'." 'ERROR'; exit 2 }
    }
    else {
        Write-Log "Resource group '$ResourceGroup' does not exist. Re-run with -CreateResourceGroup to create it." 'ERROR'
        exit 2
    }
}

# ---- Resolve networking ---------------------------------------------------
$subnetId = $null
switch ($VnetMode) {
    'Managed' {
        Write-Log "VNet mode: Managed (ACA will create and manage networking)."
    }
    'Existing' {
        if (-not $InfrastructureSubnetResourceId) {
            Write-Log "-InfrastructureSubnetResourceId is required when -VnetMode is Existing." 'ERROR'
            exit 2
        }
        $subnetId = $InfrastructureSubnetResourceId
        Write-Log "VNet mode: Existing subnet $subnetId"
    }
    'Custom' {
        if (-not $VnetName) { $VnetName = "$EnvironmentName-vnet" }
        Write-Log "VNet mode: Custom. VNet=$VnetName Subnet=$SubnetName ($SubnetAddressPrefix)"

        $vnetShow = Invoke-Az @('network', 'vnet', 'show', '-g', $ResourceGroup, '-n', $VnetName, '--output', 'json', '--only-show-errors')
        if ($vnetShow.ExitCode -ne 0) {
            Write-Log "Creating VNet '$VnetName' ($VnetAddressPrefix) with subnet '$SubnetName' ($SubnetAddressPrefix)."
            $vnetCreate = Invoke-Az @(
                'network', 'vnet', 'create', '-g', $ResourceGroup, '-n', $VnetName, '-l', $Location,
                '--address-prefixes', $VnetAddressPrefix,
                '--subnet-name', $SubnetName, '--subnet-prefixes', $SubnetAddressPrefix,
                '--only-show-errors')
            if ($vnetCreate.ExitCode -ne 0) { Write-Log "Failed to create VNet '$VnetName'." 'ERROR'; exit 2 }
        }
        else {
            # Ensure the subnet exists.
            $subShow = Invoke-Az @('network', 'vnet', 'subnet', 'show', '-g', $ResourceGroup, '--vnet-name', $VnetName, '-n', $SubnetName, '--output', 'json', '--only-show-errors')
            if ($subShow.ExitCode -ne 0) {
                Write-Log "Creating subnet '$SubnetName' ($SubnetAddressPrefix) in existing VNet '$VnetName'."
                $subCreate = Invoke-Az @('network', 'vnet', 'subnet', 'create', '-g', $ResourceGroup, '--vnet-name', $VnetName, '-n', $SubnetName, '--address-prefixes', $SubnetAddressPrefix, '--only-show-errors')
                if ($subCreate.ExitCode -ne 0) { Write-Log "Failed to create subnet '$SubnetName'." 'ERROR'; exit 2 }
            }
        }

        # Delegate the subnet to Microsoft.App/environments (required for ACA infra subnets).
        Invoke-Az @('network', 'vnet', 'subnet', 'update', '-g', $ResourceGroup, '--vnet-name', $VnetName, '-n', $SubnetName, '--delegations', 'Microsoft.App/environments', '--only-show-errors') | Out-Null

        $subIdRes = Invoke-Az @('network', 'vnet', 'subnet', 'show', '-g', $ResourceGroup, '--vnet-name', $VnetName, '-n', $SubnetName, '--query', 'id', '-o', 'tsv', '--only-show-errors')
        if ($subIdRes.ExitCode -ne 0) { Write-Log "Failed to read subnet id." 'ERROR'; exit 2 }
        $subnetId = $subIdRes.Output.Trim()
        Write-Log "Using subnet: $subnetId"
    }
}

# ---- Build the env create argument list -----------------------------------
$createArgs = @(
    'containerapp', 'env', 'create',
    '-n', $EnvironmentName,
    '-g', $ResourceGroup,
    '-l', $Location,
    '--only-show-errors', '--output', 'json'
)
if ($subnetId) { $createArgs += @('--infrastructure-subnet-resource-id', $subnetId) }
if ($InternalOnly) {
    if (-not $subnetId) { Write-Log "-InternalOnly requires a VNet (VnetMode Existing or Custom)." 'ERROR'; exit 2 }
    $createArgs += '--internal-only'
}

# ---- Helper: is the environment already provisioned? ----------------------
function Get-EnvProvisioningState {
    $r = Invoke-Az @('containerapp', 'env', 'show', '-n', $EnvironmentName, '-g', $ResourceGroup, '--query', 'properties.provisioningState', '-o', 'tsv', '--only-show-errors')
    if ($r.ExitCode -ne 0) { return $null }
    return $r.Output.Trim()
}

$state = Get-EnvProvisioningState
if ($state -eq 'Succeeded') {
    Write-Log "Environment '$EnvironmentName' already exists and is provisioned (Succeeded). Nothing to do." 'OK'
    exit 0
}
elseif ($state) {
    Write-Log "Environment already exists in state '$state'; will attempt to (re)provision." 'WARN'
}

# ---- Retry loop -----------------------------------------------------------
$success = $false
for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
    Write-Log "----- Attempt $attempt of $MaxAttempts -----"
    $res = Invoke-Az $createArgs

    if ($res.ExitCode -eq 0) {
        $success = $true
        Write-Log "Environment '$EnvironmentName' created successfully on attempt $attempt." 'OK'
        break
    }

    # Even if the CLI returned non-zero, the resource may have reached Succeeded.
    $state = Get-EnvProvisioningState
    if ($state -eq 'Succeeded') {
        $success = $true
        Write-Log "Environment '$EnvironmentName' reports 'Succeeded' after attempt $attempt." 'OK'
        break
    }

    Write-Log "Attempt $attempt failed (exit $($res.ExitCode), state '$state')." 'WARN'
    if ($attempt -lt $MaxAttempts) {
        Write-Log "Waiting $RetryDelaySeconds second(s) before next attempt..."
        Start-Sleep -Seconds $RetryDelaySeconds
    }
}

if ($success) {
    Write-Log "DONE: Container Apps environment '$EnvironmentName' is ready in $Location." 'OK'
    exit 0
}
else {
    Write-Log "FAILED: could not create '$EnvironmentName' after $MaxAttempts attempt(s). See log: $LogFile" 'ERROR'
    exit 1
}
