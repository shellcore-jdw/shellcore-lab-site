---
title: Operations
linkTitle: 'Operations'
description: Start and stop order, snapshots, evaluation licenses and disk usage for the running lab.
weight: 120
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Operations (pages 121–122 of the PDF)
  - title: Lab fixes README (2026-12-14), run order step 0 and step 6
    note: the pre-fix and clean-hardened snapshots
  - title: Microsoft Learn, Virtualized domain controllers (VM-GenerationID and USN rollback)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/introduction-to-active-directory-domain-services-ad-ds-virtualization-level-100
  - title: Microsoft Learn, Slmgr.vbs options (/rearm)
    url: https://learn.microsoft.com/en-us/windows-server/get-started/activation-slmgr-vbs-options
  - title: libvirt, Snapshots
    url: https://libvirt.org/kbase/snapshots.html
  - title: QEMU, qemu-img
    url: https://www.qemu.org/docs/master/tools/qemu-img.html
---

## Start and stop order

The firewall first, DCs next, then member servers, then clients. Shut down in reverse.

```bash {title="corsair: start"}
sudo virsh start fw01
sudo virsh start dc01
sudo virsh start dc02
sudo virsh start ca01
sudo virsh start fs01
sudo virsh start sql01
sudo virsh start lnx01
sudo virsh start audit01
sudo virsh start ws01
sudo virsh start ws02
sudo virsh list --all
```

```bash {title="corsair: stop everything before gaming"}
# 1) non-DC guests first, and WAIT for them to power off, so DNS and the gateway do
#    not vanish from under a Windows VM that is still shutting down
for vm in attacker audit01 lnx01 ws02 ws01 sql01 fs01 ca01; do
  sudo virsh shutdown "$vm"
done
while :; do
  sudo virsh list --name --state-running | grep -vxE 'fw01|dc01|dc02' | grep -q . || break
  sleep 3
done
# 2) then the DCs, gracefully (they host AD, DFSR and DHCP databases), and wait again
for vm in dc02 dc01; do sudo virsh shutdown "$vm"; done
while sudo virsh list --name --state-running | grep -vFx fw01 | grep -q .; do sleep 3; done
# 3) the firewall goes last
sudo virsh list --all
sudo virsh shutdown fw01
```

Keep autostart off for lab VMs on a gaming desktop: `sudo virsh autostart --disable <vm>`.

> [!WARNING] Never hard-kill a DC
> Stop database VMs gracefully. The domain controllers run ESE/JET databases, AD (NTDS), SYSVOL (DFSR) and the DHCP server, and an unclean stop (`virsh destroy` or `virsh reset`) leaves them dirty: DFSR halts SYSVOL with event 2213, and DHCP writes such as reservations fail with error 20013. Always stop dc01, dc02 and any database VM with `sudo virsh shutdown <vm>` and let it finish powering off. Keep `destroy` and `reset` for VMs with no database (fw01, a base image mid-install), a guest that is genuinely wedged, or a deliberate failure drill like [Section 6.5](/build/phase-6-recovery/).

## Snapshots

| VM type | Take | Revert | List / delete |
|---|---|---|---|
| BIOS VMs (fw01, DCs, servers) | `sudo virsh snapshot-create-as <vm> <name>` | `sudo virsh snapshot-revert <vm> <name>` | `sudo virsh snapshot-list <vm>`, `sudo virsh snapshot-delete <vm> <name>` |
| UEFI VMs (ws01, ws02), shut down first | `sudo qemu-img snapshot -c <name> <disk>` | `sudo qemu-img snapshot -a <name> <disk>` | `sudo qemu-img snapshot -l <disk>`, `sudo qemu-img snapshot -d <name> <disk>` |

Here `<disk>` is the clone's path, for example `/var/lib/libvirt/images/ws01.qcow2`. Newer libvirt releases may accept `virsh snapshot-create-as` on UEFI VMs too. If it errors, use the qemu-img route.

> [!IMPORTANT] Rules
> Snapshot and revert both DCs together, ideally shut down, so they agree on the state of the directory. VM-Generation ID makes a single-DC revert survivable, but a matched pair is cleaner. Never modify or delete a base image while clones depend on it: check with `qemu-img info --backing-chain`.

> [!IMPORTANT] Updated 2026-12-14: the snapshot line
> The lab's named snapshots, in order: `clean-tiered` (end of [5.6](/build/phase-5-services/)),
> `clean-audited` (end of [9.6](/build/phase-9-collection-and-agents/)), `pre-fix` (taken on
> 2026-12-14 just before the [audit fixes](/fixes/)) and `clean-hardened` (the new baseline,
> taken once the fixes are verified and the open [firewall](/firewall/) items are done).
> `clean-hardened` is the main line; [Phase 7](/build/phase-7-attack/) branches off `pre-fix`.
> Take a named snapshot of every VM the same way each time: stop the lab with the block above,
> confirm `sudo virsh list --all` shows everything shut off, then:
>
> ```bash
> for vm in fw01 dc01 dc02 ca01 fs01 sql01 lnx01 audit01; do
>   sudo virsh snapshot-create-as --domain "$vm" --name <name> --description "<why>"
> done
> for vm in ws01 ws02; do
>   sudo qemu-img snapshot -c <name> /var/lib/libvirt/images/"$vm".qcow2
> done
> ```

## Evaluation licenses

Check remaining time with `slmgr /dlv` on each Windows VM. When a server eval nears expiry, `slmgr /rearm` and reboot. With golden images, the simplest long-term answer is to rebuild the base with a fresh eval twice a year, which is also good practice.

## Disk usage

```bash {title="corsair"}
sudo du --human-readable --summarize /var/lib/libvirt/images/*
sudo qemu-img info --backing-chain /var/lib/libvirt/images/ws01.qcow2
df --human-readable /var/lib/libvirt/images
```
