---
title: Home
description: An Active Directory homelab with tiered administration, audited every night by a read-only AI agent, and fixed one dry run at a time.
---

I built an Active Directory lab at home to practise running a domain properly: tiered admin
accounts, Group Policy, a certificate authority, file and SQL services, a Linux member and a
firewall between every segment. Then I gave it an auditor: an AI coding agent
([Claude Code](https://code.claude.com/docs/en/overview)) on its own box. It reads the whole domain
every night through an account that can **read everything and change nothing**.

This site is the write-up: how the lab is designed, how the audit works, what it found, how the
fixes were applied, and what broke along the way.

![The lab network: fw01 routes between SERVERS, CLIENTS, MGMT and ATTACK; hosts are tagged Tier 0, 1 or 2.](/img/network.svg)

## The short version

- **The lab:** one forest (`ad.shellcore.net`) on KVM. Four isolated networks, with OPNsense as the
  only router between them. Admin rights are split into three tiers.
- **The audit:** fixed collectors and scanners take a nightly baseline. Then the agent investigates
  the domain live, over SSH and WinRM, as `svc-audit`, and writes a ranked report.
- **The first full audit** produced 14 findings: 13 issues and one informational note. They ranged from a Tier 1 group that effectively owned the
  root CA, to a sudo rule that made the audit account root on the Linux box.
- **The fixes:** the agent wrote dry-runnable scripts, and it never held admin credentials. I ran each
  one with that tier's own admin account. Ten of the issues are fixed, two partly, and one is applied but
  can't be verified with read-only access. The [findings page](/findings/) has every one.
- **What went wrong:** two of the fixes caused regressions that only showed up later. The audit
  caught both. Those stories are the most useful part of this site.

## Credit, plainly

An AI agent wrote the audit tooling, the findings and the fix scripts. I designed and built the lab
from my own runbook. I reviewed every script and ran every change myself. Where the agent got
something wrong, the page says so.
