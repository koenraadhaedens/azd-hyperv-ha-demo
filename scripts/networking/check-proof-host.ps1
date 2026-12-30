[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9-]{0,47}$')] [string] $EndpointName,
    [Parameter(Mandatory)] [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9-]{0,47}$')] [string] $GuestName
)
$ErrorActionPreference = 'Stop'
if ($EndpointName -eq $GuestName) { throw 'Endpoint and proof guest names must differ.' }
foreach ($vm in @(Get-VM)) {
    if ($vm.Name -in @($EndpointName, $GuestName)) { continue }
    $adapters = @(Get-VMNetworkAdapter -VMName $vm.Name)
    if (@($adapters | Where-Object SwitchName -in @('VM-Overlay', 'VXLAN-Underlay')).Count) {
        throw "VM $($vm.Name) already uses a proof switch; inspect it before deploying additional overlay guests."
    }
}
Write-Output 'NESTED_HV_PROOF_HOST_CLEAR'
