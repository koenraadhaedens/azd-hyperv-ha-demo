[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$computer = Get-CimInstance Win32_ComputerSystem
[pscustomobject]@{
    ComputerName = $computer.Name
    Domain = $computer.Domain
    PartOfDomain = $computer.PartOfDomain
    DomainRole = $computer.DomainRole
} | Format-List | Out-String | Write-Output

switch ($computer.Name) {
    'DC01' {
        Get-WindowsFeature AD-Domain-Services, DNS |
            Select-Object Name, InstallState | Format-Table | Out-String | Write-Output
    }
    { $_ -in 'HV01', 'HV02' } {
        Get-ComputerInfo -Property WindowsInstallationType, WindowsProductName |
            Format-List | Out-String | Write-Output
        Get-WindowsFeature Hyper-V, Failover-Clustering |
            Select-Object Name, InstallState | Format-Table | Out-String | Write-Output
    }
    { $_ -in 'JUMPSTOR01', 'STORAGE01' } {
        Get-WindowsFeature FS-iSCSITarget-Server |
            Select-Object Name, InstallState | Format-Table | Out-String | Write-Output
        Get-Disk | Select-Object Number, Size, PartitionStyle, IsBoot, IsSystem |
            Format-Table | Out-String | Write-Output
    }
    default {
        throw "Unexpected Windows lab machine: $($computer.Name)."
    }
}
Write-Output 'NESTED_HV_STEP_SUCCEEDED'
