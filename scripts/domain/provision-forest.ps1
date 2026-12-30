[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', '', Justification = 'Managed Run Command supplies protected parameters as strings on the guest.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'The protected parameter must be converted for Install-ADDSForest.')]
param(
    [Parameter(Mandatory)] [string] $DomainName,
    [Parameter(Mandatory)] [string] $NetbiosName,
    [Parameter(Mandatory)] [string] $SafeModePassword
)

$ErrorActionPreference = 'Stop'
$computer = Get-CimInstance Win32_ComputerSystem
if ($computer.DomainRole -ge 4) {
    if ($computer.Domain -ine $DomainName) {
        throw "DC01 is already a domain controller for $($computer.Domain)."
    }
    Write-Output 'NESTED_HV_FOREST_READY'
    return
}
if ($computer.PartOfDomain) { throw 'DC01 is already a domain member; refusing to create a forest.' }
$stateDirectory = Join-Path $env:ProgramData 'NestedHvLab'
$stateFile = Join-Path $stateDirectory 'forest-promotion.state'
if (Test-Path -LiteralPath $stateFile) {
    $state = Get-Content -LiteralPath $stateFile -Raw
    if ($state.Trim() -eq 'completed') {
        Write-Output 'NESTED_HV_FOREST_REBOOT'
        return
    }
    throw 'An earlier forest promotion was interrupted. Inspect DC01 DCPromo logs and repair the state before retrying.'
}
$feature = Install-WindowsFeature AD-Domain-Services -IncludeManagementTools
if (-not $feature.Success) { throw 'AD DS feature installation failed.' }
if ($feature.RestartNeeded -eq 'Yes') {
    Write-Output 'NESTED_HV_FOREST_REBOOT'
    return
}
$securePassword = ConvertTo-SecureString -String $SafeModePassword -AsPlainText -Force
$SafeModePassword = $null
New-Item -ItemType Directory -Path $stateDirectory -Force | Out-Null
Set-Content -LiteralPath $stateFile -Value 'started' -Encoding ascii
Install-ADDSForest -DomainName $DomainName -DomainNetbiosName $NetbiosName -InstallDns `
    -SafeModeAdministratorPassword $securePassword -NoRebootOnCompletion -Force | Out-Null
Set-Content -LiteralPath $stateFile -Value 'completed' -Encoding ascii
Write-Output 'NESTED_HV_FOREST_REBOOT'
