[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$installationType = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').InstallationType
if ($installationType -ne 'Server Core') {
    throw "Expected Server Core; found '$installationType'."
}
$result = Install-WindowsFeature Hyper-V, Failover-Clustering, RSAT-Clustering-PowerShell -IncludeManagementTools
if (-not $result.Success) { throw 'Hyper-V/cluster feature installation failed.' }
if ($result.RestartNeeded -eq 'Yes') {
    Write-Output 'NESTED_HV_HYPERV_REBOOT'
    return
}
$features = @(Get-WindowsFeature Hyper-V, Failover-Clustering, RSAT-Clustering-PowerShell)
if ($features.Count -ne 3 -or @($features | Where-Object { -not $_.Installed }).Count) {
    throw 'Hyper-V or Failover Clustering features are not fully installed.'
}
if ((Get-Service -Name vmms).Status -ne 'Running') { throw 'Hyper-V VMMS service is not running.' }
Get-VMHost -ErrorAction Stop | Out-Null
Write-Output 'NESTED_HV_HYPERV_READY'
