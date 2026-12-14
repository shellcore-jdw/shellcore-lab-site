---
title: 'Appendix C. Troubleshooting'
linkTitle: 'C. Troubleshooting'
description: Symptom, likely cause and fix for the problems this build actually hits, from Windows setup to the audit pipeline.
weight: 150
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Appendix C (pages 125–127 of the PDF)
  - title: Lab journal, session of 2026-12-14 (Part 5)
    note: the rows added on 2026-12-14
  - title: Microsoft Learn, Security groups (Pre-Windows 2000 Compatible Access)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/understand-security-groups
  - title: Microsoft Learn, Protected Users security group
    url: https://learn.microsoft.com/en-us/windows-server/security/credentials-protection-and-management/protected-users-security-group
  - title: Microsoft Learn, Get-LapsADPassword
    url: https://learn.microsoft.com/en-us/powershell/module/laps/get-lapsadpassword
  - title: Microsoft Learn, Enable LDAP signing in Windows Server
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/enable-ldap-signing-in-windows-server
---

| Symptom | Likely cause | Fix |
|---|---|---|
| Windows setup shows no disk | No virtio storage driver | Load driver: `viostor\<os>\amd64` on the virtio CD |
| No network after install | No virtio NIC driver | Run `virtio-win-guest-tools.exe`, or NetKVM from the CD |
| UEFI VM drops to network boot | Missed the press-any-key prompt | `sudo virsh reset <vm>` with the viewer open |
| Every clone asks for a BitLocker key | Base image was encrypted | Decrypt the base before Sysprep and rebuild clones ([2.2](/build/phase-2-golden-images/)) |
| Sysprep fails on Windows 11 | Per-user Store app | Read `Panther\setupact.log` and remove the named Appx package |
| Sysprep fails with 0x800F0975 | Servicing holds reserved storage after patching | `DISM /Online /Set-ReservedStorageState /State:Disabled`, reboot, retry ([2.1](/build/phase-2-golden-images/)) |
| Terminal or powershell.exe fails 0xD000003A | Half-applied servicing state, not settled | Reboot until settled; use Win+R then `powershell`; `DISM /RestoreHealth` then `sfc /scannow` ([2.1](/build/phase-2-golden-images/)) |
| PXE then no bootable device after editing a VM | Boot order reverted on restart mid-install | `virt-xml <vm> --edit target=hda --disk path=<iso>` then `virt-xml <vm> --edit --boot cdrom,hd,menu=on` |
| virt-viewer window closes when a VM reboots | SPICE console lives in the QEMU process | `virt-viewer --reconnect --wait` reattaches on its own |
| virt-viewer prints a GSpice auto_usbredir warning | Harmless SPICE USB-redirection notice | Ignore it; the console works normally |
| Clients get no DHCP lease | Relay off, scope inactive, server not authorized, or fw01 rule | `Get-DhcpServerInDC`, `Get-DhcpServerv4Scope`, check DHCRelay and the CLIENTS rules |
| DHCP relay enabled and green but clients get APIPA | Checksum offload disabled in the GUI but fw01 not rebooted | Reboot fw01; the offload setting only applies on reboot: `sudo virsh reboot fw01` |
| A specific client will not lease | Client not on DHCP, or no reply crossing fw01 | `ipconfig /all`: 169.254.x.x = unanswered (offload/relay); leftover static on a clone = `Set-NetIPInterface -Dhcp Enabled` + renew; media disconnected = wrong vNIC |
| FoD or RSAT install fails 0x800f0954 | Client points at WSUS, which has no Features-on-Demand content | Enable the component-repair GPO to pull from Windows Update, or temporarily unset the WSUS location ([5.5](/build/phase-5-services/)) |
| `Add-DhcpServerv4Reservation` fails, DHCP 20013 | DHCP JET database error, often after a hard power-off of dc01 | `Restart-Service DHCPServer` to recover the DB then retry; or reconcile the scope; stop DCs gracefully |
| Domain join fails: domain not found | Client DNS points at the wrong server | `ipconfig /all`, then `nltest /dsgetdc:ad.shellcore.net` |
| Kerberos errors, KRB_AP_ERR_SKEW | Clock more than 5 minutes off | `w32tm /query /status` on the PDC and the client; `w32tm /resync` |
| dcdiag DNS failures | DC points only at itself, or missing forwarder | Partner first, loopback second; `Add-DnsServerForwarder` |
| Replication errors after a revert | USN rollback, no genid | Check for event 2095; add `<genid/>`; the DC may need forced demotion and rebuild |
| DFSR event 2213, SYSVOL replication stopped | DFSR database not shut down cleanly (hard power-off) | `Get-CimInstance -Namespace root/microsoftdfs -ClassName DfsrVolumeConfig \| Invoke-CimMethod -MethodName ResumeReplication`; then stop DCs gracefully to prevent it |
| dcdiag fails DFSREvent or SystemLog on a fresh DC | 24h log scan hits benign events (Secure Boot, DFSR 1202 race, DCOM 10010) | Not a health problem; verify with `net share` and DFSR event 4602. Functional tests passed or `dcdiag /q` would list them |
| `dcdiag /e` fails a remote DC with 0x6ba | That DC's firewall blocks remote event-log reads | Replication is fine (repadmin). Run `dcdiag /q` locally on it; `Enable-NetFirewallRule -DisplayGroup "Remote Event Log Management"` |
| Push-AuditAccess.ps1 lists a host as SKIPPED, or Invoke-Command fails with WinRMOperationTimeout | The VM is shut off, or nothing answers on TCP 5985 | `sudo virsh list --all` on corsair and start it; then the 5.6 WinRM check from dc01; rerun the script ([9.3](/build/phase-9-audit-box/)) |
| SSH works to some hosts but others say Permission denied (publickey,...) | That host's `sshd_config` has no `AllowGroups` entry for `shellcore\gg-audit` (Server 2025's default allows only administrators and "openssh users") | Rerun Deploy-SSHD.ps1 on it, or reboot it so the C-OpenSSH-Server startup script does; confirm in `Get-WinEvent -LogName OpenSSH/Operational` ([9.3](/build/phase-9-audit-box/)) |
| Nightly report.md is empty (0 lines) | Claude Code not signed in as audit; or the auditor was Hermes on a Claude subscription (HTTP 400: out of extra usage) | Read `claude.log` in the report folder; `sudo -iu audit claude` to sign in; the auditor line in run.sh must call `claude -p` ([9.6](/build/phase-9-collection-and-agents/)) |
| virsh snapshot fails on ws01 | Internal snapshots with UEFI NVRAM | Shut down and use `qemu-img snapshot` ([Operations](/build/operations/#snapshots)) |
| Stop script prints "failed to get domain 'attacker'" or 'audit01' | Those VMs are not built until 7.1 and 9.2 | Harmless; the loop skips them. Drop them from the list until built |
| Stop script sits on a blank cursor after "is being shutdown" | Wait loop polling until Windows guests power off | Normal; check from a second tab with `sudo virsh list --all`. Still running after ~5 min: shut down inside the guest |
| WinRE Command Prompt shows no disks | WinRE has no VirtIO storage driver | `drvload viostor.inf` from the virtio-win CD ([6.6](/build/phase-6-recovery/) step 4) |
| Restored DC comes up on DHCP, adapter named Ethernet 2 | New VM hardware, so Windows sees a new NIC | Set 10.10.10.10 on the adapter that is up ([6.6](/build/phase-6-recovery/) step 6) |
| First New-ADUser after invalidating the RID pool fails | That attempt is what requests the new RID pool | Run it again; it succeeds |
| Responder captures nothing | Debian not on the victim's L2 segment, or LLMNR disabled | Add the lab-clients NIC (7.6) and check the GPO link |
| ntlmrelayx fails on every target | SMB signing required (default on new builds) | Expected. Disable on one target on purpose (7.6) |
| Slow or dropped traffic through fw01 | VirtIO hardware checksum offload | OPNsense: Interfaces > Settings > Disable hardware checksum offload |
| Lab VM can reach your home LAN or the host | WAN NAT with no egress block | Add the home-LAN and This-Firewall block rules ([firewall policy table](/build/design/)) |
| secretsdump says STATUS_ACCOUNT_RESTRICTION | Target account is in Protected Users (NTLM blocked) | Use Kerberos against the FQDN with `-k -no-pass` (7.10) |
| Install-AdcsCertificationAuthority fails 0x80072082 (ERROR_DS_RANGE_CONSTRAINT) | Running as the local admin, not an Enterprise Admin, so the enterprise-CA write to AD is refused | Log on as `SHELLCORE\Administrator` (check with `whoami`), or add `-Credential SHELLCORE\Administrator` ([5.1](/build/phase-5-services/)) |
| certtmpl.msc / Add-CATemplate: "the specified domain could not be contacted" | Same local-admin trap: the console cannot query AD as a non-domain account | Log on as `SHELLCORE\Administrator` and reopen the console ([5.1](/build/phase-5-services/)) |
| New-Partition: the requested access path is already in use | base-ws2025 ships a stray ~900 MB partition lettered D:, so the clone collides | `Remove-PartitionAccessPath` to free D: first, then re-run; or target the data disk by number ([5.2](/build/phase-5-services/)) |

> [!IMPORTANT] Updated 2026-12-14
> The SSH Permission-denied row used to say "rerun Push-AuditAccess.ps1 (it appends
> shellcore\gg-audit)". Since the 2026-12-14 fixes, Deploy-SSHD.ps1 sets `AllowGroups` on every
> Windows host and the C-OpenSSH-Server GPO reapplies it at every boot, so that is the fix now.
> The rows below were added from the [2026-12-14 fix run](/log/2026-12-14-fixes/); each one
> happened in this lab.

| Symptom | Likely cause | Fix |
|---|---|---|
| SSH key logons to member hosts (fs01, sql01, ws01, ws02) reset right after sshd restarts; the DC logs event 4769 for svc-audit with failure 0x6 | sshd's S4U logon needs the host to read the user in AD, which Pre-Windows 2000 Compatible Access granted through Authenticated Users. Removing it breaks S4U | Add `Domain Computers` to Pre-Windows 2000 Compatible Access, then refresh each host's tickets: `klist -li 0x3e7 purge` (or reboot) ([lessons](/lessons/)) |
| svc-audit's AD queries return users with empty flags (no `userAccountControl`, no `pwdLastSet`) | The same group was svc-audit's only read of user objects | `dsacls <OU> /I:S /G 'SHELLCORE\GG-Audit:GR;;user'` on OU=Corp, OU=Admin and CN=Users (tier0.ps1 step 7) ([lessons](/lessons/)) |
| `Invoke-Command -ComputerName dc01` from dc01 itself fails "Access is denied" as adm-t0-sadmin | Most likely Protected Users: adm-t0-sadmin is a member, and the loopback WinRM logon is refused on the host itself (no Kerberos ticket or DC logon is recorded) | Run the command locally, without remoting. Remoting to other hosts by name works ([lessons](/lessons/)) |
| `Get-LapsADPassword` on a server returns DecryptionStatus Unauthorized when run on dc01 as Tier 0 | `-Credential` is only used to query AD; decryption uses the signed-in user (or `-DecryptionCredential`), and the password is encrypted to GG-Tier1-Admins | Expected: Tier 0 can't read Tier 1's passwords. Run it as a GG-Tier1-Admins member, signed in or through `-DecryptionCredential` ([4.6](/build/phase-4-policy/)) |
| A client's LDAP binds fail after the DC hardening | C-Sec-DC-Baseline requires LDAP signing and channel binding; the client does an unsigned simple bind | Check the DCs for event 2887 (a daily count of unsigned binds); set the "16 LDAP Interface Events" diagnostic setting to 2 and read event 2889, which names the client's IP; fix the client. tier0.ps1 skips enforcement if 2887 was logged in the last 7 days |
