[CmdletBinding()]
param(
    [string[]] $Nodes = @('HV01', 'HV02'),
    [string] $ReportPath = 'C:\ClusterValidation\report.htm'
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Path (Split-Path -Parent $ReportPath) -Force | Out-Null
Test-Cluster -Node $Nodes -ReportName $ReportPath
if (-not (Test-Path -LiteralPath $ReportPath)) { throw "Cluster validation report not found at $ReportPath." }
Write-Warning "Review all tests including persistent reservations in $ReportPath. This script does not infer a pass from report creation."
