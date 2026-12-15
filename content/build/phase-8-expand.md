---
title: 'Phase 8. Expand'
linkTitle: '8. Expand'
description: A child domain, a second forest with a trust, GOAD, and rebuilding the lab from code. Optional, and off the critical path.
weight: 100
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 8, sections 8.1–8.4 (pages 87–90 of the PDF)
  - title: Microsoft Learn, How trust relationships work for forests in Active Directory
    url: https://learn.microsoft.com/en-us/entra/identity/domain-services/concepts-forest-trust
  - title: Microsoft Learn, How to configure a firewall for Active Directory domains and trusts
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/config-firewall-for-ad-domains-and-trusts
  - title: Microsoft Learn, Virtualized domain controllers (VM-GenerationID)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/introduction-to-active-directory-domain-services-ad-ds-virtualization-level-100
  - title: Orange Cyberdefense, GOAD (Game of Active Directory) on GitHub
    url: https://github.com/Orange-Cyberdefense/GOAD
  - title: Ansible, microsoft.ad collection
    url: https://docs.ansible.com/ansible/latest/collections/microsoft/ad/index.html
  - title: HashiCorp Packer, QEMU builder
    url: https://developer.hashicorp.com/packer/integrations/hashicorp/qemu
---

> [!NOTE] Come back to this later
> Optional, and not on the critical path. Phase 8 widens the lab: a child domain, a second forest with a trust, GOAD, and rebuilding the lab from code. None of it is needed for Phase 9 (auditing) or for the attack document, both of which run against the forest you already have. Come back to any of these when you want more surface to work with.

## 8.1 Child domain

Create devdc01 from the server base, with a generation ID like every DC:

```bash {title="corsair"}
sudo qemu-img create -f qcow2 \
  -b /var/lib/libvirt/images/base-ws2025.qcow2 -F qcow2 \
  /var/lib/libvirt/images/devdc01.qcow2
sudo virt-install \
  --name devdc01 \
  --memory 4096 \
  --vcpus 2 \
  --cpu host-passthrough \
  --machine q35 \
  --metadata genid_enable=yes \
  --disk path=/var/lib/libvirt/images/devdc01.qcow2,format=qcow2,bus=virtio \
  --network network=lab-servers,model=virtio \
  --os-variant win2k25 \
  --graphics spice \
  --video virtio \
  --import \
  --noautoconsole
sudo virsh dumpxml devdc01 | grep genid
virt-viewer --reconnect --wait --connect qemu:///system devdc01
```

Finish first-run setup and set the local Administrator password, then:

```powershell {title="devdc01"}
Rename-Computer -NewName DEVDC01 -Restart
```

```powershell {title="devdc01 (after the rename reboot)"}
New-NetIPAddress -InterfaceAlias "Ethernet" -IPAddress 10.10.10.50 -PrefixLength 24 `
  -DefaultGateway 10.10.10.1
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 10.10.10.10,10.10.10.11
Set-TimeZone -Id "Eastern Standard Time"
Install-WindowsFeature -Name AD-Domain-Services -IncludeManagementTools
Install-ADDSDomain -NewDomainName "dev" -ParentDomainName "ad.shellcore.net" `
  -DomainType ChildDomain -InstallDns `
  -Credential (Get-Credential "SHELLCORE\Administrator") `
  -SafeModeAdministratorPassword (Read-Host -AsSecureString "DSRM password")
```

You now have `dev.ad.shellcore.net` with an automatic two-way transitive trust. Practice: Enterprise Admins vs Domain Admins, universal groups and the global catalog, and the attack path from child to parent, where the child's krbtgt hash plus the parent's Enterprise Admins SID forges cross-domain access (Impacket's `raiseChild` automates it). The lesson: the domain is not a security boundary; the forest is.

## 8.2 A second forest and a trust

```bash {title="corsair"}
printf '<network>\n  <name>lab-partner</name>\n</network>\n' > /tmp/lab-partner.xml
sudo virsh net-define /tmp/lab-partner.xml
sudo virsh net-start lab-partner
sudo virsh net-autostart lab-partner
sudo virt-xml fw01 --add-device --network network=lab-partner,model=virtio --update
```

The `--update` flag hot-adds the NIC to the running fw01; without it the interface only appears after a reboot. In OPNsense assign the new `vtnet5` as PARTNER (vtnet4 is now MGMT), 10.10.40.1/24. Add pass rules both ways between PARTNER and SERVERS, and on the SERVERS tab place the `SERVERS net -> PARTNER net` pass **above** the `Block SERVERS -> RFC1918` rule from [Section 2.1](/build/phase-2-golden-images/#21-server-2025-base-image), or that block drops the trust traffic (10.10.40.0/24 is inside RFC1918).

> [!WARNING] Lab drift (2026-12-14)
> fw01 doesn't have the `Block SERVERS -> RFC1918` rule or the `RFC1918` alias yet: the
> [firewall review](/firewall/) found them missing on SERVERS, CLIENTS and MGMT. Add them as in
> Section 2.1 first, then place the PARTNER pass above the block as described here.

Then build pdc01 on the new segment:

```bash {title="corsair"}
sudo qemu-img create -f qcow2 \
  -b /var/lib/libvirt/images/base-ws2025.qcow2 -F qcow2 \
  /var/lib/libvirt/images/pdc01.qcow2
sudo virt-install \
  --name pdc01 \
  --memory 4096 \
  --vcpus 2 \
  --cpu host-passthrough \
  --machine q35 \
  --metadata genid_enable=yes \
  --disk path=/var/lib/libvirt/images/pdc01.qcow2,format=qcow2,bus=virtio \
  --network network=lab-partner,model=virtio \
  --os-variant win2k25 \
  --graphics spice \
  --video virtio \
  --import \
  --noautoconsole
sudo virsh dumpxml pdc01 | grep genid
virt-viewer --reconnect --wait --connect qemu:///system pdc01
```

Finish first-run setup and set the local Administrator password, then create the `partner.internal` forest (NetBIOS PARTNER):

```powershell {title="pdc01"}
Rename-Computer -NewName PDC01 -Restart
```

```powershell {title="pdc01 (after the rename reboot)"}
New-NetIPAddress -InterfaceAlias "Ethernet" -IPAddress 10.10.40.10 -PrefixLength 24 `
  -DefaultGateway 10.10.40.1
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 127.0.0.1
Set-TimeZone -Id "Eastern Standard Time"
Install-WindowsFeature -Name AD-Domain-Services -IncludeManagementTools
Install-ADDSForest -DomainName "partner.internal" -DomainNetbiosName "PARTNER" -InstallDns `
  -SafeModeAdministratorPassword (Read-Host -AsSecureString "DSRM password")
```

After the promotion reboot, make each forest resolve the other:

```powershell {title="dc01"}
Add-DnsServerConditionalForwarderZone -Name "partner.internal" -MasterServers 10.10.40.10 `
  -ReplicationScope Forest
```

```powershell {title="pdc01"}
Add-DnsServerConditionalForwarderZone -Name "ad.shellcore.net" `
  -MasterServers 10.10.10.10,10.10.10.11 -ReplicationScope Forest
```

Create the trust in **Active Directory Domains and Trusts**: Properties > Trusts > New Trust, forest trust, two-way, first with forest-wide and then with **selective authentication**. Study SID filtering.

To enumerate and attack the trust from Debian, give the attacker a path to PARTNER first: it has none from Section 7.1 (in the [companion document](/build/phase-7-attack/)), whose lab NIC only routes SERVERS and CLIENTS and whose ATTACK rules only allow those two. Add both:

- On fw01, a pass rule `ATTACK net -> PARTNER net`, above ATTACK's catch-all block.

- On the attacker, a static route for the new segment (persist it in the `/etc/network/interfaces.d/lab` stanza from 7.1):

```bash {title="attacker"}
sudo ip route add 10.10.40.0/24 via 10.10.99.1
# persistent form, add next to the 7.1 routes:
#   up ip route add 10.10.40.0/24 via 10.10.99.1
# resolve the partner forest too (no SRV records over /etc/hosts), append to /etc/hosts:
#   10.10.40.10  pdc01.partner.internal pdc01 partner.internal
```

## 8.3 GOAD

Game of Active Directory from Orange Cyberdefense is a prebuilt, deliberately vulnerable multi-domain, multi-forest lab, provisioned with Ansible. Build it **after** your own lab: it is great for attack variety, but because it is automated you learn far less administration. Check the project documentation for the providers the current release supports. A second machine on the home network with plenty of RAM is a good home for it, separate from corsair.

## 8.4 Lab as code

Once you can build everything by hand, rebuild it from code and publish the repository on GitHub, with write-ups on shellcore.net:

- **Packer** (QEMU builder) with an `autounattend.xml` to build the golden images unattended, including virtio drivers and Sysprep.

- **Ansible** with the `microsoft.ad` collection (`microsoft.ad.domain`, `microsoft.ad.domain_controller`, `microsoft.ad.user`, `microsoft.ad.group`) and `ansible.windows` over WinRM to promote DCs and create the OU, user and GPO structure.

- A `Makefile` or shell script that runs `virt-install --import` for each VM from a definitions file.

A rebuildable AD lab with recovery runbooks and attack write-ups is a portfolio piece for infrastructure, security engineering and offensive roles at the same time.
