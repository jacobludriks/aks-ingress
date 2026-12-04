# The checks of ingress pattern 2: Application Gateway, then the Istio internal ingress gateway, then
# the pod. Dot-sourced by verify.ps1, whose functions and findings it uses; it does not run alone.

# Whether an IPv4 address lies in a range such as 10.0.5.0/24.
function Test-InRange([string]$Address, [string]$Range) {
    $parsed = $null
    if (-not [Net.IPAddress]::TryParse($Address, [ref]$parsed) -or $parsed.AddressFamily -ne 'InterNetwork') { return $false }
    $network, $length = $Range -split '/'
    $number = {
        param($ip)
        $bytes = ([Net.IPAddress]$ip).GetAddressBytes()
        [Array]::Reverse($bytes)
        [BitConverter]::ToUInt32($bytes, 0)
    }
    $size = [Math]::Pow(2, 32 - [int]$length)
    return [Math]::Floor((& $number $Address) / $size) -eq [Math]::Floor((& $number $network) / $size)
}

# The headers the container-service page says it received, as "name: value" lines.
function Get-ReceivedHeaderLines([string]$Page) {
    $table = [regex]::Match($Page, 'id="received-headers">.*?<tbody>(.*?)</tbody>', 'Singleline')
    if (-not $table.Success) { return @() }
    foreach ($row in [regex]::Matches($table.Groups[1].Value, '<tr><td>(.*?)</td><td>(.*?)</td></tr>', 'Singleline')) {
        "$([Net.WebUtility]::HtmlDecode($row.Groups[1].Value)): $([Net.WebUtility]::HtmlDecode($row.Groups[2].Value))"
    }
}

# A property of an NSG rule that az may leave out, as a list.
function Get-RuleValues($Rule, [string[]]$Names) {
    $values = foreach ($name in $Names) {
        if ($Rule.PSObject.Properties[$name]) { $Rule.$name }
    }
    return (@($values | Where-Object { $_ }) | Sort-Object -Unique) -join ', '
}

Write-Step 'Ingress pattern 2: Application Gateway'

# By pattern number, the page that came back once the valid certificate had got through. Used for
# pattern 3 too.
$script:PatternPages = @{}
$script:IngressServiceAccount = $null
$ingressNamespace = Get-ChartValue 'ingressNamespace'
$ingressGateway = Get-ChartValue 'ingressGateway'

Test-Criterion 'Application Gateway is Standard_v2 without WAF, autoscales from 2 and requires a client certificate on its public frontend' {
    $id = "/subscriptions/$($script:SubscriptionId)/resourceGroups/$ResourceGroup/providers/Microsoft.Network/applicationGateways/$($outputs.appGatewayName)"
    # Through ARM directly: verifyClientAuthMode needs this API version or later.
    $gateway = (Invoke-AzJson @('rest', '--method', 'get', '--url', "https://management.azure.com$($id)?api-version=$($script:AppGatewayApiVersion)")).properties
    if ($gateway.sku.tier -ne 'Standard_v2') { throw "The tier is '$($gateway.sku.tier)'." }
    if ($gateway.PSObject.Properties['firewallPolicy'] -and $gateway.firewallPolicy) { throw 'A web application firewall policy is attached.' }
    $minimum = $gateway.autoscaleConfiguration.minCapacity
    if ($minimum -ne 2) { throw "autoscaleConfiguration.minCapacity is '$minimum', expected 2." }
    $strict = @($gateway.sslProfiles | Where-Object { $_.properties.clientAuthConfiguration.verifyClientAuthMode -eq 'Strict' -and @($_.properties.trustedClientCertificates).Count -gt 0 } | ForEach-Object { $_.name })
    $listeners = @($gateway.httpListeners)
    foreach ($listener in $listeners) {
        $properties = $listener.properties
        if ($properties.protocol -ne 'Https') { throw "Listener $($listener.name) is $($properties.protocol)." }
        if (-not $properties.PSObject.Properties['sslProfile'] -or $strict -notcontains ($properties.sslProfile.id -split '/')[-1]) {
            throw "Listener $($listener.name) has no SSL profile that strictly requires a client certificate."
        }
    }
    foreach ($settings in @($gateway.backendHttpSettingsCollection)) {
        $properties = $settings.properties
        if ($properties.protocol -ne 'Https') { throw "Backend settings $($settings.name) are $($properties.protocol)." }
        foreach ($name in 'validateCertChainAndExpiry', 'validateSNI') {
            if ($properties.PSObject.Properties[$name] -and $properties.$name -eq $false) { throw "Backend settings $($settings.name) switch $name off." }
        }
    }
    $pattern2 = @($gateway.backendHttpSettingsCollection | Where-Object { $_.name -eq 'pattern-2' })[0].properties
    if ($pattern2.hostName -ne $script:PocPattern2IngressHostname) { throw "Pattern 2 sends '$($pattern2.hostName)' to the backend, expected '$($script:PocPattern2IngressHostname)'." }
    if (@($pattern2.trustedRootCertificates).Count -lt 1) { throw 'Pattern 2 does not verify its backend against the private CA.' }
    "Standard_v2, instances $minimum to $($gateway.autoscaleConfiguration.maxCapacity); $($listeners.Count) HTTPS listener(s) requiring a client certificate; backend over HTTPS as $($pattern2.hostName), verified against a trusted root certificate"
}

Test-Criterion "The NSG on the Application Gateway subnet admits HTTPS only from external-service's possible outbound addresses and a load generator under test" {
    if (-not $script:WebApp) { throw 'external-service was not found.' }
    $subnet = Invoke-AzJson @('network', 'vnet', 'subnet', 'show', '-g', $ResourceGroup, '--vnet-name', $outputs.vnetName, '-n', $outputs.appGatewaySubnetName)
    if (-not $subnet.PSObject.Properties['networkSecurityGroup'] -or -not $subnet.networkSecurityGroup) { throw 'The subnet has no network security group.' }
    $nsg = Invoke-AzJson @('network', 'nsg', 'show', '-g', $ResourceGroup, '-n', ($subnet.networkSecurityGroup.id -split '/')[-1])
    $outboundDenies = @($nsg.securityRules | Where-Object { $_.direction -eq 'Outbound' -and $_.access -eq 'Deny' })
    if ($outboundDenies.Count -gt 0) { throw "The NSG has outbound deny rules: $(($outboundDenies | ForEach-Object { $_.name }) -join ', ')" }
    # Every admitted caller: external-service and, while load-test.ps1 loads this pattern, the load
    # generator's one address. Its rule counts only if it names the address that exists now.
    $callers = @(Get-OutboundAddresses $script:WebApp) -join ', '
    $generator = $null
    if (@($nsg.securityRules | Where-Object { $_.name -eq $script:LoadRuleName }).Count -gt 0) {
        $generator = @(Invoke-AzJson @('network', 'public-ip', 'list', '-g', $ResourceGroup) | ForEach-Object { $_ } |
            Where-Object { $_.name -eq $script:LoadPublicIpName } | ForEach-Object { $_.ipAddress })[0]
        if (-not $generator) { throw "The rule $($script:LoadRuleName) is there, but no load generator is. Remove it: .\scripts\load-test.ps1 -Remove" }
    }
    $expected = @(
        "Allow Tcp from $callers to 443"
        if ($generator) { "Allow Tcp from $generator/32 to 443" }
        'Allow Tcp from GatewayManager to 65200-65535'
        'Allow * from AzureLoadBalancer to *'
        'Deny * from * to *'
    )
    $admitted = "external-service's addresses"
    if ($generator) { $admitted += " and the load generator under test, $generator" }
    $actual =@($nsg.securityRules | Where-Object { $_.direction -eq 'Inbound' } | Sort-Object priority | ForEach-Object {
        "$($_.access) $($_.protocol) from $(Get-RuleValues $_ 'sourceAddressPrefix', 'sourceAddressPrefixes') to $(Get-RuleValues $_ 'destinationPortRange', 'destinationPortRanges')"
    })
    if (($actual -join "`n") -ne ($expected -join "`n")) { throw "Inbound rules are:`n$($actual -join "`n")`nExpected:`n$($expected -join "`n")" }
    "$($nsg.name): TCP 443 from $admitted, the platform's GatewayManager and AzureLoadBalancer rules, all other inbound denied, no outbound deny rule"
}

Test-Criterion 'The Istio ingress gateway has only a private address, keeps the caller''s source address and runs a fixed number of replicas' {
    $logs = Invoke-AksScript $ResourceGroup $cluster (@'
kubectl get service __GATEWAY__ -n __NAMESPACE__ -o json | jq -r '
  "type=\(.spec.type)",
  "internal=\(.metadata.annotations["service.beta.kubernetes.io/azure-load-balancer-internal"] // "")",
  "addresses=\([.status.loadBalancer.ingress[]?.ip] | join(","))",
  "traffic_policy=\(.spec.externalTrafficPolicy)"'
echo "other_gateways=$(kubectl get services -n __NAMESPACE__ -o json | jq -r '[.items[] | select(.spec.type=="LoadBalancer" and .metadata.name != "__GATEWAY__") | .metadata.name] | join(",")')"
kubectl get hpa __GATEWAY__-__REVISION__ -n __NAMESPACE__ -o json | jq -r '"replicas=\(.spec.minReplicas)-\(.spec.maxReplicas)"'
kubectl get deployment __GATEWAY__-__REVISION__ -n __NAMESPACE__ -o json | jq -r '
  "ready=\(.status.readyReplicas // 0)",
  "service_account=\(.spec.template.spec.serviceAccountName // "default")"'
'@ -creplace '__GATEWAY__', $ingressGateway -creplace '__NAMESPACE__', $ingressNamespace -creplace '__REVISION__', $outputs.istioRevision)
    $script:IngressServiceAccount = Get-ProbeValue $logs 'service_account'
    if ((Get-ProbeValue $logs 'type') -ne 'LoadBalancer' -or (Get-ProbeValue $logs 'internal') -ne 'true') { throw "The Service is not an internal load balancer.`n$logs" }
    if ((Get-ProbeValue $logs 'addresses') -ne $outputs.ingressPrivateIp) { throw "Expected only the address $($outputs.ingressPrivateIp).`n$logs" }
    if ((Get-ProbeValue $logs 'traffic_policy') -ne 'Local') { throw "externalTrafficPolicy is not Local, so the gateway does not see its caller's address.`n$logs" }
    if (Get-ProbeValue $logs 'other_gateways') { throw "There are further LoadBalancer services in $ingressNamespace.`n$logs" }
    $replicas = "$($script:IngressReplicas)-$($script:IngressReplicas)"
    if ((Get-ProbeValue $logs 'replicas') -ne $replicas -or [int](Get-ProbeValue $logs 'ready') -ne $script:IngressReplicas) {
        throw "Expected replicas fixed at $($script:IngressReplicas), all ready.`n$logs"
    }
    # What Azure made of it: no frontend of any load balancer of the nodes has a public address.
    $frontends = @(Invoke-AzJson @('network', 'lb', 'list', '-g', $outputs.nodeResourceGroup) | ForEach-Object { $_ } |
        ForEach-Object { $_.frontendIPConfigurations } | Where-Object { $_ })
    $public = @($frontends | Where-Object { $_.PSObject.Properties['publicIPAddress'] -and $_.publicIPAddress })
    if ($public.Count -gt 0) { throw "Load balancer frontends with a public address: $(($public | ForEach-Object { $_.name }) -join ', ')" }
    $private = @($frontends | ForEach-Object { Get-RuleValues $_ 'privateIPAddress', 'privateIpAddress' })
    if ($private -notcontains $outputs.ingressPrivateIp) { throw "No load balancer frontend has $($outputs.ingressPrivateIp); found: $($private -join ', ')" }
    "Internal load balancer at $($outputs.ingressPrivateIp), no public frontend; externalTrafficPolicy Local; $($script:IngressReplicas) replicas fixed and ready; service account $($script:IngressServiceAccount)"
}

Test-Criterion 'Application Gateway finds the ingress gateway healthy over TLS verified against the private CA' {
    $servers = @(Get-AppGatewayBackendHealth $ResourceGroup $outputs.appGatewayName 'pattern-2')
    $report = ($servers | ForEach-Object { "$($_.Address) $($_.Health) $($_.Log)" }) -join "`n      "
    if ($servers.Count -ne 1 -or $servers[0].Address -ne $outputs.ingressPrivateIp -or $servers[0].Health -ne 'Healthy') {
        throw "Expected the one backend $($outputs.ingressPrivateIp) to be Healthy:`n      $report"
    }
    $report
}

# From a pod outside the mesh: not from Application Gateway's subnet, but able to reach the ingress
# gateway. The 403 comes after TLS, which curl completes only if the certificate checks out.
Test-Criterion "The ingress gateway refuses pattern 2 to a caller outside Application Gateway's subnet" {
    $logs = Invoke-AksScript $ResourceGroup $cluster (@'
__PROBE_POD__
kubectl exec -i probe -n __OUTSIDE__ -- sh -c 'cat > /tmp/ca.crt' < ca.crt
code=0
status=$(kubectl exec probe -n __OUTSIDE__ -- curl -sS -m 15 --cacert /tmp/ca.crt --resolve __HOST__:443:__ADDRESS__ -o /tmp/body -w '%{http_code}' https://__HOST__/) || code=$?
echo "curl_exit=$code"
echo "http_code=$status"
echo "body=$(kubectl exec probe -n __OUTSIDE__ -- sh -c 'cat /tmp/body 2>/dev/null' | tr '\r\n' '  ' | cut -c1-200)"
'@ -creplace '__PROBE_POD__', (Get-OutsideProbeSetup "probe-ingress-$suffix" 300 120) -creplace '__OUTSIDE__', "probe-ingress-$suffix" -creplace '__HOST__', $script:PocPattern2IngressHostname -creplace '__ADDRESS__', $outputs.ingressPrivateIp) `
        -Attach @{ 'ca.crt' = (Join-Path $script:CertificateDirectory 'ca.crt') }
    $exit = Get-ProbeValue $logs 'curl_exit'
    $status = Get-ProbeValue $logs 'http_code'
    $body = Get-ProbeValue $logs 'body'
    if ($exit -ne '0' -or $status -ne '403' -or $body -notmatch 'RBAC: access denied') {
        throw "Expected the gateway to complete TLS and answer 403 'RBAC: access denied'. curl exit $exit, HTTP $status.`n$logs"
    }
    "TLS to $($script:PocPattern2IngressHostname) at $($outputs.ingressPrivateIp) verified against the private CA, then HTTP 403 $body"
}

# The full client chain through one of Application Gateway's patterns. Used for pattern 3 too. The
# browser passes documentation addresses off as part of the route and claims to have come through the
# claimed pattern, which would change the hop labels. Every such chain starts with that untrusted
# address, the end user and external-service's outbound address; the block judges the hops after them,
# given all hops, their addresses as compared and the text to quote. A port is dropped from an address
# before it is compared only at the positions named. The detail lists every header the pod received:
# the record of what the route really sends.
function Test-ApplicationGatewayChain([int]$Pattern, [int]$ClaimedPattern, [string]$Through, [int]$HopCount, [string]$HopNames,
    [int[]]$MayCarryPort, [scriptblock]$JudgeFurtherHops) {
    Test-Criterion "Pattern $($Pattern): a request through external-service succeeds and shows the full client chain" {
        if (-not $script:WebApp) { throw 'external-service was not found.' }
        $operator = Get-OperatorIpAddress $OperatorIpAddress
        $result = Invoke-TestMode $outputs.externalServiceUrl 'valid' @{ 'X-Forwarded-For' = '192.0.2.1'; 'True-Client-IP' = '192.0.2.2'; 'X-Ingress-Pattern' = "$ClaimedPattern" } $Pattern
        if ($result.Outcome -ne 'http' -or $result.OriginStatus -ne '200') { throw (Format-Result $result) }
        $pod = Get-ElementText $result.Received 'pod-name'
        if (-not $pod -or ($script:PodName -and $pod -ne $script:PodName)) { throw "The page names pod '$pod', expected '$($script:PodName)'." }
        $script:PatternPages[$Pattern] = $result.Received

        $hops = @(Get-Hops $result.Received)
        $route = ($hops | ForEach-Object { "$($_.Address)  $($_.Label)" }) -join "`n      "
        $headers = (Get-ReceivedHeaderLines $result.Received) -join "`n      "
        $seen = "Hops:`n      $route`n      Headers received:`n      $headers"
        if ($hops.Count -ne $HopCount) { throw "Expected $HopNames. $seen" }
        $addresses = @(for ($i = 0; $i -lt $hops.Count; $i++) {
                if ($MayCarryPort -contains $i) { $hops[$i].Address -replace '^([\d.]+):\d+$', '$1' } else { $hops[$i].Address }
            })
        if ($addresses[0] -ne '192.0.2.1' -or $hops[0].Label -notmatch '^Untrusted') { throw "The address the browser supplied is not shown as untrusted. $seen" }
        if ($addresses[1] -ne $operator -or $hops[1].Label -notmatch '^End user') { throw "Expected this machine ($operator) as the end user. $seen" }
        if ((Get-OutboundAddresses $script:WebApp) -notcontains $addresses[2] -or $hops[2].Label -notmatch '^external-service outbound .*Application Gateway') { throw "The third hop is not an outbound address of external-service. $seen" }
        & $JudgeFurtherHops $hops $addresses $seen
        $named = Get-ElementText $result.Received 'ingress-pattern'
        if ($named -notmatch "^Pattern $($Pattern):") { throw "The page names '$named', expected pattern $Pattern." }
        $trueClient = Get-ElementText $result.Received 'true-client-ip'
        if ($trueClient -ne $operator) { throw "True-Client-IP is '$trueClient', expected '$operator'." }
        "HTTP 200 through $Through, served by pod $pod. $seen"
    }
}

# Behind the Istio ingress gateway the pod's caller is that gateway. Used for pattern 3 too.
function Test-IngressMeshIdentity([int]$Pattern) {
    Test-Criterion "Pattern $($Pattern): the pod sees the ingress gateway's mesh identity in X-Forwarded-Client-Cert" {
        if (-not $script:PatternPages.ContainsKey($Pattern)) { throw 'No page, because the valid call failed.' }
        if (-not $script:IngressServiceAccount) { throw "The ingress gateway's service account is not known, because its check failed." }
        $identity = "spiffe://cluster.local/ns/$ingressNamespace/sa/$($script:IngressServiceAccount)"
        $header = Get-ElementText $script:PatternPages[$Pattern] 'x-forwarded-client-cert'
        if ($header -notmatch [regex]::Escape("URI=$identity") + '(;|,|$)') { throw "Expected URI=$identity, got: $header" }
        $header
    }
}

# Application Gateway is documented to append the port to the address it appends.
Test-ApplicationGatewayChain -Pattern 2 -ClaimedPattern 3 -Through 'Application Gateway' `
    -HopCount 4 -HopNames 'four hops (supplied by the browser, end user, external-service, Application Gateway)' `
    -MayCarryPort 2 -JudgeFurtherHops {
    param($hops, $addresses, $seen)
    if (-not (Test-InRange $addresses[3] $outputs.appGatewaySubnetPrefix) -or $hops[3].Label -notmatch '^Application Gateway address') { throw "The rightmost hop is not an address in Application Gateway's subnet $($outputs.appGatewaySubnetPrefix). $seen" }
}

Test-IngressMeshIdentity 2

# Who Application Gateway turns away from a pattern it fronts. Used for pattern 3 too.
function Test-ApplicationGatewayRefusals([int]$Pattern, [string]$Hostname, [bool]$Succeeded) {
    # Application Gateway completes the handshake and answers a missing or untrusted certificate with
    # HTTP 400. The page container-service renders names its pod, so its absence shows that the request
    # did not get through; the success above shows the route was working.
    $rejections = @(
        @{ Mode = 'none'; Title = "Pattern $($Pattern): no client certificate is rejected by Application Gateway" }
        @{ Mode = 'rogue'; Title = "Pattern $($Pattern): a client certificate from a rogue CA is rejected by Application Gateway" }
    )
    foreach ($case in $rejections) {
        Test-Criterion $case.Title {
            if (-not $Succeeded) { throw 'Not judged, because the valid certificate did not get through.' }
            $result = Invoke-TestMode $outputs.externalServiceUrl $case.Mode @{} $Pattern
            if ($result.Outcome -ne 'http' -or $result.OriginStatus -ne '400') { throw "Expected HTTP 400. $(Format-Result $result)" }
            if (Get-ElementText $result.Received 'pod-name') { throw "The request reached container-service.`n$($result.Received)" }
            $said = ($result.Received -replace '<[^>]*>', ' ' -replace '\s+', ' ').Trim()
            "HTTP 400, not from container-service: $said"
        }
    }

    # As for pattern 1: the same code and certificate, from a source address the NSG does not list.
    Test-Criterion "Pattern $($Pattern): a request from this machine straight to Application Gateway with a valid client certificate is blocked" {
        if (-not $Succeeded) { throw 'Not judged, because the request through external-service did not succeed.' }
        $address = $outputs.appGatewayPublicIp
        $connect = Test-TcpConnect $address 443 20
        if ($connect -ne 'timed-out') { throw "TCP connect to $address port 443 gave '$connect', expected no answer." }
        $result = Invoke-WithLocalExternalService $outputs.agcFrontendFqdn { param($externalService) Invoke-TestMode $externalService 'valid' @{} $Pattern } @{
            "Pattern$($Pattern)__Address"  = "https://$address"
            "Pattern$($Pattern)__Hostname" = $Hostname
        }
        if ($result.Outcome -ne 'unreachable') { throw (Format-Result $result) }
        "TCP connect to $address port 443 unanswered after 20 s; $(Format-Result $result)"
    }
}

Test-ApplicationGatewayRefusals 2 $script:PocPattern2Hostname $script:PatternPages.ContainsKey(2)
