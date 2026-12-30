[CmdletBinding()]
param([string] $SwitchName = 'VM-Overlay')
$ErrorActionPreference = 'Stop'
$type = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').InstallationType
if ($type -ne 'Server Core') { throw "Expected Server Core; found $type." }
foreach ($name in @('Hyper-V', 'Failover-Clustering')) {
    if (-not (Get-WindowsFeature -Name $name).Installed) { throw "$name not installed." }
}
if ((Get-Service vmms).Status -ne 'Running') { throw 'Hyper-V VMMS service is not running.' }
if ((Get-VMSwitch -Name $SwitchName -ErrorAction Stop).SwitchType -ne 'Internal') {
    throw "$SwitchName is not internal."
}
Write-Output 'Server Core, Hyper-V, Failover Clustering and internal switch checks passed; nested guest startup is not tested.'
