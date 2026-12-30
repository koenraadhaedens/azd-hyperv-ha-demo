[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9-]{0,47}$')] [string] $Name,
    [Parameter(Mandatory)] [ValidateSet('Endpoint', 'Guest')] [string] $Role,
    [string] $GatewayIp,
    [string] $PeerIp,
    [ValidateRange(30, 1800)] [int] $TimeoutSeconds = 420
)
$ErrorActionPreference = 'Stop'
if ($Role -eq 'Endpoint') {
    if ($GatewayIp -or $PeerIp) { throw 'Endpoint readiness does not take guest addresses.' }
    $expected = @('NESTEDHV-VXLAN-READY')
} else {
    foreach ($value in @($GatewayIp, $PeerIp)) {
        $address = $null
        if (-not [Net.IPAddress]::TryParse($value, [ref] $address) -or
            $address.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork) {
            throw 'Guest connectivity checks require IPv4 gateway and peer addresses.'
        }
    }
    if ($GatewayIp -eq $PeerIp) { throw 'Guest gateway and peer addresses must differ.' }
    $expected = @("NESTEDHV-PING $GatewayIp PASS", "NESTEDHV-PING $PeerIp PASS", "NESTEDHV-TCP $PeerIp PASS")
}
$pipe = [IO.Pipes.NamedPipeClientStream]::new('.', "NestedHv-$Name", [IO.Pipes.PipeDirection]::In)
try {
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $pipe.Connect([Math]::Min(30000, $TimeoutSeconds * 1000))
    $reader = [IO.StreamReader]::new($pipe)
    $matched = 0
    do {
        $remaining = [int] [Math]::Max(1, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
        $task = $reader.ReadLineAsync()
        if (-not $task.Wait($remaining)) { break }
        $line = $task.Result
        if ($null -eq $line) { break }
        if ($line -cmatch ('(?:^|\s)' + [regex]::Escape($expected[0]) + '(?:$|\s)')) {
            $matched = 1
        } elseif ($matched -gt 0 -and $matched -lt $expected.Count -and
            $line -cmatch ('(?:^|\s)' + [regex]::Escape($expected[$matched]) + '(?:$|\s)')) {
            $matched++
        } elseif ($Role -eq 'Guest' -and
            $line -cmatch '(?:^|\s)NESTEDHV-(?:PING|TCP) \S+ (?:PASS|FAIL)(?:$|\s)') {
            $matched = 0
        }
        if ($matched -eq $expected.Count) { break }
    } while ([DateTime]::UtcNow -lt $deadline)
    if ($matched -ne $expected.Count) {
        throw "$Name did not report a complete successful $Role probe cycle."
    }
    Write-Output 'NESTED_HV_PROOF_CHECK_PASSED'
} finally {
    $pipe.Dispose()
}
