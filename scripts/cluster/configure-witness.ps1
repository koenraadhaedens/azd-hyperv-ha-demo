[CmdletBinding()]
param(
    [string] $ClusterName = 'HVCLUSTER01',
    [string] $WitnessPath = '\\DC01\ClusterWitness'
)
$ErrorActionPreference = 'Stop'
Set-ClusterQuorum -Cluster $ClusterName -FileShareWitness $WitnessPath
Get-ClusterQuorum -Cluster $ClusterName
