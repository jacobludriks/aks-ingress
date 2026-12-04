// What API Management does in ingress pattern 3, deployed by scripts/deploy.ps1 after public network
// access has been disabled: it routes GET requests to the Istio ingress gateway, forwarding the
// headers, verifies the gateway's certificate against the private CA and presents a client certificate.
// No subscription key, token validation, rate limiting or caching.
param serviceName string

@description('The name of the ingress gateway\'s entry for pattern 3, also the subject of its certificate.')
param ingressHostname string

@description('SHA-1 thumbprint of the private CA that issued the ingress gateway\'s certificate.')
param caThumbprint string

@description('SHA-1 thumbprint of a CA that did not issue it, for the control that shows validation is applied.')
param otherCaThumbprint string

@description('The client certificate and key API Management presents to the ingress gateway, as a base64 PFX.')
@secure()
param clientCertificatePfx string

@secure()
param clientCertificatePassword string

resource service 'Microsoft.ApiManagement/service@2024-05-01' existing = {
  name: serviceName
}

resource clientCertificate 'Microsoft.ApiManagement/service/certificates@2024-05-01' = {
  parent: service
  name: 'ingress-client'
  properties: {
    data: clientCertificatePfx
    password: clientCertificatePassword
  }
}

// Two backends that differ only in the issuer they accept. The second names a CA that did not issue
// the ingress gateway's certificate, so every call through it must fail: scripts/verify-pattern-3.ps1
// and deploy.ps1 call it to show that validation is applied and not merely configured.
var backends = [
  {
    name: 'ingress'
    api: 'container-service'
    path: ''
    issuer: caThumbprint
  }
  {
    name: 'ingress-untrusted-ca'
    api: 'control-untrusted-ca'
    path: 'control-untrusted-ca'
    issuer: otherCaThumbprint
  }
]

// CA details on a backend need this API version; API Management then always validates both the name
// and the chain.
resource backend 'Microsoft.ApiManagement/service/backends@2025-03-01-preview' = [
  for item in backends: {
    parent: service
    name: item.name
    properties: {
      url: 'https://${ingressHostname}'
      protocol: 'http'
      credentials: {
        certificateIds: [
          clientCertificate.id
        ]
      }
      tls: {
        validateCertificateChain: true
        validateCertificateName: true
        serverX509Names: [
          {
            name: ingressHostname
            issuerCertificateThumbprint: item.issuer
          }
        ]
      }
    }
  }
]

resource api 'Microsoft.ApiManagement/service/apis@2024-05-01' = [
  for item in backends: {
    parent: service
    name: item.api
    properties: {
      displayName: item.api
      path: item.path
      protocols: [
        'https'
      ]
      subscriptionRequired: false
    }
  }
]

resource operation 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = [
  for (item, index) in backends: {
    parent: api[index]
    name: 'get'
    properties: {
      displayName: 'GET'
      method: 'GET'
      urlTemplate: '/*'
    }
  }
]

resource policy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = [
  for (item, index) in backends: {
    parent: api[index]
    name: 'policy'
    properties: {
      format: 'xml'
      value: '<policies><inbound><base /><set-backend-service backend-id="${item.name}" /></inbound><backend><base /></backend><outbound><base /></outbound><on-error><base /></on-error></policies>'
    }
    dependsOn: [
      backend[index]
    ]
  }
]
