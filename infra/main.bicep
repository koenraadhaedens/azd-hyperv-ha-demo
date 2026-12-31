targetScope = 'subscription'

@minLength(1)
@maxLength(50)
param environmentName string
param location string

@description('Internal mode set by the preprovision safety check; unresolved cannot deploy the network.')
param vnetMode string = 'unresolved'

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
@description('Unique lab password shared by the Windows and Linux administrators.')
@secure()
param adminPassword string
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
var adminUser = 'adminuser'

resource resourceGroup 'Microsoft.Resources/resourceGroups@2024-03-01' = if (vnetMode == 'create') {
  name: 'rg-${environmentName}'
  location: location
  tags: tags
}

resource existingResourceGroup 'Microsoft.Resources/resourceGroups@2024-03-01' existing = {
  name: 'rg-${environmentName}'
}

module network './modules/network.bicep' = {
  scope: existingResourceGroup
  name: 'network'
  dependsOn: [resourceGroup]
  params: {
    location: location
    vnetMode: vnetMode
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
    name: 'JUMPSTOR01'
    ip: storageIp
    management: false
    size: infrastructureVmSize
    image: '2025-datacenter-g2'
    disk: storageDataDiskGiB
  }
]

module windows './modules/windows-vm.bicep' = [for machine in windowsMachines: if (vnetMode == 'create') {
  name: 'vm-${machine.name}'
  scope: existingResourceGroup
  params: {
    location: location
    tags: tags
    name: machine.name
    subnetId: machine.management ? network.outputs.managementSubnetId : network.outputs.infrastructureSubnetId
    privateIp: machine.ip
    size: machine.size
    imageSku: machine.image
    adminUser: adminUser
    adminPassword: adminPassword
    allowedPeerIps: peerIps
    iscsiPeerIps: machine.name == 'JUMPSTOR01' ? [hostOneIp, hostTwoIp] : []
    vxlanPeerIps: machine.name == 'HV01' ? [hostTwoIp, routerIp] : (machine.name == 'HV02' ? [hostOneIp, routerIp] : [])
    vxlanPort: vxlanPort
    dnsClientPrefix: machine.name == 'DC01' ? vnetPrefix : ''
    managementSourcePrefix: managementSourcePrefix
    bastionSubnetPrefix: bastionSubnetPrefix
    osDiskSku: osDiskSku
    dataDiskSizeGiB: machine.disk
  }
}]

module bastion './modules/bastion.bicep' = if (vnetMode == 'create') {
  name: 'bastion'
  scope: existingResourceGroup
  params: {
    location: location
    tags: tags
    subnetId: network.outputs.bastionSubnetId
  }
}

module router './modules/linux-vm.bicep' = if (vnetMode == 'create') {
  name: 'vm-router01'
  scope: existingResourceGroup
  params: {
    location: location
    tags: tags
    name: 'ROUTER01'
    nicId: network.outputs.routerNicId
    size: routerVmSize
    adminUser: adminUser
    adminPassword: adminPassword
    osDiskSku: osDiskSku
  }
}

module existingHostVxlanRules './modules/vxlan-rules.bicep' = [for host in [
  { name: 'HV01', ip: hostOneIp, peer: hostTwoIp }
  { name: 'HV02', ip: hostTwoIp, peer: hostOneIp }
]: if (vnetMode == 'existing') {
  name: 'existing-vxlan-rules-${host.name}'
  scope: existingResourceGroup
  dependsOn: [network]
  params: {
    nsgName: 'nsg-${host.name}'
    privateIp: host.ip
    peerIps: [host.peer, routerIp]
    vxlanPort: vxlanPort
  }
}]

module hostVmconnectRule './modules/vmconnect-rule.bicep' = [for host in [
  { name: 'HV01', ip: hostOneIp }
  { name: 'HV02', ip: hostTwoIp }
]: if (vnetMode == 'create' || vnetMode == 'existing') {
  name: 'vmconnect-rule-${host.name}'
  scope: existingResourceGroup
  dependsOn: [windows, existingHostVxlanRules]
  params: {
    nsgName: 'nsg-${host.name}'
    hostIp: host.ip
    storageIp: storageIp
  }
}]

output resourceGroupName string = existingResourceGroup.name
output routerNicId string = network.outputs.routerNicId
