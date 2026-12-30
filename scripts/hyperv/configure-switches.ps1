[CmdletBinding()]
param([string] $SwitchName = 'VM-Overlay')
$ErrorActionPreference = 'Stop'
Import-Module Hyper-V
$switch = Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue
if ($switch -and $switch.SwitchType -ne 'Internal') {
    throw "$SwitchName already exists and is not an internal switch."
}
if (-not $switch) { New-VMSwitch -Name $SwitchName -SwitchType Internal | Out-Null }
Write-Output "Internal switch $SwitchName is present. The Linux endpoint attachment is a separate unresolved prerequisite."
