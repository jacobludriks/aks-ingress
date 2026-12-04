// The NSG that API Management's outbound VNet integration requires on its subnet. Inbound rules do not
// apply to a Standard v2 integration subnet: what comes in arrives at the private endpoint.
param location string
param namePrefix string

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-07-01' = {
  name: 'nsg-${namePrefix}-apim'
  location: location
  properties: {
    securityRules: [
      {
        name: 'allow-key-vault-outbound'
        properties: {
          priority: 100
          direction: 'Outbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: 'AzureKeyVault'
          destinationPortRange: '443'
        }
      }
    ]
  }
}

output nsgId string = nsg.id
