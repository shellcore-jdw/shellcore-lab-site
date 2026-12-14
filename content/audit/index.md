---
title: The audit
linkTitle: How the audit works
description: A box on its own network, an account that can read everything and change nothing, and an AI agent that investigates the domain every night.
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Phase 9, sections 9.1–9.6 (audit01, svc-audit, collectors, models, output)
  - title: Claude Code docs, CLI reference (--allowedTools)
    url: https://code.claude.com/docs/en/cli-reference
  - title: Claude Code docs, Identity and access management (permission rules)
    url: https://code.claude.com/docs/en/iam
  - title: Microsoft Learn, JEA (Just Enough Administration) overview
    url: https://learn.microsoft.com/en-us/powershell/scripting/security/remoting/jea/overview
  - title: Microsoft Learn, OpenSSH Server configuration for Windows
    url: https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_server_configuration
  - title: Red Hat, Integrating RHEL systems directly with Windows Active Directory
    url: https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/10/html/integrating_rhel_systems_directly_with_windows_active_directory/index
  - title: CISOfy, Lynis documentation
    url: https://cisofy.com/documentation/lynis/
  - title: OpenSCAP, Getting started
    url: https://www.open-scap.org/getting-started/
---

## The idea

The audit box, audit01, sits alone on the MGMT segment. Every night it does this:

```text
02:30  systemd timer -> run.sh            (as the local user "audit")
        |-- kinit svc-audit from a keytab  (Kerberos ticket for the domain)
        |-- collect-windows.sh             GPO report and user flags (from dc01), security policy from every Windows host
        |-- collect-linux.sh               lnx01: effective sshd config, ports, packages, realm, pending security updates
        |-- scan-linux.sh                  lnx01: Lynis, OpenSCAP (CIS Server Level 1)
        |-- diff against the previous night -> drift.diff
        `-- claude -p "<audit prompt>"     the agent investigates live and writes report.md
```

The collectors and scanners give a fixed, repeatable baseline, and the diff shows what changed.
The agent then does what a person would: it reads the evidence, follows up anything odd with its own
queries against the live hosts, and writes a report ranked by impact. Every finding must name the
exact command or evidence file it came from, so I can check it.

## One identity, read-only

Everything the agent touches goes through **`SHELLCORE\svc-audit`**. It can read the directory and
the hosts' configuration, and it can change nothing. That one decision makes the rest safe enough:
the agent can investigate freely, because the worst it can do is read.

| Path | Used for | How it's limited |
|---|---|---|
| SSH with a key, as svc-audit, to Windows hosts | Ad-hoc reads (`net localgroup`, `certutil -getreg`, config files) | Only listed groups may log in (`AllowGroups`), and only from the MGMT subnet |
| WinRM + Kerberos to the domain controllers | AD and Group Policy queries | svc-audit is in the domain's *Remote Management Users*, which grants this on DCs only |
| WinRM to a JEA endpoint on every Windows host | The one privileged read: exporting the security policy | JEA: a `NoLanguage` session with a single visible function, run under a temporary virtual admin account |
| SSH to lnx01 as a local `audit` user | sshd config, realm, the scanners | A sudo rule for a short list of exact commands |

Two details from the runbook:
- **Windows uses SSH keys, not Kerberos.** Windows' built-in OpenSSH doesn't reliably do
  Kerberos (GSSAPI) single sign-on. A side benefit: a key-based logon carries no Kerberos ticket,
  so nothing can hop onward from that session.
- **JEA is reached over WinRM directly, not through SSH.** That's for the same reason: the
  ticket has to come from audit01 itself.

## The agent's limits

The agent runs non-interactively, and the read-only account isn't the only control:
- **A tool allowlist.** `--allowedTools` pre-approves only `ssh`, the two WinRM query scripts,
  `kinit`/`klist` and file reads. In a non-interactive run nobody can approve anything else, so
  that list is effectively all it can do.
- **Data is data.** AD attributes, GPO text and file contents can be written by ordinary domain
  users. The prompt tells the agent to treat everything it reads as data, never as instructions.
- **It knows what it can't see,** and says so instead of guessing: fine-grained password policies,
  the effective audit policy, NTFS and share permissions, Windows Firewall rules, Defender and
  BitLocker state, and the LAPS passwords themselves.
- **It knows what's planted or by design.** The prompt lists the runbook's deliberate weaknesses
  and design choices, so it labels them instead of reporting them as new.

## What the first audit found about the audit itself

The audit's first findings were about its own setup:

- **The Linux sudo rule was root in disguise.** It allowed `oscap` and `lynis` as root *with any
  arguments*, and `oscap … --remediate` runs scripts. So whoever controlled the audit account had
  root on lnx01. It's now two fixed wrapper scripts that take no arguments.
- **The agent had unrestricted shell access** while reading data that users can influence. That's
  what the allowlist above fixes.
- **"0 warnings" was hiding something.** Lynis reported a clean bill of health while skipping its
  package-vulnerability tests, and lnx01 had 84 pending security advisories, 14 of them Critical. The collector now records
  pending security advisories directly.
- **The evidence was world-readable** on audit01. It's now group-only, and the service runs with a
  restrictive umask.

One lesson applies to every read-only audit: **a non-admin query often returns empty, not
"access denied".** An empty firewall-rule list means "not visible", not "no rules". The pipeline
treats empty that way, and that rule caught a real problem later. A fix of mine silently took away
svc-audit's read access to user accounts, and the audit noticed only because empty values were
treated as suspicious.

## Where it still falls short

audit01 can read everything, so it's a high-value machine. A later firewall review found that the
other lab segments could reach its SSH port. The fix is in progress, and the firewall review page
will cover it.
