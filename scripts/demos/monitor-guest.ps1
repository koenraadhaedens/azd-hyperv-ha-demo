[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $GuestIp,
    [Parameter(Mandatory)] [int] $TcpPort,
    [string] $VmName = 'DEMO-VM01',
    [string] $ClusterName = 'HVCLUSTER01',
    [int] $IntervalSeconds = 2,
    [int] $Samples = 30,
    [string] $OutputPath = '.\guest-monitor.csv'
)
$ErrorActionPreference = 'Stop'
if ($Samples -lt 1 -or $IntervalSeconds -lt 1 -or $TcpPort -lt 1 -or $TcpPort -gt 65535) {
    throw 'Invalid sample count, interval, or TCP port.'
}
for ($i = 0; $i -lt $Samples; $i++) {
    $role = Get-ClusterGroup -Cluster $ClusterName -Name $VmName
    $ping = Test-Connection -ComputerName $GuestIp -Count 1 -Quiet -ErrorAction SilentlyContinue
    $tcp = Test-NetConnection -ComputerName $GuestIp -Port $TcpPort -InformationLevel Quiet -WarningAction SilentlyContinue
    $sample = [pscustomobject]@{
        TimestampUtc = [DateTime]::UtcNow.ToString('o')
        VmName = $VmName
        GuestIp = $GuestIp
        Owner = $role.OwnerNode.Name
        RoleState = $role.State
        Ping = [bool] $ping
        Tcp = [bool] $tcp
    }
    $sample | Export-Csv -Path $OutputPath -Append -NoTypeInformation
    $sample
    if ($i -lt $Samples - 1) { Start-Sleep -Seconds $IntervalSeconds }
}
