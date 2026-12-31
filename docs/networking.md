# Isolated networking proof of concept

## Safety and scope

The host helpers can create an internal underlay switch, WinNAT UDP mapping,
and a Linux endpoint VM from your prepared VHDX. The endpoint helper does not
configure the Linux OS, provide images, or establish an administration path.
Do not run these commands on a shared or production machine. They
modify network links and, for the gateway, the running system's IPv4
forwarding setting. The VXLAN helper refuses to overwrite an existing
`br-poc` or `vx-poc`; the router service checks matching existing settings.

Each of three dedicated Linux systems needs `ip`, `bridge`, `sysctl`, root,
and an IPv4 underlay address actually assigned to its underlay interface.
Each underlay must route to both peers. For each nested endpoint, attach a
second adapter to its Hyper-V internal `VM-Overlay` switch. That adapter must
be unaddressed and must not be the underlay. The gateway has no overlay-facing
physical NIC: it routes between its VXLAN bridge and its underlay.

The endpoint underlay remains an experimental risk. Do **not** attach a
nested adapter to an external switch and assume its MAC works on Azure NICs.
The host WinNAT helper maps only UDP transport to the endpoint; it does not
NAT overlay guests. Do not substitute per-host guest NAT for the overlay.

### Transport and security

The supplied underlay helper uses a wildcard external UDP mapping and
requires explicit `-AllowWildcardExternal` consent. It computes a prefix
covering both peers; that prefix can include other addresses and is not
equivalent to restricting the mapping to two individual peers. Apply and
verify the Azure NSG, host firewall and Linux endpoint firewall rules for
the intended peers. Do not rely on the mapping alone as an access control.

The router and each host-local endpoint are single points of failure. No NAT
Gateway is included; provide a policy-approved outbound path when required.
See the [deployment guide](deployment.md) for opt-in requirements and
conflict checks. Overlay automation has not been validated end to end.

New optional proof guests and endpoints use the local account `adminuser` and
the password supplied during `azd up` for console login. SSH password login is
not enabled by the seed. Existing proof VMs retain their existing seeds and
credentials; rerunning the setup does not add or update their accounts.
Use a trusted, generalized image: cloud-init does not remove existing accounts
or authorized keys. The seed contains a password hash that guest root and
host administrators can access. Reusing the lab administrator password in
these guests increases risk; use this setup only in an isolated lab.

To check two existing proof guests without adopting, replacing or changing
them, specify their exact Hyper-V VM names:

```powershell
.\scripts\validation\test-existing-overlay.ps1 -SubscriptionId <subscription-id> -ResourceGroup <resource-group> -Location <location> -GuestOneName <HV01-guest> -GuestTwoName <HV02-guest>
```

The check reads their serial probe output and runs router-initiated ping, TCP
and 1450-byte DF IPv4 tests through temporary Azure managed Run Commands.
It requires the expected gateway and cross-host guest success markers in one
probe cycle. It does not independently verify guest source IPs, Azure
workload routing, firewall effectiveness, or migration.

The endpoint service uses `ensure-endpoint.sh` to accept a matching existing
VXLAN configuration or reject partial or conflicting devices. It does not
repair conflicts or independently prove packet filtering.

On each host, the intended independent underlay examples are
`192.168.241.0/24` on HV01 and `192.168.242.0/24` on HV02. Verify that
these do not overlap any existing routes, WinNAT or networks:

```powershell
# On HV01, with Hyper-V installed and VM-Overlay already created:
.\scripts\networking\configure-host-underlay.ps1 -ExternalIp 10.10.0.11 -InternalPrefix 192.168.241.0/24 -GatewayIp 192.168.241.1 -EndpointIp 192.168.241.2 -PeerIps 10.10.0.12,10.10.1.20 -AllowWildcardExternal
.\scripts\networking\create-endpoint.ps1 -PreparedLinuxVhdx C:\Images\endpoint.vhdx
# On HV02 use ExternalIp 10.10.0.12, prefix 192.168.242.0/24,
# gateway 192.168.242.1, endpoint 192.168.242.2 and peers 10.10.0.11,10.10.1.20.
```

In the Linux guests, manually set the underlay adapter to its endpoint IP and
the host's internal gateway. Keep the second adapter unaddressed and connect
it to `VM-Overlay`. Both Linux VHDXs need unique identities. Supply a
separately licensed/prepared image and a secure way to administer it. The
helpers do not configure or start the VM and do not persist Linux networking.
`prepare-linux-image.ps1` can download a raw image or a `tar.xz` containing
only `disk.raw`, verify a caller-supplied SHA-512 digest, and convert it to a
local VHDX. Its input digest must come from a trusted source. It does not
create a cloud-init seed or provision the guest.

## Configuration after underlay reachability is proven

Transfer `scripts/networking/configure-vxlan.sh` through an approved private
path. Examples are parameter patterns, not known-working Azure addresses:

```bash
# Endpoint 1: eth0 has 192.168.241.2, eth1 is the internal-switch adapter.
sudo bash configure-vxlan.sh endpoint eth0 192.168.241.2 eth1 10.10.0.12 10.10.1.20
# Endpoint 2: eth0 has 192.168.242.2.
sudo bash configure-vxlan.sh endpoint eth0 192.168.242.2 eth1 10.10.0.11 10.10.1.20
# Router: eth0 has 10.10.1.20.
sudo bash configure-vxlan.sh gateway eth0 10.10.1.20 172.20.10.1/24 10.10.0.11 10.10.0.12
```

For a persistent router service, transfer `configure-vxlan.sh`,
`ensure-router.sh`, and `install-router.sh` together, then run:

```bash
sudo bash install-router.sh eth0 10.10.1.20 172.20.10.1/24 10.10.0.11 10.10.0.12
```

The installer refuses conflicting existing files, and the service rejects
existing VXLAN devices that do not match its settings. It does not configure
Azure NSGs, endpoint VMs, or workload routes.

These commands alone do not prove that WinNAT or the required security
filtering works in another Azure environment. The first address after the
interface is local to each Linux machine; peer
addresses are the **host external IPs** of the other endpoint VMs. Configure host and
Azure firewalls to allow only UDP 4789 between these exact peers and allow
only the specific test traffic between the overlay and workload. This helper
does not alter firewall rules or configure Azure NSGs. The supplied Bicep NSG
assumes the router observes `10.10.0.11` and `10.10.0.12` as peer addresses;
change it if a proven transport uses different addresses.

Configure each guest with a unique overlay IPv4 address, gateway
`172.20.10.1`, and MTU 1450. For a 1500-byte IPv4 underlay, 1450 leaves room
for VXLAN, UDP, outer IP and inner Ethernet headers. Verify path MTU; use a
smaller value if any hop requires it. Azure documents a
[1500-byte default MTU](https://learn.microsoft.com/en-us/azure/virtual-network/how-to-virtual-machine-mtu).

## Required evidence

* On both hosts, verify that each nested endpoint adapter attaches to the
  internal switch and that guests attach to the same switch.
* Capture `tcpdump -ni <underlay> udp port 4789` on all three endpoints while
  generating overlay traffic. Confirm packets are encapsulated, not raw guest
  Ethernet frames on Azure NICs. Use `ip -d link show vx-poc`,
  `bridge fdb show`, and `ip neigh` to record VNI, peers, learned MACs, and ARP.
* On guest 1 run `bash test-overlay.sh <guest-interface> <guest-2-ip>`;
  repeat from guest 2 toward guest 1. Its DF test sends a 1450-byte IPv4
  packet. Confirm ARP and both directions, including after neighbour caches
  expire. If a TCP listener is available, pass its port as a third argument
  to test an independently initiated TCP connection from that interface.
* Configure the workload subnet's overlay UDR and Azure router NIC IP
  forwarding, guest OS IPv4 forwarding, and appropriate host firewalls.
  Initiate ping **and TCP connections** from an Azure workload to each guest,
  and independently from each guest to the workload. Record both directions
  and routes (`ip route get`); a single ping reply is not reverse initiation.
  The helper doesn't configure a TCP listener.
* After a real Hyper-V setup exists, capture guest IP and connectivity, live
  migrate, and repeat all tests. Do not equate role restart with live migration.

## Cleanup on the disposable Linux systems

After confirming the names refer only to this lab, delete `vx-poc`
and `br-poc` with `ip link delete`. Deleting the bridge detaches its member
interface. Restore the router's previous `net.ipv4.ip_forward` setting
explicitly; the script does not record it. Restore any manually changed
firewall or guest settings. Do not delete unrelated interfaces.
