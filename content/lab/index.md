---
title: The lab
description: One forest on KVM, four isolated networks behind OPNsense, and admin rights split into three tiers.
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Lab design, sections 1.1–1.3 and 2.1 (networks and fw01), 4.1 (tiering), 4.5 (Group Policy), 4.6 (LAPS), 4.12 (remote administration)
  - title: Microsoft Learn, Enterprise access model (and its evolution from the AD tier model)
    url: https://learn.microsoft.com/en-us/security/privileged-access-workstations/privileged-access-access-model
  - title: Microsoft Learn, Implementing least-privilege administrative models
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/plan/security-best-practices/implementing-least-privilege-administrative-models
  - title: Microsoft Learn, Protected Users security group
    url: https://learn.microsoft.com/en-us/windows-server/security/credentials-protection-and-management/protected-users-security-group
  - title: Microsoft Learn, Windows LAPS overview
    url: https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-overview
  - title: OPNsense documentation, Firewall
    url: https://docs.opnsense.org/manual/firewall.html
  - title: libvirt, Network XML format (isolated networks)
    url: https://libvirt.org/formatnetwork.html
---

## What it's for

I built the lab to do three things properly, end to end:

1. **Administer** a real Active Directory domain: accounts, groups, Group Policy, a CA, and
   file, SQL and Linux members.
2. **Recover** it, from a deleted object up to a full forest recovery.
3. **Attack** it with common AD techniques, then fix and prove every finding.

Everything is built from a runbook I wrote first. It's the source of truth for what's
*meant* to be there, which turns out to matter a lot once an auditor starts reporting things.

## Platform

{{< lab-specs >}}

- **Host:** one desktop running Fedora with KVM/QEMU/libvirt. The VMs are thin clones of golden
  Windows Server 2025, Windows 11 and Rocky Linux images.
- **Snapshots** are the safety net. Every risky change starts with one, and the domain
  controllers are always reverted together.

## Networks

{{< diagram name="network" caption="fw01 is the only path between segments. Tier tags show which admin tier may manage each host." >}}

Each segment is a libvirt network with no IP address on the host, so it's a plain virtual switch.
**fw01 (OPNsense) is the only router between segments**, so every flow from one segment to
another crosses a firewall rule I wrote.

| Segment | Subnet | Hosts |
|---|---|---|
| SERVERS | 10.10.10.0/24 | dc01 .10, dc02 .11, ca01 .20, fs01 .30, sql01 .40 |
| CLIENTS | 10.10.20.0/24 | ws01 .101, ws02 .102, lnx01 .50 (DHCP from the DCs through a relay on fw01) |
| MGMT | 10.10.50.0/24 | audit01 .60, alone, so its traffic has to cross fw01 |
| ATTACK | 10.10.99.0/24 | the attack box, which can reach the lab but nothing beyond it |

The runbook's firewall pattern is the same on every segment:
1. Block the firewall's own admin ports.
2. Pass only what the segment needs inside the lab.
3. Block all private address ranges (RFC 1918).
4. Pass the rest to the internet.

Some rules start wide on purpose and are tightened later as exercises. For example, CLIENTS → SERVERS
starts as "any", to be narrowed to the AD ports.

## Admin tiers

The idea comes from Microsoft's AD tier model, the predecessor of today's enterprise access model:
credentials that control the domain must never be typed into a machine an attacker can easily reach.

| Tier | Hosts | Admin account | Group |
|---|---|---|---|
| 0 | dc01, dc02, ca01 | `adm-t0-sadmin` | GG-Tier0-Admins (in Domain Admins) |
| 1 | fs01, sql01, lnx01 | `adm-t1-sadmin` | GG-Tier1-Admins |
| 2 | ws01, ws02 | `adm-t2-sadmin` | GG-Tier2-Admins |

My daily account, `sadmin`, is an ordinary user and is never an admin anywhere.

The tiers are enforced from both sides:
- **Allow:** two GPOs (`C-Srv-LocalAdmins`, `C-WS-LocalAdmins`) put each tier's group into the local
  Administrators group on that tier's machines.
- **Deny:** two more GPOs (`C-Sec-DenyTier-Servers`, `C-Sec-DenyTier-Workstations`) deny the
  *other* tiers interactive, RDP, network and batch logons. There are two GPOs rather than one
  because the deny lists differ. Merge them and Tier 1 gets locked out of its own servers.
- **Protected Users:** the tier admins are in Protected Users. That blocks NTLM, DES and RC4 for them,
  stops credential caching and delegation, and limits Kerberos tickets to four hours.
- **Remote administration:** admin work is sent with `Invoke-Command -Credential <tier admin>`
  instead of logging on to the target. That's a network logon, so the credential isn't left
  cached there.
- **Windows LAPS** manages the local Administrator passwords. Before the audit, that covered the
  workstations only.

## Naming

- `GG-` for global groups and `DL-` for domain-local groups (AGDLP: accounts go into global groups,
  global groups into domain-local groups, and domain-local groups get the permissions).
- `C-` for computer GPOs and `U-` for user GPOs.
- `svc-` for service accounts, migrated to `gmsa-` group Managed Service Accounts.

## Build phases

| Phase | What |
|---|---|
| 0–1 | Host prep, the four networks, OPNsense |
| 2 | Golden images |
| 3 | Forest: dc01, OUs, DHCP, dc02, first clients |
| 4 | Administration: tiered admins, users, AGDLP, password policy, GPOs, LAPS, delegation, gMSA, FSMO, krbtgt rotation |
| 5 | Services: AD CS, file services, SQL, the Linux member |
| 6 | Recovery drills, up to a full forest recovery |
| 7 | Attack and fix (branched off a snapshot) |
| 8 | Expansion: child domain, a second forest, trusts |
| 9 | The AI-assisted audit box, which the next page covers |

Some weaknesses are **planted on purpose** for phase 7, such as a service account with a weak
password and a Service Principal Name (SPN), a Kerberoasting target. The audit is told about them,
so it reports them as planted rather than as surprises.
