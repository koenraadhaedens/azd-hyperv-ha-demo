[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$environment = $env:AZURE_ENV_NAME
if ([string]::IsNullOrWhiteSpace($environment)) {
    $list = & azd env list --output json
    if ($LASTEXITCODE -ne 0) { throw 'Unable to list azd environments.' }
    $selected = @($list | ConvertFrom-Json | Where-Object IsDefault)
    if ($selected.Count -ne 1) { throw 'Select exactly one default azd environment.' }
    $environment = $selected[0].Name
}
if ($environment -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,49}$') { throw 'The azd environment name is invalid.' }
$subscription = & azd env get-value AZURE_SUBSCRIPTION_ID --environment $environment
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($subscription)) {
    throw 'The azd subscription is missing.'
}
$settingNames = @(& azd env get-values --environment $environment | ForEach-Object {
    if ($_ -match '^([A-Z_][A-Z0-9_]*)=') { $Matches[1] }
})
if ($LASTEXITCODE -ne 0) { throw 'Unable to read azd environment settings.' }
$location = $null
if ('AZURE_LOCATION' -in $settingNames) {
    $location = & azd env get-value AZURE_LOCATION --environment $environment
    if ($LASTEXITCODE -ne 0) { throw 'Unable to read the azd location.' }
}
$locationWasMissing = [string]::IsNullOrWhiteSpace($location)
$group = "rg-$environment"
$exists = & az group exists --name $group --subscription $subscription --output tsv
if ($LASTEXITCODE -ne 0 -or $exists -notin @('true', 'false')) {
    throw 'Unable to verify the resource group; refusing to choose a VNet deployment mode.'
}
$mode = 'create'
$storageHost = 'JUMPSTOR01'
if ($exists -eq 'true') {
    $groupJson = & az group show --name $group --subscription $subscription --output json
    if ($LASTEXITCODE -ne 0) { throw 'Unable to inspect the existing resource group; refusing to provision.' }
    $groupInfo = $groupJson | ConvertFrom-Json
    if ($groupInfo.tags.'azd-env-name' -ne $environment -or
        $groupInfo.tags.purpose -ne 'experimental-nested-hyperv') {
        throw 'The existing resource group does not belong to this lab; refusing to provision.'
    }
    if ($locationWasMissing) { $location = $groupInfo.location }
    if ([string]::IsNullOrWhiteSpace($location) -or $groupInfo.location -ne $location) {
        throw 'The existing resource group location does not match the selected location.'
    }
    $json = & az network vnet list --resource-group $group --subscription $subscription --output json
    if ($LASTEXITCODE -ne 0) { throw 'Unable to inspect existing VNets; refusing to provision.' }
    $vnets = @($json | ConvertFrom-Json | Where-Object name -eq 'vnet-lab')
    if ($vnets.Count -gt 1) { throw 'More than one lab VNet was returned.' }
    if ($vnets.Count -eq 0) {
        $resourceJson = & az resource list --resource-group $group --subscription $subscription --output json
        if ($LASTEXITCODE -ne 0) { throw 'Unable to inspect existing resources; refusing to provision.' }
        if (@($resourceJson | ConvertFrom-Json).Count -ne 0) {
            throw 'The existing lab resource group contains resources but has no lab VNet; refusing to overwrite a partial deployment.'
        }
    }
    if ($vnets.Count -eq 1) {
        $vnet = $vnets[0]
        if ($vnet.location -ne $location -or $vnet.tags.'azd-env-name' -ne $environment -or
            $vnet.tags.purpose -ne 'experimental-nested-hyperv') {
            throw 'The existing vnet-lab does not belong to this lab environment.'
        }
        foreach ($name in @('management', 'infrastructure', 'workloads', 'AzureBastionSubnet')) {
            if (@($vnet.subnets | Where-Object name -eq $name).Count -ne 1) {
                throw "The existing lab VNet is missing the required $name subnet."
            }
        }
        $vmJson = & az vm list --resource-group $group --subscription $subscription --output json
        if ($LASTEXITCODE -ne 0) { throw 'Unable to inspect existing lab VMs; refusing to provision.' }
        $vms = @($vmJson | ConvertFrom-Json)
        $storageVms = @($vms | Where-Object { $_.name -in @('JUMPSTOR01', 'STORAGE01') })
        if ($storageVms.Count -ne 1) {
            throw 'Exactly one JUMPSTOR01 or legacy STORAGE01 VM is required; refusing to provision.'
        }
        $storageHost = $storageVms[0].name.ToUpperInvariant()
        foreach ($name in @('DC01', 'HV01', 'HV02', $storageHost, 'ROUTER01')) {
            $matching = @($vms | Where-Object name -eq $name)
            if ($matching.Count -ne 1 -or $matching[0].location -ne $location -or
                $matching[0].tags.'azd-env-name' -ne $environment -or
                $matching[0].tags.purpose -ne 'experimental-nested-hyperv') {
                throw "Required VM $name is missing or does not belong to this lab; refusing to provision."
            }
        }
        $storageNicJson = & az network nic show --resource-group $group --name "nic-$storageHost" --subscription $subscription --output json
        if ($LASTEXITCODE -ne 0) { throw "Unable to inspect $storageHost NIC; refusing to provision." }
        $storageNic = $storageNicJson | ConvertFrom-Json
        if (@($storageNic.ipConfigurations).Count -ne 1 -or
            $storageNic.ipConfigurations[0].privateIPAddress -ne '10.10.1.10' -or
            $storageNic.virtualMachine.id -notlike "*/virtualMachines/$storageHost") {
            throw "$storageHost NIC does not match the supported existing-lab topology."
        }
        $hosts = @(
            @{ name = 'HV01'; ip = '10.10.0.11'; peer = '10.10.0.12' }
            @{ name = 'HV02'; ip = '10.10.0.12'; peer = '10.10.0.11' }
        )
        foreach ($hostConfig in $hosts) {
            $name = $hostConfig.name
            $nicJson = & az network nic show --resource-group $group --name "nic-$name" --subscription $subscription --output json
            if ($LASTEXITCODE -ne 0) { throw "Unable to inspect $name NIC; refusing to provision." }
            $nic = $nicJson | ConvertFrom-Json
            if (@($nic.ipConfigurations).Count -ne 1 -or
                $nic.ipConfigurations[0].privateIPAddress -ne $hostConfig.ip -or
                $nic.virtualMachine.id -notlike "*/virtualMachines/$name" -or
                $nic.networkSecurityGroup.id -notlike "*/networkSecurityGroups/nsg-$name") {
                throw "$name NIC does not match the supported existing-lab topology."
            }
            $nsgJson = & az network nsg show --resource-group $group --name "nsg-$name" --subscription $subscription --output json
            if ($LASTEXITCODE -ne 0) { throw "Unable to inspect $name NSG; refusing to provision." }
            $nsg = $nsgJson | ConvertFrom-Json
            if ($nsg.location -ne $location -or $nsg.tags.'azd-env-name' -ne $environment -or
                $nsg.tags.purpose -ne 'experimental-nested-hyperv') {
                throw "$name NSG does not belong to this lab; refusing to provision."
            }
            & (Join-Path $PSScriptRoot '..\networking\check-vxlan-nsg.ps1') `
                -NetworkSecurityGroup $nsg -HostIp $hostConfig.ip -PeerIps @($hostConfig.peer, '10.10.1.20') `
                -AllowMissing | Out-Null
            $vmconnect = @($nsg.securityRules | Where-Object name -eq 'vmconnect-from-storage')
            $collision = @($nsg.securityRules | Where-Object {
                $_.direction -eq 'Inbound' -and $_.priority -eq 115 -and $_.name -ne 'vmconnect-from-storage'
            })
            if ($collision.Count -or $vmconnect.Count -gt 1) {
                throw "$name NSG has a conflicting VMConnect rule or priority."
            }
            if ($vmconnect.Count -and (
                $vmconnect[0].priority -ne 115 -or $vmconnect[0].direction -ne 'Inbound' -or
                $vmconnect[0].access -ne 'Allow' -or $vmconnect[0].protocol -ne 'Tcp' -or
                $vmconnect[0].sourceAddressPrefix -ne '10.10.1.10' -or
                $vmconnect[0].sourceAddressPrefixes -or $vmconnect[0].sourceApplicationSecurityGroups -or
                $vmconnect[0].sourcePortRange -ne '*' -or $vmconnect[0].sourcePortRanges -or
                $vmconnect[0].destinationAddressPrefix -ne $hostConfig.ip -or
                $vmconnect[0].destinationAddressPrefixes -or $vmconnect[0].destinationApplicationSecurityGroups -or
                $vmconnect[0].destinationPortRange -ne '2179' -or $vmconnect[0].destinationPortRanges
            )) {
                throw "$name NSG VMConnect rule does not match the supported existing-lab topology."
            }
        }
        $mode = 'existing'
    }
}
if ($exists -eq 'true' -and $locationWasMissing) {
    & azd env set AZURE_LOCATION $location --environment $environment
    if ($LASTEXITCODE -ne 0) { throw 'Unable to save the existing lab location.' }
}
& azd env set NESTED_STORAGE_VM_NAME $storageHost --environment $environment
if ($LASTEXITCODE -ne 0) { throw 'Unable to save the verified storage VM name.' }
& azd env set NESTED_VNET_MODE $mode --environment $environment
if ($LASTEXITCODE -ne 0) { throw 'Unable to save the safe VNet deployment mode.' }
Write-Output "VNet deployment mode: $mode."
