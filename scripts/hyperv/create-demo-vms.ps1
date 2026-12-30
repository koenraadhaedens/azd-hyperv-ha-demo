[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string] $PreparedVhdx,
    [string[]] $Names = @('DEMO-VM01', 'DEMO-VM02'),
    [string] $CsvRoot = 'C:\ClusterStorage\Volume1\VMs',
    [string] $SwitchName = 'VM-Overlay',
    [int] $CpuCount = 2,
    [long] $MemoryGiB = 4
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $PreparedVhdx -PathType Leaf)) { throw 'Prepared guest VHDX not found.' }
if (-not (Test-Path -LiteralPath (Split-Path -Parent $CsvRoot))) { throw 'CSV is not available on this node.' }
if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction Stop)) { throw 'Overlay switch missing.' }
if ($CpuCount -lt 1 -or $MemoryGiB -lt 1) { throw 'CPU and memory must be positive.' }
foreach ($name in $Names) {
    $vm = Get-VM -Name $name -ErrorAction SilentlyContinue
    if ($vm) {
        if (-not (Get-ClusterGroup -Name $name -ErrorAction SilentlyContinue)) {
            throw "$name exists but is not a clustered role. Inspect it before resuming."
        }
        Write-Output "$name already exists as a clustered role."
        continue
    }
    $folder = Join-Path $CsvRoot $name
    $vhd = Join-Path $folder "$name.vhdx"
    if (Test-Path -LiteralPath $folder) {
        throw "$folder already exists without a VM; inspect it before resuming."
    }
    if ($PSCmdlet.ShouldProcess($name, 'Copy prepared VHDX and create a clustered Gen2 VM')) {
        New-Item -ItemType Directory -Path $folder | Out-Null
        Copy-Item -LiteralPath $PreparedVhdx -Destination $vhd
        New-VM -Name $name -Generation 2 -MemoryStartupBytes ($MemoryGiB * 1GB) `
            -VHDPath $vhd -Path $folder -SwitchName $SwitchName | Out-Null
        Set-VMProcessor -VMName $name -Count $CpuCount -CompatibilityForMigrationEnabled $true
        Add-ClusterVirtualMachineRole -VirtualMachine $name | Out-Null
        Write-Output "Created $name. Configure a unique guest identity and overlay IP before starting demos."
    }
}
