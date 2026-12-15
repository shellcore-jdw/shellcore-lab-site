---
title: 'Phase 4. Administration: identity'
linkTitle: '4a. Accounts and tiering'
description: Tiered admin accounts and Protected Users, department users and groups from a CSV, AGDLP, and the domain and fine-grained password policies.
weight: 60
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 4 introduction and sections 4.1–4.4 (pages 35–38 of the PDF)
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

Do every task once in the GUI so you know where it lives, then again in PowerShell so you can repeat it
at scale. Interviewers for generalist roles ask "how would you..." questions about exactly these tasks.

Phase 4 runs over three pages: this one (4.1–4.4), [Group Policy, LAPS and
delegation](/build/phase-4-policy/) (4.5–4.7) and [gMSA, sites, FSMO, krbtgt and remote
administration](/build/phase-4-infrastructure/) (4.8–4.12).

## 4.1 Admin accounts and tiering

The tier model keeps credentials that control the domain (Tier 0) from ever being typed into a machine
an attacker can easily reach (Tier 2 workstations). Most real AD compromises are a Domain Admin who
logged on to a workstation.

```powershell {title="dc01"}
$base = "DC=ad,DC=shellcore,DC=net"
$pw = Read-Host -AsSecureString "Initial password"
New-ADUser -Name "Shellcore Admin" -SamAccountName "sadmin" `
  -UserPrincipalName "sadmin@ad.shellcore.net" `
  -Path "OU=Users,OU=Corp,$base" -AccountPassword $pw -Enabled $true
foreach ($t in 0,1,2) {
  New-ADUser -Name "adm-t$t-sadmin" -SamAccountName "adm-t$t-sadmin" `
    -UserPrincipalName "adm-t$t-sadmin@ad.shellcore.net" `
    -Path "OU=Accounts,OU=Tier$t,OU=Admin,$base" -AccountPassword $pw -Enabled $true
  New-ADGroup -Name "GG-Tier$t-Admins" -GroupScope Global -GroupCategory Security `
    -Path "OU=Groups,OU=Tier$t,OU=Admin,$base"
  Add-ADGroupMember -Identity "GG-Tier$t-Admins" -Members "adm-t$t-sadmin"
}
Add-ADGroupMember -Identity "Domain Admins" -Members "GG-Tier0-Admins"
Add-ADGroupMember -Identity "Protected Users" -Members "adm-t0-sadmin","adm-t1-sadmin","adm-t2-sadmin"
Set-ADUser -Identity "Administrator" -AccountNotDelegated $true
Get-ADGroupMember -Identity "Domain Admins" -Recursive | Select-Object SamAccountName
Get-ADGroupMember -Identity "Protected Users" | Select-Object SamAccountName
```

> [!IMPORTANT] Updated 2026-12-14
> All three tier admins now go into Protected Users (the old runbook added only `adm-t0-sadmin`), and the
> built-in Administrator is marked "sensitive and cannot be delegated". Tier 1 and Tier 2 admins hold
> real admin rights on servers and workstations, so their credentials deserve the same protection
> against caching and NTLM. This was [finding 9](/findings/), applied by `tier0.ps1`.

**Protected Users** blocks NTLM, DES and RC4 for its members, stops credential caching, and limits
ticket lifetime to 4 hours. Do not add service accounts or computer accounts to it.

> [!NOTE]
> **Kerberos only, so use names.** A Protected Users member can only authenticate with Kerberos. Connect
> to machines by host name, never by IP address (an IP makes Windows fall back to NTLM, which the group
> refuses). A WinRM session from a machine back to itself (`Invoke-Command -ComputerName dc01` while
> sitting on dc01) also fails with "Access is denied" for these accounts; run local work in the local
> shell instead. That one cost an afternoon on 2026-12-14: see [Lessons](/lessons/).

Then enforce the tiers with Group Policy. You build these in [Section 4.5](/build/phase-4-policy/#45-group-policy):
the script there creates and links the GPOs, and you set the rights below in the GUI.

This is **two** GPOs, not one, because the deny lists differ. Both set **Deny log on locally**, **Deny
log on through Remote Desktop Services**, **Deny access to this computer from the network** and **Deny
log on as a batch job**, under Computer Configuration > Policies > Windows Settings > Security Settings >
Local Policies > User Rights Assignment:

- **C-Sec-DenyTier-Servers**, linked to `OU=Servers,OU=Corp`: deny GG-Tier0-Admins and GG-Tier2-Admins
  (Tier 0 and Tier 2 have no business on servers).
- **C-Sec-DenyTier-Workstations**, linked to `OU=Workstations`: deny GG-Tier0-Admins and
  GG-Tier1-Admins (so only Tier 2 logs on to workstations).

The Tier 0 machines get their own deny lists, which keep Tier 1 and Tier 2 off them:

- **C-Sec-DC-Baseline**, linked to `OU=Domain Controllers`: deny GG-Tier1-Admins and GG-Tier2-Admins
  **log on locally**, **log on through Remote Desktop Services**, **log on as a batch job** and **log on
  as a service**. Network logon is deliberately not denied on DCs, because every account needs it for
  SYSVOL and Group Policy.
- **C-T0-Servers-Baseline**, linked to `OU=Servers,OU=Tier0,OU=Admin` (ca01): deny GG-Tier1-Admins and
  GG-Tier2-Admins all five rights, network logon included.

> [!IMPORTANT] Updated 2026-12-14
> The old runbook had deny GPOs for servers and workstations only, so nothing stopped a Tier 1 or Tier 2
> admin from logging on to a domain controller or to ca01 ([finding 9](/findings/), and finding 1 for
> the CA). `C-Sec-DC-Baseline` and `C-T0-Servers-Baseline` close that; their full contents (they also
> carry LDAP signing, SMB signing and Spooler settings) are in
> [4.5](/build/phase-4-policy/#45-group-policy).

> [!WARNING]
> **Watch out:** put both tiers in one combined GPO and you lock Tier 1 admins out of the servers they
> are supposed to manage. Keep the two GPOs separate.

## 4.2 Departments, users and groups at scale

Create the working folder (used here and through Phase 6) and a CSV on dc01 at `C:\Lab\users.csv`:

```powershell {title="dc01"}
New-Item -ItemType Directory -Path C:\Lab -Force
```

```text {title="C:\Lab\users.csv"}
GivenName,Surname,SamAccountName,Department,Title
Ana,Ortiz,aortiz,Finance,Accountant
Marcus,Bell,mbell,Finance,Finance Manager
Priya,Shah,pshah,Sales,Account Executive
Tom,Nguyen,tnguyen,Sales,Sales Manager
Dana,Reyes,dreyes,IT,Helpdesk Technician
Leo,Park,lpark,IT,Systems Engineer
Erin,Walsh,ewalsh,Service,Service Advisor
Raj,Patel,rpatel,Service,Service Manager
```

```powershell {title="dc01"}
$base = "DC=ad,DC=shellcore,DC=net"
$pw = Read-Host -AsSecureString "Initial password"
$users = Import-Csv -Path C:\Lab\users.csv
foreach ($dept in ($users.Department | Sort-Object -Unique)) {
  New-ADOrganizationalUnit -Name $dept -Path "OU=Users,OU=Corp,$base"
  New-ADGroup -Name "GG-$dept-Users" -GroupScope Global -GroupCategory Security `
    -Path "OU=Groups,OU=Corp,$base"
}
foreach ($u in $users) {
  New-ADUser -Name "$($u.GivenName) $($u.Surname)" -GivenName $u.GivenName -Surname $u.Surname `
    -SamAccountName $u.SamAccountName `
    -UserPrincipalName "$($u.SamAccountName)@ad.shellcore.net" `
    -Department $u.Department -Title $u.Title `
    -Path "OU=$($u.Department),OU=Users,OU=Corp,$base" `
    -AccountPassword $pw -ChangePasswordAtLogon $true -Enabled $true
  Add-ADGroupMember -Identity "GG-$($u.Department)-Users" -Members $u.SamAccountName
}
Get-ADUser -Filter * -SearchBase "OU=Users,OU=Corp,$base" -Properties Department,Title |
  Select-Object SamAccountName,Department,Title
```

### Everyday user administration to practice

```powershell {title="dc01"}
Unlock-ADAccount -Identity aortiz
Set-ADAccountPassword -Identity aortiz -Reset `
  -NewPassword (Read-Host -AsSecureString "New password")
Set-ADUser -Identity aortiz -ChangePasswordAtLogon $true
Disable-ADAccount -Identity tnguyen
Search-ADAccount -LockedOut | Select-Object SamAccountName
Search-ADAccount -AccountInactive -TimeSpan 90.00:00:00 -UsersOnly
Search-ADAccount -PasswordNeverExpires -UsersOnly
Get-ADUser -Identity aortiz -Properties MemberOf,LastLogonDate,PasswordLastSet,LockedOut
Move-ADObject -Identity (Get-ADUser tnguyen).DistinguishedName `
  -TargetPath "OU=Finance,OU=Users,OU=Corp,DC=ad,DC=shellcore,DC=net"
```

> [!NOTE]
> **Clean up after.** These are throwaway practice changes, so undo the two that bite later: the forced
> password change on aortiz blocks the Finance drive-map test in [5.2](/build/phase-5-services/) and
> the Responder capture in [7.6](/build/phase-7-attack/), and tnguyen is left disabled (move him back
> out of OU=Finance too if you want him tidy).

```powershell {title="dc01"}
Set-ADUser -Identity aortiz -ChangePasswordAtLogon $false
Enable-ADAccount -Identity tnguyen
```

### Offboarding drill

Write a script that takes a username and: disables the account, resets the password to a random value,
removes all group memberships except Domain Users, writes the date and ticket number into the
Description, and moves the account to a Disabled OU. Real help desks run this process every week, and it
is a good interview story.

> [!NOTE]
> **Close the loop from 3.5.** Domain users now exist, so close the loop from
> [Section 3.5](/build/phase-3-forest/#35-join-the-first-clients): log on to ws01 as a normal user such
> as `SHELLCORE\aortiz` (not an admin), confirm the profile builds, and check that `klist` now shows a
> TGT and service tickets. That proves the workstation join works for real users, not just the local
> check you ran at join time.

## 4.3 AGDLP and permissions

**A**ccounts go into **G**lobal groups, Global groups go into **D**omain **L**ocal groups, and
**P**ermissions are granted to the Domain Local groups. You build it for real on fs01 in
[Phase 5](/build/phase-5-services/).

```powershell {title="dc01"}
$g = "OU=Groups,OU=Corp,DC=ad,DC=shellcore,DC=net"
New-ADGroup -Name "DL-Share-Finance-RW" -GroupScope DomainLocal -GroupCategory Security -Path $g
New-ADGroup -Name "DL-Share-Finance-RO" -GroupScope DomainLocal -GroupCategory Security -Path $g
Add-ADGroupMember -Identity "DL-Share-Finance-RW" -Members "GG-Finance-Users"
Add-ADGroupMember -Identity "DL-Share-Finance-RO" -Members "GG-Sales-Users"
```

> [!NOTE]
> **Planted on purpose.** Sales reading Finance's share (`GG-Sales-Users` in `DL-Share-Finance-RO`) is
> this section's worked AGDLP example, kept as a Phase 7 target. The nightly audit is told about it and
> reports it labelled **PLANTED**, not as a new over-permission.

## 4.4 Password policy

The domain-wide policy lives in the Default Domain Policy. Set it to current guidance: long passwords,
lockout, and no forced periodic rotation for normal users.

```powershell {title="dc01"}
Set-ADDefaultDomainPasswordPolicy -Identity "ad.shellcore.net" `
  -MinPasswordLength 14 -PasswordHistoryCount 24 -ComplexityEnabled $true `
  -MaxPasswordAge 0.00:00:00 `
  -LockoutThreshold 10 -LockoutDuration 00:15:00 -LockoutObservationWindow 00:15:00
Get-ADDefaultDomainPasswordPolicy
```

> [!NOTE]
> **Against current NIST guidance.** No forced rotation matches NIST SP 800-63B. Its current revision
> also says verifiers shall not impose composition rules (mixtures of character types), while this
> policy keeps Windows' complexity requirement on, because it is the only built-in strength check. The
> lab keeps complexity on; this is a known, deliberate difference. The nightly audit treats "no maximum
> password age" as by design.

### Fine-grained password policy for admins

```powershell {title="dc01"}
New-ADFineGrainedPasswordPolicy -Name "PSO-Tier0" -Precedence 10 `
  -MinPasswordLength 20 -PasswordHistoryCount 24 -ComplexityEnabled $true `
  -MaxPasswordAge 180.00:00:00 -MinPasswordAge 1.00:00:00 -ReversibleEncryptionEnabled $false `
  -LockoutThreshold 5 -LockoutDuration 00:30:00 -LockoutObservationWindow 00:30:00
Add-ADFineGrainedPasswordPolicySubject -Identity "PSO-Tier0" -Subjects "GG-Tier0-Admins"
Get-ADUserResultantPasswordPolicy -Identity "adm-t0-sadmin"
```

Fine-grained policies apply to users and global groups, not OUs. That is a classic interview question.

### Fine-grained password policy for service accounts

Service accounts need the opposite exception: a **lower** minimum, so the lab's deliberately weak SQL
account ([Section 5.3](/build/phase-5-services/)) can have a short, crackable password without
weakening the whole domain. This is realistic. Service accounts often sit under laxer policies, which is
exactly why they are prime Kerberoasting targets.

```powershell {title="dc01"}
New-ADGroup -Name "GG-ServiceAccounts" -GroupScope Global -GroupCategory Security `
  -Path "OU=Groups,OU=Corp,DC=ad,DC=shellcore,DC=net"
New-ADFineGrainedPasswordPolicy -Name "PSO-ServiceAccounts" -Precedence 20 `
  -MinPasswordLength 8 -ComplexityEnabled $true -MaxPasswordAge 0.00:00:00 `
  -ReversibleEncryptionEnabled $false
Add-ADFineGrainedPasswordPolicySubject -Identity "PSO-ServiceAccounts" `
  -Subjects "GG-ServiceAccounts"
```

> [!NOTE]
> **What the audit can't see.** The Password Settings Container is readable by admins only, so the
> read-only audit account can't see either PSO. A least-privilege reader gets empty answers, not "access
> denied", and empty is not the same as none. The audit reports the PSOs as unverifiable instead of
> missing; see [The audit](/audit/).
