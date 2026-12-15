# Deploy-SSHD.ps1
# OpenSSH Server baseline for every Windows host in ad.shellcore.net.
#
# Two uses, same file:
#   1. The startup script of GPO C-OpenSSH-Server (tier0.ps1 copies it into SYSVOL).
#      Runs as SYSTEM at every boot, so a rebuilt host comes up hardened.
#   2. Run immediately on each host by tier0.ps1 / tier1.ps1 / tier2.ps1 over WinRM.
#
# What it enforces (fixes audit finding 3, workstation SSH open to every domain user):
#   - sshd installed, Automatic, running
#   - TCP 22 allowed from MGMT (10.10.50.0/24) only; the install's any-source rule disabled
#   - sshd_config, before the first Match block:
#       AllowGroups administrators "openssh users" shellcore\gg-audit
#       PasswordAuthentication no      (svc-audit uses its key; admins use WinRM, runbook 4.12)
#       PermitEmptyPasswords no
#       PubkeyAuthentication yes
#   The runbook 9.3 Match block for svc-audit is left exactly as it is.
#
# Safe to rerun: it changes only what differs, validates with sshd -t, and restores the
# previous sshd_config if validation fails.
param([bool]$DryRun = $false)

$ErrorActionPreference = 'Stop'
$out = New-Object System.Collections.Generic.List[string]
function Note([string]$m) { $out.Add(('{0,-6} {1}' -f $env:COMPUTERNAME, $m)) }
function Act([string]$what, [scriptblock]$do) {
    if ($DryRun) { Note "WOULD  $what" } else { & $do | Out-Null; Note "DONE   $what" }
}

# 1. Installed, Automatic, running
$cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' | Select-Object -First 1
if ($cap.State -ne 'Installed') {
    Act "install $($cap.Name)" { Add-WindowsCapability -Online -Name $cap.Name }
    if ($DryRun) { Note 'SKIP   remaining SSH checks until OpenSSH is installed'; return $out }
}
$svc = Get-Service -Name sshd
if ($svc.StartType -ne 'Automatic') { Act 'set sshd to Automatic' { Set-Service -Name sshd -StartupType Automatic } }
if ($svc.Status -ne 'Running')      { Act 'start sshd'            { Start-Service -Name sshd } }

# 2. Firewall: MGMT only
if (-not (Get-NetFirewallRule -Name 'sshd-mgmt' -ErrorAction SilentlyContinue)) {
    Act 'add firewall rule sshd-mgmt (TCP 22 from 10.10.50.0/24 only)' {
        New-NetFirewallRule -Name 'sshd-mgmt' -DisplayName 'OpenSSH from MGMT' -Enabled True `
            -Direction Inbound -Protocol TCP -LocalPort 22 -RemoteAddress 10.10.50.0/24 -Action Allow
    }
} else { Note 'OK     firewall rule sshd-mgmt present' }
$any = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
if ($any -and "$($any.Enabled)" -eq 'True') {
    Act 'disable any-source firewall rule OpenSSH-Server-In-TCP' { Disable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' }
} else { Note 'OK     any-source rule OpenSSH-Server-In-TCP absent or disabled' }

# 3. sshd_config global settings, placed before the first Match block
$cfg = Join-Path $env:ProgramData 'ssh\sshd_config'
if (-not (Test-Path $cfg)) {
    Note 'WARN   sshd_config not generated yet (sshd has never started); rerun after it starts'
    return $out
}
$want = [ordered]@{
    'AllowGroups'            = 'administrators "openssh users" shellcore\gg-audit'
    'PasswordAuthentication' = 'no'
    'PermitEmptyPasswords'   = 'no'
    'PubkeyAuthentication'   = 'yes'
}
$lines = New-Object System.Collections.Generic.List[string]
foreach ($l in (Get-Content -Path $cfg)) { $lines.Add($l) }
function FirstMatch { for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^\s*Match\s') { return $i } }; return $lines.Count }

$changes = @()
foreach ($k in $want.Keys) {
    $wantLine = "$k $($want[$k])"
    $end  = FirstMatch
    $hits = @()
    for ($i = 0; $i -lt $end; $i++) { if ($lines[$i] -match "^\s*$k\s") { $hits += $i } }
    if ($hits.Count -eq 1 -and $lines[$hits[0]].Trim() -eq $wantLine) { continue }
    for ($j = $hits.Count - 1; $j -ge 0; $j--) { $lines.RemoveAt($hits[$j]) }
    $lines.Insert((FirstMatch), $wantLine)
    $changes += $wantLine
}
if ($changes.Count -eq 0) {
    Note 'OK     sshd_config already hardened'
} else {
    Act ('sshd_config: ' + ($changes -join ' | ')) {
        Copy-Item -Path $cfg -Destination "$cfg.bak" -Force
        Set-Content -Path $cfg -Value $lines -Encoding ascii
        & "$env:WINDIR\System32\OpenSSH\sshd.exe" -t
        if ($LASTEXITCODE -ne 0) {
            Copy-Item -Path "$cfg.bak" -Destination $cfg -Force
            throw 'sshd -t rejected the new sshd_config; the original was restored and sshd was not restarted'
        }
        Restart-Service -Name sshd
    }
}
return $out
