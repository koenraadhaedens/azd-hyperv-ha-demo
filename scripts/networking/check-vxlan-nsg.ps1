[CmdletBinding()]
param(
    [Parameter(Mandatory)] $NetworkSecurityGroup,
    [Parameter(Mandatory)] [string] $HostIp,
    [Parameter(Mandatory)] [string[]] $PeerIps,
    [switch] $AllowMissing
)
$ErrorActionPreference = 'Stop'
if ($PeerIps.Count -ne 2 -or @($PeerIps | Select-Object -Unique).Count -ne 2) {
    throw 'Exactly two distinct VXLAN peers are required.'
}
$rules = @($NetworkSecurityGroup.securityRules)
$allow = @($rules | Where-Object name -eq 'vxlan-udp')
$deny = @($rules | Where-Object name -eq 'deny-other-vxlan-udp')
if ($allow.Count -gt 1 -or $deny.Count -gt 1 -or
    (-not $AllowMissing -and ($allow.Count -ne 1 -or $deny.Count -ne 1))) {
    throw 'VXLAN-specific allow and deny rules are required on the host NSG.'
}
$collisions = @($rules | Where-Object {
    $_.direction -eq 'Inbound' -and $_.priority -in @(105, 106) -and
    $_.name -notin @('vxlan-udp', 'deny-other-vxlan-udp')
})
if ($collisions.Count) { throw 'A host NSG rule already uses a reserved VXLAN priority.' }
if ($allow.Count -and ($allow[0].priority -ne 105 -or $allow[0].direction -ne 'Inbound' -or
    $allow[0].access -ne 'Allow' -or $allow[0].protocol -ne 'Udp' -or
    $allow[0].sourcePortRange -ne '*' -or $allow[0].sourcePortRanges -or
    $allow[0].sourceAddressPrefix -or $allow[0].sourceApplicationSecurityGroups -or
    $allow[0].destinationAddressPrefixes -or $allow[0].destinationPortRanges -or
    $allow[0].destinationApplicationSecurityGroups -or
    $allow[0].destinationAddressPrefix -ne $HostIp -or $allow[0].destinationPortRange -ne '4789' -or
    @(Compare-Object @($allow[0].sourceAddressPrefixes | Sort-Object) @($PeerIps | Sort-Object)).Count)) {
    throw 'Host NSG VXLAN allow rule does not match the two intended peers.'
}
if ($deny.Count -and ($deny[0].priority -ne 106 -or $deny[0].direction -ne 'Inbound' -or
    $deny[0].access -ne 'Deny' -or $deny[0].protocol -ne 'Udp' -or
    $deny[0].sourcePortRange -ne '*' -or $deny[0].sourcePortRanges -or
    $deny[0].sourceAddressPrefixes -or $deny[0].sourceApplicationSecurityGroups -or
    $deny[0].destinationAddressPrefixes -or $deny[0].destinationPortRanges -or
    $deny[0].destinationApplicationSecurityGroups -or
    $deny[0].sourceAddressPrefix -ne '*' -or $deny[0].destinationAddressPrefix -ne $HostIp -or
    $deny[0].destinationPortRange -ne '4789')) {
    throw 'Host NSG VXLAN deny rule does not match the required restriction.'
}
$earlierRules = @($rules | Where-Object {
    $_.direction -eq 'Inbound' -and $_.priority -lt 105 -and $_.protocol -in @('*', 'Udp')
})
if ($earlierRules.Count) {
    throw 'A higher-priority UDP or all-protocol rule requires manual security and connectivity review.'
}
if ($allow.Count -eq 1 -and $deny.Count -eq 1) {
    Write-Output 'NESTED_HV_VXLAN_NSG_RESTRICTED'
} else {
    Write-Output 'NESTED_HV_VXLAN_NSG_READY_FOR_DEPLOY'
}
