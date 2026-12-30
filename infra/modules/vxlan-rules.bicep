param nsgName string
param privateIp string
param peerIps array
param vxlanPort int

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' existing = {
  name: nsgName
}

resource vxlanUdp 'Microsoft.Network/networkSecurityGroups/securityRules@2024-05-01' = {
  parent: nsg
  name: 'vxlan-udp'
  properties: {
    priority: 105
    direction: 'Inbound'
    access: 'Allow'
    protocol: 'Udp'
    sourceAddressPrefixes: peerIps
    sourcePortRange: '*'
    destinationAddressPrefix: privateIp
    destinationPortRange: string(vxlanPort)
  }
}

resource denyOtherVxlanUdp 'Microsoft.Network/networkSecurityGroups/securityRules@2024-05-01' = {
  parent: nsg
  name: 'deny-other-vxlan-udp'
  dependsOn: [vxlanUdp]
  properties: {
    priority: 106
    direction: 'Inbound'
    access: 'Deny'
    protocol: 'Udp'
    sourceAddressPrefix: '*'
    sourcePortRange: '*'
    destinationAddressPrefix: privateIp
    destinationPortRange: string(vxlanPort)
  }
}
