---
title: 'Phase 7. Attack and fix'
linkTitle: '7. Attack and fix'
description: The offensive phase lives in its own companion document; this is where it plugs into the build, and which snapshot to branch it from.
weight: 90
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 7 (page 86 of the PDF), 5.3 (svc-sql and gmsa-sql), 5.6 and 9.6 (snapshots)
  - title: Lab fixes README (2026-12-14), section Phase 7
    note: which snapshot to branch from after the hardening, and what to undo to attack the hardened lab
  - title: MITRE ATT&CK, T1558.003 Kerberoasting
    url: https://attack.mitre.org/techniques/T1558/003/
  - title: MITRE ATT&CK, T1558.004 AS-REP Roasting
    url: https://attack.mitre.org/techniques/T1558/004/
  - title: MITRE ATT&CK, T1557.001 LLMNR/NBT-NS Poisoning and SMB Relay
    url: https://attack.mitre.org/techniques/T1557/001/
  - title: MITRE ATT&CK, T1003.006 DCSync
    url: https://attack.mitre.org/techniques/T1003/006/
  - title: SpecterOps, Certified Pre-Owned (AD CS abuse, including ESC1 and Subject Alternative Names)
    url: https://posts.specterops.io/certified-pre-owned-d95910965cd2
  - title: Microsoft Learn, Group Managed Service Accounts overview
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/group-managed-service-accounts/group-managed-service-accounts/group-managed-service-accounts-overview
  - title: Microsoft Learn, SMB signing overview
    url: https://learn.microsoft.com/en-us/windows-server/storage/file-server/smb-signing
  - title: Microsoft Learn, Event 4769 (a Kerberos service ticket was requested)
    url: https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/event-4769
  - title: Microsoft Learn, AD forest recovery, resetting the krbtgt password
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/forest-recovery-guide/ad-forest-recovery-reset-the-krbtgt-password
---

**Phase 7 ships as its own document:** *Active Directory Lab: Attack and Fix* (the file
**AD Lab Attack and Fix.pdf**). It is split out so this runbook stays a build, administration and
recovery reference, while the offensive work has room of its own.

Do it on a **snapshot branch**, after Phases 5 and 6. Branch off **`pre-fix`** (see the update note
below), or `clean-audited` (end of [Section 9.6](/build/phase-9-collection-and-agents/)) so audit01
and its access to every host come along. If you never built Phase 9, branch off `clean-tiered`
([Section 5.6](/build/phase-5-services/)). The attack targets are planted during the build, so
bulk-populating the domain ([Section 5.7](/build/phase-5-services/)) is optional. Every
**Section 7.x** reference elsewhere in this runbook, and the validation step in
[Section 9.6](/build/phase-9-collection-and-agents/), points into that companion document.

> [!IMPORTANT] Updated 2026-12-14
> The lab now has a `pre-fix` snapshot of every VM, taken just before the
> [2026-12-14 audit fixes](/fixes/), and `clean-hardened` is the new main line once those fixes
> are verified (see [Operations](/build/operations/#snapshots)). Branch the attacks off
> **`pre-fix`** (or `clean-audited`): every planted weakness is still there, so nothing needs
> loosening, and each Phase 7 "fix" step has a finished answer in the fix scripts. Keep
> `clean-hardened` as the main line and never attack it directly.

What the companion document covers:

- **7.1 to 7.3** build the Debian attack box, then unauthenticated recon, authenticated
  enumeration and BloodHound.
- **7.4 to 7.10** work each weakness the build planted on purpose, from AS-REP roasting and
  Kerberoasting through NTLM relay, AD CS, ACLs, lateral movement and DCSync, and fix every one.
- **7.11** is the impact-first write-up, the artifact that proves the work.

> [!IMPORTANT] Updated 2026-12-14: the Kerberoasting target is already remediated
> The lab has completed the 5.3 migration ("Later: migrate to the gMSA"): `svc-sql` is disabled
> and the `MSSQLSvc` SPNs are on `gmsa-sql$`, whose password AD rotates automatically. The 2026-12-14
> audit labels `svc-sql` as **planted, remediated as designed**
> ([findings](/findings/#planted-on-purpose)). A Kerberoasting exercise needs a branch where
> `svc-sql` still holds the SPNs.

> [!IMPORTANT] Updated 2026-12-14: attacking the hardened lab instead
> If you would rather attack `clean-hardened`, the hardening closes several of these paths. Undo
> these on that branch only:
>
> | Attack | Undo first (attack branch only) |
> |---|---|
> | NTLM relay to LDAP, RBCD, shadow credentials | Remove the LDAP signing and channel binding settings from C-Sec-DC-Baseline (or unlink it), and set `ms-DS-MachineAccountQuota` back to 10 on the domain object |
> | Printer-bug coercion | Set the Spooler service back to Automatic and start it on the target |
> | Relay to SMB (7.6) | The companion document already unlinks C-Sec-SMBSigning for this |
> | Anything with adm-t1-sadmin or adm-t2-sadmin over NTLM | Remove them from Protected Users |
