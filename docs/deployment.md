# Deployment, cost, and cleanup

## Current behavior and blockers

`azd up` and `azd provision` can create billable resources. The post-provision
hook now attempts forest creation, DNS configuration, domain joins for HV01,
HV02 and STORAGE01, and Hyper-V and Failover Clustering feature installation
on the hosts. On an existing Azure deployment, all three members joined with
healthy secure channels and both hosts passed feature and VMMS checks. Fresh
forest promotion and nested guest startup have not been independently
verified. The hook deliberately exits with an error after this partial stage
because the overlay, storage and cluster are not automated.
`azd deploy` does not run `postprovision` and is not a substitute. The defaults
use Dsv7 because the originally requested Dsv5 and B2s sizes were unavailable
to the selected subscription in East US 2. VM availability and capacity can
change, and Dsv7 pricing can differ.

The remaining individual scripts are untested candidates, not a complete
installation procedure. You need guest images and a tested endpoint underlay.
The scripts do not install WinRM TLS,
certificates, firewall rules for all OS services, outbound internet or a NAT
gateway. ROUTER01's NSG allows DNS to DC01 and HTTPS to the Azure Storage
service tag; package repositories may require additional outbound access.
Verify guest-agent and extension reachability before relying on automation.

## Azure Bastion access

The template provisions Basic Bastion as `vnet-lab-bastion` in the dedicated
`AzureBastionSubnet`, with a Standard static public IP. The default subnet is
`10.10.3.0/26`; override the Bicep parameter `bastionSubnetPrefix` with a
non-overlapping subnet inside the VNet, at least /26 in size. The VM NSGs
allow this subnet to reach Windows VMs on TCP 3389 and ROUTER01 on TCP 22.
The VMs themselves do not receive public IPs.

Basic Bastion and the new NSG rules have not yet been deployed or tested.
If an existing Bastion has the same name, deployment targets that resource;
the Developer-to-Basic upgrade path in this template is unverified. Review
Azure's [upgrade guidance](https://learn.microsoft.com/en-us/azure/bastion/upgrade-sku)
and a deployment preview first. An upgrade can interrupt sessions, incurs
additional charges, and cannot be downgraded without recreating Bastion.
Review VNet changes carefully on an existing lab so custom DNS is preserved.

After deployment, select a VM in the Azure portal, choose **Connect** >
**Bastion**, and sign in with an authorized VM account. Use RDP for Windows
or SSH for ROUTER01. Basic uses browser connections and the default ports;
native clients and custom ports require Standard or higher. RDP and SSH also
require enabled guest services, appropriate guest firewall rules and account
permissions.

The default domain is `contoso.local` with NetBIOS name `CONTOSO`. Override
both `DOMAIN_NAME` and `DOMAIN_NETBIOS` with `azd env set` before provisioning
if needed. `.local` can conflict with multicast DNS: the hook configures a
systemd-resolved routing domain and its DC01 DNS server on ROUTER01, but other
Linux clients may need equivalent configuration. Only /24 management and
infrastructure subnets are currently supported for the automated reverse zones.

The hook uses Azure managed Run Command protected parameters for the DSRM
password, rather than passing it on the local command line. The password is
still stored in plaintext in the local azd environment file, and protected
parameters are passed to the guest process: guest administrators can inspect
the machine. The hook uses the domain account corresponding to
`WINDOWS_ADMIN_USER` and the same protected password for domain joins. It
restarts DC01 as needed, refreshes other VMs' DNS when necessary, and restarts
the Windows members after joining and the hosts after feature installation.
It checks each member's domain secure channel and each host's features and
VMMS service.

If provisioning succeeded but the hook was interrupted, use
`azd hooks run postprovision --environment <environment>` to retry without
reprovisioning. If promotion was interrupted after it started, the hook stops
for manual inspection of the DCPromo logs rather than attempting promotion
again. Inspect failed or timed-out managed Run Commands and their instance
views before retrying; Azure limits them to 25 per VM. If a domain join is
interrupted during the join operation, inspect the member's NetSetup log and
`C:\ProgramData\NestedHvLab\domain-join.json` before retrying. A successful
domain and Hyper-V stage still returns the intentional incomplete-lab error.

The [checked Run Command helper](../scripts/deploy/invoke-vm-script.ps1)
uses Azure VM Run Command to run a local PowerShell script on a Windows VM.
It requires the guest script to emit `NESTED_HV_STEP_SUCCEEDED` as a complete
line and fails if Azure CLI fails, guest stderr is non-empty, or the marker is
missing. Only use it with scripts that do not contain or print credentials;
Run Command stores script and output data on the VM. For a read-only guest
readiness check, for example:

```powershell
.\scripts\deploy\invoke-vm-script.ps1 -SubscriptionId <subscription-id> -ResourceGroup rg-demohvha -VmName HV01 -ScriptPath .\scripts\validation\get-guest-readiness.ps1
```

Azure may install or update its Run Command extension. The helper does not
orchestrate reboots or the lab deployment.

The hook sets VNet DNS only after DC promotion and AD/DNS readiness. Do not use
Azure DNS as an alternate AD resolver. The `configure-dns.ps1` helper sets
DC01's client DNS, AD-integrated zones and Azure DNS forwarder; Windows domain
members register their own A/PTR records after they join.

## Manual components (not a complete deployment)

Use local elevated sessions or properly secured remote PowerShell sessions on
the indicated servers. Prompts below keep passwords out of command history:

```powershell
# Both Server Core hosts, after the automated join and feature installation.
.\scripts\hyperv\configure-switches.ps1
.\scripts\hyperv\configure-migration.ps1
.\scripts\validation\test-hyperv.ps1
```

Follow [networking](networking.md) and complete its live tests before cluster
work.
On STORAGE01 inspect `Get-Disk`, select the exact empty data disk unique ID,
then run `prepare-target-disk.ps1 -DiskUniqueId <id> -Confirm`; this destroys
the selected disk's contents if it is RAW. Run `configure-iscsi-target.ps1`
and obtain the target IQN. On each host run
`configure-iscsi-initiator.ps1 -TargetIqn <iqn>` and `test-storage.ps1
-TargetIqn <iqn>`. Compare disk unique IDs and take the shared LUN offline on
HV02 before running `initialize-shared-lun.ps1 -DiskUniqueId <id> -Confirm`
once on HV01. Never initialize on both nodes.

On a host run `cluster\validate-cluster.ps1`; inspect the full report,
including reservations, and resolve failures. The cluster creation helper
requires explicit flags `-VerifiedOverlayNetworking` and
`-ReviewedValidationWithoutFailures`; these are operator attestations, not
automatic proof. Witness share configuration runs on DC01, witness and CSV
configuration on a cluster node. These steps and scripts remain untested.

For static validation without deployment:

```powershell
az bicep build --file .\infra\main.bicep --stdout | Out-Null
.\scripts\validation\test-static.ps1 -BicepPath <path-to-bicep.exe>
```

Choose a subscription and region with sufficient quota. Inspect availability
and restrictions with `az vm list-skus --location <region> --resource-type
virtualMachines --all` and quota with `az vm list-usage --location <region>`.
Confirm the Server Core SKU with the command in the README. These commands do
not guarantee capacity. The initial availability check used one subscription
in East US 2; verify your own subscription. Parameterize secrets securely;
avoid putting passwords in shell history or committing `.azure`.
The `ADMIN_PASSWORD` azd environment setting supplies the shared password for
the Windows VMs and the router's username/password SSH; no SSH public key is
provisioned. The local azd environment file stores this password in plaintext.
Password authentication and credential reuse increase risk; use a unique lab
password and a private management path. Existing Linux endpoint and demo
guest images have separate credentials and are not changed by these settings.

## Cost and lifecycle

Five Azure VMs, managed disks, networking, Basic Bastion, and outbound
connectivity can incur charges. Use the
[Azure pricing calculator](https://azure.microsoft.com/pricing/calculator/)
with your region, sizes, OS, disks, running hours and network services. No
price is assumed. Deallocated VMs stop compute charges, but disks and other
resources can continue to incur charges. Stop guests before hosts, storage and
DC; restore infrastructure services before hosts and guests. This sequence
has not been tested.

`azd down` deletes resources associated with the selected environment and can
permanently destroy VM and disk data. Check the subscription, environment,
resource group and backups before confirmation. Do not delete a shared
resource group. Cleanup of any separately provisioned resources must be
verified independently.
