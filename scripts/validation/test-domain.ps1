[CmdletBinding()]
param(
    [string] $DomainName = 'contoso.local',
    [string] $DcIp = '10.10.0.10',
    [string] $ExternalName = 'www.microsoft.com',
    [string] $StorageHost = 'JUMPSTOR01'
)
$ErrorActionPreference = 'Stop'
$computer = Get-CimInstance Win32_ComputerSystem
if (-not $computer.PartOfDomain -or $computer.Domain -ne $DomainName) {
    throw "Not a member of $DomainName."
}
$route = Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' |
    Sort-Object RouteMetric, InterfaceMetric | Select-Object -First 1
if (-not $route) { throw 'No IPv4 default route.' }
$dnsServers = @((Get-DnsClientServerAddress -AddressFamily IPv4 -InterfaceIndex $route.InterfaceIndex).ServerAddresses)
if ($dnsServers.Count -ne 1 -or $dnsServers[0] -ne $DcIp) {
    throw "Domain member DNS must use DC01 only; found $($dnsServers -join ', ')."
}
Resolve-DnsName -Server $DcIp -Name "_ldap._tcp.dc._msdcs.$DomainName" -Type SRV -ErrorAction Stop | Out-Null
Resolve-DnsName -Server $DcIp -Name $ExternalName -Type A -ErrorAction Stop | Out-Null
foreach ($name in @('DC01', 'HV01', 'HV02', $StorageHost, 'ROUTER01')) {
    $record = Resolve-DnsName -Server $DcIp -Name "$name.$DomainName" -Type A -ErrorAction Stop |
        Where-Object Type -eq 'A' | Select-Object -First 1
    if (-not $record) { throw "No A record for $name." }
    $reverse = Resolve-DnsName -Server $DcIp -Name $record.IPAddress -Type PTR -ErrorAction Stop
    if (-not ($reverse | Where-Object { $_.Type -eq 'PTR' -and $_.NameHost.TrimEnd('.') -ieq "$name.$DomainName" })) {
        throw "PTR for $name is missing or incorrect."
    }
}
& nltest.exe "/dsgetdc:$DomainName"
if ($LASTEXITCODE -ne 0) { throw "nltest failed: $LASTEXITCODE" }
Write-Output 'AD membership, SRV, external forwarding, A and PTR checks passed.'
