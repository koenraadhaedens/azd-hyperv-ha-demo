param location string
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

resource routeTable 'Microsoft.Network/routeTables@2024-05-01' = {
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

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: 'vnet-lab'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        vnetPrefix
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
        }
      }
      {
        name: 'workloads'
        properties: {
          addressPrefix: workloadPrefix
          routeTable: {
            id: routeTable.id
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

resource routerNsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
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

resource routerNic 'Microsoft.Network/networkInterfaces@2024-05-01' = {
  name: 'nic-router01'
  location: location
  tags: tags
  properties: {
    enableIPForwarding: true
    networkSecurityGroup: {
      id: routerNsg.id
    }
    ipConfigurations: [
      {
        name: 'primary'
        properties: {
          privateIPAllocationMethod: 'Static'
          privateIPAddress: routerIp
          subnet: {
            id: resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, 'infrastructure')
          }
        }
      }
    ]
  }
}

output routerNicId string = routerNic.id
output managementSubnetId string = resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, 'management')
output infrastructureSubnetId string = resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, 'infrastructure')
output bastionSubnetId string = resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, 'AzureBastionSubnet')
