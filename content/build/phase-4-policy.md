---
title: Phase 4. Group Policy, LAPS and delegation
description: Eleven GPOs built mostly by script, tier rules Windows itself enforces, a unique rotating local admin password per machine, and a help desk that can reset passwords and nothing else.
weight: 61
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 4, sections 4.5–4.7, and Checkpoint 4
  - title: Microsoft Learn, Create and manage the Central Store
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-client/group-policy/create-and-manage-central-store
  - title: Microsoft Learn, Control SMB signing behavior
    url: https://learn.microsoft.com/en-us/windows-server/storage/file-server/smb-signing
  - title: Microsoft Learn, Configure a Local Group preference item (Create, Replace, Update, Delete)
    url: https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-server-2008-R2-and-2008/cc732525(v=ws.11)
  - title: Microsoft Learn, Advanced security audit policy settings
    url: https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/advanced-security-audit-policy-settings
  - title: Microsoft Learn, Windows LAPS overview
    url: https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-overview
  - title: Microsoft Learn, Windows LAPS architecture (password encryption)
    url: https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-concepts-overview
  - title: Microsoft Learn, Dsacls
    url: https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-server-2012-r2-and-2012/cc771151(v=ws.11)
  - title: Microsoft Learn, Appendix C, Protected accounts and groups in Active Directory (AdminSDHolder)
    url: https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/plan/security-best-practices/appendix-c--protected-accounts-and-groups-in-active-directory
---

The [previous page](/build/phase-4-identity/) created the people, the admin tiers and the groups.
This one makes Windows **enforce** that design on every machine, through Group Policy, Windows LAPS,
and a delegated help-desk role.

## 4.5 Group Policy

### How GPOs apply

Policies apply in **LSDOU** order: Local, then Site, then Domain, then OU, with the nearest OU applied
last and winning. Then come the exceptions that make real troubleshooting interesting:
- **Enforced** links win against anything below them.
- **Block Inheritance** on an OU stops parent GPOs (except Enforced ones).
- **Security filtering** decides who a GPO applies to.
- **WMI filtering** decides which machines, by query.

The runbook's exercise is to break one on purpose: put Block Inheritance on the Workstations OU, work
out from `gpresult` why a setting disappeared, then fix it with an Enforced link. Explaining that
sequence clearly is what interviewers listen for.

### ADMX, ADML and the Central Store

Almost everything under **Administrative Templates** is a registry value with a GUI on top. An
**ADMX** file defines each setting and the registry value it writes, and the matching **ADML** file
holds the display text. By default each admin machine edits GPOs with its own local templates, so two
machines can show different settings. A **Central Store** in SYSVOL gives every editor one shared,
version-matched set, and SYSVOL replication carries it to dc02:

```powershell
Copy-Item -Path C:\Windows\PolicyDefinitions `
  -Destination "\\ad.shellcore.net\SYSVOL\ad.shellcore.net\Policies\" -Recurse
```

A setting pushed by script whose template is missing still applies. It just appears in reports as
"Extra Registry Settings".

### Eleven GPOs, built by script

Clicking through eleven GPOs is slow and error-prone, so the runbook builds them with
`Build-GPOs.ps1`. It's safe to re-run: existing GPOs and links are skipped and its firewall rules are
replaced. It creates and links every GPO, then fills in everything that's plain registry or firewall
policy:

| GPO | Linked to | What it does | How it's set |
|---|---|---|---|
| `C-Sec-DisableLLMNR` | Corp | Turns off multicast name resolution (LLMNR), a favourite for credential capture | Script |
| `C-Sec-SMBSigning` | Corp | Requires SMB signing, client and server | GUI (see below) |
| `C-Sec-DenyTier-Servers` | Servers | Denies Tier 0 and Tier 2 every logon type | GUI |
| `C-Sec-DenyTier-Workstations` | Workstations | Denies Tier 0 and Tier 1 every logon type | GUI |
| `C-Srv-LocalAdmins` | Servers | Adds `GG-Tier1-Admins` to local Administrators | GUI (Preferences) |
| `C-WS-LocalAdmins` | Workstations | Adds `GG-Tier2-Admins` to local Administrators | GUI (Preferences) |
| `C-WS-Firewall` | Workstations | All profiles on, inbound blocked by default | Script |
| `C-WS-WinRM` | Workstations | Turns on WinRM, inbound only from the admin subnets | Script |
| `C-WS-LAPS` | Workstations | Windows LAPS policy ([4.6](#46-windows-laps)) | Script |
| `C-Audit-Baseline` | Domain Controllers, Corp | Security-log events Phase 7 detection relies on | GUI |
| `U-Drives-Finance` | Users | Maps F: to the Finance share for Finance users | GUI (Preferences) |

**Why seven of them are finished in the GUI.** `Set-GPRegistryValue` only writes registry policy.
User rights, security options, advanced audit policy and Group Policy **Preferences** live in other
parts of the GPO, so the runbook fills those in by hand. Then `Backup-GPO -All` saves the finished set,
so a rebuild can `Import-GPO` instead of repeating every click.

> [!TIP]
> Every check in this section starts with `gpupdate /force` on the machine being checked. The most
> common reason a setting "doesn't work" is that the GPO was right and the client simply hadn't
> refreshed yet.

### WinRM on Windows 11 takes three pieces

Windows 11 ships with WinRM off, and turning it on by policy takes three things:
1. **The listener policy** (Administrative Templates › WinRM Service).
2. **The service start type** set to Automatic.
3. **Inbound firewall rules** for WinRM and WMI that accept only the admin subnets, MGMT
   (`10.10.50.0/24`) and SERVERS (`10.10.10.0/24`).

The service setting writes under `…\Services\WinRM`, not under `\Policies\`, so it **tattoos**: it
stays set even if the GPO is unlinked. That's fine here, because WinRM should stay on. It also only
takes effect at the next **boot**, which is why [4.12](/build/phase-4-infrastructure/) reboots each
workstation twice.

### SMB signing, set in the GUI on purpose

SMB signing puts a cryptographic signature on every SMB session. An attacker who captures someone's
NTLM logon can't relay it to another machine's file shares, because they can't sign the session.
Windows 11 24H2 and Server 2025 already require signing by default in some directions. Microsoft's SMB
signing documentation spells out which, and a Server 2025 file server requires only **outbound**
signing out of the box. The GPO forces **inbound** signing on fs01 and the other servers, and keeps
any down-level host consistent.

> [!WARNING]
> SMB signing is set through **Security Options** in the GUI, not by script, on purpose. Its registry
> values live under `LanmanServer` and `LanmanWorkstation`, not under `\Policies\`. A script-pushed value
> would tattoo and **wouldn't revert** when Phase 7 unlinks this GPO to demonstrate an NTLM relay
> attack and then relinks it to show the attack failing.

### The tier rules, enforced by Windows

The two deny GPOs turn "never type a Domain Admin password on a workstation" from a habit into
something Windows refuses to do. Each sets the same four user rights, which between them cover every
way to log on:

| User right | Blocks |
|---|---|
| Deny log on locally | Console sign-in, and `runas` |
| Deny log on through Remote Desktop Services | RDP |
| Deny access to this computer from the network | File shares, admin shares, WinRM, PowerShell remoting, most remote tools |
| Deny log on as a batch job | Scheduled tasks running as that account |

The test on ws01 is satisfyingly blunt:

```powershell
runas /user:SHELLCORE\adm-t0-sadmin cmd   # refused: "not been granted the requested logon type"
runas /user:SHELLCORE\adm-t2-sadmin cmd   # opens a window
```

Two design choices keep this from backfiring. The deny GPOs name **tier groups only**, so the built-in
`SHELLCORE\Administrator` stays usable as a break-glass account. And they don't touch the domain
controllers, which sit in their own OU.

### Local admins: Update, never Replace

The **allow** side uses Group Policy Preferences to add each tier's group to the built-in
Administrators group on its own machines: `GG-Tier2-Admins` on workstations, `GG-Tier1-Admins` on
servers. The preference item's action is the important choice:

| Action | Effect on the local Administrators group |
|---|---|
| **Update** (used) | Adds the listed members, and leaves everyone else alone |
| Replace | Deletes the group's current members and rebuilds it from the GPO alone |

Replace would delete `labadmin`, the local account LAPS manages. So the lab uses **Update**, picks the
group by its built-in identity (`Administrators (built-in)`) rather than its name, and leaves "Delete
all member users/groups" unticked, because ticking them turns the item into a wipe.

> [!NOTE]
> **What the audit later found.** Update has a cost. It won't remove a member that shouldn't be there.
> The audit found an unexplained extra local admin, `labuser`, on ws02. In its first pass, Claude
> suggested switching the GPOs to Replace. That would have deleted `labadmin` too, which this section
> warns about. The real fix removed the stray member directly. See [Lessons](/lessons/).

### The Finance drive map

`U-Drives-Finance` is a **User** Configuration preference, so it follows the person rather than the
machine, which is why it links to the Users OU. **Item-level targeting** narrows it to members of
`GG-Finance-Users`: `aortiz` (Finance) gets drive F:, and `pshah` (Sales) doesn't. The share it points at is
built in [Phase 5](/build/phase-5-services/), so it's tested there.

### The audit baseline

`C-Audit-Baseline` turns on the Security-log events Phase 7's detection table looks for. Without it,
most of the attacks leave little behind. It links to the Domain Controllers OU (where the Kerberos and
directory events happen) and to Corp (logons, new services and process starts). A few of the rows:

| Subcategory | Events | Catches |
|---|---|---|
| Kerberos Service Ticket Operations | 4769 | Kerberoasting |
| Kerberos Authentication Service | 4768, 4771 | AS-REP roasting, password spraying |
| Directory Service Access | 4662 | DCSync |
| Certification Services | 4886, 4887 | Certificate requests on ca01 |
| Security System Extension | 4697 | New services, such as psexec |
| Process Creation | 4688 | Process starts |

It also enables **"Force audit policy subcategory settings … to override audit policy category
settings"**. Windows has two audit systems: nine old broad categories and the newer detailed
subcategories. Without that switch, an old category setting from any GPO can silently replace the
detailed policy.

> [!NOTE]
> **What the audit later found.** The baseline missed seven useful subcategories, and the read-only
> audit account can't run `auditpol` to read the effective policy at all (finding 10). The Tier 0 fix
> script appended them. Their GUIDs are read from `auditpol` at run time rather than hard-coded. The
> fix is applied but stays **unverified** from the audit side. See [Findings](/findings/).

## 4.6 Windows LAPS

Every clone of the Windows 11 base has the **same** local administrator password. That's precisely the
condition that lets one stolen hash unlock every workstation, and Phase 7 proves it. **Windows LAPS**,
built into Server 2025 and Windows 11, gives each machine a unique, rotating password stored in AD.

### Schema and permissions first

```powershell
Update-LapsADSchema -Verbose
$ws = "OU=Workstations,OU=Corp,DC=ad,DC=shellcore,DC=net"
Set-LapsADComputerSelfPermission -Identity $ws                    # machines may write their own password
Set-LapsADReadPasswordPermission -Identity $ws -AllowedPrincipals "SHELLCORE\GG-Tier2-Admins"
```

No client can store a password until the schema is extended and these permissions exist. If the GPO
reached a client first, that's fine: `gpupdate /force` and `Invoke-LapsPolicyProcessing` afterwards.

### The policy, and two choices worth explaining

`C-WS-LAPS` backs passwords up to AD, uses 20 characters, rotates every 30 days, and makes two
deliberate choices:

- **It manages `labadmin`, not the built-in Administrator.** LAPS targets the built-in Administrator by
  default, but that account is disabled on Windows 11, and the base image has its own local admin,
  `labadmin`. Pick one account and stick to it, because Phase 7 depends on which one rotates.
- **Tier 2 is the decryptor.** At domain functional level 2016 and above, LAPS **encrypts** the stored
  password, and only the configured principal can decrypt it. Microsoft's architecture page notes the
  encryption happens on the device before the password reaches AD. The default decryptor is Domain
  Admins, so the read permission above would give Tier 2 nothing but an encrypted blob. Setting
  `ADPasswordEncryptionPrincipal = SHELLCORE\GG-Tier2-Admins` keeps workstation passwords **inside
  the workstation tier**.

### Prove it

On ws01, in a window opened with `runas /user:SHELLCORE\adm-t2-sadmin powershell`:

```powershell
Get-LapsADPassword -Identity WS02 -AsPlainText
```

> [!TIP]
> Read the result carefully. A **blank line with no error** means WS02 hasn't stored a password yet:
> process its policy first. An **access-denied** error means the password is stored but this user can't
> decrypt it: check the encryption principal and group membership, then sign in fresh. To confirm a
> password exists at all, check `msLAPS-PasswordExpirationTime` on the computer object.

> [!NOTE]
> **What the audit later found.** LAPS covered the **workstations only**. The servers' built-in
> Administrator accounts were enabled and unmanaged (finding 6). The fix added `C-Srv-LAPS`
> (Tier 1 decrypts) for fs01 and sql01, and `C-T0-LAPS` (Domain Admins decrypt) for ca01. Verifying it
> taught one more thing: `Get-LapsADPassword -Credential` uses that credential only to **read** from AD,
> and **decryption** still uses the signed-in user. So a Tier 0 admin testing Tier 1's passwords saw
> "Unauthorized", which is the correct result. See [Lessons](/lessons/).

## 4.7 Delegation of control

The help desk needs to reset passwords and unlock accounts for ordinary users, and nothing else.
Rather than make anyone an admin, the runbook grants exactly those rights on the Users OU to a
`GG-Helpdesk` group (with `dreyes`, a help-desk technician, as its member):

```powershell
$ou = "OU=Users,OU=Corp,DC=ad,DC=shellcore,DC=net"
dsacls $ou /I:S /G "SHELLCORE\GG-Helpdesk:CA;Reset Password;user"
dsacls $ou /I:S /G "SHELLCORE\GG-Helpdesk:RPWP;pwdLastSet;user"
dsacls $ou /I:S /G "SHELLCORE\GG-Helpdesk:RPWP;lockoutTime;user"
```

Reading those lines:
- `/I:S` applies the rights to the **objects below** the OU, not to the OU itself.
- `CA` is a control access right, here **Reset Password**.
- `RPWP` is read plus write on one attribute: `pwdLastSet` to force a change at next logon, and
  `lockoutTime` to unlock.

### The test that must fail

As `dreyes`, in a non-elevated `runas` window on ws01 with RSAT installed:

```powershell
Set-ADAccountPassword -Identity aortiz -Reset -NewPassword (Read-Host -AsSecureString)          # works
Set-ADAccountPassword -Identity adm-t0-sadmin -Reset -NewPassword (Read-Host -AsSecureString)   # Access is denied
```

The second reset failing is the pass. Two details make the test honest:
- **dreyes needs a known password first.** The bulk import gave everyone the same unrecorded initial
  password. A Domain Admin resets hers (entered at a prompt) and clears "must change at next logon",
  because `runas` can't perform a forced password change and fails with error 1907.
- **Use a 14+ character password** for `aortiz`, so a password-policy rejection isn't mistaken for a
  delegation failure.

> [!IMPORTANT]
> Members of protected groups such as Domain Admins have their permissions **reset every 60 minutes**
> from the `AdminSDHolder` object, by a process called SDProp that runs on the PDC emulator. So
> delegation never sticks to them, even if it's granted on the Admin OU by mistake. The `adminCount`
> attribute on `adm-t0-sadmin` shows it's covered.

> [!NOTE]
> **What the audit later found.** `dsacls` came back during the fix run for a different reason.
> Tightening **Pre-Windows 2000 Compatible Access**, a default group that grants read access to all
> users and groups, silently took away the read-only audit account's ability to read user objects.
> The fix was the same pattern as above: a read-only grant to the audit group with `/I:S` on the user
> OUs. See [Lessons](/lessons/).

## Checkpoint 4 (policy part)

- The Central Store exists in SYSVOL and contains `LAPS.admx`.
- `Build-GPOs.ps1` ran clean, the GUI-only settings are done, and `gpresult` on ws01 shows every GPO
  linked to Corp and Workstations.
- On ws01, `runas` as `adm-t0-sadmin` is refused and `runas` as `adm-t2-sadmin` works.
- `auditpol /get /category:*` on dc01 shows the baseline subcategories.
- `adm-t2-sadmin` can decrypt the LAPS passwords for WS01 and WS02, and they differ.

Next: [gMSA, sites, FSMO, krbtgt and remote administration](/build/phase-4-infrastructure/).
