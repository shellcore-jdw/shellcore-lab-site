---
title: Phase 1. Network and firewall
description: Four isolated virtual switches and an OPNsense firewall that is the only way between them.
weight: 30
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 1, sections 1.1–1.4, and the fw01 GUI setup in 2.1
  - title: libvirt, Network XML format (isolated networks and networks with no gateway addresses)
    url: https://libvirt.org/formatnetwork.html
  - title: OPNsense documentation, Installation and initial configuration
    url: https://docs.opnsense.org/manual/install.html
  - title: OPNsense documentation, Firewall rules (rule order and first match)
    url: https://docs.opnsense.org/manual/firewall.html
  - title: OPNsense documentation, Aliases
    url: https://docs.opnsense.org/manual/aliases.html
  - title: OPNsense documentation, Interface settings (hardware checksum offload)
    url: https://docs.opnsense.org/manual/interfaces_settings.html
  - title: RFC 1918, Address Allocation for Private Internets
    url: https://www.rfc-editor.org/rfc/rfc1918
---

This phase builds the plumbing from the [design](/build/design/): four lab segments and fw01, the
OPNsense VM that routes between them. It takes about two hours. Most of that is one easy-to-miss
step in the OPNsense installer.

## 1.1 Four isolated networks

A libvirt network definition with **no `<ip>` element and no `<forward>` element** is a bare Linux
bridge. The host has no address on it, so a VM can't reach corsair through it. The only way out of
a segment is through fw01. The XML is about as small as XML gets:

```bash
for net in lab-servers lab-clients lab-attack lab-mgmt; do
  printf '<network>\n  <name>%s</name>\n</network>\n' "$net" > "/tmp/$net.xml"
  sudo virsh net-define "/tmp/$net.xml"
  sudo virsh net-start "$net"
  sudo virsh net-autostart "$net"
done
sudo virsh net-list --all
```

Two checks before moving on:

- `ip -brief address show` must show **no IPv4 address** on the new bridges (`virbr1` and up).
  If the host had an address there, every lab VM could talk to corsair directly, past the
  firewall.
- libvirt's built-in `default` network (192.168.122.0/24, NAT) must be **active**. It isn't a lab
  segment; it's fw01's WAN uplink to the internet.

## 1.2 Create fw01

fw01 gets five network cards, and **the order matters**. OPNsense names them `vtnet0` to `vtnet4`
in the order they're attached, and the console assignment in 1.4 depends on that order.

```bash
sudo virt-install --name fw01 --memory 4096 --vcpus 2 --cpu host-passthrough \
  --disk path=/var/lib/libvirt/images/fw01.qcow2,size=20,format=qcow2,bus=virtio \
  --cdrom /var/lib/libvirt/images/OPNsense-<version>-dvd-amd64.iso \
  --network network=default,model=virtio \
  --network network=lab-servers,model=virtio \
  --network network=lab-clients,model=virtio \
  --network network=lab-attack,model=virtio \
  --network network=lab-mgmt,model=virtio \
  --os-variant freebsd14.0 --graphics spice --noautoconsole
virt-viewer --reconnect --wait --connect qemu:///system fw01
```

> [!TIP]
> **`--reconnect --wait` on every `virt-viewer`.** The SPICE console lives inside the QEMU process,
> so the viewer window closes every time a VM cold power-cycles, which happens on every installer
> reboot. With these two flags the viewer waits for the VM and reattaches by itself instead of
> exiting. The runbook uses them on every console command.

## 1.3 Install OPNsense to disk, before anything else

This is the step that catches people. The OPNsense DVD boots a **complete, working firewall in
memory**, web GUI and all, before a single byte is written to disk. It's easy to start configuring
that live system. Then the next reboot throws everything away.

The tell is a banner on the console saying the system is **running in live media mode**. If you
see it, nothing is installed yet.

The fix is to run the installer first:

1. At the live console, log in with the **installer** account from the OPNsense documentation, which
   launches the installer. If you land on the normal console menu instead, open the shell and run
   `opnsense-installer`.
2. Pick the keymap, then **Install (UFS)**. UFS is fine for a VM.
3. Select the 20 GB virtio disk and set a strong root password.
4. When it finishes and reboots, **power the VM off from the host before ejecting the ISO**.
   Ejecting from a running VM only edits the saved configuration, so it would boot straight back
   into the DVD.

```bash
sudo virsh destroy fw01
sudo virsh domblklist fw01 --details          # find the CD's target name
sudo virt-xml fw01 --edit target=<cdrom-target> --disk path=
sudo virsh start fw01
```

On this machine type the CD target is `hda`, not `sda`. The runbook uses `virt-xml` rather
than `virsh change-media`, which can crash on some libvirt builds when it rewrites a CD source.
An empty `path=` detaches the media. The same eject check applies to **every VM built from an
ISO**.

> [!NOTE]
> If an install is interrupted and the VM restarted, for example to change its RAM, the boot
> order can revert and the VM falls through to network boot and then "no bootable device". Put
> the ISO back and force the CD first. The runbook's troubleshooting appendix has the exact
> commands ([Operations](/build/operations/)).

## 1.4 Assign interfaces at the console

Logged in as root at the console, menu option **1) Assign interfaces** maps the five NICs:

| OPNsense name | Device | Renamed later to |
|---|---|---|
| WAN | `vtnet0` | WAN (libvirt `default`, NAT to the internet) |
| LAN | `vtnet1` | SERVERS |
| OPT1 | `vtnet2` | CLIENTS |
| OPT2 | `vtnet3` | ATTACK |
| OPT3 | `vtnet4` | MGMT |

Then option **2)** sets LAN to `10.10.10.1/24`: no upstream gateway, no IPv6, and **no DHCP server**,
because the domain controllers will serve DHCP.

> [!WARNING]
> OPNsense's factory LAN address sits in one of the most common home-router subnets. Change
> it here even though the lab is isolated, so there are never two identical gateway addresses in
> my head or my notes, one real and one virtual.

WAN already has a 192.168.122.x address from libvirt's NAT. A quick test from the console shell
confirms internet access and DNS resolution:

```bash
ping -c 3 1.1.1.1
drill opnsense.org
```

## The rest of the firewall setup (done in Phase 2)

The OPNsense web GUI is only reachable from SERVERS, and the first machine on SERVERS with a
browser is the Server 2025 base image built in [Phase 2](/build/phase-2-golden-images/). So the
GUI work happens there, before that image is patched. It belongs here logically, so it's
explained here.

### Interfaces and DNS

- Rename LAN to **SERVERS**, then enable OPT1–OPT3 as **CLIENTS** (10.10.20.1/24), **ATTACK**
  (10.10.99.1/24) and **MGMT** (10.10.50.1/24).
- Make sure the **Unbound** DNS resolver is enabled. The domain controllers forward external
  names to it.
- Set the hostname `fw01` and domain `ad.shellcore.net`.

### Aliases

An alias is a named list used in rules: set a value once, reuse it everywhere.

| Alias | Type | Content |
|---|---|---|
| `GUI_Admin_Ports` | Ports | 22, 80, 443 |
| `Home_LAN` | Networks | my real home subnet (referred to by name in Phase 7) |
| `RFC1918` | Networks | 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 |

### The rule pattern

OPNsense evaluates rules **top to bottom, first match wins**, so order is everything. Each lab
segment gets the same shape:

1. **Block** the firewall's own admin ports (`GUI_Admin_Ports` to *This Firewall*).
2. **Pass** the inter-segment paths that segment genuinely needs.
3. **Block** `RFC1918`, which covers every other lab segment, my home network and the host bridge.
4. **Pass** the rest to the internet.

Concretely:

| Segment | Rules, in order |
|---|---|
| CLIENTS | block GUI → pass to SERVERS → block RFC1918 → pass internet |
| ATTACK | block GUI → pass to SERVERS → pass to CLIENTS → **block everything else** (no lab egress) |
| MGMT | block GUI → pass to host Ollama (192.168.122.1:11434) → pass to SERVERS → pass to CLIENTS → block RFC1918 → pass internet |
| SERVERS | pass to CLIENTS (remote admin of workstations) → block RFC1918 → OPNsense's default "LAN to any", which is now effectively internet only |

Why some details are the way they are:

- **The GUI block must come first.** fw01's own address 10.10.10.1 lives inside the SERVERS
  subnet, so "pass to SERVERS net" would otherwise also hand out the firewall GUI. Blocking only the
  admin ports, not the whole firewall, keeps ping and DNS to the gateway working.
- **ATTACK has no internet at all.** The attack box gets the internet through a second NAT NIC that
  bypasses fw01. The lab NIC that fw01 controls has no default route, so this block only stops lab
  traffic from escaping.
- **SERVERS keeps the anti-lockout rule** and gets no GUI block, because it's the management
  side. Servers never need to *start* connections into MGMT or ATTACK. audit01 pulls from them, and
  replies ride the existing connection state.
- **Two form defaults trip everyone up.** In the rule editor, Protocol starts on TCP (set it to
  *any* unless a port is filled in), and Source starts on *any* (set it to the interface's net).

### The setting that fails silently

Under **Interfaces → Settings**, tick **Disable hardware checksum offload**, save, and then
**reboot fw01**. The setting does nothing until that reboot. Skipping it fails silently: VirtIO
offload keeps corrupting checksums on packets fw01 forwards between segments. Clients get no DHCP
lease and Windows Update stalls, while every status light stays green.

Then snapshot the finished firewall:

```bash
sudo virsh snapshot-create-as fw01 phase1-base
```

The DHCP relay is the one piece left. It needs dc01's DHCP role, so it waits until
[Phase 3](/build/phase-3-forest/).

## Checkpoint 1

- [ ] Four lab networks exist, autostart, and have no host IP. The built-in `default` network is active.
- [ ] fw01 is installed to disk and boots from disk with the ISO ejected
- [ ] fw01 has internet on WAN and 10.10.10.1 on LAN
- [ ] (after the Phase 2 GUI work) interfaces renamed, aliases and per-segment rules in place, checksum offload disabled and rebooted, `phase1-base` snapshot taken

> [!CAUTION]
> When the audit box later reviewed fw01's actual configuration, the `RFC1918` alias and the
> private-range block rules were **missing** on SERVERS, CLIENTS and MGMT. The pattern above is the
> design; the [firewall review](/firewall/) describes what was really there and how it's being fixed.
