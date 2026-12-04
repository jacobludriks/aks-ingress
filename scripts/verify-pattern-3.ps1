# The checks of ingress pattern 3: Application Gateway, then API Management, then the Istio internal
# ingress gateway, then the pod. Dot-sourced by verify.ps1 after verify-pattern-2.ps1, whose functions
# and findings it uses; it does not run alone. What pattern 2's checks establish of the Application
# Gateway, its NSG and the ingress gateway's load balancer holds for pattern 3, which shares them.

Write-Step 'Ingress pattern 3: Application Gateway, then API Management'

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

# Read from what is deployed, not from the template: an API, an operation, a product membership or a
# policy element added by hand fails it too.
Test-Criterion 'API Management only routes: no subscription key, token validation, rate limiting or caching, and it authenticates to the ingress gateway' {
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
    # The two infra/api-management-api.bicep creates: the route, and the control that must always fail.
    # A service that deploy.ps1 made has no other, so any other fails this, whatever its policies say.
    $expected = 'container-service', 'control-untrusted-ca'
    $unexpected = @($apis | Where-Object { $expected -notcontains $_.name } | ForEach-Object { $_.name })
    if ($unexpected.Count -gt 0) { throw "The service has APIs that deploy.ps1 does not create: $($unexpected -join ', ')" }
    foreach ($name in $expected) {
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
    $backend = (Get-ArmResource "$apimId/backends/ingress" $script:ApimBackendApiVersion).properties
    if ($backend.url -ne "https://$($script:PocPattern3IngressHostname)") { throw "The backend's URL is '$($backend.url)'." }
    if (-not $backend.tls.validateCertificateChain -or -not $backend.tls.validateCertificateName) { throw 'The backend does not validate both the chain and the name.' }
    $accepted = @($backend.tls.serverX509Names | Where-Object { $_ })
    if ($accepted.Count -ne 1 -or $accepted[0].name -ne $script:PocPattern3IngressHostname -or $accepted[0].issuerCertificateThumbprint -ne $ca) {
        throw "The backend does not accept exactly $($script:PocPattern3IngressHostname) issued by the private CA ($ca)."
    }
    if (@($backend.credentials.certificateIds | Where-Object { $_ }).Count -ne 1) { throw 'The backend presents no client certificate.' }
    "APIs without subscription keys or products, policies that only set the backend; backend $($backend.url) validates name and chain against issuer $ca and presents a client certificate"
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
    $gateway = (Get-ArmResource $id $script:AppGatewayApiVersion).properties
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
__PROBE_POD__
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
'@ -creplace '__PROBE_POD__', (Get-OutsideProbeSetup "probe-ingress3-$suffix" 300 90) -creplace '__OUTSIDE__', "probe-ingress3-$suffix" -creplace '__HOST__', $script:PocPattern3IngressHostname -creplace '__ADDRESS__', $outputs.ingressPrivateIp) `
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
Test-ApplicationGatewayChain -Pattern 3 -ClaimedPattern 2 -Through 'Application Gateway and API Management' `
    -HopCount 6 -HopNames 'six hops (supplied by the browser, end user, external-service, Application Gateway twice, API Management)' `
    -MayCarryPort 0, 1, 2, 3, 4, 5 -JudgeFurtherHops {
    # Which of the proxies append the port is part of what is to be observed.
    param($hops, $addresses, $seen)
    if (-not (Test-InRange $addresses[3] $outputs.appGatewaySubnetPrefix) -or $hops[3].Label -notmatch '^Application Gateway address \(appended by API Management\)') { throw "The fourth hop is not an address in Application Gateway's subnet $($outputs.appGatewaySubnetPrefix). $seen" }
    if ($addresses[4] -ne $addresses[3] -or $hops[4].Label -notmatch '^Application Gateway address .*second time') { throw "The fifth hop does not repeat Application Gateway's address. $seen" }
    if (-not (Test-InRange $addresses[5] $outputs.apimIntegrationSubnetPrefix) -or $hops[5].Label -notmatch '^API Management address') { throw "The rightmost hop is not an address in API Management's subnet $($outputs.apimIntegrationSubnetPrefix). $seen" }
}

Test-IngressMeshIdentity 3

Test-ApplicationGatewayRefusals 3 $script:PocPattern3Hostname $script:PatternPages.ContainsKey(3)
