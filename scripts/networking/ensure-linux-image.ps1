[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [uri] $ImageUri,
    [Parameter(Mandatory)] [string] $Sha512,
    [Parameter(Mandatory)] [string] $RootPath,
    [Parameter(Mandatory)] [string] $PreparationScript,
    [ValidateSet('raw', 'tar.xz')] [string] $ImageFormat = 'tar.xz'
)
$ErrorActionPreference = 'Stop'
if ($ImageUri.Scheme -ne 'https' -or $ImageUri.UserInfo -or $ImageUri.Fragment -or
    $Sha512 -notmatch '^[a-fA-F0-9]{128}$' -or -not [IO.Path]::IsPathRooted($RootPath)) {
    throw 'Specify an HTTPS image URI, a complete SHA-512 digest, and an absolute image directory.'
}
$root = [IO.Path]::GetFullPath($RootPath)
function Assert-ProtectedImageDirectory {
    param([string] $Path)
    $item = Get-Item -LiteralPath $Path -Force
    if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Image root must be a regular directory, not a reparse point.'
    }
    $directoryAcl = Get-Acl -LiteralPath $Path
    $owner = $directoryAcl.GetOwner([Security.Principal.SecurityIdentifier]).Value
    $rules = @($directoryAcl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
    if (-not $directoryAcl.AreAccessRulesProtected -or $owner -notin @('S-1-5-18', 'S-1-5-32-544') -or
        @($rules | Where-Object {
            $_.AccessControlType -eq 'Allow' -and $_.IdentityReference.Value -notin @('S-1-5-18', 'S-1-5-32-544')
        }).Count) {
        throw 'Image root must be owned and writable only by SYSTEM or Administrators.'
    }
}
if (Test-Path -LiteralPath $root) { Assert-ProtectedImageDirectory -Path $root }
$image = Join-Path $root ("linux-{0}.vhdx" -f $Sha512.ToLowerInvariant())
$record = "$image.json"
$hasImage = Test-Path -LiteralPath $image -PathType Leaf
$hasRecord = Test-Path -LiteralPath $record -PathType Leaf
if ($hasImage -or $hasRecord) {
    if (-not ($hasImage -and $hasRecord)) {
        throw 'Image preparation was interrupted; inspect the image and record before resuming.'
    }
    $metadata = Get-Content -LiteralPath $record -Raw | ConvertFrom-Json
    if ($metadata.sourceSha512 -ne $Sha512 -or $metadata.format -ne $ImageFormat -or
        $metadata.vhdxSha512 -notmatch '^[a-fA-F0-9]{128}$' -or
        (Get-FileHash -LiteralPath $image -Algorithm SHA512).Hash -ne $metadata.vhdxSha512) {
        throw 'The existing prepared image or its record does not match; inspect it before resuming.'
    }
    Write-Output 'NESTED_HV_IMAGE_READY'
    return
}
if ($PSCmdlet.ShouldProcess($image, 'Download and prepare a verified Linux image')) {
    if (-not (Test-Path -LiteralPath $root)) {
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        $acl = [Security.AccessControl.DirectorySecurity]::new()
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {
            $id = [Security.Principal.SecurityIdentifier]::new($sid)
            $rule = [Security.AccessControl.FileSystemAccessRule]::new(
                $id, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')
            $acl.AddAccessRule($rule)
        }
        Set-Acl -LiteralPath $root -AclObject $acl
    }
    Assert-ProtectedImageDirectory -Path $root
    $prepare = [scriptblock]::Create($PreparationScript)
    & $prepare -ImageUri $ImageUri -Sha512 $Sha512 -OutputPath $image -ImageFormat $ImageFormat | Out-Null
    if (-not (Test-Path -LiteralPath $image -PathType Leaf)) { throw 'Image preparation did not produce a VHDX.' }
    $metadata = @{
        sourceSha512 = $Sha512.ToUpperInvariant()
        format = $ImageFormat
        vhdxSha512 = (Get-FileHash -LiteralPath $image -Algorithm SHA512).Hash
    }
    $metadata | ConvertTo-Json -Compress | Set-Content -LiteralPath $record -Encoding UTF8
    Write-Output 'NESTED_HV_IMAGE_READY'
}
