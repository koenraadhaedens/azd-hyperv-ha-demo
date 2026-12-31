param location string
@allowed([
  'create'
  'existing'
])
param vnetMode string
param tags object
param vnetPrefix string
param managementPrefix string
param infrastructurePrefix string
param workloadPrefix string
param bastionSubnetPrefix string
param overlayPrefix string
param routerIp string
param dcIp string
param hostOneIp string
param hostTwoIp string
param vxlanPort int
param managementSourcePrefix string

resource natPublicIp 'Microsoft.Network/publicIPAddresses@2024-05-01' = if (vnetMode == 'create') {
  name: 'pip-infrastructure-nat'
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

resource infrastructureNat 'Microsoft.Network/natGateways@2024-05-01' = if (vnetMode == 'create') {
  name: 'nat-infrastructure'
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIpAddresses: [
      {
        id: natPublicIp.id
      }
    ]
  }
}

resource routeTable 'Microsoft.Network/routeTables@2024-05-01' = if (vnetMode == 'create') {
  name: 'rt-workloads'
  location: location
  tags: tags
  properties: {
    disableBgpRoutePropagation: false
    routes: [
      {
        name: 'overlay-via-router'
        properties: {
          addressPrefix: overlayPrefix
          nextHopType: 'VirtualAppliance'
          nextHopIpAddress: routerIp
        }
      }
    ]
  }
}

var vnetName = 'vnet-lab'

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = if (vnetMode == 'create') {
  name: vnetName
  location: location
  tags: tags
  dependsOn: [routeTable]
  properties: {
    addressSpace: {
      addressPrefixes: [
        vnetPrefix
      ]
    }
    dhcpOptions: {
      dnsServers: [
        dcIp
      ]
    }
    subnets: [
      {
        name: 'management'
        properties: {
          addressPrefix: managementPrefix
        }
      }
      {
        name: 'infrastructure'
        properties: {
          addressPrefix: infrastructurePrefix
          natGateway: {
            id: infrastructureNat.id
          }
        }
      }
      {
        name: 'workloads'
        properties: {
          addressPrefix: workloadPrefix
          routeTable: {
            id: resourceId('Microsoft.Network/routeTables', 'rt-workloads')
          }
        }
      }
      {
        name: 'AzureBastionSubnet'
        properties: {
          addressPrefix: bastionSubnetPrefix
        }
      }
    ]
  }
}

resource routerNsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = if (vnetMode == 'create') {
  name: 'nsg-router'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'allow-vxlan-in'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Udp'
          sourceAddressPrefixes: [hostOneIp, hostTwoIp]
          sourcePortRange: '*'
          destinationAddressPrefix: routerIp
          destinationPortRange: string(vxlanPort)
        }
      }
      {
        name: 'allow-workload-to-overlay'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: '*'
          sourceAddressPrefix: workloadPrefix
          sourcePortRange: '*'
          destinationAddressPrefix: overlayPrefix
          destinationPortRange: '*'
        }
      }
      {
        name: 'private-ssh'
        properties: {
          priority: 120
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: managementSourcePrefix
          sourcePortRange: '*'
          destinationAddressPrefix: routerIp
          destinationPortRange: '22'
        }
      }
      {
        name: 'bastion-ssh'
        properties: {
          priority: 130
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: bastionSubnetPrefix
          sourcePortRange: '*'
          destinationAddressPrefix: routerIp
          destinationPortRange: '22'
        }
      }
      {
        name: 'deny-in'
        properties: {
          priority: 4096
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
      {
        name: 'allow-vxlan-out'
        properties: {
          priority: 100
          direction: 'Outbound'
          access: 'Allow'
          protocol: 'Udp'
          sourceAddressPrefix: routerIp
          sourcePortRange: '*'
          destinationAddressPrefixes: [hostOneIp, hostTwoIp]
          destinationPortRange: string(vxlanPort)
        }
      }
      {
        name: 'allow-overlay-to-workload'
        properties: {
          priority: 110
          direction: 'Outbound'
          access: 'Allow'
          protocol: '*'
          sourceAddressPrefix: overlayPrefix
          sourcePortRange: '*'
          destinationAddressPrefix: workloadPrefix
          destinationPortRange: '*'
        }
      }
      {
        name: 'allow-dns-tcp-to-dc'
        properties: {
          priority: 120
          direction: 'Outbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: routerIp
          sourcePortRange: '*'
          destinationAddressPrefix: dcIp
          destinationPortRange: '53'
        }
      }
      {
        name: 'allow-dns-udp-to-dc'
        properties: {
          priority: 130
          direction: 'Outbound'
          access: 'Allow'
          protocol: 'Udp'
          sourceAddressPrefix: routerIp
          sourcePortRange: '*'
          destinationAddressPrefix: dcIp
          destinationPortRange: '53'
        }
      }
      {
        name: 'allow-azure-storage-https'
        properties: {
          priority: 140
          direction: 'Outbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: routerIp
          sourcePortRange: '*'
          destinationAddressPrefix: 'Storage'
          destinationPortRange: '443'
        }
      }
      {
        name: 'deny-out'
        properties: {
          priority: 4096
          direction: 'Outbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

resource routerNic 'Microsoft.Network/networkInterfaces@2024-05-01' = if (vnetMode == 'create') {
  name: 'nic-router01'
  location: location
  tags: tags
  dependsOn: [
    vnet
    routerNsg
  ]
  properties: {
    enableIPForwarding: true
    networkSecurityGroup: {
      id: resourceId('Microsoft.Network/networkSecurityGroups', 'nsg-router')
    }
    ipConfigurations: [
      {
        name: 'primary'
        properties: {
          privateIPAllocationMethod: 'Static'
          privateIPAddress: routerIp
          subnet: {
            id: resourceId('Microsoft.Network/virtualNetworks/subnets', vnetName, 'infrastructure')
          }
        }
      }
    ]
  }
}

output routerNicId string = resourceId('Microsoft.Network/networkInterfaces', 'nic-router01')
output managementSubnetId string = resourceId('Microsoft.Network/virtualNetworks/subnets', vnetName, 'management')
output infrastructureSubnetId string = resourceId('Microsoft.Network/virtualNetworks/subnets', vnetName, 'infrastructure')
output bastionSubnetId string = resourceId('Microsoft.Network/virtualNetworks/subnets', vnetName, 'AzureBastionSubnet')
