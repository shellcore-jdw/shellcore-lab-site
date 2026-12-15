#!/usr/bin/env bash
# audit01.sh -- audit01 fixes for ad.shellcore.net (audit of 2026-12-14)
#
# Run ON audit01 as root, AFTER lnx01.sh has installed the sudo wrappers on lnx01:
#   sudo bash /opt/audit/fixes/linux/audit01.sh --dry-run
#   sudo bash /opt/audit/fixes/linux/audit01.sh
#
#   1. scan-linux.sh  -> uses the fixed wrappers (audit-lynis, audit-oscap)        [finding 4]
#   2. collect-linux.sh -> also records kernel, pending security advisories,
#      and whether a reboot is needed                                               [finding 2]
#   3. run.sh -> the nightly agent gets an allowlist instead of unrestricted Bash   [finding 4]
#   4. audit-prompt.md -> wrappers, planted items, by-design items, blind spots
#   5. /opt/audit not world-readable; the nightly service writes with umask 027     [finding 13]
# Each replaced file is backed up once as <file>.pre-fix. Safe to rerun.
set -euo pipefail
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1
[ "$(id -u)" -eq 0 ] || { echo "run as root (sudo bash $0)" >&2; exit 1; }
SRC=$(cd "$(dirname "$0")" && pwd)

ok()  { printf 'OK     %s\n' "$*"; }
act() { local d=$1; shift; if [ "$DRY" -eq 1 ]; then printf 'WOULD  %s\n' "$d"; else "$@"; printf 'DONE   %s\n' "$d"; fi; }
put() { # put <src> <dst> <mode>
  local s=$1 d=$2 m=$3
  if [ -f "$d" ] && cmp -s "$s" "$d"; then ok "$d already current"; return; fi
  [ "$DRY" -eq 1 ] && [ -f "$d" ] && diff -u "$d" "$s" | sed 's/^/         /' | head -60 || true
  [ -f "$d" ] && [ ! -f "$d.pre-fix" ] && act "back up $d to $d.pre-fix" cp -p "$d" "$d.pre-fix"
  act "install $d" install -o audit -g audit -m "$m" "$s" "$d"
}
echo "audit01.sh  mode=$([ $DRY -eq 1 ] && echo 'DRY RUN' || echo LIVE)"

echo; echo "=== check: lnx01 wrappers exist ==="
if sudo -iu audit ssh -o BatchMode=yes lnx01 'sudo -n -l' 2>/dev/null | grep -q '/usr/local/sbin/audit-oscap'; then
  ok "lnx01 sudo rule lists /usr/local/sbin/audit-oscap"
else
  echo "STOP   lnx01 does not have the new sudo rule yet. Run lnx01.sh first (see its header)."
  [ "$DRY" -eq 1 ] || exit 1
fi

echo; echo "=== 1-2. collectors ==="
put "$SRC/scan-linux.sh"    /opt/audit/scan-linux.sh    0750
put "$SRC/collect-linux.sh" /opt/audit/collect-linux.sh 0750

echo; echo "=== 3. nightly agent tool allowlist ==="
OLD='--allowedTools "Bash,Read,Grep,Glob"'
NEW='--allowedTools "Read,Grep,Glob,Bash(ssh:*),Bash(~/psrp/bin/python ~/dc-query.py:*),Bash(~/psrp/bin/python ~/jea-secpol.py:*),Bash(/home/audit/psrp/bin/python /home/audit/dc-query.py:*),Bash(/home/audit/psrp/bin/python /home/audit/jea-secpol.py:*),Bash(kinit:*),Bash(klist:*)"'
if grep -qF -- "$NEW" /opt/audit/run.sh; then ok "run.sh already uses the allowlist"
elif grep -qF -- "$OLD" /opt/audit/run.sh; then
  [ -f /opt/audit/run.sh.pre-fix ] || act "back up run.sh" cp -p /opt/audit/run.sh /opt/audit/run.sh.pre-fix
  if [ "$DRY" -eq 1 ]; then printf 'WOULD  run.sh: %s\n         ->    %s\n' "$OLD" "$NEW"
  else
    python3 -I - "$OLD" "$NEW" <<'PY'
import sys
p = '/opt/audit/run.sh'; old, new = sys.argv[1], sys.argv[2]
s = open(p).read(); assert s.count(old) == 1, 'expected exactly one allowedTools line'
open(p, 'w').write(s.replace(old, new))
PY
    echo "DONE   run.sh: nightly agent limited to ssh, dc-query, jea-secpol, kinit/klist and file reads"
  fi
else
  echo "WARN   run.sh has neither the old nor the new allowedTools line; edit it by hand"
fi

echo; echo "=== 4. nightly prompt ==="
put "$SRC/audit-prompt.md" /opt/audit/audit-prompt.md 0640

echo; echo "=== 5. permissions ==="
if [ -n "$(find /opt/audit -perm /o=rwx -print -quit)" ]; then
  act "chmod -R o-rwx /opt/audit" chmod -R o-rwx /opt/audit
else ok "/opt/audit has no world permissions"; fi
DROP=/etc/systemd/system/audit-run.service.d/umask.conf
if [ -f "$DROP" ] && grep -qx 'UMask=0027' "$DROP"; then ok "$DROP present"
else
  act "create $DROP (UMask=0027)" bash -c "mkdir -p '$(dirname "$DROP")' && printf '[Service]\nUMask=0027\n' > '$DROP'"
  act "systemctl daemon-reload" systemctl daemon-reload
fi

echo
echo "Verify (as your normal user):"
echo "  sudo -iu audit /opt/audit/scan-linux.sh      # expect two ok lines"
echo "  sudo -iu audit /opt/audit/collect-linux.sh   # expect ok with an advisory count"
echo "  sudo -iu audit bash -c 'kinit -kt ~/krb5.keytab svc-audit@AD.SHELLCORE.NET &&"
echo "    ~/.local/bin/claude -p \"Run: ssh dc01 hostname. Then run: ~/psrp/bin/python ~/dc-query.py dc01"
echo "    \\\"(Get-ADDomain).DNSRoot\\\". Report both outputs exactly.\" --allowedTools \"Bash(ssh:*),Bash(~/psrp/bin/python ~/dc-query.py:*)\"'"
echo "  (the runbook 9.5 test with the new allowlist: expect DC01 and ad.shellcore.net)"
