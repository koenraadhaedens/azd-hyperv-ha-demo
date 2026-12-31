[CmdletBinding()]
param(
    [string] $TargetName = 'HVCluster',
    [string] $VhdPath = 'S:\iSCSI\cluster.vhdx',
    [long] $SizeGiB = 128,
    [string[]] $InitiatorIps = @('10.10.0.11', '10.10.0.12'),
    [string] $InitiatorIp1,
    [string] $InitiatorIp2
)
$ErrorActionPreference = 'Stop'
if ($PSBoundParameters.ContainsKey('InitiatorIp1') -or $PSBoundParameters.ContainsKey('InitiatorIp2')) {
    if ([string]::IsNullOrWhiteSpace($InitiatorIp1) -or [string]::IsNullOrWhiteSpace($InitiatorIp2)) {
        throw 'Specify both initiator IPs.'
    }
    $InitiatorIps = @($InitiatorIp1, $InitiatorIp2)
}
$parsedIps = @($InitiatorIps | ForEach-Object {
    $address = $null
    if (-not [System.Net.IPAddress]::TryParse($_, [ref] $address) -or
        $address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        throw "Invalid iSCSI initiator IPv4 address: $_"
    }
    $address.ToString()
})
if ($SizeGiB -lt 1 -or $parsedIps.Count -ne 2 -or @($parsedIps | Select-Object -Unique).Count -ne 2) {
    throw 'Specify a positive size and exactly two distinct initiator IPv4 addresses.'
}
$InitiatorIps = $parsedIps
$feature = Install-WindowsFeature FS-iSCSITarget-Server -IncludeManagementTools
if (-not $feature.Success) { throw 'iSCSI Target Server installation failed.' }
if ($feature.RestartNeeded -eq 'Yes') {
    Write-Output 'NESTED_HV_ISCSI_TARGET_REBOOT'
    return
}
Import-Module IscsiTarget
$firewallRuleName = 'NestedHvIscsiTarget'
$firewallRule = Get-NetFirewallRule -Name $firewallRuleName -ErrorAction SilentlyContinue
if (-not $firewallRule) {
    New-NetFirewallRule -Name $firewallRuleName -DisplayName 'Nested Hyper-V iSCSI target' `
        -Direction Inbound -Action Allow -Protocol TCP -LocalPort 3260 -RemoteAddress $InitiatorIps | Out-Null
} else {
    $addressFilter = Get-NetFirewallAddressFilter -AssociatedNetFirewallRule $firewallRule
    $portFilter = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $firewallRule
    $remoteAddresses = @($addressFilter.RemoteAddress | ForEach-Object { "$_" } | Sort-Object)
    if ($firewallRule.Direction -ne 'Inbound' -or -not $firewallRule.Enabled -or
        $firewallRule.Action -ne 'Allow' -or $portFilter.Protocol -ne 'TCP' -or
        "$($portFilter.LocalPort)" -ne '3260' -or
        (Compare-Object $remoteAddresses ($InitiatorIps | Sort-Object)).Count) {
        throw 'Existing iSCSI firewall rule does not match the two intended initiators; inspect it manually.'
    }
}
$parent = Split-Path -Parent $VhdPath
if (-not (Test-Path -LiteralPath (Split-Path -Qualifier $VhdPath))) {
    throw 'The target data volume does not exist; prepare the selected disk first.'
}
New-Item -ItemType Directory -Path $parent -Force | Out-Null
$ids = @($InitiatorIps | ForEach-Object { "IPAddress:$_" })
$target = Get-IscsiServerTarget -TargetName $TargetName -ErrorAction SilentlyContinue
if (-not $target) {
    New-IscsiServerTarget -TargetName $TargetName -InitiatorIds $ids | Out-Null
} else {
    $currentIds = @($target.InitiatorIds | ForEach-Object { "$($_.IdType):$($_.Id)" })
    if (@(Compare-Object ($currentIds | Sort-Object) ($ids | Sort-Object)).Count) {
        throw 'Existing target initiator restrictions do not match; inspect before modifying them.'
    }
}
$target = Get-IscsiServerTarget -TargetName $TargetName -ErrorAction Stop
$disk = Get-IscsiVirtualDisk -Path $VhdPath -ErrorAction SilentlyContinue
if (-not $disk) {
    if (Test-Path -LiteralPath $VhdPath) { throw "File already exists but is not a registered iSCSI virtual disk: $VhdPath" }
    New-IscsiVirtualDisk -Path $VhdPath -SizeBytes ($SizeGiB * 1GB) | Out-Null
} elseif ($disk.Size -ne ($SizeGiB * 1GB)) {
    throw 'Existing iSCSI virtual disk has a different size.'
}
$mappings = @(Get-IscsiVirtualDisk -TargetName $TargetName)
if (-not ($mappings | Where-Object Path -eq $VhdPath)) {
    Add-IscsiVirtualDiskTargetMapping -TargetName $TargetName -Path $VhdPath
}
if ([string]::IsNullOrWhiteSpace($target.TargetIqn)) {
    throw 'The configured iSCSI target did not return a target IQN.'
}
Write-Output "NESTED_HV_ISCSI_TARGET_IQN=$($target.TargetIqn)"
Write-Output 'iSCSI target configured; connect and validate both initiators before touching the shared disk.'
