[CmdletBinding()]
param(
    [string] $ClusterName = 'HVCLUSTER01',
    [string[]] $Names = @('DEMO-VM01', 'DEMO-VM02')
)
$ErrorActionPreference = 'Stop'
foreach ($name in $Names) {
    $role = Get-ClusterGroup -Cluster $ClusterName -Name $name
    if ($role.State -ne 'Online') { throw "VM role $name is not online." }
    $state = Invoke-Command -ComputerName $role.OwnerNode.Name -ScriptBlock {
        (Get-VM -Name $using:name).State
    }
    if ($state -ne 'Running') { throw "$name is not running on $($role.OwnerNode.Name)." }
}
Write-Output 'Both VM roles and VMs are running. Guest IP, DNS, overlay and migration are not tested by this script.'
