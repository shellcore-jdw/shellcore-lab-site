---
title: Phase 4. Identity, groups and password policy
description: Tiered admin accounts, department users from a CSV, AGDLP groups, and a password policy built on length and lockout instead of forced rotation.
weight: 60
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 4, sections 4.1–4.4
  - title: Microsoft Learn, Enterprise access model (and its evolution from the AD tier model)
    url: https://learn.microsoft.com/en-us/security/privileged-access-workstations/privileged-access-access-model
  - title: Microsoft Learn, Implementing least-privilege administrative models
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/plan/security-best-practices/implementing-least-privilege-administrative-models
  - title: Microsoft Learn, Protected Users security group
    url: https://learn.microsoft.com/en-us/windows-server/security/credentials-protection-and-management/protected-users-security-group
  - title: Microsoft Learn, Active Directory security groups (scopes and default groups)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/understand-security-groups
  - title: Microsoft Learn, Advanced AD DS management with ADAC (fine-grained password policies)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/get-started/adac/introduction-to-active-directory-administrative-center-enhancements--level-100-
  - title: NIST SP 800-63B, Authentication and authenticator management
    url: https://pages.nist.gov/800-63-4/sp800-63b.html
---

Phase 4 is where the lab stops being "a domain" and becomes "a domain run properly". The runbook's
rule for this whole phase: **do every task once in the GUI** so I know where it lives, **then again in
PowerShell** so I can repeat it at scale. This page covers who exists and what they can do. The next
two pages cover [Group Policy, LAPS and delegation](/build/phase-4-policy/) and the
[infrastructure pieces](/build/phase-4-infrastructure/) (gMSA, sites, FSMO, krbtgt, remote admin).

## 4.1 Admin accounts and tiering

### Why tiers

Most real AD compromises follow the same story: a Domain Admin logs on to an ordinary workstation, the
workstation is already compromised, and the attacker lifts the admin's credentials from memory. The
**tier model** (Microsoft's AD tier model, now folded into its enterprise access model) breaks that
chain. Credentials that control the domain are never typed into a machine an attacker can easily reach.

| Tier | Controls | Lab hosts | Admin account | Group |
|---|---|---|---|---|
| 0 | The identity system itself | dc01, dc02 (and later ca01) | `adm-t0-sadmin` | `GG-Tier0-Admins`, nested in Domain Admins |
| 1 | Servers and the apps on them | fs01, sql01, lnx01 | `adm-t1-sadmin` | `GG-Tier1-Admins` |
| 2 | Workstations and their users | ws01, ws02 | `adm-t2-sadmin` | `GG-Tier2-Admins` |

My daily account, `sadmin`, is an ordinary user in `OU=Corp`. It's never an admin anywhere. Each
admin account lives in its own tier's OU, and `GG-Tier0-Admins` is the **only** path into Domain
Admins.

```powershell
$pw = Read-Host -AsSecureString "Initial password"
foreach ($t in 0,1,2) {
  New-ADUser -Name "adm-t$t-sadmin" -SamAccountName "adm-t$t-sadmin" `
    -Path "OU=Accounts,OU=Tier$t,OU=Admin,DC=ad,DC=shellcore,DC=net" -AccountPassword $pw -Enabled $true
  New-ADGroup -Name "GG-Tier$t-Admins" -GroupScope Global -GroupCategory Security `
    -Path "OU=Groups,OU=Tier$t,OU=Admin,DC=ad,DC=shellcore,DC=net"
  Add-ADGroupMember -Identity "GG-Tier$t-Admins" -Members "adm-t$t-sadmin"
}
Add-ADGroupMember -Identity "Domain Admins"   -Members "GG-Tier0-Admins"
Add-ADGroupMember -Identity "Protected Users" -Members "adm-t0-sadmin"
```

### Protected Users

`adm-t0-sadmin` goes into **Protected Users**, a built-in group that hardens how its members
authenticate. Per Microsoft's documentation, members can't use NTLM, can't use DES or RC4 for Kerberos
pre-authentication, can't be delegated, don't have credentials cached, and get Kerberos tickets
capped at 240 minutes (four hours).

> [!WARNING]
> Never put service accounts or computer accounts in Protected Users. They break when NTLM and delegation
> disappear. And remember that a Protected Users member has to use **Kerberos**, so connect to machines
> by **name**. Connect by IP address and Windows falls back to NTLM, which the group refuses.

### Enforcing tiers: allow and deny

Accounts and groups are only half of it. The tiers are **enforced** by Group Policy, built in
[4.5](/build/phase-4-policy/):

- **Deny side:** two GPOs deny the wrong tiers every logon type: console, RDP, network and batch.
  `C-Sec-DenyTier-Servers` (on `OU=Servers`) refuses Tier 0 and Tier 2. `C-Sec-DenyTier-Workstations`
  (on `OU=Workstations`) refuses Tier 0 and Tier 1.
- **Allow side:** two more GPOs make each tier's group a local admin on its own machines.

> [!CAUTION]
> These have to be **two** deny GPOs, not one. Their deny lists differ. Put both tiers into one
> combined GPO and Tier 1 admins get locked out of the very servers they manage.

> [!NOTE]
> **What the audit later found.** Two gaps in this part of the design came up in the
> [first audit](/findings/), and both were fixed:
> - **Only `adm-t0-sadmin` was in Protected Users** (finding 9). Now all three tier admins are.
> - **The domain controllers had no tier deny GPO** (also finding 9). The deny GPOs cover servers and
>   workstations, and the DCs live in their own OU. A new `C-Sec-DC-Baseline` now refuses Tier 1 and
>   Tier 2 console, RDP, batch and service logons on the DCs. Network logon is left alone, because
>   every machine needs SYSVOL.
>
> Putting all the admins in Protected Users had a side effect worth knowing: a Protected Users member
> can't PowerShell-remote back into the machine it's already on. The first Tier 0 fix script failed
> on exactly that during its dry run. See [Lessons](/lessons/).

## 4.2 Departments, users and groups at scale

Nobody creates 500 users by hand, and nobody should create eight by hand either. The runbook drives
user creation from a CSV (`GivenName, Surname, SamAccountName, Department, Title`) with eight people
across Finance, Sales, IT and Service. One loop then:

1. creates a department OU under `OU=Users,OU=Corp` and a `GG-<Dept>-Users` global group for each
   department, and
2. creates each user in their department OU, with an initial password from a prompt and **must
   change at next logon** set, and adds them to their department's group.

### Everyday administration to practise

The day-to-day help-desk work, done in PowerShell so it can be scripted:

| Task | Command |
|---|---|
| Unlock an account | `Unlock-ADAccount -Identity aortiz` |
| Reset a password | `Set-ADAccountPassword -Identity aortiz -Reset -NewPassword (Read-Host -AsSecureString)` |
| Disable a leaver | `Disable-ADAccount -Identity tnguyen` |
| Find locked-out users | `Search-ADAccount -LockedOut` |
| Find stale accounts | `Search-ADAccount -AccountInactive -TimeSpan 90.00:00:00 -UsersOnly` |
| Find "password never expires" | `Search-ADAccount -PasswordNeverExpires -UsersOnly` |
| Move a user | `Move-ADObject -Identity <DN> -TargetPath <OU DN>` |

> [!WARNING]
> Undo the practice changes that bite later. The forced password change on `aortiz` breaks the
> Finance drive-map test in [Phase 5](/build/phase-5-services/) and the credential-capture exercise in
> Phase 7, and `tnguyen` is left disabled. Two lines put them back: `Set-ADUser aortiz
> -ChangePasswordAtLogon $false` and `Enable-ADAccount tnguyen`.

The resets and unlocks also show up later in the audit's evidence. They're the "helpdesk password
reset" drills the agent is told about, so it labels them **planted** rather than suspicious.

### The offboarding drill

The runbook sets a small scripting exercise that real help desks do every week. Take a username, and:
- disable the account,
- reset the password to a random value,
- remove every group membership except Domain Users,
- stamp the date and ticket number into the description, and
- move the account to a Disabled OU.

It's a good interview story because it touches accounts, groups, OUs and auditability at once.

### Close the loop from Phase 3

Now that real users exist, I sign in to ws01 as an ordinary user (`SHELLCORE\aortiz`, not an admin),
check that the profile builds, and run `klist` to see a TGT and service tickets. That proves the join
works for real users, not just for the local checks done at join time.

## 4.3 AGDLP and permissions

**AGDLP** is the classic Windows group-nesting rule:

> **A**ccounts go into **G**lobal groups, Global groups go into **D**omain **L**ocal groups, and
> **P**ermissions are granted to the Domain Local groups.

Global groups describe **who people are** (Finance staff). Domain-local groups describe **what can be
done to a resource** (read the Finance share). Permissions on the resource only ever name the
domain-local group, so a reorganization means changing group membership, never re-permissioning
folders. (Microsoft's security-groups documentation describes the three scopes and where each can be
used.)

```powershell
$g = "OU=Groups,OU=Corp,DC=ad,DC=shellcore,DC=net"
New-ADGroup -Name "DL-Share-Finance-RW" -GroupScope DomainLocal -GroupCategory Security -Path $g
New-ADGroup -Name "DL-Share-Finance-RO" -GroupScope DomainLocal -GroupCategory Security -Path $g
Add-ADGroupMember -Identity "DL-Share-Finance-RW" -Members "GG-Finance-Users"
Add-ADGroupMember -Identity "DL-Share-Finance-RO" -Members "GG-Sales-Users"
```

Finance gets read/write on its share, and Sales gets read-only. The share itself, with these groups
on its ACL, is built on fs01 in [Phase 5](/build/phase-5-services/).

> [!NOTE]
> **Planted on purpose.** Sales reading Finance's share is the runbook's worked AGDLP example, not
> an accident. It shows how a single nesting grants cross-department access. The nightly audit is told
> about it, so it reports it labelled **PLANTED** instead of raising it as a new over-permission.

## 4.4 Password policy

### The domain policy: long, locked out, not rotated

The domain-wide policy lives in the Default Domain Policy, and the runbook sets it to current
guidance: **length and lockout, no forced periodic rotation** for normal users.

```powershell
Set-ADDefaultDomainPasswordPolicy -Identity "ad.shellcore.net" `
  -MinPasswordLength 14 -PasswordHistoryCount 24 -ComplexityEnabled $true `
  -MaxPasswordAge 0.00:00:00 `
  -LockoutThreshold 10 -LockoutDuration 00:15:00 -LockoutObservationWindow 00:15:00
```

`MaxPasswordAge 0` means passwords never expire. That looks alarming on an old checklist. In
fact, NIST SP 800-63B says verifiers **shall not** require periodic password changes, and should force
a change only when there's evidence of compromise. Forced rotation mostly produces predictable
passwords (`Winter2026!`, then `Spring2026!`).

> [!NOTE]
> One detail differs from NIST's current revision: it also says verifiers shall not impose
> composition rules (mixtures of character types), while this policy keeps Windows' complexity
> requirement on. That's a deliberate trade-off in the runbook, since Windows' complexity rule is the
> only built-in check available. I'm recording the difference rather than changing the design.

> [!NOTE]
> **What the audit later found.** The nightly agent's first report rated "domain passwords never
> expire" as **High**. That was wrong. It's the runbook's design and matches current guidance, so the
> agent's prompt now lists it as by design. Lesson: rate findings against current guidance, not old
> checklists. See [Lessons](/lessons/).

### Fine-grained policies: stricter for admins, looser for one service account

One domain policy can't suit everyone. **Fine-grained password policies** (password settings objects,
PSOs) override it for specific users and global groups. They **don't apply to OUs**, a classic
interview question. The lab has two, pulling in opposite directions:

| PSO | Applies to | Precedence | Minimum length | Max age | Lockout | Why |
|---|---|---|---|---|---|---|
| `PSO-Tier0` | `GG-Tier0-Admins` | 10 | 20 | 180 days | 5 tries, 30 min | Domain-controlling accounts get the strictest rules |
| `PSO-ServiceAccounts` | `GG-ServiceAccounts` | 20 | 8 | never | not set | Lets the lab's deliberately weak SQL service account exist without weakening everyone |

```powershell
Add-ADFineGrainedPasswordPolicySubject -Identity "PSO-Tier0" -Subjects "GG-Tier0-Admins"
Get-ADUserResultantPasswordPolicy -Identity "adm-t0-sadmin"    # which policy actually wins
```

The second PSO is realistic in an uncomfortable way. Service accounts often sit under laxer rules than
people do, which is exactly why they're prime **Kerberoasting** targets. The lab's `svc-sql` account
([Phase 5](/build/phase-5-services/)) is the planted example. It gets a short, crackable password so
Phase 7 can crack it, and it's later replaced by a group managed service account
([4.8](/build/phase-4-infrastructure/)).

> [!IMPORTANT]
> **What the audit can't see.** The Password Settings Container is readable by admins only, so the
> read-only audit account can't see either PSO. The agent's first report said "no fine-grained password
> policy". The PSOs were there all along. A least-privilege reader gets **empty answers, not access
> denied**, and empty isn't the same as none. That became one of the audit's core rules; see
> [The audit](/audit/).

## Where this leaves the lab

After 4.1–4.4 the domain has real people in departments, admin accounts separated by tier, groups
nested the AGDLP way, and password rules that differ by risk. None of it is **enforced** on machines
yet. That's the job of [Group Policy, LAPS and delegation](/build/phase-4-policy/).
