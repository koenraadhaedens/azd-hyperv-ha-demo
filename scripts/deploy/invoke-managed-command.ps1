[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $SubscriptionId,
    [Parameter(Mandatory)] [string] $ResourceGroup,
    [Parameter(Mandatory)] [string] $Location,
    [Parameter(Mandatory)] [string] $VmName,
    [Parameter(Mandatory)] [string] $Script,
    [hashtable] $Parameters = @{},
    [hashtable] $ProtectedParameters = @{},
    [int] $TimeoutSeconds = 1800
)

$ErrorActionPreference = 'Stop'
if ($TimeoutSeconds -lt 60) { throw 'TimeoutSeconds must be at least 60.' }
$token = & az account get-access-token --subscription $SubscriptionId --resource-type arm --query accessToken --output tsv
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($token)) {
    throw 'Unable to acquire an Azure Resource Manager access token.'
}
$headers = @{ Authorization = "Bearer $token" }
$commandName = 'lab-' + [guid]::NewGuid().ToString('N')
$vmId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.Compute/virtualMachines/$VmName"
$uri = "https://management.azure.com$vmId/runCommands/${commandName}?api-version=2023-03-01"
$properties = @{
    source = @{ script = $Script }
    asyncExecution = $true
    timeoutInSeconds = $TimeoutSeconds
    treatFailureAsDeploymentFailure = $true
}
if ($Parameters.Count) {
    $properties.parameters = @($Parameters.GetEnumerator() | ForEach-Object {
        @{ name = $_.Key; value = [string] $_.Value }
    })
}
if ($ProtectedParameters.Count) {
    $properties.protectedParameters = @($ProtectedParameters.GetEnumerator() | ForEach-Object {
        @{ name = $_.Key; value = [string] $_.Value }
    })
}
$body = @{ location = $Location; properties = $properties } | ConvertTo-Json -Depth 10 -Compress
$response = Invoke-WebRequest -Method Put -Uri $uri -Headers $headers -ContentType 'application/json' `
    -Body $body -SkipHttpErrorCheck -TimeoutSec 120
if ($response.StatusCode -notin @(200, 201, 202)) {
    throw "Unable to start managed Run Command on ${VmName}: HTTP $($response.StatusCode)."
}
$body = $null
$properties = $null
$ProtectedParameters = @{}
$deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds + 300)
$completed = $false
$transientFailures = 0
$authFailures = 0
do {
    Start-Sleep -Seconds 10
    $response = Invoke-WebRequest -Method Get -Uri ($uri + '&$expand=instanceView') -Headers $headers `
        -SkipHttpErrorCheck -TimeoutSec 120
    if ($response.StatusCode -eq 401 -and $authFailures -lt 2) {
        $authFailures++
        $token = & az account get-access-token --subscription $SubscriptionId --resource-type arm --query accessToken --output tsv
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($token)) {
            throw "Unable to refresh the Azure Resource Manager token for command $commandName on $VmName."
        }
        $headers.Authorization = "Bearer $token"
        continue
    }
    if ($response.StatusCode -in @(404, 429, 500, 502, 503, 504)) {
        $transientFailures++
        if ($transientFailures -le 6) {
            Write-Warning "Run Command status on $VmName is temporarily unavailable (HTTP $($response.StatusCode)); retrying."
            continue
        }
    }
    if ($response.StatusCode -ne 200) {
        throw "Unable to read managed Run Command on ${VmName}: HTTP $($response.StatusCode). Command $commandName may still be running."
    }
    $authFailures = 0
    $transientFailures = 0
    $state = $response.Content | ConvertFrom-Json
    $view = $state.properties.instanceView
    if ($view.executionState -in @('Failed', 'Canceled', 'TimedOut') -or
        $state.properties.provisioningState -eq 'Failed') {
        throw "Managed Run Command $commandName failed on $VmName. Inspect its instance view and guest logs."
    }
    if ($view.executionState -eq 'Succeeded') {
        if ($null -eq $view.exitCode -or $view.exitCode -ne 0 -or
            -not [string]::IsNullOrWhiteSpace($view.error)) {
            throw "Managed Run Command $commandName reported errors on $VmName. Inspect its instance view and guest logs."
        }
        $completed = $true
        break
    }
} while ([DateTime]::UtcNow -lt $deadline)
if (-not $completed) {
    throw "Managed Run Command $commandName timed out on $VmName and may still be running; inspect it before retrying."
}
$output = $view.output
$response = Invoke-WebRequest -Method Delete -Uri $uri -Headers $headers -SkipHttpErrorCheck -TimeoutSec 120
if ($response.StatusCode -notin @(200, 202, 204, 404)) {
    throw "Run Command $commandName succeeded on $VmName, but cleanup failed with HTTP $($response.StatusCode)."
}
if ($response.StatusCode -eq 202) {
    $cleanupDeadline = [DateTime]::UtcNow.AddSeconds(120)
    $removed = $false
    do {
        Start-Sleep -Seconds 5
        $response = Invoke-WebRequest -Method Get -Uri $uri -Headers $headers -SkipHttpErrorCheck -TimeoutSec 120
        if ($response.StatusCode -eq 404) { $removed = $true; break }
        if ($response.StatusCode -notin @(200, 202, 429, 500, 502, 503, 504)) {
            throw "Run Command $commandName cleanup on $VmName failed with HTTP $($response.StatusCode)."
        }
    } while ([DateTime]::UtcNow -lt $cleanupDeadline)
    if (-not $removed) { throw "Run Command $commandName cleanup on $VmName timed out." }
}
$output
