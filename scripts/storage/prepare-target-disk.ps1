[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)] [string] $DiskUniqueId,
    [char] $DriveLetter = 'S'
)
$ErrorActionPreference = 'Stop'
$disks = @(Get-Disk | Where-Object UniqueId -eq $DiskUniqueId)
if ($disks.Count -ne 1) { throw 'DiskUniqueId must identify exactly one disk.' }
$disk = $disks[0]
if ($disk.IsBoot -or $disk.IsSystem) { throw 'Refusing to modify a boot or system disk.' }
if ($disk.PartitionStyle -ne 'RAW') {
    throw 'Disk is already initialized. Inspect it manually; no changes were made.'
}
if (Get-Volume -DriveLetter $DriveLetter -ErrorAction SilentlyContinue) {
    throw "Drive letter $DriveLetter is already in use."
}
if ($PSCmdlet.ShouldProcess("Disk $DiskUniqueId", 'Initialize and format the entire disk as NTFS')) {
    Set-Disk -Number $disk.Number -IsOffline $false
    Set-Disk -Number $disk.Number -IsReadOnly $false
    Initialize-Disk -Number $disk.Number -PartitionStyle GPT
    $partition = New-Partition -DiskNumber $disk.Number -UseMaximumSize -DriveLetter $DriveLetter
    $partition | Format-Volume -FileSystem NTFS -NewFileSystemLabel 'iSCSI' -Confirm:$false | Out-Null
}
