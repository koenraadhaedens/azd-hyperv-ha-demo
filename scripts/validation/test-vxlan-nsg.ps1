[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '..\networking\check-vxlan-nsg.ps1'
$allow = [pscustomobject]@{
    name = 'vxlan-udp'; priority = 105; direction = 'Inbound'; access = 'Allow'
    protocol = 'Udp'; destinationAddressPrefix = '10.10.0.11'; destinationPortRange = '4789'
    sourcePortRange = '*'
    sourceAddressPrefixes = @('10.10.0.12', '10.10.1.20')
}
$deny = [pscustomobject]@{
    name = 'deny-other-vxlan-udp'; priority = 106; direction = 'Inbound'; access = 'Deny'
    protocol = 'Udp'; destinationAddressPrefix = '10.10.0.11'; destinationPortRange = '4789'
    sourcePortRange = '*'
    sourceAddressPrefix = '*'
}
$nsg = [pscustomobject]@{ securityRules = @($allow, $deny) }
$arguments = @{ NetworkSecurityGroup = $nsg; HostIp = '10.10.0.11'; PeerIps = @('10.10.0.12', '10.10.1.20') }
function Expect-Failure {
    param([string] $Label)
    $failed = $false
    try { & $script @arguments | Out-Null } catch { $failed = $true }
    if (-not $failed) { throw "$Label was unexpectedly accepted." }
}
if ((& $script @arguments) -cne 'NESTED_HV_VXLAN_NSG_RESTRICTED') { throw 'Matching rules were rejected.' }
$allow.sourceAddressPrefixes = @('10.10.0.0/23')
Expect-Failure 'Broad peer prefix'
$allow.sourceAddressPrefixes = @('10.10.0.12', '10.10.1.20')
$allow.sourcePortRange = '1234'
Expect-Failure 'Restricted VXLAN source port'
$allow.sourcePortRange = '*'
$deny.priority = 110
Expect-Failure 'Late VXLAN deny rule'
$deny.priority = 106
$nsg.securityRules = @($allow)
Expect-Failure 'Missing deny rule'
if ((& $script @arguments -AllowMissing) -cne 'NESTED_HV_VXLAN_NSG_READY_FOR_DEPLOY') {
    throw 'A valid partially provisioned NSG was rejected.'
}
$allow.sourceAddressPrefixes = @('10.10.0.0/23')
$failed = $false
try { & $script @arguments -AllowMissing | Out-Null } catch { $failed = $true }
if (-not $failed) { throw 'A conflicting existing rule was accepted during preflight.' }
$allow.sourceAddressPrefixes = @('10.10.0.12', '10.10.1.20')
$nsg.securityRules += [pscustomobject]@{ name = 'other'; priority = 106; direction = 'Inbound' }
$failed = $false
try { & $script @arguments -AllowMissing | Out-Null } catch { $failed = $true }
if (-not $failed) { throw 'A reserved-priority collision was accepted.' }
$nsg.securityRules = @($allow, $deny)
$nsg.securityRules += [pscustomobject]@{ name = 'earlier'; priority = 100; direction = 'Inbound'; access = 'Allow'; protocol = '*' }
Expect-Failure 'Earlier broad allow'
$nsg.securityRules[-1].access = 'Deny'
Expect-Failure 'Earlier UDP deny'
Write-Output 'VXLAN NSG checks passed.'
