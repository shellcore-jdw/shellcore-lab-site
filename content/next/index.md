---
title: What's next
description: Why the audit keeps running, how it turns from a findings list into drift detection, and the plan for round 2.
sources:
  - title: Lab journal (open items)
    note: the raw to-do list this page is edited from
  - title: Lab journal (session log, 2026-12-14, section 5.21)
    note: the second post-fix run and its new findings
  - title: AD Lab Build Runbook (my own build document)
    note: 9.3 the AuditJEA endpoint, 9.6 report and drift, Phase 7 attack and fix, Operations (snapshots)
  - title: Microsoft Learn, JEA (Just Enough Administration) overview
    url: https://learn.microsoft.com/en-us/powershell/scripting/security/remoting/jea/overview
  - title: Microsoft Learn, Enterprise access model ("continuously audit for configuration vulnerabilities")
    url: https://learn.microsoft.com/en-us/security/privileged-access-workstations/privileged-access-access-model
  - title: OPNsense documentation, Aliases
    url: https://docs.opnsense.org/manual/aliases.html
---

After a day of auditing and fixing, the second audit still came back with 14 findings. It's fair to
ask whether this ever ends. It doesn't, and that's fine, as long as the goal changes.

## Is continual auditing worth it?

Yes, but not as a hunt for zero findings. Any domain has an endless supply of "could be tighter".
Treat every one as urgent and you burn out on Low items while drift goes unnoticed.

The day's results are the argument for keeping it. **The nightly audit caught both regressions my
own fixes caused**: broken SSH on four hosts, and the auditor going blind to user accounts. Neither
was visible in a dry run, and the second one looked exactly like a clean result. A one-off audit
would have missed both. Microsoft's enterprise access model makes the same point: one of its
listed principles is to continuously audit for configuration vulnerabilities that allow inadvertent
escalation.

So the audit's job changes from **"find everything wrong"** to **"tell me when the lab stops
matching its baseline"**:

1. **Define "done".** The runbook plus today's fixes, frozen as the `clean-hardened` snapshot.
2. **Make the baseline reproducible.** Keep the fix scripts and the runbook in sync, so a rebuild
   comes out the same. Every change made while applying the fixes is already in the scripts.
3. **Keep an accepted-risk list.** By-design and accepted Low items go into the agent's prompt, the
   same way the planted items already do, so it stops re-reporting them.
4. **Lead the nightly report with drift.** "What changed since yesterday, and does it break the
   baseline?" That report is short enough to read every morning.
5. **Triage.** Fix High and Medium. Accept or schedule Low, and review the accepted list quarterly.
6. **Attack on a branch.** Phase 7 starts from the `pre-fix` snapshot, where the weaknesses still
   exist, so attacking and hardening don't fight over the same machines.

## Before the clean-hardened snapshot

The baseline isn't frozen until these are done:

- **Firewall:** add the `RFC1918` alias and block rules ([firewall finding 1](/firewall/)), update
  the firmware, and rerun the reachability table.
- **audit01's temporary network card:** confirm it's not in the saved VM configuration, so it
  doesn't land in the snapshot.
- **LAPS:** sign in to a Tier 1 server as the Tier 1 admin and confirm `Get-LapsADPassword` returns
  `Success`. This is the real test of the [check that said "Unauthorized"](/lessons/).

## Round 2

New and remaining items from the second run, all at Medium or below. They're fixed the same way as
round 1: Claude writes dry-runnable scripts, I run them with the right tier's account.

| Item | Why | Notes |
|---|---|---|
| Deny Domain/Enterprise/Schema Admins logons on servers and workstations | Closes the gap in the tier deny GPOs | **Not** `BUILTIN\Administrators`, which would lock everyone out ([why](/findings/#the-second-run-after-the-fixes)) |
| Reset the built-in Administrator's password; reboot hosts it was used on | It was used during the build; clear any cached sessions | Then it becomes break-glass only |
| Restrict NTLM; investigate an NTLMv1 anonymous logon from ca01 | NTLMv1 shouldn't be negotiated anywhere in the lab | Find what on ca01 makes the call, then set the NTLM level |
| Unpublish CA templates the lab doesn't use | Less to misuse on the CA | Keep what autoenrollment needs |
| Record command lines in process-creation events | Makes Phase 7 attacks visible in the logs | Audit-policy GPO |
| Delete the old SSH script copy in SYSVOL | It's the fix script's backup; the new one is verified | |
| Split the SSH GPO by tier | One startup-script GPO currently spans every tier | Low |
| Disable the five never-used seed users | Initial passwords, no purpose | Runbook seed data |
| Rotate svc-audit's keytab on a schedule | Its password never expires | |
| CIS reviewed pass on lnx01 | 108 failures left | Review the generated remediation before running any of it |
| Decide on `labuser` | Disabled; origin unknown | Delete once its origin is known |
| Keep or document the C-OpenSSH-Server GPO | It isn't in the runbook | Either way, the runbook should say |

## Making the blind spots visible

svc-audit deliberately can't see several things: fine-grained password policy, the effective audit
policy, NTFS and share permissions, firewall rules, Defender/BitLocker/patch state, LDAP channel
binding, DNS zone settings. Making it an admin would undo the whole design. The better route is the
one the runbook already uses for security-policy exports: **JEA**. JEA endpoints expose a fixed set
of commands, run under a temporary privileged account, to a non-admin caller. Adding read-only
functions such as `auditpol /get`, `Get-NetFirewallRule` and `Get-MpComputerStatus` would shrink
the blind-spot list without giving the auditor any write path.

## Small fixes to the audit itself

- The agent couldn't read dc02's security log, because it queried it remotely over RPC, which is
  blocked. Running the same query *on* dc02 through the WinRM query script works. That's one line in
  the prompt.
- From the next night on, the run compares against post-fix evidence, so the first real drift report
  shows whether the baseline holds.

## Keeping the runbook honest

Several fixes were runbook changes, not cleanups: ca01 as Tier 0, LAPS on servers, the DC deny GPO,
the Pre–Windows 2000 dependencies, and the SSH baseline. The fix README lists the runbook sections to
update, so the next rebuild starts where this one ended rather than where it began.
