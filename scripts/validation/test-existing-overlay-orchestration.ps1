[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot 'test-existing-overlay.ps1'
$global:ExistingOverlayTest = @{ commands = @{}; events = @(); missingMarkerVm = '' }
function Get-Content {
    param([string] $LiteralPath, [switch] $Raw)
    $content = Microsoft.PowerShell.Management\Get-Content -LiteralPath $LiteralPath -Raw:$Raw
    if ($Raw -and $LiteralPath -like '*.sh') { return $content.Replace("`r`n", "`n").Replace("`n", "`r`n") }
    return $content
}
function az {
    $global:LASTEXITCODE = 0
    if ($args[0] -eq 'account') { return 'fake-token' }
    throw 'Unexpected Azure CLI command.'
}
function Start-Sleep { param($Seconds) }
function Invoke-WebRequest {
    [CmdletBinding()]
    param($Method, $Uri, $Headers, $ContentType, $Body, [switch] $SkipHttpErrorCheck, $TimeoutSec)
    if ($Uri -notmatch '/virtualMachines/([^/]+)/runCommands/([^?]+)') { throw 'Unexpected Run Command URI.' }
    $vm = $Matches[1]
    $id = $Matches[2]
    if ($Method -eq 'Put') {
        $request = $Body | ConvertFrom-Json
        $source = $request.properties.source.script
        $tokens = $null
        $errors = $null
        if ($vm -ne 'ROUTER01') {
            [void] [Management.Automation.Language.Parser]::ParseInput($source, [ref] $tokens, [ref] $errors)
            if ($errors.Count -or $source -notmatch 'Get-VMComPort' -or
                $source -notmatch 'Get-VMNetworkAdapter' -or $source -notmatch 'VM-Overlay') {
                throw 'The guest check is missing its VM identity and switch checks.'
            }
        } else {
            if ($source -notmatch '172\.20\.10\.11 172\.20\.10\.12' -or
                $source -notmatch 'NESTED_HV_EXISTING_ROUTER_TEST_PASSED' -or $source.Contains("`r")) {
                throw 'The router check must test both proof guests using Linux line endings.'
            }
            if ($source -notmatch "printf '%s' '([A-Za-z0-9+/=]+)'") {
                throw 'The router test payload is missing.'
            }
            $payload = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Matches[1]))
            if ($payload.Contains("`r") -or $payload -notmatch 'TCP connection from') {
                throw 'The embedded router test must use Linux line endings.'
            }
        }
        $parameters = @{}
        foreach ($item in $request.properties.parameters) { $parameters[$item.name] = $item.value }
        $global:ExistingOverlayTest.events += if ($vm -eq 'ROUTER01') {
            'ROUTER01/check'
        } else { "$vm/$($parameters.Name)/$($parameters.PeerIp)" }
        $global:ExistingOverlayTest.commands[$id] = $vm
        return [pscustomobject]@{ StatusCode = 201; Content = '{}' }
    }
    if ($Method -eq 'Delete') { return [pscustomobject]@{ StatusCode = 204; Content = '' } }
    if ($Method -eq 'Get') {
        $vm = $global:ExistingOverlayTest.commands[$id]
        $output = if ($global:ExistingOverlayTest.missingMarkerVm -eq $vm) {
            'check incomplete'
        } elseif ($vm -eq 'ROUTER01') { 'NESTED_HV_EXISTING_ROUTER_TEST_PASSED' }
        else { 'NESTED_HV_PROOF_CHECK_PASSED' }
        $content = @{ properties = @{ provisioningState = 'Succeeded'; instanceView = @{
            executionState = 'Succeeded'; exitCode = 0; error = ''; output = $output
        } } } | ConvertTo-Json -Depth 8 -Compress
        return [pscustomobject]@{ StatusCode = 200; Content = $content }
    }
    throw 'Unexpected HTTP method.'
}
try {
    $arguments = @{
        SubscriptionId = 'test-subscription'; ResourceGroup = 'rg-test'; Location = 'eastus2'
        GuestOneName = 'LOCAL-GUEST-01'; GuestTwoName = 'LOCAL-GUEST-02'
    }
    $output = @(& $script @arguments)
    if ($output[-1] -cne 'NESTED_HV_EXISTING_OVERLAY_GUESTS_VERIFIED' -or
        ($global:ExistingOverlayTest.events -join '|') -cne
        'HV01/LOCAL-GUEST-01/172.20.10.12|HV02/LOCAL-GUEST-02/172.20.10.11|ROUTER01/check') {
        throw 'Existing overlay checks did not verify both guests and the router.'
    }
    $global:ExistingOverlayTest.events = @()
    $global:ExistingOverlayTest.missingMarkerVm = 'HV01'
    $failed = $false
    try { & $script @arguments | Out-Null } catch { $failed = $true }
    if (-not $failed -or $global:ExistingOverlayTest.events.Count -ne 1) {
        throw 'A missing guest proof marker did not stop the check.'
    }
    $global:ExistingOverlayTest.events = @()
    $global:ExistingOverlayTest.missingMarkerVm = 'ROUTER01'
    $failed = $false
    try { & $script @arguments | Out-Null } catch { $failed = $true }
    if (-not $failed -or $global:ExistingOverlayTest.events.Count -ne 3) {
        throw 'A missing router proof marker was unexpectedly accepted.'
    }
    Write-Output 'Existing overlay guest orchestration checks passed.'
} finally {
    Remove-Variable -Name ExistingOverlayTest -Scope Global -ErrorAction SilentlyContinue
}
