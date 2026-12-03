// Application Gateway for Containers, "bring your own": the resource, its public frontend and
// subnet association, and the identity the ALB Controller in the cluster configures it with.
param location string
param namePrefix string
param vnetName string
param agcSubnetName string
param oidcIssuerUrl string
param albNamespace string
param nodeResourceGroupName string

var configurationManagerRoleId = 'fbc52c3f-28ad-4303-a892-8a056630b8f1'
var networkContributorRoleId = '4d97b98b-1d4f-4787-a291-c67834d212e7'

resource vnet 'Microsoft.Network/virtualNetworks@2024-07-01' existing = {
  name: vnetName
}

resource subnet 'Microsoft.Network/virtualNetworks/subnets@2024-07-01' existing = {
  parent: vnet
  name: agcSubnetName
}

resource trafficController 'Microsoft.ServiceNetworking/trafficControllers@2025-01-01' = {
  name: 'agc-${namePrefix}'
  location: location
}

resource frontend 'Microsoft.ServiceNetworking/trafficControllers/frontends@2025-01-01' = {
  parent: trafficController
  name: 'frontend'
  location: location
  properties: {}
}

resource association 'Microsoft.ServiceNetworking/trafficControllers/associations@2025-01-01' = {
  parent: trafficController
  name: 'association'
  location: location
  properties: {
    associationType: 'subnets'
    subnet: {
      id: subnet.id
    }
  }
}

resource albIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = {
  name: 'id-${namePrefix}-alb'
  location: location
}

// The service account is the one the ALB Controller chart creates in its namespace.
resource albFederation 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2024-11-30' = {
  parent: albIdentity
  name: 'alb-controller'
  properties: {
    issuer: oidcIssuerUrl
    subject: 'system:serviceaccount:${albNamespace}:alb-controller-sa'
    audiences: [
      'api://AzureADTokenExchange'
    ]
  }
}

resource configureAgc 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, albIdentity.id, configurationManagerRoleId)
  properties: {
    principalId: albIdentity.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', configurationManagerRoleId)
  }
}

resource joinSubnet 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: subnet
  name: guid(subnet.id, albIdentity.id, networkContributorRoleId)
  properties: {
    principalId: albIdentity.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', networkContributorRoleId)
  }
}

module readNodes 'node-reader.bicep' = {
  name: 'alb-node-reader'
  scope: resourceGroup(nodeResourceGroupName)
  params: {
    principalId: albIdentity.properties.principalId
  }
}

output agcId string = trafficController.id
output frontendName string = frontend.name
output frontendFqdn string = frontend.properties.fqdn
output albIdentityClientId string = albIdentity.properties.clientId
