# Deployment, cost, and cleanup

## Deployment workflow

The existing-lab path preserves the resource group, VNet, route table,
router NSG and NIC, Windows VMs, their NICs and NSGs, ROUTER01 and Bastion.
It declares the two targeted VXLAN security rules and the JUMPSTOR01-to-host
VMConnect TCP 2179 rule on each host NSG.
`azd provision --preview` skips preprovision and its short output does not
necessarily show all nested changes. Review an expanded what-if before
deployment and do not bypass the preprovision checks.
The internal mode defaults to `unresolved`, which the network module rejects,
so a missed safety hook cannot silently select resource creation. For a
standalone preview, first run `.\scripts\deploy\check-existing-vnet.ps1` in
the selected environment; it verifies ownership and saves the mode locally.

The preprovision hooks verify lab ownership, required VMs, host NIC
associations and reserved rule priority conflicts. The checks support the documented
default host and storage addresses for existing labs and refuse an incomplete existing
lab rather than silently recreating resources. Consequently, they cannot yet
resume a partial initial deployment with an existing VNet. Existing-mode
deployment also does not apply changes to preserved infrastructure; inspect
and reconcile such changes separately.

New labs use JUMPSTOR01. Existing labs with STORAGE01 retain that name and
their `\\STORAGE01\ISO` share; the preprovision check detects either name
and refuses an ambiguous lab containing both. For manual validation of a
legacy lab, pass `-StorageHost STORAGE01` to `test-domain.ps1`,
`test-azure.ps1`, or `test-deployment.ps1` as applicable.

`azd up` and `azd provision` can create billable resources. The post-provision
hook attempts forest creation, DNS configuration, domain joins for HV01,
HV02 and JUMPSTOR01, participant account creation, RDS and management tools on
JUMPSTOR01, Hyper-V installation on the hosts, and iSCSI setup. It
prepares JUMPSTOR01's single matching empty data disk, configures the target
for HV01/HV02, and connects persistent iSCSI sessions from both hosts. It
then creates `C:\ISO` and `\\JUMPSTOR01\ISO` and downloads the installer ISOs.
Failover Clustering feature installation, shared-LUN initialization and
cluster creation remain exercises.
An opt-in overlay orchestration is available,
but has not been validated end to end on Azure. Successful completion means
the selected stages completed, not that the optional overlay, persistent
reservations or cluster work. Validate the entire workflow before an event.
`azd deploy` does not run `postprovision` and is not a substitute.

The post-provision hook also runs for existing labs. It can add Domain Admin
accounts and install RDS on the existing storage VM, including restarting it and interrupting
storage and existing sessions. Plan this separately before rerunning an
existing environment.

The exercise scripts are not a complete automated installation procedure.
You need prepared guest disk images and a validated endpoint underlay.
The scripts do not install WinRM TLS,
certificates or firewall rules for all OS services. New labs have a billable
NAT Gateway on the infrastructure subnet; existing VNets are preserved and
must already have suitable outbound connectivity for ISO downloads.
ROUTER01's NSG allows DNS to DC01 and HTTPS to the Azure Storage service tag;
package repositories may require additional outbound access.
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

New labs provision Standard Bastion as `vnet-lab-bastion` with shareable links
enabled in the dedicated `AzureBastionSubnet`, with a Standard static public IP. The default subnet is
`10.10.3.0/26`; override the Bicep parameter `bastionSubnetPrefix` with a
non-overlapping subnet inside the VNet, at least /26 in size. The VM NSGs
allow this subnet to reach Windows VMs on TCP 3389 and ROUTER01 on TCP 22.
The VMs themselves do not receive public IPs.

Verify Bastion connectivity before the event. The existing-lab path does not
modify or upgrade Bastion, so existing labs need a separately planned change.
Review
Azure's [upgrade guidance](https://learn.microsoft.com/en-us/azure/bastion/upgrade-sku)
first. An upgrade can interrupt sessions, incurs additional charges, and
cannot be downgraded without recreating Bastion.

After deployment, an administrator creates a link for JUMPSTOR01 under the
Bastion resource's **Shareable links** page and sets an expiration time. Send
the link and Windows credentials securely to the team. Participants open the
link in a browser and sign in to the VM without Azure portal or Entra ID
accounts. Links are not created automatically and do not contain credentials;
delete them after use. See Microsoft's
[shareable-link instructions](https://learn.microsoft.com/en-us/azure/bastion/shareable-link).
RDP and SSH require enabled guest services, appropriate guest firewall rules
and account permissions. JUMPSTOR01's Remote Desktop Session Host supports
multiple user sessions; Bastion itself does not change Windows session limits.

For VMConnect from Hyper-V Manager on JUMPSTOR01, the host NSGs allow TCP 2179
from JUMPSTOR01's private IP to HV01 and HV02. Verify the Windows host firewall,
account permissions and live connectivity separately. On JUMPSTOR01, run
`Test-NetConnection HV01 -Port 2179` and repeat for HV02.

## Participant accounts and Remote Desktop Services

The hook creates domain accounts `labuser01` through `labuser06` with the
same initial password entered for `azd up` and adds them to Domain Admins.
Sign in as, for example, `CONTOSO\labuser01` (or use the configured NetBIOS
domain name). Domain Admins have full control of the lab, and this password
also controls the VM and router administrators. Use a unique password for
each team and only provide it to trusted participants in isolated, disposable
labs. Distribute credentials securely.

The hook refuses to adopt existing accounts with the same names unless they
carry the lab participant marker and are enabled. Reruns do not reset existing
accounts' passwords; changing the deployment password will not update them.
Resolve account conflicts and password changes explicitly before the event.

JUMPSTOR01 receives the RD Session Host role, Hyper-V Manager and PowerShell
tools, and Failover Cluster Manager and PowerShell tools; it does not receive
the Hyper-V or Failover Clustering server roles. RDS can require a restart.
Test six simultaneous sessions and management connectivity before the event;
JUMPSTOR01 also serves iSCSI and its default 2-vCPU, 8-GiB size may need
increasing.

The hook does not configure an RD licensing server or install RDS CALs. A new
session host has a 120-day technical grace period without a licensing server;
this is not a guarantee of license-free use. Confirm applicable licensing
with your licensing contact before the event. See
[RDS CAL guidance](https://learn.microsoft.com/en-us/windows-server/remote/remote-desktop-services/rds-client-access-license).

## ISO share

The post-provision hook creates `C:\ISO` on JUMPSTOR01 and shares it as
`\\JUMPSTOR01\ISO`. Domain Users and the HV01/HV02 computer accounts have read
access; local administrators have full access, and SYSTEM has NTFS full
access. The share firewall rule permits TCP 445 from DC01 and both Hyper-V
hosts; Azure NSGs also restrict inbound sources. Other clients need separately
reviewed network access even if their domain accounts have share permissions.

The hook downloads the English x64
[Windows Server 2025 evaluation](https://www.microsoft.com/en-us/evalcenter/download-windows-server-2025)
and [Ubuntu Server 26.04.1 LTS](https://releases.ubuntu.com/26.04/) ISOs,
approximately 11 GB in total. The Windows evaluation expires after 180 days;
review its license before use. Ubuntu is checked against Canonical's published
SHA-256. Microsoft does not publish an official whole-file SHA-256 for the
pinned evaluation ISO; that download uses Microsoft's HTTPS endpoint and is
checked for its expected size and ISO signature, not a publisher checksum.

Existing matching files are reused; mismatched files, permissions or shares
cause an explicit failure instead of being overwritten. Allow sufficient
free space on JUMPSTOR01's C: drive and time for the downloads. Existing labs
do not automatically receive the new NAT Gateway; provide and verify an
approved outbound path before rerunning the post-provision hook.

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
existing VM accounts are not renamed. It restarts DC01 as needed, refreshes
other VMs' DNS when necessary, and joins and restarts the Windows members in
parallel. It waits for every member's domain secure channel before installing
Hyper-V, and restarts the hosts after feature installation. It also checks each
host's features and VMMS service. This parallel workflow has not yet been
timed or validated end to end on Azure.

## Optional automated overlay proof

The overlay stage is experimental and has **not** been validated end to end on
Azure. It creates local, non-clustered proof VMs, not CSV-backed cluster
roles. Before enabling it, inspect [networking](networking.md), especially
the wildcard WinNAT risk. The stage refuses to proceed if another VM uses
either proof switch; it will not delete, adopt or replace conflicting VMs.

When no image is configured, interactive `azd up` and `azd provision` prompt
to enable the proof and accept the wildcard mapping. Answering yes selects the
pinned [Debian 12 generic image](https://cloud.debian.org/images/cloud/bookworm/20260510-2474/)
and saves its publisher's SHA-512 digest to the selected azd environment.
The selection persists for later runs. Answering no leaves the proof disabled.
Without an interactive console or with `AZD_NON_INTERACTIVE=true`, the prompt
is skipped and the proof is not enabled. Existing image settings are retained.

The automation currently supports only the documented default topology and
UDP 4789/VNI 100. It checks the workload UDR, router IP forwarding and the
two host NSG peer rules before changing guest networking. The NSG check is
configuration validation, not a substitute for testing effective packet
filtering. For new proof VMs, NoCloud seeds configure the local `adminuser`
account with the password supplied during `azd up`, for console login; they
do not enable SSH password login or remove existing accounts or keys from the
supplied image. Existing proof VMs keep their current seeds and credentials.
The seeds contain password hashes readable by guest root and host administrators.
The generalized Gen2 image must
already contain cloud-init, systemd, Python 3, iproute2, iptables, curl and
ping, and support Hyper-V Secure Boot. The hosts must be able to reach the
image URL; the new NAT Gateway is attached only to the infrastructure subnet,
not the Hyper-V hosts' management subnet.

Install the local Python dependency before opting in:

```powershell
python -m pip install -r .\scripts\networking\requirements.txt
```

To use a different image, obtain its SHA-512 digest from a trusted source,
such as the publisher's checksum list. Check that the chosen image meets the
requirements above; automated startup has not been validated end to end.

For a custom image or non-interactive opt-in, set a non-secret HTTPS image URL
and, after reviewing the wildcard mapping:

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

Successful proof VMs and verified images can be reused. Existing proof VMs
are not reconfigured when the password changes, and VMs created with the
previous no-login seed remain without a newly configured account. On interrupted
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
If Azure repeatedly returns HTTP 401, check the selected subscription and
refresh Azure CLI authentication with `az login` before retrying.

The [checked Run Command helper](../scripts/deploy/invoke-vm-script.ps1)
uses Azure VM Run Command to run a local PowerShell script on a Windows VM.
It requires the guest script to emit `NESTED_HV_STEP_SUCCEEDED` as a complete
line and fails if Azure CLI fails, guest stderr is non-empty, or the marker is
missing. Only use it with scripts that do not contain or print credentials;
Run Command stores script and output data on the VM. For a read-only guest
readiness check, for example:

```powershell
.\scripts\deploy\invoke-vm-script.ps1 -SubscriptionId <subscription-id> -ResourceGroup <team-resource-group> -VmName HV01 -ScriptPath .\scripts\validation\get-guest-readiness.ps1
```

Azure may install or update its Run Command extension. The helper does not
orchestrate reboots or the lab deployment.

New VNets use the configured DC01 IP as their DNS server from creation.
Resolution through DC01 is unavailable until it is promoted and its DNS
service is ready; validate VM agent and extension startup in your environment.
The hook checks DC and router DNS readiness, then checks each Windows member's
DNS in the same Run Command as its domain join. It updates VNet DNS after DC
readiness if an existing lab has different settings, and restarts members if
their DNS configuration needs refreshing before retrying the join. Domain joins
and Hyper-V installation may require separate restarts. Do not use Azure DNS
as an alternate AD resolver. The `configure-dns.ps1` helper sets DC01's client
DNS, AD-integrated zones and Azure DNS forwarder; Windows domain members register
their own A/PTR records after they join.

## Manual components (not a complete deployment)

The scripts are not automatically copied to the VMs. Transfer the required
scripts through an approved private path, or use a properly secured remote
PowerShell session that can access them. Run the following in elevated sessions
on the indicated servers, using the paths where you placed the scripts:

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
After `azd up`, verify the persistent iSCSI sessions and compare the disk
unique IDs on HV01 and HV02. The bootstrap only formats JUMPSTOR01's single
non-system disk whose size matches its attached Azure data disk; it refuses
ambiguous or already-initialized disks that do not match the expected volume.
Take the shared LUN offline on HV02 before running
`initialize-shared-lun.ps1 -DiskUniqueId <id> -Confirm` once on HV01. Never
initialize on both nodes.

On a host run `cluster\validate-cluster.ps1`; inspect the full report,
including reservations, and resolve failures. The cluster creation helper
requires explicit flags `-VerifiedOverlayNetworking` and
`-ReviewedValidationWithoutFailures`; these are operator attestations, not
automatic proof. Witness share configuration runs on DC01, witness and CSV
configuration on a cluster node. Validate these steps and scripts before
relying on them for an event.

For static validation without deployment:

```powershell
az bicep build --file .\infra\main.bicep --stdout | Out-Null
.\scripts\validation\test-static.ps1 -BicepPath <path-to-bicep.exe>
```

Choose a subscription and region with sufficient quota. Inspect availability
and restrictions with `az vm list-skus --location <region> --resource-type
virtualMachines --all` and quota with `az vm list-usage --location <region>`.
Confirm the Server Core SKU with the command in the README. These commands do
not guarantee capacity. Verify your own subscription. Parameterize secrets securely;
avoid putting passwords in shell history or committing `.azure`.
The prompted `adminPassword`, or the optional `ADMIN_PASSWORD` azd environment
setting, supplies the shared password for the Windows VMs, the router's username/password SSH, and console
login on newly created proof VMs; no SSH public key is provisioned. An explicitly set
`ADMIN_PASSWORD` is stored in plaintext in the local azd environment file.
Password authentication and credential reuse increase risk; use a unique lab
password and a private management path. Existing Linux proof VMs and separately
prepared demo guest images retain their own credentials.

## Cost and lifecycle

Five Azure VMs, managed disks, networking, Standard Bastion, the infrastructure
NAT Gateway, its public IP, and outbound data transfer can incur charges. Use the
[Azure pricing calculator](https://azure.microsoft.com/pricing/calculator/)
with your region, sizes, OS, disks, running hours and network services. No
price is assumed. Deallocated VMs stop compute charges, but disks and other
resources, including Bastion, can continue to incur charges until deleted. Stop guests before hosts, storage and
DC; restore infrastructure services before hosts and guests. Validate the
stop and start procedure before relying on it.

`azd down` deletes resources associated with the selected environment and can
permanently destroy VM and disk data. Check the subscription, environment,
resource group and backups before confirmation. Do not delete a shared
resource group. Cleanup of any separately provisioned resources must be
verified independently.
