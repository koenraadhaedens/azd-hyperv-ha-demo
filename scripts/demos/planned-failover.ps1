[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $ClusterName = 'HVCLUSTER01',
    [string] $VmName = 'DEMO-VM02',
    [string] $Destination = 'HV02'
)
$ErrorActionPreference = 'Stop'
$role = Get-ClusterGroup -Cluster $ClusterName -Name $VmName
if ($role.OwnerNode.Name -ieq $Destination) { throw "$VmName is already on $Destination." }
if ($PSCmdlet.ShouldProcess($VmName, "Move clustered role to $Destination")) {
    Move-ClusterGroup -Cluster $ClusterName -Name $VmName -Node $Destination -Wait 300 | Out-Null
    $after = Get-ClusterGroup -Cluster $ClusterName -Name $VmName
    if ($after.OwnerNode.Name -ine $Destination -or $after.State -ne 'Online') {
        throw 'Role did not become online on the destination.'
    }
    $after | Select-Object Name, State, OwnerNode
}
