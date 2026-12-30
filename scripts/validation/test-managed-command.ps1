[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$helper = Join-Path $PSScriptRoot '..\deploy\invoke-managed-command.ps1'
$global:NestedHvManagedTest = @{
    TokenRequests = 0; StatusRequests = 0; RefreshedHeader = ''
    AsyncCleanup = $false; Deleting = $false; CleanupRequests = 0
}

function az {
    $global:NestedHvManagedTest.TokenRequests++
    $global:LASTEXITCODE = 0
    if ($global:NestedHvManagedTest.TokenRequests -eq 1) { return 'initial-token' }
    return 'refreshed-token'
}

function Start-Sleep { param([int] $Seconds) }

function Invoke-WebRequest {
    param($Method, $Uri, $Headers, $ContentType, $Body, [switch] $SkipHttpErrorCheck, $TimeoutSec)
    if ($Method -eq 'Put') { return [pscustomobject]@{ StatusCode = 201 } }
    if ($Method -eq 'Delete') {
        if ($global:NestedHvManagedTest.AsyncCleanup) {
            $global:NestedHvManagedTest.Deleting = $true
            return [pscustomobject]@{ StatusCode = 202 }
        }
        return [pscustomobject]@{ StatusCode = 204 }
    }
    if ($global:NestedHvManagedTest.Deleting) {
        $global:NestedHvManagedTest.CleanupRequests++
        $status = switch ($global:NestedHvManagedTest.CleanupRequests) { 1 { 200 } 2 { 429 } default { 404 } }
        return [pscustomobject]@{ StatusCode = $status }
    }
    $global:NestedHvManagedTest.StatusRequests++
    if ($global:NestedHvManagedTest.StatusRequests -eq 1) { return [pscustomobject]@{ StatusCode = 401 } }
    $global:NestedHvManagedTest.RefreshedHeader = $Headers.Authorization
    return [pscustomobject]@{
        StatusCode = 200
        Content = '{"properties":{"provisioningState":"Succeeded","instanceView":{"executionState":"Succeeded","exitCode":0,"error":"","output":"ready"}}}'
    }
}

try {
    $result = & $helper -SubscriptionId 'test-subscription' -ResourceGroup 'test-rg' `
        -Location 'test-region' -VmName 'test-vm' -Script 'test' -TimeoutSeconds 60
    if ($result -ne 'ready' -or $global:NestedHvManagedTest.TokenRequests -ne 2 -or
        $global:NestedHvManagedTest.StatusRequests -ne 2 -or
        $global:NestedHvManagedTest.RefreshedHeader -ne 'Bearer refreshed-token') {
        throw 'Managed command did not retry with the refreshed token.'
    }
    $global:NestedHvManagedTest.AsyncCleanup = $true
    $result = & $helper -SubscriptionId 'test-subscription' -ResourceGroup 'test-rg' `
        -Location 'test-region' -VmName 'test-vm' -Script 'test' -TimeoutSeconds 60
    if ($result -ne 'ready' -or $global:NestedHvManagedTest.CleanupRequests -ne 3) {
        throw 'Managed command did not wait for asynchronous cleanup.'
    }
    Write-Output 'Managed Run Command token refresh and cleanup checks passed.'
} finally {
    Remove-Variable -Name NestedHvManagedTest -Scope Global
}
