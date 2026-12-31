[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $DomainUsersAccount,
    [Parameter(Mandatory)] [string] $HostOneAccount,
    [Parameter(Mandatory)] [string] $HostTwoAccount,
    [Parameter(Mandatory)] [string] $HostOneIp,
    [Parameter(Mandatory)] [string] $HostTwoIp,
    [Parameter(Mandatory)] [string] $DcIp
)

$ErrorActionPreference = 'Stop'
$path = 'C:\ISO'
$shareName = 'ISO'
$readAccounts = @($DomainUsersAccount, $HostOneAccount, $HostTwoAccount)
$remoteIps = @($HostOneIp, $HostTwoIp, $DcIp | ForEach-Object {
    $ip = $null
    if (-not [Net.IPAddress]::TryParse($_, [ref] $ip) -or
        $ip.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork) {
        throw 'ISO share firewall peers must be IPv4 addresses.'
    }
    $ip.ToString()
})
if (@($remoteIps | Select-Object -Unique).Count -ne 3) {
    throw 'ISO share firewall peers must be distinct.'
}
$adminSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
$systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
$admins = $adminSid.Translate([Security.Principal.NTAccount]).Value
$readSids = @($readAccounts | ForEach-Object {
    ([Security.Principal.NTAccount]::new($_)).Translate([Security.Principal.SecurityIdentifier])
})
if (@($readSids.Value | Select-Object -Unique).Count -ne 3 -or
    @($readSids.Value | Where-Object { $_ -in @($adminSid.Value, $systemSid.Value) }).Count) {
    throw 'ISO share read principals must be distinct from each other and the administrative principals.'
}
$share = Get-SmbShare -Name $shareName -ErrorAction SilentlyContinue
if ($share -and $share.Path -ine $path) {
    throw 'The ISO share already points to another path; inspect it before continuing.'
}
if (-not (Test-Path -LiteralPath $path)) {
    New-Item -ItemType Directory -Path $path -ErrorAction Stop | Out-Null
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in @($adminSid, $systemSid)) {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $sid, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow'))
    }
    foreach ($sid in $readSids) {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $sid, 'ReadAndExecute', 'ContainerInherit,ObjectInherit', 'None', 'Allow'))
    }
    Set-Acl -LiteralPath $path -AclObject $acl
}
$folder = Get-Item -LiteralPath $path -Force -ErrorAction Stop
if (-not $folder.PSIsContainer -or ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    throw 'C:\ISO must be a regular directory, not a file or reparse point.'
}
$acl = Get-Acl -LiteralPath $path
$rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
if (-not $acl.AreAccessRulesProtected -or $rules.Count -ne 5) {
    throw 'Existing ISO directory permissions differ from the required restricted ACL.'
}
foreach ($sid in @($adminSid, $systemSid) + $readSids) {
    $expectedRights = if ($sid.Value -in @($adminSid.Value, $systemSid.Value)) {
        [Security.AccessControl.FileSystemRights]::FullControl
    } else {
        [Security.AccessControl.FileSystemRights]::ReadAndExecute -bor
            [Security.AccessControl.FileSystemRights]::Synchronize
    }
    $matching = @($rules | Where-Object {
        $_.IdentityReference.Value -eq $sid.Value -and
        $_.AccessControlType -eq 'Allow' -and -not $_.IsInherited -and
        $_.InheritanceFlags -eq 'ContainerInherit, ObjectInherit' -and
        $_.PropagationFlags -eq 'None' -and $_.FileSystemRights -eq $expectedRights
    })
    if ($matching.Count -ne 1) { throw 'Existing ISO directory permissions do not match the required ACL.' }
}
if (-not $share) {
    New-SmbShare -Name $shareName -Path $path -FullAccess $admins -ReadAccess $readAccounts | Out-Null
}
$shareRules = @(Get-SmbShareAccess -Name $shareName)
if ($shareRules.Count -ne 4) { throw 'Existing ISO share permissions do not match the required ACL.' }
foreach ($entry in $shareRules) {
    $sid = ([Security.Principal.NTAccount]::new($entry.AccountName)).Translate([Security.Principal.SecurityIdentifier])
    $expected = if ($sid.Value -eq $adminSid.Value) { 'Full' }
        elseif ($sid.Value -in $readSids.Value) { 'Read' } else { '' }
    if (-not $expected -or $entry.AccessControlType -ne 'Allow' -or $entry.AccessRight -ne $expected) {
        throw 'Existing ISO share permissions do not match the required ACL.'
    }
}
if (@($shareRules | ForEach-Object {
    ([Security.Principal.NTAccount]::new($_.AccountName)).Translate([Security.Principal.SecurityIdentifier]).Value
} | Select-Object -Unique).Count -ne 4) {
    throw 'Existing ISO share permissions contain duplicate principals.'
}
$firewallName = 'NestedHvIsoSmb'
$firewall = Get-NetFirewallRule -Name $firewallName -ErrorAction SilentlyContinue
if (-not $firewall) {
    New-NetFirewallRule -Name $firewallName -DisplayName 'Nested Hyper-V ISO share' `
        -Direction Inbound -Action Allow -Protocol TCP -LocalPort 445 -RemoteAddress $remoteIps | Out-Null
} else {
    $addressFilter = Get-NetFirewallAddressFilter -AssociatedNetFirewallRule $firewall
    $portFilter = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $firewall
    if ($firewall.Direction -ne 'Inbound' -or $firewall.Enabled -ne 'True' -or $firewall.Action -ne 'Allow' -or
        $portFilter.Protocol -ne 'TCP' -or "$($portFilter.LocalPort)" -ne '445' -or
        @(Compare-Object @($addressFilter.RemoteAddress | Sort-Object) @($remoteIps | Sort-Object)).Count) {
        throw 'Existing ISO share firewall rule does not match the intended lab peers.'
    }
}

$images = @(
    @{
        Name = 'windows-server-2025-evaluation-en-us.iso'
        Uri = 'https://software-static.download.prss.microsoft.com/dbazure/998969d5-f34g-4e03-ac9d-1f9786c66749/26100.32230.260111-0550.lt_release_svc_refresh_SERVER_EVAL_x64FRE_en-us.iso'
        Size = 8152356864L
        Sha256 = ''
    }
    @{
        Name = 'ubuntu-26.04.1-live-server-amd64.iso'
        Uri = 'https://releases.ubuntu.com/26.04/ubuntu-26.04.1-live-server-amd64.iso'
        Size = 2927861760L
        Sha256 = 'cc8a95cde20f6ced61a322420de00f10cc3c90ced545daa46cb9c1a117f1d927'
    }
)
function Assert-Iso {
    param([string] $FilePath, [hashtable] $Image)
    $item = Get-Item -LiteralPath $FilePath -Force -ErrorAction Stop
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        $item.Length -ne $Image.Size) { throw "$($Image.Name) has an unexpected size or type." }
    $stream = [IO.File]::OpenRead($FilePath)
    try {
        $stream.Position = 32769
        $signature = [byte[]]::new(5)
        if ($stream.Read($signature, 0, $signature.Length) -ne $signature.Length -or
            [Text.Encoding]::ASCII.GetString($signature) -cne 'CD001') {
            throw "$($Image.Name) does not contain the expected ISO 9660 signature."
        }
    } finally { $stream.Dispose() }
    if ($Image.Sha256 -and (Get-FileHash -LiteralPath $FilePath -Algorithm SHA256).Hash -ine $Image.Sha256) {
        throw "$($Image.Name) does not match the publisher's SHA-256."
    }
}
foreach ($image in $images) {
    $destination = Join-Path $path $image.Name
    if (-not (Test-Path -LiteralPath $destination)) {
        $free = (Get-PSDrive -Name C).Free
        if ($free -lt ($image.Size + 2GB)) { throw "Insufficient free space on C: for $($image.Name)." }
        $temporary = Join-Path $path ('.download-' + [guid]::NewGuid().ToString('N') + '.tmp')
        try {
            & curl.exe --fail --location --silent --show-error --proto '=https' --proto-redir '=https' `
                --connect-timeout 30 --max-time 10800 --output $temporary $image.Uri
            if ($LASTEXITCODE -ne 0) { throw "Download of $($image.Name) failed with curl exit code $LASTEXITCODE." }
            Assert-Iso -FilePath $temporary -Image $image
            Move-Item -LiteralPath $temporary -Destination $destination -ErrorAction Stop
        } finally {
            if (Test-Path -LiteralPath $temporary -PathType Leaf) { Remove-Item -LiteralPath $temporary -Force }
        }
    }
    else { Assert-Iso -FilePath $destination -Image $image }
}
Write-Output 'NESTED_HV_ISO_SHARE_READY'
