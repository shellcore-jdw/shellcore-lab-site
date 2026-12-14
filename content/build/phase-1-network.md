---
title: Phase 1. Network and firewall
linkTitle: '1. Network and firewall'
description: Four isolated virtual switches and an OPNsense firewall that is the only way between them.
weight: 30
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 1, sections 1.1–1.4 (pages 13–15 of the PDF)
  - title: libvirt, Network XML format (isolated networks and networks with no gateway addresses)
    url: https://libvirt.org/formatnetwork.html
  - title: OPNsense documentation, Installation and initial configuration
    url: https://docs.opnsense.org/manual/install.html
  - title: OPNsense documentation, Firewall rules (rule order and first match)
    url: https://docs.opnsense.org/manual/firewall.html
---

## 1.1 Create the four lab networks

A libvirt network with no `<ip>` and no `<forward>` element is a bare Linux bridge. The host has no
address on it, so the host cannot be reached from the lab and the lab cannot reach your home LAN except
through fw01's WAN NAT.

```bash {title="corsair"}
for net in lab-servers lab-clients lab-attack lab-mgmt; do
  printf '<network>\n  <name>%s</name>\n</network>\n' "$net" > "/tmp/$net.xml"
  sudo virsh net-define "/tmp/$net.xml"
  sudo virsh net-start "$net"
  sudo virsh net-autostart "$net"
done
sudo virsh net-list --all
sudo virsh net-dumpxml lab-servers
```

The dump shows the bridge libvirt picked, such as `virbr1`. Run `ip -brief address show` and confirm
those bridges have **no** IPv4 address. Also check that libvirt's built-in `default` network shows
**active** in the list above, since fw01's first NIC attaches to it in 1.2.

## 1.2 Create fw01

NIC order matters. OPNsense names them `vtnet0` to `vtnet4` in the order they are attached. The fifth
NIC below, lab-mgmt, becomes `vtnet4`.

```bash {title="corsair"}
sudo virt-install \
  --name fw01 \
  --memory 4096 \
  --vcpus 2 \
  --cpu host-passthrough \
  --disk path=/var/lib/libvirt/images/fw01.qcow2,size=20,format=qcow2,bus=virtio \
  --cdrom /var/lib/libvirt/images/OPNsense-<version>-dvd-amd64.iso \
  --network network=default,model=virtio \
  --network network=lab-servers,model=virtio \
  --network network=lab-clients,model=virtio \
  --network network=lab-attack,model=virtio \
  --network network=lab-mgmt,model=virtio \
  --os-variant freebsd14.0 \
  --graphics spice \
  --noautoconsole
virt-viewer --reconnect --wait --connect qemu:///system fw01
```

The `--reconnect --wait` flags matter. The SPICE console lives inside the QEMU process, so the viewer
window closes every time a VM cold power-cycles, which happens on each install reboot. These flags make
virt-viewer wait for the domain and reattach on its own instead of exiting. Every `virt-viewer` command
in this guide uses them.

If `freebsd14.0` is unknown, run `osinfo-query os | grep --ignore-case freebsd` and pick the newest
listed.

## 1.3 Install OPNsense to disk first

The DVD boots a complete, working OPNsense **in memory**, GUI and all, before a single byte is written
to disk. You have to run the installer first. If you skip it and start configuring interfaces from the
live session, the next reboot throws all of it away. The tell is a blue banner on the console reading
**running in live media mode**: that means nothing is installed yet.

1. At the live console login, sign in as `installer`, with the default password given in the OPNsense
   installation documentation. That account launches the installer. (The live system also has its own
   root login with a documented default password.)
2. If you land on the root console menu instead of the installer, open the shell (option 8) and run
   `opnsense-installer` by hand to start it.
3. Choose the keymap, then **Install (UFS)**. UFS is fine for a VM.
4. Select the 20 GB virtio disk, confirm, and set a strong root password when asked.
5. When the installer finishes and reboots, power the VM off from the host before ejecting the ISO.
   Ejecting while it runs only edits the saved config, so it would boot back into the DVD first:

```bash {title="corsair"}
sudo virsh destroy fw01
sudo virsh domblklist fw01 --details
sudo virt-xml fw01 --edit target=<cdrom-target> --disk path=
sudo virsh start fw01
```

Take `<cdrom-target>` from the `domblklist` output. On the default i440fx machine type this fw01 uses,
it is `hda` (an IDE CD), not `sda`. Use `virt-xml` for this rather than `virsh change-media`, which can
segfault on some libvirt builds when it rewrites the CD source. Setting `path=` empty detaches the
media. This eject-the-ISO check applies to every VM you build from an ISO.

> [!NOTE] If it won't boot the installer
> If you stopped the install partway and restarted the VM (for example to resize its RAM), the boot
> order reverts and the VM may show PXE then **no bootable device** instead of booting the CD. Re-insert
> the ISO and force the CD first, then start it. See
> [Appendix C](/build/appendix-c-troubleshooting/) for the exact commands.

## 1.4 Assign interfaces at the console

Log in as root at the console. Use menu option **1) Assign interfaces**:

| OPNsense name | Device | Later renamed to |
|---|---|---|
| WAN | `vtnet0` | WAN |
| LAN | `vtnet1` | SERVERS |
| OPT1 | `vtnet2` | CLIENTS |
| OPT2 | `vtnet3` | ATTACK |
| OPT3 | `vtnet4` | MGMT |

Then option **2) Set interface IP address** for LAN: `10.10.10.1/24`, no upstream gateway, no IPv6, and
**do not enable the DHCP server** on it.

> [!WARNING] Watch out
> OPNsense's factory LAN address sits in a subnet that many home routers also use, quite possibly the
> same as your home network. Always change it as above, even though the lab is isolated, so you never
> end up with two identical gateways in your head or your notes.

WAN should already have a 192.168.122.x address from libvirt's NAT. Test from the console shell
(option 8):

```text {title="fw01 shell"}
ping -c 3 1.1.1.1
drill opnsense.org
```

### Checkpoint 1

- [ ] Four lab networks exist, autostart, and have no host IP, and the built-in default network is active
- [ ] fw01 is installed to disk and boots from disk with the ISO ejected
- [ ] fw01 has WAN internet and LAN 10.10.10.1

The OPNsense GUI setup (interfaces, aliases, rules, checksum offload) and the `phase1-base` snapshot
move to [Section 2.1](/build/phase-2-golden-images/#interfaces-and-system-settings), once base-ws2025
exists to reach the GUI.
