---
title: Phase 6. Resilience and recovery
description: Backups, three kinds of restore, a reverted DC that survives thanks to its VM-Generation ID, a dead DC replaced, and a full forest recovery from a pre-compromise backup.
weight: 80
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 6, sections 6.1–6.7, Checkpoint 6, and the Operations snapshot rules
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

Most people who run Active Directory have never restored it. This phase breaks the domain on
purpose, in increasingly serious ways, and brings it back each time:

| Exercise | What breaks | The tool that fixes it |
|---|---|---|
| 6.2 Recycle Bin | An OU of users deleted | `Restore-ADObject`, live, nothing rebooted |
| 6.3 Authoritative restore | Something the Recycle Bin can't help with | Backup, DSRM, `ntdsutil authoritative restore` |
| 6.4 Snapshot revert | A DC rolled back in time | VM-Generation ID, so the DC protects itself |
| 6.5 Dead DC | dc01's "hardware" dies | Seize roles, metadata cleanup, rebuild |
| 6.6 Forest recovery | Every DC is untrustworthy (ransomware) | Microsoft's forest recovery procedure, from a clean backup |
| 6.7 Return | Everything above | Revert all VMs to `clean-tiered` together |

All of it runs against the `clean-tiered` snapshot from [Phase 5](/build/phase-5-services/), and
6.7 puts the lab back exactly as it was.

## 6.1 Backups

### A system-state backup on its own disk

dc01 gets a 60 GB backup disk, attached live from the host and formatted as `E:`. Then Windows
Server Backup:

```powershell
Install-WindowsFeature -Name Windows-Server-Backup -IncludeManagementTools
wbadmin start backup -backupTarget:E: -allCritical -systemState -quiet
wbadmin enable backup -addtarget:E: -allCritical -systemState -schedule:02:00 -quiet
```

- `-systemState` covers AD, SYSVOL and the registry.
- `-allCritical` covers everything needed for a **bare-metal** restore, which 6.6 needs.

### Two rules about backups

- **A backup older than the tombstone lifetime (180 days by default) can't be restored into a
  live domain.** Deleted objects will already have been purged on every other DC, so the restored
  DC would bring back objects the rest of the forest has forgotten. The runbook shows how to read
  the actual value with `Get-ADObject … -Properties tombstoneLifetime`.
- **A backup disk inside the same VM isn't a backup.** It dies with the VM. So, with dc01 shut
  down, the host copies the backup disk to `/var/lib/libvirt/backups/` with `cp --sparse=always`.
  That off-VM copy is what the forest recovery in 6.6 restores from.

## 6.2 Restore with the AD Recycle Bin

The drill: unprotect `OU=Finance`, delete it with every user inside, look at the deleted objects,
then bring them back.

```powershell
Remove-ADOrganizationalUnit -Identity $fin -Recursive -Confirm:$false
Get-ADObject -Filter 'isDeleted -eq $true' -IncludeDeletedObjects -Properties lastKnownParent
```

**Restore top-down.** The OU has to exist before its children can go back into it:

```powershell
Get-ADObject -Filter 'isDeleted -eq $true -and Name -like "Finance*"' -IncludeDeletedObjects |
  Where-Object ObjectClass -eq "organizationalUnit" | Restore-ADObject
Get-ADObject -Filter "lastKnownParent -eq '$fin'" -IncludeDeletedObjects | Restore-ADObject
```

Then check that `GG-Finance-Users` has its members back, and re-protect the OU.

**Why the Recycle Bin matters:** group memberships come back too. The old way, before the Recycle
Bin ("tombstone reanimation"), restored a stripped-down object and lost them.

> [!NOTE]
> These restores are **runbook drills**. The audit later saw the deleted-and-restored objects and
> password resets in AD, and it labels them as planted, not as an incident.

## 6.3 Authoritative restore from backup

The Recycle Bin only helps with *deletions* made after it was enabled. If an object was
*changed* badly, or deleted before the Recycle Bin existed, you need the backup. And a normal
restore isn't enough.

### Why "authoritative"

A **non-authoritative** restore puts a DC's database back to the backup and then lets it catch up
from its partners. dc02 still has the deletion, so it replicates the deletion straight back and the
restore achieves nothing. An **authoritative** restore raises the version numbers of the chosen
objects, so *they* win against the deletion when replication resumes.

### The drill

1. **Back up first, then do the damage.** Take a fresh backup, note the members of
   `GG-Service-Users` (two users), delete `OU=Service`, and push the deletion to dc02 with
   `repadmin /syncall /AdeP`. That push is the point: it creates the conflict the restore must win.
2. **Reboot into Directory Services Restore Mode** (DSRM): `bcdedit /set safeboot dsrepair`.
   Log on as `.\Administrator` with the **DSRM password** set when dc01 was promoted. It's a
   separate local password that only exists for this moment.
3. **Restore system state, and don't reboot yet:**
   `wbadmin start systemstaterecovery -version:<version> -quiet`
4. **Mark the subtree authoritative** in `ntdsutil`:

   ```text
   activate instance ntds
   authoritative restore
   restore subtree "OU=Service,OU=Users,OU=Corp,DC=ad,DC=shellcore,DC=net"
   ```

5. **Clear safe boot, reboot normally, and replay the back-links.** `ntdsutil` also writes an
   `.ldf` file of **group memberships** into the current directory. Memberships are stored on the
   *group*, which wasn't part of the restored subtree, so they need importing separately with
   `ldifde -i -k -f <file>`.

> [!TIP]
> `cd C:\Lab` before running `ntdsutil`, or the `.ldf` lands in System32. After the reboot,
> `Set-Location C:\Lab` again before `ldifde`, or it won't find the file.

**The proof:** both users are back in the OU, *and* querying dc02 shows them as group members
again. That second check shows the back-links replicated, not just the objects.

## 6.4 Snapshot reverts and USN rollback

This is the exercise that explains a rule I follow everywhere in this lab: **domain controllers
are always snapshotted and reverted together.**

### What USN rollback is

Every change a DC makes gets an **Update Sequence Number** (USN), a counter that only goes up. Its
replication partners remember "I've seen dc02's changes up to USN *N*" (keyed by dc02's
**invocation ID**, the identity of that copy of the database).

Now revert dc02 to an old snapshot:
1. dc02's USN counter goes back to an older value.
2. dc02 starts making *new* changes, reusing USNs its partners believe they've already received.
3. The partners skip those changes. They're never replicated, and nothing reports an error.

Microsoft's troubleshooting article puts it bluntly: monitoring tools such as `repadmin` don't
report any replication errors. The DC eventually logs **event 2095**, pauses Netlogon, and has to
be forcibly demoted and rebuilt. Silent divergence like this is the worst kind of AD failure.

### What VM-Generation ID does

Modern hypervisors expose a **VM-Generation ID** to the guest, and change it whenever the VM
re-runs something it has already run: a snapshot revert, a restore from backup, a clone. The DC
stores the value in its database. At boot it compares the two, and if they differ it does what it
would after a proper backup restore:
- **resets its invocation ID**, becoming a "new" replica that partners will replicate to properly,
- and **discards its RID pool**, so it can't hand out security identifiers that were already used.

libvirt supports this through the `<genid>` element. Every DC in the lab is created with
`virt-install --metadata genid_enable=yes`, from [Phase 3](/build/phase-3-forest/) onwards.

### The drill

1. **Snapshot dc02 while it's running** (`genid-test`), and note its `<genid>` GUID.
2. **Create ten users on dc01** and force replication. dc02 counts 10.
3. **Revert dc02** to `genid-test`. Its GUID must now be **different**. libvirt generates a new one
   when it re-runs a snapshot of a VM with an auto-generated genid.
4. **Fix dc02's clock first** (the revert rewound it), then read the Directory Service log:
   - **Event 2170:** the generation ID changed.
   - **Event 1109:** the invocation ID was reset.
5. **Replicate.** dc02's count goes back to 10, and `repadmin /showrepl` is clean. dc01 re-sent the
   ten users because dc02 now presents a new invocation ID.

Without the generation ID, the same five minutes produce event 2095 and a DC to rebuild.

> [!IMPORTANT]
> **Why both DCs are still reverted together.** VM-Generation ID makes a *single*-DC revert
> survivable. It doesn't make it a good idea. Reverting one DC still throws away its recent
> changes and forces it to re-replicate. Reverting both together, ideally shut down, means they
> agree on the state of the directory from the first boot. That's the runbook's Operations rule,
> and it's why the fix work on this site started with a snapshot of *every* server.

## 6.5 A dead domain controller

The drill: dc01, holder of all five FSMO roles, dies outright. dc02 carries the domain alone,
dc01's remains are cleaned out of AD, and a new dc01 is built.

### Before killing it, preserve the way back

dc01's `clean-tiered` snapshot lives *inside* `dc01.qcow2`, and `virsh undefine` deletes libvirt's
record of it. So before the "hardware failure", the runbook:
1. Saves the VM definition and the snapshot's XML to `/var/lib/libvirt/keep/`.
2. Runs `virsh undefine --snapshots-metadata`, which removes only libvirt's record, not the
   snapshot data.
3. Parks the disk under a new name.

Only then does `virsh destroy` pull the plug. It's the one place the runbook allows
`destroy` on a DC, because a power cut is the point of the drill.

### Carry the domain on dc02

**Pre-check that dc02 can stand alone:**
- it's a global catalog,
- DNS and DHCP are running,
- the SRV records list both DCs,
- DHCP failover is in state Normal.

**Seize all five roles:**

```powershell
Move-ADDirectoryServerOperationMasterRole -Identity "DC02" `
  -OperationMasterRole SchemaMaster,DomainNamingMaster,PDCEmulator,RIDMaster,InfrastructureMaster -Force
```

Moving a role from a *living* DC is a **transfer**. `-Force` makes it a **seizure**, only for a
holder that will never come back. Microsoft's guidance is explicit about the RID master in
particular: seize it only when you're sure the old one can't be brought back into service.

**Metadata cleanup.** A DC that never demoted leaves its server object, computer account and NTDS
settings behind. `ntdsutil "metadata cleanup" "remove selected server <DN>"` removes them. Then
check that nothing named DC01 is left under Sites or Domain Controllers.

**DNS cleanup.** Run `nltest /dsderegdns` for the locator records, then a loop that finds every A,
NS, CNAME, SRV and PTR record still naming dc01 or 10.10.10.10. The runbook **lists them first and
deletes second**, because DNS is the one place a careless regex takes out a live record.

**Make dc02 self-sufficient:**
1. Point its DNS at itself.
2. It's now the PDC emulator, so it becomes the forest's time source, syncing to external NTP.
3. Put DHCP failover into *partner down*, then remove the relationship.
4. Remove dc01's stale DHCP authorization so the new dc01 can authorize cleanly.
5. Repeat `dcdiag /e /q` until it's clean.

### Rebuild dc01

The new dc01 is a fresh clone with a generation ID, the same name and address, promoted with
`Install-ADDSDomainController`. The DSRM password is prompted for, never written down. Then
everything goes back where [Phase 4](/build/phase-4-infrastructure/) left it:
- the five roles return to dc01 (a *transfer* this time, since dc02 is alive),
- dc01 becomes the external time source again, and dc02 goes back to domain time,
- DHCP is reinstalled and authorized on dc01, and failover is re-created from dc02, which now owns
  the scope and copies it back.

## 6.6 Full forest recovery (the ransomware scenario)

**Scenario:** an attacker held Domain Admin for weeks. Every DC is untrustworthy, so nothing can be
repaired in place. A clean forest has to come back from a backup taken *before* the compromise.
Microsoft's **AD Forest Recovery Guide** is the authoritative procedure, and this section walks
its steps.

In the lab:
- the 6.1 backup of dc01 plays the "clean pre-compromise backup",
- it's restored into a new VM, **dc01r**, on a new isolated network (`lab-recovery`) with nothing
  else on it,
- the real VMs stay off and untouched.

> [!CAUTION]
> Never start dc01 or dc02 while dc01r is on the lab network. It has the same name and address,
> and it belongs to a forest that no longer agrees with theirs.

### The steps, and why each one exists

| # | Step | Why |
|---|---|---|
| 1 | Shut everything down | Isolate. In a real incident you'd also preserve memory and disk images of the compromised DCs as evidence. |
| 2 | Work on a *copy* of the backup | Never risk the only copy. In real life, incident response decides which backup predates the compromise. |
| 3 | New VM with a blank 80 GB disk, the backup disk, the Windows ISO and the virtio driver ISO | A bare-metal restore onto "new hardware" |
| 4 | Boot WinRE, then `drvload` the virtio storage driver | WinRE has no VirtIO driver, so neither disk is visible until it's loaded. A classic KVM gotcha. |
| 5 | `wbadmin start sysrecovery … -recreateDisks` | Partitions the blank disk to match the backup and restores everything |
| 6 | Fix the NIC (it comes up as a *new* adapter on DHCP) and set **`Repl Perform Initial Synchronizations = 0`** | A DC holding FSMO roles normally waits to replicate with a partner before serving. Its partners are never coming back, so the gate is lowered. Set it back to 1 after recovery. |
| 7 | Mark **SYSVOL authoritative** (`msDFSR-Options = 1`), restart DFSR, wait for **event 4602** | Otherwise SYSVOL waits for a partner to sync from, and Group Policy never comes back |
| 8 | Check all five roles are on DC01, seizing if needed. Metadata-clean dc02 and its DNS records. | dc02 is part of the compromised forest and won't be coming back |
| 9 | **Raise the RID pool by 100,000**, then invalidate the current pool | Objects created after the backup used RIDs the restored DC doesn't know about. Jumping ahead makes sure no new object reuses a SID an attacker's object might hold. |
| 10 | Reset dc01's **computer account password twice** | Its old machine password was known to the attacker |
| 11 | Reset **krbtgt twice** | krbtgt signs every Kerberos ticket. Resetting it kills forged ("golden") tickets. Twice, because AD keeps the previous password for continuity. |
| 12 | Reset **every admin password and the DSRM password** before any new DC is built | Any credential that existed during the compromise must be treated as stolen |
| 13 | Validate: global catalog, the only DC in `nltest /dclist`, clean `dcdiag` | |
| 14 | Move dc01r to the lab network with only fw01 and ws01; run `Test-ComputerSecureChannel` | A client whose machine password changed after the backup can't authenticate until it's repaired |
| 15 | **Assume breach** | The backup may carry the attacker's persistence too |

A few details from the runbook worth understanding:

- **The RID arithmetic.** `rIDAvailablePool` packs two numbers into one 64-bit value. The low 32
  bits are the next RID to hand out, and the high 32 bits are the ceiling. Adding 100,000 to the
  whole value raises only the low part. Microsoft's guide does exactly this with a calculator in
  ADSI Edit, and the runbook does it in PowerShell and prints the before and after. The first
  object created afterwards fails once. That failure is what requests the new pool, so retry it.
- **krbtgt timing.** Microsoft's forest-recovery page says to wait **10 hours** between the two
  resets, the default maximum ticket lifetime, so tickets issued under the first new key expire
  first. In an isolated lab I reset straight away. A runbook for real use keeps the wait.
- **What's left out.** Microsoft also has you replace gMSA passwords (`gmsa-sql` here). That means
  a new KDS root key and re-created gMSAs, which is outside this drill.

### Step 15: assume breach

The restored forest is only as clean as the backup. The runbook checks the usual persistence
spots on dc01r:
- members of Domain Admins, Enterprise Admins, Schema Admins and Administrators,
- accounts with `adminCount = 1` and when they were created,
- who can edit **AdminSDHolder**, the template whose permissions get stamped onto every protected
  account,
- `ScheduledTasks.xml` files in SYSVOL policies (a GPO that runs a task everywhere),
- recently changed **certificate templates** (an AD CS backdoor).

Anything unexplained is persistence that came back with the backup.

> [!TIP]
> **In production, the next step is new DCs from clean images, never the old ones restored.** In
> the lab I stop at step 15 and go to 6.7.

## 6.7 Return the lab to clean-tiered

Phase 6 rebuilt dc01, replaced the forest with a restored copy, and changed dc02 and ws01. Putting
it all back:

1. Shut down dc01r and the whole lab.
2. Delete dc01r, its disks and the `lab-recovery` network.
3. **Swap the original dc01 back:**
   - undefine the rebuilt one and delete its disk,
   - move the parked disk back,
   - `virsh define` the saved XML,
   - re-register the snapshot with `snapshot-create --redefine`.

   That's why 6.5 saved them.
4. **Revert all nine VMs to `clean-tiered`**, both DCs included, while everything is off.
5. Start the lab, then run `repadmin /replsummary` and `dcdiag /e /q`.

Both DCs come back with new generation IDs and reset invocation IDs. They were reverted
**together**, so that's expected and harmless: the matched-pair rule from 6.4 in practice. The
off-VM backup copy in `/var/lib/libvirt/backups` stays.

## Checkpoint 6

- A nightly backup is scheduled and a copy exported off the VM.
- Recycle Bin restore done, with memberships intact.
- Authoritative restore done in DSRM, with back-links replicated to dc02.
- The genid revert test passed (events 2170 and 1109) with no USN rollback.
- dc01 killed, roles seized, metadata and DNS cleaned, dc01 rebuilt.
- Forest restored into dc01r: SYSVOL authoritative (4602), RID pool raised and invalidated, krbtgt
  and the DC account reset twice, admin and DSRM passwords reset.
- Lab reverted to `clean-tiered`.
- My own forest recovery runbook written, with timings from the lab run.
