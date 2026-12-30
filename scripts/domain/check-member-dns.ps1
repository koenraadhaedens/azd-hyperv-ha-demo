[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $DomainName,
    [Parameter(Mandatory)] [string] $DcIp
)

$ErrorActionPreference = 'Stop'
$route = Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' |
    Sort-Object RouteMetric, InterfaceMetric | Select-Object -First 1
if (-not $route) { throw 'No IPv4 default route found.' }
$servers = @((Get-DnsClientServerAddress -AddressFamily IPv4 -InterfaceIndex $route.InterfaceIndex).ServerAddresses)
if ($servers.Count -ne 1 -or $servers[0] -ne $DcIp) {
    Write-Output 'NESTED_HV_MEMBER_DNS_REBOOT'
    return
}
Resolve-DnsName -Name "_ldap._tcp.dc._msdcs.$DomainName" -Type SRV -ErrorAction Stop | Out-Null
Write-Output 'NESTED_HV_MEMBER_DNS_READY'
