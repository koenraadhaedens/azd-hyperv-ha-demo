[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path $PSScriptRoot '..\storage\configure-storage-disk.ps1'
$global:StorageDiskTest = @{
    disk = $null
    partitions = @()
    volume = $null
    formatCount = 0
}

function Get-Disk { return $global:StorageDiskTest.disk }
function Get-Volume {
    param([char] $DriveLetter)
    if ($DriveLetter -and $global:StorageDiskTest.volume.DriveLetter -ne $DriveLetter) { return }
    return $global:StorageDiskTest.volume
}
function Set-Disk { }
function Initialize-Disk {
    param([int] $Number, [string] $PartitionStyle)
    $global:StorageDiskTest.disk.PartitionStyle = $PartitionStyle
}
function New-Partition {
    param([int] $DiskNumber, [switch] $UseMaximumSize, [char] $DriveLetter)
    $partition = [pscustomobject]@{ DiskNumber = $DiskNumber; DriveLetter = $DriveLetter }
    $global:StorageDiskTest.partitions = @($partition)
    return $partition
}
function Format-Volume {
    [CmdletBinding()]
    param(
        [Parameter(ValueFromPipeline)] $Partition,
        [string] $FileSystem,
        [string] $NewFileSystemLabel,
        [switch] $Confirm
    )
    process {
        $global:StorageDiskTest.formatCount++
        $global:StorageDiskTest.volume = [pscustomobject]@{
            DriveLetter = $Partition.DriveLetter
            FileSystem = $FileSystem
            FileSystemLabel = $NewFileSystemLabel
        }
    }
}
function Get-Partition {
    param([int] $DiskNumber)
    return @($global:StorageDiskTest.partitions | Where-Object DiskNumber -eq $DiskNumber)
}

try {
    $global:StorageDiskTest.disk = [pscustomobject]@{
        Number = 4; UniqueId = 'data-disk-160'; Size = 160GB
        IsBoot = $false; IsSystem = $false; PartitionStyle = 'RAW'
    }
    $global:StorageDiskTest.partitions = @()
    $global:StorageDiskTest.volume = $null
    $global:StorageDiskTest.formatCount = 0
    $output = & $scriptPath -ExpectedSizeGiB 160
    if ($global:StorageDiskTest.formatCount -ne 1 -or
        $output -cnotcontains 'NESTED_HV_ISCSI_DISK_READY=data-disk-160') {
        throw 'A matching RAW data disk was not prepared exactly once.'
    }

    $global:StorageDiskTest.disk.PartitionStyle = 'GPT'
    $output = & $scriptPath -ExpectedSizeGiB 160
    if ($global:StorageDiskTest.formatCount -ne 1 -or
        $output -cnotcontains 'NESTED_HV_ISCSI_DISK_READY=data-disk-160') {
        throw 'The expected formatted iSCSI volume was not treated idempotently.'
    }
    Write-Output 'PASS matching disk formatting and idempotent rerun'

    $global:StorageDiskTest.disk = @(
        [pscustomobject]@{
            Number = 4; UniqueId = 'data-disk-160'; Size = 160GB
            IsBoot = $false; IsSystem = $false; PartitionStyle = 'RAW'
        },
        [pscustomobject]@{
            Number = 5; UniqueId = 'other-disk-160'; Size = 160GB
            IsBoot = $false; IsSystem = $false; PartitionStyle = 'RAW'
        }
    )
    try {
        & $scriptPath -ExpectedSizeGiB 160 | Out-Null
        throw 'An ambiguous matching disk set was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*found 2*') { throw }
    }
    if ($global:StorageDiskTest.formatCount -ne 1) {
        throw 'An ambiguous disk set was modified.'
    }
    Write-Output 'PASS ambiguous disk refusal'
} finally {
    Remove-Item Function:\Get-Disk, Function:\Get-Volume, Function:\Set-Disk,
        Function:\Initialize-Disk, Function:\New-Partition, Function:\Format-Volume,
        Function:\Get-Partition
    Remove-Variable -Name StorageDiskTest -Scope Global
}
