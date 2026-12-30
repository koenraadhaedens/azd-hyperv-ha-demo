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
$password = Get-AzdParameter -Name 'ADMIN_PASSWORD' -ParameterName 'adminPassword'
$resourceGroup = "rg-$environment"
$managedCommand = Join-Path $PSScriptRoot 'invoke-managed-command.ps1'
$domainScripts = Join-Path $PSScriptRoot '..\domain'

function Invoke-AzJson {
    param([string[]] $Arguments)
    $result = & az @Arguments --subscription $subscription --output json
    if ($LASTEXITCODE -ne 0) { throw "Azure CLI failed while configuring $resourceGroup." }
    return ($result | ConvertFrom-Json)
}
function Wait-VmAgent {
    param([string] $VmName)
    $deadline = [DateTime]::UtcNow.AddSeconds($AgentTimeoutSeconds)
    do {
        $view = Invoke-AzJson -Arguments @('vm', 'get-instance-view', '--resource-group', $resourceGroup, '--name', $VmName)
        if (@($view.instanceView.vmAgent.statuses | Where-Object code -eq 'ProvisioningState/succeeded').Count) { return }
        Start-Sleep -Seconds 15
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Azure VM agent on $VmName did not become ready within $AgentTimeoutSeconds seconds."
}
function Invoke-LabVmRestart {
    param([string] $VmName)
    Write-Output "Restarting $VmName."
    & az vm restart --subscription $subscription --resource-group $resourceGroup --name $VmName --output none
    if ($LASTEXITCODE -ne 0) { throw "Azure failed to restart $VmName." }
    Wait-VmAgent -VmName $VmName
}
function Invoke-Guest {
    param(
        [string] $VmName,
        [string] $Script,
        [hashtable] $Parameters = @{},
        [hashtable] $ProtectedParameters = @{},
        [int] $TimeoutSeconds = 600
    )
    & $managedCommand -SubscriptionId $subscription -ResourceGroup $resourceGroup -Location $location `
        -VmName $VmName -Script $Script -Parameters $Parameters -ProtectedParameters $ProtectedParameters `
        -TimeoutSeconds $TimeoutSeconds
}
function Test-Marker {
    param([string] $Output, [string] $Marker)
    return $Marker -cin @($Output -split '\r?\n')
}

$dcNic = Invoke-AzJson -Arguments @('network', 'nic', 'show', '--resource-group', $resourceGroup, '--name', 'nic-DC01')
$routerNic = Invoke-AzJson -Arguments @('network', 'nic', 'show', '--resource-group', $resourceGroup, '--name', 'nic-router01')
$dcIp = $dcNic.ipConfigurations[0].privateIPAddress
$routerIp = $routerNic.ipConfigurations[0].privateIPAddress
if (-not [System.Net.IPAddress]::TryParse($dcIp, [ref] $null) -or
    -not [System.Net.IPAddress]::TryParse($routerIp, [ref] $null)) {
    throw 'DC01 or ROUTER01 has no valid private IP address.'
}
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
foreach ($vm in @('HV01', 'HV02', 'STORAGE01', 'ROUTER01')) {
    Write-Output "Checking DNS on $vm."
    $scriptName = if ($vm -eq 'ROUTER01') { 'check-router-dns.sh' } else { 'check-member-dns.ps1' }
    $script = Get-Content -LiteralPath (Join-Path $domainScripts $scriptName) -Raw
    if ($vm -eq 'ROUTER01') { $script = $script.Replace("`r`n", "`n") }
    Wait-VmAgent -VmName $vm
    $output = Invoke-Guest -VmName $vm -Script $script -Parameters @{ DomainName = $DomainName; DcIp = $dcIp }
    if (Test-Marker -Output $output -Marker 'NESTED_HV_MEMBER_DNS_REBOOT') {
        Invoke-LabVmRestart -VmName $vm
        $output = Invoke-Guest -VmName $vm -Script $script -Parameters @{ DomainName = $DomainName; DcIp = $dcIp }
    }
    if (-not (Test-Marker -Output $output -Marker 'NESTED_HV_MEMBER_DNS_READY')) {
        throw "DNS verification failed on $vm; inspect its DNS client configuration."
    }
}

$joinSource = Get-Content -LiteralPath (Join-Path $domainScripts 'join-domain.ps1') -Raw
$joinScript = @'
param([string]$DomainName,[string]$DcIp,[string]$JoinUser,[string]$JoinPassword)
$ErrorActionPreference = 'Stop'
$securePassword = ConvertTo-SecureString -String $JoinPassword -AsPlainText -Force
$JoinPassword = $null
$credential = [pscredential]::new($JoinUser, $securePassword)
& {
'@ + "`n" + $joinSource + "`n" + @'
} -DomainName $DomainName -DcIp $DcIp -Credential $credential
'@
$joinUser = '{0}\{1}' -f $NetbiosName, (Get-LabJoinUser)
$joinPassword = Get-AzdParameter -Name 'ADMIN_PASSWORD' -ParameterName 'adminPassword'
try {
    foreach ($vm in @('HV01', 'HV02', 'STORAGE01')) {
        Write-Output "Joining $vm to $DomainName."
        $joined = $false
        for ($attempt = 0; $attempt -lt 6; $attempt++) {
            Wait-VmAgent -VmName $vm
            $output = Invoke-Guest -VmName $vm -Script $joinScript `
                -Parameters @{ DomainName = $DomainName; DcIp = $dcIp; JoinUser = $joinUser } `
                -ProtectedParameters @{ JoinPassword = $joinPassword } -TimeoutSeconds 900
            if (Test-Marker -Output $output -Marker 'NESTED_HV_DOMAIN_READY') { $joined = $true; break }
            if (Test-Marker -Output $output -Marker 'NESTED_HV_DOMAIN_REBOOT') {
                Invoke-LabVmRestart -VmName $vm
            } elseif (Test-Marker -Output $output -Marker 'NESTED_HV_DOMAIN_NOT_READY') {
                Start-Sleep -Seconds 15
            } else {
                throw "Domain join on $vm returned an unexpected result."
            }
        }
        if (-not $joined) { throw "Domain join or secure channel on $vm did not become ready." }
    }
} finally {
    $joinPassword = $null
}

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
if ($presentImageSettings.Count -eq 2) {
    & (Join-Path $PSScriptRoot 'configure-overlay.ps1') `
        -SubscriptionId $subscription -ResourceGroup $resourceGroup -Location $location `
        -ImageUri $overlayImageUri -ImageSha512 $overlayImageSha512 `
        -ImageFormat $overlayImageFormat -AllowWildcardExternal
}
Write-Output 'Domain joins and Hyper-V setup completed. Storage, Failover Clustering and cluster creation are manual exercises.'
