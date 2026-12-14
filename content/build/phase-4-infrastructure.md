---
title: Phase 4. gMSA, sites, FSMO, krbtgt and remote admin
description: Service accounts with no password to steal, a simulated branch office, the five operations-master roles, the key behind every Kerberos ticket, and admin work that never leaves credentials behind.
weight: 62
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 4, sections 4.8–4.12, and Checkpoint 4
  - title: Microsoft Learn, Group Managed Service Accounts overview
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/group-managed-service-accounts/group-managed-service-accounts/group-managed-service-accounts-overview
  - title: Microsoft Learn, Create a Key Distribution Service (KDS) root key
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/group-managed-service-accounts/group-managed-service-accounts/create-the-key-distribution-services-kds-root-key
  - title: Microsoft Learn, Active Directory FSMO roles
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/fsmo-roles
  - title: Microsoft Learn, AD forest recovery, reset the krbtgt password
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/forest-recovery-guide/ad-forest-recovery-reset-the-krbtgt-password
  - title: zjorz/Public-AD-Scripts (the krbtgt reset script the runbook uses)
    url: https://github.com/zjorz/Public-AD-Scripts
  - title: Microsoft Learn, Invoke-Command
    url: https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/invoke-command
  - title: Microsoft Learn, Security considerations for PowerShell remoting using WinRM
    url: https://learn.microsoft.com/en-us/powershell/scripting/security/remoting/winrm-security
  - title: Microsoft Learn, Protected Users security group
    url: https://learn.microsoft.com/en-us/windows-server/security/credentials-protection-and-management/protected-users-security-group
---

The last part of Phase 4 covers the pieces of AD that are easy to ignore until something breaks:
service accounts, replication topology, the operations-master roles, the `krbtgt` key, and how to
administer machines without spreading credentials around. The [previous page](/build/phase-4-policy/)
built the GPOs these sections rely on.

## 4.8 Group Managed Service Accounts

An ordinary service account is a user account with a password that someone set once, wrote down
somewhere, and never changed. A **group Managed Service Account (gMSA)** has a long random password
that AD generates and rotates itself, and only the computers you name are allowed to retrieve it. No
human ever knows it, so there's nothing to phish, reuse or crack.

```powershell
Add-KdsRootKey -EffectiveTime ((Get-Date).AddHours(-10))
New-ADGroup -Name "GG-SQL-Servers" -GroupScope Global -GroupCategory Security `
  -Path "OU=Groups,OU=Corp,DC=ad,DC=shellcore,DC=net"
New-ADServiceAccount -Name "gmsa-sql" -DNSHostName "gmsa-sql.ad.shellcore.net" `
  -PrincipalsAllowedToRetrieveManagedPassword "GG-SQL-Servers" `
  -Path "OU=Service Accounts,OU=Corp,DC=ad,DC=shellcore,DC=net"
```

Three things to understand here:
- **The KDS root key** is what domain controllers derive gMSA passwords from. Microsoft's
  documentation explains the normal 10-hour wait: it gives every DC time to replicate the key before
  gMSAs are created. Backdating `-EffectiveTime` by 10 hours skips the wait. That's a documented lab
  shortcut, not something to do in production.
- **`-DNSHostName` is the gMSA's own name**, `gmsa-sql.ad.shellcore.net`, not sql01's. Reusing the
  host's FQDN collides with the `SQL01` computer object.
- **The SQL service SPNs are registered separately** onto `gmsa-sql$` when the gMSA is attached to SQL
  Server in [Phase 5](/build/phase-5-services/).

This is the end state for the lab's planted weak service account. `svc-sql` starts life with a
short password and an SPN, a Kerberoasting target for Phase 7, and is then migrated to `gmsa-sql`.

> [!NOTE]
> **What the audit later found.** The audit confirmed the migration had happened (no Kerberoastable
> user accounts left besides `krbtgt`'s default SPN) and that the gMSA's password can be retrieved only
> by `SQL01$`. It reported `svc-sql` labelled **PLANTED**, as designed. See [Findings](/findings/).

## 4.9 Sites and replication

The lab is one building, but real domains have branch offices, and **sites** are how AD knows which
DCs are close to which clients and how often to replicate across slow links. The runbook simulates a
branch:

```powershell
New-ADReplicationSite -Name "Branch01"
New-ADReplicationSubnet -Name "10.10.30.0/24" -Site "Branch01"
New-ADReplicationSiteLink -Name "HQ-Branch01" -SitesIncluded "Default-First-Site-Name","Branch01" `
  -Cost 100 -ReplicationFrequencyInMinutes 15 -InterSiteTransportProtocol IP
Move-ADDirectoryServer -Identity "DC02" -Site "Branch01"
repadmin /kcc
```

With dc02 "in the branch", changes take up to 15 minutes to reach it, because replication between sites
follows the **site link schedule** instead of happening almost immediately. `repadmin /syncall /AdeP`
forces it. The **KCC** (Knowledge Consistency Checker) is the process that works out the replication
connections from the sites and links, and `repadmin /kcc` asks it to recalculate now.

> [!WARNING]
> Move dc02 back to `Default-First-Site-Name` when done. Its IP address is still in the HQ subnet, so
> leaving it in Branch01 gives clients and the KCC contradictory information.

## 4.10 FSMO roles

Most AD changes can happen on any DC. Five jobs can't, and each is held by exactly one DC at a time.
These are the **flexible single master operation (FSMO)** roles:

| Role | Scope | What breaks without it |
|---|---|---|
| Schema master | Forest | Schema changes (for example the LAPS schema update in 4.6) |
| Domain naming master | Forest | Adding or removing domains |
| RID master | Domain | New objects, once a DC runs out of its pool of relative IDs |
| PDC emulator | Domain | Authoritative time, urgent password changes and lockouts, the default target for GPO editing |
| Infrastructure master | Domain | Cross-domain object references |

The exercise moves two roles to dc02 and back, checking with `netdom query fsmo` each time:

```powershell
netdom query fsmo
Move-ADDirectoryServerOperationMasterRole -Identity "DC02" -OperationMasterRole PDCEmulator,RIDMaster
Move-ADDirectoryServerOperationMasterRole -Identity "DC01" -OperationMasterRole PDCEmulator,RIDMaster
```

> [!IMPORTANT]
> When the PDC emulator moves, the **external NTP configuration** from [Phase 3](/build/phase-3-forest/)
> has to move with it, because the PDC emulator is the domain's time source.

> [!WARNING]
> Moving or seizing the schema master or domain naming master needs **Schema Admins** or **Enterprise
> Admins**. `adm-t0-sadmin` is only in Domain Admins, so the runbook uses the built-in Administrator for
> those two roles, here and in the [Phase 6](/build/phase-6-recovery/) seizure drill.

> [!NOTE]
> **What the audit later found.** Because of that, the built-in Administrator stays in Enterprise
> Admins and Schema Admins. The second audit run flagged it, and it's recorded as **by design**. The
> audit also showed that the Administrator account could be delegated, and that was fixed: it's now
> marked "sensitive and cannot be delegated". See [Findings](/findings/).

## 4.11 krbtgt rotation

The `krbtgt` account's key signs every Kerberos ticket in the domain. Anyone who steals that key can
forge a **golden ticket**: a TGT for any user, with any group memberships, valid as long as the key
is. Rotating it is the cure, and it has to happen **twice**. As Microsoft's documentation explains,
`krbtgt` keeps the two most recent passwords, so a single reset still leaves the stolen key valid.

The runbook uses the community `Reset-KrbTgt-Password-For-RWDCs-And-RODCs.ps1` script (from the
`zjorz/Public-AD-Scripts` repository; the older Microsoft script repository is archived). It runs the
reset safely, checks replication, and has an informational mode that changes nothing.

> [!CAUTION]
> **Read the menu, don't trust a mode number.** Mode numbers differ between versions of the script.
> In the current one, Mode 4 resets only a **test** account and Mode 6 is the real production reset. In
> the archived Microsoft script, Mode 4 was the real one. Run Mode 1 (informational) first, then pick
> the entry the menu labels in red as the production reset, whatever its number.

Then: reset, wait for replication (`repadmin /replsummary`), reset again.

> [!NOTE]
> The runbook waits only for **replication** between the two resets. Microsoft's forest-recovery
> guidance says to wait **10 hours**, the default maximum ticket lifetime, so tickets issued under the
> old key expire naturally instead of failing. In a lab nothing important breaks either way. In
> production, the longer wait is the safe one. I'm recording the difference here rather than changing
> the runbook's drill.

## 4.12 Remote administration

### Why it matters for the tiers

Every interactive logon caches the admin's credentials in that machine's memory, where anything
already running there as admin can steal them. **Remote administration** avoids that. You stay on your
own box and send the command over WinRM. It runs on the target, your credential only crosses the wire
to authenticate (a **network logon**), and nothing is left cached there. That's what keeps the tiers
intact, and it's the safe way to do the work the deny-logon GPOs stop you doing by hand.

```powershell
Invoke-Command -ComputerName dc01,dc02 -Credential SHELLCORE\adm-t0-sadmin `
  -ScriptBlock { Get-Service -Name NTDS,DNS,Netlogon,KDC }
```

| Piece | Meaning |
|---|---|
| `-ComputerName` | The targets, a list or a variable |
| `-Credential` | Prompts for a password; the script block runs as that account on each target |
| `-ScriptBlock { … }` | Runs **on each target**; results come back to you |
| Transport | WinRM on TCP 5985; you must be a local admin on the target |

The key idea: **`-Credential` sets the tier identity, not the machine you launch from.** dc01 works as
the console for all three tiers, because each tier admin is a local admin only on its own tier. Tier 0
gets that through Domain Admins on the DCs, and Tiers 1 and 2 through the local-admin GPOs.

> [!WARNING]
> Use **hostnames**, not IP addresses. Microsoft's WinRM security guidance explains that connecting by
> name uses Kerberos, while connecting by IP address falls back to NTLM. `adm-t0-sadmin` is in Protected
> Users, which refuses NTLM, so `Invoke-Command -ComputerName 10.10.10.10` simply fails.

### Workstations need WinRM turned on first

Windows 11 has WinRM off. The `C-WS-WinRM` GPO turns it on, but its service setting only takes
effect **at boot, after the policy has applied once**. So each workstation is rebooted twice from the
host, letting the first boot finish before the second. Then, from dc01:

```powershell
Test-WSMan -ComputerName ws01     # a short response block (wsmid, ProtocolVersion) means it's listening
```

The WinRM firewall rule accepts only the admin subnets, MGMT and SERVERS. Tier 2 admin work therefore
has to come from dc01 or audit01. Trying it from another workstation gets dropped by the target's
firewall. That's deliberate: workstation admin traffic should come from a management network, not from
a peer workstation.

### Prove the model by breaking it

```powershell
Invoke-Command -ComputerName dc01 -Credential SHELLCORE\adm-t2-sadmin -ScriptBlock { hostname }
# Access is denied: adm-t2 is not a local admin on a DC
```

Watching the wrong tier get refused is the whole point of tiering.

> [!NOTE]
> **What the audit later found.** Two things here came back during the fix work:
> - **The Tier 1 example is out of date.** The runbook's Tier 1 example targets `fs01,sql01,ca01`.
>   After the audit, ca01, the root CA, moved to **Tier 0** (finding 1, the most severe), so it's now
>   administered with `adm-t0-sadmin`.
> - **Remoting to yourself fails.** A Protected Users member can't PowerShell-remote back into the
>   machine it's already on: `Invoke-Command -ComputerName dc01` while sitting on dc01 returned "Access
>   is denied". The Tier 0 fix script hit this in its dry run and now runs the local machine's steps
>   in-process.
>
> Claude also got this section wrong at first. It said the Tier 1 and Tier 2 scripts couldn't run from
> dc01 because those tiers can't log on there. But `Invoke-Command -Credential` is a network logon to the
> **target**, exactly as described above. See [Lessons](/lessons/).

> [!TIP]
> The runbook's stretch goal: build a dc03 as **Server Core**, with no GUI, run it entirely through
> `sconfig`, remoting and RSAT, then demote it with `Uninstall-ADDSDomainController`. Core DCs are
> standard in security-minded shops.

## Checkpoint 4

The whole of Phase 4 is done when:

- The tier admin accounts exist, and `GG-Tier0-Admins` is the only path into Domain Admins.
- Department users and groups have been created from the CSV.
- The password policy and `PSO-Tier0` apply (`Get-ADUserResultantPasswordPolicy`).
- The Central Store exists and contains `LAPS.admx`.
- `Build-GPOs.ps1` ran clean, and the GUI-only settings are done.
- `Test-WSMan ws01` succeeds from dc01.
- `runas` as `adm-t0-sadmin` is refused on ws01, and `runas` as `adm-t2-sadmin` works.
- `auditpol` on dc01 shows the audit-baseline subcategories.
- `adm-t2-sadmin` can decrypt both workstations' LAPS passwords, and they differ.

Next: [Phase 5, services](/build/phase-5-services/): the certificate authority, file and SQL servers,
and the Linux member.
