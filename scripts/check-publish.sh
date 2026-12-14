#!/usr/bin/env bash
# Fails if publishable files contain things that must never go on the site (README, rule 3).
# Checks tracked and staged files under content/, static/, layouts/, assets/, hugo.toml.
set -u
cd "$(git rev-parse --show-toplevel)"
mapfile -t FILES < <(git ls-files --cached --others --exclude-standard -- content static layouts assets hugo.toml)
[ "${#FILES[@]}" -eq 0 ] && { echo "check-publish: no files"; exit 0; }
fail=0
check() {  # name, perl regex, optional perl regex of allowed matches
  local name=$1 re=$2 allow=${3:-'(?!)'}
  local hits
  hits=$(perl -ne 'BEGIN{$re=shift;$al=shift} while (/$re/g) { my $m=$&; next if $m =~ /$al/; print "$ARGV:$.: $m\n" } close ARGV if eof' "$re" "$allow" "${FILES[@]}" 2>/dev/null)
  if [ -n "$hits" ]; then echo "BLOCK  $name"; echo "$hits" | sed 's/^/       /' | head -20; fail=1; fi
}
check 'Windows domain/account SID'   'S-1-5-21-\d+'
check 'home LAN subnet (192.168.1.x)' '\b192\.168\.1\.\d{1,3}\b'
check 'MAC address'                  '\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b'
check 'email address'                '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' '(?i)@(?:[a-z0-9-]+\.)*shellcore\.net$|@example\.(?:org|com)$'
check 'private key'                  '-----BEGIN [A-Z ]*PRIVATE KEY-----'
check 'password value'               '(?i)\bpass(?:word|wd)\s*[=:]\s*["'"'"']?[^\s"'"'"'<>]{3,}'
check 'base64 blob (key, token)'     '(?<![A-Za-z0-9+/])(?=[A-Za-z0-9+/]*\d)(?=[A-Za-z0-9+/]*[A-Z])(?=[A-Za-z0-9+/]*[a-z])[A-Za-z0-9+/]{40,}={0,2}'
check 'hex hash'                    '\b[0-9a-fA-F]{32,}\b'
check 'path under /home other than /home/audit' '/home/(?!audit\b)[A-Za-z0-9._-]+'
if [ -f .publish-deny.local ]; then
  while IFS= read -r re; do [ -n "$re" ] && [ "${re:0:1}" != "#" ] && check 'local deny pattern' "$re"; done < .publish-deny.local
fi
if [ "$fail" -ne 0 ]; then echo "check-publish: FAILED"; exit 1; fi
echo "check-publish: ok (${#FILES[@]} files)"
