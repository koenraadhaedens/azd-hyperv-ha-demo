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
if ($template.parameters.vnetMode.defaultValue -ne 'unresolved') {
    throw 'The internal VNet mode must default to the fail-closed unresolved value.'
}
$deployments = @($template.resources | Where-Object { $_.type -eq 'Microsoft.Resources/deployments' -and $_.name -eq 'network' })
if ($deployments.Count -ne 1) {
    throw 'Expected one nested network deployment.'
}
$allowedNetworkModes = @($deployments[0].properties.template.parameters.vnetMode.allowedValues)
if ($allowedNetworkModes.Count -ne 2 -or 'create' -notin $allowedNetworkModes -or
    'existing' -notin $allowedNetworkModes -or 'unresolved' -in $allowedNetworkModes) {
    throw 'The network module must reject an unresolved VNet mode.'
}
$resources = @($deployments[0].properties.template.resources)
$nics = @($resources | Where-Object type -eq 'Microsoft.Network/networkInterfaces')
$vnets = @($resources | Where-Object type -eq 'Microsoft.Network/virtualNetworks')
$nsgs = @($resources | Where-Object type -eq 'Microsoft.Network/networkSecurityGroups')
if ($nics.Count -ne 1 -or $vnets.Count -ne 1 -or $nsgs.Count -ne 1) {
    throw 'Expected one gateway NIC, VNet and router NSG.'
}
if ($vnets[0].condition -ne "[equals(parameters('vnetMode'), 'create')]" -or
    $deployments[0].properties.parameters.vnetMode.value -ne "[parameters('vnetMode')]" -or
    "[resourceId('Microsoft.Network/virtualNetworks', variables('vnetName'))]" -notin @($nics[0].dependsOn)) {
    throw 'Existing VNets must be preserved, and a new VNet must precede the router NIC.'
}
$vnetDnsServers = @($vnets[0].properties.dhcpOptions.dnsServers)
if ($vnetDnsServers.Count -ne 1 -or $vnetDnsServers[0] -ne "[parameters('dcIp')]" -or
    $deployments[0].properties.parameters.dcIp.value -ne "[parameters('dcIp')]") {
    throw 'New VNets must use the configured DC01 IP as their only DNS server.'
}
$networkWrites = @($resources | Where-Object type -in @(
    'Microsoft.Network/virtualNetworks', 'Microsoft.Network/networkInterfaces',
    'Microsoft.Network/networkSecurityGroups', 'Microsoft.Network/routeTables'
))
if ($networkWrites.Count -ne 4 -or
    @($networkWrites | Where-Object condition -ne "[equals(parameters('vnetMode'), 'create')]").Count) {
    throw 'Existing VNet, route table, router NSG and NIC must not be redeployed.'
}
$group = @($template.resources | Where-Object type -eq 'Microsoft.Resources/resourceGroups')
if ($group.Count -ne 1 -or $group[0].condition -ne "[equals(parameters('vnetMode'), 'create')]") {
    throw 'The existing resource group must not be redeployed.'
}
if (-not $nics[0].properties.enableIPForwarding) {
    throw 'Gateway NIC must enable IP forwarding.'
}
$natIps = @($resources | Where-Object type -eq 'Microsoft.Network/publicIPAddresses')
$natGateways = @($resources | Where-Object type -eq 'Microsoft.Network/natGateways')
$natSubnets = @($vnets[0].properties.subnets | Where-Object { $_.properties.natGateway })
if ($natIps.Count -ne 1 -or $natIps[0].name -ne 'pip-infrastructure-nat' -or
    $natIps[0].condition -ne "[equals(parameters('vnetMode'), 'create')]" -or
    $natIps[0].sku.name -ne 'Standard' -or $natIps[0].properties.publicIPAllocationMethod -ne 'Static' -or
    $natGateways.Count -ne 1 -or $natGateways[0].name -ne 'nat-infrastructure' -or
    $natGateways[0].condition -ne "[equals(parameters('vnetMode'), 'create')]" -or
    $natGateways[0].sku.name -ne 'Standard' -or
    @($natGateways[0].properties.publicIpAddresses).Count -ne 1 -or
    $natGateways[0].properties.publicIpAddresses[0].id -ne "[resourceId('Microsoft.Network/publicIPAddresses', 'pip-infrastructure-nat')]" -or
    $natSubnets.Count -ne 1 -or $natSubnets[0].name -ne 'infrastructure' -or
    $natSubnets[0].properties.natGateway.id -ne "[resourceId('Microsoft.Network/natGateways', 'nat-infrastructure')]") {
    throw 'Only the new infrastructure subnet must receive the Standard NAT gateway and public IP.'
}
$hosts = @($template.variables.windowsMachines | Where-Object name -in @('HV01', 'HV02'))
if ($hosts.Count -ne 2 -or @($hosts | Where-Object image -ne '2025-datacenter-core-g2').Count) {
    throw 'Both Hyper-V hosts must use the Gen2 Server Core image.'
}
foreach ($name in @('DC01', 'HV01', 'HV02', 'JUMPSTOR01')) {
    if (@($template.variables.windowsMachines | Where-Object name -eq $name).Count -ne 1) {
        throw "Expected exactly one $name in the VM configuration."
    }
}
if ($template.parameters.adminPassword.type -ne 'secureString') {
    throw 'The shared administrator password must be a secure parameter.'
}
if ($template.variables.adminUser -cne 'adminuser' -or
    $template.parameters.PSObject.Properties.Name -contains 'windowsAdminUser' -or
    $template.parameters.PSObject.Properties.Name -contains 'linuxAdminUser') {
    throw 'New Windows and Linux VMs must use the fixed administrator username.'
}
$windowsModule = @($template.resources | Where-Object { $_.copy.name -eq 'windows' })
if ($windowsModule.Count -ne 1) { throw 'Expected a Windows VM module loop.' }
if ($windowsModule[0].condition -ne "[equals(parameters('vnetMode'), 'create')]") {
    throw 'Existing Windows VMs, disks, NICs and NSGs must not be redeployed.'
}
if ($windowsModule[0].properties.parameters.adminPassword.value -ne "[parameters('adminPassword')]") {
    throw 'Windows VMs must receive the shared secure administrator password.'
}
if ($windowsModule[0].properties.parameters.adminUser.value -ne "[variables('adminUser')]") {
    throw 'Windows VMs must use the fixed administrator username.'
}
$windowsResources = @($windowsModule[0].properties.template.resources)
if ($windowsModule[0].properties.parameters.bastionSubnetPrefix.value -ne "[parameters('bastionSubnetPrefix')]") {
    throw 'Windows VM modules must receive the Bastion subnet prefix.'
}
$windowsNsg = @($windowsResources | Where-Object type -eq 'Microsoft.Network/networkSecurityGroups')
$iscsiRules = @($windowsResources | Where-Object {
    $_.type -eq 'Microsoft.Network/networkSecurityGroups/securityRules' -and
    $_.condition -eq "[not(empty(parameters('iscsiPeerIps')))]" -and
    $_.name -like "*'iscsi-from-hyperv'*" -and $_.properties.priority -eq 125 -and
    $_.properties.direction -eq 'Inbound' -and $_.properties.access -eq 'Allow' -and
    $_.properties.protocol -eq 'Tcp' -and
    $_.properties.sourceAddressPrefixes -eq "[parameters('iscsiPeerIps')]" -and
    $_.properties.destinationAddressPrefix -eq "[parameters('privateIp')]" -and
    $_.properties.destinationPortRange -eq '3260'
})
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
$iscsiPeers = $windowsModule[0].properties.parameters.iscsiPeerIps
$generalTcp = @($windowsNsg.properties.securityRules | Where-Object name -eq 'lab-tcp')
if ($iscsiRules.Count -ne 1 -or
    $iscsiPeers -notlike "*JUMPSTOR01*" -or
    $iscsiPeers -notlike "*parameters('hostOneIp')*" -or
    $iscsiPeers -notlike "*parameters('hostTwoIp')*" -or
    $generalTcp[0].properties.destinationPortRanges -contains '3260') {
    throw 'Only the two Hyper-V hosts may reach JUMPSTOR01 on iSCSI TCP 3260.'
}
$vxlanPeers = $windowsModule[0].properties.parameters.vxlanPeerIps
$expectedVxlanPeers = "[if(equals(variables('windowsMachines')[copyIndex()].name, 'HV01'), createObject('value', createArray(parameters('hostTwoIp'), parameters('routerIp'))), if(equals(variables('windowsMachines')[copyIndex()].name, 'HV02'), createObject('value', createArray(parameters('hostOneIp'), parameters('routerIp'))), createObject('value', createArray())))]"
$vxlanModule = @($windowsResources | Where-Object {
    $_.type -eq 'Microsoft.Resources/deployments' -and
    $_.condition -eq "[not(empty(parameters('vxlanPeerIps')))]"
})
if ($vxlanModule.Count -ne 1 -or
    $vxlanModule[0].properties.parameters.peerIps.value -ne "[parameters('vxlanPeerIps')]") {
    throw 'New host VXLAN rules must use the shared rule module.'
}
$vxlanResources = @($vxlanModule[0].properties.template.resources)
$vxlan = @($vxlanResources | Where-Object {
    $_.type -eq 'Microsoft.Network/networkSecurityGroups/securityRules' -and
    $_.name -like "*'vxlan-udp'*" -and $_.properties.priority -eq 105 -and
    $_.properties.direction -eq 'Inbound' -and
    $_.properties.access -eq 'Allow' -and $_.properties.protocol -eq 'Udp' -and
    $_.properties.sourceAddressPrefixes -eq "[parameters('peerIps')]" -and
    $_.properties.destinationAddressPrefix -eq "[parameters('privateIp')]" -and
    $_.properties.destinationPortRange -eq "[string(parameters('vxlanPort'))]"
})
$denyVxlan = @($vxlanResources | Where-Object {
    $_.type -eq 'Microsoft.Network/networkSecurityGroups/securityRules' -and
    $_.name -like "*'deny-other-vxlan-udp'*" -and $_.properties.priority -eq 106 -and
    $_.properties.direction -eq 'Inbound' -and $_.properties.access -eq 'Deny' -and
    $_.properties.protocol -eq 'Udp' -and $_.properties.sourceAddressPrefix -eq '*' -and
    $_.properties.destinationAddressPrefix -eq "[parameters('privateIp')]" -and
    $_.properties.destinationPortRange -eq "[string(parameters('vxlanPort'))]"
})
if ($denyVxlan.Count -eq 1 -and
    "[resourceId('Microsoft.Network/networkSecurityGroups/securityRules', parameters('nsgName'), 'vxlan-udp')]" -notin @($denyVxlan[0].dependsOn)) {
    throw 'The VXLAN allow rule must be created before the deny rule on the same NSG.'
}
$generalUdp = @($windowsNsg.properties.securityRules | Where-Object name -eq 'lab-udp')
if ($vxlanPeers -cne $expectedVxlanPeers -or $vxlan.Count -ne 1 -or $denyVxlan.Count -ne 1 -or $generalUdp.Count -ne 1 -or
    '4789' -in $generalUdp[0].properties.destinationPortRanges) {
    throw 'VXLAN UDP must be allowed only from the other host and router, and only on Hyper-V hosts.'
}
$existingRules = @($template.resources | Where-Object { $_.copy.name -eq 'existingHostVxlanRules' })
$expectedHostCount = "[length(createArray(createObject('name', 'HV01', 'ip', parameters('hostOneIp'), 'peer', parameters('hostTwoIp')), createObject('name', 'HV02', 'ip', parameters('hostTwoIp'), 'peer', parameters('hostOneIp'))))]"
if ($existingRules.Count -ne 1 -or
    $existingRules[0].condition -ne "[equals(parameters('vnetMode'), 'existing')]" -or
    $existingRules[0].copy.count -ne $expectedHostCount -or
    (@($existingRules[0].properties.template.resources | Where-Object {
        $_.type -ne 'Microsoft.Network/networkSecurityGroups/securityRules'
    })).Count -or
    @($existingRules[0].properties.template.resources).Count -ne 2 -or
    (ConvertTo-Json -InputObject @($existingRules[0].properties.template.resources) -Depth 20 -Compress) -cne
    (ConvertTo-Json -InputObject $vxlanResources -Depth 20 -Compress)) {
    throw 'Existing mode may deploy only the two targeted VXLAN rules on each host.'
}
$vmconnectModule = @($template.resources | Where-Object { $_.copy.name -eq 'hostVmconnectRule' })
$expectedVmconnectHosts = "[length(createArray(createObject('name', 'HV01', 'ip', parameters('hostOneIp')), createObject('name', 'HV02', 'ip', parameters('hostTwoIp'))))]"
$expectedVmconnectNsg = "[format('nsg-{0}', createArray(createObject('name', 'HV01', 'ip', parameters('hostOneIp')), createObject('name', 'HV02', 'ip', parameters('hostTwoIp')))[copyIndex()].name)]"
$expectedVmconnectIp = "[createArray(createObject('name', 'HV01', 'ip', parameters('hostOneIp')), createObject('name', 'HV02', 'ip', parameters('hostTwoIp')))[copyIndex()].ip]"
if ($vmconnectModule.Count -ne 1 -or
    $vmconnectModule[0].condition -ne "[or(equals(parameters('vnetMode'), 'create'), equals(parameters('vnetMode'), 'existing'))]" -or
    $vmconnectModule[0].copy.count -ne $expectedVmconnectHosts -or
    $vmconnectModule[0].properties.parameters.nsgName.value -ne $expectedVmconnectNsg -or
    $vmconnectModule[0].properties.parameters.hostIp.value -ne $expectedVmconnectIp -or
    $vmconnectModule[0].properties.parameters.storageIp.value -ne "[parameters('storageIp')]" -or
    'windows' -notin @($vmconnectModule[0].dependsOn) -or
    'existingHostVxlanRules' -notin @($vmconnectModule[0].dependsOn)) {
    throw 'Both new and existing host NSGs must receive a VMConnect rule after the other NSG writes.'
}
$vmconnectResources = @($vmconnectModule[0].properties.template.resources)
$vmconnectRule = @($vmconnectResources | Where-Object {
    $_.type -eq 'Microsoft.Network/networkSecurityGroups/securityRules' -and
    $_.name -like "*'vmconnect-from-storage'*" -and $_.properties.priority -eq 115 -and
    $_.properties.direction -eq 'Inbound' -and $_.properties.access -eq 'Allow' -and
    $_.properties.protocol -eq 'Tcp' -and $_.properties.sourcePortRange -eq '*' -and
    $_.properties.sourceAddressPrefix -eq "[parameters('storageIp')]" -and
    $_.properties.destinationAddressPrefix -eq "[parameters('hostIp')]" -and
    $_.properties.destinationPortRange -eq '2179'
})
if ($vmconnectResources.Count -ne 1 -or $vmconnectRule.Count -ne 1 -or
    '2179' -in $generalTcp[0].properties.destinationPortRanges) {
    throw 'VMConnect TCP 2179 must be allowed only from JUMPSTOR01 to each host.'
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
if ($routerModule[0].condition -ne "[equals(parameters('vnetMode'), 'create')]") {
    throw 'The existing router VM must not be redeployed.'
}
$routerTemplate = $routerModule[0].properties.template
if ($routerTemplate.parameters.adminPassword.type -ne 'secureString' -or
    $routerModule[0].properties.parameters.adminPassword.value -ne "[parameters('adminPassword')]") {
    throw 'The router must receive the same secure administrator password as the Windows VMs.'
}
if ($routerModule[0].properties.parameters.adminUser.value -ne "[variables('adminUser')]") {
    throw 'The router VM must use the fixed administrator username.'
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
if ($parameterFile.parameters.PSObject.Properties.Name -contains 'windowsAdminUser' -or
    $parameterFile.parameters.PSObject.Properties.Name -contains 'linuxAdminUser') {
    throw 'Administrator usernames must not be prompted or supplied as azd parameters.'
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
    $bastionModule[0].condition -ne "[equals(parameters('vnetMode'), 'create')]" -or
    $bastionModule[0].properties.parameters.subnetId.value -notmatch 'outputs\.bastionSubnetId\.value') {
    throw 'Bastion must use the dedicated subnet from the network deployment.'
}
$bastionResources = @($bastionModule[0].properties.template.resources)
$publicIps = @($bastionResources | Where-Object type -eq 'Microsoft.Network/publicIPAddresses')
$bastions = @($bastionResources | Where-Object type -eq 'Microsoft.Network/bastionHosts')
if ($publicIps.Count -ne 1 -or $publicIps[0].sku.name -ne 'Standard' -or
    $publicIps[0].properties.publicIPAllocationMethod -ne 'Static' -or
    $bastions.Count -ne 1 -or $bastions[0].sku.name -ne 'Standard' -or
    $bastions[0].properties.enableShareableLink -ne $true -or
    $bastions[0].properties.ipConfigurations[0].properties.subnet.id -ne "[parameters('subnetId')]" -or
    $bastions[0].properties.ipConfigurations[0].properties.publicIPAddress.id -notmatch "pip-bastion") {
    throw 'Standard Bastion must enable shareable links and use its dedicated subnet and a Standard static public IP.'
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
