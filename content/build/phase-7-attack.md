---
title: Phase 7. Attack and fix
description: Attack the domain I built with the usual AD techniques, then fix each weakness and prove the fix, on a snapshot branch that never touches the clean lab.
weight: 90
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 7 overview, 4.5 (C-Audit-Baseline event table), 4.11 (krbtgt rotation), 5.3 (svc-sql and gmsa-sql), 5.7, 9.6 and Checkpoint 7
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

Phases 0–6 build a domain I'd be comfortable running. Phase 7 attacks it. Every technique
here is a common real-world AD attack path, and every one ends the same way: **fix it, then
prove the fix** by running the attack again and watching it fail.

> [!NOTE]
> Phase 7 has its own companion document, *AD Lab: Attack and Fix*, kept separate so the main
> runbook stays a build, administration and recovery reference. This page summarises its plan and
> how it connects to the rest of the lab. It stays at the level of technique, detection and fix,
> not step-by-step tooling.

## Where it runs: a snapshot branch

The attacks run on a **branch**, never on the main line of snapshots:

| Snapshot | What it holds | Use for Phase 7 |
|---|---|---|
| `clean-tiered` (end of 5.6) | The built and tiered lab, before auditing | Branch here if Phase 9 isn't built yet |
| `clean-audited` (end of 9.6) | Plus audit01 and svc-audit's access to every host | **Preferred**: the audit comes along and can catch the attacks |
| `pre-fix` | The lab as the first full audit found it | Also vulnerable, and fine to branch from |
| `clean-hardened` | After the [audit fixes](/fixes/) | The main line. Several planted weaknesses are already fixed here |

The audit fixes closed some of the planted weaknesses, so attacking `clean-hardened` would mostly
fail. That's the point of the fixes, but it isn't practice. So I attack a vulnerable branch and keep
`clean-hardened` as the lab I return to. The fix scripts' README lists what to undo if I ever want
to attack the hardened lab on purpose.

The attacker is a **Debian** VM on the ATTACK segment (10.10.99.0/24). fw01 lets it reach SERVERS
and CLIENTS and nothing else: not MGMT, not my home network. Its tooling is installed with `apt` and
`pipx`. See [Phase 1](/build/phase-1-network/) for the ATTACK rules.

## What's planted

The build plants its weaknesses on purpose, at the point where a real admin might have made the
same mistake. Bulk-populating the domain (5.7: BadBlood or GOAD) is optional. It only adds noise,
so the BloodHound graph looks like an aging domain rather than a dozen objects.

| Weakness | Where it comes from | Why it's realistic |
|---|---|---|
| `svc-sql`: a user account with an SPN and a short, crackable password | SQL Server install (5.3) | Service accounts set up by hand, years ago, by someone who left |
| `PSO-ServiceAccounts`, minimum length 8 | Password policy (4.4) | Lets svc-sql stay weak without weakening the whole domain |
| An account that doesn't require Kerberos pre-authentication | Planted for the AS-REP chapter | A "compatibility" setting nobody remembers enabling |
| Delegation and replication-rights setups | Planted for the ACL and DCSync chapters | Delegated rights accumulate and are rarely reviewed |
| A forest trust | Phase 8.2 | Trusts are added for a project and outlive it |

AD CS abuse (ESC1) is worked against the CA built in 5.1. The companion document covers the template
it uses.

The [audit](/audit/) is told about these, so it labels them **PLANTED** instead of reporting them as
discoveries.

## The attack plan

The companion document works through these in order. Each row pairs the technique with the evidence
it leaves (from the `C-Audit-Baseline` GPO in [Phase 4](/build/phase-4-policy/)) and the fix.

| § | Technique | What it abuses | What it leaves behind | Fix |
|---|---|---|---|---|
| 7.1–7.3 | Recon and BloodHound | Any authenticated user can read most of AD | 4624 logons; mostly ordinary LDAP reads | Nothing to "fix". Reduce what's exploitable |
| 7.4 | AS-REP roasting | An account without Kerberos pre-auth hands out crackable material | 4768 / 4771 | Require pre-auth, use a long password |
| 7.5 | Kerberoasting | Any user can request a service ticket for an SPN on a *user* account, then crack it offline | 4769 | Move the service to a **gMSA** |
| 7.6 | LLMNR poisoning and NTLM relay | Name-resolution fallbacks answer to anyone; captured NTLM is relayed to SMB | 4776 (NTLM logons), 4624 | LLMNR off by GPO, **SMB signing required** |
| 7.7 | AD CS ESC1 | A template lets the requester choose the subject, so a user requests a cert *as* a Domain Admin | 4886/4887 on ca01 | Remove enrollee-supplied subject, tighten enroll rights |
| 7.8 | ACL abuse | Write rights on users and groups (GenericAll, WriteDacl) chain to privilege | 5136 directory changes | Remove the rights, review delegation |
| 7.9 | LAPS lateral movement demo | With one shared local admin password, owning one PC owns them all | 4624, and 4697 (new service, e.g. psexec) | Windows LAPS: a unique, rotating password per machine |
| 7.10 | DCSync and golden ticket | Replication rights let a non-DC ask a DC for every password hash, including krbtgt's | **4662** with the replication GUIDs | Remove replication rights; **rotate krbtgt twice** |
| 7.11 | The write-up | | | Impact-first findings, each with evidence and the control it maps to |

A few notes on the fixes:

- **Kerberoasting → gMSA.** That's what 5.3 does to `svc-sql`. The SPNs move to `gmsa-sql`, whose
  password is long, random and rotated by Windows, so a roasted ticket is useless. Microsoft's gMSA
  documentation describes exactly this: Windows handles the password management for these accounts.
- **NTLM relay → SMB signing.** A signed SMB session proves who is talking. Microsoft's SMB signing
  page says that protects deployments "from relay and spoofing attacks". The defaults have also changed:
  Windows 11 24H2 requires signing both inbound and outbound, and Server 2025 requires it outbound.
  On top of that, the lab's `C-Sec-SMBSigning` GPO requires it everywhere. So the runbook's
  troubleshooting appendix says `ntlmrelayx` failing on every target is *expected*. To practise the
  attack, you turn signing off on one target on purpose.
- **Golden ticket → krbtgt rotation, twice.** A forged ticket stays valid as long as the krbtgt key
  it was signed with is accepted. The krbtgt account keeps its two most recent passwords, so
  Microsoft says to reset it twice, waiting at least the ticket lifetime (10 hours by default) between
  the resets. Section 4.11 of the runbook practises this before it's needed.

> [!IMPORTANT]
> The audit policy is what makes this phase measurable. Without `C-Audit-Baseline`, most of these
> attacks leave little or nothing in the logs. Part B of that GPO, *force audit policy subcategory
> settings*, matters as much as the subcategories themselves.

## Fix and prove: closing the loop with the audit

The audit report and the pentest write-up use the **same impact-first format**: title, impact,
evidence, fix, and the control it maps to. That's deliberate, so the two can be compared line by line.
The loop runbook section 9.6 describes is the reason the whole lab exists:

1. **Attack:** run a Phase 7 technique on the branch.
2. **Detect:** the next nightly audit should report it, citing real evidence (a command it ran or an
   evidence file and line).
3. **Fix:** apply the fix.
4. **Prove:** the following run shows the finding cleared, and re-running the attack fails.

Checkpoint 9 includes "an attack from Phase 7 shows up in the next audit run with a citation".
That box is still open. The [first audit](/findings/) and the [fixes](/fixes/) came before any
attack work, and the [next steps](/next/) cover running this loop.

## What I'd watch for

- **Don't attack the main line.** Revert the branch when done. Both DCs revert together (see
  [Operations](/build/operations/)).
- **Relay practice needs the right network position.** Responder only sees broadcast name lookups on
  its own segment. The attacker needs a NIC on CLIENTS for 7.6, and LLMNR must still be on there.
- **Protected Users changes the tooling.** Tier admins are in Protected Users, which blocks NTLM.
  Tools that default to NTLM fail with `STATUS_ACCOUNT_RESTRICTION` and need Kerberos against the
  FQDN instead. That's the control working, not a bug.
