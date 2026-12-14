---
title: Lab design
description: Names, networks, addresses, resources and the starting firewall policy, decided before a single VM existed.
weight: 10
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Lab design (domain and naming, network segments, IP plan, resource budget, firewall policy)
  - title: Microsoft Learn, Selecting the forest root domain
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/plan/selecting-the-forest-root-domain
  - title: libvirt, Network XML format (network config with no gateway addresses)
    url: https://libvirt.org/formatnetwork.html
  - title: RFC 1918, Address Allocation for Private Internets
    url: https://www.rfc-editor.org/rfc/rfc1918
  - title: Windows 11 requirements (UEFI, Secure Boot, TPM 2.0)
    url: https://learn.microsoft.com/en-us/windows/whats-new/windows-11-requirements
---

Every decision on this page was made on paper first. Names, subnets and firewall rules are
expensive to change once a domain exists. A DC's name and IP are baked into DNS, Kerberos and
every client's configuration. So the runbook opens with a design section, and everything after it
refers back to it.

## Domain and naming

| Item | Value | Why |
|---|---|---|
| Forest root domain | `ad.shellcore.net` | A subdomain of a domain I own. Microsoft recommends a registered DNS name, and `.local` is avoided. |
| NetBIOS name | `SHELLCORE` | Short and readable in logs and prompts. |
| Kerberos realm | `AD.SHELLCORE.NET` | Always the DNS name in upper case. It matters for the Linux and Debian tools, which are case-sensitive about it. |
| Hostnames | `fw01 dc01 dc02 ca01 fs01 sql01 ws01 ws02 lnx01 attacker audit01` | Role plus number: easy to script against, obvious in a log line. |
| Daily account | `sadmin` | An ordinary user for everyday work, never an admin. |
| Admin accounts | `adm-t0-sadmin`, `adm-t1-sadmin`, `adm-t2-sadmin` | One per tier: Tier 0 = DCs and AD itself, Tier 1 = servers, Tier 2 = workstations. |
| Service accounts | `svc-<name>`, later `gmsa-<name>$` | Start with a classic account so there's something to attack, then migrate it to a group Managed Service Account. |
| Global groups | `GG-<purpose>` | Hold users, for example `GG-Finance-Users`. |
| Domain local groups | `DL-<resource>-<access>` | Hold permissions, for example `DL-Share-Finance-RW`. |
| GPO names | `C-<area>-<purpose>`, `U-<area>-<purpose>` | `C` = computer settings, `U` = user settings, for example `C-Sec-DisableLLMNR`. |

The naming conventions do real work later. The `GG-`/`DL-` split is how AGDLP is enforced
by eye: a user should never appear directly in a `DL-` group. The `C-`/`U-` prefix says which half
of a GPO is meant to carry settings, so a GPO that sets both stands out.

> [!NOTE]
> Why not `.local`? Microsoft recommends registered DNS names for the AD namespace and
> specifically advises against unregistered suffixes such as `.local`: only a registered name is
> guaranteed to be unique, so two organisations (or two of my own labs) can never collide.
> A subdomain of a domain I own also leaves the parent free for public use.

## Network segments

Each segment is a **libvirt network with no IP address on the host**. libvirt's documentation
calls this a "very isolated" network: guests can talk to each other, but not to the
virtualization host over it. In practice it's a plain virtual switch.

**OPNsense (fw01) is the only router between segments.** So every flow from one segment to another
passes through a firewall rule I wrote, which is real routing and access-list practice too.

| Segment | libvirt network | Subnet | Gateway | Purpose |
|---|---|---|---|---|
| WAN | `default` | 192.168.122.0/24 | 192.168.122.1 | fw01's uplink only. NAT to the internet through the host. |
| SERVERS | `lab-servers` | 10.10.10.0/24 | 10.10.10.1 | DCs, CA, file, SQL: Tier 0 and Tier 1. |
| CLIENTS | `lab-clients` | 10.10.20.0/24 | 10.10.20.1 | Windows 11 and Linux clients: Tier 2. |
| ATTACK | `lab-attack` | 10.10.99.0/24 | 10.10.99.1 | The Debian attack box. Routed into the lab, never into my home network. |
| MGMT | `lab-mgmt` | 10.10.50.0/24 | 10.10.50.1 | audit01 alone, so its traffic to the other segments is forced through fw01. |

MGMT exists for one host. That looks wasteful, but it's what makes the audit box's traffic
visible and controllable. If audit01 sat on SERVERS, its connections to the DCs would never cross
a firewall.

## IP plan

| Host | Address | Segment | Role |
|---|---|---|---|
| fw01 | .1 on every lab segment, DHCP on WAN | all | OPNsense. Its Unbound resolver is what the DCs forward DNS to. |
| dc01 | 10.10.10.10 | SERVERS | Forest root DC, DNS, DHCP, PDC emulator, external NTP source |
| dc02 | 10.10.10.11 | SERVERS | Second DC, DNS, DHCP failover partner, global catalog |
| ca01 | 10.10.10.20 | SERVERS | Enterprise root CA |
| fs01 | 10.10.10.30 | SERVERS | File server, DFS namespace |
| sql01 | 10.10.10.40 | SERVERS | SQL Server Developer edition |
| ws01, ws02 | 10.10.20.101, .102 | CLIENTS | Windows 11 Enterprise, DHCP reservations |
| lnx01 | 10.10.20.50 | CLIENTS | Rocky Linux, joined to AD with SSSD |
| attacker | 10.10.99.10 | ATTACK | Debian. A second NAT NIC carries its internet traffic. |
| audit01 | 10.10.50.60 | MGMT | Rocky Linux audit box ([Phase 9](/build/phase-9-audit-box/)) |
| DHCP pool | 10.10.20.100–200 | CLIENTS | Served by dc01 through a DHCP relay on fw01 |

Servers get static addresses because DNS and Kerberos depend on them. Workstations use DHCP with
reservations, which exercises the DHCP and relay path while keeping their addresses predictable
for firewall rules and logs.

## Resource budget

The host has 16 cores and 64 GB of RAM. Thin clones mean disk is cheap (see
[Phase 2](/build/phase-2-golden-images/)). RAM is the real limit.

| VM | vCPU | RAM | Disk | Firmware | Built in |
|---|---|---|---|---|---|
| fw01 | 2 | 4 GB | 20 GB | BIOS | Phase 1 |
| dc01 | 2 | 4 GB | 80 GB + 60 GB backup disk | BIOS | Phase 3 |
| dc02 | 2 | 4 GB | 80 GB | BIOS | Phase 3 |
| ws01, ws02 | 4 each | 4 GB each | 80 GB each | UEFI + Secure Boot + vTPM | Phase 3 |
| ca01 | 2 | 3 GB | 80 GB | BIOS | Phase 5 |
| fs01 | 2 | 4 GB | 80 GB + 100 GB data disk | BIOS | Phase 5 |
| sql01 | 4 | 6 GB | 80 GB | BIOS | Phase 5 |
| lnx01 | 2 | 2 GB | 30 GB | BIOS | Phase 5 |
| attacker | 8 | 8 GB | 60 GB | BIOS | Phase 7 |
| audit01 | 4 | 8 GB | 60 GB | BIOS | Phase 9 |
| **Everything running** | **36** | **51 GB** | | | |

51 GB fits, but not with room to spare. In practice I shut down whatever a session doesn't
need. The attack box and the audit box rarely need to run at the same time.

> [!IMPORTANT]
> **Why the servers use BIOS, not UEFI.** Windows 11 requires UEFI, Secure Boot and TPM 2.0, so
> the workstations have them. The servers don't need them, so they use classic BIOS. That
> keeps `virsh` snapshots simple: libvirt's internal snapshots have historically refused VMs with
> UEFI NVRAM. The two workstations are snapshotted offline with `qemu-img snapshot` instead (see
> [Operations](/build/operations/)). It's a deliberate trade: less "modern" servers, in exchange for
> one-command rollbacks of every server.

## Firewall policy (the starting point)

The design fixes *intent*. [Phase 1](/build/phase-1-network/) and the firewall setup in
[Phase 2](/build/phase-2-golden-images/) turn it into rules.

| From | To | Allow | Why |
|---|---|---|---|
| SERVERS | anywhere | All (OPNsense's default LAN rule) | Updates, activation, DNS forwarding. Tightened later as an exercise. |
| CLIENTS | SERVERS | All at first, then only the AD ports | Start simple so the domain works, then practise least privilege. |
| CLIENTS | internet | All | Windows 11 updates and evaluation activation. |
| ATTACK | SERVERS, CLIENTS | All | It's the pentest range. |
| ATTACK | internet | **Block** | Keeps attack traffic inside the lab. Debian gets the internet on its own NAT NIC. |
| MGMT | SERVERS, CLIENTS | All at first, later only DNS, Kerberos, LDAP/LDAPS, SMB, WinRM and SSH | audit01 must domain-join and collect. Its own segment means this traffic really crosses fw01. |
| every lab segment | my home network and any other RFC 1918 range not in use | **Block**, above the internet allow | Without it, the WAN NAT would happily route a lab VM into my home network and to the host. |
| CLIENTS, ATTACK, MGMT | the fw01 admin GUI | **Block**, above the allow rules | The GUI is reachable from SERVERS only. |

Two principles run through the table:

1. **Open first, then tighten, as an exercise.** A domain that doesn't work teaches nothing. So
   CLIENTS → SERVERS starts as "any" and gets narrowed to the AD ports later. Those wide rules
   are *by design*, which matters when an auditor reports them ([Firewall review](/firewall/)).
2. **The private-range block is the safety net.** RFC 1918 reserves three private blocks:
   10/8, 172.16/12 and 192.168/16. My home network and the host's NAT bridge both live inside
   them. A "block RFC 1918" rule placed *above* "pass to internet" keeps every lab segment off my
   real network, whatever else I get wrong.

> [!WARNING]
> That second principle is the one that later turned out to be missing. The
> [firewall review](/firewall/) found that the private-range block had never been added on
> three segments, so lab machines could reach the audit box and the host. The design was
> right; the build drifted from it.
