---
title: About
description: Who built this lab, why, how it relates to my other sites, and how this site is made.
---

{{< author-card >}}
My professional background spans systems administration, security engineering, incident response
and ransomware recovery. This site is the Active Directory part of that work: a domain I built by
hand, attacked, broke and recovered, and then handed to an auditor that can read everything and
change nothing.
{{< /author-card >}}

## Why I built this lab

The [runbook](/build/) gives the lab three jobs:

- **Admin depth.** Build and run a real domain by hand: DNS, DHCP, Group Policy, delegation, LAPS,
  PKI, file services and Linux integration.
- **Offense.** Attack the domain from a separate box with the techniques real intrusions use, then
  fix each finding and prove the fix.
- **Recovery.** Break the domain on purpose and recover it, up to a full forest recovery. This builds
  on my ransomware recovery work.

Then the lab got a fourth job: being audited every night by an AI agent with read-only access.
[How the audit works](/audit/) explains the setup, and [Lessons](/lessons/) covers what went wrong.

## The Shellcore sites

This site is one of three. It's named after **corsair**, the machine the whole lab runs on; the
Active Directory domain inside the lab is `ad.shellcore.net`.

| Site | What it covers |
|---|---|
| [shellcore.net](https://shellcore.net/) | My publication on how software works beneath the surface: executable formats, assembly, reverse engineering. |
| [mikanko](https://mikanko.shellcore.net/) | A RHEL 8, 9 and 10 lab on one hypervisor: controlled patching, central identity and read-only audits. |
| corsair.shellcore.net (this site) | A tiered Active Directory lab on KVM: the full runbook, a nightly AI-assisted audit, and every fix and mistake. |

## How this site is made

- **Built with [Hugo](https://gohugo.io/)** from Markdown in a
  [public Git repository](https://github.com/shellcore-jdw/shellcore-lab-site). The runbook pages are
  the runbook's master copy, so the site and the lab are updated together.
- **Hosted on [Cloudflare Pages](https://developers.cloudflare.com/pages/).** Every change goes
  through a pull request, and nothing reaches the live site until I merge it.
- **No trackers, no cookies, and nothing loaded from other servers.** The fonts (Inter and JetBrains
  Mono, under the SIL Open Font License) are served from this site. Search runs in your browser from
  a small index of the pages. A strict content security policy only allows the site's own scripts.
- **Written with an AI agent.** Claude Code drafted the pages and the site's code from my runbook,
  the lab journal and the official documentation each page cites. I reviewed and published it. The
  same agent wrote the audit tooling and fix scripts, and it never held admin credentials: I ran
  every change myself.
- **Licence:** the text is [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), and the site's
  code is MIT.
