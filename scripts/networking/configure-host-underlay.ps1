[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string] $ExternalIp,
    [Parameter(Mandatory)] [string] $InternalPrefix,
    [Parameter(Mandatory)] [string] $GatewayIp,
    [Parameter(Mandatory)] [string] $EndpointIp,
    [Parameter(Mandatory)] [string[]] $PeerIps,
    [string] $SwitchName = 'VXLAN-Underlay',
    [string] $NatName = 'VXLAN-Underlay',
    [int] $Port = 4789,
    [switch] $AllowWildcardExternal
)
$ErrorActionPreference = 'Stop'
if ($InternalPrefix -notmatch '/24$') { throw 'This helper currently supports only a /24 internal subnet.' }
$networkText = ($InternalPrefix -split '/')[0]
$addresses = @($networkText, $GatewayIp, $EndpointIp, $ExternalIp) + $PeerIps
foreach ($address in $addresses) {
    $parsed = $null
    if (-not [System.Net.IPAddress]::TryParse($address, [ref] $parsed) -or
        $parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        throw "Expected an IPv4 address: $address"
    }
}
$networkBytes = ([ipaddress] $networkText).GetAddressBytes()
$gatewayBytes = ([ipaddress] $GatewayIp).GetAddressBytes()
$endpointBytes = ([ipaddress] $EndpointIp).GetAddressBytes()
if ($networkBytes[3] -ne 0 -or
    "$($networkBytes[0]).$($networkBytes[1]).$($networkBytes[2])" -ne "$($gatewayBytes[0]).$($gatewayBytes[1]).$($gatewayBytes[2])" -or
    "$($networkBytes[0]).$($networkBytes[1]).$($networkBytes[2])" -ne "$($endpointBytes[0]).$($endpointBytes[1]).$($endpointBytes[2])" -or
    $gatewayBytes[3] -in @(0, 255) -or $endpointBytes[3] -in @(0, 255) -or $GatewayIp -eq $EndpointIp) {
    throw 'Gateway and endpoint must be distinct usable addresses inside the specified /24 network.'
}
if ($PeerIps.Count -lt 2 -or @($PeerIps | Select-Object -Unique).Count -ne $PeerIps.Count -or
    $ExternalIp -in $PeerIps -or $Port -lt 1 -or $Port -gt 65535) {
    throw 'Specify at least two distinct remote peers and a valid UDP port.'
}
$peerValues = @($PeerIps | ForEach-Object {
    $bytes = ([ipaddress] $_).GetAddressBytes()
    ([uint64] $bytes[0] -shl 24) -bor ([uint64] $bytes[1] -shl 16) -bor
        ([uint64] $bytes[2] -shl 8) -bor [uint64] $bytes[3]
})
$differentBits = [uint64] 0
foreach ($peerValue in $peerValues) { $differentBits = $differentBits -bor ($peerValues[0] -bxor $peerValue) }
$hostBits = 0
while ($differentBits -gt 0) {
    $differentBits = $differentBits -shr 1
    $hostBits++
}
$mask = ([uint64] 4294967295 -shl $hostBits) -band [uint64] 4294967295
$network = $peerValues[0] -band $mask
$networkBytes = [byte[]] @(
    (($network -shr 24) -band 255), (($network -shr 16) -band 255),
    (($network -shr 8) -band 255), ($network -band 255)
)
$remotePrefix = '{0}/{1}' -f [ipaddress]::new($networkBytes), (32 - $hostBits)
if ($AllowWildcardExternal -and $hostBits -eq 32) {
    throw 'Wildcard mapping would allow every IPv4 source; choose more closely scoped peers.'
}
if (-not (Get-NetIPAddress -AddressFamily IPv4 -IPAddress $ExternalIp -ErrorAction SilentlyContinue)) {
    throw 'ExternalIp must be an IPv4 address assigned to this Azure host.'
}
$networkBytes = ([ipaddress] $networkText).GetAddressBytes()
$networkValue = ([uint64] $networkBytes[0] -shl 24) -bor ([uint64] $networkBytes[1] -shl 16) -bor
    ([uint64] $networkBytes[2] -shl 8) -bor [uint64] $networkBytes[3]
foreach ($route in @(Get-NetRoute -AddressFamily IPv4)) {
    if ($route.DestinationPrefix -notmatch '^(\d{1,3}(?:\.\d{1,3}){3})/(\d{1,2})$') {
        throw 'An IPv4 route has an unexpected destination prefix; inspect the host before proceeding.'
    }
    $routeIp = $Matches[1]
    $routeLength = [int] $Matches[2]
    if ($routeLength -eq 0) { continue }
    $routeAddress = $null
    if ($routeLength -gt 32 -or -not [ipaddress]::TryParse($routeIp, [ref] $routeAddress) -or
        $routeAddress.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        throw 'An IPv4 route has an invalid destination prefix; inspect the host before proceeding.'
    }
    $bytes = $routeAddress.GetAddressBytes()
    $routeValue = ([uint64] $bytes[0] -shl 24) -bor ([uint64] $bytes[1] -shl 16) -bor
        ([uint64] $bytes[2] -shl 8) -bor [uint64] $bytes[3]
    $comparisonLength = [Math]::Min(24, $routeLength)
    $routeMask = ([uint64] 4294967295 -shl (32 - $comparisonLength)) -band [uint64] 4294967295
    if (($routeValue -band $routeMask) -eq ($networkValue -band $routeMask) -and
        ($route.InterfaceAlias -ne "vEthernet ($SwitchName)" -or $routeLength -lt 24)) {
        throw "Existing route $($route.DestinationPrefix) overlaps the proposed underlay network."
    }
}
$otherNats = @(Get-NetNat | Where-Object Name -ne $NatName)
if ($otherNats.Count) { throw 'Another WinNAT instance exists; resolve the conflict before using this experimental design.' }
$nat = Get-NetNat -Name $NatName -ErrorAction SilentlyContinue
if ($nat -and $nat.InternalIPInterfaceAddressPrefix -ne $InternalPrefix) {
    throw 'Existing NAT has a different internal prefix.'
}
$switch = Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue
if ($switch -and $switch.SwitchType -ne 'Internal') { throw 'Underlay switch exists but is not internal.' }
$mapping = @(Get-NetNatStaticMapping -NatName $NatName -ErrorAction SilentlyContinue | Where-Object {
    $_.Protocol -eq 'UDP' -and $_.ExternalPort -eq $Port
})
if ($mapping.Count -gt 1 -or ($mapping.Count -eq 1 -and
    ($mapping[0].InternalIPAddress -ne $EndpointIp -or $mapping[0].InternalPort -ne $Port -or
    ($AllowWildcardExternal -and
        ($mapping[0].ExternalIPAddress -notin @('0.0.0.0', '0.0.0.0/0') -or
        $mapping[0].RemoteExternalIPAddressPrefix -ne $remotePrefix)) -or
    (-not $AllowWildcardExternal -and $mapping[0].ExternalIPAddress -notin @($ExternalIp, "$ExternalIp/32"))))) {
    throw 'Conflicting static UDP mapping exists.'
}
$localAddresses = if ($AllowWildcardExternal) { @($ExternalIp, $EndpointIp) } else { @($ExternalIp) }
$ruleName = 'NestedHv-Vxlan-Transport'
$rule = Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue
if ($rule) {
    $portFilter = $rule | Get-NetFirewallPortFilter
    $addressFilter = $rule | Get-NetFirewallAddressFilter
    if ($rule.Direction -ne 'Inbound' -or $rule.Action -ne 'Allow' -or $rule.Enabled -ne 'True' -or
        $portFilter.Protocol -ne 'UDP' -or $portFilter.LocalPort -ne "$Port" -or
        @(Compare-Object @($addressFilter.LocalAddress | Sort-Object) @($localAddresses | Sort-Object)).Count -or
        @(Compare-Object @($addressFilter.RemoteAddress | Sort-Object) @($PeerIps | Sort-Object)).Count) {
        throw 'Existing VXLAN firewall rule does not match the requested restricted rule.'
    }
}
if ($PSCmdlet.ShouldProcess($env:COMPUTERNAME, 'Configure experimental NAT for VXLAN transport only')) {
    if (-not $switch) { New-VMSwitch -Name $SwitchName -SwitchType Internal | Out-Null }
    $alias = "vEthernet ($SwitchName)"
    $addresses = @(Get-NetIPAddress -InterfaceAlias $alias -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object IPAddress -notlike '169.254.*')
    if ($addresses.Count -and -not ($addresses | Where-Object IPAddress -eq $GatewayIp)) {
        throw "Unexpected address already assigned to $alias."
    }
    if (-not ($addresses | Where-Object IPAddress -eq $GatewayIp)) {
        New-NetIPAddress -InterfaceAlias $alias -IPAddress $GatewayIp -PrefixLength 24 | Out-Null
    }
    if (-not $nat) { New-NetNat -Name $NatName -InternalIPInterfaceAddressPrefix $InternalPrefix | Out-Null }
    $createdRule = $false
    if (-not $rule) {
        New-NetFirewallRule -Name $ruleName -DisplayName $ruleName -Direction Inbound -Action Allow `
            -Protocol UDP -LocalAddress $localAddresses -LocalPort $Port -RemoteAddress $PeerIps | Out-Null
        $createdRule = $true
    }
    try {
        if (-not $mapping.Count) {
            $mappingParameters = @{
                NatName = $NatName; Protocol = 'UDP'; ExternalIPAddress = "$ExternalIp/32"
                ExternalPort = $Port; InternalIPAddress = $EndpointIp; InternalPort = $Port
            }
            if ($AllowWildcardExternal) {
                $mappingParameters.ExternalIPAddress = '0.0.0.0/0'
                $mappingParameters.RemoteExternalIPAddressPrefix = $remotePrefix
            }
            Add-NetNatStaticMapping @mappingParameters | Out-Null
        }
    } catch {
        if ($createdRule) { Remove-NetFirewallRule -Name $ruleName }
        throw
    }
    if ($AllowWildcardExternal) {
        Write-Warning "WinNAT matches every local destination address and sources in $remotePrefix. Restrict exact peers using Azure NSGs and endpoint firewall rules; verify them separately."
    }
    Write-Warning 'Experimental WinNAT applies only to VXLAN transport, not overlay guests. Test inbound UDP and IP retention before cluster creation.'
}
