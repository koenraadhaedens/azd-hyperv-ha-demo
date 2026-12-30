[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $VmName,
    [Parameter(Mandatory)] [string] $Subscription,
    [Parameter(Mandatory)] [string] $ResourceGroup,
    [Parameter(Mandatory)] [string] $Location,
    [Parameter(Mandatory)] [string] $DomainName,
    [Parameter(Mandatory)] [string] $DcIp,
    [Parameter(Mandatory)] [string] $JoinUser,
    [Parameter(Mandatory)] [string] $JoinPassword,
    [Parameter(Mandatory)] [string] $JoinScript,
    [int] $AgentTimeoutSeconds
)

$ErrorActionPreference = 'Stop'
$managedCommand = Join-Path $PSScriptRoot 'invoke-managed-command.ps1'
. (Join-Path $PSScriptRoot 'domain-vm-helpers.ps1')

Write-Output "Joining $VmName to $DomainName."
$dnsRestarted = $false
for ($attempt = 0; $attempt -lt 6; $attempt++) {
    Wait-VmAgent -VmName $VmName
    $output = Invoke-Guest -VmName $VmName -Script $JoinScript `
        -Parameters @{ DomainName = $DomainName; DcIp = $DcIp; JoinUser = $JoinUser } `
        -ProtectedParameters @{ JoinPassword = $JoinPassword } -TimeoutSeconds 900
    if (Test-Marker -Output $output -Marker 'NESTED_HV_DOMAIN_READY') { return }
    if (Test-Marker -Output $output -Marker 'NESTED_HV_MEMBER_DNS_REBOOT') {
        if ($dnsRestarted) { throw "DNS verification failed on $VmName after a restart; inspect its DNS client configuration." }
        $dnsRestarted = $true
        Invoke-LabVmRestart -VmName $VmName
        $attempt--
    } elseif (Test-Marker -Output $output -Marker 'NESTED_HV_DOMAIN_REBOOT') {
        Invoke-LabVmRestart -VmName $VmName
    } elseif (Test-Marker -Output $output -Marker 'NESTED_HV_DOMAIN_NOT_READY') {
        Start-Sleep -Seconds 15
    } else {
        throw "Domain join on $VmName returned an unexpected result."
    }
}
throw "Domain join or secure channel on $VmName did not become ready."
