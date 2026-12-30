[CmdletBinding()]
param(
    [string] $BicepPath = 'bicep'
)

$ErrorActionPreference = 'Stop'
$main = Join-Path $PSScriptRoot '..\..\infra\main.bicep'
$compiled = & $BicepPath build $main --stdout
if ($LASTEXITCODE -ne 0) {
    throw "Bicep compilation failed with exit code $LASTEXITCODE."
}
$template = $compiled | ConvertFrom-Json
$deployments = @($template.resources | Where-Object { $_.type -eq 'Microsoft.Resources/deployments' -and $_.name -eq 'network' })
if ($deployments.Count -ne 1) {
    throw 'Expected one nested network deployment.'
}
$resources = @($deployments[0].properties.template.resources)
$nics = @($resources | Where-Object type -eq 'Microsoft.Network/networkInterfaces')
$vnets = @($resources | Where-Object type -eq 'Microsoft.Network/virtualNetworks')
$nsgs = @($resources | Where-Object type -eq 'Microsoft.Network/networkSecurityGroups')
if ($nics.Count -ne 1 -or $vnets.Count -ne 1 -or $nsgs.Count -ne 1) {
    throw 'Expected one gateway NIC, VNet and router NSG.'
}
if (-not $nics[0].properties.enableIPForwarding) {
    throw 'Gateway NIC must enable IP forwarding.'
}
if (@($resources | Where-Object type -eq 'Microsoft.Network/publicIPAddresses').Count -ne 0) {
    throw 'The networking foundation must not create public IP addresses.'
}
$hosts = @($template.variables.windowsMachines | Where-Object name -in @('HV01', 'HV02'))
if ($hosts.Count -ne 2 -or @($hosts | Where-Object image -ne '2025-datacenter-core-g2').Count) {
    throw 'Both Hyper-V hosts must use the Gen2 Server Core image.'
}
foreach ($name in @('DC01', 'HV01', 'HV02', 'STORAGE01')) {
    if (@($template.variables.windowsMachines | Where-Object name -eq $name).Count -ne 1) {
        throw "Expected exactly one $name in the VM configuration."
    }
}
if ($template.parameters.adminPassword.type -ne 'secureString') {
    throw 'The shared administrator password must be a secure parameter.'
}
$windowsModule = @($template.resources | Where-Object { $_.copy.name -eq 'windows' })
if ($windowsModule.Count -ne 1) { throw 'Expected a Windows VM module loop.' }
if ($windowsModule[0].properties.parameters.adminPassword.value -ne "[parameters('adminPassword')]") {
    throw 'Windows VMs must receive the shared secure administrator password.'
}
$windowsResources = @($windowsModule[0].properties.template.resources)
if ($windowsModule[0].properties.parameters.bastionSubnetPrefix.value -ne "[parameters('bastionSubnetPrefix')]") {
    throw 'Windows VM modules must receive the Bastion subnet prefix.'
}
$windowsNsg = @($windowsResources | Where-Object type -eq 'Microsoft.Network/networkSecurityGroups')
$rdp = @($windowsNsg.properties.securityRules | Where-Object {
    $_.name -eq 'bastion-rdp' -and $_.properties.direction -eq 'Inbound' -and
    $_.properties.access -eq 'Allow' -and $_.properties.protocol -eq 'Tcp' -and
    $_.properties.sourceAddressPrefix -eq "[parameters('bastionSubnetPrefix')]" -and
    $_.properties.destinationAddressPrefix -eq "[parameters('privateIp')]" -and
    $_.properties.destinationPortRange -eq '3389'
})
if ($windowsNsg.Count -ne 1 -or $rdp.Count -ne 1) {
    throw 'Windows VM NSGs must allow Bastion RDP to the VM private IP.'
}
$vxlanPeers = $windowsModule[0].properties.parameters.vxlanPeerIps
$expectedVxlanPeers = "[if(equals(variables('windowsMachines')[copyIndex()].name, 'HV01'), createObject('value', createArray(parameters('hostTwoIp'), parameters('routerIp'))), if(equals(variables('windowsMachines')[copyIndex()].name, 'HV02'), createObject('value', createArray(parameters('hostOneIp'), parameters('routerIp'))), createObject('value', createArray())))]"
$vxlan = @($windowsResources | Where-Object {
    $_.type -eq 'Microsoft.Network/networkSecurityGroups/securityRules' -and
    $_.condition -eq "[not(empty(parameters('vxlanPeerIps')))]" -and
    $_.name -like "*'vxlan-udp'*" -and $_.properties.priority -eq 105 -and
    $_.properties.direction -eq 'Inbound' -and
    $_.properties.access -eq 'Allow' -and $_.properties.protocol -eq 'Udp' -and
    $_.properties.sourceAddressPrefixes -eq "[parameters('vxlanPeerIps')]" -and
    $_.properties.destinationAddressPrefix -eq "[parameters('privateIp')]" -and
    $_.properties.destinationPortRange -eq "[string(parameters('vxlanPort'))]"
})
$denyVxlan = @($windowsResources | Where-Object {
    $_.type -eq 'Microsoft.Network/networkSecurityGroups/securityRules' -and
    $_.condition -eq "[not(empty(parameters('vxlanPeerIps')))]" -and
    $_.name -like "*'deny-other-vxlan-udp'*" -and $_.properties.priority -eq 106 -and
    $_.properties.direction -eq 'Inbound' -and $_.properties.access -eq 'Deny' -and
    $_.properties.protocol -eq 'Udp' -and $_.properties.sourceAddressPrefix -eq '*' -and
    $_.properties.destinationAddressPrefix -eq "[parameters('privateIp')]" -and
    $_.properties.destinationPortRange -eq "[string(parameters('vxlanPort'))]"
})
$generalUdp = @($windowsNsg.properties.securityRules | Where-Object name -eq 'lab-udp')
if ($vxlanPeers -cne $expectedVxlanPeers -or $vxlan.Count -ne 1 -or $denyVxlan.Count -ne 1 -or $generalUdp.Count -ne 1 -or
    '4789' -in $generalUdp[0].properties.destinationPortRanges) {
    throw 'VXLAN UDP must be allowed only from the other host and router, and only on Hyper-V hosts.'
}
$dnsPrefix = $windowsModule[0].properties.parameters.dnsClientPrefix
$expectedDnsPrefix = "[if(equals(variables('windowsMachines')[copyIndex()].name, 'DC01'), createObject('value', parameters('vnetPrefix')), createObject('value', ''))]"
if ($dnsPrefix -cne $expectedDnsPrefix) {
    throw 'Only DC01 must receive the VNet DNS client prefix.'
}
foreach ($protocol in @('Tcp', 'Udp')) {
    $dns = @($windowsResources | Where-Object {
        $_.type -eq 'Microsoft.Network/networkSecurityGroups/securityRules' -and
        $_.condition -eq "[not(empty(parameters('dnsClientPrefix')))]" -and
        $_.properties.direction -eq 'Inbound' -and $_.properties.access -eq 'Allow' -and
        $_.properties.protocol -eq $protocol -and $_.properties.destinationPortRange -eq '53' -and
        $_.properties.sourceAddressPrefix -eq "[parameters('dnsClientPrefix')]" -and
        $_.properties.destinationAddressPrefix -eq "[parameters('privateIp')]"
    })
    if ($dns.Count -ne 1) { throw "DC01 must allow $protocol DNS from the VNet." }
}
$vm = @($windowsResources | Where-Object type -eq 'Microsoft.Compute/virtualMachines')
if ($vm.Count -ne 1 -or $vm[0].properties.securityProfile.securityType -ne 'Standard') {
    throw 'Windows VM template must explicitly use Standard security type.'
}
if (@($windowsResources | Where-Object type -eq 'Microsoft.Network/publicIPAddresses').Count) {
    throw 'Windows VM templates must not create public IP addresses.'
}
$routerModule = @($template.resources | Where-Object name -eq 'vm-router01')
if ($routerModule.Count -ne 1) { throw 'Expected one router VM module.' }
$routerTemplate = $routerModule[0].properties.template
if ($routerTemplate.parameters.adminPassword.type -ne 'secureString' -or
    $routerModule[0].properties.parameters.adminPassword.value -ne "[parameters('adminPassword')]") {
    throw 'The router must receive the same secure administrator password as the Windows VMs.'
}
$routerResources = @($routerModule[0].properties.template.resources)
$routerVm = @($routerResources | Where-Object type -eq 'Microsoft.Compute/virtualMachines')
if ($routerVm.Count -ne 1 -or
    $routerVm[0].properties.osProfile.linuxConfiguration.disablePasswordAuthentication -ne $false -or
    $routerVm[0].properties.osProfile.adminPassword -ne "[parameters('adminPassword')]") {
    throw 'Router VM must enable password authentication using its secure password parameter.'
}
if ($routerVm[0].properties.osProfile.linuxConfiguration.ssh -or
    $template.parameters.PSObject.Properties.Name -contains 'linuxSshPublicKey') {
    throw 'Router VM must not require or provision an SSH public key.'
}
$parameterFile = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\infra\main.parameters.json') -Raw | ConvertFrom-Json
if ($parameterFile.parameters.adminPassword.value -ne '${ADMIN_PASSWORD}') {
    throw 'The shared password must come from the ADMIN_PASSWORD azd setting.'
}
if ($parameterFile.parameters.PSObject.Properties.Name -contains 'linuxSshPublicKey') {
    throw 'The azd parameters file must not require an SSH public key.'
}
if (@($routerResources | Where-Object type -eq 'Microsoft.Network/publicIPAddresses').Count) {
    throw 'Router VM template must not create public IP addresses.'
}
$subnets = @($vnets[0].properties.subnets)
$bastionSubnet = @($subnets | Where-Object name -eq 'AzureBastionSubnet')
if ($bastionSubnet.Count -ne 1 -or
    $bastionSubnet[0].properties.addressPrefix -ne "[parameters('bastionSubnetPrefix')]" -or
    $template.parameters.bastionSubnetPrefix.defaultValue -ne '10.10.3.0/26' -or
    $deployments[0].properties.parameters.bastionSubnetPrefix.value -ne "[parameters('bastionSubnetPrefix')]") {
    throw 'A dedicated Bastion subnet with the configured /26 default is required.'
}
$bastionModule = @($template.resources | Where-Object {
    $_.type -eq 'Microsoft.Resources/deployments' -and $_.name -eq 'bastion'
})
if ($bastionModule.Count -ne 1 -or
    $bastionModule[0].properties.parameters.subnetId.value -notmatch 'outputs\.bastionSubnetId\.value') {
    throw 'Bastion must use the dedicated subnet from the network deployment.'
}
$bastionResources = @($bastionModule[0].properties.template.resources)
$publicIps = @($bastionResources | Where-Object type -eq 'Microsoft.Network/publicIPAddresses')
$bastions = @($bastionResources | Where-Object type -eq 'Microsoft.Network/bastionHosts')
if ($publicIps.Count -ne 1 -or $publicIps[0].sku.name -ne 'Standard' -or
    $publicIps[0].properties.publicIPAllocationMethod -ne 'Static' -or
    $bastions.Count -ne 1 -or $bastions[0].sku.name -ne 'Basic' -or
    $bastions[0].properties.ipConfigurations[0].properties.subnet.id -ne "[parameters('subnetId')]" -or
    $bastions[0].properties.ipConfigurations[0].properties.publicIPAddress.id -notmatch "pip-bastion") {
    throw 'Basic Bastion must use its dedicated subnet and a Standard static public IP.'
}
$ssh = @($nsgs[0].properties.securityRules | Where-Object {
    $_.name -eq 'bastion-ssh' -and $_.properties.direction -eq 'Inbound' -and
    $_.properties.access -eq 'Allow' -and $_.properties.protocol -eq 'Tcp' -and
    $_.properties.sourceAddressPrefix -eq "[parameters('bastionSubnetPrefix')]" -and
    $_.properties.destinationAddressPrefix -eq "[parameters('routerIp')]" -and
    $_.properties.destinationPortRange -eq '22'
})
if ($ssh.Count -ne 1) { throw 'Router NSG must allow Bastion SSH to the router private IP.' }
$routed = @($subnets | Where-Object { $_.properties.routeTable })
if ($routed.Count -ne 1 -or $routed[0].name -ne 'workloads') {
    throw 'Only the workloads subnet should be associated with the overlay route table.'
}
foreach ($protocol in @('Tcp', 'Udp')) {
    $dns = @($nsgs[0].properties.securityRules | Where-Object {
        $_.properties.direction -eq 'Outbound' -and $_.properties.access -eq 'Allow' -and
        $_.properties.protocol -eq $protocol -and $_.properties.destinationPortRange -eq '53' -and
        $_.properties.sourceAddressPrefix -eq "[parameters('routerIp')]" -and
        $_.properties.destinationAddressPrefix -eq "[parameters('dcIp')]"
    })
    if ($dns.Count -ne 1) { throw "Router must allow $protocol DNS to DC01." }
}
foreach ($direction in @('Inbound', 'Outbound')) {
    $deny = @($nsgs[0].properties.securityRules | Where-Object {
        $_.properties.direction -eq $direction -and
        $_.properties.access -eq 'Deny' -and
        $_.properties.sourceAddressPrefix -eq '*' -and
        $_.properties.destinationAddressPrefix -eq '*'
    })
    if ($deny.Count -ne 1) {
        throw "Expected an explicit catch-all $direction deny on the gateway NSG."
    }
}
Write-Output 'Static network checks passed. No Azure resource or live connectivity was tested.'
