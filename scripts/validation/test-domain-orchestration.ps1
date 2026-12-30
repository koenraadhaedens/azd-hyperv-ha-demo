[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Mocks share state across script scopes and clean it afterward.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'The test replaces HTTP and sleep calls with local mocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Mock signatures accept the same arguments as the real commands.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'The sleep mock does not change system state.')]
param()

$ErrorActionPreference = 'Stop'
$orchestrator = Join-Path $PSScriptRoot '..\deploy\configure-domain.ps1'
$previousEnvironment = $env:AZURE_ENV_NAME
$env:AZURE_ENV_NAME = 'mock'
$global:NestedHvDomainTest = @{
    dnsUpdated = $false
    dnsUpdateCalls = 0
    dnsConfigured = $false
    forestReady = $false
    dcReadyChecks = 0
    failForest = $false
    failJoin = $false
    hypervCalls = 0
    transientUsed = $false
    runs = @{}
    restarts = [System.Collections.Generic.List[string]]::new()
    members = @{ HV01 = $false; HV02 = $false; STORAGE01 = $false; ROUTER01 = $false }
    memberDnsChecked = @{ HV01 = $false; HV02 = $false; STORAGE01 = $false; ROUTER01 = $false }
    joined = @{ HV01 = $false; HV02 = $false; STORAGE01 = $false }
    hyperv = @{ HV01 = $false; HV02 = $false }
    pending = @{}
    imageMode = ''
    configMode = $true
    configMissing = $false
    mode = 'create'
    legacyConfigUser = ''
    legacyConfigFailure = $false
    expectedJoinUser = 'CONTOSO\adminuser'
}

function azd {
    $global:LASTEXITCODE = 0
    if ($args[0] -eq 'env' -and $args[1] -eq 'get-values') {
        $values = @('AZURE_ENV_NAME="mock"')
        if (-not $global:NestedHvDomainTest.configMode) {
            $values += 'ADMIN_PASSWORD="fake-protected-value"', 'WINDOWS_ADMIN_USER="adminuser"'
        }
        if ($global:NestedHvDomainTest.imageMode -in @('partial', 'no-opt-in')) {
            $values += 'NESTED_LINUX_IMAGE_URI="https://example.test/image.tar.xz"'
        }
        if ($global:NestedHvDomainTest.imageMode -eq 'no-opt-in') {
            $values += 'NESTED_LINUX_IMAGE_SHA512="fake-digest"'
        }
        return $values
    }
    if ($args[0] -eq 'env' -and $args[1] -eq 'config' -and $args[2] -eq 'get') {
        if (-not $global:NestedHvDomainTest.configMode) { throw 'Unexpected config lookup.' }
        if ($global:NestedHvDomainTest.configMissing) { $global:LASTEXITCODE = 1; return }
        switch ($args[3]) {
            'infra.parameters.adminPassword' { return '"fake-protected-value"' }
            'infra.parameters.windowsAdminUser' {
                if ($global:NestedHvDomainTest.legacyConfigFailure) {
                    $global:LASTEXITCODE = 1
                    return '{"error":"config read failed"}'
                }
                if ($global:NestedHvDomainTest.legacyConfigUser) {
                    return ConvertTo-Json -InputObject $global:NestedHvDomainTest.legacyConfigUser -Compress
                }
                $global:LASTEXITCODE = 1
                return "{`"error`":`"no value at path 'infra.parameters.windowsAdminUser': config key not found`"}"
            }
            default { throw 'Unexpected azd parameter.' }
        }
    }
    if ($args[0] -eq 'env' -and $args[1] -eq 'get-value') {
        switch ($args[2]) {
            'ADMIN_PASSWORD' { return 'fake-protected-value' }
            'AZURE_SUBSCRIPTION_ID' { return 'test-subscription' }
            'AZURE_LOCATION' { return 'eastus2' }
            'NESTED_VNET_MODE' { return $global:NestedHvDomainTest.mode }
            'WINDOWS_ADMIN_USER' { return 'adminuser' }
            default { throw 'Unexpected azd setting.' }
        }
    }
    throw 'Unexpected azd command.'
}
function Get-Content {
    param([string] $LiteralPath, [switch] $Raw)
    $content = Microsoft.PowerShell.Management\Get-Content -LiteralPath $LiteralPath -Raw:$Raw
    if ($Raw -and $LiteralPath -like '*.sh') { return $content.Replace("`r`n", "`n").Replace("`n", "`r`n") }
    return $content
}
function az {
    $global:LASTEXITCODE = 0
    $nameIndex = [array]::IndexOf($args, '--name')
    $name = if ($nameIndex -ge 0) { $args[$nameIndex + 1] } else { '' }
    $command = $args[0..1] -join ' '
    $result = switch ($command) {
        'account get-access-token' { return 'fake-token' }
        'vm get-instance-view' { @{ instanceView = @{ vmAgent = @{ statuses = @(@{ code = 'ProvisioningState/succeeded' }) } } } }
        'vm restart' {
            $global:NestedHvDomainTest.restarts.Add($name)
            if ($name -eq 'DC01') { $global:NestedHvDomainTest.forestReady = $true }
            elseif ($global:NestedHvDomainTest.pending[$name] -eq 'join') {
                $global:NestedHvDomainTest.joined[$name] = $true
                $global:NestedHvDomainTest.pending.Remove($name)
            }
            elseif ($global:NestedHvDomainTest.pending[$name] -eq 'hyperv') {
                $global:NestedHvDomainTest.hyperv[$name] = $true
                $global:NestedHvDomainTest.pending.Remove($name)
            }
            else { $global:NestedHvDomainTest.members[$name] = $true }
            return
        }
        'network nic' {
            $ip = if ($name -eq 'nic-DC01') { '10.10.0.10' } else { '10.10.1.20' }
            @{ ipConfigurations = @(@{ privateIPAddress = $ip }) }
        }
        'network vnet' {
            if ($args[2] -eq 'subnet') {
                $prefix = if ($name -eq 'management') { '10.10.0.0/24' } else { '10.10.1.0/24' }
                @{ addressPrefix = $prefix }
            } elseif ($args[2] -eq 'show') {
                $servers = if ($global:NestedHvDomainTest.dnsUpdated) { @('10.10.0.10') } else { @() }
                @{ dhcpOptions = @{ dnsServers = $servers } }
            } elseif ($args[2] -eq 'update') {
                if (-not $global:NestedHvDomainTest.dnsConfigured) { throw 'VNet DNS was updated before DC DNS was configured.' }
                $global:NestedHvDomainTest.dnsUpdateCalls++
                $global:NestedHvDomainTest.dnsUpdated = $true
                return
            } else { throw 'Unexpected VNet command.' }
        }
        default { throw "Unexpected Azure command: $command" }
    }
    ConvertTo-Json -InputObject $result -Depth 8 -Compress
}
function Invoke-WebRequest {
    [CmdletBinding()]
    param($Method, $Uri, $Headers, $ContentType, $Body, [switch] $SkipHttpErrorCheck, $TimeoutSec)
    if ($Uri -notmatch '/virtualMachines/([^/]+)/runCommands/([^?]+)') { throw 'Unexpected managed Run Command URI.' }
    $vm = $Matches[1]
    $run = $Matches[2]
    if ($Method -eq 'Put') {
        $request = $Body | ConvertFrom-Json
        $source = $request.properties.source.script
        if ($vm -eq 'ROUTER01' -and $source.Contains("`r")) {
            throw 'Router scripts must use Linux line endings.'
        }
        if ($source -match 'fake-protected-value') { throw 'The password was embedded in guest script text.' }
        if ($source -match 'NESTED_HV_FOREST_REBOOT') {
            if (@($request.properties.protectedParameters | Where-Object {
                $_.name -eq 'SafeModePassword' -and $_.value -eq 'fake-protected-value'
            }).Count -ne 1 -or @($request.properties.parameters | Where-Object name -eq 'SafeModePassword').Count) {
                throw 'The forest password was not sent as a protected parameter.'
            }
            $kind = 'forest'
        } elseif ($source -match 'NESTED_HV_DC_NOT_READY') { $kind = 'dc-ready' }
        elseif ($source -match 'NESTED_HV_DC_DNS_CONFIGURED') { $kind = 'dc-dns' }
        elseif ($source -match 'NESTED_HV_ROUTER_DNS_CONFIGURED') {
            if (@($request.properties.parameters | Where-Object {
                $_.name -eq 'DcIp' -and $_.value -eq '10.10.0.10'
            }).Count -ne 1 -or @($request.properties.parameters | Where-Object {
                $_.name -eq 'DomainName' -and $_.value -eq 'contoso.local'
            }).Count -ne 1) {
                throw 'Router DNS configuration must receive the domain controller IP and domain.'
            }
            $kind = 'router-config'
        }
        elseif ($source -match 'NESTED_HV_DOMAIN_REBOOT') {
            $tokens = $null
            $parseErrors = $null
            [void][System.Management.Automation.Language.Parser]::ParseInput($source, [ref] $tokens, [ref] $parseErrors)
            if (@($parseErrors).Count) { throw 'Generated domain join wrapper does not parse.' }
            if (@($request.properties.protectedParameters | Where-Object {
                $_.name -eq 'JoinPassword' -and $_.value -eq 'fake-protected-value'
            }).Count -ne 1 -or @($request.properties.parameters | Where-Object name -eq 'JoinPassword').Count -or
                @($request.properties.parameters | Where-Object {
                    $_.name -eq 'JoinUser' -and $_.value -eq $global:NestedHvDomainTest.expectedJoinUser
                }).Count -ne 1) {
                throw 'Domain join must use the configured account and a protected password.'
            }
            $kind = 'join'
        }
        elseif ($source -match 'NESTED_HV_HYPERV_REBOOT') { $kind = 'hyperv' }
        elseif ($source -match 'NESTED_HV_MEMBER_DNS_REBOOT') { $kind = 'member-dns' }
        else { throw 'Unexpected guest script.' }
        $global:NestedHvDomainTest.runs[$run] = @{ kind = $kind; vm = $vm }
        return [pscustomobject]@{ StatusCode = 201; Content = '{}' }
    }
    if ($Method -eq 'Delete') {
        $global:NestedHvDomainTest.runs[$run].deleted = $true
        return [pscustomobject]@{ StatusCode = 202; Content = '' }
    }
    if ($Method -ne 'Get') { throw 'Unexpected REST method.' }
    $entry = $global:NestedHvDomainTest.runs[$run]
    if ($entry.deleted) { return [pscustomobject]@{ StatusCode = 404; Content = '' } }
    if (-not $global:NestedHvDomainTest.transientUsed) {
        $global:NestedHvDomainTest.transientUsed = $true
        return [pscustomobject]@{ StatusCode = 429; Content = '' }
    }
    $failed = $false
    $output = switch ($entry.kind) {
        'forest' {
            if ($global:NestedHvDomainTest.failForest) { $failed = $true; break }
            if ($global:NestedHvDomainTest.forestReady) { 'NESTED_HV_FOREST_READY' }
            else { 'NESTED_HV_FOREST_REBOOT' }
        }
        'dc-ready' {
            $global:NestedHvDomainTest.dcReadyChecks++
            if ($global:NestedHvDomainTest.dcReadyChecks -gt 1) { 'NESTED_HV_DC_READY' }
            else { 'NESTED_HV_DC_NOT_READY' }
        }
        'dc-dns' { $global:NestedHvDomainTest.dnsConfigured = $true; 'NESTED_HV_DC_DNS_CONFIGURED' }
        'router-config' { 'NESTED_HV_ROUTER_DNS_CONFIGURED' }
        'member-dns' {
            $global:NestedHvDomainTest.memberDnsChecked[$entry.vm] = $true
            if ($global:NestedHvDomainTest.members[$entry.vm]) { 'NESTED_HV_MEMBER_DNS_READY' }
            else { 'NESTED_HV_MEMBER_DNS_REBOOT' }
        }
        'join' {
            if ($global:NestedHvDomainTest.failJoin) { $failed = $true; break }
            if (-not $global:NestedHvDomainTest.dnsUpdated -or -not $global:NestedHvDomainTest.dnsConfigured -or
                $global:NestedHvDomainTest.dcReadyChecks -lt 2 -or
                @($global:NestedHvDomainTest.memberDnsChecked.Values | Where-Object { -not $_ }).Count) {
                throw 'Domain join started before DC and member DNS readiness checks.'
            }
            if ($global:NestedHvDomainTest.joined[$entry.vm]) { 'NESTED_HV_DOMAIN_READY' }
            else {
                $global:NestedHvDomainTest.pending[$entry.vm] = 'join'
                'NESTED_HV_DOMAIN_REBOOT'
            }
        }
        'hyperv' {
            $global:NestedHvDomainTest.hypervCalls++
            if (@($global:NestedHvDomainTest.joined.Values | Where-Object { -not $_ }).Count) {
                throw 'Hyper-V installation started before all Windows members joined.'
            }
            if ($global:NestedHvDomainTest.hyperv[$entry.vm]) { 'NESTED_HV_HYPERV_READY' }
            else {
                $global:NestedHvDomainTest.pending[$entry.vm] = 'hyperv'
                'NESTED_HV_HYPERV_REBOOT'
            }
        }
    }
    $state = if ($failed) { 'Failed' } else { 'Succeeded' }
    $content = @{ properties = @{ provisioningState = $state; instanceView = @{
        executionState = $state; exitCode = $(if ($failed) { 1 } else { 0 }); output = $output; error = ''
    } } } | ConvertTo-Json -Depth 6 -Compress
    [pscustomobject]@{ StatusCode = 200; Content = $content }
}
function Start-Sleep { param($Seconds) }

function Invoke-TestOrchestrator {
    & $orchestrator -AgentTimeoutSeconds 60 -DomainTimeoutSeconds 60 | Out-Null
}

try {
    $global:NestedHvDomainTest.dnsUpdated = $true
    foreach ($vm in @('HV01', 'HV02', 'STORAGE01', 'ROUTER01')) {
        $global:NestedHvDomainTest.members[$vm] = $true
    }
    Invoke-TestOrchestrator
    if ($global:NestedHvDomainTest.dnsUpdateCalls -ne 0 -or
        -not $global:NestedHvDomainTest.dnsConfigured -or
        $global:NestedHvDomainTest.dcReadyChecks -lt 2 -or
        $global:NestedHvDomainTest.restarts.Count -ne 6 -or
        @($global:NestedHvDomainTest.joined.Values | Where-Object { -not $_ }).Count -or
        @($global:NestedHvDomainTest.hyperv.Values | Where-Object { -not $_ }).Count) {
        throw 'Preconfigured VNet DNS must retain readiness checks without DNS updates or DNS refresh restarts.'
    }
    $global:NestedHvDomainTest.dnsUpdated = $false
    $global:NestedHvDomainTest.dnsConfigured = $false
    $global:NestedHvDomainTest.forestReady = $false
    $global:NestedHvDomainTest.dcReadyChecks = 0
    $global:NestedHvDomainTest.restarts.Clear()
    foreach ($vm in @('HV01', 'HV02', 'STORAGE01', 'ROUTER01')) {
        $global:NestedHvDomainTest.members[$vm] = $false
        $global:NestedHvDomainTest.memberDnsChecked[$vm] = $false
    }
    foreach ($vm in @('HV01', 'HV02', 'STORAGE01')) {
        $global:NestedHvDomainTest.joined[$vm] = $false
    }
    $global:NestedHvDomainTest.hyperv.HV01 = $false
    $global:NestedHvDomainTest.hyperv.HV02 = $false
    Invoke-TestOrchestrator
    if (-not $global:NestedHvDomainTest.dnsUpdated -or -not $global:NestedHvDomainTest.transientUsed -or
        $global:NestedHvDomainTest.dnsUpdateCalls -ne 1 -or
        $global:NestedHvDomainTest.dcReadyChecks -lt 2 -or
        $global:NestedHvDomainTest.restarts.Count -ne 10 -or
        @($global:NestedHvDomainTest.joined.Values | Where-Object { -not $_ }).Count -or
        @($global:NestedHvDomainTest.hyperv.Values | Where-Object { -not $_ }).Count) {
        throw 'Initial forest, DNS, domain join or Hyper-V restart sequence was incorrect.'
    }
    $global:NestedHvDomainTest.restarts.Clear()
    $global:NestedHvDomainTest.members.HV02 = $false
    $global:NestedHvDomainTest.configMode = $false
    $global:NestedHvDomainTest.mode = 'existing'
    Invoke-TestOrchestrator
    if ($global:NestedHvDomainTest.restarts.Count -ne 1 -or
        $global:NestedHvDomainTest.restarts[0] -ne 'HV02') {
        throw 'A rerun did not resume the VM that still needed a DNS refresh.'
    }
    $global:NestedHvDomainTest.configMode = $true
    Invoke-TestOrchestrator
    $global:NestedHvDomainTest.legacyConfigUser = 'legacyadmin'
    $global:NestedHvDomainTest.expectedJoinUser = 'CONTOSO\legacyadmin'
    Invoke-TestOrchestrator
    $global:NestedHvDomainTest.expectedJoinUser = 'CONTOSO\adminuser'
    $global:NestedHvDomainTest.legacyConfigUser = ''
    $global:NestedHvDomainTest.legacyConfigFailure = $true
    try {
        & $orchestrator -AgentTimeoutSeconds 60 -DomainTimeoutSeconds 60 | Out-Null
        throw 'A failed legacy username lookup was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*Unable to inspect the existing lab administrator username*') { throw }
    }
    $global:NestedHvDomainTest.legacyConfigFailure = $false
    $global:NestedHvDomainTest.configMode = $false
    foreach ($case in @(
        @{ Mode = 'partial'; Error = '*Set both NESTED_LINUX_IMAGE_URI*' },
        @{ Mode = 'no-opt-in'; Error = '*VXLAN_ALLOW_WILDCARD_EXTERNAL*' }
    )) {
        $global:NestedHvDomainTest.imageMode = $case.Mode
        try {
            & $orchestrator -AgentTimeoutSeconds 60 -DomainTimeoutSeconds 60 | Out-Null
            throw 'Invalid overlay configuration was accepted.'
        } catch {
            if ($_.Exception.Message -notlike $case.Error) { throw }
        }
    }
    $global:NestedHvDomainTest.imageMode = ''
    $previousHypervCalls = $global:NestedHvDomainTest.hypervCalls
    $global:NestedHvDomainTest.failJoin = $true
    try {
        & $orchestrator -AgentTimeoutSeconds 60 -DomainTimeoutSeconds 60 | Out-Null
        throw 'A failed domain join was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*Managed Run Command*failed*') { throw }
    }
    if ($global:NestedHvDomainTest.hypervCalls -ne $previousHypervCalls) {
        throw 'Hyper-V installation continued after a failed domain join.'
    }
    $global:NestedHvDomainTest.failJoin = $false
    $global:NestedHvDomainTest.dnsUpdated = $false
    $global:NestedHvDomainTest.dnsConfigured = $false
    $global:NestedHvDomainTest.failForest = $true
    try {
        & $orchestrator -AgentTimeoutSeconds 60 -DomainTimeoutSeconds 60 | Out-Null
        throw 'A failed forest command was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*Managed Run Command*failed*') { throw }
    }
    if ($global:NestedHvDomainTest.dnsUpdated) { throw 'VNet DNS changed after the forest command failed.' }
    $global:NestedHvDomainTest.configMode = $true
    $global:NestedHvDomainTest.configMissing = $true
    try {
        & $orchestrator -AgentTimeoutSeconds 60 -DomainTimeoutSeconds 60 | Out-Null
        throw 'A missing prompted credential was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*parameter adminPassword is missing or inaccessible*') { throw }
    }
    Write-Output 'Domain and Hyper-V ordering, protected secrets, resume and failure tests passed (mocked Azure).'
} finally {
    Remove-Item Function:\az, Function:\azd, Function:\Get-Content, Function:\Invoke-WebRequest, Function:\Start-Sleep
    Remove-Variable -Name NestedHvDomainTest -Scope Global
    $env:AZURE_ENV_NAME = $previousEnvironment
}
