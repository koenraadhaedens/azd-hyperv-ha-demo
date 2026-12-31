[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$global:StorageNameTest = @{
    dnsNames = [System.Collections.Generic.List[string]]::new()
    remoteChecks = [System.Collections.Generic.List[object]]::new()
    records = @{}
}
function Get-CimInstance {
    param($ClassName)
    [pscustomobject]@{ PartOfDomain = $true; Domain = 'contoso.local' }
}
function Get-NetRoute { [pscustomobject]@{ RouteMetric = 1; InterfaceMetric = 1; InterfaceIndex = 2 } }
function Get-DnsClientServerAddress { [pscustomobject]@{ ServerAddresses = @('10.10.0.10') } }
function Resolve-DnsName {
    [CmdletBinding()]
    param($Server, $Name, $Type)
    if ($Type -eq 'SRV') { return [pscustomobject]@{ Type = 'SRV' } }
    if ($Type -eq 'A') {
        $global:StorageNameTest.dnsNames.Add($Name)
        if ($Name -eq 'www.microsoft.com') { return [pscustomobject]@{ Type = 'A'; IPAddress = '192.0.2.1' } }
        if (-not $global:StorageNameTest.records.ContainsKey($Name)) { throw "Unexpected DNS lookup $Name." }
        return [pscustomobject]@{ Type = 'A'; IPAddress = $global:StorageNameTest.records[$Name] }
    }
    $record = @($global:StorageNameTest.records.GetEnumerator() | Where-Object Value -eq $Name)
    if ($record.Count -ne 1) { throw "Unexpected reverse lookup $Name." }
    [pscustomobject]@{ Type = 'PTR'; NameHost = "$($record[0].Key)." }
}
function nltest.exe { $global:LASTEXITCODE = 0 }
function Invoke-Command {
    [CmdletBinding()]
    param($ComputerName, $FilePath, [object[]] $ArgumentList)
    $global:StorageNameTest.remoteChecks.Add([pscustomobject]@{
        ComputerName = $ComputerName; FilePath = $FilePath; Arguments = $ArgumentList
    })
}
function Out-File {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline)] $InputObject, $FilePath, $Encoding, [switch] $NoClobber)
    process { }
}
try {
    foreach ($storage in @('JUMPSTOR01', 'STORAGE01')) {
        $global:StorageNameTest.dnsNames.Clear()
        $global:StorageNameTest.records = @{
            'DC01.contoso.local' = '10.10.0.10'
            'HV01.contoso.local' = '10.10.0.11'
            'HV02.contoso.local' = '10.10.0.12'
            'ROUTER01.contoso.local' = '10.10.1.20'
            "$storage.contoso.local" = '10.10.1.10'
        }
        $domainCheck = Join-Path $PSScriptRoot 'test-domain.ps1'
        if ($storage -eq 'JUMPSTOR01') { & $domainCheck | Out-Null }
        else { & $domainCheck -StorageHost $storage | Out-Null }
        if ("$storage.contoso.local" -notin $global:StorageNameTest.dnsNames) {
            throw "Domain validation did not check $storage."
        }

        $global:StorageNameTest.remoteChecks.Clear()
        try {
            & (Join-Path $PSScriptRoot 'test-deployment.ps1') -TargetIqn 'iqn.test' -StorageHost $storage | Out-Null
            throw 'The incomplete deployment report was accepted.'
        } catch {
            if ($_.Exception.Message -notlike '*Some checks failed or were not run*') { throw }
        }
        $domainChecks = @($global:StorageNameTest.remoteChecks | Where-Object { $_.FilePath -like '*test-domain.ps1' })
        if ($domainChecks.Count -ne 4 -or
            @($domainChecks | Where-Object { $_.Arguments.Count -ne 4 -or $_.Arguments[3] -ne $storage }).Count -or
            $storage -notin @($domainChecks.ComputerName)) {
            throw "Deployment validation did not pass $storage to every domain check."
        }
    }
    Write-Output 'New and legacy storage VM validation checks passed (mocked guests).'
} finally {
    Remove-Item Function:\Get-CimInstance, Function:\Get-NetRoute, Function:\Get-DnsClientServerAddress,
        Function:\Resolve-DnsName, Function:\nltest.exe, Function:\Invoke-Command, Function:\Out-File
    Remove-Variable -Name StorageNameTest -Scope Global
}
