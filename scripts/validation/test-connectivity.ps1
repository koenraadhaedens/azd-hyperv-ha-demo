[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string[]] $GuestNames,
    [Parameter(Mandatory)] [string[]] $GuestIps,
    [Parameter(Mandatory)] [pscredential] $GuestCredential,
    [Parameter(Mandatory)] [string] $AzureWorkloadAddress,
    [Parameter(Mandatory)] [int] $AzureWorkloadPort,
    [int] $GuestPort = 3389,
    [string] $DomainName = 'contoso.local'
)
$ErrorActionPreference = 'Stop'
if ($GuestNames.Count -ne 2 -or $GuestIps.Count -ne 2 -or
    $AzureWorkloadPort -lt 1 -or $AzureWorkloadPort -gt 65535 -or
    $GuestPort -lt 1 -or $GuestPort -gt 65535) {
    throw 'Supply two guest names and IPs and valid TCP ports.'
}
Write-Output "Checking guest DNS for $DomainName and outbound TCP to $AzureWorkloadAddress."
for ($i = 0; $i -lt 2; $i++) {
    if (-not (Test-NetConnection -ComputerName $GuestIps[$i] -Port $GuestPort -InformationLevel Quiet)) {
        throw "TCP from this machine to $($GuestIps[$i]):$GuestPort failed."
    }
    $guestIp = $GuestIps[$i]
    $peerIp = $GuestIps[1 - $i]
    $result = Invoke-Command -ComputerName $GuestNames[$i] -UseSSL -Credential $GuestCredential -ScriptBlock {
        $addresses = @(Get-NetIPAddress -AddressFamily IPv4 | Select-Object -ExpandProperty IPAddress)
        if ($using:guestIp -notin $addresses) { throw 'Expected guest IP is not configured.' }
        Resolve-DnsName -Name $using:DomainName -Type SOA -ErrorAction Stop | Out-Null
        if (-not (Test-Connection -ComputerName $using:peerIp -Count 2 -Quiet)) { throw 'Guest-to-guest ping failed.' }
        if (-not (Test-NetConnection -ComputerName $using:AzureWorkloadAddress -Port $using:AzureWorkloadPort -InformationLevel Quiet)) {
            throw 'Guest-initiated TCP to Azure workload failed.'
        }
        'passed'
    }
    if ($result -ne 'passed') { throw "Guest checks failed for $($GuestNames[$i])." }
}
Write-Output 'TCP to both guests and independent guest-to-guest / guest-to-Azure checks passed from the tested machines.'
Write-Warning 'Run this from the Azure workload itself to prove Azure-initiated guest TCP, and capture VXLAN/ARP separately.'
