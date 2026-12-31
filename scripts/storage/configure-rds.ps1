[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$features = @('RDS-RD-Server', 'RSAT-Hyper-V-Tools', 'RSAT-Clustering')
$result = Install-WindowsFeature -Name $features -IncludeAllSubFeature
if (-not $result.Success) { throw 'RDS or management tools installation failed.' }
if ($result.RestartNeeded -eq 'Yes') {
    Write-Output 'NESTED_HV_RDS_REBOOT'
    return
}
$required = @('RDS-RD-Server', 'RSAT-Hyper-V-Tools', 'Hyper-V-PowerShell',
    'RSAT-Clustering-Mgmt', 'RSAT-Clustering-PowerShell')
$installed = @(Get-WindowsFeature -Name $required)
foreach ($name in $required) {
    if (@($installed | Where-Object { $_.Name -eq $name -and $_.Installed }).Count -ne 1) {
        throw "Required RDS or management feature $name is not installed."
    }
}
foreach ($tool in @('virtmgmt.msc', 'vmconnect.exe', 'cluadmin.msc')) {
    if (-not (Test-Path -LiteralPath (Join-Path $env:SystemRoot "System32\$tool"))) {
        throw "Required management tool $tool is missing."
    }
}
$terminalServer = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
Set-ItemProperty -Path $terminalServer -Name fDenyTSConnections -Value 0
Enable-NetFirewallRule -Name 'RemoteDesktop-UserMode-In-TCP'
if ((Get-ItemProperty -Path $terminalServer -Name fDenyTSConnections).fDenyTSConnections -ne 0) {
    throw 'Remote Desktop connections are not enabled.'
}
if ((Get-Service -Name TermService).Status -ne 'Running') {
    throw 'Remote Desktop Services is not running.'
}
Write-Output 'NESTED_HV_RDS_READY'
