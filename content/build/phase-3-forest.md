---
title: Phase 3. Build the forest
linkTitle: '3. Build the forest'
description: dc01 and dc02 with DNS, time, the Recycle Bin, the OU skeleton, DHCP with failover through the fw01 relay, and the first two workstations joined.
weight: 50
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 3, sections 3.1–3.5 and Checkpoint 3 (pages 26–34 of the PDF)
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

## 3.1 dc01: first domain controller

Create dc01 from the server base. The `--metadata genid_enable=yes` line gives it a **VM-Generation
ID**. When a DC's VM is reverted to a snapshot, the hypervisor changes this ID, Windows notices, and the
DC protects the domain from **USN rollback** (a reverted DC replaying stale changes). Without it,
reverting one DC on its own can silently corrupt replication. Every DC in this guide gets it.

```bash {title="corsair"}
sudo qemu-img create -f qcow2 \
  -b /var/lib/libvirt/images/base-ws2025.qcow2 -F qcow2 \
  /var/lib/libvirt/images/dc01.qcow2
sudo virt-install \
  --name dc01 \
  --memory 4096 \
  --vcpus 2 \
  --cpu host-passthrough \
  --machine q35 \
  --metadata genid_enable=yes \
  --disk path=/var/lib/libvirt/images/dc01.qcow2,format=qcow2,bus=virtio \
  --network network=lab-servers,model=virtio \
  --os-variant win2k25 \
  --graphics spice \
  --video virtio \
  --import \
  --noautoconsole
sudo virsh dumpxml dc01 | grep genid
virt-viewer --reconnect --wait --connect qemu:///system dc01
```

The `grep` must print a `<genid>` line. If it prints nothing, your virt-install is too old for that
option. Wait for the first-run setup screen, run `sudo virsh shutdown dc01` and wait until
`sudo virsh list --all` shows it shut off, then run `sudo virsh edit dc01`, add `<genid/>` on its own
line directly below the `<uuid>` line, save, and `sudo virsh start dc01`.

Finish the first-run setup and set the local Administrator password. That password becomes the domain
Administrator password once the forest exists.

```powershell {title="dc01"}
Rename-Computer -NewName DC01 -Restart
```

```powershell {title="dc01 (after the rename reboot)"}
New-NetIPAddress -InterfaceAlias "Ethernet" -IPAddress 10.10.10.10 -PrefixLength 24 `
  -DefaultGateway 10.10.10.1
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 10.10.10.1
Set-TimeZone -Id "Eastern Standard Time"
Install-WindowsFeature -Name AD-Domain-Services -IncludeManagementTools
Install-ADDSForest `
  -DomainName "ad.shellcore.net" `
  -DomainNetbiosName "SHELLCORE" `
  -InstallDns `
  -SafeModeAdministratorPassword (Read-Host -AsSecureString "DSRM password")
```

Write the DSRM password down. You need it in [Phase 6](/build/phase-6-recovery/). The server reboots
on its own. Log in as `SHELLCORE\Administrator`.

### DNS after promotion

```powershell {title="dc01"}
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 127.0.0.1
Add-DnsServerForwarder -IPAddress 10.10.10.1 -PassThru
Add-DnsServerPrimaryZone -NetworkId "10.10.10.0/24" -ReplicationScope Forest
Add-DnsServerPrimaryZone -NetworkId "10.10.20.0/24" -ReplicationScope Forest
Add-DnsServerPrimaryZone -NetworkId "10.10.99.0/24" -ReplicationScope Forest
Add-DnsServerPrimaryZone -NetworkId "10.10.50.0/24" -ReplicationScope Forest
Add-DnsServerResourceRecordA -ZoneName "ad.shellcore.net" -Name "fw01" `
  -IPv4Address 10.10.10.1 -CreatePtr
Resolve-DnsName -Name dc01.ad.shellcore.net
Resolve-DnsName -Name www.microsoft.com
Resolve-DnsName -Name _ldap._tcp.dc._msdcs.ad.shellcore.net -Type SRV
```

The SRV lookup is how every client finds a domain controller. If it fails, nothing else in the domain
will work. Learn to check it first when anything AD-related breaks.

Promotion leaves IPv6 enabled with a loopback DNS of `::1`, which is correct; do not disable IPv6 on a
DC. If `dcdiag` flags IPv6 DNS, set the adapter's IPv6 DNS to `::1` rather than turning IPv6 off.

### Time

Kerberos rejects tickets when clocks differ by more than 5 minutes. The PDC emulator is the domain's
time source, and it should sync from outside:

```powershell {title="dc01"}
w32tm /config /manualpeerlist:"0.us.pool.ntp.org,0x8 1.us.pool.ntp.org,0x8" `
  /syncfromflags:manual /reliable:yes /update
Restart-Service -Name w32time
w32tm /resync /rediscover
w32tm /query /status
w32tm /query /source
```

### Recycle Bin and health

```powershell {title="dc01"}
Enable-ADOptionalFeature -Identity "Recycle Bin Feature" -Scope ForestOrConfigurationSet `
  -Target "ad.shellcore.net" -Confirm:$false
Get-ADForest | Format-List Name,ForestMode,SchemaMaster,DomainNamingMaster
Get-ADDomain | Format-List Name,DomainMode,PDCEmulator,RIDMaster,InfrastructureMaster
dcdiag /q
```

Enable the AD Recycle Bin on day one. It cannot restore anything deleted before it was turned on.
`dcdiag /q` prints only errors, so no output is good output.

> [!NOTE]
> **Expect some benign dcdiag noise.** On a freshly promoted DC, `dcdiag` often fails two **event-log**
> tests that are not health problems. **SystemLog** trips on benign entries (Secure Boot certificate
> events, a one-time netprofm crash or a DCOM 10010 timeout at boot). **DFSREvent** trips on the DFSR
> startup race, event 1202 (DFSR starts before this DC's own AD answers), which clears when the 4602
> SYSVOL-ready event follows minutes later. Both tests scan the last 24 hours, so they stay red until
> those events age out. Check real SYSVOL health with `net share` (SYSVOL and NETLOGON present) and DFSR
> event 4602 instead. The one DFSR event that does need action is **2213** after an unclean shutdown,
> which halts SYSVOL ([Appendix C](/build/appendix-c-troubleshooting/), and the shutdown rule in
> [Operations](/build/operations/)).

## 3.2 Base OU structure

Create the skeleton now so joined machines land in the right place. Phase 4 fills it in.

```powershell {title="dc01"}
$base = "DC=ad,DC=shellcore,DC=net"
New-ADOrganizationalUnit -Name "Corp" -Path $base
foreach ($ou in "Users","Groups","Workstations","Servers","Service Accounts") {
  New-ADOrganizationalUnit -Name $ou -Path "OU=Corp,$base"
}
New-ADOrganizationalUnit -Name "Admin" -Path $base
foreach ($tier in "Tier0","Tier1","Tier2") {
  New-ADOrganizationalUnit -Name $tier -Path "OU=Admin,$base"
  foreach ($sub in "Accounts","Groups") {
    New-ADOrganizationalUnit -Name $sub -Path "OU=$tier,OU=Admin,$base"
  }
}
# Tier 0 member servers (ca01) live under the Tier 0 OU, not with the Tier 1 servers in OU=Corp
New-ADOrganizationalUnit -Name "Servers" -Path "OU=Tier0,OU=Admin,$base"
redircmp "OU=Workstations,OU=Corp,$base"
redirusr "OU=Users,OU=Corp,$base"
Get-ADOrganizationalUnit -Filter * | Sort-Object DistinguishedName | Select-Object DistinguishedName
```

> [!IMPORTANT] Updated 2026-12-14
> Added `OU=Servers,OU=Tier0,OU=Admin`. The old runbook put ca01 in `OU=Servers,OU=Corp` "for
> simplicity", next to fs01 and sql01. That made Tier 1 admins local admins on the enterprise root CA,
> which effectively gave Tier 1 control of the domain: the first audit's only Critical finding
> ([finding 1](/findings/)). ca01 now joins this OU in [5.1](/build/phase-5-services/), and the Tier 0
> server GPOs are linked here in [4.5](/build/phase-4-policy/#45-group-policy).

`redircmp` and `redirusr` change where new computers and users are created by default, instead of the
generic Computers and Users containers, which cannot have Group Policy linked to them.

## 3.3 DHCP on dc01

```powershell {title="dc01"}
Install-WindowsFeature -Name DHCP -IncludeManagementTools
Add-DhcpServerSecurityGroup
Add-DhcpServerInDC -DnsName "dc01.ad.shellcore.net" -IPAddress 10.10.10.10
Restart-Service -Name DHCPServer
Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\ServerManager\Roles\12" `
  -Name ConfigurationState -Value 2
Add-DhcpServerv4Scope -Name "CLIENTS" -StartRange 10.10.20.100 -EndRange 10.10.20.200 `
  -SubnetMask 255.255.255.0 -LeaseDuration 8.00:00:00 -State Active
Set-DhcpServerv4OptionValue -ScopeId 10.10.20.0 -Router 10.10.20.1 `
  -DnsServer 10.10.10.10 -DnsDomain "ad.shellcore.net"
Get-DhcpServerInDC
Get-DhcpServerv4Scope
```

A Windows DHCP server in a domain refuses to hand out leases until it is **authorized** in AD
(`Add-DhcpServerInDC`). That prevents rogue Windows DHCP servers. Authorize **before** the service
restart, as ordered above: restart it while still unauthorized and it logs events 1046 and 1059 (not
authorized, stopped servicing clients) and sits idle until the next re-check. If you hit that,
`Restart-Service -Name DHCPServer` once authorized clears it, and you want event 1044 (authorized to
start) in the System log. Events 1035 and 1036 (cannot create the DHCP local groups) are a DC quirk, it
has no local SAM, and stop once `Add-DhcpServerSecurityGroup` has run. The registry line only clears
the Server Manager reminder. The DHCP relay on fw01 waits until 3.4, after dc02 and failover exist, so
both DCs go into one relay destination at once.

## 3.4 dc02: second domain controller

Create dc02 the same way as dc01, generation ID included:

```bash {title="corsair"}
sudo qemu-img create -f qcow2 \
  -b /var/lib/libvirt/images/base-ws2025.qcow2 -F qcow2 \
  /var/lib/libvirt/images/dc02.qcow2
sudo virt-install \
  --name dc02 \
  --memory 4096 \
  --vcpus 2 \
  --cpu host-passthrough \
  --machine q35 \
  --metadata genid_enable=yes \
  --disk path=/var/lib/libvirt/images/dc02.qcow2,format=qcow2,bus=virtio \
  --network network=lab-servers,model=virtio \
  --os-variant win2k25 \
  --graphics spice \
  --video virtio \
  --import \
  --noautoconsole
sudo virsh dumpxml dc02 | grep genid
virt-viewer --reconnect --wait --connect qemu:///system dc02
```

Finish first-run setup and set the local Administrator password, then:

```powershell {title="dc02"}
Rename-Computer -NewName DC02 -Restart
```

```powershell {title="dc02 (after the rename reboot)"}
New-NetIPAddress -InterfaceAlias "Ethernet" -IPAddress 10.10.10.11 -PrefixLength 24 `
  -DefaultGateway 10.10.10.1
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 10.10.10.10
Set-TimeZone -Id "Eastern Standard Time"
Install-WindowsFeature -Name AD-Domain-Services -IncludeManagementTools
Install-ADDSDomainController `
  -DomainName "ad.shellcore.net" `
  -InstallDns `
  -Credential (Get-Credential "SHELLCORE\Administrator") `
  -SafeModeAdministratorPassword (Read-Host -AsSecureString "DSRM password")
```

After dc02 reboots, point each DC at its partner first and itself second. That is Microsoft's guidance,
and it avoids a DC that can only find itself after a restart:

```powershell {title="dc02"}
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 10.10.10.10,127.0.0.1
Add-DnsServerForwarder -IPAddress 10.10.10.1 -PassThru
```

```powershell {title="dc01"}
Set-DnsClientServerAddress -InterfaceAlias "Ethernet" -ServerAddresses 10.10.10.11,127.0.0.1
Set-DhcpServerv4OptionValue -ScopeId 10.10.20.0 -DnsServer 10.10.10.10,10.10.10.11
```

Forwarders are stored per server, not in AD, which is why dc02 needs its own.

### Verify replication

```powershell {title="dc01"}
repadmin /replsummary
repadmin /showrepl
dcdiag /e /q
Get-ADDomainController -Filter * | Select-Object Name,IPv4Address,IsGlobalCatalog,Site
```

`dcdiag /e` runs enterprise-wide and remote-reads each DC's event logs, so a freshly promoted dc02 may
fail DFSREvent, KccEvent or SystemLog with **error 0x6ba, the RPC server is unavailable**. That is
dc02's host firewall blocking remote log reads, not a replication problem: the repadmin output above
already proved replication is healthy. Confirm dc02 by running `dcdiag /q` locally on it, and to make
`/e` scans clean run `Enable-NetFirewallRule -DisplayGroup "Remote Event Log Management"` on each DC.

### DHCP failover

```powershell {title="dc02"}
Install-WindowsFeature -Name DHCP -IncludeManagementTools
Add-DhcpServerSecurityGroup
Add-DhcpServerInDC -DnsName "dc02.ad.shellcore.net" -IPAddress 10.10.10.11
Restart-Service -Name DHCPServer
```

```powershell {title="dc01"}
Add-DhcpServerv4Failover -Name "dc01-dc02" -PartnerServer "dc02.ad.shellcore.net" `
  -ScopeId 10.10.20.0 -LoadBalancePercent 50 -SharedSecret (Read-Host "Shared secret")
Get-DhcpServerv4Failover
```

Now set up the DHCP relay on fw01, which forwards CLIENTS broadcasts to both DCs. It is its own menu
item since OPNsense 24.1.6, no longer under DHCPv4. In the fw01 GUI:

1. **Services > DHCRelay > Destinations > Add**: Name `dc-dhcp`, Server `10.10.10.10,10.10.10.11`
   (comma-separated, both DCs). Save.
2. **Services > DHCRelay > Relays > Add**: Enabled, Interface **CLIENTS**, Destination `dc-dhcp`, Agent
   Information unchecked. Save, then **Apply**.

Only one relay per interface is allowed, which is why both server IPs go in the single destination, not
two relays. The relay is the same idea as `ip helper-address` on a Cisco interface: a broadcast on one
segment is forwarded as unicast to a DHCP server on another.

## 3.5 Join the first clients

Build ws01 and ws02 from the Windows 11 base. Each gets its own UEFI NVRAM and TPM from the `--boot`
and `--tpm` lines:

```bash {title="corsair"}
for vm in ws01 ws02; do
  sudo qemu-img create -f qcow2 \
    -b /var/lib/libvirt/images/base-win11.qcow2 -F qcow2 \
    /var/lib/libvirt/images/"$vm".qcow2
  sudo virt-install \
    --name "$vm" \
    --memory 4096 \
    --vcpus 4 \
    --cpu host-passthrough \
    --machine q35 \
    --boot uefi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=yes,\
firmware.feature1.name=enrolled-keys,firmware.feature1.enabled=yes \
    --tpm backend.type=emulator,backend.version=2.0,model=tpm-crb \
    --disk path=/var/lib/libvirt/images/"$vm".qcow2,format=qcow2,bus=virtio \
    --network network=lab-clients,model=virtio \
    --os-variant win11 \
    --graphics spice \
    --video virtio \
    --import \
    --noautoconsole
done
virt-viewer --reconnect --wait --connect qemu:///system ws01
```

Open a second terminal and run the same `virt-viewer` line with `ws02` at the end.

### On ws01, then on ws02: first-run setup and the join

1. Windows 11 setup forces you to create a local account, since there is no unattend.xml. Name it
   `setup`. (`labadmin` already exists in the image, so setup rejects that name.) You delete `setup`
   after the join.
2. Sign in as `setup`, open PowerShell as Administrator, and run the block below. On ws02, change
   `-NewName` to `WS02`.

```powershell {title="ws01 (on ws02, use -NewName 'WS02')"}
ipconfig /all
nltest /dsgetdc:ad.shellcore.net
Add-Computer -DomainName "ad.shellcore.net" -NewName "WS01" `
  -Credential "SHELLCORE\Administrator" -Restart
```

Before the join, `ipconfig /all` must show an address from 10.10.20.100 to .200 and DNS servers
10.10.10.10 and .11. That proves the lease came through the fw01 relay. `nltest` must name a DC. If
either check fails, stop and use **Clients get no DHCP lease** in
[Appendix C](/build/appendix-c-troubleshooting/). The join reboots the workstation.

### Reserve both addresses (dc01)

Wait until both workstations have rebooted and show the sign-in screen. Until then their leases still
carry the random `DESKTOP-XXXXXXX` names, and the lookup below finds nothing. Then:

```powershell {title="dc01"}
Get-DhcpServerv4Lease -ScopeId 10.10.20.0 | Format-Table IPAddress,HostName,ClientId,AddressState
$map = @{ "ws01" = "10.10.20.101"; "ws02" = "10.10.20.102" }
foreach ($name in $map.Keys) {
  $lease = Get-DhcpServerv4Lease -ScopeId 10.10.20.0 |
    Where-Object HostName -like "$name*" | Select-Object -First 1
  Add-DhcpServerv4Reservation -ScopeId 10.10.20.0 -IPAddress $map[$name] `
    -ClientId $lease.ClientId -Name "$name.ad.shellcore.net"
}
Invoke-DhcpServerv4FailoverReplication -Name "dc01-dc02" -Force
Get-DhcpServerv4Reservation -ScopeId 10.10.20.0
Get-ADComputer -Filter * -SearchBase "OU=Workstations,OU=Corp,DC=ad,DC=shellcore,DC=net"
```

The reservation needs the client's MAC in dash form, and the lease's `ClientId` column already has it,
so the loop takes it from the lease instead of you typing it. If `Add-DhcpServerv4Reservation` complains
that `ClientId` is null, that workstation's lease still has its old name: wait a minute and run the
block again. The last two lines must list both reservations and both computers in OU=Workstations.

> [!WARNING]
> **Watch out:** DHCP failover does not replicate reservations or scope-option changes on its own.
> After any reservation or option edit on dc01, run
> `Invoke-DhcpServerv4FailoverReplication -Name "dc01-dc02" -Force` so dc02 agrees, as the block above
> does. This applies again when you change options in [Section 7.6](/build/phase-7-attack/).

> [!NOTE]
> **If the reservation fails 20013:** if the reservation fails with **DHCP 20013** while the ClientId
> matches and the IP is free, that is a DHCP JET-database error (`ERROR_DHCP_JET_ERROR`): the server
> cannot write to its own database, usually after an unclean shutdown of dc01 (see the shutdown rule in
> [Operations](/build/operations/)). Reads still work while writes fail. Fix:
> `Restart-Service -Name DHCPServer` to trigger database recovery, then retry; if it persists, reconcile
> the scope (DHCP console, right-click the scope, **Reconcile**).

### On ws01, then on ws02: take the reserved address, delete the setup account

Sign out of `setup` and sign in as the local `labadmin` account from
[2.2](/build/phase-2-golden-images/) (type `.\labadmin` as the user name). adm-t2-sadmin does not exist
until Phase 4. In an elevated PowerShell:

```powershell {title="ws01, then ws02"}
ipconfig /release
ipconfig /renew
ipconfig /all
Remove-LocalUser -Name setup
Get-CimInstance Win32_UserProfile | Where-Object LocalPath -like '*\setup' | Remove-CimInstance
nltest /sc_verify:ad.shellcore.net
```

`ipconfig /all` must show 10.10.20.101 on ws01 and 10.10.20.102 on ws02. `nltest /sc_verify` must
report success. The `setup` account has to go: otherwise every clone keeps an unmanaged local admin
with the same password, which is the weakness LAPS removes and Phase 7 exploits. No domain user exists
yet, so the domain-user logon check happens in
[Section 4.2](/build/phase-4-identity/#42-departments-users-and-groups-at-scale).

> [!WARNING] Lab drift (2026-12-14)
> The first audit found a local account `labuser` on ws02, in local Administrators with "password not
> required". Nothing in this runbook creates it. The Tier 2 fix took it out of Administrators and
> disabled it; it is kept, not deleted, until its origin is known. See [Findings](/findings/)
> (finding 7).

### Checkpoint 3

- [ ] `repadmin /replsummary` shows 0 failures and dcdiag passes its functional tests (the benign
  SystemLog, DFSREvent and 0x6ba noise explained in 3.1 and 3.4 is expected on a fresh DC and does not
  count)
- [ ] SRV records resolve from ws01
- [ ] Both DCs show `IsGlobalCatalog` True
- [ ] ws01 and ws02 got DHCP leases through fw01 and are in OU=Workstations
- [ ] w32tm on dc01 shows an external NTP source
- [ ] Snapshot `phase3-healthy` taken on all five VMs (block below)

Take the snapshot. This shuts down the workstations, then the DCs, then fw01, waiting for each group to
power off, then snapshots all five:

```bash {title="corsair"}
for vm in ws02 ws01; do sudo virsh shutdown "$vm"; done
while sudo virsh list --name --state-running | grep -qxE 'ws01|ws02'; do sleep 3; done
for vm in dc02 dc01; do sudo virsh shutdown "$vm"; done
while sudo virsh list --name --state-running | grep -qxE 'dc01|dc02'; do sleep 3; done
sudo virsh shutdown fw01
while sudo virsh list --name --state-running | grep -qx fw01; do sleep 3; done
sudo virsh list --all
for vm in fw01 dc01 dc02; do
  sudo virsh snapshot-create-as --domain "$vm" --name phase3-healthy
done
for vm in ws01 ws02; do
  sudo qemu-img snapshot -c phase3-healthy /var/lib/libvirt/images/"$vm".qcow2
done
```

`virsh list --all` must show all five `shut off` before the snapshot lines run. Start the lab again with
the [Operations](/build/operations/) start block.
