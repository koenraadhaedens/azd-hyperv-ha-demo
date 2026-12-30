[CmdletBinding()]
param(
    [string] $DomainName = 'contoso.local',
    [string] $DcIp = '10.10.0.10',
    [Parameter(Mandatory)] [pscredential] $Credential,
    [int] $TimeoutSeconds = 600
)
$ErrorActionPreference = 'Stop'
$computer = Get-CimInstance Win32_ComputerSystem
$bootTime = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks
$stateDirectory = Join-Path $env:ProgramData 'NestedHvLab'
$stateFile = Join-Path $stateDirectory 'domain-join.json'
$state = $null
if (Test-Path -LiteralPath $stateFile) {
    $state = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
    if ($state.DomainName -ine $DomainName -or $state.Phase -notin @('started', 'completed') -or
        -not $state.BootTime) {
        throw 'Domain join state is invalid or belongs to another domain; inspect it before continuing.'
    }
    if ($state.Phase -eq 'completed' -and $state.BootTime -eq $bootTime) {
        Write-Output 'NESTED_HV_DOMAIN_REBOOT'
        return
    }
    if ($state.Phase -eq 'started' -and
        ($state.BootTime -eq $bootTime -or -not $computer.PartOfDomain)) {
        throw 'An earlier domain join was interrupted. Inspect the machine state and NetSetup log before retrying.'
    }
}
if ($computer.PartOfDomain) {
    if ($computer.Domain -ine $DomainName) { throw "Already joined to $($computer.Domain)." }
    if (-not (Test-ComputerSecureChannel -ErrorAction SilentlyContinue)) {
        Write-Output 'NESTED_HV_DOMAIN_NOT_READY'
        return
    }
    Write-Output 'NESTED_HV_DOMAIN_READY'
    return
}
if ($state) {
    throw 'The domain join did not complete after reboot; inspect the NetSetup log before retrying.'
}
$route = Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' |
    Sort-Object RouteMetric, InterfaceMetric | Select-Object -First 1
if (-not $route) { throw 'No IPv4 default route found.' }
Set-DnsClientServerAddress -InterfaceIndex $route.InterfaceIndex -ServerAddresses $DcIp
$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
do {
    $srv = Resolve-DnsName -Server $DcIp -Name "_ldap._tcp.dc._msdcs.$DomainName" -Type SRV -ErrorAction SilentlyContinue
    if ($srv) { break }
    Start-Sleep -Seconds 10
} while ((Get-Date) -lt $deadline)
if (-not $srv) { throw "AD DNS SRV records for $DomainName not ready at $DcIp." }
New-Item -ItemType Directory -Path $stateDirectory -Force | Out-Null
$state = @{ DomainName = $DomainName; BootTime = $bootTime; Phase = 'started' }
$state | ConvertTo-Json -Compress | Set-Content -LiteralPath $stateFile -Encoding ascii
Add-Computer -DomainName $DomainName -Credential $Credential -ErrorAction Stop
$state.Phase = 'completed'
$state | ConvertTo-Json -Compress | Set-Content -LiteralPath $stateFile -Encoding ascii
Write-Output 'NESTED_HV_DOMAIN_REBOOT'
