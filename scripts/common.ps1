# Helpers shared by deploy.ps1, verify.ps1 and teardown.ps1. Dot-source this file.
# Written for Windows PowerShell 5.1.

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$script:RepoRoot = Split-Path -Parent $PSScriptRoot
# Marks what the scripts may change or delete. deploy.ps1 hands it to Bicep for the cluster, which
# passes it on to the node resource group, and for the Key Vault.
$script:PocTagName = 'poc'
$script:PocTagValue = 'aks-ingress-poc'
# Name of the main Bicep deployment; its outputs tell later steps what was created.
$script:DeploymentName = 'aks-ingress-poc'
# The made-up name AGC's server certificate carries; external-service sends it as SNI and Host.
$script:PocHostname = 'container-service.aks-ingress-poc.internal'
# Pattern 2's made-up names: the one its Application Gateway listener answers to, which
# external-service sends as SNI and Host, and the one that gateway sends on to the Istio ingress gateway.
$script:PocPattern2Hostname = 'pattern-2.aks-ingress-poc.internal'
$script:PocPattern2IngressHostname = 'ingress-2.aks-ingress-poc.internal'
# Pattern 3's, likewise: its listener's name and the one API Management calls the ingress gateway by,
# and the name in the client certificate that API Management presents there.
$script:PocPattern3Hostname = 'pattern-3.aks-ingress-poc.internal'
$script:PocPattern3IngressHostname = 'ingress-3.aks-ingress-poc.internal'
$script:PocApimClientName = 'apim-client.aks-ingress-poc.internal'
# Where new-certificates.ps1 writes certificates and private keys. Ignored by git.
$script:CertificateDirectory = Join-Path $script:RepoRoot 'certs'
# The files it writes there. A set lacking any of them is replaced.
$script:CertificateFiles = 'ca.crt', 'server.crt', 'server.key', 'client.pem', 'rogue-ca.crt', 'rogue-client.pem',
    'pattern-2-origin.crt', 'pattern-2-origin.pfx', 'pattern-2-origin.pfx.password',
    'pattern-2-ingress.crt', 'pattern-2-ingress.key',
    'pattern-3-origin.crt', 'pattern-3-origin.pfx', 'pattern-3-origin.pfx.password',
    'pattern-3-ingress.crt', 'pattern-3-ingress.key',
    'apim-client.pfx', 'apim-client.pfx.password', 'apim-client.pem'
# Where load-test.ps1 keeps what it uses to reach the load generator.
$script:LoadGeneratorDirectory = Join-Path $script:CertificateDirectory 'load-generator'
# The NSG rule that admits the load generator at an origin gateway, only while it is under load, and
# the public IP whose address that rule names (infra/load-generator.bicep).
$script:LoadRuleName = 'allow-https-from-load-generator'
$script:LoadPublicIpName = 'pip-aks-ingress-poc-load'
# ALB Controller and its Service Mesh Extension: the two charts are released together, so one version.
$script:AlbVersion = '1.13.1'
$script:AlbChartRepository = 'oci://mcr.microsoft.com/application-lb/charts'
# The ALB Controller chart creates this namespace; deploy.ps1 hands it to Bicep, which federates the
# controller's service account in it.
$script:AlbNamespace = 'azure-alb-system'
$script:MeshExtensionRelease = 'alb-controller-servicemesh-extension'
# The API versions of what the scripts ask of Azure Resource Manager themselves. The templates in
# infra/ name their own.
$script:ApimApiVersion = '2024-05-01'
# A backend shows its CA details only through this one.
$script:ApimBackendApiVersion = '2025-03-01-preview'
# Application Gateway's verifyClientAuthMode needs this one or later.
$script:AppGatewayApiVersion = '2025-03-01'
$script:AgcApiVersion = '2025-01-01'
$script:KeyVaultReferencesApiVersion = '2024-04-01'
$script:KeyVaultReferencesRefreshApiVersion = '2022-03-01'
# The image of the probe pods. From mcr.microsoft.com, so they do not depend on Docker Hub; it includes
# curl.
$script:ProbeImage = 'mcr.microsoft.com/azurelinux/base/core:3.0'
# Set by Select-PocSubscription; every later az call is pinned to it.
$script:SubscriptionId = $null

# A top-level setting of the container-service chart, so that the scripts do not repeat it.
function Get-ChartValue([string]$Name) {
    $values = [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'charts\container-service\values.yaml'))
    $match = [regex]::Match($values, "(?m)^$($Name):[ \t]*([^\s#]+)")
    if (-not $match.Success) { throw "charts\container-service\values.yaml has no top-level '$Name'." }
    return $match.Groups[1].Value
}

function Read-CertificateFile([string]$Name) {
    return [IO.File]::ReadAllText((Join-Path $script:CertificateDirectory $Name))
}

# The public address this machine is seen from: the one given, or else what the third-party service
# api.ipify.org answers.
function Get-OperatorIpAddress([string]$Given) {
    if ($Given) { return $Given }
    return ([string](Invoke-RestMethod 'https://api.ipify.org' -TimeoutSec 30)).Trim()
}

# Writes the values, by parameter name, as an ARM deployment parameters file. Keys and passwords are
# handed over this way, so that none appears on a command line.
function Write-ArmParametersFile([string]$Path, [hashtable]$Values) {
    $parameters = @{}
    foreach ($name in $Values.Keys) { $parameters[$name] = @{ value = $Values[$name] } }
    $content = @{
        '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
        contentVersion = '1.0.0.0'
        parameters     = $parameters
    }
    [IO.File]::WriteAllText($Path, ($content | ConvertTo-Json -Depth 5))
}

# Hands the block the path of a temporary parameters file holding the values, and removes the file
# afterwards. The parameter names are unlikely ones, as the block sees them in place of any of its
# caller's with the same name.
function Use-ArmParametersFile([hashtable]$ArmValues, [scriptblock]$ArmUse) {
    $path = Join-Path ([IO.Path]::GetTempPath()) ('aks-ingress-poc-parameters-' + [Guid]::NewGuid().ToString('N') + '.json')
    try {
        Write-ArmParametersFile $path $ArmValues
        & $ArmUse $path
    }
    finally { Remove-Item -Force $path -ErrorAction SilentlyContinue }
}

# The opening lines of a bash script for Invoke-AksScript that works from a pod outside the mesh: they
# create the namespace, which is removed when the script ends, and in it the pod "probe", and wait for
# the pod. It lives as long as the given seconds.
function Get-OutsideProbeSetup([string]$Namespace, [int]$LifetimeSeconds, [int]$ReadySeconds) {
    return (@'
trap 'kubectl delete namespace __OUTSIDE__ --ignore-not-found --wait=false >/dev/null' EXIT
kubectl create namespace __OUTSIDE__ >/dev/null
kubectl run probe -n __OUTSIDE__ --image=__IMAGE__ --restart=Never --command -- sleep __LIFETIME__ >/dev/null
kubectl wait pod/probe -n __OUTSIDE__ --for=condition=Ready --timeout=__READY__s >/dev/null
'@ -creplace '__OUTSIDE__', $Namespace -creplace '__IMAGE__', $script:ProbeImage -creplace '__LIFETIME__', "$LifetimeSeconds" -creplace '__READY__', "$ReadySeconds")
}

function Write-Step([string]$Message) {
    Write-Host ""
    Write-Host "== $Message" -ForegroundColor Cyan
}

# Runs a native program, letting it write to stderr, and throws when it fails.
function Invoke-Native([string]$Program, [string[]]$Arguments) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $output = & $Program @Arguments }
    finally { $ErrorActionPreference = $previous }
    if ($LASTEXITCODE -ne 0) { throw "$Program $($Arguments -join ' ') failed with exit code $LASTEXITCODE" }
    return ($output -join "`n")
}

# Runs az against the selected subscription and returns its standard output as one string.
function Invoke-Az([string[]]$Arguments) {
    if ($script:SubscriptionId) { $Arguments += @('--subscription', $script:SubscriptionId) }
    return (Invoke-Native 'az' $Arguments)
}

function Invoke-AzJson([string[]]$Arguments) {
    $text = Invoke-Az ($Arguments + @('-o', 'json'))
    if (-not $text) { return $null }
    return ($text | ConvertFrom-Json)
}

# Shows the subscription az is logged in to and pins the script to it. With -RequireConfirmation
# the operator must agree, either at the prompt or by passing that exact subscription id.
function Select-PocSubscription([switch]$RequireConfirmation, [string]$ConfirmSubscriptionId, [string]$Action) {
    $account = Invoke-AzJson @('account', 'show')
    Write-Host "Subscription : $($account.name)"
    Write-Host "Id           : $($account.id)"
    Write-Host "Tenant       : $($account.tenantId)"
    Write-Host "Signed in as : $($account.user.name)"

    if ($RequireConfirmation) {
        Write-Host $Action -ForegroundColor Yellow
        if ($ConfirmSubscriptionId) {
            if ($ConfirmSubscriptionId -ne $account.id) {
                throw "-ConfirmSubscriptionId '$ConfirmSubscriptionId' is not the current subscription '$($account.id)'. Nothing was changed."
            }
            Write-Host "Confirmed by -ConfirmSubscriptionId."
        }
        else {
            $answer = Read-Host "Type 'yes' to continue"
            if ($answer -cne 'yes') { throw 'Not confirmed. Nothing was changed.' }
        }
    }
    $script:SubscriptionId = $account.id
}

function Test-ResourceGroup([string]$Name) {
    return ((Invoke-Az @('group', 'exists', '-n', $Name)).Trim() -eq 'true')
}

function Test-PocTag($Resource) {
    $tags = $Resource.PSObject.Properties['tags']
    return [bool]($tags -and $tags.Value -and $tags.Value.PSObject.Properties[$script:PocTagName] -and
        $tags.Value.($script:PocTagName) -eq $script:PocTagValue)
}

# Whether an existing resource group is demonstrably the node resource group of this PoC's cluster:
# Azure records that a cluster in the PoC resource group manages it, and either that resource group
# has been checked to be the PoC's (-ResourceGroupIsPoc) or the node group carries the PoC tag
# itself, which is all that can be asked once the PoC resource group is gone.
function Test-PocNodeResourceGroup($Group, [string]$ResourceGroup, [switch]$ResourceGroupIsPoc) {
    $clusters = "/subscriptions/$($script:SubscriptionId)/resourceGroups/$ResourceGroup/providers/Microsoft.ContainerService/managedClusters/"
    $managedBy = $Group.PSObject.Properties['managedBy']
    if (-not $managedBy -or -not $managedBy.Value -or
        -not $managedBy.Value.StartsWith($clusters, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    return ($ResourceGroupIsPoc -or (Test-PocTag $Group))
}

# The scripts only ever change or delete a resource group that deploy.ps1 created and tagged, and the
# node resource group that goes with it.
function Assert-PocResourceGroup([string]$Name) {
    $group = Invoke-AzJson @('group', 'show', '-n', $Name)
    if (-not (Test-PocTag $group)) {
        throw "Resource group '$Name' exists without the tag $($script:PocTagName)=$($script:PocTagValue), so it does not belong to this PoC. Refusing to touch it."
    }
}

# Deletes the cluster, trying again when Azure refuses. It does so while a rolling upgrade that the
# platform itself started (seen: "VM Agent Rolling Upgrade") is working through the node scale set.
function Remove-PocCluster([string]$ResourceGroup, [string]$Name, [int]$Attempts = 6, [int]$PauseSeconds = 300) {
    for ($attempt = 1; ; $attempt++) {
        try {
            Invoke-Az @('aks', 'delete', '-g', $ResourceGroup, '-n', $Name, '--yes') | Out-Null
            return
        }
        catch {
            if (@(Invoke-AzJson @('aks', 'list', '-g', $ResourceGroup) | ForEach-Object { $_ } | Where-Object { $_.name -eq $Name }).Count -eq 0) { return }
            if ($attempt -ge $Attempts) { throw }
            Write-Host "Attempt $attempt of $Attempts to delete the cluster failed (az's reason is above). Trying again in $PauseSeconds seconds."
            Start-Sleep -Seconds $PauseSeconds
        }
    }
}

function Get-PocOutputs([string]$ResourceGroup) {
    $deployment = Invoke-AzJson @('deployment', 'group', 'show', '-g', $ResourceGroup, '-n', $script:DeploymentName)
    $outputs = @{}
    foreach ($property in $deployment.properties.outputs.PSObject.Properties) {
        $outputs[$property.Name] = $property.Value.value
    }
    return $outputs
}

# How App Service has fared with each app setting that refers to Key Vault.
function Get-KeyVaultReferences([string]$WebAppId) {
    $list = Invoke-AzJson @('rest', '--method', 'get', '--url', "https://management.azure.com$WebAppId/config/configreferences/appsettings?api-version=$($script:KeyVaultReferencesApiVersion)")
    return @($list.value | ForEach-Object { $_ })
}

# Publishes external-service into the directory, as code the platform's own .NET runtime runs.
function Publish-ExternalService([string]$Directory) {
    Invoke-Native 'dotnet' @('publish', (Join-Path $script:RepoRoot 'src\external-service'), '-c', 'Release',
        '-p:UseAppHost=false', '-o', $Directory, '--nologo', '-v', 'quiet') | Out-Null
}

# Zips a directory's contents with forward slashes in the entry names, as Linux needs.
# (Compress-Archive in Windows PowerShell writes backslashes.)
function New-ZipPackage([string]$Directory, [string]$Package) {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $root = (Get-Item -LiteralPath $Directory).FullName.TrimEnd('\') + '\'
    $zip = [IO.Compression.ZipFile]::Open($Package, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($file in Get-ChildItem -LiteralPath $Directory -Recurse -File) {
            $entry = $file.FullName.Substring($root.Length).Replace('\', '/')
            [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $file.FullName, $entry) | Out-Null
        }
    }
    finally { $zip.Dispose() }
}

# Browses external-service until it shows the page that came back through AGC, or whatever the URL
# asks for (-Through names it). A freshly deployed app takes a while to start, and an origin gateway a
# while to follow a changed allowlist.
function Wait-ExternalService([string]$Url, [int]$TimeoutMinutes = 8, [string]$Through = 'AGC') {
    $until = (Get-Date).AddMinutes($TimeoutMinutes)
    while ($true) {
        try {
            $response = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 60
            if ($response.Content -match 'data-outcome="http"') {
                Write-Host "HTTP $([int]$response.StatusCode) from $Url, with the page returned through $Through."
                return
            }
            $last = $response.Content
        }
        catch {
            $last = $_.Exception.Message
            # A 502 from external-service carries its report of what went wrong with the target.
            if ($_.Exception -is [Net.WebException] -and $_.Exception.Response) {
                $reader = New-Object IO.StreamReader $_.Exception.Response.GetResponseStream()
                try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
                $report = [regex]::Match($body, '<p id="outcome".*?</p>(<p id="origin-failure">.*?</p>)?', 'Singleline')
                if ($report.Success) { $last += " $($report.Value)" }
            }
        }
        if ((Get-Date) -gt $until) { throw "external-service did not return the page through $Through within $TimeoutMinutes minutes. Last answer: $last" }
        Write-Host "Not yet: $last"
        Start-Sleep -Seconds 20
    }
}

# For files that are read on Linux: LF line endings, no byte order mark.
function Write-UnixFile([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, ($Text -replace "`r`n", "`n"), (New-Object Text.UTF8Encoding $false))
}

# Runs a bash script inside the private cluster with `az aks command invoke` and returns its output.
# -Attach maps a name in the script's working directory to a local file or directory.
# `az` exits 0 even when the remote command fails, so the JSON result is checked here.
function Invoke-AksScript([string]$ResourceGroup, [string]$Cluster, [string]$Script, [hashtable]$Attach = @{}) {
    $staging = Join-Path ([IO.Path]::GetTempPath()) ('aks-ingress-poc-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $staging | Out-Null
    try {
        Write-UnixFile (Join-Path $staging 'run.sh') ("set -euo pipefail`n" + $Script + "`n")
        foreach ($name in $Attach.Keys) {
            Copy-Item -Recurse -Path $Attach[$name] -Destination (Join-Path $staging $name)
        }
        # '--file .' keeps the directory structure; the staging directory holds nothing else.
        # az's telemetry upload keeps running after az exits and would hold that directory open.
        $telemetry = $env:AZURE_CORE_COLLECT_TELEMETRY
        $env:AZURE_CORE_COLLECT_TELEMETRY = 'false'
        Push-Location $staging
        try {
            $result = Invoke-AzJson @('aks', 'command', 'invoke', '-g', $ResourceGroup, '-n', $Cluster,
                '--command', 'bash run.sh', '--file', '.')
        }
        finally {
            Pop-Location
            $env:AZURE_CORE_COLLECT_TELEMETRY = $telemetry
        }
    }
    # A leftover temporary directory must not hide the result of the command.
    finally { Remove-Item -Recurse -Force $staging -ErrorAction SilentlyContinue }

    if ($result.provisioningState -ne 'Succeeded' -or $result.exitCode -ne 0) {
        throw "Command in the cluster failed (state $($result.provisioningState), exit code $($result.exitCode)) $($result.reason)`n$($result.logs)"
    }
    return [string]$result.logs
}

# Waits until the ALB Controller reports the Gateway, the HTTPRoute and the FrontendTLSPolicy as
# taken up. Until the policy is, the listener must not be assumed to ask for client certificates.
# Returns one line per resource.
function Wait-AgcConfiguration([string]$ResourceGroup, [string]$Cluster, [int]$Attempts = 4) {
    $probe = (@'
check() {
  kubectl get "$1" "$2" -n __NAMESPACE__ -o json | jq -r --arg name "$1/$2" '
    [(.status.conditions // [])[], ((.status.parents // [])[] | .conditions[]), ((.status.listeners // [])[] | .conditions[])] as $c
    | ($c | map(select(.type == "Accepted" or .type == "Programmed" or .type == "ResolvedRefs"))) as $wanted
    | (if ($wanted | length) > 0 and ($wanted | all(.status == "True")) then "ready" else "waiting" end) as $state
    | "\($state) \($name): " + ([$c[] | "\(.type)=\(.status)" + (if .status == "True" then "" else " (\(.reason): \(.message))" end)] | unique | join(", "))'
}
for attempt in $(seq 20); do
  report=$(check gateway agc; check httproute container-service; check frontendtlspolicy client-certificate)
  if ! grep -q '^waiting' <<<"$report"; then break; fi
  sleep 10
done
echo "$report"
'@ -creplace '__NAMESPACE__', (Get-ChartValue 'namespace'))
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        $logs = (Invoke-AksScript $ResourceGroup $Cluster $probe).Trim()
        if ($logs -notmatch '(?m)^waiting') {
            Write-Host $logs
            return $logs
        }
        Write-Host $logs
    }
    throw "AGC has not taken up the configuration:`n$logs"
}
