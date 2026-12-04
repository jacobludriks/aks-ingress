# The checks of ingress pattern 3: Application Gateway, then API Management, then the Istio internal
# ingress gateway, then the pod. Dot-sourced by verify.ps1 after verify-pattern-2.ps1, whose functions
# and findings it uses; it does not run alone. What pattern 2's checks establish of the Application
# Gateway, its NSG and the ingress gateway's load balancer holds for pattern 3, which shares them.

Write-Step 'Ingress pattern 3: Application Gateway, then API Management'

# Set once the valid certificate has got through pattern 3.
$script:Pattern3Succeeded = $false
$script:Pattern3Page = $null
$apimId = "/subscriptions/$($script:SubscriptionId)/resourceGroups/$ResourceGroup/providers/Microsoft.ApiManagement/service/$($outputs.apimName)"

Test-Criterion 'API Management is Standard v2 with one unit, reached by a private endpoint, closed to public network access and integrated with the VNet' {
    $service = Get-ArmResource $apimId
    $properties = $service.properties
    if ($service.sku.name -ne 'StandardV2' -or $service.sku.capacity -ne 1) { throw "The SKU is $($service.sku.name) with capacity $($service.sku.capacity), expected StandardV2 with 1." }
    if ($properties.publicNetworkAccess -ne 'Disabled') { throw "publicNetworkAccess is '$($properties.publicNetworkAccess)'." }
    if ($properties.virtualNetworkType -ne 'External') { throw "virtualNetworkType is '$($properties.virtualNetworkType)', expected External (outbound VNet integration)." }
    $subnet = [string]$properties.virtualNetworkConfiguration.subnetResourceId
    if (($subnet -split '/')[-1] -ne $outputs.apimIntegrationSubnetName) { throw "Outbound integration is with '$subnet', expected the subnet $($outputs.apimIntegrationSubnetName)." }
    $connections = @($properties.privateEndpointConnections | Where-Object { $_ })
    $approved = @($connections | Where-Object { $_.properties.privateLinkServiceConnectionState.status -eq 'Approved' })
    if ($approved.Count -ne 1) { throw "Expected one approved private endpoint connection, found $($approved.Count) of $($connections.Count)." }
    "$($outputs.apimName): StandardV2, 1 unit; public network access Disabled; one approved private endpoint connection; outbound through subnet $($outputs.apimIntegrationSubnetName)"
}

# Read from what is deployed, not from the template: anything added by hand fails it too.
Test-Criterion 'API Management only routes: no subscription key, token validation, rate limiting or caching, and it authenticates to the ingress gateway' {
    $preview = '2025-03-01-preview'
    $list = { param($path) @((Get-ArmResource "$apimId/$path").value | ForEach-Object { $_ }) }
    # Throws on any policy element that does something beyond routing.
    $judge = {
        param($path, [string[]]$allowed)
        foreach ($policy in (& $list "$path/policies")) {
            $document = [xml]$policy.properties.value
            $others = @($document.SelectNodes('//*') | ForEach-Object { $_.Name } | Where-Object { $allowed -notcontains $_ } | Sort-Object -Unique)
            if ($others.Count -gt 0) { throw "The policy at '$path' also has: $($others -join ', ').`n$($policy.properties.value)" }
        }
    }
    $structure = 'policies', 'inbound', 'backend', 'outbound', 'on-error'
    foreach ($policy in (& $list 'policies')) {
        $document = [xml]$policy.properties.value
        $others = @($document.SelectNodes('//*') | ForEach-Object { $_.Name } | Where-Object { ($structure + 'forward-request') -notcontains $_ } | Sort-Object -Unique)
        if ($others.Count -gt 0) { throw "The service-wide policy also has: $($others -join ', ').`n$($policy.properties.value)" }
    }
    $apis = @(& $list 'apis')
    foreach ($name in 'container-service', 'control-untrusted-ca') {
        $api = @($apis | Where-Object { $_.name -eq $name })
        if ($api.Count -ne 1) { throw "There is no API '$name'." }
        if ($api[0].properties.subscriptionRequired) { throw "API '$name' requires a subscription key." }
        & $judge "apis/$name" ($structure + 'base', 'set-backend-service')
        $operations = @(& $list "apis/$name/operations")
        $shape = ($operations | ForEach-Object { "$($_.properties.method) $($_.properties.urlTemplate)" }) -join ', '
        if ($shape -ne 'GET /*') { throw "API '$name' has the operations '$shape', expected 'GET /*'." }
        & $judge "apis/$name/operations/$($operations[0].name)" ($structure + 'base')
        $products = @(& $list "apis/$name/products")
        if ($products.Count -gt 0) { throw "API '$name' belongs to products: $(($products | ForEach-Object { $_.name }) -join ', ')" }
    }
    $ca = Get-CertificateThumbprint 'ca.crt'
    $backend = (Get-ArmResource "$apimId/backends/ingress" $preview).properties
    if ($backend.url -ne "https://$($script:PocPattern3IngressHostname)") { throw "The backend's URL is '$($backend.url)'." }
    if (-not $backend.tls.validateCertificateChain -or -not $backend.tls.validateCertificateName) { throw 'The backend does not validate both the chain and the name.' }
    $accepted = @($backend.tls.serverX509Names | Where-Object { $_ })
    if ($accepted.Count -ne 1 -or $accepted[0].name -ne $script:PocPattern3IngressHostname -or $accepted[0].issuerCertificateThumbprint -ne $ca) {
        throw "The backend does not accept exactly $($script:PocPattern3IngressHostname) issued by the private CA ($ca)."
    }
    if (@($backend.credentials.certificateIds | Where-Object { $_ }).Count -ne 1) { throw 'The backend presents no client certificate.' }
    $extra = @($apis | Where-Object { 'container-service', 'control-untrusted-ca' -notcontains $_.name } | ForEach-Object { $_.name })
    $note = if ($extra.Count -gt 0) { "; other APIs on the service: $($extra -join ', ')" } else { '' }
    "APIs without subscription keys or products, policies that only set the backend; backend $($backend.url) validates name and chain against issuer $ca and presents a client certificate$note"
}

# The same URL the private path uses, asked from outside the VNet. The call from inside it, below, is
# the control.
Test-Criterion 'API Management refuses a call from this machine over the internet' {
    Add-Type -AssemblyName System.Net.Http
    $client = New-Object Net.Http.HttpClient
    $client.Timeout = [TimeSpan]::FromSeconds(30)
    try {
        $response = $client.GetAsync("https://$($outputs.apimGatewayHost)/").GetAwaiter().GetResult()
        $body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        $status = [int]$response.StatusCode
    }
    finally { $client.Dispose() }
    if ($status -ne 403 -or (Get-ElementText $body 'pod-name') -or $body -match 'RBAC: access denied') {
        throw "Expected API Management itself to answer 403. HTTP $status`: $body"
    }
    "HTTP 403 from https://$($outputs.apimGatewayHost)/: $(($body -replace '\s+', ' ').Trim())"
}

Test-Criterion "API Management is reached privately, validates the ingress gateway's certificate against the private CA and presents its client certificate" {
    $result = Test-PocApimBackend $ResourceGroup $cluster $outputs.apimGatewayHost 3
    if (-not (Test-InRange $result.Address $outputs.apimEndpointSubnetPrefix)) {
        throw "Inside the VNet $($outputs.apimGatewayHost) resolves to $($result.Address), not into the private endpoint's subnet $($outputs.apimEndpointSubnetPrefix)."
    }
    $result.Detail
}

Test-Criterion 'Application Gateway sends pattern 3 to API Management and finds it healthy' {
    $id = "/subscriptions/$($script:SubscriptionId)/resourceGroups/$ResourceGroup/providers/Microsoft.Network/applicationGateways/$($outputs.appGatewayName)"
    $gateway = (Get-ArmResource $id '2025-03-01').properties
    $settings = @($gateway.backendHttpSettingsCollection | Where-Object { $_.name -eq 'pattern-3' })
    if ($settings.Count -ne 1 -or $settings[0].properties.hostName -ne $outputs.apimGatewayHost) { throw "There are no backend settings for pattern 3 that send $($outputs.apimGatewayHost)." }
    $servers = @(Get-AppGatewayBackendHealth $ResourceGroup $outputs.appGatewayName 'pattern-3')
    $report = ($servers | ForEach-Object { "$($_.Address) $($_.Health) $($_.Log)" }) -join "`n      "
    if ($servers.Count -ne 1 -or $servers[0].Address -ne $outputs.apimGatewayHost -or $servers[0].Health -ne 'Healthy') {
        throw "Expected the one backend $($outputs.apimGatewayHost) to be Healthy:`n      $report"
    }
    $report
}

# From a pod outside the mesh, with each certificate in turn, over TLS 1.2: under TLS 1.3 the request
# is already on its way when the gateway rejects the certificate, and curl then often reports only a
# broken pipe. The gateway ends the handshake for any but API Management's; with that one the
# handshake completes and the caller's address is refused,
# which is also the control for the others. The keys go only into this short-lived probe pod.
Test-Criterion "The ingress gateway refuses pattern 3 without API Management's client certificate, and from outside its subnet even with it" {
    $files = 'ca.crt', 'client.pem', 'rogue-client.pem', 'apim-client.pem'
    $attach = @{}
    foreach ($file in $files) { $attach[$file] = Join-Path $script:CertificateDirectory $file }
    $logs = Invoke-AksScript $ResourceGroup $cluster (@'
trap 'kubectl delete namespace __OUTSIDE__ --ignore-not-found --wait=false >/dev/null' EXIT
kubectl create namespace __OUTSIDE__ >/dev/null
kubectl run probe -n __OUTSIDE__ --image=__IMAGE__ --restart=Never --command -- sleep 300 >/dev/null
kubectl wait pod/probe -n __OUTSIDE__ --for=condition=Ready --timeout=90s >/dev/null
for file in ca.crt client.pem rogue-client.pem apim-client.pem; do
  kubectl exec -i probe -n __OUTSIDE__ -- sh -c "cat > /tmp/$file" < $file
done
ask() {
  label=$1
  shift
  code=0
  status=$(kubectl exec probe -n __OUTSIDE__ -- curl -sS -m 15 --tls-max 1.2 --cacert /tmp/ca.crt --resolve __HOST__:443:__ADDRESS__ -o /tmp/body -w '%{http_code}' "$@" https://__HOST__/ 2>/tmp/error) || code=$?
  echo "${label}_exit=$code"
  echo "${label}_code=$status"
  echo "${label}_error=$(tr '\r\n' '  ' </tmp/error | cut -c1-300)"
  echo "${label}_body=$(kubectl exec probe -n __OUTSIDE__ -- sh -c 'cat /tmp/body 2>/dev/null; rm -f /tmp/body' | tr '\r\n' '  ' | cut -c1-200)"
}
ask none
ask edge --cert /tmp/client.pem
ask rogue --cert /tmp/rogue-client.pem
ask apim --cert /tmp/apim-client.pem
'@ -creplace '__OUTSIDE__', "probe-ingress3-$suffix" -creplace '__IMAGE__', $probeImage -creplace '__HOST__', $script:PocPattern3IngressHostname -creplace '__ADDRESS__', $outputs.ingressPrivateIp) `
        -Attach $attach
    $lines = foreach ($case in @(
            @{ Key = 'none'; With = 'no client certificate' }
            @{ Key = 'edge'; With = "external-service's certificate, from the same CA" }
            @{ Key = 'rogue'; With = 'a certificate from the rogue CA' }
        )) {
        $exit = Get-ProbeValue $logs "$($case.Key)_exit"
        $status = Get-ProbeValue $logs "$($case.Key)_code"
        $said = Get-ProbeValue $logs "$($case.Key)_error"
        if ($exit -eq '0' -or $status -ne '000' -or $said -notmatch 'alert') { throw "With $($case.With), expected the gateway to end the handshake with a TLS alert. curl exit $exit, HTTP $status.`n$logs" }
        "With $($case.With): curl exit $exit, $said"
    }
    $status = Get-ProbeValue $logs 'apim_code'
    $body = Get-ProbeValue $logs 'apim_body'
    if ((Get-ProbeValue $logs 'apim_exit') -ne '0' -or $status -ne '403' -or $body -notmatch 'RBAC: access denied') {
        throw "With API Management's certificate from outside its subnet, expected TLS to complete and 403 'RBAC: access denied'.`n$logs"
    }
    (@($lines) + "With API Management's certificate: HTTP 403 $body") -join "`n      "
}

# The detail lists every header the pod received: the record of what this route really sends.
Test-Criterion 'Pattern 3: a request through external-service succeeds and shows the full client chain' {
    if (-not $script:WebApp) { throw 'external-service was not found.' }
    $operator = $OperatorIpAddress
    if (-not $operator) { $operator = ([string](Invoke-RestMethod 'https://api.ipify.org' -TimeoutSec 30)).Trim() }
    $result = Invoke-TestMode $outputs.externalServiceUrl 'valid' @{ 'X-Forwarded-For' = '192.0.2.1'; 'True-Client-IP' = '192.0.2.2'; 'X-Ingress-Pattern' = '2' } 3
    if ($result.Outcome -ne 'http' -or $result.OriginStatus -ne '200') { throw (Format-Result $result) }
    $pod = Get-ElementText $result.Received 'pod-name'
    if (-not $pod -or ($script:PodName -and $pod -ne $script:PodName)) { throw "The page names pod '$pod', expected '$($script:PodName)'." }
    $script:Pattern3Succeeded = $true
    $script:Pattern3Page = $result.Received

    $hops = @(Get-Hops $result.Received)
    $route = ($hops | ForEach-Object { "$($_.Address)  $($_.Label)" }) -join "`n      "
    $headers = (Get-ReceivedHeaderLines $result.Received) -join "`n      "
    $seen = "Hops:`n      $route`n      Headers received:`n      $headers"
    if ($hops.Count -ne 6) { throw "Expected six hops (supplied by the browser, end user, external-service, Application Gateway twice, API Management). $seen" }
    # Which of the proxies append the port is part of what is to be observed.
    $addresses = @($hops | ForEach-Object { $_.Address -replace '^([\d.]+):\d+$', '$1' })
    if ($addresses[0] -ne '192.0.2.1' -or $hops[0].Label -notmatch '^Untrusted') { throw "The address the browser supplied is not shown as untrusted. $seen" }
    if ($addresses[1] -ne $operator -or $hops[1].Label -notmatch '^End user') { throw "Expected this machine ($operator) as the end user. $seen" }
    if ((Get-OutboundAddresses $script:WebApp) -notcontains $addresses[2] -or $hops[2].Label -notmatch '^external-service outbound .*Application Gateway') { throw "The third hop is not an outbound address of external-service. $seen" }
    if (-not (Test-InRange $addresses[3] $outputs.appGatewaySubnetPrefix) -or $hops[3].Label -notmatch '^Application Gateway address \(appended by API Management\)') { throw "The fourth hop is not an address in Application Gateway's subnet $($outputs.appGatewaySubnetPrefix). $seen" }
    if ($addresses[4] -ne $addresses[3] -or $hops[4].Label -notmatch '^Application Gateway address .*second time') { throw "The fifth hop does not repeat Application Gateway's address. $seen" }
    if (-not (Test-InRange $addresses[5] $outputs.apimIntegrationSubnetPrefix) -or $hops[5].Label -notmatch '^API Management address') { throw "The rightmost hop is not an address in API Management's subnet $($outputs.apimIntegrationSubnetPrefix). $seen" }
    $pattern = Get-ElementText $result.Received 'ingress-pattern'
    if ($pattern -notmatch '^Pattern 3:') { throw "The page names '$pattern', expected pattern 3." }
    $trueClient = Get-ElementText $result.Received 'true-client-ip'
    if ($trueClient -ne $operator) { throw "True-Client-IP is '$trueClient', expected '$operator'." }
    "HTTP 200 through Application Gateway and API Management, served by pod $pod. $seen"
}

Test-Criterion "Pattern 3: the pod sees the ingress gateway's mesh identity in X-Forwarded-Client-Cert" {
    if (-not $script:Pattern3Succeeded) { throw 'No page, because the valid call failed.' }
    if (-not $script:IngressServiceAccount) { throw "The ingress gateway's service account is not known, because its check failed." }
    $identity = "spiffe://cluster.local/ns/$ingressNamespace/sa/$($script:IngressServiceAccount)"
    $header = Get-ElementText $script:Pattern3Page 'x-forwarded-client-cert'
    if ($header -notmatch [regex]::Escape("URI=$identity") + '(;|,|$)') { throw "Expected URI=$identity, got: $header" }
    $header
}

Test-ApplicationGatewayRefusals 3 $script:PocPattern3Hostname $script:Pattern3Succeeded
