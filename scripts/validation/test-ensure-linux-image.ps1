[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '..\networking\ensure-linux-image.ps1'
$work = Join-Path ([IO.Path]::GetTempPath()) ('nestedhv-image-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$global:ProofImageTest = @{ acl = $null; preparations = 0 }
function Set-Acl {
    param($LiteralPath, $AclObject)
    $AclObject.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-18'))
    $global:ProofImageTest.acl = $AclObject
}
function Get-Acl { param($LiteralPath) $global:ProofImageTest.acl }
function Expect-Failure {
    param([scriptblock] $Operation, [string] $Label)
    $failed = $false
    try { & $Operation | Out-Null } catch { $failed = $true }
    if (-not $failed) { throw "$Label was unexpectedly accepted." }
}
try {
    $digest = 'a' * 128
    $root = Join-Path $work 'images'
    $prepare = @'
param($ImageUri, $Sha512, $OutputPath, $ImageFormat)
$global:ProofImageTest.preparations++
[IO.File]::WriteAllText($OutputPath, 'prepared image')
'@
    $arguments = @{
        ImageUri = 'https://example.test/image.tar.xz'; Sha512 = $digest
        RootPath = $root; PreparationScript = $prepare
    }
    if ((& $script @arguments) -cne 'NESTED_HV_IMAGE_READY' -or $global:ProofImageTest.preparations -ne 1) {
        throw 'Initial image preparation failed.'
    }
    if ((& $script @arguments) -cne 'NESTED_HV_IMAGE_READY' -or $global:ProofImageTest.preparations -ne 1) {
        throw 'Matching prepared image was not reused.'
    }
    $image = Join-Path $root "linux-$digest.vhdx"
    [IO.File]::WriteAllText($image, 'changed image')
    Expect-Failure { & $script @arguments } 'Changed image'
    Remove-Item -LiteralPath "$image.json"
    Expect-Failure { & $script @arguments } 'Incomplete image record'
    $arguments.ImageUri = 'http://example.test/image.tar.xz'
    Expect-Failure { & $script @arguments } 'Insecure image URL'
    Write-Output 'Prepared image reuse and conflict checks passed.'
} finally {
    Remove-Variable -Name ProofImageTest -Scope Global -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
