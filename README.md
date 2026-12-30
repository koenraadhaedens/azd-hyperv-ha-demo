# Experimental nested Hyper-V HA lab

**Experimental; a fresh team deployment has not been tested end to end.**
`azd up` creates billable Azure resources and attempts AD/DNS, domain joins
and Hyper-V installation. Storage configuration, Failover Clustering feature
installation and cluster creation are exercises. The experimental VXLAN
proof is optional and is not enabled by default. A successful automated stage
does not establish that the cluster or networking tests passed.

For an existing lab, the template preserves existing VMs, disks, NICs, VNet,
route table and Bastion rather than redeploying them. An expanded preview
proposed only four targeted host VXLAN rules; this revised deployment has not
been run. See [deployment](docs/deployment.md#current-behavior-and-blockers)
before provisioning.

Microsoft states that [nested virtualization isn't suitable for Windows
Server Failover Clustering](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/nested-virtualization).
This is an experimental learning exercise, not a supported production
architecture. An initial Azure deployment failed after creating five VMs; it
did not configure the lab. Overlay, storage reservation, cluster and migration
have not been validated.

## What is implemented

* [Subscription-scoped Bicep](infra/main.bicep) models private DC01, HV01,
  HV02, STORAGE01 and ROUTER01 VMs, a storage data disk, VNet, UDR and NSGs.
  Windows and Linux VMs share one secure administrator password parameter;
  the router uses username/password SSH without provisioning a public key.
  The VMs have no public IPs; the Basic Bastion template has a public IP.
* The template adds Basic Azure Bastion with a dedicated `10.10.3.0/26`
  subnet. Its subnet is allowed to reach Windows VMs on TCP 3389 and the
  router on TCP 22. Basic Bastion exists in the current lab; connectivity
  through it has not been tested.
* HV01 and HV02 use `MicrosoftWindowsServer:WindowsServer:2025-datacenter-core-g2:latest`.
  This is Server Core, not a vCPU limit. The image was available in East US 2,
  and both deployed host guests reported Server Core. Verify the SKU in your region with
  `az vm image list --location <region> --publisher MicrosoftWindowsServer --offer WindowsServer --sku 2025-datacenter-core-g2 --all`.
  Availability can vary by subscription and region.
* [Networking helpers](scripts/networking) set up an experimental WinNAT
  **VXLAN transport only**, Linux endpoint VMs and a Linux VXLAN bridge.
  Cross-host transport and MAC learning passed in a manual experiment;
  automated provisioning, guest mobility and native Azure workload routing
  remain unverified. See [networking](docs/networking.md).
* The post-provision hook attempts to promote DC01 into `contoso.local`,
  configure DNS, join the three Windows members and install Hyper-V on the
  hosts. The members' secure channels and both
  hosts' installed features and VMMS services passed checks on an existing
  deployment. Local nested endpoint and proof guests were started manually.
* Individual [domain](scripts/domain), [Hyper-V](scripts/hyperv),
  [storage](scripts/storage), [cluster](scripts/cluster),
  [validation](scripts/validation) and [demo](scripts/demos) scripts cover
  parts of the intended workflow. Most remain untested on Server 2025.

See [architecture](docs/architecture.md), [networking](docs/networking.md),
[deployment](docs/deployment.md), [instructor guide](docs/demo-guide.md) and
[known limitations](docs/known-limitations.md). DC01, STORAGE01, ROUTER01 and
each host-local Linux endpoint are independent single points of failure.

## Team quick start

After signing in with `az login` and `azd auth login`, run in a fresh checkout:

```powershell
azd up
```

When prompted for the environment name, enter a **unique team identifier**
such as `hackathon-team1`; the resource group is `rg-hackathon-team1`.
Choose the subscription and location and enter a unique password when
prompted. Both Windows and Linux administrator usernames are `adminuser`.
Record the password securely. Multiple teams can reuse the IP ranges in separate,
unpeered VNets. Agree on unique names across the entire subscription: the
same name refers to the same lab, not a second copy.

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
CLI, Azure CLI with Bicep, PowerShell 7, DNS and VM provisioning access;
a licensed, generalized Gen2 Windows guest
VHDX and a separately prepared Gen2 Linux endpoint VHDX. No VM images are
included. Never reuse an Azure Marketplace VM VHD without confirming its
licensing and distribution rights. Server Core is managed remotely using
PowerShell, Windows Admin Center or RSAT, not a local desktop.
Password-based SSH and a shared administrator password increase risk and are
intended only for this isolated lab. Use a unique password for each deployment,
keep SSH reachable only through a private management path, and rotate any
password previously shared in chat.

The default is two `Standard_D8s_v7` Hyper-V hosts with 8 vCPUs and 32 GiB
each; DC01, STORAGE01 and ROUTER01 default to `Standard_D2s_v7`. This
deviates from the originally requested Dsv5 sizes because those sizes and
`Standard_B2s` were unavailable to the selected subscription in East US 2.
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
