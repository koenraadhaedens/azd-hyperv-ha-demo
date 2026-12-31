[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '..\networking\ensure-proof-vm.ps1'
$work = Join-Path ([IO.Path]::GetTempPath()) ('nestedhv-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$global:ProofVmTest = @{ vm = $null; adapters = @(); starts = 0; disk = ''; dvd = ''; pipe = '' }

function Get-VMSwitch { param($Name) [pscustomobject]@{ SwitchType = 'Internal' } }
function Get-CimInstance { param($ClassName) [pscustomobject]@{ FreePhysicalMemory = 8 * 1024 * 1024 } }
function Set-Acl {
    param($LiteralPath, $AclObject)
    $rules = @($AclObject.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]))
    if (-not $AclObject.AreAccessRulesProtected -or $rules.Count -ne 2) {
        throw 'Proof VM directory ACL is not restricted.'
    }
    $AclObject.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-18'))
    $global:ProofVmTest.acl = $AclObject
}
function Get-Acl { param($LiteralPath) $global:ProofVmTest.acl }
function Get-VM { param($Name, $ErrorAction) $global:ProofVmTest.vm }
function New-VM {
    param($Name, $Generation, $MemoryStartupBytes, $VHDPath, $Path, $SwitchName)
    $global:ProofVmTest.vm = [pscustomobject]@{ Name = $Name; Generation = $Generation; MemoryStartup = $MemoryStartupBytes; State = 'Off'; Notes = '' }
    $global:ProofVmTest.disk = $VHDPath
    $global:ProofVmTest.adapters = @([pscustomobject]@{ Name = 'Network Adapter'; MacAddress = ''; SwitchName = $SwitchName; MacAddressSpoofing = 'Off' })
}
function Rename-VMNetworkAdapter {
    param($VMName, $Name, $NewName)
    ($global:ProofVmTest.adapters | Where-Object Name -eq $Name).Name = $NewName
}
function Set-VMNetworkAdapter {
    param($VMName, $Name, $StaticMacAddress, $MacAddressSpoofing)
    $adapter = $global:ProofVmTest.adapters | Where-Object Name -eq $Name
    if ($StaticMacAddress) { $adapter.MacAddress = $StaticMacAddress }
    if ($MacAddressSpoofing) { $adapter.MacAddressSpoofing = $MacAddressSpoofing }
}
function Add-VMNetworkAdapter {
    param($VMName, $Name, $SwitchName, $StaticMacAddress)
    $global:ProofVmTest.adapters += [pscustomobject]@{ Name = $Name; MacAddress = $StaticMacAddress; SwitchName = $SwitchName; MacAddressSpoofing = 'Off' }
}
function Get-VMNetworkAdapter { param($VMName) $global:ProofVmTest.adapters }
function Get-VMHardDiskDrive { param($VMName) [pscustomobject]@{ Path = $global:ProofVmTest.disk } }
function Set-VMFirmware { param($VMName, $SecureBootTemplate, $FirstBootDevice) }
function Add-VMDvdDrive { param($VMName, $Path) $global:ProofVmTest.dvd = $Path }
function Get-VMDvdDrive { param($VMName) [pscustomobject]@{ Path = $global:ProofVmTest.dvd } }
function Set-VMComPort { param($VMName, $Number, $Path) $global:ProofVmTest.pipe = $Path }
function Get-VMComPort { param($VMName, $Number) [pscustomobject]@{ Path = $global:ProofVmTest.pipe } }
function Set-VM {
    param($Name, $Notes, $AutomaticStartAction, $AutomaticStopAction)
    $global:ProofVmTest.vm.Notes = $Notes
}
function Start-VM { param($Name) $global:ProofVmTest.vm.State = 'Running'; $global:ProofVmTest.starts++ }
function Expect-Failure {
    param([scriptblock] $Operation, [string] $Label)
    $failed = $false
    try { & $Operation | Out-Null } catch { $failed = $true }
    if (-not $failed) { throw "$Label was unexpectedly accepted." }
}
try {
    $source = Join-Path $work 'source.vhdx'
    [IO.File]::WriteAllText($source, 'test image')
    $iso = [byte[]]::new(40000)
    [Text.Encoding]::ASCII.GetBytes('CD001').CopyTo($iso, 32769)
    [Text.Encoding]::ASCII.GetBytes('CIDATA                          ').CopyTo($iso, 32808)
    $stream = [IO.MemoryStream]::new()
    $gzip = [IO.Compression.GzipStream]::new($stream, [IO.Compression.CompressionMode]::Compress, $true)
    $gzip.Write($iso, 0, $iso.Length)
    $gzip.Dispose()
    $encoded = [Convert]::ToBase64String($stream.ToArray())
    $stream.Dispose()
    $arguments = @{
        Role = 'Endpoint'; Name = 'proof-01'; PreparedLinuxVhdx = $source; RootPath = $work
        PrimaryMac = '00155D010101'; OverlayMac = '00155D010102'; SeedCompressed = $encoded
    }
    $result = & $script @arguments
    if ($result -cne 'NESTED_HV_PROOF_VM_STARTED' -or $global:ProofVmTest.starts -ne 1) {
        throw 'Initial proof VM creation did not start the VM.'
    }
    $result = & $script @arguments
    if ($result -cne 'NESTED_HV_PROOF_VM_STARTED' -or $global:ProofVmTest.starts -ne 1) {
        throw 'Matching running proof VM was not safely reused.'
    }
    $iso[100] = 1
    $stream = [IO.MemoryStream]::new()
    $gzip = [IO.Compression.GzipStream]::new($stream, [IO.Compression.CompressionMode]::Compress, $true)
    $gzip.Write($iso, 0, $iso.Length)
    $gzip.Dispose()
    $replacementSeed = [Convert]::ToBase64String($stream.ToArray())
    $stream.Dispose()
    $arguments.SeedCompressed = $replacementSeed
    Expect-Failure { & $script @arguments } 'Different seed without preservation'
    $arguments.PreserveExistingSeed = 'true'
    $result = @(& $script @arguments)
    if ('NESTED_HV_PROOF_SEED_PRESERVED=proof-01' -cnotin $result -or
        'NESTED_HV_PROOF_VM_STARTED' -cnotin $result -or $global:ProofVmTest.starts -ne 1) {
        throw 'Existing proof VM seed was not preserved.'
    }
    $seedPath = Join-Path (Join-Path $work 'proof-01') 'seed.iso'
    $savedSeed = [IO.File]::ReadAllBytes($seedPath)
    [IO.File]::WriteAllBytes($seedPath, $iso)
    Expect-Failure { & $script @arguments } 'Modified existing seed'
    [IO.File]::WriteAllBytes($seedPath, $savedSeed)
    $arguments.Remove('PreserveExistingSeed')
    $arguments.SeedCompressed = $encoded
    $global:ProofVmTest.vm.State = 'Off'
    $result = & $script @arguments
    if ($result -cne 'NESTED_HV_PROOF_VM_STARTED' -or $global:ProofVmTest.starts -ne 2) {
        throw 'Matching stopped proof VM was not started.'
    }
    $global:ProofVmTest.adapters[1].SwitchName = 'unexpected'
    Expect-Failure { & $script @arguments } 'Conflicting adapter'
    $global:ProofVmTest.adapters[1].SwitchName = 'VM-Overlay'
    $global:ProofVmTest.vm.Notes = 'unrelated VM'
    Expect-Failure { & $script @arguments } 'Unrelated VM'
    $global:ProofVmTest.vm = $null
    Expect-Failure { & $script @arguments } 'Partial directory'
    $arguments.PrimaryMac = '01155D010101'
    Expect-Failure { & $script @arguments } 'Multicast MAC'
    $arguments.Role = 'Guest'
    $arguments.Name = 'proof-guest'
    $arguments.PrimaryMac = '00155D010103'
    $arguments.OverlayMac = ''
    $result = & $script @arguments
    if ($result -cne 'NESTED_HV_PROOF_VM_STARTED' -or
        $global:ProofVmTest.adapters.Count -ne 1 -or
        $global:ProofVmTest.adapters[0].SwitchName -ne 'VM-Overlay') {
        throw 'Proof guest was not created with its single overlay adapter.'
    }
    if ((& $script @arguments) -cne 'NESTED_HV_PROOF_VM_STARTED') {
        throw 'Matching proof guest was not safely reused.'
    }
    Write-Output 'Proof VM creation, reuse and conflict checks passed.'
} finally {
    Remove-Variable -Name ProofVmTest -Scope Global -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
