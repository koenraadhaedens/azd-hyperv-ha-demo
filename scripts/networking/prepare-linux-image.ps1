[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [uri] $ImageUri,
    [Parameter(Mandatory)] [string] $Sha512,
    [Parameter(Mandatory)] [string] $OutputPath,
    [ValidateSet('raw', 'tar.xz')] [string] $ImageFormat = 'raw'
)

$ErrorActionPreference = 'Stop'
if ($ImageUri.Scheme -ne 'https' -or $ImageUri.UserInfo -or $ImageUri.Fragment) {
    throw 'ImageUri must be an HTTPS URL without embedded credentials or a fragment.'
}
if ($Sha512 -notmatch '^[a-fA-F0-9]{128}$') {
    throw 'Sha512 must be a complete SHA-512 digest.'
}
if (-not [System.IO.Path]::IsPathRooted($OutputPath) -or
    [System.IO.Path]::GetExtension($OutputPath) -ne '.vhdx') {
    throw 'OutputPath must be an absolute .vhdx path.'
}
$OutputPath = [System.IO.Path]::GetFullPath($OutputPath)
$parent = Split-Path -Parent $OutputPath
if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
    throw 'The output directory must already exist.'
}
if (Test-Path -LiteralPath $OutputPath) {
    throw 'The output file already exists; inspect it rather than overwriting it.'
}

if ($PSCmdlet.ShouldProcess($OutputPath, 'Download and convert a verified raw Linux disk image')) {
    $staging = Join-Path $parent ('image-stage-' + [guid]::NewGuid().ToString('N'))
    $created = $false
    try {
        New-Item -ItemType Directory -Path $staging -ErrorAction Stop | Out-Null
        $created = $true
        $rawPath = Join-Path $staging 'image.raw'
        $fixedPath = Join-Path $staging 'image.vhd'
        $convertedPath = Join-Path $staging 'image.vhdx'
        $downloadPath = if ($ImageFormat -eq 'tar.xz') { Join-Path $staging 'image.tar.xz' } else { $rawPath }
        & curl.exe --fail --location --silent --show-error --proto '=https' --proto-redir '=https' `
            --connect-timeout 30 --max-time 3600 --output $downloadPath $ImageUri.AbsoluteUri
        if ($LASTEXITCODE -ne 0) { throw "Image download failed with curl exit code $LASTEXITCODE." }
        $hash = (Get-FileHash -LiteralPath $downloadPath -Algorithm SHA512).Hash
        if ($hash -ne $Sha512) { throw 'Downloaded image SHA-512 does not match the supplied digest.' }

        if ($ImageFormat -eq 'tar.xz') {
            $entries = @(& tar.exe -tJf $downloadPath)
            if ($LASTEXITCODE -ne 0 -or $entries.Count -ne 1 -or $entries[0] -cne 'disk.raw') {
                throw 'Expected an archive containing only a single disk.raw entry.'
            }
            & tar.exe -xJf $downloadPath -C $staging
            if ($LASTEXITCODE -ne 0) { throw "Image archive extraction failed with exit code $LASTEXITCODE." }
            $extracted = Join-Path $staging 'disk.raw'
            $item = Get-Item -LiteralPath $extracted -Force
            if ($item.PSIsContainer -or ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                throw 'The extracted disk.raw must be a regular file.'
            }
            Move-Item -LiteralPath $extracted -Destination $rawPath
        }
        $size = (Get-Item -LiteralPath $rawPath).Length
        if ($size -le 0 -or $size % 512 -ne 0 -or $size -gt 2040GB) {
            throw 'The raw disk size must be a nonzero multiple of 512 bytes and no larger than 2040 GiB.'
        }
        New-VHD -Path $fixedPath -Fixed -SizeBytes $size | Out-Null
        if ((Get-Item -LiteralPath $fixedPath).Length -ne $size + 512) {
            throw 'Unexpected fixed VHD size; refusing to write the disk image.'
        }
        $source = [System.IO.File]::OpenRead($rawPath)
        try {
            $destination = [System.IO.File]::Open($fixedPath, [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            try { $source.CopyTo($destination) } finally { $destination.Dispose() }
        } finally { $source.Dispose() }
        Convert-VHD -Path $fixedPath -DestinationPath $convertedPath -VHDType Dynamic
        $disk = Get-VHD -Path $convertedPath
        if ($disk.Size -ne $size -or $disk.VhdFormat -ne 'VHDX') {
            throw 'Converted VHDX has an unexpected format or virtual size.'
        }
        Move-Item -LiteralPath $convertedPath -Destination $OutputPath -ErrorAction Stop
        Write-Output "Verified Linux image written to $OutputPath."
    } finally {
        if ($created -and (Test-Path -LiteralPath $staging -PathType Container)) {
            Remove-Item -LiteralPath $staging -Recurse -Force
        }
    }
}
