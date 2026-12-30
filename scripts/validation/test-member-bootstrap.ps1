[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Mocks share state across script scopes and clean it afterward.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Guest commands are mocked locally.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Mock signatures accept guest command arguments.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'The mocked commands do not change system state.')]
param()

$ErrorActionPreference = 'Stop'
$joinScript = Join-Path $PSScriptRoot '..\domain\join-domain.ps1'
$hypervScript = Join-Path $PSScriptRoot '..\hyperv\install-hyperv.ps1'
$global:NestedHvMemberTest = @{
    state = $null
    boot = [datetime]'2026-01-01T00:00:00Z'
    joined = $false
    domain = 'WORKGROUP'
    secure = $false
    joinCalls = 0
    restartNeeded = 'Yes'
    installed = $false
    vmms = 'Running'
}
function Get-CimInstance {
    param($ClassName)
    if ($ClassName -eq 'Win32_OperatingSystem') {
        return [pscustomobject]@{ LastBootUpTime = $global:NestedHvMemberTest.boot }
    }
    return [pscustomobject]@{
        PartOfDomain = $global:NestedHvMemberTest.joined
        Domain = $global:NestedHvMemberTest.domain
    }
}
function Test-Path { param($LiteralPath); return $null -ne $global:NestedHvMemberTest.state }
function Get-Content { param($LiteralPath, [switch] $Raw); return $global:NestedHvMemberTest.state }
function Set-Content {
    param($LiteralPath, [Parameter(ValueFromPipeline)] $Value, $Encoding)
    process { $global:NestedHvMemberTest.state = $Value }
}
function New-Item { param($ItemType, $Path, [switch] $Force) }
function Get-NetRoute { [pscustomobject]@{ RouteMetric = 1; InterfaceMetric = 1; InterfaceIndex = 2 } }
function Set-DnsClientServerAddress { param($InterfaceIndex, $ServerAddresses) }
function Resolve-DnsName { param($Server, $Name, $Type); return 'srv' }
function Add-Computer {
    param($DomainName, [pscredential] $Credential)
    if ($DomainName -ne 'contoso.local' -or $Credential.UserName -ne 'CONTOSO\adminuser') {
        throw 'Incorrect join parameters.'
    }
    $global:NestedHvMemberTest.joinCalls++
}
function Test-ComputerSecureChannel { return $global:NestedHvMemberTest.secure }
function Get-ItemProperty { param($Path); [pscustomobject]@{ InstallationType = 'Server Core' } }
function Install-WindowsFeature {
    param($Name, [switch] $IncludeManagementTools)
    if (@($Name).Count -ne 1 -or $Name -ne 'Hyper-V') {
        throw 'Only Hyper-V should be installed automatically.'
    }
    [pscustomobject]@{ Success = $true; RestartNeeded = $global:NestedHvMemberTest.restartNeeded }
}
function Get-WindowsFeature {
    param($Name)
    if (@($Name).Count -ne 1 -or $Name -ne 'Hyper-V') {
        throw 'Automatic readiness must not require clustering features.'
    }
    foreach ($feature in $Name) {
        [pscustomobject]@{ Name = $feature; Installed = $global:NestedHvMemberTest.installed }
    }
}
function Get-Service { param($Name); [pscustomobject]@{ Status = $global:NestedHvMemberTest.vmms } }
function Get-VMHost { 'host' }
function Invoke-Join {
    $secure = [securestring]::new()
    foreach ($character in 'fake-password'.ToCharArray()) { $secure.AppendChar($character) }
    $credential = [pscredential]::new('CONTOSO\adminuser', $secure)
    & $joinScript -DomainName 'contoso.local' -DcIp '10.10.0.10' -Credential $credential
}

try {
    if ((Invoke-Join) -cne 'NESTED_HV_DOMAIN_REBOOT' -or $global:NestedHvMemberTest.joinCalls -ne 1) {
        throw 'Initial join did not request a reboot.'
    }
    if ((Invoke-Join) -cne 'NESTED_HV_DOMAIN_REBOOT' -or $global:NestedHvMemberTest.joinCalls -ne 1) {
        throw 'Pending join was repeated.'
    }
    $global:NestedHvMemberTest.boot = $global:NestedHvMemberTest.boot.AddMinutes(5)
    $global:NestedHvMemberTest.joined = $true
    $global:NestedHvMemberTest.domain = 'contoso.local'
    if ((Invoke-Join) -cne 'NESTED_HV_DOMAIN_NOT_READY') { throw 'Broken secure channel was accepted.' }
    $global:NestedHvMemberTest.secure = $true
    if ((Invoke-Join) -cne 'NESTED_HV_DOMAIN_READY') { throw 'Joined member was not recognized.' }
    $global:NestedHvMemberTest.domain = 'other.example'
    try {
        Invoke-Join | Out-Null
        throw 'A different domain was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*Already joined*') { throw }
    }
    $global:NestedHvMemberTest.joined = $false
    $global:NestedHvMemberTest.state = @{
        DomainName = 'contoso.local'; BootTime = $global:NestedHvMemberTest.boot.ToUniversalTime().Ticks
        Phase = 'started'
    } | ConvertTo-Json -Compress
    try {
        Invoke-Join | Out-Null
        throw 'An interrupted join was repeated.'
    } catch {
        if ($_.Exception.Message -notlike '*earlier domain join was interrupted*') { throw }
    }
    if ($global:NestedHvMemberTest.joinCalls -ne 1) { throw 'An interrupted join was retried.' }

    if ((& $hypervScript) -cne 'NESTED_HV_HYPERV_REBOOT') { throw 'Hyper-V did not request a reboot.' }
    $global:NestedHvMemberTest.restartNeeded = 'No'
    $global:NestedHvMemberTest.installed = $true
    if ((& $hypervScript) -cne 'NESTED_HV_HYPERV_READY') { throw 'Hyper-V readiness was not detected.' }
    $global:NestedHvMemberTest.vmms = 'Stopped'
    try {
        & $hypervScript | Out-Null
        throw 'A stopped VMMS service was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*VMMS service is not running*') { throw }
    }
    Write-Output 'Domain join reboot, secure channel, interruption and Hyper-V readiness tests passed (mocked guest).'
} finally {
    Remove-Item Function:\Get-CimInstance, Function:\Test-Path, Function:\Get-Content, Function:\Set-Content,
        Function:\New-Item, Function:\Get-NetRoute, Function:\Set-DnsClientServerAddress, Function:\Resolve-DnsName,
        Function:\Add-Computer, Function:\Test-ComputerSecureChannel, Function:\Get-ItemProperty,
        Function:\Install-WindowsFeature, Function:\Get-WindowsFeature, Function:\Get-Service, Function:\Get-VMHost
    Remove-Variable -Name NestedHvMemberTest -Scope Global
}
