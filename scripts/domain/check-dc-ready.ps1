[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $DomainName,
    [Parameter(Mandatory)] [string] $NetbiosName
)

$ErrorActionPreference = 'Stop'
$computer = Get-CimInstance Win32_ComputerSystem
$services = @(Get-Service -Name NTDS, DNS -ErrorAction SilentlyContinue)
if ($computer.DomainRole -lt 4 -or $computer.Domain -ine $DomainName -or
    $services.Count -ne 2 -or @($services | Where-Object Status -ne 'Running').Count) {
    Write-Output 'NESTED_HV_DC_NOT_READY'
    return
}
$domain = Get-ADDomain -Identity $DomainName -ErrorAction SilentlyContinue
if ($domain -and $domain.NetBIOSName -ine $NetbiosName) {
    throw "The existing domain uses a different NetBIOS name."
}
$srv = Resolve-DnsName -Server 127.0.0.1 -Name "_ldap._tcp.dc._msdcs.$DomainName" `
    -Type SRV -ErrorAction SilentlyContinue
$shares = @(Get-SmbShare -Name SYSVOL, NETLOGON -ErrorAction SilentlyContinue)
if (-not $domain -or -not $srv -or $shares.Count -ne 2) {
    Write-Output 'NESTED_HV_DC_NOT_READY'
    return
}
Write-Output 'NESTED_HV_DC_READY'
