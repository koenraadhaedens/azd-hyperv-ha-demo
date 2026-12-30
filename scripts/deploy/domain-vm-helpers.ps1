function Invoke-AzJson {
    param([string[]] $Arguments)
    $result = & az @Arguments --subscription $subscription --output json
    if ($LASTEXITCODE -ne 0) { throw "Azure CLI failed while configuring $resourceGroup." }
    return ($result | ConvertFrom-Json)
}
function Wait-VmAgent {
    param([string] $VmName)
    $deadline = [DateTime]::UtcNow.AddSeconds($AgentTimeoutSeconds)
    do {
        $view = Invoke-AzJson -Arguments @('vm', 'get-instance-view', '--resource-group', $resourceGroup, '--name', $VmName)
        if (@($view.instanceView.vmAgent.statuses | Where-Object code -eq 'ProvisioningState/succeeded').Count) { return }
        Start-Sleep -Seconds 15
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Azure VM agent on $VmName did not become ready within $AgentTimeoutSeconds seconds."
}
function Invoke-LabVmRestart {
    param([string] $VmName)
    Write-Output "Restarting $VmName."
    & az vm restart --subscription $subscription --resource-group $resourceGroup --name $VmName --output none
    if ($LASTEXITCODE -ne 0) { throw "Azure failed to restart $VmName." }
    Wait-VmAgent -VmName $VmName
}
function Invoke-Guest {
    param(
        [string] $VmName,
        [string] $Script,
        [hashtable] $Parameters = @{},
        [hashtable] $ProtectedParameters = @{},
        [int] $TimeoutSeconds = 600
    )
    & $managedCommand -SubscriptionId $subscription -ResourceGroup $resourceGroup -Location $location `
        -VmName $VmName -Script $Script -Parameters $Parameters -ProtectedParameters $ProtectedParameters `
        -TimeoutSeconds $TimeoutSeconds
}
function Test-Marker {
    param([string] $Output, [string] $Marker)
    return $Marker -cin @($Output -split '\r?\n')
}
