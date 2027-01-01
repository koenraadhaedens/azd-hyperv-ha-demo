# Day 1 hackathon: build and operate a Hyper-V lab

## Mission

Your team is a virtualization operations team moving from VMware to Hyper-V.
Inventory two hosts, design a safe virtual network, deploy a nested VM and
demonstrate that you can manage and troubleshoot it. Work in your team's
isolated lab, not a production environment.

**Time:** 13:00-15:00 and 15:15-16:10; review at 16:10.
**Scoring:** 100 points; evidence and explanations count as much as the
configuration. Use Hyper-V Manager and PowerShell where available. Windows
Admin Center is optional if the instructor has provided it.

## Before you start

The instructor provides the team lab, its access path and credentials, a
licensed guest installer or prepared Gen 2 VHDX, and any scripts needed on
the machines. Scripts in this repository are not automatically copied to
the servers. Confirm guest licensing and activation requirements.

| Component | Purpose | Default |
|---|---|---|
| JUMPSTOR01 | Management desktop, iSCSI target and ISO share | `10.10.1.10` |
| DC01 | Active Directory, DNS and potential witness | `10.10.0.10` |
| HV01 / HV02 | Hyper-V hosts, Windows Server Core | `10.10.0.11` / `10.10.0.12` |
| ROUTER01 | Optional experimental overlay gateway | `10.10.1.20` |

These are defaults, not proof that provisioning succeeded. Older labs may
use `STORAGE01` instead of JUMPSTOR01. Sign in through the instructor's
approved private access path, typically to JUMPSTOR01 with an assigned
`CONTOSO\labuserXX` account. Get the password securely; never put it in
your evidence. Hosts are Server Core: manage them remotely from JUMPSTOR01
or use an elevated PowerShell session on the host. Hyper-V Manager connects
to the *hosts*, not to the jump server as a Hyper-V host.

The provisioning hook attempts to configure domain membership, Hyper-V,
iSCSI and `\\JUMPSTOR01\ISO`; verify them. The cluster, CSV and nested
guest OS are **not** prebuilt by default. ISO downloads and management
access also need verification. Agree on unique VM and switch names with
your instructor and record the actual names and addresses in your notes.

> **Safety:** Do not change host management NICs, DNS, domain settings,
> iSCSI, existing switches or the shared disk. Do not initialize or format
> the shared LUN on either host today. An internal switch is local to one
> Hyper-V host; it is not automatically connected to the other host or
> Azure. Never attach guests to an external switch and assume Azure will
> forward their MAC addresses. The optional VXLAN overlay is experimental
> and is not required for today's core challenges.

## Rules and evidence

* Divide roles (operator, investigator, evidence keeper); rotate after each
  challenge. Ask the instructor before restarting a host or changing
  anything outside your team's assigned lab.
* Capture a brief command output, screenshot or observation for every
  acceptance criterion. Record the machine and time. Mask credentials and
  other sensitive information.
* When blocked, record the error, what you checked and the impact; ask the
  instructor rather than guessing or changing shared infrastructure.
  Partial credit is available for sound diagnosis.
* Keep the VM and your notes for Day 2. Don't remove infrastructure or
  call `azd down`; the instructor controls cleanup.

## Round 1: discover and design (13:00-13:25, 20 points)

1. Connect to JUMPSTOR01, open Hyper-V Manager and add both hosts. Use
   PowerShell to inventory host names, VM switches, VMs and available memory.
   Verify domain/DNS and connectivity to both hosts.
2. Draw a small diagram showing the management plane, both Hyper-V hosts,
   the storage server, the DC and your proposed nested guest network.
   Label which connections are real today and which are only planned.
3. Give three VMware-to-Hyper-V comparisons, including a virtual switch and
   a management tool; name one important difference or caveat for each.

**Accept:** both hosts are visible in the management tool and inventory, or
you have documented a blocker; the diagram identifies the Server Core hosts
and distinguishes Azure management networking from the nested network.

**Hints:** `Get-VMHost`, `Get-VMSwitch`, `Get-VM`, `Get-CimInstance
Win32_OperatingSystem` and `Test-NetConnection` are starting points. Use
`-ComputerName` where supported, or run the commands in a host session.

## Round 2: network and VM delivery (13:25-14:25, 35 points)

1. On **HV01**, create a uniquely named **internal** switch for your
   team's Day 1 test. Inspect its type and associated host virtual adapter.
   Explain internal, private and external switch types and how VLAN tagging
   differs from choosing a switch type. Do not tag an existing adapter or
   assume the lab has a VLAN-capable upstream network.
2. Create a uniquely named Generation 2 VM on HV01 with a dedicated virtual
   disk and sensible CPU and memory settings for the available capacity.
   Attach it to your new switch. Use the instructor-provided installer ISO
   or a properly licensed, prepared VHDX; do not modify the source image.
   For an ISO installation, attach the ISO from the host-accessible share
   and complete OS installation. Check the ISO path from HV01; share access
   from the jump server alone does not prove host access. If using a Linux
   guest, select the appropriate secure-boot template or follow the
   instructor's image instructions.
3. Start the guest and connect through VMConnect. Verify the guest OS is
   responsive. Configure a test IP in an instructor-approved, non-overlapping
   range. To demonstrate local networking, configure the corresponding
   host-side adapter with a different address in that range and test between
   the host and guest; use a guest service or firewall rule that permits the
   test. Record and restore any temporary rule you add.
4. Inspect the VM's disks, network adapter and settings in both a graphical
   tool and PowerShell. Identify where its files actually reside.

**Accept:** show a running guest console, VM configuration, disk path and
a successful local host-to-guest test. Show the switch and both test IPs.
Explain why this does **not** prove cross-host or Azure connectivity.
If the guest image or licensing is unavailable, design the VM and document
the blocker; do not claim a running guest.

**Hints:** `Get-VMSwitch`, `Get-VMNetworkAdapter`, `Get-VMHardDiskDrive`,
`Get-NetAdapter`, `Get-NetIPAddress`, `Test-NetConnection`. An internal
switch also creates a host virtual NIC; do not select the physical Azure NIC.

## Round 3: lifecycle and recovery (14:25-15:00, 20 points)

1. Record VM state, memory, CPU, disk path and guest identity. Make a
   checkpoint of **your VM only** after confirming guest readiness.
2. Inside the guest, create a small, non-sensitive marker file. Apply the
   checkpoint and confirm that the marker is absent. Record the result.
3. Remove any remaining exercise checkpoint using Hyper-V Manager or
   PowerShell; allow the merge to finish and verify the VM disk state.
   Explain why checkpoints are not a backup and when production and
   standard checkpoints differ.

**Accept:** before/after evidence for the marker, checkpoint list and disk
state, plus an explanation of the potential data loss from applying a
checkpoint. Do not delete `.avhdx` files manually.

**Hints:** `Get-VMSnapshot`, `Checkpoint-VM`, `Restore-VMSnapshot` and
`Remove-VMSnapshot`. A checkpoint restore can revert guest changes and
interrupt its workload; never apply it to another team's VM.

## Round 4: troubleshoot and hand over (15:15-16:10, 25 points)

1. Record a known-good baseline for your VM's power state, switch attachment,
   host/guest test IPs and connectivity.
2. With your partner's agreement, **disconnect only your own VM's virtual
   network adapter from its switch**. The other partner diagnoses the
   connectivity failure using the baseline and restores the original
   attachment. Don't change the host's management adapter or firewall.
3. Verify that the local connectivity test succeeds again. Capture the
   symptom, two checks, root cause, correction and retest.
4. Produce a short handover: inventory, VM name and location, network
   diagram, checkpoint status, and a proposed approach for moving the
   workload to shared storage and making it highly available on Day 2.
   State at least two prerequisites you have not yet verified.

**Accept:** a reproducible failure and successful retest, and a handover
that does not confuse a running standalone VM with a clustered role.

## Review at 16:10

Demonstrate the running VM and recovered connectivity in two minutes.
Explain one VMware comparison, one troubleshooting lesson and what must
change before this workload can survive a host failure.

### Instructor preparation

Before participants arrive, verify access and management tools, host memory,
VMConnect permissions and TCP 2179, ISO or image availability, licensing,
and sufficient storage. Test RDS licensing and simultaneous sessions if used.
The deployment and nested cluster are experimental, and runtime behavior is
not guaranteed. See [deployment](deployment.md), [architecture](architecture.md)
and [known limitations](known-limitations.md). Provide a separate isolated
lab per team and an approved test subnet.
