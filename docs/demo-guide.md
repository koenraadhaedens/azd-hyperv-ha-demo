# Instructor guide (unvalidated scripts)

The deployment does not configure the cluster; do not run these commands
against production. This guide describes commands for a **separately built
and validated** experimental cluster, not a guarantee of functionality.
Use an elevated domain-admin PowerShell session with an approved private
path. Install RSAT/FailoverClusters where required.

## Inspect and monitor

```powershell
.\scripts\demos\show-cluster.ps1
.\scripts\demos\monitor-guest.ps1 -GuestIp 172.20.10.11 -TcpPort 3389 -Samples 150 -OutputPath .\monitor.csv
```

Expected: two nodes `Up`, witness and CSV online, roles online, CSV owner and
time-stamped ping/TCP samples. The port must actually have a listener and the
workstation must have a route to the overlay. Stop and troubleshoot if not.

## Live migration

Run monitoring in another window from an Azure workload or connected machine.
With DEMO-VM01 online on HV01:

```powershell
.\scripts\demos\live-migration.ps1 -GuestIp 172.20.10.11 -TcpPort 3389 -Destination HV02
```

Expected: HV02 owns the online role, Hyper-V reports the same guest IP, and
TCP succeeds before and after from the invoking machine. Independently test
guest-initiated connections to the Azure workload; the script does not.
Failed verification is a failure, even if the role moved. Inspect cluster and
Hyper-V event logs and the monitor output before retrying.

For independent connection tests, install a trusted WinRM HTTPS certificate
and enable HTTPS remoting on each prepared Windows guest. From the Azure
workload itself (which must also have a listening TCP service):

```powershell
$guestCredential = Get-Credential
.\scripts\validation\test-connectivity.ps1 -GuestNames 'demo-vm01.contoso.local','demo-vm02.contoso.local' -GuestIps '172.20.10.11','172.20.10.12' -GuestCredential $guestCredential -AzureWorkloadAddress 10.10.2.10 -AzureWorkloadPort 443
```

Replace addresses and ports with configured values. This tests each guest's
IP, DNS, guest-to-guest ping, guest-to-workload TCP and workload-to-guest TCP.
It does not replace packet captures, MTU testing or a migration.

## Planned role move and CSV move

```powershell
.\scripts\demos\planned-failover.ps1 -VmName DEMO-VM02 -Destination HV02
.\scripts\demos\csv-demo.ps1 -CsvName 'Cluster Disk 1' -Destination HV02
```

Replace the CSV name with the actual name from `show-cluster.ps1`. Expected:
the requested owner and online state. Verify CSV file access on both nodes.
A clustered role move can involve a restart; do not call it live migration.

## Node shutdown exercise

Check backups, both nodes and role placement, and obtain explicit approval.
Run monitoring from a surviving machine. The following forces an OS shutdown;
it is not a physical power-cut test:

```powershell
.\scripts\demos\unplanned-failover.ps1 -Node HV01 -VmName DEMO-VM01 -AcknowledgeNodeShutdown -Confirm
```

Confirm the prompt only when ready. Record the last successful and first
recovered TCP sample, role owner and event timestamps. A VM restart has
actual downtime; do not claim zero downtime. Restart HV01 through your
approved Azure management path, check iSCSI, cluster node and CSV state, then
restore role placement:

```powershell
.\scripts\demos\restore-demo.ps1 -CsvName 'Cluster Disk 1'
```

Replace the CSV name with the actual one. The script does not restart a failed
node or repair offline roles.
