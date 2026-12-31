[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [ValidateSet('Endpoint', 'Guest')] [string] $Role,
    [Parameter(Mandatory)] [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9-]{0,47}$')] [string] $Name,
    [Parameter(Mandatory)] [string] $PreparedLinuxVhdx,
    [Parameter(Mandatory)] [string] $RootPath,
    [Parameter(Mandatory)] [ValidatePattern('^[0-9A-Fa-f]{12}$')] [string] $PrimaryMac,
    [ValidatePattern('^([0-9A-Fa-f]{12})?$')] [string] $OverlayMac = '',
    [Parameter(Mandatory)] [string] $SeedCompressed,
    [ValidateSet('true', 'false')] [string] $PreserveExistingSeed = 'false',
    [ValidateRange(512, 4096)] [int] $MemoryMiB = 1024
)

$ErrorActionPreference = 'Stop'
foreach ($mac in @($PrimaryMac, $OverlayMac) | Where-Object { $_ }) {
    if ($mac -eq '000000000000' -or ([Convert]::ToByte($mac.Substring(0, 2), 16) -band 1)) {
        throw 'MAC addresses must be nonzero unicast addresses.'
    }
}
if ($Role -eq 'Endpoint') {
    if (-not $OverlayMac -or $PrimaryMac -eq $OverlayMac) {
        throw 'An endpoint requires two distinct MAC addresses.'
    }
    $switches = @('VXLAN-Underlay', 'VM-Overlay')
} else {
    if ($OverlayMac) { throw 'A proof guest has only one network adapter.' }
    $switches = @('VM-Overlay')
}
foreach ($path in @($RootPath, $PreparedLinuxVhdx)) {
    if (-not [IO.Path]::IsPathRooted($path)) { throw 'Paths must be absolute.' }
}
$root = [IO.Path]::GetFullPath($RootPath)
$source = [IO.Path]::GetFullPath($PreparedLinuxVhdx)
if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw 'The prepared Linux VHDX does not exist.' }
foreach ($switch in $switches) {
    if ((Get-VMSwitch -Name $switch -ErrorAction Stop).SwitchType -ne 'Internal') {
        throw "$switch must be an internal switch."
    }
}
if ($SeedCompressed.Length -gt 16384) { throw 'Compressed seed is unexpectedly large.' }
$inputStream = [IO.MemoryStream]::new([Convert]::FromBase64String($SeedCompressed))
$gzip = [IO.Compression.GzipStream]::new($inputStream, [IO.Compression.CompressionMode]::Decompress)
$output = [IO.MemoryStream]::new()
try {
    $buffer = [byte[]]::new(8192)
    while (($count = $gzip.Read($buffer, 0, $buffer.Length)) -gt 0) {
        if ($output.Length + $count -gt 2MB) { throw 'Decompressed seed exceeds the 2 MiB limit.' }
        $output.Write($buffer, 0, $count)
    }
    $seed = $output.ToArray()
} finally {
    $gzip.Dispose()
    $inputStream.Dispose()
    $output.Dispose()
}
if ($seed.Length -lt 32840 -or [Text.Encoding]::ASCII.GetString($seed, 32769, 5) -ne 'CD001' -or
    [Text.Encoding]::ASCII.GetString($seed, 32808, 32).Trim() -ne 'CIDATA') {
    throw 'The seed must be an ISO 9660 image with the CIDATA label.'
}
$hashAlgorithm = [Security.Cryptography.SHA256]::Create()
try { $seedHash = [BitConverter]::ToString($hashAlgorithm.ComputeHash($seed)).Replace('-', '') }
finally { $hashAlgorithm.Dispose() }
$folder = Join-Path $root $Name
$vhd = Join-Path $folder 'guest.vhdx'
$seedPath = Join-Path $folder 'seed.iso'
$pipePath = "\\.\pipe\NestedHv-$Name"
$notesPrefix = "NestedHvProof-v1|$Role|$PrimaryMac|$OverlayMac|$MemoryMiB|"
$notes = "$notesPrefix$seedHash"
$vm = Get-VM -Name $Name -ErrorAction SilentlyContinue
if ($vm) {
    $folderItem = Get-Item -LiteralPath $folder -Force -ErrorAction Stop
    $folderAcl = Get-Acl -LiteralPath $folder
    $owner = $folderAcl.GetOwner([Security.Principal.SecurityIdentifier]).Value
    $rules = @($folderAcl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
    if (-not $folderItem.PSIsContainer -or ($folderItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        -not $folderAcl.AreAccessRulesProtected -or $owner -notin @('S-1-5-18', 'S-1-5-32-544') -or
        @($rules | Where-Object {
            $_.AccessControlType -eq 'Allow' -and $_.IdentityReference.Value -notin @('S-1-5-18', 'S-1-5-32-544')
        }).Count) {
        throw 'Proof VM directory is not protected; inspect its ownership and ACL before resuming.'
    }
    $recordedHash = if ($vm.Notes -cmatch ('^' + [regex]::Escape($notesPrefix) + '([0-9A-F]{64})$')) {
        $Matches[1]
    } else { '' }
    if (-not $recordedHash -or ($PreserveExistingSeed -ne 'true' -and $recordedHash -cne $seedHash) -or $vm.Generation -ne 2 -or
        $vm.MemoryStartup -ne ($MemoryMiB * 1MB) -or
        -not (Test-Path -LiteralPath $vhd -PathType Leaf) -or
        -not (Test-Path -LiteralPath $seedPath -PathType Leaf) -or
        (Get-FileHash -LiteralPath $seedPath -Algorithm SHA256).Hash -cne $recordedHash) {
        throw 'Existing VM or seed does not match the requested proof VM; inspect it before resuming.'
    }
    $drives = @(Get-VMHardDiskDrive -VMName $Name)
    $dvds = @(Get-VMDvdDrive -VMName $Name)
    $adapters = @(Get-VMNetworkAdapter -VMName $Name)
    $primary = @($adapters | Where-Object Name -eq 'Underlay')
    $overlay = @($adapters | Where-Object Name -eq 'Overlay')
    $expectedCount = if ($Role -eq 'Endpoint') { 2 } else { 1 }
    if ($drives.Count -ne 1 -or $drives[0].Path -ne $vhd -or
        $dvds.Count -ne 1 -or $dvds[0].Path -ne $seedPath -or
        $adapters.Count -ne $expectedCount -or $primary.Count -ne 1 -or
        $primary[0].MacAddress -ne $PrimaryMac -or $primary[0].SwitchName -ne $switches[0] -or
        ($Role -eq 'Endpoint' -and ($overlay.Count -ne 1 -or $overlay[0].MacAddress -ne $OverlayMac -or
            $overlay[0].SwitchName -ne 'VM-Overlay' -or $overlay[0].MacAddressSpoofing -ne 'On')) -or
        (Get-VMComPort -VMName $Name -Number 1).Path -ne $pipePath) {
        throw 'Existing proof VM devices do not match; inspect them before resuming.'
    }
    if ($vm.State -notin @('Running', 'Off')) { throw 'Existing proof VM is not running or off; inspect it before resuming.' }
    if ($PreserveExistingSeed -eq 'true') {
        Write-Output "NESTED_HV_PROOF_SEED_PRESERVED=$Name"
    }
    if ($vm.State -eq 'Off') {
        if (-not $PSCmdlet.ShouldProcess($Name, 'Start matching proof VM')) { return }
        Start-VM -Name $Name | Out-Null
    }
    Write-Output 'NESTED_HV_PROOF_VM_STARTED'
    return
}
if (Test-Path -LiteralPath $folder) {
    throw 'The proof VM directory already exists without a matching VM; inspect the partial state before resuming.'
}
if ((Get-CimInstance -ClassName Win32_OperatingSystem).FreePhysicalMemory -lt (($MemoryMiB + 1024) * 1024)) {
    throw 'Insufficient free host memory for this proof VM and 1 GiB of host headroom.'
}
if ($PSCmdlet.ShouldProcess($Name, 'Create a local non-clustered proof VM')) {
    if (-not (Test-Path -LiteralPath $root -PathType Container)) {
        New-Item -ItemType Directory -Path $root -Force | Out-Null
    }
    New-Item -ItemType Directory -Path $folder | Out-Null
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {
        $id = [Security.Principal.SecurityIdentifier]::new($sid)
        $rule = [Security.AccessControl.FileSystemAccessRule]::new(
            $id, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $folder -AclObject $acl
    [IO.File]::WriteAllBytes($seedPath, $seed)
    Copy-Item -LiteralPath $source -Destination $vhd
    New-VM -Name $Name -Generation 2 -MemoryStartupBytes ($MemoryMiB * 1MB) `
        -VHDPath $vhd -Path $folder -SwitchName $switches[0] | Out-Null
    Rename-VMNetworkAdapter -VMName $Name -Name 'Network Adapter' -NewName 'Underlay'
    Set-VMNetworkAdapter -VMName $Name -Name 'Underlay' -StaticMacAddress $PrimaryMac
    if ($Role -eq 'Endpoint') {
        Add-VMNetworkAdapter -VMName $Name -Name 'Overlay' -SwitchName 'VM-Overlay' -StaticMacAddress $OverlayMac
        Set-VMNetworkAdapter -VMName $Name -Name 'Overlay' -MacAddressSpoofing On
    }
    Set-VMFirmware -VMName $Name -SecureBootTemplate MicrosoftUEFICertificateAuthority `
        -FirstBootDevice (Get-VMHardDiskDrive -VMName $Name)
    Add-VMDvdDrive -VMName $Name -Path $seedPath | Out-Null
    Set-VMComPort -VMName $Name -Number 1 -Path $pipePath
    Set-VM -Name $Name -Notes $notes -AutomaticStartAction Start -AutomaticStopAction ShutDown
    Start-VM -Name $Name | Out-Null
    Write-Output 'NESTED_HV_PROOF_VM_STARTED'
}
