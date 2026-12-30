[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$helper = Join-Path $PSScriptRoot '..\deploy\invoke-managed-command.ps1'

function Reset-TestState {
    $global:NestedHvManagedTest = @{
        TokenRequests = 0
        FailTokenAt = 0
        Attempts = @{ Put = 0; Status = 0; Delete = 0; Cleanup = 0 }
        AuthFailures = @{ Put = 0; Status = 0; Delete = 0; Cleanup = 0 }
        Headers = @{ Put = @(); Status = @(); Delete = @(); Cleanup = @() }
        AsyncCleanup = $false
        CleanupResponses = @(404)
    }
}

function az {
    $global:NestedHvManagedTest.TokenRequests++
    if ($global:NestedHvManagedTest.TokenRequests -eq $global:NestedHvManagedTest.FailTokenAt) {
        $global:LASTEXITCODE = 1
        return
    }
    $global:LASTEXITCODE = 0
    return "token-$($global:NestedHvManagedTest.TokenRequests)"
}

function Start-Sleep { param([int] $Seconds) }

function Invoke-WebRequest {
    param($Method, $Uri, $Headers, $ContentType, $Body, [switch] $SkipHttpErrorCheck, $TimeoutSec)
    $phase = if ($Method -eq 'Put') { 'Put' }
        elseif ($Method -eq 'Delete') { 'Delete' }
        elseif ($Uri.Contains('&$expand=instanceView')) { 'Status' }
        else { 'Cleanup' }
    $state = $global:NestedHvManagedTest
    $state.Attempts[$phase]++
    $state.Headers[$phase] += $Headers.Authorization
    if ($state.Attempts[$phase] -le $state.AuthFailures[$phase]) {
        return [pscustomobject]@{ StatusCode = 401 }
    }
    if ($phase -eq 'Put') { return [pscustomobject]@{ StatusCode = 201 } }
    if ($phase -eq 'Delete') {
        return [pscustomobject]@{ StatusCode = $(if ($state.AsyncCleanup) { 202 } else { 204 }) }
    }
    if ($phase -eq 'Cleanup') {
        $index = [Math]::Min($state.Attempts.Cleanup - $state.AuthFailures.Cleanup - 1, $state.CleanupResponses.Count - 1)
        return [pscustomobject]@{ StatusCode = $state.CleanupResponses[$index] }
    }
    return [pscustomobject]@{
        StatusCode = 200
        Content = '{"properties":{"provisioningState":"Succeeded","instanceView":{"executionState":"Succeeded","exitCode":0,"error":"","output":"ready"}}}'
    }
}

function Invoke-TestCommand {
    & $helper -SubscriptionId 'test-subscription' -ResourceGroup 'test-rg' `
        -Location 'test-region' -VmName 'test-vm' -Script 'test' -TimeoutSeconds 60
}

try {
    Reset-TestState
    $global:NestedHvManagedTest.AsyncCleanup = $true
    foreach ($phase in @('Put', 'Status', 'Delete', 'Cleanup')) {
        $global:NestedHvManagedTest.AuthFailures[$phase] = 1
    }
    $result = Invoke-TestCommand
    if ($result -ne 'ready' -or $global:NestedHvManagedTest.TokenRequests -ne 5) {
        throw 'Managed command did not refresh the token for each request phase.'
    }
    $expectedToken = 2
    foreach ($phase in @('Put', 'Status', 'Delete', 'Cleanup')) {
        if ($global:NestedHvManagedTest.Attempts[$phase] -ne 2 -or
            $global:NestedHvManagedTest.Headers[$phase][1] -ne "Bearer token-$expectedToken") {
            throw "Managed command did not retry $phase with a refreshed token."
        }
        $expectedToken++
    }

    Reset-TestState
    $global:NestedHvManagedTest.AsyncCleanup = $true
    $global:NestedHvManagedTest.CleanupResponses = @(200, 429, 404)
    if ((Invoke-TestCommand) -ne 'ready' -or $global:NestedHvManagedTest.Attempts.Cleanup -ne 3) {
        throw 'Managed command did not wait for asynchronous cleanup.'
    }

    foreach ($phase in @('Put', 'Status', 'Delete', 'Cleanup')) {
        Reset-TestState
        $global:NestedHvManagedTest.AsyncCleanup = $true
        $global:NestedHvManagedTest.AuthFailures[$phase] = 3
        try {
            Invoke-TestCommand | Out-Null
            throw "Persistent $phase authentication failure was accepted."
        } catch {
            if ($_.Exception.Message -notlike '*HTTP 401*') { throw }
        }
        if ($global:NestedHvManagedTest.Attempts[$phase] -ne 3 -or
            $global:NestedHvManagedTest.TokenRequests -ne 3) {
            throw "Managed command did not bound authentication retries during $phase."
        }
    }

    Reset-TestState
    $global:NestedHvManagedTest.AuthFailures.Cleanup = 1
    $global:NestedHvManagedTest.AsyncCleanup = $true
    $global:NestedHvManagedTest.FailTokenAt = 2
    try {
        Invoke-TestCommand | Out-Null
        throw 'A failed token refresh was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*Unable to refresh the Azure Resource Manager token*') { throw }
    }
    Write-Output 'Managed Run Command authentication retry and cleanup checks passed.'
} finally {
    Remove-Variable -Name NestedHvManagedTest -Scope Global
}
