[CmdletBinding()]
param([string] $ClusterName = 'HVCLUSTER01')
$ErrorActionPreference = 'Stop'
$nodes = @(Get-ClusterNode -Cluster $ClusterName)
if ($nodes.Count -ne 2 -or @($nodes | Where-Object State -ne 'Up').Count) {
    throw 'Expected two cluster nodes in the Up state.'
}
$quorum = Get-ClusterQuorum -Cluster $ClusterName
if (-not $quorum.QuorumResource -or $quorum.QuorumResource.State -ne 'Online') {
    throw 'Cluster quorum witness is not online.'
}
$csvs = @(Get-ClusterSharedVolume -Cluster $ClusterName)
if (-not $csvs.Count -or @($csvs | Where-Object State -ne 'Online').Count) {
    throw 'No online cluster shared volume found.'
}
Get-ClusterGroup -Cluster $ClusterName | Select-Object Name, State, OwnerNode
Write-Output 'Cluster nodes, witness and CSV are online; role and migration tests are separate.'
