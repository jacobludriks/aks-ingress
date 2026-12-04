# What deploy.ps1 and verify.ps1 need for the ingress patterns that go through Application Gateway and
# the Istio ingress gateway. Dot-source after common.ps1. Written for Windows PowerShell 5.1.

# Replicas of the ingress gateway, held fixed so that load tests do not measure its autoscaling. The
# add-on allows no fewer.
$script:IngressReplicas = 2

# Gives the add-on's internal ingress gateway what Bicep cannot: its load balancer frontend in the
# given subnet at the given private address, the caller's own source address at the gateway
# (externalTrafficPolicy Local), and a fixed number of replicas. Waits until it has them.
function Set-PocIngressGateway([string]$ResourceGroup, [string]$Cluster, [string]$Subnet, [string]$Address, [string]$Revision) {
    $script = @'
kubectl annotate service __GATEWAY__ -n __NAMESPACE__ --overwrite \
  service.beta.kubernetes.io/azure-load-balancer-internal-subnet=__SUBNET__ \
  service.beta.kubernetes.io/azure-load-balancer-ipv4=__ADDRESS__
kubectl patch service __GATEWAY__ -n __NAMESPACE__ --type merge --patch '{"spec":{"externalTrafficPolicy":"Local"}}'
kubectl patch hpa __GATEWAY__-__REVISION__ -n __NAMESPACE__ --type merge \
  --patch '{"spec":{"minReplicas":__REPLICAS__,"maxReplicas":__REPLICAS__}}'
address=''
for attempt in $(seq 36); do
  address=$(kubectl get service __GATEWAY__ -n __NAMESPACE__ -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
  if [ "$address" = "__ADDRESS__" ]; then break; fi
  sleep 5
done
if [ "$address" != "__ADDRESS__" ]; then
  kubectl describe service __GATEWAY__ -n __NAMESPACE__
  echo "The load balancer has address '$address', not __ADDRESS__."
  exit 1
fi
kubectl rollout status deployment/__GATEWAY__-__REVISION__ -n __NAMESPACE__ --timeout=60s
kubectl get service,hpa -n __NAMESPACE__
kubectl get pods -n __NAMESPACE__ -o wide
'@ -creplace '__GATEWAY__', (Get-ChartValue 'ingressGateway') -creplace '__NAMESPACE__', (Get-ChartValue 'ingressNamespace') `
        -creplace '__SUBNET__', $Subnet -creplace '__ADDRESS__', $Address -creplace '__REVISION__', $Revision `
        -creplace '__REPLICAS__', $script:IngressReplicas
    return (Invoke-AksScript $ResourceGroup $Cluster $script)
}

# What Application Gateway's health probe has found for the backend of this name: one object per
# server, with its address, health and the probe's own account of it.
function Get-AppGatewayBackendHealth([string]$ResourceGroup, [string]$Gateway, [string]$Pool) {
    $health = Invoke-AzJson @('network', 'application-gateway', 'show-backend-health', '-g', $ResourceGroup, '-n', $Gateway)
    foreach ($backend in @($health.backendAddressPools)) {
        if (($backend.backendAddressPool.id -split '/')[-1] -ne $Pool) { continue }
        foreach ($settings in @($backend.backendHttpSettingsCollection)) {
            foreach ($server in @($settings.servers)) {
                $log = if ($server.PSObject.Properties['healthProbeLog']) { [string]$server.healthProbeLog } else { '' }
                New-Object psobject -Property @{ Address = $server.address; Health = [string]$server.health; Log = $log }
            }
        }
    }
}

# Waits until Application Gateway finds every server of the backend healthy, which takes TLS to it
# with a certificate the private CA signed for the name the gateway sends.
function Wait-AppGatewayBackend([string]$ResourceGroup, [string]$Gateway, [string]$Pool, [int]$TimeoutMinutes = 6) {
    $until = (Get-Date).AddMinutes($TimeoutMinutes)
    while ($true) {
        $servers = @(Get-AppGatewayBackendHealth $ResourceGroup $Gateway $Pool)
        $report = ($servers | ForEach-Object { "$($_.Address) $($_.Health) $($_.Log)" }) -join "`n"
        if ($servers.Count -gt 0 -and @($servers | Where-Object { $_.Health -ne 'Healthy' }).Count -eq 0) {
            Write-Host $report
            return
        }
        if ((Get-Date) -gt $until) { throw "Application Gateway does not find backend '$Pool' healthy after $TimeoutMinutes minutes:`n$report" }
        Write-Host "Not yet: $report"
        Start-Sleep -Seconds 20
    }
}
