---
title: Phase 6. Resilience and recovery
linkTitle: '6. Recovery'
description: Backups, a Recycle Bin restore, an authoritative restore in DSRM, a reverted DC that survives thanks to its VM-Generation ID, a dead DC replaced, and a full forest recovery from a pre-compromise backup.
weight: 80
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 6, sections 6.1–6.7 and Checkpoint 6 (pages 69–85 of the PDF), updated 2026-12-14 to the lab as it is now
  - title: Microsoft Learn, Active Directory Forest Recovery Guide
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/forest-recovery-guide/ad-forest-recovery-guide
  - title: Microsoft Learn, Detect and recover from a USN rollback
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/detect-and-recover-from-usn-rollback
  - title: Microsoft Learn, Virtualized domain controller architecture (VM-Generation ID)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/get-started/virtual-dc/virtualized-domain-controller-architecture
  - title: libvirt, Domain XML format (the genid element)
    url: https://libvirt.org/formatdomain.html
  - title: Microsoft Learn, Advanced AD DS management with Active Directory Administrative Center (AD Recycle Bin)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/get-started/adac/advanced-ad-ds-management-using-active-directory-administrative-center--level-200-
  - title: Microsoft Learn, wbadmin start systemstaterecovery
    url: https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/wbadmin-start-systemstaterecovery
  - title: Microsoft Learn, Transfer or seize Operation Master roles in AD DS
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/transfer-or-seize-operation-master-roles-in-ad-ds
  - title: Microsoft Learn, Clean up AD DS server metadata
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/deploy/ad-ds-metadata-cleanup
  - title: Microsoft Learn, Forest recovery, authoritative SYSVOL restore
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/forest-recovery-guide/ad-forest-recovery-authoritative-recovery-sysvol
  - title: Microsoft Learn, Forest recovery, raise the RID pool
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/forest-recovery-guide/ad-forest-recovery-raise-rid-pool
  - title: Microsoft Learn, Forest recovery, reset the krbtgt password
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/forest-recovery-guide/ad-forest-recovery-reset-the-krbtgt-password
---

This phase draws directly on ransomware recovery work. Few candidates for infrastructure or security roles have actually restored Active Directory. After this phase, you will have done it several ways.

## 6.1 Backups

dc01 needs a 60 GB backup disk. Attach it from the host, then format it as E: inside dc01. dc01 is running, so use `--live --config`:

```bash {title="corsair"}
sudo qemu-img create -f qcow2 /var/lib/libvirt/images/dc01-backup.qcow2 60G
sudo virsh attach-disk dc01 /var/lib/libvirt/images/dc01-backup.qcow2 vdb \
  --driver qemu --subdriver qcow2 --targetbus virtio --live --config
```

```powershell {title="dc01"}
Get-Disk | Where-Object PartitionStyle -eq "RAW" |
  Initialize-Disk -PartitionStyle GPT -PassThru |
  New-Partition -DriveLetter E -UseMaximumSize |
  Format-Volume -FileSystem NTFS -NewFileSystemLabel "Backup" -Confirm:$false
```

Then:

```powershell {title="dc01"}
Install-WindowsFeature -Name Windows-Server-Backup -IncludeManagementTools
wbadmin start backup -backupTarget:E: -allCritical -systemState -quiet
wbadmin get versions
wbadmin get items -version:<version-from-get-versions>
```

`-allCritical` includes everything needed for a bare-metal restore, and `-systemState` includes AD, SYSVOL and the registry. Schedule it nightly:

```powershell {title="dc01"}
wbadmin enable backup -addtarget:E: -allCritical -systemState -schedule:02:00 -quiet
wbadmin get status
```

> [!NOTE] Learn this
> A backup older than the **tombstone lifetime** (180 days by default) cannot be restored into a domain, because deleted objects will have been purged everywhere else. Check it with `Get-ADObject -Identity "CN=Directory Service,CN=Windows NT,CN=Services,CN=Configuration,DC=ad,DC=shellcore,DC=net" -Properties tombstoneLifetime`.

A backup disk inside the same VM is not a real backup. From corsair, copy the backup disk somewhere else while dc01 is shut down:

```bash {title="corsair"}
sudo virsh shutdown dc01
while sudo virsh domstate dc01 | grep -q running; do sleep 3; done
sudo mkdir --parents /var/lib/libvirt/backups
sudo cp --sparse=always /var/lib/libvirt/images/dc01-backup.qcow2 \
  /var/lib/libvirt/backups/dc01-backup-$(date +%F).qcow2
sudo virsh start dc01
```

Start dc01 again before the next section. The Recycle Bin and restore exercises below all run against a live dc01, and gracefully, since it hosts the AD database.

## 6.2 Restore with the AD Recycle Bin

```powershell {title="dc01: delete an OU full of users"}
$fin = "OU=Finance,OU=Users,OU=Corp,DC=ad,DC=shellcore,DC=net"
Get-ADGroupMember -Identity "GG-Finance-Users" | Select-Object SamAccountName
Set-ADOrganizationalUnit -Identity $fin -ProtectedFromAccidentalDeletion $false
Remove-ADOrganizationalUnit -Identity $fin -Recursive -Confirm:$false
Get-ADObject -Filter 'isDeleted -eq $true' -IncludeDeletedObjects -Properties lastKnownParent |
  Select-Object Name,ObjectClass,lastKnownParent
```

Restore from the top down. The OU has to exist before its children can go back into it:

```powershell {title="dc01"}
Get-ADObject -Filter 'isDeleted -eq $true -and Name -like "Finance*"' -IncludeDeletedObjects |
  Where-Object ObjectClass -eq "organizationalUnit" | Restore-ADObject
Get-ADObject -Filter "lastKnownParent -eq '$fin'" -IncludeDeletedObjects | Restore-ADObject
Get-ADUser -Filter * -SearchBase $fin | Select-Object SamAccountName,Enabled
Get-ADGroupMember -Identity "GG-Finance-Users" | Select-Object SamAccountName
Set-ADOrganizationalUnit -Identity $fin -ProtectedFromAccidentalDeletion $true
```

The group memberships come back too. That is the key advantage over a pre-Recycle Bin "tombstone reanimation", which lost them.

> [!NOTE] Planted on purpose
> These restores (and the helpdesk password resets in [Section 4.7](/build/phase-4-policy/#47-delegation-of-control)) are **runbook drills**. The nightly audit sees the deleted-and-restored objects and the resets in AD, and it is told to label them as planted, not as an incident.

## 6.3 Authoritative restore from backup

Use this when the Recycle Bin cannot help: an object was **changed** rather than deleted, or the deletion predates the Recycle Bin. The drill below deletes the Service OU, because the result is easy to see. The DSRM and ntdsutil steps are identical for a modification.

**1. Take a fresh backup, then do the damage.** The backup has to contain the OU, so it comes first:

```powershell {title="dc01"}
wbadmin start backup -backupTarget:E: -allCritical -systemState -quiet
wbadmin get versions
Get-ADGroupMember -Identity "GG-Service-Users" | Select-Object SamAccountName
$svc = "OU=Service,OU=Users,OU=Corp,DC=ad,DC=shellcore,DC=net"
Set-ADOrganizationalUnit -Identity $svc -ProtectedFromAccidentalDeletion $false
Remove-ADOrganizationalUnit -Identity $svc -Recursive -Confirm:$false
repadmin /syncall /AdeP
```

Write down the newest **Version identifier** from `wbadmin get versions`, and the two GG-Service-Users members (ewalsh and rpatel). You check that both come back. The `repadmin` line pushes the deletion to dc02, which is the point of the drill: after a normal restore, dc02 would replicate the deletion straight back.

**2. Reboot into Directory Services Restore Mode.**

```bat {title="dc01: reboot into Directory Services Restore Mode"}
bcdedit /set safeboot dsrepair
shutdown /r /t 0
```

Log on as `.\Administrator` with the **DSRM password** from Phase 3. Then, in an elevated command prompt:

```bat {title="dc01 in DSRM"}
wbadmin get versions
wbadmin start systemstaterecovery -version:<version> -quiet
```

If `wbadmin` in DSRM cannot find the catalog on `E:` by itself, name the target and machine explicitly: `wbadmin start systemstaterecovery -version:<version> -backupTarget:E: -machine:DC01 -quiet`.

When it finishes, do **not** restart. A normal restore is non-authoritative: the DC would replicate in from dc02 and the deletion would win again. Mark the subtree authoritative first:

```bat {title="dc01 in DSRM (interactive ntdsutil)"}
md C:\Lab 2>nul & cd /d C:\Lab
ntdsutil
activate instance ntds
authoritative restore
restore subtree "OU=Service,OU=Users,OU=Corp,DC=ad,DC=shellcore,DC=net"
quit
quit
```

`ntdsutil` raises the version numbers of the restored objects so they beat the deletion during replication. It also writes an `.ldf` file of group memberships (back-links) into the current directory, which is why you `cd C:\Lab` first rather than letting it land in System32. Then:

```bat {title="dc01"}
bcdedit /deletevalue safeboot
shutdown /r /t 0
```

**dc01 after the normal reboot (PowerShell), then check dc02 too**

```powershell
Set-Location C:\Lab
Get-ChildItem -Filter "ar_*links*.ldf"
ldifde -i -k -f <ar_...links_ad.shellcore.net.ldf>
repadmin /syncall /AdeP
$svc = "OU=Service,OU=Users,OU=Corp,DC=ad,DC=shellcore,DC=net"
Get-ADUser -Filter * -SearchBase $svc | Select-Object SamAccountName
Get-ADGroupMember -Identity "GG-Service-Users" -Server dc02 | Select-Object SamAccountName
Set-ADOrganizationalUnit -Identity $svc -ProtectedFromAccidentalDeletion $true
```

Use the file name `Get-ChildItem` prints in the `ldifde` line. ewalsh and rpatel must be back in the OU, and the dc02 query must list both as GG-Service-Users members: that proves the back-links replicated. The `Set-Location C:\Lab` matters: the reboot dropped you back in your profile directory, but ntdsutil wrote the back-link `.ldf` into C:\Lab, so ldifde only finds it if you return there first.

## 6.4 Snapshot reverts and USN rollback

This exercise shows why the generation ID from [Section 3.1](/build/phase-3-forest/#31-dc01-first-domain-controller) matters. You snapshot dc02 while it runs, create users on dc01 that replicate to dc02, then revert dc02 so it forgets them. A DC rolled back like that without warning is the textbook cause of **USN rollback**.

**1. Snapshot dc02 while it is running.** First confirm it has a generation ID and note the value:

```bash {title="corsair"}
sudo virsh dumpxml dc02 | grep genid
sudo virsh snapshot-create-as --domain dc02 --name genid-test
```

The first line must print a `<genid>...</genid>` line with a GUID. If it prints nothing, stop and add it (the fallback in [Section 3.1](/build/phase-3-forest/#31-dc01-first-domain-controller)) first.

**2. Create ten test users on dc01 and push them to dc02.** Run as `SHELLCORE\Administrator`:

```powershell {title="dc01 (PowerShell)"}
1..10 | ForEach-Object {
  New-ADUser -Name "genid-test$_" -SamAccountName "genid-test$_" `
    -Path "CN=Users,DC=ad,DC=shellcore,DC=net" -Enabled $false
}
repadmin /syncall dc01 /AdeP
(Get-ADUser -Filter 'Name -like "genid-test*"' -Server dc02 | Measure-Object).Count
```

The last line must print `10`. The accounts are created disabled with no password, so the 14-character password policy does not get in the way.

**3. Revert dc02** to the moment before those users existed, and confirm the generation ID changed:

```bash {title="corsair"}
sudo virsh snapshot-revert --domain dc02 --snapshotname genid-test
sudo virsh dumpxml dc02 | grep genid
```

The GUID must differ from step 1. libvirt generates a new one whenever it re-runs a VM whose XML holds an auto-generated `<genid/>` from a snapshot, and that change is what Windows watches for.

**4. Fix dc02's clock and read the evidence.** The revert also rewound dc02's clock to snapshot time, so resync it first, then look for the two events that prove the safeguard fired:

```powershell {title="dc02 (PowerShell, in virt-viewer)"}
w32tm /resync /rediscover
Get-WinEvent -FilterHashtable @{LogName = "Directory Service"; Id = 2170, 1109} -MaxEvents 10 |
  Format-List TimeCreated, Id, Message
```

Event **2170** reports that the generation ID changed. Event **1109** reports that the DC reset its invocation ID, which is what lets dc01 safely replicate the ten users back instead of treating dc02 as a partner that already has them.

**5. Confirm dc02 recovered.**

```powershell {title="dc02"}
repadmin /syncall dc02 /Ade
(Get-ADUser -Filter 'Name -like "genid-test*"' -Server dc02 | Measure-Object).Count
repadmin /showrepl dc02
```

The count is back to `10` and `repadmin /showrepl` shows every partition succeeding. Without a generation ID, the same revert causes **USN rollback**: event 2095, Netlogon paused, and a DC that has to be forcibly demoted and rebuilt. That is why reverting a single domain controller snapshot is dangerous on hypervisors without VM-Generation ID support.

**6. Clean up** so the exercise does not clutter later phases:

```powershell {title="dc01"}
Get-ADUser -Filter 'Name -like "genid-test*"' | Remove-ADUser -Confirm:$false
repadmin /syncall dc01 /AdeP
```

```bash {title="corsair: only clean-tiered should remain"}
sudo virsh snapshot-delete --domain dc02 --snapshotname genid-test
sudo virsh snapshot-list dc02
```

## 6.5 A dead domain controller

You kill dc01 as if its hardware died, carry the domain on dc02 alone, clean up, and rebuild dc01. Run every domain command here as `SHELLCORE\Administrator`: seizing the Schema and Domain Naming roles needs Enterprise or Schema Admins (the 4.10 note).

**1. Confirm dc02 can carry the domain alone.**

```powershell {title="dc02"}
Get-ADDomainController -Identity DC02 | Select-Object Name, IsGlobalCatalog
Get-Service -Name DNS, DHCPServer | Select-Object Name, Status
Resolve-DnsName -Name _ldap._tcp.dc._msdcs.ad.shellcore.net -Type SRV -Server 127.0.0.1
Get-DhcpServerv4Failover | Select-Object Name, State, PartnerServer
netdom query fsmo
```

Expect `IsGlobalCatalog True`, both services `Running`, SRV records for both DCs, the `dc01-dc02` relationship in state `Normal`, and all five roles on DC01. Fix anything that differs before you continue.

**2. Kill dc01, but keep its clean-tiered snapshot.** dc01's `clean-tiered` snapshot lives inside `dc01.qcow2`, and `undefine` deletes libvirt's record of it. Delete the disk the way a real dead server forces you to, and 6.7 cannot revert the lab. So save the definition and the snapshot record first, then move the disk aside instead of deleting it:

```bash {title="corsair"}
sudo virsh destroy dc01
sudo mkdir --parents /var/lib/libvirt/keep
sudo virsh dumpxml --inactive dc01 | sudo tee /var/lib/libvirt/keep/dc01.xml > /dev/null
sudo virsh snapshot-dumpxml --domain dc01 --snapshotname clean-tiered \
  | sudo tee /var/lib/libvirt/keep/dc01-clean-tiered.xml > /dev/null
sudo virsh undefine dc01 --snapshots-metadata
sudo mv /var/lib/libvirt/images/dc01.qcow2 /var/lib/libvirt/images/dc01-clean-tiered.qcow2
sudo qemu-img snapshot -l /var/lib/libvirt/images/dc01-clean-tiered.qcow2
```

The last line must list `clean-tiered`. `--snapshots-metadata` lets undefine succeed while dc01 still has snapshots; it removes only libvirt's record, not the snapshot data inside the disk. `virsh destroy` is right here: this is the deliberate failure drill the Operations warning allows.

**3. Seize all five roles on dc02.**

```powershell {title="dc02"}
netdom query fsmo
Move-ADDirectoryServerOperationMasterRole -Identity "DC02" `
  -OperationMasterRole SchemaMaster,DomainNamingMaster,PDCEmulator,RIDMaster,InfrastructureMaster `
  -Force
netdom query fsmo
```

Seizing (`-Force`) is for a role holder that will never return. Moving a role from a living DC is a transfer, as in [Section 4.10](/build/phase-4-infrastructure/#410-fsmo-roles). The second `netdom query fsmo` must show DC02 for all five.

**4. Clean up dc01's metadata.** Confirm the server object's DN, then remove it with ntdsutil's one-line form:

```powershell {title="dc02 (PowerShell)"}
$dn = "CN=DC01,CN=Servers,CN=Default-First-Site-Name,CN=Sites,CN=Configuration," +
  "DC=ad,DC=shellcore,DC=net"
Get-ADObject -Identity $dn
ntdsutil "metadata cleanup" "remove selected server $dn" quit quit
```

Click **Yes** in the **Server Remove Confirmation Dialog**. If `Get-ADObject` errors, dc01 sits in another site: run the `-SearchBase` line below on its own to find its real DN, and use that. Then confirm nothing is left:

```powershell {title="dc02: both should return nothing"}
Get-ADComputer -Filter 'Name -eq "DC01"'
Get-ADObject -SearchBase "CN=Sites,CN=Configuration,DC=ad,DC=shellcore,DC=net" `
  -Filter 'Name -eq "DC01"'
```

If either still returns an object, remove it with everything under it:

```powershell {title="dc02 (only if the check found leftovers)"}
Get-ADComputer -Filter 'Name -eq "DC01"' |
  Set-ADObject -ProtectedFromAccidentalDeletion $false -PassThru |
  Remove-ADObject -Recursive -Confirm:$false
Get-ADObject -SearchBase "CN=Sites,CN=Configuration,DC=ad,DC=shellcore,DC=net" `
  -Filter 'Name -eq "DC01"' | Remove-ADObject -Recursive -Confirm:$false
```

**5. Remove dc01's DNS records.** `nltest /dsderegdns` removes the DC locator records. The loop then finds every A, NS, CNAME, SRV and PTR record still naming dc01 or its address. List them first:

```powershell {title="dc02 (PowerShell)"}
$old = "dc01"; $oldIp = "10.10.10.10"
nltest /dsderegdns:"$old.ad.shellcore.net"
$zones = "ad.shellcore.net", "_msdcs.ad.shellcore.net", "10.10.10.in-addr.arpa"
$pattern = "\b$old\b|\b$([regex]::Escape($oldIp))\b"
$stale = foreach ($z in $zones) {
  Get-DnsServerResourceRecord -ZoneName $z |
    Where-Object { ($_.RecordData | Out-String) -match $pattern } |
    Add-Member -NotePropertyName Zone -NotePropertyValue $z -PassThru
}
$stale | Format-Table Zone, HostName, RecordType -AutoSize
```

Read the list before deleting anything. Every entry must point at dc01 or 10.10.10.10: its A record, the `@`, DomainDnsZones and ForestDnsZones A records for 10.10.10.10, NS records naming dc01, its `_msdcs` CNAME and its PTR. Then delete them and check the locator record:

```powershell {title="dc02: only dc02 should be listed"}
$stale | ForEach-Object { $_ | Remove-DnsServerResourceRecord -ZoneName $_.Zone -Force }
Resolve-DnsName -Name _ldap._tcp.dc._msdcs.ad.shellcore.net -Type SRV -Server 127.0.0.1
```

**6. Make dc02 self-sufficient.** Point its DNS client at itself only for now, give it the external NTP source since it is now the PDC (the 3.1 commands), put DHCP failover into partner-down and then remove it, and remove dc01's stale DHCP authorization so the rebuilt dc01 can re-authorize cleanly:

```powershell {title="dc02"}
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 127.0.0.1
w32tm /config /manualpeerlist:"0.us.pool.ntp.org,0x8 1.us.pool.ntp.org,0x8" `
  /syncfromflags:manual /reliable:yes /update
Restart-Service -Name w32time
w32tm /resync /rediscover
w32tm /query /source
Set-DhcpServerv4Failover -Name "dc01-dc02" -PartnerDown
Remove-DhcpServerv4Failover -Name "dc01-dc02" -Force
Remove-DhcpServerInDC -DnsName "dc01.ad.shellcore.net" -IPAddress 10.10.10.10
Get-DhcpServerv4Scope
dcdiag /e /q
```

`Get-DhcpServerv4Scope` must still show the 10.10.20.0 scope: removing the relationship deletes the scope only on the partner, which is the dead dc01. Rerun `dcdiag /e /q` until it comes back clean.

**7. Rebuild dc01 from a fresh clone.** The old disk stays parked as `dc01-clean-tiered.qcow2`, so the new clone gets its own overlay. `--metadata genid_enable=yes` adds the generation ID at creation:

```bash {title="corsair"}
sudo qemu-img create -f qcow2 \
  -b /var/lib/libvirt/images/base-ws2025.qcow2 -F qcow2 \
  /var/lib/libvirt/images/dc01.qcow2
sudo virt-install \
  --name dc01 \
  --memory 4096 \
  --vcpus 2 \
  --cpu host-passthrough \
  --machine q35 \
  --metadata genid_enable=yes \
  --disk path=/var/lib/libvirt/images/dc01.qcow2,format=qcow2,bus=virtio \
  --network network=lab-servers,model=virtio \
  --os-variant win2k25 \
  --graphics spice \
  --video virtio \
  --import \
  --noautoconsole
sudo virsh dumpxml dc01 | grep genid
virt-viewer --reconnect --wait --connect qemu:///system dc01
```

Finish first-run setup and set the local Administrator password, then:

```powershell {title="new dc01"}
Rename-Computer -NewName DC01 -Restart
```

```powershell {title="new dc01 (after the rename reboot)"}
New-NetIPAddress -InterfaceAlias "Ethernet" -IPAddress 10.10.10.10 -PrefixLength 24 `
  -DefaultGateway 10.10.10.1
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 10.10.10.11
Set-TimeZone -Id "Eastern Standard Time"
Install-WindowsFeature -Name AD-Domain-Services -IncludeManagementTools
Install-ADDSDomainController `
  -DomainName "ad.shellcore.net" `
  -InstallDns `
  -Credential (Get-Credential "SHELLCORE\Administrator") `
  -SafeModeAdministratorPassword (Read-Host -AsSecureString "DSRM password")
```

**8. Put everything back where 4.10 left it.** After the promotion reboot, log on to dc01 as `SHELLCORE\Administrator`. dc01 takes back all five roles, the external NTP source and partner-first DNS:

```powershell {title="dc01"}
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 10.10.10.11,127.0.0.1
Add-DnsServerForwarder -IPAddress 10.10.10.1 -PassThru
Move-ADDirectoryServerOperationMasterRole -Identity "DC01" `
  -OperationMasterRole SchemaMaster,DomainNamingMaster,PDCEmulator,RIDMaster,InfrastructureMaster `
  -Confirm:$false
netdom query fsmo
w32tm /config /manualpeerlist:"0.us.pool.ntp.org,0x8 1.us.pool.ntp.org,0x8" `
  /syncfromflags:manual /reliable:yes /update
Restart-Service -Name w32time
w32tm /resync /rediscover
```

```powershell {title="dc02: back to partner-first DNS and domain time"}
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 10.10.10.10,127.0.0.1
w32tm /config /syncfromflags:domhier /reliable:no /update
Restart-Service -Name w32time
w32tm /resync /rediscover
w32tm /query /source
```

Then DHCP. Install and authorize it on dc01, and recreate failover **from dc02**, which owns the scope now, so the relationship copies the scope to dc01:

```powershell {title="dc01"}
Install-WindowsFeature -Name DHCP -IncludeManagementTools
Add-DhcpServerSecurityGroup
Add-DhcpServerInDC -DnsName "dc01.ad.shellcore.net" -IPAddress 10.10.10.10
Restart-Service -Name DHCPServer
```

```powershell {title="dc02"}
Add-DhcpServerv4Failover -Name "dc01-dc02" -PartnerServer "dc01.ad.shellcore.net" `
  -ScopeId 10.10.20.0 -LoadBalancePercent 50 -SharedSecret (Read-Host "Shared secret")
Get-DhcpServerv4Failover
```

```powershell {title="dc01: final check"}
dcdiag /e /q
repadmin /replsummary
Get-DhcpServerv4Scope -ComputerName dc01
```

## 6.6 Full forest recovery (ransomware scenario)

**Scenario:** an attacker held Domain Admin for weeks and every DC is untrustworthy. You must bring back a clean forest from a backup taken before the compromise. Microsoft's **Active Directory Forest Recovery Guide** is the authoritative procedure; this section walks its steps in the lab.

**The lab version:** your 6.1 backup of the original dc01 plays the clean pre-compromise backup. You restore it into a new VM, **dc01r**, on a network with nothing else on it. The real VMs stay shut down and untouched, and 6.7 reverts them afterwards.

> [!WARNING] Warning
> Never start dc01 or dc02 while dc01r is running on lab-servers. The rebuilt dc01 has the same name and address, and both belong to a forest that no longer agrees with the restored one.

**1. Isolate.** Shut down every VM with the [Section 5.6](/build/phase-5-services/#56-remote-admin-check-then-the-clean-tiered-snapshot) stop block (your `shutdown.sh`), then confirm with `sudo virsh list --all`. In a real incident you would also pull the network and preserve evidence (memory and disk images of the compromised DCs) before touching anything.

**2. Pick the backup** and work on a copy, never on the only one. In a real recovery, incident-response findings decide which backup predates the compromise.

```bash {title="corsair"}
ls -l /var/lib/libvirt/backups/
sudo cp --sparse=always /var/lib/libvirt/backups/dc01-backup-<date>.qcow2 \
  /var/lib/libvirt/images/dc01r-backup.qcow2
```

**3. Build the isolated network and the recovery VM.** Like the four lab networks (1.1), `lab-recovery` is a bare bridge with no host address and no route anywhere. The 80 GB blank disk matches the base image, so the restored volumes fit.

```bash {title="corsair"}
printf '<network>\n  <name>lab-recovery</name>\n</network>\n' > /tmp/lab-recovery.xml
sudo virsh net-define /tmp/lab-recovery.xml
sudo virsh net-start lab-recovery
sudo qemu-img create -f qcow2 /var/lib/libvirt/images/dc01r.qcow2 80G
sudo virt-install \
  --name dc01r \
  --memory 4096 \
  --vcpus 2 \
  --cpu host-passthrough \
  --machine q35 \
  --metadata genid_enable=yes \
  --disk path=/var/lib/libvirt/images/dc01r.qcow2,format=qcow2,bus=virtio \
  --disk path=/var/lib/libvirt/images/dc01r-backup.qcow2,format=qcow2,bus=virtio \
  --cdrom /var/lib/libvirt/images/<server2025-eval>.iso \
  --disk path=/usr/share/virtio-win/virtio-win.iso,device=cdrom,bus=sata \
  --network network=lab-recovery,model=virtio \
  --os-variant win2k25 \
  --graphics spice \
  --video virtio \
  --noautoconsole
virt-viewer --reconnect --wait --connect qemu:///system dc01r
```

**4. Boot the recovery environment and load the storage driver.** This time **do** press a key at **Press any key to boot from CD or DVD**. On the setup screens click **Next**, then **Repair my PC** (older media: **Repair your computer**), choose your keyboard layout if asked, then **Troubleshoot > Command Prompt**. WinRE has no VirtIO storage driver, so neither disk is visible yet. Find the virtio-win CD, load the driver, and look at the disks:

```bat {title="dc01r, WinRE Command Prompt"}
for %d in (D E F G H I J) do @if exist %d:\viostor\2k25\amd64\viostor.inf echo virtio-win is %d:
drvload <virtio-letter>:\viostor\2k25\amd64\viostor.inf
diskpart
list disk
list volume
exit
```

`list disk` must now show two disks: the blank 80 GB one and the 60 GB backup disk. `list volume` shows the backup volume with label **Backup**; note its drive letter (called `<B>` below).

**5. Restore the whole server.** Get the version identifier, then run the bare-metal restore. The `^` continues the command onto a second line in cmd:

```bat {title="dc01r, WinRE Command Prompt"}
wbadmin get versions -backupTarget:<B>: -machine:DC01
wbadmin start sysrecovery -version:<MM/DD/YYYY-HH:MM> -backupTarget:<B>: ^
  -machine:DC01 -recreateDisks -quiet
```

`-recreateDisks` partitions and formats the blank disk to match the backup; the disk holding the backup itself is excluded. When it finishes, type `exit`, choose **Continue**, and this time do **not** press a key at the CD prompt, so it boots the restored disk.

**6. First boot: network and the initial-sync gate.** Log on as `SHELLCORE\Administrator` with the password that was current when the backup was taken. The VM is new hardware, so Windows usually brings its NIC up as a new adapter (often **Ethernet 2**) on DHCP, and the static address does not come back. Check first:

```powershell {title="dc01r (PowerShell)"}
Get-NetIPConfiguration
```

If the adapter that is up does not show 10.10.10.10, run the `New-NetIPAddress` line below; otherwise skip that line. Either way, point DNS at itself and set the initial-sync gate:

```powershell {title="dc01r"}
$nic = Get-NetAdapter | Where-Object Status -eq "Up"
New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress 10.10.10.10 -PrefixLength 24 `
  -DefaultGateway 10.10.10.1
Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses 127.0.0.1
New-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\NTDS\Parameters" `
  -Name "Repl Perform Initial Synchronizations" -PropertyType DWord -Value 0 -Force
Restart-Computer
```

The registry value lets a DC that holds operations master roles start serving without first replicating with a partner it will never see again. Microsoft's guide sets it before reconnecting the DC; in production you set it back to `1` once the forest is fully recovered.

**7. Mark SYSVOL authoritative.** After the reboot, set `msDFSR-Options` to `1` on dc01r's SYSVOL subscription, restart DFSR, and confirm:

```powershell {title="dc01r"}
$sub = "CN=SYSVOL Subscription,CN=Domain System Volume,CN=DFSR-LocalSettings," +
  "CN=DC01,OU=Domain Controllers,DC=ad,DC=shellcore,DC=net"
Set-ADObject -Identity $sub -Replace @{"msDFSR-Options" = 1}
Get-ADObject -Identity $sub -Properties "msDFSR-Options" | Select-Object "msDFSR-Options"
Restart-Service -Name DFSR -PassThru
Get-WinEvent -LogName "DFS Replication" | Where-Object Id -eq 4602 | Format-Table -AutoSize -Wrap
net share
```

Expect event **4602** (SYSVOL initialized), and `net share` must list SYSVOL and NETLOGON. If 4602 has not appeared yet, wait a minute and run the `Get-WinEvent` line again.

**8. Roles and the other DC.** All five roles should already be on DC01, since it held them all when the backup was taken:

```powershell {title="dc01r"}
netdom query fsmo
```

If any role shows DC02, seize it with the 6.5 step 3 command, changing `-Identity` to `"DC01"`. Then remove dc02 from the restored forest: the same cleanup as 6.5 steps 4 and 5, with dc02's values:

```powershell {title="dc01r"}
$dn = "CN=DC02,CN=Servers,CN=Default-First-Site-Name,CN=Sites,CN=Configuration," +
  "DC=ad,DC=shellcore,DC=net"
Get-ADObject -Identity $dn
ntdsutil "metadata cleanup" "remove selected server $dn" quit quit
Get-ADComputer -Filter 'Name -eq "DC02"'
```

Click **Yes** in the dialog, use the 6.5 step 4 leftovers block if `Get-ADComputer` still returns DC02, then run the 6.5 step 5 DNS block with its first line changed to `$old = "dc02"; $oldIp = "10.10.10.11"`.

**9. Raise the RID pool by 100,000, then invalidate the current pool.** This makes sure no new object reuses a SID that was issued after the backup:

```powershell {title="dc01r"}
$ridDn = 'CN=RID Manager$,CN=System,DC=ad,DC=shellcore,DC=net'
$before = (Get-ADObject -Identity $ridDn -Properties rIDAvailablePool).rIDAvailablePool
Set-ADObject -Identity $ridDn -Replace @{rIDAvailablePool = $before + 100000}
$after = (Get-ADObject -Identity $ridDn -Properties rIDAvailablePool).rIDAvailablePool
"Next RID before: {0}  after: {1}" -f ($before % 4294967296), ($after % 4294967296)
```

`rIDAvailablePool` packs two numbers into one 64-bit value: the low 32 bits are the next RID to hand out, the high 32 bits the ceiling. Adding 100,000 to the whole value raises only the low part, which is exactly what Microsoft's procedure does with a calculator in ADSI Edit. The last line must show the next RID up by exactly 100,000. Then Microsoft's invalidation snippet:

```powershell {title="dc01r"}
$Domain = New-Object System.DirectoryServices.DirectoryEntry
$DomainSid = $Domain.objectSid
$RootDSE = New-Object System.DirectoryServices.DirectoryEntry("LDAP://RootDSE")
$RootDSE.UsePropertyCache = $false
$RootDSE.Put("invalidateRidPool", $DomainSid.Value)
$RootDSE.SetInfo()
```

The first user, group or computer you create afterwards fails once with an error. Retry it: that first attempt is what requests the new pool.

**10. Reset the DC's computer account password twice.** Enter the Administrator password at each prompt:

```powershell {title="dc01r"}
netdom resetpwd /server:DC01 /userd:SHELLCORE\Administrator /passwordd:*
netdom resetpwd /server:DC01 /userd:SHELLCORE\Administrator /passwordd:*
```

**11. Reset krbtgt twice.** The 4.11 script needs a download, which this isolated network cannot do. Reset the account directly instead: AD replaces whatever password you give with a random one. Check the key version, reset, check it went up by one, then reset again:

**dc01r: run the reset line twice, checking the version after each**

```powershell
Get-ADUser -Identity krbtgt -Properties msDS-KeyVersionNumber, PasswordLastSet |
  Select-Object msDS-KeyVersionNumber, PasswordLastSet
Set-ADAccountPassword -Identity krbtgt -Reset `
  -NewPassword (ConvertTo-SecureString (New-Guid).Guid -AsPlainText -Force)
```

> [!NOTE] Production timing
> Microsoft's forest-recovery krbtgt page calls for a **10-hour wait** between the two resets, so tickets issued under the first new key can expire. In this isolated lab you can run the second reset straight away; keep the wait in the runbook you write for real use.

**12. Reset every admin credential and the DSRM password,** before any additional DC is built. The loop prompts for a new password for each member of the admin groups, the built-in Administrator included:

```powershell {title="dc01r"}
$groups = "Domain Admins", "Enterprise Admins", "Schema Admins", "GG-Tier0-Admins"
$admins = $groups | ForEach-Object { Get-ADGroupMember -Identity $_ -Recursive } |
  Where-Object objectClass -eq "user" | Sort-Object SamAccountName -Unique
$admins | Select-Object SamAccountName
$admins | ForEach-Object {
  Set-ADAccountPassword -Identity $_ -Reset `
    -NewPassword (Read-Host -AsSecureString "New password for $($_.SamAccountName)")
}
ntdsutil "set dsrm password" "reset password on server null" quit quit
```

ntdsutil prompts twice for the new DSRM password. Microsoft also has you replace gMSA passwords (gmsa-sql here); that means a new KDS root key and re-created gMSAs, which is outside this drill.

**13. Validate.**

```powershell {title="dc01r"}
Get-ADDomainController -Identity DC01 | Select-Object Name, IsGlobalCatalog
nltest /dclist:ad.shellcore.net
repadmin /viewlist *
dcdiag /q
```

Expect `IsGlobalCatalog True` (a single-domain forest keeps its global catalog, so there is nothing to remove), DC01 as the only DC in both lists, and a clean `dcdiag`.

**14. Reconnect a client.** Move dc01r onto lab-servers, with the old dc01 and dc02 still off, and bring up the firewall and one workstation:

```bash {title="corsair"}
sudo virsh shutdown dc01r
while sudo virsh domstate dc01r | grep -q running; do sleep 3; done
sudo virt-xml dc01r --edit --network network=lab-servers
sudo virsh start fw01
sudo virsh start dc01r
sudo virsh start ws01
```

Log on to ws01 as a domain user such as pshah. In an elevated PowerShell on ws01 (your Tier 2 admin account), check the machine's trust with the restored domain:

```powershell {title="ws01"}
Test-ComputerSecureChannel -Verbose
```

If it returns `False`, ws01 changed its machine password after the backup was taken. Repair it with `Test-ComputerSecureChannel -Repair -Credential (Get-Credential "SHELLCORE\Administrator")`. In production the next step is new DCs from clean images ([Section 3.4](/build/phase-3-forest/#34-dc02-second-domain-controller)), never the old ones restored. In the lab, stop here: 6.7 puts the original lab back.

**15. Assume breach.** The backup may carry persistence the attacker planted before it was taken. Check the usual places on dc01r:

```powershell {title="dc01r"}
foreach ($g in "Domain Admins", "Enterprise Admins", "Schema Admins", "Administrators") {
  Get-ADGroupMember -Identity $g -Recursive |
    Select-Object @{n = "Group"; e = {$g}}, SamAccountName
}
Get-ADUser -Filter 'adminCount -eq 1' -Properties whenCreated |
  Select-Object SamAccountName, whenCreated
(Get-Acl -Path "AD:CN=AdminSDHolder,CN=System,DC=ad,DC=shellcore,DC=net").Access |
  Select-Object IdentityReference, ActiveDirectoryRights, AccessControlType -Unique
Get-ChildItem -Path C:\Windows\SYSVOL\domain\Policies -Recurse -Filter ScheduledTasks.xml
$tmpl = "CN=Certificate Templates,CN=Public Key Services,CN=Services," +
  "CN=Configuration,DC=ad,DC=shellcore,DC=net"
Get-ADObject -SearchBase $tmpl -Filter * -Properties whenCreated, whenChanged |
  Sort-Object whenChanged -Descending | Select-Object -First 10 Name, whenCreated, whenChanged
```

In order, these cover admin group members, accounts AdminSDHolder protects, who can edit AdminSDHolder itself, GPO scheduled tasks, and recently changed certificate templates. Compare each against what you built. In the lab nothing should surprise you; in a real recovery, anything unexplained is persistence that came back with the backup.

> [!NOTE] Portfolio
> Write this exercise up as a runbook in your own words, with timings from your lab run. "I rehearsed a full AD forest recovery in my lab, here is my runbook" is a very strong interview answer for anyone hiring for infrastructure, security or IR.

## 6.7 Return the lab to clean-tiered

Phase 6 rebuilt dc01, replaced the forest with a restored copy, and changed dc02 and ws01. Put the whole lab back on the `clean-tiered` snapshot from [Section 5.6](/build/phase-5-services/#56-remote-admin-check-then-the-clean-tiered-snapshot) before Phase 7.

> [!IMPORTANT] Updated 2026-12-14
> In a lab built from this updated runbook, `clean-tiered` already includes the 2026-12-14 hardening, because those changes now live in Phases 4 and 5. In the **existing** lab it does not: its `clean-tiered` snapshots were taken before the audit fixes, so reverting to them silently undoes every fix. There, revert to the post-fix `clean-hardened` snapshot instead, once it has been taken (the same commands with `clean-hardened` in place of `clean-tiered`), and revert dc01 and dc02 together as always. See [What's next](/next/). This also undoes the 6.1 backup setup inside dc01. The off-VM copy in `/var/lib/libvirt/backups` stays.

**1. Shut everything down,** the recovery DC included. Run this, then your [Section 5.6](/build/phase-5-services/#56-remote-admin-check-then-the-clean-tiered-snapshot) `shutdown.sh`:

```bash {title="corsair"}
sudo virsh shutdown dc01r
while sudo virsh domstate dc01r | grep -q running; do sleep 3; done
```

Confirm with `sudo virsh list --all` that every VM reads `shut off`.

**2. Delete the recovery VM and its network.**

```bash {title="corsair"}
sudo virsh undefine dc01r
sudo rm /var/lib/libvirt/images/dc01r.qcow2 /var/lib/libvirt/images/dc01r-backup.qcow2
sudo virsh net-destroy lab-recovery
sudo virsh net-undefine lab-recovery
```

**3. Swap the original dc01 back in.** Remove the rebuilt dc01, return the parked disk, and restore its definition and snapshot record from 6.5 step 2:

```bash {title="corsair: dc01 lists clean-tiered again"}
sudo virsh undefine dc01 --snapshots-metadata
sudo rm /var/lib/libvirt/images/dc01.qcow2
sudo mv /var/lib/libvirt/images/dc01-clean-tiered.qcow2 /var/lib/libvirt/images/dc01.qcow2
sudo virsh define /var/lib/libvirt/keep/dc01.xml
sudo virsh snapshot-create --domain dc01 --xmlfile /var/lib/libvirt/keep/dc01-clean-tiered.xml \
  --redefine
sudo virsh snapshot-list dc01
```

**4. Revert all nine VMs.** They are all off, so each revert leaves the VM off:

```bash {title="corsair"}
for vm in fw01 dc01 dc02 ca01 fs01 sql01 lnx01; do
  sudo virsh snapshot-revert --domain "$vm" --snapshotname clean-tiered
done
for vm in ws01 ws02; do
  sudo qemu-img snapshot -a clean-tiered /var/lib/libvirt/images/"$vm".qcow2
done
sudo virsh list --all
```

**5. Start the lab and check it.** Use the Operations start block, then on dc01:

```powershell {title="dc01"}
repadmin /replsummary
dcdiag /e /q
```

Both DCs come back with new generation IDs from the revert and reset their invocation IDs; since they were reverted together, that is expected and harmless. Once both checks are clean, you can delete the parked files with `sudo rm -r /var/lib/libvirt/keep`.

### Checkpoint 6

- [ ] Nightly backup scheduled and a copy exported off the VM
- [ ] Recycle Bin restore done, memberships intact
- [ ] Authoritative restore done in DSRM
- [ ] genid revert test passed (events 2170 and 1109) with no USN rollback
- [ ] dc01 killed, roles seized, metadata and DNS cleaned, dc01 rebuilt
- [ ] Forest restored into dc01r: SYSVOL authoritative (4602), RID pool raised and invalidated
- [ ] krbtgt and DC account reset twice, admin and DSRM passwords reset
- [ ] Lab reverted to clean-tiered (6.7)
- [ ] Forest recovery runbook written
