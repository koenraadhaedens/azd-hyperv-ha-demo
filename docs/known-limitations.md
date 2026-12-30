# Known limitations

An initial Azure deployment created five VMs but failed and did not configure
the lab. Both Hyper-V hosts reported Windows Server 2025 Server Core. The
following acceptance items remain unvalidated:

* End-to-end `azd up` and teardown have not been validated. Cluster setup is
  an exercise rather than an automated stage. The AD/DNS and member bootstrap hook handles reboots and
  resume using managed Run Command. Member joins and Hyper-V feature checks
  passed on an existing Azure deployment; fresh forest promotion and nested
  guest startup remain unverified.
  Successful completion of the selected stages does not validate the manual
  storage and cluster work or the optional overlay.
* Host WinNAT applies to VXLAN transport only; mapping and UDP behavior in
  Azure, Linux endpoint provisioning, persistence, host/guest firewall rules,
  cross-host learning, routing and IP retention remain unverified.
* Server Core image availability and installation type were checked only in
  East US 2 for the tested subscription. Basic Bastion provisioning, the
  Developer-to-Basic upgrade and browser connections remain unverified.
* iSCSI scripts require explicit disk IDs and manual confirmations. They do
  not automatically prove persistent reservations or fully resume all
  partially-created states. `configure-csv.ps1` requires manual inspection
  if a disk was already added.
* Cluster validation report interpretation is manual. Cluster creation
  requires explicit operator attestations, not proof from an automated gate.
  CredSSP migration requires a suitable interactive authentication context.
* Guests must be legally sourced, prepared, individualized, configured and
  started manually. Demo connectivity checks do not prove reverse-initiated
  guest-to-Azure traffic. Failover shutdown is not a physical power-loss test.
* The structured report marks missing checks `not-run` and exits with an
  error; it is not an end-to-end pass report.
* Network, DC/DNS, storage target, gateway and per-host endpoints each have
  failure modes that are not protected by this lab. Do not use for production.
