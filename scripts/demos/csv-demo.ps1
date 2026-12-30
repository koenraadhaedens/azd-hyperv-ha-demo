[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $ClusterName = 'HVCLUSTER01',
    [Parameter(Mandatory)] [string] $CsvName,
    [Parameter(Mandatory)] [string] $Destination
)
$ErrorActionPreference = 'Stop'
Get-ClusterSharedVolume -Cluster $ClusterName -Name $CsvName | Out-Null
if ($PSCmdlet.ShouldProcess($CsvName, "Move CSV ownership to $Destination")) {
    Move-ClusterSharedVolume -Cluster $ClusterName -Name $CsvName -Node $Destination | Out-Null
    $after = Get-ClusterSharedVolume -Cluster $ClusterName -Name $CsvName
    if ($after.OwnerNode.Name -ine $Destination -or $after.State -ne 'Online') {
        throw 'CSV is not online on the requested owner.'
    }
    $after | Select-Object Name, State, OwnerNode
    Write-Warning 'Verify actual file access from both nodes separately.'
}
