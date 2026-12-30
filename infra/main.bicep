targetScope = 'subscription'

@minLength(1)
@maxLength(50)
param environmentName string
param location string

param vnetPrefix string = '10.10.0.0/16'
param managementPrefix string = '10.10.0.0/24'
param infrastructurePrefix string = '10.10.1.0/24'
param workloadPrefix string = '10.10.2.0/24'
param bastionSubnetPrefix string = '10.10.3.0/26'
param overlayPrefix string = '172.20.10.0/24'
param routerIp string = '10.10.1.20'
param hostOneIp string = '10.10.0.11'
param hostTwoIp string = '10.10.0.12'
param dcIp string = '10.10.0.10'
param storageIp string = '10.10.1.10'
param hypervSize string = 'Standard_D8s_v7'
param infrastructureVmSize string = 'Standard_D2s_v7'
param routerVmSize string = 'Standard_D2s_v7'
param windowsAdminUser string
@secure()
param adminPassword string
param linuxAdminUser string
param osDiskSku string = 'StandardSSD_LRS'
@minValue(129)
param storageDataDiskGiB int = 160
param managementSourcePrefix string = '10.10.0.0/24'
@minValue(1)
@maxValue(65535)
param vxlanPort int = 4789

var tags = {
  'azd-env-name': environmentName
  purpose: 'experimental-nested-hyperv'
}

resource resourceGroup 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-${environmentName}'
  location: location
  tags: tags
}

module network './modules/network.bicep' = {
  scope: resourceGroup
  name: 'network'
  params: {
    location: location
    tags: tags
    vnetPrefix: vnetPrefix
    managementPrefix: managementPrefix
    infrastructurePrefix: infrastructurePrefix
    workloadPrefix: workloadPrefix
    bastionSubnetPrefix: bastionSubnetPrefix
    overlayPrefix: overlayPrefix
    routerIp: routerIp
    dcIp: dcIp
    hostOneIp: hostOneIp
    hostTwoIp: hostTwoIp
    vxlanPort: vxlanPort
    managementSourcePrefix: managementSourcePrefix
  }
}

var peerIps = [
  dcIp
  hostOneIp
  hostTwoIp
  storageIp
  routerIp
]

var windowsMachines = [
  {
    name: 'DC01'
    ip: dcIp
    management: true
    size: infrastructureVmSize
    image: '2025-datacenter-g2'
    disk: 0
  }
  {
    name: 'HV01'
    ip: hostOneIp
    management: true
    size: hypervSize
    image: '2025-datacenter-core-g2'
    disk: 0
  }
  {
    name: 'HV02'
    ip: hostTwoIp
    management: true
    size: hypervSize
    image: '2025-datacenter-core-g2'
    disk: 0
  }
  {
    name: 'STORAGE01'
    ip: storageIp
    management: false
    size: infrastructureVmSize
    image: '2025-datacenter-g2'
    disk: storageDataDiskGiB
  }
]

module windows './modules/windows-vm.bicep' = [for machine in windowsMachines: {
  name: 'vm-${machine.name}'
  scope: resourceGroup
  params: {
    location: location
    tags: tags
    name: machine.name
    subnetId: machine.management ? network.outputs.managementSubnetId : network.outputs.infrastructureSubnetId
    privateIp: machine.ip
    size: machine.size
    imageSku: machine.image
    adminUser: windowsAdminUser
    adminPassword: adminPassword
    allowedPeerIps: peerIps
    vxlanPeerIps: machine.name == 'HV01' ? [hostTwoIp, routerIp] : (machine.name == 'HV02' ? [hostOneIp, routerIp] : [])
    vxlanPort: vxlanPort
    dnsClientPrefix: machine.name == 'DC01' ? vnetPrefix : ''
    managementSourcePrefix: managementSourcePrefix
    bastionSubnetPrefix: bastionSubnetPrefix
    osDiskSku: osDiskSku
    dataDiskSizeGiB: machine.disk
  }
}]

module bastion './modules/bastion.bicep' = {
  name: 'bastion'
  scope: resourceGroup
  params: {
    location: location
    tags: tags
    subnetId: network.outputs.bastionSubnetId
  }
}

module router './modules/linux-vm.bicep' = {
  name: 'vm-router01'
  scope: resourceGroup
  params: {
    location: location
    tags: tags
    name: 'ROUTER01'
    nicId: network.outputs.routerNicId
    size: routerVmSize
    adminUser: linuxAdminUser
    adminPassword: adminPassword
    osDiskSku: osDiskSku
  }
}

output resourceGroupName string = resourceGroup.name
output routerNicId string = network.outputs.routerNicId
