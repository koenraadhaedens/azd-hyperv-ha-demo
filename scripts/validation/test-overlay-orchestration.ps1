[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$orchestrator = Join-Path $PSScriptRoot '..\deploy\configure-overlay.ps1'
$global:OverlayTest = @{ commands = @{}; events = @(); badNsg = $false; failHost = ''; }
function Get-Content {
    param([string] $LiteralPath, [switch] $Raw)
    $content = Microsoft.PowerShell.Management\Get-Content -LiteralPath $LiteralPath -Raw:$Raw
    if ($Raw -and $LiteralPath -like '*.sh') { return $content.Replace("`r`n", "`n").Replace("`n", "`r`n") }
    return $content
}
function az {
    $global:LASTEXITCODE = 0
    if ($args[0] -eq 'account') { return 'fake-token' }
    $index = [array]::IndexOf($args, '-n')
    $name = if ($index -ge 0) { $args[$index + 1] } else { '' }
    $result = switch ("$($args[0]) $($args[1])") {
        'network nic' {
            $ip = switch ($name) { 'nic-HV01' { '10.10.0.11' } 'nic-HV02' { '10.10.0.12' } 'nic-router01' { '10.10.1.20' } default { throw 'Unexpected NIC.' } }
            $nsgName = $name.Replace('nic-', 'nsg-')
            @{ ipConfigurations = @(@{ privateIPAddress = $ip }); enableIPForwarding = $true
               networkSecurityGroup = @{ id = "/networkSecurityGroups/$nsgName" } }
        }
        'network nsg' {
            $hostIp = if ($name -eq 'nsg-HV01') { '10.10.0.11' } else { '10.10.0.12' }
            $other = if ($name -eq 'nsg-HV01') { '10.10.0.12' } else { '10.10.0.11' }
            $peer = if ($global:OverlayTest.badNsg) { '10.10.0.0/23' } else { $other }
            @{ securityRules = @(
                @{ name = 'vxlan-udp'; priority = 105; direction = 'Inbound'; access = 'Allow'
                   protocol = 'Udp'; sourcePortRange = '*'; destinationAddressPrefix = $hostIp; destinationPortRange = '4789'
                   sourceAddressPrefixes = @($peer, '10.10.1.20') },
                @{ name = 'deny-other-vxlan-udp'; priority = 106; direction = 'Inbound'; access = 'Deny'
                   protocol = 'Udp'; sourcePortRange = '*'; destinationAddressPrefix = $hostIp; destinationPortRange = '4789'; sourceAddressPrefix = '*' }
            ) }
        }
        'network route-table' { @{ addressPrefix = '172.20.10.0/24'; nextHopType = 'VirtualAppliance'; nextHopIpAddress = '10.10.1.20' } }
        'network vnet' { @{ routeTable = @{ id = '/routeTables/rt-workloads' } } }
        default { throw "Unexpected Azure command: $($args[0]) $($args[1])" }
    }
    ConvertTo-Json -InputObject $result -Depth 10 -Compress
}
function Start-Sleep { param($Seconds) }
function Invoke-WebRequest {
    [CmdletBinding()]
    param($Method, $Uri, $Headers, $ContentType, $Body, [switch] $SkipHttpErrorCheck, $TimeoutSec)
    if ($Uri -notmatch '/virtualMachines/([^/]+)/runCommands/([^?]+)') { throw 'Unexpected Run Command URI.' }
    $vm = $Matches[1]; $id = $Matches[2]
    if ($Method -eq 'Put') {
        $request = $Body | ConvertFrom-Json
        $source = $request.properties.source.script
        if ($source -match 'NESTED_HV_PROOF_HOST_CLEAR') { $kind = 'preflight'; $marker = 'NESTED_HV_PROOF_HOST_CLEAR' }
        elseif ($source -match 'NESTED_HV_IMAGE_READY') {
            $kind = 'image'; $marker = 'NESTED_HV_IMAGE_READY'
            if (@($request.properties.protectedParameters | Where-Object name -eq 'ImageUri').Count -ne 1 -or
                @($request.properties.parameters | Where-Object name -eq 'ImageUri').Count -or
                $source -match 'example.test') { throw 'Image URI was not protected.' }
        }
        elseif ($source -match 'NESTED_HV_SWITCH_READY') { $kind = 'switch'; $marker = 'NESTED_HV_SWITCH_READY' }
        elseif ($source -match 'NESTED_HV_UNDERLAY_READY') { $kind = 'underlay'; $marker = 'NESTED_HV_UNDERLAY_READY' }
        elseif ($source -match 'NESTED_HV_ROUTER_READY') {
            $kind = 'router'; $marker = 'NESTED_HV_ROUTER_READY'
            if ($source.Contains("`r")) { throw 'Router bootstrap must use Linux line endings.' }
            $payloads = [regex]::Matches($source, "printf '%s' '([A-Za-z0-9+/=]+)'")
            if ($payloads.Count -ne 3) { throw 'Expected three router script payloads.' }
            foreach ($payload in $payloads) {
                $text = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload.Groups[1].Value))
                if ($text.Contains("`r")) { throw 'Router script payload must use Linux line endings.' }
            }
        }
        elseif ($source -match 'NESTED_HV_PROOF_VM_STARTED') {
            $role = @($request.properties.parameters | Where-Object name -eq 'Role')[0].value
            $kind = "vm-$role"; $marker = 'NESTED_HV_PROOF_VM_STARTED'
            if (@($request.properties.protectedParameters | Where-Object name -eq 'SeedCompressed').Count -ne 1 -or
                @($request.properties.parameters | Where-Object name -eq 'SeedCompressed').Count -or
                @($request.properties.parameters | Where-Object { $_.name -eq 'PreserveExistingSeed' -and $_.value -eq 'true' }).Count -ne 1 -or
                $source.Contains('fake-shared-password') -or
                ($request.properties.parameters | ConvertTo-Json -Compress).Contains('fake-shared-password')) {
                throw 'NoCloud seed was not protected.'
            }
            $encodedSeed = @($request.properties.protectedParameters | Where-Object name -eq 'SeedCompressed')[0].value
            $verifySeed = @'
import base64, gzip, io, json, sys, pycdlib
from passlib.hash import sha512_crypt
image = pycdlib.PyCdlib()
image.open_fp(io.BytesIO(gzip.decompress(base64.b64decode(sys.stdin.read()))))
data = io.BytesIO()
image.get_file_from_iso_fp(data, joliet_path="/user-data")
image.close()
config = json.loads(data.getvalue().decode().removeprefix("#cloud-config\n"))
assert config["users"][0]["name"] == "adminuser"
assert sha512_crypt.verify("fake-shared-password-\u00e9", config["users"][0]["hashed_passwd"])
assert not config["ssh_pwauth"]
'@
            $encodedSeed | python -c $verifySeed
            if ($LASTEXITCODE -ne 0) { throw 'Protected seed does not contain the expected guest login.' }
        }
        elseif ($source -match 'NESTED_HV_PROOF_CHECK_PASSED') {
            $role = @($request.properties.parameters | Where-Object name -eq 'Role')[0].value
            $kind = "wait-$role"; $marker = 'NESTED_HV_PROOF_CHECK_PASSED'
        } else { throw 'Unexpected overlay guest script.' }
        if ($vm -ne 'ROUTER01') {
            $tokens = $null; $errors = $null
            [void][Management.Automation.Language.Parser]::ParseInput($source, [ref] $tokens, [ref] $errors)
            if (@($errors).Count) { throw "Generated $kind guest script does not parse." }
        }
        $global:OverlayTest.events += "$vm/$kind"
        $global:OverlayTest.commands[$id] = @{ kind = $kind; vm = $vm; marker = $marker }
        return [pscustomobject]@{ StatusCode = 201; Content = '{}' }
    }
    if ($Method -eq 'Delete') { return [pscustomobject]@{ StatusCode = 204; Content = '' } }
    if ($Method -eq 'Get') {
        $entry = $global:OverlayTest.commands[$id]
        $failed = $entry.kind -eq 'preflight' -and $entry.vm -eq $global:OverlayTest.failHost
        $state = if ($failed) { 'Failed' } else { 'Succeeded' }
        $content = @{ properties = @{ provisioningState = $state; instanceView = @{
            executionState = $state; exitCode = $(if ($failed) { 1 } else { 0 }); error = ''; output = $entry.marker
        } } } | ConvertTo-Json -Depth 8 -Compress
        return [pscustomobject]@{ StatusCode = 200; Content = $content }
    }
    throw 'Unexpected HTTP method.'
}
function Expect-Failure {
    param([scriptblock] $Operation, [string] $Label)
    $failed = $false
    try { & $Operation | Out-Null } catch { $failed = $true }
    if (-not $failed) { throw "$Label was unexpectedly accepted." }
}
try {
    $arguments = @{
        SubscriptionId = 'test-subscription'; ResourceGroup = 'rg-test'; Location = 'eastus2'
        ImageUri = 'https://example.test/image.tar.xz'; ImageSha512 = ('a' * 128)
        AdminPassword = ('fake-shared-password-' + [char]0x00e9); AllowWildcardExternal = $true
    }
    $output = @(& $orchestrator @arguments)
    if ($output[-1] -cne 'NESTED_HV_OVERLAY_PROOF_PASSED') { throw 'Overlay orchestration did not complete.' }
    $expected = @(
        'HV01/preflight', 'HV02/preflight', 'HV01/image', 'HV02/image',
        'HV01/switch', 'HV01/underlay', 'HV02/switch', 'HV02/underlay', 'ROUTER01/router',
        'HV01/vm-Endpoint', 'HV02/vm-Endpoint', 'HV01/wait-Endpoint', 'HV02/wait-Endpoint',
        'HV01/vm-Guest', 'HV02/vm-Guest', 'HV01/wait-Guest', 'HV02/wait-Guest'
    )
    if (($global:OverlayTest.events -join '|') -cne ($expected -join '|')) {
        throw 'Overlay orchestration did not preserve safe stage ordering.'
    }
    $global:OverlayTest.events = @()
    $global:OverlayTest.badNsg = $true
    Expect-Failure { & $orchestrator @arguments } 'Broad NSG'
    if ($global:OverlayTest.events.Count) { throw 'Guest command ran before NSG preflight passed.' }
    $global:OverlayTest.badNsg = $false
    $global:OverlayTest.failHost = 'HV02'
    Expect-Failure { & $orchestrator @arguments } 'Host conflict'
    if (($global:OverlayTest.events -join '|') -cne 'HV01/preflight|HV02/preflight') {
        throw 'Overlay resources were changed after a host conflict.'
    }
    $arguments.AllowWildcardExternal = $false
    $global:OverlayTest.events = @()
    Expect-Failure { & $orchestrator @arguments } 'Missing wildcard opt-in'
    if ($global:OverlayTest.events.Count) { throw 'Guest command ran without wildcard opt-in.' }
    Write-Output 'Overlay orchestration ordering and safety checks passed.'
} finally {
    Remove-Variable -Name OverlayTest -Scope Global -ErrorAction SilentlyContinue
}
