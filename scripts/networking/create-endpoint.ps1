[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string] $PreparedLinuxVhdx,
    [string] $Name = 'VXLAN-ENDPOINT',
    [string] $Path = 'C:\NestedEndpoints',
    [string] $UnderlaySwitch = 'VXLAN-Underlay',
    [string] $OverlaySwitch = 'VM-Overlay',
    [long] $MemoryMiB = 1024
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $PreparedLinuxVhdx -PathType Leaf)) { throw 'Prepared Linux VHDX does not exist.' }
foreach ($switch in @($UnderlaySwitch, $OverlaySwitch)) {
    if ((Get-VMSwitch -Name $switch -ErrorAction Stop).SwitchType -ne 'Internal') {
        throw "$switch must be an internal switch."
    }
}
if (Get-VM -Name $Name -ErrorAction SilentlyContinue) { throw 'Endpoint VM exists; inspect its configuration before resuming.' }
$folder = Join-Path $Path $Name
if (Test-Path -LiteralPath $folder) { throw 'Endpoint destination directory already exists.' }
if ($PSCmdlet.ShouldProcess($Name, 'Create a local non-clustered Linux VXLAN endpoint')) {
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $vhd = Join-Path $folder "$Name.vhdx"
    Copy-Item -LiteralPath $PreparedLinuxVhdx -Destination $vhd
    New-VM -Name $Name -Generation 2 -MemoryStartupBytes ($MemoryMiB * 1MB) `
        -VHDPath $vhd -Path $folder -SwitchName $UnderlaySwitch | Out-Null
    Rename-VMNetworkAdapter -VMName $Name -Name 'Network Adapter' -NewName 'Underlay'
    Add-VMNetworkAdapter -VMName $Name -Name 'Overlay' -SwitchName $OverlaySwitch
    Set-VMNetworkAdapter -VMName $Name -Name 'Overlay' -MacAddressSpoofing On
    Set-VMFirmware -VMName $Name -SecureBootTemplate MicrosoftUEFICertificateAuthority
    Write-Warning 'Configure the Linux underlay address, route, overlay adapter and VXLAN in the guest; no cloud-init or guest credentials are provided.'
}
