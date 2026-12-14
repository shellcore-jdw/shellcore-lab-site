---
title: 'Appendix A. AD ports'
linkTitle: 'A. AD ports'
description: The ports Active Directory and the lab's management paths use, for writing least-privilege firewall rules and reading nmap output.
weight: 130
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Appendix A (page 123 of the PDF)
  - title: Microsoft Learn, How to configure a firewall for Active Directory domains and trusts
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/config-firewall-for-ad-domains-and-trusts
  - title: Microsoft Learn, Service overview and network port requirements for Windows
    url: https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/service-overview-and-network-port-requirements
  - title: Microsoft Learn, OpenSSH Server configuration for Windows
    url: https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_server_configuration
---

Use this to replace the CLIENTS to SERVERS allow-all rule with least-privilege rules, and to read
nmap output. The rows marked **Admin/MGMT only** should not be opened from CLIENTS: workstations
have no business reaching RDP or WinRM on servers in a tiered policy, so scope those to the MGMT
and SERVERS admin subnets.

| Port | Protocol | Service |
|---|---|---|
| 22 | TCP | SSH: OpenSSH on every Windows host and lnx01, used by audit01 (MGMT only, not from CLIENTS) |
| 53 | TCP/UDP | DNS |
| 67, 68 | UDP | DHCP (relayed by fw01) |
| 88 | TCP/UDP | Kerberos |
| 123 | UDP | NTP (w32time) |
| 135 | TCP | RPC endpoint mapper |
| 137, 138, 139 | UDP/TCP | NetBIOS (disable where possible) |
| 389 | TCP/UDP | LDAP, plus UDP for DC locator |
| 445 | TCP | SMB (SYSVOL, NETLOGON, file shares) |
| 464 | TCP/UDP | Kerberos password change |
| 636 | TCP | LDAPS |
| 3268, 3269 | TCP | Global catalog, global catalog over TLS |
| 3389 | TCP | RDP (Admin/MGMT only, not from CLIENTS) |
| 5985, 5986 | TCP | WinRM HTTP, HTTPS (Admin/MGMT only, not from CLIENTS) |
| 9389 | TCP | AD Web Services (the PowerShell AD module) |
| 8530, 8531 | TCP | WSUS HTTP, HTTPS (only if [Section 5.5](/build/phase-5-services/) is used) |
| 49152 to 65535 | TCP | RPC dynamic range (replication, many services) |

> [!IMPORTANT] Updated 2026-12-14
> Added the SSH row. [Section 9.3](/build/phase-9-audit-box/) puts OpenSSH on every Windows host
> for the audit, and the 2026-12-14 fixes scope it: each Windows host's own firewall now allows
> TCP 22 only from the MGMT subnet (10.10.50.0/24, the `sshd-mgmt` rule), and sshd accepts keys
> only, from listed groups ([findings 3 and 8](/findings/)). Since the 2026-12-14 hardening,
> LDAP on 389 also requires signing and channel binding on the DCs, so an unsigned simple bind
> from a client fails; use LDAPS on 636 or a signed (SASL/Kerberos) bind.
