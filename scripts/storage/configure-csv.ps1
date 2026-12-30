[CmdletBinding()]
param(
    [string] $ClusterName = 'HVCLUSTER01',
    [Parameter(Mandatory)] [int] $DiskNumber
)
$ErrorActionPreference = 'Stop'
$available = @(Get-ClusterAvailableDisk -Cluster $ClusterName | Where-Object Number -eq $DiskNumber)
if ($available.Count -ne 1) {
    throw 'Expected exactly one available cluster disk with that number. Check existing cluster disks before retrying.'
}
$resource = $available[0] | Add-ClusterDisk
Add-ClusterSharedVolume -Cluster $ClusterName -Name $resource.Name | Out-Null
Get-ClusterSharedVolume -Cluster $ClusterName -Name $resource.Name
