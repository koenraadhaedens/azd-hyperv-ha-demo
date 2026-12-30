[CmdletBinding()]
param([string] $ClusterName = 'HVCLUSTER01')
$ErrorActionPreference = 'Stop'
Get-ClusterNode -Cluster $ClusterName | Format-Table Name, State
Get-ClusterNetwork -Cluster $ClusterName | Format-Table Name, Address, Role, State
Get-ClusterQuorum -Cluster $ClusterName | Format-List
Get-ClusterSharedVolume -Cluster $ClusterName | Format-Table Name, State, OwnerNode
Get-ClusterGroup -Cluster $ClusterName | Format-Table Name, State, OwnerNode
