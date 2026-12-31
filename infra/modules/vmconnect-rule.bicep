param nsgName string
param hostIp string
param storageIp string

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' existing = {
  name: nsgName
}

resource vmconnect 'Microsoft.Network/networkSecurityGroups/securityRules@2024-05-01' = {
  parent: nsg
  name: 'vmconnect-from-storage'
  properties: {
    priority: 115
    direction: 'Inbound'
    access: 'Allow'
    protocol: 'Tcp'
    sourceAddressPrefix: storageIp
    sourcePortRange: '*'
    destinationAddressPrefix: hostIp
    destinationPortRange: '2179'
  }
}
