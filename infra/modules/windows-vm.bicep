param location string
param tags object
param name string
param subnetId string
param privateIp string
param size string
param imageSku string
param adminUser string
@secure()
param adminPassword string
param allowedPeerIps array
param vxlanPeerIps array = []
param vxlanPort int = 4789
param dnsClientPrefix string = ''
param managementSourcePrefix string
param bastionSubnetPrefix string
param osDiskSku string = 'StandardSSD_LRS'
param dataDiskSizeGiB int = 0

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-${name}'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'lab-tcp'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefixes: allowedPeerIps
          sourcePortRange: '*'
          destinationAddressPrefix: privateIp
          destinationPortRanges: [
            '53'
            '88'
            '135'
            '139'
            '389'
            '445'
            '464'
            '3260'
            '3268-3269'
            '3343'
            '5985-5986'
            '6600'
            '49152-65535'
          ]
        }
      }
      {
        name: 'lab-udp'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Udp'
          sourceAddressPrefixes: allowedPeerIps
          sourcePortRange: '*'
          destinationAddressPrefix: privateIp
          destinationPortRanges: [
            '53'
            '88'
            '123'
            '137-138'
            '389'
            '464'
            '3343'
          ]
        }
      }
      {
        name: 'private-management'
        properties: {
          priority: 120
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: managementSourcePrefix
          sourcePortRange: '*'
          destinationAddressPrefix: privateIp
          destinationPortRanges: [
            '3389'
            '5986'
          ]
        }
      }
      {
        name: 'lab-icmp'
        properties: {
          priority: 130
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Icmp'
          sourceAddressPrefixes: allowedPeerIps
          sourcePortRange: '*'
          destinationAddressPrefix: privateIp
          destinationPortRange: '*'
        }
      }
      {
        name: 'bastion-rdp'
        properties: {
          priority: 160
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: bastionSubnetPrefix
          sourcePortRange: '*'
          destinationAddressPrefix: privateIp
          destinationPortRange: '3389'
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
    ]
  }
}

resource vxlanUdp 'Microsoft.Network/networkSecurityGroups/securityRules@2024-05-01' = if (!empty(vxlanPeerIps)) {
  parent: nsg
  name: 'vxlan-udp'
  properties: {
    priority: 105
    direction: 'Inbound'
    access: 'Allow'
    protocol: 'Udp'
    sourceAddressPrefixes: vxlanPeerIps
    sourcePortRange: '*'
    destinationAddressPrefix: privateIp
    destinationPortRange: string(vxlanPort)
  }
}

resource denyOtherVxlanUdp 'Microsoft.Network/networkSecurityGroups/securityRules@2024-05-01' = if (!empty(vxlanPeerIps)) {
  parent: nsg
  name: 'deny-other-vxlan-udp'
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

resource dnsTcp 'Microsoft.Network/networkSecurityGroups/securityRules@2024-05-01' = if (!empty(dnsClientPrefix)) {
  parent: nsg
  name: 'dns-tcp-from-vnet'
  properties: {
    priority: 140
    direction: 'Inbound'
    access: 'Allow'
    protocol: 'Tcp'
    sourceAddressPrefix: dnsClientPrefix
    sourcePortRange: '*'
    destinationAddressPrefix: privateIp
    destinationPortRange: '53'
  }
}

resource dnsUdp 'Microsoft.Network/networkSecurityGroups/securityRules@2024-05-01' = if (!empty(dnsClientPrefix)) {
  parent: nsg
  name: 'dns-udp-from-vnet'
  properties: {
    priority: 150
    direction: 'Inbound'
    access: 'Allow'
    protocol: 'Udp'
    sourceAddressPrefix: dnsClientPrefix
    sourcePortRange: '*'
    destinationAddressPrefix: privateIp
    destinationPortRange: '53'
  }
}

resource nic 'Microsoft.Network/networkInterfaces@2024-05-01' = {
  name: 'nic-${name}'
  location: location
  tags: tags
  properties: {
    networkSecurityGroup: {
      id: nsg.id
    }
    ipConfigurations: [
      {
        name: 'primary'
        properties: {
          privateIPAllocationMethod: 'Static'
          privateIPAddress: privateIp
          subnet: {
            id: subnetId
          }
        }
      }
    ]
  }
}

resource vm 'Microsoft.Compute/virtualMachines@2025-11-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    hardwareProfile: {
      vmSize: size
    }
    securityProfile: {
      securityType: 'Standard'
    }
    storageProfile: {
      imageReference: {
        publisher: 'MicrosoftWindowsServer'
        offer: 'WindowsServer'
        sku: imageSku
        version: 'latest'
      }
      osDisk: {
        createOption: 'FromImage'
        managedDisk: {
          storageAccountType: osDiskSku
        }
      }
      dataDisks: dataDiskSizeGiB > 0 ? [
        {
          lun: 0
          createOption: 'Empty'
          diskSizeGB: dataDiskSizeGiB
          managedDisk: {
            storageAccountType: osDiskSku
          }
        }
      ] : []
    }
    osProfile: {
      computerName: name
      adminUsername: adminUser
      adminPassword: adminPassword
      windowsConfiguration: {
        provisionVMAgent: true
        enableAutomaticUpdates: true
      }
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: nic.id
        }
      ]
    }
  }
}

output vmId string = vm.id
