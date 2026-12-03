// New VNet with NAT gateway egress for the cluster nodes. No outbound deny rules.
param location string
param namePrefix string
param agcSubnetNsgId string

var nodeSubnetName = 'aks-nodes'
var agcSubnetName = 'agc'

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
    ]
  }
}

output vnetName string = vnet.name
output nodeSubnetName string = nodeSubnetName
output agcSubnetName string = agcSubnetName
