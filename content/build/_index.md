---
title: Build
description: The runbook I built the lab from, phase by phase, explained rather than copied.
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: How to use this runbook, Conventions, and the phase list
---

Before building anything, I wrote a runbook: a 130-page guide that takes an empty Fedora desktop
to a two-DC forest with a CA, file and SQL servers, a Linux member, a firewall between every
segment, and a read-only audit box. These pages explain each phase: what gets built, why it's done
that way, and what tends to go wrong. They are not a copy of the runbook. They explain it, with the
commands that matter.

The runbook has three goals in one lab:

- **Admin depth:** run a real domain by hand: DNS, DHCP, Group Policy, delegation, LAPS, PKI,
  file services, SQL and a Linux join.
- **Recovery:** break the domain on purpose and bring it back, up to a full forest recovery after
  a simulated ransomware attack.
- **Offense:** attack the domain I built, using common AD techniques, then fix and prove every finding.

Every phase ends with a **checkpoint**: a list of things that must be true before moving on. Risky
steps start with a snapshot.

| Phase | What gets built | Rough time |
|---|---|---|
| 0. Host prep | Packages, virtio drivers, install media, a host snapshot | 1 hour |
| 1. Network | Four isolated segments and an OPNsense firewall | 2 hours |
| 2. Golden images | Sysprepped Server 2025 and Windows 11 base disks | 3 hours, mostly updates |
| 3. Forest | dc01, dc02, DNS, DHCP, OUs, first clients joined | 3 hours |
| 4. Administration | Tiered admins, users and groups, GPO, password policy, LAPS, delegation, gMSA, sites, FSMO | 2–3 weekends |
| 5. Services | AD CS, file services, SQL, the Linux join | 2 weekends |
| 6. Resilience | Backups, Recycle Bin, authoritative restore, a dead DC, forest recovery | 1–2 weekends |
| 7. Attack and fix | Enumeration, roasting, relay, AD CS abuse, ACLs, lateral movement, DCSync | Ongoing |
| 8. Expand | Child domain, a second forest and trust, lab as code | Ongoing |
| 9. Auditing | audit01: an AI agent audits every VM nightly through a read-only account | Ongoing |

> [!NOTE]
> The runbook's commands use lab placeholder passwords. They're deliberately left out of this site.
> Wherever a command takes a password, read it as "prompt for one".
