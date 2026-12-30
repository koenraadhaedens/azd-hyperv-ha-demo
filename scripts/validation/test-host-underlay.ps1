[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$helper = Join-Path $PSScriptRoot '..\networking\configure-host-underlay.ps1'
$global:NestedHvUnderlayTest = @{ Mapping = $null; Calls = @(); FailMapping = $false; Created = $null; Routes = @() }

function Get-NetRoute { param($AddressFamily) $global:NestedHvUnderlayTest.Routes }
function Get-NetIPAddress {
    param($AddressFamily, $IPAddress, $InterfaceAlias, $ErrorAction)
    if ($IPAddress) { return [pscustomobject]@{ IPAddress = $IPAddress } }
    return [pscustomobject]@{ IPAddress = '192.168.241.1' }
}
function Get-NetNat {
    param($Name, $ErrorAction)
    return [pscustomobject]@{ Name = 'VXLAN-Underlay'; InternalIPInterfaceAddressPrefix = '192.168.241.0/24' }
}
function Get-VMSwitch {
    param($Name, $ErrorAction)
    return [pscustomobject]@{ SwitchType = 'Internal' }
}
function Get-NetNatStaticMapping {
    param($NatName, $ErrorAction)
    return $global:NestedHvUnderlayTest.Mapping
}
function Get-NetFirewallRule { param($Name, $ErrorAction) }
function New-NetFirewallRule {
    param($Name, $DisplayName, $Direction, $Action, $Protocol, $LocalAddress, $LocalPort, $RemoteAddress)
    $global:NestedHvUnderlayTest.Calls += 'firewall'
    $global:NestedHvUnderlayTest.LocalAddress = @($LocalAddress)
    $global:NestedHvUnderlayTest.RemoteAddress = @($RemoteAddress)
}
function Add-NetNatStaticMapping {
    param($NatName, $Protocol, $ExternalIPAddress, $ExternalPort, $InternalIPAddress, $InternalPort, $RemoteExternalIPAddressPrefix)
    $global:NestedHvUnderlayTest.Calls += 'mapping'
    if ($global:NestedHvUnderlayTest.FailMapping) { throw 'Simulated mapping failure.' }
    $global:NestedHvUnderlayTest.Created = @{
        External = $ExternalIPAddress; Remote = $RemoteExternalIPAddressPrefix
        Internal = $InternalIPAddress; Port = $ExternalPort
    }
}
function Remove-NetFirewallRule {
    param($Name)
    $global:NestedHvUnderlayTest.Calls += 'remove-firewall'
}
function Invoke-Underlay {
    param([switch] $Wildcard)
    & $helper -ExternalIp '10.10.0.11' -InternalPrefix '192.168.241.0/24' `
        -GatewayIp '192.168.241.1' -EndpointIp '192.168.241.2' `
        -PeerIps @('10.10.0.12', '10.10.1.20') -AllowWildcardExternal:$Wildcard
}

try {
    Invoke-Underlay -Wildcard | Out-Null
    $created = $global:NestedHvUnderlayTest.Created
    if ($created.External -ne '0.0.0.0/0' -or $created.Remote -ne '10.10.0.0/23' -or
        $created.Internal -ne '192.168.241.2' -or $created.Port -ne 4789 -or
        ($global:NestedHvUnderlayTest.Calls -join ',') -ne 'firewall,mapping' -or
        @(Compare-Object $global:NestedHvUnderlayTest.LocalAddress @('10.10.0.11', '192.168.241.2')).Count -or
        @(Compare-Object $global:NestedHvUnderlayTest.RemoteAddress @('10.10.0.12', '10.10.1.20')).Count) {
        throw 'Wildcard mapping or restricted firewall configuration was incorrect.'
    }
    $global:NestedHvUnderlayTest.Calls = @()
    $global:NestedHvUnderlayTest.FailMapping = $true
    try {
        Invoke-Underlay -Wildcard | Out-Null
        throw 'Mapping failure was not propagated.'
    } catch {
        if ($_.Exception.Message -ne 'Simulated mapping failure.') { throw }
    }
    if (($global:NestedHvUnderlayTest.Calls -join ',') -ne 'firewall,mapping,remove-firewall') {
        throw 'A newly created firewall rule was not removed after mapping failure.'
    }
    $global:NestedHvUnderlayTest.Mapping = [pscustomobject]@{
        Protocol = 'UDP'; ExternalPort = 4789; ExternalIPAddress = '0.0.0.0'
        RemoteExternalIPAddressPrefix = '10.10.0.0/23'; InternalIPAddress = '192.168.241.2'; InternalPort = 4789
    }
    try {
        Invoke-Underlay | Out-Null
        throw 'Wildcard mapping was accepted without opt-in.'
    } catch {
        if ($_.Exception.Message -notlike '*Conflicting static UDP mapping*') { throw }
    }
    $global:NestedHvUnderlayTest.Mapping.RemoteExternalIPAddressPrefix = '0.0.0.0/0'
    try {
        Invoke-Underlay -Wildcard | Out-Null
        throw 'Overly broad source prefix was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*Conflicting static UDP mapping*') { throw }
    }
    try {
        & $helper -ExternalIp '10.10.0.11' -InternalPrefix '192.168.241.0/24' `
            -GatewayIp '192.168.241.1' -EndpointIp '192.168.241.2' `
            -PeerIps @('1.0.0.1', '200.0.0.1') -AllowWildcardExternal | Out-Null
        throw 'A source prefix covering the entire IPv4 space was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*every IPv4 source*') { throw }
    }
    $global:NestedHvUnderlayTest.Routes = @(
        [pscustomobject]@{ DestinationPrefix = '192.168.0.0/16'; InterfaceAlias = 'Ethernet' }
    )
    try {
        Invoke-Underlay -Wildcard | Out-Null
        throw 'Overlapping host route was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*overlaps the proposed underlay*') { throw }
    }
    $global:NestedHvUnderlayTest.Routes = @(
        [pscustomobject]@{ DestinationPrefix = '192.168.241.0/24'; InterfaceAlias = 'vEthernet (VXLAN-Underlay)' }
    )
    $global:NestedHvUnderlayTest.Mapping.RemoteExternalIPAddressPrefix = '10.10.0.0/23'
    $global:NestedHvUnderlayTest.FailMapping = $false
    Invoke-Underlay -Wildcard | Out-Null
    Write-Output 'Host underlay mapping and safety checks passed.'
} finally {
    Remove-Variable -Name NestedHvUnderlayTest -Scope Global
}
