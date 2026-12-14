---
title: Phase 8. Expand
description: A child domain, a second forest with a trust, a prebuilt vulnerable lab, and rebuilding everything from code. All optional, all off the critical path.
weight: 100
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 8, sections 8.1–8.4, and the firewall policy in 2.1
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

Phase 8 widens the lab once everything else works. Nothing else depends on it. The
[audit](/audit/) and the [attack work](/build/phase-7-attack/) both run against the single forest
I already have. It's for when I want more surface: more domains, more trust paths, or proof that I
can rebuild the whole thing from code.

| Section | Adds | What it teaches |
|---|---|---|
| 8.1 | `dev.ad.shellcore.net`, a child domain on `devdc01` | Enterprise vs Domain Admins, the global catalog, and why the domain isn't a security boundary |
| 8.2 | `partner.internal`, a second forest on `pdc01`, plus a forest trust | Trust types and direction, selective authentication, SID filtering |
| 8.3 | GOAD | Attack variety on a curated, deliberately vulnerable multi-forest lab |
| 8.4 | Lab as code | Packer, Ansible and a VM definitions file: rebuild everything unattended |

## 8.1 A child domain

`devdc01` is cloned from the Server 2025 golden image and put on SERVERS at 10.10.10.50, like every
other server. Two details carry over from earlier phases:

- **VM-GenerationID on every DC.** The clone is created with `--metadata genid_enable=yes`, and I
  check it with `virsh dumpxml devdc01 | grep genid`. VM-GenerationID lets a virtualized DC notice
  that it was reverted or copied, and protect itself against USN rollback. Without it, a snapshot
  revert can silently corrupt replication. (See [Operations](/build/operations/).)
- **DNS points at the parent's DCs** (10.10.10.10 and .11) before promotion, so the new DC can find
  the forest.

Promotion is one cmdlet, with the parent's Enterprise Admin credential and a prompt for the DSRM
password:

```powershell
Install-ADDSDomain -NewDomainName "dev" -ParentDomainName "ad.shellcore.net" `
  -DomainType ChildDomain -InstallDns `
  -Credential (Get-Credential "SHELLCORE\Administrator") `
  -SafeModeAdministratorPassword (Read-Host -AsSecureString "DSRM password")
```

The result is `dev.ad.shellcore.net`, with an **automatic two-way transitive trust** to the parent.
Microsoft's trust documentation describes this default: when a child domain is created, a two-way
transitive trust is created with its parent.

**What to practise here:**
- **Enterprise Admins vs Domain Admins.** A Domain Admin in `dev` has no rights in the parent. An
  Enterprise Admin has rights everywhere.
- **Universal groups and the global catalog.** Universal group membership is stored in the GC, so a
  GC must be reachable for logons that depend on it.
- **The child-to-parent attack path.** With the child's krbtgt key and the parent's Enterprise
  Admins SID, an attacker can forge a ticket that the parent accepts. The trust inside a forest
  doesn't filter that SID.

> [!IMPORTANT]
> The lesson of 8.1, in one line: **the domain is not a security boundary; the forest is.** Anyone who
> fully controls a child domain can take the forest. If two groups really need to be isolated, they need
> separate forests.

## 8.2 A second forest and a trust

A second forest needs its own network, so this is also a firewall exercise.

**The network.** A fifth libvirt network, `lab-partner`, defined like the others: no IP address on the
host, so it's a plain switch. It's hot-added to the running firewall:

```bash
sudo virt-xml fw01 --add-device --network network=lab-partner,model=virtio --update
```

`--update` adds the NIC to the running VM. Without it, the interface only appears after fw01 reboots.
In OPNsense the new NIC becomes PARTNER, 10.10.40.1/24.

**The firewall catch.** PARTNER is inside RFC 1918, and every segment's rules end with *block
RFC 1918, then pass to the internet* (see [Phase 1](/build/phase-1-network/)). So trust traffic is
blocked unless the **SERVERS → PARTNER pass rule sits above the RFC 1918 block** on the SERVERS tab.
OPNsense evaluates rules top to bottom and stops at the first match, so rule order matters as much
as the rules themselves.

**The forest.** `pdc01` goes on PARTNER at 10.10.40.10 and is promoted as a new forest,
`partner.internal` (NetBIOS `PARTNER`), pointing at itself for DNS.

**Name resolution both ways.** Each forest gets a conditional forwarder for the other, replicated to
its whole forest:

```powershell
# dc01
Add-DnsServerConditionalForwarderZone -Name "partner.internal" -MasterServers 10.10.40.10 `
  -ReplicationScope Forest
# pdc01
Add-DnsServerConditionalForwarderZone -Name "ad.shellcore.net" `
  -MasterServers 10.10.10.10,10.10.10.11 -ReplicationScope Forest
```

**The trust.** It's created in *Active Directory Domains and Trusts* as a **two-way forest trust**,
first with forest-wide authentication, then again with **selective authentication**. The point is
to see the difference:

- **Forest-wide:** any user in the trusted forest can authenticate to any resource in the trusting
  forest that grants them access.
- **Selective:** users from the other forest must also be explicitly granted *Allowed to authenticate*
  on each computer they use. Far less exposure, far more admin work.
- **SID filtering:** the trust strips SIDs from foreign domains out of incoming tickets. That's what
  stops the 8.1 child-to-parent trick across a *forest* trust.

**Giving the attacker a path.** The ATTACK rules from [Phase 1](/build/phase-1-network/) only reach
SERVERS and CLIENTS. To enumerate and attack the trust, the attacker needs:
1. a pass rule ATTACK → PARTNER on fw01, above ATTACK's catch-all block;
2. a static route on the attacker (`10.10.40.0/24 via 10.10.99.1`), made persistent next to its other
   lab routes;
3. a hosts entry for `pdc01.partner.internal`. The attacker resolves through `/etc/hosts`, which
   has no SRV records, so the partner forest has to be added by hand.

## 8.3 GOAD

[GOAD](https://github.com/Orange-Cyberdefense/GOAD) (Game of Active Directory) from Orange Cyberdefense
is a prebuilt, deliberately vulnerable multi-domain, multi-forest lab, provisioned with Ansible (and
Vagrant or Terraform, depending on the provider).

The runbook's advice is to build it **after** my own lab, and on a different host with more RAM
(mikanko, with 92 GB), not corsair. GOAD is great for attack variety, but it builds itself. I learn
much less administration from it than from building AD by hand, and that administration is half the
point of this project. It's also its own project, not part of this lab: separate forests, separate VMs,
separate snapshots.

## 8.4 Lab as code

Once I can build everything by hand, the last step is to rebuild it from code and publish the repo:

| Layer | Tool | What it replaces |
|---|---|---|
| Golden images | **Packer** (QEMU builder) with an `autounattend.xml` | Phase 2's manual install, virtio drivers, updates and Sysprep |
| VMs | A Makefile or shell script running `virt-install --import` from a definitions file | Phase 2.3's one-by-one cloning |
| Domain | **Ansible** with the `microsoft.ad` collection (`microsoft.ad.domain`, `microsoft.ad.domain_controller`, `microsoft.ad.user`, `microsoft.ad.group`) and `ansible.windows`, over WinRM | Phases 3–4: promoting DCs, OUs, users, groups, GPO structure |

Doing it by hand first is deliberate. Automating something I've never built gives a lab I can't
debug. Automating something I've built and broken gives a lab I can rebuild in an afternoon.

A rebuildable AD lab, with recovery runbooks and attack write-ups, is a portfolio piece for
infrastructure, security engineering and offensive roles at the same time. That's also why this
site exists.

## Status

None of Phase 8 is built yet. It's listed on [What's next](/next/).
