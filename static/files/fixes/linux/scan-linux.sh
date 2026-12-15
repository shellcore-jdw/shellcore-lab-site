#!/usr/bin/env bash
# Linux scanners against lnx01. Run as audit: sudo -iu audit /opt/audit/scan-linux.sh
# Uses the fixed sudo wrappers installed by /opt/audit/fixes/linux/lnx01.sh:
#   /usr/local/sbin/audit-lynis  (prints lynis-report.dat)
#   /usr/local/sbin/audit-oscap  (CIS scan; results in /var/lib/audit-scan on lnx01)
set -u
OUT=/opt/audit/evidence/$(date +%F)/lnx01
mkdir -p "$OUT"

# Lynis
if ssh -o BatchMode=yes lnx01 'sudo -n /usr/local/sbin/audit-lynis' > "$OUT/lynis-report.dat" 2> "$OUT/lynis.err"; then
  echo "ok      lnx01 lynis ($(grep -c '^warning\[\]=' "$OUT/lynis-report.dat") warnings, $(grep -c '^suggestion\[\]=' "$OUT/lynis-report.dat") suggestions)"
  rm -f "$OUT/lynis.err"
else
  echo "FAILED  lnx01 lynis  (see $OUT/lynis.err)"
fi

# OpenSCAP (exit 0 = all pass, 2 = some fail; both are a finished scan)
ssh -o BatchMode=yes lnx01 'sudo -n /usr/local/sbin/audit-oscap' > "$OUT/oscap.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ]; then
  scp -q lnx01:/var/lib/audit-scan/results.xml "$OUT/oscap-results.xml"
  scp -q lnx01:/var/lib/audit-scan/report.html "$OUT/oscap-report.html"
  FAILS=$(grep -c 'Result.*fail' "$OUT/oscap.log")
  PROF=$(sed -n 's/^profile: //p' "$OUT/oscap.log")
  echo "ok      lnx01 openscap ($FAILS failed rules, profile ${PROF##*_profile_})"
else
  echo "FAILED  lnx01 openscap, exit $rc  (see $OUT/oscap.log)"
fi
echo "evidence in $OUT"
