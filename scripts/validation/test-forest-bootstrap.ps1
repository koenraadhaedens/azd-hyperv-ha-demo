[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Mocks share state across script scopes and clean it afterward.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'The test replaces guest filesystem and CIM calls with local mocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Mock signatures accept the same arguments as the real commands.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'The mocked filesystem commands do not change system state.')]
param()

$ErrorActionPreference = 'Stop'
$guestScript = Join-Path $PSScriptRoot '..\domain\provision-forest.ps1'
$global:NestedHvForestTest = @{
    role = 0
    domain = 'WORKGROUP'
    joined = $false
    state = $null
    restartNeeded = 'No'
    promotions = 0
}
function Get-CimInstance {
    param($ClassName)
    [pscustomobject]@{
        DomainRole = $global:NestedHvForestTest.role
        Domain = $global:NestedHvForestTest.domain
        PartOfDomain = $global:NestedHvForestTest.joined
    }
}
function Test-Path { param($LiteralPath); return $null -ne $global:NestedHvForestTest.state }
function Get-Content { param($LiteralPath, [switch] $Raw); return $global:NestedHvForestTest.state }
function Set-Content { param($LiteralPath, $Value, $Encoding); $global:NestedHvForestTest.state = $Value }
function New-Item { param($ItemType, $Path, [switch] $Force) }
function Install-WindowsFeature {
    param($Name, [switch] $IncludeManagementTools)
    [pscustomobject]@{ Success = $true; RestartNeeded = $global:NestedHvForestTest.restartNeeded }
}
function Install-ADDSForest {
    param($DomainName, $DomainNetbiosName, [switch] $InstallDns, [securestring] $SafeModeAdministratorPassword,
        [switch] $NoRebootOnCompletion, [switch] $Force)
    if ($SafeModeAdministratorPassword -isnot [securestring] -or $DomainName -ne 'contoso.local') {
        throw 'Forest creation received incorrect parameters.'
    }
    $global:NestedHvForestTest.promotions++
}
function Invoke-Forest {
    & $guestScript -DomainName 'contoso.local' -NetbiosName 'CONTOSO' -SafeModePassword 'fake-protected-value'
}

try {
    $global:NestedHvForestTest.restartNeeded = 'Yes'
    if ((Invoke-Forest) -cne 'NESTED_HV_FOREST_REBOOT' -or $global:NestedHvForestTest.promotions -ne 0) {
        throw 'Feature installation reboot was not handled safely.'
    }
    $global:NestedHvForestTest.restartNeeded = 'No'
    if ((Invoke-Forest) -cne 'NESTED_HV_FOREST_REBOOT' -or
        $global:NestedHvForestTest.state -ne 'completed' -or $global:NestedHvForestTest.promotions -ne 1) {
        throw 'Forest promotion did not persist its reboot state.'
    }
    if ((Invoke-Forest) -cne 'NESTED_HV_FOREST_REBOOT' -or $global:NestedHvForestTest.promotions -ne 1) {
        throw 'Pending forest promotion was repeated.'
    }
    $global:NestedHvForestTest.role = 4
    $global:NestedHvForestTest.domain = 'contoso.local'
    if ((Invoke-Forest) -cne 'NESTED_HV_FOREST_READY') { throw 'Existing domain controller was not recognized.' }
    $global:NestedHvForestTest.role = 0
    $global:NestedHvForestTest.state = 'started'
    try {
        Invoke-Forest | Out-Null
        throw 'Interrupted forest promotion was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*earlier forest promotion was interrupted*') { throw }
    }
    if ($global:NestedHvForestTest.promotions -ne 1) { throw 'Interrupted promotion was repeated.' }
    Write-Output 'Forest feature reboot, promotion state, resume and interruption tests passed (mocked guest).'
} finally {
    Remove-Item Function:\Get-CimInstance, Function:\Test-Path, Function:\Get-Content, Function:\Set-Content,
        Function:\New-Item, Function:\Install-WindowsFeature, Function:\Install-ADDSForest
    Remove-Variable -Name NestedHvForestTest -Scope Global
}
