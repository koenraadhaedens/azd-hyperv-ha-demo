[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)] [string] $DiskUniqueId,
    [string] $DesignatedNode = 'HV01',
    [string] $OtherNode = 'HV02'
)
$ErrorActionPreference = 'Stop'
if ($env:COMPUTERNAME -ine $DesignatedNode -or $OtherNode -ieq $DesignatedNode) {
    throw 'Run this once on the designated node and specify the other node.'
}
$disks = @(Get-Disk | Where-Object UniqueId -eq $DiskUniqueId)
if ($disks.Count -ne 1) { throw 'Specify a unique shared LUN identifier.' }
$disk = $disks[0]
if ($disk.IsBoot -or $disk.IsSystem -or $disk.BusType -ne 'iSCSI') {
    throw 'Refusing to initialize a boot, system, or non-iSCSI disk.'
}
if ($disk.PartitionStyle -ne 'RAW') {
    throw 'LUN is already initialized; no formatting was performed.'
}
$otherDisks = @(Invoke-Command -ComputerName $OtherNode -ScriptBlock {
    Get-Disk | Where-Object UniqueId -eq $using:DiskUniqueId |
        Select-Object UniqueId, BusType, IsOffline, PartitionStyle
} -ErrorAction Stop)
if ($otherDisks.Count -ne 1 -or $otherDisks[0].BusType -ne 'iSCSI' -or
    -not $otherDisks[0].IsOffline -or $otherDisks[0].PartitionStyle -ne 'RAW') {
    throw 'The same raw iSCSI disk must be visible and offline on the other node before initialization.'
}
if ($PSCmdlet.ShouldProcess("Shared iSCSI disk $DiskUniqueId", 'Initialize and format once, on this node only')) {
    Set-Disk -Number $disk.Number -IsOffline $false
    Set-Disk -Number $disk.Number -IsReadOnly $false
    Initialize-Disk -Number $disk.Number -PartitionStyle GPT
    $partition = New-Partition -DiskNumber $disk.Number -UseMaximumSize
    $partition | Format-Volume -FileSystem NTFS -NewFileSystemLabel 'ClusterData' -Confirm:$false | Out-Null
}
