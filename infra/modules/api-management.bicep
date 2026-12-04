// API Management Standard v2 of ingress pattern 3 (ADR 0003): one unit, reached through a private
// endpoint and calling out through VNet integration. What it routes where is not here but in
// ../api-management-api.bicep, which scripts/deploy.ps1 deploys only once public network access is
// disabled: Azure refuses to disable it on a service being created, so until then the service has no
// API for the internet to call.
param location string
param namePrefix string
param serviceName string
param tags object
param vnetName string
param integrationSubnetName string
param endpointSubnetName string

@description('The name API Management calls the Istio ingress gateway by.')
param ingressHostname string

@description('The private address of the Istio ingress gateway.')
param ingressPrivateIpAddress string

@description('Enabled only for a service that does not exist yet or has not been closed. scripts/deploy.ps1 passes what the service has, so that a redeployment never opens it again.')
@allowed([
  'Enabled'
  'Disabled'
])
param publicNetworkAccess string

resource vnet 'Microsoft.Network/virtualNetworks@2024-07-01' existing = {
  name: vnetName
}

resource integrationSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-07-01' existing = {
  parent: vnet
  name: integrationSubnetName
}

resource endpointSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-07-01' existing = {
  parent: vnet
  name: endpointSubnetName
}

resource service 'Microsoft.ApiManagement/service@2024-05-01' = {
  name: serviceName
  location: location
  tags: tags
  sku: {
    name: 'StandardV2'
    capacity: 1
  }
  properties: {
    // Required by Azure; no mail is wanted.
    publisherName: 'aks-ingress-poc'
    publisherEmail: 'noreply@example.com'
    publicNetworkAccess: publicNetworkAccess
    // For the v2 tiers, "External" with a subnet is outbound VNet integration.
    virtualNetworkType: 'External'
    virtualNetworkConfiguration: {
      subnetResourceId: integrationSubnet.id
    }
  }
}

resource endpoint 'Microsoft.Network/privateEndpoints@2024-07-01' = {
  name: 'pe-${namePrefix}-apim'
  location: location
  properties: {
    subnet: {
      id: endpointSubnet.id
    }
    privateLinkServiceConnections: [
      {
        name: 'gateway'
        properties: {
          privateLinkServiceId: service.id
          groupIds: [
            'Gateway'
          ]
        }
      }
    ]
  }
}

// Makes the service's own host name, which its public certificate carries and Application Gateway
// calls, resolve to the private endpoint inside the VNet.
resource gatewayZone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: 'privatelink.azure-api.net'
  location: 'global'
}

resource gatewayZoneLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: gatewayZone
  name: 'vnet'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: vnet.id
    }
  }
}

resource endpointDns 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-07-01' = {
  parent: endpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'gateway'
        properties: {
          privateDnsZoneId: gatewayZone.id
        }
      }
    ]
  }
}

// The made-up name of the ingress gateway's entry for pattern 3: API Management sends it as SNI and
// Host, and expects it in the certificate.
resource ingressZone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: ingressHostname
  location: 'global'
}

resource ingressRecord 'Microsoft.Network/privateDnsZones/A@2024-06-01' = {
  parent: ingressZone
  name: '@'
  properties: {
    ttl: 300
    aRecords: [
      {
        ipv4Address: ingressPrivateIpAddress
      }
    ]
  }
}

resource ingressZoneLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: ingressZone
  name: 'vnet'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: vnet.id
    }
  }
}

output name string = service.name
output gatewayHost string = '${serviceName}.azure-api.net'
