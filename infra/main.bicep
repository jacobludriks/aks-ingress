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

@description('The made-up name the certificate of Application Gateway\'s listener for pattern 2 carries.')
param pattern2Hostname string

@description('The made-up name the Istio ingress gateway\'s certificate for pattern 2 carries.')
param pattern2IngressHostname string

@description('Pattern 2\'s listener certificate with its key and chain, as a base64 PFX.')
@secure()
param pattern2CertificatePfx string

@secure()
param pattern2CertificatePassword string

@description('The made-up name the certificate of Application Gateway\'s listener for pattern 3 carries.')
param pattern3Hostname string

@description('The made-up name API Management calls the Istio ingress gateway by for pattern 3.')
param pattern3IngressHostname string

@description('Pattern 3\'s listener certificate with its key and chain, as a base64 PFX.')
@secure()
param pattern3CertificatePfx string

@secure()
param pattern3CertificatePassword string

@description('Public network access of API Management. Enabled only until it has been disabled once: scripts/deploy.ps1 passes what the existing service has.')
@allowed([
  'Enabled'
  'Disabled'
])
param apimPublicNetworkAccess string = 'Enabled'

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
// scripts/teardown.ps1 and deploy.ps1 look for a soft-deleted service by this prefix.
var apimName = 'apim-${namePrefix}-${uniqueString(resourceGroup().id)}'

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

// The load generator is deliberately in neither allowlist below: scripts/load-test.ps1 adds a rule of
// its own to the NSG of the origin gateway under load, and deploying these modules replaces an NSG's
// rules, so that no allowance outlives a redeployment.
module agcNsg 'modules/agc-nsg.bicep' = {
  name: 'agc-nsg'
  params: {
    location: location
    namePrefix: namePrefix
    allowedSourceAddresses: externalService.outputs.possibleOutboundAddresses
  }
}

module appGatewayNsg 'modules/app-gateway-nsg.bicep' = {
  name: 'app-gateway-nsg'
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

module apimNsg 'modules/apim-nsg.bicep' = {
  name: 'apim-nsg'
  params: {
    location: location
    namePrefix: namePrefix
  }
}

module network 'modules/network.bicep' = {
  name: 'network'
  params: {
    location: location
    namePrefix: namePrefix
    agcSubnetNsgId: agcNsg.outputs.nsgId
    appGatewaySubnetNsgId: appGatewayNsg.outputs.nsgId
    apimSubnetNsgId: apimNsg.outputs.nsgId
  }
}

module apiManagement 'modules/api-management.bicep' = {
  name: 'api-management'
  params: {
    location: location
    namePrefix: namePrefix
    serviceName: apimName
    tags: tags
    vnetName: network.outputs.vnetName
    integrationSubnetName: network.outputs.apimIntegrationSubnetName
    endpointSubnetName: network.outputs.apimEndpointSubnetName
    ingressHostname: pattern3IngressHostname
    ingressPrivateIpAddress: network.outputs.ingressPrivateIpAddress
    publicNetworkAccess: apimPublicNetworkAccess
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
    ingressSubnetName: network.outputs.ingressSubnetName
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

module appGateway 'modules/app-gateway.bicep' = {
  name: 'app-gateway'
  params: {
    location: location
    namePrefix: namePrefix
    vnetName: network.outputs.vnetName
    subnetName: network.outputs.appGatewaySubnetName
    pattern2Hostname: pattern2Hostname
    pattern2IngressHostname: pattern2IngressHostname
    ingressPrivateIpAddress: network.outputs.ingressPrivateIpAddress
    pattern2CertificatePfx: pattern2CertificatePfx
    pattern2CertificatePassword: pattern2CertificatePassword
    pattern3Hostname: pattern3Hostname
    // Taken from the module's output, so that the gateway is created only once the private endpoint's
    // DNS record exists and it never resolves the public address.
    apiManagementHost: apiManagement.outputs.gatewayHost
    pattern3CertificatePfx: pattern3CertificatePfx
    pattern3CertificatePassword: pattern3CertificatePassword
    caCertificatePem: caCertificatePem
  }
}

module externalServiceSettings 'modules/external-service-settings.bicep' = {
  name: 'external-service-settings'
  params: {
    appName: externalService.outputs.name
    agcAddress: 'https://${agc.outputs.frontendFqdn}'
    agcHostname: agcHostname
    pattern2Address: 'https://${appGateway.outputs.publicIpAddress}'
    pattern2Hostname: pattern2Hostname
    // The same Application Gateway, told apart by the host name.
    pattern3Address: 'https://${appGateway.outputs.publicIpAddress}'
    pattern3Hostname: pattern3Hostname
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
output appGatewayName string = appGateway.outputs.name
output appGatewayPublicIp string = appGateway.outputs.publicIpAddress
output appGatewaySubnetName string = network.outputs.appGatewaySubnetName
output appGatewaySubnetPrefix string = network.outputs.appGatewaySubnetPrefix
output ingressSubnetName string = network.outputs.ingressSubnetName
output ingressPrivateIp string = network.outputs.ingressPrivateIpAddress
output apimName string = apiManagement.outputs.name
output apimGatewayHost string = apiManagement.outputs.gatewayHost
output apimIntegrationSubnetName string = network.outputs.apimIntegrationSubnetName
output apimIntegrationSubnetPrefix string = network.outputs.apimIntegrationSubnetPrefix
output apimEndpointSubnetPrefix string = network.outputs.apimEndpointSubnetPrefix
output externalServiceName string = externalService.outputs.name
output externalServiceUrl string = externalService.outputs.url
output keyVaultName string = keyVault.outputs.name
