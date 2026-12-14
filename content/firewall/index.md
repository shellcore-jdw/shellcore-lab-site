---
title: Firewall
description: A review of fw01, the OPNsense firewall between every lab segment, against the runbook's rules, and the tests that proved two gaps.
sources:
  - title: fw01 configuration review (2026-12-14)
    note: the raw review this page is edited from
  - title: Lab journal (session log, 2026-12-14, sections 5.18–5.19)
    note: how the review was done and what followed
  - title: AD Lab Build Runbook (my own build document)
    note: Lab design (firewall policy table), 1.2–1.4 fw01, 2.1 per-interface rules and aliases, 9.2 audit01's temporary NIC, Appendix A (AD ports)
  - title: OPNsense documentation, Firewall (rule order, quick/first match)
    url: https://docs.opnsense.org/manual/firewall.html
  - title: OPNsense documentation, Aliases
    url: https://docs.opnsense.org/manual/aliases.html
  - title: OPNsense documentation, Updates
    url: https://docs.opnsense.org/manual/updates.html
---

fw01 is the only router between the lab's four networks, so every tier boundary on the
network depends on its rules. After the host fixes, I exported fw01's configuration, removed the
secrets on audit01 (password hashes, keys, certificates), and had Claude review it against my
runbook. Claude then proved the important findings with plain TCP connection tests from a
workstation and a DC, as svc-audit. Nothing on the firewall was changed by the review.

## How the rules are meant to work

The runbook gives every segment the same shape. OPNsense evaluates rules top to bottom, and the
first match wins, so order is everything:

1. Block the firewall's own admin ports (except where admin is meant to happen).
2. **Pass** only what this segment needs inside the lab.
3. **Block anything to a private address range** (an `RFC1918` alias: `10.0.0.0/8`,
   `172.16.0.0/12`, `192.168.0.0/16`).
4. **Pass** everything else, which by now can only be the internet.

Step 3 is the one that keeps "allow internet" from quietly meaning "allow everything else in the
lab, and my home network too".

## Findings

| # | Severity | Finding | Status |
|---|---|---|---|
| 1 | High | The RFC1918 block rules are missing on SERVERS, CLIENTS and MGMT | Drift from the runbook |
| 2 | High | audit01's temporary NAT network card is still attached | Drift from the runbook |
| 3 | Medium | CLIENTS → SERVERS passes every port | By design for now (planned tightening) |
| 4 | Medium | MGMT → lab passes every port | By design for now (planned tightening) |
| 5 | Low | The firewall's admin GUI is reachable from every server | By design |
| 6 | Low | No rule logging, local logs only, IDS off | Open |
| 7 | Info | DNS resolver, WAN side, the ATTACK segment | Mostly good |
| 8 | Medium | Firmware five months out of date, update checks never run | Open |

### 1. High: no RFC1918 blocks, so "internet" meant "everywhere"

**What was wrong.** The `RFC1918` alias didn't exist. Each segment blocked only my home LAN, then
passed "any". So the internet rule also passed traffic to the *other lab segments* and to the
virtualisation host's own network.

**Proof.** TCP connection tests, run over SSH as svc-audit with a 2.5-second timeout:

| From | audit01 SSH (MGMT) | audit01 SSH (host network) | Host's Ollama API | Host SSH | fw01 GUI |
|---|---|---|---|---|---|
| ws01 (Tier 2) | **open** | **open** | **open** | closed | closed |
| dc01 (Tier 0) | **open** | **open** | **open** | closed | open (by design) |

**Why it matters.**
- **A Tier 2 workstation could reach audit01.** audit01 holds the audit account's Kerberos keytab
  and an SSH key that logs into every Windows host. It's the most connected machine in the lab, and
  a compromised workstation could knock on its door.
- **Every segment could reach the host's local AI model server (Ollama).** It has no
  authentication, and the runbook opens it to the management network only.
- Servers could open connections into the management and attack segments, which the runbook says
  they never need.

**Fix.** Create the alias, then add a logged `Block → RFC1918` rule on each segment, positioned
*after* the rules that pass what the segment needs and *before* the internet rule. On SERVERS,
the pass to CLIENTS must stay above it, because Tier 1 and Tier 2 admin work runs over WinRM from
dc01. Afterwards, rerun the table: everything should be closed except dc01 → fw01 GUI.

### 2. High: the "throwaway" network card that stayed

**What was wrong.** While building audit01, the runbook attaches a second network card on the
host's NAT network, purely so I can SSH in from the host during setup. It then says to detach it
in a way that makes it disappear on the next power-off, "so it is gone … and never lands in the
clean-audited snapshot". It was still attached, with its own default route. That's a path in and
out of audit01 that doesn't cross fw01 at all.

**Why it matters.** Combined with finding 1, every lab segment could reach audit01 through it. It
also accepted password logons for my admin account on audit01.

**Fix.** Before the next snapshot, check whether the card is in the VM's *saved* configuration
(`virsh domiflist audit01 --inactive`). If it is, it will be in the snapshot, so remove it there.
Detach it whenever it isn't needed, and ideally switch that login to keys only.

### 3 and 4. Medium, by design for now: whole-segment "any" rules

CLIENTS → SERVERS and MGMT → lab pass every port. The tier GPOs still stop logons, but the network
doesn't limit what a compromised workstation can *talk to*: WinRM, RDP, SMB and RPC on the DCs and
the CA. Both are the runbook's documented starting points, with a planned "tighten later" exercise:

- **CLIENTS → SERVERS:** only what AD and the services need (from the runbook's AD ports appendix).
  DCs on DNS, Kerberos, NTP, RPC, LDAP/LDAPS, SMB and Global Catalog; fs01 on SMB; sql01 on 1433;
  ca01 on RPC plus its fixed enrolment port.
- **MGMT → lab:** the audit protocols only (DNS, Kerberos, LDAP, SMB, WinRM, SSH), and from
  audit01's address only, not the whole subnet.

### 5. Low, by design: the GUI is reachable from every server

The default anti-lockout rule exposes the GUI on the SERVERS side, as the runbook intends: "manage
the firewall from a server VM's browser". That includes Tier 1 servers, so a compromised file
server can reach the login page of the device that enforces the tiers. SSH on fw01 is off and the
GUI is HTTPS only, which helps. The tighter option is an alias for the admin host(s) only, with the
anti-lockout rule disabled. Do that from the VM console, so a mistake can't lock you out.

### 6. Low: nobody would see a violation

No rule logs anything, logs stay on fw01, and the IDS is off. The fix: turn logging on for the new
RFC1918 and GUI block rules, since those are exactly the ones that record tier violations. Ship
logs off the box later. The IDS can wait for the attack phase, where detections are the point.

### 7. Info

- **WAN:** no inbound pass rules, no port forwards, private and bogon networks blocked. Good.
- **ATTACK** matches the runbook exactly: it can reach the lab segments and nothing else.
- **DNS resolver:** runs on fw01. Firewall rules decide who may query it. DNSSEC validation is off
  and worth enabling.

### 8. Medium: firmware

fw01 was on OPNsense 26.7, last updated in July, and had **never** checked for updates, so it had
five months of minor releases to catch up on. The OPNsense docs install those from *System ‣
Firmware ‣ Status ‣ Check for updates*. A firewall whose GUI every server can reach (finding 5)
shouldn't be that far behind.
The fix is to snapshot fw01, update, reboot, and recheck routing and the DHCP relay.

## Correction: checksum offload

The first version of this review said the backup didn't contain the checksum-offload setting. It
does; I had searched the wrong section. Under the interface settings, hardware checksum offload is
still **enabled**, while segmentation and large-receive offload are disabled. The runbook
([Section 2.1](/build/phase-2-golden-images/)) disables all three on virtio NICs. Traffic works today,
but it's drift. The fix: tick **Hardware CRC** under Interfaces > Settings, then reboot fw01.

## What this review couldn't see

A configuration backup isn't runtime state. Live connection states, the compiled packet-filter
rules, gateway status and logs weren't checked. The connection tests above stand in for the most
important part of that.

## Why this matters beyond the lab

The Windows tiering was solid after the [fixes](/fixes/). The network underneath it had a
default-allow path straight to the most trusted machine in the lab. Identity controls and network
controls have to agree, and it takes an actual connection test to show where they don't.
