// Azure resources for the PoC, deployed into one dedicated resource group by scripts/deploy.ps1.
targetScope = 'resourceGroup'

@description('Region for every resource.')
param location string = resourceGroup().location

@description('Prefix for resource names.')
param namePrefix string = 'aks-ingress-poc'

@description('Revision of the AKS Istio service mesh add-on.')
param istioRevision string = 'asm-1-30'

// Name of the resource group AKS creates for the nodes; scripts/teardown.ps1 relies on it.
var nodeResourceGroupName = '${resourceGroup().name}-nodes'

// Registry names are global and alphanumeric.
var registryName = 'acr${uniqueString(resourceGroup().id)}'

module network 'modules/network.bicep' = {
  name: 'network'
  params: {
    location: location
    namePrefix: namePrefix
  }
}

module aks 'modules/aks.bicep' = {
  name: 'aks'
  params: {
    location: location
    namePrefix: namePrefix
    istioRevision: istioRevision
    nodeResourceGroupName: nodeResourceGroupName
    vnetName: network.outputs.vnetName
    nodeSubnetName: network.outputs.nodeSubnetName
  }
}

module registry 'modules/registry.bicep' = {
  name: 'registry'
  params: {
    location: location
    registryName: registryName
    pullPrincipalId: aks.outputs.kubeletPrincipalId
  }
}

module agc 'modules/agc.bicep' = {
  name: 'agc'
  params: {
    location: location
    namePrefix: namePrefix
    vnetName: network.outputs.vnetName
    agcSubnetName: network.outputs.agcSubnetName
    oidcIssuerUrl: aks.outputs.oidcIssuerUrl
    nodeResourceGroupName: nodeResourceGroupName
  }
}

output aksName string = aks.outputs.clusterName
output nodeResourceGroup string = nodeResourceGroupName
output oidcIssuerUrl string = aks.outputs.oidcIssuerUrl
output istioRevision string = istioRevision
output vnetName string = network.outputs.vnetName
output registryName string = registryName
output registryLoginServer string = registry.outputs.loginServer
output agcId string = agc.outputs.agcId
output agcFrontendName string = agc.outputs.frontendName
output agcFrontendFqdn string = agc.outputs.frontendFqdn
output albIdentityClientId string = agc.outputs.albIdentityClientId
