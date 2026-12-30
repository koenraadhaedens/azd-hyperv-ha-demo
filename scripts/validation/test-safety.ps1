[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Join-Path $PSScriptRoot '..'
function Assert-Blocked {
    param([string] $Label, [string] $Expected, [scriptblock] $Action)
    try {
        & $Action
    } catch {
        if ($_.Exception.Message -like "*$Expected*") {
            Write-Output "PASS $Label"
            return
        }
        throw "Unexpected error in ${Label}: $($_.Exception.Message)"
    }
    throw "$Label was not blocked."
}
Assert-Blocked 'cluster networking gate' 'prove the overlay' {
    & (Join-Path $root 'cluster\create-cluster.ps1') -ValidationReportPath 'unused'
}
Assert-Blocked 'node shutdown confirmation' 'AcknowledgeNodeShutdown' {
    & (Join-Path $root 'demos\unplanned-failover.ps1')
}
Assert-Blocked 'single LUN initializer' 'designated node' {
    & (Join-Path $root 'storage\initialize-shared-lun.ps1') -DiskUniqueId 'unused' -DesignatedNode 'not-this-host'
}
Assert-Blocked 'mismatched underlay subnet' 'inside the specified /24' {
    & (Join-Path $root 'networking\configure-host-underlay.ps1') `
        -ExternalIp 10.10.0.11 -InternalPrefix 192.168.241.0/24 `
        -GatewayIp 192.168.241.1 -EndpointIp 192.168.242.2 `
        -PeerIps @('10.10.0.12', '10.10.1.20')
}
Assert-Blocked 'insecure image URL' 'must be an HTTPS URL' {
    & (Join-Path $root 'networking\prepare-linux-image.ps1') `
        -ImageUri 'http://example.test/image.raw' -Sha512 ('a' * 128) `
        -OutputPath (Join-Path $PSScriptRoot 'unused.vhdx')
}
Assert-Blocked 'invalid image digest' 'complete SHA-512' {
    & (Join-Path $root 'networking\prepare-linux-image.ps1') `
        -ImageUri 'https://example.test/image.raw' -Sha512 'invalid' `
        -OutputPath (Join-Path $PSScriptRoot 'unused.vhdx')
}
