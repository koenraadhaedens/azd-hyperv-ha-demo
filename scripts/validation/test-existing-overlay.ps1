[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $SubscriptionId,
    [Parameter(Mandatory)] [string] $ResourceGroup,
    [Parameter(Mandatory)] [string] $Location,
    [Parameter(Mandatory)] [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9-]{0,47}$')] [string] $GuestOneName,
    [Parameter(Mandatory)] [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9-]{0,47}$')] [string] $GuestTwoName
)
$ErrorActionPreference = 'Stop'
$networking = Join-Path $PSScriptRoot '..\networking'
$runner = Join-Path $PSScriptRoot '..\deploy\invoke-managed-command.ps1'
$waitScript = Get-Content -LiteralPath (Join-Path $networking 'wait-proof-vm.ps1') -Raw
$guestScript = @'
param([string]$Name,[string]$PeerIp)
$ErrorActionPreference = 'Stop'
$vm = Get-VM -Name $Name -ErrorAction Stop
if ($vm.State -ne 'Running' -or $vm.Generation -ne 2) {
    throw "$Name must be a running Generation 2 VM."
}
$adapters = @(Get-VMNetworkAdapter -VMName $Name)
if ($adapters.Count -ne 1 -or $adapters[0].SwitchName -ne 'VM-Overlay') {
    throw "$Name must have exactly one adapter on VM-Overlay."
}
$port = Get-VMComPort -VMName $Name -Number 1
if ($port.Path -ne "\\.\pipe\NestedHv-$Name") {
    throw "$Name has an unexpected serial pipe."
}
& {
__WAIT__
} -Name $Name -Role Guest -GatewayIp '172.20.10.1' -PeerIp $PeerIp
'@.Replace('__WAIT__', $waitScript)
$guests = @(
    @{ HostName = 'HV01'; GuestName = $GuestOneName; PeerIp = '172.20.10.12' }
    @{ HostName = 'HV02'; GuestName = $GuestTwoName; PeerIp = '172.20.10.11' }
)
foreach ($guest in $guests) {
    $output = & $runner -SubscriptionId $SubscriptionId -ResourceGroup $ResourceGroup `
        -Location $Location -VmName $guest.HostName -Script $guestScript `
        -Parameters @{ Name = $guest.GuestName; PeerIp = $guest.PeerIp } -TimeoutSeconds 600
    if ('NESTED_HV_PROOF_CHECK_PASSED' -cnotin @($output -split '\r?\n')) {
        throw "The proof guest on $($guest.HostName) did not report all expected connectivity markers."
    }
    Write-Output "$($guest.HostName)/$($guest.GuestName): gateway ping, peer ping and peer TCP markers passed."
}
$routerSource = (Get-Content -LiteralPath (Join-Path $networking 'test-overlay.sh') -Raw).Replace("`r`n", "`n")
$routerBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($routerSource))
$routerScript = @'
#!/usr/bin/env bash
set -euo pipefail
for peer in 172.20.10.11 172.20.10.12; do
  bash <(printf '%s' '__TEST__' | base64 -d) br-poc "$peer" 18080
done
echo NESTED_HV_EXISTING_ROUTER_TEST_PASSED
'@.Replace('__TEST__', $routerBase64).Replace("`r`n", "`n")
$output = & $runner -SubscriptionId $SubscriptionId -ResourceGroup $ResourceGroup `
    -Location $Location -VmName 'ROUTER01' -Script $routerScript -TimeoutSeconds 600
if ('NESTED_HV_EXISTING_ROUTER_TEST_PASSED' -cnotin @($output -split '\r?\n')) {
    throw 'ROUTER01 did not report both guest connectivity checks as successful.'
}
Write-Output 'ROUTER01: ping, 1450-byte IPv4 DF packets and TCP to both guests passed.'
Write-Output 'NESTED_HV_EXISTING_OVERLAY_GUESTS_VERIFIED'
