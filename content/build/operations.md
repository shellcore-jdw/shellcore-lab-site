---
title: Operations and reference
description: Day-to-day running of the lab, plus the AD port reference and the troubleshooting table.
weight: 120
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Operations, Appendix A (AD ports) and Appendix C (troubleshooting)
  - title: Microsoft Learn, How to configure a firewall for Active Directory domains and trusts
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/config-firewall-for-ad-domains-and-trusts
  - title: Microsoft Learn, Service overview and network port requirements for Windows
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/service-overview-and-network-port-requirements
  - title: Microsoft Learn, Virtualized domain controllers (VM-GenerationID and USN rollback)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/introduction-to-active-directory-domain-services-ad-ds-virtualization-level-100
  - title: Microsoft Learn, Slmgr.vbs options (/rearm)
    url: https://learn.microsoft.com/en-us/windows-server/get-started/activation-slmgr-vbs-options
  - title: libvirt, Snapshots
    url: https://libvirt.org/kbase/snapshots.html
  - title: QEMU, qemu-img
    url: https://www.qemu.org/docs/master/tools/qemu-img.html
---

The lab lives on a desktop I also use for gaming, so it's started and stopped often. That makes
the boring parts, start order, shutdown order and snapshots, the ones that matter most. Most of
the troubleshooting table below comes from getting them wrong.

## Start and stop order

**Start:** the firewall first, then the DCs, then member servers, then clients.

```bash
for vm in fw01 dc01 dc02 ca01 fs01 sql01 lnx01 audit01 ws01 ws02; do
  sudo virsh start "$vm"
done
sudo virsh list --all
```

fw01 goes first because it's the only router and the DHCP relay. DCs go next because everything
else needs DNS and Kerberos from them.

**Stop:** the reverse, and *wait* between stages:

1. Shut down every non-DC guest (attacker, audit01, lnx01, ws02, ws01, sql01, fs01, ca01), then
   **wait until they've all powered off.** Otherwise DNS and the gateway vanish from under a Windows VM
   that's still shutting down.
2. Shut down the DCs gracefully (dc02, then dc01) and wait again. They host the AD, DFSR and DHCP
   databases.
3. fw01 last.

> [!CAUTION]
> **Never hard-kill a DC** (`virsh destroy`). A DFSR database that isn't shut down cleanly stops SYSVOL
> replication (event 2213), and it has to be resumed by hand. The same goes for ca01: its database
> needs a clean shutdown too.

Autostart stays **off** for every lab VM (`virsh autostart --disable <vm>`). A gaming desktop
shouldn't boot ten VMs on its own.

## Snapshots

Snapshots are the safety net for every risky change. Two kinds, because the Windows 11 VMs boot
UEFI:

| VMs | Take | Revert | List / delete |
|---|---|---|---|
| BIOS VMs (fw01, DCs, servers, Linux) | `virsh snapshot-create-as <vm> <name>` | `virsh snapshot-revert <vm> <name>` | `virsh snapshot-list` / `snapshot-delete` |
| UEFI VMs (ws01, ws02), **shut down first** | `qemu-img snapshot -c <name> <disk>` | `qemu-img snapshot -a <name> <disk>` | `qemu-img snapshot -l` / `-d` |

The UEFI VMs use `qemu-img` because internal `virsh` snapshots fail on VMs with UEFI NVRAM. Newer
libvirt may cope, but `qemu-img` on a shut-off disk always works.

**The rules:**

- **Snapshot and revert both DCs together**, ideally shut down, so they agree on the state of the
  directory. VM-GenerationID makes a single-DC revert *survivable* (the DC notices and protects
  itself against USN rollback), but a matched pair is cleaner.
- **Never modify or delete a base image** while clones depend on it. Check with
  `qemu-img info --backing-chain <disk>`.
- **Name snapshots after a state, not a date.** The main line so far:

| Snapshot | State |
|---|---|
| `clean-tiered` | After Phase 5: the built, tiered lab |
| `clean-audited` | After Phase 9: plus audit01 and its access |
| `pre-fix` | Before the [audit fixes](/fixes/), taken by me just before running them |
| `clean-hardened` | After the fixes are verified (pending; see [What's next](/next/)) |

[Phase 7](/build/phase-7-attack/) branches off one of these and never writes back to it.

## Evaluation licences

Every Windows VM runs an evaluation edition. `slmgr /dlv` shows the time left. When a server
evaluation nears expiry, `slmgr /rearm` and a reboot reset the activation timers, a limited number of
times. The simpler long-term answer is to rebuild the golden images from fresh evaluation media twice a
year. It's also good practice for [Phase 2](/build/phase-2-golden-images/).

## Disk usage

The clones are thin: each is a qcow2 overlay on a golden base image. So `du` on the images directory
shows real usage, and `qemu-img info --backing-chain` shows what depends on what.

```bash
sudo du --human-readable --summarize /var/lib/libvirt/images/*
sudo qemu-img info --backing-chain /var/lib/libvirt/images/ws01.qcow2
df --human-readable /var/lib/libvirt/images
```

## AD ports

This table is for replacing the CLIENTS → SERVERS *allow any* rule with least-privilege rules, and
for reading `nmap` output. Rows marked **admin only** shouldn't be opened from CLIENTS: in a tiered
design, workstations have no business reaching RDP or WinRM on servers. Scope those to the MGMT and
SERVERS admin subnets.

| Port | Protocol | Service |
|---|---|---|
| 53 | TCP/UDP | DNS |
| 67, 68 | UDP | DHCP (relayed by fw01) |
| 88 | TCP/UDP | Kerberos |
| 123 | UDP | NTP (w32time) |
| 135 | TCP | RPC endpoint mapper |
| 137–139 | UDP/TCP | NetBIOS (disable where possible) |
| 389 | TCP/UDP | LDAP, plus UDP for the DC locator |
| 445 | TCP | SMB (SYSVOL, NETLOGON, Group Policy) |
| 464 | TCP/UDP | Kerberos password change |
| 636 | TCP | LDAPS |
| 3268, 3269 | TCP | Global catalog, global catalog over TLS |
| 3389 | TCP | RDP: **admin only** |
| 5985, 5986 | TCP | WinRM HTTP, HTTPS: **admin only** |
| 9389 | TCP | AD Web Services (the PowerShell AD module) |
| 8530, 8531 | TCP | WSUS, only if it's built ([Phase 5](/build/phase-5-services/)) |
| 49152–65535 | TCP | RPC dynamic range (replication and many other services) |

The last row is why "just open the AD ports" is harder than it sounds. Microsoft's firewall guidance
for AD notes the dynamic client range starts at 49152 on current Windows. Narrowing it means
restricting RPC to a fixed range on the DCs first.

## Troubleshooting

The runbook's troubleshooting appendix collects every error I hit during the build. These are the
entries most likely to save someone an evening.

### Building VMs and images

| Symptom | Cause | Fix |
|---|---|---|
| Windows setup sees no disk | No virtio storage driver | Load `viostor\<os>\amd64` from the virtio CD |
| No network after install | No virtio NIC driver | Run `virtio-win-guest-tools.exe`, or NetKVM from the CD |
| Every clone asks for a BitLocker key | The base image was encrypted | Decrypt the base *before* Sysprep, then rebuild the clones |
| Sysprep fails on Windows 11 | A per-user Store app | Read `Panther\setupact.log`, remove the named Appx package |
| Sysprep fails with `0x800F0975` | Servicing holds reserved storage after patching | Disable reserved storage with DISM, reboot, retry |
| VM falls into PXE after an edit | Boot order reverted mid-install | Re-attach the ISO with `virt-xml` and set the boot order to cdrom, hd |
| The viewer window closes on reboot | The SPICE console lives in the QEMU process | `virt-viewer --reconnect --wait` |

### Network and DHCP

| Symptom | Cause | Fix |
|---|---|---|
| Clients get no lease | Relay off, scope inactive, DHCP server not authorized, or a fw01 rule | `Get-DhcpServerInDC`, `Get-DhcpServerv4Scope`, then the relay and CLIENTS rules |
| Relay enabled and green, but clients get APIPA (169.254.x.x) | Checksum offload disabled in the GUI, but fw01 not rebooted | Reboot fw01: the offload setting only applies on reboot |
| Slow or dropped traffic through fw01 | VirtIO hardware checksum offload | Disable hardware checksum offload in OPNsense |
| A lab VM can reach the home LAN | WAN NAT with no egress block | Add the home-LAN and this-firewall block rules (see [Phase 1](/build/phase-1-network/)) |

### AD, DNS and time

| Symptom | Cause | Fix |
|---|---|---|
| Domain join: domain not found | Client DNS points at the wrong server | `ipconfig /all`, then `nltest /dsgetdc:ad.shellcore.net` |
| `KRB_AP_ERR_SKEW` | Clock more than 5 minutes off | `w32tm /query /status` on the PDC and the client, then `w32tm /resync` |
| `dcdiag` DNS failures | DC points only at itself, or a missing forwarder | Partner DC first, loopback second; add a forwarder |
| Replication errors after a revert | USN rollback with no VM-GenerationID | Check for event 2095 and add `genid`. The DC may need forced demotion and a rebuild |
| SYSVOL replication stopped (DFSR event 2213) | Hard power-off | Resume replication through the DFSR WMI class, then always stop DCs gracefully |
| `dcdiag` fails DFSREvent or SystemLog on a fresh DC | Its 24-hour log scan hits harmless events | Not a health problem. Confirm with `net share` and DFSR event 4602 |
| First `New-ADUser` after invalidating the RID pool fails | That attempt is what requests the new pool | Run it again |

### Services

| Symptom | Cause | Fix |
|---|---|---|
| `Install-AdcsCertificationAuthority` fails `0x80072082` | Running as the *local* admin, not an Enterprise Admin | Log on as a domain Enterprise Admin (check with `whoami`), or pass `-Credential` |
| Feature or RSAT install fails `0x800f0954` | The client points at WSUS, which has no Features-on-Demand content | Let the component-repair GPO pull from Windows Update, or unset WSUS temporarily |
| `New-Partition`: access path already in use | The server base image has a stray small partition lettered D: | Free D: first, or target the data disk by number |

### The audit box

| Symptom | Cause | Fix |
|---|---|---|
| SSH works to workstations, but every DC and server says `Permission denied (publickey)` | Server 2025's `sshd_config` has `AllowGroups administrators "openssh users"` | Rerun `Push-AuditAccess.ps1`, which appends `shellcore\gg-audit` ([Phase 9](/build/phase-9-audit-box/)) |
| `Push-AuditAccess.ps1` lists a host as SKIPPED | The VM is off, or nothing answers on TCP 5985 | Start it, check WinRM from dc01, rerun |
| Nightly `report.md` is empty | Claude Code isn't signed in as audit, or the auditor was a third-party app drawing on empty extra usage | Read `claude.log` in the report folder; sign in with `sudo -iu audit claude` |

### Recovery

| Symptom | Cause | Fix |
|---|---|---|
| WinRE Command Prompt shows no disks | WinRE has no VirtIO storage driver | `drvload viostor.inf` from the virtio CD |
| A restored DC comes up on DHCP with an adapter called "Ethernet 2" | New VM hardware, so Windows sees a new NIC | Set the static address on the adapter that's up |

### Attack practice

| Symptom | Cause | Fix |
|---|---|---|
| Responder captures nothing | The attacker isn't on the victim's segment, or LLMNR is already off | Add a CLIENTS NIC to the attacker and check the GPO link |
| `ntlmrelayx` fails on every target | SMB signing is required | Expected. Disable it on one target on purpose |
| A tool reports `STATUS_ACCOUNT_RESTRICTION` | The target account is in Protected Users (NTLM blocked) | Use Kerberos against the FQDN |
