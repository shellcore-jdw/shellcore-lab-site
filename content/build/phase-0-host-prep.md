---
title: Phase 0. Host prep
description: Turning a Fedora desktop into a KVM host - packages, Windows drivers, install media and a snapshot of the host itself.
weight: 20
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 0, sections 0.1–0.4
  - title: Fedora Docs, Getting started with virtualization
    url: https://docs.fedoraproject.org/en-US/quick-docs/virtualization-getting-started/
  - title: Fedora Docs, Creating Windows virtual machines using virtIO drivers
    url: https://docs.fedoraproject.org/en-US/quick-docs/creating-windows-virtual-machines-using-virtio-drivers/
  - title: Snapper (Btrfs snapshot management)
    url: http://snapper.io/
---

The host is corsair, my desktop: Fedora on a Ryzen 9 7950X (16 cores) with 64 GB of RAM. Phase 0
takes about an hour. It installs the virtualization stack, fetches the drivers Windows needs to
see a virtual disk, collects the install media, and snapshots the host before the lab touches it.

## 0.1 Packages

```bash
sudo dnf install @virtualization swtpm swtpm-tools edk2-ovmf virt-manager \
  virt-viewer guestfs-tools snapper
sudo systemctl enable --now libvirtd
sudo usermod --append --groups libvirt "$USER"
sudo virt-host-validate qemu
```

What each piece is for:

| Package | Why it's needed |
|---|---|
| `@virtualization` | KVM, QEMU and libvirt: the hypervisor and the API that manages it |
| `swtpm`, `swtpm-tools` | A software TPM 2.0, which Windows 11 refuses to install without |
| `edk2-ovmf` | UEFI firmware for VMs, with Secure Boot keys, also required by Windows 11 |
| `virt-viewer`, `virt-manager` | The VM console and a GUI for inspecting VMs |
| `guestfs-tools` | Tools for working with VM disk images offline |
| `snapper` | Snapshots of the host's own Btrfs root (0.4) |

Joining the `libvirt` group lets the virt tools run without `sudo`. `virt-host-validate` should
show PASS for hardware virtualization and `/dev/kvm`. A warning about IOMMU is fine, because no
devices are passed through to VMs in this lab.

> [!WARNING]
> **Btrfs and VM disks.** Fedora's default root filesystem is Btrfs, which is copy-on-write. A
> qcow2 disk image is itself copy-on-write and rewrites small blocks constantly, so on Btrfs the
> image fragments badly and Windows Update slows to a crawl. Turn copy-on-write off for the image
> directory **before creating any disk**, because the attribute only applies to files created
> after it's set:
>
> ```bash
> sudo chattr +C /var/lib/libvirt/images
> lsattr -d /var/lib/libvirt/images
> ```

## 0.2 virtio drivers for Windows

The fastest virtual hardware in KVM is *virtio*: paravirtualized disk and network devices that
skip emulating real hardware. Linux has the drivers built in. Windows doesn't, so Windows Setup
shows **an empty disk list** until the virtio storage driver is loaded. The Fedora virt team
publishes the drivers as an ISO:

```bash
sudo curl --location --output /etc/yum.repos.d/virtio-win.repo \
  https://fedorapeople.org/groups/virt/virtio-win/virtio-win.repo
sudo dnf install virtio-win
ls -l --human-readable /usr/share/virtio-win/virtio-win.iso
```

Every Windows VM is installed with this ISO attached as a second CD. During setup I load the
storage driver from it. After first login, its `virtio-win-guest-tools.exe` installs the rest: the
network driver, memory ballooning, the QEMU guest agent, and the SPICE agent for clipboard and
window resizing.

## 0.3 Install media

| Media | Notes |
|---|---|
| Windows Server 2025 Evaluation ISO | 180-day evaluation. It must be activated online within 10 days, which the lab's NAT path allows. |
| Windows 11 Enterprise Evaluation ISO | 90-day evaluation. Enterprise lets setup skip the Microsoft account. |
| OPNsense DVD image (amd64) | Arrives as `.iso.bz2` and needs `bunzip2` first. |
| Rocky Linux DVD or minimal ISO | For lnx01 (Phase 5) and audit01 (Phase 9). |
| Debian 13 netinst ISO | The attack box (Phase 7). |
| SQL Server Developer edition | **Not** downloaded here. It's a small bootstrapper `.exe`, not an ISO, so it's fetched directly on sql01 in Phase 5. |

Everything goes into `/var/lib/libvirt/images/`, the directory libvirt's default storage pool
reads from, and the one with copy-on-write disabled.

> [!NOTE]
> Evaluation editions are what make a lab like this free, but they expire. The runbook's
> [Operations](/build/operations/) section covers checking and extending the licence clock
> (`slmgr /dlv`, rearms). The golden-image design in [Phase 2](/build/phase-2-golden-images/)
> has to respect the evaluation rearm limits too.

## 0.4 Snapshot the host

Before the lab changes anything on corsair, the host itself gets a snapshot. Fedora doesn't
create a snapper configuration for the root subvolume by default, so it's made once:

```bash
sudo snapper --config root create-config /
sudo snapper --config root create --description "pre AD lab"
sudo snapper --config root list
```

If a package install or a libvirt network change goes badly, I can roll the host back to "before
the lab". Both this step and the `chattr +C` step apply only to a Btrfs root, Fedora's default. On
an ext4 or XFS host, skip both.

## Checkpoint 0

- [ ] `virt-host-validate` passes the KVM checks
- [ ] `virtio-win.iso` exists
- [ ] All ISOs are in `/var/lib/libvirt/images`
- [ ] The host snapshot is taken

Next: [Phase 1, network and firewall](/build/phase-1-network/).
