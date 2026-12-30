[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $ClusterName = 'HVCLUSTER01',
    [string] $VmName = 'DEMO-VM01',
    [string] $Destination = 'HV02',
    [Parameter(Mandatory)] [string] $GuestIp,
    [Parameter(Mandatory)] [int] $TcpPort,
    [int] $TimeoutSeconds = 300
)
$ErrorActionPreference = 'Stop'
$role = Get-ClusterGroup -Cluster $ClusterName -Name $VmName
$source = $role.OwnerNode.Name
if ($source -ieq $Destination) { throw "$VmName is already on $Destination." }
if ($role.State -ne 'Online') { throw "$VmName is not online." }
$addresses = Invoke-Command -ComputerName $source -ScriptBlock {
    @(Get-VMNetworkAdapter -VMName $using:VmName | ForEach-Object IPAddresses)
}
if ($GuestIp -notin $addresses) { throw "Expected guest IP $GuestIp is not reported by Hyper-V on $source." }
if (-not (Test-NetConnection -ComputerName $GuestIp -Port $TcpPort -InformationLevel Quiet)) {
    throw 'Guest TCP connectivity failed before migration.'
}
if ($PSCmdlet.ShouldProcess("$VmName on $source", "Live migrate to $Destination")) {
    Move-ClusterVirtualMachineRole -Cluster $ClusterName -Name $VmName -Node $Destination -MigrationType Live | Out-Null
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        $role = Get-ClusterGroup -Cluster $ClusterName -Name $VmName
        if ($role.OwnerNode.Name -ieq $Destination -and $role.State -eq 'Online') { break }
        Start-Sleep -Seconds 5
    } while ((Get-Date) -lt $deadline)
    if ($role.OwnerNode.Name -ine $Destination -or $role.State -ne 'Online') { throw 'Migration did not complete before timeout.' }
    $after = Invoke-Command -ComputerName $Destination -ScriptBlock {
        @(Get-VMNetworkAdapter -VMName $using:VmName | ForEach-Object IPAddresses)
    }
    if ($GuestIp -notin $after) { throw 'Guest IP is missing or changed after migration.' }
    if (-not (Test-NetConnection -ComputerName $GuestIp -Port $TcpPort -InformationLevel Quiet)) {
        throw 'Guest TCP connectivity failed after migration.'
    }
    Write-Output "$VmName moved from $source to $Destination with IP $GuestIp; TCP was reachable from this machine."
    Write-Warning 'Also test independent guest-to-Azure initiation and connectivity from an Azure workload.'
}
