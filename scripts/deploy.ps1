<#
.SYNOPSIS
Deploys the PoC: Azure resources (Bicep), the container-service image (az acr build) and the
Helm chart, installed inside the private cluster with `az aks command invoke`.

.PARAMETER ConfirmSubscriptionId
Skips the prompt. Must be exactly the id of the subscription az is currently set to.
#>
[CmdletBinding()]
param(
    [string]$ResourceGroup = 'rg-aks-ingress-poc',
    [string]$Location = 'australiaeast',
    [string]$IstioRevision = 'asm-1-30',
    [string]$ConfirmSubscriptionId
)

. (Join-Path $PSScriptRoot 'common.ps1')

Write-Step 'Target'
Select-PocSubscription -RequireConfirmation -ConfirmSubscriptionId $ConfirmSubscriptionId `
    -Action "This creates billable resources in resource group '$ResourceGroup' ($Location), including a private AKS cluster with two Standard_D4s_v5 nodes."

Write-Step 'Checks'
$groupExists = Test-ResourceGroup $ResourceGroup
if ($groupExists) { Assert-PocResourceGroup $ResourceGroup }

foreach ($provider in 'Microsoft.ContainerService', 'Microsoft.ContainerRegistry', 'Microsoft.Network', 'Microsoft.ManagedIdentity') {
    $state = (Invoke-Az @('provider', 'show', '-n', $provider, '--query', 'registrationState', '-o', 'tsv')).Trim()
    if ($state -ne 'Registered') {
        Write-Host "Registering resource provider $provider in the subscription"
        Invoke-Az @('provider', 'register', '-n', $provider, '--wait') | Out-Null
    }
}

$revisions = @((Invoke-AzJson @('aks', 'mesh', 'get-revisions', '--location', $Location)).meshRevisions | ForEach-Object { $_.revision })
if ($revisions -notcontains $IstioRevision) {
    throw "Istio add-on revision $IstioRevision is not offered in $Location. Available: $($revisions -join ', '). Pass -IstioRevision."
}

Write-Step "Resource group $ResourceGroup"
if (-not $groupExists) {
    Invoke-Az @('group', 'create', '-n', $ResourceGroup, '-l', $Location, '--tags', "$($script:PocTagName)=$($script:PocTagValue)", '-o', 'none') | Out-Null
}

Write-Step 'Azure resources (Bicep; a new cluster takes around 10 minutes)'
Invoke-Az @('deployment', 'group', 'create', '-g', $ResourceGroup, '-n', $script:DeploymentName,
    '--template-file', (Join-Path $script:RepoRoot 'infra\main.bicep'),
    '--parameters', "location=$Location", "istioRevision=$IstioRevision", '-o', 'none') | Out-Null
$outputs = Get-PocOutputs $ResourceGroup

Write-Step 'container-service image (az acr build)'
$tag = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss')
$context = Join-Path $script:RepoRoot 'src\container-service'
# --no-logs: streaming the build log can crash az on a Windows console.
$run = Invoke-AzJson @('acr', 'build', '-r', $outputs.registryName, '-t', "container-service:$tag",
    '--file', (Join-Path $context 'Dockerfile'), '--no-logs', $context)
if ($run.status -ne 'Succeeded') {
    throw "Image build $($run.runId) ended with status $($run.status). See: az acr task logs -r $($outputs.registryName) --run-id $($run.runId)"
}
Write-Host "Built container-service:$tag"

Write-Step 'container-service chart (helm, through az aks command invoke)'
$values = Join-Path ([IO.Path]::GetTempPath()) ('container-service-values-' + [Guid]::NewGuid().ToString('N') + '.yaml')
Write-UnixFile $values @"
istioRevision: $($outputs.istioRevision)
image:
  repository: $($outputs.registryLoginServer)/container-service
  tag: "$tag"
"@
try {
    # --wait stays below the five minutes az waits for a command.
    $logs = Invoke-AksScript $ResourceGroup $outputs.aksName -Attach @{
        'chart'       = (Join-Path $script:RepoRoot 'charts\container-service')
        'values.yaml' = $values
    } -Script @'
helm upgrade --install container-service ./chart --namespace default --values values.yaml --wait --timeout 4m
kubectl get pods -n container-service -o wide
'@
    Write-Host $logs
}
finally { Remove-Item -Force $values }

Write-Step 'Deployed'
Write-Host "Resource group : $ResourceGroup"
Write-Host "Cluster        : $($outputs.aksName)"
Write-Host "Registry       : $($outputs.registryLoginServer)"
Write-Host "Next           : .\scripts\verify.ps1 -ResourceGroup $ResourceGroup"
