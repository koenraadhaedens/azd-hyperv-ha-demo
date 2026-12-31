[CmdletBinding()]
param(
    [string] $DomainName = 'contoso.local',
    [string] $NetbiosName = 'CONTOSO',
    [int] $AgentTimeoutSeconds = 900,
    [int] $DomainTimeoutSeconds = 1800
)

$ErrorActionPreference = 'Stop'
foreach ($tool in @('az', 'azd')) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "$tool is required." }
}
$environment = $env:AZURE_ENV_NAME
if ([string]::IsNullOrWhiteSpace($environment)) {
    $list = & azd env list --output json
    if ($LASTEXITCODE -ne 0) { throw 'Unable to list azd environments.' }
    $selected = @($list | ConvertFrom-Json | Where-Object IsDefault)
    if ($selected.Count -ne 1) { throw 'Select exactly one default azd environment.' }
    $environment = $selected[0].Name
}
function Get-AzdSetting {
    param([string] $Name)
    $value = & azd env get-value $Name --environment $environment
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($value)) {
        throw "The azd setting $Name is missing."
    }
    return $value
}
$settingNames = @(& azd env get-values --environment $environment | ForEach-Object {
    if ($_ -match '^([A-Z_][A-Z0-9_]*)=') { $Matches[1] }
})
if ($LASTEXITCODE -ne 0) { throw 'Unable to read azd environment settings.' }
function Get-AzdParameter {
    param([string] $Name, [string] $ParameterName)
    if ($Name -in $settingNames) { return Get-AzdSetting -Name $Name }
    $json = & azd env config get "infra.parameters.$ParameterName" --environment $environment
    if ($LASTEXITCODE -ne 0) { throw "The azd parameter $ParameterName is missing or inaccessible." }
    $value = $json | ConvertFrom-Json
    if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) {
        throw "The azd parameter $ParameterName must be a nonempty string."
    }
    return $value
}
function Get-LabJoinUser {
    if ((Get-AzdSetting -Name 'NESTED_VNET_MODE') -ne 'existing') { return 'adminuser' }
    if ('WINDOWS_ADMIN_USER' -in $settingNames) { return Get-AzdSetting -Name 'WINDOWS_ADMIN_USER' }
    $json = & azd env config get 'infra.parameters.windowsAdminUser' --environment $environment 2>&1
    $exitCode = $LASTEXITCODE
    $value = "$json" | ConvertFrom-Json
    if ($exitCode -ne 0) {
        if ($value.error -eq "no value at path 'infra.parameters.windowsAdminUser': config key not found") {
            return 'adminuser'
        }
        throw 'Unable to inspect the existing lab administrator username.'
    }
    if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) {
        throw 'The existing lab administrator username must be a nonempty string.'
    }
    return $value
}
$imageSettings = @('NESTED_LINUX_IMAGE_URI', 'NESTED_LINUX_IMAGE_SHA512')
$presentImageSettings = @($imageSettings | Where-Object { $_ -in $settingNames })
if ($presentImageSettings.Count -eq 1) {
    throw 'Set both NESTED_LINUX_IMAGE_URI and NESTED_LINUX_IMAGE_SHA512 to enable the overlay proof.'
}
if ($presentImageSettings.Count -eq 2) {
    if ('VXLAN_ALLOW_WILDCARD_EXTERNAL' -notin $settingNames -or
        (Get-AzdSetting -Name 'VXLAN_ALLOW_WILDCARD_EXTERNAL') -cne 'true') {
        throw 'Set VXLAN_ALLOW_WILDCARD_EXTERNAL to true only after reviewing the wildcard WinNAT risk.'
    }
    $overlayImageUri = Get-AzdSetting -Name 'NESTED_LINUX_IMAGE_URI'
    $overlayImageSha512 = Get-AzdSetting -Name 'NESTED_LINUX_IMAGE_SHA512'
    $overlayImageFormat = if ('NESTED_LINUX_IMAGE_FORMAT' -in $settingNames) {
        Get-AzdSetting -Name 'NESTED_LINUX_IMAGE_FORMAT'
    } else { 'tar.xz' }
    $parsedImageUri = $null
    if (-not [uri]::TryCreate($overlayImageUri, [UriKind]::Absolute, [ref] $parsedImageUri) -or
        $parsedImageUri.Scheme -ne 'https' -or $parsedImageUri.UserInfo -or $parsedImageUri.Fragment -or
        $overlayImageSha512 -notmatch '^[a-fA-F0-9]{128}$' -or $overlayImageFormat -notin @('raw', 'tar.xz')) {
        throw 'The overlay image URI, SHA-512 digest or format is invalid.'
    }
}
if ('DOMAIN_NAME' -in $settingNames) { $DomainName = Get-AzdSetting -Name 'DOMAIN_NAME' }
if ('DOMAIN_NETBIOS' -in $settingNames) { $NetbiosName = Get-AzdSetting -Name 'DOMAIN_NETBIOS' }
if ($DomainName -notmatch '^(?=.{1,253}$)([a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$' -or
    $NetbiosName -notmatch '^[a-zA-Z0-9][a-zA-Z0-9-]{0,14}$') {
    throw 'DOMAIN_NAME or DOMAIN_NETBIOS is invalid.'
}
if ($AgentTimeoutSeconds -lt 60 -or $DomainTimeoutSeconds -lt 60) { throw 'Timeouts must be at least 60 seconds.' }
$subscription = Get-AzdSetting -Name 'AZURE_SUBSCRIPTION_ID'
$location = Get-AzdSetting -Name 'AZURE_LOCATION'
$storageHost = Get-AzdSetting -Name 'NESTED_STORAGE_VM_NAME'
if ($storageHost -cnotin @('JUMPSTOR01', 'STORAGE01') -or
    ((Get-AzdSetting -Name 'NESTED_VNET_MODE') -eq 'create' -and $storageHost -cne 'JUMPSTOR01')) {
    throw 'The verified storage VM name is invalid for this deployment; rerun preprovision.'
}
$password = Get-AzdParameter -Name 'ADMIN_PASSWORD' -ParameterName 'adminPassword'
$resourceGroup = "rg-$environment"
$managedCommand = Join-Path $PSScriptRoot 'invoke-managed-command.ps1'
$domainScripts = Join-Path $PSScriptRoot '..\domain'
$storageScripts = Join-Path $PSScriptRoot '..\storage'

. (Join-Path $PSScriptRoot 'domain-vm-helpers.ps1')

$dcNic = Invoke-AzJson -Arguments @('network', 'nic', 'show', '--resource-group', $resourceGroup, '--name', 'nic-DC01')
$routerNic = Invoke-AzJson -Arguments @('network', 'nic', 'show', '--resource-group', $resourceGroup, '--name', 'nic-router01')
$storageNic = Invoke-AzJson -Arguments @('network', 'nic', 'show', '--resource-group', $resourceGroup, '--name', "nic-$storageHost")
$hostOneNic = Invoke-AzJson -Arguments @('network', 'nic', 'show', '--resource-group', $resourceGroup, '--name', 'nic-HV01')
$hostTwoNic = Invoke-AzJson -Arguments @('network', 'nic', 'show', '--resource-group', $resourceGroup, '--name', 'nic-HV02')
$dcIp = $dcNic.ipConfigurations[0].privateIPAddress
$routerIp = $routerNic.ipConfigurations[0].privateIPAddress
$storageIp = $storageNic.ipConfigurations[0].privateIPAddress
$hostOneIp = $hostOneNic.ipConfigurations[0].privateIPAddress
$hostTwoIp = $hostTwoNic.ipConfigurations[0].privateIPAddress
if (-not [System.Net.IPAddress]::TryParse($dcIp, [ref] $null) -or
    -not [System.Net.IPAddress]::TryParse($routerIp, [ref] $null) -or
    -not [System.Net.IPAddress]::TryParse($storageIp, [ref] $null) -or
    -not [System.Net.IPAddress]::TryParse($hostOneIp, [ref] $null) -or
    -not [System.Net.IPAddress]::TryParse($hostTwoIp, [ref] $null)) {
    throw 'A required lab VM has no valid private IP address.'
}
$storageVm = Invoke-AzJson -Arguments @('vm', 'show', '--resource-group', $resourceGroup, '--name', $storageHost)
$storageDataDisks = @($storageVm.storageProfile.dataDisks)
if ($storageDataDisks.Count -ne 1 -or $storageDataDisks[0].diskSizeGb -lt 1) {
    throw "$storageHost must have exactly one attached data disk before iSCSI setup."
}
$storageDataDiskGiB = [int] $storageDataDisks[0].diskSizeGb
$management = Invoke-AzJson -Arguments @('network', 'vnet', 'subnet', 'show', '--resource-group', $resourceGroup, '--vnet-name', 'vnet-lab', '--name', 'management')
$infrastructure = Invoke-AzJson -Arguments @('network', 'vnet', 'subnet', 'show', '--resource-group', $resourceGroup, '--vnet-name', 'vnet-lab', '--name', 'infrastructure')
$reverseNetworks = @($management.addressPrefix, $infrastructure.addressPrefix)
if (@($reverseNetworks | Where-Object { $_ -notmatch '^\d{1,3}(\.\d{1,3}){3}/24$' }).Count) {
    throw 'Automated reverse DNS currently requires /24 management and infrastructure subnets.'
}

Write-Output "Preparing DC01 for $DomainName."
$forestScript = Get-Content -LiteralPath (Join-Path $domainScripts 'provision-forest.ps1') -Raw
$forestReady = $false
for ($attempt = 0; $attempt -lt 4; $attempt++) {
    Wait-VmAgent -VmName 'DC01'
    $output = Invoke-Guest -VmName 'DC01' -Script $forestScript `
        -Parameters @{ DomainName = $DomainName; NetbiosName = $NetbiosName } `
        -ProtectedParameters @{ SafeModePassword = $password } -TimeoutSeconds 1800
    if (Test-Marker -Output $output -Marker 'NESTED_HV_FOREST_READY') { $forestReady = $true; break }
    if (-not (Test-Marker -Output $output -Marker 'NESTED_HV_FOREST_REBOOT')) {
        throw 'DC01 forest setup returned an unexpected result.'
    }
    Invoke-LabVmRestart -VmName 'DC01'
}
$password = $null
if (-not $forestReady) { throw 'DC01 did not complete forest promotion after repeated restarts.' }

$readyScript = Get-Content -LiteralPath (Join-Path $domainScripts 'check-dc-ready.ps1') -Raw
$deadline = [DateTime]::UtcNow.AddSeconds($DomainTimeoutSeconds)
$dcReady = $false
do {
    $output = Invoke-Guest -VmName 'DC01' -Script $readyScript `
        -Parameters @{ DomainName = $DomainName; NetbiosName = $NetbiosName }
    if (Test-Marker -Output $output -Marker 'NESTED_HV_DC_READY') { $dcReady = $true; break }
    if (-not (Test-Marker -Output $output -Marker 'NESTED_HV_DC_NOT_READY')) {
        throw 'DC01 readiness check returned an unexpected result.'
    }
    Start-Sleep -Seconds 15
} while ([DateTime]::UtcNow -lt $deadline)
if (-not $dcReady) { throw "AD DS and DNS did not become ready within $DomainTimeoutSeconds seconds." }

$dnsSource = Get-Content -LiteralPath (Join-Path $domainScripts 'configure-dns.ps1') -Raw
$dnsScript = 'param([string]$DomainName,[string]$DcIp,[string]$RouterIp,[string]$Networks)' + "`n& {`n" +
    $dnsSource + "`n} -DomainName `$DomainName -DcIp `$DcIp -RouterIp `$RouterIp -ReverseNetworks (`$Networks -split ',')`n" +
    "Write-Output 'NESTED_HV_DC_DNS_CONFIGURED'"
$output = Invoke-Guest -VmName 'DC01' -Script $dnsScript -Parameters @{
    DomainName = $DomainName; DcIp = $dcIp; RouterIp = $routerIp; Networks = ($reverseNetworks -join ',')
}
if (-not (Test-Marker -Output $output -Marker 'NESTED_HV_DC_DNS_CONFIGURED')) {
    throw 'DC01 DNS configuration did not complete.'
}

$vnet = Invoke-AzJson -Arguments @('network', 'vnet', 'show', '--resource-group', $resourceGroup, '--name', 'vnet-lab')
$servers = @($vnet.dhcpOptions.dnsServers | Where-Object { $_ })
if ($servers.Count -ne 1 -or $servers[0] -ne $dcIp) {
    Write-Output 'Setting VNet DNS to DC01.'
    & az network vnet update --subscription $subscription --resource-group $resourceGroup --name 'vnet-lab' `
        --dns-servers $dcIp --output none
    if ($LASTEXITCODE -ne 0) { throw 'Failed to configure VNet DNS.' }
}
$vnet = Invoke-AzJson -Arguments @('network', 'vnet', 'show', '--resource-group', $resourceGroup, '--name', 'vnet-lab')
$servers = @($vnet.dhcpOptions.dnsServers | Where-Object { $_ })
if ($servers.Count -ne 1 -or $servers[0] -ne $dcIp) { throw 'VNet DNS verification failed.' }

Wait-VmAgent -VmName 'ROUTER01'
$routerSetup = (Get-Content -LiteralPath (Join-Path $domainScripts 'configure-router-dns.sh') -Raw).Replace("`r`n", "`n")
$output = Invoke-Guest -VmName 'ROUTER01' -Script $routerSetup -Parameters @{ DomainName = $DomainName; DcIp = $dcIp }
if (-not (Test-Marker -Output $output -Marker 'NESTED_HV_ROUTER_DNS_CONFIGURED')) {
    throw 'Router DNS configuration did not complete.'
}
Write-Output 'Checking DNS on ROUTER01.'
$script = (Get-Content -LiteralPath (Join-Path $domainScripts 'check-router-dns.sh') -Raw).Replace("`r`n", "`n")
Wait-VmAgent -VmName 'ROUTER01'
$output = Invoke-Guest -VmName 'ROUTER01' -Script $script -Parameters @{ DomainName = $DomainName; DcIp = $dcIp }
if (Test-Marker -Output $output -Marker 'NESTED_HV_MEMBER_DNS_REBOOT') {
    Invoke-LabVmRestart -VmName 'ROUTER01'
    $output = Invoke-Guest -VmName 'ROUTER01' -Script $script -Parameters @{ DomainName = $DomainName; DcIp = $dcIp }
}
if (-not (Test-Marker -Output $output -Marker 'NESTED_HV_MEMBER_DNS_READY')) {
    throw 'DNS verification failed on ROUTER01; inspect its DNS client configuration.'
}

$memberDnsSource = Get-Content -LiteralPath (Join-Path $domainScripts 'check-member-dns.ps1') -Raw
$joinSource = Get-Content -LiteralPath (Join-Path $domainScripts 'join-domain.ps1') -Raw
$joinScript = @'
param([string]$DomainName,[string]$DcIp,[string]$JoinUser,[string]$JoinPassword)
$ErrorActionPreference = 'Stop'
$dnsResult = & {
'@ + "`n" + $memberDnsSource + "`n" + @'
} -DomainName $DomainName -DcIp $DcIp
if ($dnsResult -ccontains 'NESTED_HV_MEMBER_DNS_REBOOT') {
    Write-Output 'NESTED_HV_MEMBER_DNS_REBOOT'
    return
}
if ($dnsResult -cnotcontains 'NESTED_HV_MEMBER_DNS_READY') {
    throw 'Member DNS verification returned an unexpected result.'
}
$securePassword = ConvertTo-SecureString -String $JoinPassword -AsPlainText -Force
$JoinPassword = $null
$credential = [pscredential]::new($JoinUser, $securePassword)
& {
'@ + "`n" + $joinSource + "`n" + @'
} -DomainName $DomainName -DcIp $DcIp -Credential $credential
'@
$joinUser = '{0}\{1}' -f $NetbiosName, (Get-LabJoinUser)
$joinPassword = Get-AzdParameter -Name 'ADMIN_PASSWORD' -ParameterName 'adminPassword'
$jobs = @()
try {
    foreach ($vm in @('HV01', 'HV02', $storageHost)) {
        $arguments = @{
            VmName = $vm; Subscription = $subscription; ResourceGroup = $resourceGroup; Location = $location
            DomainName = $DomainName; DcIp = $dcIp; JoinUser = $joinUser; JoinPassword = $joinPassword
            JoinScript = $joinScript; AgentTimeoutSeconds = $AgentTimeoutSeconds
        }
        $job = Start-Job -ScriptBlock {
            param($Worker, $Arguments)
            & $Worker @Arguments
        } -ArgumentList (Join-Path $PSScriptRoot 'join-domain-member.ps1'), $arguments
        $jobs += @{ VmName = $vm; Job = $job }
    }
    $jobs.Job | Wait-Job | Out-Null
    $failures = @()
    foreach ($entry in $jobs) {
        try {
            Receive-Job -Job $entry.Job -ErrorAction Stop
            if ($entry.Job.State -ne 'Completed') { throw "Worker ended in state $($entry.Job.State)." }
        }
        catch { $failures += "$($entry.VmName): $($_.Exception.Message)" }
    }
    if ($failures.Count) { throw "Domain joins failed: $($failures -join '; ')" }
} finally {
    if ($jobs.Count) {
        $jobs.Job | Wait-Job | Out-Null
        $jobs.Job | Remove-Job
    }
    $arguments = $null
    $joinPassword = $null
}

$usersScript = Get-Content -LiteralPath (Join-Path $domainScripts 'configure-lab-users.ps1') -Raw
$labPassword = Get-AzdParameter -Name 'ADMIN_PASSWORD' -ParameterName 'adminPassword'
try {
    $output = Invoke-Guest -VmName 'DC01' -Script $usersScript `
        -ProtectedParameters @{ LabPassword = $labPassword }
} finally {
    $labPassword = $null
}
if (-not (Test-Marker -Output $output -Marker 'NESTED_HV_LAB_USERS_READY')) {
    throw 'Lab participant account configuration did not complete.'
}

$rdsScript = Get-Content -LiteralPath (Join-Path $storageScripts 'configure-rds.ps1') -Raw
$rdsReady = $false
for ($attempt = 0; $attempt -lt 4; $attempt++) {
    Wait-VmAgent -VmName $storageHost
    $output = Invoke-Guest -VmName $storageHost -Script $rdsScript -TimeoutSeconds 1800
    if (Test-Marker -Output $output -Marker 'NESTED_HV_RDS_READY') { $rdsReady = $true; break }
    if (-not (Test-Marker -Output $output -Marker 'NESTED_HV_RDS_REBOOT')) {
        throw "$storageHost RDS setup returned an unexpected result."
    }
    Invoke-LabVmRestart -VmName $storageHost
}
if (-not $rdsReady) { throw "$storageHost RDS setup did not complete after repeated restarts." }

$hypervScript = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\hyperv\install-hyperv.ps1') -Raw
foreach ($vm in @('HV01', 'HV02')) {
    Write-Output "Installing Hyper-V on $vm."
    $ready = $false
    for ($attempt = 0; $attempt -lt 4; $attempt++) {
        Wait-VmAgent -VmName $vm
        $output = Invoke-Guest -VmName $vm -Script $hypervScript -TimeoutSeconds 1800
        if (Test-Marker -Output $output -Marker 'NESTED_HV_HYPERV_READY') { $ready = $true; break }
        if (-not (Test-Marker -Output $output -Marker 'NESTED_HV_HYPERV_REBOOT')) {
            throw "Hyper-V installation on $vm returned an unexpected result."
        }
        Invoke-LabVmRestart -VmName $vm
    }
    if (-not $ready) { throw "Hyper-V on $vm did not become ready after repeated restarts." }
}
$diskSetupScript = Get-Content -LiteralPath (Join-Path $storageScripts 'configure-storage-disk.ps1') -Raw
$output = Invoke-Guest -VmName $storageHost -Script $diskSetupScript `
    -Parameters @{ ExpectedSizeGiB = $storageDataDiskGiB } -TimeoutSeconds 1800
if (@($output -split '\r?\n' | Where-Object { $_ -match '^NESTED_HV_ISCSI_DISK_READY=' }).Count -ne 1) {
    throw "$storageHost data disk preparation did not return its readiness marker."
}
$targetScript = Get-Content -LiteralPath (Join-Path $storageScripts 'configure-iscsi-target.ps1') -Raw
$targetIqn = $null
for ($attempt = 0; $attempt -lt 4; $attempt++) {
    Wait-VmAgent -VmName $storageHost
    $targetOutput = Invoke-Guest -VmName $storageHost -Script $targetScript -Parameters @{
        InitiatorIp1 = $hostOneIp
        InitiatorIp2 = $hostTwoIp
    } -TimeoutSeconds 1800
    $targetIqnLines = @($targetOutput -split '\r?\n' | Where-Object { $_ -match '^NESTED_HV_ISCSI_TARGET_IQN=iqn\.' })
    if ($targetIqnLines.Count -eq 1) {
        $targetIqn = $targetIqnLines[0].Substring('NESTED_HV_ISCSI_TARGET_IQN='.Length)
        break
    }
    if (-not (Test-Marker -Output $targetOutput -Marker 'NESTED_HV_ISCSI_TARGET_REBOOT')) {
        throw "$storageHost iSCSI target configuration returned an unexpected result."
    }
    Invoke-LabVmRestart -VmName $storageHost
}
if ([string]::IsNullOrWhiteSpace($targetIqn)) {
    throw "$storageHost iSCSI target setup did not complete after repeated restarts."
}
$initiatorScript = Get-Content -LiteralPath (Join-Path $storageScripts 'configure-iscsi-initiator.ps1') -Raw
foreach ($vm in @('HV01', 'HV02')) {
    $output = Invoke-Guest -VmName $vm -Script $initiatorScript -Parameters @{
        TargetIp = $storageIp
        TargetIqn = $targetIqn
    } -TimeoutSeconds 600
    if (-not (Test-Marker -Output $output -Marker 'NESTED_HV_ISCSI_INITIATOR_READY')) {
        throw "iSCSI initiator setup did not complete on $vm."
    }
}
$isoShareScript = Get-Content -LiteralPath (Join-Path $storageScripts 'configure-iso-share.ps1') -Raw
$isoOutput = Invoke-Guest -VmName $storageHost -Script $isoShareScript -Parameters @{
    DomainUsersAccount = "$NetbiosName\Domain Users"
    HostOneAccount = "$NetbiosName\HV01`$"
    HostTwoAccount = "$NetbiosName\HV02`$"
    HostOneIp = $hostOneIp
    HostTwoIp = $hostTwoIp
    DcIp = $dcIp
} -TimeoutSeconds 25200
if (-not (Test-Marker -Output $isoOutput -Marker 'NESTED_HV_ISO_SHARE_READY')) {
    throw "$storageHost ISO share and downloads did not complete."
}
if ($presentImageSettings.Count -eq 2) {
    $overlayPassword = Get-AzdParameter -Name 'ADMIN_PASSWORD' -ParameterName 'adminPassword'
    try {
        & (Join-Path $PSScriptRoot 'configure-overlay.ps1') `
            -SubscriptionId $subscription -ResourceGroup $resourceGroup -Location $location `
            -ImageUri $overlayImageUri -ImageSha512 $overlayImageSha512 `
            -ImageFormat $overlayImageFormat -AdminPassword $overlayPassword -AllowWildcardExternal
    } finally {
        $overlayPassword = $null
    }
}
Write-Output 'Domain, Hyper-V and iSCSI setup completed. Failover Clustering, shared-LUN initialization and cluster creation remain manual exercises.'
