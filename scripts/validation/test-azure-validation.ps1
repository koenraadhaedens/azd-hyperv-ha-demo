[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$validator = Join-Path $PSScriptRoot 'test-azure.ps1'
$previousRouteTable = [Environment]::GetEnvironmentVariable('NESTED_HV_TEST_ROUTE_TABLE', 'Process')
$env:NESTED_HV_TEST_ROUTE_TABLE = '/subscriptions/test/resourceGroups/test-rg/providers/Microsoft.Network/routeTables/attached'
$global:NestedHvValidatedVms = [System.Collections.Generic.List[string]]::new()

function az {
    $global:LASTEXITCODE = 0
    $validRoute = @{
        addressPrefix = '172.20.10.0/24'
        nextHopType = 'VirtualAppliance'
        nextHopIpAddress = '10.10.1.20'
    }
    $command = $args[0..1] -join ' '
    $response = switch ($command) {
        'account show' { @{ id = 'test-subscription' } }
        'vm show' {
            $name = $args[[array]::IndexOf($args, '--name') + 1]
            $global:NestedHvValidatedVms.Add($name)
            @{
                storageProfile = @{ imageReference = @{ sku = '2025-datacenter-core-g2' } }
                securityProfile = @{ securityType = 'Standard' }
                networkProfile = @{ networkInterfaces = @(@{ id = "nic-$name" }) }
            }
        }
        'network nic' {
            @{
                ipConfigurations = @(@{ privateIPAddress = '10.10.1.20'; publicIPAddress = $null })
                networkSecurityGroup = @{ id = 'nsg-test' }
                enableIPForwarding = $true
            }
        }
        'network nsg' { @{ securityRules = @() } }
        'network vnet' {
            @{
                dhcpOptions = @{ dnsServers = @('10.10.0.10') }
                subnets = @(@{ name = 'workloads'; routeTable = @{ id = $env:NESTED_HV_TEST_ROUTE_TABLE } })
            }
        }
        'network route-table' {
            if ($args[2] -eq 'show') {
                $id = $args[[array]::IndexOf($args, '--ids') + 1]
                if ($id -ne $env:NESTED_HV_TEST_ROUTE_TABLE) { throw 'Validator queried the wrong route table.' }
                if ($id -like '*/attached') { @{ routes = @($validRoute) } }
                else { @{ routes = @() } }
            } elseif ($args[2] -eq 'route') {
                @($validRoute)
            } else {
                throw 'Unexpected route-table command.'
            }
        }
        default { throw "Unexpected Azure CLI command: $command" }
    }
    ConvertTo-Json -InputObject $response -Depth 8 -Compress
}

try {
    & $validator -ResourceGroup 'test-rg' | Out-Null
    if ('JUMPSTOR01' -notin $global:NestedHvValidatedVms -or 'STORAGE01' -in $global:NestedHvValidatedVms) {
        throw 'Azure validation did not check the new storage VM name.'
    }
    $global:NestedHvValidatedVms.Clear()
    & $validator -ResourceGroup 'test-rg' -StorageHost 'STORAGE01' | Out-Null
    if ('STORAGE01' -notin $global:NestedHvValidatedVms -or 'JUMPSTOR01' -in $global:NestedHvValidatedVms) {
        throw 'Azure validation did not check the legacy storage VM name.'
    }
    $env:NESTED_HV_TEST_ROUTE_TABLE = '/subscriptions/test/resourceGroups/test-rg/providers/Microsoft.Network/routeTables/other'
    $rejected = $false
    try {
        & $validator -ResourceGroup 'test-rg' | Out-Null
    } catch {
        if ($_.Exception.Message -notlike '*Overlay UDR does not point to the router*') { throw }
        $rejected = $true
    }
    if (-not $rejected) { throw 'Validator accepted a subnet attached to the wrong route table.' }
    Write-Output 'Azure route-table association checks passed.'
} finally {
    Remove-Item Function:\az
    Remove-Variable -Name NestedHvValidatedVms -Scope Global
    [Environment]::SetEnvironmentVariable('NESTED_HV_TEST_ROUTE_TABLE', $previousRouteTable, 'Process')
}
