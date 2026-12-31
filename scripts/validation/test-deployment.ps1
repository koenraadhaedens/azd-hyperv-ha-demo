[CmdletBinding()]
param(
    [string[]] $Hosts = @('HV01', 'HV02'),
    [string] $DomainController = 'DC01',
    [string] $StorageHost = 'JUMPSTOR01',
    [Parameter(Mandatory)] [string] $TargetIqn,
    [string] $ResourceGroup,
    [string] $ReportPath = '.\deployment-report.json'
)
$ErrorActionPreference = 'Stop'
$checks = [System.Collections.Generic.List[object]]::new()
function Invoke-RemoteCheck {
    param([string] $Name, [string] $ComputerName, [string] $Script, [object[]] $ScriptArguments = @())
    try {
        $arguments = @{
            ComputerName = $ComputerName
            FilePath = Join-Path $PSScriptRoot $Script
            ErrorAction = 'Stop'
        }
        if ($ScriptArguments.Count) { $arguments.ArgumentList = $ScriptArguments }
        $null = Invoke-Command @arguments
        $checks.Add([pscustomobject]@{ name = $Name; target = $ComputerName; status = 'passed'; detail = $null })
    } catch {
        $checks.Add([pscustomobject]@{ name = $Name; target = $ComputerName; status = 'failed'; detail = $_.Exception.Message })
    }
}
$domainCheckArguments = @('contoso.local', '10.10.0.10', 'www.microsoft.com', $StorageHost)
foreach ($hostName in $Hosts) {
    Invoke-RemoteCheck -Name 'domain' -ComputerName $hostName -Script 'test-domain.ps1' -ScriptArguments $domainCheckArguments
    Invoke-RemoteCheck -Name 'hyperv' -ComputerName $hostName -Script 'test-hyperv.ps1'
    Invoke-RemoteCheck -Name 'iscsi-session' -ComputerName $hostName -Script 'test-storage.ps1' -ScriptArguments @($TargetIqn)
}
Invoke-RemoteCheck -Name 'domain' -ComputerName $DomainController -Script 'test-domain.ps1' -ScriptArguments $domainCheckArguments
Invoke-RemoteCheck -Name 'domain' -ComputerName $StorageHost -Script 'test-domain.ps1' -ScriptArguments $domainCheckArguments
Invoke-RemoteCheck -Name 'cluster' -ComputerName $Hosts[0] -Script 'test-cluster.ps1'
Invoke-RemoteCheck -Name 'guest-roles' -ComputerName $Hosts[0] -Script 'test-guest-roles.ps1'
if ($ResourceGroup) {
    try {
        $null = & (Join-Path $PSScriptRoot 'test-azure.ps1') -ResourceGroup $ResourceGroup -StorageHost $StorageHost
        $checks.Add([pscustomobject]@{ name = 'azure-resource-configuration'; target = $ResourceGroup; status = 'passed'; detail = $null })
    } catch {
        $checks.Add([pscustomobject]@{ name = 'azure-resource-configuration'; target = $ResourceGroup; status = 'failed'; detail = $_.Exception.Message })
    }
} else {
    $checks.Add([pscustomobject]@{ name = 'azure-resource-configuration'; target = 'lab'; status = 'not-run'; detail = 'ResourceGroup was not supplied.' })
}
foreach ($name in @('overlay-cross-host-and-bidirectional-routing', 'scsi-persistent-reservations', 'live-migration')) {
    $checks.Add([pscustomobject]@{
        name = $name; target = 'lab'; status = 'not-run'
        detail = 'Requires a separate live test; this report cannot assert success.'
    })
}
$report = [pscustomobject]@{
    timestampUtc = [DateTime]::UtcNow.ToString('o')
    scope = 'partial-live-checks'
    checks = $checks
}
$report | ConvertTo-Json -Depth 6 | Out-File -FilePath $ReportPath -Encoding utf8 -NoClobber
if (@($checks | Where-Object status -ne 'passed').Count) {
    throw "Some checks failed or were not run; see $ReportPath."
}
