[CmdletBinding()]
param(
    [string] $ClusterName = 'HVCLUSTER01',
    [string[]] $Nodes = @('HV01', 'HV02'),
    [Parameter(Mandatory)] [string] $ValidationReportPath,
    [switch] $ReviewedValidationWithoutFailures,
    [switch] $VerifiedOverlayNetworking
)
$ErrorActionPreference = 'Stop'
if (-not $VerifiedOverlayNetworking) { throw 'Cluster creation blocked: prove the overlay and routing first.' }
if (-not $ReviewedValidationWithoutFailures -or -not (Test-Path -LiteralPath $ValidationReportPath)) {
    throw 'Review the complete Test-Cluster report and resolve failures before proceeding.'
}
$cluster = Get-Cluster -Name $ClusterName -ErrorAction SilentlyContinue
if ($cluster) {
    Write-Output "Cluster $ClusterName already exists."
    return
}
New-Cluster -Name $ClusterName -Node $Nodes -NoStorage -ManagementPointNetworkType Distributed -Force
Write-Output 'Cluster created with a distributed management name; verify its DNS records and node state.'
