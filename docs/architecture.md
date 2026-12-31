# Lab architecture

## Deployment scope

Each team receives five Azure VMs in a separate resource group and VNet. The
post-provision hook configures AD DS, DNS, domain membership and Hyper-V. It
creates six lab domain administrators and installs an RDS session host and
Hyper-V and Failover Clustering management tools on JUMPSTOR01.
It also configures the JUMPSTOR01 iSCSI target and persistent connections from
both hosts, plus an ISO share with installer downloads. Shared-LUN
initialization and the failover cluster are exercises.
Overlay configuration is optional and requires separate setup and verification.

The following diagram shows the intended optional overlay:

```text
Azure workload -- UDR 172.20.10.0/24 --> ROUTER01 (Linux VXLAN gateway)
                                                 | UDP 4789
                         HV01 underlay mapping ---+--- HV02 underlay mapping
                              |                          |
                      local Linux endpoint       local Linux endpoint
                              |                          |
                         VM-Overlay                 VM-Overlay
```

Default VNet: `10.10.0.0/16`, management `10.10.0.0/24`, infrastructure
`10.10.1.0/24`, workloads `10.10.2.0/24`, DC `10.10.0.10`, hosts
`10.10.0.11`/`.12`, storage `10.10.1.10`, router `10.10.1.20`. Overlay:
`172.20.10.0/24`, gateway `172.20.10.1`, VNI 100, UDP 4789.

The proposed endpoint transport uses a separate internal Hyper-V switch and
host WinNAT with a static UDP mapping. It translates **only the encapsulated
VXLAN endpoint traffic**, never overlay guest addresses. Overlay frames
remain inside an internal switch; MAC spoofing is enabled only on the Linux
endpoint's internal-switch adapter, not on an Azure NIC. The approach is
experimental and not validated end to end: inbound mapping, source translation, FDB learning,
MTU, IP retention and Azure routing must all pass live tests. See
[networking](networking.md). A Linux gateway and a local endpoint per host are
single points of failure, not HA networking.

The workload subnet alone has the overlay UDR. The template includes Standard
Azure Bastion with shareable links enabled in `AzureBastionSubnet`
(`10.10.3.0/26`), with a Standard static public IP for browser-based access.
Links must be created separately. VM NICs have no public IPs. Windows NIC
NSGs allow Bastion RDP on TCP 3389, and the router NSG allows Bastion SSH on
TCP 22. Verify access before the event.
New infrastructure subnets also receive a Standard NAT Gateway and public IP
for outbound connectivity, including JUMPSTOR01's ISO downloads. The router's
NSG still restricts its egress. Existing lab VNets are not modified to add NAT.

The router NIC has Azure IP
forwarding and an NSG restricted to known underlay peers, workload/overlay
forwarding, private SSH, DNS to DC01 and HTTPS to Azure Storage. Other subnets
have no overlay route. Windows NICs
use private addresses and restrict inbound sources to configured lab peers
and management prefix; RPC dynamic port ranges remain broad for Windows
clustering. Egress, DNS, VM Agent reachability, NSGs and host firewalls need
live verification. No VPN or private administrator workstation is provisioned.
Both host NIC NSGs allow TCP 2179 from JUMPSTOR01 for VMConnect. Windows
firewall rules and account permissions must also allow the connection.

`HVCLUSTER01` is proposed as a distributed management name using node
addresses, not a floating address assumed to move between Azure NICs. The
[New-Cluster documentation](https://learn.microsoft.com/en-us/powershell/module/failoverclusters/new-cluster?view=windowsserver2025-ps)
describes the Distributed management point. DNS, client behavior and the
cluster's AD computer object must be verified in the target environment.

## Gates before runtime use

1. Establish and capture bidirectional VXLAN traffic through WinNAT, verify
   ARP/MAC learning, Azure workload access in both directions, MTU and
   unchanged guest IP after a host move.
2. Verify AD/DNS, both Server Core hosts, target identity, shared disk
   visibility and SCSI persistent reservations. Never initialize the LUN
   independently on both nodes.
3. Review the complete `Test-Cluster` report. The supplied cluster creation
   helper requires explicit operator attestations, not an automated proof.
4. Configure witness and CSV, prepare legally sourced guest VHDXs, then verify
   guest networking and planned/unplanned behavior.

AD/DNS, storage target and gateway are each a single point of failure.
