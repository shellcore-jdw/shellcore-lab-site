---
title: Phase 0. Host prep
linkTitle: '0. Host prep'
description: Turning a Fedora desktop into a KVM host - packages, Windows drivers, install media and a snapshot of the host itself.
weight: 20
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 0, sections 0.1–0.4 (pages 11–12 of the PDF)
  - title: Fedora Docs, Getting started with virtualization
    url: https://docs.fedoraproject.org/en-US/quick-docs/virtualization-getting-started/
  - title: Fedora Docs, Creating Windows virtual machines using virtIO drivers
    url: https://docs.fedoraproject.org/en-US/quick-docs/creating-windows-virtual-machines-using-virtio-drivers/
  - title: Snapper (Btrfs snapshot management)
    url: http://snapper.io/
---

## 0.1 Packages

```bash {title="corsair"}
sudo dnf install @virtualization swtpm swtpm-tools edk2-ovmf virt-manager \
  virt-viewer guestfs-tools snapper
sudo systemctl enable --now libvirtd
sudo usermod --append --groups libvirt "$USER"
newgrp libvirt          # or log out and back in, so virt tools work without sudo
sudo virt-host-validate qemu
```

`virt-host-validate` should show PASS for hardware virtualization, `/dev/kvm` and IOMMU. A WARN about
IOMMU is fine for this lab, since you are not passing devices through.

On Fedora's default Btrfs root, turn copy-on-write off for the image directory before you create any
disk, or qcow2 files fragment badly and Windows Update crawls:

```bash {title="corsair"}
sudo chattr +C /var/lib/libvirt/images
lsattr -d /var/lib/libvirt/images
```

## 0.2 virtio drivers for Windows

Windows has no built-in drivers for the fast virtio disk and network devices, so setup will not see
the disk until you load them. The Fedora virt team publishes them as an ISO.

```bash {title="corsair"}
sudo curl --location --output /etc/yum.repos.d/virtio-win.repo \
  https://fedorapeople.org/groups/virt/virtio-win/virtio-win.repo
sudo dnf install virtio-win
ls -l --human-readable /usr/share/virtio-win/virtio-win.iso
```

## 0.3 Install media

Download these and move them into `/var/lib/libvirt/images/`:

| Media | Source | Notes |
|---|---|---|
| Windows Server 2025 Evaluation ISO | Microsoft Evaluation Center | 180-day eval. Must activate online within 10 days, which the lab's NAT path allows. |
| Windows 11 Enterprise Evaluation ISO | Microsoft Evaluation Center | 90-day eval. Enterprise lets you skip the Microsoft account at setup. |
| OPNsense DVD image | opnsense.org download page | Choose the amd64 DVD image. It arrives as `.iso.bz2`. |
| SQL Server Developer edition | Microsoft SQL Server downloads | Free for non-production use. You do not need it on corsair: it is a small .exe bootstrapper, not an ISO, so download it directly on sql01 in [Section 5.3](/build/phase-5-services/), which has internet. |
| Rocky Linux DVD or minimal ISO | rockylinux.org | Enterprise Linux for lnx01 (Phase 5) and audit01 (Phase 9). |
| Debian 13 netinst ISO | debian.org | The attack box, built in Phase 7.1. |

```bash {title="corsair"}
cd ~/Downloads
bunzip2 --keep OPNsense-<version>-dvd-amd64.iso.bz2
sudo mv --verbose *.iso /var/lib/libvirt/images/
sudo ls -l --human-readable /var/lib/libvirt/images/
df --human-readable /var/lib/libvirt/images
```

## 0.4 Snapshot the host

Fedora does not create a snapper config for the root subvolume by default, so make one once, then
snapshot. This step and the `chattr +C` above apply only if `/` is Btrfs, which is the Fedora default;
on an ext4 or XFS host, skip both.

```bash {title="corsair"}
sudo snapper --config root create-config /
sudo snapper --config root create --description "pre AD lab"
sudo snapper --config root list
```

### Checkpoint 0

- [ ] virt-host-validate passes the KVM checks
- [ ] virtio-win.iso exists
- [ ] All ISOs are in /var/lib/libvirt/images
- [ ] Host snapshot taken
