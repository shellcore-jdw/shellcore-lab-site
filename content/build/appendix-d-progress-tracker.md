---
title: 'Appendix D. Progress tracker'
linkTitle: 'D. Progress tracker'
description: Every milestone in the build, as a checklist.
weight: 160
toc: false
tracker: true
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Appendix D (pages 128–129 of the PDF)
  - title: Lab fixes README (2026-12-14), run order
    note: the items added under "After the first audit"
---

Print this page or copy it into your notes.

### Phases 0 to 3: Build

- [ ] Host packages, virtio-win, ISOs
- [ ] Lab networks and fw01
- [ ] Server 2025 base image
- [ ] Windows 11 base image
- [ ] dc01 with DNS, NTP, Recycle Bin
- [ ] OU skeleton and redirects
- [ ] DHCP and relay
- [ ] dc02, replication, DHCP failover
- [ ] ws01 and ws02 joined

### Phase 4: Administer

- [ ] Tiered admin accounts and deny-logon GPO
- [ ] CSV user import and offboarding script
- [ ] AGDLP groups
- [ ] Password policy and PSO
- [ ] GPO set and troubleshooting drill
- [ ] Windows LAPS
- [ ] Help desk delegation
- [ ] gMSA
- [ ] Branch site
- [ ] FSMO transfers
- [ ] krbtgt rotation
- [ ] Server Core DC (stretch)

### Phase 5: Services

- [ ] AD CS and auto-enrollment
- [ ] File server, DFS, FSRM
- [ ] SQL with svc-sql
- [ ] Rocky Linux realm join
- [ ] WSUS (optional)
- [ ] clean-tiered snapshot (BadBlood/GOAD optional)
- [ ] Two-tier PKI (stretch)

### Phase 6: Recover

- [ ] Scheduled backups exported
- [ ] Recycle Bin restore
- [ ] Authoritative restore
- [ ] genid revert test
- [ ] Dead DC drill
- [ ] Forest recovery runbook

### Phase 7: Attack and fix (separate doc)

- [ ] Recon and BloodHound
- [ ] AS-REP roasting
- [ ] Kerberoasting and gMSA fix
- [ ] LLMNR poisoning and relay
- [ ] AD CS ESC1
- [ ] ACL abuse
- [ ] LAPS lateral movement demo
- [ ] DCSync and golden ticket, then krbtgt fix
- [ ] Write-ups for every finding

### Phase 8: Expand

- [ ] Child domain
- [ ] Second forest and trust
- [ ] GOAD on a second machine
- [ ] Lab as code repo

### Phase 9: Auditing

- [ ] audit01 built and domain-joined
- [ ] svc-audit reads but cannot DCSync
- [ ] Windows and Linux collectors
- [ ] PingCastle, Lynis, OpenSCAP running
- [ ] Claude Code reaches the lab as audit (9.5 test)
- [ ] Nightly report.md and drift.diff, timer enabled
- [ ] clean-audited snapshot
- [ ] A Phase 7 technique caught in an audit run (deferred until the attack doc)

### After the first audit

> [!IMPORTANT] Updated 2026-12-14
> This group is new. It tracks the [fix run](/fixes/) that followed the first full audit. Also note
> that nothing in run.sh runs PingCastle yet, so the Phase 9 item above is still open even though
> Lynis and OpenSCAP run nightly.

- [ ] pre-fix snapshot of every VM
- [ ] tier0.ps1 (Directory, then Hosts after rebooting ca01)
- [ ] tier1.ps1 and tier2.ps1
- [ ] lnx01.sh, then audit01.sh
- [ ] Full audit run with the findings cleared
- [ ] fw01: RFC1918 alias and block rules, firmware updated
- [ ] clean-hardened snapshot
