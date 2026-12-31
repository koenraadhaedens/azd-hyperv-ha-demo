# Known limitations

This is an experimental training environment, not a supported production
cluster. Trainers should verify the following limitations before an event:

* End-to-end `azd up` and teardown have not been validated. Cluster setup is
  an exercise rather than an automated stage. The AD/DNS and member bootstrap
  hook handles reboots and resume using managed Run Command; successful
  completion does not validate storage, clustering or the optional overlay.
* Host WinNAT applies to VXLAN transport only. Validate mapping and UDP
  behavior, endpoint provisioning and persistence, firewall rules, cross-host
  learning, routing and IP retention in each deployment. The automated
  overlay has not been validated end to end.
* Check Server Core image and VM SKU availability in the chosen region.
  Verify Standard Bastion shareable links and browser connections before the
  event; they have not been validated end to end.
* Six domain-admin participant accounts share the VM and router administrator
  password. Use only trusted participants and isolated, disposable team labs.
  RDS licensing, six simultaneous sessions, and JUMPSTOR01 performance have not
  been validated; the hook does not configure an RDS license server.
* The `azd up` iSCSI bootstrap only formats a single non-system disk matching
  JUMPSTOR01's attached data-disk size, and refuses ambiguous or mismatched
  disks. It does not initialize the shared LUN or prove persistent
  reservations. Manual disk scripts require explicit disk IDs and
  confirmations; `configure-csv.ps1` requires inspection if a disk was
  already added.
* Cluster validation report interpretation is manual. Cluster creation
  requires explicit operator attestations, not proof from an automated gate.
  CredSSP migration requires a suitable interactive authentication context.
* Exercise guests must be legally sourced, prepared, individualized,
  configured and started. Demo connectivity checks do not prove reverse-initiated
  guest-to-Azure traffic. Failover shutdown is not a physical power-loss test.
* The structured report marks missing checks `not-run` and exits with an
  error; it is not an end-to-end pass report.
* Network, DC/DNS, storage target, gateway and per-host endpoints each have
  failure modes that are not protected by this lab. Do not use for production.
