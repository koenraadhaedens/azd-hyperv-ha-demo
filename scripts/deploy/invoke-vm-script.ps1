[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $SubscriptionId,
    [Parameter(Mandatory)] [string] $ResourceGroup,
    [Parameter(Mandatory)] [string] $VmName,
    [Parameter(Mandatory)] [string] $ScriptPath,
    [string] $SuccessMarker = 'NESTED_HV_STEP_SUCCEEDED'
)

$ErrorActionPreference = 'Stop'
if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw 'Azure CLI is required.'
}
if ([string]::IsNullOrWhiteSpace($SuccessMarker) -or $SuccessMarker -match '[\r\n]') {
    throw 'SuccessMarker must be a non-empty single line.'
}
$file = Get-Item -LiteralPath $ScriptPath -ErrorAction Stop
if ($file.PSIsContainer -or $file.Extension -ne '.ps1') {
    throw 'ScriptPath must refer to a PowerShell script file.'
}

$result = & az vm run-command invoke `
    --subscription $SubscriptionId `
    --resource-group $ResourceGroup `
    --name $VmName `
    --command-id RunPowerShellScript `
    --scripts "@$($file.FullName)" `
    --output json
if ($LASTEXITCODE -ne 0) {
    throw "Azure Run Command failed for $VmName with exit code $LASTEXITCODE."
}
$response = $result | ConvertFrom-Json
$stdout = @($response.value | Where-Object { $_.code -like 'ComponentStatus/StdOut/*' })
$stderr = @($response.value | Where-Object { $_.code -like 'ComponentStatus/StdErr/*' })
if ($stdout.Count -ne 1 -or $stderr.Count -ne 1) {
    throw "Azure Run Command returned an unexpected response for $VmName."
}
if ($stdout[0].code -ne 'ComponentStatus/StdOut/succeeded' -or
    $stderr[0].code -ne 'ComponentStatus/StdErr/succeeded') {
    throw "Azure Run Command reported a failed guest status for $VmName."
}
if (-not [string]::IsNullOrWhiteSpace($stderr[0].message)) {
    throw "Guest script reported errors on ${VmName}: $($stderr[0].message)"
}
$outputLines = @($stdout[0].message -split '\r?\n')
if ($SuccessMarker -cnotin $outputLines) {
    throw "Guest script on $VmName did not emit the required success marker."
}
$outputLines | Where-Object { $_ -cne $SuccessMarker -and $_ -ne '' }
