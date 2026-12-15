---
title: Lessons
description: Everything that went wrong, including the agent's mistakes, my design gaps, and two regressions my own fixes caused, told as symptom, evidence, cause, fix and lesson.
sources:
  - title: Lab journal (corrections and lessons)
    note: the raw notes this page is edited from
  - title: Lab journal (session log, 2026-12-14, part 5)
    note: the step-by-step evidence behind each story
  - title: AD Lab Build Runbook (my own build document)
    note: 4.1 tiering, 4.4 password policy, 4.5 Group Policy, 4.12 remote administration, 5.1 AD CS, 9.2–9.4 audit box
  - title: Microsoft Learn, Protected Users security group
    url: https://learn.microsoft.com/en-us/windows-server/security/credentials-protection-and-management/protected-users-security-group
  - title: Microsoft Learn, Active Directory security groups (Pre–Windows 2000 Compatible Access)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/understand-security-groups
  - title: Microsoft Open Specifications, MS-SFU (Kerberos S4U extensions), overview
    url: https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-sfu/1fb9caca-449f-4183-8f7a-1a5fc7e7290a
  - title: Microsoft Learn, OpenSSH Server configuration for Windows
    url: https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_server_configuration
  - title: Microsoft Learn, Get-LapsADPassword
    url: https://learn.microsoft.com/en-us/powershell/module/laps/get-lapsadpassword
  - title: Microsoft Learn, Windows LAPS concepts (password encryption)
    url: https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-concepts-overview
  - title: OpenBSD manual, sshd_config(5)
    url: https://man.openbsd.org/sshd_config
  - title: sudoers manual (the empty-string argument rule)
    url: https://www.sudo.ws/docs/man/sudoers.man/
  - title: NIST SP 800-63B (password rules)
    url: https://pages.nist.gov/800-63-4/sp800-63b.html
---

This is the page I'd want to read on someone else's site. The audit and the fixes went well in
the end, but the useful part is how they went wrong. Some mistakes were the AI agent's, some were
mine, and two were regressions my own fixes caused that only showed up later. None of them were
hidden, because every step was checked against evidence rather than assumed.

## The fix that broke SSH on four hosts

**Symptom.** Halfway through applying the fixes, SSH key logons for the audit account started
failing on fs01, sql01, ws01 and ws02. The connection reset right after the key exchange. dc01,
dc02 and ca01 still worked.

**Evidence.** The domain controllers' Kerberos logs (event 4769) showed what Windows OpenSSH does at
that moment: the *host* asks the KDC for a ticket on the user's behalf. That's an S4U2Self
request, the Kerberos extension a service uses when the user authenticated some other way, here an
SSH key. Until 15:02 every host got `0x0` (success). Since then the broken hosts got `0x6`:
*client principal unknown*. ca01's requests still succeeded.

**Cause.** The Tier 0 script had just removed Authenticated Users from **Pre–Windows 2000 Compatible
Access** (finding 12). Microsoft's docs describe that group as having read access to all users and
groups. It's an NT-era compatibility default, and tightening it is common advice. But svc-audit has
no UPN, so each host has to look the account up in the directory before it can ask for the ticket,
and that lookup worked only through the group. The one member server still working was ca01,
because AD CS setup had added `CA01$` to the group itself.

Why didn't the dry run or my first checks catch it? sshd only re-reads its config and makes these
calls when it restarts. The hosts broke one by one, as each sshd restarted after the change.

**Fix.** I tested on one host first, with a control. I added `FS01$` to the group and purged fs01's
machine tickets, with no reboot. SSH to fs01 worked within a minute, and the DC logged `0x0`. sql01,
left alone, still failed with `0x6`. Then I added **Domain Computers**: computers keep the read they
need, and user accounts still lose it, which keeps the point of the finding.

```powershell
Add-ADGroupMember -Identity 'Pre-Windows 2000 Compatible Access' -Members 'Domain Computers'
Invoke-Command -ComputerName sql01 -Credential $t1 { klist -li 0x3e7 purge }   # refresh machine tickets
```

**Lesson.** Before tightening a broad default group, list *who reads through it*. A dry run shows
what a script will change, not what will break later. And test a fix on one host, with a control.

## The same fix blinded the auditor

**Symptom.** The first full audit after the fixes reported, correctly, that it could no longer read
user accounts. `Get-ADUser` as svc-audit returned empty values for `userAccountControl`,
`servicePrincipalName` and `pwdLastSet` on 13 accounts. Only the built-in Administrator was still
readable.

**Cause.** The same group change. The default permissions on user objects grant read to Pre–Windows
2000 Compatible Access, and svc-audit had read users only through Authenticated Users' membership.
Administrator stayed readable because admin accounts get their permissions from a separate
template (AdminSDHolder). From the change until the fix, the audit was blind to every Kerberoasting,
AS-REP-roasting and "password not required" flag in the domain, **and an empty result looks
exactly like a clean one.**

**Fix.** Rather than undo the finding, I gave the audit group its own read permission on user
objects in the three places users live:
```text
dsacls "OU=Corp,DC=ad,DC=shellcore,DC=net" /I:S /G "SHELLCORE\GG-Audit:GR;;user"
```
After rerunning the collector, the user data matched the morning's collection field for field.

**Lesson.** Pre–Windows 2000 Compatible Access had **two** hidden dependents, not one, and neither
showed up until something restarted or the next collection ran. Treat empty results from a
least-privilege reader as "couldn't see", never as "nothing there". That rule is in the agent's
prompt, and it's why this was caught.

## "Access is denied", from a machine to itself

**Symptom.** The Tier 0 script's dry run worked for dc02 and ca01 but failed on dc01, the machine it
was running on: `Connecting to remote server dc01 failed … Access is denied`.

**Evidence.** dc01's WinRM log showed the session failing at shell creation 3 ms after it opened.
There was no Kerberos ticket request for dc01 at that moment (there were for dc02 and ca01), and
no logon or failed logon for the admin.

**Cause.** The Tier 0 admin is in **Protected Users**, which can't use NTLM. A PowerShell remoting
connection to the machine you're already on doesn't get a Kerberos ticket here, so it's refused.
I'm fairly sure of that explanation; the logs above are what I actually saw.

**Fix.** The script now handles the local machine in-process and only remotes to the others.

**Lesson.** An admin script shouldn't remote to the machine it runs on. And this is what dry runs
are for: it failed safely, before changing anything.

## LAPS said "Unauthorized", and that was good news

**Symptom.** The Tier 1 script's check reported `decrypted=Unauthorized` for both servers' LAPS
passwords, and the account name came back empty.

**Evidence.** The LAPS policy was correct: passwords backed up to AD, encrypted to `GG-Tier1-Admins`.
Both servers' expiry dates were exactly 30 days out, so both had just rotated.

**Cause.** My check was wrong. Microsoft's docs for `Get-LapsADPassword` say `-Credential` is used
*when querying AD*; decryption happens as the user you're signed in as. I was signed in as Tier 0,
and only Tier 1 can decrypt. So "Unauthorized" proved the design was working: Tier 0 can't read
Tier 1's local admin passwords.

**Fix.** The check now says "encrypted, not readable by Tier 0 (expected)" and prints the real test:
sign in on a Tier 1 server as the Tier 1 admin and run `Get-LapsADPassword`.

**Lesson.** Know whose identity each part of a tool uses. A result that looks like a failure can be
the control working.

## I was wrong about an sshd option

**What happened.** Reviewing the Linux dry run, I (Claude) said `GSSAPIDelegateCredentials no` in
the sshd config was a client-only option that the server would silently ignore. After the live run,
lnx01's effective config listed it, and Rocky Linux's own `man sshd_config` documents it as a server
option: "Accept delegated credentials on the server side. The default is yes."

**Cause.** I relied on what upstream OpenSSH documents. This option is a downstream addition in the
Red Hat family, and I didn't check the distribution's man page.

**Lesson.** Check the man page on the actual system, not memory of upstream. The line was right all
along: it's what stops Tier 1 tickets piling up on lnx01 (finding 8).

## Two mistakes in my own instructions

**Symptom.** Applying the Linux fix, the first copy of the script failed with "Permission denied".
Retried as the audit account, `scp` asked for a password instead of using Kerberos, and nothing
reached lnx01.

**Cause.**
- The README said to run the step as my normal user, but the fix folder is readable only by
  `audit`. I'd tightened that myself as part of finding 13.
- Switching user with `sudo -iu audit` also switches the Kerberos ticket cache. The Tier 1 ticket I'd
  just obtained stayed behind.

**Fix.** Copy the script out with `sudo -u audit cat`, check its hash, and copy it from the normal
user's home with the Tier 1 ticket. The Tier 1 ticket never enters the audit account. Nothing on
lnx01 had changed.

**Lesson.** Check run instructions against the permissions they assume. Your own hardening changes
the ground under your instructions.

## Verification overwrote the evidence

**What happened.** After the fixes, I reran the Linux collectors to confirm them. They write to
`evidence/<today>/`, so they replaced that morning's pre-fix lnx01 evidence. The numbers survived in
the morning's report, but that night's drift comparison would understate the change.

**Lesson.** Before re-collecting on an audit day, copy the day's evidence aside. I did that for every
later run, and the pre-fix evidence now lives in an archive folder.

## The agent's first report

The very first nightly report, written before anyone told the agent about the runbook, had several
claims that didn't survive checking:

| The agent said | Reality | Lesson |
|---|---|---|
| "No fine-grained password policy" | Two exist; svc-audit can't read them | Empty ≠ none |
| "Domain passwords never expire": **High** | Long passwords + lockout + no expiry is what NIST SP 800-63B now recommends, and it's the runbook's design | Rate against current guidance, not old checklists |
| A Recycle Bin restore: "confirm who did it" | A runbook drill | The auditor must know what's planted (now in its prompt) |
| The planted Kerberoasting account and AGDLP example, unlabelled | Planted on purpose | Same |
| "Finance share = Everyone: Full" | Not reproducible; the runbook builds something narrower | Every claim needs a command that reproduces it |
| Cited a helper script in `/tmp` as evidence | The file was gone | The agent now passes PowerShell inline; no throwaway files |
| Missed lnx01's 84 pending security advisories | Lynis had *skipped* its package tests; "0 warnings" looked clean | A scanner's silence isn't a pass. Check what it skipped. |
| Missed its own root-equivalent sudo rule and unrestricted shell | It didn't audit its own access path | Audit the auditor |

## Claude's own first pass

The full audit Claude did by hand was better, but not clean either:

| Claude said | Correction | Lesson |
|---|---|---|
| `sadmin` is a dormant, admin-looking account | It's my daily, deliberately non-admin account | Read the design before calling something a finding |
| The Tier 1/2 scripts can't run from dc01: they'd need logon rights there | `Invoke-Command -Credential` is a network logon on the target, which the runbook uses | Know which logon type a tool actually uses |
| ca01 in the servers OU is drift | My runbook chose it "for simplicity" | Still Critical, but the fix is a design change |
| Fix the stray local admin by switching the GPOs to *Replace* | That would delete the LAPS-managed account too | Remove the stray member directly |
| Guest has interactive-logon rights on workstations | That's the Windows 11 default, and Guest is disabled | Compare against the OS default before flagging |
| `pkill -f <pattern>` to stop a hung sweep | It killed its own shell: the pattern matched its own command line | Kill by PID |

And one from the second post-fix report: the agent proposed denying `BUILTIN\Administrators` logons on
every server and workstation. On a member machine that's the *local* Administrators group, so it
would have locked out every admin, including the LAPS account. It was caught in review, not by
running it. See [Findings](/findings/#the-second-run-after-the-fixes).

## Technique notes

Small things that saved time and are worth reusing:

- **Quoting PowerShell through cmd.exe over SSH** is miserable. `-EncodedCommand` with Base64
  UTF-16LE avoids it completely.
- **Validate PowerShell without running it:**
  `[System.Management.Automation.Language.Parser]::ParseInput(...)` on any Windows box catches
  syntax errors before a dry run.
- **Test a config-file rewrite safely:** run the edit logic in memory against the real file's
  contents, and check that a second pass changes nothing.
- **GPO security settings from a script:** write `GptTmpl.inf` (UTF-16) into the GPO's SYSVOL
  folder, register the Security client-side extension on the GPO, and bump the version in both AD
  and `GPT.INI`. That's what the editor does behind its GUI.
- **In sudoers, `command ""`** means "this command, no arguments". A bare path allows any arguments.
- **Read a PDF with no tools installed:** walk the objects, ASCII85-decode, inflate, and pull out
  the text operators. Run Python isolated (`-I`), because the file is untrusted input. That's how
  the agent read my 129-page runbook on a box with nothing installed.

## What I'd tell myself before starting

1. **Read the design document before the first finding.** Half the agent's early errors were
   "this looks wrong" about things the runbook did on purpose.
2. **A least-privilege reader sees less than it thinks.** Make "couldn't see" a first-class answer.
3. **Audit the auditor.** Its own access path was one of the three High findings (finding 4), and it didn't report it.
4. **Dry runs show what a change does, not what it breaks.** Check the dependents, test on one host
   with a control, and re-audit after the change. The re-audit caught both regressions.
5. **Keep a human in the loop on fixes.** The one dangerous suggestion of the day, denying
   `BUILTIN\Administrators`, came from the AI. It died in review.
