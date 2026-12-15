#!/usr/bin/env bash
# Linux evidence. Run as audit: sudo -iu audit /opt/audit/collect-linux.sh
# Sections in state.txt, separated by ===: sshd -T, listening sockets, packages, realm,
# then (added after the 2026-12-14 audit) kernel, pending security advisories, reboot need.
set -u
OUT=/opt/audit/evidence/$(date +%F)/lnx01
mkdir -p "$OUT"
CMD='sudo -n /usr/sbin/sshd -T; echo ===; ss -tlnp; echo ===; rpm -qa | sort;'
CMD+=' echo ===; sudo -n /usr/sbin/realm list;'
CMD+=' echo ===; echo "running kernel: $(uname -r)";'
CMD+=' echo ===; dnf -q --cacheonly updateinfo list --security 2>&1 | sort;'
CMD+=' echo ===; dnf needs-restarting -r > /dev/null 2>&1 && echo "reboot needed: no" || echo "reboot needed: yes"'
if ssh -o BatchMode=yes lnx01 "$CMD" > "$OUT/state.txt" 2> "$OUT/state.txt.err"; then
  echo "ok      lnx01 state ($(grep -c '/Sec\.' "$OUT/state.txt") pending security advisory lines)"
  rm -f "$OUT/state.txt.err"
else
  echo "FAILED  lnx01 state  (see $OUT/state.txt.err)"
fi
echo "evidence in $OUT"
