<#
.SYNOPSIS
Deploys the PoC: certificates, Azure resources (Bicep), the container-service image (az acr build),
and, inside the private cluster with `az aks command invoke`, the ALB Controller, its Service Mesh
Extension, the container-service chart and the two TLS Secrets AGC uses. Safe to run again.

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

foreach ($provider in 'Microsoft.ContainerService', 'Microsoft.ContainerRegistry', 'Microsoft.Network', 'Microsoft.ManagedIdentity',
    'Microsoft.ServiceNetworking', 'Microsoft.NetworkFunction') {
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

Write-Step 'Certificates'
& (Join-Path $PSScriptRoot 'new-certificates.ps1')

Write-Step "Resource group $ResourceGroup"
if (-not $groupExists) {
    Invoke-Az @('group', 'create', '-n', $ResourceGroup, '-l', $Location, '--tags', "$($script:PocTagName)=$($script:PocTagValue)", '-o', 'none') | Out-Null
}

Write-Step 'Azure resources (Bicep; a new environment takes around 15 minutes)'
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

Write-Step "ALB Controller $($script:AlbVersion)"
# The release lives in its own namespace; the chart creates the one the controller runs in.
$logs = Invoke-AksScript $ResourceGroup $outputs.aksName (@'
helm upgrade --install alb-controller __REPOSITORY__/alb-controller --version __VERSION__ \
  --namespace alb-helm --create-namespace \
  --set albController.namespace=__NAMESPACE__ \
  --set albController.podIdentity.clientID=__CLIENT_ID__ \
  --wait --timeout 4m >/dev/null
helm list -n alb-helm
kubectl get deployments -n __NAMESPACE__
'@ -creplace '__REPOSITORY__', $script:AlbChartRepository -creplace '__VERSION__', $script:AlbVersion `
    -creplace '__NAMESPACE__', $script:AlbNamespace -creplace '__CLIENT_ID__', $outputs.albIdentityClientId)
Write-Host $logs

Write-Step "Service Mesh Extension $($script:AlbVersion)"
# Never `helm upgrade` this release: the chart's post-upgrade hook removes the namespace's mesh label
# and the client certificate Secret the extension maintains. An installation that already matches
# is left alone; anything else is uninstalled and installed afresh.
$logs = Invoke-AksScript $ResourceGroup $outputs.aksName (@'
installed=$(helm list -n __NAMESPACE__ --all -o json | jq -r '.[] | select(.name=="__RELEASE__") | "\(.status) \(.chart)"')
revision=''
if [ -n "$installed" ]; then
  revision=$(helm get values __RELEASE__ -n __NAMESPACE__ -o json | jq -r '.albServiceMeshExtension.istioExtension.revision // ""')
fi
if [ "$installed" = "deployed __RELEASE__-__VERSION__" ] && [ "$revision" = "__ISTIO__" ]; then
  echo "Left as it is: $installed (revision $revision)"
else
  if [ -n "$installed" ]; then
    echo "Replacing: $installed (revision $revision)"
    helm uninstall __RELEASE__ -n __NAMESPACE__ --wait --timeout 90s >/dev/null
  fi
  helm install __RELEASE__ __REPOSITORY__/__RELEASE__ --version __VERSION__ --namespace __NAMESPACE__ \
    --set albServiceMeshExtension.istioExtension.revision=__ISTIO__ --wait --timeout 3m >/dev/null
  echo "Installed __RELEASE__ __VERSION__ (revision __ISTIO__)"
fi
kubectl rollout status deployment/alb-controller-istio-extension -n __NAMESPACE__ --timeout=30s
kubectl get pods -n __NAMESPACE__
'@ -creplace '__REPOSITORY__', $script:AlbChartRepository -creplace '__VERSION__', $script:AlbVersion `
    -creplace '__NAMESPACE__', $script:AlbNamespace -creplace '__RELEASE__', $script:MeshExtensionRelease `
    -creplace '__ISTIO__', $outputs.istioRevision)
Write-Host $logs

Write-Step 'container-service chart and TLS Secrets (helm and kubectl, through az aks command invoke)'
$values = Join-Path ([IO.Path]::GetTempPath()) ('container-service-values-' + [Guid]::NewGuid().ToString('N') + '.yaml')
Write-UnixFile $values @"
istioRevision: $($outputs.istioRevision)
image:
  repository: $($outputs.registryLoginServer)/container-service
  tag: "$tag"
hostname: $($script:PocHostname)
agc:
  resourceId: $($outputs.agcId)
  frontendName: $($outputs.agcFrontendName)
"@
try {
    # --wait stays below the five minutes az waits for a command.
    $logs = Invoke-AksScript $ResourceGroup $outputs.aksName -Attach @{
        'chart'       = (Join-Path $script:RepoRoot 'charts\container-service')
        'values.yaml' = $values
        # Only what AGC needs: no client key and nothing of the rogue CA goes to the cluster.
        'ca.crt'      = (Join-Path $script:CertificateDirectory 'ca.crt')
        'server.crt'  = (Join-Path $script:CertificateDirectory 'server.crt')
        'server.key'  = (Join-Path $script:CertificateDirectory 'server.key')
    } -Script @'
helm upgrade --install container-service ./chart --namespace default --values values.yaml --wait --timeout 3m
# The CA goes first: the listener cannot serve before its certificate exists, and by then the CA
# it verifies clients against is there too.
kubectl create secret generic agc-client-ca -n container-service --from-file=ca.crt=ca.crt \
  --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f -
kubectl create secret tls agc-listener-tls -n container-service --cert=server.crt --key=server.key \
  --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f -
kubectl get pods -n container-service -o wide
'@
    Write-Host $logs
}
finally { Remove-Item -Force $values }

Write-Step 'Waiting for AGC to take up the configuration'
Wait-AgcConfiguration $ResourceGroup $outputs.aksName | Out-Null

Write-Step 'Deployed'
Write-Host "Resource group : $ResourceGroup"
Write-Host "Cluster        : $($outputs.aksName)"
Write-Host "Registry       : $($outputs.registryLoginServer)"
Write-Host "AGC frontend   : $($outputs.agcFrontendFqdn) (TLS name $($script:PocHostname), client certificate required)"
Write-Host "Certificates   : $($script:CertificateDirectory)"
Write-Host "Next           : .\scripts\verify.ps1 -ResourceGroup $ResourceGroup"
