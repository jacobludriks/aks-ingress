# The ingress patterns the load generator can measure. Dot-source after common.ps1.
# Adding a pattern is adding an entry here; load-test.ps1 needs no change. Each entry has:
#   Name                      shown in the results
#   Address                   the origin gateway's public host name or address
#   Hostname                  the name sent as SNI and Host, which its server certificate carries
#   Subnet                    the origin gateway's subnet in the PoC VNet; its NSG is where the load
#                             generator is admitted
#   NsgRulePriority           a priority free in that NSG, ahead of its rule denying other callers
#   Namespaces                namespaces whose pods are on the private path: their replicas and
#                             resources are recorded, and their CPU is sampled during the load
#   GetOriginCapacity         given the resource group and the deployment outputs, returns the capacity
#                             settings of what is in front of the cluster
# Every origin gateway is called with the edge client certificate and verified against the private CA.

function Get-LoadPatterns([hashtable]$Outputs) {
    return @{
        1 = @{
            Name              = 'edge -> Application Gateway for Containers -> pod'
            Address           = $Outputs.agcFrontendFqdn
            Hostname          = $script:PocHostname
            Subnet            = 'agc'
            NsgRulePriority   = 105
            Namespaces        = @(Get-ChartValue 'namespace')
            GetOriginCapacity = {
                @{ applicationGatewayForContainers = 'scales itself; it has no capacity setting' }
            }
        }
        2 = @{
            Name              = 'edge -> Application Gateway -> Istio ingress gateway -> pod'
            Address           = $Outputs.appGatewayPublicIp
            Hostname          = $script:PocPattern2Hostname
            Subnet            = $Outputs.appGatewaySubnetName
            # 105 and 110 are the platform's rules in this NSG (modules/app-gateway-nsg.bicep).
            NsgRulePriority   = 101
            Namespaces        = @((Get-ChartValue 'namespace'), (Get-ChartValue 'ingressNamespace'))
            GetOriginCapacity = {
                param($ResourceGroup, $Outputs)
                $gateway = Invoke-AzJson @('network', 'application-gateway', 'show', '-g', $ResourceGroup, '-n', $Outputs.appGatewayName)
                [ordered]@{
                    applicationGatewaySku  = $gateway.sku.name
                    autoscaleMinInstances  = $gateway.autoscaleConfiguration.minCapacity
                    autoscaleMaxInstances  = $gateway.autoscaleConfiguration.maxCapacity
                }
            }
        }
        3 = @{
            Name              = 'edge -> Application Gateway -> API Management -> Istio ingress gateway -> pod'
            # The same Application Gateway and NSG as pattern 2, told apart by the host name.
            Address           = $Outputs.appGatewayPublicIp
            Hostname          = $script:PocPattern3Hostname
            Subnet            = $Outputs.appGatewaySubnetName
            NsgRulePriority   = 101
            Namespaces        = @((Get-ChartValue 'namespace'), (Get-ChartValue 'ingressNamespace'))
            GetOriginCapacity = {
                param($ResourceGroup, $Outputs)
                $gateway = Invoke-AzJson @('network', 'application-gateway', 'show', '-g', $ResourceGroup, '-n', $Outputs.appGatewayName)
                $apim = Invoke-AzJson @('resource', 'show', '-g', $ResourceGroup, '-n', $Outputs.apimName,
                    '--resource-type', 'Microsoft.ApiManagement/service', '--api-version', '2024-05-01')
                [ordered]@{
                    applicationGatewaySku  = $gateway.sku.name
                    autoscaleMinInstances  = $gateway.autoscaleConfiguration.minCapacity
                    autoscaleMaxInstances  = $gateway.autoscaleConfiguration.maxCapacity
                    apiManagementSku       = $apim.sku.name
                    apiManagementUnits     = $apim.sku.capacity
                }
            }
        }
    }
}
