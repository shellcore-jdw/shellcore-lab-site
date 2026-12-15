---
title: 'Phase 4. Administration: Group Policy, LAPS and delegation'
linkTitle: '4b. Group Policy, LAPS, delegation'
description: Sixteen GPOs built mostly by script, the tier rules Windows itself enforces, a unique rotating local admin password on every machine, and a help desk that can reset passwords and nothing else.
weight: 61
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 4, sections 4.5–4.7 (pages 38–50 of the PDF), updated 2026-12-14
  - title: Microsoft Learn, Create and manage the Central Store
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-client/group-policy/create-and-manage-central-store
  - title: Microsoft Learn, Control SMB signing behavior
    url: https://learn.microsoft.com/en-us/windows-server/storage/file-server/smb-signing
  - title: Microsoft Learn, Configure a Local Group preference item (Create, Replace, Update, Delete)
    url: https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-server-2008-R2-and-2008/cc732525(v=ws.11)
  - title: Microsoft Learn, Advanced security audit policy settings
    url: https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/advanced-security-audit-policy-settings
  - title: Microsoft Learn, Audit Computer Account Management (one of the per-subcategory pages used for the event IDs)
    url: https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/audit-computer-account-management
  - title: Microsoft Learn, How to enable LDAP signing in Windows Server
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/enable-ldap-signing-in-windows-server
  - title: Microsoft Support, LDAP channel binding and LDAP signing requirements for Windows (KB4520412)
    url: https://support.microsoft.com/en-us/topic/2020-2023-and-2024-ldap-channel-binding-and-ldap-signing-requirements-for-windows-kb4520412-ef185fb8-00f7-167d-744c-f299a66fc00a
  - title: Microsoft Learn, Windows LAPS overview
    url: https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-overview
  - title: Microsoft Learn, Windows LAPS architecture (password encryption)
    url: https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-concepts-overview
  - title: Microsoft Learn, Windows LAPS policy settings
    url: https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-management-policy-settings
  - title: Microsoft Learn, Get-LapsADPassword
    url: https://learn.microsoft.com/en-us/powershell/module/laps/get-lapsadpassword
  - title: Microsoft Learn, Dsacls
    url: https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-server-2012-r2-and-2012/cc771151(v=ws.11)
  - title: Microsoft Learn, Appendix C, Protected accounts and groups in Active Directory (AdminSDHolder)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/plan/security-best-practices/appendix-c--protected-accounts-and-groups-in-active-directory
---

## 4.5 Group Policy

Learn the processing order: **Local, Site, Domain, OU** (LSDOU), with the nearest OU applied last and
winning. Then learn the exceptions: Enforced links, Block Inheritance, security filtering and WMI
filtering.

### ADMX, ADML and the Central Store

Everything under **Administrative Templates** in the Group Policy editor is defined by template files.
An **ADMX** file describes each setting and, crucially, the registry value it writes; the matching
**ADML** is the language pack with the names and help text you see. So most Administrative Templates
settings are registry values with a GUI on top, which is why the script below can set them from
PowerShell instead of you clicking through them.

By default each admin machine edits GPOs with its own local templates in `C:\Windows\PolicyDefinitions`,
so two machines can show different settings. A **Central Store** in SYSVOL gives every editor in the
domain one shared, version-matched set, and SYSVOL replication carries it to dc02. Create it once, on
dc01:

```powershell {title="dc01"}
Copy-Item -Path C:\Windows\PolicyDefinitions `
  -Destination "\\ad.shellcore.net\SYSVOL\ad.shellcore.net\Policies\" -Recurse
Get-ChildItem -Path "\\ad.shellcore.net\SYSVOL\ad.shellcore.net\Policies\PolicyDefinitions" `
  -Filter "LAPS.admx"
```

From then on the editor reads the Central Store instead of the local folder. A new template you add
later (Edge, Chrome, a newer Windows release) goes there too: the ADMX in the root, the ADML in the
`en-US` subfolder. A setting pushed by script whose template is missing still applies; it just shows up
in reports as **Extra Registry Settings**.

### Build the GPOs with a script

Clicking through sixteen GPOs by hand is slow and easy to get wrong. Build them with a script, and keep
the GUI for the few settings that cannot be scripted cleanly. Save the four parts below, in order, as
one file, `C:\Lab\Build-GPOs.ps1` on dc01. It is safe to re-run: GPOs and links that already exist are
skipped and the firewall rules are replaced.

**Part 1** creates every GPO and links it to its OU. Run Sections
[4.1](/build/phase-4-identity/#41-admin-accounts-and-tiering) and
[4.2](/build/phase-4-identity/#42-departments-users-and-groups-at-scale) first, since later parts
reference the tier and department groups.

```powershell {title="C:\Lab\Build-GPOs.ps1, part 1 of 4"}
# Build-GPOs.ps1
# Run on dc01 in an elevated PowerShell as SHELLCORE\Administrator.
#
# Creates and links every GPO from runbook Sections 4.5 and 4.6, then fills in every
# setting that is plain registry policy or firewall policy. Safe to re-run: GPOs and
# links that already exist are skipped, and the firewall rules are replaced.
#
# Settings this script cannot write are in runbook Section 4.5, "Finish the GUI-only settings",
# and in the comment block at the bottom of this file.
$domain = "ad.shellcore.net"
$base   = "DC=ad,DC=shellcore,DC=net"
$corp   = "OU=Corp,$base"
$ws     = "OU=Workstations,$corp"
$srv    = "OU=Servers,$corp"
$users  = "OU=Users,$corp"
$dcs    = "OU=Domain Controllers,$base"
# Tier 0 member servers (ca01). Section 3.2 creates this OU; this line only covers a lab
# built from an older copy of the runbook.
$t0srv  = "OU=Servers,OU=Tier0,OU=Admin,$base"
if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$t0srv'")) {
  New-ADOrganizationalUnit -Name "Servers" -Path "OU=Tier0,OU=Admin,$base"
}
# Subnets allowed to reach WinRM and WMI on the workstations:
# MGMT (audit01) and SERVERS (dc01, where you run admin tooling). Edit if you remote from elsewhere.
$adminNets = "10.10.50.0/24", "10.10.10.0/24"
# =====================================================================================
# 1. Create every GPO and link it. Existing GPOs and links are left alone.
# =====================================================================================
$gpoLinks = [ordered]@{
  "C-Sec-DisableLLMNR"          = @($corp, $t0srv)
  "C-Sec-SMBSigning"            = @($corp, $t0srv)
  "C-Sec-DenyTier-Servers"      = @($srv)
  "C-Sec-DenyTier-Workstations" = @($ws)
  "C-Sec-DC-Baseline"           = @($dcs)
  "C-T0-Servers-Baseline"       = @($t0srv)
  "C-WS-LocalAdmins"            = @($ws)
  "C-Srv-LocalAdmins"           = @($srv)
  "C-Srv-Hardening"             = @($srv)
  "C-WS-Firewall"               = @($ws)
  "C-WS-WinRM"                  = @($ws)
  "C-WS-LAPS"                   = @($ws)
  "C-Srv-LAPS"                  = @($srv)
  "C-T0-LAPS"                   = @($t0srv)
  "C-Audit-Baseline"            = @($dcs, $corp, $t0srv)
  "U-Drives-Finance"            = @($users)
}
foreach ($name in $gpoLinks.Keys) {
  if (-not (Get-GPO -Name $name -ErrorAction SilentlyContinue)) {
    New-GPO -Name $name | Out-Null
    Write-Host "Created GPO  $name"
  }
  foreach ($target in $gpoLinks[$name]) {
    $linked = (Get-GPInheritance -Target $target).GpoLinks.DisplayName
    if ($linked -notcontains $name) {
      New-GPLink -Name $name -Target $target -LinkEnabled Yes | Out-Null
      Write-Host "Linked       $name -> $target"
    }
  }
}
# C-Sec-DC-Baseline goes first on the Domain Controllers OU (link order 1), above the
# Default Domain Controllers Policy, so its settings win if both ever define the same one.
Set-GPLink -Name "C-Sec-DC-Baseline" -Target $dcs -Order 1 | Out-Null
```

> [!IMPORTANT] Updated 2026-12-14
> Part 1 now creates five more GPOs and links three existing ones to the Tier 0 server OU as well:
> **C-Sec-DC-Baseline** (tier deny rules, LDAP signing and channel binding, SMB client signing and no
> Print Spooler on the domain controllers), **C-T0-Servers-Baseline** and **C-T0-LAPS** for ca01, and
> **C-Srv-LAPS** and **C-Srv-Hardening** for the Tier 1 servers. The first audit found the DCs had no tier
> deny at all, ca01 was administered by Tier 1, the servers had no LAPS, and Print Spooler ran everywhere
> ([findings 1, 5, 6 and 9](/findings/)). The names, links and settings are exactly what the fix script
> `tier0.ps1` applied to the lab that day ([Fixes](/fixes/)). C-PKI-Autoenroll and C-OpenSSH-Server are
> linked to the Tier 0 server OU later, in
> [Section 5.1](/build/phase-5-services/#51-ad-certificate-services-ca01) and
> [Section 9.3](/build/phase-9-audit-box/#93-svc-audit-keytab-and-ssh-and-jea-on-every-host), because
> they do not exist yet at this point.

**Part 2** turns off LLMNR and configures all three pieces WinRM needs on Windows 11: the listener
policy, the service start type, and inbound firewall rules for WinRM and WMI that only accept the admin
subnets in `$adminNets`. Edit that variable in part 1 if you remote from somewhere else.

```powershell {title="C:\Lab\Build-GPOs.ps1, part 2 of 4"}
# =====================================================================================
# 2. C-Sec-DisableLLMNR
#    Admin Templates > Network > DNS Client > Turn off multicast name resolution = Enabled
# =====================================================================================
Set-GPRegistryValue -Name "C-Sec-DisableLLMNR" `
  -Key "HKLM\Software\Policies\Microsoft\Windows NT\DNSClient" `
  -ValueName "EnableMulticast" -Type DWord -Value 0
# =====================================================================================
# 3. C-WS-WinRM  (all three parts Windows 11 needs)
# =====================================================================================
# Part 1: Admin Templates > Windows Components > WinRM Service >
#         Allow remote server management through WinRM = Enabled, filters *
$winrm = "HKLM\Software\Policies\Microsoft\Windows\WinRM\Service"
Set-GPRegistryValue -Name "C-WS-WinRM" -Key $winrm -ValueName "AllowAutoConfig" -Type DWord -Value 1
Set-GPRegistryValue -Name "C-WS-WinRM" -Key $winrm -ValueName "IPv4Filter" -Type String -Value "*"
Set-GPRegistryValue -Name "C-WS-WinRM" -Key $winrm -ValueName "IPv6Filter" -Type String -Value "*"
# Part 2: WinRM service to Automatic.
# This key is NOT under \Policies\, so it tattoos (stays set if you unlink the GPO).
# That is harmless here because you want WinRM on for good. It takes effect at the
# workstation's next reboot, not at gpupdate.
Set-GPRegistryValue -Name "C-WS-WinRM" `
  -Key "HKLM\SYSTEM\CurrentControlSet\Services\WinRM" `
  -ValueName "Start" -Type DWord -Value 2
# Part 3: inbound firewall rules for WinRM and WMI, only from the admin subnets.
$wrStore = "$domain\C-WS-WinRM"
$wrRules = "Lab-WinRM-HTTP-In", "Lab-WMI-DCOM-In", "Lab-WMI-WINMGMT-In"
Remove-NetFirewallRule -PolicyStore $wrStore -Name $wrRules -ErrorAction SilentlyContinue
New-NetFirewallRule -PolicyStore $wrStore -Name "Lab-WinRM-HTTP-In" `
  -DisplayName "Lab: WinRM HTTP-In (TCP 5985)" -Direction Inbound -Action Allow `
  -Protocol TCP -LocalPort 5985 -RemoteAddress $adminNets -Profile Any | Out-Null
New-NetFirewallRule -PolicyStore $wrStore -Name "Lab-WMI-DCOM-In" `
  -DisplayName "Lab: WMI DCOM-In (TCP 135)" -Direction Inbound -Action Allow `
  -Protocol TCP -LocalPort 135 -Program "%SystemRoot%\system32\svchost.exe" `
  -Service "RpcSs" -RemoteAddress $adminNets -Profile Any | Out-Null
New-NetFirewallRule -PolicyStore $wrStore -Name "Lab-WMI-WINMGMT-In" `
  -DisplayName "Lab: WMI WINMGMT-In" -Direction Inbound -Action Allow `
  -Protocol TCP -Program "%SystemRoot%\system32\svchost.exe" `
  -Service "Winmgmt" -RemoteAddress $adminNets -Profile Any | Out-Null
```

> [!NOTE]
> **Note:** The WinRM service setting writes under `...\Services\WinRM`, not under `\Policies\`, so it
> **tattoos**: it stays set even after you unlink the GPO. That is harmless here, because you want WinRM
> on for good. It takes effect at each workstation's next reboot, not at `gpupdate`.

**Part 3** sets the workstation firewall (all profiles on, inbound blocked by default) and the Windows
LAPS policies used in [Section 4.6](#46-windows-laps). Firewall rules and profiles go straight into a
GPO by naming it as the policy store, `ad.shellcore.net\<GPO name>`.

```powershell {title="C:\Lab\Build-GPOs.ps1, part 3 of 4"}
# =====================================================================================
# 4. C-WS-Firewall
#    All three profiles on, inbound blocked by default, outbound allowed.
# =====================================================================================
Set-NetFirewallProfile -PolicyStore "$domain\C-WS-Firewall" -Profile Domain, Private, Public `
  -Enabled True -DefaultInboundAction Block -DefaultOutboundAction Allow
# =====================================================================================
# 5. C-WS-LAPS  (Admin Templates > System > LAPS)
#    Run the Section 4.6 Update-LapsADSchema and permission cmdlets too, before or after.
# =====================================================================================
$laps = "HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\LAPS"
# 2 = back up to Active Directory
Set-GPRegistryValue -Name "C-WS-LAPS" -Key $laps -ValueName "BackupDirectory" `
  -Type DWord -Value 2
# Manage labadmin (the built-in Administrator is disabled on your Windows 11 base)
Set-GPRegistryValue -Name "C-WS-LAPS" -Key $laps -ValueName "AdministratorAccountName" `
  -Type String -Value "labadmin"
Set-GPRegistryValue -Name "C-WS-LAPS" -Key $laps -ValueName "PasswordLength" `
  -Type DWord -Value 20
Set-GPRegistryValue -Name "C-WS-LAPS" -Key $laps -ValueName "PasswordAgeDays" `
  -Type DWord -Value 30
# Your domain is 2025 functional level, so LAPS encrypts the stored password, and only
# the encryption principal can decrypt it. Without this, GG-Tier2-Admins can read the
# attribute but cannot decrypt the password.
Set-GPRegistryValue -Name "C-WS-LAPS" -Key $laps -ValueName "ADPasswordEncryptionPrincipal" `
  -Type String -Value "SHELLCORE\GG-Tier2-Admins"
# =====================================================================================
# 5b. C-Srv-LAPS (Tier 1 servers) and C-T0-LAPS (ca01)
#     Same settings, but no AdministratorAccountName: on servers LAPS manages the
#     built-in Administrator (RID 500), the enabled local admin account there.
#     Each tier decrypts only its own servers.
# =====================================================================================
$serverLaps = [ordered]@{
  "C-Srv-LAPS" = "SHELLCORE\GG-Tier1-Admins"
  "C-T0-LAPS"  = "SHELLCORE\Domain Admins"
}
foreach ($gpo in $serverLaps.Keys) {
  Set-GPRegistryValue -Name $gpo -Key $laps -ValueName "BackupDirectory" -Type DWord -Value 2
  Set-GPRegistryValue -Name $gpo -Key $laps -ValueName "PasswordLength" -Type DWord -Value 20
  Set-GPRegistryValue -Name $gpo -Key $laps -ValueName "PasswordAgeDays" -Type DWord -Value 30
  Set-GPRegistryValue -Name $gpo -Key $laps -ValueName "ADPasswordEncryptionPrincipal" `
    -Type String -Value $serverLaps[$gpo]
}
```

> [!IMPORTANT] Updated 2026-12-14
> Block 5b is new. The original runbook gave LAPS to the workstations only, so the built-in
> Administrator on ca01, fs01 and sql01 was enabled with a password nobody rotated
> ([finding 6](/findings/)). The values match the fix that ran in the lab on 2026-12-14.

**Part 4** prints what is now linked where:

```powershell {title="C:\Lab\Build-GPOs.ps1, part 4 of 4"}
# =====================================================================================
# 6. Report
# =====================================================================================
Write-Host ""
Write-Host "GPOs and their links:"
foreach ($t in $dcs, $corp, $ws, $srv, $users, $t0srv) {
  $names = (Get-GPInheritance -Target $t).GpoLinks.DisplayName -join ", "
  Write-Host "  $t"
  Write-Host "      $names"
}
Write-Host ""
Write-Host "Done. Now finish the GUI-only settings in runbook Section 4.5."
```

The original script file ends with a `<# ... #>` comment block that recaps every GUI-only setting the script
cannot write (the ones in the next section); it is not reprinted here to avoid duplicating that section.
Run the script from an elevated PowerShell as `SHELLCORE\Administrator`. If you saved it from a browser or
copied it in from another machine, unblock it first:

```powershell {title="dc01 (elevated)"}
Unblock-File -Path C:\Lab\Build-GPOs.ps1
Set-Location -Path C:\Lab
.\Build-GPOs.ps1
```

> [!WARNING] Lab drift (2026-12-14)
> The live lab also has a GPO named **U-Desktop-Baseline**, linked first on `OU=Users,OU=Corp`, that
> nothing in this runbook creates. It is not part of the design above. Find out where it came from
> before the next rebuild, then either document it here or remove it.

### Finish the GUI-only settings

Ten GPOs still need their settings filled in by hand. Those settings live in parts of a GPO that
`Set-GPRegistryValue` does not write: the security template (security options, user rights and system
services), the advanced audit policy, and Group Policy Preferences. The script has already created and
linked all ten, so you only fill in settings here.

**Opening a GPO for editing** works the same way every time. On dc01 run `gpmc.msc`. In the left pane
expand **Forest: ad.shellcore.net > Domains > ad.shellcore.net > Group Policy Objects**, right-click the
GPO and choose **Edit**. That opens the Group Policy Management Editor, and every path below starts from
its left pane. Each change saves when you click OK; just close the editor when you finish.

Each check below begins with `gpupdate /force` on the machine it names, so the GPO is actually applied
before you read it back. This is the single most common reason a setting looks wrong: it was correct in
the GPO, but the client had not refreshed yet.

**1. C-Sec-SMBSigning** (linked to Corp, so every member server and workstation, and to the Tier 0
server OU for ca01)

**What it does:** requires a cryptographic signature on every SMB connection, in both directions. An
attacker who captures someone's NTLM login cannot relay it to another machine's file shares, because
they cannot sign the session. [Section 7.6](/build/phase-7-attack/) unlinks this GPO to show the relay
attack working, then relinks it to show it failing.

On Windows 11 24H2 and Server 2025, SMB signing is already required by default, so on those machines
this GPO mostly backstops the OS. It still earns its place: a Server 2025 file server requires only
**outbound** signing by default, not inbound, so the GPO is what forces inbound signing on fs01 and the
other servers, and it keeps the policy consistent for any down-level host.

1. Go to **Computer Configuration > Policies > Windows Settings > Security Settings > Local Policies >
   Security Options**.
2. Double-click **Microsoft network server: Digitally sign communications (always)**. Tick **Define this
   policy setting**, choose **Enabled**, click OK.
3. Double-click **Microsoft network client: Digitally sign communications (always)** and do the same.

```powershell {title="ws01 check: both should say True"}
gpupdate /force
Get-SmbServerConfiguration | Select-Object RequireSecuritySignature
Get-SmbClientConfiguration | Select-Object RequireSecuritySignature
```

> [!WARNING]
> **Watch out:** SMB signing is set in the GUI on purpose. Its registry values live under
> `...\Services\LanmanServer` and `LanmanWorkstation`, not under `\Policies\`, so a script-pushed value
> would tattoo and would not revert when you unlink the GPO in [Section 7.6](/build/phase-7-attack/).

**2. C-Sec-DenyTier-Servers** (linked to Servers) **and C-Sec-DenyTier-Workstations** (linked to
Workstations)

**What they do:** enforce the tier model from
[Section 4.1](/build/phase-4-identity/#41-admin-accounts-and-tiering). When an account logs on to a
machine, its credentials sit in that machine's memory, where anyone who is a local admin there can steal
them with a tool like mimikatz. So a Domain Admin password must never be typed on a workstation. These
GPOs turn that rule from a habit into something Windows refuses to do: member servers refuse Tier 0 and
Tier 2 accounts, and workstations refuse Tier 0 and Tier 1. Each GPO sets the same four rights, which
between them cover every way to log on:

| User right | Blocks |
|---|---|
| Deny log on locally | Signing in at the console, and `runas` |
| Deny log on through Remote Desktop Services | RDP |
| Deny access to this computer from the network | Network logons: file shares, admin shares, WinRM and PowerShell remoting, most remote admin tools |
| Deny log on as a batch job | Scheduled tasks running as that account |

For **C-Sec-DenyTier-Servers**:

1. Go to **Computer Configuration > Policies > Windows Settings > Security Settings > Local Policies >
   User Rights Assignment**.
2. Double-click **Deny log on locally** and tick **Define these policy settings**.
3. Click **Add User or Group**, then **Browse**. Type `GG-Tier0-Admins`, click **Check Names** (the name
   underlines when it resolves), then OK, then OK.
4. Click **Add User or Group** again and add `GG-Tier2-Admins` the same way. The list now shows
   SHELLCORE\GG-Tier0-Admins and SHELLCORE\GG-Tier2-Admins. Click OK.
5. Repeat steps 2 to 4 for the other three rights: **Deny log on through Remote Desktop Services**,
   **Deny access to this computer from the network**, and **Deny log on as a batch job**.

For **C-Sec-DenyTier-Workstations**, do exactly the same, but add `GG-Tier0-Admins` and
`GG-Tier1-Admins`.

```text {title="ws01 check: the first is refused, the second opens a window"}
gpupdate /force
runas /user:SHELLCORE\adm-t0-sadmin cmd
runas /user:SHELLCORE\adm-t2-sadmin cmd
```

The refusal reads **the user has not been granted the requested logon type at this computer**. That is
the deny right working. Check the Servers GPO the same way once your member servers exist in Phase 5.
These two GPOs do not touch the domain controllers, which live in their own OU and get their own deny
rules from C-Sec-DC-Baseline (item 6 below). They name the tier groups only, so the built-in
`SHELLCORE\Administrator` stays usable as your break-glass account.

**3. C-WS-LocalAdmins** (linked to Workstations) **and C-Srv-LocalAdmins** (linked to Servers)

**What they do:** make each tier's admin group a member of the local Administrators group on its own
tier of machines. After this, `adm-t2-sadmin` is a local admin on every workstation and `adm-t1-sadmin`
on every member server, without you visiting each machine. This is the allow side of the tier model; the
deny GPOs above are the block side.

They use **Group Policy Preferences**, which edit the group's membership, set to **Update**. Update only
adds the members you list. **Replace** would delete the group's current members and rebuild it from the
GPO alone, which removes `labadmin`, the account LAPS manages.

For **C-WS-LocalAdmins**:

1. Go to **Computer Configuration > Preferences > Control Panel Settings > Local Users and Groups**.
2. Right-click the empty right-hand pane and choose **New > Local Group**.
3. Set **Action** to **Update**.
4. Open the **Group name** drop-down and choose **Administrators (built-in)**. The built-in entry matches
   the group by its well-known SID, so it works whatever the group is called.
5. Leave **Rename to** empty. Leave **Delete all member users** and **Delete all member groups**
   unticked; ticking them would turn this into a wipe.
6. Under **Members**, click **Add**. Click the **...** button next to Name, type `GG-Tier2-Admins`, click
   Check Names, then OK. Leave Action as **Add to this group** and click OK.
7. Click OK. The pane now shows an item named Administrators (built-in) with action Update.

For **C-Srv-LocalAdmins**, do the same, but add `GG-Tier1-Admins`.
[Section 4.12](/build/phase-4-infrastructure/#412-remote-administration) and
[Phase 9](/build/phase-9-audit-box/) need it for remote management of member servers.

**ws01 check: lists SHELLCORE\GG-Tier2-Admins alongside labadmin**

```powershell
gpupdate /force
Get-LocalGroupMember -Group Administrators
```

> [!NOTE]
> **What the audit later found:** Update has a cost: it never removes a member that should not be there.
> The audit found an unexplained extra local admin, `labuser`, on ws02. Switching these GPOs to Replace
> would have removed it, but it would also have removed `labadmin`, exactly as warned above. The fix
> disabled the stray account directly instead. See [Findings](/findings/) and [Lessons](/lessons/).

**4. U-Drives-Finance** (linked to Users)

**What it does:** maps drive F: to the Finance share at logon, for Finance users only. It is a **User**
Configuration setting, so it follows the person rather than the machine, which is why it is linked to the
Users OU. **Item-level targeting** narrows it further to members of `GG-Finance-Users`. The share itself,
`\\ad.shellcore.net\Public\Finance`, is created on fs01 in
[Section 5.2](/build/phase-5-services/#52-file-services-fs01), so build the GPO now and test it after 5.2.

1. Go to **User Configuration > Preferences > Windows Settings > Drive Maps**.
2. Right-click the empty right-hand pane and choose **New > Mapped Drive**.
3. On the **General** tab: set **Action** to **Update**; set **Location** to
   `\\ad.shellcore.net\Public\Finance`; tick **Reconnect**; set **Label as** to `Finance`; under Drive
   Letter choose **Use** and pick **F**.
4. On the **Common** tab: tick **Item-level targeting**, then click **Targeting**.
5. In the Targeting Editor choose **New Item > Security Group**. Click the **...** button next to Group,
   type `GG-Finance-Users`, click Check Names, then OK. Leave **User in group** selected. Click OK.
6. Click OK to save the drive map.

Check it after Section 5.2: sign in to ws01 as `aortiz` (Finance) and drive F: is there; sign in as
`pshah` (Sales) and it is not. `net use` lists mapped drives.

**5. C-Audit-Baseline** (linked to Domain Controllers, Corp and the Tier 0 server OU)

**What it does:** turns on the Security-log events that the [Section 7.11](/build/phase-7-attack/)
detection table looks for. Without it, most of the attacks you run in Phase 7 leave little or nothing
behind. It is linked to the Domain Controllers OU, where the Kerberos and directory events happen, to
Corp, for logons, new services and process starts on servers and workstations, and to the Tier 0 server
OU, because ca01 does not sit under Corp. It has two parts.

**Part A, the audit subcategories.** Go to **Computer Configuration > Policies > Windows Settings >
Security Settings > Advanced Audit Policy Configuration > Audit Policies**. For each row below, open the
category folder, double-click the subcategory, tick **Configure the following audit events**, tick
Success and/or Failure as listed, and click OK.

| Category folder | Subcategory | Tick | Events it produces |
|---|---|---|---|
| Account Logon | Audit Credential Validation | S + F | 4776 (NTLM logons) |
| Account Logon | Audit Kerberos Authentication Service | S + F | 4768, 4771 (AS-REP roasting, spraying) |
| Account Logon | Audit Kerberos Service Ticket Operations | S + F | 4769 (Kerberoasting) |
| Logon/Logoff | Audit Logon | S + F | 4624, 4625 (logons, spraying) |
| Logon/Logoff | Audit Special Logon | S | 4672, 4964 (logons with admin-equivalent privileges) |
| Account Management | Audit User Account Management | S + F | 4720 and related (account changes) |
| Account Management | Audit Security Group Management | S | 4728, 4732 (group membership) |
| Account Management | Audit Computer Account Management | S + F | 4741, 4742, 4743 (computer accounts created, changed, deleted) |
| Account Management | Audit Other Account Management Events | S + F | 4782, 4793 (password hash read for migration, password policy checks) |
| DS Access | Audit Directory Service Access | S + F | 4662 (DCSync) |
| DS Access | Audit Directory Service Changes | S | 5136 (ACL and object changes) |
| Object Access | Audit Certification Services | S + F | 4886, 4887 (cert request, issue) on ca01 |
| Object Access | Audit Detailed File Share | F | 5145 (refused access to a share object) |
| Policy Change | Audit Audit Policy Change | S + F | 4719 and related (someone changed the audit policy) |
| Policy Change | Audit Authentication Policy Change | S | 4706, 4713, 4739 and related (trusts, Kerberos and domain policy) |
| Privilege Use | Audit Sensitive Privilege Use | S + F | 4673, 4674 (sensitive privileges used) |
| Detailed Tracking | Audit Process Creation | S | 4688 (process starts) |
| System | Audit Security System Extension | S | 4697 (new service, e.g. psexec) |

> [!IMPORTANT] Updated 2026-12-14
> Seven rows are new: Special Logon, Computer Account Management, Other Account Management Events,
> Detailed File Share, Audit Policy Change, Authentication Policy Change and Sensitive Privilege Use. The
> first audit found the baseline would have logged little of the CA takeover and machine-account abuse it
> was reporting ([finding 10](/findings/)). The fix script added the same seven, with the same
> Success/Failure choices, to the lab's C-Audit-Baseline. The read-only audit account cannot run
> `auditpol`, so the effective policy on each host still has to be checked by hand with the command below.

**Part B, the override switch.** Go to **Computer Configuration > Policies > Windows Settings > Security
Settings > Local Policies > Security Options**, double-click **Audit: Force audit policy subcategory
settings (Windows Vista or later) to override audit policy category settings**, tick **Define this
policy setting**, choose **Enabled**, and click OK.

Part B matters because Windows has two audit systems: the old one, with nine broad categories under
Local Policies > Audit Policy, and the newer one, with the detailed subcategories you set in Part A. If
any GPO sets the old categories, this switch makes your subcategories win. Without it, an old category
setting can silently replace your detailed policy.

**dc01 check: the subcategories above show Success and Failure as set**

```text
gpupdate /force
auditpol /get /category:*
```

**6. C-Sec-DC-Baseline** (linked first, link order 1, to Domain Controllers)

**What it does:** gives the domain controllers the tier rule the deny GPOs above give every other
machine, and closes the relay and coercion paths that end at a DC. Tier 1 and Tier 2 accounts can no
longer sign in to a DC at the console, over RDP, as a batch job or as a service. Network logon is
deliberately **not** denied: every account needs it for SYSVOL and Group Policy. LDAP signing and channel
binding stop a relayed NTLM login from being replayed against LDAP on the DC, and Print Spooler, which
has no job on a DC, is a well-known way to coerce a DC into authenticating to an attacker.

First check that no client binds to LDAP without signing, because once signing is required those binds
fail. Event 2887 counts them; run this on dc01:

```powershell {title="dc01"}
Get-ADDomainController -Filter * | ForEach-Object {
  Invoke-Command -ComputerName $_.HostName -ScriptBlock {
    $n = @(Get-WinEvent -FilterHashtable @{ LogName = 'Directory Service'; Id = 2887
           StartTime = (Get-Date).AddDays(-7) } -ErrorAction SilentlyContinue).Count
    "$env:COMPUTERNAME unsigned LDAP binds (event 2887) in 7 days: $n"
  }
}
```

Both DCs should report 0. If one does not, set the **16 LDAP Interface Events** diagnostics value to 2
on that DC, read event **2889**, which names each unsigned client by IP address, and fix those clients
before you set steps 2 and 3 below.

1. Go to **Computer Configuration > Policies > Windows Settings > Security Settings > Local Policies >
   User Rights Assignment**. Set **Deny log on locally**, **Deny log on through Remote Desktop Services**,
   **Deny log on as a batch job** and **Deny log on as a service** to `GG-Tier1-Admins` and
   `GG-Tier2-Admins`, adding them the same way as in item 2. Leave **Deny access to this computer from the
   network** undefined.
2. In **Security Options**, set **Domain controller: LDAP server signing requirements** to **Require
   signing**.
3. In **Security Options**, set **Domain controller: LDAP server channel binding token requirements** to
   **Always**.
4. In **Security Options**, set **Microsoft network client: Digitally sign communications (always)** to
   **Enabled**.
5. Go to **Computer Configuration > Policies > Windows Settings > Security Settings > System Services**,
   double-click **Print Spooler**, tick **Define this policy setting**, choose **Disabled**, click OK.

**dc01, then dc02 check: 2 and 2, True, and Spooler stopped and disabled**

```powershell
gpupdate /force
Get-ItemProperty -Path HKLM:\SYSTEM\CurrentControlSet\Services\NTDS\Parameters |
  Select-Object LDAPServerIntegrity, LdapEnforceChannelBinding
Get-SmbClientConfiguration | Select-Object RequireSecuritySignature
Stop-Service -Name Spooler -Force
Get-Service -Name Spooler | Select-Object Status, StartType
```

The GPO sets the Spooler start type to Disabled but does not stop a service that is already running;
`Stop-Service` does that now, and a reboot would too.

**7. C-T0-Servers-Baseline** (linked to the Tier 0 server OU, for ca01)

**What it does:** the Tier 0 version of C-Sec-DenyTier-Servers. ca01 is functionally Tier 0, so Tier 1
and Tier 2 must not log on to it in any way.

1. In **User Rights Assignment**, set **Deny log on locally**, **Deny log on through Remote Desktop
   Services**, **Deny access to this computer from the network**, **Deny log on as a batch job** and
   **Deny log on as a service** to `GG-Tier1-Admins` and `GG-Tier2-Admins`.
2. In **System Services**, set **Print Spooler** to **Disabled**.

Check it in [Section 5.1](/build/phase-5-services/#51-ad-certificate-services-ca01), once ca01 exists.

**8. C-Srv-Hardening** (linked to Servers)

**What it does:** disables Print Spooler on the Tier 1 member servers. None of them prints, and a running
Spooler is a coercion path.

1. In **System Services**, set **Print Spooler** to **Disabled**.

> [!IMPORTANT] Updated 2026-12-14
> Items 6 to 8 are new. Before the first audit the DCs had no tier deny rule, no LDAP signing or channel
> binding requirement and a running Spooler, and ca01 accepted Tier 1 logons
> ([findings 1, 5 and 9](/findings/)). The fix script `tier0.ps1` wrote exactly these settings into the
> lab's GPOs on 2026-12-14 (it writes the security template files directly instead of using the editor).
> Both DCs then reported `LDAPServerIntegrity` 2 and `LdapEnforceChannelBinding` 2, and Spooler stopped
> and disabled.

When all of them are configured, back every GPO up. On a future rebuild, `Import-GPO` from this backup
replaces every click above.

```powershell {title="dc01"}
New-Item -ItemType Directory -Path C:\GPOBackups -Force
Backup-GPO -All -Path C:\GPOBackups
```

### Troubleshoot and report

```powershell {title="ws01"}
New-Item -ItemType Directory -Path C:\Lab -Force   # C:\Lab existed only on dc01 until now
gpupdate /force
gpresult /r
gpresult /h C:\Lab\gpresult.html
```

```powershell {title="dc01"}
Get-GPOReport -All -ReportType Html -Path C:\Lab\all-gpos.html
Get-GPResultantSetOfPolicy -Computer ws01 -ReportType Html -Path C:\Lab\rsop-ws01.html
```

This is a **computer-scope** RSoP, which works because ws01 applied its computer policy at boot. A
per-user report, adding `-User "SHELLCORE\aortiz"`, is logging mode and needs that user to have signed
on to ws01 at least once, or it fails with **no RSoP logging data**. Run the per-user version in
[Section 5.2](/build/phase-5-services/#52-file-services-fs01), after aortiz first logs on to test the
Finance drive map.

> [!NOTE]
> **Exercise:** Break one on purpose: link a GPO, then put Block Inheritance on the Workstations OU and
> work out from gpresult why the setting stopped applying. Then fix it with an Enforced link. Being able
> to explain that sequence clearly is what interviewers are listening for.

## 4.6 Windows LAPS

Every clone of your Windows 11 base has the **same** local administrator password. That is exactly the
condition that lets one stolen hash unlock every workstation (you will prove it in
[Phase 7](/build/phase-7-attack/)). Windows LAPS, built into Server 2025 and Windows 11, gives each
machine a unique rotating password stored in AD.

> [!NOTE]
> **Do the schema first:** Order matters. The `C-WS-LAPS` GPO already exists from the 4.5 script, but no
> client can store a password until the schema below is extended and the permissions are granted. Run
> this block **before** you expect any workstation to back up a password. If the GPO already reached a
> client first, that is fine: re-run `gpupdate /force` and `Invoke-LapsPolicyProcessing` on it
> afterward.

```powershell {title="dc01"}
Update-LapsADSchema -Verbose
Set-LapsADComputerSelfPermission -Identity "OU=Workstations,OU=Corp,DC=ad,DC=shellcore,DC=net"
Set-LapsADReadPasswordPermission `
  -Identity "OU=Workstations,OU=Corp,DC=ad,DC=shellcore,DC=net" `
  -AllowedPrincipals "SHELLCORE\GG-Tier2-Admins"
```

Then grant the server permissions. Every server needs the self-permission so it can write its own
password; Tier 1 gets read on the member servers. ca01 needs no extra read grant, because its password is
encrypted to Domain Admins, who already have it.

```powershell {title="dc01"}
$srv   = "OU=Servers,OU=Corp,DC=ad,DC=shellcore,DC=net"
$t0srv = "OU=Servers,OU=Tier0,OU=Admin,DC=ad,DC=shellcore,DC=net"
Set-LapsADComputerSelfPermission -Identity $srv
Set-LapsADComputerSelfPermission -Identity $t0srv
Set-LapsADReadPasswordPermission -Identity $srv -AllowedPrincipals "SHELLCORE\GG-Tier1-Admins"
```

> [!IMPORTANT] Updated 2026-12-14
> The server half of LAPS is new (block 5b of `Build-GPOs.ps1` above, and [finding 6](/findings/)).
> These are the permissions the fix script granted in the lab on 2026-12-14; ca01, fs01 and sql01 have
> each stored a rotated password since.

The `C-WS-LAPS` GPO itself was built by part 3 of `Build-GPOs.ps1` in Section 4.5 (Administrative
Templates > System > LAPS): back up to Active Directory, manage `labadmin`, 20-character passwords
rotated every 30 days, and an encryption principal. `C-Srv-LAPS` and `C-T0-LAPS` use the same values,
but manage the built-in Administrator and encrypt to GG-Tier1-Admins and Domain Admins. Two of those
choices deserve a closer look.

> [!WARNING]
> **Watch out:** LAPS manages the built-in Administrator (RID 500) by default, but that account is
> disabled on Windows 11 and you created a separate local admin named `labadmin` in
> [Section 2.2](/build/phase-2-golden-images/#22-windows-11-base-image), so the script sets **Name of
> administrator account to manage** = `labadmin`. If you would rather enable the built-in Administrator
> and standardize on it, remove that value with `Remove-GPRegistryValue`. Pick one and use it
> consistently, because [Section 7.9](/build/phase-7-attack/) depends on which account LAPS rotates. The
> server GPOs keep the default, because on the servers the built-in Administrator is the enabled local
> admin.

> [!WARNING]
> **Watch out:** At domain functional level 2016 and above (yours is 2025), LAPS encrypts the password it
> stores in AD, and only the **encryption principal** can decrypt it. That defaults to Domain Admins, so
> the read permission granted above would give GG-Tier2-Admins nothing but an encrypted blob. The script
> sets **ADPasswordEncryptionPrincipal** = `SHELLCORE\GG-Tier2-Admins`, which makes Tier 2 the decryptor
> and keeps workstation passwords inside the workstation tier. `C-Srv-LAPS` does the same for Tier 1.

Then make **both** workstations rotate and back up a password, so each one has something to read. Run
this elevated on ws01, then again on ws02:

```powershell {title="ws01, then ws02"}
gpupdate /force
Invoke-LapsPolicyProcessing
Get-LapsDiagnostics
```

Prove that Tier 2 can actually decrypt. On ws01, open a shell as the Tier 2 admin and read another
workstation's password:

```powershell {title="ws01 (second line runs in the new adm-t2-sadmin window)"}
runas /user:SHELLCORE\adm-t2-sadmin powershell
Get-LapsADPassword -Identity WS02 -AsPlainText
```

> [!NOTE]
> **Blank vs denied:** Read the result carefully. A **blank** line with no error means WS02 has no stored
> password yet, so process its policy (the two commands above) on ws02 first. An **access-denied error**
> instead means the password is stored but adm-t2 cannot decrypt it, so check that
> ADPasswordEncryptionPrincipal is GG-Tier2-Admins and that adm-t2-sadmin is in that group with a fresh
> logon. Confirm a password exists at all from **dc01** (which has the AD module) with
> `Get-ADComputer WS02 -Properties msLAPS-PasswordExpirationTime`.

```powershell {title="ws01, elevated (forces an immediate rotation)"}
Reset-LapsPassword
```

Once the member servers exist (Phase 5), prove the server side the same way, as the Tier 1 admin. Sign
in to fs01 as `adm-t1-sadmin` and run:

```powershell {title="fs01, as adm-t1-sadmin"}
Get-LapsADPassword -Identity FS01, SQL01 |
  Format-Table ComputerName, Account, DecryptionStatus, ExpirationTimestamp
```

Expect `Administrator` and `Success` on both rows. This does not print the password itself.

> [!WARNING]
> **Watch out:** Run that test signed in as the Tier 1 admin, not with `-Credential` from another
> account. `Get-LapsADPassword -Credential` only changes the account used to query AD; the password is
> decrypted as the signed-in user, or with the separate `-DecryptionCredential` parameter. Run it as
> adm-t0-sadmin with `-Credential adm-t1-sadmin` and you get `DecryptionStatus` **Unauthorized**, which
> only proves the password is encrypted to someone else. That exact mistake is in [Lessons](/lessons/).

> [!IMPORTANT] Updated 2026-12-14
> The fs01 test is new with the server LAPS policies. In the live lab it has not been run yet: it is on
> the [open items list](/next/).

## 4.7 Delegation of control

Give the help desk exactly what it needs: reset passwords and unlock accounts for normal users, and
nothing else. Create a group first, then grant the rights on the Users OU.

```powershell {title="dc01"}
New-ADGroup -Name "GG-Helpdesk" -GroupScope Global -GroupCategory Security `
  -Path "OU=Groups,OU=Corp,DC=ad,DC=shellcore,DC=net"
Add-ADGroupMember -Identity "GG-Helpdesk" -Members "dreyes"
$ou = "OU=Users,OU=Corp,DC=ad,DC=shellcore,DC=net"
dsacls $ou /I:S /G "SHELLCORE\GG-Helpdesk:CA;Reset Password;user"
dsacls $ou /I:S /G "SHELLCORE\GG-Helpdesk:RPWP;pwdLastSet;user"
dsacls $ou /I:S /G "SHELLCORE\GG-Helpdesk:RPWP;lockoutTime;user"
dsacls $ou | Select-String "Helpdesk"
```

`/I:S` applies the rights to user objects below the OU, not the OU itself. `CA` is a control access
right (Reset Password), and `RPWP` is read plus write on one attribute. Install RSAT once as a local admin
(it needs elevation that dreyes does not have):

```powershell {title="ws01 as a local admin (labadmin or adm-t2-sadmin)"}
Add-WindowsCapability -Online -Name Rsat.ActiveDirectory.DS-LDS.Tools~~~~0.0.1.0
```

Now test as dreyes. First set a known password for her, since the bulk import in
[Section 4.2](/build/phase-4-identity/#42-departments-users-and-groups-at-scale) gave every user the same
initial password that nothing recorded. Do this as a **Domain Admin**, because adm-t2 has no rights over
a domain account:

```powershell {title="dc01, as a Domain Admin"}
Set-ADAccountPassword -Identity dreyes -Reset `
  -NewPassword (Read-Host -AsSecureString "New password for dreyes")
Set-ADUser -Identity dreyes -ChangePasswordAtLogon $false
```

> [!IMPORTANT] Updated 2026-12-14
> The published runbook set a fixed placeholder password here. It now prompts for one, like the other
> commands in this runbook, so no password is written down on the page.

The second line matters: `runas` cannot perform a forced password change, so a must-change flag makes
the logon fail with error 1907. Then open a shell as dreyes on ws01 and run the two resets. The first
must work, the second must fail:

```powershell {title="ws01 (lines 2 to 5 run in the new dreyes window)"}
runas /user:SHELLCORE\dreyes powershell
Set-ADAccountPassword -Identity aortiz -Reset `
  -NewPassword (Read-Host -AsSecureString "New 14+ char password")
Set-ADAccountPassword -Identity adm-t0-sadmin -Reset `
  -NewPassword (Read-Host -AsSecureString "New 14+ char password")
```

Do not elevate the dreyes window; the test is her own rights, and `runas` gives a fresh token that picks
up her GG-Helpdesk membership. If `Set-ADAccountPassword` is not recognized, RSAT is not on that machine.
Use a 14-plus character password for aortiz so a policy rejection is not mistaken for a delegation
failure. The adm-t0-sadmin reset fails with **Access is denied** before the password is even checked, and
that failure is the pass.

> [!NOTE]
> **Learn this:** Members of protected groups such as Domain Admins get their permissions overwritten
> every 60 minutes by **AdminSDHolder** (the SDProp process), so delegation never applies to them. That is
> why the second reset fails even if you delegate on the Admin OU by mistake. Look at the `adminCount`
> attribute on adm-t0-sadmin.

> [!NOTE]
> **What the audit later found:** `dsacls` came back during the fix run for a different reason.
> Tightening **Pre-Windows 2000 Compatible Access** (a default group that gives broad read access to users
> and groups) silently took away the read-only audit account's ability to read user objects. The fix used
> the same pattern as above: a read-only grant to the audit group with `/I:S` on the user OUs. See
> [Lessons](/lessons/).
