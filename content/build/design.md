---
title: Lab design
linkTitle: 'Lab design'
description: Names, networks, addresses, resources and the firewall policy, decided before a single VM existed.
weight: 10
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Lab design (pages 7–10 of the PDF)
  - title: Microsoft Learn, Selecting the forest root domain
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/plan/selecting-the-forest-root-domain
  - title: libvirt, Network XML format (network config with no gateway addresses)
    url: https://libvirt.org/formatnetwork.html
  - title: RFC 1918, Address Allocation for Private Internets
    url: https://www.rfc-editor.org/rfc/rfc1918
  - title: Windows 11 requirements (UEFI, Secure Boot, TPM 2.0)
    url: https://learn.microsoft.com/en-us/windows/whats-new/windows-11-requirements
---

## Domain and naming

| Item | Value | Why |
|---|---|---|
| Forest root domain | `ad.shellcore.net` | A subdomain of a domain you own is Microsoft's recommended practice. Avoid .local. |
| NetBIOS name | `SHELLCORE` | Short, readable in logs and prompts. |
| Kerberos realm | `AD.SHELLCORE.NET` | Always the DNS name in upper case. Matters for Linux and Debian tools. |
| Hostnames | `fw01 dc01 dc02 ca01 fs01 sql01 ws01 ws02 lnx01 attacker audit01` | Role plus number. Easy to script against. |
| Daily user account | `sadmin` | Normal user. Email, browsing, documents. Never an admin. |
| Admin accounts | `adm-t0-sadmin adm-t1-sadmin adm-t2-sadmin` | One per tier. Tier 0 = DCs, the CA and AD itself, Tier 1 = servers, Tier 2 = workstations. |
| Service accounts | `svc-<name>` then `gmsa-<name>$` | Start with a classic account so you can attack it, then migrate to a gMSA. |
| Global groups | `GG-<purpose>` | Hold users. Example: `GG-Finance-Users` |
| Domain local groups | `DL-<resource>-<access>` | Hold permissions. Example: `DL-Share-Finance-RW` |
| GPO names | `C-<area>-<purpose>`, `U-<area>-<purpose>` | C = computer settings, U = user settings. Example: `C-Sec-DisableLLMNR` |

> [!IMPORTANT] Updated 2026-12-14
> Tier 0 now explicitly includes the CA. The enterprise root CA can issue a certificate that logs on as
> any user, so whoever administers ca01 controls the domain. The original runbook kept ca01 with the
> Tier 1 servers "for simplicity", and the first audit rated that Critical
> ([finding 1](/findings/)). ca01 now lives in its own Tier 0 OU ([Section 5.1](/build/phase-5-services/)).

## Network segments

Each segment is an isolated libvirt network with no IP address on the host, so it is a pure virtual
switch. OPNsense (fw01) is the only router between segments, which means every inter-segment flow
passes through firewall rules you write. That is real routing and ACL practice for the CCNA as well.

| Segment | libvirt network | Subnet | Gateway | Purpose |
|---|---|---|---|---|
| WAN | `default` | 192.168.122.0/24 | 192.168.122.1 | fw01 uplink only. NAT to the internet through corsair. |
| SERVERS | `lab-servers` | 10.10.10.0/24 | 10.10.10.1 | DCs, CA, file, SQL. Tier 0 and Tier 1. |
| CLIENTS | `lab-clients` | 10.10.20.0/24 | 10.10.20.1 | Windows 11 and Linux clients. Tier 2. |
| ATTACK | `lab-attack` | 10.10.99.0/24 | 10.10.99.1 | Debian. Routed into the lab, never into your home LAN. |
| MGMT | `lab-mgmt` | 10.10.50.0/24 | 10.10.50.1 | audit01. Separate so its traffic to the other segments is forced through fw01. |

## IP plan

| Host | IP | Segment | Notes |
|---|---|---|---|
| fw01 | 192.168.122.x (DHCP), 10.10.10.1, 10.10.20.1, 10.10.99.1, 10.10.50.1 | all | OPNsense. Unbound DNS resolver for the DCs to forward to. |
| dc01 | 10.10.10.10 | SERVERS | Forest root DC, DNS, DHCP, PDC emulator, external NTP source. |
| dc02 | 10.10.10.11 | SERVERS | Second DC, DNS, DHCP failover partner, global catalog. |
| ca01 | 10.10.10.20 | SERVERS | Enterprise root CA. Tier 0. |
| fs01 | 10.10.10.30 | SERVERS | File server, DFS namespace. |
| sql01 | 10.10.10.40 | SERVERS | SQL Server Developer edition. |
| ws01 | 10.10.20.101 (reserved) | CLIENTS | Windows 11 Enterprise. DHCP reservation. |
| ws02 | 10.10.20.102 (reserved) | CLIENTS | Windows 11 Enterprise. DHCP reservation. |
| lnx01 | 10.10.20.50 | CLIENTS | Rocky Linux joined with SSSD. |
| attacker | 10.10.99.10 (lab NIC) | ATTACK | Fresh Debian box; a second NAT NIC carries the internet and the HTB VPN. |
| audit01 | 10.10.50.60 | MGMT | Rocky Linux audit box: nightly Claude Code audit of every VM, read-only (Phase 9). |
| DHCP pool | 10.10.20.100 to 10.10.20.200 | CLIENTS | Served by dc01 through the fw01 DHCP relay. |

## Resource budget

All figures are starting points. Thin clones from golden images mean each new Windows VM starts at a
few GB on disk, not 30 GB. Running the whole domain with the attack and audit boxes needs about 51 GB,
so shut down whatever you are not using.

| VM | vCPU | RAM | Disk (virtual) | Firmware | Phase |
|---|---|---|---|---|---|
| fw01 | 2 | 4 GB | 20 GB | BIOS | 1 |
| dc01 | 2 | 4 GB | 80 GB + 60 GB backup (added in 6.1) | BIOS | 3 |
| dc02 | 2 | 4 GB | 80 GB | BIOS | 3 |
| ws01 / ws02 | 4 each | 4 GB each | 80 GB each | UEFI + Secure Boot + vTPM | 3 |
| ca01 | 2 | 3 GB | 80 GB | BIOS | 5 |
| fs01 | 2 | 4 GB | 80 GB + 100 GB data disk | BIOS | 5 |
| sql01 | 4 | 6 GB | 80 GB | BIOS | 5 |
| lnx01 | 2 | 2 GB | 30 GB | BIOS | 5 |
| attacker | 8 | 8 GB | 60 GB | BIOS | 7 |
| audit01 | 4 | 8 GB | 60 GB | BIOS | 9 |
| **Total if all running** | **36** | **51 GB** | | | |

> [!NOTE] Design choice
> Windows 11 needs UEFI, Secure Boot and a TPM. The servers do not, so they use classic BIOS firmware.
> That choice keeps **virsh snapshots** simple, because libvirt's internal snapshots have historically
> refused VMs that use UEFI NVRAM. For the UEFI clients, this guide uses offline disk snapshots with
> `qemu-img snapshot` instead (see [Operations](/build/operations/)).

## Firewall policy

| From | To | Allow | Why |
|---|---|---|---|
| SERVERS | CLIENTS | All | Remote admin from dc01 to the workstations (WinRM, WMI). |
| SERVERS | WAN | All (OPNsense LAN default rule, below the private-range block) | Updates, activation, DNS forwarding. Tighten later as an exercise. |
| CLIENTS | SERVERS | All, then tighten to AD ports ([Appendix A](/build/appendix-a-ports/)) | Start simple so the domain works, then practice least privilege. |
| CLIENTS | WAN | All | Windows 11 updates and eval activation. |
| ATTACK | SERVERS, CLIENTS | All | It is your pentest range. |
| ATTACK | WAN | Block | Keeps attack traffic inside the lab. Debian reaches the internet on its own NAT NIC. |
| MGMT (audit01) | SERVERS, CLIENTS | All, so audit01 can domain-join and collect; tighten later to DNS 53, Kerberos 88/464, LDAP/LDAPS 389/636, SMB 445, WinRM 5985/5986 and SSH 22 | audit01 collects evidence from every VM for the Phase 9 review. On its own segment so this traffic actually crosses fw01. |
| MGMT (audit01) | corsair's Ollama (192.168.122.1, TCP 11434) and WAN | TCP 11434 to the host; all to the internet | The local model on corsair, and cloud LLMs. |
| SERVERS, CLIENTS, MGMT | Every private range (`RFC1918`): your home LAN, the host bridge and the lab segments not allowed above | Block, placed above the WAN allow rules | The WAN NAT can otherwise reach your home network and the host. ATTACK gets the same effect from its final block-all rule. |
| CLIENTS, ATTACK, MGMT | This Firewall (the OPNsense GUI) | Block, above the allow rules | Keeps the GUI reachable from SERVERS only, as the row below intends. |
| any | fw01 GUI | SERVERS only (default anti-lockout on LAN) | Manage the firewall from a server VM's browser. |

[Section 2.1](/build/phase-2-golden-images/#per-interface-rules) turns this policy into the exact rules,
interface by interface.

> [!IMPORTANT] Updated 2026-12-14
> This table now matches the rules in Section 2.1. The old version disagreed with them: it said SERVERS
> passes "All" to any and MGMT "starts as Pass any", while 2.1 already gave both segments specific passes
> followed by a private-range block. It also named only the home LAN in the private-range block, where
> 2.1 blocks every RFC 1918 range. fw01's real rule set follows 2.1, apart from the drift below.

> [!WARNING] Lab drift (2026-12-14)
> fw01 doesn't have the private-range block yet. It has no `RFC1918` alias, and SERVERS, CLIENTS and MGMT
> each block only `Home_LAN`. So every lab segment can reach audit01's SSH and corsair's Ollama, which
> should be reachable from MGMT only. The design above is correct; the lab needs to catch up. See
> [the firewall review](/firewall/).
