// Azure resources for the PoC, deployed into one dedicated resource group by scripts/deploy.ps1.
targetScope = 'resourceGroup'

@description('Region for every resource.')
param location string = resourceGroup().location

@description('Prefix for resource names.')
param namePrefix string = 'aks-ingress-poc'

@description('Revision of the AKS Istio service mesh add-on.')
param istioRevision string = 'asm-1-30'

@description('Tags that mark the cluster, and through it the node resource group, and the Key Vault as this PoC\'s; scripts/teardown.ps1 relies on them.')
param tags object

@description('Namespace the ALB Controller runs in.')
param albNamespace string

@description('The made-up name AGC\'s server certificate carries; external-service sends it as SNI and Host.')
param agcHostname string

@description('Public IPv4 address that alone may browse to external-service. Empty leaves it open.')
param operatorIpAddress string = ''

@description('external-service\'s client certificate and private key, as one PEM text.')
@secure()
param clientCertificatePem string

@description('The client certificate and key from the rogue CA, as one PEM text.')
@secure()
param rogueClientCertificatePem string

@description('The private CA certificate as PEM text.')
@secure()
param caCertificatePem string

// Name of the resource group AKS creates for the nodes; scripts/teardown.ps1 relies on it.
var nodeResourceGroupName = '${resourceGroup().name}-nodes'

// Registry names are global and alphanumeric.
var registryName = 'acr${uniqueString(resourceGroup().id)}'

// App and vault names are global too.
var externalServiceName = 'app-${namePrefix}-${uniqueString(resourceGroup().id)}'
var keyVaultName = 'kv-${uniqueString(resourceGroup().id)}'

// external-service comes first: the NSG allowlist is read from it on every deployment.
module externalService 'modules/external-service.bicep' = {
  name: 'external-service'
  params: {
    location: location
    namePrefix: namePrefix
    appName: externalServiceName
    operatorIpAddress: operatorIpAddress
  }
}

module agcNsg 'modules/agc-nsg.bicep' = {
  name: 'agc-nsg'
  params: {
    location: location
    namePrefix: namePrefix
    allowedSourceAddresses: externalService.outputs.possibleOutboundAddresses
  }
}

module keyVault 'modules/key-vault.bicep' = {
  name: 'key-vault'
  params: {
    location: location
    vaultName: keyVaultName
    readerPrincipalId: externalService.outputs.principalId
    tags: tags
    clientCertificatePem: clientCertificatePem
    rogueClientCertificatePem: rogueClientCertificatePem
    caCertificatePem: caCertificatePem
  }
}

module network 'modules/network.bicep' = {
  name: 'network'
  params: {
    location: location
    namePrefix: namePrefix
    agcSubnetNsgId: agcNsg.outputs.nsgId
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
    tags: tags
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
    albNamespace: albNamespace
    nodeResourceGroupName: nodeResourceGroupName
  }
}

module externalServiceSettings 'modules/external-service-settings.bicep' = {
  name: 'external-service-settings'
  params: {
    appName: externalService.outputs.name
    agcAddress: 'https://${agc.outputs.frontendFqdn}'
    agcHostname: agcHostname
    clientCertificateUri: keyVault.outputs.clientCertificateUri
    rogueClientCertificateUri: keyVault.outputs.rogueClientCertificateUri
    caCertificateUri: keyVault.outputs.caCertificateUri
  }
}

output aksName string = aks.outputs.clusterName
output nodeResourceGroup string = nodeResourceGroupName
output istioRevision string = istioRevision
output vnetName string = network.outputs.vnetName
output registryName string = registryName
output registryLoginServer string = registry.outputs.loginServer
output agcId string = agc.outputs.agcId
output agcFrontendName string = agc.outputs.frontendName
output agcFrontendFqdn string = agc.outputs.frontendFqdn
output albIdentityClientId string = agc.outputs.albIdentityClientId
output externalServiceName string = externalService.outputs.name
output externalServiceUrl string = externalService.outputs.url
output keyVaultName string = keyVault.outputs.name
