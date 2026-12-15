<#
tier2.ps1 -- Tier 2 fixes (ws01, ws02) for ad.shellcore.net (audit of 2026-12-14)

Run on dc01 in an elevated Windows PowerShell, after tier0.ps1. It asks for
SHELLCORE\adm-t2-sadmin and works over WinRM (C-WS-WinRM allows SERVERS, so dc01 works,
runbook 4.12). Keep Deploy-SSHD.ps1 in the same folder.

  .\tier2.ps1 -DryRun
  .\tier2.ps1
  .\tier2.ps1 -DeleteLabuser        # delete labuser instead of only disabling it

Per workstation:
  - SSH baseline: AllowGroups + no password logons                  [finding 3]
  - labuser (not in the runbook): out of Administrators, disabled   [finding 7]
  - labadmin: "password required" flag set (LAPS still rotates it)  [finding 7]
The Print Spooler stays on: workstations print.
Safe to rerun.
#>
[CmdletBinding()]
param([switch]$DryRun, [switch]$DeleteLabuser)
$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory

$base = 'DC=ad,DC=shellcore,DC=net'
$tag  = if ($DryRun) { 'DRY RUN' } else { 'LIVE' }
$deploy = [scriptblock]::Create((Get-Content -Raw -Path (Join-Path $PSScriptRoot 'Deploy-SSHD.ps1')))
$hosts = @(Get-ADComputer -Filter 'OperatingSystem -like "*Windows*"' -SearchBase "OU=Workstations,OU=Corp,$base" |
           ForEach-Object Name)
Write-Host "tier2.ps1  mode=$tag  targets: $($hosts -join ', ')"
$cred = Get-Credential -UserName 'SHELLCORE\adm-t2-sadmin' -Message 'Tier 2 (workstations)'

$hostBlock = {
    param([bool]$DryRun, [bool]$DeleteLabuser)
    $n = $env:COMPUTERNAME
    function Act([string]$what, [scriptblock]$do) {
        if ($DryRun) { '{0,-6} WOULD  {1}' -f $n, $what } else { & $do | Out-Null; '{0,-6} DONE   {1}' -f $n, $what }
    }
    # labuser: not created by the runbook; an extra local admin with no password requirement
    $lu = Get-LocalUser -Name 'labuser' -ErrorAction SilentlyContinue
    if ($lu) {
        if (Get-LocalGroupMember -SID 'S-1-5-32-544' | Where-Object Name -like '*\labuser') {
            Act 'remove labuser from local Administrators' { Remove-LocalGroupMember -SID 'S-1-5-32-544' -Member 'labuser' }
        }
        if ($DeleteLabuser) { Act 'delete local account labuser' { Remove-LocalUser -Name 'labuser' } }
        elseif ($lu.Enabled) { Act 'disable local account labuser' { Disable-LocalUser -Name 'labuser' } }
        else { '{0,-6} OK     labuser disabled' -f $n }
    } else { '{0,-6} OK     no labuser account' -f $n }
    # labadmin: the LAPS-managed admin from runbook 2.2; only the flag changes
    $la = Get-LocalUser -Name 'labadmin' -ErrorAction SilentlyContinue
    if ($la -and -not $la.PasswordRequired) {
        Act 'labadmin: set "password required" (net user labadmin /passwordreq:yes)' {
            net user labadmin /passwordreq:yes
            if ($LASTEXITCODE -ne 0) { throw 'net user labadmin /passwordreq:yes failed' }
        }
    } elseif ($la) { '{0,-6} OK     labadmin requires a password' -f $n }
}

foreach ($h in $hosts) {
    Write-Host "`n=== $h ===" -ForegroundColor White
    try {
        Invoke-Command -ComputerName $h -Credential $cred -ScriptBlock $hostBlock -ArgumentList ([bool]$DryRun), ([bool]$DeleteLabuser) -ErrorAction Stop
        Invoke-Command -ComputerName $h -Credential $cred -ScriptBlock $deploy    -ArgumentList ([bool]$DryRun) -ErrorAction Stop
    } catch { Write-Host "WARN   $h : $($_.Exception.Message)" -ForegroundColor Yellow }
}

if (-not $DryRun) {
    Write-Host "`n=== Verification ===" -ForegroundColor White
    Invoke-Command -ComputerName $hosts -Credential $cred -ErrorAction SilentlyContinue -ScriptBlock {
        [pscustomobject]@{
            SshAllow    = [bool](Select-String -Path "$env:ProgramData\ssh\sshd_config" -Pattern '^\s*AllowGroups\s' -Quiet)
            SshNoPwd    = [bool](Select-String -Path "$env:ProgramData\ssh\sshd_config" -Pattern '^\s*PasswordAuthentication\s+no' -Quiet)
            LocalAdmins = (Get-LocalGroupMember -SID 'S-1-5-32-544' | ForEach-Object Name) -join ', '
            Enabled     = (Get-LocalUser | Where-Object Enabled | ForEach-Object { '{0}(pwreq={1})' -f $_.Name, $_.PasswordRequired }) -join ', '
        }
    } | Select-Object PSComputerName, SshAllow, SshNoPwd, LocalAdmins, Enabled | Format-Table -AutoSize -Wrap
    Write-Host 'Expect: SshAllow and SshNoPwd True; no labuser in LocalAdmins; labadmin(pwreq=True).'
    Write-Host 'Then confirm from audit01 that svc-audit still gets in:  sudo -iu audit ssh -o BatchMode=yes ws01 hostname'
}
