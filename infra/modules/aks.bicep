// Private AKS Standard cluster: Istio add-on, Azure CNI Overlay, NAT gateway egress.
param location string
param namePrefix string
param istioRevision string
param nodeResourceGroupName string
param vnetName string
param nodeSubnetName string
param ingressSubnetName string
param tags object

var networkContributorRoleId = '4d97b98b-1d4f-4787-a291-c67834d212e7'

resource vnet 'Microsoft.Network/virtualNetworks@2024-07-01' existing = {
  name: vnetName
}

resource nodeSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-07-01' existing = {
  parent: vnet
  name: nodeSubnetName
}

resource clusterIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = {
  name: 'id-${namePrefix}-aks'
  location: location
}

// A NAT gateway on our own VNet needs a user-assigned identity that can join the subnet
// before the cluster is created.
resource subnetAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: nodeSubnet
  name: guid(nodeSubnet.id, clusterIdentity.id, networkContributorRoleId)
  properties: {
    principalId: clusterIdentity.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', networkContributorRoleId)
  }
}

resource ingressSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-07-01' existing = {
  parent: vnet
  name: ingressSubnetName
}

// To put the Istio ingress gateway's internal load balancer in its subnet.
resource ingressSubnetAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: ingressSubnet
  name: guid(ingressSubnet.id, clusterIdentity.id, networkContributorRoleId)
  properties: {
    principalId: clusterIdentity.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', networkContributorRoleId)
  }
}

resource cluster 'Microsoft.ContainerService/managedClusters@2025-10-01' = {
  name: 'aks-${namePrefix}'
  location: location
  // AKS passes these on to the node resource group.
  tags: tags
  sku: {
    name: 'Base'
    tier: 'Free'
  }
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${clusterIdentity.id}': {}
    }
  }
  properties: {
    dnsPrefix: 'aks-${namePrefix}'
    nodeResourceGroup: nodeResourceGroupName
    apiServerAccessProfile: {
      enablePrivateCluster: true
      enablePrivateClusterPublicFQDN: false
    }
    // Needed later for the ALB Controller's workload identity.
    oidcIssuerProfile: {
      enabled: true
    }
    securityProfile: {
      workloadIdentity: {
        enabled: true
      }
    }
    // Sidecar mode, with the add-on's internal ingress gateway, which pattern 1 does not use.
    // scripts/deploy.ps1 pins its load balancer's address, subnet, traffic policy and replicas.
    serviceMeshProfile: {
      mode: 'Istio'
      istio: {
        revisions: [
          istioRevision
        ]
        components: {
          ingressGateways: [
            {
              enabled: true
              mode: 'Internal'
            }
          ]
        }
      }
    }
    agentPoolProfiles: [
      {
        name: 'system'
        mode: 'System'
        count: 2
        vmSize: 'Standard_D4s_v5'
        osType: 'Linux'
        vnetSubnetID: nodeSubnet.id
        enableNodePublicIP: false
      }
    ]
    networkProfile: {
      networkPlugin: 'azure'
      networkPluginMode: 'overlay'
      outboundType: 'userAssignedNATGateway'
      podCidr: '10.244.0.0/16'
      serviceCidr: '10.100.0.0/16'
      dnsServiceIP: '10.100.0.10'
    }
  }
  dependsOn: [
    subnetAccess
    ingressSubnetAccess
  ]
}

output clusterName string = cluster.name
output oidcIssuerUrl string = cluster.properties.oidcIssuerProfile.issuerURL
output kubeletPrincipalId string = cluster.properties.identityProfile.kubeletidentity.objectId
