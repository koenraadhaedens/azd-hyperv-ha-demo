[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $ResourceGroup,
    [string] $DcIp = '10.10.0.10',
    [string] $RouterIp = '10.10.1.20',
    [string] $OverlayPrefix = '172.20.10.0/24',
    [string] $StorageHost = 'JUMPSTOR01'
)
$ErrorActionPreference = 'Stop'
if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Azure CLI is required.' }
function Invoke-AzJson {
    param([string[]] $Arguments)
    $result = & az @Arguments --output json
    if ($LASTEXITCODE -ne 0) { throw "Azure CLI command failed with exit code $LASTEXITCODE." }
    return ($result | ConvertFrom-Json)
}
$account = Invoke-AzJson -Arguments @('account', 'show')
Write-Output "Checking subscription $($account.id), resource group $ResourceGroup."
$machines = @('DC01', 'HV01', 'HV02', $StorageHost, 'ROUTER01')
foreach ($name in $machines) {
    $vm = Invoke-AzJson -Arguments @('vm', 'show', '--resource-group', $ResourceGroup, '--name', $name)
    if ($name -in @('HV01', 'HV02')) {
        if ($vm.storageProfile.imageReference.sku -ne '2025-datacenter-core-g2') {
            throw "$name is not configured with the expected Server Core image."
        }
        if ($vm.securityProfile.securityType -ne 'Standard') { throw "$name does not use Standard security." }
    }
    if (@($vm.networkProfile.networkInterfaces).Count -ne 1) { throw "$name must have one Azure NIC." }
    $nic = Invoke-AzJson -Arguments @('network', 'nic', 'show', '--ids', $vm.networkProfile.networkInterfaces[0].id)
    if (@($nic.ipConfigurations | Where-Object publicIPAddress).Count) { throw "$name has a public IP on its NIC." }
    if ($name -eq 'ROUTER01') {
        if (-not $nic.enableIPForwarding -or $nic.ipConfigurations[0].privateIPAddress -ne $RouterIp) {
            throw 'Router NIC forwarding or private IP is incorrect.'
        }
    }
    if (-not $nic.networkSecurityGroup.id) { throw "$name has no NIC NSG." }
    $nsg = Invoke-AzJson -Arguments @('network', 'nsg', 'show', '--ids', $nic.networkSecurityGroup.id)
    foreach ($rule in @($nsg.securityRules | Where-Object { $_.direction -eq 'Inbound' -and $_.access -eq 'Allow' })) {
        $sources = @($rule.sourceAddressPrefix) + @($rule.sourceAddressPrefixes)
        if (@($sources | Where-Object { $_ -in @('*', 'Internet', '0.0.0.0/0', '::/0') }).Count) {
            throw "$name has an inbound allow rule open to the internet: $($rule.name)."
        }
    }
}
$vnet = Invoke-AzJson -Arguments @('network', 'vnet', 'show', '--resource-group', $ResourceGroup, '--name', 'vnet-lab')
$dnsServers = @($vnet.dhcpOptions.dnsServers)
if ($dnsServers.Count -ne 1 -or $dnsServers[0] -ne $DcIp) { throw "VNet custom DNS must contain only DC01 ($DcIp)." }
$workload = @($vnet.subnets | Where-Object name -eq 'workloads')
if ($workload.Count -ne 1 -or -not $workload[0].routeTable.id) { throw 'Workload subnet is missing its route table.' }
$routeTable = Invoke-AzJson -Arguments @('network', 'route-table', 'show', '--ids', $workload[0].routeTable.id)
$route = @($routeTable.routes | Where-Object { $_.addressPrefix -eq $OverlayPrefix -and $_.nextHopType -eq 'VirtualAppliance' -and $_.nextHopIpAddress -eq $RouterIp })
if ($route.Count -ne 1) { throw 'Overlay UDR does not point to the router.' }
Write-Output 'Azure VM/NIC/NSG, VNet DNS and configured UDR checks passed. Effective routes, quota, guest OS and live traffic were not tested.'
