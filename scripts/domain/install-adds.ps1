[CmdletBinding()]
param(
    [string] $DomainName = 'contoso.local',
    [string] $NetbiosName = 'CONTOSO',
    [Parameter(Mandatory)] [securestring] $SafeModePassword
)
$ErrorActionPreference = 'Stop'
$computer = Get-CimInstance Win32_ComputerSystem
if ($computer.DomainRole -ge 4) {
    if ($computer.Domain -ne $DomainName) {
        throw "This server is already a domain controller for $($computer.Domain)."
    }
    Write-Output "Domain controller already installed for $DomainName."
    return
}
if ($computer.PartOfDomain) {
    throw 'Refusing to create a new forest on an existing domain member.'
}
$feature = Install-WindowsFeature AD-Domain-Services -IncludeManagementTools
if (-not $feature.Success) { throw 'AD DS feature installation failed.' }
if ($feature.RestartNeeded -eq 'Yes') {
    throw 'AD DS feature installation requires a reboot. Restart and rerun this script.'
}
Install-ADDSForest -DomainName $DomainName -DomainNetbiosName $NetbiosName `
    -InstallDns -SafeModeAdministratorPassword $SafeModePassword `
    -NoRebootOnCompletion -Force
Write-Warning 'Forest creation completed; restart DC01 and wait for AD DS and DNS before continuing.'
