[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '..\deploy\check-existing-vnet.ps1'
$previous = $env:AZURE_ENV_NAME
$env:AZURE_ENV_NAME = 'test'
$global:VnetTest = @{
    groupExists = $true; groupOwned = $true; mode = ''; failList = $false
    missingVm = $false; conflictingNsg = $false; unrelatedResource = $false
    vnets = @(@{
        name = 'vnet-lab'; location = 'eastus2'
        tags = @{ 'azd-env-name' = 'test'; purpose = 'experimental-nested-hyperv' }
        subnets = @(@{ name = 'management' }, @{ name = 'infrastructure' },
                    @{ name = 'workloads' }, @{ name = 'AzureBastionSubnet' })
    })
}
function azd {
    $global:LASTEXITCODE = 0
    if ($args[0] -eq 'env' -and $args[1] -eq 'get-value') {
        switch ($args[2]) {
            'AZURE_SUBSCRIPTION_ID' { return 'test-subscription' }
            'AZURE_LOCATION' { return 'eastus2' }
            default { throw 'Unexpected environment setting.' }
        }
    }
    if ($args[0] -eq 'env' -and $args[1] -eq 'set' -and $args[2] -eq 'NESTED_VNET_MODE') {
        $global:VnetTest.mode = $args[3]
        return
    }
    throw 'Unexpected azd command.'
}
function az {
    $global:LASTEXITCODE = 0
    if ($args[0] -eq 'group' -and $args[1] -eq 'exists') {
        return $global:VnetTest.groupExists.ToString().ToLowerInvariant()
    }
    if ($args[0] -eq 'group' -and $args[1] -eq 'show') {
        $purpose = if ($global:VnetTest.groupOwned) { 'experimental-nested-hyperv' } else { 'unrelated' }
        return ConvertTo-Json -InputObject @{
            location = 'eastus2'; tags = @{ 'azd-env-name' = 'test'; purpose = $purpose }
        } -Depth 8 -Compress
    }
    if ($args[0] -eq 'resource' -and $args[1] -eq 'list') {
        if ($global:VnetTest.unrelatedResource) { return '[{"name":"existing"}]' }
        return '[]'
    }
    if ($args[0] -eq 'network' -and $args[1] -eq 'vnet') {
        if ($global:VnetTest.failList) { $global:LASTEXITCODE = 1; return }
        return ConvertTo-Json -InputObject @($global:VnetTest.vnets) -Depth 8 -Compress
    }
    if ($args[0] -eq 'vm' -and $args[1] -eq 'list') {
        $names = @('DC01', 'HV01', 'HV02', 'STORAGE01', 'ROUTER01')
        if ($global:VnetTest.missingVm) { $names = @($names | Where-Object { $_ -ne 'STORAGE01' }) }
        return ConvertTo-Json -InputObject @($names | ForEach-Object {
            @{ name = $_; location = 'eastus2'
               tags = @{ 'azd-env-name' = 'test'; purpose = 'experimental-nested-hyperv' } }
        }) -Depth 8 -Compress
    }
    if ($args[0] -eq 'network' -and $args[1] -eq 'nic') {
        $name = $args[[Array]::IndexOf($args, '--name') + 1] -replace '^nic-', ''
        $ip = if ($name -eq 'HV01') { '10.10.0.11' } else { '10.10.0.12' }
        return ConvertTo-Json -InputObject @{
            ipConfigurations = @(@{ privateIPAddress = $ip })
            virtualMachine = @{ id = "/virtualMachines/$name" }
            networkSecurityGroup = @{ id = "/networkSecurityGroups/nsg-$name" }
        } -Depth 8 -Compress
    }
    if ($args[0] -eq 'network' -and $args[1] -eq 'nsg') {
        $rules = if ($global:VnetTest.conflictingNsg) {
            @(@{ name = 'other'; priority = 105; direction = 'Inbound' })
        } else { @() }
        return ConvertTo-Json -InputObject @{
            location = 'eastus2'
            tags = @{ 'azd-env-name' = 'test'; purpose = 'experimental-nested-hyperv' }
            securityRules = @($rules)
        } -Depth 8 -Compress
    }
    throw 'Unexpected Azure command.'
}
function Expect-Failure {
    param([string] $Label, [string] $ExpectedMessage)
    $global:VnetTest.mode = ''
    $failed = $false
    try { & $script | Out-Null } catch {
        $failed = $true
        if ($ExpectedMessage -and $_.Exception.Message -notlike "*$ExpectedMessage*") {
            throw "$Label failed for an unexpected reason: $($_.Exception.Message)"
        }
    }
    if (-not $failed -or $global:VnetTest.mode) { throw "$Label did not fail safely." }
}
try {
    & $script | Out-Null
    if ($global:VnetTest.mode -ne 'existing') { throw 'Existing lab was not selected for preservation.' }
    $global:VnetTest.missingVm = $true
    Expect-Failure 'Incomplete lab' 'Required VM STORAGE01'
    $global:VnetTest.missingVm = $false
    $global:VnetTest.conflictingNsg = $true
    Expect-Failure 'Conflicting NSG priority' 'reserved VXLAN priority'
    $global:VnetTest.conflictingNsg = $false
    $global:VnetTest.groupExists = $false
    & $script | Out-Null
    if ($global:VnetTest.mode -ne 'create') { throw 'A new lab did not select VNet creation.' }
    $global:VnetTest.groupExists = $true
    $global:VnetTest.groupOwned = $false
    Expect-Failure 'Unrelated resource group' 'resource group does not belong'
    $global:VnetTest.groupOwned = $true
    $savedVnets = $global:VnetTest.vnets
    $global:VnetTest.vnets = @()
    $global:VnetTest.unrelatedResource = $true
    Expect-Failure 'Existing resource without lab VNet' 'contains resources but has no lab VNet'
    $global:VnetTest.unrelatedResource = $false
    & $script | Out-Null
    if ($global:VnetTest.mode -ne 'create') { throw 'An empty owned resource group did not select VNet creation.' }
    $global:VnetTest.vnets = $savedVnets
    $global:VnetTest.failList = $true
    Expect-Failure 'VNet listing error'
    $global:VnetTest.failList = $false
    $global:VnetTest.vnets[0].tags.purpose = 'unrelated'
    Expect-Failure 'Unrelated VNet'
    $global:VnetTest.vnets[0].tags.purpose = 'experimental-nested-hyperv'
    $global:VnetTest.vnets[0].subnets = @(@{ name = 'management' })
    Expect-Failure 'Incomplete VNet'
    Write-Output 'Existing VNet preservation checks passed.'
} finally {
    $env:AZURE_ENV_NAME = $previous
    Remove-Variable -Name VnetTest -Scope Global -ErrorAction SilentlyContinue
}
