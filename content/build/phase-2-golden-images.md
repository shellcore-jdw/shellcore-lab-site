---
title: Phase 2. Golden images
linkTitle: '2. Golden images'
description: Install and patch Windows once, generalize it with Sysprep, lock it read-only, and make every VM a thin clone of it. fw01's GUI setup happens here too.
weight: 40
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 2, sections 2.1–2.3, including fw01's GUI setup (pages 16–25 of the PDF)
  - title: OPNsense documentation, Firewall rules (rule order and first match)
    url: https://docs.opnsense.org/manual/firewall.html
  - title: OPNsense documentation, Aliases
    url: https://docs.opnsense.org/manual/aliases.html
  - title: OPNsense documentation, Interface settings (hardware checksum offload)
    url: https://docs.opnsense.org/manual/interfaces_settings.html
  - title: RFC 1918, Address Allocation for Private Internets
    url: https://www.rfc-editor.org/rfc/rfc1918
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

You install each Windows version once, patch it, generalize it with Sysprep, and then make every VM a
thin copy-on-write clone of it. New servers take a minute to create and start at a few GB on disk. When
a VM breaks badly, you delete its clone and make a new one.

## 2.1 Server 2025 base image

```bash {title="corsair"}
sudo virt-install \
  --name base-ws2025 \
  --memory 4096 \
  --vcpus 4 \
  --cpu host-passthrough \
  --machine q35 \
  --disk path=/var/lib/libvirt/images/base-ws2025.qcow2,size=80,format=qcow2,bus=virtio \
  --cdrom /var/lib/libvirt/images/<server2025-eval>.iso \
  --disk path=/usr/share/virtio-win/virtio-win.iso,device=cdrom,bus=sata \
  --network network=lab-servers,model=virtio \
  --os-variant win2k25 \
  --graphics spice \
  --video virtio \
  --noautoconsole
virt-viewer --reconnect --wait --connect qemu:///system base-ws2025
```

If `win2k25` is not in your osinfo database, use `win2k22`. It only tunes defaults.

> [!WARNING] Watch out
> This BIOS/SeaBIOS base shows **Press any key to boot from CD or DVD** for only a few seconds, and with
> `--noautoconsole` the prompt can time out before the viewer window even opens. Keep the
> `virt-viewer --reconnect --wait` command ready and press a key as soon as the console appears. If you
> miss it and the VM falls through to network boot, run `sudo virsh reset base-ws2025` and try again.

> [!NOTE] The install looks dead (it isn't)
> Partway through, Windows reboots once on its own. virt-install treats that first in-guest reboot as
> the end of its phase 1: it flips the boot order to disk and leaves the domain **powered off**, not
> restarted. This is expected, not a dead install. Run `sudo virsh start base-ws2025` to continue, and
> do **not** press a key at any CD prompt now, so it boots from disk. If setup instead restarts from the
> beginning, the boot order is wrong; fix it with
> `sudo virt-xml base-ws2025 --edit --boot hd,cdrom,menu=on`. The same applies to base-win11 in 2.2.

### During Windows setup

1. Choose **Windows Server 2025 Standard Evaluation (Desktop Experience)**.
2. Choose **Custom: Install Windows only**. The disk list will be empty.
3. Click **Load driver**, browse the virtio CD to `viostor\2k25\amd64` (use `2k22` if your virtio-win
   build has no 2k25 folder), and load the Red Hat VirtIO SCSI driver.
4. The 80 GB disk appears. Install to it.
5. At first login, set the local Administrator password.

### After first login

Open the virtio CD in Explorer and run `virtio-win-guest-tools.exe`. It installs the network driver,
the balloon driver, the QEMU guest agent and the SPICE agent (clipboard and auto-resize). Then give the
base a temporary static IP so it can reach the internet through fw01:

```powershell {title="base-ws2025 (PowerShell as Administrator)"}
Get-NetAdapter
New-NetIPAddress -InterfaceAlias "Ethernet" -IPAddress 10.10.10.250 -PrefixLength 24 `
  -DefaultGateway 10.10.10.1
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 10.10.10.1
Set-TimeZone -Id "Eastern Standard Time"
```

base-ws2025 is the first machine on SERVERS whose browser can reach the firewall, so finish configuring
fw01 now, before you activate and patch. Skipping the checksum-offload reboot at the end makes WAN
traffic through fw01 stall and corrupt during Windows Update. Open `https://10.10.10.1` from this VM
and sign in as root with the password you set in [1.3](/build/phase-1-network/#13-install-opnsense-to-disk-first).

### Interfaces and system settings

1. **Interfaces > [LAN]**: set the description to SERVERS. **Save**, then **Apply changes**.
2. **Interfaces > [OPT1]**: tick **Enable**, description CLIENTS, IPv4 Configuration Type
   **Static IPv4**, address `10.10.20.1/24`. Save and Apply.
3. **Interfaces > [OPT2]**: enable, description ATTACK, static `10.10.99.1/24`. Save and Apply.
4. **Interfaces > [OPT3]**: enable, description MGMT, static `10.10.50.1/24`. Save and Apply.
5. **Services > Unbound DNS > General**: confirm **Enable Unbound** is ticked. The DCs forward to it.
6. **System > Settings > General**: hostname `fw01`, domain `ad.shellcore.net`.

### Create the aliases first

Aliases are named groups you reference in rules: set a value once and reuse it. Under
**Firewall > Aliases > Add**, make these three, then **Apply**:

| Name | Type | Content |
|---|---|---|
| `GUI_Admin_Ports` | Port(s) | 22, 80, 443 |
| `Home_LAN` | Network(s) | `<your home subnet>` (your real home subnet) |
| `RFC1918` | Network(s) | `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16` |

The pattern on each segment below is the same: pass the inter-segment paths that segment genuinely
needs, then **block** `RFC1918` to stop it reaching any other private network (the other lab segments,
your home LAN, and the host bridge `192.168.122.0/24`), then pass the rest to the internet. That is the
firewall policy from [Lab design](/build/design/#firewall-policy) (block the private ranges, above the
WAN allow) turned into rules. `Home_LAN` is a subset of `RFC1918`, kept only because Section 7.x refers
to it by name.

> [!WARNING] Lab drift (2026-12-14)
> fw01 has `GUI_Admin_Ports` and `Home_LAN` but no `RFC1918` alias, so none of the `RFC1918` block rules
> below exist. See the rule-by-rule note after the tables, and [the firewall review](/firewall/).

### Per-interface rules

Rules are read top to bottom and the first match wins, so **order matters**. Add them under
**Firewall > Rules > [interface]** in the order shown, and **Apply changes** after each tab. Two form
defaults trip everyone: **Protocol** starts on **TCP** (set it to **any** unless the Port column is
filled in), and **Source** starts on **any** (set it to the interface's **net**). Leave every other
field at its default.

**CLIENTS** (Firewall > Rules > CLIENTS):

| # | Action | Proto | Source | Destination | Port | Description |
|---|---|---|---|---|---|---|
| 1 | Block | TCP | CLIENTS net | This Firewall | `GUI_Admin_Ports` | No GUI to fw01 |
| 2 | Pass | any | CLIENTS net | SERVERS net | * | To servers (AD, DNS, DHCP) |
| 3 | Block | any | CLIENTS net | `RFC1918` | * | No other private nets |
| 4 | Pass | any | CLIENTS net | any | * | Internet only |

**ATTACK** (Firewall > Rules > ATTACK):

| # | Action | Proto | Source | Destination | Port | Description |
|---|---|---|---|---|---|---|
| 1 | Block | TCP | ATTACK net | This Firewall | `GUI_Admin_Ports` | No GUI to fw01 |
| 2 | Pass | any | ATTACK net | SERVERS net | * | To servers |
| 3 | Pass | any | ATTACK net | CLIENTS net | * | To clients |
| 4 | Block | any | ATTACK net | any | * | No lab egress |

> [!NOTE] The attacker's two NICs
> Rule 4's catch-all block already covers your home LAN, so ATTACK needs no separate Home_LAN rule. It
> also does not stop the attack box from downloading tools: the Debian box built in Section 7.1 has a
> **second, NAT NIC** carrying the internet and the HTB VPN that bypasses fw01, while the lab NIC fw01
> governs has no default route. So this block only stops lab traffic from escaping; tool installs ride
> the other NIC.

**MGMT** (Firewall > Rules > MGMT):

| # | Action | Proto | Source | Destination | Port | Description |
|---|---|---|---|---|---|---|
| 1 | Block | TCP | MGMT net | This Firewall | `GUI_Admin_Ports` | No GUI to fw01 |
| 2 | Pass | TCP | MGMT net | `192.168.122.1` | 11434 | Host Ollama |
| 3 | Pass | any | MGMT net | SERVERS net | * | To servers |
| 4 | Pass | any | MGMT net | CLIENTS net | * | To clients |
| 5 | Block | any | MGMT net | `RFC1918` | * | No other private nets |
| 6 | Pass | any | MGMT net | any | * | Cloud LLMs (internet) |

**SERVERS** (Firewall > Rules > LAN) is the management segment, so it keeps the anti-lockout rules and
gets **no** GUI block. It still should not reach your home LAN or the host bridge, and servers never
need to **start** a connection into MGMT or ATTACK (audit01 pulls from them, and its replies ride the
existing state). Add two rules above the default allow:

| # | Action | Proto | Source | Destination | Port | Description |
|---|---|---|---|---|---|---|
| 1 | Pass | any | SERVERS net | CLIENTS net | * | Remote admin to workstations |
| 2 | Block | any | SERVERS net | `RFC1918` | * | No home LAN, host bridge, MGMT, ATTACK |
| - | (default) | any | LAN net | any | * | Allow LAN to any, now internet only (keep) |

> [!NOTE] Why the GUI block goes on top
> On CLIENTS, ATTACK and MGMT the GUI block (rule 1) must sit **above** the pass to SERVERS net. The
> firewall's own LAN address 10.10.10.1 lives inside the 10.10.10.0/24 SERVERS net, so a pass to
> SERVERS net would otherwise hand those segments the GUI too. Blocking only GUI_Admin_Ports to
> **This Firewall**, rather than the whole host, leaves ping and DNS to the gateway working.

> [!WARNING] Lab drift (2026-12-14)
> fw01's configuration backup shows these differences from the tables above. ATTACK matches exactly.
> - **CLIENTS:** GUI block, then **Block → `Home_LAN`**, then pass to SERVERS, then pass to any. There is
>   no `RFC1918` block, so CLIENTS can reach MGMT (audit01) and the host bridge.
> - **MGMT:** the Ollama pass sits above the GUI block (harmless), then **Block → `Home_LAN`**, then passes
>   to SERVERS, CLIENTS and any. No `RFC1918` block.
> - **SERVERS:** **Block → `Home_LAN`**, then the default allow. There's no explicit pass to CLIENTS
>   (the default allow covers it today) and no `RFC1918` block, so servers can open connections into
>   MGMT and the host bridge.
>
> When you add the `RFC1918` blocks, add SERVERS rule 1 too, or remote admin from dc01 to the
> workstations stops. Logging is off on every rule. Details and the exact fix are in
> [the firewall review](/firewall/).

### One more setting, then snapshot fw01

**Interfaces > Settings** (the menu itself, not a specific interface): tick **Disable hardware checksum
offload**, Save, and then **reboot fw01**. The setting does nothing until that reboot, and skipping it
fails silently: VirtIO offload keeps corrupting checksums and dropping the packets fw01 forwards between
segments, so clients get no DHCP lease and WAN traffic stalls while every status light stays green.

> [!WARNING] Lab drift (2026-12-14, unconfirmed)
> fw01's configuration backup stores this box as unticked (`disablechecksumoffloading` is 0 under the
> interface settings), while segmentation and large-receive offload are disabled. Traffic through fw01
> works today, so check **Interfaces > Settings** in the GUI before changing anything.

fw01 is now fully configured. Snapshot it, then continue with base-ws2025:

```bash {title="corsair"}
sudo virsh snapshot-create-as fw01 phase1-base
```

> [!NOTE] Deferred
> The DHCP relay is the one piece of firewall config you cannot do yet, since it needs dc01's DHCP role.
> It waits until [Section 3.4](/build/phase-3-forest/).

With fw01 configured and rebooted, confirm base-ws2025 still reaches the internet before the heavy
traffic of activation and updates:

```powershell {title="base-ws2025"}
Test-NetConnection -ComputerName www.microsoft.com -Port 443
```

Two separate jobs here, often confused: **activation** and **updates**. `slmgr` only does activation,
never patching.

```text {title="base-ws2025"}
slmgr /ato
slmgr /dlv
```

`slmgr /ato` activates the evaluation online through the fw01 NAT path; `slmgr /dlv` shows the expiry
and the remaining rearm count. Neither installs a single update.

For patching, pick **one** method and stay on it, so the two update views do not disagree about what is
installed:

```text {title="base-ws2025"}
sconfig
```

In `sconfig`, choose **6) Install Updates**, then **All quality updates**, and let it finish. Or do all
of it from **Settings > Windows Update** instead, but not both: after a `sconfig` run the Settings page
can show a stale **last checked** time and relist KBs that are already installed. The loop is the same
either way: check for updates, install everything, reboot, and repeat until a fresh check comes back
clean. Click **Check for updates** yourself at the start of each round so the list reflects what
actually installed, not a cached result.

### Optional quality-of-life settings, baked into every clone

```powershell {title="base-ws2025"}
Set-ItemProperty -Path "HKLM:\System\CurrentControlSet\Control\Terminal Server" `
  -Name fDenyTSConnections -Value 0
Enable-NetFirewallRule -DisplayGroup "Remote Desktop"
Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\ServerManager" `
  -Name DoNotOpenServerManagerAtLogon -Value 1
powercfg /setactive SCHEME_MIN
```

### Settle and verify before you Sysprep

Sysprep is a one-way door, and every clone inherits whatever state the base is in, so get the base
clean and quiet first. Do all of this while it is still booted. After Sysprep you cannot boot it again
to fix anything (see Lock the base).

- Let Windows Update fully settle: run the update loop until a fresh check is clean, then reboot once
  more and give it a few minutes. A half-applied servicing operation is the usual cause both of a
  Sysprep that fails validation and of the app-launch failures below.
- Confirm the component store is healthy, and repair it if not:

```text {title="base-ws2025 (elevated)"}
DISM /Online /Cleanup-Image /ScanHealth
DISM /Online /Cleanup-Image /RestoreHealth
sfc /scannow
```

- Check for per-user Store apps that block generalize with `Get-AppxPackage -AllUsers`. A Store app
  updated for one user but not provisioned for all users is the most common Sysprep stopper on
  Windows 11 (see 2.2).
- Disable reserved storage so a servicing operation is not holding it when Sysprep runs, then reboot:

```text {title="base-ws2025 (elevated), then reboot"}
DISM /Online /Set-ReservedStorageState /State:Disabled
DISM /Online /Get-ReservedStorageState
```

> [!NOTE] Known failure: apps won't launch
> If an app will not launch after a round of updates, for example Windows Terminal or even
> `powershell.exe` failing with **0xD000003A, object path not found**, and the Sysprep log mentions file
> operations pending, the servicing stack has not settled. Reboot until it has. You can still get an
> elevated shell with **Win+R** and typing `powershell` when Terminal's own profile is broken, then run
> the DISM RestoreHealth and `sfc /scannow` above. Do not Sysprep until apps launch cleanly.

### Generalize

Put the NIC back on DHCP first, so no clone inherits 10.10.10.250:

```powershell {title="base-ws2025"}
Remove-NetIPAddress -InterfaceAlias "Ethernet" -Confirm:$false
Remove-NetRoute -InterfaceAlias "Ethernet" -DestinationPrefix "0.0.0.0/0" -Confirm:$false
Set-NetIPInterface -InterfaceAlias "Ethernet" -Dhcp Enabled
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ResetServerAddresses
C:\Windows\System32\Sysprep\sysprep.exe /generalize /oobe /shutdown
```

Sysprep gives every clone a new machine SID and runs first-boot setup on it. Cloning without Sysprep is
unsupported and gives you duplicate SIDs, which break domain membership in confusing ways. If Sysprep
stops with **0x800F0975, audit mode cannot be turned on if reserved storage is in use**, a servicing
operation grabbed reserved storage again: re-run the `Set-ReservedStorageState /State:Disabled` step
above, reboot, and try once more. A failed Sysprep leaves nothing to undo, so just fix the cause and
rerun it.

> [!NOTE] Strip stray drive letters first
> If base-ws2025 has any partition lettered besides C: (a fresh Server 2025 disk often carries an empty
> ~900 MB partition lettered D:), strip that drive letter before you Sysprep with
> `Remove-PartitionAccessPath` (the command is in [Section 5.2](/build/phase-5-services/)). Otherwise
> every clone inherits it, and the Phase 5 data-disk steps collide on D:.

### Lock the base

> [!CAUTION] Warning: never boot base-ws2025 again after Sysprep
> `sysprep /generalize /shutdown` leaves it generalized and shut down, and generalizing is not
> reversible. Booting it even once runs the specialize pass, stamps the base with a machine SID, and
> turns it back into an ordinary installed PC instead of a template. Clone it after that and every clone
> shares that one identity, which is the exact duplicate-SID mess Sysprep exists to prevent. The base
> stays off from here until your clones are made. This is why the health checks happen **before**
> Sysprep: afterwards there is no safe way to boot in and fix anything.

```bash {title="corsair"}
sudo virsh domblklist base-ws2025 --details
sudo virsh undefine base-ws2025
sudo chmod a-w /var/lib/libvirt/images/base-ws2025.qcow2
sudo ls -l /var/lib/libvirt/images/base-ws2025.qcow2
```

`virsh undefine` removes the VM definition but keeps the disk, and `chmod a-w` makes the disk read-only
so nothing can change it. Clones are copy-on-write overlays on this file, so a damaged or un-generalized
base propagates into every clone: that is why you verify it clean (the DISM and sfc gate above) and
confirm Sysprep succeeded before locking it. If `sfc` cannot repair the base, rebuild it from the ISO
rather than cloning the damage. The base disk must never change again; if you ever need a newer one,
build `base-ws2025-v2` and point new clones at that.

Sysprep has two separate limits, often confused: the `/generalize` **execution** cap is about 1001
runs, which no lab approaches, but each generalize also consumes a **licensing rearm** unless the answer
file sets `<SkipRearm>1</SkipRearm>`. A retail or volume image has plenty of rearms, but an
**Evaluation** edition has a hard rearm cap (around 6 on Windows Server Eval, 1 on Windows 11 Eval). A
one-time base capture never hits it, but repeatedly re-generalizing an Eval template can hit a
licensing wall long before 1001, so keep base captures to one.

## 2.2 Windows 11 base image

Windows 11 requires UEFI with Secure Boot and a TPM 2.0. libvirt provides both: OVMF firmware with
Microsoft keys enrolled, and a software TPM from `swtpm`.

```bash {title="corsair"}
sudo virt-install \
  --name base-win11 \
  --memory 8192 \
  --vcpus 4 \
  --cpu host-passthrough \
  --machine q35 \
  --boot uefi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=yes,\
firmware.feature1.name=enrolled-keys,firmware.feature1.enabled=yes \
  --tpm backend.type=emulator,backend.version=2.0,model=tpm-crb \
  --disk path=/var/lib/libvirt/images/base-win11.qcow2,size=80,format=qcow2,bus=virtio \
  --cdrom /var/lib/libvirt/images/<win11-enterprise-eval>.iso \
  --disk path=/usr/share/virtio-win/virtio-win.iso,device=cdrom,bus=sata \
  --network network=lab-clients,model=virtio \
  --os-variant win11 \
  --graphics spice \
  --video virtio \
  --noautoconsole
virt-viewer --reconnect --wait --connect qemu:///system base-win11
```

> [!WARNING] Watch out
> Under UEFI, Windows media shows **Press any key to boot from CD or DVD** for only a few seconds. Have
> the viewer open and press a key. If you miss it, the firmware falls through to network boot. Run
> `sudo virsh reset base-win11` and try again.

1. Load the disk driver from `viostor\w11\amd64` on the virtio CD, as with the server.
2. Do **not** load the network driver during setup. With no network, OOBE lets you create a local
   account. On Enterprise you can also use **Sign-in options > Domain join instead**.
3. Create a local admin account named `labadmin` (exact name; LAPS targets it in Phase 4).
4. After login, run `virtio-win-guest-tools.exe` from the virtio CD.
5. Make sure `labadmin` requires a password, so every clone inherits the flag. In an elevated prompt:

```text {title="base-win11 (elevated)"}
net user labadmin /passwordreq:yes
net user labadmin
```

The second command must show **Password required: Yes**.

> [!IMPORTANT] Updated 2026-12-14
> Step 5 is new. On audit day `labadmin` on both workstations carried the "password not required" flag,
> which lets an empty password be set on a local admin account even though LAPS normally manages it.
> `tier2.ps1` set the flag on ws01 and ws02 ([finding 7](/findings/)); setting it in the base keeps
> future clones right.

Give it temporary internet access, then patch. CLIENTS has no DHCP yet, so use a static address:

```powershell {title="base-win11 (PowerShell as Administrator)"}
New-NetIPAddress -InterfaceAlias "Ethernet" -IPAddress 10.10.20.250 -PrefixLength 24 `
  -DefaultGateway 10.10.20.1
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 10.10.20.1
Set-TimeZone -Id "Eastern Standard Time"
Test-NetConnection -ComputerName www.microsoft.com -Port 443
```

Run Windows Update from Settings until it is clean. Then check disk encryption before you generalize:

```text {title="base-win11"}
manage-bde -status C:
manage-bde -off C:
```

> [!WARNING] Watch out
> Recent Windows 11 builds can switch on device encryption automatically during setup. The key is sealed
> to this VM's virtual TPM. Every clone gets a different TPM, so an encrypted base makes every clone boot
> into a BitLocker recovery screen. If `manage-bde -status` shows anything other than Fully Decrypted,
> run `manage-bde -off C:` and wait until it reports Fully Decrypted before running Sysprep.

Run the same **settle and verify** gate from 2.1 before generalizing this image: finish the update loop
and reboot, `DISM /ScanHealth` plus `DISM /RestoreHealth` and `sfc /scannow` clean, no per-user Store
apps outstanding (`Get-AppxPackage -AllUsers`), and reserved storage disabled. Then put the NIC back on
DHCP and Sysprep. As with the server, **do not boot base-win11 again after Sysprep**.

```powershell {title="base-win11"}
Remove-NetIPAddress -InterfaceAlias "Ethernet" -Confirm:$false
Remove-NetRoute -InterfaceAlias "Ethernet" -DestinationPrefix "0.0.0.0/0" -Confirm:$false
Set-NetIPInterface -InterfaceAlias "Ethernet" -Dhcp Enabled
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ResetServerAddresses
C:\Windows\System32\Sysprep\sysprep.exe /generalize /oobe /shutdown
```

If Sysprep fails on Windows 11, the reason is in
`C:\Windows\System32\Sysprep\Panther\setupact.log`. The usual cause is a Store app that updated for one
user but is not provisioned for all users. The log names the package. Remove it for that user with
`Get-AppxPackage -Name <package> | Remove-AppxPackage` and run Sysprep again.

```bash {title="corsair"}
sudo virsh undefine base-win11 --nvram
sudo chmod a-w /var/lib/libvirt/images/base-win11.qcow2
```

## 2.3 Making clones

Every lab VM from here on is a **clone**: a small overlay disk that records only its own changes on top
of a read-only base. You do not build any lab VM in this section. Phases 3 and 5 give the exact commands
for each VM at the point you build it. This section shows the pattern and proves it once with a
throwaway clone, test01, which you delete at the end.

A clone takes two commands. `qemu-img create -b` makes the overlay on top of the base, and
`virt-install --import` defines a VM around that disk and boots it, skipping any installer. A Windows 11
clone also needs its own UEFI NVRAM and TPM, so it adds the `--boot` and `--tpm` lines from 2.2
([Section 3.5](/build/phase-3-forest/) has the full block). A domain controller adds
`--metadata genid_enable=yes` ([Section 3.1](/build/phase-3-forest/) explains it).

```bash {title="corsair: throwaway test clone"}
sudo qemu-img create -f qcow2 \
  -b /var/lib/libvirt/images/base-ws2025.qcow2 -F qcow2 \
  /var/lib/libvirt/images/test01.qcow2
sudo virt-install \
  --name test01 \
  --memory 4096 \
  --vcpus 2 \
  --cpu host-passthrough \
  --machine q35 \
  --disk path=/var/lib/libvirt/images/test01.qcow2,format=qcow2,bus=virtio \
  --network network=lab-servers,model=virtio \
  --os-variant win2k25 \
  --graphics spice \
  --video virtio \
  --import \
  --noautoconsole
sudo qemu-img info --backing-chain /var/lib/libvirt/images/test01.qcow2
virt-viewer --reconnect --wait --connect qemu:///system test01
```

`qemu-img info` must list `base-ws2025.qcow2` as the backing file. The viewer must show Windows running
its first-boot setup and stopping at the region or license screen. That is the clone working. Do not
finish setup. Delete test01:

```bash {title="corsair"}
sudo virsh destroy test01
sudo virsh undefine test01
sudo rm /var/lib/libvirt/images/test01.qcow2
```

`virsh destroy` is fine here because test01 holds nothing. The base is untouched: a clone only ever
writes to its own overlay.

### Checkpoint 2

- [ ] base-ws2025.qcow2 and base-win11.qcow2 exist and are read-only
- [ ] Both bases passed DISM/sfc clean and were fully patched before Sysprep
- [ ] Neither base was powered on after Sysprep /generalize /shutdown
- [ ] base-win11 was fully decrypted before Sysprep
- [ ] labadmin in base-win11 shows Password required: Yes
- [ ] test01 booted to first-run setup, and was then deleted
