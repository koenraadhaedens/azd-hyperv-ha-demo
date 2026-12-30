[CmdletBinding()]
param(
    [string] $DomainName = 'contoso.local',
    [string[]] $ReverseNetworks = @('10.10.0.0/24', '10.10.1.0/24'),
    [string[]] $Forwarders = @('168.63.129.16'),
    [string] $DcIp = '10.10.0.10',
    [string] $RouterIp = '10.10.1.20'
)
$ErrorActionPreference = 'Stop'
Import-Module DnsServer
Import-Module ActiveDirectory
Get-ADDomain -Identity $DomainName | Out-Null
if ((Get-Service DNS).Status -ne 'Running') { Start-Service DNS }
$route = Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' |
    Sort-Object RouteMetric, InterfaceMetric | Select-Object -First 1
if (-not $route) { throw 'No IPv4 default route found on the domain controller.' }
Set-DnsClientServerAddress -InterfaceIndex $route.InterfaceIndex -ServerAddresses $DcIp
$zone = Get-DnsServerZone -Name $DomainName -ErrorAction Stop
if (-not $zone.IsDsIntegrated) { throw "$DomainName must be AD-integrated." }
Set-DnsServerPrimaryZone -Name $DomainName -DynamicUpdate Secure
foreach ($network in $ReverseNetworks) {
    $octets = ($network -split '/')[0] -split '\.'
    if (($network -split '/')[1] -ne '24' -or $octets.Count -ne 4) {
        throw "Only /24 reverse zones are supported by this script: $network"
    }
    $zoneName = "$($octets[2]).$($octets[1]).$($octets[0]).in-addr.arpa"
    $existing = Get-DnsServerZone -Name $zoneName -ErrorAction SilentlyContinue
    if (-not $existing) {
        Add-DnsServerPrimaryZone -NetworkId $network -ReplicationScope Domain -DynamicUpdate Secure
    } elseif (-not $existing.IsDsIntegrated) {
        throw "Reverse zone $zoneName exists but is not AD-integrated."
    } else {
        Set-DnsServerPrimaryZone -Name $zoneName -DynamicUpdate Secure
    }
}
Set-DnsServerForwarder -IPAddress $Forwarders
$records = @{ ROUTER01 = $RouterIp }
foreach ($name in $records.Keys) {
    $address = $records[$name]
    $a = @(Get-DnsServerResourceRecord -ZoneName $DomainName -Name $name -RRType A -ErrorAction SilentlyContinue)
    if ($a.Count -and @($a | Where-Object { $_.RecordData.IPv4Address.IPAddressToString -ne $address }).Count) {
        throw "Conflicting DNS A record for $name; resolve it manually."
    }
    if (-not $a.Count) {
        Add-DnsServerResourceRecordA -ZoneName $DomainName -Name $name -IPv4Address $address
    }
    $octets = $address -split '\.'
    $reverse = "$($octets[2]).$($octets[1]).$($octets[0]).in-addr.arpa"
    $ptr = @(Get-DnsServerResourceRecord -ZoneName $reverse -Name $octets[3] -RRType PTR -ErrorAction SilentlyContinue)
    $expected = "$name.$DomainName."
    if ($ptr.Count -and @($ptr | Where-Object { $_.RecordData.PtrDomainName -ne $expected }).Count) {
        throw "Conflicting PTR record for $address; resolve it manually."
    }
    if (-not $ptr.Count) {
        Add-DnsServerResourceRecordPtr -ZoneName $reverse -Name $octets[3] -PtrDomainName $expected
    }
}
Register-DnsClient
Write-Output 'DNS zones, forwarders and router records configured. Domain machines must register their own A/PTR records securely.'
