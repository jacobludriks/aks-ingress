// external-service on Linux App Service: public, HTTPS only, default outbound addresses (no VNet
// integration). Its app settings come later, from external-service-settings.bicep.
param location string
param namePrefix string
param appName string

@description('Public IPv4 address that alone may browse to external-service. Empty leaves it open.')
param operatorIpAddress string

resource plan 'Microsoft.Web/serverfarms@2024-11-01' = {
  name: 'plan-${namePrefix}'
  location: location
  kind: 'linux'
  sku: {
    name: 'B1'
  }
  properties: {
    reserved: true
  }
}

resource app 'Microsoft.Web/sites@2024-11-01' = {
  name: appName
  location: location
  kind: 'app,linux'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    siteConfig: {
      linuxFxVersion: 'DOTNETCORE|10.0'
      // Empty, so that the platform finds the published app: a command naming it would crash the
      // site until the code has been deployed.
      appCommandLine: ''
      alwaysOn: true
      minTlsVersion: '1.2'
      ftpsState: 'Disabled'
      // Both states are spelled out, so that a deployment without the address opens the app again.
      ipSecurityRestrictions: empty(operatorIpAddress)
        ? []
        : [
            {
              name: 'operator'
              priority: 100
              action: 'Allow'
              ipAddress: '${operatorIpAddress}/32'
            }
          ]
      ipSecurityRestrictionsDefaultAction: empty(operatorIpAddress) ? 'Allow' : 'Deny'
      // The deployment endpoint keeps its own rules: code is pushed there.
      scmIpSecurityRestrictionsUseMain: false
      scmIpSecurityRestrictionsDefaultAction: 'Allow'
    }
  }
}

output name string = app.name
output url string = 'https://${app.properties.defaultHostName}'
output principalId string = app.identity.principalId
// The full set App Service may use for this app, not only the addresses in use now.
output possibleOutboundAddresses array = split(app.properties.possibleOutboundIpAddresses, ',')
