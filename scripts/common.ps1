# Helpers shared by deploy.ps1, verify.ps1 and teardown.ps1. Dot-source this file.
# Written for Windows PowerShell 5.1.

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$script:RepoRoot = Split-Path -Parent $PSScriptRoot
$script:PocTagName = 'poc'
$script:PocTagValue = 'aks-ingress-poc'
# Name of the main Bicep deployment; its outputs tell later steps what was created.
$script:DeploymentName = 'aks-ingress-poc'
# The made-up name AGC's server certificate carries; external-service sends it as SNI and Host.
$script:PocHostname = 'container-service.aks-ingress-poc.internal'
# Where new-certificates.ps1 writes certificates and private keys. Ignored by git.
$script:CertificateDirectory = Join-Path $script:RepoRoot 'certs'
# ALB Controller and its Service Mesh Extension: the two charts are released together, so one version.
$script:AlbVersion = '1.13.1'
$script:AlbChartRepository = 'oci://mcr.microsoft.com/application-lb/charts'
# The ALB Controller chart creates this namespace; infra/modules/agc.bicep federates its service account.
$script:AlbNamespace = 'azure-alb-system'
$script:MeshExtensionRelease = 'alb-controller-servicemesh-extension'
# Set by Select-PocSubscription; every later az call is pinned to it.
$script:SubscriptionId = $null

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

# The scripts only ever change or delete a resource group that deploy.ps1 created and tagged.
function Assert-PocResourceGroup([string]$Name) {
    $group = Invoke-AzJson @('group', 'show', '-n', $Name)
    $tagged = $group.tags -and
        $group.tags.PSObject.Properties[$script:PocTagName] -and
        $group.tags.($script:PocTagName) -eq $script:PocTagValue
    if (-not $tagged) {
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
    $list = Invoke-AzJson @('rest', '--method', 'get', '--url', "https://management.azure.com$WebAppId/config/configreferences/appsettings?api-version=2024-04-01")
    return @($list.value | ForEach-Object { $_ })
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

# Browses external-service until it shows the page that came back through AGC. A freshly deployed app
# takes a while to start, and AGC a while to follow a changed allowlist.
function Wait-ExternalService([string]$Url, [int]$TimeoutMinutes = 8) {
    $until = (Get-Date).AddMinutes($TimeoutMinutes)
    while ($true) {
        try {
            $response = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 60
            if ($response.Content -match 'data-outcome="http"') {
                Write-Host "HTTP $([int]$response.StatusCode) from $Url, with the page returned through AGC."
                return
            }
            $last = $response.Content
        }
        catch {
            $last = $_.Exception.Message
            # A 502 from external-service carries its report of what went wrong with AGC.
            if ($_.Exception -is [Net.WebException] -and $_.Exception.Response) {
                $reader = New-Object IO.StreamReader $_.Exception.Response.GetResponseStream()
                try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
                $report = [regex]::Match($body, '<p id="outcome".*?</p>(<p id="agc-failure">.*?</p>)?', 'Singleline')
                if ($report.Success) { $last += " $($report.Value)" }
            }
        }
        if ((Get-Date) -gt $until) { throw "external-service did not return the page through AGC within $TimeoutMinutes minutes. Last answer: $last" }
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
    $probe = @'
check() {
  kubectl get "$1" "$2" -n container-service -o json | jq -r --arg name "$1/$2" '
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
'@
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
