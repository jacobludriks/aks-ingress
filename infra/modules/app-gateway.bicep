// Application Gateway Standard_v2 (no WAF), the origin gateway of ingress patterns 2 and 3: a public
// frontend that requires a client certificate from the private CA, and TLS onwards. For pattern 2 that
// is to the Istio ingress gateway's private address, verified against the same CA; for pattern 3 to API
// Management's own host name, which resolves to its private endpoint and carries a public certificate.
// Application Gateway cannot present a client certificate to a backend, so the ingress gateway admits
// it by source address instead, and API Management has public network access disabled.
//
// A pattern's listener, certificate, backend pool, settings, probe and rule carry its name. Sharing
// one gateway gives both patterns the same capacity settings; they are loaded one at a time.
param location string
param namePrefix string
param vnetName string
param subnetName string

@description('Instances kept running; autoscaling starts from here.')
param minCapacity int = 2

param maxCapacity int = 10

@description('The name pattern 2\'s listener answers to and its certificate carries.')
param pattern2Hostname string

@description('The name sent as SNI and Host to the Istio ingress gateway for pattern 2.')
param pattern2IngressHostname string

@description('The private address of the Istio ingress gateway.')
param ingressPrivateIpAddress string

@description('Pattern 2\'s listener certificate with its key and chain, as a base64 PFX.')
@secure()
param pattern2CertificatePfx string

@secure()
param pattern2CertificatePassword string

@description('The name pattern 3\'s listener answers to and its certificate carries.')
param pattern3Hostname string

@description('API Management\'s own host name, sent as SNI and Host for pattern 3.')
param apiManagementHost string

@description('Pattern 3\'s listener certificate with its key and chain, as a base64 PFX.')
@secure()
param pattern3CertificatePfx string

@secure()
param pattern3CertificatePassword string

@description('The private CA certificate as PEM text.')
@secure()
param caCertificatePem string

var gatewayName = 'agw-${namePrefix}'
var gatewayType = 'Microsoft.Network/applicationGateways'

// What differs between the patterns' listeners, backend pools, probes, settings and rules. The
// listener certificates are listed in the resource itself, so that no key passes through a variable.
var patterns = [
  {
    name: 'pattern-2'
    listenerHostname: pattern2Hostname
    rulePriority: 200
    backendAddress: {
      ipAddress: ingressPrivateIpAddress
    }
    // Sent as SNI and Host, and the name the ingress gateway's certificate must carry.
    backendHostname: pattern2IngressHostname
    backendIssuedByPrivateCa: true
  }
  // Its probe goes through API Management to the pod, so healthy means that the whole private path works.
  {
    name: 'pattern-3'
    listenerHostname: pattern3Hostname
    rulePriority: 300
    backendAddress: {
      fqdn: apiManagementHost
    }
    backendHostname: apiManagementHost
    // No trusted root certificate: API Management's certificate is from a public CA.
    backendIssuedByPrivateCa: false
  }
]

resource vnet 'Microsoft.Network/virtualNetworks@2024-07-01' existing = {
  name: vnetName
}

resource subnet 'Microsoft.Network/virtualNetworks/subnets@2024-07-01' existing = {
  parent: vnet
  name: subnetName
}

resource publicIp 'Microsoft.Network/publicIPAddresses@2024-07-01' = {
  name: 'pip-${namePrefix}-appgw'
  location: location
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

resource gateway 'Microsoft.Network/applicationGateways@2025-03-01' = {
  name: gatewayName
  location: location
  properties: {
    sku: {
      name: 'Standard_v2'
      tier: 'Standard_v2'
    }
    autoscaleConfiguration: {
      minCapacity: minCapacity
      maxCapacity: maxCapacity
    }
    enableHttp2: true
    sslPolicy: {
      policyType: 'Predefined'
      policyName: 'AppGwSslPolicy20220101'
    }
    gatewayIPConfigurations: [
      {
        name: 'gateway'
        properties: {
          subnet: {
            id: subnet.id
          }
        }
      }
    ]
    frontendIPConfigurations: [
      {
        name: 'public'
        properties: {
          publicIPAddress: {
            id: publicIp.id
          }
        }
      }
    ]
    frontendPorts: [
      {
        name: 'https'
        properties: {
          port: 443
        }
      }
    ]
    sslCertificates: [
      {
        name: 'pattern-2'
        properties: {
          data: pattern2CertificatePfx
          password: pattern2CertificatePassword
        }
      }
      {
        name: 'pattern-3'
        properties: {
          data: pattern3CertificatePfx
          password: pattern3CertificatePassword
        }
      }
    ]
    trustedClientCertificates: [
      {
        name: 'private-ca'
        properties: {
          data: base64(caCertificatePem)
        }
      }
    ]
    sslProfiles: [
      {
        name: 'client-certificate-required'
        properties: {
          trustedClientCertificates: [
            {
              id: resourceId('${gatewayType}/trustedClientCertificates', gatewayName, 'private-ca')
            }
          ]
          // Strict: a missing or untrusted client certificate is answered with HTTP 400.
          clientAuthConfiguration: {
            verifyClientAuthMode: 'Strict'
            verifyClientCertIssuerDN: false
            verifyClientRevocation: 'None'
          }
        }
      }
    ]
    trustedRootCertificates: [
      {
        name: 'private-ca'
        properties: {
          data: base64(caCertificatePem)
        }
      }
    ]
    backendAddressPools: [
      for pattern in patterns: {
        name: pattern.name
        properties: {
          backendAddresses: [
            pattern.backendAddress
          ]
        }
      }
    ]
    probes: [
      for pattern in patterns: {
        name: pattern.name
        properties: {
          protocol: 'Https'
          host: pattern.backendHostname
          path: '/'
          interval: 30
          timeout: 30
          unhealthyThreshold: 3
          match: {
            statusCodes: [
              '200-399'
            ]
          }
        }
      }
    ]
    backendHttpSettingsCollection: [
      for pattern in patterns: {
        name: pattern.name
        properties: union(
          {
            protocol: 'Https'
            port: 443
            hostName: pattern.backendHostname
            probe: {
              id: resourceId('${gatewayType}/probes', gatewayName, pattern.name)
            }
            cookieBasedAffinity: 'Disabled'
            requestTimeout: 30
          },
          pattern.backendIssuedByPrivateCa
            ? {
                trustedRootCertificates: [
                  {
                    id: resourceId('${gatewayType}/trustedRootCertificates', gatewayName, 'private-ca')
                  }
                ]
              }
            : {}
        )
      }
    ]
    httpListeners: [
      for pattern in patterns: {
        name: pattern.name
        properties: {
          protocol: 'Https'
          hostName: pattern.listenerHostname
          requireServerNameIndication: true
          frontendIPConfiguration: {
            id: resourceId('${gatewayType}/frontendIPConfigurations', gatewayName, 'public')
          }
          frontendPort: {
            id: resourceId('${gatewayType}/frontendPorts', gatewayName, 'https')
          }
          sslCertificate: {
            id: resourceId('${gatewayType}/sslCertificates', gatewayName, pattern.name)
          }
          sslProfile: {
            id: resourceId('${gatewayType}/sslProfiles', gatewayName, 'client-certificate-required')
          }
        }
      }
    ]
    requestRoutingRules: [
      for pattern in patterns: {
        name: pattern.name
        properties: {
          ruleType: 'Basic'
          priority: pattern.rulePriority
          httpListener: {
            id: resourceId('${gatewayType}/httpListeners', gatewayName, pattern.name)
          }
          backendAddressPool: {
            id: resourceId('${gatewayType}/backendAddressPools', gatewayName, pattern.name)
          }
          backendHttpSettings: {
            id: resourceId('${gatewayType}/backendHttpSettingsCollection', gatewayName, pattern.name)
          }
        }
      }
    ]
  }
}

output name string = gateway.name
output publicIpAddress string = publicIp.properties.ipAddress
