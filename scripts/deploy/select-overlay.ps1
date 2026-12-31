[CmdletBinding()]
param(
    [ValidateSet('yes', 'no')] [string] $Decision
)

$ErrorActionPreference = 'Stop'
$environment = $env:AZURE_ENV_NAME
if ([string]::IsNullOrWhiteSpace($environment)) {
    $list = & azd env list --output json
    if ($LASTEXITCODE -ne 0) { throw 'Unable to list azd environments.' }
    $selected = @($list | ConvertFrom-Json | Where-Object IsDefault)
    if ($selected.Count -ne 1) { throw 'Select exactly one default azd environment.' }
    $environment = $selected[0].Name
}
$settingNames = @(& azd env get-values --environment $environment | ForEach-Object {
    if ($_ -match '^([A-Z_][A-Z0-9_]*)=') { $Matches[1] }
})
if ($LASTEXITCODE -ne 0) { throw 'Unable to read azd environment settings.' }
$imageSettings = @('NESTED_LINUX_IMAGE_URI', 'NESTED_LINUX_IMAGE_SHA512')
$present = @($imageSettings | Where-Object { $_ -in $settingNames })
if ($present.Count -eq 1) {
    throw 'Set both NESTED_LINUX_IMAGE_URI and NESTED_LINUX_IMAGE_SHA512, or remove both before provisioning.'
}
if ($present.Count -eq 2) {
    Write-Output 'Using the configured overlay image settings.'
    return
}

if (-not $PSBoundParameters.ContainsKey('Decision')) {
    if ([Console]::IsInputRedirected -or $env:AZD_NON_INTERACTIVE -in @('true', '1')) {
        Write-Warning 'VXLAN is not configured and cannot be prompted for in non-interactive mode; the overlay will be skipped.'
        return
    }
    Write-Host 'The experimental VXLAN proof uses a wildcard external WinNAT mapping.'
    Write-Host 'It requires peer-restricted NSG and firewall rules, outbound access, and creates local proof VMs.'
    Write-Host 'See docs\networking.md before accepting. A pinned Debian cloud image will be downloaded.'
    $answer = Read-Host 'Enable the VXLAN proof and accept the wildcard mapping? [y/N]'
    if ($answer -match '^(y|yes)$') { $Decision = 'yes' }
    elseif ([string]::IsNullOrWhiteSpace($answer) -or $answer -match '^(n|no)$') { $Decision = 'no' }
    else { throw 'Answer yes or no to the VXLAN prompt.' }
}
if ($Decision -eq 'no') {
    Write-Output 'VXLAN overlay proof not enabled.'
    return
}
if (-not (Get-Command python -ErrorAction SilentlyContinue)) {
    throw 'Python and the seed dependencies are required for VXLAN. Install Python and run: python -m pip install -r .\scripts\networking\requirements.txt'
}
& python -c 'import pycdlib, passlib' 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw 'pycdlib and passlib are required for VXLAN. Run: python -m pip install -r .\scripts\networking\requirements.txt'
}
$settings = @(
    @('VXLAN_ALLOW_WILDCARD_EXTERNAL', 'true'),
    @('NESTED_LINUX_IMAGE_FORMAT', 'tar.xz'),
    @('NESTED_LINUX_IMAGE_SHA512', 'cef0d1ce39c5aece029f384ac6839ce2edad162b181679c9ddc86da562c1c5c628f3b781fe0e082f6492b6f36918e8e98237744aaf6fa4f5997248858968a198'),
    @('NESTED_LINUX_IMAGE_URI', 'https://cloud.debian.org/images/cloud/bookworm/20260510-2474/debian-12-generic-amd64-20260510-2474.tar.xz')
)
foreach ($setting in $settings) {
    & azd env set $setting[0] $setting[1] --environment $environment
    if ($LASTEXITCODE -ne 0) { throw "Unable to save $($setting[0]); inspect the azd environment before retrying." }
}
Write-Output 'VXLAN overlay proof enabled for post-provisioning.'
