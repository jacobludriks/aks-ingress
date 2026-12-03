<#
.SYNOPSIS
Checks the deployed environment and reports PASS or FAIL for each criterion.
Exits 1 if anything fails. Creates only short-lived probe pods, which it removes.
#>
[CmdletBinding()]
param(
    [string]$ResourceGroup = 'rg-aks-ingress-poc'
)

. (Join-Path $PSScriptRoot 'common.ps1')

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

Write-Step 'Target'
Select-PocSubscription
$outputs = Get-PocOutputs $ResourceGroup
$cluster = $outputs.aksName
$namespace = 'container-service'
$port = 8080
$service = "container-service.$namespace.svc.cluster.local:$port"
# From mcr.microsoft.com, so the probes do not depend on Docker Hub; it includes curl.
$probeImage = 'mcr.microsoft.com/azurelinux/base/core:3.0'
$suffix = [Guid]::NewGuid().ToString('N').Substring(0, 8)
$script:PodIp = $null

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
    $logs = Invoke-AksScript $ResourceGroup $cluster @'
echo "external_services=$(kubectl get services -A -o json | jq -r '[.items[] | select(.spec.type=="LoadBalancer" or .spec.type=="NodePort" or ((.spec.externalIPs // []) | length > 0)) | .metadata.namespace + "/" + .metadata.name] | join(",")')"
echo "node_external_ips=$(kubectl get nodes -o json | jq -r '[.items[].status.addresses[] | select(.type=="ExternalIP") | .address] | join(",")')"
echo "nodes=$(kubectl get nodes -o name | wc -l)"
'@
    $services = Get-ProbeValue $logs 'external_services'
    $nodeIps = Get-ProbeValue $logs 'node_external_ips'
    if ($services) { throw "Services exposed beyond the cluster network: $services" }
    if ($nodeIps) { throw "Nodes with external IP addresses: $nodeIps" }
    "No public IP in $($outputs.nodeResourceGroup), no LoadBalancer or NodePort service, $((Get-ProbeValue $logs 'nodes').Trim()) nodes without external IPs"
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

Write-Step 'Result'
$failed = @($script:Results | Where-Object { -not $_ }).Count
Write-Host "$($script:Results.Count - $failed) passed, $failed failed"
if ($failed -gt 0) { exit 1 }
exit 0
