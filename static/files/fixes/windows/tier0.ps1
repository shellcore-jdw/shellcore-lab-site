<#
tier0.ps1 -- Tier 0 fixes for ad.shellcore.net (audit of 2026-12-14)

Run on dc01 in an elevated Windows PowerShell, signed in as SHELLCORE\adm-t0-sadmin.
Keep Deploy-SSHD.ps1 in the same folder (for example C:\Lab\fixes).

  .\tier0.ps1 -DryRun                  # Stage Directory: show every change, make none
  .\tier0.ps1                          # Stage Directory: AD objects and GPOs
  # reboot ca01 so it leaves the Tier 1 GPOs (corsair: sudo virsh reboot ca01), wait ~3 min
  .\tier0.ps1 -Stage Hosts -DryRun
  .\tier0.ps1 -Stage Hosts             # dc01, dc02 and ca01 themselves

Every line it prints starts with DONE (changed), WOULD (dry run), OK (already right),
SKIP or WARN. Safe to rerun: it only changes what differs.

Stage Directory
  1. OU=Servers,OU=Tier0,OU=Admin, and GPOs linked there before ca01 moves in     [finding 1]
       C-T0-Servers-Baseline  deny Tier 1 + Tier 2 all logon types; Spooler disabled
       C-T0-LAPS              LAPS for the built-in Administrator, Domain Admins decrypt
       + the Corp GPOs ca01 must keep: SMB signing, LLMNR, audit baseline, autoenroll, SSH
  2. Move CA01 into it                                                              [finding 1]
  3. C-Sec-DC-Baseline on Domain Controllers (link order 1)                         [findings 5, 9]
       deny Tier 1 + Tier 2 interactive/RDP/batch/service logon on DCs
       LDAP signing required + channel binding Always (skipped if unsigned binds seen)
       SMB client signing required; Spooler disabled
  4. C-Srv-LAPS and C-Srv-Hardening on OU=Servers,OU=Corp                           [findings 5, 6]
  5. ms-DS-MachineAccountQuota = 0                                                  [finding 5]
  6. Protected Users += adm-t1-sadmin, adm-t2-sadmin; Administrator not delegable   [finding 9]
  7. Pre-Windows 2000 Compatible Access: Domain Computers in, Authenticated Users out [finding 12]
  8. C-Audit-Baseline: seven more audit subcategories                               [finding 10]
  9. C-OpenSSH-Server: hardened Deploy-SSHD.ps1 in SYSVOL                           [finding 3]

Stage Hosts (dc01, dc02, ca01)
  gpupdate; stop and disable Spooler; SSH baseline; on ca01 remove GG-Tier1-Admins from
  local Administrators and process LAPS; then print a verification table.

Deliberately NOT changed (planted by the runbook, or the runbook depends on them):
  svc-sql, GG-Sales-Users in DL-Share-Finance-RO, Administrator's Enterprise/Schema Admins
  membership (runbook 4.10 and 5.1 use it), the Default Domain Policy password settings.
#>
[CmdletBinding()]
param(
    [ValidateSet('Directory', 'Hosts')][string]$Stage = 'Directory',
    [switch]$DryRun,
    [switch]$ForceLdapSigning
)
$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory, GroupPolicy

$domain = 'ad.shellcore.net'
$base   = 'DC=ad,DC=shellcore,DC=net'
$pdc    = (Get-ADDomain).PDCEmulator
$dcOU   = "OU=Domain Controllers,$base"
$srvOU  = "OU=Servers,OU=Corp,$base"
$t0OU   = "OU=Servers,OU=Tier0,OU=Admin,$base"
$secCse = '[{827D319E-6EAC-11D2-A4EA-00C04F79F83A}{803E14A0-B4FB-11D0-A0D0-00A0C90F574B}]'
$lapsKey = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\LAPS'
$tag = if ($DryRun) { 'DRY RUN' } else { 'LIVE' }

function Done([string]$m) { Write-Host "DONE   $m" -ForegroundColor Green }
function Ok([string]$m)   { Write-Host "OK     $m" -ForegroundColor DarkGray }
function Warn([string]$m) { Write-Host "WARN   $m" -ForegroundColor Yellow }
function Skip([string]$m) { Write-Host "SKIP   $m" -ForegroundColor Yellow }
function Change([string]$what, [scriptblock]$do) {
    if ($DryRun) { Write-Host "WOULD  $what" -ForegroundColor Cyan } else { & $do | Out-Null; Done $what }
}
function Section([string]$m) { Write-Host "`n=== $m ===" -ForegroundColor White }

# --- who is running this --------------------------------------------------------------
$me = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]$me).IsInRole('Administrators')) {
    throw 'Run this from an elevated PowerShell.'
}
$daSid = (Get-ADGroup 'Domain Admins').SID
if (-not ($me.Groups | Where-Object { $_ -eq $daSid })) {
    throw "Run this as a Domain Admin (SHELLCORE\adm-t0-sadmin). Current user: $($me.Name)"
}
Write-Host "tier0.ps1  stage=$Stage  mode=$tag  user=$($me.Name)  PDC=$pdc"

# --- GPO helpers ----------------------------------------------------------------------
function Get-GpoPath($gpo) { "\\$pdc\SYSVOL\$domain\Policies\{$($gpo.Id)}" }

function Ensure-Gpo([string]$Name) {
    $g = Get-GPO -Name $Name -ErrorAction SilentlyContinue
    if ($g) { Ok "GPO $Name exists"; return $g }
    Change "create GPO $Name" { New-GPO -Name $Name }
    return (Get-GPO -Name $Name -ErrorAction SilentlyContinue)
}

function Step-GpoMachineVersion($gpo) {
    $gpc = "CN={$($gpo.Id)},CN=Policies,CN=System,$base"
    $v   = [int](Get-ADObject $gpc -Server $pdc -Properties versionNumber).versionNumber
    $nv  = (($v -shr 16) -shl 16) + (($v -band 0xFFFF) + 1)
    Set-ADObject $gpc -Server $pdc -Replace @{ versionNumber = $nv }
    $ini = Join-Path (Get-GpoPath $gpo) 'GPT.INI'
    $txt = Get-Content -Path $ini
    if ($txt -match '^Version=') { $txt = $txt -replace '^Version=\d+', "Version=$nv" }
    else { $txt += "Version=$nv" }
    Set-Content -Path $ini -Value $txt -Encoding ascii
}

function Add-GpoCse($gpo, [string]$pair) {
    $gpc = "CN={$($gpo.Id)},CN=Policies,CN=System,$base"
    $cur = [string](Get-ADObject $gpc -Server $pdc -Properties gPCMachineExtensionNames).gPCMachineExtensionNames
    $items = @([regex]::Matches($cur, '\[[^\]]+\]') | ForEach-Object { $_.Value })
    if ($items -contains $pair) { return }
    $new = (@($items + $pair) | Sort-Object) -join ''
    Set-ADObject $gpc -Server $pdc -Replace @{ gPCMachineExtensionNames = $new }
}

function Set-GpoSecurityTemplate([string]$Name, [string[]]$Body) {
    $gpo = Ensure-Gpo $Name
    $want = (@('[Unicode]', 'Unicode=yes', '[Version]', 'signature="$CHICAGO$"', 'Revision=1') + $Body) -join "`r`n"
    if (-not $gpo) { Write-Host ("WOULD  write $Name security template:`n         " + ($Body -join "`n         ")) -ForegroundColor Cyan; return }
    $dir  = Join-Path (Get-GpoPath $gpo) 'Machine\Microsoft\Windows NT\SecEdit'
    $file = Join-Path $dir 'GptTmpl.inf'
    $have = if (Test-Path $file) { [IO.File]::ReadAllText($file).Trim() } else { '' }
    if ($have -eq $want.Trim()) { Ok "$Name security template already current"; return }
    if ($DryRun) { Write-Host ("WOULD  write $Name security template:`n         " + ($Body -join "`n         ")) -ForegroundColor Cyan; return }
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    [IO.File]::WriteAllText($file, $want + "`r`n", [Text.Encoding]::Unicode)
    Add-GpoCse $gpo $secCse
    Step-GpoMachineVersion $gpo
    Done "write $Name security template"
}

function Ensure-Link([string]$Name, [string]$Target, [int]$Order = 0) {
    $ouExists = [bool](Get-ADObject -Filter "DistinguishedName -eq '$Target'" -Server $pdc)
    $gpo = Get-GPO -Name $Name -ErrorAction SilentlyContinue
    if (-not $ouExists -or -not $gpo) { Change "link $Name -> $Target$(if ($Order) { " (order $Order)" })" { New-GPLink -Name $Name -Target $Target -LinkEnabled Yes }; return }
    $link = (Get-GPInheritance -Target $Target).GpoLinks | Where-Object DisplayName -eq $Name
    if (-not $link) {
        Change "link $Name -> $Target$(if ($Order) { " (order $Order)" })" {
            if ($Order) { New-GPLink -Name $Name -Target $Target -LinkEnabled Yes -Order $Order }
            else        { New-GPLink -Name $Name -Target $Target -LinkEnabled Yes }
        }
    } elseif ($Order -and $link.Order -ne $Order) {
        Change "move link $Name on $Target to order $Order" { Set-GPLink -Name $Name -Target $Target -Order $Order }
    } else { Ok "$Name linked to $Target" }
}

function Ensure-RegValue([string]$Gpo, [string]$Name, [string]$Type, $Value) {
    $cur = $null
    try { $cur = Get-GPRegistryValue -Name $Gpo -Key $lapsKey -ValueName $Name -ErrorAction Stop } catch { }
    if ($cur -and "$($cur.Value)" -eq "$Value") { Ok "$Gpo $Name = $Value"; return }
    Change "$Gpo $Name = $Value" { Set-GPRegistryValue -Name $Gpo -Key $lapsKey -ValueName $Name -Type $Type -Value $Value }
}

function Set-LapsGpo([string]$Name, [string]$Principal) {
    Ensure-Gpo $Name | Out-Null
    Ensure-RegValue $Name 'BackupDirectory' 'DWord' 2                  # Active Directory
    Ensure-RegValue $Name 'PasswordLength' 'DWord' 20
    Ensure-RegValue $Name 'PasswordAgeDays' 'DWord' 30
    Ensure-RegValue $Name 'ADPasswordEncryptionPrincipal' 'String' $Principal
    # No AdministratorAccountName: LAPS then manages the built-in Administrator (RID 500),
    # which is the enabled, unmanaged account on ca01, fs01 and sql01.
}

# =======================================================================================
if ($Stage -eq 'Directory') {
# =======================================================================================
    $sid1 = (Get-ADGroup 'GG-Tier1-Admins').SID.Value
    $sid2 = (Get-ADGroup 'GG-Tier2-Admins').SID.Value
    $deny = "*$sid1,*$sid2"

    Section '1. Tier 0 server OU and its GPOs (finding 1)'
    if (Get-ADObject -Filter "DistinguishedName -eq '$t0OU'" -Server $pdc) { Ok "OU $t0OU exists" }
    else { Change "create OU $t0OU" { New-ADOrganizationalUnit -Name 'Servers' -Path "OU=Tier0,OU=Admin,$base" -ProtectedFromAccidentalDeletion $true -Server $pdc } }

    Set-GpoSecurityTemplate 'C-T0-Servers-Baseline' @(
        '[Privilege Rights]',
        "SeDenyInteractiveLogonRight = $deny",
        "SeDenyRemoteInteractiveLogonRight = $deny",
        "SeDenyNetworkLogonRight = $deny",
        "SeDenyBatchLogonRight = $deny",
        "SeDenyServiceLogonRight = $deny",
        '[Service General Setting]',
        '"Spooler",4,""'
    )
    Set-LapsGpo 'C-T0-LAPS' 'SHELLCORE\Domain Admins'
    foreach ($g in 'C-T0-Servers-Baseline', 'C-T0-LAPS', 'C-Sec-SMBSigning', 'C-Sec-DisableLLMNR',
                   'C-Audit-Baseline', 'C-PKI-Autoenroll', 'C-OpenSSH-Server') {
        Ensure-Link $g $t0OU
    }
    if (Get-ADObject -Filter "DistinguishedName -eq '$t0OU'" -Server $pdc) {
        Change "LAPS self-permission on $t0OU" { Set-LapsADComputerSelfPermission -Identity $t0OU }
    } else { Change "LAPS self-permission on $t0OU" { } }

    Section '2. Move CA01 into the Tier 0 server OU (finding 1)'
    $ca = Get-ADComputer CA01 -Server $pdc
    if ($ca.DistinguishedName -like "*,$t0OU") { Ok "CA01 already in $t0OU" }
    else { Change "move CA01 from $($ca.DistinguishedName.Substring(5)) to $t0OU" { Move-ADObject -Identity $ca.DistinguishedName -TargetPath $t0OU -Server $pdc } }

    Section '3. Domain controller baseline (findings 5, 9)'
    $ldapOk = $true
    foreach ($dc in (Get-ADDomainController -Filter *).HostName) {
        try {
            $n = Invoke-Command -ComputerName $dc -ScriptBlock {
                @(Get-WinEvent -FilterHashtable @{ LogName = 'Directory Service'; Id = 2887; StartTime = (Get-Date).AddDays(-7) } -ErrorAction SilentlyContinue).Count }
            if ($n -gt 0) { Warn "$dc logged event 2887 $n time(s) in 7 days: some client binds to LDAP without signing"; $ldapOk = $false }
            else { Ok "$dc reports no unsigned LDAP binds (event 2887) in the last 7 days" }
        } catch { Warn "$dc event check failed: $($_.Exception.Message)"; $ldapOk = $false }
    }
    $body = @(
        '[Privilege Rights]',
        "SeDenyInteractiveLogonRight = $deny",
        "SeDenyRemoteInteractiveLogonRight = $deny",
        "SeDenyBatchLogonRight = $deny",
        "SeDenyServiceLogonRight = $deny",
        '[Registry Values]',
        'MACHINE\System\CurrentControlSet\Services\LanmanWorkstation\Parameters\RequireSecuritySignature=4,1'
    )
    if ($ldapOk -or $ForceLdapSigning) {
        $body += 'MACHINE\System\CurrentControlSet\Services\NTDS\Parameters\LDAPServerIntegrity=4,2'
        $body += 'MACHINE\System\CurrentControlSet\Services\NTDS\Parameters\LdapEnforceChannelBinding=4,2'
    } else {
        Skip 'LDAP signing and channel binding left as they are, because unsigned binds were seen.'
        Skip '  Find the clients: on each DC set HKLM\SYSTEM\CurrentControlSet\Services\NTDS\Diagnostics'
        Skip '  "16 LDAP Interface Events" = 2, wait, read event 2889 (it names the client IP), fix them,'
        Skip '  then rerun, or rerun with -ForceLdapSigning.'
    }
    $body += '[Service General Setting]', '"Spooler",4,""'
    Set-GpoSecurityTemplate 'C-Sec-DC-Baseline' $body
    # Network logon is deliberately not denied on DCs: every account needs it for SYSVOL and
    # Group Policy. Interactive, RDP, batch and service logon are.
    Ensure-Link 'C-Sec-DC-Baseline' $dcOU 1

    Section '4. Member-server LAPS and Spooler (findings 5, 6)'
    Set-LapsGpo 'C-Srv-LAPS' 'SHELLCORE\GG-Tier1-Admins'
    Ensure-Link 'C-Srv-LAPS' $srvOU
    Change "LAPS self-permission on $srvOU"  { Set-LapsADComputerSelfPermission -Identity $srvOU }
    Change "LAPS read permission on $srvOU for GG-Tier1-Admins" { Set-LapsADReadPasswordPermission -Identity $srvOU -AllowedPrincipals 'SHELLCORE\GG-Tier1-Admins' }
    Set-GpoSecurityTemplate 'C-Srv-Hardening' @('[Service General Setting]', '"Spooler",4,""')
    Ensure-Link 'C-Srv-Hardening' $srvOU

    Section '5. Computer-account quota (finding 5)'
    $maq = (Get-ADObject $base -Server $pdc -Properties 'ms-DS-MachineAccountQuota').'ms-DS-MachineAccountQuota'
    if ($maq -eq 0) { Ok 'ms-DS-MachineAccountQuota = 0' }
    else { Change "ms-DS-MachineAccountQuota $maq -> 0 (runbook joins use SHELLCORE\Administrator, unaffected)" { Set-ADObject $base -Server $pdc -Replace @{ 'ms-DS-MachineAccountQuota' = 0 } } }

    Section '6. Privileged account protection (finding 9)'
    $pu = @(Get-ADGroupMember 'Protected Users' -Server $pdc | ForEach-Object SamAccountName)
    foreach ($u in 'adm-t1-sadmin', 'adm-t2-sadmin') {
        if ($pu -contains $u) { Ok "$u in Protected Users" }
        else { Change "add $u to Protected Users (Kerberos only from now on: use host names, not IPs)" { Add-ADGroupMember 'Protected Users' -Members $u -Server $pdc } }
    }
    $adm = Get-ADUser Administrator -Server $pdc -Properties AccountNotDelegated
    if ($adm.AccountNotDelegated) { Ok 'Administrator is not delegable' }
    else { Change 'Administrator: account is sensitive and cannot be delegated' { Set-ADUser Administrator -AccountNotDelegated $true -Server $pdc } }

    Section '7. Pre-Windows 2000 Compatible Access (finding 12)'
    $pw2k = Get-ADGroup -Identity 'S-1-5-32-554' -Server $pdc -Properties member
    $au   = "CN=S-1-5-11,CN=ForeignSecurityPrincipals,$base"
    # Domain Computers goes in first. Member hosts need this read access for S4U logons (for
    # example Windows OpenSSH key logons for svc-audit, which has no UPN). Without it they fail
    # with KDC 0x6 once the service restarts (seen 2026-12-14 on fs01, sql01, ws01, ws02).
    # User accounts still lose the access, which is the point of finding 12. AD CS adds CA01$ itself.
    $dcomp = (Get-ADGroup 'Domain Computers' -Server $pdc).DistinguishedName
    if ($pw2k.member -contains $dcomp) { Ok 'Domain Computers in Pre-Windows 2000 Compatible Access' }
    else { Change 'add Domain Computers to Pre-Windows 2000 Compatible Access (keeps S4U working on members)' { Set-ADGroup $pw2k -Add @{ member = $dcomp } -Server $pdc } }
    if ($pw2k.member -contains $au) { Change 'remove Authenticated Users from Pre-Windows 2000 Compatible Access' { Set-ADGroup $pw2k -Remove @{ member = $au } -Server $pdc } }
    else { Ok 'Authenticated Users not in Pre-Windows 2000 Compatible Access' }
    # svc-audit read user objects through that same group. Without it, userAccountControl, SPNs,
    # pwdLastSet and adminCount come back empty for every non-protected user (seen 2026-12-14).
    # So give the audit group read on user objects explicitly.
    $userClass = [guid]'bf967aba-0de6-11d0-a285-00aa003049e2'
    $auditSid  = (Get-ADGroup 'GG-Audit' -Server $pdc).SID
    foreach ($c in "OU=Corp,$base", "OU=Admin,$base", "CN=Users,$base") {
        $has = (Get-Acl "AD:$c").Access | Where-Object {
            $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]) -eq $auditSid -and
            $_.ActiveDirectoryRights -match 'GenericRead' -and $_.InheritedObjectType -eq $userClass -and
            $_.AccessControlType -eq 'Allow' }
        if ($has) { Ok "GG-Audit can read user objects under $c" }
        else { Change "GG-Audit: read all properties on user objects under $c" { dsacls $c /I:S /G 'SHELLCORE\GG-Audit:GR;;user' } }
    }

    Section '8. C-Audit-Baseline additions (finding 10)'
    $guid = @{}
    foreach ($l in (auditpol /list /subcategory:* /v)) {
        if ($l -match '^\s+(.+?)\s+(\{[0-9A-Fa-f-]{36}\})\s*$') { $guid[$Matches[1].Trim()] = $Matches[2].ToLower() }
    }
    $add = @(
        @('Computer Account Management',     'Success and Failure', 3),
        @('Other Account Management Events', 'Success and Failure', 3),
        @('Audit Policy Change',             'Success and Failure', 3),
        @('Authentication Policy Change',    'Success',             1),
        @('Sensitive Privilege Use',         'Success and Failure', 3),
        @('Special Logon',                   'Success',             1),
        @('Detailed File Share',             'Failure',             2)
    )
    $ab  = Get-GPO -Name 'C-Audit-Baseline'
    $csv = Join-Path (Get-GpoPath $ab) 'Machine\Microsoft\Windows NT\Audit\audit.csv'
    $rows = @(Get-Content -Path $csv)
    $new  = @()
    foreach ($a in $add) {
        $g = $guid[$a[0]]
        if (-not $g) { Warn "no GUID for '$($a[0])' in auditpol output; skipped"; continue }
        if ($rows -match [regex]::Escape($g)) { Ok "C-Audit-Baseline already audits $($a[0])"; continue }
        $new += ",System,Audit $($a[0]),$g,$($a[1]),,$($a[2])"
    }
    if ($new.Count) {
        Change ("C-Audit-Baseline: add " + (($new | ForEach-Object { ($_ -split ',')[2] }) -join ', ')) {
            Set-Content -Path $csv -Value ($rows + $new) -Encoding ascii
            Step-GpoMachineVersion $ab
        }
    }

    Section '9. C-OpenSSH-Server startup script (finding 3)'
    $src = Join-Path $PSScriptRoot 'Deploy-SSHD.ps1'
    $ssh = Get-GPO -Name 'C-OpenSSH-Server'
    $dst = Join-Path (Get-GpoPath $ssh) 'Machine\Scripts\Startup\Deploy-SSHD.ps1'
    if ((Get-FileHash $src).Hash -eq (Get-FileHash $dst).Hash) { Ok 'SYSVOL Deploy-SSHD.ps1 is the hardened version' }
    else { Change "replace $dst with the hardened Deploy-SSHD.ps1 (old copy kept as .orig)" {
        if (-not (Test-Path "$dst.orig")) { Copy-Item $dst "$dst.orig" }
        Copy-Item $src $dst -Force } }

    Write-Host "`nNext:" -ForegroundColor White
    Write-Host '  1. Let SYSVOL replicate to dc02 (a minute; check: repadmin /replsummary).'
    Write-Host '  2. Reboot ca01 so it drops the Tier 1 GPOs and picks up the Tier 0 ones:'
    Write-Host '       corsair: sudo virsh reboot ca01      (graceful; never virsh destroy ca01)'
    Write-Host '  3. .\tier0.ps1 -Stage Hosts -DryRun, then .\tier0.ps1 -Stage Hosts'
}

# =======================================================================================
if ($Stage -eq 'Hosts') {
# =======================================================================================
    $deploy = [scriptblock]::Create((Get-Content -Raw -Path (Join-Path $PSScriptRoot 'Deploy-SSHD.ps1')))
    $hostBlock = {
        param([bool]$DryRun, [string]$RemoveAdmin)
        $n = $env:COMPUTERNAME
        function Act([string]$what, [scriptblock]$do) {
            if ($DryRun) { '{0,-6} WOULD  {1}' -f $n, $what } else { & $do | Out-Null; '{0,-6} DONE   {1}' -f $n, $what }
        }
        Act 'gpupdate /target:computer /force' { gpupdate /target:computer /force }
        $sp = Get-Service -Name Spooler -ErrorAction SilentlyContinue
        if ($sp -and ($sp.Status -ne 'Stopped' -or $sp.StartType -ne 'Disabled')) {
            Act 'stop and disable Print Spooler' { Stop-Service -Name Spooler -Force; Set-Service -Name Spooler -StartupType Disabled }
        } else { '{0,-6} OK     Spooler stopped and disabled' -f $n }
        if ($RemoveAdmin) {
            if (Get-LocalGroupMember -SID 'S-1-5-32-544' | Where-Object Name -eq $RemoveAdmin) {
                Act "remove $RemoveAdmin from local Administrators" { Remove-LocalGroupMember -SID 'S-1-5-32-544' -Member $RemoveAdmin }
            } else { '{0,-6} OK     {1} not in local Administrators' -f $n, $RemoveAdmin }
            Act 'process LAPS policy now' { Invoke-LapsPolicyProcessing }
        }
    }
    $verify = {
        $p = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\NTDS\Parameters' -ErrorAction SilentlyContinue
        $admins = try { (Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object Name) -join ', ' } catch { '(DC: domain groups)' }
        [pscustomobject]@{
            Spooler      = '{0}/{1}' -f (Get-Service Spooler).Status, (Get-Service Spooler).StartType
            LdapSigning  = if ($p) { $p.LDAPServerIntegrity } else { '-' }
            ChannelBind  = if ($p) { $p.LdapEnforceChannelBinding } else { '-' }
            SshAllow     = [bool](Select-String -Path "$env:ProgramData\ssh\sshd_config" -Pattern '^\s*AllowGroups\s' -Quiet)
            SshNoPwd     = [bool](Select-String -Path "$env:ProgramData\ssh\sshd_config" -Pattern '^\s*PasswordAuthentication\s+no' -Quiet)
            LocalAdmins  = $admins
        }
    }
    $targets = @(
        @{ Name = 'dc01'; Remove = '' },
        @{ Name = 'dc02'; Remove = '' },
        @{ Name = 'ca01'; Remove = 'SHELLCORE\GG-Tier1-Admins' }
    )
    # The computer this runs on (dc01) is handled in-process, not through WinRM loopback:
    # adm-t0-sadmin is in Protected Users, and a WinRM connection to the local machine fails
    # with "Access is denied" before reaching the KDC (seen 2026-12-14, WinRM event 142, error 5).
    $local = $env:COMPUTERNAME
    foreach ($t in $targets) {
        Section $t.Name
        try {
            if ($t.Name -eq $local) {
                & $hostBlock ([bool]$DryRun) $t.Remove
                & $deploy ([bool]$DryRun)
            } else {
                Invoke-Command -ComputerName $t.Name -ScriptBlock $hostBlock -ArgumentList ([bool]$DryRun), $t.Remove -ErrorAction Stop
                Invoke-Command -ComputerName $t.Name -ScriptBlock $deploy -ArgumentList ([bool]$DryRun) -ErrorAction Stop
            }
        } catch {
            if ($t.Name -eq 'ca01' -and $_.Exception.Message -match 'Access is denied|logon type') {
                Warn 'ca01 still refuses Tier 0: it has not applied the new OU''s GPOs yet.'
                Warn 'Reboot it (corsair: sudo virsh reboot ca01), wait ~3 minutes, and rerun -Stage Hosts.'
            } else { Warn "$($t.Name): $($_.Exception.Message)" }
        }
    }
    if (-not $DryRun) {
        Section 'Verification'
        $remote = @('dc01', 'dc02', 'ca01') | Where-Object { $_ -ne $local }
        @(
            (& $verify | Add-Member -NotePropertyName PSComputerName -NotePropertyValue $local -PassThru)
            Invoke-Command -ComputerName $remote -ScriptBlock $verify -ErrorAction SilentlyContinue
        ) | Select-Object PSComputerName, Spooler, LdapSigning, ChannelBind, SshAllow, SshNoPwd, LocalAdmins |
            Format-Table -AutoSize -Wrap
        Write-Host 'Expect: Spooler Stopped/Disabled; on DCs LdapSigning 2 and ChannelBind 2 (unless skipped);'
        Write-Host '        SshAllow and SshNoPwd True; ca01 LocalAdmins without GG-Tier1-Admins.'
        $sec = Invoke-Command -ComputerName ca01 -ScriptBlock { certutil -getreg CA\Security } -ErrorAction SilentlyContinue
        if ($sec) { Write-Host "`nca01 CA role ACL (CA Administrator now means DA/EA/local admins only):"; $sec | Select-String 'Allow' | ForEach-Object { "  $_" } }
        Write-Host "`nNext: .\tier1.ps1 (it asks for adm-t1-sadmin), then .\tier2.ps1 (asks for adm-t2-sadmin)."
    }
}
