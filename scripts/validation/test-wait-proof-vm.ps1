[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '..\networking\wait-proof-vm.ps1'

function Invoke-PipeTest {
    param([string] $Role, [string[]] $Lines, [bool] $ShouldPass)
    $name = 'proof-' + [guid]::NewGuid().ToString('N')
    $job = Start-Job -ArgumentList $name, ($Lines -join "`n") -ScriptBlock {
        param($Name, $Text)
        $server = [IO.Pipes.NamedPipeServerStream]::new("NestedHv-$Name", [IO.Pipes.PipeDirection]::Out)
        try {
            $server.WaitForConnection()
            $writer = [IO.StreamWriter]::new($server)
            $writer.AutoFlush = $true
            foreach ($line in ($Text -split "`n")) { $writer.WriteLine($line) }
            $server.WaitForPipeDrain()
        } finally { $server.Dispose() }
    }
    try {
        $args = @{ Name = $name; Role = $Role; TimeoutSeconds = 30 }
        if ($Role -eq 'Guest') { $args.GatewayIp = '172.20.10.1'; $args.PeerIp = '172.20.10.12' }
        $passed = $false
        try { $passed = (& $script @args) -ceq 'NESTED_HV_PROOF_CHECK_PASSED' }
        catch { if ($ShouldPass) { throw } }
        if ($passed -ne $ShouldPass) { throw "Unexpected $Role pipe verification result." }
        Wait-Job -Job $job -Timeout 10 | Out-Null
        if ($job.State -ne 'Completed') { throw 'Test pipe server did not finish.' }
        Receive-Job -Job $job -ErrorAction Stop | Out-Null
    } finally {
        if ($job.State -eq 'Running') { Stop-Job -Job $job }
        Remove-Job -Job $job -Force
    }
}
Invoke-PipeTest -Role Endpoint -Lines @('NESTEDHV-VXLAN-READY') -ShouldPass $true
Invoke-PipeTest -Role Guest -Lines @(
    'NESTEDHV-PING 172.20.10.1 PASS',
    'NESTEDHV-PING 172.20.10.12 PASS',
    'NESTEDHV-TCP 172.20.10.12 PASS'
) -ShouldPass $true
Invoke-PipeTest -Role Guest -Lines @('NESTEDHV-PING 172.20.10.1 PASS', 'NESTEDHV-TCP 172.20.10.12 FAIL') -ShouldPass $false
Invoke-PipeTest -Role Guest -Lines @(
    'NESTEDHV-PING 172.20.10.1 PASS',
    'NESTEDHV-PING 172.20.10.12 FAIL',
    'NESTEDHV-PING 172.20.10.12 PASS',
    'NESTEDHV-TCP 172.20.10.12 PASS'
) -ShouldPass $false
Invoke-PipeTest -Role Guest -Lines @(
    'NESTEDHV-PING 172.20.10.1 PASS',
    'NESTEDHV-PING 172.20.10.12 FAIL',
    'NESTEDHV-PING 172.20.10.1 PASS',
    'NESTEDHV-PING 172.20.10.12 PASS',
    'NESTEDHV-TCP 172.20.10.12 PASS'
) -ShouldPass $true
Invoke-PipeTest -Role Endpoint -Lines @('NESTEDHV-VXLAN-READY-NOT') -ShouldPass $false
Write-Output 'Proof VM serial readiness checks passed.'
