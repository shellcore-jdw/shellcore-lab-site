---
title: The runbook
linkTitle: 'Overview'
description: The full build, administration, recovery and attack runbook for the lab, kept up to date with the lab as it is now.
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: How to use this runbook and Conventions (pages 5–6 of the original PDF)
---

This section is the complete runbook I built the lab from, and it's now the runbook's source:
when the lab changes, these pages change with it. It started as a 129-page PDF. On 14 December
2026 it was converted here in full and brought up to date with the fixes from the
[first full audit](/findings/).

> [!NOTE] Reading the updates
> Where the lab no longer matches the original PDF, the text and commands have been changed so that a
> rebuild from these pages produces today's lab. Each change is followed by an **Updated 2026-12-14**
> note saying what changed and why. Where the lab itself has drifted from the design (the design is
> right and the lab is wrong), a **Lab drift** note says what the lab actually has.

## How to use this runbook

This is a build guide for a full Active Directory lab on **corsair** (Fedora, Ryzen 9 7950X, 64 GB
RAM, RTX 4080 Super) using KVM and libvirt. It has three jobs:

- **Admin depth.** Build and run a real domain by hand: DNS, DHCP, Group Policy, delegation, LAPS,
  PKI, file services, Linux integration. This is the generalist plus security skill set that an IT
  Systems & Security Engineer role is judged on.
- **Offense.** Attack the domain you built from Debian, using the same techniques as the HTB CPTS
  Active Directory modules, then fix each finding and prove the fix.
- **Recovery.** Break the domain on purpose and recover it, up to a full forest recovery. This builds
  directly on ransomware recovery experience and is rare among candidates.

Work the phases in order. Each phase ends with a **checkpoint**: a list of things that must be true
before you move on, and a snapshot to take so you can roll back.

| Phase | What you build | Rough time |
|---|---|---|
| [0. Host prep](/build/phase-0-host-prep/) | Packages, virtio drivers, ISOs, host snapshot | 1 hour |
| [1. Network](/build/phase-1-network/) | Four isolated segments plus an OPNsense firewall | 2 hours |
| [2. Golden images](/build/phase-2-golden-images/) | Sysprepped Server 2025 and Windows 11 base disks | 3 hours (mostly updates) |
| [3. Forest](/build/phase-3-forest/) | dc01, dc02, DNS, DHCP, OUs, first clients joined | 3 hours |
| [4. Admin skills](/build/phase-4-identity/) | OUs, users, groups, GPO, FGPP, LAPS, delegation, gMSA, sites, FSMO | 2 to 3 weekends |
| [5. Services](/build/phase-5-services/) | AD CS, file server and DFS, SQL, Linux join, BadBlood | 2 weekends |
| [6. Resilience](/build/phase-6-recovery/) | Backups, Recycle Bin, authoritative restore, dead DC, forest recovery | 1 to 2 weekends |
| [7. Attack and fix](/build/phase-7-attack/) | Enumeration, roasting, relay, AD CS, ACLs, lateral movement, DCSync | Ongoing |
| [8. Expand](/build/phase-8-expand/) | Child domain, second forest and trust, GOAD, lab as code | Ongoing |
| [9. Auditing](/build/phase-9-audit-box/) | audit01: Claude Code audits every VM nightly through read-only svc-audit | Ongoing |

After the phases: [Operations](/build/operations/), and appendices for
[AD ports](/build/appendix-a-ports/), [interview stories](/build/appendix-b-interview-stories/),
[troubleshooting](/build/appendix-c-troubleshooting/) and a
[progress tracker](/build/appendix-d-progress-tracker/).

## Conventions in this document

- Commands marked **corsair** run in a terminal on the Fedora host. Commands marked **dc01**,
  **ws01** and so on run inside that VM, in an elevated PowerShell unless noted.
- Replace anything in angle brackets, such as `<version>`, with your real value.
- Every command that sets a password prompts for it (`Read-Host -AsSecureString`). Use your own, and
  never reuse a real password.
- Every command uses its real name and full flags. No aliases or wrapper scripts.
- Menu paths in OPNsense, Server Manager and Group Policy Management can move between releases. If a
  menu is not exactly where this guide says, search for the setting name. The PowerShell and shell
  commands are the stable reference.
- A few values are specific to this author's setup and you should substitute your own: the home LAN
  (written `<home LAN>`; find yours with `ip route`), the timezone `Eastern Standard Time`
  (`Get-TimeZone -ListAvailable`), and an optional second machine on the home network used for
  heavier jobs; nothing requires it.

> [!IMPORTANT] Updated 2026-12-14
> The original said "Passwords shown here are lab placeholders". Two commands carried literal
> placeholder passwords; both now prompt instead, so no password appears anywhere on this site. The
> home subnet and the second machine's name are generalised for the same reason.
