---
title: 'Phase 9. LLM-assisted auditing: audit01, svc-audit and host access'
linkTitle: '9a. audit01 and host access'
description: Build audit01 on its own segment, give it a read-only domain identity, and push SSH key access and a JEA endpoint to every Windows host.
weight: 110
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 9 introduction and sections 9.1–9.3 (pages 91–105 of the PDF), updated 2026-12-14
  - title: Microsoft Learn, OpenSSH Server configuration for Windows
    url: https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_server_configuration
  - title: Microsoft Learn, JEA session configurations (virtual accounts)
    url: https://learn.microsoft.com/en-us/powershell/scripting/security/remoting/jea/session-configurations
  - title: Microsoft Learn, JEA role capabilities
    url: https://learn.microsoft.com/en-us/powershell/scripting/security/remoting/jea/role-capabilities
  - title: Microsoft Learn, Active Directory security groups (Pre–Windows 2000 Compatible Access)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/understand-security-groups
  - title: Microsoft Learn, Dsacls
    url: https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-server-2012-r2-and-2012/cc771151(v=ws.11)
  - title: pypsrp, PowerShell Remoting Protocol for Python
    url: https://github.com/jborean93/pypsrp
  - title: PingCastle
    url: https://www.pingcastle.com/
---

> [!NOTE] Reachable early, and optional
> You can build this right after Phase 6, once [6.7](/build/phase-6-recovery/#67-return-the-lab-to-clean-tiered) has returned the lab to clean-tiered. audit01 needs only the forest, the member-server OU and domain-join method ([Section 5.4](/build/phase-5-services/#54-linux-joined-to-ad-lnx01)), the MGMT segment and its firewall rule, and the audit baseline GPO, all of which exist by the end of Phase 5. It does not depend on Phase 7 or Phase 8, and nothing else depends on it, so treat it as an optional capstone: a strong portfolio piece, not a prerequisite for anything. The one exception is the closing validation in [Section 9.6](/build/phase-9-collection-and-agents/#96-output-report-drift-findings), where you run a Phase 7 technique and confirm the next audit run catches it; defer that until you have done the attack document.

audit01 audits the other VMs every night and reports what is misconfigured and what drifted since the night before. The auditor is **Claude Code**, running non-interactively as the `audit` user, so it audits the lab **directly**: it SSHes to every host, queries the DCs and the JEA endpoints over WinRM, and reads the collectors' and scanners' output. Everything it touches goes through `svc-audit`, which reads everything and changes nothing, so the agent can investigate the domain freely without being able to alter it. Hermes, Codex and a local model on corsair are installed alongside it for interactive work ([9.5](/build/phase-9-collection-and-agents/#95-models-and-agents)).

This chapter is split over two pages. This page builds audit01 and gives it access (9.1–9.3). [The next page](/build/phase-9-collection-and-agents/) adds the collectors, the models and agents, and the nightly run (9.4–9.6). [The audit](/audit/) explains how the finished system works and what the first audit found.

## 9.1 How the auditing actually works

Claude Code is the auditor. The collectors and scanners give it a fixed nightly baseline to start from and compare against:

| Layer | What it does | Who runs it |
|---|---|---|
| Collection | Fixed, read-only collectors pull config and state from each VM into JSON/XML evidence files. Nothing is changed. | audit01, over SSH with key authentication (OpenSSH on Windows and Linux) |
| Scanning | Benchmark scanners decide pass/fail against CIS or STIG. This is ground truth. | PingCastle / Purple Knight (AD), Lynis and OpenSCAP (hosts) |
| Investigation and analysis | Claude Code works the domain directly as svc-audit: reads the evidence and the drift diff, follows up with its own SSH and PowerShell queries, and writes a prioritized, impact-first report. | Claude Code as the audit user, nightly (9.6); Hermes or Codex when you ask |

The scanners give a fixed pass/fail baseline; the auditor investigates around it, explains findings, spots drift between runs and ranks by impact. Have every finding cite the command or evidence file it came from, so you can check it.

> [!NOTE] Local or cloud
> Claude Code runs on your Claude plan. Hermes can use ChatGPT or the local `gemma4:12b` on corsair; with a Claude subscription it draws from extra usage instead of your plan (see [9.6](/build/phase-9-collection-and-agents/#96-output-report-drift-findings)). The lab's data is lab data, so which model sees it is your call; if you later add something you would rather keep off a cloud service (real malware samples, say), use the local model for that work.

## 9.2 Build audit01

Create audit01 on the MGMT segment. On its own segment, its traffic to the other VMs crosses fw01, so the read-only firewall rule and egress monitoring actually apply.

```bash {title="corsair"}
sudo virt-install --name audit01 --memory 8192 --vcpus 4 \
  --disk path=/var/lib/libvirt/images/audit01.qcow2,size=60,format=qcow2,bus=virtio \
  --network network=lab-mgmt,model=virtio \
  --cdrom /var/lib/libvirt/images/Rocky-10-latest-x86_64-dvd1.iso \
  --os-variant rocky9 --graphics spice --noautoconsole
virt-viewer --reconnect --wait --connect qemu:///system audit01
```

> [!NOTE] Unverified (2026-12-14)
> The ISO is Rocky 10 but `--os-variant` says `rocky9`, which is how audit01 was built. It only tunes virt-install's defaults, and audit01 runs fine with it. Before a rebuild, run `osinfo-query os | grep -i rocky` on corsair and use `rocky10` if your libosinfo lists it.

### Set the network in the installer, not afterwards

MGMT has **no DHCP** (only CLIENTS does), so a NIC left on the default DHCP setting never gets an address and every later step stalls. Set it static during the Rocky install, on the **Network & Host Name** screen, so audit01 boots ready to join:

1. Set **Host Name** to `audit01.ad.shellcore.net` and select **Apply**.
2. Select the Ethernet row, select **Configure**, then the **IPv4 Settings** tab.
3. Set **Method** to **Manual**. Add address `10.10.50.60`, netmask `24`, gateway `10.10.50.1`.
4. Set **DNS servers** to `10.10.10.10,10.10.10.11` (the DCs on SERVERS, which audit01 reaches across fw01, **not** the MGMT gateway, which runs no DNS) and **Search domains** to `ad.shellcore.net`. Save.
5. Back on the Network screen, toggle the interface **ON** and confirm it shows the 10.10.50.60 address before you continue the install.

If you did the above, skip the next block and go straight to **Join the domain**.

### If the NIC was not set at install (fallback)

Configure it from the console with nmcli. Get the connection name from the NAME column of `nmcli connection show` first (on a minimal Rocky install it is usually the device name such as `enp1s0`, not `Wired connection 1`):

```bash {title="audit01 console"}
sudo hostnamectl set-hostname audit01.ad.shellcore.net
nmcli connection show
sudo nmcli connection modify "<connection-name>" \
  ipv4.method manual ipv4.addresses 10.10.50.60/24 ipv4.gateway 10.10.50.1 \
  ipv4.dns "10.10.10.10 10.10.10.11" ipv4.dns-search "ad.shellcore.net"
sudo nmcli connection up "<connection-name>"
ip -brief address show
nslookup dc01.ad.shellcore.net
```

`ipv4.method manual` is the part that stops the DHCP attempt; bringing the NIC up while it is still on DHCP fails with `IP configuration could not be reserved` because MGMT has no DHCP to answer.

### Join the domain

Same realm join as lnx01 ([Section 5.4](/build/phase-5-services/#54-linux-joined-to-ad-lnx01)), from the console:

```bash {title="audit01"}
sudo dnf install realmd sssd adcli oddjob oddjob-mkhomedir samba-common-tools krb5-workstation
realm discover ad.shellcore.net
sudo realm join --user=Administrator \
  --computer-ou="OU=Servers,OU=Corp,DC=ad,DC=shellcore,DC=net" ad.shellcore.net
realm list
```

> [!WARNING] Watch out
> The join crosses fw01: `realm discover` and `realm join` need DNS (53), Kerberos (88) and LDAP (389/636) from MGMT to the DCs. That works because MGMT rules 3 and 4 from [Section 2.1](/build/phase-2-golden-images/#21-server-2025-base-image) pass everything to SERVERS and CLIENTS. If discover returns nothing, check the firewall rule before SSSD. `--user=Administrator` is the **domain** Administrator, which realm resolves against the discovered domain, so it needs no `SHELLCORE\` prefix here.

### Optional: configure over SSH from corsair instead of the console

The console works, but if you would rather paste commands over SSH, audit01 needs an address corsair can reach. corsair has **no** address on any lab network by design ([Section 1.1](/build/phase-1-network/#11-create-the-four-lab-networks)), so it cannot reach 10.10.50.60 directly. Give audit01 a throwaway NIC on libvirt's `default` NAT network, which auto-DHCPs a `192.168.122.x` lease corsair can reach:

**corsair: note the 192.168.122.x address, then ssh shellcore@that-address**

```bash
sudo virsh attach-interface audit01 --type network --source default --model virtio --live
sleep 5
sudo virsh domifaddr audit01 --source lease
```

That NAT NIC fights the lab NIC in two ways, both of which strand the join until you fix them. Do both over the SSH session, on the lab NIC (enp1s0 here):

1. Its DHCP hands out `192.168.122.1` as a DNS server and NetworkManager puts it ahead of the DCs, so lookups for ad.shellcore.net fail. A negative `dns-priority` makes the lab NIC's DNS exclusive.
2. Its DHCP default route wins, so packets to the DCs go into the NAT and die. An explicit route for the lab sends that traffic through fw01, without disturbing the NAT NIC your SSH rides on.

```bash {title="audit01 over SSH"}
sudo nmcli connection modify "enp1s0" ipv4.dns-priority -10
sudo nmcli connection modify "enp1s0" +ipv4.routes "10.10.0.0/16 10.10.50.1"
sudo nmcli connection up enp1s0
cat /etc/resolv.conf          # expect only 10.10.10.10 and 10.10.10.11
ip route                      # expect 10.10.0.0/16 via 10.10.50.1
realm discover ad.shellcore.net
```

Then run the **Join the domain** block above over the same SSH session. When the join is confirmed, remove the throwaway NIC on corsair so audit01 is left reaching everything only across fw01. Keep it `--live` only, never `--config`, so it is gone on the next full poweroff and never lands in the `clean-audited` snapshot at the end of this phase:

```bash {title="corsair"}
sudo virsh domiflist audit01               # find the MAC whose Source is 'default'
sudo virsh detach-interface audit01 --type network --mac <that-mac> --live
```

> [!WARNING] Lab drift (2026-12-14)
> On the day of the first full audit, audit01 still had this NAT NIC, with a `192.168.122.x` address that corsair and, through fw01, the other lab segments could reach on port 22. Whether it is also in audit01's saved (`--config`) definition is unverified: check with `sudo virsh domiflist audit01 --inactive` on corsair, and detach it as above before you take any audit01 snapshot. See the [firewall review](/firewall/).

The `dns-priority -10` and the lab route are worth keeping even after the NAT NIC is gone: nothing can then shove a stray resolver or default route ahead of the path through fw01.

After `realm list` confirms the join, install the tooling. audit01's job is to SSH into each host, run real scanners, and collect read-only evidence; the minimal set makes that work, and the full set widens coverage.

### Tooling: minimal set

Required for any collection at all:

```bash {title="audit01"}
sudo dnf install openssh-clients krb5-workstation \
  openscap-scanner scap-security-guide openscap-utils jq
```

- **openssh-clients**: the whole collection model is audit01 reaching each host over SSH.
- **krb5-workstation**: `kinit`, so collectors authenticate as svc-audit. The realm-join set already pulled this; it is repeated so the minimal set stands alone.
- **openscap** (three packages): CIS and STIG scanning, the ground-truth layer of Section 9.1.
- **jq**: parses the JSON evidence the collectors in [Section 9.4](/build/phase-9-collection-and-agents/#94-collection-layer) produce.

### Tooling: full set (optional)

Adds the Linux host scanner and the impacket checks. Skip it for a lean auditor and add it when you want the extra coverage:

```bash {title="audit01"}
sudo dnf config-manager --set-enabled crb
sudo dnf install epel-release
sudo dnf install lynis git pipx
```

`lynis` is an EPEL package (also used on lnx01 in Section 9.4), and EPEL depends on CodeReady Builder, so enable `crb` before `epel-release` or the install fails to resolve. `git` pulls configs and tooling; `pipx` installs impacket in the Service user step below.

### Service user and SSH key

Create a dedicated local user to own the credentials and run the collectors, so their Kerberos ticket cache and keys belong to a non-login service identity rather than root or your own login. The rest of Phase 9 assumes this `audit` user:

```bash {title="audit01"}
sudo useradd --system --create-home --shell /bin/bash audit
sudo -u audit ssh-keygen -t ed25519 -N '' -f /home/audit/.ssh/id_ed25519
sudo chmod 600 /home/audit/.ssh/id_ed25519
sudo -u audit cat /home/audit/.ssh/id_ed25519.pub     # Section 9.3 pushes this key to the hosts
```

The keypair is **required**: the design authenticates to the Windows targets by SSH key, not Kerberos (the Watch out box in 9.3). Section 9.3 pushes its public key to every Windows host from dc01, in one step.

If you took the full set, install impacket as the audit user now, so its command lands on that user's own PATH. Section 9.3 uses it to **verify** that svc-audit cannot DCSync, which is the proof the least-privilege identity actually holds; skip it and you skip that one verification:

```bash {title="audit01 (full set only)"}
sudo -iu audit pipx install impacket     # -> /home/audit/.local/bin/impacket-secretsdump
ls -l /home/audit/.local/bin/impacket-secretsdump
```

> [!WARNING] Watch out
> Use `sudo -iu audit` here, not `sudo -u audit`. Plain `-u` leaves you in your own home directory, which audit cannot read, and pipx fails with a permission error before it installs anything. `-i` gives audit a login shell with its own home, PATH and working directory.

### SSH client config for the collectors

Write the SSH client config on audit01 now. Every collector then runs a plain `ssh dc01` and gets the right user and host name. Windows hosts log in as the domain-qualified `SHELLCORE\svc-audit` (Section 9.3 explains why), and lnx01 uses its local `audit` user (Section 9.4):

```bash {title="audit01"}
sudo tee /home/audit/.ssh/config > /dev/null <<'END'
Host dc01 dc02 ca01 fs01 sql01 ws01 ws02
    HostName %h.ad.shellcore.net
    User SHELLCORE\svc-audit
Host lnx01
    HostName lnx01.ad.shellcore.net
    User audit
END
sudo chown audit:audit /home/audit/.ssh/config
sudo chmod 600 /home/audit/.ssh/config
```

## 9.3 svc-audit, keytab, and SSH and JEA on every host

Do the five steps below in order. Each one needs the one before it: the account has to exist before any host can grant it access, and audit01 can only test once the hosts are configured. None of it needs you to sign in to a member server or a workstation.

### Step 1: create svc-audit and GG-Audit (dc01)

Create a standard domain account, `svc-audit`. It is not a gMSA, because Linux `kinit` cannot fetch a gMSA's rotating password. It reads everything and changes nothing.

```powershell {title="dc01"}
New-ADUser -Name "svc-audit" -SamAccountName "svc-audit" `
  -Path "OU=Service Accounts,OU=Corp,DC=ad,DC=shellcore,DC=net" `
  -AccountPassword (Read-Host -AsSecureString "long random password") `
  -PasswordNeverExpires $true -Enabled $true
Add-ADGroupMember -Identity "Event Log Readers" -Members "svc-audit"
Add-ADGroupMember -Identity "Remote Management Users" -Members "svc-audit"
New-ADGroup -Name "GG-Audit" -GroupScope Global -GroupCategory Security `
  -Path "OU=Groups,OU=Corp,DC=ad,DC=shellcore,DC=net"
Add-ADGroupMember -Identity "GG-Audit" -Members "svc-audit"
# Read access to user objects for the audit group. Pre-Windows 2000 Compatible Access no
# longer holds Authenticated Users (Phase 5), and that group was what let svc-audit read them.
$base = "DC=ad,DC=shellcore,DC=net"
foreach ($c in "OU=Corp,$base", "OU=Admin,$base", "CN=Users,$base") {
  dsacls $c /I:S /G 'SHELLCORE\GG-Audit:GR;;user'
}
```

> [!IMPORTANT] Updated 2026-12-14
> The three `dsacls` lines are new. The audit's fix for finding 12 took Authenticated Users out of **Pre-Windows 2000 Compatible Access**, and that group was quietly what gave svc-audit read access to user objects. Without it, `userAccountControl`, SPNs, `pwdLastSet` and `adminCount` came back empty for every ordinary user, and the nightly audit went blind to user flags. Granting GG-Audit Generic Read on user objects (`/I:S` = inherited by sub-objects of type `user`) under OU=Corp, OU=Admin and CN=Users restores exactly that read and nothing more. The full story is in [Lessons](/lessons/).

> [!NOTE] Remote Management Users scope
> The `Remote Management Users` above is the **domain** **Builtin** group, which grants PowerShell remoting on the **DCs** only, not on member hosts (their local Remote Management Users group is separate). This lab reaches member hosts over SSH and the JEA endpoint below, whose `RoleDefinitions` grant access directly, so that group is not what authorizes the member-host reads. A key-authenticated SSH logon carries no Kerberos ticket, so a WinRM call made from inside an SSH session (even to localhost) fails with access denied. That is why audit01 calls the JEA endpoint directly over WinRM with svc-audit's own ticket (Step 5), not through SSH.

### Step 2: keytab and the DCSync check (audit01)

First prove you have svc-audit's password. It is the one you typed at the `long random password` prompt in Step 1. Run this on audit01 as your normal user, and type it when asked:

```bash {title="audit01"}
kinit svc-audit@AD.SHELLCORE.NET
klist
kdestroy
```

`klist` must show a ticket for `svc-audit@AD.SHELLCORE.NET`. If `kinit` fails, you do not have the right password. Reset it on dc01 with `Set-ADAccountPassword -Identity svc-audit -Reset -NewPassword (Read-Host -AsSecureString "New password")` and use the new one.

Now write the keytab, owned by the `audit` user. `ktutil` is interactive. Run the first two lines, then **type** the three `ktutil:` lines one at a time. Do not paste them as a block: `addent` asks for the password, and whatever line arrives next becomes the password, so a pasted block silently stores the wrong one.

```bash {title="audit01"}
sudo rm -f /home/audit/krb5.keytab
sudo ktutil
```

```text {title="at the ktutil: prompt, one line at a time"}
addent -password -p svc-audit@AD.SHELLCORE.NET -k 1 -e aes256-cts-hmac-sha1-96 -f
wkt /home/audit/krb5.keytab
quit
```

After the `addent` line it asks **Password for svc-audit@AD.SHELLCORE.NET:**. Type the password you just proved. The `-f` makes ktutil fetch the exact salt the DC uses for this account, instead of guessing. Then fix ownership and test the keytab as audit:

```bash {title="audit01"}
sudo chown audit:audit /home/audit/krb5.keytab
sudo chmod 600 /home/audit/krb5.keytab
sudo -iu audit kinit -kt /home/audit/krb5.keytab svc-audit@AD.SHELLCORE.NET
sudo -iu audit klist
```

`klist` must show a `krbtgt/AD.SHELLCORE.NET` ticket for svc-audit. **Pre-authentication failed** from `kinit -kt` means the keytab holds the wrong password. Delete it and redo this step. If you ever reset svc-audit's password, rebuild the keytab the same way.

If you installed the full tool set, prove svc-audit cannot DCSync. The command authenticates as svc-audit from the keytab into a file-based ticket cache, which impacket can read (the Rocky default KCM cache is invisible to it), then tries to replicate secrets from dc01:

```bash {title="audit01 (full set only): this must FAIL with access denied"}
sudo -iu audit bash -c 'export KRB5CCNAME=FILE:/tmp/krb5cc_audit_test
kinit -kt /home/audit/krb5.keytab svc-audit@AD.SHELLCORE.NET &&
/home/audit/.local/bin/impacket-secretsdump -k -no-pass -just-dc \
  ad.shellcore.net/svc-audit@dc01.ad.shellcore.net
kdestroy'
```

A pass is an access-denied error such as `ERROR_DS_DRA_ACCESS_DENIED` or `rpc_s_access_denied`, with no hashes printed. A Kerberos or ticket-cache error is **not** a pass: it means the test never authenticated, so fix that and run it again. If it prints hashes, svc-audit holds replication rights it must not have: audit the domain ACL ([Section 7.10](/build/phase-7-attack/)) and remove them.

### Step 3: push SSH access and the JEA endpoint to every Windows host (dc01)

One script, run once from dc01, configures every Windows host over WinRM, using the right tier admin for each tier (the [Section 4.12](/build/phase-4-infrastructure/#412-remote-administration) model). On each host it:

- Applies the OpenSSH baseline from `Deploy-SSHD.ps1`: OpenSSH Server installed, Automatic and running; port 22 open to MGMT only, with the any-source rule that installing OpenSSH creates turned off; and an `sshd_config` that lets only listed groups log in and accepts keys, never passwords.
- Gives svc-audit key-based SSH access, in the way the notes below explain.
- Registers the AuditJEA endpoint for the one privileged read, `secedit /export`.

> [!IMPORTANT] Updated 2026-12-14
> The SSH part of this step is now the same `Deploy-SSHD.ps1` that GPO **C-OpenSSH-Server** runs at every boot (below), instead of the script's own `$sshBlock`. The old block only extended an `AllowGroups` line that already existed. Server 2025 ships one; Windows 11 doesn't, so on ws01 and ws02 **any domain user could log in over SSH with a password**. That was finding 3 of the first full audit ([Findings](/findings/)). `Deploy-SSHD.ps1` writes the full `AllowGroups` line on every host and sets `PasswordAuthentication no`. svc-audit logs in with its key; admins use WinRM, the Section 4.12 way. The script also picks up Tier 0 servers from `OU=Servers,OU=Tier0,OU=Admin`, where ca01 now lives.

> [!WARNING] Watch out
> Use **SSH key authentication**, not Kerberos. Windows' inbox OpenSSH does not reliably support GSSAPI single sign-on and will fall back to a password prompt, which breaks an unattended job. Put audit's public key in svc-audit's `authorized_keys` instead.

Put the key in a **central** location, not svc-audit's profile. Creating `C:\Users\svc-audit\.ssh` before svc-audit has ever logged on makes Windows build a second profile (`svc-audit.SHELLCORE`) on first logon and ignore your file. A dedicated `Match` block pointing at `ProgramData` avoids that, and avoids the trap that the default `sshd_config` ends with a `Match Group administrators` block, so anything you merely append lands inside it and a non-admin like svc-audit never matches.

Two Windows-OpenSSH facts make or break the unattended job. First, `StrictModes` is on, so the key file must be **owned by the connecting principal**: create it as an admin and ownership stays with Administrators, so the login fails with `Permission denied (publickey)`, which is why the `/setowner` line hands it to svc-audit. Second, a bare `svc-audit` resolves as a **local** account on a member host (it works on a DC only, where AD is the local database), so you log in as the domain-qualified `SHELLCORE\svc-audit`, and the `Match User` line uses that form too.

**The AllowGroups line.** Server 2025's built-in OpenSSH ships an `sshd_config` containing `AllowGroups administrators "openssh users"`, and Windows 11's does not. sshd refuses any account outside those groups before it even looks at the key, and logs **notallowed because none of user's groups are listed in AllowGroups** in the OpenSSH/Operational event log. `Deploy-SSHD.ps1` therefore writes `AllowGroups administrators "openssh users" shellcore\gg-audit` on **every** host, DCs, servers and workstations alike, above the first `Match` block where global settings must go, together with `PasswordAuthentication no`, `PermitEmptyPasswords no` and `PubkeyAuthentication yes`. It backs the file up first and restores it if `sshd -t` rejects the result.

**C-OpenSSH-Server, the same baseline at every boot.** The lab also runs `Deploy-SSHD.ps1` as the computer startup script of GPO **C-OpenSSH-Server**, so a rebuilt or reverted host comes up hardened before anyone runs this step. It is linked to the Domain Controllers OU, `OU=Servers,OU=Corp`, `OU=Workstations,OU=Corp` and `OU=Servers,OU=Tier0,OU=Admin`. To build it: create and link the GPO as below, then in Group Policy Management edit it and add `Deploy-SSHD.ps1` under **Computer Configuration > Policies > Windows Settings > Scripts (Startup/Shutdown) > Startup**, on the **PowerShell Scripts** tab (the **Show Files** button opens the GPO's SYSVOL folder; copy the script there).

```powershell {title="dc01"}
$base = "DC=ad,DC=shellcore,DC=net"
New-GPO -Name "C-OpenSSH-Server" | Out-Null
foreach ($ou in "OU=Domain Controllers,$base", "OU=Servers,OU=Corp,$base",
                "OU=Workstations,OU=Corp,$base", "OU=Servers,OU=Tier0,OU=Admin,$base") {
  New-GPLink -Name "C-OpenSSH-Server" -Target $ou -LinkEnabled Yes | Out-Null
}
```

> [!IMPORTANT] Updated 2026-12-14
> C-OpenSSH-Server wasn't in the original runbook. It was found in the lab during the 2026-12-14 audit with an older, unhardened script, and kept: `tier0.ps1` replaced its startup script with the hardened `Deploy-SSHD.ps1` (the old copy stays beside it as `Deploy-SSHD.ps1.orig` and can be deleted). This section now documents it.

**Why JEA.** `secedit /export` needs `SeSecurityPrivilege` and will not run under Event Log Readers. Rather than make svc-audit an admin, the script exposes exactly that one read through a JEA endpoint that runs it under a virtual admin account.

This is three pieces. A **module** holds the actual function, so it runs in **FullLanguage** internally even though the session is locked down. The **role capability** (`.psrc`) imports that module and lists the one function the role may call. The **session configuration** (`.pssc`) maps the group to the role and sets the virtual account. Defining the function inline in the `.psrc` instead is the usual first mistake: inline `FunctionDefinitions` run in the session's `NoLanguage` mode, where `$env:TEMP` and other expressions are blocked.

The connecting user (svc-audit through GG-Audit) is held in `NoLanguage` mode and can only call `Get-SecurityPolicyExport` by name, never arbitrary script. The function runs inside the module in FullLanguage under the virtual admin account, which is how it can expand `$env:TEMP` and run `secedit`. That is why the collector in 9.4 calls the function by name rather than piping `secedit` itself.

**Pre-flight: every VM running, every host answering WinRM.** The script configures only hosts that answer, and lists the rest in red. Start the whole lab with the [Operations](/build/operations/) start block, wait about three minutes, then on corsair confirm every VM reads `running`:

```bash {title="corsair"}
sudo virsh list --all
```

Then rerun the quick WinRM check from [Section 5.6](/build/phase-5-services/#56-remote-admin-check-then-the-clean-tiered-snapshot) on dc01. Every host must read `open`. A shut-off VM shows `no answer`.

**Get audit01's public key**, the one line from:

```bash {title="audit01"}
sudo cat /home/audit/.ssh/id_ed25519.pub
```

**Save both scripts** on dc01 in `C:\Lab`: `Push-AuditAccess.ps1` and `Deploy-SSHD.ps1` (the full listings are at the end of this step). Push-AuditAccess.ps1 loads Deploy-SSHD.ps1 from its own folder. Then run it with that key line in single quotes:

```powershell {title="dc01 (elevated PowerShell)"}
Set-Location -Path C:\Lab
Unblock-File -Path C:\Lab\Push-AuditAccess.ps1, C:\Lab\Deploy-SSHD.ps1
.\Push-AuditAccess.ps1 -PubKey 'ssh-ed25519 AAAA... audit@audit01.ad.shellcore.net'
```

What you will see:

1. Three credential prompts, for adm-t0-sadmin, adm-t1-sadmin and adm-t2-sadmin.
2. **Part A** prints the baseline's lines for each host (`DONE` for each change it made, `OK` for each setting already right), then `SSH configured` once per host. On a host where OpenSSH Server is not installed yet (often ws01 and ws02), the baseline downloads it from Windows Update first, which can take 5 to 10 minutes per host with no output. Leave it running. If it fails with `0x800f0954`, the host is pulling updates from WSUS: see the Watch out in [Section 5.5](/build/phase-5-services/#55-wsus-optional).
3. **Part B** prints `JEA registration started` once per host, then waits 45 seconds. Registering an endpoint restarts WinRM, which would cut the remote session doing it and leave the endpoint half-registered, so each host does the registration itself in a one-off SYSTEM task and logs it to `C:\JEA\register.log`.
4. **Part C** prints a table. Every row must read `Running`, `SHELLCORE\svc-audit`, `True`, `True`, `True`, `True`.

Any host listed as **SKIPPED** was not touched. Fix its WinRM (Section 5.6) and run the script again. It is safe to rerun, and you rerun it whenever you add a Windows host.

> [!WARNING] Watch out (2026-12-14)
> When the Tier 0 fix script connected from dc01 back to dc01 itself over WinRM as adm-t0-sadmin, the connection failed with **Access is denied**. adm-t0-sadmin is in Protected Users, which blocks the NTLM that such a loopback connection can fall back to. That is the likely cause, not a proven one. This script makes the same kind of call for the Tier 0 targets. If dc01's own rows fail that way, the fix script's approach was to run the blocks for the local host directly in the elevated session instead of through `Invoke-Command`. See [Lessons](/lessons/).

```powershell {title="C:\Lab\Push-AuditAccess.ps1"}
# Push-AuditAccess.ps1
# Run on dc01 in an elevated Windows PowerShell, AFTER svc-audit and GG-Audit exist.
# Configures every Windows host remotely over WinRM (runbook Section 4.12 model):
#   Part A: OpenSSH baseline (Deploy-SSHD.ps1, same folder), Match block, svc-audit key
#   Part B: AuditJEA endpoint (module, role capability, session config)
#   Part C: verification table
# Safe to re-run. Re-run it whenever you add a Windows host.
param(
    [Parameter(Mandatory = $true)]
    [string]$PubKey
)

if ($PubKey -notmatch '^ssh-ed25519 \S+') {
    throw "PubKey is not an ed25519 public key. Paste the whole line of id_ed25519.pub"
}
Import-Module ActiveDirectory
$base = "DC=ad,DC=shellcore,DC=net"
$win  = 'OperatingSystem -like "*Windows*"'

# Windows hosts only: the Servers OU also holds lnx01 and audit01.
# Tier 0 is the DCs plus the Tier 0 servers (ca01) in OU=Servers,OU=Tier0,OU=Admin.
$dcs = @((Get-ADComputer -Filter * -SearchBase "OU=Domain Controllers,$base").Name) +
       @((Get-ADComputer -Filter $win -SearchBase "OU=Servers,OU=Tier0,OU=Admin,$base").Name)
$srv = @((Get-ADComputer -Filter $win -SearchBase "OU=Servers,OU=Corp,$base").Name)
$ws  = @((Get-ADComputer -Filter $win -SearchBase "OU=Workstations,OU=Corp,$base").Name)

# Pre-flight: keep only hosts that answer WinRM, so one unreachable host
# cannot stall the run. Fix the skipped ones (runbook 5.6) and re-run.
$skipped = @()
function Get-Reachable([string[]]$names) {
    $ok = @()
    foreach ($n in $names) {
        if (Test-WSMan -ComputerName $n -ErrorAction SilentlyContinue) { $ok += $n }
        else { $script:skipped += $n }
    }
    return ,$ok
}
$dcs = Get-Reachable $dcs
$srv = Get-Reachable $srv
$ws  = Get-Reachable $ws
Write-Host "Tier 0 targets: $($dcs -join ', ')"
Write-Host "Tier 1 targets: $($srv -join ', ')"
Write-Host "Tier 2 targets: $($ws -join ', ')"
if ($skipped.Count) {
    Write-Host "SKIPPED, WinRM did not answer: $($skipped -join ', ')" -ForegroundColor Red
    Write-Host "Fix them (runbook 5.6), then run this script again." -ForegroundColor Red
}
$t0 = Get-Credential -UserName 'SHELLCORE\adm-t0-sadmin' -Message 'Tier 0 (DCs, ca01)'
$t1 = Get-Credential -UserName 'SHELLCORE\adm-t1-sadmin' -Message 'Tier 1 (servers)'
$t2 = Get-Credential -UserName 'SHELLCORE\adm-t2-sadmin' -Message 'Tier 2 (workstations)'

$tiers = @(
    @{ Name = 'Tier 0'; Hosts = $dcs; Cred = $t0 },
    @{ Name = 'Tier 1'; Hosts = $srv; Cred = $t1 },
    @{ Name = 'Tier 2'; Hosts = $ws;  Cred = $t2 }
)

# ---------------------------------------------------------------------------
# Part A: SSH access for svc-audit
# ---------------------------------------------------------------------------
# The OpenSSH baseline: Deploy-SSHD.ps1 from this folder, the same file GPO C-OpenSSH-Server
# runs at every boot. Installs and starts sshd, opens 22 to MGMT only, and writes AllowGroups
# (with shellcore\gg-audit), PasswordAuthentication no, PermitEmptyPasswords no and
# PubkeyAuthentication yes above the first Match block, on every host including Windows 11.
$deploy = [scriptblock]::Create((Get-Content -Raw -Path (Join-Path $PSScriptRoot 'Deploy-SSHD.ps1')))

# svc-audit's own access: the Match block and the key file.
$keyBlock = {
    param($PubKey)
    $ErrorActionPreference = 'Stop'
    $cfg = 'C:\ProgramData\ssh\sshd_config'
    Copy-Item -Path $cfg -Destination "$cfg.bak" -Force

    # Dedicated Match block, added once. A new Match line ends the trailing
    # "Match Group administrators" block, so svc-audit gets its own rule.
    $match = 'Match User shellcore\svc-audit'
    if (-not (Select-String -Path $cfg -SimpleMatch $match -Quiet)) {
        $block = "`r`n$match`r`n    AuthorizedKeysFile __PROGRAMDATA__/ssh/keys/svc-audit"
        Add-Content -Path $cfg -Encoding ascii -Value $block
    }

    # Key file in ProgramData, owned by svc-audit (StrictModes), no inherited ACEs.
    $dir = 'C:\ProgramData\ssh\keys'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $key = Join-Path $dir 'svc-audit'
    Set-Content -Path $key -Value $PubKey -Encoding ascii
    icacls $key /setowner 'SHELLCORE\svc-audit' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls /setowner failed on $key" }
    icacls $key /inheritance:r /grant 'SYSTEM:F' 'BUILTIN\Administrators:F' `
        'SHELLCORE\svc-audit:R' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls /grant failed on $key" }

    # Validate the config before restarting, so a bad edit never takes sshd down.
    & "$env:WINDIR\System32\OpenSSH\sshd.exe" -t
    if ($LASTEXITCODE -ne 0) {
        Copy-Item -Path "$cfg.bak" -Destination $cfg -Force
        throw 'sshd -t rejected sshd_config; original restored, sshd NOT restarted'
    }
    Restart-Service -Name sshd

    "SSH configured"
}

Write-Host "`n=== Part A: SSH access ===" -ForegroundColor Cyan
foreach ($t in $tiers) {
    if ($t.Hosts.Count -eq 0) { continue }
    Write-Host "$($t.Name): $($t.Hosts -join ', ')"
    Invoke-Command -ComputerName $t.Hosts -Credential $t.Cred `
        -ScriptBlock $deploy -ArgumentList $false
    Invoke-Command -ComputerName $t.Hosts -Credential $t.Cred `
        -ScriptBlock $keyBlock -ArgumentList $PubKey
}

# ---------------------------------------------------------------------------
# Part B: AuditJEA endpoint
# Files are written over this session; the registration itself runs in a one-off
# SYSTEM task on each host, because it restarts WinRM. Part C confirms the result.
# ---------------------------------------------------------------------------
$jeaBlock = {
    $ErrorActionPreference = 'Stop'

    $mod = 'C:\Program Files\WindowsPowerShell\Modules\AuditJEA'
    New-Item -ItemType Directory -Path $mod -Force | Out-Null
    $psm1 = @'
function Get-SecurityPolicyExport {
  $f = Join-Path $env:TEMP secpol.cfg
  secedit /export /cfg $f | Out-Null
  [System.IO.File]::ReadAllText($f)
}
'@
    Set-Content -Path "$mod\AuditJEA.psm1" -Value $psm1
    New-ModuleManifest -Path "$mod\AuditJEA.psd1" -RootModule 'AuditJEA.psm1' `
        -FunctionsToExport 'Get-SecurityPolicyExport'

    New-Item -ItemType Directory -Path 'C:\JEA' -Force | Out-Null
    $psrc = @'
@{
  GUID             = '7b9c1a00-0000-0000-0000-000000000001'
  ModulesToImport  = 'AuditJEA'
  VisibleFunctions = 'Get-SecurityPolicyExport'
}
'@
    Set-Content -Path 'C:\JEA\AuditRole.psrc' -Value $psrc

    $pssc = @'
@{
  SchemaVersion       = '2.0.0.0'
  GUID                = '7b9c1a00-0000-0000-0000-000000000002'
  SessionType         = 'RestrictedRemoteServer'
  ExecutionPolicy     = 'RemoteSigned'
  RunAsVirtualAccount = $true
  RoleDefinitions     = @{
    'SHELLCORE\GG-Audit' = @{ RoleCapabilityFiles = 'C:\JEA\AuditRole.psrc' }
  }
}
'@
    Set-Content -Path 'C:\JEA\audit.pssc' -Value $pssc
    if (-not (Test-PSSessionConfigurationFile -Path 'C:\JEA\audit.pssc')) {
        throw 'C:\JEA\audit.pssc failed Test-PSSessionConfigurationFile'
    }

    # Register from a one-off SYSTEM task on the host itself, not from this remote
    # session. Registering restarts WinRM, which kills the session doing it; when that
    # session was the one registering, the endpoint was left half-registered (its .pssc
    # never copied in). The task finishes the job on its own and logs to C:\JEA.
    $reg = @'
Start-Transcript -Path C:\JEA\register.log -Force
if (Get-PSSessionConfiguration -Name AuditJEA -ErrorAction SilentlyContinue) {
    Unregister-PSSessionConfiguration -Name AuditJEA -NoServiceRestart -Force `
        -ErrorAction SilentlyContinue
}
# a half-registered endpoint can survive Unregister; remove its WinRM plugin directly
if (Test-Path WSMan:\localhost\Plugin\AuditJEA) {
    Remove-Item -Path WSMan:\localhost\Plugin\AuditJEA -Recurse -Force
}
Register-PSSessionConfiguration -Name AuditJEA -Path C:\JEA\audit.pssc `
    -NoServiceRestart -Force
Stop-Transcript
Restart-Service -Name WinRM -Force
'@
    Set-Content -Path 'C:\JEA\register.ps1' -Value $reg
    $act = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\JEA\register.ps1'
    Register-ScheduledTask -TaskName 'AuditJEA-Register' -Action $act -User 'SYSTEM' `
        -RunLevel Highest -Force | Out-Null
    Start-ScheduledTask -TaskName 'AuditJEA-Register'
    "JEA registration started"
}
Write-Host "`n=== Part B: AuditJEA endpoint ===" -ForegroundColor Cyan
Write-Host "Each host re-registers the endpoint itself, then restarts WinRM."
$jeaErr = @()
foreach ($t in $tiers) {
    if ($t.Hosts.Count -eq 0) { continue }
    Invoke-Command -ComputerName $t.Hosts -Credential $t.Cred -ScriptBlock $jeaBlock `
        -ErrorAction SilentlyContinue -ErrorVariable tierErr
    $jeaErr += $tierErr
}
foreach ($e in $jeaErr) {
    Write-Host "  $e" -ForegroundColor DarkYellow
}

Write-Host "Waiting 45 seconds for the registration and WinRM restart on every target..."
Start-Sleep -Seconds 45
# ---------------------------------------------------------------------------
# Part C: verify. Every row: Running / SHELLCORE\svc-audit / True / True / True / True.
# ---------------------------------------------------------------------------
$verifyBlock = {
    $key = 'C:\ProgramData\ssh\keys\svc-audit'
    $cfg = 'C:\ProgramData\ssh\sshd_config'
    Unregister-ScheduledTask -TaskName 'AuditJEA-Register' -Confirm:$false `
        -ErrorAction SilentlyContinue
    [pscustomobject]@{
        sshd       = (Get-Service -Name sshd).Status
        KeyOwner   = if (Test-Path $key) { (Get-Acl -Path $key).Owner } else { 'MISSING' }
        MatchBlock = [bool](Select-String -Path $cfg -SimpleMatch 'svc-audit' -Quiet)
        AllowGroup = [bool](Select-String -Path $cfg -Pattern '^\s*AllowGroups\s.*gg-audit' -Quiet)
        NoPassword = [bool](Select-String -Path $cfg -Pattern '^\s*PasswordAuthentication\s+no' -Quiet)
        AuditJEA   = [bool]((Get-PSSessionConfiguration -Name AuditJEA `
                         -ErrorAction SilentlyContinue) -and
                         (Test-Path "$PSHOME\SessionConfig\AuditJEA_*.pssc"))
    }
}

Write-Host "`n=== Part C: verification ===" -ForegroundColor Cyan
$results = foreach ($t in $tiers) {
    if ($t.Hosts.Count -eq 0) { continue }
    Invoke-Command -ComputerName $t.Hosts -Credential $t.Cred -ScriptBlock $verifyBlock
}
$results | Select-Object PSComputerName, sshd, KeyOwner, MatchBlock, AllowGroup, NoPassword, AuditJEA |
    Format-Table -AutoSize
if ($skipped.Count) {
    Write-Host "Not configured (skipped): $($skipped -join ', ')" -ForegroundColor Red
}
```

**C:\Lab\Deploy-SSHD.ps1** (also the startup script of GPO C-OpenSSH-Server)

```powershell
# Deploy-SSHD.ps1
# OpenSSH Server baseline for every Windows host in ad.shellcore.net.
#
# Two uses, same file:
#   1. The startup script of GPO C-OpenSSH-Server (tier0.ps1 copies it into SYSVOL).
#      Runs as SYSTEM at every boot, so a rebuilt host comes up hardened.
#   2. Run immediately on each host by tier0.ps1 / tier1.ps1 / tier2.ps1 over WinRM.
#
# What it enforces (fixes audit finding 3, workstation SSH open to every domain user):
#   - sshd installed, Automatic, running
#   - TCP 22 allowed from MGMT (10.10.50.0/24) only; the install's any-source rule disabled
#   - sshd_config, before the first Match block:
#       AllowGroups administrators "openssh users" shellcore\gg-audit
#       PasswordAuthentication no      (svc-audit uses its key; admins use WinRM, runbook 4.12)
#       PermitEmptyPasswords no
#       PubkeyAuthentication yes
#   The runbook 9.3 Match block for svc-audit is left exactly as it is.
#
# Safe to rerun: it changes only what differs, validates with sshd -t, and restores the
# previous sshd_config if validation fails.
param([bool]$DryRun = $false)

$ErrorActionPreference = 'Stop'
$out = New-Object System.Collections.Generic.List[string]
function Note([string]$m) { $out.Add(('{0,-6} {1}' -f $env:COMPUTERNAME, $m)) }
function Act([string]$what, [scriptblock]$do) {
    if ($DryRun) { Note "WOULD  $what" } else { & $do | Out-Null; Note "DONE   $what" }
}

# 1. Installed, Automatic, running
$cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' | Select-Object -First 1
if ($cap.State -ne 'Installed') {
    Act "install $($cap.Name)" { Add-WindowsCapability -Online -Name $cap.Name }
    if ($DryRun) { Note 'SKIP   remaining SSH checks until OpenSSH is installed'; return $out }
}
$svc = Get-Service -Name sshd
if ($svc.StartType -ne 'Automatic') { Act 'set sshd to Automatic' { Set-Service -Name sshd -StartupType Automatic } }
if ($svc.Status -ne 'Running')      { Act 'start sshd'            { Start-Service -Name sshd } }

# 2. Firewall: MGMT only
if (-not (Get-NetFirewallRule -Name 'sshd-mgmt' -ErrorAction SilentlyContinue)) {
    Act 'add firewall rule sshd-mgmt (TCP 22 from 10.10.50.0/24 only)' {
        New-NetFirewallRule -Name 'sshd-mgmt' -DisplayName 'OpenSSH from MGMT' -Enabled True `
            -Direction Inbound -Protocol TCP -LocalPort 22 -RemoteAddress 10.10.50.0/24 -Action Allow
    }
} else { Note 'OK     firewall rule sshd-mgmt present' }
$any = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
if ($any -and "$($any.Enabled)" -eq 'True') {
    Act 'disable any-source firewall rule OpenSSH-Server-In-TCP' { Disable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' }
} else { Note 'OK     any-source rule OpenSSH-Server-In-TCP absent or disabled' }

# 3. sshd_config global settings, placed before the first Match block
$cfg = Join-Path $env:ProgramData 'ssh\sshd_config'
if (-not (Test-Path $cfg)) {
    Note 'WARN   sshd_config not generated yet (sshd has never started); rerun after it starts'
    return $out
}
$want = [ordered]@{
    'AllowGroups'            = 'administrators "openssh users" shellcore\gg-audit'
    'PasswordAuthentication' = 'no'
    'PermitEmptyPasswords'   = 'no'
    'PubkeyAuthentication'   = 'yes'
}
$lines = New-Object System.Collections.Generic.List[string]
foreach ($l in (Get-Content -Path $cfg)) { $lines.Add($l) }
function FirstMatch { for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^\s*Match\s') { return $i } }; return $lines.Count }

$changes = @()
foreach ($k in $want.Keys) {
    $wantLine = "$k $($want[$k])"
    $end  = FirstMatch
    $hits = @()
    for ($i = 0; $i -lt $end; $i++) { if ($lines[$i] -match "^\s*$k\s") { $hits += $i } }
    if ($hits.Count -eq 1 -and $lines[$hits[0]].Trim() -eq $wantLine) { continue }
    for ($j = $hits.Count - 1; $j -ge 0; $j--) { $lines.RemoveAt($hits[$j]) }
    $lines.Insert((FirstMatch), $wantLine)
    $changes += $wantLine
}
if ($changes.Count -eq 0) {
    Note 'OK     sshd_config already hardened'
} else {
    Act ('sshd_config: ' + ($changes -join ' | ')) {
        Copy-Item -Path $cfg -Destination "$cfg.bak" -Force
        Set-Content -Path $cfg -Value $lines -Encoding ascii
        & "$env:WINDIR\System32\OpenSSH\sshd.exe" -t
        if ($LASTEXITCODE -ne 0) {
            Copy-Item -Path "$cfg.bak" -Destination $cfg -Force
            throw 'sshd -t rejected the new sshd_config; the original was restored and sshd was not restarted'
        }
        Restart-Service -Name sshd
    }
}
return $out
```

### Step 4: prove it from audit01, then test JEA

Prime the audit user's known_hosts with every host key, so no SSH call ever stops at a yes/no prompt, then log in to each Windows host with the key:

```bash {title="audit01 (as your normal user; the heredoc runs as audit)"}
sudo -iu audit bash <<'END'
for h in dc01 dc02 ca01 fs01 sql01 ws01 ws02 lnx01; do
  ssh-keyscan -H "$h.ad.shellcore.net" >> ~/.ssh/known_hosts 2>/dev/null
done
for h in dc01 dc02 ca01 fs01 sql01 ws01 ws02; do
  ssh -o BatchMode=yes "$h" hostname
done
END
```

The heredoc matters. A bare `sudo -iu audit` on its own line opens an interactive shell and waits, so if you paste these lines or save them as a script, everything after it runs as **your** user once that shell exits: the host keys go to your own (missing) `~/.ssh` and every SSH fails with **Host key verification failed**. Feeding the loops to `bash` through the heredoc runs all of them as audit.

Each host must print its own name. `Permission denied (publickey)` on a host means its key file or Match block is wrong there: check that host's row in the Part C table and rerun the script. lnx01 is tested in Section 9.4, after its audit user exists.

> [!IMPORTANT] Updated 2026-12-14
> If every host but the DCs and ca01 drops the connection right after the key is accepted, check **Pre-Windows 2000 Compatible Access**. A Windows OpenSSH key logon is an S4U logon: the host asks a DC for a ticket on svc-audit's behalf, and to do that it must be able to read svc-audit's account. Once Authenticated Users is out of that group (Phase 5), member hosts can do so only if **Domain Computers** is in it. Without it the KDC refuses the request and sshd closes the connection. That happened to fs01, sql01, ws01 and ws02 on 2026-12-14. See [Lessons](/lessons/).

Then call the JEA endpoint as svc-audit from dc01:

```powershell {title="dc01: must print the first lines of secpol.cfg"}
(Invoke-Command -ComputerName fs01 -ConfigurationName AuditJEA `
  -Credential SHELLCORE\svc-audit -ScriptBlock { Get-SecurityPolicyExport }) -split "`r?`n" |
  Select-Object -First 5
```

Expect `[Unicode]` and `Unicode=yes` at the top. That proves GG-Audit maps to the role and the function runs under the virtual account.

### Step 5: call JEA from audit01 directly over WinRM

The collector cannot reach JEA through SSH (see the Remote Management Users note in Step 1), so audit01 calls each host's AuditJEA endpoint directly over WinRM on port 5985, authenticating with svc-audit's Kerberos ticket from the keytab. The MGMT firewall rules and the workstation WinRM rule both allow this from audit01, and Kerberos encrypts the traffic even though it is plain HTTP. Run everything below on audit01 as your normal user.

Install the build dependencies and a Python WinRM client (pypsrp) in a private environment for the audit user:

```bash {title="audit01"}
sudo dnf install gcc python3-devel krb5-devel
sudo -iu audit bash -c 'python3 -m venv ~/psrp && ~/psrp/bin/pip install "pypsrp[kerberos]"'
```

Write the collector script:

```bash {title="audit01"}
sudo tee /home/audit/jea-secpol.py > /dev/null <<'END'
#!/usr/bin/env python3
"""Export a host's security policy through its AuditJEA endpoint (WinRM + Kerberos)."""
import sys
from pypsrp.powershell import PowerShell, RunspacePool
from pypsrp.wsman import WSMan

host = sys.argv[1]
wsman = WSMan(f"{host}.ad.shellcore.net", ssl=False, auth="kerberos")
with RunspacePool(wsman, configuration_name="AuditJEA") as pool:
    ps = PowerShell(pool)
    ps.add_cmdlet("Get-SecurityPolicyExport")
    lines = ps.invoke()
    if ps.had_errors:
        for e in ps.streams.error:
            print(e, file=sys.stderr)
        sys.exit(1)
    print("\n".join(str(l) for l in lines))
END
sudo chown audit:audit /home/audit/jea-secpol.py
sudo chmod 750 /home/audit/jea-secpol.py
```

Test it against every Windows host:

```bash {title="audit01 (as your normal user; the heredoc runs as audit)"}
sudo -iu audit bash <<'END'
kinit -kt ~/krb5.keytab svc-audit@AD.SHELLCORE.NET
for h in dc01 dc02 ca01 fs01 sql01 ws01 ws02; do
  echo "== $h"
  ~/psrp/bin/python ~/jea-secpol.py "$h" > "/tmp/secpol-$h.txt" && head -3 "/tmp/secpol-$h.txt"
done
END
```

Each host must print `[Unicode]`, `Unicode=yes` and `[System Access]`. What the failures mean:

- **No Kerberos credentials available**: the `kinit` line failed. Redo the keytab in Step 2.
- **PSSession Configuration file path ... is not valid**: that host's AuditJEA registration is broken, usually because a run was interrupted while WinRM restarted. Rerun Push-AuditAccess.ps1 (Step 3); it unregisters and registers cleanly.
- **AuditJEA.psm1 cannot be loaded because running scripts is disabled**: an older endpoint without the session execution policy (Windows 11 defaults to Restricted). Rerun Push-AuditAccess.ps1.
- **None** printed instead of text: an older module that returned wrapped objects. Rerun Push-AuditAccess.ps1.

Next: [9.4 Collection layer](/build/phase-9-collection-and-agents/#94-collection-layer).
