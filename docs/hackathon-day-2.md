# Day 2 hackathon: make the workload highly available

## Mission

Your team has been asked to turn yesterday's standalone Hyper-V workload into
a highly available service. Validate the infrastructure, build a two-node
failover cluster with shared storage and a witness, then demonstrate
mobility and recovery. Distinguish a live migration from a restarted VM.

**Time:** 13:00-15:00 and 15:15-16:10; review at 16:10.
**Scoring:** 100 points. Accurate evidence and safe decisions earn credit;
an unsupported or failed prerequisite is not a reason to bypass a gate.

## Starting conditions and safety gates

Use the isolated team lab and Day 1 handover. The intended defaults are
HV01 (`10.10.0.11`), HV02 (`10.10.0.12`), DC01 (`10.10.0.10`) and
JUMPSTOR01 (`10.10.1.10`); your instructor will identify any differences.
JUMPSTOR01 provides the management desktop and iSCSI target; older labs may
use `STORAGE01`. The deployment attempts to configure the iSCSI target and
persistent initiator sessions, but **does not** create the cluster, initialize
the shared LUN or prepare clustered guests. Verify everything.

Use an elevated domain-admin session on the indicated machine. Hosts run
Server Core; use PowerShell on the hosts or management tools from JUMPSTOR01.
Failover Cluster Manager is intended to be available on JUMPSTOR01. Windows
Admin Center is optional if supplied. Scripts are not automatically copied
to the servers. The instructor supplies approved guest media or a prepared
licensed Gen 2 VHDX, access, credentials and any scripts. Do not record
passwords in your evidence.

> **Experimental lab:** Microsoft does not support nested virtualization
> for Windows Server Failover Clustering. The lab's storage reservations,
> optional VXLAN transport, clustering and migration are not validated
> end to end. DC/DNS, iSCSI target, router and per-host endpoints are single
> points of failure. This lab is not a production HA architecture.
>
> **Stop gates:** Never initialize or format a disk until the instructor
> confirms its unique identity on both hosts. Never initialize the shared
> LUN on both nodes. Do not bypass a failed validation or claim that a
> report, script flag or a role move proves end-to-end availability. The
> repository's cluster creation helper requires actual overlay verification
> and a reviewed validation report with no failures. If either is missing,
> stop cluster creation and follow the fallback below.

## Rules, evidence and fallback

* Rotate operator, investigator and evidence keeper. Record each command
  or screenshot with machine, time, observed result and any error. Do not
  expose credentials.
* Ask the instructor before restarting hosts, initializing storage,
  changing quorum, or simulating a failure. Make changes only to your
  assigned disposable lab and VM.
* If a prerequisite fails or the instructor has not verified the optional
  overlay, complete the safe inventory and diagnosis, then use an
  instructor-provided **separately built and verified** cluster for later
  challenges if one is available. Otherwise produce the requested test
  plan and expected evidence without performing destructive steps. Label
  results **observed**, **blocked** or **proposed**; no simulated result
  counts as a successful live test. The instructor can award partial
  credit for a sound plan and documented blockers.
* Preserve the lab for the review. The instructor controls cleanup; do not
  run `azd down`.

## Round 1: readiness and failure domains (13:00-13:25, 20 points)

1. Inventory both hosts, domain/DNS, the iSCSI target and persistent
   sessions. Record host resources and the shared disk's unique ID, bus
   type, size, state and partition style as seen from **both** hosts.
   Do not rely on disk numbers matching between hosts.
2. Install the Failover Clustering feature on both hosts if it is not
   already installed. Check the result; coordinate any requested restart.
3. Draw the cluster's management, storage, guest and witness paths. Mark
   the single points of failure. Explain VMware HA versus Windows Server
   Failover Clustering, and how a witness helps quorum without storing VM
   data.
4. Ask the instructor for evidence that the optional overlay and routing
   have passed the live tests in [networking](networking.md). `VM-Overlay`
   is an internal switch on each host, not by itself a cross-host network.

**Accept:** a two-host inventory and disk-identity comparison, feature
status and diagram, plus an explicit pass/block decision for overlay
readiness. Do not assume a successful deployment proves reservations or
guest connectivity.

**Hints:** `Get-WindowsFeature Failover-Clustering`, `Get-IscsiSession`,
`Get-Disk`, `Get-VMSwitch`, `Test-NetConnection`. The default iSCSI target
is on JUMPSTOR01; investigate missing sessions before touching disks.

## Round 2: validate, cluster and protect storage (13:25-14:25, 35 points)

Proceed only when the instructor approves the disk identity and the overlay
gate. If either fails, use the fallback.

1. Compare the raw iSCSI LUN's unique ID on both nodes and confirm it is
   not a system disk. With instructor approval, ensure the matching raw LUN
   is offline on HV02, then initialize and format it **once on HV01**.
   Use the supplied `initialize-shared-lun.ps1` with the verified unique ID
   and confirmation; review what it will do first. If the disk is already
   initialized or its identity is ambiguous, stop and investigate rather
   than reformatting it.
2. Run cluster validation for both nodes and review the **whole report**,
   including storage and persistent reservations. Record failures and
   warnings, their implications and resolution. A generated report alone
   is not a pass. Resolve failures and obtain instructor sign-off; do not
   proceed if storage or reservation tests cannot be meaningfully run.
3. Create the cluster with the intended distributed management name,
   `HVCLUSTER01`, and no automatic storage addition, following the
   repository's creation helper and its required attestations. Verify the
   cluster name's DNS behavior and that both nodes are `Up`. The helper's
   flags are operator attestations, not automated checks.
4. Prepare the file-share witness on DC01 **after** the cluster identity
   exists, grant appropriate share and NTFS access, and configure quorum
   from a cluster node. Verify the witness and quorum configuration.
5. Add the verified available shared disk to the cluster and enable CSV.
   Record the actual CSV name and path; verify access from both nodes.
   Never assume it will be called `Cluster Disk 1` or `Volume1`.

**Accept:** reviewed validation evidence, two online nodes, witness/quorum
configuration and a CSV accessible from both nodes. If a gate fails, show
the report and a remediation plan instead of creating or modifying a cluster.

**Hints:** See [deployment: manual components](deployment.md#manual-components-not-a-complete-deployment)
and the scripts in `scripts/cluster` and `scripts/storage`. Useful
read-only commands include `Get-ClusterNode`, `Get-ClusterQuorum`,
`Get-ClusterAvailableDisk` and `Get-ClusterSharedVolume`. Disk numbers are
node-local: confirm the selected number corresponds to the verified LUN
on the node where you add it.

## Round 3: deliver a protected VM (14:25-15:00, 20 points)

1. With an approved cluster and CSV, prepare a guest on shared storage.
   Either safely move a **stopped** Day 1 VM and its storage using the
   supported Hyper-V tools, or create a new Gen 2 VM using a copy of the
   instructor-provided VHDX. Check that the VM configuration and disk paths
   are on the actual CSV and that the guest has a unique identity.
2. Ensure the intended switch name exists on both possible owner nodes and
   that the instructor has verified its network path. Register the VM as a
   clustered virtual machine role and start it. Check the role, owner,
   resources, guest console and network from an appropriate test machine.
3. Capture a baseline: owner, state, guest IP, a working TCP listener and
   service test, plus timestamps. Make sure the monitoring machine has a
   verified route and is not the node you plan to interrupt.

**Accept:** a running clustered role backed by the CSV and baseline
connectivity evidence. Identical switch names alone do not prove the
network works. If guest media, overlay or CSV is unavailable, document
the blocked step and provide a design rather than claiming success.

**Hints:** `Get-ClusterGroup`, `Get-ClusterResource`, `Get-VM`,
`Get-VMHardDiskDrive`, `Get-VMNetworkAdapter`. The helper
`scripts/hyperv/create-demo-vms.ps1` creates new clustered VMs from a
prepared VHDX; it does not install or individualize the guest.

## Round 4: mobility, failure and diagnosis (15:15-16:10, 25 points)

1. With both nodes healthy, obtain instructor approval and start a
   timestamped connectivity monitor from a surviving, routed machine.
   Live migrate the online VM to the other node using Failover Cluster
   Manager or PowerShell. Capture source and destination owner, role state,
   guest IP and TCP results before and after. Independently test connections
   in both directions between the guest and the test workload; investigate
   any failures. A role move or ping alone is not proof of live migration.
2. **Only with instructor approval**, a verified recovery path and a
   disposable lab, simulate a node outage by shutting down the VM's current
   host OS. Observe whether and how the VM role recovers on the surviving
   node. Measure interruption using the last successful and first recovered
   TCP samples; record cluster events and the final owner. If it does not
   recover, record the failure and investigate. An OS shutdown is not a
   physical power-loss test and a restarted guest has downtime.
3. Restore the stopped host through the instructor-approved Azure
   management path. Verify iSCSI sessions, node state, CSV and role health.
   Return workload placement only if approved. If the outage exercise is
   not approved, write the test and recovery plan instead.
4. Diagnose a real warning or, if none occurred, explain how you would
   investigate one of: missing iSCSI session, offline CSV, witness
   unreachable or migration failure. Identify the first two checks and
   how you would verify recovery; do not intentionally break shared storage.

**Accept:** timed migration and recovery evidence, or clearly labeled
blocked/proposed results and a safe test plan. State separately what was
verified and what remains a single point of failure.

**Hints:** [instructor demo guide](demo-guide.md) describes monitoring,
migration and the approved shutdown/restore sequence. Migration settings
and authentication must be configured on both hosts; the supplied CredSSP
helper requires an appropriate interactive source-host context. A TCP test
requires an actual listener and a reachable route.

## Review at 16:10

Show the cluster and workload state, then explain the difference between
live migration and failover restart, measured interruption, quorum and one
remaining failure domain. Identify any blocked or unverified requirement.

### Instructor preparation

Before the event, validate the full environment, guest licensing and
capacity, cluster validation including reservations, guest access and
monitoring routes. Independently verify the experimental overlay and its
firewall/WinNAT risks; do not sign off based on script completion alone.
Pre-test the cluster workflow and prepare a separately verified fallback
cluster if feasible. Check recovery access before approving any node
shutdown. Review [known limitations](known-limitations.md),
[architecture](architecture.md) and [deployment](deployment.md).
