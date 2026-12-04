<#
.SYNOPSIS
Deploys the PoC: certificates, Azure resources (Bicep, including external-service's App Service, its
Key Vault, Application Gateway, API Management, and the NSGs that admit only external-service's
outbound addresses to AGC and to Application Gateway), then closes API Management to the internet and
gives it its routes, the container-service image (az acr build), inside the private cluster with
`az aks command invoke` the ALB Controller, its Service Mesh Extension, the container-service chart,
the TLS Secrets AGC and the Istio ingress gateway use and that gateway's private load balancer, and
the external-service code. As soon as API Management can reach the ingress gateway, it is checked that
it validates the gateway's certificate against the private CA and presents its client certificate; the
script stops if not. Safe to run again.

.PARAMETER OperatorIpAddress
Limits browsing to external-service to this public IPv4 address. Left out, anyone may browse to it;
a later run without it opens it again.

.PARAMETER ConfirmSubscriptionId
Skips the prompt. Must be exactly the id of the subscription az is currently set to.
#>
[CmdletBinding()]
param(
    [string]$ResourceGroup = 'rg-aks-ingress-poc',
    [string]$Location = 'australiaeast',
    [string]$IstioRevision = 'asm-1-30',
    [string]$OperatorIpAddress,
    [string]$ConfirmSubscriptionId
)

. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'ingress-gateway.ps1')
. (Join-Path $PSScriptRoot 'api-management.ps1')

if ($OperatorIpAddress) {
    $parsed = $null
    if (-not [Net.IPAddress]::TryParse($OperatorIpAddress, [ref]$parsed) -or $parsed.ToString() -ne $OperatorIpAddress -or
        $parsed.AddressFamily -ne 'InterNetwork') {
        throw "-OperatorIpAddress '$OperatorIpAddress' is not an IPv4 address."
    }
}

Write-Step 'Target'
Select-PocSubscription -RequireConfirmation -ConfirmSubscriptionId $ConfirmSubscriptionId `
    -Action "This creates billable resources in resource group '$ResourceGroup' ($Location), including a private AKS cluster with two Standard_D4s_v5 nodes, Application Gateway for Containers, an Application Gateway Standard_v2 (autoscaling from 2, billed while it exists) with its public IP address, an internal load balancer for the Istio ingress gateway, API Management Standard v2 with one unit (the largest item, about A`$1.44 an hour at the list price of December 2026) with its private endpoint and two private DNS zones, an App Service B1 plan and a Key Vault."

Write-Step 'Checks'
$groupExists = Test-ResourceGroup $ResourceGroup
if ($groupExists) { Assert-PocResourceGroup $ResourceGroup }

foreach ($provider in 'Microsoft.ContainerService', 'Microsoft.ContainerRegistry', 'Microsoft.Network', 'Microsoft.ManagedIdentity',
    'Microsoft.ServiceNetworking', 'Microsoft.NetworkFunction', 'Microsoft.Web', 'Microsoft.KeyVault', 'Microsoft.ApiManagement') {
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

# Said now rather than after a quarter of an hour of creating resources.
$deletedApim = @(Get-PocDeletedApiManagements $ResourceGroup)
if ($deletedApim.Count -gt 0) {
    throw "A soft-deleted API Management service holds the name this deployment needs: $(($deletedApim | ForEach-Object { $_.Name }) -join ', '). Run .\scripts\teardown.ps1, which purges it."
}
# A service that has been closed to the internet stays closed: the deployment is told what it has.
$apimPublicAccess = 'Enabled'
if ($groupExists) {
    foreach ($service in @(Get-PocApiManagements $ResourceGroup)) {
        if ((Get-ArmResource $service.id).properties.publicNetworkAccess -eq 'Disabled') { $apimPublicAccess = 'Disabled' }
    }
}

Write-Step 'Certificates'
& (Join-Path $PSScriptRoot 'new-certificates.ps1')

Write-Step "Resource group $ResourceGroup"
if (-not $groupExists) {
    Invoke-Az @('group', 'create', '-n', $ResourceGroup, '-l', $Location, '--tags', "$($script:PocTagName)=$($script:PocTagValue)", '-o', 'none') | Out-Null
}

Write-Step 'Azure resources (Bicep; a new environment takes around 25 minutes)'
# The certificates for Key Vault go in a parameters file, so that no key appears on a command line.
$parametersFile = Join-Path ([IO.Path]::GetTempPath()) ('aks-ingress-poc-parameters-' + [Guid]::NewGuid().ToString('N') + '.json')
try {
    $parameters = @{
        '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
        contentVersion = '1.0.0.0'
        parameters     = @{
            tags                      = @{ value = @{ $script:PocTagName = $script:PocTagValue } }
            clientCertificatePem      = @{ value = Read-CertificateFile 'client.pem' }
            rogueClientCertificatePem = @{ value = Read-CertificateFile 'rogue-client.pem' }
            caCertificatePem          = @{ value = Read-CertificateFile 'ca.crt' }
            pattern2CertificatePfx      = @{ value = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $script:CertificateDirectory 'pattern-2-origin.pfx'))) }
            pattern2CertificatePassword = @{ value = Read-CertificateFile 'pattern-2-origin.pfx.password' }
            pattern3CertificatePfx      = @{ value = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $script:CertificateDirectory 'pattern-3-origin.pfx'))) }
            pattern3CertificatePassword = @{ value = Read-CertificateFile 'pattern-3-origin.pfx.password' }
        }
    }
    [IO.File]::WriteAllText($parametersFile, ($parameters | ConvertTo-Json -Depth 5))
    Invoke-Az @('deployment', 'group', 'create', '-g', $ResourceGroup, '-n', $script:DeploymentName,
        '--template-file', (Join-Path $script:RepoRoot 'infra\main.bicep'),
        '--parameters', "@$parametersFile",
        '--parameters', "location=$Location", "istioRevision=$IstioRevision", "agcHostname=$($script:PocHostname)",
        "pattern2Hostname=$($script:PocPattern2Hostname)", "pattern2IngressHostname=$($script:PocPattern2IngressHostname)",
        "pattern3Hostname=$($script:PocPattern3Hostname)", "pattern3IngressHostname=$($script:PocPattern3IngressHostname)",
        "apimPublicNetworkAccess=$apimPublicAccess",
        "albNamespace=$($script:AlbNamespace)", "operatorIpAddress=$OperatorIpAddress", '-o', 'none') | Out-Null
}
finally { Remove-Item -Force $parametersFile -ErrorAction SilentlyContinue }
$outputs = Get-PocOutputs $ResourceGroup

# In this order, so that API Management has no route while the internet can call it.
Write-Step "API Management $($outputs.apimName): disabling public network access"
Disable-PocApimPublicAccess $ResourceGroup $outputs.apimName

Write-Step "API Management $($outputs.apimName): client certificate, backends and routes"
Publish-PocApimApi $ResourceGroup $outputs.apimName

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
pattern2:
  ingressHostname: $($script:PocPattern2IngressHostname)
  callerCidr: $($outputs.appGatewaySubnetPrefix)
pattern3:
  ingressHostname: $($script:PocPattern3IngressHostname)
  callerCidr: $($outputs.apimIntegrationSubnetPrefix)
  callerName: $($script:PocApimClientName)
"@
try {
    # --wait stays below the five minutes az waits for a command.
    $install = @'
helm upgrade --install container-service ./chart --namespace default --values values.yaml --wait --timeout 3m
# The CA goes first: the listener cannot serve before its certificate exists, and by then the CA
# it verifies clients against is there too.
kubectl create secret generic agc-client-ca -n __NAMESPACE__ --from-file=ca.crt=ca.crt \
  --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f -
kubectl create secret tls agc-listener-tls -n __NAMESPACE__ --cert=server.crt --key=server.key \
  --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f -
# The Istio ingress gateway reads the Secrets of its own namespace.
kubectl create secret tls ingress-pattern-2-tls -n __INGRESS_NAMESPACE__ \
  --cert=pattern-2-ingress.crt --key=pattern-2-ingress.key \
  --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f -
# Pattern 3's entry also verifies its caller, against ca.crt.
kubectl create secret generic ingress-pattern-3-tls -n __INGRESS_NAMESPACE__ \
  --from-file=tls.crt=pattern-3-ingress.crt --from-file=tls.key=pattern-3-ingress.key --from-file=ca.crt=ca.crt \
  --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f -
kubectl get pods -n __NAMESPACE__ -o wide
'@ -creplace '__NAMESPACE__', (Get-ChartValue 'namespace') -creplace '__INGRESS_NAMESPACE__', (Get-ChartValue 'ingressNamespace')
    $logs = Invoke-AksScript $ResourceGroup $outputs.aksName $install -Attach @{
        'chart'       = (Join-Path $script:RepoRoot 'charts\container-service')
        'values.yaml' = $values
        # Only what AGC and the ingress gateway need: no client key and nothing of the rogue CA goes
        # to the cluster.
        'ca.crt'      = (Join-Path $script:CertificateDirectory 'ca.crt')
        'server.crt'  = (Join-Path $script:CertificateDirectory 'server.crt')
        'server.key'  = (Join-Path $script:CertificateDirectory 'server.key')
        'pattern-2-ingress.crt' = (Join-Path $script:CertificateDirectory 'pattern-2-ingress.crt')
        'pattern-2-ingress.key' = (Join-Path $script:CertificateDirectory 'pattern-2-ingress.key')
        'pattern-3-ingress.crt' = (Join-Path $script:CertificateDirectory 'pattern-3-ingress.crt')
        'pattern-3-ingress.key' = (Join-Path $script:CertificateDirectory 'pattern-3-ingress.key')
    }
    Write-Host $logs
}
finally { Remove-Item -Force $values }

Write-Step "Istio internal ingress gateway at $($outputs.ingressPrivateIp)"
Write-Host (Set-PocIngressGateway $ResourceGroup $outputs.aksName $outputs.ingressSubnetName $outputs.ingressPrivateIp $outputs.istioRevision)

# As early as it can be asked: pattern 3 rests on this combination, and API Management is the most
# expensive thing deployed.
Write-Step 'Early check: API Management validates the ingress gateway against the private CA and presents its client certificate'
for ($attempt = 1; ; $attempt++) {
    try {
        Write-Host (Test-PocApimBackend $ResourceGroup $outputs.aksName $outputs.apimGatewayHost).Detail
        break
    }
    catch {
        if ($attempt -ge 2) {
            throw "The early check of pattern 3 failed. The environment is still there and billed: look into it now or run .\scripts\teardown.ps1. Certificate validation is not to be switched off; if Standard v2 cannot do both, that is a decision for the owner of the PoC (ticket 04, under Comments, says how to see why).`n$($_.Exception.Message)"
        }
        Write-Host "Not yet, trying once more: $($_.Exception.Message)"
    }
}

Write-Step 'Waiting for AGC to take up the configuration'
Wait-AgcConfiguration $ResourceGroup $outputs.aksName | Out-Null

Write-Step 'Waiting for Application Gateway to find the ingress gateway and API Management healthy'
Wait-AppGatewayBackend $ResourceGroup $outputs.appGatewayName 'pattern-2'
Wait-AppGatewayBackend $ResourceGroup $outputs.appGatewayName 'pattern-3'

Write-Step 'external-service: certificates from Key Vault'
$app = Invoke-AzJson @('webapp', 'show', '-g', $ResourceGroup, '-n', $outputs.externalServiceName)
# The app's role on the vault can take a few minutes to take effect; until then it is asked to retry.
for ($attempt = 1; ; $attempt++) {
    $references = @(Get-KeyVaultReferences $app.id)
    $unresolved = @($references | Where-Object { $_.properties.status -ne 'Resolved' })
    if ($references.Count -eq 3 -and $unresolved.Count -eq 0) { break }
    $state = ($unresolved | ForEach-Object { "$($_.name): $($_.properties.status) $($_.properties.details)" }) -join "`n"
    if ($attempt -ge 20) { throw "App Service has not read the certificates from Key Vault:`n$state" }
    Write-Host "Waiting for App Service to read the certificates.`n$state"
    Start-Sleep -Seconds 30
    Invoke-Az @('rest', '--method', 'post', '--url', "https://management.azure.com$($app.id)/config/configreferences/appsettings/refresh?api-version=2022-03-01", '-o', 'none') | Out-Null
}
Write-Host 'The three certificate settings are resolved.'

Write-Step 'external-service code (dotnet publish, zip deploy)'
$work = Join-Path ([IO.Path]::GetTempPath()) ('aks-ingress-poc-package-' + [Guid]::NewGuid().ToString('N'))
try {
    $published = Join-Path $work 'app'
    Publish-ExternalService $published
    $package = Join-Path $work 'external-service.zip'
    New-ZipPackage $published $package
    # No runtime status tracking: it has reported a failed start for a site that did start. The next
    # step judges the app by what it answers.
    Invoke-Az @('webapp', 'deploy', '-g', $ResourceGroup, '-n', $outputs.externalServiceName,
        '--src-path', $package, '--type', 'zip', '--track-status', 'false', '-o', 'none') | Out-Null
}
finally { Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue }

Write-Step 'Waiting for external-service to reach container-service through AGC'
Wait-ExternalService $outputs.externalServiceUrl

Write-Step 'Waiting for external-service to reach container-service through ingress pattern 2'
Wait-ExternalService "$($outputs.externalServiceUrl)/?ingress-pattern=2" -Through 'ingress pattern 2'

Write-Step 'Waiting for external-service to reach container-service through ingress pattern 3'
Wait-ExternalService "$($outputs.externalServiceUrl)/?ingress-pattern=3" -Through 'ingress pattern 3'

Write-Step 'Deployed'
Write-Host "Resource group : $ResourceGroup"
Write-Host "Cluster        : $($outputs.aksName)"
Write-Host "Registry       : $($outputs.registryLoginServer)"
Write-Host "AGC frontend   : $($outputs.agcFrontendFqdn) (TLS name $($script:PocHostname), client certificate required, from external-service only)"
Write-Host "App Gateway    : $($outputs.appGatewayPublicIp) (pattern 2, TLS name $($script:PocPattern2Hostname), client certificate required, from external-service only)"
Write-Host "                 pattern 3 on the same address, TLS name $($script:PocPattern3Hostname)"
Write-Host "API Management : $($outputs.apimGatewayHost) (private endpoint only; pattern 3)"
Write-Host "Ingress gateway: $($outputs.ingressPrivateIp) (private; pattern 2 from Application Gateway's subnet $($outputs.appGatewaySubnetPrefix) only, pattern 3 from API Management's $($outputs.apimIntegrationSubnetPrefix) with its client certificate only)"
Write-Host "Key Vault      : $($outputs.keyVaultName)"
$access = if ($OperatorIpAddress) { "only from $OperatorIpAddress" } else { 'open to anyone' }
Write-Host "external-service: $($outputs.externalServiceUrl) ($access)"
Write-Host "Certificates   : $($script:CertificateDirectory)"
Write-Host "Next           : .\scripts\verify.ps1 -ResourceGroup $ResourceGroup"
