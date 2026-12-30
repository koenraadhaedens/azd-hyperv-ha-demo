[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$helper = Join-Path $PSScriptRoot '..\deploy\invoke-vm-script.ps1'
$guestScript = Join-Path $PSScriptRoot 'get-guest-readiness.ps1'

function az {
    $global:LASTEXITCODE = [int] $env:NESTED_HV_TEST_AZ_EXIT
    $env:NESTED_HV_TEST_AZ_OUTPUT
}

function Get-MockResponse {
    param([string] $StdOut, [string] $StdErr = '')
    [pscustomobject]@{
        value = @(
            @{ code = 'ComponentStatus/StdOut/succeeded'; message = $StdOut }
            @{ code = 'ComponentStatus/StdErr/succeeded'; message = $StdErr }
        )
    } | ConvertTo-Json -Depth 4 -Compress
}

function Invoke-Helper {
    & $helper -SubscriptionId 'test-subscription' -ResourceGroup 'test-rg' `
        -VmName 'test-vm' -ScriptPath $guestScript
}

function Assert-HelperFailure {
    param([string] $Expected)
    try {
        Invoke-Helper | Out-Null
    } catch {
        if ($_.Exception.Message -like "*$Expected*") { return }
        throw "Unexpected error: $($_.Exception.Message)"
    }
    throw "Expected an error containing '$Expected'."
}

$previousExit = [Environment]::GetEnvironmentVariable('NESTED_HV_TEST_AZ_EXIT', 'Process')
$previousOutput = [Environment]::GetEnvironmentVariable('NESTED_HV_TEST_AZ_OUTPUT', 'Process')
$env:NESTED_HV_TEST_AZ_EXIT = '0'
try {
    $env:NESTED_HV_TEST_AZ_OUTPUT = Get-MockResponse -StdOut "ready`nNESTED_HV_STEP_SUCCEEDED`n"
    $output = @(Invoke-Helper)
    if ($output.Count -ne 1 -or $output[0] -ne 'ready') {
        throw 'Successful output was not returned correctly.'
    }

    $env:NESTED_HV_TEST_AZ_OUTPUT = Get-MockResponse -StdOut 'ready'
    Assert-HelperFailure -Expected 'required success marker'

    $env:NESTED_HV_TEST_AZ_OUTPUT = Get-MockResponse -StdOut "NESTED_HV_STEP_SUCCEEDED`n" -StdErr 'guest failure'
    Assert-HelperFailure -Expected 'guest failure'

    $env:NESTED_HV_TEST_AZ_OUTPUT = Get-MockResponse -StdOut ''
    $env:NESTED_HV_TEST_AZ_EXIT = '1'
    Assert-HelperFailure -Expected 'exit code 1'
    Write-Output 'Run Command success and failure handling checks passed.'
} finally {
    Remove-Item Function:\az
    [Environment]::SetEnvironmentVariable('NESTED_HV_TEST_AZ_EXIT', $previousExit, 'Process')
    [Environment]::SetEnvironmentVariable('NESTED_HV_TEST_AZ_OUTPUT', $previousOutput, 'Process')
}
