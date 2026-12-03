// The certificates external-service connects to AGC with, in a Key Vault it reads with its managed
// identity. They are written as secrets through Azure Resource Manager, so the operator needs no
// data-plane role on the vault.
param location string
param vaultName string
param readerPrincipalId string
param tags object

@secure()
param clientCertificatePem string

@secure()
param rogueClientCertificatePem string

@secure()
param caCertificatePem string

var secretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e6'

resource vault 'Microsoft.KeyVault/vaults@2024-11-01' = {
  name: vaultName
  location: location
  // scripts/teardown.ps1 purges only a deleted vault carrying these.
  tags: tags
  properties: {
    tenantId: subscription().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    // Purge protection stays off: teardown purges the vault, or its name would block a redeployment.
    softDeleteRetentionInDays: 7
    publicNetworkAccess: 'Enabled'
  }
}

resource clientCertificate 'Microsoft.KeyVault/vaults/secrets@2024-11-01' = {
  parent: vault
  name: 'agc-client-certificate'
  properties: {
    contentType: 'application/x-pem-file'
    value: clientCertificatePem
  }
}

resource rogueClientCertificate 'Microsoft.KeyVault/vaults/secrets@2024-11-01' = {
  parent: vault
  name: 'agc-rogue-client-certificate'
  properties: {
    contentType: 'application/x-pem-file'
    value: rogueClientCertificatePem
  }
}

resource caCertificate 'Microsoft.KeyVault/vaults/secrets@2024-11-01' = {
  parent: vault
  name: 'agc-ca-certificate'
  properties: {
    contentType: 'application/x-pem-file'
    value: caCertificatePem
  }
}

resource readSecrets 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: vault
  name: guid(vault.id, readerPrincipalId, secretsUserRoleId)
  properties: {
    principalId: readerPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', secretsUserRoleId)
  }
}

output name string = vault.name
// Versioned, so that new certificates change the app settings and App Service reads them at once.
output clientCertificateUri string = clientCertificate.properties.secretUriWithVersion
output rogueClientCertificateUri string = rogueClientCertificate.properties.secretUriWithVersion
output caCertificateUri string = caCertificate.properties.secretUriWithVersion
