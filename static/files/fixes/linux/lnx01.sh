#!/usr/bin/env bash
# lnx01.sh -- lnx01 fixes for ad.shellcore.net (audit of 2026-12-14)
#
# Runs ON lnx01 as root. Push and run it from audit01 as adm-t1-sadmin, the runbook 9.4 way:
#   kinit adm-t1-sadmin@AD.SHELLCORE.NET
#   scp -o User=adm-t1-sadmin@ad.shellcore.net -o GSSAPIAuthentication=yes \
#       /opt/audit/fixes/linux/lnx01.sh lnx01.ad.shellcore.net:/tmp/lnx01.sh
#   ssh -t -o User=adm-t1-sadmin@ad.shellcore.net -o GSSAPIAuthentication=yes \
#       lnx01.ad.shellcore.net 'sudo bash /tmp/lnx01.sh --dry-run'
#   (then again without --dry-run; add --reboot to reboot into the patched kernel at the end)
#   kdestroy
#
# What it does:
#   1. audit sudo rule: free-form lynis/oscap -> two fixed root-owned wrappers   [finding 4]
#   2. sshd drop-in: no root login, MaxAuthTries 3, AllowGroups, no forwarding,
#      delegated Kerberos tickets refused and cleaned up                         [finding 8]
#   3. PAM: authselect with-faillock, without-nullok                             [finding 8]
#   4. sysctl hardening (ptrace, redirects, suid dumps)                          [finding 11]
#   5. security updates (dnf upgrade --security)                                 [finding 2]
# PasswordAuthentication stays yes: runbook 9.4 logs in as adm-t1-sadmin with a password;
# faillock now stops guessing. Every step is idempotent and prints DONE / WOULD / OK / WARN.
#
# Order matters: run this BEFORE /opt/audit/fixes/linux/audit01.sh, which switches audit01's
# scan-linux.sh to the new wrappers.
set -euo pipefail

DRY=0; REBOOT=0; UPDATE=1
for a in "$@"; do
  case "$a" in
    --dry-run) DRY=1 ;;
    --reboot)  REBOOT=1 ;;
    --no-update) UPDATE=0 ;;
    *) echo "usage: $0 [--dry-run] [--no-update] [--reboot]" >&2; exit 2 ;;
  esac
done
[ "$(id -u)" -eq 0 ] || { echo "run as root (sudo bash $0)" >&2; exit 1; }
[ "$(hostname -s)" = lnx01 ] || { echo "this is $(hostname -s), not lnx01" >&2; exit 1; }

ok()   { printf 'OK     %s\n' "$*"; }
warn() { printf 'WARN   %s\n' "$*"; }
act()  { # act "<description>" <command...>
  local d=$1; shift
  if [ "$DRY" -eq 1 ]; then printf 'WOULD  %s\n' "$d"; else "$@"; printf 'DONE   %s\n' "$d"; fi
}
# install_file <path> <mode> <content-file>: replaces only if content or mode differs
install_file() {
  local path=$1 mode=$2 src=$3
  if [ -f "$path" ] && cmp -s "$src" "$path" && [ "$(stat -c %a "$path")" = "${mode#0}" ]; then
    ok "$path already current"
  else
    act "install $path (mode $mode)" install -o root -g root -m "$mode" "$src" "$path"
  fi
}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
echo "lnx01.sh  mode=$([ $DRY -eq 1 ] && echo 'DRY RUN' || echo LIVE)"

# ---------------------------------------------------------------------------------------
echo; echo "=== 1. audit sudo rule (finding 4) ==="
# The old rule allowed /usr/bin/oscap and /usr/bin/lynis with ANY arguments, as root.
# oscap --remediate or crafted SCE content runs scripts as root, so that was root-equivalent.
# The wrappers take no arguments and run one fixed scan each.
cat > "$T/audit-lynis" <<'EOF'
#!/usr/bin/env bash
# audit-lynis: fixed Lynis run for the audit user (installed by lnx01.sh). No arguments.
set -euo pipefail
umask 077
[ -x /usr/bin/lynis ] || { echo "lynis is not installed" >&2; exit 1; }
/usr/bin/lynis audit system --quiet --no-colors > /dev/null
cat /var/log/lynis-report.dat
EOF
cat > "$T/audit-oscap" <<'EOF'
#!/usr/bin/env bash
# audit-oscap: fixed OpenSCAP CIS scan for the audit user (installed by lnx01.sh). No arguments.
# Results land in /var/lib/audit-scan (root:audit 0750), which audit can read and copy back.
set -uo pipefail
C=/usr/share/xml/scap/ssg/content
DS=""
for f in ssg-rl10-ds.xml ssg-rhel10-ds.xml; do [ -f "$C/$f" ] && { DS="$C/$f"; break; }; done
[ -n "$DS" ] || { echo "no Rocky or RHEL 10 datastream in $C" >&2; exit 1; }
PROFILES=$(/usr/bin/oscap info --profiles "$DS" | cut -d: -f1)
PROF=$(echo "$PROFILES" | grep -E 'content_profile_cis_server_l1$' | head -1)
[ -n "$PROF" ] || PROF=$(echo "$PROFILES" | grep -E 'content_profile_cis$' | head -1)
[ -n "$PROF" ] || { echo "no CIS profile in $DS" >&2; exit 1; }
OUT=/var/lib/audit-scan
install -d -o root -g audit -m 0750 "$OUT"
rm -f "$OUT/results.xml" "$OUT/report.html"
echo "profile: $PROF"
/usr/bin/oscap xccdf eval --profile "$PROF" --results "$OUT/results.xml" --report "$OUT/report.html" "$DS"
rc=$?
chgrp audit "$OUT/results.xml" "$OUT/report.html" 2> /dev/null
chmod 0640 "$OUT/results.xml" "$OUT/report.html" 2> /dev/null
exit $rc
EOF
install_file /usr/local/sbin/audit-lynis 0755 "$T/audit-lynis"
install_file /usr/local/sbin/audit-oscap 0755 "$T/audit-oscap"

# The trailing "" means: no arguments allowed (sudoers syntax).
cat > "$T/sudoers-audit" <<'EOF'
# audit (audit01's collector user): read-only commands only, never ALL, never free arguments.
# Managed by /opt/audit/fixes/linux/lnx01.sh (audit of 2026-12-14).
audit ALL=(root) NOPASSWD: /usr/sbin/sshd -T, /usr/sbin/realm list, \
    /usr/local/sbin/audit-lynis "", /usr/local/sbin/audit-oscap ""
Defaults!/usr/local/sbin/audit-oscap !requiretty
EOF
if visudo -cqf "$T/sudoers-audit"; then
  if [ -f /etc/sudoers.d/audit ] && cmp -s "$T/sudoers-audit" /etc/sudoers.d/audit; then
    ok "/etc/sudoers.d/audit already current"
  else
    [ -f /etc/sudoers.d/audit ] && act "back up old rule to /root/sudoers.d-audit.bak" cp -p /etc/sudoers.d/audit /root/sudoers.d-audit.bak
    act "install /etc/sudoers.d/audit (wrappers only)" install -o root -g root -m 0440 "$T/sudoers-audit" /etc/sudoers.d/audit
  fi
else
  warn "new sudoers rule failed visudo; /etc/sudoers.d/audit NOT changed"
fi

# ---------------------------------------------------------------------------------------
echo; echo "=== 2. sshd hardening (finding 8) ==="
# Drop-ins are read in name order and the first value wins, so 10- beats Rocky's 50-redhat.conf.
cat > "$T/sshd-hardening" <<'EOF'
# Managed by /opt/audit/fixes/linux/lnx01.sh (audit of 2026-12-14).
PermitRootLogin no
MaxAuthTries 3
X11Forwarding no
AllowTcpForwarding no
AllowAgentForwarding no
# Do not accept or keep delegated Kerberos TGTs: Tier 1 tickets must not pile up here.
GSSAPIDelegateCredentials no
GSSAPICleanupCredentials yes
# Who may log in at all: Tier 1 admins (as realm permit already says), the audit
# collector, and the local wheel admins (shellcore).
AllowGroups gg-tier1-admins@ad.shellcore.net audit wheel
EOF
D=/etc/ssh/sshd_config.d/10-audit-hardening.conf
if [ -f "$D" ] && cmp -s "$T/sshd-hardening" "$D"; then
  ok "$D already current"
elif [ "$DRY" -eq 1 ]; then
  printf 'WOULD  install %s:\n' "$D"; sed 's/^/         /' "$T/sshd-hardening"
else
  install -o root -g root -m 0600 "$T/sshd-hardening" "$D"
  if /usr/sbin/sshd -t; then
    systemctl reload sshd
    printf 'DONE   install %s and reload sshd\n' "$D"
  else
    rm -f "$D"; warn "sshd -t rejected the drop-in; removed it, sshd untouched"
  fi
fi
if [ "$DRY" -eq 0 ]; then
  /usr/sbin/sshd -T | grep -E '^(permitrootlogin|maxauthtries|x11forwarding|allowtcpforwarding|gssapidelegatecredentials|gssapicleanupcredentials|allowgroups) ' |
    sed 's/^/         effective: /'
fi

# ---------------------------------------------------------------------------------------
echo; echo "=== 3. PAM: faillock on, nullok off (finding 8) ==="
CUR=$(authselect current 2>/dev/null || true)
for feat in with-faillock without-nullok; do
  if grep -qx -- "- $feat" <<< "$CUR"; then ok "authselect feature $feat enabled"
  else act "authselect enable-feature $feat" authselect enable-feature "$feat"; fi
done

# ---------------------------------------------------------------------------------------
echo; echo "=== 4. kernel hardening (finding 11) ==="
cat > "$T/sysctl" <<'EOF'
# Managed by /opt/audit/fixes/linux/lnx01.sh (audit of 2026-12-14).
kernel.yama.ptrace_scope = 1
fs.suid_dumpable = 0
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.secure_redirects = 0
net.ipv4.conf.default.secure_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
EOF
S=/etc/sysctl.d/60-audit-hardening.conf
if [ -f "$S" ] && cmp -s "$T/sysctl" "$S"; then ok "$S already current"
else
  install_file "$S" 0644 "$T/sysctl"
  [ "$DRY" -eq 1 ] || { sysctl --quiet --system; echo "DONE   sysctl --system"; }
fi

# ---------------------------------------------------------------------------------------
echo; echo "=== 5. security updates (finding 2) ==="
if [ "$UPDATE" -eq 0 ]; then
  ok "skipped (--no-update)"
else
  N=$(dnf -q updateinfo list --security 2>/dev/null | wc -l)
  if [ "$N" -eq 0 ]; then ok "no pending security advisories"
  else act "dnf upgrade --security ($N advisory lines pending)" dnf -y -q upgrade --security; fi
  if [ "$DRY" -eq 0 ]; then
    if dnf needs-restarting -r > /dev/null 2>&1; then ok "no reboot needed"
    else
      warn "reboot needed (new kernel or core libraries)"
      if [ "$REBOOT" -eq 1 ]; then echo "DONE   rebooting in 1 minute"; shutdown -r +1 "lnx01.sh: reboot after security updates"
      else echo "       reboot when convenient: sudo systemctl reboot (or rerun with --reboot)"; fi
    fi
  fi
fi

echo
echo "Next, on audit01 as root: bash /opt/audit/fixes/linux/audit01.sh --dry-run, then without it."
echo "Note: AIDE, auditd rules and the rest of the CIS profile are left for a reviewed pass:"
echo "      oscap xccdf generate fix --profile <cis_server_l1> <datastream>  > review-me.sh"
