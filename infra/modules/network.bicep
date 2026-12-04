// New VNet with NAT gateway egress for the cluster nodes. No outbound deny rules.
param location string
param namePrefix string
param agcSubnetNsgId string
param appGatewaySubnetNsgId string

var nodeSubnetName = 'aks-nodes'
var agcSubnetName = 'agc'
var appGatewaySubnetName = 'app-gateway'
var appGatewaySubnetPrefix = '10.0.5.0/24'
var ingressSubnetName = 'istio-ingress'
// The address the Istio ingress gateway's internal load balancer is pinned to, so that Application
// Gateway can name it before the cluster has created the load balancer.
var ingressPrivateIpAddress = '10.0.6.4'

resource natPublicIp 'Microsoft.Network/publicIPAddresses@2024-07-01' = {
  name: 'pip-${namePrefix}-nat'
  location: location
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

resource natGateway 'Microsoft.Network/natGateways@2024-07-01' = {
  name: 'ng-${namePrefix}'
  location: location
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIpAddresses: [
      {
        id: natPublicIp.id
      }
    ]
  }
}

// Subnets are declared inline so that a redeployment does not remove or reset them.
resource vnet 'Microsoft.Network/virtualNetworks@2024-07-01' = {
  name: 'vnet-${namePrefix}'
  location: location
  properties: {
    addressSpace: {
      addressPrefixes: [
        '10.0.0.0/16'
      ]
    }
    subnets: [
      {
        name: nodeSubnetName
        properties: {
          addressPrefix: '10.0.0.0/22'
          natGateway: {
            id: natGateway.id
          }
        }
      }
      // For the Application Gateway for Containers association. With Azure CNI Overlay it must be
      // exactly a /24.
      {
        name: agcSubnetName
        properties: {
          addressPrefix: '10.0.4.0/24'
          networkSecurityGroup: {
            id: agcSubnetNsgId
          }
          delegations: [
            {
              name: 'agc'
              properties: {
                serviceName: 'Microsoft.ServiceNetworking/trafficControllers'
              }
            }
          ]
        }
      }
      // For Application Gateway alone. The ingress gateway admits pattern 2 from this range.
      {
        name: appGatewaySubnetName
        properties: {
          addressPrefix: appGatewaySubnetPrefix
          networkSecurityGroup: {
            id: appGatewaySubnetNsgId
          }
        }
      }
      // For the frontend of the Istio ingress gateway's internal load balancer.
      {
        name: ingressSubnetName
        properties: {
          addressPrefix: '10.0.6.0/27'
        }
      }
    ]
  }
}

output vnetName string = vnet.name
output nodeSubnetName string = nodeSubnetName
output agcSubnetName string = agcSubnetName
output appGatewaySubnetName string = appGatewaySubnetName
output appGatewaySubnetPrefix string = appGatewaySubnetPrefix
output ingressSubnetName string = ingressSubnetName
output ingressPrivateIpAddress string = ingressPrivateIpAddress
