[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [string] $ClusterName = 'HVCLUSTER01',
    [string] $Node = 'HV01',
    [string] $VmName = 'DEMO-VM01',
    [switch] $AcknowledgeNodeShutdown
)
$ErrorActionPreference = 'Stop'
if (-not $AcknowledgeNodeShutdown) { throw 'Pass -AcknowledgeNodeShutdown and confirm the destructive node shutdown.' }
if ($env:COMPUTERNAME -ieq $Node) { throw 'Run this from another machine, not the node to be shut down.' }
$nodes = @(Get-ClusterNode -Cluster $ClusterName)
if ($nodes.Count -ne 2 -or @($nodes | Where-Object State -ne 'Up').Count) {
    throw 'Both cluster nodes must be up before the exercise.'
}
$role = Get-ClusterGroup -Cluster $ClusterName -Name $VmName
if ($role.OwnerNode.Name -ine $Node -or $role.State -ne 'Online') {
    throw "$VmName must be online on $Node before the exercise."
}
if ($PSCmdlet.ShouldProcess($Node, 'Force operating system shutdown; clustered VMs may restart with downtime')) {
    Write-Warning 'This forces OS shutdown, not a physical power-loss test. Observe and record actual VM recovery and downtime separately.'
    Stop-Computer -ComputerName $Node -Force -ErrorAction Stop
}
