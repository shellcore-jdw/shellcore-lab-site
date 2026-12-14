---
title: Phase 9. Building the audit box
description: How audit01 was built, from its own network segment and a read-only service account to SSH keys and a JEA endpoint on every host, then collectors, models and the nightly timer.
weight: 110
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 9, sections 9.2–9.6, and Checkpoint 9
  - title: Microsoft Learn, OpenSSH Server configuration for Windows
    url: https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_server_configuration
  - title: Microsoft Learn, JEA session configurations (virtual accounts)
    url: https://learn.microsoft.com/en-us/powershell/scripting/security/remoting/jea/session-configurations
  - title: Microsoft Learn, JEA role capabilities
    url: https://learn.microsoft.com/en-us/powershell/scripting/security/remoting/jea/role-capabilities
  - title: pypsrp, PowerShell Remoting Protocol for Python
    url: https://github.com/jborean93/pypsrp
  - title: OpenSCAP, Getting started
    url: https://www.open-scap.org/getting-started/
  - title: CISOfy, Lynis documentation
    url: https://cisofy.com/documentation/lynis/
  - title: PingCastle
    url: https://www.pingcastle.com/
  - title: Ollama FAQ (binding with OLLAMA_HOST under systemd)
    url: https://docs.ollama.com/faq
  - title: Claude Code docs, run Claude Code programmatically (claude -p)
    url: https://code.claude.com/docs/en/headless
  - title: systemd.timer (Persistent=)
    url: https://www.freedesktop.org/software/systemd/man/latest/systemd.timer.html
---

[The audit](/audit/) page explains *how* the nightly audit works and why it's safe. This page covers
how it was **built**, following runbook sections 9.2–9.6. Phase 9 only needs what exists by the
end of Phase 5: the forest, the member-server OU, the MGMT segment and its firewall rules, and the
audit-baseline GPO. So it can be built before any attack work, and nothing else depends on it.

```text
9.2  audit01: Rocky Linux on MGMT, joined to AD, a local "audit" user with an SSH key
9.3  svc-audit (read-only) -> keytab -> SSH key + JEA endpoint pushed to every Windows host
9.4  collectors (Windows over WinRM, lnx01 over SSH) and scanners (Lynis, OpenSCAP, PingCastle)
9.5  models and agents: Ollama on corsair, Hermes, Claude Code and Codex on audit01
9.6  run.sh + a 02:30 systemd timer -> report.md and drift.diff every night
```

## 9.2 audit01 on its own segment

audit01 is a Rocky Linux VM (4 vCPU, 8 GB, 60 GB) and the only host on **MGMT** (10.10.50.0/24).
That placement is the point. Every packet it sends to another VM crosses fw01, so the firewall rules
and egress logging actually apply to the box holding the audit credentials.

**Things that went wrong, and the fixes now in the runbook:**

- **MGMT has no DHCP.** A NIC left on the installer's DHCP default never gets an address, and every
  later step stalls. The fix is to set the address statically in the installer: 10.10.50.60/24,
  gateway 10.10.50.1, DNS = the two DCs. MGMT's gateway runs no DNS.
- **The SSH convenience NIC fights the lab NIC.** corsair has no address on any lab network by
  design, so to paste commands over SSH, audit01 gets a throwaway NIC on libvirt's default NAT network
  (192.168.122.x). Its DHCP pushes a DNS server and a default route ahead of the lab's, so lookups and
  traffic to the DCs die in the NAT. The fix is two NetworkManager settings on the lab NIC: a negative
  `dns-priority`, so only the DCs resolve, and an explicit `10.10.0.0/16 via 10.10.50.1` route.
- **The throwaway NIC must stay throwaway.** It's attached `--live` only, so it disappears at the
  next full power-off and never lands in a snapshot.

> [!WARNING]
> The firewall review found that NIC still attached on the day of the first audit: the convenient
> path had quietly become permanent. It's now a [firewall finding](/firewall/) and an [open item](/next/).

**The domain join** is the same `realm join` as lnx01's in [Phase 5](/build/phase-5-services/). It
needs DNS, Kerberos and LDAP from MGMT to the DCs, so if `realm discover` returns nothing, check the
fw01 rule before SSSD.

**Tooling:** `openssh-clients`, `krb5-workstation`, the three OpenSCAP packages and `jq` are the
minimum. Lynis (from EPEL, which needs CodeReady Builder enabled first) and impacket (via `pipx`, as
the audit user) are optional extras.

**A dedicated `audit` user** owns the SSH key, the keytab and the collectors, so the credentials
belong to a service identity rather than root or my own login. Its `~/.ssh/config` maps each Windows
host to the user `SHELLCORE\svc-audit` and lnx01 to a local `audit` user. Then every collector can
just run `ssh dc01`.

> [!TIP]
> `sudo -iu audit`, not `sudo -u audit`. Without `-i` you stay in your own home directory, which
> audit can't read, and tools like `pipx` fail before installing anything.

## 9.3 svc-audit, the keytab, and access to every host

Five steps, in order. Each one needs the one before it.

### Step 1: a read-only account

`svc-audit` is an ordinary domain user, **not a gMSA**, because Linux `kinit` can't fetch a gMSA's
rotating password. It gets:

| Membership | Grants |
|---|---|
| Event Log Readers | Reading event logs |
| Remote Management Users (the domain's Builtin group) | PowerShell remoting **on the DCs only**. Member hosts have their own local group |
| GG-Audit (new) | The group every host's SSH and JEA config refers to |

### Step 2: the keytab, and proving the account is harmless

A keytab lets audit01 get a Kerberos ticket as svc-audit without a human typing a password. It's
written with `ktutil`, owned by `audit`, mode 600.

> [!CAUTION]
> Type the `ktutil` lines one at a time. `addent` prompts for the password, and whatever line arrives next
> *becomes* the password. A pasted block silently stores the wrong one.

Then comes the most important test in the phase: **prove svc-audit can't DCSync.** With impacket,
the audit user asks dc01 to replicate secrets. A pass is an access-denied error with no hashes. A
Kerberos or ticket-cache error is *not* a pass, because the test never authenticated. If it ever prints
hashes, svc-audit has replication rights it must not have.

### Step 3: push SSH and JEA to every Windows host

One script, `Push-AuditAccess.ps1`, runs once from dc01. It reaches each host over WinRM with **that
tier's admin account** (three credential prompts: Tier 0, 1 and 2), following the tiering model from
[Phase 4](/build/phase-4-infrastructure/). On every host it:

1. makes sure OpenSSH Server is installed and running;
2. opens port 22 **from MGMT only**, and disables the any-source rule the OpenSSH install creates;
3. gives svc-audit key-based SSH access;
4. registers a JEA endpoint, `AuditJEA`, for the one privileged read: `secedit /export`.

It's safe to rerun and skips hosts that don't answer WinRM. It ends with a verification table: every row
must read `Running`, `SHELLCORE\svc-audit`, `True`, `True`, `True`.

**Why SSH keys, not Kerberos:** Windows' built-in OpenSSH doesn't reliably do GSSAPI single sign-on. It
falls back to a password prompt, which breaks an unattended job.

**Four Windows OpenSSH traps the script handles:**

| Trap | What happens | Fix in the script |
|---|---|---|
| Creating `C:\Users\svc-audit\.ssh` before svc-audit has ever logged on | Windows builds a *second* profile on first logon and ignores the file | Keys live in `C:\ProgramData\ssh\keys\svc-audit`, referenced from a dedicated `Match User` block |
| The default `sshd_config` ends with `Match Group administrators` | Anything appended lands *inside* that block, and a non-admin never matches | Start a new `Match User shellcore\svc-audit` block |
| `StrictModes`: the key file must be owned by the connecting user | A file created by an admin is owned by Administrators → `Permission denied (publickey)` | `icacls /setowner` to svc-audit, inheritance removed |
| Server 2025's `sshd_config` has `AllowGroups administrators "openssh users"` (Windows 11's doesn't) | sshd refuses svc-audit before looking at the key | Append `shellcore\gg-audit` to that line, check with `sshd -t`, restore the backup if it fails |

Also, on a member host a bare `svc-audit` resolves as a *local* account. The login has to be
`SHELLCORE\svc-audit`. Microsoft's OpenSSH page backs the lowercase spelling in the config: account
names in `AllowGroups` must be lower case.

**Why JEA:** `secedit /export` needs `SeSecurityPrivilege`, which svc-audit doesn't have. Making it an
admin would undo the whole design. JEA exposes exactly one function and runs it under a temporary
**virtual admin account**:

| Piece | Holds |
|---|---|
| Module `AuditJEA.psm1` | The function `Get-SecurityPolicyExport`. Runs in FullLanguage internally |
| Role capability `.psrc` | Imports the module and makes only that one function visible |
| Session config `.pssc` | `RestrictedRemoteServer`, `RunAsVirtualAccount`, maps `SHELLCORE\GG-Audit` → the role |

The connecting user is held in **NoLanguage** mode and can only call the function by name. A common
first mistake is defining the function inline in the `.psrc`, where it runs in NoLanguage mode and
can't even expand `$env:TEMP`.

Registering an endpoint **restarts WinRM**, which kills the remote session doing the registering and
leaves the endpoint half-registered. So each host registers its own endpoint from a one-off SYSTEM
scheduled task, which logs to `C:\JEA\register.log`.

### Steps 4–5: prove it from audit01

1. Collect each host's SSH host key into the audit user's `known_hosts` (`ssh-keyscan`), so no
   unattended SSH call ever stops at a yes/no prompt. Then `ssh -o BatchMode=yes <host> hostname`
   on every Windows host.
2. Call JEA **directly over WinRM** from audit01, with svc-audit's ticket from the keytab, using
   **pypsrp** in a private Python venv. Not through SSH: a key-based SSH logon carries no Kerberos
   ticket, so a WinRM call made from inside it fails with access denied. Each host must return a
   security policy starting with `[Unicode]`.

## 9.4 The collection layer

Small, fixed, read-only collectors that write under `/opt/audit/evidence/<date>/`:

| Script | Reaches | Collects |
|---|---|---|
| `collect-windows.sh` | dc01 over WinRM, then every Windows host's JEA endpoint | Once per domain: the full GPO report and user risk flags (pre-auth, never-expiring passwords, SPNs, adminCount). Per host: the security policy |
| `collect-linux.sh` | lnx01 over SSH as its local `audit` user | Effective `sshd -T`, listening ports, packages, `realm list` |
| `scan-linux.sh` | lnx01 over SSH | Lynis, and OpenSCAP with the CIS Server Level 1 profile |

The Windows side uses two tiny pypsrp scripts: `dc-query.py`, which runs one read-only PowerShell
command on a DC, and `jea-secpol.py`. Each collector prints one `ok` or `FAILED` line per item, so a
broken host is obvious.

**lnx01** gets a local `audit` user with audit01's key and a sudo rule for a short list of commands.
OpenSCAP runs *on lnx01*, with lnx01's own content (the datastream must match its Rocky major version).
Run on audit01, it would scan audit01 instead. `oscap-ssh --sudo` is deliberately not used: it wraps
the scan in `sudo sh -c`, a root shell that a least-privilege sudo rule rightly refuses.

> [!WARNING]
> The original sudo rule allowed `lynis` and `oscap` **with any arguments**. That's root in disguise,
> because `oscap … --remediate` runs scripts. The first audit flagged it, and it was replaced with two fixed
> wrapper scripts that take no arguments. See [Fixes](/fixes/).

**PingCastle** is a Windows binary. The runbook's plan is to run it on ws01, trigger it over SSH from
audit01, and copy its XML report back. It isn't wired into the nightly run yet, so there's no
PingCastle evidence so far. The `powershell -Command` wrapper matters, because Windows OpenSSH defaults to
`cmd.exe`, where `;` isn't a command separator.

## 9.5 Models and agents

Everything on audit01 is installed **for the audit user**, so every agent has exactly the
collectors' access and no more.

| Component | Where | Role |
|---|---|---|
| **Ollama** + `gemma4:12b` | corsair (the GPU) | A local model, for work I'd rather keep off a cloud service |
| **Hermes** | audit01 | Interactive chat, a web dashboard, ChatGPT and the local model |
| **Claude Code** | audit01 | The nightly auditor |
| **Codex CLI** | audit01 | Interactive audit work with ChatGPT |

**Ollama listens only on the libvirt bridge** (192.168.122.1:11434), never on 0.0.0.0. The bind is
set with `OLLAMA_HOST` in a systemd drop-in, which is how Ollama's own FAQ says to configure it under
systemd. The port is opened only in firewalld's libvirt zone, so lab VMs can reach it and my home LAN
can't.

> [!WARNING]
> "The lab can reach it" turned out to mean *every* lab segment, not just MGMT. Ollama has no
> authentication. The [firewall review](/firewall/) found workstations could reach it too, and the
> RFC 1918 block rules that should stop that are an open fix.

**Hermes's dashboard** listens on 127.0.0.1:9119 only and is reached from corsair through an SSH
tunnel. Its systemd unit starts it through `bash`: SELinux on Rocky won't let systemd execute a
program in a home directory directly (status `203/EXEC`), but a shell it starts may.

**Why Claude Code runs the nightly job, not Hermes:** on a Claude subscription, third-party apps draw
from paid *extra usage*, not the plan's included limits. With no extra-usage balance, every Hermes
request failed with HTTP 400 and the report came out empty. Claude Code uses the plan's own limits.

**The reachability test** before trusting it with a nightly job: Claude Code, as audit, runs one
SSH command and one WinRM AD query. It must return `DC01` and `ad.shellcore.net`.

## 9.6 Output: the nightly run

`/opt/audit/run.sh`, started by a systemd timer at **02:30** as `audit`:

1. `kinit` from the keytab;
2. the three collectors (the fixed baseline);
3. `diff -ru` against the most recent earlier evidence folder → `drift.diff`;
4. `claude -p "<audit-prompt.md>"`, Claude Code's non-interactive mode, which writes `report.md`.

The timer uses `Persistent=true`, so a night missed while the lab was off runs at audit01's next boot.
The report uses the same impact-first format as the [Phase 7](/build/phase-7-attack/) write-up.

**Then a snapshot**, `clean-audited`, on all ten VMs. The older `clean-tiered` snapshot predates Phase 9,
so reverting to it would wipe svc-audit's access from every host.

## What changed after the first audit

The first full audit found problems in this build itself. All of them are fixed now:

| As built (runbook 9.x) | After the audit |
|---|---|
| `claude -p … --allowedTools "Bash,Read,Grep,Glob"`: any shell command | An allowlist: `ssh`, the two pypsrp scripts, `kinit`/`klist`, file reads |
| lnx01 sudo: `lynis` and `oscap` with any arguments | Two fixed wrappers, `/usr/local/sbin/audit-lynis` and `audit-oscap` |
| `/opt/audit` world-readable | `chmod -R o-rwx`, `UMask=0027` on the service |
| The prompt didn't mention planted items, blind spots, or untrusted data | It lists them, and says to treat everything read from hosts as data, never instructions |
| Collectors didn't record pending updates | `collect-linux.sh` records the kernel, pending security advisories and whether a reboot is needed |

Details are in [Fixes](/fixes/) and on the [log](/log/).

> [!NOTE]
> Two Checkpoint 9 boxes are still open: PingCastle isn't running yet, and *an attack from Phase 7
> shows up in the next audit run with a citation* waits for the attack work.
