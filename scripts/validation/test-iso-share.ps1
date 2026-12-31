[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$work = Join-Path ([IO.Path]::GetTempPath()) ('nestedhv-iso-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$global:IsoTest = @{
    acl = $null; share = $null; shareRules = @(); firewall = $null
    downloads = 0; failDownload = $false
}
$global:IsoTest.bytes = [byte[]]::new(40000)
[Text.Encoding]::ASCII.GetBytes('CD001').CopyTo($global:IsoTest.bytes, 32769)
$algorithm = [Security.Cryptography.SHA256]::Create()
try {
    $hash = [BitConverter]::ToString($algorithm.ComputeHash($global:IsoTest.bytes)).Replace('-', '')
} finally { $algorithm.Dispose() }

function Set-Acl { param($LiteralPath, $AclObject) $global:IsoTest.acl = $AclObject }
function Get-Acl { param($LiteralPath) $global:IsoTest.acl }
function Get-SmbShare { param($Name, $ErrorAction) $global:IsoTest.share }
function New-SmbShare {
    param($Name, $Path, $FullAccess, $ReadAccess)
    $global:IsoTest.share = [pscustomobject]@{ Name = $Name; Path = $Path }
    $global:IsoTest.shareRules = @(
        [pscustomobject]@{ AccountName = $FullAccess; AccessControlType = 'Allow'; AccessRight = 'Full' }
        foreach ($account in $ReadAccess) {
            [pscustomobject]@{ AccountName = $account; AccessControlType = 'Allow'; AccessRight = 'Read' }
        }
    )
}
function Get-SmbShareAccess { param($Name) $global:IsoTest.shareRules }
function Get-NetFirewallRule { param($Name, $ErrorAction) $global:IsoTest.firewall }
function New-NetFirewallRule {
    param($Name, $DisplayName, $Direction, $Action, $Protocol, $LocalPort, $RemoteAddress)
    $global:IsoTest.firewall = [pscustomobject]@{
        Name = $Name; Direction = $Direction; Action = $Action; Enabled = $true
        Protocol = $Protocol; LocalPort = $LocalPort; RemoteAddress = $RemoteAddress
    }
}
function Get-NetFirewallAddressFilter {
    param($AssociatedNetFirewallRule)
    [pscustomobject]@{ RemoteAddress = $AssociatedNetFirewallRule.RemoteAddress }
}
function Get-NetFirewallPortFilter {
    param($AssociatedNetFirewallRule)
    [pscustomobject]@{ Protocol = $AssociatedNetFirewallRule.Protocol; LocalPort = $AssociatedNetFirewallRule.LocalPort }
}
function curl.exe {
    $global:IsoTest.downloads++
    $global:LASTEXITCODE = if ($global:IsoTest.failDownload) { 22 } else { 0 }
    $destination = $args[[array]::IndexOf($args, '--output') + 1]
    [IO.File]::WriteAllBytes($destination, $global:IsoTest.bytes)
}
function Expect-Failure {
    param([scriptblock] $Operation, [string] $Expected)
    $failed = $false
    try { & $Operation | Out-Null }
    catch {
        $failed = $true
        if ($_.Exception.Message -notlike "*$Expected*") { throw }
    }
    if (-not $failed) { throw "Expected failure containing '$Expected'." }
}
try {
    $source = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\storage\configure-iso-share.ps1') -Raw
    $path = Join-Path $work 'ISO'
    $source = $source.Replace("'C:\ISO'", ("'{0}'" -f $path.Replace("'", "''")))
    $source = $source.Replace('8152356864L', '40000L').Replace('2927861760L', '40000L')
    $source = $source.Replace('cc8a95cde20f6ced61a322420de00f10cc3c90ced545daa46cb9c1a117f1d927', $hash)
    $script = [scriptblock]::Create($source)
    $arguments = @{
        DomainUsersAccount = 'BUILTIN\Users'
        HostOneAccount = 'NT AUTHORITY\Authenticated Users'
        HostTwoAccount = 'BUILTIN\Guests'
        HostOneIp = '10.10.0.11'; HostTwoIp = '10.10.0.12'; DcIp = '10.10.0.10'
    }
    $result = & $script @arguments
    if ($result -cne 'NESTED_HV_ISO_SHARE_READY' -or $global:IsoTest.downloads -ne 2 -or
        $global:IsoTest.share.Path -ne $path -or @($global:IsoTest.shareRules).Count -ne 4 -or
        (Compare-Object @($global:IsoTest.firewall.RemoteAddress | Sort-Object) @('10.10.0.10', '10.10.0.11', '10.10.0.12')).Count) {
        throw 'ISO files, restricted share, and firewall were not created as expected.'
    }
    $result = & $script @arguments
    if ($result -cne 'NESTED_HV_ISO_SHARE_READY' -or $global:IsoTest.downloads -ne 2) {
        throw 'A matching ISO share must be reused without downloading again.'
    }
    $global:IsoTest.share.Path = $work
    Expect-Failure { & $script @arguments } 'already points to another path'
    $global:IsoTest.share.Path = $path
    $global:IsoTest.shareRules[1].AccessRight = 'Change'
    Expect-Failure { & $script @arguments } 'share permissions'
    $global:IsoTest.shareRules[1].AccessRight = 'Read'
    $global:IsoTest.firewall.Enabled = $false
    Expect-Failure { & $script @arguments } 'firewall rule'
    $global:IsoTest.firewall.Enabled = $true
    $windows = Join-Path $path 'windows-server-2025-evaluation-en-us.iso'
    $damaged = [IO.File]::ReadAllBytes($windows)
    $damaged[32769] = 0
    [IO.File]::WriteAllBytes($windows, $damaged)
    Expect-Failure { & $script @arguments } 'ISO 9660 signature'
    [IO.File]::WriteAllBytes($windows, $global:IsoTest.bytes)
    $ubuntu = Join-Path $path 'ubuntu-26.04.1-live-server-amd64.iso'
    $corrupt = [IO.File]::ReadAllBytes($ubuntu)
    $corrupt[0] = 1
    [IO.File]::WriteAllBytes($ubuntu, $corrupt)
    Expect-Failure { & $script @arguments } "publisher's SHA-256"
    if ($global:IsoTest.downloads -ne 2) { throw 'A mismatched existing ISO must not be overwritten.' }

    $newPath = Join-Path $work 'second'
    $newSource = $source.Replace(("'{0}'" -f $path.Replace("'", "''")), ("'{0}'" -f $newPath.Replace("'", "''")))
    $newScript = [scriptblock]::Create($newSource)
    $global:IsoTest.share = $null
    $global:IsoTest.acl = $null
    $global:IsoTest.failDownload = $true
    Expect-Failure { & $newScript @arguments } 'Download of windows-server'
    if (@(Get-ChildItem -LiteralPath $newPath -Force).Count) { throw 'Failed downloads must remove their temporary files.' }
    Write-Output 'ISO share permissions, downloads, retries and failure checks passed.'
} finally {
    Remove-Variable -Name IsoTest -Scope Global -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
