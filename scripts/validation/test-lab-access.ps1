[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$usersScript = Join-Path $PSScriptRoot '..\domain\configure-lab-users.ps1'
$rdsScript = Join-Path $PSScriptRoot '..\storage\configure-rds.ps1'
$global:LabAccessTest = @{
    users = @{}; members = [System.Collections.Generic.List[object]]::new()
    creates = 0; restart = 'No'; installed = $true; success = $true
    rdp = 1; firewallEnabled = $false; missingTool = ''
}
function Import-Module { param($Name) }
function Get-ADUser {
    param($Filter, $Properties, $Identity)
    if ($Filter) {
        if ($Filter -notmatch "'(labuser\d\d)'") { throw 'Unexpected user filter.' }
        $Identity = $Matches[1]
    }
    if ($global:LabAccessTest.users.ContainsKey($Identity)) { $global:LabAccessTest.users[$Identity] }
}
function Get-ADDomain {
    [pscustomobject]@{ DomainSID = [pscustomobject]@{ Value = 'S-1-5-21-1-2-3' }; DNSRoot = 'contoso.local' }
}
function Get-ADGroup {
    param($Identity)
    if ($Identity -ne 'S-1-5-21-1-2-3-512') { throw 'Wrong domain administrators group.' }
    [pscustomobject]@{ Name = 'Domain Admins' }
}
function Get-ADGroupMember { param($Identity); $global:LabAccessTest.members.ToArray() }
function New-ADUser {
    param($Name, $SamAccountName, $UserPrincipalName, $Description, $AccountPassword, $Enabled)
    if ($Name -ne $SamAccountName -or $UserPrincipalName -ne "$Name@contoso.local" -or
        $AccountPassword -isnot [securestring] -or -not $Enabled -or
        [pscredential]::new('test', $AccountPassword).GetNetworkCredential().Password -cne 'fake-password') {
        throw 'Invalid user parameters.'
    }
    $global:LabAccessTest.creates++
    $global:LabAccessTest.users[$Name] = [pscustomobject]@{
        Name = $Name; Description = $Description; Enabled = $Enabled
        DistinguishedName = "CN=$Name,CN=Users,DC=contoso,DC=local"
    }
}
function Add-ADGroupMember {
    param($Identity, $Members)
    $global:LabAccessTest.members.Add($Members)
}
function Install-WindowsFeature {
    param($Name, [switch] $IncludeAllSubFeature)
    if ((@($Name | Sort-Object) -join ',') -ne 'RDS-RD-Server,RSAT-Clustering,RSAT-Hyper-V-Tools' -or
        -not $IncludeAllSubFeature) { throw 'Unexpected RDS or management tools selection.' }
    [pscustomobject]@{ Success = $global:LabAccessTest.success; RestartNeeded = $global:LabAccessTest.restart }
}
function Get-WindowsFeature {
    param($Name)
    foreach ($feature in $Name) {
        [pscustomobject]@{ Name = $feature; Installed = $global:LabAccessTest.installed }
    }
}
function Test-Path {
    param($LiteralPath)
    return -not ($global:LabAccessTest.missingTool -and $LiteralPath.EndsWith($global:LabAccessTest.missingTool))
}
function Set-ItemProperty { param($Path, $Name, $Value); $global:LabAccessTest.rdp = $Value }
function Get-ItemProperty { param($Path, $Name); [pscustomobject]@{ fDenyTSConnections = $global:LabAccessTest.rdp } }
function Enable-NetFirewallRule {
    param($Name)
    if ($Name -ne 'RemoteDesktop-UserMode-In-TCP') { throw 'Unexpected firewall rule.' }
    $global:LabAccessTest.firewallEnabled = $true
}
function Get-Service { param($Name); [pscustomobject]@{ Status = 'Running' } }
function Expect-Failure {
    param([scriptblock] $Operation, [string] $Expected)
    try { & $Operation | Out-Null }
    catch {
        if ($_.Exception.Message -like "*$Expected*") { return }
        throw
    }
    throw "Expected failure containing '$Expected'."
}
try {
    if ((& $usersScript -LabPassword 'fake-password') -cne 'NESTED_HV_LAB_USERS_READY' -or
        $global:LabAccessTest.creates -ne 6 -or $global:LabAccessTest.members.Count -ne 6) {
        throw 'Six domain administrators were not created.'
    }
    foreach ($name in @(1..6 | ForEach-Object { 'labuser{0:D2}' -f $_ })) {
        if (-not $global:LabAccessTest.users.ContainsKey($name) -or
            $global:LabAccessTest.users[$name].DistinguishedName -notin @($global:LabAccessTest.members.DistinguishedName)) {
            throw "Expected domain administrator $name was not created."
        }
    }
    & $usersScript -LabPassword 'different-fake-password' | Out-Null
    if ($global:LabAccessTest.creates -ne 6 -or $global:LabAccessTest.members.Count -ne 6) {
        throw 'Rerunning must not reset accounts or duplicate membership.'
    }
    $global:LabAccessTest.users.labuser03.Description = 'unrelated account'
    Expect-Failure { & $usersScript -LabPassword 'fake-password' } 'refusing to modify'
    $global:LabAccessTest.users.labuser03.Description = 'Nested Hyper-V HA lab participant'
    $global:LabAccessTest.users.labuser02.Enabled = $false
    Expect-Failure { & $usersScript -LabPassword 'fake-password' } 'refusing to modify'

    $global:LabAccessTest.restart = 'Yes'
    if ((& $rdsScript) -cne 'NESTED_HV_RDS_REBOOT' -or $global:LabAccessTest.firewallEnabled) {
        throw 'RDS must request a reboot before enabling the endpoint.'
    }
    $global:LabAccessTest.restart = 'No'
    if ((& $rdsScript) -cne 'NESTED_HV_RDS_READY' -or $global:LabAccessTest.rdp -ne 0 -or
        -not $global:LabAccessTest.firewallEnabled) {
        throw 'RDS and management tools were not made ready.'
    }
    $global:LabAccessTest.installed = $false
    Expect-Failure { & $rdsScript } 'is not installed'
    $global:LabAccessTest.installed = $true
    $global:LabAccessTest.missingTool = 'virtmgmt.msc'
    Expect-Failure { & $rdsScript } 'virtmgmt.msc is missing'
    $global:LabAccessTest.success = $false
    Expect-Failure { & $rdsScript } 'installation failed'
    Write-Output 'Lab accounts and RDS setup tests passed (mocked guests).'
} finally {
    Remove-Item Function:\Import-Module, Function:\Get-ADUser, Function:\Get-ADDomain, Function:\Get-ADGroup,
        Function:\Get-ADGroupMember, Function:\New-ADUser, Function:\Add-ADGroupMember,
        Function:\Install-WindowsFeature, Function:\Get-WindowsFeature, Function:\Test-Path, Function:\Set-ItemProperty,
        Function:\Get-ItemProperty, Function:\Enable-NetFirewallRule, Function:\Get-Service
    Remove-Variable -Name LabAccessTest -Scope Global
}
