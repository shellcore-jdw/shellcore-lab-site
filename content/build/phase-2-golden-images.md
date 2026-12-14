---
title: Phase 2. Golden images
description: Install and patch Windows once, generalize it with Sysprep, lock it read-only, and make every VM a thin clone of it.
weight: 40
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 2, sections 2.1–2.3
  - title: Microsoft Learn, Sysprep (System Preparation) overview
    url: https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/sysprep--system-preparation--overview
  - title: Microsoft Learn, Sysprep (Generalize) a Windows installation (limits on generalize and SkipRearm)
    url: https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/sysprep--generalize--a-windows-installation
  - title: Microsoft Learn, Sysprep fails after you remove or update Microsoft Store apps
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-client/setup-upgrade-and-drivers/sysprep-fails-remove-or-update-store-apps
  - title: Microsoft Learn, Repair a Windows image (DISM RestoreHealth, sfc)
    url: https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/repair-a-windows-image
  - title: Microsoft Learn, Slmgr.vbs options for volume activation
    url: https://learn.microsoft.com/en-us/windows-server/get-started/activation-slmgr-vbs-options
  - title: Microsoft Learn, BitLocker overview (device encryption)
    url: https://learn.microsoft.com/en-us/windows/security/operating-system-security/data-protection/bitlocker/
  - title: Microsoft Learn, Windows 11 requirements
    url: https://learn.microsoft.com/en-us/windows/whats-new/windows-11-requirements
  - title: QEMU documentation, qemu-img (backing files and backing chains)
    url: https://www.qemu.org/docs/master/tools/qemu-img.html
---

The idea: install each Windows version **once**, patch it fully, generalize it with Sysprep, and
then make every lab VM a thin **copy-on-write clone** of it. A new server takes about a minute to
create and starts at a few GB on disk instead of 30. When a VM breaks badly, I delete its clone
and make a new one.

The cost is that the base image has to be right, because every clone inherits it. Most of this
page is about making sure it is. The phase takes about three hours, mostly Windows Update.

## 2.1 The Server 2025 base image

```bash
sudo virt-install --name base-ws2025 --memory 4096 --vcpus 4 --cpu host-passthrough \
  --machine q35 \
  --disk path=/var/lib/libvirt/images/base-ws2025.qcow2,size=80,format=qcow2,bus=virtio \
  --cdrom /var/lib/libvirt/images/<server2025-eval>.iso \
  --disk path=/usr/share/virtio-win/virtio-win.iso,device=cdrom,bus=sata \
  --network network=lab-servers,model=virtio \
  --os-variant win2k25 --graphics spice --video virtio --noautoconsole
```

Two things that look like failures but aren't:

> [!WARNING]
> **"Press any key to boot from CD"** shows for only a few seconds, and with `--noautoconsole` it
> can time out before the viewer window opens. Have `virt-viewer --reconnect --wait` ready and press
> a key as soon as the console appears. If the VM falls through to network boot, `virsh reset` it
> and try again.

> [!NOTE]
> **The install looks dead halfway through. It isn't.** Windows reboots once by itself during
> setup. `virt-install` treats that first reboot as the end of its install phase: it switches the
> boot order to the disk and leaves the VM **powered off**. Run `virsh start` to continue, and
> don't press a key at the CD prompt this time. If setup starts over from the beginning instead,
> the boot order is wrong; fix it with `virt-xml --edit --boot hd,cdrom`.

During setup: choose **Standard Evaluation (Desktop Experience)** and **Custom install**. The disk
list is empty until **Load driver** points at the virtio CD (`viostor\2k25\amd64`, or `2k22` on
older virtio builds). After first login, `virtio-win-guest-tools.exe` installs the remaining
drivers and agents.

The base then gets a **temporary** static address, 10.10.10.250, using fw01 as gateway and DNS, so
it can reach the internet. It's also the first SERVERS machine with a browser, so this is when
the [fw01 GUI configuration](/build/phase-1-network/#the-rest-of-the-firewall-setup-done-in-phase-2)
happens, including the checksum-offload reboot. Without that reboot, the heavy traffic of
activation and updates stalls and corrupts.

### Activation and updates are two different jobs

```powershell
Test-NetConnection -ComputerName www.microsoft.com -Port 443
slmgr /ato      # activate the evaluation online
slmgr /dlv      # show licence details, including the expiry
```

`slmgr` only activates; it never installs a single update. For patching, pick **one** method
(`sconfig` → Install updates, or Settings → Windows Update) and stick to it. After a `sconfig`
run, the Settings page can show a stale "last checked" time and list KBs that are already
installed. The loop is: check, install everything, reboot, repeat, until a fresh check comes back
clean.

Optional settings baked into every clone: Remote Desktop on, Server Manager not opening at
logon, the High Performance power plan.

### Settle and verify before Sysprep

Sysprep is a **one-way door**, and every clone inherits the base's state. So the base gets cleaned
and checked while it can still be booted:

- **Let Windows Update fully settle.** Finish the loop, reboot once more and wait a few minutes. A
  half-applied servicing operation is the usual cause of a failed Sysprep and of the app failures
  below.
- **Check and repair the component store:**

  ```powershell
  DISM /Online /Cleanup-Image /ScanHealth
  DISM /Online /Cleanup-Image /RestoreHealth
  sfc /scannow
  ```

- **Check for per-user Store apps** with `Get-AppxPackage -AllUsers`. An app updated for one user
  but not provisioned for all users is the classic Sysprep blocker (more in 2.2).
- **Disable reserved storage**, so no servicing operation is holding it when Sysprep runs:
  `DISM /Online /Set-ReservedStorageState /State:Disabled`, then reboot.

> [!CAUTION]
> **Known failure: apps won't launch.** If Windows Terminal, or even `powershell.exe`, fails with
> `0xD000003A` after an update round, and the Sysprep log mentions pending file operations, the
> servicing stack hasn't settled. Reboot until it has. `Win+R` → `powershell` still gives a shell
> when Terminal is broken, so DISM and `sfc` can run. **Don't Sysprep until apps launch cleanly.**

### Generalize

The NIC goes back to DHCP first, so no clone inherits 10.10.10.250. Then:

```powershell
C:\Windows\System32\Sysprep\sysprep.exe /generalize /oobe /shutdown
```

Sysprep removes machine-specific information, including the machine **SID**. Each clone then
runs first-boot setup and gets its own identity. Clones made without Sysprep share one machine
SID, which breaks domain membership in confusing ways.

- If Sysprep stops with `0x800F0975` ("audit mode cannot be turned on if reserved storage is in
  use"), something grabbed reserved storage again. Disable it again, reboot, retry. A failed
  Sysprep leaves nothing to undo.
- **Strip stray drive letters first.** A fresh Server 2025 disk often has an empty ~900 MB
  partition lettered `D:`. If it isn't removed, every clone inherits it, and the Phase 5
  data-disk steps collide on `D:`.

### Lock the base

> [!WARNING]
> **Never boot the base again after Sysprep.** Booting it even once runs the specialize pass,
> stamps it with a machine SID, and turns the template back into an ordinary PC. Every clone made
> after that shares one identity, which is the duplicate-SID mess Sysprep exists to prevent.

```bash
sudo virsh undefine base-ws2025                      # removes the VM, keeps the disk
sudo chmod a-w /var/lib/libvirt/images/base-ws2025.qcow2
```

Making the disk read-only is the enforcement. Clones are overlays on this exact file, so a damaged
base spreads into every clone. That's why the DISM and `sfc` checks come *before* Sysprep. If the
base can't be repaired, rebuild it from the ISO rather than cloning the damage. A newer base
becomes a new file (`base-ws2025-v2`), never an edit to this one.

> [!NOTE]
> **Two different Sysprep limits.** Microsoft documents a cap of 1,001 generalize runs on modern
> Windows, which no lab will reach. Separately, each generalize also uses a licensing **rearm**
> unless the answer file sets `SkipRearm`, and evaluation editions allow very few rearms. One
> base capture never hits that limit, but re-generalizing an evaluation template over and over can.
> So: **one capture per base.**

## 2.2 The Windows 11 base image

Windows 11 requires **UEFI with Secure Boot and TPM 2.0**. libvirt provides both: OVMF firmware
with Microsoft's keys enrolled, and a software TPM from `swtpm`.

```bash
sudo virt-install --name base-win11 --memory 8192 --vcpus 4 --cpu host-passthrough \
  --machine q35 \
  --boot uefi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=yes,firmware.feature1.name=enrolled-keys,firmware.feature1.enabled=yes \
  --tpm backend.type=emulator,backend.version=2.0,model=tpm-crb \
  --disk path=/var/lib/libvirt/images/base-win11.qcow2,size=80,format=qcow2,bus=virtio \
  --cdrom /var/lib/libvirt/images/<win11-enterprise-eval>.iso \
  --disk path=/usr/share/virtio-win/virtio-win.iso,device=cdrom,bus=sata \
  --network network=lab-clients,model=virtio \
  --os-variant win11 --graphics spice --video virtio --noautoconsole
```

What's different from the server:

1. The disk driver comes from `viostor\w11\amd64`.
2. **Don't load the network driver during setup.** With no network, setup allows a local account.
3. Create a local admin named exactly **`labadmin`**. Windows LAPS targets that name in
   [Phase 4](/build/phase-4-policy/).
4. Temporary static address 10.10.20.250, because CLIENTS has no DHCP yet. Then the same patch loop.

> [!WARNING]
> **BitLocker device encryption.** Recent Windows 11 builds can switch on device encryption
> automatically during setup, with the key sealed to *this VM's* virtual TPM. Every clone gets a
> different TPM, so an encrypted base makes **every clone boot into a BitLocker recovery screen**.
> Check before generalizing:
>
> ```powershell
> manage-bde -status C:
> manage-bde -off C:      # if it says anything other than Fully Decrypted, then wait for it
> ```

The same settle-and-verify checks as the server apply, then DHCP, then Sysprep. If Sysprep fails,
the reason is in `C:\Windows\System32\Sysprep\Panther\setupact.log`. On Windows 11 the usual cause
is a Store app that updated for one user but isn't provisioned for all users. Microsoft
documents exactly this. The log names the package; remove it for that user with
`Get-AppxPackage -Name <package> | Remove-AppxPackage` and rerun.

The base is then locked the same way. `virsh undefine --nvram` is needed because a UEFI VM has its
own NVRAM file.

## 2.3 Making clones

Every lab VM from now on is a clone: a small overlay disk that records only its own changes, on
top of a read-only base. A clone is two commands. `qemu-img create -b` makes the overlay, and
`virt-install --import` defines a VM around it and boots it, skipping any installer.

```bash
sudo qemu-img create -f qcow2 \
  -b /var/lib/libvirt/images/base-ws2025.qcow2 -F qcow2 \
  /var/lib/libvirt/images/test01.qcow2
sudo virt-install --name test01 --memory 4096 --vcpus 2 --cpu host-passthrough --machine q35 \
  --disk path=/var/lib/libvirt/images/test01.qcow2,format=qcow2,bus=virtio \
  --network network=lab-servers,model=virtio \
  --os-variant win2k25 --graphics spice --video virtio --import --noautoconsole
sudo qemu-img info --backing-chain /var/lib/libvirt/images/test01.qcow2
```

The pattern is proved once with a throwaway clone, `test01`:

- `qemu-img info --backing-chain` must list `base-ws2025.qcow2` as the backing file.
- The console must show Windows running first-boot setup and stopping at the region or licence
  screen. That's Sysprep's OOBE, and it means the clone works.
- Then delete it: `virsh destroy`, `virsh undefine`, remove the overlay file. The base is
  untouched, because a clone only ever writes to its own overlay.

Variations later: a Windows 11 clone adds its own UEFI NVRAM and TPM, using the `--boot` and `--tpm`
lines from 2.2. A domain controller adds `--metadata genid_enable=yes`, which
[Phase 3](/build/phase-3-forest/) explains.

## Checkpoint 2

- [ ] `base-ws2025.qcow2` and `base-win11.qcow2` exist and are read-only
- [ ] Both bases were fully patched and passed DISM and `sfc` before Sysprep
- [ ] Neither base was powered on after `sysprep /generalize /shutdown`
- [ ] `base-win11` was fully decrypted before Sysprep
- [ ] `test01` booted to first-run setup and was then deleted
