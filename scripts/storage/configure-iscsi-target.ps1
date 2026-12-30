[CmdletBinding()]
param(
    [string] $TargetName = 'HVCluster',
    [string] $VhdPath = 'S:\iSCSI\cluster.vhdx',
    [long] $SizeGiB = 128,
    [string[]] $InitiatorIps = @('10.10.0.11', '10.10.0.12')
)
$ErrorActionPreference = 'Stop'
if ($SizeGiB -lt 1 -or $InitiatorIps.Count -ne 2) { throw 'Specify a positive size and exactly two initiator IPs.' }
$feature = Install-WindowsFeature FS-iSCSITarget-Server -IncludeManagementTools
if (-not $feature.Success) { throw 'iSCSI Target Server installation failed.' }
if ($feature.RestartNeeded -eq 'Yes') { throw 'Restart STORAGE01 before configuring iSCSI.' }
Import-Module IscsiTarget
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
Write-Output 'iSCSI target configured; connect and validate both initiators before touching the shared disk.'
