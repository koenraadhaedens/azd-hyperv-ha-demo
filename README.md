# Experimental nested Hyper-V HA lab

Deploy an isolated Azure environment for each team to practise Hyper-V and
Windows Server Failover Clustering. `azd up` provisions the infrastructure
and attempts to configure AD DS, DNS, domain membership, Hyper-V, the iSCSI
target and persistent host connections.
Failover Clustering installation, shared-LUN initialization and cluster creation
remain team exercises.
During provisioning, an interactive prompt offers to enable the experimental
VXLAN proof after reviewing its wildcard WinNAT risk.

Microsoft states that [nested virtualization isn't suitable for Windows
Server Failover Clustering](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/nested-virtualization).
This is an experimental learning exercise, not a supported production
architecture. End-to-end team deployment, optional overlay automation,
storage reservations, clustering and migration are not validated; trainers
must verify the required functionality in their own environment.

## Lab components

* [Subscription-scoped Bicep](infra/main.bicep) models private DC01, HV01,
  HV02, JUMPSTOR01 and ROUTER01 VMs, a storage data disk, VNet, UDR and NSGs.
  Windows and Linux VMs share one secure administrator password parameter;
  the router uses username/password SSH without provisioning a public key.
  The VMs have no public IPs; Bastion and the infrastructure subnet's NAT
  Gateway each have a public IP. The NAT Gateway incurs additional charges.
* The template adds Standard Azure Bastion with shareable links enabled and a
  dedicated `10.10.3.0/26` subnet. Its subnet is allowed to reach Windows VMs
  on TCP 3389 and the router on TCP 22. Create links separately and verify
  browser connectivity before the event.
* HV01 and HV02 use `MicrosoftWindowsServer:WindowsServer:2025-datacenter-core-g2:latest`.
  This is Server Core, not a vCPU limit. Verify the SKU in your region with
  `az vm image list --location <region> --publisher MicrosoftWindowsServer --offer WindowsServer --sku 2025-datacenter-core-g2 --all`.
  Availability can vary by subscription and region.
* [Networking helpers](scripts/networking) set up an experimental WinNAT
  **VXLAN transport only**, Linux endpoint VMs and a Linux VXLAN bridge.
  Automated provisioning, guest mobility and native Azure workload routing
  require independent validation. See [networking](docs/networking.md).
* The post-provision hook attempts to promote DC01 into `contoso.local`,
  configure DNS, join the three Windows members, create six lab domain
  administrators, install RDS and management tools on JUMPSTOR01, and install
  Hyper-V on the hosts. It also prepares `\\JUMPSTOR01\ISO` with Windows Server 2025 evaluation
  and Ubuntu Server 26.04.1 LTS installation ISOs. New VNets use DC01 for DNS
  from creation, so resolution through DC01
  is unavailable until it is ready. A successful hook does not validate the
  optional overlay or cluster.
* Individual [domain](scripts/domain), [Hyper-V](scripts/hyperv),
  [storage](scripts/storage), [cluster](scripts/cluster),
  [validation](scripts/validation) and [demo](scripts/demos) scripts
  support the exercises. Validate the scripts before presenting them.

See [architecture](docs/architecture.md), [networking](docs/networking.md),
[deployment](docs/deployment.md), [instructor guide](docs/demo-guide.md) and
[known limitations](docs/known-limitations.md). DC01, JUMPSTOR01, ROUTER01 and
each host-local Linux endpoint are independent single points of failure.

## Team quick start

After signing in with `az login` and `azd auth login`, clone the repository
and deploy:

```powershell
git clone https://github.com/koenraadhaedens/azd-hyperv-ha-demo
cd azd-hyperv-ha-demo
# Required only if enabling the optional VXLAN proof:
python -m pip install -r .\scripts\networking\requirements.txt
azd up
```

When prompted for the environment name, enter a **unique team identifier**
such as `hackathon-team1`; the resource group is `rg-hackathon-team1`.
Choose the subscription and location and enter a unique password when
prompted. Both Windows and Linux administrator usernames are `adminuser`.
The domain accounts `labuser01` through `labuser06` use that same initial
password and have Domain Admin rights in their team's lab. Sharing this password
also gives participants the VM and router administrator password; use only
disposable, isolated labs with trusted participants. Record it securely and
use a different password for each team. Confirm RDS licensing before the event.
Multiple teams can reuse the IP ranges in separate,
unpeered VNets. Agree on unique names across the entire subscription: the
same name refers to the same lab, not a second copy.
New optional Linux proof VMs also use `adminuser` and this password for console
login; existing proof VMs retain their original credentials.

In an existing checkout, `azd up` uses its currently selected environment
instead of prompting for a new one. Use `azd env new hackathon-team2` first
to select a new team, and check the selection before every `azd up` or
`azd down`. See [deployment](docs/deployment.md) for limitations, optional
overlay setup, and safe retries.

Do not create or commit a pre-filled `.env`. Azure Developer CLI generates
and uses its own ignored local `.azure/<environment>/.env` and configuration;
this is normal azd state and cannot be omitted from this workflow. The router
NIC ID is an output calculated from the deployed resources, not an input.

## Prerequisites

Azure subscription and resource-group deployment permissions; Azure Developer
CLI, Azure CLI with Bicep, PowerShell 7, DNS and VM provisioning access.
For nested guest and overlay exercises, obtain appropriately licensed,
generalized Gen2 images; none are included. Never reuse an Azure Marketplace
VM VHD without confirming its licensing and distribution rights. Server Core
is managed remotely using PowerShell, Windows Admin Center or RSAT, not a local
desktop.
Password-based SSH and a shared administrator password increase risk and are
intended only for this isolated lab. Use a unique password for each deployment
and keep SSH reachable only through a private management path.

The default is two `Standard_D8s_v7` Hyper-V hosts with 8 vCPUs and 32 GiB
each; DC01, JUMPSTOR01 and ROUTER01 default to `Standard_D2s_v7`.
[Dsv7 documentation](https://learn.microsoft.com/en-us/azure/virtual-machines/sizes/general-purpose/dsv7-series)
lists nested virtualization support. Check regional availability, quota,
capacity and guest memory headroom. Azure controls virtualization exposure;
do not call `Set-VMProcessor` on the Azure host. The template uses Standard
security, as described in [Azure nested Hyper-V guidance](https://learn.microsoft.com/en-us/troubleshoot/azure/virtual-machines/windows/troubleshoot-vm-by-use-nested-virtualization).

## Static validation

```powershell
az bicep build --file .\infra\main.bicep --stdout | Out-Null
.\scripts\validation\test-static.ps1 -BicepPath <path-to-bicep.exe>
```

Compilation and static assertions do not prove Azure deployment or runtime
behavior. `azd deploy` does not run `postprovision`; neither command completes
the cluster. `azd down` can permanently destroy data; review the selected
environment and confirmation prompt before using it.
