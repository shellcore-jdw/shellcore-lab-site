---
title: 'Appendix B. Interview story bank'
linkTitle: 'B. Interview stories'
description: Each lab exercise mapped to an interview question it answers.
weight: 140
sources:
  - title: AD Lab Build Runbook (my own build document)
    note: Appendix B (page 124 of the PDF)
---

Each lab exercise maps to a question you will be asked. Practice answering in the impact, action,
result shape.

| Question you will hear | Lab exercise that answers it |
|---|---|
| "A user can't log in. Walk me through it." | Lockouts, password resets, time skew and DNS checks ([4.2](/build/phase-4-identity/), [3.1](/build/phase-3-forest/)) |
| "How would you structure OUs and GPOs?" | Tiered OU design, LSDOU, Block Inheritance and Enforced exercise ([3.2](/build/phase-3-forest/), [4.5](/build/phase-4-policy/)) |
| "How do you handle local admin passwords?" | LAPS before-and-after spray ([4.6](/build/phase-4-policy/), 7.9) |
| "Give the help desk password reset rights only." | dsacls delegation and the AdminSDHolder lesson ([4.7](/build/phase-4-policy/)) |
| "A DC died. What do you do?" | Seize, metadata cleanup, rebuild ([6.5](/build/phase-6-recovery/)) |
| "Someone deleted an OU." | Recycle Bin restore and authoritative restore ([6.2, 6.3](/build/phase-6-recovery/)) |
| "How do you recover AD after ransomware?" | Forest recovery runbook ([6.6](/build/phase-6-recovery/)) |
| "How would an attacker get Domain Admin here?" | BloodHound paths, roasting, relay, AD CS ([Phase 7](/build/phase-7-attack/)) |
| "What are your top AD hardening priorities?" | Tiering, LAPS, SMB signing, LLMNR off, gMSAs, AD CS template audit, krbtgt rotation |
| "How do you integrate Linux with AD?" | SSSD realm join, group-based login and sudo ([5.4](/build/phase-5-services/)) |
| "Have you run a PKI?" | Enterprise CA, auto-enrollment, LDAPS, two-tier stretch ([5.1](/build/phase-5-services/)) |

