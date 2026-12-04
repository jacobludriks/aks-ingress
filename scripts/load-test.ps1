<#
.SYNOPSIS
Measures ingress patterns with the load generator (ADR 0002): creates a temporary Linux VM with k6
in a VNet of its own, admits its one address at each pattern's origin gateway while that pattern is
loaded, one pattern at a time, saves the raw results with a summary, and removes the VM again.
Needs a deployed environment, the certs folder that deployment used, and ssh.

.PARAMETER Mode
smoke (default): a few seconds per payload size and connection mode; fails on any error response or
failure to connect. full: the smoke steps, a warm-up, then each run with 50, 200 and 500 requests
per second and a ramp to saturation, for both payload sizes, with reused connections and with a new
mTLS handshake per request. Takes about 35 to 45 minutes per pattern. Steps are short, so p99 and the inferred limiting
component rest on few samples; lengthen them with -SteadySeconds and -RampStepSeconds.

.PARAMETER Pattern
Numbers of the ingress patterns to measure, in order; see scripts\load-patterns.ps1.

.PARAMETER OperatorIpAddress
The public address this machine reaches the load generator from; SSH is admitted from it alone.
Left out, it is asked of https://api.ipify.org.

.PARAMETER OutputDirectory
Where the results go. Default: load-results\<time>-<mode> in the repository.

.PARAMETER KeepLoadGenerator
Leaves the VM, which goes on being billed, for another run. Its allowance at the origin gateways is
removed all the same.

.PARAMETER Remove
Only removes the load generator and its allowances.

.PARAMETER ConfirmSubscriptionId
Skips the prompt. Must be exactly the id of the subscription az is currently set to.
#>
[CmdletBinding()]
param(
    [string]$ResourceGroup = 'rg-aks-ingress-poc',
    [ValidateSet('smoke', 'full')]
    [string]$Mode = 'smoke',
    [int[]]$Pattern = @(1),
    [string]$Location = 'australiaeast',
    [string]$VmSize = 'Standard_D4s_v5',
    [ValidateRange(1, 9)]
    [int]$Runs = 3,
    [ValidateRange(10, 600)]
    [int]$SteadySeconds = 15,
    [ValidateRange(10, 600)]
    [int]$RampStepSeconds = 15,
    [ValidateRange(10, 600)]
    [int]$WarmUpSeconds = 30,
    [string]$OperatorIpAddress,
    [string]$OutputDirectory,
    [switch]$KeepLoadGenerator,
    [switch]$Remove,
    [string]$ConfirmSubscriptionId
)

. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'load-common.ps1')
. (Join-Path $PSScriptRoot 'load-patterns.ps1')

Write-Step 'Target'
$action = if ($Remove) {
    "This DELETES the load generator in resource group '$ResourceGroup' and its allowances at the origin gateways."
}
else {
    "This creates billable resources in resource group '$ResourceGroup' ($Location): the load generator, a $VmSize Linux VM with a 30 GB disk and a Standard static public IP (about US`$0.26 an hour for a Standard_D4s_v5, list price of December 2026), until it is removed. It also lets that address through to the origin gateways while testing. Check beforehand that enough credit remains."
}
Select-PocSubscription -RequireConfirmation -ConfirmSubscriptionId $ConfirmSubscriptionId -Action $action

if (-not (Test-ResourceGroup $ResourceGroup)) { throw "Resource group '$ResourceGroup' does not exist. Run deploy.ps1 first." }
Assert-PocResourceGroup $ResourceGroup

if ($Remove) {
    Write-Step 'Removing the load generator'
    Remove-LoadGenerator $ResourceGroup
    return
}

Write-Step 'Checks'
foreach ($program in 'ssh', 'scp', 'ssh-keygen') {
    if (-not (Get-Command $program -ErrorAction SilentlyContinue)) { throw "$program is not on PATH (Windows OpenSSH client)." }
}
foreach ($name in 'ca.crt', 'client.pem', 'rogue-ca.crt') {
    if (-not (Test-Path -LiteralPath (Join-Path $script:CertificateDirectory $name))) {
        throw "certs\$name is missing. The load generator needs the certificates of the deployment."
    }
}
$outputs = Get-PocOutputs $ResourceGroup
$patterns = Get-LoadPatterns $outputs
foreach ($number in $Pattern) {
    if (-not $patterns.ContainsKey($number)) { throw "There is no load definition for ingress pattern $number. Known: $(($patterns.Keys | Sort-Object) -join ', ')." }
}

$state = (Invoke-Az @('provider', 'show', '-n', 'Microsoft.Compute', '--query', 'registrationState', '-o', 'tsv')).Trim()
if ($state -ne 'Registered') {
    Write-Host 'Registering resource provider Microsoft.Compute in the subscription'
    Invoke-Az @('provider', 'register', '-n', 'Microsoft.Compute', '--wait') | Out-Null
}
if (@(Get-LoadResourcesPresent $ResourceGroup | Where-Object { $_.Type -eq 'Microsoft.Compute/virtualMachines' }).Count -eq 0) {
    $sku = @(Invoke-AzJson @('vm', 'list-skus', '-l', $Location, '--size', $VmSize, '--resource-type', 'virtualMachines') |
            ForEach-Object { $_ } | Where-Object { $_.name -eq $VmSize })
    if ($sku.Count -eq 0) { throw "$VmSize is not offered in $Location." }
    $cores = [int]($sku[0].capabilities | Where-Object { $_.name -eq 'vCPUs' }).value
    foreach ($usage in @(Invoke-AzJson @('vm', 'list-usage', '-l', $Location) | ForEach-Object { $_ })) {
        if ($usage.name.value -ne 'cores' -and $usage.name.value -ne $sku[0].family) { continue }
        $free = [int]$usage.limit - [int]$usage.currentValue
        Write-Host "$($usage.name.localizedValue): $($usage.currentValue) of $($usage.limit) used, the load generator needs $cores"
        if ($free -lt $cores) { throw "Not enough quota in $Location for $VmSize ($($usage.name.localizedValue))." }
    }
}

$operator = $OperatorIpAddress
if (-not $operator) { $operator = ([string](Invoke-RestMethod 'https://api.ipify.org' -TimeoutSec 30)).Trim() }
$parsed = $null
if (-not [Net.IPAddress]::TryParse($operator, [ref]$parsed) -or $parsed.ToString() -ne $operator -or $parsed.AddressFamily -ne 'InterNetwork') {
    throw "'$operator' is not an IPv4 address (-OperatorIpAddress)."
}

if (-not $OutputDirectory) {
    $OutputDirectory = Join-Path $script:RepoRoot "load-results\$((Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss'))-$Mode"
}
$OutputDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if (Test-Path -LiteralPath (Join-Path $OutputDirectory 'run.json')) { throw "$OutputDirectory already holds a run." }
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null

$plan = @(New-LoadPlan $Mode $Runs $SteadySeconds $WarmUpSeconds $RampStepSeconds)
# At most: every ramp step, and some seconds around each step.
$planSeconds = 0
foreach ($line in $plan) { $planSeconds += [int]($line -split "`t")[6] + 25 }
Write-Host "$($plan.Count) steps per pattern at most, up to $([Math]::Ceiling($planSeconds / 60)) minutes per pattern. Results: $OutputDirectory"

function Save-Run($Run) {
    [IO.File]::WriteAllText((Join-Path $OutputDirectory 'run.json'), ($Run | ConvertTo-Json -Depth 12))
}

# Loads one pattern and returns the runner's last status: 'done' or why it did not finish.
function Invoke-PatternLoad([int]$Number, [string]$Address, [string]$Directory) {
    $definition = $patterns[$Number]
    New-Item -ItemType Directory -Force -Path $Directory | Out-Null
    [IO.File]::WriteAllText((Join-Path $Directory 'plan.tsv'), (($plan -join "`n") + "`n"))
    $samples = Join-Path $Directory 'cluster-samples.tsv'
    $nsg = Get-SubnetNsgName $ResourceGroup $outputs.vnetName $definition.Subnet
    try {
        Grant-LoadGenerator $ResourceGroup $nsg $definition.NsgRulePriority $Address
        Send-LoadFiles $Address $plan
        Invoke-LoadSsh $Address "cd load && { nohup bash run-plan.sh $($definition.Address) $($definition.Hostname) > run.log 2>&1 < /dev/null & }" | Out-Null

        $deadline = (Get-Date).AddSeconds($planSeconds + 1200)
        $unanswered = 0
        $status = 'starting'
        while ($true) {
            Start-Sleep -Seconds 20
            try {
                $answer = (Invoke-LoadSsh $Address "pgrep -f '[r]un-plan.sh' > /dev/null && echo alive || echo gone; cat load/results/status 2> /dev/null || echo starting; tail -n 1 load/run.log") -split "`n"
                $unanswered = 0
                $status = $answer[1].Trim()
                Write-Host "$((Get-Date).ToString('HH:mm:ss'))  $($answer[-1].Trim())"
                if ($status -eq 'done' -or $status -like 'failed:*') { break }
                if ($answer[0].Trim() -eq 'gone') { $status = "failed: the runner stopped while '$status'"; break }
            }
            catch {
                $unanswered++
                Write-Warning "The load generator did not answer ($unanswered): $($_.Exception.Message)"
                if ($unanswered -ge 10) { throw 'Lost the load generator.' }
            }
            if ((Get-Date) -gt $deadline) { $status = 'failed: the plan did not finish in time'; break }
            if ($Mode -eq 'full') {
                # The limiting component is judged from these. A missed sample does not spoil the run.
                try { Add-Content -LiteralPath $samples -Value (Get-ClusterSample $ResourceGroup $outputs.aksName $definition.Namespaces) -Encoding ascii }
                catch { Write-Warning "No cluster sample: $($_.Exception.Message)" }
            }
        }
        Receive-LoadResults $Address $Directory
        return $status
    }
    finally {
        try { Invoke-LoadSsh $Address "pkill -f '[r]un-plan.sh'; pkill -x k6; rm -rf load/certs" | Out-Null }
        catch { Write-Warning "Could not tidy up on the load generator: $($_.Exception.Message)" }
        Revoke-LoadGenerator $ResourceGroup
    }
}

$failures = @()
try {
    Write-Step 'Load generator'
    $address = Install-LoadGenerator $ResourceGroup $Location $VmSize $operator
    Write-Host "Load generator ready at $address"

    Write-Step 'Capacity settings'
    $aks = Invoke-AzJson @('aks', 'show', '-g', $ResourceGroup, '-n', $outputs.aksName)
    $commit = ''
    try { $commit = (Invoke-Native 'git' @('-C', $script:RepoRoot, 'describe', '--always', '--dirty')).Trim() }
    catch { Write-Warning 'The commit is not recorded: git failed.' }
    $run = [ordered]@{
        startedAt     = (Get-Date).ToUniversalTime().ToString('o')
        mode          = $Mode
        commit        = $commit
        region        = $Location
        profile       = [ordered]@{
            runs = $(if ($Mode -eq 'full') { $Runs } else { 0 }); steadySeconds = $SteadySeconds; rampStepSeconds = $RampStepSeconds
            warmUpSeconds = $WarmUpSeconds; steadyRates = $script:SteadyRates; rampRates = $script:RampRates
            sustainedWithin = $script:SustainedLimits; protocol = 'HTTP/1.1'
        }
        loadGenerator = [ordered]@{ vmSize = $VmSize; k6 = $script:K6Version; sourceAddress = $address }
        cluster       = [ordered]@{
            kubernetes = $aks.currentKubernetesVersion; istioRevision = $outputs.istioRevision
            nodePools = @($aks.agentPoolProfiles | ForEach-Object { [ordered]@{ name = $_.name; count = $_.count; vmSize = $_.vmSize } })
        }
        patterns      = [ordered]@{}
    }
    foreach ($number in $Pattern) {
        $definition = $patterns[$number]
        $workloads = Get-ClusterWorkloads $ResourceGroup $outputs.aksName $definition.Namespaces
        $run.patterns["$number"] = [ordered]@{
            name = $definition.Name; address = $definition.Address; hostname = $definition.Hostname
            originCapacity = (& $definition.GetOriginCapacity $ResourceGroup $outputs)
            deployments = $workloads.deployments; pods = $workloads.pods
        }
    }
    Save-Run $run

    # One pattern at a time, so that they do not compete for the cluster.
    foreach ($number in $Pattern) {
        Write-Step "Pattern $($number): $($patterns[$number].Name) ($Mode)"
        $directory = Join-Path $OutputDirectory "pattern-$number"
        $status = Invoke-PatternLoad $number $address $directory
        $run.patterns["$number"].status = $status
        Save-Run $run
        if ($status -ne 'done') { $failures += "pattern $($number): $status" }
    }
    $run.finishedAt = (Get-Date).ToUniversalTime().ToString('o')
    Save-Run $run
}
catch {
    Write-Warning $_.Exception.Message
    throw
}
finally {
    if (Get-ChildItem -Path (Join-Path $OutputDirectory 'pattern-*\steps.tsv') -ErrorAction SilentlyContinue) {
        Write-Step 'Summary'
        try { & (Join-Path $PSScriptRoot 'summarise-load.ps1') -Directory $OutputDirectory }
        catch { Write-Warning "No summary: $($_.Exception.Message) Run .\scripts\summarise-load.ps1 -Directory $OutputDirectory" }
    }
    if ($KeepLoadGenerator) {
        Revoke-LoadGenerator $ResourceGroup
        Write-Warning "The load generator stays, and is billed, until .\scripts\load-test.ps1 -Remove or teardown.ps1."
    }
    else {
        Write-Step 'Removing the load generator'
        Remove-LoadGenerator $ResourceGroup
    }
}

if ($failures.Count -gt 0) { throw "The load test failed:`n$($failures -join "`n")" }
Write-Host "Results: $OutputDirectory"
