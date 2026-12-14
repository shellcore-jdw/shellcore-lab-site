---
title: Phase 5. Services
description: A certificate authority, a file server with DFS, SQL Server with a deliberately weak service account, a Linux member, and the clean-tiered snapshot everything else branches from.
weight: 70
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 5, sections 5.1–5.7, and Checkpoint 5
  - title: Microsoft Learn, Active Directory Certificate Services overview
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-cs/active-directory-certificate-services-overview
  - title: Microsoft Learn, Install-AdcsCertificationAuthority
    url: https://learn.microsoft.com/en-us/powershell/module/adcsdeployment/install-adcscertificationauthority
  - title: Microsoft Learn, DFS Namespaces overview
    url: https://learn.microsoft.com/en-us/windows-server/storage/dfs-namespaces/dfs-overview
  - title: Microsoft Learn, Group Managed Service Accounts overview
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/group-managed-service-accounts/group-managed-service-accounts/group-managed-service-accounts-overview
  - title: Microsoft Learn, Configure Windows service accounts and permissions (SQL Server)
    url: https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-windows-service-accounts-and-permissions
  - title: Red Hat, Integrating RHEL systems directly with Windows Active Directory
    url: https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/10/html/integrating_rhel_systems_directly_with_windows_active_directory/index
---

Phase 4 gave the domain its people, groups and policy. Phase 5 gives it something to protect:
a certificate authority, a file server, a database and a Linux box. Each one is built the way a
small company would build it, and a few are built **slightly wrong on purpose**, so that Phase 7
has something real to attack and fix.

Every server here is a thin clone of the Server 2025 golden image (see
[Phase 2](/build/phase-2-golden-images/)). Creating one takes two commands on the host: a
`qemu-img create -b` overlay on the base disk, and `virt-install --import` to define and boot it.
So this page skips the VM plumbing and covers what goes *on* each machine.

| Host | Address | Role | Tier (as built) |
|---|---|---|---|
| ca01 | 10.10.10.20 | Enterprise root CA | Kept in OU=Servers "for simplicity" (see the warning below) |
| fs01 | 10.10.10.30 | File server, DFS namespace, FSRM quotas and screens | 1 |
| sql01 | 10.10.10.40 | SQL Server Developer edition | 1 |
| lnx01 | 10.10.20.50 | Rocky Linux joined with realmd/SSSD | 1 |

## One trap first: where new computers land

Back in [Phase 3](/build/phase-3-forest/) I ran `redircmp` so that newly joined computers land in
`OU=Workstations` instead of the default `CN=Computers` container. That's right for laptops. A
*server* that lands there silently inherits workstation GPOs, though: firewall lockdown,
workstation LAPS, and the Tier 1 deny-logon policy that locks out the very admins meant to run it.

So every server join in this phase names its OU explicitly:

```powershell
Add-Computer -DomainName ad.shellcore.net -NewName FS01 `
  -OUPath "OU=Servers,OU=Corp,DC=ad,DC=shellcore,DC=net" `
  -Credential "SHELLCORE\Administrator" -Restart
```

Linux has the same trap. `realm join` takes `--computer-ou` for the same reason.

## 5.1 AD Certificate Services (ca01)

An **enterprise root CA** is integrated with Active Directory. It publishes certificate
templates into the forest's configuration partition, and domain members can enroll automatically.
It's also one of the most powerful machines in any domain. Whoever controls it can issue a
certificate that logs on as anyone, including a Domain Admin.

### Install as an Enterprise Admin, not the local admin

Every enterprise-CA step reads or writes AD, and a *local* Administrator has no rights there.
The runbook calls out the two symptoms of getting this wrong: the install fails with
`0x80072082 ERROR_DS_RANGE_CONSTRAINT`, and `certtmpl.msc` says the domain can't be contacted.
So I check `whoami` first. It must say `shellcore\administrator`, not `ca01\administrator`.

```powershell
Install-WindowsFeature -Name ADCS-Cert-Authority -IncludeManagementTools
Install-AdcsCertificationAuthority -CAType EnterpriseRootCA `
  -CACommonName "SHELLCORE-Root-CA" -KeyLength 4096 -HashAlgorithmName SHA256 `
  -ValidityPeriod Years -ValidityPeriodUnits 10 `
  -Credential (Get-Credential "SHELLCORE\Administrator") -Force
certutil -setreg CA\AuditFilter 127
Restart-Service certsvc
```

### CA auditing is two switches, not one

`AuditFilter 127` tells the CA *what* to audit. Windows only writes the events (4886 and 4887,
request received and certificate issued) if the **Audit Certification Services** subcategory is
also on in the audit policy. The lab's `C-Audit-Baseline` GPO from
[Phase 4](/build/phase-4-policy/) sets it. Phase 7 and the nightly audit both rely on those events,
so the pairing matters.

### What turns on by itself

Once an enterprise CA exists, domain controllers automatically enroll for a Kerberos
Authentication certificate, and that quietly enables **LDAPS on port 636**. The check:

```powershell
certutil -pulse
Test-NetConnection -ComputerName dc01.ad.shellcore.net -Port 636
```

### Workstation auto-enrollment

1. Duplicate the *Workstation Authentication* template as `SHELLCORE-Workstation`, and give
   Domain Computers **Read, Enroll and Autoenroll**.
2. Publish it with `Add-CATemplate`.
3. Create a `C-PKI-Autoenroll` GPO on the Corp OU that enables *Certificate Services Client –
   Auto-Enrollment*, with both renewal boxes ticked.
4. On ws01: `gpupdate /force`, `certutil -pulse`, and the certificate appears in
   `Cert:\LocalMachine\My`.

> [!WARNING]
> **Where the audit disagreed with the runbook.** The runbook says an enterprise root CA "is
> functionally Tier 0 in production", but keeps ca01 in `OU=Servers` "for simplicity". In practice
> that meant ca01 got the *Tier 1* local-admin GPO. Tier 1 admins were local admins on the root
> CA, and BUILTIN\Administrators held CA Administrator. So Tier 1 effectively owned the PKI, and
> through it the whole forest. That was **finding 1, Critical**, in the first audit. The fix moved
> ca01 into a new Tier 0 server OU with Tier 0 policy. See [Findings](/findings/) and
> [Fixes](/fixes/).

**Stretch goal:** production PKI is usually two-tier: an offline root that stays powered off, plus
an online issuing CA. Rebuilding this as two-tier is on the list.

## 5.2 File services (fs01)

### The data disk, and a clone quirk

fs01 gets a separate 100 GB data disk, attached from the host with
`virsh attach-disk … --live --config`. `--live` changes the running VM, and `--config` makes the
change survive a restart.

The quirk: my Server 2025 base image ships with a stray ~900 MB partition already lettered `D:`,
so every clone collides on D:. The runbook's script frees D: first, then initializes the raw disk
and claims the letter.

> [!TIP]
> If `New-Partition` says the access path is already in use, an earlier run already initialized
> the disk. "Where PartitionStyle is RAW" then matches nothing, and the pipeline silently does
> nothing. Target the disk by number instead.

### Shares: broad share permissions, real control in NTFS

```powershell
Install-WindowsFeature -Name FS-FileServer,FS-DFS-Namespace,FS-Resource-Manager -IncludeManagementTools
icacls D:\Shares\Finance /inheritance:r
icacls D:\Shares\Finance /grant "SHELLCORE\DL-Share-Finance-RW:(OI)(CI)M"
icacls D:\Shares\Finance /grant "SHELLCORE\DL-Share-Finance-RO:(OI)(CI)RX"
New-SmbShare -Name "Finance" -Path "D:\Shares\Finance" -FolderEnumerationMode AccessBased `
  -FullAccess "BUILTIN\Administrators" -ChangeAccess "NT AUTHORITY\Authenticated Users"
```

This is the common Windows pattern:
- **Share permissions stay broad** (Authenticated Users: Change).
- **NTFS permissions do the real access control.** The effective permission is the *more
  restrictive* of the two.
- **Permissions go to domain-local groups** (`DL-Share-Finance-RW`/`-RO`), never to users. That's
  the AGDLP model from [Phase 4](/build/phase-4-identity/).
- **Access-based enumeration** hides folders a user can't open.

### DFS namespace: paths that outlive the server

```powershell
New-DfsnRoot -Path "\\ad.shellcore.net\Public" -TargetPath "\\fs01\Public$" -Type DomainV2
New-DfsnFolder -Path "\\ad.shellcore.net\Public\Finance" -TargetPath "\\fs01\Finance"
```

Users map `\\ad.shellcore.net\Public\Finance` through the `U-Drives-Finance` GPO, not
`\\fs01\Finance`. The path no longer names a server, so fs01 can be replaced later without touching
a single drive mapping. That's the whole point of a domain-based namespace.

### FSRM: quotas and file screens

A 5 GB quota on Finance, and the built-in *Block Executable Files* screen on Public. They're
small, but they're the controls an auditor asks about.

### Test the denial, not the connection

The runbook insists on testing as real users from ws01:
- A Finance user can `dir \\ad.shellcore.net\Public\Finance` and see files.
- A non-Finance user **can still connect**, because the share grants Authenticated Users by design,
  but gets **Access is denied** on read.

That denial is what proves the groups and the NTFS permissions line up. Put a test file in the
folder first, because an empty listing looks the same as a denial.

> [!NOTE]
> Access-based enumeration on the *share* hides the files inside Finance. It doesn't hide the
> Finance *link* in the namespace listing. For that, enable ABE on the namespace itself in DFS
> Management.

**Planted:** `GG-Sales-Users` is a member of `DL-Share-Finance-RO`. That's the AGDLP example from
runbook section 4.3, and the audit reports it as planted, not as a mistake.

## 5.3 SQL Server (sql01): built weak on purpose

sql01 runs SQL Server Developer edition. Its database engine runs as **`svc-sql`**, a normal
domain user with a guessable password and a Service Principal Name (SPN). Any domain user can
request a Kerberos service ticket for an SPN, and the ticket is encrypted with the service
account's password. So a weak password on an account with an SPN can be cracked offline.
That's **Kerberoasting**, and sql01 is the Phase 7 target for it.

Getting a deliberately weak password past my own policy took a small trick:
1. The domain minimum is 14 characters, so `New-ADUser` would refuse the weak password.
2. Create the account with a compliant temporary password, and add it to `GG-ServiceAccounts`.
3. That group gets `PSO-ServiceAccounts`, a fine-grained policy with a minimum of 8
   ([Phase 4](/build/phase-4-identity/)).
4. *Then* reset it to the weak one.

```powershell
setspn -S MSSQLSvc/sql01.ad.shellcore.net:1433 SHELLCORE\svc-sql
setspn -S MSSQLSvc/sql01.ad.shellcore.net SHELLCORE\svc-sql
```

In the SQL setup wizard:
- Use the full media install, not *Basic*, which skips the screens that matter.
- Set the engine's service account to `SHELLCORE\svc-sql`.
- Choose Windows authentication only.
- Make `GG-Tier1-Admins` SQL administrators.

### The fix: a group Managed Service Account

The planned fix moves the service to **`gmsa-sql`**, a group Managed Service Account. AD generates
and rotates the secret itself, 120 random characters that nobody ever types. Kerberoasting it is
pointless. The steps:

1. Reboot sql01 so it picks up its membership in `GG-SQL-Servers`, the group allowed to retrieve
   the gMSA password.
2. Run `Install-ADServiceAccount gmsa-sql`. `Test-ADServiceAccount gmsa-sql` **must return True**
   before going on.
3. Change the logon account in **SQL Server Configuration Manager**, not `services.msc`.
   Configuration Manager also grants the rights SQL needs, and Microsoft's own guidance says to
   always use SQL Server tools for this. The account is `SHELLCORE\gmsa-sql$` (with the trailing
   `$`), and the password fields stay blank.
4. Move the SPNs: `setspn -D` them from svc-sql first (`setspn -S` refuses duplicates), add them to
   `gmsa-sql$`, then disable svc-sql.

The audit confirmed the end state: svc-sql disabled, no SPN on any user account, and delegation
for the gMSA limited to SQL01$. It labels svc-sql **planted (remediated as designed)**.

> [!NOTE]
> SQL Developer edition enables neither TCP/IP nor a firewall rule for 1433. To reach it from
> another host, enable TCP/IP in Configuration Manager and open 1433.

## 5.4 Linux joined to AD (lnx01)

lnx01 is a minimal Rocky Linux install on the CLIENTS segment, with a static 10.10.20.50 and DNS
pointing at both DCs. The join uses Red Hat's standard stack: **realmd** discovers and joins the
domain, **SSSD** resolves AD users and groups and does Kerberos, and **adcli** handles the
computer account.

```bash
sudo dnf install realmd sssd adcli oddjob oddjob-mkhomedir samba-common-tools krb5-workstation
realm discover ad.shellcore.net
sudo realm join --user=Administrator \
  --computer-ou="OU=Servers,OU=Corp,DC=ad,DC=shellcore,DC=net" ad.shellcore.net
id aortiz@ad.shellcore.net
```

Then lock it down to Tier 1:

```bash
sudo realm deny --all
sudo realm permit --groups "GG-Tier1-Admins@ad.shellcore.net"
# /etc/sudoers.d/ad-admins
%gg-tier1-admins@ad.shellcore.net ALL=(ALL) ALL
```

> [!WARNING]
> **Case matters in sudoers.** `realm permit` takes AD's casing, but SSSD folds names to lowercase,
> so the sudoers rule must be lowercase. Get it wrong and sudo silently denies.

> [!IMPORTANT]
> **Where the audit found gaps.** The join worked, but the runbook stopped there.
> - The first audit found lnx01 **84 security advisories behind**, with SSH allowing root login by
>   key, six password tries, no lockout and `nullok` in PAM (findings 2 and 8).
> - The audit's own sudo rule on lnx01 turned out to be root-equivalent (finding 4).
>
> All three are fixed. See [Findings](/findings/).

## 5.5 WSUS (optional, and I skipped it)

WSUS is patch-management plumbing with no offensive payoff. It also breaks RSAT and Features on
Demand: once clients point at WSUS, `Add-WindowsCapability` fails with `0x800f0954`, because it
tries to pull content WSUS doesn't hold. The only reason to build it is to practise
WSUS-over-HTTP attacks later (it serves on `http://fs01:8530`). If I do, the GPO also needs
*Download repair content and optional features directly from Windows Update*, or the RSAT install
has to come first.

## 5.6 The remote-admin check, then the clean-tiered snapshot

### Prove the tiers work over the wire

With every server and workstation built, I rerun the
[remote-administration tests](/build/phase-4-infrastructure/) end to end from dc01. The script:
1. Probes WinRM (TCP 5985) on every host, with a 1.5-second timeout.
2. Runs `Invoke-Command` against the servers as Tier 1, and against the workstations as Tier 2.
3. Tries Tier 2 against a server.

What must happen:
- Every host answers **open**.
- Tier 1 prints FS01, SQL01 and CA01, and Tier 2 prints WS01 and WS02.
- **Tier 2 against fs01 fails with Access is denied.** That failure *is* the tiering working.

The runbook's triage, in short:
- **no answer:** nothing reached the host. Check that the VM is running and its network profile
  is DomainAuthenticated, then look for a GPO that sets firewall policy.
- **refused:** the host answered but WinRM isn't listening. Run `Enable-PSRemoting -Force`.

This is also the pre-flight for [Phase 9](/build/phase-9-audit-box/), which configures every
Windows host over WinRM.

### The snapshot every later phase branches from

`clean-tiered` is the most important snapshot in the lab. Phase 6 recovery runs against it, and
Phase 7 attacks branch from it. The procedure:

1. **Shut down in order:** member servers and clients first, then dc02 and dc01, then fw01 last.
   The script waits for each group to finish. A blank cursor for a few minutes is the wait loop,
   not a hang.
2. **Confirm everything reads `shut off`.** A DC caught mid-shutdown snapshots dirty.
3. **Snapshot:** `virsh snapshot-create-as` for the BIOS VMs. The UEFI workstations (ws01, ws02)
   use `qemu-img snapshot -c` against the disk file, because libvirt's internal snapshots have
   historically refused VMs with UEFI NVRAM (see [Operations](/build/operations/)).
4. **Verify:** all nine list `clean-tiered`. For ws01 and ws02, `qemu-img` shows `VM_SIZE 0 B`,
   which is correct, because a powered-off VM has no RAM to save.

> [!CAUTION]
> Never `virsh destroy` a DC, ca01, fs01 or sql01 to speed this up. If a VM ignores the ACPI
> shutdown, shut it down from inside Windows.

## 5.7 Populating the domain (optional)

The Phase 7 targets are already planted: the Kerberoastable svc-sql, an AS-REP-roastable user,
the DCSync and delegation setups, and the forest trust. Bulk population only adds *volume*, so
that a BloodHound graph looks like a real, ageing domain. There are two options, both done on a
snapshot branch and never on the clean lab:

| Option | What it is | Trade-off |
|---|---|---|
| **BadBlood** | One script on dc01 fills the domain with thousands of random users, groups and permission mistakes | Fast, but random and undocumented |
| **GOAD** (Game of Active Directory) | A separate, self-building vulnerable lab with curated, documented attack paths | A known curriculum, but its own resource-heavy project |

## Checkpoint 5

- ca01 issues certificates, DCs answer LDAPS on 636, and ws01 has an auto-enrolled certificate.
- `\\ad.shellcore.net\Public\Finance` maps for Finance users and is denied to others.
- sql01 runs as svc-sql with its SPNs registered, ready to be roasted and then fixed.
- lnx01 resolves AD users, and only Tier 1 admins can log in and sudo.
- `clean-tiered` is taken on all nine VMs, before any optional BadBlood or GOAD branch.
