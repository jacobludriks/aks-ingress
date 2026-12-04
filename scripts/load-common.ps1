# Helpers of load-test.ps1: the load profile, the load generator and what is read from the cluster.
# Dot-source after common.ps1. Written for Windows PowerShell 5.1.

$script:K6Version = '2.4.0'
# Of k6-v2.4.0-linux-amd64.tar.gz, from the release's checksums file.
$script:K6Sha256 = '5a5ecf23529ccf93135bc7e5b0c1cd5126ecf5f2672e22eed1556a0ab74abb87'
# The rule that admits the load generator at an origin gateway. A deployment of main.bicep replaces
# an NSG's rules, so one that a broken run left behind does not outlive it.
$script:LoadRuleName = 'allow-https-from-load-generator'
$script:LoadUser = 'azureuser'
# The resources infra/load-generator.bicep creates, in the order in which they can be deleted.
$script:LoadResources = @(
    @{ Type = 'Microsoft.Compute/virtualMachines'; Name = 'vm-aks-ingress-poc-load'; Delete = @('vm', 'delete', '--yes') }
    @{ Type = 'Microsoft.Compute/disks'; Name = 'osdisk-aks-ingress-poc-load'; Delete = @('disk', 'delete', '--yes') }
    @{ Type = 'Microsoft.Network/networkInterfaces'; Name = 'nic-aks-ingress-poc-load'; Delete = @('network', 'nic', 'delete') }
    @{ Type = 'Microsoft.Network/publicIPAddresses'; Name = 'pip-aks-ingress-poc-load'; Delete = @('network', 'public-ip', 'delete') }
    @{ Type = 'Microsoft.Network/virtualNetworks'; Name = 'vnet-aks-ingress-poc-load'; Delete = @('network', 'vnet', 'delete') }
    @{ Type = 'Microsoft.Network/networkSecurityGroups'; Name = 'nsg-aks-ingress-poc-load'; Delete = @('network', 'nsg', 'delete') }
)

# A step of a measured phase is sustained when it stays within these.
$script:SustainedLimits = @{ MaxErrorRate = 0.01; MinAchieved = 0.95; MaxP99Milliseconds = 1000 }
$script:SteadyRates = 50, 200, 500
# Tried in turn after the steady rates, until one is not sustained.
$script:RampRates = 750, 1000, 1500, 2000, 3000, 4000, 5000, 6000, 8000, 10000
$script:Payloads = '1kb', '100kb'
$script:ConnectionModes = 'reused', 'new'

# The steps one pattern goes through, in order, as the lines load/run-plan.sh reads:
# id, phase, run, payload, connection, rate, seconds, max error rate, min achieved share, max p99 ms.
function New-LoadPlan([string]$Mode, [int]$Runs, [int]$SteadySeconds, [int]$WarmUpSeconds, [int]$RampStepSeconds) {
    function New-StepLine($Phase, $Run, $Payload, $Connection, $Rate, $Seconds, $MaxErrors, $MinAchieved, $MaxP99) {
        $id = "$Phase-run$Run-$Payload-$Connection-$Rate"
        return (@($id, $Phase, $Run, $Payload, $Connection, $Rate, $Seconds, $MaxErrors, $MinAchieved, $MaxP99) -join "`t")
    }
    $limits = $script:SustainedLimits
    # Smoke steps allow no error at all. The control trusts only the rogue CA and so must fail.
    New-StepLine 'control' 0 '1kb' 'new' 2 5 0 0 600000
    foreach ($payload in $script:Payloads) {
        foreach ($connection in $script:ConnectionModes) { New-StepLine 'smoke' 0 $payload $connection 10 10 0 0.9 10000 }
    }
    if ($Mode -eq 'smoke') { return }

    # Not measured: lets the origin gateway scale and the pods warm up.
    New-StepLine 'warmup' 0 '1kb' 'reused' 200 $WarmUpSeconds 1 0 600000
    New-StepLine 'warmup' 0 '1kb' 'new' 100 ([int]($WarmUpSeconds / 2)) 1 0 600000
    New-StepLine 'warmup' 0 '100kb' 'reused' 100 ([int]($WarmUpSeconds / 2)) 1 0 600000
    foreach ($run in 1..$Runs) {
        foreach ($payload in $script:Payloads) {
            foreach ($connection in $script:ConnectionModes) {
                foreach ($rate in $script:SteadyRates) {
                    New-StepLine 'steady' $run $payload $connection $rate $SteadySeconds $limits.MaxErrorRate $limits.MinAchieved $limits.MaxP99Milliseconds
                }
                foreach ($rate in $script:RampRates) {
                    New-StepLine 'ramp' $run $payload $connection $rate $RampStepSeconds $limits.MaxErrorRate $limits.MinAchieved $limits.MaxP99Milliseconds
                }
            }
        }
    }
}

# --- The load generator -----------------------------------------------------------------------

# Creates the key pair SSH uses, unless there is one, and returns the public key.
function Get-LoadSshPublicKey {
    New-Item -ItemType Directory -Force -Path $script:LoadGeneratorDirectory | Out-Null
    $key = Join-Path $script:LoadGeneratorDirectory 'id_rsa'
    if (-not (Test-Path -LiteralPath $key)) {
        # '""' is how Windows PowerShell hands a program an empty argument: no passphrase.
        Invoke-Native 'ssh-keygen' @('-q', '-t', 'rsa', '-b', '3072', '-N', '""', '-C', 'load-generator', '-f', $key) | Out-Null
    }
    return [IO.File]::ReadAllText("$key.pub").Trim()
}

# ssh and scp run in the key's directory with relative file names, so that a path with spaces in it
# needs no quoting inside their options.
function Invoke-InLoadDirectory([string]$Program, [string[]]$Arguments) {
    $options = @('-i', 'id_rsa', '-o', 'UserKnownHostsFile=known_hosts', '-o', 'StrictHostKeyChecking=yes',
        '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20', '-o', 'ServerAliveInterval=30', '-o', 'LogLevel=ERROR')
    Push-Location $script:LoadGeneratorDirectory
    try { return (Invoke-Native $Program ($options + $Arguments)) }
    finally { Pop-Location }
}

function Invoke-LoadSsh([string]$Address, [string]$Command) {
    return (Invoke-InLoadDirectory 'ssh' @("$($script:LoadUser)@$Address", $Command))
}

# Creates the load generator, or updates what admits SSH to it, and returns its public address once
# SSH answers with the host key Azure reports and k6 is installed.
function Install-LoadGenerator([string]$ResourceGroup, [string]$Location, [string]$VmSize, [string]$OperatorIpAddress) {
    $publicKey = Get-LoadSshPublicKey
    $parametersFile = Join-Path $script:LoadGeneratorDirectory 'parameters.json'
    $parameters = @{
        '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
        contentVersion = '1.0.0.0'
        parameters     = @{
            location          = @{ value = $Location }
            tags              = @{ value = @{ $script:PocTagName = $script:PocTagValue } }
            vmSize            = @{ value = $VmSize }
            sshPublicKey      = @{ value = $publicKey }
            operatorIpAddress = @{ value = $OperatorIpAddress }
        }
    }
    [IO.File]::WriteAllText($parametersFile, ($parameters | ConvertTo-Json -Depth 5))
    $deployment = Invoke-AzJson @('deployment', 'group', 'create', '-g', $ResourceGroup, '-n', 'aks-ingress-poc-load',
        '--template-file', (Join-Path $script:RepoRoot 'infra\load-generator.bicep'), '--parameters', "@$parametersFile")
    $address = $deployment.properties.outputs.publicIpAddress.value
    $vm = $deployment.properties.outputs.vmName.value

    # The host key comes through Azure, so that the first connection is already verified.
    $answer = Invoke-AzJson @('vm', 'run-command', 'invoke', '-g', $ResourceGroup, '-n', $vm,
        '--command-id', 'RunShellScript', '--scripts', 'cat /etc/ssh/ssh_host_ed25519_key.pub')
    $hostKey = [regex]::Match([string]$answer.value[0].message, 'ssh-ed25519 [A-Za-z0-9+/=]+')
    if (-not $hostKey.Success) { throw "The load generator did not report its host key: $($answer.value[0].message)" }
    Write-UnixFile (Join-Path $script:LoadGeneratorDirectory 'known_hosts') "$address $($hostKey.Value)`n"

    for ($attempt = 1; ; $attempt++) {
        try { Invoke-LoadSsh $address 'true' | Out-Null; break }
        catch {
            if ($attempt -ge 20) { throw "SSH to the load generator at $address does not work. Is $OperatorIpAddress the address this machine reaches it from (-OperatorIpAddress)? $($_.Exception.Message)" }
            Start-Sleep -Seconds 10
        }
    }

    $setup = (@'
set -euo pipefail
if ! k6 version 2>/dev/null | grep -q 'v__VERSION__ '; then
  cd "$(mktemp -d)"
  curl -sSfLo k6.tar.gz https://github.com/grafana/k6/releases/download/v__VERSION__/k6-v__VERSION__-linux-amd64.tar.gz
  echo '__SHA256__  k6.tar.gz' | sha256sum -c --quiet -
  tar -xzf k6.tar.gz
  sudo install k6-v__VERSION__-linux-amd64/k6 /usr/local/bin/k6
fi
# A new connection for every request uses up source ports quickly.
sudo sysctl -qw net.ipv4.ip_local_port_range='1024 65535' net.ipv4.tcp_tw_reuse=1
k6 version
'@ -creplace '__VERSION__', $script:K6Version -creplace '__SHA256__', $script:K6Sha256)
    Write-UnixFile (Join-Path $script:LoadGeneratorDirectory 'setup.sh') "$setup`n"
    Invoke-InLoadDirectory 'scp' @('-q', 'setup.sh', "$($script:LoadUser)@$($address):setup.sh") | Out-Null
    Write-Host (Invoke-LoadSsh $address 'bash setup.sh')
    return $address
}

# Copies the k6 script, the plan and the certificates the load generator needs into ~/load there.
function Send-LoadFiles([string]$Address, [string[]]$Plan) {
    $upload = Join-Path $script:LoadGeneratorDirectory 'upload'
    Remove-Item -Recurse -Force $upload -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path (Join-Path $upload 'load\certs') | Out-Null
    try {
        foreach ($name in 'ingress.js', 'run-plan.sh') {
            Write-UnixFile (Join-Path $upload "load\$name") ([IO.File]::ReadAllText((Join-Path $script:RepoRoot "load\$name")))
        }
        Write-UnixFile (Join-Path $upload 'load\plan.tsv') (($Plan -join "`n") + "`n")
        # The edge's client certificate (ADR 0002) and the CA; rogue-ca.crt is for the smoke control.
        foreach ($name in 'ca.crt', 'client.pem', 'rogue-ca.crt') {
            Copy-Item -LiteralPath (Join-Path $script:CertificateDirectory $name) -Destination (Join-Path $upload "load\certs\$name")
        }
        Invoke-LoadSsh $Address 'rm -rf load' | Out-Null
        Invoke-InLoadDirectory 'scp' @('-q', '-r', 'upload/load', "$($script:LoadUser)@$($Address):load") | Out-Null
        Invoke-LoadSsh $Address 'chmod 600 load/certs/client.pem' | Out-Null
    }
    finally { Remove-Item -Recurse -Force $upload -ErrorAction SilentlyContinue }
}

# Copies ~/load/results and the runner's log into the directory.
function Receive-LoadResults([string]$Address, [string]$Directory) {
    $download = Join-Path $script:LoadGeneratorDirectory 'download'
    Remove-Item -Recurse -Force $download -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $download | Out-Null
    try {
        Invoke-InLoadDirectory 'scp' @('-q', '-r', "$($script:LoadUser)@$($Address):load/results", 'download') | Out-Null
        Invoke-InLoadDirectory 'scp' @('-q', "$($script:LoadUser)@$($Address):load/run.log", 'download/run.log') | Out-Null
        Copy-Item -Path (Join-Path $download 'results\*') -Destination $Directory -Recurse -Force
        Copy-Item -LiteralPath (Join-Path $download 'run.log') -Destination $Directory -Force
    }
    finally { Remove-Item -Recurse -Force $download -ErrorAction SilentlyContinue }
}

# --- Admission at the origin gateways ---------------------------------------------------------

function Get-SubnetNsgName([string]$ResourceGroup, [string]$VnetName, [string]$Subnet) {
    $found = Invoke-AzJson @('network', 'vnet', 'subnet', 'show', '-g', $ResourceGroup, '--vnet-name', $VnetName, '-n', $Subnet)
    if (-not $found.PSObject.Properties['networkSecurityGroup'] -or -not $found.networkSecurityGroup) {
        throw "Subnet '$Subnet' has no network security group."
    }
    return ($found.networkSecurityGroup.id -split '/')[-1]
}

function Grant-LoadGenerator([string]$ResourceGroup, [string]$Nsg, [int]$Priority, [string]$Address) {
    Invoke-Az @('network', 'nsg', 'rule', 'create', '-g', $ResourceGroup, '--nsg-name', $Nsg, '-n', $script:LoadRuleName,
        '--priority', "$Priority", '--direction', 'Inbound', '--access', 'Allow', '--protocol', 'Tcp',
        '--source-address-prefixes', "$Address/32", '--destination-port-ranges', '443', '-o', 'none') | Out-Null
    Write-Host "$Nsg admits the load generator, $Address, on TCP 443."
}

# Removes the load generator's allowance from every NSG of the resource group that has it.
function Revoke-LoadGenerator([string]$ResourceGroup) {
    foreach ($nsg in @(Invoke-AzJson @('network', 'nsg', 'list', '-g', $ResourceGroup) | ForEach-Object { $_ })) {
        if (@($nsg.securityRules | Where-Object { $_.name -eq $script:LoadRuleName }).Count -gt 0) {
            Invoke-Az @('network', 'nsg', 'rule', 'delete', '-g', $ResourceGroup, '--nsg-name', $nsg.name, '-n', $script:LoadRuleName) | Out-Null
            Write-Host "$($nsg.name) no longer admits the load generator."
        }
    }
}

function Get-LoadResourcesPresent([string]$ResourceGroup) {
    $present = @(Invoke-AzJson @('resource', 'list', '-g', $ResourceGroup) | ForEach-Object { $_ })
    return @($script:LoadResources | Where-Object {
        $wanted = $_
        @($present | Where-Object { $_.type -ieq $wanted.Type -and $_.name -ieq $wanted.Name }).Count -gt 0
    })
}

# The allowances go first, so that no rule ever names an address that has been given up.
function Remove-LoadGenerator([string]$ResourceGroup) {
    Revoke-LoadGenerator $ResourceGroup
    foreach ($resource in @(Get-LoadResourcesPresent $ResourceGroup)) {
        # Deleting the VM takes its disk and NIC with it, so some may be gone by now.
        if (@(Get-LoadResourcesPresent $ResourceGroup | Where-Object { $_.Name -eq $resource.Name }).Count -eq 0) { continue }
        Write-Host "Deleting $($resource.Name)"
        Invoke-Az ($resource.Delete + @('-g', $ResourceGroup, '-n', $resource.Name)) | Out-Null
    }
    $left = @(Get-LoadResourcesPresent $ResourceGroup | ForEach-Object { $_.Name })
    if ($left.Count -gt 0) { throw "Still present in $($ResourceGroup): $($left -join ', '). Run .\scripts\load-test.ps1 -Remove again." }
    Remove-Item -Recurse -Force $script:LoadGeneratorDirectory -ErrorAction SilentlyContinue
    Write-Host 'The load generator is gone.'
}

# --- The cluster ------------------------------------------------------------------------------

# Replicas, and every container's requests and limits (sidecars included), in the namespaces.
function Get-ClusterWorkloads([string]$ResourceGroup, [string]$Cluster, [string[]]$Namespaces) {
    $logs = Invoke-AksScript $ResourceGroup $Cluster (@'
echo "deployments=$(for ns in __NAMESPACES__; do kubectl get deployments -n "$ns" -o json; done |
  jq -c -s '[.[].items[] | {namespace: .metadata.namespace, name: .metadata.name, replicas: .spec.replicas}]')"
echo "pods=$(for ns in __NAMESPACES__; do kubectl get pods -n "$ns" --field-selector=status.phase=Running -o json; done |
  jq -c -s '[.[].items[] | {namespace: .metadata.namespace, name: .metadata.name, node: .spec.nodeName,
    containers: [(.spec.containers + (.spec.initContainers // []))[] | {name: .name, resources: .resources}]}]')"
'@ -creplace '__NAMESPACES__', ($Namespaces -join ' '))
    $result = @{}
    foreach ($key in 'deployments', 'pods') {
        $match = [regex]::Match($logs, "(?m)^$key=(.*?)\r?$")
        if (-not $match.Success) { throw "The cluster did not report '$key':`n$logs" }
        # Assigned first: ConvertFrom-Json hands an array down the pipeline as one object.
        $parsed = $match.Groups[1].Value | ConvertFrom-Json
        $result[$key] = @($parsed | ForEach-Object { $_ })
    }
    return $result
}

# CPU use over the next seconds, read every 15 of them, as lines
# "epoch<TAB>container<TAB>namespace/pod/container<TAB>millicores" and "epoch<TAB>node<TAB>name<TAB>percent".
# It watches for a while because a command in the cluster takes long to start: a single reading each
# time would miss whole steps. az waits about five minutes for a command.
function Get-ClusterSample([string]$ResourceGroup, [string]$Cluster, [string[]]$Namespaces, [int]$Seconds = 150) {
    $logs = Invoke-AksScript $ResourceGroup $Cluster (@'
end=$(($(date +%s) + __SECONDS__))
while [ "$(date +%s)" -lt "$end" ]; do
  now=$(date +%s)
  for ns in __NAMESPACES__; do
    kubectl top pods -n "$ns" --containers --no-headers | while read -r pod container cpu rest; do
      printf '%s\tcontainer\t%s/%s/%s\t%s\n' "$now" "$ns" "$pod" "$container" "${cpu%m}"
    done
  done
  kubectl top nodes --no-headers | while read -r node cores percent rest; do
    printf '%s\tnode\t%s\t%s\n' "$now" "$node" "${percent%\%}"
  done
  sleep 15
done
'@ -creplace '__NAMESPACES__', ($Namespaces -join ' ') -creplace '__SECONDS__', "$Seconds")
    return @($logs -split "`r?`n" | Where-Object { $_ -match "^\d+`t(container|node)`t" })
}
