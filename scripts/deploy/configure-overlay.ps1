[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'SubscriptionId', Justification = 'Used by nested Azure helper functions.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Location', Justification = 'Used by the nested managed command helper.')]
param(
    [Parameter(Mandatory)] [string] $SubscriptionId,
    [Parameter(Mandatory)] [string] $ResourceGroup,
    [Parameter(Mandatory)] [string] $Location,
    [Parameter(Mandatory)] [uri] $ImageUri,
    [Parameter(Mandatory)] [string] $ImageSha512,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string] $AdminPassword,
    [ValidateSet('raw', 'tar.xz')] [string] $ImageFormat = 'tar.xz',
    [switch] $AllowWildcardExternal
)
$ErrorActionPreference = 'Stop'
if (-not $AllowWildcardExternal) {
    throw 'VXLAN requires explicit opt-in to the experimental wildcard WinNAT mapping.'
}
if ($ImageUri.Scheme -ne 'https' -or $ImageUri.UserInfo -or $ImageUri.Fragment -or
    $ImageSha512 -notmatch '^[a-fA-F0-9]{128}$') {
    throw 'Provide an HTTPS Linux image URI and its trusted SHA-512 digest.'
}
if (-not (Get-Command python -ErrorAction SilentlyContinue)) { throw 'Python is required to build the NoCloud seeds.' }
& python -c 'import pycdlib, passlib' 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Python cannot import the seed dependencies; install scripts\networking\requirements.txt.' }

$networking = Join-Path $PSScriptRoot '..\networking'
$managedCommand = Join-Path $PSScriptRoot 'invoke-managed-command.ps1'
function Invoke-AzJson {
    param([string[]] $Arguments)
    $output = & az @Arguments --subscription $SubscriptionId --output json
    if ($LASTEXITCODE -ne 0) { throw 'Azure CLI failed while checking the overlay prerequisites.' }
    return ($output | ConvertFrom-Json)
}
function Invoke-ProofCommand {
    param(
        [string] $VmName,
        [string] $Script,
        [string] $Marker,
        [hashtable] $Parameters = @{},
        [hashtable] $ProtectedParameters = @{},
        [int] $TimeoutSeconds = 600
    )
    $result = & $managedCommand -SubscriptionId $SubscriptionId -ResourceGroup $ResourceGroup `
        -Location $Location -VmName $VmName -Script $Script -Parameters $Parameters `
        -ProtectedParameters $ProtectedParameters -TimeoutSeconds $TimeoutSeconds
    if ($Marker -cnotin @($result -split '\r?\n')) {
        throw "The overlay step on $VmName did not return its expected success marker."
    }
    foreach ($line in @($result -split '\r?\n' | Where-Object { $_ -match '^NESTED_HV_PROOF_SEED_PRESERVED=([A-Za-z0-9-]+)$' })) {
        Write-Warning "$($line.Substring('NESTED_HV_PROOF_SEED_PRESERVED='.Length)) already exists; its seed and guest credentials are unchanged."
    }
}
function Read-LocalScript {
    param([string] $Name)
    return Get-Content -LiteralPath (Join-Path $networking $Name) -Raw
}
function ConvertTo-Base64Text {
    param([string] $Text)
    return [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text))
}
function Get-ProofSeed {
    param([string[]] $Arguments)
    $seed = ConvertTo-Json -InputObject $AdminPassword -Compress -EscapeHandling EscapeNonAscii |
        & python (Join-Path $networking 'create-seed.py') @Arguments --username adminuser --password-stdin --console-only
    if ($LASTEXITCODE -ne 0 -or @($seed).Count -ne 1 -or [string]::IsNullOrWhiteSpace($seed)) {
        throw 'NoCloud seed generation failed.'
    }
    return $seed
}

$hosts = @(
    @{ Vm = 'HV01'; Ip = '10.10.0.11'; Peer = '10.10.0.12'; Prefix = '192.168.241.0/24'; Gateway = '192.168.241.1'; EndpointIp = '192.168.241.2'; Endpoint = 'NestedHv-Vxlan-01'; Guest = 'NestedHv-Guest-01'; PrimaryMac = '00155D770101'; OverlayMac = '00155D770102'; GuestMac = '00155D770103'; GuestIp = '172.20.10.11'; GuestPeer = '172.20.10.12' }
    @{ Vm = 'HV02'; Ip = '10.10.0.12'; Peer = '10.10.0.11'; Prefix = '192.168.242.0/24'; Gateway = '192.168.242.1'; EndpointIp = '192.168.242.2'; Endpoint = 'NestedHv-Vxlan-02'; Guest = 'NestedHv-Guest-02'; PrimaryMac = '00155D770201'; OverlayMac = '00155D770202'; GuestMac = '00155D770203'; GuestIp = '172.20.10.12'; GuestPeer = '172.20.10.11' }
)
$routerIp = '10.10.1.20'
foreach ($hostConfig in $hosts) {
    $nic = Invoke-AzJson -Arguments @('network', 'nic', 'show', '-g', $ResourceGroup, '-n', "nic-$($hostConfig.Vm)")
    if ($nic.ipConfigurations[0].privateIPAddress -ne $hostConfig.Ip -or
        $nic.networkSecurityGroup.id -notlike "*/networkSecurityGroups/nsg-$($hostConfig.Vm)") {
        throw "The $($hostConfig.Vm) NIC does not match the supported proof topology."
    }
    $nsg = Invoke-AzJson -Arguments @('network', 'nsg', 'show', '-g', $ResourceGroup, '-n', "nsg-$($hostConfig.Vm)")
    & (Join-Path $networking 'check-vxlan-nsg.ps1') -NetworkSecurityGroup $nsg `
        -HostIp $hostConfig.Ip -PeerIps @($hostConfig.Peer, $routerIp) | Out-Null
}
$router = Invoke-AzJson -Arguments @('network', 'nic', 'show', '-g', $ResourceGroup, '-n', 'nic-router01')
if ($router.ipConfigurations[0].privateIPAddress -ne $routerIp -or -not $router.enableIPForwarding) {
    throw 'The router NIC must use 10.10.1.20 with Azure IP forwarding enabled.'
}
$route = Invoke-AzJson -Arguments @('network', 'route-table', 'route', 'show', '-g', $ResourceGroup,
    '--route-table-name', 'rt-workloads', '-n', 'overlay-via-router')
$workloadSubnet = Invoke-AzJson -Arguments @('network', 'vnet', 'subnet', 'show', '-g', $ResourceGroup,
    '--vnet-name', 'vnet-lab', '-n', 'workloads')
if ($route.addressPrefix -ne '172.20.10.0/24' -or $route.nextHopType -ne 'VirtualAppliance' -or
    $route.nextHopIpAddress -ne $routerIp -or
    $workloadSubnet.routeTable.id -notlike '*/routeTables/rt-workloads') {
    throw 'The workload overlay route does not match the supported proof topology.'
}

foreach ($hostConfig in $hosts) {
    Invoke-ProofCommand -VmName $hostConfig.Vm -Script (Read-LocalScript 'check-proof-host.ps1') `
        -Marker 'NESTED_HV_PROOF_HOST_CLEAR' `
        -Parameters @{ EndpointName = $hostConfig.Endpoint; GuestName = $hostConfig.Guest }
}
$prepareBase64 = ConvertTo-Base64Text (Read-LocalScript 'prepare-linux-image.ps1')
$imageSource = Read-LocalScript 'ensure-linux-image.ps1'
$imageWrapper = @'
param([string]$ImageUri,[string]$Sha512,[string]$RootPath,[string]$ImageFormat)
$source = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__PREPARE__'))
& {
__IMAGE__
} -ImageUri $ImageUri -Sha512 $Sha512 -RootPath $RootPath -ImageFormat $ImageFormat -PreparationScript $source
'@.Replace('__PREPARE__', $prepareBase64).Replace('__IMAGE__', $imageSource)
$imageRoot = 'C:\NestedHv\ProofImages'
$imagePath = Join-Path $imageRoot ("linux-{0}.vhdx" -f $ImageSha512.ToLowerInvariant())
foreach ($hostConfig in $hosts) {
    Write-Output "Preparing the verified Linux image on $($hostConfig.Vm)."
    Invoke-ProofCommand -VmName $hostConfig.Vm -Script $imageWrapper -Marker 'NESTED_HV_IMAGE_READY' `
        -Parameters @{ Sha512 = $ImageSha512; RootPath = $imageRoot; ImageFormat = $ImageFormat } `
        -ProtectedParameters @{ ImageUri = $ImageUri.AbsoluteUri } -TimeoutSeconds 7200
}

$switchSource = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\hyperv\configure-switches.ps1') -Raw
$switchWrapper = "& {`n$switchSource`n}`nWrite-Output 'NESTED_HV_SWITCH_READY'"
$underlaySource = Read-LocalScript 'configure-host-underlay.ps1'
$underlayWrapper = @'
param([string]$ExternalIp,[string]$InternalPrefix,[string]$GatewayIp,[string]$EndpointIp,[string]$Peers)
& {
__UNDERLAY__
} -ExternalIp $ExternalIp -InternalPrefix $InternalPrefix -GatewayIp $GatewayIp -EndpointIp $EndpointIp -PeerIps ($Peers -split ',') -AllowWildcardExternal
Write-Output 'NESTED_HV_UNDERLAY_READY'
'@.Replace('__UNDERLAY__', $underlaySource)
foreach ($hostConfig in $hosts) {
    Invoke-ProofCommand -VmName $hostConfig.Vm -Script $switchWrapper -Marker 'NESTED_HV_SWITCH_READY'
    Invoke-ProofCommand -VmName $hostConfig.Vm -Script $underlayWrapper -Marker 'NESTED_HV_UNDERLAY_READY' `
        -Parameters @{
            ExternalIp = $hostConfig.Ip; InternalPrefix = $hostConfig.Prefix; GatewayIp = $hostConfig.Gateway
            EndpointIp = $hostConfig.EndpointIp; Peers = "$($hostConfig.Peer),$routerIp"
        }
}

$routerScript = @'
#!/bin/bash
set -euo pipefail
: "${ROUTER_IP:?}" "${HOST_ONE:?}" "${HOST_TWO:?}"
tmp=$(mktemp -d)
trap 'rm -f -- "$tmp/configure-vxlan.sh" "$tmp/ensure-router.sh" "$tmp/install-router.sh"; rmdir -- "$tmp"' EXIT
printf '%s' '__VXLAN__' | base64 -d > "$tmp/configure-vxlan.sh"
printf '%s' '__ENSURE__' | base64 -d > "$tmp/ensure-router.sh"
printf '%s' '__INSTALL__' | base64 -d > "$tmp/install-router.sh"
underlay=$(ip -j route get "$HOST_ONE" from "$ROUTER_IP" | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["dev"])')
bash "$tmp/install-router.sh" "$underlay" "$ROUTER_IP" 172.20.10.1/24 "$HOST_ONE" "$HOST_TWO"
echo NESTED_HV_ROUTER_READY
'@
$routerScript = $routerScript.Replace('__VXLAN__', (ConvertTo-Base64Text ((Read-LocalScript 'configure-vxlan.sh').Replace("`r`n", "`n"))))
$routerScript = $routerScript.Replace('__ENSURE__', (ConvertTo-Base64Text ((Read-LocalScript 'ensure-router.sh').Replace("`r`n", "`n"))))
$routerScript = $routerScript.Replace('__INSTALL__', (ConvertTo-Base64Text ((Read-LocalScript 'install-router.sh').Replace("`r`n", "`n"))))
$routerScript = $routerScript.Replace("`r`n", "`n")
Invoke-ProofCommand -VmName 'ROUTER01' -Script $routerScript -Marker 'NESTED_HV_ROUTER_READY' `
    -Parameters @{ ROUTER_IP = $routerIp; HOST_ONE = $hosts[0].Ip; HOST_TWO = $hosts[1].Ip }

$vmSource = Read-LocalScript 'ensure-proof-vm.ps1'
$waitSource = Read-LocalScript 'wait-proof-vm.ps1'
foreach ($role in @('Endpoint', 'Guest')) {
    foreach ($hostConfig in $hosts) {
        $name = if ($role -eq 'Endpoint') { $hostConfig.Endpoint } else { $hostConfig.Guest }
        $mac = if ($role -eq 'Endpoint') { $hostConfig.PrimaryMac } else { $hostConfig.GuestMac }
        $macColon = ($mac -replace '(..)(?!$)', '$1:').ToLowerInvariant()
        if ($role -eq 'Endpoint') {
            $overlayMac = ($hostConfig.OverlayMac -replace '(..)(?!$)', '$1:').ToLowerInvariant()
            $seed = Get-ProofSeed -Arguments @('endpoint', '--hostname', $name.ToLowerInvariant(),
                '--mac', $macColon, '--overlay-mac', $overlayMac, '--ip', $hostConfig.EndpointIp,
                '--gateway', $hostConfig.Gateway, '--peer', $hostConfig.Peer, '--peer', $routerIp)
        } else {
            $seed = Get-ProofSeed -Arguments @('guest', '--hostname', $name.ToLowerInvariant(),
                '--mac', $macColon, '--ip', $hostConfig.GuestIp, '--gateway', '172.20.10.1',
                '--peer', $hostConfig.GuestPeer)
        }
        $vmParameters = @{
            Role = $role; Name = $name; PreparedLinuxVhdx = $imagePath; RootPath = 'C:\NestedHv\Proof'
            PrimaryMac = $mac; PreserveExistingSeed = 'true'
        }
        if ($role -eq 'Endpoint') { $vmParameters.OverlayMac = $hostConfig.OverlayMac }
        Write-Output "Ensuring $role proof VM on $($hostConfig.Vm)."
        Invoke-ProofCommand -VmName $hostConfig.Vm -Script $vmSource -Marker 'NESTED_HV_PROOF_VM_STARTED' `
            -Parameters $vmParameters -ProtectedParameters @{ SeedCompressed = $seed } -TimeoutSeconds 1800
    }
    foreach ($hostConfig in $hosts) {
        $name = if ($role -eq 'Endpoint') { $hostConfig.Endpoint } else { $hostConfig.Guest }
        $waitParameters = @{ Name = $name; Role = $role }
        if ($role -eq 'Guest') { $waitParameters.GatewayIp = '172.20.10.1'; $waitParameters.PeerIp = $hostConfig.GuestPeer }
        Invoke-ProofCommand -VmName $hostConfig.Vm -Script $waitSource -Marker 'NESTED_HV_PROOF_CHECK_PASSED' `
            -Parameters $waitParameters -TimeoutSeconds 600
    }
}
Write-Output 'NESTED_HV_OVERLAY_PROOF_PASSED'
