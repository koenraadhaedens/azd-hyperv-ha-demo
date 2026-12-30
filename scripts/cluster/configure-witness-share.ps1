[CmdletBinding()]
param(
    [string] $ClusterName = 'HVCLUSTER01',
    [string] $DomainNetbios = 'CONTOSO',
    [string] $Path = 'C:\ClusterWitness',
    [string] $ShareName = 'ClusterWitness'
)
$ErrorActionPreference = 'Stop'
$principal = "$DomainNetbios\$ClusterName`$"
$account = [System.Security.Principal.NTAccount]::new($principal)
$null = $account.Translate([System.Security.Principal.SecurityIdentifier])
New-Item -ItemType Directory -Path $Path -Force | Out-Null
$acl = Get-Acl -LiteralPath $Path
$rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
    $principal, 'Modify', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
$acl.SetAccessRule($rule)
Set-Acl -LiteralPath $Path -AclObject $acl
$share = Get-SmbShare -Name $ShareName -ErrorAction SilentlyContinue
if ($share -and $share.Path -ne $Path) { throw "Share $ShareName already exists at another path." }
if (-not $share) { New-SmbShare -Name $ShareName -Path $Path -FullAccess $principal | Out-Null }
else { Grant-SmbShareAccess -Name $ShareName -AccountName $principal -AccessRight Full -Force | Out-Null }
Write-Output "Witness share prepared at \\$env:COMPUTERNAME\$ShareName."
