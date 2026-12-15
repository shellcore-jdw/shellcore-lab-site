---
title: Phase 5. Services
linkTitle: '5. Services'
description: The enterprise root CA in its own Tier 0 OU, a file server with DFS, SQL Server with a planted weak service account, a hardened Linux member, and the clean-tiered snapshot everything else branches from.
weight: 70
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 5, sections 5.1–5.7 and Checkpoint 5 (pages 56–68 of the PDF), updated 2026-12-14 to the lab as it is now
  - title: Lab fix scripts of 2026-12-14 (tier0.ps1, lnx01.sh)
    note: the exact changes folded into 5.1, 5.4 and 5.6
  - title: Microsoft Learn, Active Directory Certificate Services overview
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-cs/active-directory-certificate-services-overview
  - title: Microsoft Learn, Install-AdcsCertificationAuthority
    url: https://learn.microsoft.com/en-us/powershell/module/adcsdeployment/install-adcscertificationauthority
  - title: Microsoft Learn, Windows LAPS overview
    url: https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-overview
  - title: Microsoft Learn, Set-LapsADComputerSelfPermission
    url: https://learn.microsoft.com/en-us/powershell/module/laps/set-lapsadcomputerselfpermission
  - title: Microsoft Learn, DFS Namespaces overview
    url: https://learn.microsoft.com/en-us/windows-server/storage/dfs-namespaces/dfs-overview
  - title: Microsoft Learn, Group Managed Service Accounts overview
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/group-managed-service-accounts/group-managed-service-accounts/group-managed-service-accounts-overview
  - title: Microsoft Learn, Configure Windows service accounts and permissions (SQL Server)
    url: https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-windows-service-accounts-and-permissions
  - title: Microsoft Learn, Active Directory security groups (Pre-Windows 2000 Compatible Access)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/understand-security-groups
  - title: Microsoft Learn, ms-DS-MachineAccountQuota attribute
    url: https://learn.microsoft.com/en-us/windows/win32/adschema/a-ms-ds-machineaccountquota
  - title: Red Hat, Integrating RHEL systems directly with Windows Active Directory
    url: https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/10/html/integrating_rhel_systems_directly_with_windows_active_directory/index
  - title: OpenSSH, sshd_config(5) (first obtained value wins)
    url: https://man.openbsd.org/sshd_config
  - title: Linux man pages, pam_faillock(8)
    url: https://man7.org/linux/man-pages/man8/pam_faillock.8.html
---

## 5.1 AD Certificate Services (ca01)

> [!NOTE] Log on as the domain admin
> Do this entire CA section **logged on to ca01 as** `SHELLCORE\Administrator` (an Enterprise Admin), not the local `Administrator`. Every enterprise-CA step reads or writes Active Directory, and a local account has no rights there. The two symptoms of getting this wrong: the install fails with `0x80072082 ERROR_DS_RANGE_CONSTRAINT`, and `certtmpl.msc` reports the domain cannot be contacted. Check with `whoami` first (it must read `shellcore\administrator`, not `ca01\administrator`). The install command below also passes `-Credential` as a backstop.

> [!WARNING] Watch out
> [Section 3.2](/build/phase-3-forest/#32-base-ou-structure) ran `redircmp` to point new computers at `OU=Workstations`, so every server you join lands there and inherits workstation GPOs (firewall lockdown, LAPS, Tier 1 deny-logon) unless you say otherwise. Always join a **server** with an explicit `-OUPath`. An Enterprise Root CA like ca01 is functionally **Tier 0**, since it underpins the trust of every issued certificate, so this lab joins it to the Tier 0 server OU, `OU=Servers,OU=Tier0,OU=Admin`, not to `OU=Servers,OU=Corp`.

> [!IMPORTANT] Updated 2026-12-14
> This section used to keep ca01 in `OU=Servers,OU=Corp` "for simplicity". That put ca01 under the Tier 1 GPOs: `C-Srv-LocalAdmins` made GG-Tier1-Admins local administrators, and local administrators hold **CA Administrator** on the CA, so Tier 1 effectively controlled the root of trust for the whole forest. The first audit rated it Critical ([finding 1](/findings/)). The fix moved ca01 into its own Tier 0 OU with Tier 0 policy, and that is how it is built below.

**Prepare the Tier 0 server OU first.** `OU=Admin` sits outside `OU=Corp`, so nothing linked to Corp reaches it. The OU gets its own baseline and LAPS GPOs, plus links to the Corp-wide GPOs ca01 still needs:

```powershell {title="dc01 (as SHELLCORE\Administrator)"}
$base = "DC=ad,DC=shellcore,DC=net"
$t0 = "OU=Servers,OU=Tier0,OU=Admin,$base"
if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$t0'")) {
  New-ADOrganizationalUnit -Name "Servers" -Path "OU=Tier0,OU=Admin,$base" `
    -ProtectedFromAccidentalDeletion $true
}
foreach ($g in "C-T0-Servers-Baseline", "C-T0-LAPS") {
  if (-not (Get-GPO -Name $g -ErrorAction SilentlyContinue)) { New-GPO -Name $g | Out-Null }
}
# Windows LAPS for ca01's built-in Administrator; only Domain Admins can decrypt it
$laps = "HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\LAPS"
Set-GPRegistryValue -Name "C-T0-LAPS" -Key $laps -ValueName "BackupDirectory" -Type DWord -Value 2
Set-GPRegistryValue -Name "C-T0-LAPS" -Key $laps -ValueName "PasswordLength" -Type DWord -Value 20
Set-GPRegistryValue -Name "C-T0-LAPS" -Key $laps -ValueName "PasswordAgeDays" -Type DWord -Value 30
Set-GPRegistryValue -Name "C-T0-LAPS" -Key $laps -ValueName "ADPasswordEncryptionPrincipal" `
  -Type String -Value "SHELLCORE\Domain Admins"
Set-LapsADComputerSelfPermission -Identity $t0
foreach ($g in "C-T0-Servers-Baseline", "C-T0-LAPS", "C-Sec-SMBSigning",
               "C-Sec-DisableLLMNR", "C-Audit-Baseline") {
  if ((Get-GPInheritance -Target $t0).GpoLinks.DisplayName -notcontains $g) {
    New-GPLink -Name $g -Target $t0 -LinkEnabled Yes | Out-Null
  }
}
(Get-GPInheritance -Target $t0).GpoLinks | Select-Object Order, DisplayName
```

Then set the baseline's rights in GPMC: right-click **C-T0-Servers-Baseline** > **Edit** > **Computer Configuration > Policies > Windows Settings > Security Settings > Local Policies > User Rights Assignment**, and add `GG-Tier1-Admins` and `GG-Tier2-Admins` to all five deny rights: **Deny log on locally**, **Deny log on through Remote Desktop Services**, **Deny access to this computer from the network**, **Deny log on as a batch job** and **Deny log on as a service**. In the same GPO, under **Security Settings > System Services**, set **Print Spooler** to **Disabled** (a CA has nothing to print, and the spooler is a classic coercion vector). Two more links come later: `C-PKI-Autoenroll` in the auto-enrollment steps below, and `C-OpenSSH-Server` in Phase 9.

> [!NOTE] What lands on ca01
> No `C-Srv-LocalAdmins` and no `C-Sec-DenyTier-Servers`, because both are linked to `OU=Servers,OU=Corp`. So ca01's local Administrators are only its built-in Administrator (now LAPS-managed) and Domain Admins, and Tier 0 (adm-t0-sadmin, through Domain Admins) is the only tier that can log on to it.

Create ca01 from the server base:

```bash {title="corsair"}
sudo qemu-img create -f qcow2 \
  -b /var/lib/libvirt/images/base-ws2025.qcow2 -F qcow2 \
  /var/lib/libvirt/images/ca01.qcow2
sudo virt-install \
  --name ca01 \
  --memory 3072 \
  --vcpus 2 \
  --cpu host-passthrough \
  --machine q35 \
  --disk path=/var/lib/libvirt/images/ca01.qcow2,format=qcow2,bus=virtio \
  --network network=lab-servers,model=virtio \
  --os-variant win2k25 \
  --graphics spice \
  --video virtio \
  --import \
  --noautoconsole
virt-viewer --reconnect --wait --connect qemu:///system ca01
```

Finish first-run setup and set the local Administrator password. Then give ca01 a static address with DNS pointing at the DCs, and join it to the Tier 0 server OU with the explicit `-OUPath`:

```powershell {title="ca01 (confirm the NIC name first with Get-NetAdapter)"}
New-NetIPAddress -InterfaceAlias "Ethernet" -IPAddress 10.10.10.20 `
  -PrefixLength 24 -DefaultGateway 10.10.10.1
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 10.10.10.10,10.10.10.11
Add-Computer -DomainName ad.shellcore.net -NewName CA01 `
  -OUPath "OU=Servers,OU=Tier0,OU=Admin,DC=ad,DC=shellcore,DC=net" `
  -Credential "SHELLCORE\Administrator" -Restart
```

After the reboot, choose **Other user** on the sign-in screen and sign in as `SHELLCORE\Administrator`. Run `whoami`: it must print `shellcore\administrator`. Then install the CA:

**ca01 (as SHELLCORE\Administrator; installing an Enterprise CA needs Enterprise Admin rights)**

```powershell
Install-WindowsFeature -Name ADCS-Cert-Authority -IncludeManagementTools
Install-AdcsCertificationAuthority -CAType EnterpriseRootCA `
  -CACommonName "SHELLCORE-Root-CA" -KeyLength 4096 -HashAlgorithmName SHA256 `
  -ValidityPeriod Years -ValidityPeriodUnits 10 `
  -Credential (Get-Credential "SHELLCORE\Administrator") -Force
certutil -CAInfo
certutil -ping
certutil -setreg CA\AuditFilter 127
Restart-Service certsvc
```

Check who controls the CA, and who is a local administrator:

```powershell {title="ca01"}
certutil -getreg CA\Security
Get-LocalGroupMember -Group Administrators | Select-Object Name
```

**CA Administrator** and **Certificate Manager** must go only to `BUILTIN\Administrators`, `SHELLCORE\Domain Admins` and `SHELLCORE\Enterprise Admins`, with **Enroll** for Authenticated Users. The local Administrators list must show only `CA01\Administrator` and `SHELLCORE\Domain Admins`. If `GG-Tier1-Admins` appears, ca01 is in the wrong OU.

The two `certutil` audit lines are only half of CA auditing: Windows writes events 4886 and 4887 only if **Object Access > Audit Certification Services** is also on, which `C-Audit-Baseline` ([Section 4.5](/build/phase-4-policy/#45-group-policy)) now sets on every machine, including ca01 through its link on the Tier 0 server OU. Confirm it on ca01 with `auditpol /get /subcategory:"Certification Services"` after a `gpupdate /force`; that pairing is what makes the events [Section 7.11](/build/phase-7-attack/) and Phase 9 look for actually log.

Domain controllers automatically enroll for a Kerberos Authentication certificate once an enterprise CA exists, which turns on LDAPS. Check it:

```powershell {title="dc01"}
certutil -pulse
Get-ChildItem -Path Cert:\LocalMachine\My | Select-Object Subject,Issuer,NotAfter
Test-NetConnection -ComputerName dc01.ad.shellcore.net -Port 636
```

### Workstation certificate auto-enrollment

1. On ca01, open **certtmpl.msc**. Duplicate **Workstation Authentication** and name it `SHELLCORE-Workstation`.

2. On the Security tab, give **Domain Computers** Read, Enroll and Autoenroll.

3. Publish it: `Add-CATemplate -Name "SHELLCORE-Workstation" -Force`.

4. Create and link the GPO in GPMC (`gpmc.msc` on dc01): right-click the **Corp** OU > **Create a GPO in this domain, and Link it here**, name it `C-PKI-Autoenroll`, then also link it to `OU=Servers,OU=Tier0,OU=Admin` (right-click that OU > **Link an Existing GPO**) so ca01 gets it too; then right-click it > **Edit** and open **Computer Configuration > Policies > Windows Settings > Security Settings > Public Key Policies**. Double-click **Certificate Services Client - Auto-Enrollment**, set **Configuration Model** to **Enabled**, and tick both **Renew expired certificates, update pending certificates, and remove revoked certificates** and **Update certificates that use certificate templates**.

5. On ws01: `gpupdate /force`, then `certutil -pulse`, then check `Cert:\LocalMachine\My`.

> [!NOTE] Stretch
> Production PKI is usually two-tier: an offline root CA that is powered off and an online issuing CA. Once the single-tier version works, rebuild it as two-tier. It is a well-known project that shows up on senior infrastructure resumes.

## 5.2 File services (fs01)

Create fs01 from the server base:

```bash {title="corsair"}
sudo qemu-img create -f qcow2 \
  -b /var/lib/libvirt/images/base-ws2025.qcow2 -F qcow2 \
  /var/lib/libvirt/images/fs01.qcow2
sudo virt-install \
  --name fs01 \
  --memory 4096 \
  --vcpus 2 \
  --cpu host-passthrough \
  --machine q35 \
  --disk path=/var/lib/libvirt/images/fs01.qcow2,format=qcow2,bus=virtio \
  --network network=lab-servers,model=virtio \
  --os-variant win2k25 \
  --graphics spice \
  --video virtio \
  --import \
  --noautoconsole
virt-viewer --reconnect --wait --connect qemu:///system fs01
```

Finish first-run setup and set the local Administrator password. Then give it a static address with DNS pointing at the DCs, and join it to the **Servers** OU. The explicit `-OUPath` matters: without it, redircmp drops it in Workstations.

```powershell {title="fs01 (confirm the NIC name first with Get-NetAdapter)"}
New-NetIPAddress -InterfaceAlias "Ethernet" -IPAddress 10.10.10.30 `
  -PrefixLength 24 -DefaultGateway 10.10.10.1
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 10.10.10.10,10.10.10.11
Add-Computer -DomainName ad.shellcore.net -NewName FS01 `
  -OUPath "OU=Servers,OU=Corp,DC=ad,DC=shellcore,DC=net" `
  -Credential "SHELLCORE\Administrator" -Restart
```

Now attach its data disk from the host and initialize it as drive D: inside fs01. `--live --config` changes the running VM and its saved config; on a powered-off VM use `--config` alone. One snag: base-ws2025 ships a stray ~900 MB partition already lettered **D:**, so every clone collides on D:. The script frees D: first, then claims it for the data disk.

```bash {title="corsair"}
sudo qemu-img create -f qcow2 /var/lib/libvirt/images/fs01-data.qcow2 100G
sudo virsh attach-disk fs01 /var/lib/libvirt/images/fs01-data.qcow2 vdb \
  --driver qemu --subdriver qcow2 --targetbus virtio --live --config
```

```powershell {title="fs01"}
# base-ws2025 ships a stray ~900 MB partition lettered D:; free D: before claiming it
$d = Get-Partition -DriveLetter D -ErrorAction SilentlyContinue
if ($d) {
  Remove-PartitionAccessPath -DiskNumber $d.DiskNumber `
    -PartitionNumber $d.PartitionNumber -AccessPath "D:\"
}
# initialize the new ~100 GB data disk and claim D:
Get-Disk | Where-Object PartitionStyle -eq "RAW" |
  Initialize-Disk -PartitionStyle GPT -PassThru |
  New-Partition -DriveLetter D -UseMaximumSize |
  Format-Volume -FileSystem NTFS -NewFileSystemLabel "Data" -Confirm:$false
```

> [!WARNING] Watch out
> If `New-Partition` still says **the requested access path is already in use**, a prior run already initialized the data disk, so `Where PartitionStyle -eq RAW` now matches nothing and the pipeline silently does nothing. Target the disk by number instead: find it with `Get-Disk`, then `Get-Disk <n> | New-Partition -DriveLetter D -UseMaximumSize | Format-Volume -FileSystem NTFS -NewFileSystemLabel Data -Confirm:$false`.

Then install the file-services roles and build the shares:

```powershell {title="fs01 (domain-joined, with the data disk attached as D:)"}
Install-WindowsFeature -Name FS-FileServer,FS-DFS-Namespace,FS-Resource-Manager `
  -IncludeManagementTools
foreach ($s in "Finance","Sales","Service","IT","Public") {
  New-Item -ItemType Directory -Path "D:\Shares\$s"
}
icacls D:\Shares\Finance /inheritance:r
icacls D:\Shares\Finance /grant "BUILTIN\Administrators:(OI)(CI)F" "NT AUTHORITY\SYSTEM:(OI)(CI)F"
icacls D:\Shares\Finance /grant "SHELLCORE\DL-Share-Finance-RW:(OI)(CI)M"
icacls D:\Shares\Finance /grant "SHELLCORE\DL-Share-Finance-RO:(OI)(CI)RX"
icacls D:\Shares\Finance
New-SmbShare -Name "Finance" -Path "D:\Shares\Finance" -FolderEnumerationMode AccessBased `
  -FullAccess "BUILTIN\Administrators" -ChangeAccess "NT AUTHORITY\Authenticated Users"
New-SmbShare -Name "Public" -Path "D:\Shares\Public" -FolderEnumerationMode AccessBased `
  -FullAccess "BUILTIN\Administrators" -ChangeAccess "NT AUTHORITY\Authenticated Users"
Get-SmbShare
```

The common pattern: share permissions stay broad (Authenticated Users: Change), and NTFS permissions do the real access control. The effective permission is the most restrictive of the two. Access-based enumeration hides folders a user cannot open.

### DFS namespace

```powershell {title="fs01"}
New-Item -ItemType Directory -Path "D:\DFSRoots\Public"
New-SmbShare -Name "Public$" -Path "D:\DFSRoots\Public" `
  -ReadAccess "NT AUTHORITY\Authenticated Users" `
  -FullAccess "BUILTIN\Administrators"
New-DfsnRoot -Path "\\ad.shellcore.net\Public" -TargetPath "\\fs01\Public$" -Type DomainV2
New-DfsnFolder -Path "\\ad.shellcore.net\Public\Finance" -TargetPath "\\fs01\Finance"
Get-DfsnFolder -Path "\\ad.shellcore.net\Public\*"
```

Users now map `\\ad.shellcore.net\Public\Finance` (the U-Drives-Finance GPO from [Section 4.5](/build/phase-4-policy/#45-group-policy)). The path no longer depends on which server holds the data, so you can migrate fs01 later without touching a single drive mapping.

### Quotas and screening (FSRM)

```powershell {title="fs01"}
New-FsrmQuota -Path "D:\Shares\Finance" -Size 5GB -Description "Finance share limit"
New-FsrmFileScreen -Path "D:\Shares\Public" -Template "Block Executable Files"
Get-FsrmQuota
```

> [!NOTE] Verify access, not just connect
> Verify access control from ws01, signed in as each user. A **Finance** user (aortiz) can read the share: `dir \\ad.shellcore.net\Public\Finance` lists its contents. A **non-Finance** user (pshah) can still **connect** (`net use` succeeds, because the share grants Authenticated Users Change by design) but is **denied on read**: `dir \\fs01\Finance` returns **Access is denied**. That denial, not the connect, is what proves the DL-Share groups and NTFS line up, so drop a test file in the folder first or an empty listing looks the same as a denial.

> [!NOTE] Access-based enumeration
> The share's `-FolderEnumerationMode AccessBased` hides files **inside** Finance from non-members, but it does not hide the Finance link in the `\\ad.shellcore.net\Public` namespace listing. To make a non-Finance user not even see Finance there, enable ABE on the **namespace**: DFS Management (`dfsmgmt.msc`) > the Public namespace > Properties > Advanced > **Enable access-based enumeration for this namespace**.

## 5.3 SQL Server (sql01)

Build sql01 (10.10.10.40) and install SQL Server Developer edition. On purpose, run the database engine as a normal domain account with a guessable password. Phase 7 attacks it, and then you move it to the gMSA.

> [!NOTE] Planted on purpose
> `svc-sql` and its weak password are a **planted** Phase 7 target (Kerberoasting), not a mistake. The nightly audit is told so and labels it as planted. This page never prints the password. Pick a short, guessable one yourself when the reset below prompts for it.

Create sql01 from the server base:

```bash {title="corsair"}
sudo qemu-img create -f qcow2 \
  -b /var/lib/libvirt/images/base-ws2025.qcow2 -F qcow2 \
  /var/lib/libvirt/images/sql01.qcow2
sudo virt-install \
  --name sql01 \
  --memory 6144 \
  --vcpus 4 \
  --cpu host-passthrough \
  --machine q35 \
  --disk path=/var/lib/libvirt/images/sql01.qcow2,format=qcow2,bus=virtio \
  --network network=lab-servers,model=virtio \
  --os-variant win2k25 \
  --graphics spice \
  --video virtio \
  --import \
  --noautoconsole
virt-viewer --reconnect --wait --connect qemu:///system sql01
```

Finish first-run setup and set the local Administrator password. Then give it a static address and join it to the Servers OU:

```powershell {title="sql01 (confirm the NIC name first with Get-NetAdapter)"}
New-NetIPAddress -InterfaceAlias "Ethernet" -IPAddress 10.10.10.40 `
  -PrefixLength 24 -DefaultGateway 10.10.10.1
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 10.10.10.10,10.10.10.11
Add-Computer -DomainName ad.shellcore.net -NewName SQL01 `
  -OUPath "OU=Servers,OU=Corp,DC=ad,DC=shellcore,DC=net" `
  -Credential "SHELLCORE\Administrator" -Restart
```

The deliberately weak password is shorter than the 14-character domain minimum, so `New-ADUser` would reject it. Create the account with a compliant temporary password, add it to GG-ServiceAccounts so PSO-ServiceAccounts ([Section 4.4](/build/phase-4-identity/#44-password-policy), minimum 8) applies, then reset to the weak one (8 or more characters, deliberately guessable):

```powershell {title="dc01"}
New-ADUser -Name "svc-sql" -SamAccountName "svc-sql" `
  -Path "OU=Service Accounts,OU=Corp,DC=ad,DC=shellcore,DC=net" `
  -AccountPassword (Read-Host -AsSecureString "Temporary 14+ char password") `
  -PasswordNeverExpires $true -Enabled $true
Add-ADGroupMember -Identity "GG-ServiceAccounts" -Members "svc-sql"
Set-ADAccountPassword -Identity svc-sql -Reset `
  -NewPassword (Read-Host -AsSecureString "Weak svc-sql password (8+ characters)")
setspn -S MSSQLSvc/sql01.ad.shellcore.net:1433 SHELLCORE\svc-sql
setspn -S MSSQLSvc/sql01.ad.shellcore.net SHELLCORE\svc-sql
setspn -L SHELLCORE\svc-sql
Add-ADGroupMember -Identity "GG-SQL-Servers" -Members "SQL01$"
```

Install SQL Server Developer edition on sql01: run the bootstrapper, choose **DownloadMedia**, mount the ISO and run `setup.exe` (not **Basic**, which skips the screens you need). In the wizard:

1. **Feature Selection:** tick **Database Engine Services**.

2. **Instance Configuration:** leave the default instance (MSSQLSERVER).

3. **Server Configuration > Service Accounts** tab: on the **SQL Server Database Engine** row set **Account Name** = `SHELLCORE\svc-sql` and the weak password you set above.

4. **Database Engine Configuration > Server Configuration** tab: set **Authentication Mode** to **Windows authentication mode**; under **Specify SQL Server administrators** click **Add Current User**, then **Add** and enter `GG-Tier1-Admins`.

5. Finish the wizard and install.

SSMS is a **separate** download (it has not shipped inside SQL setup for years). Install **SQL Server Management Studio** on sql01 to manage and query the instance; without it, use `sqlcmd`. Confirm the install:

**sql01: StartName is SHELLCORE\svc-sql, and the MSSQLSvc SPNs are listed**

```powershell
Get-CimInstance Win32_Service -Filter "Name='MSSQLSERVER'" | Select-Object StartName
setspn -L SHELLCORE\svc-sql
```

### Later: migrate to the gMSA (the fix)

**sql01 (restart first so it picks up its new group membership)**

```powershell
Restart-Computer
Install-WindowsFeature -Name RSAT-AD-PowerShell
Install-ADServiceAccount -Identity gmsa-sql
Test-ADServiceAccount -Identity gmsa-sql
```

`Test-ADServiceAccount` must return **True** before you go on; if it is False, sql01 is not in GG-SQL-Servers or has not rebooted since it was added. Then change the service account in **SQL Server Configuration Manager**, not `services.msc`, which does not grant the account the rights SQL needs:

1. Start > **SQL Server 2022 Configuration Manager** > **SQL Server Services**.

2. Right-click **SQL Server (MSSQLSERVER)** > **Properties** > **Log On** tab.

3. Select **This account**, Account Name `SHELLCORE\gmsa-sql$` (type the trailing `$`), and leave **Password** and **Confirm password blank** (a gMSA's password is managed by AD).

4. **Apply** > **Yes** to the restart prompt, then right-click the service > **Restart** if it did not restart on its own.

Then move the SPNs: delete them from svc-sql **first**, because `setspn -S` refuses to create a duplicate.

```powershell {title="dc01"}
setspn -D MSSQLSvc/sql01.ad.shellcore.net:1433 SHELLCORE\svc-sql
setspn -D MSSQLSvc/sql01.ad.shellcore.net SHELLCORE\svc-sql
setspn -S MSSQLSvc/sql01.ad.shellcore.net:1433 SHELLCORE\gmsa-sql$
setspn -S MSSQLSvc/sql01.ad.shellcore.net SHELLCORE\gmsa-sql$
Disable-ADAccount -Identity svc-sql
```

The gMSA's password is 120 random characters that rotate automatically, so Kerberoasting it is pointless.

> [!NOTE] State of the lab (2026-12-14)
> This migration is done in the current lab: the audit found sql01 running as `gmsa-sql`, with `svc-sql` disabled and holding no SPNs. If you want to reach SQL from another host, enable the TCP/IP protocol in SQL Server Configuration Manager and open TCP 1433 in the Windows firewall; SQL Developer edition does neither by default.

## 5.4 Linux joined to AD (lnx01)

Create lnx01 on the CLIENTS segment and boot the Rocky installer (use the Rocky ISO you downloaded in Phase 0; adjust the filename to match):

```bash {title="corsair"}
sudo virt-install --name lnx01 --memory 2048 --vcpus 2 \
  --disk path=/var/lib/libvirt/images/lnx01.qcow2,size=30,format=qcow2,bus=virtio \
  --network network=lab-clients,model=virtio \
  --cdrom /var/lib/libvirt/images/Rocky-10-latest-x86_64-dvd1.iso \
  --os-variant rocky9 --graphics spice --noautoconsole
virt-viewer --reconnect --wait --connect qemu:///system lnx01
```

Do a minimal Server install, set a static 10.10.20.50, then configure the OS and join it:

```bash {title="lnx01"}
sudo hostnamectl set-hostname lnx01.ad.shellcore.net
nmcli connection show
sudo nmcli connection modify "<connection-name>" \
  ipv4.method manual ipv4.addresses 10.10.20.50/24 ipv4.gateway 10.10.20.1 \
  ipv4.dns "10.10.10.10 10.10.10.11" ipv4.dns-search "ad.shellcore.net"
sudo nmcli connection up "<connection-name>"
sudo dnf install realmd sssd adcli oddjob oddjob-mkhomedir samba-common-tools krb5-workstation
realm discover ad.shellcore.net
sudo realm join --user=Administrator \
  --computer-ou="OU=Servers,OU=Corp,DC=ad,DC=shellcore,DC=net" ad.shellcore.net
realm list
id aortiz@ad.shellcore.net
```

The `--computer-ou` lands lnx01 in the Servers OU; without it, redircmp ([Section 3.2](/build/phase-3-forest/#32-base-ou-structure)) drops it in Workstations. Note the case too: `realm permit` below uses the AD casing (`GG-Tier1-Admins@ad.shellcore.net`) while the sudoers rule uses lowercase (`%gg-tier1-admins@ad.shellcore.net`), because SSSD folds names to lowercase. Match the lowercase in sudoers or sudo silently denies.

```bash {title="lnx01: restrict logins, then grant sudo"}
sudo realm deny --all
sudo realm permit --groups "GG-Tier1-Admins@ad.shellcore.net"
sudo visudo --file=/etc/sudoers.d/ad-admins
```

In the sudoers file add: `%gg-tier1-admins@ad.shellcore.net ALL=(ALL) ALL`. Then test Kerberos directly:

```bash {title="lnx01"}
kinit adm-t1-sadmin@AD.SHELLCORE.NET
klist
ssh -l adm-t1-sadmin@ad.shellcore.net -o GSSAPIAuthentication=yes lnx01.ad.shellcore.net
```

### Harden and patch lnx01

The join leaves Rocky's SSH and PAM defaults in place: root may log in, six password tries per connection, no lockout, and empty passwords accepted (`nullok`). Fix those, then patch, before the clean-tiered snapshot. Keep your current SSH session open until a **new** login works.

```bash {title="lnx01: an sshd drop-in"}
sudo tee /etc/ssh/sshd_config.d/10-audit-hardening.conf > /dev/null <<'EOF'
PermitRootLogin no
MaxAuthTries 3
X11Forwarding no
AllowTcpForwarding no
AllowAgentForwarding no
# Do not accept or keep delegated Kerberos TGTs: Tier 1 tickets must not pile up here.
GSSAPIDelegateCredentials no
GSSAPICleanupCredentials yes
# Who may log in at all: Tier 1 admins (as realm permit already says), the audit
# collector (Phase 9 creates the local audit user), and the local wheel admins.
AllowGroups gg-tier1-admins@ad.shellcore.net audit wheel
EOF
sudo chmod 600 /etc/ssh/sshd_config.d/10-audit-hardening.conf
sudo sshd -t && sudo systemctl reload sshd
sudo sshd -T | grep -E '^(permitrootlogin|maxauthtries|gssapidelegatecredentials|allowgroups) '
```

sshd reads its drop-ins in name order and the **first** value for a setting wins, so `10-` beats Rocky's own `50-redhat.conf`. `GSSAPIDelegateCredentials` is a server-side option in Rocky's OpenSSH: with `no`, a client that forwards its Kerberos ticket does not leave a Tier 1 TGT behind on lnx01. Password logins stay on, because Phase 9 logs in to lnx01 as adm-t1-sadmin with a password; the lockout below stops guessing.

**lnx01: PAM lockout on, empty passwords off, a few kernel settings**

```bash
sudo authselect enable-feature with-faillock
sudo authselect enable-feature without-nullok
authselect current
sudo tee /etc/sysctl.d/60-audit-hardening.conf > /dev/null <<'EOF'
kernel.yama.ptrace_scope = 1
fs.suid_dumpable = 0
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.secure_redirects = 0
net.ipv4.conf.default.secure_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
EOF
sudo sysctl --system
```

`authselect current` must list `with-faillock` and `without-nullok`. With faillock on, three wrong passwords lock an account out of lnx01 for a while, so type carefully.

```bash {title="lnx01: security updates, then reboot if needed"}
sudo dnf -y upgrade --security
dnf -q updateinfo list --security
sudo dnf needs-restarting -r || sudo systemctl reboot
```

The second line must print nothing. `needs-restarting -r` exits non-zero after a new kernel or core libraries, and the reboot picks them up.

> [!IMPORTANT] Updated 2026-12-14
> This section used to stop at the join. The first audit found lnx01 with 84 pending security advisories (14 of them Critical), root login allowed, six password tries, no lockout and `nullok` in PAM ([findings 2 and 8](/findings/)). The drop-in, the PAM features, the sysctl file and the patching above are exactly what the fix applied (`lnx01.sh`); afterwards lnx01 had no pending advisories and its CIS failures dropped from 124 to 108.

### Tighten two domain defaults

With every computer now joined, close two defaults that help an attacker more than the lab. Run on dc01 as `SHELLCORE\Administrator`:

```powershell {title="dc01"}
$base = "DC=ad,DC=shellcore,DC=net"
# Pre-Windows 2000 Compatible Access: Domain Computers in FIRST, then Authenticated Users out
Add-ADGroupMember -Identity "S-1-5-32-554" -Members "Domain Computers"
Set-ADGroup -Identity "S-1-5-32-554" `
  -Remove @{ member = "CN=S-1-5-11,CN=ForeignSecurityPrincipals,$base" }
Get-ADGroupMember -Identity "S-1-5-32-554" | Select-Object Name
# Only admins join computers: ordinary users may no longer create computer accounts
Set-ADObject -Identity $base -Replace @{ "ms-DS-MachineAccountQuota" = 0 }
Get-ADObject -Identity $base -Properties "ms-DS-MachineAccountQuota" |
  Select-Object "ms-DS-MachineAccountQuota"
```

Expect `Domain Computers` and `CA01` in the group (AD CS added `CA01$` itself), and a quota of `0`.

- **Pre-Windows 2000 Compatible Access** gives its members read access to every user and group in the domain. With Authenticated Users in it, any domain account can read far more of the directory than it needs. But member computers also rely on it: Windows OpenSSH's key logons use Kerberos S4U, and the host must be able to read the user's account to do that. Without Domain Computers in the group, those logons fail with KDC error `0x6` as soon as sshd restarts. That is why Domain Computers goes in before Authenticated Users comes out.
- **ms-DS-MachineAccountQuota** defaults to 10, which lets any user create computer accounts, a standard ingredient of relay and delegation attacks. Every join in this runbook uses `SHELLCORE\Administrator`, so `0` breaks nothing.

> [!IMPORTANT] Updated 2026-12-14
> Both were added after the first audit ([findings 5 and 12](/findings/)). The first attempt removed Authenticated Users without adding Domain Computers, and SSH to fs01, sql01, ws01 and ws02 broke hours later; see [Lessons](/lessons/).

> [!WARNING] Phase 9 depends on this
> The same group was also how the audit account read user objects. Once [Section 9.3](/build/phase-9-audit-box/#93-svc-audit-keytab-and-ssh-and-jea-on-every-host) has created `GG-Audit`, grant it that read explicitly, or the nightly audit sees empty user flags:
>
> ```powershell
> foreach ($c in "OU=Corp,DC=ad,DC=shellcore,DC=net", "OU=Admin,DC=ad,DC=shellcore,DC=net",
>                "CN=Users,DC=ad,DC=shellcore,DC=net") {
>   dsacls $c /I:S /G "SHELLCORE\GG-Audit:GR;;user"
> }
> ```

## 5.5 WSUS (optional)

**Optional, and safe to skip.** WSUS is patch-management plumbing with no offensive payoff, and it breaks RSAT and Features on Demand (the `0x800f0954` note below). Set it up only if you later want to practice WSUS-over-HTTP attacks: it runs on `http://fs01:8530`, a real lateral-movement vector. Otherwise skip straight to the remote-admin tests and the snapshot. If you do want it:

```powershell {title="fs01"}
Install-WindowsFeature -Name UpdateServices -IncludeManagementTools
& "C:\Program Files\Update Services\Tools\wsusutil.exe" postinstall CONTENT_DIR=D:\WSUS
```

Then point clients at it by GPO: Computer Configuration > Policies > Administrative Templates > Windows Components > Windows Update > **Specify intranet Microsoft update service location** = `http://fs01.ad.shellcore.net:8530`.

> [!WARNING] Watch out
> Once clients point at WSUS, Features on Demand and RSAT (`Add-WindowsCapability`, [Section 4.7](/build/phase-4-policy/#47-delegation-of-control)) fail with **0x800f0954**, because they try to pull from WSUS, which holds no such content. In the same GPO under Administrative Templates > System, enable **Specify settings for optional component installation and component repair** and tick **Download repair content and optional features directly from Windows Update**. Easiest of all, do the [Section 4.7](/build/phase-4-policy/#47-delegation-of-control) RSAT install before this step.

## 5.6 Remote-admin check, then the clean-tiered snapshot

Every server and workstation now exists, so run the [Section 4.12](/build/phase-4-infrastructure/#412-remote-administration) remote-admin tests end to end from dc01. This check is also the pre-flight for Phase 9, which configures every Windows host over WinRM: a host that fails here fails there too. The first loop gives up on each host after 1.5 seconds, so it is quick:

```powershell {title="dc01"}
foreach ($h in "dc01","dc02","ca01","fs01","sql01","ws01","ws02") {
  $c = New-Object System.Net.Sockets.TcpClient
  try { $r = if ($c.ConnectAsync($h, 5985).Wait(1500)) {"open"} else {"no answer"} }
  catch { $r = "refused" }
  "{0,-6} WinRM 5985: {1}" -f $h, $r
  $c.Dispose()
}
Invoke-Command -ComputerName fs01,sql01 -Credential SHELLCORE\adm-t1-sadmin `
  -ScriptBlock { $env:COMPUTERNAME }
Invoke-Command -ComputerName ca01 -Credential SHELLCORE\adm-t0-sadmin `
  -ScriptBlock { $env:COMPUTERNAME }
Invoke-Command -ComputerName ws01,ws02 -Credential SHELLCORE\adm-t2-sadmin `
  -ScriptBlock { $env:COMPUTERNAME }
Invoke-Command -ComputerName fs01 -Credential SHELLCORE\adm-t2-sadmin `
  -ScriptBlock { $env:COMPUTERNAME }
Invoke-Command -ComputerName ca01 -Credential SHELLCORE\adm-t1-sadmin `
  -ScriptBlock { $env:COMPUTERNAME }
```

What must happen:

- Every host reads `open`.

- The Tier 1 call prints FS01 and SQL01, the Tier 0 call prints CA01, and the Tier 2 call prints WS01 and WS02.

- The last two calls, Tier 2 against a server and Tier 1 against ca01, fail with **Access is denied**. That is the tiering working.

> [!IMPORTANT] Updated 2026-12-14
> ca01 moved from the Tier 1 list to its own Tier 0 call (see 5.1), and the Tier 1 call against ca01 was added as a second negative test. The tier admins are in Protected Users, which allows Kerberos only, so always use host names here, never IP addresses.

If a host is not `open`:

- `no answer`: nothing reached the host. Check that the VM is running (`sudo virsh list --all` on corsair). If it is, the host's own firewall is dropping the traffic. On that host's console run `Get-NetConnectionProfile` (NetworkCategory must be **DomainAuthenticated**) and `gpresult /r /scope:computer`, and look for a GPO you added yourself that sets firewall policy.

- `refused`: the host answered, but WinRM is not listening. For a workstation, redo the two reboots in 4.12. For a server, run `Enable-PSRemoting -Force` on its console.

Fix every failure before you take the snapshot below.

### Take the clean-tiered snapshot

This is the real end of Phase 5. With everything built and tested clean, shut the lab down gracefully and **snapshot every VM as** `clean-tiered`. Phase 6 (recovery) runs against this snapshot, and it is the branch point for any attack mess later. Do this whether or not you used WSUS (5.5), and before the optional population step (5.7). Run everything on corsair. Saving each block as a script (for example `shutdown.sh`, `snapshots.sh`, `verify.sh`, then `chmod +x`) makes it repeatable.

**1. Shut down in order.** Non-DC guests first, then the DCs, then fw01 last. This is the same order as the Operations stop block, minus attacker and audit01, which do not exist yet (they are built in 7.1 and 9.2):

```bash {title="corsair: shutdown.sh"}
for vm in lnx01 ws02 ws01 sql01 fs01 ca01; do
  sudo virsh shutdown "$vm"
done
while :; do
  sudo virsh list --name --state-running | grep -vxE 'fw01|dc01|dc02' | grep -q . || break
  sleep 3
done
for vm in dc02 dc01; do sudo virsh shutdown "$vm"; done
while sudo virsh list --name --state-running | grep -vFx fw01 | grep -q .; do sleep 3; done
sudo virsh shutdown fw01
```

Each guest prints `Domain 'x' is being shutdown`, then the terminal sits on a blank cursor for a few minutes. That is the wait loop polling until the Windows VMs finish powering off, not a hang. Watch progress from a second terminal tab instead of interrupting it.

> [!NOTE] failed to get domain
> If you run the full Operations stop block now, it prints `error: failed to get domain 'attacker'` and the same for audit01. Harmless: those VMs are not defined yet, so the shutdown is skipped and the loop carries on.

**2. Confirm everything is off.** Every VM must read `shut off` before you snapshot. A DC caught mid-shutdown snapshots dirty.

```bash {title="corsair: expect nine VMs, all 'shut off'"}
sudo virsh list --all
```

If a VM is still `running` after about five minutes, it is ignoring the ACPI shutdown. Open its console in virt-viewer and shut it down from inside Windows, or send one more `sudo virsh shutdown <vm>`. Never `virsh destroy` a DC, ca01, fs01 or sql01.

**3. Confirm the workstation disk paths.** ws01 and ws02 are UEFI, so they are snapshotted with qemu-img against the disk file rather than through virsh (see Operations):

**corsair: expect /var/lib/libvirt/images/ws01.qcow2 and ws02.qcow2**

```bash
sudo virsh domblklist ws01
sudo virsh domblklist ws02
```

If either shows a different path, use that path in step 4.

**4. Take the snapshots.**

```bash {title="corsair: snapshots.sh"}
for vm in fw01 dc01 dc02 ca01 fs01 sql01 lnx01; do
  sudo virsh snapshot-create-as --domain "$vm" --name clean-tiered \
    --description "clean tiered lab, pre-attack"
done
for vm in ws01 ws02; do
  sudo qemu-img snapshot -c clean-tiered /var/lib/libvirt/images/"$vm".qcow2
done
```

Expect `Domain snapshot clean-tiered created` seven times. qemu-img prints nothing when it succeeds.

**5. Verify.**

```bash {title="corsair: verify.sh"}
for vm in fw01 dc01 dc02 ca01 fs01 sql01 lnx01; do
  echo "== $vm =="; sudo virsh snapshot-list "$vm"
done
for vm in ws01 ws02; do
  echo "== $vm =="; sudo qemu-img snapshot -l /var/lib/libvirt/images/"$vm".qcow2
done
```

All nine must list `clean-tiered`. The virsh VMs show State `shutoff`, and the qemu-img list shows `VM_SIZE 0 B` for ws01 and ws02. Both are correct: these are disk-only snapshots of powered-off VMs, so there is no RAM state to save. Start the lab again with the Operations start block when you begin Phase 6.

## 5.7 Populating the domain (optional)

Your Phase 7 attack targets are already planted on purpose (the kerberoastable svc-sql, the AS-REP user, the DCSync and delegation setups, the forest trust), so you do **not** need to bulk-populate the domain to practice the attacks. This only adds volume, so a BloodHound graph looks like a real, aging domain instead of a handful of objects. Two ways to get that, both optional and both done **off a snapshot branch**, never on the clean lab:

- **BadBlood** (davidprowe/BadBlood): one script run on dc01 as a Domain Admin that fills the domain with thousands of random users, groups and permission mistakes. Fast, but the mess is random and undocumented. Branch off `clean-tiered` first, and revert when you want the clean domain back.

- **GOAD (Game of Active Directory)**, by Orange Cyberdefense: a separate, self-building vulnerable-AD lab with **curated, documented** attack paths and writeups. It stands up its own forests and VMs (Vagrant + Ansible, resource-heavy; GOAD-Light is the smaller option), so treat it as its own project, not part of this lab. The better choice if you want a known curriculum rather than random noise.

If you go the BadBlood route, on a branch off `clean-tiered`:

```powershell {title="dc01, on a snapshot branch (copy the repo in first)"}
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
cd C:\Lab\BadBlood
.\Invoke-BadBlood.ps1
```

### Checkpoint 5

- [ ] ca01 issues certificates; DCs answer LDAPS on 636; ws01 has an auto-enrolled cert
- [ ] `\\ad.shellcore.net\Public\Finance` maps for Finance users; other users can't open it, and they don't see it in the namespace listing either if you enabled access-based enumeration on the namespace (see the note in 5.2)
- [ ] sql01 runs as svc-sql with SPNs registered
- [ ] ca01 is in `OU=Servers,OU=Tier0,OU=Admin`; its local Administrators are only CA01\Administrator and Domain Admins
- [ ] lnx01 resolves AD users, and only Tier 1 admins can log in and sudo
- [ ] lnx01 has no pending security advisories; its sshd drop-in, faillock and `without-nullok` are active
- [ ] Pre-Windows 2000 Compatible Access holds Domain Computers (and CA01), not Authenticated Users; MachineAccountQuota is 0
- [ ] clean-tiered snapshot taken (before any optional BadBlood or GOAD branch)
