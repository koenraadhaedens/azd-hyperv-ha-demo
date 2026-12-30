[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '..\networking\check-proof-host.ps1'
$global:ProofHostTest = @{ vms = @(); adapters = @{} }
function Get-VM { $global:ProofHostTest.vms | ForEach-Object { [pscustomobject]@{ Name = $_ } } }
function Get-VMNetworkAdapter {
    param($VMName)
    foreach ($switch in @($global:ProofHostTest.adapters[$VMName])) {
        [pscustomobject]@{ SwitchName = $switch }
    }
}
try {
    $args = @{ EndpointName = 'endpoint-01'; GuestName = 'guest-01' }
    $global:ProofHostTest.vms = @('endpoint-01', 'guest-01', 'unrelated')
    $global:ProofHostTest.adapters = @{ unrelated = @('External') }
    if ((& $script @args) -cne 'NESTED_HV_PROOF_HOST_CLEAR') { throw 'Safe host was rejected.' }
    $global:ProofHostTest.adapters.unrelated = @('VM-Overlay')
    $failed = $false
    try { & $script @args | Out-Null } catch { $failed = $true }
    if (-not $failed) { throw 'Existing overlay guest was not detected.' }
    Write-Output 'Proof host conflict checks passed.'
} finally {
    Remove-Variable -Name ProofHostTest -Scope Global -ErrorAction SilentlyContinue
}
