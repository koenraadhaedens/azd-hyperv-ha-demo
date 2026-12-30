[CmdletBinding()]
param([Parameter(Mandatory)] [string] $TargetIqn)
$ErrorActionPreference = 'Stop'
if ((Get-Service MSiSCSI).Status -ne 'Running') { throw 'iSCSI service is not running.' }
$sessions = @(Get-IscsiSession | Where-Object TargetNodeAddress -eq $TargetIqn)
if ($sessions.Count -eq 0) { throw "No iSCSI session for $TargetIqn." }
if (@($sessions | Where-Object { -not $_.IsPersistent }).Count) { throw 'An iSCSI session is not persistent.' }
$disks = @(Get-Disk | Where-Object BusType -eq 'iSCSI')
if ($disks.Count -eq 0) { throw 'No iSCSI disks are visible.' }
$disks | Select-Object Number, UniqueId, PartitionStyle, OperationalStatus
Write-Warning 'Compare disk UniqueId on both nodes and review Test-Cluster storage and persistent reservation results separately.'
