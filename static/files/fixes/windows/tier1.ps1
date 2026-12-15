<#
tier1.ps1 -- Tier 1 fixes (fs01, sql01) for ad.shellcore.net (audit of 2026-12-14)

Run on dc01 in an elevated Windows PowerShell, after tier0.ps1 (both stages). It asks for
SHELLCORE\adm-t1-sadmin and works over WinRM, exactly like runbook 4.12 and 9.3.
Keep Deploy-SSHD.ps1 in the same folder.

  .\tier1.ps1 -DryRun
  .\tier1.ps1

Per member server (Windows hosts in OU=Servers,OU=Corp; ca01 has moved to Tier 0):
  - gpupdate, so C-Srv-LAPS and C-Srv-Hardening apply now          [findings 5, 6]
  - stop and disable the Print Spooler                              [finding 5]
  - SSH baseline (Deploy-SSHD.ps1)                                  [finding 3]
  - process LAPS now, then prove adm-t1-sadmin can decrypt it       [finding 6]
Safe to rerun.
#>
[CmdletBinding()]
param([switch]$DryRun)
$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory

$base = 'DC=ad,DC=shellcore,DC=net'
$tag  = if ($DryRun) { 'DRY RUN' } else { 'LIVE' }
$deploy = [scriptblock]::Create((Get-Content -Raw -Path (Join-Path $PSScriptRoot 'Deploy-SSHD.ps1')))

$hosts = @(Get-ADComputer -Filter 'OperatingSystem -like "*Windows*"' -SearchBase "OU=Servers,OU=Corp,$base" |
           ForEach-Object Name)
if ($hosts -contains 'CA01') {
    Write-Host 'WARN   CA01 is still in OU=Servers,OU=Corp. Run tier0.ps1 first; skipping CA01 here.' -ForegroundColor Yellow
    $hosts = @($hosts | Where-Object { $_ -ne 'CA01' })
}
Write-Host "tier1.ps1  mode=$tag  targets: $($hosts -join ', ')"
$cred = Get-Credential -UserName 'SHELLCORE\adm-t1-sadmin' -Message 'Tier 1 (member servers)'

$hostBlock = {
    param([bool]$DryRun)
    $n = $env:COMPUTERNAME
    function Act([string]$what, [scriptblock]$do) {
        if ($DryRun) { '{0,-6} WOULD  {1}' -f $n, $what } else { & $do | Out-Null; '{0,-6} DONE   {1}' -f $n, $what }
    }
    Act 'gpupdate /target:computer /force' { gpupdate /target:computer /force }
    $sp = Get-Service -Name Spooler -ErrorAction SilentlyContinue
    if ($sp -and ($sp.Status -ne 'Stopped' -or $sp.StartType -ne 'Disabled')) {
        Act 'stop and disable Print Spooler' { Stop-Service -Name Spooler -Force; Set-Service -Name Spooler -StartupType Disabled }
    } else { '{0,-6} OK     Spooler stopped and disabled' -f $n }
    Act 'process LAPS policy now (manages the built-in Administrator)' { Invoke-LapsPolicyProcessing }
}

foreach ($h in $hosts) {
    Write-Host "`n=== $h ===" -ForegroundColor White
    try {
        Invoke-Command -ComputerName $h -Credential $cred -ScriptBlock $hostBlock -ArgumentList ([bool]$DryRun) -ErrorAction Stop
        Invoke-Command -ComputerName $h -Credential $cred -ScriptBlock $deploy    -ArgumentList ([bool]$DryRun) -ErrorAction Stop
    } catch { Write-Host "WARN   $h : $($_.Exception.Message)" -ForegroundColor Yellow }
}

if (-not $DryRun) {
    Write-Host "`n=== Verification ===" -ForegroundColor White
    # -Credential only changes the LDAP connection. The password is decrypted as the
    # signed-in user (adm-t0-sadmin), who is not in GG-Tier1-Admins, so from here the result
    # is "Unauthorized". That proves the password is encrypted to another principal. The real
    # decryption test has to run as adm-t1-sadmin on a Tier 1 host (printed below).
    foreach ($h in $hosts) {
        try {
            $l = Get-LapsADPassword -Identity $h -Credential $cred -ErrorAction Stop
            $state = if ($l.DecryptionStatus -eq 'Unauthorized') { 'encrypted, not readable by Tier 0 (expected)' } else { "DecryptionStatus=$($l.DecryptionStatus)" }
            Write-Host ('{0,-6} LAPS  expires={1}  {2}' -f $h, $l.ExpirationTimestamp, $state)
        } catch { Write-Host "WARN   $h LAPS: $($_.Exception.Message)  (give it a minute after gpupdate and rerun)" -ForegroundColor Yellow }
    }
    Write-Host 'LAPS decryption test: sign in to fs01 as adm-t1-sadmin and run'
    Write-Host '  Get-LapsADPassword -Identity FS01, SQL01 | ft ComputerName, Account, DecryptionStatus, ExpirationTimestamp'
    Write-Host '  Expect Account=Administrator and DecryptionStatus=Success on both rows.'
    Invoke-Command -ComputerName $hosts -Credential $cred -ErrorAction SilentlyContinue -ScriptBlock {
        [pscustomobject]@{
            Spooler     = '{0}/{1}' -f (Get-Service Spooler).Status, (Get-Service Spooler).StartType
            SshAllow    = [bool](Select-String -Path "$env:ProgramData\ssh\sshd_config" -Pattern '^\s*AllowGroups\s' -Quiet)
            SshNoPwd    = [bool](Select-String -Path "$env:ProgramData\ssh\sshd_config" -Pattern '^\s*PasswordAuthentication\s+no' -Quiet)
            LocalAdmins = (Get-LocalGroupMember -SID 'S-1-5-32-544' | ForEach-Object Name) -join ', '
        }
    } | Select-Object PSComputerName, Spooler, SshAllow, SshNoPwd, LocalAdmins | Format-Table -AutoSize -Wrap
    Write-Host 'Expect: Spooler Stopped/Disabled; SshAllow and SshNoPwd True.'
    Write-Host 'Next: .\tier2.ps1'
}
