[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '..\deploy\select-overlay.ps1'
$previousEnvironment = $env:AZURE_ENV_NAME
$previousNonInteractive = $env:AZD_NON_INTERACTIVE
$env:AZURE_ENV_NAME = 'mock'
$global:OverlaySelectionTest = @{ settings = @{}; missingDependency = $false; failSet = '' }

function azd {
    $global:LASTEXITCODE = 0
    if ($args[0] -eq 'env' -and $args[1] -eq 'get-values') {
        return @($global:OverlaySelectionTest.settings.Keys | ForEach-Object { "$_=`"value`"" })
    }
    if ($args[0] -eq 'env' -and $args[1] -eq 'set') {
        if ($args[2] -eq $global:OverlaySelectionTest.failSet) { $global:LASTEXITCODE = 1; return }
        $global:OverlaySelectionTest.settings[$args[2]] = $args[3]
        return
    }
    throw 'Unexpected azd command.'
}
function python {
    $global:LASTEXITCODE = if ($global:OverlaySelectionTest.missingDependency) { 1 } else { 0 }
}
function Expect-Failure {
    param([scriptblock] $Operation, [string] $Expected)
    try { & $Operation | Out-Null } catch {
        if ($_.Exception.Message -like "*$Expected*") { return }
        throw
    }
    throw "Expected an error containing '$Expected'."
}
try {
    & $script -Decision no | Out-Null
    if ($global:OverlaySelectionTest.settings.Count) { throw 'Declining enabled VXLAN.' }

    $env:AZD_NON_INTERACTIVE = 'true'
    & $script -WarningAction SilentlyContinue | Out-Null
    if ($global:OverlaySelectionTest.settings.Count) { throw 'Non-interactive execution enabled VXLAN.' }

    $global:OverlaySelectionTest.missingDependency = $true
    Expect-Failure { & $script -Decision yes } 'pycdlib'
    if ($global:OverlaySelectionTest.settings.Count) { throw 'Missing dependency saved partial settings.' }
    $global:OverlaySelectionTest.missingDependency = $false

    & $script -Decision yes | Out-Null
    $settings = $global:OverlaySelectionTest.settings
    if ($settings.VXLAN_ALLOW_WILDCARD_EXTERNAL -cne 'true' -or
        $settings.NESTED_LINUX_IMAGE_FORMAT -cne 'tar.xz' -or
        $settings.NESTED_LINUX_IMAGE_SHA512 -notmatch '^[a-f0-9]{128}$' -or
        $settings.NESTED_LINUX_IMAGE_URI -notmatch '^https://cloud\.debian\.org/') {
        throw 'Consent did not configure the verified default image.'
    }
    $settings.NESTED_LINUX_IMAGE_URI = 'https://example.test/custom.raw'
    & $script -Decision yes | Out-Null
    if ($settings.NESTED_LINUX_IMAGE_URI -ne 'https://example.test/custom.raw') {
        throw 'Existing image settings were overwritten.'
    }

    $settings.Clear()
    $settings.NESTED_LINUX_IMAGE_URI = 'https://example.test/custom.raw'
    Expect-Failure { & $script -Decision yes } 'Set both'
    if ($settings.Count -ne 1) { throw 'Partial custom settings were changed.' }

    $settings.Clear()
    $global:OverlaySelectionTest.failSet = 'NESTED_LINUX_IMAGE_SHA512'
    Expect-Failure { & $script -Decision yes } 'Unable to save'
    if ($settings.ContainsKey('NESTED_LINUX_IMAGE_URI')) { throw 'Image was enabled after a failed settings write.' }
    Write-Output 'Overlay selection and consent checks passed.'
} finally {
    $env:AZURE_ENV_NAME = $previousEnvironment
    $env:AZD_NON_INTERACTIVE = $previousNonInteractive
    Remove-Variable -Name OverlaySelectionTest -Scope Global -ErrorAction SilentlyContinue
}
