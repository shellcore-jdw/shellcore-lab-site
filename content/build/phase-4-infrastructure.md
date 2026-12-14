---
title: 'Phase 4. Administration: gMSA, sites, FSMO, krbtgt and remote admin'
linkTitle: '4c. gMSA, FSMO, krbtgt, remoting'
description: Service accounts with no password to steal, a simulated branch office, the five operations-master roles, rotating the key behind every Kerberos ticket, and admin work that never leaves credentials behind.
weight: 62
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 4, sections 4.8–4.12 and Checkpoint 4 (pages 50–55 of the PDF), updated 2026-12-14
  - title: Microsoft Learn, Group Managed Service Accounts overview
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/group-managed-service-accounts/group-managed-service-accounts/group-managed-service-accounts-overview
  - title: Microsoft Learn, Create a Key Distribution Service (KDS) root key
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/group-managed-service-accounts/group-managed-service-accounts/create-the-key-distribution-services-kds-root-key
  - title: Microsoft Learn, Active Directory FSMO roles
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/fsmo-roles
  - title: Microsoft Learn, AD forest recovery, reset the krbtgt password (perform it twice, wait 10 hours between resets)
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

## 4.8 Group Managed Service Accounts

```powershell {title="dc01"}
Add-KdsRootKey -EffectiveTime ((Get-Date).AddHours(-10))
New-ADGroup -Name "GG-SQL-Servers" -GroupScope Global -GroupCategory Security `
  -Path "OU=Groups,OU=Corp,DC=ad,DC=shellcore,DC=net"
New-ADServiceAccount -Name "gmsa-sql" -DNSHostName "gmsa-sql.ad.shellcore.net" `
  -PrincipalsAllowedToRetrieveManagedPassword "GG-SQL-Servers" `
  -Path "OU=Service Accounts,OU=Corp,DC=ad,DC=shellcore,DC=net"
Get-ADServiceAccount -Identity gmsa-sql -Properties PrincipalsAllowedToRetrieveManagedPassword
```

The backdated `-EffectiveTime` is a lab shortcut. In production you wait 10 hours for the KDS root key to
replicate. `-DNSHostName` is the gMSA's **own** unique FQDN (`gmsa-sql.ad.shellcore.net`), not sql01's:
reusing the host's FQDN collides with the SQL01 computer object. The service SPNs that point at
`sql01.ad.shellcore.net` are registered separately onto `gmsa-sql$` in
[Section 5.3](/build/phase-5-services/#53-sql-server-sql01). You attach the gMSA to SQL in Phase 5.

> [!NOTE]
> **What the audit later found:** The 2026-12-14 audit confirmed the migration had happened: no
> Kerberoastable user accounts were left, and only `SQL01$` can retrieve the gMSA's password. It reported
> the old `svc-sql` account as **planted** (the Phase 7 Kerberoasting target), as designed. See
> [Findings](/findings/).

## 4.9 Sites and replication

Simulate a branch office so you understand site links, the KCC and replication schedules.

```powershell {title="dc01"}
New-ADReplicationSite -Name "Branch01"
New-ADReplicationSubnet -Name "10.10.10.0/24" -Site "Default-First-Site-Name"
New-ADReplicationSubnet -Name "10.10.20.0/24" -Site "Default-First-Site-Name"
New-ADReplicationSubnet -Name "10.10.30.0/24" -Site "Branch01"
New-ADReplicationSiteLink -Name "HQ-Branch01" -SitesIncluded "Default-First-Site-Name","Branch01" `
  -Cost 100 -ReplicationFrequencyInMinutes 15 -InterSiteTransportProtocol IP
Move-ADDirectoryServer -Identity "DC02" -Site "Branch01"
repadmin /kcc
repadmin /showrepl dc02
Move-ADDirectoryServer -Identity "DC02" -Site "Default-First-Site-Name"
```

While dc02 sits in Branch01, notice that changes now take up to 15 minutes to reach it. Force them with
`repadmin /syncall /AdeP`. Move it back when you are done, since its IP is still in the HQ subnet.

## 4.10 FSMO roles

```powershell {title="dc01"}
netdom query fsmo
Move-ADDirectoryServerOperationMasterRole -Identity "DC02" `
  -OperationMasterRole PDCEmulator,RIDMaster
netdom query fsmo
Move-ADDirectoryServerOperationMasterRole -Identity "DC01" `
  -OperationMasterRole PDCEmulator,RIDMaster
```

Know all five and what breaks without each: **Schema Master** (schema changes), **Domain Naming Master**
(adding domains), **RID Master** (new objects once a DC's RID pool runs out), **PDC Emulator** (time,
password changes, lockouts, GPO editing), **Infrastructure Master** (cross-domain references). When you
move the PDC role, move the external NTP configuration from
[Section 3.1](/build/phase-3-forest/#31-dc01-first-domain-controller) with it.

> [!WARNING]
> **Watch out:** Moving or seizing the **Schema Master** or **Domain Naming Master** needs Schema Admins
> or Enterprise Admins. `adm-t0-sadmin` is only in Domain Admins, so use `SHELLCORE\Administrator` for
> those two roles (here and in the
> [Section 6.5](/build/phase-6-recovery/#65-a-dead-domain-controller) seizure), or add GG-Tier0-Admins to
> Enterprise and Schema Admins for the lab.

> [!NOTE]
> **What the audit later found:** Because of that, the built-in Administrator stays in Enterprise Admins
> and Schema Admins. The second audit run flagged it, and it is recorded as **by design**. The audit also
> showed the Administrator account could be delegated; that was fixed, and it is now marked "account is
> sensitive and cannot be delegated". See [Findings](/findings/).

## 4.11 krbtgt rotation

The krbtgt account's key signs every Kerberos ticket in the domain. Rotating it twice invalidates any
forged golden tickets: AD keeps the current key and the previous one, so a single reset still leaves the
old key valid, and only the second reset removes it. The widely used script is
`Reset-KrbTgt-Password-For-RWDCs-And-RODCs.ps1` (zjorz/Public-AD-Scripts on GitHub); the older
microsoft/New-KrbtgtKeys.ps1 repo is archived and read-only now.

```powershell {title="dc01"}
# download the script into C:\Lab first (SERVERS has outbound access), then:
Set-Location C:\Lab
Unblock-File .\Reset-KrbTgt-Password-For-RWDCs-And-RODCs.ps1
.\Reset-KrbTgt-Password-For-RWDCs-And-RODCs.ps1
```

> [!NOTE]
> **Verify the mode from the menu:** Run the script with **no parameters** and use its on-screen menu,
> because the mode numbers differ between versions and guessing is how you reset the wrong account. Run
> **Mode 1** (Informational, no changes) first everywhere. For the real rotation in this single-domain
> lab, the menu's **Real Reset Mode for the production krbtgt** is the one you want: in the zjorz script
> that is **Mode 6** (Mode 4 there resets only a TEST account), while in the archived microsoft script it
> was Mode 4. Read the colored impact line the menu prints and pick the red production-reset entry,
> whatever its number.

Run the production reset and confirm it has replicated to dc02 (`repadmin /replsummary`). Then **wait at
least 10 hours**, the default maximum lifetime of a Kerberos ticket, before you run it a second time. The
wait lets every ticket issued under the old key expire on its own; reset again too soon and those still
valid tickets fail, which shows up as authentication errors across the domain. After the second reset,
any golden ticket forged with the original key is useless. You will see why this matters in
[Phase 7](/build/phase-7-attack/).

> [!IMPORTANT] Updated 2026-12-14
> The runbook used to say "wait for replication, then run it a second time". Microsoft's forest recovery
> guide says to perform the reset twice and to **wait 10 hours between the resets**, so the second run
> now waits for that too. Replication still has to finish first; it just is not enough on its own.

## 4.12 Remote administration

Every time you log on to a machine to run something, your admin credentials are cached in that machine's
memory, where anything already running there as admin can steal them. Remote administration avoids that:
you stay on your own box and send the command to the target over WinRM. The command runs there, your
credential only crosses the wire to authenticate, and it is not left cached on the target. That network
logon is what keeps the tiers intact, and it is the safe way to do the work the deny-logon GPOs stop you
doing by hand.

The command, piece by piece:

```powershell {title="Tier 0: domain controllers"}
Invoke-Command -ComputerName dc01,dc02 -Credential SHELLCORE\adm-t0-sadmin `
  -ScriptBlock { Get-Service -Name NTDS,DNS,Netlogon,KDC }
```

1. **-ComputerName** is the list of targets, comma-separated or a variable such as `$ws` below.
2. **-Credential** pops a password prompt, and the scriptblock then runs **as that account** on each
   target.
3. **-ScriptBlock { ... }** is the code, run locally on each target, with results sent back to you.
4. It connects over WinRM (TCP 5985) and requires you to be a **local admin on the target**. Each tier
   admin already is on its own tier: adm-t0 on DCs via Domain Admins, adm-t1 on servers via
   C-Srv-LocalAdmins, adm-t2 on workstations via C-WS-LocalAdmins. That is why the tier has to match the
   target.

Run it from your management box; for the lab, dc01 works as the console for all three blocks. What sets
the tier identity is `-Credential`, not where you launch it. The Tier 0 block above lists the core AD
services, and DCs have WinRM on by default, so it works now.

> [!WARNING]
> **Watch out:** All three tier admin accounts are in **Protected Users**
> ([Section 4.1](/build/phase-4-identity/#41-admin-accounts-and-tiering)), which blocks NTLM. Use host
> names such as `dc01,dc02` as written so they authenticate with Kerberos. Reach a machine by IP address
> instead and it falls back to NTLM, which Protected Users refuses.

> [!WARNING]
> **Watch out:** Do not point `Invoke-Command` at the machine you are already on. Run from dc01 as
> adm-t0-sadmin, `Invoke-Command -ComputerName dc01` failed with **Access is denied** in the lab on
> 2026-12-14, while the same command to dc02 worked. The likely cause is Protected Users again: the
> connection back to the local machine does not get a Kerberos logon. On the machine you are sitting at,
> just run the commands directly. See [Lessons](/lessons/).

```powershell {title="Tier 0: the certificate authority (after Phase 5)"}
Invoke-Command -ComputerName ca01 -Credential SHELLCORE\adm-t0-sadmin `
  -ScriptBlock { Get-Service -Name CertSvc }
```

```powershell {title="Tier 1: member servers"}
Invoke-Command -ComputerName fs01,sql01 -Credential SHELLCORE\adm-t1-sadmin `
  -ScriptBlock { Get-HotFix | Sort-Object InstalledOn -Descending | Select-Object -First 3 }
```

The member servers and ca01 exist only after Phase 5, so run these two blocks once you reach it. Server
2025 has WinRM on by default, and adm-t1 is a local admin on fs01 and sql01 through the
`C-Srv-LocalAdmins` GPO from [Section 4.5](/build/phase-4-policy/#45-group-policy).

> [!IMPORTANT] Updated 2026-12-14
> The Tier 1 block used to target `fs01,sql01,ca01`. ca01 is the enterprise root CA, which is
> functionally Tier 0, and the first audit's most severe finding was that Tier 1 effectively owned it
> ([finding 1](/findings/)). ca01 now lives in `OU=Servers,OU=Tier0,OU=Admin`, Tier 1 is denied every
> logon there by C-T0-Servers-Baseline, and it is administered with adm-t0-sadmin.

### Turn on WinRM on the workstations first

Windows 11 has WinRM **off** by default. The C-WS-WinRM GPO from 4.5 turns it on, but its service
setting only takes effect at boot, and only after the policy has been applied once. So reboot each
workstation twice from corsair. No logon is needed, and the first boot must finish before the second
reboot:

```bash {title="corsair"}
sudo virsh reboot ws01
sudo virsh reboot ws02
sleep 180     # both boot and apply computer policy, which sets WinRM to Automatic
sudo virsh reboot ws01
sudo virsh reboot ws02
sleep 120     # both boot again, and WinRM now starts with Windows
```

Then test from dc01. dc01 is on SERVERS, which the C-WS-WinRM firewall rule allows:

```powershell {title="dc01"}
Test-WSMan -ComputerName ws01
Test-WSMan -ComputerName ws02
```

Each must return a short response block (`wsmid`, `ProtocolVersion`). If one errors, give it two more
minutes and reboot that workstation once more from corsair. If it still errors, sign in to it as
`.\labadmin` and run `gpresult /r /scope:computer`: C-WS-WinRM must be listed under Applied Group Policy
Objects, and `Get-Service WinRM` must show Running.

> [!WARNING]
> **Watch out:** The C-WS-WinRM firewall rule only allows the admin subnets, MGMT `10.10.50.0/24` and
> SERVERS `10.10.10.0/24`, so you must run the Tier 2 block from dc01 (SERVERS) or audit01 (MGMT). Run it
> from another workstation on the CLIENTS subnet and the target's firewall drops the connection with a
> WinRM error. That is deliberate: Tier 2 admin traffic is meant to come from a management network, not
> a peer workstation.

Now the Tier 2 block works:

```powershell {title="Tier 2: workstations"}
$ws = (Get-ADComputer -Filter * `
  -SearchBase "OU=Workstations,OU=Corp,DC=ad,DC=shellcore,DC=net").Name
Invoke-Command -ComputerName $ws -Credential SHELLCORE\adm-t2-sadmin `
  -ScriptBlock { Get-HotFix | Select-Object -First 3 }
```

Check reachability before you connect: `Test-WSMan -ComputerName dc02` tells you whether WinRM is
listening and reachable. Then prove the model by breaking it on purpose:

```powershell {title="the cross-tier test: this must fail"}
Invoke-Command -ComputerName dc01 -Credential SHELLCORE\adm-t2-sadmin `
  -ScriptBlock { hostname }
```

That returns **Access is denied**, because adm-t2 is not a local admin on a DC. Watching the wrong tier
get refused is the whole point of tiering.

> [!NOTE]
> **What the audit later found:** Claude got this section wrong at first. Planning the fixes, it said the
> Tier 1 and Tier 2 fix scripts could not run from dc01 because those tiers cannot log on there. But
> `Invoke-Command -Credential` is a network logon to the **target**, exactly as described above, so
> dc01 works as the console for every tier. See [Lessons](/lessons/).

> [!NOTE]
> **Stretch:** Build one more DC, dc03, as **Server Core** (no GUI) from a separate Core base image, and
> run it entirely with `sconfig`, PowerShell remoting and RSAT. Then demote it with
> `Uninstall-ADDSDomainController`. Core DCs are standard in security-minded shops.

### Checkpoint 4

- [ ] Tier admin accounts exist, GG-Tier0-Admins is the only path into Domain Admins, and all three tier
  admin accounts are in Protected Users
- [ ] Department users and groups created from CSV
- [ ] Password policy and PSO-Tier0 applied (verify with Get-ADUserResultantPasswordPolicy)
- [ ] Central Store exists in SYSVOL and contains LAPS.admx
- [ ] Build-GPOs.ps1 ran clean, the GUI-only settings are done, and gpresult on ws01 shows every GPO
  linked to Corp and Workstations
- [ ] On dc01 and dc02, LDAPServerIntegrity and LdapEnforceChannelBinding are both 2 and Print Spooler
  is stopped and disabled (C-Sec-DC-Baseline)
- [ ] Test-WSMan ws01 succeeds from dc01 after ws01's reboot
- [ ] On ws01, runas as adm-t0-sadmin is refused and runas as adm-t2-sadmin works
- [ ] auditpol /get /category:* on dc01 shows the C-Audit-Baseline subcategories, all eighteen
- [ ] adm-t2-sadmin can decrypt the LAPS passwords for WS01 and WS02, and they differ
- [ ] GPOs backed up to C:\GPOBackups
- [ ] dreyes can reset aortiz but not adm-t0-sadmin
- [ ] gmsa-sql exists
- [ ] Snapshot `phase4-admin` taken on all five VMs (block below)

> [!IMPORTANT] Updated 2026-12-14
> Two checks are new (the DC baseline and the expanded audit table) and the first now includes Protected
> Users for every tier admin, to match the changes above and in
> [Section 4.1](/build/phase-4-identity/#41-admin-accounts-and-tiering). The server LAPS check belongs to
> Phase 5, once the servers exist.

Take the snapshot. This shuts down the workstations, then the DCs, then fw01, waiting for each group to
power off, then snapshots all five:

```bash {title="corsair"}
for vm in ws02 ws01; do sudo virsh shutdown "$vm"; done
while sudo virsh list --name --state-running | grep -qxE 'ws01|ws02'; do sleep 3; done
for vm in dc02 dc01; do sudo virsh shutdown "$vm"; done
while sudo virsh list --name --state-running | grep -qxE 'dc01|dc02'; do sleep 3; done
sudo virsh shutdown fw01
while sudo virsh list --name --state-running | grep -qx fw01; do sleep 3; done
sudo virsh list --all
for vm in fw01 dc01 dc02; do
  sudo virsh snapshot-create-as --domain "$vm" --name phase4-admin
done
for vm in ws01 ws02; do
  sudo qemu-img snapshot -c phase4-admin /var/lib/libvirt/images/"$vm".qcow2
done
```

`virsh list --all` must show all five `shut off` before the snapshot lines run. Start the lab again with
the [Operations](/build/operations/) start block.
