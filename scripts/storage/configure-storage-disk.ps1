[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateRange(1, 4096)] [int] $ExpectedSizeGiB,
    [char] $DriveLetter = 'S'
)

$ErrorActionPreference = 'Stop'
$disks = @(Get-Disk | Where-Object {
    -not $_.IsBoot -and -not $_.IsSystem -and
    [Math]::Abs(($_.Size / 1GB) - $ExpectedSizeGiB) -lt 1
})
if ($disks.Count -ne 1) {
    throw "Expected exactly one non-system disk of $ExpectedSizeGiB GiB; found $($disks.Count)."
}

$disk = $disks[0]
if ($disk.PartitionStyle -eq 'RAW') {
    if (Get-Volume -DriveLetter $DriveLetter -ErrorAction SilentlyContinue) {
        throw "Drive letter $DriveLetter is already in use."
    }
    Set-Disk -Number $disk.Number -IsOffline $false
    Set-Disk -Number $disk.Number -IsReadOnly $false
    Initialize-Disk -Number $disk.Number -PartitionStyle GPT
    $partition = New-Partition -DiskNumber $disk.Number -UseMaximumSize -DriveLetter $DriveLetter
    $partition | Format-Volume -FileSystem NTFS -NewFileSystemLabel 'iSCSI' -Confirm:$false | Out-Null
} elseif ($disk.PartitionStyle -eq 'GPT') {
    $partitions = @(Get-Partition -DiskNumber $disk.Number | Where-Object DriveLetter -eq $DriveLetter)
    $volumes = @($partitions | Get-Volume)
    if ($partitions.Count -ne 1 -or $volumes.Count -ne 1 -or
        $volumes[0].FileSystem -ne 'NTFS' -or $volumes[0].FileSystemLabel -ne 'iSCSI') {
        throw "Disk $($disk.UniqueId) is initialized but is not the expected iSCSI data volume; inspect it manually."
    }
} else {
    throw "Disk $($disk.UniqueId) uses unsupported partition style $($disk.PartitionStyle); no changes were made."
}

Write-Output "NESTED_HV_ISCSI_DISK_READY=$($disk.UniqueId)"
