---
title: Phase 3. Build the forest
description: Two domain controllers, DNS that finds itself after a reboot, DHCP that survives losing a DC, and the first workstations joined through the firewall.
weight: 50
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 3, sections 3.1–3.5, and Checkpoint 3
  - title: Microsoft Learn, Install Active Directory Domain Services
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/deploy/install-active-directory-domain-services--level-100-
  - title: Microsoft Learn, Virtualized domain controller architecture (VM-Generation ID and USN rollback)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/get-started/virtual-dc/virtualized-domain-controller-architecture
  - title: Microsoft Learn, Recommendations for DNS client settings on domain controllers
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/best-practices-for-dns-client-settings
  - title: Microsoft Learn, Windows Time service
    url: https://learn.microsoft.com/en-us/windows-server/networking/windows-time-service/windows-time-service-top
  - title: Microsoft Learn, Enable Active Directory Recycle Bin
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/get-started/adac/active-directory-recycle-bin
  - title: Microsoft Learn, Redirect the users and computers containers
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/redirect-users-computers-containers
  - title: Microsoft Learn, DHCP failover in Windows Server
    url: https://learn.microsoft.com/en-us/windows-server/networking/technologies/dhcp/dhcp-failover
  - title: OPNsense documentation, DHCrelay
    url: https://docs.opnsense.org/manual/dhcrelay.html
---

At the end of [Phase 2](/build/phase-2-golden-images/) I had two sysprepped base disks and a firewall.
Phase 3 turns them into a working domain: `ad.shellcore.net` on two domain controllers, internal DNS,
DHCP for the CLIENTS segment, an empty OU skeleton, and two Windows 11 workstations joined. Everything
in later phases depends on this being healthy, so the phase ends with a hard checkpoint and a snapshot.

| Step | What I built | Why it matters later |
|---|---|---|
| 3.1 | dc01: forest root, DNS, time, Recycle Bin | Every other machine finds the domain through it |
| 3.2 | OU skeleton, default containers redirected | GPOs can't link to the built-in containers |
| 3.3 | DHCP on dc01, authorized in AD | CLIENTS gets addresses from AD, not the firewall |
| 3.4 | dc02, replication, DHCP failover, relay on fw01 | Losing one DC is survivable (Phase 6 tests that) |
| 3.5 | ws01 and ws02 joined, reserved addresses | Real clients for GPO, LAPS and attack work |

## 3.1 dc01: the first domain controller

### The VM-Generation ID, before anything else

Each DC is created from the server base disk as a thin clone with one extra libvirt option:
`--metadata genid_enable=yes`. It gives the VM a **VM-Generation ID**, a value the hypervisor
changes whenever the VM is reverted to a snapshot.

This matters because the lab runs on snapshots. If a DC is rolled back without Windows knowing, it
replays old update sequence numbers (USNs), and its partners quietly ignore its changes. That's
**USN rollback**, and it corrupts replication silently. With a generation ID, Windows notices the
change after a revert and protects the domain itself (Microsoft's virtualized-DC architecture
describes the mechanism). Every DC in the lab gets it, and I check it straight away:

```bash
sudo virsh dumpxml dc01 | grep genid      # must print a <genid> line
```

If that prints nothing, the `virt-install` version is too old. The fix is to add `<genid/>` below
the `<uuid>` line with `virsh edit` while the VM is shut off.

> [!IMPORTANT]
> Even with a generation ID, I snapshot and revert dc01 and dc02 **together**, ideally shut down, so
> they agree on the state of the directory. The generation ID makes a single-DC revert survivable, but
> a matched pair is cleaner. [Phase 6](/build/phase-6-recovery/) reverts dc02 alone on purpose to watch
> the protection work, and the [operations](/build/operations/) notes repeat the rule.

### Promote it

After the first-run setup and a rename, dc01 gets a static address (`10.10.10.10`, gateway fw01 at
`.1`) and is promoted into a new forest:

```powershell
Install-WindowsFeature -Name AD-Domain-Services -IncludeManagementTools
Install-ADDSForest -DomainName "ad.shellcore.net" -DomainNetbiosName "SHELLCORE" -InstallDns `
  -SafeModeAdministratorPassword (Read-Host -AsSecureString "DSRM password")
```

Two passwords matter here, and both get written down. The local Administrator password becomes the
**domain** Administrator password once the forest exists. The **DSRM** (Directory Services Restore
Mode) password is the only way into a DC's offline repair mode, and Phase 6 needs it.

### DNS that the domain can live on

After promotion, dc01 points its DNS client at itself, forwards anything it doesn't know to fw01,
and gets reverse zones for every lab segment (SERVERS, CLIENTS, MGMT, ATTACK), replicated
forest-wide. Then three lookups prove it works:

```powershell
Resolve-DnsName -Name dc01.ad.shellcore.net
Resolve-DnsName -Name www.microsoft.com                                   # forwarding works
Resolve-DnsName -Name _ldap._tcp.dc._msdcs.ad.shellcore.net -Type SRV     # how clients find a DC
```

The SRV lookup is the one I learned to check first. Clients find a domain controller by looking up
that record, so when it fails, nothing AD-related works and the error messages rarely say why.

> [!NOTE]
> Promotion leaves IPv6 on, with `::1` as the loopback DNS server. That's correct. Turning IPv6 off on
> a DC is a common "fix" that causes its own problems.

### Time

Kerberos rejects tickets when clocks are more than five minutes apart, so time is part of
authentication. Every domain member syncs from the domain hierarchy. The one exception, as Microsoft's
Windows Time documentation describes, is the forest root's **PDC emulator**, which syncs from an external
source. On dc01 (the PDC emulator) that's `w32tm /config /manualpeerlist:... /syncfromflags:manual
/reliable:yes`, then `w32tm /query /source` to confirm it's using the pool and not the local clock.

### Recycle Bin on day one

```powershell
Enable-ADOptionalFeature -Identity "Recycle Bin Feature" -Scope ForestOrConfigurationSet `
  -Target "ad.shellcore.net" -Confirm:$false
```

The AD Recycle Bin can't restore anything deleted **before** it was turned on, and enabling it
can't be undone (Microsoft's documentation says so plainly). So it's on from the first hour.
Phase 6 uses it, and the audit later reported the restores as "who did this?" until it was told
they're [planted drills](/findings/).

> [!TIP]
> `dcdiag /q` prints only errors, but a brand-new DC fails two event-log tests for harmless reasons:
> SystemLog (boot-time noise such as Secure Boot certificate events) and DFSREvent (event 1202, the
> DFSR service starting before AD is ready, cleared by event 4602 minutes later). Both scan the last 24
> hours, so they stay red for a day. I check real SYSVOL health with `net share` (SYSVOL and NETLOGON
> must be listed), not with those two tests.

## 3.2 The OU skeleton

The domain's built-in `Users` and `Computers` containers are **containers, not OUs**, and Group
Policy can't be linked to them. So before any machine joins, I build the structure everything
else hangs off:

```text
ad.shellcore.net
├── Corp
│   ├── Users          (department OUs added in Phase 4)
│   ├── Groups
│   ├── Workstations
│   ├── Servers
│   └── Service Accounts
└── Admin
    ├── Tier0  ── Accounts, Groups
    ├── Tier1  ── Accounts, Groups
    └── Tier2  ── Accounts, Groups
```

Then two old commands change where new objects land by default:

```powershell
redircmp "OU=Workstations,OU=Corp,DC=ad,DC=shellcore,DC=net"
redirusr "OU=Users,OU=Corp,DC=ad,DC=shellcore,DC=net"
```

Now a workstation that joins the domain lands straight in `OU=Workstations` and picks up its GPOs
at the first boot, instead of sitting unmanaged in `CN=Computers` until someone moves it.

## 3.3 DHCP on dc01

The CLIENTS segment gets its addresses from AD-integrated DHCP on the DCs, not from the firewall.
The scope hands out `10.10.20.100`–`.200`, with fw01 as the router and the DCs as DNS servers.

The detail that catches people is **authorization**. A Windows DHCP server in a domain won't hand
out a single lease until it's authorized in AD. That's a guard against rogue Windows DHCP servers.
Order matters:

```powershell
Install-WindowsFeature -Name DHCP -IncludeManagementTools
Add-DhcpServerSecurityGroup
Add-DhcpServerInDC -DnsName "dc01.ad.shellcore.net" -IPAddress 10.10.10.10   # authorize first
Restart-Service -Name DHCPServer                                              # then restart
```

Restart before authorizing and the service logs events 1046 and 1059 ("not authorized, stopped
servicing clients") and sits idle until its next check. The good sign is event **1044** (authorized
to start). Events 1035 and 1036 (can't create the DHCP local groups) are a DC quirk, because a DC has
no local account database. They stop once `Add-DhcpServerSecurityGroup` has run.

## 3.4 dc02: the second domain controller

dc02 is built the same way, generation ID included, and promoted with `Install-ADDSDomainController`
into the existing domain.

### DNS: partner first, self second

After dc02 is promoted, each DC points at **its partner first and itself second**:

| DC | DNS servers |
|---|---|
| dc01 | 10.10.10.11, 127.0.0.1 |
| dc02 | 10.10.10.10, 127.0.0.1 |

The point is restarts. A DC that looks only at itself can come up before its own DNS service is
ready, fail to find the domain, and sit in a degraded state. Pointing at the partner first avoids a
DC that can only find itself. DNS forwarders are stored per server, not in AD, so dc02 needs its own
forwarder to fw01.

### Verify replication

```powershell
repadmin /replsummary          # 0 failures is the only acceptable answer
repadmin /showrepl
Get-ADDomainController -Filter * | Select-Object Name,IPv4Address,IsGlobalCatalog,Site
```

> [!WARNING]
> `dcdiag /e` (enterprise-wide) reads every DC's event logs remotely, so a fresh dc02 can fail with
> error `0x6ba`, "the RPC server is unavailable". That's dc02's host firewall blocking remote log reads,
> not a replication fault. `repadmin` has already proved replication is fine. Run `dcdiag /q` locally on
> dc02, or enable the *Remote Event Log Management* firewall rules on both DCs so `/e` comes back clean.

### DHCP failover and the relay

dc02 gets the DHCP role too, and the two servers share the scope in a **50/50 load-balance**
failover relationship (`Add-DhcpServerv4Failover`, with a shared secret entered at a prompt). If
either DC dies, the other keeps handing out leases.

Clients on CLIENTS broadcast for DHCP, and broadcasts don't cross a router. So fw01 runs a **DHCP
relay**, the same idea as `ip helper-address` on a Cisco interface. It catches the broadcast on
CLIENTS and forwards it as unicast to the DCs. In current OPNsense, DHCrelay is its own menu item
with two parts:

1. **Destination** `dc-dhcp`: both DCs, `10.10.10.10,10.10.10.11`, in one entry.
2. **Relay** on the CLIENTS interface, pointing at that destination.

OPNsense allows one relay per interface, which is why both servers go into a single destination
rather than two relays. I waited until dc02 and failover existed before setting this up, so both
DCs went in at once.

## 3.5 Join the first clients

ws01 and ws02 are thin clones of the Windows 11 base, each with its own UEFI variables, Secure Boot
and an emulated TPM 2.0. Windows 11 insists on a local account at first-run setup, so I create a
throwaway one called `setup` (the base image's `labadmin` name is already taken).

Before joining, two checks prove the network path works end to end:

```powershell
ipconfig /all                       # an address in .100–.200, DNS 10.10.10.10 and .11
nltest /dsgetdc:ad.shellcore.net    # names a domain controller
Add-Computer -DomainName "ad.shellcore.net" -NewName "WS01" -Credential "SHELLCORE\Administrator" -Restart
```

An address in the scope range proves the lease came **through the fw01 relay**. If either check
fails, I stop and troubleshoot DHCP rather than joining a half-working client.

### Fixed addresses without typing MACs

After both workstations reboot with their new names, dc01 turns their leases into reservations
(`ws01` → `.101`, `ws02` → `.102`). The loop reads each client's ID from its current lease, so I
never type a MAC address by hand. If it complains the client ID is null, the lease still carries the
old random `DESKTOP-…` name. Wait a minute and run it again.

> [!WARNING]
> DHCP failover **doesn't replicate reservations or option changes by itself**. After any reservation
> or option edit on dc01, run `Invoke-DhcpServerv4FailoverReplication -Name "dc01-dc02" -Force`, or
> dc02 hands out a different answer the day dc01 is down.

### Delete the setup account

Finally, signed in as the local `labadmin`, each workstation renews onto its reserved address and
the `setup` account is deleted, with its profile:

```powershell
ipconfig /release; ipconfig /renew
Remove-LocalUser -Name setup
Get-CimInstance Win32_UserProfile | Where-Object LocalPath -like '*\setup' | Remove-CimInstance
nltest /sc_verify:ad.shellcore.net     # the machine's secure channel to the domain is healthy
```

This isn't tidiness. Leave `setup` behind and every clone carries an unmanaged local admin with the
same password. That's exactly the weakness [Windows LAPS](/build/phase-4-policy/) removes and Phase 7
attacks.

> [!NOTE]
> **What the audit later found.** The workstations stayed clean of `setup`, but ws02 turned out to
> have a different extra local admin, `labuser`, with "password not required" set. Nothing in the
> runbook creates it, so it was recorded as **drift**. The Tier 2 fix disabled it and took it out of
> Administrators. See [Findings](/findings/).

## Checkpoint 3

Before Phase 4, all of this has to be true:

- `repadmin /replsummary` shows 0 failures, and `dcdiag` passes its functional tests (the known
  SystemLog, DFSREvent and `0x6ba` noise doesn't count).
- The SRV record resolves from ws01.
- Both DCs are global catalogs.
- ws01 and ws02 got leases through fw01 and are in `OU=Workstations`.
- `w32tm` on dc01 shows an external NTP source.
- A snapshot named `phase3-healthy` exists for all five VMs.

The snapshot is taken with everything shut down, in order: workstations, then DCs, then the
firewall, waiting for each group to power off. Snapshots of powered-off VMs are consistent, with no
half-written database to recover on the next boot.

Next: [Phase 4, identity](/build/phase-4-identity/): tiered admin accounts, users at scale, AGDLP and
password policy.
