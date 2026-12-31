[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', '', Justification = 'Managed Run Command supplies protected parameters as strings on the guest.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'The protected parameter must be converted for New-ADUser.')]
param(
    [Parameter(Mandatory)] [string] $LabPassword
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory
$marker = 'Nested Hyper-V HA lab participant'
$names = @(1..6 | ForEach-Object { 'labuser{0:D2}' -f $_ })
$existing = @{}
foreach ($name in $names) {
    $users = @(Get-ADUser -Filter "SamAccountName -eq '$name'" -Properties Description, Enabled)
    if ($users.Count -gt 1) { throw "Multiple accounts matched $name." }
    if ($users.Count -eq 1) {
        if ($users[0].Description -cne $marker -or -not $users[0].Enabled) {
            throw "Existing account $name is not an enabled lab participant; refusing to modify it."
        }
        $existing[$name] = $users[0]
    }
}
$domain = Get-ADDomain
$admins = Get-ADGroup -Identity "$($domain.DomainSID.Value)-512"
$members = @(Get-ADGroupMember -Identity $admins)
$securePassword = ConvertTo-SecureString -String $LabPassword -AsPlainText -Force
$LabPassword = $null
foreach ($name in $names) {
    if (-not $existing.ContainsKey($name)) {
        New-ADUser -Name $name -SamAccountName $name -UserPrincipalName "$name@$($domain.DNSRoot)" `
            -Description $marker -AccountPassword $securePassword -Enabled $true
        $existing[$name] = Get-ADUser -Identity $name
    }
    if ($existing[$name].DistinguishedName -notin @($members.DistinguishedName)) {
        Add-ADGroupMember -Identity $admins -Members $existing[$name]
    }
}
$members = @(Get-ADGroupMember -Identity $admins)
foreach ($name in $names) {
    if ($existing[$name].DistinguishedName -notin @($members.DistinguishedName)) {
        throw "Failed to verify Domain Admins membership for $name."
    }
}
Write-Output 'NESTED_HV_LAB_USERS_READY'
