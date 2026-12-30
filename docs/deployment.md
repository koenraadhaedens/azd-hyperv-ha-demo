# Deployment, cost, and cleanup

## Current behavior and blockers

The existing-lab path preserves the resource group, VNet, route table,
router NSG and NIC, Windows VMs, their NICs and NSGs, ROUTER01 and Bastion.
It declares only the two targeted VXLAN security rules on each host NSG.
An expanded Azure what-if for the current lab proposed exactly these four
rule creations and no other resource changes; the revised template has not
been deployed. `azd provision --preview` skips preprovision and its short
output does not necessarily show all nested changes. Review an expanded
what-if before deployment and do not bypass the preprovision checks.
The internal mode defaults to `unresolved`, which the network module rejects,
so a missed safety hook cannot silently select resource creation. For a
standalone preview, first run `.\scripts\deploy\check-existing-vnet.ps1` in
the selected environment; it verifies ownership and saves the mode locally.

The preprovision hook verifies lab ownership, required VMs, host NIC
associations and VXLAN rule priority conflicts. It supports the documented
default host addresses for existing labs and refuses an incomplete existing
lab rather than silently recreating resources. Consequently, it cannot yet
resume a partial initial deployment with an existing VNet. Existing-mode
deployment also does not apply changes to preserved infrastructure; inspect
and reconcile such changes separately.

`azd up` and `azd provision` can create billable resources. The post-provision
hook attempts forest creation, DNS configuration, domain joins for HV01,
HV02 and STORAGE01, and Hyper-V installation on the hosts. Storage setup,
Failover Clustering feature installation and cluster creation are exercises.
On an existing Azure deployment, all three members joined with healthy secure
channels and both hosts passed feature and VMMS checks. Fresh forest promotion
and a fresh team deployment have not been independently verified. An opt-in
overlay orchestration is present, but has only been tested with mocks, not
deployed. Success means the selected stages completed, not that the optional
overlay, storage or cluster works.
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

## Team deployments

Each team needs a unique azd environment name in the subscription, for
example `hackathon-team1`. In a fresh checkout, `azd up` prompts for it, the
subscription, region and a shared administrator password. The Windows and
Linux administrator username is always `adminuser` for new deployments; no
username or VNet-mode prompt is needed. The password prompt is masked.
azd uses `rg-<environment>` and
tags its resources with that environment name; VMs and VNet names are the
same in each separate resource group. Overlapping ranges are safe only while
the team VNets remain isolated and unpeered. A name already used by another
team selects that team's lab: coordinate unique names, not just unique local
checkouts.

On a shared checkout, use `azd env new hackathon-team2` before `azd up` to
select the second environment. A plain `azd up` reuses the selected environment
and will not ask for a different team. Check `azd env list`, subscription and
resource group before provisioning or deleting anything. Never run multiple
deployments against the same team environment concurrently.

No pre-populated `.env` is needed or tracked. Normal azd operation **does**
create and read ignored `.azure/<environment>/.env` and `config.json` files.
The `routerNicId` output is generated from the deployed NIC and saved by azd;
do not enter it before deployment. Prompted Bicep parameters are saved in azd
configuration for retries; secure parameter values are stored separately in
the user's azd configuration directory. Protect that directory and the local
environment state. Values explicitly set with `azd env set`, including
`ADMIN_PASSWORD`, are stored in plaintext in the local `.env`. Never commit
or share either location, put passwords in command arguments, or rely on
base64 encoding as encryption.

## Azure Bastion access

The template provisions Basic Bastion as `vnet-lab-bastion` in the dedicated
`AzureBastionSubnet`, with a Standard static public IP. The default subnet is
`10.10.3.0/26`; override the Bicep parameter `bastionSubnetPrefix` with a
non-overlapping subnet inside the VNet, at least /26 in size. The VM NSGs
allow this subnet to reach Windows VMs on TCP 3389 and ROUTER01 on TCP 22.
The VMs themselves do not receive public IPs.

Basic Bastion exists in the current lab, but connectivity through it has not
been tested. The tightened Hyper-V VXLAN NSG rules are not yet deployed.
The existing-lab path does not modify Bastion. The Developer-to-Basic
upgrade path is unverified; any separately planned change requires reviewing
Azure's [upgrade guidance](https://learn.microsoft.com/en-us/azure/bastion/upgrade-sku)
first. An upgrade can interrupt sessions, incurs additional charges, and
cannot be downgraded without recreating Bastion.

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
password, rather than passing it on the local command line. Protected
parameters are passed to the guest process: guest administrators can inspect
the machine. The hook uses the `adminuser` domain account and the same
protected password for domain joins in new labs. For an existing lab, it
retains a previously configured Windows administrator name when available;
existing VM accounts are not renamed. It
restarts DC01 as needed, refreshes other VMs' DNS when necessary, and restarts
the Windows members after joining and the hosts after feature installation.
It checks each member's domain secure channel and each host's features and
VMMS service.

## Optional automated overlay proof

The new overlay stage is experimental and has **not** been run end to end on
Azure. It creates local, non-clustered proof VMs, not CSV-backed cluster
roles. Before enabling it, inspect [networking](networking.md), especially
the wildcard WinNAT risk and the current experiment's existing VMs. The stage
refuses to proceed if another VM uses either proof switch; it will not delete,
adopt or replace the existing manual experiment.

The automation currently supports only the documented default topology and
UDP 4789/VNI 100. It checks the workload UDR, router IP forwarding and the
two host NSG peer rules before changing guest networking. The NSG check is
configuration validation, not a substitute for testing effective packet
filtering. It uses no-login NoCloud seeds; this does not remove existing
accounts or keys from the supplied image. The generalized Gen2 image must
already contain cloud-init, systemd, Python 3, iproute2, iptables, curl and
ping, and support Hyper-V Secure Boot. The hosts must be able to reach the
image URL; no implicit subnet outbound access or NAT Gateway is enabled.

Install the local Python dependency from `scripts/networking/requirements.txt`.
Obtain the image SHA-512 from a trusted independent source. With a
non-secret HTTPS image URL and after reviewing the wildcard mapping:

One candidate is Debian's
[12 generic amd64 image](https://cloud.debian.org/images/cloud/bookworm/20261217-2695/debian-12-generic-amd64-20261217-2695.tar.xz);
its [published package manifest](https://cloud.debian.org/images/cloud/bookworm/20261217-2695/debian-12-generic-amd64-20261217-2695.json)
lists the required tools and signed boot packages. Obtain and independently
verify the matching digest from Debian's
[SHA-512 list](https://cloud.debian.org/images/cloud/bookworm/20261217-2695/SHA512SUMS).
A previously downloaded copy matched that published digest. The no-login
automated proof has not been tested with this image.

```powershell
azd env set NESTED_LINUX_IMAGE_URI "<https-image-url>"
azd env set NESTED_LINUX_IMAGE_SHA512 "<trusted-128-character-sha512>"
azd env set NESTED_LINUX_IMAGE_FORMAT "tar.xz"
azd env set VXLAN_ALLOW_WILDCARD_EXTERNAL "true"
azd up
```

Use `raw` rather than `tar.xz` if appropriate. Do not put a signed URL or
other secret in shell history. Both image settings must be present; the hook
fails early on incomplete or invalid settings. `azd up` can create or modify
billable resources: inspect a deployment preview first, including existing
VNet DNS and NSGs. A successful overlay proof reports guest-to-gateway and
cross-host ping and TCP, but does **not** prove independently initiated Azure
workload traffic or migration. The cluster stages remain manual.

Successful proof VMs and verified images can be reused. On interrupted
creation, conflicting VM settings, files or image records cause a stop for
inspection rather than an automatic overwrite or deletion. The host folders
are restricted to SYSTEM and administrators; do not treat these proof VMs as
production security boundaries.

If provisioning succeeded but the hook was interrupted, use
`azd hooks run postprovision --environment <environment>` to retry without
reprovisioning. If promotion was interrupted after it started, the hook stops
for manual inspection of the DCPromo logs rather than attempting promotion
again. Inspect failed or timed-out managed Run Commands and their instance
views before retrying; Azure limits them to 25 per VM. If a command succeeded
but its cleanup timed out, wait until that exact command finishes deleting
before retrying. If a domain join is
interrupted during the join operation, inspect the member's NetSetup log and
`C:\ProgramData\NestedHvLab\domain-join.json` before retrying.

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
# Both Server Core hosts, after the automated domain join and Hyper-V install.
.\scripts\hyperv\configure-switches.ps1
.\scripts\hyperv\configure-migration.ps1
.\scripts\validation\test-hyperv.ps1
```

As an exercise, install Failover Clustering on **both** hosts from elevated
PowerShell. Review the result and restart each host if requested:

```powershell
Install-WindowsFeature Failover-Clustering -IncludeManagementTools
Get-WindowsFeature Failover-Clustering
```

The automated stage never uninstalls an existing cluster feature.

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
The prompted `adminPassword`, or the optional `ADMIN_PASSWORD` azd environment
setting, supplies the shared password for the Windows VMs and the router's
username/password SSH; no SSH public key is provisioned. An explicitly set
`ADMIN_PASSWORD` is stored in plaintext in the local azd environment file.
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
