[CmdletBinding()]
param(
    [string] $TargetIp = '10.10.1.10',
    [Parameter(Mandatory)] [string] $TargetIqn
)
$ErrorActionPreference = 'Stop'
Set-Service MSiSCSI -StartupType Automatic
Start-Service MSiSCSI
if (-not (Get-IscsiTargetPortal | Where-Object TargetPortalAddress -eq $TargetIp)) {
    New-IscsiTargetPortal -TargetPortalAddress $TargetIp | Out-Null
}
$target = Get-IscsiTarget | Where-Object NodeAddress -eq $TargetIqn
if (-not $target) { throw "Target IQN $TargetIqn was not discovered at $TargetIp." }
if (-not $target.IsConnected) {
    Connect-IscsiTarget -NodeAddress $TargetIqn -IsPersistent $true | Out-Null
}
$sessions = @(Get-IscsiSession | Where-Object TargetNodeAddress -eq $TargetIqn)
if (-not $sessions.Count) {
    throw 'No iSCSI session was established.'
}
foreach ($session in $sessions | Where-Object { -not $_.IsPersistent }) {
    Register-IscsiSession -SessionIdentifier $session.SessionIdentifier
}
if (@(Get-IscsiSession | Where-Object { $_.TargetNodeAddress -eq $TargetIqn -and -not $_.IsPersistent }).Count) {
    throw 'At least one target session is not persistent.'
}
Write-Output 'NESTED_HV_ISCSI_INITIATOR_READY'
Write-Output 'iSCSI session connected. Do not initialize the shared LUN from both nodes.'
