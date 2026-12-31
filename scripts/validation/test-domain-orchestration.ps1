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
    failSecure = $false
    secureDelays = @{ HV01 = 0; HV02 = 1; JUMPSTOR01 = 0 }
    stuckDns = $false
    jobs = [System.Collections.Generic.List[object]]::new()
    realJobs = $false
    barrier = ''
    hypervCalls = 0
    transientUsed = $false
    runs = @{}
    restarts = [System.Collections.Generic.List[string]]::new()
    members = @{ HV01 = $false; HV02 = $false; JUMPSTOR01 = $false; ROUTER01 = $false }
    memberDnsChecked = @{ HV01 = $false; HV02 = $false; JUMPSTOR01 = $false; ROUTER01 = $false }
    joined = @{ HV01 = $false; HV02 = $false; JUMPSTOR01 = $false }
    joinReady = @{ HV01 = $false; HV02 = $false; JUMPSTOR01 = $false }
    hyperv = @{ HV01 = $false; HV02 = $false }
    usersConfigured = $false
    rdsReady = $true
    pending = @{}
    imageMode = ''
    iscsiHosts = [System.Collections.Generic.List[string]]::new()
    iscsiTargetConfigured = $false
    iscsiDiskConfigured = $false
    isoConfigured = $false
    configMode = $true
    configMissing = $false
    mode = 'create'
    storageName = 'JUMPSTOR01'
    legacyConfigUser = ''
    legacyConfigFailure = $false
    expectedJoinUser = 'CONTOSO\adminuser'
    joinScript = ''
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
            'NESTED_STORAGE_VM_NAME' { return $global:NestedHvDomainTest.storageName }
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
            elseif ($global:NestedHvDomainTest.pending[$name] -eq 'rds') {
                $global:NestedHvDomainTest.rdsReady = $true
                $global:NestedHvDomainTest.pending.Remove($name)
            }
            else { $global:NestedHvDomainTest.members[$name] = $true }
            return
        }
        'network nic' {
            $ip = switch ($name) {
                'nic-DC01' { '10.10.0.10' }
                'nic-router01' { '10.10.1.20' }
                { $_ -in 'nic-JUMPSTOR01', 'nic-STORAGE01' } {
                    if ($name -ne "nic-$($global:NestedHvDomainTest.storageName)") { throw 'Incorrect storage NIC queried.' }
                    '10.10.1.10'
                }
                'nic-HV01' { '10.10.0.11' }
                'nic-HV02' { '10.10.0.12' }
                default { throw "Unexpected network interface: $name" }
            }
            @{ ipConfigurations = @(@{ privateIPAddress = $ip }) }
        }
        'vm show' {
            if ($name -ne $global:NestedHvDomainTest.storageName) { throw 'Incorrect storage VM queried.' }
            @{ storageProfile = @{ dataDisks = @(@{ diskSizeGb = 160 }) } }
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
            $global:NestedHvDomainTest.joinScript = $source
            $tokens = $null
            $parseErrors = $null
            [void][System.Management.Automation.Language.Parser]::ParseInput($source, [ref] $tokens, [ref] $parseErrors)
            if (@($parseErrors).Count) { throw 'Generated domain join wrapper does not parse.' }
            if ($source -notmatch 'NESTED_HV_MEMBER_DNS_READY' -or
                $source.IndexOf('NESTED_HV_MEMBER_DNS_READY') -gt $source.IndexOf('NESTED_HV_DOMAIN_REBOOT')) {
                throw 'Member DNS must be checked inside the domain join command.'
            }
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
        elseif ($source -match 'NESTED_HV_LAB_USERS_READY') {
            if ($vm -ne 'DC01' -or @($request.properties.protectedParameters | Where-Object {
                $_.name -eq 'LabPassword' -and $_.value -eq 'fake-protected-value'
            }).Count -ne 1 -or @($request.properties.parameters | Where-Object name -eq 'LabPassword').Count) {
                throw 'Participant accounts must be created on DC01 with a protected password.'
            }
            $kind = 'lab-users'
        }
        elseif ($source -match 'NESTED_HV_RDS_REBOOT') {
            if ($vm -ne $global:NestedHvDomainTest.storageName) { throw 'RDS must be configured on the storage VM.' }
            $kind = 'rds'
        }
        elseif ($source -match 'NESTED_HV_HYPERV_REBOOT') { $kind = 'hyperv' }
        elseif ($source -match 'NESTED_HV_ISCSI_DISK_READY') {
            $size = @($request.properties.parameters | Where-Object name -eq 'ExpectedSizeGiB')
            if ($vm -ne $global:NestedHvDomainTest.storageName -or $size.Count -ne 1 -or $size[0].value -ne '160') {
                throw 'Storage disk preparation must target JUMPSTOR01 using its attached disk size.'
            }
            $kind = 'iscsi-disk'
        }
        elseif ($source -match 'NESTED_HV_ISCSI_TARGET_IQN=') {
            $ipOne = @($request.properties.parameters | Where-Object name -eq 'InitiatorIp1')
            $ipTwo = @($request.properties.parameters | Where-Object name -eq 'InitiatorIp2')
            if ($vm -ne $global:NestedHvDomainTest.storageName -or $ipOne.Count -ne 1 -or $ipOne[0].value -ne '10.10.0.11' -or
                $ipTwo.Count -ne 1 -or $ipTwo[0].value -ne '10.10.0.12') {
                throw 'The target must be restricted to HV01 and HV02.'
            }
            $kind = 'iscsi-target'
        }
        elseif ($source -match 'NESTED_HV_ISCSI_INITIATOR_READY') {
            $targetIp = @($request.properties.parameters | Where-Object name -eq 'TargetIp')
            $targetIqn = @($request.properties.parameters | Where-Object name -eq 'TargetIqn')
            if ($vm -notin @('HV01', 'HV02') -or $targetIp.Count -ne 1 -or
                $targetIp[0].value -ne '10.10.1.10' -or $targetIqn.Count -ne 1 -or
                $targetIqn[0].value -ne 'iqn.2026-01.local.contoso:hvcluster') {
                throw 'Both hosts must connect to the configured JUMPSTOR01 target.'
            }
            $kind = 'iscsi-initiator'
        }
        elseif ($source -match 'NESTED_HV_ISO_SHARE_READY') {
            $parameters = @{}
            foreach ($item in $request.properties.parameters) { $parameters[$item.name] = $item.value }
            if ($vm -ne $global:NestedHvDomainTest.storageName -or $parameters.DomainUsersAccount -ne 'CONTOSO\Domain Users' -or
                $parameters.HostOneAccount -ne 'CONTOSO\HV01$' -or $parameters.HostTwoAccount -ne 'CONTOSO\HV02$' -or
                $parameters.HostOneIp -ne '10.10.0.11' -or $parameters.HostTwoIp -ne '10.10.0.12' -or
                $parameters.DcIp -ne '10.10.0.10' -or $request.properties.timeoutInSeconds -ne 25200) {
                throw 'ISO setup must run on JUMPSTOR01 for the intended domain and lab peers.'
            }
            $kind = 'iso-share'
        }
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
            if ($entry.vm -ne 'ROUTER01') { throw 'Windows member DNS must not use a separate Run Command.' }
            $global:NestedHvDomainTest.memberDnsChecked[$entry.vm] = $true
            if ($global:NestedHvDomainTest.members[$entry.vm]) { 'NESTED_HV_MEMBER_DNS_READY' }
            else { 'NESTED_HV_MEMBER_DNS_REBOOT' }
        }
        'join' {
            if ($global:NestedHvDomainTest.failJoin) { $failed = $true; break }
            if (-not $global:NestedHvDomainTest.dnsUpdated -or -not $global:NestedHvDomainTest.dnsConfigured -or
                $global:NestedHvDomainTest.dcReadyChecks -lt 2 -or
                -not $global:NestedHvDomainTest.memberDnsChecked.ROUTER01) {
                throw 'Domain join started before DC and router DNS readiness checks.'
            }
            $global:NestedHvDomainTest.memberDnsChecked[$entry.vm] = $true
            if (-not $global:NestedHvDomainTest.members[$entry.vm] -or $global:NestedHvDomainTest.stuckDns) {
                'NESTED_HV_MEMBER_DNS_REBOOT'
            }
            elseif ($global:NestedHvDomainTest.joined[$entry.vm]) {
                if ($global:NestedHvDomainTest.failSecure -or $global:NestedHvDomainTest.secureDelays[$entry.vm] -gt 0) {
                    $global:NestedHvDomainTest.secureDelays[$entry.vm]--
                    'NESTED_HV_DOMAIN_NOT_READY'
                } else {
                    $global:NestedHvDomainTest.joinReady[$entry.vm] = $true
                    'NESTED_HV_DOMAIN_READY'
                }
            }
            else {
                $global:NestedHvDomainTest.pending[$entry.vm] = 'join'
                'NESTED_HV_DOMAIN_REBOOT'
            }
        }
        'hyperv' {
            $global:NestedHvDomainTest.hypervCalls++
            if (@($global:NestedHvDomainTest.joinReady.Values | Where-Object { -not $_ }).Count) {
                throw 'Hyper-V installation started before all Windows secure channels were ready.'
            }
            if ($global:NestedHvDomainTest.hyperv[$entry.vm]) { 'NESTED_HV_HYPERV_READY' }
            else {
                $global:NestedHvDomainTest.pending[$entry.vm] = 'hyperv'
                'NESTED_HV_HYPERV_REBOOT'
            }
        }
        'lab-users' {
            if (@($global:NestedHvDomainTest.joinReady.Values | Where-Object { -not $_ }).Count) {
                throw 'Lab users were configured before domain members were ready.'
            }
            $global:NestedHvDomainTest.usersConfigured = $true
            'NESTED_HV_LAB_USERS_READY'
        }
        'rds' {
            if (-not $global:NestedHvDomainTest.usersConfigured) { throw 'RDS ran before lab users were configured.' }
            if ($global:NestedHvDomainTest.rdsReady) { 'NESTED_HV_RDS_READY' }
            else {
                $global:NestedHvDomainTest.pending[$entry.vm] = 'rds'
                'NESTED_HV_RDS_REBOOT'
            }
        }
        'iscsi-disk' {
            if (-not $global:NestedHvDomainTest.rdsReady) { throw 'Storage setup ran before RDS was ready.' }
            $global:NestedHvDomainTest.iscsiDiskConfigured = $true
            'NESTED_HV_ISCSI_DISK_READY=test-disk-unique-id'
        }
        'iscsi-target' {
            $global:NestedHvDomainTest.iscsiTargetConfigured = $true
            'NESTED_HV_ISCSI_TARGET_IQN=iqn.2026-01.local.contoso:hvcluster'
        }
        'iscsi-initiator' {
            $global:NestedHvDomainTest.iscsiHosts.Add($entry.vm)
            'NESTED_HV_ISCSI_INITIATOR_READY'
        }
        'iso-share' {
            if (-not $global:NestedHvDomainTest.iscsiTargetConfigured -or
                @($global:NestedHvDomainTest.iscsiHosts | Sort-Object -Unique).Count -ne 2) {
                throw 'ISO setup ran before iSCSI setup completed.'
            }
            $global:NestedHvDomainTest.isoConfigured = $true
            'NESTED_HV_ISO_SHARE_READY'
        }
    }
    $state = if ($failed) { 'Failed' } else { 'Succeeded' }
    $content = @{ properties = @{ provisioningState = $state; instanceView = @{
        executionState = $state; exitCode = $(if ($failed) { 1 } else { 0 }); output = $output; error = ''
    } } } | ConvertTo-Json -Depth 6 -Compress
    [pscustomobject]@{ StatusCode = 200; Content = $content }
}
function Start-Sleep { param($Seconds) }
function Start-Job {
    param($ScriptBlock, $ArgumentList)
    if ($global:NestedHvDomainTest.realJobs) {
        $job = Microsoft.PowerShell.Core\Start-Job -ArgumentList $ArgumentList[0], $ArgumentList[1], $global:NestedHvDomainTest.barrier -ScriptBlock {
            param($Worker, $Arguments, $Barrier)
            $global:mockJoined = $false
            function az {
                $global:LASTEXITCODE = 0
                if ($args[0] -eq 'account') { return 'fake-token' }
                if ($args[0] -eq 'vm' -and $args[1] -eq 'restart') { $global:mockJoined = $true; return }
                if ($args[0] -eq 'vm' -and $args[1] -eq 'get-instance-view') {
                    return '{"instanceView":{"vmAgent":{"statuses":[{"code":"ProvisioningState/succeeded"}]}}}'
                }
                throw 'Unexpected Azure command in parallel worker.'
            }
            function Start-Sleep { param($Seconds) }
            function Invoke-WebRequest {
                param($Method, $Uri, $Headers, $ContentType, $Body, [switch] $SkipHttpErrorCheck, $TimeoutSec)
                if ($Method -eq 'Put') {
                    if ($Uri -notmatch '/virtualMachines/([^/]+)/') { throw 'Unexpected worker URI.' }
                    $marker = Join-Path $Barrier ($Matches[1] + '.ready')
                    Set-Content -LiteralPath $marker -Value 'started'
                    $deadline = [datetime]::UtcNow.AddSeconds(30)
                    while (@(Get-ChildItem -LiteralPath $Barrier -Filter '*.ready').Count -lt 3) {
                        if ([datetime]::UtcNow -gt $deadline) { throw 'Domain workers did not overlap.' }
                        Microsoft.PowerShell.Utility\Start-Sleep -Milliseconds 100
                    }
                    return [pscustomobject]@{ StatusCode = 201; Content = '{}' }
                }
                if ($Method -eq 'Delete') { return [pscustomobject]@{ StatusCode = 204; Content = '' } }
                $output = if ($global:mockJoined) { 'NESTED_HV_DOMAIN_READY' } else { 'NESTED_HV_DOMAIN_REBOOT' }
                $content = @{ properties = @{ provisioningState = 'Succeeded'; instanceView = @{
                    executionState = 'Succeeded'; exitCode = 0; output = $output; error = ''
                } } } | ConvertTo-Json -Depth 6 -Compress
                return [pscustomobject]@{ StatusCode = 200; Content = $content }
            }
            & $Worker @Arguments
        }
        $global:NestedHvDomainTest.jobs.Add($job)
        return $job
    }
    $job = [pscustomobject]@{ ScriptBlock = $ScriptBlock; Arguments = $ArgumentList; State = 'Completed' }
    $global:NestedHvDomainTest.jobs.Add($job)
    return $job
}
function Wait-Job {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline)] $Job)
    process {
        if ($global:NestedHvDomainTest.realJobs) { Microsoft.PowerShell.Core\Wait-Job -Job $Job }
        else { $Job }
    }
}
function Receive-Job {
    [CmdletBinding()]
    param($Job)
    if ($global:NestedHvDomainTest.jobs.Count -ne 3) {
        throw 'All domain workers must start before any worker is received.'
    }
    if ($global:NestedHvDomainTest.realJobs) {
        $output = Microsoft.PowerShell.Core\Receive-Job -Job $Job -ErrorAction Stop
        $vm = ($output | Where-Object { $_ -like 'Joining *' } | Select-Object -First 1).Split(' ')[1]
        $global:NestedHvDomainTest.joinReady[$vm] = $true
        return $output
    }
    $jobArguments = $Job.Arguments
    & $Job.ScriptBlock @jobArguments
}
function Remove-Job {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline)] $Job)
    process {
        if ($global:NestedHvDomainTest.realJobs) { Microsoft.PowerShell.Core\Remove-Job -Job $Job }
    }
    end { $global:NestedHvDomainTest.jobs.Clear() }
}

function Invoke-TestOrchestrator {
    & $orchestrator -AgentTimeoutSeconds 60 -DomainTimeoutSeconds 60 | Out-Null
}

try {
    $global:NestedHvDomainTest.dnsUpdated = $true
    foreach ($vm in @('HV01', 'HV02', 'JUMPSTOR01', 'ROUTER01')) {
        $global:NestedHvDomainTest.members[$vm] = $true
    }
    Invoke-TestOrchestrator
    if ($global:NestedHvDomainTest.dnsUpdateCalls -ne 0 -or
        -not $global:NestedHvDomainTest.dnsConfigured -or
        $global:NestedHvDomainTest.dcReadyChecks -lt 2 -or
        $global:NestedHvDomainTest.restarts.Count -ne 6 -or
        @($global:NestedHvDomainTest.joined.Values | Where-Object { -not $_ }).Count -or
        @($global:NestedHvDomainTest.hyperv.Values | Where-Object { -not $_ }).Count -or
        -not $global:NestedHvDomainTest.usersConfigured -or
        -not $global:NestedHvDomainTest.iscsiDiskConfigured -or
        -not $global:NestedHvDomainTest.iscsiTargetConfigured -or
        -not $global:NestedHvDomainTest.isoConfigured -or
        ((@($global:NestedHvDomainTest.iscsiHosts | Sort-Object -Unique) -join ',') -ne 'HV01,HV02')) {
        throw 'Preconfigured VNet DNS and complete iSCSI setup did not preserve the expected orchestration.'
    }
    $global:NestedHvDomainTest.restarts.Clear()
    $global:NestedHvDomainTest.rdsReady = $false
    Invoke-TestOrchestrator
    if (-not $global:NestedHvDomainTest.rdsReady -or
        $global:NestedHvDomainTest.restarts.Count -ne 1 -or
        $global:NestedHvDomainTest.restarts[0] -ne 'JUMPSTOR01') {
        throw 'RDS installation did not restart JUMPSTOR01 and resume.'
    }
    $global:NestedHvDomainTest.storageName = 'STORAGE01'
    try {
        Invoke-TestOrchestrator
        throw 'A legacy storage name was accepted for a new lab.'
    } catch {
        if ($_.Exception.Message -notlike '*storage VM name is invalid*') { throw }
    }
    $global:NestedHvDomainTest.mode = 'existing'
    foreach ($table in @('secureDelays', 'members', 'memberDnsChecked', 'joined', 'joinReady')) {
        $entries = $global:NestedHvDomainTest[$table]
        $entries['STORAGE01'] = $entries['JUMPSTOR01']
    }
    Invoke-TestOrchestrator
    foreach ($table in @('secureDelays', 'members', 'memberDnsChecked', 'joined', 'joinReady')) {
        $global:NestedHvDomainTest[$table].Remove('STORAGE01')
    }
    $global:NestedHvDomainTest.mode = 'create'
    $global:NestedHvDomainTest.storageName = 'JUMPSTOR01'
    & {
        function Get-NetRoute { [pscustomobject]@{ RouteMetric = 1; InterfaceMetric = 1; InterfaceIndex = 2 } }
        function Get-DnsClientServerAddress { [pscustomobject]@{ ServerAddresses = @($script:dnsServer) } }
        function Resolve-DnsName {
            if ($script:failResolve) { throw 'DNS lookup failed.' }
            return 'srv'
        }
        $barrier = Join-Path ([System.IO.Path]::GetTempPath()) ("nested-hv-domain-test-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $barrier | Out-Null
        try {
            $global:NestedHvDomainTest.barrier = $barrier
            $global:NestedHvDomainTest.realJobs = $true
            foreach ($vm in @('HV01', 'HV02', 'JUMPSTOR01')) { $global:NestedHvDomainTest.joinReady[$vm] = $false }
            Invoke-TestOrchestrator
            if (@(Get-ChildItem -LiteralPath $barrier -Filter '*.ready').Count -ne 3 -or
                @($global:NestedHvDomainTest.joinReady.Values | Where-Object { -not $_ }).Count) {
                throw 'Parallel workers did not all start and complete their secure-channel checks.'
            }
        } finally {
            $global:NestedHvDomainTest.realJobs = $false
            Remove-Item -LiteralPath $barrier -Recurse -Force
        }
        function Get-CimInstance {
            param($ClassName)
            if ($ClassName -eq 'Win32_OperatingSystem') { return [pscustomobject]@{ LastBootUpTime = [datetime]::UtcNow } }
            return [pscustomobject]@{ PartOfDomain = $true; Domain = 'contoso.local' }
        }
        function Test-Path { return $false }
        function Test-ComputerSecureChannel { return $true }
        $guest = [scriptblock]::Create($global:NestedHvDomainTest.joinScript)
        $script:dnsServer = '10.10.0.10'
        $script:failResolve = $false
        $guestArgs = @{ DomainName = 'contoso.local'; DcIp = '10.10.0.10'; JoinUser = 'CONTOSO\adminuser'; JoinPassword = 'fake-protected-value' }
        if ((& $guest @guestArgs) -cne 'NESTED_HV_DOMAIN_READY') { throw 'Combined guest command did not verify a ready member.' }
        $script:dnsServer = '168.63.129.16'
        if ((& $guest @guestArgs) -cne 'NESTED_HV_MEMBER_DNS_REBOOT') { throw 'Combined guest command did not request a DNS refresh.' }
        $script:dnsServer = '10.10.0.10'
        $script:failResolve = $true
        try {
            & $guest @guestArgs | Out-Null
            throw 'A failed member DNS lookup was accepted.'
        } catch {
            if ($_.Exception.Message -notlike '*DNS lookup failed*') { throw }
        }
    }
    $global:NestedHvDomainTest.dnsUpdated = $false
    $global:NestedHvDomainTest.dnsConfigured = $false
    $global:NestedHvDomainTest.forestReady = $false
    $global:NestedHvDomainTest.dcReadyChecks = 0
    $global:NestedHvDomainTest.restarts.Clear()
    foreach ($vm in @('HV01', 'HV02', 'JUMPSTOR01', 'ROUTER01')) {
        $global:NestedHvDomainTest.members[$vm] = $false
        $global:NestedHvDomainTest.memberDnsChecked[$vm] = $false
    }
    foreach ($vm in @('HV01', 'HV02', 'JUMPSTOR01')) {
        $global:NestedHvDomainTest.joined[$vm] = $false
        $global:NestedHvDomainTest.joinReady[$vm] = $false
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
    $global:NestedHvDomainTest.failSecure = $true
    try {
        & $orchestrator -AgentTimeoutSeconds 60 -DomainTimeoutSeconds 60 | Out-Null
        throw 'A secure channel that never became ready was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*secure channel*did not become ready*') { throw }
    }
    if ($global:NestedHvDomainTest.hypervCalls -ne $previousHypervCalls) {
        throw 'Hyper-V installation continued without a ready secure channel.'
    }
    $global:NestedHvDomainTest.failSecure = $false
    $global:NestedHvDomainTest.stuckDns = $true
    try {
        & $orchestrator -AgentTimeoutSeconds 60 -DomainTimeoutSeconds 60 | Out-Null
        throw 'A persistent member DNS mismatch was accepted.'
    } catch {
        if ($_.Exception.Message -notlike '*DNS verification failed*after a restart*') { throw }
    }
    if ($global:NestedHvDomainTest.hypervCalls -ne $previousHypervCalls) {
        throw 'Hyper-V installation continued after a member DNS failure.'
    }
    $global:NestedHvDomainTest.stuckDns = $false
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
    Write-Output 'Domain, Hyper-V and iSCSI ordering, protected secrets, resume and failure tests passed (mocked Azure).'
} finally {
    Remove-Item Function:\az, Function:\azd, Function:\Get-Content, Function:\Invoke-WebRequest, Function:\Start-Sleep,
        Function:\Start-Job, Function:\Wait-Job, Function:\Receive-Job, Function:\Remove-Job
    Remove-Variable -Name NestedHvDomainTest -Scope Global
    $env:AZURE_ENV_NAME = $previousEnvironment
}
