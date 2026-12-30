[CmdletBinding()]
param([string] $MigrationSubnet = '10.10.0.0/24')
$ErrorActionPreference = 'Stop'
Import-Module Hyper-V
Enable-VMMigration
Set-VMHost -VirtualMachineMigrationAuthenticationType CredSSP -VirtualMachineMigrationPerformanceOption TCPIP
$networks = @(Get-VMMigrationNetwork)
if (-not ($networks | Where-Object Subnet -eq $MigrationSubnet)) {
    Add-VMMigrationNetwork -Subnet $MigrationSubnet
}
Write-Warning 'CredSSP migration requires an appropriately authenticated interactive session on the source host. Remote delegation is not configured.'
