<#
.SYNOPSIS
Checks the deployed environment and reports PASS or FAIL for each check. Exits 1 if any fails.
Creates only short-lived probe pods, which it removes. Done criterion 5 of the spec (the environment
deploys and tears down by script) cannot be judged from a running environment and is reported as
NOT CHECKED.

.PARAMETER OperatorIpAddress
The public address this machine browses from, expected as the end user in the forwarding chain.
Left out, it is asked of https://api.ipify.org.
#>
[CmdletBinding()]
param(
    [string]$ResourceGroup = 'rg-aks-ingress-poc',
    [string]$OperatorIpAddress
)

. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'ingress-gateway.ps1')
. (Join-Path $PSScriptRoot 'api-management.ps1')

$script:Results = @()

# Runs one check. The block returns a detail string when it passes and throws when it does not.
function Test-Criterion([string]$Name, [scriptblock]$Check) {
    try {
        $detail = & $Check
        $script:Results += $true
        Write-Host "PASS  $Name" -ForegroundColor Green
        Write-Host "      $detail"
    }
    catch {
        $script:Results += $false
        Write-Host "FAIL  $Name" -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)"
    }
}

# Reads the "key=value" lines a probe script prints.
function Get-ProbeValue([string]$Logs, [string]$Key) {
    $match = [regex]::Match($Logs, "(?m)^$Key=(.*?)\r?$")
    if (-not $match.Success) { throw "The probe did not report '$Key'. Output:`n$Logs" }
    return $match.Groups[1].Value
}

# Runs external-service on this machine, pointed at the real AGC frontend, with the certificates in
# the certificate directory. The block gets its base address; the process is stopped afterwards.
function Invoke-WithLocalExternalService([string]$AgcFqdn, [scriptblock]$Use, [hashtable]$MoreSettings = @{}) {
    $work = Join-Path ([IO.Path]::GetTempPath()) ('aks-ingress-poc-edge-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $work | Out-Null
    $settings = @{
        'Agc__Address'                   = "https://$AgcFqdn"
        'Agc__Hostname'                  = $script:PocHostname
        'Agc__ClientCertificatePem'      = Read-CertificateFile 'client.pem'
        'Agc__RogueClientCertificatePem' = Read-CertificateFile 'rogue-client.pem'
        'Agc__CaCertificatePem'          = Read-CertificateFile 'ca.crt'
    }
    foreach ($name in $MoreSettings.Keys) { $settings[$name] = $MoreSettings[$name] }
    $process = $null
    try {
        Publish-ExternalService (Join-Path $work 'app')
        $listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
        $listener.Start()
        $port = $listener.LocalEndpoint.Port
        $listener.Stop()
        try {
            # Settings go through the environment, so that no key appears on a command line.
            foreach ($name in $settings.Keys) { [Environment]::SetEnvironmentVariable($name, $settings[$name]) }
            $process = Start-Process dotnet -PassThru -WindowStyle Hidden -WorkingDirectory (Join-Path $work 'app') `
                -ArgumentList 'ExternalService.dll', "--urls=http://127.0.0.1:$port" `
                -RedirectStandardOutput (Join-Path $work 'out.log') -RedirectStandardError (Join-Path $work 'err.log')
        }
        finally { foreach ($name in $settings.Keys) { [Environment]::SetEnvironmentVariable($name, $null) } }
        for ($attempt = 1; ; $attempt++) {
            if ($process.HasExited -or $attempt -gt 60) {
                throw "external-service did not start:`n$(Get-Content -Raw (Join-Path $work 'out.log'), (Join-Path $work 'err.log'))"
            }
            $probe = New-Object Net.Sockets.TcpClient
            try { $probe.Connect('127.0.0.1', $port); break }
            catch { Start-Sleep -Milliseconds 500 }
            finally { $probe.Dispose() }
        }
        & $Use "http://127.0.0.1:$port"
    }
    finally {
        if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force; $process.WaitForExit() }
        Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
    }
}

# The decoded text of the element with this id, or $null.
function Get-ElementText([string]$Html, [string]$Id) {
    $match = [regex]::Match($Html, "id=`"$Id`"[^>]*>(.*?)</", 'Singleline')
    if (-not $match.Success) { return $null }
    return [Net.WebUtility]::HtmlDecode($match.Groups[1].Value)
}

# Browses external-service in one certificate test mode, through one ingress pattern, and reads what
# it reports. OriginStatus and Failure are the origin gateway's, whichever pattern's it is.
function Invoke-TestMode([string]$ExternalService, [string]$Mode, [hashtable]$Headers = @{}, [int]$Pattern = 1) {
    $query = "client-certificate=$Mode"
    if ($Pattern -ne 1) { $query = "ingress-pattern=$Pattern&$query" }
    Add-Type -AssemblyName System.Net.Http
    $client = New-Object Net.Http.HttpClient
    $client.Timeout = [TimeSpan]::FromSeconds(90)
    try {
        $request = New-Object Net.Http.HttpRequestMessage ([Net.Http.HttpMethod]::Get), "$ExternalService/?$query"
        foreach ($name in $Headers.Keys) { [void]$request.Headers.TryAddWithoutValidation($name, [string]$Headers[$name]) }
        $response = $client.SendAsync($request).GetAwaiter().GetResult()
        $html = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        $status = [int]$response.StatusCode
    }
    finally { $client.Dispose() }
    $outcome = [regex]::Match($html, 'data-outcome="([^"]*)"')
    if (-not $outcome.Success) { throw "external-service (HTTP $status) reported no outcome:`n$html" }
    $received = [regex]::Match($html, 'id="received"[^>]*srcdoc="([^"]*)"')
    return @{
        Outcome   = $outcome.Groups[1].Value
        OriginStatus = Get-ElementText $html 'origin-status'
        Failure   = Get-ElementText $html 'origin-failure'
        Received  = if ($received.Success) { [Net.WebUtility]::HtmlDecode($received.Groups[1].Value) } else { '' }
    }
}

# The X-Forwarded-For hops the container-service page lists, leftmost first.
function Get-Hops([string]$Page) {
    $table = [regex]::Match($Page, 'id="forwarded-for">.*?<tbody>(.*?)</tbody>', 'Singleline')
    if (-not $table.Success) { throw "The page lists no X-Forwarded-For hops:`n$Page" }
    foreach ($row in [regex]::Matches($table.Groups[1].Value, '<tr><td>(.*?)</td><td>(.*?)</td></tr>', 'Singleline')) {
        New-Object psobject -Property @{
            Address = [Net.WebUtility]::HtmlDecode($row.Groups[1].Value)
            Label   = [Net.WebUtility]::HtmlDecode($row.Groups[2].Value)
        }
    }
}

# Every address App Service may call out from, not only those it currently uses.
function Get-OutboundAddresses($WebApp) {
    return @($WebApp.possibleOutboundIpAddresses -split ',' | Where-Object { $_ } | Sort-Object -Unique)
}

# Connects over TCP and says what happened: 'connected', 'timed-out' or the socket error.
function Test-TcpConnect([Net.IPAddress]$Address, [int]$Port, [int]$TimeoutSeconds) {
    $client = New-Object Net.Sockets.TcpClient
    try {
        $attempt = $client.ConnectAsync($Address, $Port)
        try { if (-not $attempt.Wait([TimeSpan]::FromSeconds($TimeoutSeconds))) { return 'timed-out' } }
        catch {
            $failure = $_.Exception.GetBaseException()
            if ($failure -isnot [Net.Sockets.SocketException]) { throw }
            if ($failure.SocketErrorCode -eq 'TimedOut') { return 'timed-out' }
            return [string]$failure.SocketErrorCode
        }
        return 'connected'
    }
    finally { $client.Close() }
}

function Format-Result($Result) {
    $text = "outcome $($Result.Outcome)"
    if ($Result.OriginStatus) { $text += ", HTTP $($Result.OriginStatus)" }
    if ($Result.Failure) { $text += ". $($Result.Failure)" }
    return $text
}

Write-Step 'Target'
Select-PocSubscription
$outputs = Get-PocOutputs $ResourceGroup
$cluster = $outputs.aksName
$namespace = Get-ChartValue 'namespace'
$port = Get-ChartValue 'port'
$service = "container-service.$namespace.svc.cluster.local:$port"
# From mcr.microsoft.com, so the probes do not depend on Docker Hub; it includes curl.
$probeImage = 'mcr.microsoft.com/azurelinux/base/core:3.0'
$suffix = [Guid]::NewGuid().ToString('N').Substring(0, 8)
$script:PodIp = $null
$script:PodName = $null
$script:WebApp = $null
# Set once the valid certificate has got through: only then does a refusal or a blocked call mean anything.
$script:ValidSucceeded = $false
$script:ValidPage = $null
# The identity of the ALB Controller Service Mesh Extension, under which AGC calls the sidecar.
$agcMeshIdentity = "spiffe://cluster.local/ns/$($script:AlbNamespace)/sa/alb-controller-istio-extension-sa"

Write-Step 'Cluster'

Test-Criterion 'The cluster API server is private' {
    $aks = Invoke-AzJson @('aks', 'show', '-g', $ResourceGroup, '-n', $cluster)
    $access = $aks.apiServerAccessProfile
    if (-not $access.enablePrivateCluster) { throw 'enablePrivateCluster is not set.' }
    if ($access.enablePrivateClusterPublicFqdn) { throw 'The private cluster also publishes a public FQDN.' }
    "Private cluster, API server $($aks.privateFqdn), no public FQDN"
}

Test-Criterion 'Nothing in the cluster has a public IP of its own' {
    $addresses = @(Invoke-AzJson @('network', 'public-ip', 'list', '-g', $outputs.nodeResourceGroup) | Where-Object { $_ })
    if ($addresses.Count -gt 0) { throw "Public IP addresses in $($outputs.nodeResourceGroup): $(($addresses | ForEach-Object { $_.name }) -join ', ')" }
    # The one LoadBalancer there is meant to be: the Istio ingress gateway, as long as it is internal
    # and holds only the private address it was given.
    $logs = Invoke-AksScript $ResourceGroup $cluster (@'
echo "external_services=$(kubectl get services -A -o json | jq -r '[.items[]
  | select(.spec.type=="LoadBalancer" or .spec.type=="NodePort" or ((.spec.externalIPs // []) | length > 0))
  | select((.metadata.namespace=="__NAMESPACE__" and .metadata.name=="__GATEWAY__" and .spec.type=="LoadBalancer"
      and .metadata.annotations["service.beta.kubernetes.io/azure-load-balancer-internal"]=="true"
      and ((.spec.externalIPs // []) | length == 0)
      and ([.status.loadBalancer.ingress[]?.ip] == ["__ADDRESS__"])) | not)
  | .metadata.namespace + "/" + .metadata.name] | join(",")')"
echo "node_external_ips=$(kubectl get nodes -o json | jq -r '[.items[].status.addresses[] | select(.type=="ExternalIP") | .address] | join(",")')"
echo "nodes=$(kubectl get nodes -o name | wc -l)"
'@ -creplace '__NAMESPACE__', (Get-ChartValue 'ingressNamespace') -creplace '__GATEWAY__', (Get-ChartValue 'ingressGateway') -creplace '__ADDRESS__', $outputs.ingressPrivateIp)
    $services = Get-ProbeValue $logs 'external_services'
    $nodeIps = Get-ProbeValue $logs 'node_external_ips'
    if ($services) { throw "Services exposed beyond the cluster network: $services" }
    if ($nodeIps) { throw "Nodes with external IP addresses: $nodeIps" }
    "No public IP in $($outputs.nodeResourceGroup), no LoadBalancer or NodePort service but the internal ingress gateway at $($outputs.ingressPrivateIp), $((Get-ProbeValue $logs 'nodes').Trim()) nodes without external IPs"
}

Write-Step 'container-service in the mesh'

Test-Criterion 'container-service pod is running with its sidecar under strict mTLS' {
    $logs = Invoke-AksScript $ResourceGroup $cluster (@'
label=$(kubectl get namespace __NAMESPACE__ -o json | jq -r '.metadata.labels["istio.io/rev"] // ""')
mode=$(kubectl get peerauthentication default -n __NAMESPACE__ -o jsonpath='{.spec.mtls.mode}')
echo "revision_label=$label"
echo "mtls_mode=$mode"
kubectl rollout status deployment/container-service -n __NAMESPACE__ --timeout=120s >/dev/null
kubectl get pods -n __NAMESPACE__ -l app=container-service -o json | jq -r '
  [.items[] | select(.metadata.deletionTimestamp == null)] as $pods
  | "pods=\($pods | length)",
    "unready=\([$pods[] | select(.status.phase != "Running" or ([.status.conditions[] | select(.type=="Ready" and .status=="True")] | length) == 0)] | length)",
    "without_sidecar=\([$pods[] | select([((.status.containerStatuses // []) + (.status.initContainerStatuses // []))[] | select(.name=="istio-proxy" and .state.running != null)] | length == 0)] | length)",
    "pod_name=\($pods[0].metadata.name // "")",
    "pod_ip=\($pods[0].status.podIP // "")"'
'@ -creplace '__NAMESPACE__', $namespace)
    $revision = Get-ProbeValue $logs 'revision_label'
    $mode = Get-ProbeValue $logs 'mtls_mode'
    # Kept even if this check fails, so that the calls below are still tried.
    $script:PodIp = Get-ProbeValue $logs 'pod_ip'
    $script:PodName = Get-ProbeValue $logs 'pod_name'
    if ($revision -ne $outputs.istioRevision) { throw "Namespace label istio.io/rev is '$revision', expected '$($outputs.istioRevision)'." }
    if ($mode -ne 'STRICT') { throw "PeerAuthentication mode is '$mode', expected STRICT." }
    if ([int](Get-ProbeValue $logs 'pods') -lt 1) { throw 'There is no container-service pod.' }
    if ([int](Get-ProbeValue $logs 'unready') -ne 0) { throw "A pod is not running and ready.`n$logs" }
    if ([int](Get-ProbeValue $logs 'without_sidecar') -ne 0) { throw "A pod has no running istio-proxy sidecar.`n$logs" }
    "Pod $(Get-ProbeValue $logs 'pod_name') ($($script:PodIp)) ready with istio-proxy running; namespace istio.io/rev=$revision; PeerAuthentication $mode"
}

# Control for the refusal below: the same pod and port answer a caller that is in the mesh. It goes
# through the Service name, as mesh clients only use mTLS for addresses the mesh knows as a service.
Test-Criterion 'A call from inside the mesh reaches the pod over mTLS' {
    if (-not $script:PodIp) { throw 'No pod address, because the pod check failed.' }
    $logs = Invoke-AksScript $ResourceGroup $cluster (@'
trap 'kubectl delete pod __PROBE__ -n __NAMESPACE__ --ignore-not-found --wait=false >/dev/null' EXIT
kubectl run __PROBE__ -n __NAMESPACE__ --image=__IMAGE__ --restart=Never --command -- sleep 300 >/dev/null
kubectl wait pod/__PROBE__ -n __NAMESPACE__ --for=condition=Ready --timeout=120s >/dev/null
code=0
status=$(kubectl exec __PROBE__ -n __NAMESPACE__ -c __PROBE__ -- curl -sS -m 15 -o /tmp/page.html -w '%{http_code}' http://__TARGET__/) || code=$?
echo "curl_exit=$code"
echo "http_code=$status"
echo "mesh_identity=$(kubectl exec __PROBE__ -n __NAMESPACE__ -c __PROBE__ -- cat /tmp/page.html | grep -o 'spiffe://[A-Za-z0-9./_-]*' | tail -n 1 || true)"
'@ -creplace '__PROBE__', "probe-inside-$suffix" -creplace '__NAMESPACE__', $namespace -creplace '__IMAGE__', $probeImage -creplace '__TARGET__', $service)
    $exit = Get-ProbeValue $logs 'curl_exit'
    $status = Get-ProbeValue $logs 'http_code'
    $identity = Get-ProbeValue $logs 'mesh_identity'
    if ($exit -ne '0' -or $status -ne '200') { throw "curl exit $exit, HTTP $status.`n$logs" }
    if (-not $identity) { throw 'The page shows no SPIFFE identity in X-Forwarded-Client-Cert, so the call did not arrive over mesh mTLS.' }
    "HTTP 200 from $service; X-Forwarded-Client-Cert names $identity"
}

Test-Criterion 'A plaintext call from a temporary pod outside the mesh is refused' {
    if (-not $script:PodIp) { throw 'No pod address, because the pod check failed.' }
    $logs = Invoke-AksScript $ResourceGroup $cluster (@'
trap 'kubectl delete namespace __OUTSIDE__ --ignore-not-found --wait=false >/dev/null' EXIT
kubectl create namespace __OUTSIDE__ >/dev/null
kubectl run probe -n __OUTSIDE__ --image=__IMAGE__ --restart=Never --command -- curl -sS -v -m 15 -o /dev/null -w 'http_code=%{http_code} connects=%{num_connects}\n' http://__TARGET__/ >/dev/null
phase=''
for attempt in $(seq 60); do
  phase=$(kubectl get pod probe -n __OUTSIDE__ -o jsonpath='{.status.phase}')
  case "$phase" in Succeeded|Failed) break ;; esac
  sleep 2
done
echo "phase=$phase"
kubectl get pod probe -n __OUTSIDE__ -o json | jq -r '
  "containers=\([.spec.containers[].name, (.spec.initContainers // [])[].name] | join(","))",
  "curl_exit=\(.status.containerStatuses[0].state.terminated.exitCode // "none")"'
echo "curl_output=$(kubectl logs probe -n __OUTSIDE__ | tr '\r\n' '  ')"
'@ -creplace '__OUTSIDE__', "probe-outside-$suffix" -creplace '__IMAGE__', $probeImage -creplace '__TARGET__', "$($script:PodIp):$port")
    $containers = Get-ProbeValue $logs 'containers'
    $exit = Get-ProbeValue $logs 'curl_exit'
    $output = Get-ProbeValue $logs 'curl_output'
    if ($containers -match 'istio') { throw "The probe pod has a sidecar ($containers), so it was not outside the mesh." }
    # Only a reset of an established connection (curl 56) counts. A timeout, DNS failure or image
    # pull problem would not show that strict mTLS did the refusing.
    if ($exit -ne '56' -or $output -notmatch 'http_code=000 connects=1' -or $output -notmatch 'reset by peer') {
        throw "Expected the sidecar to reset the plaintext connection (curl exit 56). Got exit $exit.`n$logs"
    }
    $reason = [regex]::Match($output, '(?i)curl: \(56\)[^*{]*?reset by peer').Value
    "Connected to $($script:PodIp):$port, then reset: $reason"
}

Write-Step 'Application Gateway for Containers'

Test-Criterion 'ALB Controller and Service Mesh Extension are installed at the pinned version' {
    $logs = Invoke-AksScript $ResourceGroup $cluster (@'
echo "charts=$(helm list -A -o json | jq -r '[.[] | select(.name=="alb-controller" or .name=="__RELEASE__") | "\(.chart) \(.status)"] | sort | join(", ")')"
echo "revision_label=$(kubectl get namespace __NAMESPACE__ -o json | jq -r '.metadata.labels["istio.io/rev"] // ""')"
echo "client_certificate_secret=$(kubectl get secret alb-gateway-client-certificate-istio -n __NAMESPACE__ -o name --ignore-not-found)"
'@ -creplace '__RELEASE__', $script:MeshExtensionRelease -creplace '__NAMESPACE__', $script:AlbNamespace)
    $charts = Get-ProbeValue $logs 'charts'
    $expected = "alb-controller-$($script:AlbVersion) deployed, $($script:MeshExtensionRelease)-$($script:AlbVersion) deployed"
    if ($charts -ne $expected) { throw "Releases are '$charts', expected '$expected'." }
    if ((Get-ProbeValue $logs 'revision_label') -ne $outputs.istioRevision) {
        throw "Namespace $($script:AlbNamespace) is not labelled istio.io/rev=$($outputs.istioRevision).`n$logs"
    }
    if (-not (Get-ProbeValue $logs 'client_certificate_secret')) { throw "The extension's mesh client certificate Secret is missing.`n$logs" }
    "$charts; mesh client certificate present in $($script:AlbNamespace)"
}

Test-Criterion 'Gateway, HTTPRoute and FrontendTLSPolicy are accepted and programmed' {
    (Wait-AgcConfiguration $ResourceGroup $cluster -Attempts 1 6>$null) -replace "`n", "`n      "
}

Write-Step 'external-service on App Service'

$agc = $outputs.agcFrontendFqdn

Test-Criterion 'external-service is HTTPS only and reads its certificates from Key Vault with its managed identity' {
    $script:WebApp = Invoke-AzJson @('webapp', 'show', '-g', $ResourceGroup, '-n', $outputs.externalServiceName)
    if (-not $script:WebApp.httpsOnly) { throw 'httpsOnly is not set.' }
    if (-not $script:WebApp.identity -or -not $script:WebApp.identity.principalId) { throw 'The app has no system-assigned identity.' }
    if ($script:WebApp.virtualNetworkSubnetId) { throw 'The app has VNet integration.' }
    $references = @(Get-KeyVaultReferences $script:WebApp.id)
    $names = @($references | ForEach-Object { $_.name } | Sort-Object) -join ', '
    $expected = 'Agc__CaCertificatePem, Agc__ClientCertificatePem, Agc__RogueClientCertificatePem'
    if ($names -ne $expected) { throw "Settings read from Key Vault are '$names', expected '$expected'." }
    foreach ($reference in $references) {
        if ($reference.properties.status -ne 'Resolved') { throw "$($reference.name): $($reference.properties.status) $($reference.properties.details)" }
        if ($reference.properties.identityType -ne 'SystemAssigned') { throw "$($reference.name) is read with identity '$($reference.properties.identityType)'." }
    }
    "httpsOnly, system-assigned identity; $names resolved from vault $($references[0].properties.vaultName)"
}

Test-Criterion "The NSG on the AGC subnet admits HTTPS only from external-service's possible outbound addresses" {
    if (-not $script:WebApp) { throw 'external-service was not found.' }
    $subnet = Invoke-AzJson @('network', 'vnet', 'subnet', 'show', '-g', $ResourceGroup, '--vnet-name', $outputs.vnetName, '-n', 'agc')
    if (-not $subnet.PSObject.Properties['networkSecurityGroup'] -or -not $subnet.networkSecurityGroup) { throw 'The AGC subnet has no network security group.' }
    $nsg = Invoke-AzJson @('network', 'nsg', 'show', '-g', $ResourceGroup, '-n', ($subnet.networkSecurityGroup.id -split '/')[-1])
    $outboundDenies = @($nsg.securityRules | Where-Object { $_.direction -eq 'Outbound' -and $_.access -eq 'Deny' })
    if ($outboundDenies.Count -gt 0) { throw "The NSG has outbound deny rules: $(($outboundDenies | ForEach-Object { $_.name }) -join ', ')" }
    $inbound = @($nsg.securityRules | Where-Object { $_.direction -eq 'Inbound' } | Sort-Object priority)
    # A rule carries either one source prefix or a list of them, and az may leave the other property out.
    $sources = foreach ($rule in $inbound) {
        $values = foreach ($name in 'sourceAddressPrefix', 'sourceAddressPrefixes') {
            if ($rule.PSObject.Properties[$name]) { $rule.$name }
        }
        (@($values | Where-Object { $_ }) | Sort-Object -Unique) -join ', '
    }
    $sources = @($sources)
    $summary = (0..($inbound.Count - 1) | ForEach-Object {
        "$($inbound[$_].priority) $($inbound[$_].access) $($inbound[$_].protocol) from $($sources[$_]) to port $($inbound[$_].destinationPortRange)"
    }) -join "`n"
    if ($inbound.Count -ne 3) { throw "Expected three inbound rules, found $($inbound.Count):`n$summary" }
    $https, $balancer, $deny = $inbound
    if ($https.access -ne 'Allow' -or $https.protocol -ne 'Tcp' -or $https.destinationPortRange -ne '443') { throw "The first rule is not an allow of TCP 443:`n$summary" }
    $allowed = $sources[0]
    $outbound = @(Get-OutboundAddresses $script:WebApp)
    if ($allowed -ne ($outbound -join ', ')) { throw "The allowlist differs from the app's possible outbound addresses.`nAllowed : $allowed`nApp     : $($outbound -join ', ')" }
    if ($balancer.access -ne 'Allow' -or $sources[1] -ne 'AzureLoadBalancer') { throw "The second rule does not allow AzureLoadBalancer:`n$summary" }
    if ($deny.access -ne 'Deny' -or $sources[2] -ne '*' -or $deny.protocol -ne '*' -or $deny.destinationPortRange -ne '*') { throw "The last rule does not deny everything else:`n$summary" }
    "$($nsg.name): TCP 443 from $($outbound.Count) addresses, AzureLoadBalancer, all other inbound denied, no outbound deny rule"
}

Test-Criterion 'A request through external-service succeeds and shows the full client chain' {
    if (-not $script:WebApp) { throw 'external-service was not found.' }
    $operator = $OperatorIpAddress
    if (-not $operator) { $operator = ([string](Invoke-RestMethod 'https://api.ipify.org' -TimeoutSec 30)).Trim() }
    # Documentation addresses that the browser tries to pass off as part of the route, and a claim to
    # have come through another ingress pattern, which would change the hop labels.
    $result = Invoke-TestMode $outputs.externalServiceUrl 'valid' @{ 'X-Forwarded-For' = '192.0.2.1'; 'True-Client-IP' = '192.0.2.2'; 'X-Ingress-Pattern' = '3' }
    if ($result.Outcome -ne 'http' -or $result.OriginStatus -ne '200') { throw (Format-Result $result) }
    $pod = Get-ElementText $result.Received 'pod-name'
    if (-not $pod -or ($script:PodName -and $pod -ne $script:PodName)) { throw "The page names pod '$pod', expected '$($script:PodName)'." }
    $script:ValidSucceeded = $true
    $script:ValidPage = $result.Received

    $hops = @(Get-Hops $result.Received)
    $route = ($hops | ForEach-Object { "$($_.Address)  $($_.Label)" }) -join "`n      "
    if ($hops.Count -ne 3) { throw "Expected three hops (supplied by the browser, end user, external-service):`n      $route" }
    if ($hops[0].Address -ne '192.0.2.1' -or $hops[0].Label -notmatch '^Untrusted') { throw "The address the browser supplied is not shown as untrusted:`n      $route" }
    if ($hops[1].Address -ne $operator -or $hops[1].Label -notmatch '^End user') { throw "Expected this machine ($operator) as the end user:`n      $route" }
    if ((Get-OutboundAddresses $script:WebApp) -notcontains $hops[2].Address -or $hops[2].Label -notmatch '^external-service outbound') { throw "The rightmost hop is not an outbound address of external-service:`n      $route" }
    $pattern = Get-ElementText $result.Received 'ingress-pattern'
    if ($pattern -notmatch '^Pattern 1:') { throw "The page names '$pattern', expected pattern 1." }
    $trueClient = Get-ElementText $result.Received 'true-client-ip'
    if ($trueClient -ne $operator) { throw "True-Client-IP is '$trueClient', expected '$operator'." }
    "HTTP 200 from $($outputs.externalServiceUrl), served by pod $pod; TCP peer $(Get-ElementText $result.Received 'tcp-peer'), X-Forwarded-Proto $(Get-ElementText $result.Received 'x-forwarded-proto'), True-Client-IP $trueClient`n      $route"
}

Test-Criterion "The pod sees AGC's mesh identity in X-Forwarded-Client-Cert" {
    if (-not $script:ValidSucceeded) { throw 'No page, because the valid call failed.' }
    $header = Get-ElementText $script:ValidPage 'x-forwarded-client-cert'
    if ($header -notmatch [regex]::Escape("URI=$agcMeshIdentity") + '(;|,|$)') { throw "Expected URI=$agcMeshIdentity, got: $header" }
    $header
}

# AGC refuses with a TLS alert, never with an HTTP response, and the alert differs: a missing
# certificate and an unknown issuer. Reading the expected one shows what external-service offered,
# so nothing else passes. A connection that closed before the alert was read is tried again.
$rejections = @(
    @{ Mode = 'none'; Alert = 'alert certificate required'; Name = 'No client certificate is rejected by AGC' }
    @{ Mode = 'rogue'; Alert = 'alert unknown ca'; Name = 'A client certificate from a rogue CA is rejected by AGC' }
)
foreach ($case in $rejections) {
    Test-Criterion $case.Name {
        if (-not $script:ValidSucceeded) { throw 'Not judged, because the valid certificate did not get through.' }
        for ($attempt = 1; $attempt -le 20; $attempt++) {
            $result = Invoke-TestMode $outputs.externalServiceUrl $case.Mode
            if ($result.Outcome -eq 'tls-failure' -and $result.Failure -match $case.Alert) {
                return "Attempt ${attempt}: $(Format-Result $result)"
            }
            # On Linux, sending the request can fail on the closed connection before the alert is read.
            if ($result.Outcome -ne 'connection-closed' -or $result.Failure -notmatch 'Broken pipe|reset by peer') {
                throw "Expected a TLS failure with '$($case.Alert)'. $(Format-Result $result)"
            }
        }
        throw "The connection closed every time before '$($case.Alert)' was read. $(Format-Result $result)"
    }
}

# external-service runs on this machine for this one: the same code, the valid client certificate and
# the same AGC frontend, from a source address the NSG does not list.
Test-Criterion 'A request from this machine straight to AGC with a valid client certificate is blocked' {
    # Without a success through external-service in this run, silence would not show who is refused.
    if (-not $script:ValidSucceeded) { throw 'Not judged, because the request through external-service did not succeed.' }
    $address = @([Net.Dns]::GetHostAddresses($agc) | Where-Object { $_.AddressFamily -eq 'InterNetwork' })[0]
    # A dropped packet leaves the connection attempt unanswered; a refusal or reset would be something else.
    $connect = Test-TcpConnect $address 443 20
    if ($connect -ne 'timed-out') { throw "TCP connect to $agc ($address) port 443 gave '$connect', expected no answer." }
    $result = Invoke-WithLocalExternalService $agc { param($externalService) Invoke-TestMode $externalService 'valid' }
    if ($result.Outcome -ne 'unreachable') { throw (Format-Result $result) }
    "TCP connect to $agc ($address) port 443 unanswered after 20 s; $(Format-Result $result)"
}

# Checks of their own for ingress patterns 2 and 3; they use what the checks above have found.
. (Join-Path $PSScriptRoot 'verify-pattern-2.ps1')
. (Join-Path $PSScriptRoot 'verify-pattern-3.ps1')

Write-Step 'Result'
# Said here, so that a run without failures is not read as all five done criteria met.
Write-Host 'NOT CHECKED  The whole environment deploys and tears down by script (done criterion 5)' -ForegroundColor Yellow
Write-Host '      A running environment cannot show this. It takes teardown.ps1 ending without leftovers, then deploy.ps1 from nothing, then this script (docs\runbook.md, Verify).'
$failed = @($script:Results | Where-Object { -not $_ }).Count
Write-Host "$($script:Results.Count - $failed) passed, $failed failed; done criterion 5 not checked"
if ($failed -gt 0) { exit 1 }
exit 0
