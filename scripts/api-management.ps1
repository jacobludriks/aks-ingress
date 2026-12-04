# What deploy.ps1, verify.ps1 and teardown.ps1 need for ingress pattern 3's API Management. Dot-source
# after common.ps1. Written for Windows PowerShell 5.1.

# The name infra/main.bicep gives the service begins so; the rest is derived from the resource group.
$script:ApimNamePrefix = 'apim-aks-ingress-poc-'
$script:ApimApiVersion = '2024-05-01'

# The API Management services of the resource group, which must exist.
function Get-PocApiManagements([string]$ResourceGroup) {
    return @(Invoke-AzJson @('resource', 'list', '-g', $ResourceGroup, '--resource-type', 'Microsoft.ApiManagement/service') |
            ForEach-Object { $_ })
}

function Get-ArmResource([string]$Id, [string]$ApiVersion = $script:ApimApiVersion) {
    return (Invoke-AzJson @('rest', '--method', 'get', '--url', "https://management.azure.com$($Id)?api-version=$($ApiVersion)"))
}

# Services deleted from the PoC resource group but not yet purged. Azure keeps them for 48 hours,
# during which their names cannot be used again. A deleted service shows no tags, so ownership is
# judged by where it was and what it was called.
function Get-PocDeletedApiManagements([string]$ResourceGroup) {
    $prefix = "/subscriptions/$($script:SubscriptionId)/resourceGroups/$ResourceGroup/providers/Microsoft.ApiManagement/service/$($script:ApimNamePrefix)"
    foreach ($service in @(Invoke-AzJson @('apim', 'deletedservice', 'list') | ForEach-Object { $_ })) {
        # az lists the properties either on the object or under "properties".
        $holder = $service
        if (-not $service.PSObject.Properties['serviceId']) { $holder = $service.properties }
        if (([string]$holder.serviceId).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
            New-Object psobject -Property @{
                Name     = $service.name
                Location = ([string]$service.location -replace ' ', '').ToLowerInvariant()
            }
        }
    }
}

# Azure refuses to disable public network access on a service being created, and wants a private
# endpoint first. Does nothing to a service that is already closed.
function Disable-PocApimPublicAccess([string]$ResourceGroup, [string]$Name, [int]$TimeoutMinutes = 20, [int]$PauseSeconds = 20) {
    $id = "/subscriptions/$($script:SubscriptionId)/resourceGroups/$ResourceGroup/providers/Microsoft.ApiManagement/service/$Name"
    $service = Get-ArmResource $id
    if ($service.properties.publicNetworkAccess -eq 'Disabled') {
        Write-Host "$Name already has public network access disabled."
        return
    }
    $body = Join-Path ([IO.Path]::GetTempPath()) ('aks-ingress-poc-apim-' + [Guid]::NewGuid().ToString('N') + '.json')
    [IO.File]::WriteAllText($body, '{"properties":{"publicNetworkAccess":"Disabled"}}')
    $until = (Get-Date).AddMinutes($TimeoutMinutes)
    try {
        $asked = $false
        while ($true) {
            if (-not $asked) {
                # Refused while the service is still taking up an earlier change; asked again then.
                try {
                    Invoke-Az @('rest', '--method', 'patch', '--url', "https://management.azure.com$($id)?api-version=$($script:ApimApiVersion)", '--body', "@$body", '-o', 'none') | Out-Null
                    $asked = $true
                }
                catch { Write-Host "Not accepted yet: $($_.Exception.Message)" }
            }
            Start-Sleep -Seconds $PauseSeconds
            $service = Get-ArmResource $id
            $state = "public network access $($service.properties.publicNetworkAccess), $($service.properties.provisioningState)"
            if ($service.properties.publicNetworkAccess -eq 'Disabled' -and $service.properties.provisioningState -eq 'Succeeded') {
                Write-Host "$($Name): $state"
                return
            }
            if ((Get-Date) -gt $until) { throw "API Management $Name is not closed to the internet after $TimeoutMinutes minutes: $state" }
            Write-Host "Not yet: $state"
        }
    }
    finally { Remove-Item -Force $body -ErrorAction SilentlyContinue }
}

# The SHA-1 thumbprint of a certificate in the certificate directory, as API Management names issuers.
function Get-CertificateThumbprint([string]$Name) {
    return (New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (Join-Path $script:CertificateDirectory $Name)).Thumbprint
}

# Gives API Management its client certificate, backends, APIs and policies (infra/api-management-api.bicep).
function Publish-PocApimApi([string]$ResourceGroup, [string]$Name) {
    $parametersFile = Join-Path ([IO.Path]::GetTempPath()) ('aks-ingress-poc-apim-parameters-' + [Guid]::NewGuid().ToString('N') + '.json')
    try {
        # In a file, so that no key or password appears on a command line.
        $parameters = @{
            '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
            contentVersion = '1.0.0.0'
            parameters     = @{
                serviceName               = @{ value = $Name }
                ingressHostname           = @{ value = $script:PocPattern3IngressHostname }
                caThumbprint              = @{ value = Get-CertificateThumbprint 'ca.crt' }
                otherCaThumbprint         = @{ value = Get-CertificateThumbprint 'rogue-ca.crt' }
                clientCertificatePfx      = @{ value = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $script:CertificateDirectory 'apim-client.pfx'))) }
                clientCertificatePassword = @{ value = Read-CertificateFile 'apim-client.pfx.password' }
            }
        }
        [IO.File]::WriteAllText($parametersFile, ($parameters | ConvertTo-Json -Depth 5))
        Invoke-Az @('deployment', 'group', 'create', '-g', $ResourceGroup, '-n', "$($script:DeploymentName)-api",
            '--template-file', (Join-Path $script:RepoRoot 'infra\api-management-api.bicep'),
            '--parameters', "@$parametersFile", '-o', 'none') | Out-Null
    }
    finally { Remove-Item -Force $parametersFile -ErrorAction SilentlyContinue }
}

# Calls API Management's private endpoint from a temporary pod, first through the control API, whose
# backend accepts only another CA, then through the route. The route's backend requires validation
# against the private CA to pass and the ingress gateway requires the client certificate, so a page
# from the pod shows both; the control's failure shows that validation is really applied. The control
# comes first, so that no connection the route opened can serve it. Tries for a few minutes, as a new
# configuration takes a while to reach the gateway.
function Test-PocApimBackend([string]$ResourceGroup, [string]$Cluster, [string]$ApimHost, [int]$Attempts = 9) {
    $suffix = [Guid]::NewGuid().ToString('N').Substring(0, 8)
    $logs = Invoke-AksScript $ResourceGroup $Cluster (@'
trap 'kubectl delete namespace __OUTSIDE__ --ignore-not-found --wait=false >/dev/null' EXIT
kubectl create namespace __OUTSIDE__ >/dev/null
kubectl run probe -n __OUTSIDE__ --image=mcr.microsoft.com/azurelinux/base/core:3.0 --restart=Never --command -- sleep 600 >/dev/null
kubectl wait pod/probe -n __OUTSIDE__ --for=condition=Ready --timeout=90s >/dev/null
ask() {
  status=$(kubectl exec probe -n __OUTSIDE__ -- curl -sS -m 20 -o /tmp/body -w '%{http_code}' "https://__APIM__$1" 2>/dev/null) || true
  body=$(kubectl exec probe -n __OUTSIDE__ -- sh -c 'cat /tmp/body 2>/dev/null; rm -f /tmp/body' | tr '\r\n' '  ')
}
for attempt in $(seq __ATTEMPTS__); do
  ask /control-untrusted-ca/
  control_code=$status
  control_body=$body
  ask /
  case "$control_code" in 5??) if [ "$status" = "200" ]; then break; fi ;; esac
  # az waits about five minutes for a command, so the answer must be given well before that.
  if [ "$SECONDS" -gt 180 ]; then break; fi
  sleep 15
done
echo "apim_address=$(kubectl exec probe -n __OUTSIDE__ -- getent ahostsv4 __APIM__ | awk 'NR==1 {print $1}')"
echo "attempts=$attempt"
echo "control_code=$control_code"
echo "control_page=$(grep -c 'id="pod-name"' <<<"$control_body" || true)"
echo "control_body=$(cut -c1-300 <<<"$control_body")"
echo "route_code=$status"
echo "route_page=$(grep -c 'id="pod-name"' <<<"$body" || true)"
echo "route_body=$(cut -c1-300 <<<"$body")"
'@ -creplace '__OUTSIDE__', "probe-apim-$suffix" -creplace '__APIM__', $ApimHost -creplace '__ATTEMPTS__', "$Attempts")
    $value = @{}
    foreach ($key in 'apim_address', 'attempts', 'control_code', 'control_page', 'control_body', 'route_code', 'route_page', 'route_body') {
        $match = [regex]::Match($logs, "(?m)^$key=(.*?)\r?$")
        if (-not $match.Success) { throw "The probe did not report '$key'. Output:`n$logs" }
        $value[$key] = $match.Groups[1].Value.Trim()
    }
    $route = "route: HTTP $($value.route_code) $($value.route_body)"
    $control = "control (backend accepting only another CA): HTTP $($value.control_code) $($value.control_body)"
    if ($value.route_code -ne '200' -or $value.route_page -eq '0') {
        throw "API Management does not reach the pod through the ingress gateway.`n$route`n$control"
    }
    if ($value.control_code -notmatch '^5\d\d$' -or $value.control_page -ne '0') {
        throw "The control did not fail, so it is not shown that API Management validates the backend's certificate.`n$control`n$route"
    }
    return @{
        Address = $value.apim_address
        Detail  = "API Management at $($value.apim_address) returned the pod's page (attempt $($value.attempts)), and HTTP $($value.control_code) through the backend that accepts only another CA"
    }
}
