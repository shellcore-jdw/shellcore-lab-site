---
title: Findings
description: What the first full audit found, why each finding matters, and where each one stands after the fixes.
sources:
  - title: Lab journal (findings, 2026-12-14)
    note: the status tracker this page is edited from
  - title: Full audit write-up (2026-12-14)
    note: exact commands and evidence lines for every finding
  - title: Nightly agent report, second post-fix run (2026-12-14)
    note: the 14 findings classified at the end of this page
  - title: AD Lab Build Runbook (my own build document)
    note: 4.1 tiering, 4.3 AGDLP, 4.4 password policy, 4.5 GPOs, 4.6 LAPS, 5.1 AD CS, 5.3 SQL, 5.4 Linux, 9.3–9.6 audit
  - title: Microsoft Learn, Active Directory security groups (Pre–Windows 2000 Compatible Access, Windows Authorization Access)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/understand-security-groups
  - title: Microsoft Learn, Protected Users security group
    url: https://learn.microsoft.com/en-us/windows-server/security/credentials-protection-and-management/protected-users-security-group
  - title: Microsoft Learn, Enable LDAP signing in Windows Server
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/enable-ldap-signing-in-windows-server
  - title: Microsoft Support, LDAP channel binding and LDAP signing requirements (KB4520412)
    url: https://support.microsoft.com/en-us/topic/2020-2023-and-2024-ldap-channel-binding-and-ldap-signing-requirements-for-windows-kb4520412-ef185fb8-00f7-167d-744c-f299a66fc00a
  - title: Microsoft Learn, ms-DS-MachineAccountQuota attribute
    url: https://learn.microsoft.com/en-us/windows/win32/adschema/a-ms-ds-machineaccountquota
  - title: Microsoft Learn, Guidance on disabling system services (Print Spooler)
    url: https://learn.microsoft.com/en-us/windows-server/security/windows-services/security-guidelines-for-disabling-system-services-in-windows-server
  - title: Microsoft Learn, Windows LAPS concepts (password encryption)
    url: https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-concepts-overview
  - title: Microsoft Learn, Certification Authority role
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-cs/certification-authority-role
  - title: Microsoft Learn, Protected accounts and groups (AdminSDHolder)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/plan/security-best-practices/appendix-c--protected-accounts-and-groups-in-active-directory
  - title: OpenBSD manual, sshd_config(5)
    url: https://man.openbsd.org/sshd_config
  - title: sudoers manual (the empty-string argument rule)
    url: https://www.sudo.ws/docs/man/sudoers.man/
  - title: NIST SP 800-63B (password rules)
    url: https://pages.nist.gov/800-63-4/sp800-63b.html
---

The first full audit ran on 14 December 2026, the day the lab build was finished. Claude did the
investigation as the read-only `svc-audit` account and wrote up every finding with the
command that proves it. I checked each finding against my runbook. Several weren't
"misconfigurations" at all: they were gaps or shortcuts in my own design. The page says which.

How it was found: [The audit](/audit/). How it was fixed: [Fixes](/fixes/). What went wrong along
the way: [Lessons](/lessons/).

## The two attack paths

The individual findings matter less than the chains they form. The audit summarised two:

{{< diagram name="attack-paths" caption="The two chains, with the finding that enabled each step. Red boxes are where each chain ends." >}}

1. **Any domain user → root on lnx01 → Tier 1 → root CA → whole domain.** Root on the Linux box
   was reachable through the audit account's sudo rule (finding 4) or an unpatched kernel
   (finding 2). lnx01 kept the Kerberos tickets that Tier 1 admins forwarded when they logged in
   (finding 8). Tier 1 admins were administrators of the enterprise root CA (finding 1), and whoever
   controls a CA can issue a logon certificate for any account.
2. **Any domain user → workstation shell → local-admin harvest.** SSH on the workstations accepted
   password logons from every domain user (finding 3), and ws02 had an unmanaged extra local
   admin (finding 7).

Fixing finding 1 breaks both chains, which is why it's the only Critical.

## Status at a glance

| # | Severity | Finding | Where it came from | Status |
|---|---|---|---|---|
| 1 | Critical | Tier 1 admins own the root CA | My runbook ("for simplicity") | Fixed |
| 2 | High | lnx01: 84 security advisories pending, 14 Critical | Not patched after build | Fixed |
| 3 | High | Workstation SSH open to every domain user | Runbook gap + hand-edited configs | Fixed |
| 4 | High | The audit account is root on lnx01; the agent had unrestricted shell | Runbook gap | Fixed |
| 5 | Medium | Coercion/relay ingredients: Spooler, no LDAP signing, machine quota 10 | Windows defaults | Fixed |
| 6 | Medium | No LAPS on servers | Runbook scope | Fixed |
| 7 | Medium | Unmanaged extra local admin on ws02 | Drift: not in the runbook | Fixed (disabled) |
| 8 | Medium | lnx01 SSH/PAM: root login, no lockout, `nullok`, kept tickets | Runbook gap | Fixed |
| 9 | Medium | Privileged accounts unprotected; no tier deny on the DCs | Runbook scope | Fixed |
| 10 | Low | Audit policy gaps | Runbook scope | Applied, can't be verified |
| 11 | Low | lnx01 general hardening: 124 CIS failures | Not hardened yet | Partly fixed |
| 12 | Low | Never-used users; Pre–Windows 2000 group too broad | Defaults | Partly fixed |
| 13 | Low | Audit evidence world-readable on audit01 | Runbook permissions | Fixed |
| 14 | Info | No password expiry; fine-grained policies unreadable | Runbook design | By design |

## The findings, explained

### 1. Critical: Tier 1 admins owned the enterprise root CA

**What was wrong.** ca01 sat in the ordinary servers OU, so the Tier 1 local-admin GPO made
`GG-Tier1-Admins` local administrators there. The CA's own permissions grant *CA Administrator*
and *Certificate Manager* to the local Administrators group. So every Tier 1 admin was, in
effect, a CA administrator.

**Why it matters.** An enterprise CA is trusted by the whole forest to vouch for identities. A
CA administrator can export the CA's private key and sign a logon certificate for any account
(a "golden certificate"), or reconfigure the CA to issue whatever they like (known as ESC7).
Either way, that's full domain compromise, and it survives every password reset. In tier terms,
the CA is a Tier 0 asset that was being run by Tier 1. Worse, the Tier 0 deny GPO on that OU
locked *Tier 0* out of the CA it should own.

**How it was found.**
```text
ssh ca01 'net localgroup administrators'     → ... SHELLCORE\GG-Tier1-Admins
ssh ca01 'certutil -getreg CA\Security'      → Allow CA Administrator  BUILTIN\Administrators
```

**Where it came from.** My own runbook. It even says an enterprise root CA "is functionally Tier 0
in production", then keeps ca01 in the servers OU "for simplicity". So the fix was a runbook
change, not a cleanup.

**Fix.** A new `OU=Servers,OU=Tier0,OU=Admin` with its own GPOs: deny Tier 1 and Tier 2, LAPS for
Tier 0, plus the baseline GPOs ca01 would otherwise lose. Then ca01 moved in, and `GG-Tier1-Admins`
was removed from its Administrators group.

**Status: fixed.** ca01's local admins are now its own Administrator and Domain Admins. The CA
role ACL is Domain Admins, Enterprise Admins and the local Administrators group only.

### 2. High: lnx01 was 84 security advisories behind

**What was wrong.** The Linux member ran kernel 264.16.1, with fixes up to 264.25.1 available:
14 Critical (including two kernel advisories), 55 Important and 15 Moderate advisory lines.

**Why it matters.** A kernel privilege escalation turns any login on lnx01 into root, and root on
lnx01 is the start of attack path 1. It also exposed a blind spot: **Lynis reported "0 warnings"
because it had skipped its package-vulnerability tests.** A clean scan was hiding the problem.

**How it was found.**
```text
ssh lnx01 'dnf -q --cacheonly updateinfo list --security | awk "{print \$2}" | sort | uniq -c'
```

**Fix.** `dnf upgrade --security` and a reboot. The nightly collector now records pending
advisories, the running kernel and whether a reboot is needed, so this can't hide again.

**Status: fixed.** 0 pending advisories; kernel 264.25.1 running.

### 3. High: workstation SSH accepted passwords from every domain user

**What was wrong.** A GPO I'd added outside the runbook (C-OpenSSH-Server) installs sshd on every
Windows host. On ws01 and ws02 the config had no `AllowGroups`, and Windows OpenSSH allows password
logons by default. The servers did have `AllowGroups`, but only because I'd edited the file by
hand. A rebuilt host would come up open.

**Why it matters.** Any domain user could get a shell on a workstation, even users with no RDP
rights there. That's attack path 2's entry point, and it sidesteps the logon restrictions the
tier GPOs are built on.

**How it was found.** `findstr` for `AllowGroups` in each host's `sshd_config`: present on the 5
servers, absent on both workstations. Reading the GPO's startup script showed it never wrote a config.

**Fix.** One managed baseline script (`Deploy-SSHD.ps1`) that both the GPO and the fix scripts
run. It sets `AllowGroups administrators "openssh users" shellcore\gg-audit`,
`PasswordAuthentication no` and `PubkeyAuthentication yes`, opens port 22 from the management
subnet only, and disables the any-source firewall rule.

**Status: fixed** on all seven Windows hosts, and svc-audit's key logons still work.

### 4. High: the audit account was root on lnx01, and the agent had an unrestricted shell

**What was wrong.** The sudo rule for the `audit` account allowed `oscap` and `lynis` as root
**with any arguments**. OpenSCAP's `--remediate` runs the scripts inside whatever content you
give it. Separately, the nightly agent ran with `--allowedTools "Bash,…"`: any shell command.

**Why it matters.** Whoever controlled the audit account on audit01 had root on lnx01, which is
the first step of attack path 1. And the agent reads text that ordinary users can write (user
descriptions, GPO names, share names) while holding a Kerberos keytab and an SSH key to every
host. That's a prompt-injection path into a very well-connected process. **The auditor hadn't
audited its own access.**

**How it was found.**
```text
ssh lnx01 'sudo -n -l'   → (root) NOPASSWD: ... /usr/bin/lynis, /usr/bin/oscap, ...
grep allowedTools /opt/audit/run.sh
```

**Fix.** Two root-owned wrapper scripts that take no arguments. In sudoers, `""` after a command
means "no arguments allowed". The agent's tools were narrowed to `ssh`, the two WinRM query
scripts, `kinit`/`klist` and file reads.

**Status: fixed.** `sudo -l` on lnx01 lists exactly four commands, and free-form `lynis` is refused.

### 5. Medium: the ingredients for coercion and relay attacks

**What was wrong.**
- The Print Spooler was running on every Windows host, including both DCs.
- The DCs didn't require LDAP signing.
- Any user could create up to 10 computer accounts (`ms-DS-MachineAccountQuota`).

**Why it matters.** Together these are the classic relay kit. The Spooler lets any user make a DC
authenticate to a machine they control. Unsigned LDAP lets that authentication be relayed to the
directory. A self-made computer account gives the attacker something to grant rights to (for
example resource-based constrained delegation). Microsoft's own guidance says the Spooler is OK to
disable on anything that isn't a print server.

**Fix.**
- A DC baseline GPO: LDAP signing *Require*, channel binding *Always*, SMB client signing, Spooler
  off. LDAP signing is skipped automatically if any DC has logged unsigned binds (event 2887) in the
  last week.
- Spooler off on member servers too.
- Machine account quota set to 0. The runbook's joins use an admin account, so nothing breaks.

**Status: fixed.** No unsigned-bind events since.

### 6. Medium: no LAPS on servers

**What was wrong.** Windows LAPS managed only the workstations' local admin. On ca01, fs01 and
sql01 the built-in Administrator was enabled, recently used, and had a password set by hand.

**Why it matters.** Servers cloned from one image likely share that password, so one compromised
server opens the others, including the CA.

**Fix.** Two new LAPS GPOs. Server passwords are encrypted so only `GG-Tier1-Admins` can read
them, and ca01's only Tier 0. Encryption means even someone who can read the attribute can't use
it without being in the right group.

**Status: fixed.** All three servers rotated on the day.

### 7. Medium: an unmanaged extra local admin on ws02

**What was wrong.** A local account `labuser` was in ws02's Administrators group with "password not
required" set. It isn't in the runbook, and I still don't know where it came from. The local-admin
GPOs use the Group Policy Preferences *Update* action, so they never remove stray members.

**Why it matters.** A local admin on a workstation can harvest the credentials of everyone who
signs in there.

**Fix.** Removed from Administrators and disabled, but not deleted until I know its origin. The
LAPS-managed `labadmin` account also had "password not required" set, now cleared.

> [!NOTE]
> The agent's first suggestion was to switch the GPOs to *Replace* mode. That would also have
> deleted `labadmin`, the account LAPS manages, so the stray member was removed directly instead.

### 8. Medium: lnx01's SSH and PAM let credentials pile up

**What was wrong.** `sshd -T` showed:
- root could log in with a key
- 6 password tries per connection, and no `pam_faillock`, so no lockout
- `nullok`, so local accounts with empty passwords could log in
- sshd **accepted delegated Kerberos tickets and kept them after logout**

**Why it matters.** The last one is the subtle one. Every Tier 1 admin who SSHed in with ticket
forwarding left a reusable Tier 1 ticket on the box for whoever got root next. That's the link
between findings 2/4 and finding 1.

**Fix.**
- An sshd drop-in: no root login, `MaxAuthTries 3`, no forwarding, `GSSAPIDelegateCredentials no`,
  `GSSAPICleanupCredentials yes`, and `AllowGroups` for Tier 1, `audit` and `wheel`.
- `authselect enable-feature with-faillock` and `without-nullok`.

**Status: fixed.** The four related OpenSCAP rules now pass.

### 9. Medium: privileged accounts unprotected, and no tier deny on the DCs

**What was wrong.**
- Only the Tier 0 admin was in Protected Users. The built-in Administrator and the Tier 1 and Tier 2
  admins could be delegated, and their credentials cached.
- Nothing denied Tier 1 or Tier 2 logons on the domain controllers themselves.

**Why it matters.** Protected Users blocks NTLM, DES and RC4, stops delegation, and caps tickets at
four hours. That makes stolen credentials much less useful. And a tier model that keeps Tier 1
off the CA but not off the DCs has a hole in the middle.

**Fix.**
- The Tier 1 and Tier 2 admins added to Protected Users; Administrator marked "sensitive, cannot be
  delegated".
- A DC baseline GPO, linked first, that denies Tier 1 and Tier 2 interactive, RDP, batch and
  service logons. Network logon is left alone, because everyone needs to read SYSVOL.

**Status: fixed.**

### 10. Low: audit policy gaps

The audit-baseline GPO left out the event categories findings 1 and 5 would generate: computer
account management, policy change, sensitive privilege use, special logon and detailed file share.
Seven subcategories were added. **svc-audit can't run `auditpol`**, so I can't prove from the
audit side what's actually logged. The status is *applied, unverified*, and that's stated rather
than assumed.

### 11. Low: lnx01 general hardening

OpenSCAP's CIS Server Level 1 profile failed 124 of 324 rules; the Lynis hardening index was 68. The
kernel settings were fixed (ptrace scope, ICMP redirects, suid dumps). The rest (AIDE, auditd rules,
GRUB password and so on) needs a reviewed pass, not a blind remediation script. **Now: 108
failures, Lynis 75.** Two of the remaining "failures" are settings already in effect that CIS
wants written to a specific file.

### 12. Low: leftovers and a too-broad default group

- **Five seed users that never logged on** still have their initial passwords. Still open.
- **Pre–Windows 2000 Compatible Access contained Authenticated Users.** Microsoft's docs say
  members of that group have read access to every user and group in the domain: a Windows NT
  compatibility setting. The fix removed Authenticated Users and **caused two regressions**:
  SSH logons broke on four hosts, and svc-audit lost read access to user accounts. Both are
  [on the Lessons page](/lessons/). The group now holds `CA01$` and Domain Computers, and the audit
  group has its own explicit read permission.
- **svc-audit's password never expires.** That's a keytab account; rotation is on the [to-do list](/next/).

**Status: partly fixed.**

> [!NOTE]
> Retracted: the agent first flagged `sadmin` as a dormant, admin-looking account. The runbook
> defines it as my daily, deliberately non-admin account. Read the design before calling
> something a finding.

### 13. Low: audit evidence was world-readable

`/opt/audit` was mode 755: any local user on audit01 could read a ready-made list of the domain's
weaknesses. Now group-only, and the nightly service runs with `UMask=0027`. **Fixed.**

### 14. Info: the password policy is fine

The default policy has a 14-character minimum, complexity, a history of 24, lockout after 10
attempts, and **no maximum age**. The agent's first report rated "passwords never expire" as High.
That's the old checklist view. NIST SP 800-63B now says verifiers *shall not* require periodic
changes, and should force a change only on evidence of compromise. Long passwords with lockout and
no expiry is the runbook's deliberate design. What's missing is a check against breached passwords.

Two fine-grained policies exist (PSO-Tier0, PSO-ServiceAccounts), but svc-audit can't read them.

## Planted on purpose

The runbook plants a few weaknesses for the attack phase. The audit is told about them, and they're
labelled rather than reported as surprises:

| Item | Why it's there |
|---|---|
| `svc-sql`: a weak password and an SPN | The Kerberoasting target for Phase 7. Already migrated to a group Managed Service Account (`gmsa-sql`), so the old account is disabled. |
| `GG-Sales-Users` in `DL-Share-Finance-RO` | The runbook's AGDLP example (4.3): Sales gets read-only access to the Finance share. It shows the pattern, and it's a cross-department grant an auditor should notice. |
| Recycle Bin restores and helpdesk password resets in the logs | Runbook drills, not incidents. |

## Checked and clean

Things that are often wrong in real domains, and weren't here:
- No AS-REP-roastable or Kerberoastable user accounts (only krbtgt's built-in SPN).
- Delegation only on the DCs, and the gMSA is limited to sql01.
- No unusual permissions on AD objects. AdminSDHolder (the template that protects admin
  accounts) and SYSVOL are at their defaults.
- AD CS: none of the common template misconfigurations (ESC1–4). The "any subject name" flag is off,
  encrypted requests are enforced, and CA auditing is on.
- SMB signing required, SMB1 off, NTLMv2 only, no LM hashes, Netlogon signed and sealed, UAC on, and
  Guest disabled, on every host.

## What svc-audit can't see

A least-privilege reader gets **empty answers, not "access denied"**, so "none found" and
"couldn't look" look the same. These are reported as gaps, never as clean:

| Item | Why it matters |
|---|---|
| Fine-grained password policy settings | The real rules for admins and service accounts |
| Effective audit policy (`auditpol`) | Whether finding 10's events are actually logged |
| NTFS and share permissions on fs01 | Who can actually read Finance |
| Windows Firewall rules | Whether the any-source SSH rule is really off |
| Defender, BitLocker, patch level | Endpoint hygiene |
| LDAP channel binding state, WebClient service | Whether a relay works today |
| DNS zone update mode | Insecure dynamic updates |
| LAPS passwords | Correct: only the expiry time is visible |

The plan for these is to add read-only functions to the audit's JEA endpoint, which shrinks the
list without making svc-audit an admin. See [What's next](/next/).

## The second run, after the fixes

After the fixes I ran the nightly pipeline twice. The first post-fix run caught the svc-audit
blindness. The second, with read access restored, produced 14 findings. I didn't take them at face
value. Here's how each was classified against the runbook:

| # | Agent's finding | My assessment |
|---|---|---|
| 1 | Built-in Administrator used from several hosts | **Expected:** the build used it (AD CS setup, domain joins). Daily work moved to the tier admins. The follow-up is right: reset its password and reboot those hosts to clear old sessions. |
| 2 | The deny-tier GPOs don't list Domain Admins / Enterprise Admins / Administrator | **Valid runbook gap**, but the suggested fix is dangerous (see below). |
| 3 | audit01 is an unmanaged Tier 0 dependency | **The access is by design, the risk is real.** It matches [firewall finding 1](/firewall/): workstations could reach audit01. |
| 4, 5, 13 | lnx01 password SSH, no auditd rules, CIS gaps | By design (the runbook uses password SSH), or already on the CIS list. |
| 6 | Administrator in Enterprise Admins / Schema Admins | By design (runbook 4.10, 5.1). |
| 7 | Five never-used users | Known (finding 12), still open. |
| 8 | "Swap Domain Computers in Pre–Windows 2000 for Windows Authorization Access" | **Partly wrong.** It claimed Authenticated Users can read users anyway; I'd just shown they can't. That group only grants read of one token-groups attribute, and was never tested for the SSH case. |
| 9 | The CA publishes templates the lab doesn't need | **New, valid, low.** |
| 10 | NTLM unrestricted, anonymous restrictions at default | **New, valid.** It fits an NTLMv1 anonymous logon I'd spotted from ca01. |
| 11 | No command lines in process-creation events | **Valid.** |
| 12 | One SSH GPO spans all tiers; the old script copy left in SYSVOL | **Valid, low.** The copy is the fix script's backup and can go. |
| 14 | `labuser` disabled, no password required | Accurate. Deleting it is still my call. |

> [!CAUTION]
> For finding 2, the agent suggested adding `BUILTIN\Administrators` to the deny-logon rights on
> servers and workstations. **Don't.** On a member machine that well-known group is the *local*
> Administrators group, which contains the tier admin group and the LAPS account. Denying it would
> lock every administrator out of every machine. The right version denies Domain Admins, Enterprise
> Admins and Schema Admins. An AI auditor's fix is a proposal, not an instruction.

The new valid items (9, 10, 11, the deny-GPO gap and the Administrator reset) are the
[round 2](/next/) list.
