[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $ClusterName = 'HVCLUSTER01',
    [string] $VmOne = 'DEMO-VM01',
    [string] $VmOneOwner = 'HV01',
    [string] $VmTwo = 'DEMO-VM02',
    [string] $VmTwoOwner = 'HV02',
    [Parameter(Mandatory)] [string] $CsvName,
    [string] $CsvOwner = 'HV01'
)
$ErrorActionPreference = 'Stop'
$nodes = @(Get-ClusterNode -Cluster $ClusterName)
if ($nodes.Count -ne 2 -or @($nodes | Where-Object State -ne 'Up').Count) {
    throw 'Both cluster nodes must be up before restoring role placement.'
}
foreach ($placement in @(
    @{ Name = $VmOne; Owner = $VmOneOwner },
    @{ Name = $VmTwo; Owner = $VmTwoOwner }
)) {
    $role = Get-ClusterGroup -Cluster $ClusterName -Name $placement.Name
    if ($role.State -ne 'Online') { throw "$($placement.Name) is not online." }
    if ($role.OwnerNode.Name -ine $placement.Owner -and
        $PSCmdlet.ShouldProcess($placement.Name, "Live migrate to $($placement.Owner)")) {
        Move-ClusterVirtualMachineRole -Cluster $ClusterName -Name $placement.Name `
            -Node $placement.Owner -MigrationType Live -Wait 300 | Out-Null
        $after = Get-ClusterGroup -Cluster $ClusterName -Name $placement.Name
        if ($after.OwnerNode.Name -ine $placement.Owner -or $after.State -ne 'Online') {
            throw "$($placement.Name) did not become online on $($placement.Owner)."
        }
    }
}
$csv = Get-ClusterSharedVolume -Cluster $ClusterName -Name $CsvName
if ($csv.OwnerNode.Name -ine $CsvOwner -and $PSCmdlet.ShouldProcess($CsvName, "Move CSV to $CsvOwner")) {
    Move-ClusterSharedVolume -Cluster $ClusterName -Name $CsvName -Node $CsvOwner -Wait 300 | Out-Null
    $csv = Get-ClusterSharedVolume -Cluster $ClusterName -Name $CsvName
    if ($csv.OwnerNode.Name -ine $CsvOwner -or $csv.State -ne 'Online') {
        throw 'CSV did not become online on the requested owner.'
    }
}
Get-ClusterGroup -Cluster $ClusterName | Select-Object Name, State, OwnerNode
