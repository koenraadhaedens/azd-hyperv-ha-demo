[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Mocks share state across script scopes and clean it afterward.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'The test helper checks expected failure cases.')]
param()
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '..\deploy\check-existing-vnet.ps1'
$previous = $env:AZURE_ENV_NAME
$env:AZURE_ENV_NAME = 'test'
$global:VnetTest = @{
    groupExists = $true; groupOwned = $true; mode = ''; failList = $false
    missingVm = $false; conflictingNsg = $false; unrelatedResource = $false
    storageIp = '10.10.1.10'; storageName = 'JUMPSTOR01'; savedStorage = ''; bothStorage = $false
    vmconnectRule = 'missing'
    locationMissing = $false; savedLocation = ''; checkedGroup = ''
    vnets = @(@{
        name = 'vnet-lab'; location = 'eastus2'
        tags = @{ 'azd-env-name' = 'test'; purpose = 'experimental-nested-hyperv' }
        subnets = @(@{ name = 'management' }, @{ name = 'infrastructure' },
                    @{ name = 'workloads' }, @{ name = 'AzureBastionSubnet' })
    })
}
function azd {
    $global:LASTEXITCODE = 0
    if ($args[0] -eq 'env' -and $args[1] -eq 'get-values') {
        if (-not $global:VnetTest.locationMissing) { return 'AZURE_LOCATION="eastus2"' }
        return
    }
    if ($args[0] -eq 'env' -and $args[1] -eq 'get-value') {
        switch ($args[2]) {
            'AZURE_SUBSCRIPTION_ID' { return 'test-subscription' }
            'AZURE_LOCATION' {
                if ($global:VnetTest.locationMissing) { $global:LASTEXITCODE = 1; return }
                return 'eastus2'
            }
            default { throw 'Unexpected environment setting.' }
        }
    }
    if ($args[0] -eq 'env' -and $args[1] -eq 'set' -and $args[2] -eq 'NESTED_VNET_MODE') {
        $global:VnetTest.mode = $args[3]
        return
    }
    if ($args[0] -eq 'env' -and $args[1] -eq 'set' -and $args[2] -eq 'NESTED_STORAGE_VM_NAME') {
        $global:VnetTest.savedStorage = $args[3]
        return
    }
    if ($args[0] -eq 'env' -and $args[1] -eq 'set' -and $args[2] -eq 'AZURE_LOCATION') {
        $global:VnetTest.savedLocation = $args[3]
        return
    }
    throw 'Unexpected azd command.'
}
function az {
    $global:LASTEXITCODE = 0
    if ($args[0] -eq 'group' -and $args[1] -eq 'exists') {
        $global:VnetTest.checkedGroup = $args[[Array]::IndexOf($args, '--name') + 1]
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
        $names = @('DC01', 'HV01', 'HV02', $global:VnetTest.storageName, 'ROUTER01')
        if ($global:VnetTest.bothStorage) { $names += 'STORAGE01' }
        if ($global:VnetTest.missingVm) { $names = @($names | Where-Object { $_ -ne $global:VnetTest.storageName }) }
        return ConvertTo-Json -InputObject @($names | ForEach-Object {
            @{ name = $_; location = 'eastus2'
               tags = @{ 'azd-env-name' = 'test'; purpose = 'experimental-nested-hyperv' } }
        }) -Depth 8 -Compress
    }
    if ($args[0] -eq 'network' -and $args[1] -eq 'nic') {
        $name = $args[[Array]::IndexOf($args, '--name') + 1] -replace '^nic-', ''
        $ip = switch ($name) {
            'HV01' { '10.10.0.11' }
            'HV02' { '10.10.0.12' }
            { $_ -in 'JUMPSTOR01', 'STORAGE01' } { $global:VnetTest.storageIp }
            default { throw "Unexpected NIC $name." }
        }
        return ConvertTo-Json -InputObject @{
            ipConfigurations = @(@{ privateIPAddress = $ip })
            virtualMachine = @{ id = "/virtualMachines/$name" }
            networkSecurityGroup = @{ id = "/networkSecurityGroups/nsg-$name" }
        } -Depth 8 -Compress
    }
    if ($args[0] -eq 'network' -and $args[1] -eq 'nsg') {
        $name = $args[[Array]::IndexOf($args, '--name') + 1]
        $hostIp = if ($name -eq 'nsg-HV01') { '10.10.0.11' } else { '10.10.0.12' }
        $rules = if ($global:VnetTest.conflictingNsg) {
            @(@{ name = 'other'; priority = 105; direction = 'Inbound' })
        } elseif ($global:VnetTest.vmconnectRule -eq 'collision') {
            @(@{ name = 'other'; priority = 115; direction = 'Inbound' })
        } elseif ($global:VnetTest.vmconnectRule -in @('valid', 'invalid')) {
            $source = if ($global:VnetTest.vmconnectRule -eq 'valid') { '10.10.1.10' } else { '*' }
            @(@{ name = 'vmconnect-from-storage'; priority = 115; direction = 'Inbound'
                access = 'Allow'; protocol = 'Tcp'; sourcePortRange = '*'
                sourceAddressPrefix = $source; destinationAddressPrefix = $hostIp
                destinationPortRange = '2179' })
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
    if ($global:VnetTest.mode -ne 'existing' -or $global:VnetTest.savedStorage -ne 'JUMPSTOR01') {
        throw 'Existing JUMPSTOR01 lab was not selected for preservation.'
    }
    $global:VnetTest.storageName = 'STORAGE01'
    & $script | Out-Null
    if ($global:VnetTest.mode -ne 'existing' -or $global:VnetTest.savedStorage -ne 'STORAGE01') {
        throw 'Legacy STORAGE01 lab was not selected for preservation.'
    }
    $global:VnetTest.storageName = 'JUMPSTOR01'
    $global:VnetTest.bothStorage = $true
    Expect-Failure 'Ambiguous storage VMs' 'Exactly one JUMPSTOR01 or legacy STORAGE01'
    $global:VnetTest.bothStorage = $false
    $global:VnetTest.missingVm = $true
    Expect-Failure 'Incomplete lab' 'Exactly one JUMPSTOR01 or legacy STORAGE01'
    $global:VnetTest.missingVm = $false
    $global:VnetTest.conflictingNsg = $true
    Expect-Failure 'Conflicting NSG priority' 'reserved VXLAN priority'
    $global:VnetTest.conflictingNsg = $false
    $global:VnetTest.vmconnectRule = 'valid'
    & $script | Out-Null
    if ($global:VnetTest.mode -ne 'existing') { throw 'A matching VMConnect rule must be reusable.' }
    $global:VnetTest.vmconnectRule = 'collision'
    Expect-Failure 'Conflicting VMConnect priority' 'conflicting VMConnect rule or priority'
    $global:VnetTest.vmconnectRule = 'invalid'
    Expect-Failure 'Mismatched VMConnect rule' 'VMConnect rule does not match'
    $global:VnetTest.vmconnectRule = 'missing'
    $global:VnetTest.storageIp = '10.10.1.11'
    Expect-Failure 'Unexpected storage address' 'JUMPSTOR01 NIC does not match'
    $global:VnetTest.storageIp = '10.10.1.10'
    $global:VnetTest.groupExists = $false
    $global:VnetTest.locationMissing = $true
    $env:AZURE_ENV_NAME = 'team1'
    & $script | Out-Null
    if ($global:VnetTest.mode -ne 'create' -or $global:VnetTest.savedStorage -ne 'JUMPSTOR01' -or $global:VnetTest.checkedGroup -ne 'rg-team1' -or
        $global:VnetTest.savedLocation) { throw 'A new team did not safely defer location selection.' }
    $env:AZURE_ENV_NAME = 'team2'
    & $script | Out-Null
    if ($global:VnetTest.checkedGroup -ne 'rg-team2') { throw 'Team resource groups are not isolated.' }
    $env:AZURE_ENV_NAME = 'test'
    $global:VnetTest.groupExists = $true
    & $script | Out-Null
    if ($global:VnetTest.mode -ne 'existing' -or $global:VnetTest.savedLocation -ne 'eastus2') {
        throw 'An owned existing lab did not reuse its location.'
    }
    $global:VnetTest.locationMissing = $false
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
