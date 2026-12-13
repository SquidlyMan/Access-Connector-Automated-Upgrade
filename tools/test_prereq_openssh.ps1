# Offline tests of Prerequisites/Install-OpenSSHServer.ps1: its key, -AllowFrom, sshd_config,
# firewall and default-shell steps, run as functions against stand-ins for the Windows-only
# commands (firewall cmdlets, ACLs, the registry, sshd -t), with real files in a temporary
# folder. The script's functions and script-level variables are loaded from its text (everything
# before its main block), so its main block never runs. The public keys are made up from a
# seeded random number generator, so every run sees the same keys. No server, domain controller
# or share is contacted, and nothing outside the temporary folder is written.
#   pwsh -NoLogo -NoProfile -File tools/test_prereq_openssh.ps1
# Prints PASS <name> / FAIL <name>: <why> per case, then ALL TESTS PASSED or TESTS FAILED (exit 0/1).
$repo = if ($env:FLEET_REPO) { $env:FLEET_REPO } else { Split-Path -Parent $PSScriptRoot }
$Script = Join-Path $repo 'Prerequisites/Install-OpenSSHServer.ps1'
if (-not (Test-Path -LiteralPath $Script -PathType Leaf)) { "FAIL load: $Script not found"; 'TESTS FAILED'; exit 1 }
$work = Join-Path ([IO.Path]::GetTempPath()) ('acu-test-openssh-' + $PID)
$null = New-Item -ItemType Directory -Force -Path $work

# ---- the functions and script-level variables of the script (everything before its main block)
$text = [System.IO.File]::ReadAllText($Script)
$start = $text.IndexOf("`$ErrorActionPreference = 'Stop'")
$end = $text.IndexOf('# ====================================================================== main')
if ($start -lt 0 -or $end -le $start) { "FAIL load: the main block of $Script was not found"; 'TESTS FAILED'; exit 1 }
$body = $text.Substring($start, $end - $start)
$body = $body -replace '\$script:Cmdlet\s+=\s+\$PSCmdlet', '$script:Cmdlet = $null'
$body = $body -replace "\`$ErrorActionPreference = 'Stop'", "`$ErrorActionPreference = 'Stop'; `$PublicKey = @(); `$AllowFrom = @(); `$PublicKeyFile = @()"
. ([scriptblock]::Create($body))

# ---- made-up public keys (random ed25519 data, seeded) and a made-up private-key text
$script:Rng = New-Object System.Random 20261123
function New-TestKey { param([string]$Comment = 'test@example')
    $name = [System.Text.Encoding]::ASCII.GetBytes('ssh-ed25519')
    $pk = New-Object byte[] 32; $script:Rng.NextBytes($pk)
    $ms = New-Object System.IO.MemoryStream
    foreach ($f in @($name, $pk)) { $len = [BitConverter]::GetBytes([int]$f.Length); [Array]::Reverse($len); $ms.Write($len, 0, 4); $ms.Write($f, 0, $f.Length) }
    $line = 'ssh-ed25519 ' + [Convert]::ToBase64String($ms.ToArray())
    if ($Comment) { $line += ' ' + $Comment }
    return $line }
function New-FakePrivateKey {
    $b = New-Object byte[] 300; $script:Rng.NextBytes($b)
    $s = [Convert]::ToBase64String($b)
    $lines = @('-----BEGIN OPENSSH PRIVATE KEY-----')
    for ($i = 0; $i -lt $s.Length; $i += 70) { $lines += $s.Substring($i, [Math]::Min(70, $s.Length - $i)) }
    $lines += '-----END OPENSSH PRIVATE KEY-----'
    return $lines }
# ---- stand-ins for the Windows-only commands. A test sets $global:FW (rules) etc.
function Get-AclProblem { param($Path) return $null }
function Set-AdminOnlyAcl { param($Path) return $null }
function Initialize-SshFolder { }
# Start-SshService checks the folder, read only, before sshd's startup type is changed; the real
# Assert-SshFolder is put back for the folder cases below
Set-Item -Path function:Assert-SshFolderReal -Value ${function:Assert-SshFolder}
function Assert-SshFolder { param($Stage, $Done) }
function Confirm-Change { param($Target, $Action) if ($global:Decline -and $Action -like $global:Decline) { return $false }; if ($script:IsWhatIf) { return $false }; return $true }
# firewall: $global:FW = @{ name = @{ Name; DisplayName; Enabled; Direction; Action; RA; Protocol; Port; Program; Service; Package; Active } }
function Get-NetFirewallRule { [CmdletBinding()] param($Name, $PolicyStore, [Parameter(ValueFromPipeline)]$InputObject)
  process {
    if ($InputObject) { $r = $global:FW[$InputObject.InstanceID]; if ($r -and ($PolicyStore -ne 'ActiveStore' -or $r.Active)) { return (New-RuleObj $r) }; return }
    $out = @($global:FW.Values | Where-Object { $_.Name -like $Name })
    if ($PolicyStore -eq 'ActiveStore') { $out = @($out | Where-Object { $_.Active }); if (-not $out.Count) { throw "No MSFT_NetFirewallRule objects found with property 'InstanceID' equal to '$Name'." } }
    foreach ($r in $out) { New-RuleObj $r } } }
function New-RuleObj { param($r) [pscustomobject]@{ Name = $r.Name; InstanceID = $r.Name; DisplayName = $r.DisplayName; Enabled = $r.Enabled; Direction = $r.Direction; Action = $r.Action } }
function Get-NetFirewallProfile { [CmdletBinding()] param($PolicyStore) @($global:Profiles) }
function Get-NetFirewallAddressFilter { [CmdletBinding()] param([Parameter(ValueFromPipeline)]$InputObject) process { [pscustomobject]@{ RemoteAddress = $global:FW[$InputObject.Name].RA } } }
function Get-NetFirewallApplicationFilter { [CmdletBinding()] param([Parameter(ValueFromPipeline)]$InputObject) process { $r = $global:FW[$InputObject.Name]; [pscustomobject]@{ Program = $r.Program; Package = $r.Package } } }
function Get-NetFirewallServiceFilter { [CmdletBinding()] param([Parameter(ValueFromPipeline)]$InputObject) process { $r = $global:FW[$InputObject.Name]; [pscustomobject]@{ Service = $r.Service } } }
function Get-NetFirewallPortFilter { [CmdletBinding()] param([switch]$All, $PolicyStore)
  if ($global:PortFilterThrows) { throw 'The RPC server is unavailable.' }
  foreach ($r in @($global:FW.Values | Where-Object { $_.Active })) { [pscustomobject]@{ InstanceID = $r.Name; Protocol = $r.Protocol; LocalPort = $r.Port } } }
function Enable-NetFirewallRule { [CmdletBinding(SupportsShouldProcess = $true)] param($Name) if ($global:FailEnable) { throw 'Access is denied.' }; $global:FW[$Name].Enabled = 'True'; if (-not $global:GpoIgnoresLocal) { $global:FW[$Name].Active = $true }; $global:FwLog.Add("ENABLED $Name") }
function Set-NetFirewallRule { [CmdletBinding(SupportsShouldProcess = $true)] param($Name, $RemoteAddress) if ($global:FailSet) { throw 'The parameter is incorrect.' }; $global:FW[$Name].RA = @($RemoteAddress); $global:FwLog.Add("SCOPED $Name " + ($RemoteAddress -join ',')) }
function Disable-NetFirewallRule { [CmdletBinding(SupportsShouldProcess = $true)] param($Name) if ($global:FailDisable) { throw 'Access is denied.' }; $global:FW[$Name].Enabled = 'False'; $global:FW[$Name].Active = $false; $global:FwLog.Add("DISABLED $Name") }
function New-NetFirewallRule { [CmdletBinding(SupportsShouldProcess = $true)] param($Name, $DisplayName, $Enabled, $Direction, $Protocol, $LocalPort, $Action, $Profile, $RemoteAddress)
  $ra = @('Any'); if ($RemoteAddress) { $ra = @($RemoteAddress) }
  $global:FW[$Name] = [pscustomobject]@{ Name = $Name; DisplayName = $DisplayName; Enabled = $Enabled; Direction = 'Inbound'; Action = 'Allow'; RA = $ra; Protocol = 'TCP'; Port = '22'; Program = 'Any'; Service = 'Any'; Package = ''; Active = $true }
  $global:FwLog.Add("CREATED $Name from " + ($ra -join ',')) }
function New-FwRule { param($Name, $Enabled = 'True', $RA = @('Any'), $Protocol = 'TCP', $Port = '22', $Program = 'Any', $Service = 'Any', $Package = '', $Active = $true, $Direction = 'Inbound', $Action = 'Allow')
  [pscustomobject]@{ Name = $Name; DisplayName = "Rule $Name"; Enabled = $Enabled; Direction = $Direction; Action = $Action; RA = @($RA); Protocol = $Protocol; Port = $Port; Program = $Program; Service = $Service; Package = $Package; Active = $Active } }
function Reset-Run { $script:Problems.Clear(); $script:Warnings.Clear(); $global:FwLog = New-Object System.Collections.Generic.List[string]; $global:Decline = $null; $global:FailSet = $false; $global:FailEnable = $false; $global:FailDisable = $false; $global:PortFilterThrows = $false; $script:IsWhatIf = $false; $script:Pending = $false; $script:R.Firewall = '' }
$env:NO_COLOR = '1'; Initialize-UiStyle
$global:Pass = 0; $global:Fail = 0
function Check { param([string]$Name, [bool]$Ok, [string]$Detail = '') if ($Ok) { $global:Pass++; "PASS $Name" } else { $global:Fail++; "FAIL ${Name}: $Detail" } }
$dir = $work; $script:SshDir = $dir; $script:KeysFile = Join-Path $dir 'administrators_authorized_keys'
$script:ConfigFile = Join-Path $dir 'sshd_config'; $script:BannerFile = Join-Path $dir 'banner.txt'
$env:ProgramData = 'C:\ProgramData'; $env:SystemRoot = 'C:\Windows'
$script:SshdExe = 'C:\Windows\System32\OpenSSH\sshd.exe'
$k1 = New-TestKey 'one@example'; $k2 = New-TestKey 'two@example'; $k3 = New-TestKey ''; $k4 = New-TestKey 'four@example'
$b1 = ($k1 -split ' ')[1]
function Rec { param($l) $r = ConvertTo-KeyRecord $l; if ($r) { 'ok:' + $r.Options } else { 'no' } }

# ---- F1 option grammar and comment lines
Check 'commented key refused' ((Rec "# $k1 revoked") -eq 'no')
Check 'label in front refused' ((Rec "Here is my key: $k1") -eq 'no')
Check 'unknown option refused' ((Rec "no-such-option $k1") -eq 'no')
Check 'garbage word refused' ((Rec "garbage $k1") -eq 'no')
Check 'from= accepted' ((Rec "from=""10.0.0.0/24"" $k1") -eq 'ok:from="10.0.0.0/24"')
Check 'command with quoted space accepted' ((Rec "command=""echo hi there"" $k1") -eq 'ok:command="echo hi there"')
Check 'flag list accepted' ((Rec "no-pty,no-port-forwarding,no-X11-forwarding $k1") -eq 'ok:no-pty,no-port-forwarding,no-X11-forwarding')
Check 'restrict,pty accepted' ((Rec "restrict,pty $k1") -eq 'ok:restrict,pty')
Check 'upper case name accepted' ((Rec "NO-PTY $k1") -eq 'ok:NO-PTY')
Check 'no-restrict refused' ((Rec "no-restrict $k1") -eq 'no')
Check 'unquoted value refused' ((Rec "from=10.0.0.5 $k1") -eq 'no')
Check 'trailing comma refused' ((Rec "no-pty, $k1") -eq 'no')
Check 'escaped quote accepted' ((Rec "command=""echo \""a b\"""" $k1") -like 'ok:*')
Check 'open quote refused' ((Rec "from=""10.0.0.5 $k1") -eq 'no')
Check 'ptyx refused' ((Rec "ptyx $k1") -eq 'no')
Check 'plain key accepted' ((Rec $k1) -eq 'ok:')
Check 'tab separator accepted' ((Rec ($k1 -replace ' ', "`t")) -like 'ok:*')
Check 'NBSP separator refused as read' ($null -eq (ConvertTo-KeyRecord ($k1 -replace ' ', [string][char]0xA0) -AsRead))
$PublicKey = @("Here is my key: $k1"); $PublicKeyFile = @()
$ki = Get-InputKeys
Check 'input with label refused' ($ki.Errors.Count -eq 1 -and $ki.Keys.Count -eq 0) ($ki.Errors -join '|')
Check 'error names the cause, not the key' ($ki.Errors[0] -match 'text in front of the ssh-ed25519 key' -and -not $ki.Errors[0].Contains($b1)) $ki.Errors[0]
$PublicKey = @(($k1 -replace ' ', [string][char]0xA0))
$ki = Get-InputKeys
Check 'NBSP in a pasted key becomes a space' ($ki.Errors.Count -eq 0 -and $ki.Keys.Count -eq 1 -and $ki.Keys[0].Line -eq $k1) ($ki.Errors -join '|')
Reset-Run
[System.IO.File]::WriteAllText($script:KeysFile, "# $k1 revoked`r`n")
$script:InputKeys = @(); Add-AdminKeys *> $null
Check 'commented-only file counts 0 keys' ($script:ValidKeys -eq 0) "ValidKeys=$($script:ValidKeys)"
Reset-Run; $PublicKey = @($k1); $script:InputKeys = @((Get-InputKeys).Keys); Add-AdminKeys *> $null
$lines = @(Get-Content $script:KeysFile)
Check 'same key given again is added' ($script:R.KeysAdded -eq 1 -and $script:ValidKeys -eq 1 -and $lines.Count -eq 2 -and $lines[1] -eq $k1) "added=$($script:R.KeysAdded) valid=$($script:ValidKeys) lines=$($lines.Count)"
Reset-Run
[System.IO.File]::WriteAllText($script:KeysFile, "garbage $k1`r`n")
$script:InputKeys = @(); Add-AdminKeys *> $null
Check 'garbage-prefixed line counts 0 and is named' ($script:ValidKeys -eq 0 -and @($script:Warnings | Where-Object { $_ -match 'line 1: a key that sshd does not use' }).Count -eq 1) ($script:Warnings -join '|')
Reset-Run
[System.IO.File]::WriteAllText($script:KeysFile, "from=""10.0.0.5"" $k1`r`n")
$script:R.KeysAdded = 0; $script:InputKeys = @((Get-InputKeys).Keys); $out = Add-AdminKeys 6>&1 | Out-String
Check 'key with valid options is present, not added again' ($script:R.KeysAdded -eq 0 -and $script:ValidKeys -eq 1 -and $out -match 'Already in the file, with options in front') "added=$($script:R.KeysAdded) valid=$($script:ValidKeys)"

# ---- F2 UTF-16 and byte-order mark files
Reset-Run; $script:KeysUnreadable = ''
[System.IO.File]::WriteAllText($script:KeysFile, $k1 + "`r`n", [System.Text.Encoding]::Unicode)
$global:Decline = 'Save again*'; $script:InputKeys = @(); Add-AdminKeys *> $null
Check 'UTF-16, rewrite declined: 0 keys, said why' ($script:ValidKeys -eq 0 -and $script:KeysUnreadable -eq 'UTF-16' -and @($script:Warnings | Where-Object { $_ -match 'cannot be read by sshd while the file is saved as UTF-16' }).Count -eq 1) "valid=$($script:ValidKeys) w=$($script:Warnings -join '|')"
[System.IO.File]::WriteAllText($script:ConfigFile, "#PasswordAuthentication yes`nMatch Group administrators`n       AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys`n")
function Test-SshdConfig { param($Candidate) [pscustomobject]@{ State = 'passed'; Text = '' } }
$KeepPasswordSignIn = $false; $Banner = $false; $LoginAlert = $false; $script:KeyFileOk = $true; $global:Decline = $null
Update-SshdConfig *> $null
Check 'UTF-16 not rewritten: password stays on' ($script:R.PasswordSignIn -like 'on (*saved as UTF-16*' -and -not ((Get-Content $script:ConfigFile) -contains 'PasswordAuthentication no')) $script:R.PasswordSignIn
Reset-Run; $script:KeysUnreadable = ''
[System.IO.File]::WriteAllText($script:KeysFile, $k1 + "`r`n", [System.Text.Encoding]::Unicode)
$savedWrite = ${function:Write-TextLines}
function Write-TextLines { throw 'Access to the path is denied.' }
Add-AdminKeys *> $null
Set-Item -Path function:Write-TextLines -Value $savedWrite
Check 'UTF-16, write fails: problem and 0 keys' ($script:Problems.Count -eq 1 -and $script:ValidKeys -eq 0) "p=$($script:Problems.Count) valid=$($script:ValidKeys)"
Reset-Run
$bom = [byte[]](0xEF, 0xBB, 0xBF) + [System.Text.Encoding]::ASCII.GetBytes($k1 + "`r`n" + $k2 + "`r`n")
[System.IO.File]::WriteAllBytes($script:KeysFile, $bom)
$global:Decline = 'Save again*'; $script:InputKeys = @(); Add-AdminKeys *> $null
Check 'BOM, rewrite declined: first key does not count' ($script:ValidKeys -eq 1 -and $script:KeysUnreadable -eq 'UTF-8 BOM') "valid=$($script:ValidKeys)"
Reset-Run; $script:KeysUnreadable = ''
[System.IO.File]::WriteAllBytes($script:KeysFile, $bom); Add-AdminKeys *> $null
$b = [System.IO.File]::ReadAllBytes($script:KeysFile)
Check 'BOM, rewrite done: both keys count, no BOM' ($script:ValidKeys -eq 2 -and $b[0] -ne 0xEF -and -not $script:KeysUnreadable) "valid=$($script:ValidKeys)"
Reset-Run; $script:KeysUnreadable = ''; $script:IsWhatIf = $true
[System.IO.File]::WriteAllText($script:KeysFile, $k1 + "`r`n", [System.Text.Encoding]::Unicode)
Add-AdminKeys *> $null
Check 'UTF-16 under -WhatIf: counted as it would be' ($script:ValidKeys -eq 1 -and -not $script:KeysUnreadable) "valid=$($script:ValidKeys)"

# ---- key file kept when the install is pending
Reset-Run; $script:KeysUnreadable = ''; $script:Pending = $true
[System.IO.File]::WriteAllText($script:KeysFile, $k1 + "`r`n")
$PublicKey = @($k2); $script:InputKeys = @((Get-InputKeys).Keys); Add-AdminKeys *> $null
$lines = @(Get-Content $script:KeysFile)
Check 'pending install: existing key kept, new one added' ($lines.Count -eq 2 -and $lines[0] -eq $k1 -and $lines[1] -eq $k2 -and $script:ValidKeys -eq 2) "lines=$($lines.Count) valid=$($script:ValidKeys)"
$script:Pending = $false

# ---- F7 keys run together
$script:IsWhatIf = $false; $script:Warnings.Clear()
$PublicKey = @("$k1 $k2"); $ki = Get-InputKeys
Check 'two keys with comments split' ($ki.Errors.Count -eq 0 -and $ki.Keys.Count -eq 2 -and $ki.Keys[0].Comment -eq 'one@example' -and $ki.Keys[1].Comment -eq 'two@example') ($ki.Errors -join '|')
$PublicKey = @("$k3 $k2 $k4"); $ki = Get-InputKeys
Check 'three keys, first without comment' ($ki.Errors.Count -eq 0 -and $ki.Keys.Count -eq 3) ($ki.Errors -join '|')
$PublicKey = @("from=""10.0.0.5"" $k1 $k2"); $ki = Get-InputKeys
Check 'options of the first key stay with it' ($ki.Keys.Count -eq 2 -and $ki.Keys[0].Options -eq 'from="10.0.0.5"' -and $ki.Keys[1].Options -eq '') ($ki.Errors -join '|')
$PublicKey = @("$k1 from=""10.0.0.6"" $k2"); $ki = Get-InputKeys
Check 'possible options of a later key: refused' ($ki.Errors.Count -eq 1 -and $ki.Keys.Count -eq 0 -and $ki.Errors[0] -match 'run together') ($ki.Errors -join '|')
$PublicKey = @("$k1 no-pty $k2"); $ki = Get-InputKeys
Check 'flag word before a later key: refused' ($ki.Errors.Count -eq 1) ($ki.Errors -join '|')
$PublicKey = @("$k1,$k2"); $ki = Get-InputKeys
Check 'comma-joined still split' ($ki.Errors.Count -eq 0 -and $ki.Keys.Count -eq 2) ($ki.Errors -join '|')
$PublicKey = @("$k1 my ssh-rsa key"); $ki = Get-InputKeys
Check 'key type word in a comment: not split' ($ki.Errors.Count -eq 0 -and $ki.Keys.Count -eq 1 -and $ki.Keys[0].Comment -eq 'one@example my ssh-rsa key') ($ki.Errors -join '|')
$rec = ConvertTo-KeyRecord ($k1 + ' ' + ('x' * 80))
Check 'long comment cut in Format-Key' ((Format-Key $rec).Length -le 103 -and (Format-Key $rec).EndsWith('...')) (Format-Key $rec)

# ---- F4 -AllowFrom never echoes key text
$AllowFrom = @(New-FakePrivateKey); $ni = Get-InputNetworks
$body = @($AllowFrom | Where-Object { $_ -notmatch '^-----' })
$leak = @($ni.Errors | Where-Object { $e = $_; @($body | Where-Object { $e.Contains($_) -or $e.Contains($_.Substring(0, 12)) }).Count -gt 0 }).Count
Check 'private key: one error, nothing echoed' ($ni.Errors.Count -eq 1 -and $leak -eq 0 -and $ni.Errors[0] -match 'PRIVATE key') ($ni.Errors -join '|')
$AllowFrom = @($body); $ni = Get-InputNetworks
$leak = @($ni.Errors | Where-Object { $e = $_; @($body | Where-Object { $e.Contains($_.Substring(0, 12)) }).Count -gt 0 }).Count
Check 'private key body without its markers: not echoed' ($ni.Errors.Count -eq $body.Count -and $leak -eq 0) ($ni.Errors[0])
$AllowFrom = @($k1); $ni = Get-InputNetworks
Check 'public key in -AllowFrom: named as such' ($ni.Errors.Count -eq 1 -and $ni.Errors[0] -match 'is a public key' -and -not $ni.Errors[0].Contains($b1)) ($ni.Errors -join '|')
$AllowFrom = @('connector1.example.local', 'server01', '10.0.0.0/33', '10.0.0.5/24', '10.0.0.0/24'); $ni = Get-InputNetworks
Check 'host name with dots shown' (@($ni.Errors | Where-Object { $_ -like '-AllowFrom connector1.example.local:*' }).Count -eq 1) ($ni.Errors -join '|')
Check 'single word not shown' (@($ni.Errors | Where-Object { $_ -like '-AllowFrom value 2 (8 characters, not shown)*' }).Count -eq 1) ($ni.Errors -join '|')
Check 'bad prefix shown' (@($ni.Errors | Where-Object { $_ -like '-AllowFrom 10.0.0.0/33:*' }).Count -eq 1) ($ni.Errors -join '|')
Check 'host bits message kept' (@($ni.Errors | Where-Object { $_ -like '*bits set past /24*' }).Count -eq 1 -and $ni.Specs.Count -eq 1) ($ni.Errors -join '|')
$AllowFrom = @('10.0.0.0/24,fd00::/64; 10.0.1.5'); $ni = Get-InputNetworks
Check 'good list still parsed' ($ni.Errors.Count -eq 0 -and $ni.Specs.Count -eq 3) ($ni.Errors -join '|')

# ---- F5 sshd_config gate
function Run-Config { param([string]$Cfg)
    Reset-Run; $script:ConfigChanged = $false
    [System.IO.File]::WriteAllText($script:ConfigFile, $Cfg)
    $script:ValidKeys = 1; $script:KeyFileOk = $true; $script:KeysUnreadable = ''
    Update-SshdConfig *> $null
    return ((Get-Content $script:ConfigFile) -contains 'PasswordAuthentication no') }
$base = "#PasswordAuthentication yes`nSubsystem sftp sftp-server.exe`n"
$adm = "Match Group administrators`n       AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys`n"
Check 'Windows default: password off' (Run-Config ($base + $adm)) $script:R.PasswordSignIn
$off = Run-Config ($base + $adm + "       PubkeyAuthentication no`n")
$ln = [regex]::Match($script:R.PasswordSignIn, 'PubkeyAuthentication no \(line (\d+)\)').Groups[1].Value
Check 'admin block PubkeyAuthentication no: kept on, line named in the written file' ((-not $off) -and $ln -and ((Get-Content $script:ConfigFile)[[int]$ln - 1].Trim() -eq 'PubkeyAuthentication no')) $script:R.PasswordSignIn
Check 'Match Group sshusers: kept on' (-not (Run-Config ($base + "Match Group sshusers`n  AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys`n"))) $script:R.PasswordSignIn
Check 'other key file path: kept on' (-not (Run-Config ($base + "Match Group administrators`n  AuthorizedKeysFile D:/other/administrators_authorized_keys`n")) -and $script:R.PasswordSignIn -match 'reads D:/other') $script:R.PasswordSignIn
Check 'admin AuthenticationMethods publickey,password: kept on' (-not (Run-Config ($base + $adm + "       AuthenticationMethods publickey,password`n"))) $script:R.PasswordSignIn
Check 'global AuthenticationMethods publickey,password: kept on' (-not (Run-Config ("AuthenticationMethods publickey,password`n" + $base + $adm))) $script:R.PasswordSignIn
Check 'admin AuthenticationMethods publickey: password off' (Run-Config ($base + $adm + "       AuthenticationMethods publickey`n")) $script:R.PasswordSignIn
Check 'Match with extra criteria: kept on' (-not (Run-Config ($base + "Match Group administrators Address 10.0.0.0/8`n  AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys`n")) -and $script:R.PasswordSignIn -match 'criteria besides') $script:R.PasswordSignIn
Check 'Match All with the admin file: password off' (Run-Config ($base + "Match All`n  AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys`n"))
Check 'quoted group and C:/ProgramData path: password off' (Run-Config ($base + "Match Group ""administrators""`n  AuthorizedKeysFile ""C:/ProgramData/ssh/administrators_authorized_keys""`n"))
Check 'global AuthorizedKeysFile admin file, no Match: password off' (Run-Config ("AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys`n" + $base))
Check 'global PubkeyAuthentication no is set to yes, then off' (Run-Config ("PubkeyAuthentication no`n" + $base + $adm))
$null = Run-Config ($base + "Match User backup`n  PasswordAuthentication yes`n" + $adm)
$ln = [regex]::Match($script:R.PasswordSignIn, '^off, but on for the accounts selected by Match User backup \(line (\d+)\)$').Groups[1].Value
Check 'Match block with PasswordAuthentication yes reported as on' ($ln -and ((Get-Content $script:ConfigFile)[[int]$ln - 1].Trim() -eq 'PasswordAuthentication yes')) $script:R.PasswordSignIn
Check 'no Match block at all: kept on' (-not (Run-Config $base) -and $script:R.PasswordSignIn -match 'no Match Group administrators block') $script:R.PasswordSignIn

# ---- F3 firewall left alone without -AllowFrom; limited before enabled with it
$global:Profiles = @('Domain','Private','Public' | ForEach-Object { [pscustomobject]@{ Name = $_; Enabled = 'True'; AllowLocalFirewallRules = 'NotConfigured' } })
$global:GpoIgnoresLocal = $false
Reset-Run; $script:Specs = @()
$global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Enabled 'False' -Active $false); 'SSH-Jump' = (New-FwRule 'SSH-Jump' -RA @('192.0.2.10')) }
Set-SshFirewallScope *> $null
Check 'no -AllowFrom: disabled rule stays disabled' ($global:FwLog.Count -eq 0 -and $global:FW['OpenSSH-Server-In-TCP'].Enabled -eq 'False') ($global:FwLog -join '; ')
Check 'no -AllowFrom: other rule reported, no problem, no blocked warning' ($script:Problems.Count -eq 0 -and $script:R.Firewall -match 'TCP 22 from 192.0.2.10 \("Rule SSH-Jump"\)' -and @($script:Warnings | Where-Object { $_ -match 'most likely blocked' }).Count -eq 0) ($script:R.Firewall + ' | ' + ($script:Warnings -join '|'))
Reset-Run; $script:Specs = @()
$global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Enabled 'False' -Active $false) }
Set-SshFirewallScope *> $null
Check 'no -AllowFrom, nothing lets TCP 22 in: warning only' ($global:FwLog.Count -eq 0 -and $script:Problems.Count -eq 0 -and @($script:Warnings | Where-Object { $_ -match 'most likely blocked' }).Count -eq 1) ($script:Warnings -join '|')
Reset-Run; $script:Specs = @(); $global:FW = @{}
Set-SshFirewallScope *> $null
Check 'no -AllowFrom, no rule: none created' ($global:FwLog.Count -eq 0 -and $global:FW.Count -eq 0 -and $script:Problems.Count -eq 0) ($global:FwLog -join '; ')
Reset-Run; $script:Specs = @(); $global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
Set-SshFirewallScope *> $null
Check 'no -AllowFrom, rule in force: summary, nothing changed' ($global:FwLog.Count -eq 0 -and $script:R.Firewall -eq 'TCP 22 from any address (OpenSSH-Server-In-TCP)' -and $script:Warnings.Count -eq 0) ($script:R.Firewall)
Reset-Run; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24'); $global:FailSet = $true
$global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Enabled 'False' -Active $false) }
Set-SshFirewallScope *> $null
Check '-AllowFrom, limit fails: rule left disabled, one problem' ($global:FwLog.Count -eq 0 -and $global:FW['OpenSSH-Server-In-TCP'].Enabled -eq 'False' -and $script:Problems.Count -eq 1) ("log=" + ($global:FwLog -join '; ') + " p=" + ($script:Problems -join '|'))
Reset-Run; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24')
$global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Enabled 'False' -Active $false) }
Set-SshFirewallScope *> $null
Check '-AllowFrom: limited first, then enabled' (($global:FwLog -join '; ') -eq 'SCOPED OpenSSH-Server-In-TCP 10.0.0.0/24; ENABLED OpenSSH-Server-In-TCP' -and $script:Problems.Count -eq 0 -and $script:R.Firewall -eq 'TCP 22 from 10.0.0.0/24 (OpenSSH-Server-In-TCP)') (($global:FwLog -join '; ') + ' | ' + $script:R.Firewall + ' | ' + ($script:Problems -join '|'))
Reset-Run; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24'); $global:FW = @{}
Set-SshFirewallScope *> $null
Check '-AllowFrom, no rule: created already limited' (($global:FwLog -join '; ') -eq 'CREATED OpenSSH-Server-In-TCP from 10.0.0.0/24' -and $script:Problems.Count -eq 0) ($global:FwLog -join '; ')
$global:SvcStatus = 'Running'
function Get-Service { param($Name, $ErrorAction) [pscustomobject]@{ Name = 'sshd'; Status = $global:SvcStatus } }
Reset-Run; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24'); $global:FailSet = $true
$global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
Set-SshFirewallScope *> $null
Check '-AllowFrom, enabled wide rule, limit fails, sshd running: one problem, rule untouched' ($global:FwLog.Count -eq 0 -and $script:Problems.Count -eq 1 -and $script:Problems[0] -match 'still lets TCP 22 in from any address' -and $global:FW['OpenSSH-Server-In-TCP'].Enabled -eq 'True') ("log=" + ($global:FwLog -join '; ') + " p=" + ($script:Problems -join '|'))
# 1.0.3: sshd installed but never started (not running), so the service step starts it after
# this step. A rule that cannot be limited is disabled before that start, as after a first
# install; one that can be neither limited nor disabled stops the run before sshd starts.
$global:SvcStatus = 'Stopped'
Reset-Run; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24'); $global:FailSet = $true
$global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
Set-SshFirewallScope *> $null
Check '-AllowFrom, enabled wide rule, limit fails, sshd not running: rule disabled before sshd starts, one problem' (($global:FwLog -join '; ') -eq 'DISABLED OpenSSH-Server-In-TCP' -and $global:FW['OpenSSH-Server-In-TCP'].Enabled -eq 'False' -and $script:Problems.Count -eq 1 -and $script:Problems[0] -match 'disabled before sshd is started' -and $script:Problems[0] -notmatch 'still lets TCP 22 in' -and $script:R.Firewall -eq 'no enabled rule lets TCP 22 in') ("log=" + ($global:FwLog -join '; ') + " p=" + ($script:Problems -join '|') + " fw=" + $script:R.Firewall)
$global:FailSet = $false; $global:SvcStatus = 'Running'; $script:Problems.Clear(); $global:FwLog.Clear()
Set-SshFirewallScope *> $null
Check '-AllowFrom, rule disabled by an earlier run: next run limits it, then enables it' (($global:FwLog -join '; ') -eq 'SCOPED OpenSSH-Server-In-TCP 10.0.0.0/24; ENABLED OpenSSH-Server-In-TCP' -and $script:Problems.Count -eq 0 -and $script:R.Firewall -eq 'TCP 22 from 10.0.0.0/24 (OpenSSH-Server-In-TCP)') (($global:FwLog -join '; ') + ' | ' + ($script:Problems -join '|'))
$savedStopFw = ${function:Stop-Run}
function Stop-Run { param($Message, $Stage) Add-Problem $Message $Stage; throw 'STOPPED' }
$global:SvcStatus = 'Stopped'
Reset-Run; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24'); $global:FailSet = $true; $global:FailDisable = $true; $global:Stopped = $false
$global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
try { Set-SshFirewallScope *> $null } catch { if ("$_" -eq 'STOPPED') { $global:Stopped = $true } else { throw } }
Check '-AllowFrom, sshd not running, neither limit nor disable: run stops before sshd starts' ($global:Stopped -and $script:Problems.Count -eq 1 -and $script:Problems[0] -match 'neither limited to 10.0.0.0/24' -and $script:Problems[0] -match 'sshd was not started' -and $global:FW['OpenSSH-Server-In-TCP'].Enabled -eq 'True') ($script:Problems -join '|')
Set-Item -Path function:Stop-Run -Value $savedStopFw
Reset-Run; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24'); $global:FailSet = $true
$global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Enabled 'False' -Active $false) }
Set-SshFirewallScope *> $null
Check '-AllowFrom, disabled rule, limit fails, sshd not running: stays disabled, nothing else changed' ($global:FwLog.Count -eq 0 -and $global:FW['OpenSSH-Server-In-TCP'].Enabled -eq 'False' -and $script:Problems.Count -eq 1 -and $script:Problems[0] -match 'It is disabled, and stays so') ("log=" + ($global:FwLog -join '; ') + " p=" + ($script:Problems -join '|'))
Remove-Item function:Get-Service
Reset-Run; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24'); $script:IsWhatIf = $true
$global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Enabled 'False' -Active $false) }
Set-SshFirewallScope *> $null
Check '-AllowFrom -WhatIf: nothing changed, would be' ($global:FwLog.Count -eq 0 -and $script:R.Firewall -eq 'would be TCP 22 from 10.0.0.0/24' -and $script:Problems.Count -eq 0) $script:R.Firewall
$script:IsWhatIf = $false

# ---- F6 Group Policy that ignores local rules
$global:Profiles = @('Domain','Private','Public' | ForEach-Object { [pscustomobject]@{ Name = $_; Enabled = 'True'; AllowLocalFirewallRules = 'False' } })
$global:GpoIgnoresLocal = $true
Reset-Run; $script:Specs = @(); $global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Active $false) }
Set-SshFirewallScope *> $null
Check 'no -AllowFrom: warnings, no problem' ($script:Problems.Count -eq 0 -and @($script:Warnings | Where-Object { $_ -match 'is not in the policy Windows enforces' }).Count -eq 1) ("p=" + ($script:Problems -join '|') + " w=" + ($script:Warnings -join '|'))
Reset-Run; $script:Specs = @()
$global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Active $false); 'gpo-ssh' = (New-FwRule 'gpo-ssh' -RA @('10.0.0.0/255.255.255.0')) }
Set-SshFirewallScope *> $null
Check 'policy rule lets TCP 22 in: named, no blocked warning' ($script:Problems.Count -eq 0 -and $script:R.Firewall -match 'TCP 22 from 10.0.0.0/24 \("Rule gpo-ssh"\)' -and @($script:Warnings | Where-Object { $_ -match 'most likely blocked' }).Count -eq 0) ($script:R.Firewall)
Reset-Run; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24'); $global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Active $false) }
Set-SshFirewallScope *> $null
Check 'with -AllowFrom: one problem, the limit is not in force' ($script:Problems.Count -eq 1 -and $script:Problems[0] -match 'limit to 10.0.0.0/24 is not in force. Set it in that policy') ($script:Problems -join '|')
Check 'Group Policy ignoring local rules: the profiles read as on, local rules ignored (1.0.5)' ($script:R.FirewallProfiles -eq 'Domain:on-local-rules-ignored,Private:on-local-rules-ignored,Public:on-local-rules-ignored') $script:R.FirewallProfiles
$global:GpoIgnoresLocal = $false
$global:Profiles = @('Domain','Private','Public' | ForEach-Object { [pscustomobject]@{ Name = $_; Enabled = 'True'; AllowLocalFirewallRules = 'NotConfigured' } })

# ---- F9 other rules of any protocol and port
function Run-Other { param($Other)
    Reset-Run; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24')
    $global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -RA @('10.0.0.0/24')); 'other' = $Other }
    Set-SshFirewallScope *> $null
    return (@($script:Warnings | Where-Object { $_ -match 'also lets TCP 22 in from any address' }).Count) }
Check 'protocol Any, port Any, any program: named' ((Run-Other (New-FwRule 'other' -Protocol 'Any' -Port 'Any')) -eq 1)
Check 'TCP, port Any: named' ((Run-Other (New-FwRule 'other' -Port 'Any')) -eq 1)
Check 'TCP 20-30: named' ((Run-Other (New-FwRule 'other' -Port '20-30')) -eq 1)
Check 'sshd.exe by %SystemRoot% path: named' ((Run-Other (New-FwRule 'other' -Protocol 'Any' -Port 'Any' -Program '%SystemRoot%\System32\OpenSSH\sshd.exe')) -eq 1)
Check 'another program: not named' ((Run-Other (New-FwRule 'other' -Protocol 'Any' -Port 'Any' -Program 'C:\Program Files\App\app.exe')) -eq 0)
Check 'System (kernel) program: not named' ((Run-Other (New-FwRule 'other' -Port 'Any' -Program 'System')) -eq 0)
Check 'app package: not named' ((Run-Other (New-FwRule 'other' -Protocol 'Any' -Port 'Any' -Package 'S-1-15-2-1-2-3')) -eq 0)
Check 'another service: not named' ((Run-Other (New-FwRule 'other' -Protocol 'Any' -Port 'Any' -Service 'WinRM')) -eq 0)
Check 'any service (*): named' ((Run-Other (New-FwRule 'other' -Protocol 'Any' -Port 'Any' -Service '*')) -eq 1)
Check 'UDP 22: not named' ((Run-Other (New-FwRule 'other' -Protocol 'UDP')) -eq 0)
Check 'disabled: not named' ((Run-Other (New-FwRule 'other' -Protocol 'Any' -Port 'Any' -Enabled 'False')) -eq 0)
Check 'outbound: not named' ((Run-Other (New-FwRule 'other' -Protocol 'Any' -Port 'Any' -Direction 'Outbound')) -eq 0)
Check 'block rule: not named' ((Run-Other (New-FwRule 'other' -Protocol 'Any' -Port 'Any' -Action 'Block')) -eq 0)
Check 'narrow scope: listed, not named' (((Run-Other (New-FwRule 'other' -Protocol 'Any' -Port 'Any' -RA @('192.0.2.10'))) -eq 0) -and $script:R.Firewall -match '192.0.2.10')
Reset-Run; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24'); $global:PortFilterThrows = $true
$global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -RA @('10.0.0.0/24')) }
Set-SshFirewallScope *> $null
Check 'other rules unreadable: warning, no problem' ($script:Problems.Count -eq 0 -and @($script:Warnings | Where-Object { $_ -match 'could not be read' }).Count -eq 1)

# ---- 1.0.5 Windows Firewall off (review FP-1, FP-14), the firewall state in the audit line (FP+3),
# and the warnings in the audit line and the error log (FP-2). A rule limits nothing on a profile
# where the firewall is off: 1.0.4 still printed "In force: TCP 22 from <networks>" there and wrote
# nothing about the firewall to the audit line, and without -AllowFrom warned that SSH was "most
# likely blocked" where nothing blocked it. Each case runs the firewall step with logs in a folder
# of its own, then writes the audit line as Complete-Run does.
function New-Profile { param([string]$Name, [string]$Enabled, [string]$Local = 'NotConfigured') [pscustomobject]@{ Name = $Name; Enabled = $Enabled; AllowLocalFirewallRules = $Local } }
function Use-TestLogs {
    $d = Join-Path $work ('logs-' + [guid]::NewGuid().ToString('N')); $null = [System.IO.Directory]::CreateDirectory($d)
    $script:AuditPath = Join-Path $d 'audit.log'; $script:ErrorPath = Join-Path $d 'errors.log'
    $script:AuditDefault = $false; $script:ErrorDefault = $false; $script:AuditWritten = $false }
function Read-TestLogs { param([string]$Outcome = 'SUCCESS')
    $null = (Write-AuditEntry $Outcome 'done' 6>&1 | Out-String)
    $a = @(Get-Content -LiteralPath $script:AuditPath | Where-Object { $_ -notlike '#*' })
    $e = @(); if (Test-Path -LiteralPath $script:ErrorPath) { $e = @(Get-Content -LiteralPath $script:ErrorPath | Where-Object { $_ -notlike '#*' }) }
    $script:AuditPath = $null; $script:ErrorPath = $null; $script:AuditWritten = $false
    return [pscustomobject]@{ Audit = ($a -join "`n"); AuditLines = $a.Count; Errors = $e } }
function Get-AuditField { param([string]$Line, [string]$Key)
    # key=value, or key="value with spaces" (the script turns " inside a value into ')
    $m = [regex]::Match($Line, '(?:^| )' + [regex]::Escape($Key) + '=(?:"([^"]*)"|(\S*))')
    if (-not $m.Success) { return $null }
    if ($m.Groups[1].Success) { return $m.Groups[1].Value }
    return $m.Groups[2].Value }
function Invoke-FirewallCase { param($Profiles, [string[]]$Allow, $Rules, [switch]$WhatIf, [switch]$Pending)
    Reset-Run; $script:R.FirewallProfiles = ''; $script:IsWhatIf = [bool]$WhatIf; $script:Pending = [bool]$Pending
    $global:Profiles = @($Profiles)
    $script:Specs = @(); if ($Allow) { $script:Specs = @($Allow | ForEach-Object { ConvertTo-NetSpec $_ }) }
    $global:FW = $Rules
    Use-TestLogs
    $out = ((Set-SshFirewallScope 6>&1 | Out-String) -replace '\s+', ' ')
    $outcome = 'SUCCESS'; if ($script:Problems.Count) { $outcome = 'FAILED' }
    $l = Read-TestLogs $outcome
    $script:IsWhatIf = $false; $script:Pending = $false
    return [pscustomobject]@{ Out = $out; Audit = $l.Audit; AuditLines = $l.AuditLines; Errors = $l.Errors } }
$off3 = @('Domain', 'Private', 'Public' | ForEach-Object { New-Profile $_ 'False' })
$on3 = @('Domain', 'Private', 'Public' | ForEach-Object { New-Profile $_ 'True' })
$publicOff = @((New-Profile 'Domain' 'True'), (New-Profile 'Private' 'True'), (New-Profile 'Public' 'False'))
$twoOff = @((New-Profile 'Domain' 'True'), (New-Profile 'Private' 'False'), (New-Profile 'Public' 'False'))
$offRow = 'TCP 22 from 10.0.0.0/24 (OpenSSH-Server-In-TCP); NOT in force: Windows Firewall is off for every profile (Domain, Private and Public)'
$offWarn = 'Windows Firewall is off for every profile (Domain, Private and Public), so it does not limit TCP 22 on any network, and the limit to 10.0.0.0/24 is not in force. This script does not turn the firewall on.'
# every profile off, -AllowFrom: the rule is limited as asked, nothing claims it is in force
$c = Invoke-FirewallCase $off3 @('10.0.0.0/24') @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
Check 'firewall off (every profile), -AllowFrom: the rule limited, no "In force" line, the row says NOT in force' (($global:FwLog -join '; ') -eq 'SCOPED OpenSSH-Server-In-TCP 10.0.0.0/24' -and $c.Out -cnotmatch 'In force:' -and $c.Out -match 'NOT in force: Windows Firewall is off for every profile \(Domain, Private and Public\), so no rule limits TCP 22\.' -and $script:R.Firewall -eq $offRow) ($c.Out + ' | ' + $script:R.Firewall)
Check 'firewall off (every profile), -AllowFrom: one warning that the limit is not in force, no problem (the run can end SUCCESS)' ($script:Problems.Count -eq 0 -and $script:Warnings.Count -eq 1 -and $script:Warnings[0] -eq $offWarn) (($script:Problems -join '|') + ' | ' + ($script:Warnings -join '|'))
$al = $c.Audit
Check 'firewall off (every profile), -AllowFrom: the audit line has the profiles, the row, and the warning counted and in full' ($c.AuditLines -eq 1 -and (Get-AuditField $al 'outcome') -eq 'SUCCESS' -and (Get-AuditField $al 'firewallProfiles') -eq 'Domain:off,Private:off,Public:off' -and (Get-AuditField $al 'firewall') -eq $offRow -and (Get-AuditField $al 'warnings') -eq '1' -and (Get-AuditField $al 'warn') -eq $offWarn -and (Get-AuditField $al 'allowFrom') -eq '10.0.0.0/24') $al
Check 'firewall off (every profile), -AllowFrom: the error log has the warning as one [WARN] line, and no [ERROR] line' ($c.Errors.Count -eq 1 -and $c.Errors[0] -match ('^\S+ \[WARN\] ' + [regex]::Escape($offWarn) + '$') -and -not ($c.Errors -match '\[ERROR\]')) ($c.Errors -join ' || ')
Check 'the audit line: the new fields come after the 1.0.4 ones (durationSec before firewallProfiles, warnings, warn)' ($al.IndexOf(' durationSec=') -gt 0 -and $al.IndexOf(' firewallProfiles=') -gt $al.IndexOf(' durationSec=') -and $al.IndexOf(' firewall=') -gt $al.IndexOf(' firewallProfiles=') -and $al.IndexOf(' warnings=') -gt $al.IndexOf(' firewall=') -and $al.IndexOf(' warn=') -gt $al.IndexOf(' warnings=')) $al
# every profile off, no -AllowFrom: said, not warned; still no "In force" claim
$c = Invoke-FirewallCase $off3 @() @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
Check 'firewall off (every profile), no -AllowFrom: no "In force" line, the row says NOT in force, the state said, no warning' ($global:FwLog.Count -eq 0 -and $c.Out -cnotmatch 'In force:' -and $c.Out -match 'Windows Firewall is off for every profile \(Domain, Private and Public\), so it does not limit TCP 22 on any network\.' -and $script:R.Firewall -eq 'TCP 22 from any address (OpenSSH-Server-In-TCP); NOT in force: Windows Firewall is off for every profile (Domain, Private and Public)' -and $script:Warnings.Count -eq 0 -and $script:Problems.Count -eq 0) ($c.Out + ' | ' + $script:R.Firewall + ' | ' + ($script:Warnings -join '|'))
Check 'firewall off (every profile), no -AllowFrom: the audit line has the state and warnings=0 (no warn field); no error log' ((Get-AuditField $c.Audit 'firewallProfiles') -eq 'Domain:off,Private:off,Public:off' -and (Get-AuditField $c.Audit 'firewall') -eq $script:R.Firewall -and (Get-AuditField $c.Audit 'warnings') -eq '0' -and $null -eq (Get-AuditField $c.Audit 'warn') -and $c.Errors.Count -eq 0) ($c.Audit + ' || ' + ($c.Errors -join ' | '))
# every profile off, no -AllowFrom, no rule lets TCP 22 in: nothing blocks it, so no "most likely blocked"
$c = Invoke-FirewallCase $off3 @() @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Enabled 'False' -Active $false) }
Check 'firewall off (every profile), no -AllowFrom, no rule lets TCP 22 in: no "most likely blocked" warning, the row says it blocks nothing' ($script:Warnings.Count -eq 0 -and $c.Out -notmatch 'most likely blocked' -and $c.Out -match 'No enabled inbound firewall rule lets TCP 22 in, but Windows Firewall is off for every profile \(Domain, Private and Public\), so it blocks nothing\.' -and $script:R.Firewall -eq 'no enabled rule lets TCP 22 in, but Windows Firewall is off for every profile (Domain, Private and Public), so it blocks nothing' -and (Get-AuditField $c.Audit 'warnings') -eq '0') ($c.Out + ' | ' + $script:R.Firewall + ' | ' + ($script:Warnings -join '|'))
# one profile off, -AllowFrom: in force where the firewall is on, not on that profile
$c = Invoke-FirewallCase $publicOff @('10.0.0.0/24') @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
$pubWarn = 'Windows Firewall is off for the Public profile, so it does not limit TCP 22 on networks of that type, and the limit to 10.0.0.0/24 is not in force on them. This script does not turn the firewall on.'
Check 'Public profile off, -AllowFrom: in force where the firewall is on, NOT in force on Public, one warning, no problem' ($c.Out -match 'In force where Windows Firewall is on: TCP 22 from 10\.0\.0\.0/24 \(OpenSSH-Server-In-TCP\)\. NOT in force on the Public profile, where it is off\.' -and $c.Out -cnotmatch 'In force:' -and $script:R.Firewall -eq 'TCP 22 from 10.0.0.0/24 (OpenSSH-Server-In-TCP); NOT in force on the Public profile, where Windows Firewall is off' -and $script:Warnings.Count -eq 1 -and $script:Warnings[0] -eq $pubWarn -and $script:Problems.Count -eq 0 -and (Get-AuditField $c.Audit 'firewallProfiles') -eq 'Domain:on,Private:on,Public:off') ($c.Out + ' | ' + $script:R.Firewall + ' | ' + ($script:Warnings -join '|'))
# two profiles off, no -AllowFrom, no rule: blocked only where the firewall is on
$c = Invoke-FirewallCase $twoOff @() @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Enabled 'False' -Active $false) }
Check 'Private and Public off, no -AllowFrom, no rule lets TCP 22 in: "most likely blocked" only where the firewall is on' ($script:Warnings.Count -eq 1 -and $script:Warnings[0] -eq 'No enabled inbound firewall rule lets TCP 22 in, so SSH connections are most likely blocked wherever Windows Firewall is on (it is off for the Private and Public profiles). Give -AllowFrom with the networks that may connect, or enable rule OpenSSH-Server-In-TCP.' -and $script:R.Firewall -eq 'no enabled rule lets TCP 22 in; Windows Firewall is off for the Private and Public profiles, so it blocks nothing there' -and $c.Out -match 'Windows Firewall is off for the Private and Public profiles, so it does not limit TCP 22 on networks of those types\.') (($script:Warnings -join '|') + ' | ' + $script:R.Firewall)
# no profile readable: nothing claimed either way; without -AllowFrom the 1.0.4 warning stays
$c = Invoke-FirewallCase @() @('10.0.0.0/24') @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
Check 'firewall profiles unreadable, -AllowFrom: a warning that whether the limit is in force is not known, no "In force" line, no problem' ($script:Warnings.Count -eq 1 -and $script:Warnings[0] -eq 'Whether Windows Firewall is on could not be read for every profile, so whether the limit to 10.0.0.0/24 is in force is not known.' -and $c.Out -cnotmatch 'In force:' -and $script:R.Firewall -eq 'TCP 22 from 10.0.0.0/24 (OpenSSH-Server-In-TCP); whether Windows Firewall is on could not be read for every profile, so whether this is in force is not known' -and $script:Problems.Count -eq 0 -and (Get-AuditField $c.Audit 'firewallProfiles') -eq 'unreadable') ($c.Out + ' | ' + $script:R.Firewall + ' | ' + ($script:Warnings -join '|'))
$c = Invoke-FirewallCase @() @() @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Enabled 'False' -Active $false) }
Check 'firewall profiles unreadable, no -AllowFrom, no rule lets TCP 22 in: the 1.0.4 "most likely blocked" warning stays' ($script:Warnings.Count -eq 1 -and $script:Warnings[0] -eq 'No enabled inbound firewall rule lets TCP 22 in, so SSH connections are most likely blocked. Give -AllowFrom with the networks that may connect, or enable rule OpenSSH-Server-In-TCP.') ($script:Warnings -join '|')
$c = Invoke-FirewallCase @((New-Profile 'Domain' 'True'), (New-Profile 'Private' 'NotConfigured'), (New-Profile 'Public' 'False')) @('10.0.0.0/24') @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
Check 'a profile in a state other than on or off: counted as not read, its state named, no "In force" line' ($script:Warnings.Count -eq 1 -and $script:Warnings[0] -eq 'Whether Windows Firewall is on could not be read for every profile (Domain:on,Private:unknown,Public:off), so whether the limit to 10.0.0.0/24 is in force is not known.' -and $c.Out -cnotmatch 'In force:' -and (Get-AuditField $c.Audit 'firewallProfiles') -eq 'Domain:on,Private:unknown,Public:off') ($c.Out + ' | ' + ($script:Warnings -join '|'))
# review FW-1 (a): the profiles count as read only when Domain, Private and Public each came back
# on or off. With only some of them back, all off, the run said "off for every profile (Domain and
# Private)" and "on any network".
$c = Invoke-FirewallCase @((New-Profile 'Domain' 'False'), (New-Profile 'Private' 'False')) @('10.0.0.0/24') @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
Check 'two profiles back, both off (Public missing): not "off for every profile"; Public unknown, so whether the limit is in force is not known' ($script:Warnings.Count -eq 1 -and $script:Warnings[0] -eq 'Whether Windows Firewall is on could not be read for every profile (Domain:off,Private:off,Public:unknown), so whether the limit to 10.0.0.0/24 is in force is not known.' -and $c.Out -notmatch 'off for every profile' -and $c.Out -cnotmatch 'In force:' -and (Get-AuditField $c.Audit 'firewallProfiles') -eq 'Domain:off,Private:off,Public:unknown' -and $script:R.Firewall -eq 'TCP 22 from 10.0.0.0/24 (OpenSSH-Server-In-TCP); whether Windows Firewall is on could not be read for every profile, so whether this is in force is not known') ($c.Out + ' | ' + $script:R.Firewall + ' | ' + ($script:Warnings -join '|'))
$c = Invoke-FirewallCase @((New-Profile 'Domain' 'False')) @() @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Enabled 'False' -Active $false) }
Check 'one profile back, off, no -AllowFrom, no rule: not "blocks nothing" as if every profile were off; "most likely blocked" wherever the firewall is on' ($c.Out -notmatch 'off for every profile' -and $c.Out -notmatch 'blocks nothing' -and $script:Warnings.Count -eq 1 -and $script:Warnings[0] -match 'most likely blocked wherever Windows Firewall is on \(it is off for the Domain profile\)' -and (Get-AuditField $c.Audit 'firewallProfiles') -eq 'Domain:off,Private:unknown,Public:unknown' -and $script:R.Firewall -eq 'no enabled rule lets TCP 22 in; whether Windows Firewall is on could not be read for every profile') ($c.Out + ' | ' + $script:R.Firewall + ' | ' + ($script:Warnings -join '|'))
$c = Invoke-FirewallCase @((New-Profile 'Domain' 'True'), (New-Profile 'Private' 'True')) @('10.0.0.0/24') @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
Check 'Domain and Private on, Public missing: no "In force:" claim, the rules said to be in the enforced policy' ($c.Out -cnotmatch 'In force:' -and $c.Out -match 'In the policy Windows enforces: TCP 22 from 10\.0\.0\.0/24 \(OpenSSH-Server-In-TCP\)\.' -and (Get-AuditField $c.Audit 'firewallProfiles') -eq 'Domain:on,Private:on,Public:unknown') ($c.Out)
# review FW-1 (c): where Group Policy ignores local rules, a local rule is not in force although
# the firewall is on there; "In force where Windows Firewall is on" counted such a profile as on.
$global:GpoIgnoresLocal = $false
$c = Invoke-FirewallCase @((New-Profile 'Domain' 'True' 'False'), (New-Profile 'Private' 'False'), (New-Profile 'Public' 'False')) @('10.0.0.0/24') @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
Check 'Group Policy ignores local rules on Domain, Private and Public off, the local rule still in the enforced policy: the line and the row leave Domain out for local rules' ($c.Out -match 'In force where Windows Firewall is on: TCP 22 from 10\.0\.0\.0/24 \(OpenSSH-Server-In-TCP\)\. NOT in force on the Private and Public profiles, where it is off\. Local rules, such as OpenSSH-Server-In-TCP, are not in force on the Domain profile, where Group Policy ignores them\.' -and $script:R.Firewall -eq 'TCP 22 from 10.0.0.0/24 (OpenSSH-Server-In-TCP); NOT in force on the Private and Public profiles, where Windows Firewall is off; local rules not in force on the Domain profile, where Group Policy ignores them' -and (Get-AuditField $c.Audit 'firewall') -eq $script:R.Firewall -and (Get-AuditField $c.Audit 'firewallProfiles') -eq 'Domain:on-local-rules-ignored,Private:off,Public:off' -and $script:Problems.Count -eq 0) ($c.Out + ' | ' + $script:R.Firewall + ' | ' + ($script:Problems -join '|'))
$c = Invoke-FirewallCase @((New-Profile 'Domain' 'True' 'False'), (New-Profile 'Private' 'True'), (New-Profile 'Public' 'True')) @() @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
Check 'Group Policy ignores local rules on Domain, Private and Public on: "In force", with local rules left out on Domain, in the line and the row' ($c.Out -match '\[INFO \] In force: TCP 22 from any address \(OpenSSH-Server-In-TCP\)\. Local rules, such as OpenSSH-Server-In-TCP, are not in force on the Domain profile, where Group Policy ignores them\.' -and $script:R.Firewall -eq 'TCP 22 from any address (OpenSSH-Server-In-TCP); local rules not in force on the Domain profile, where Group Policy ignores them') ($c.Out + ' | ' + $script:R.Firewall)
$c = Invoke-FirewallCase @((New-Profile 'Domain' 'True' 'False'), (New-Profile 'Private' 'True'), (New-Profile 'Public' 'True')) @('10.0.0.0/24') @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') } -WhatIf
Check 'Group Policy ignores local rules on Domain, -WhatIf: the would-be row says the local rule is not in force there' ($script:R.Firewall -eq 'would be TCP 22 from 10.0.0.0/24; local rules not in force on the Domain profile, where Group Policy ignores them') $script:R.Firewall
# the firewall on for every profile: as in 1.0.4, plus the state in the audit line
$c = Invoke-FirewallCase $on3 @('10.0.0.0/24') @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
Check 'firewall on (every profile), -AllowFrom: unchanged: "In force:" line, the row as in 1.0.4, no warning, no error log' ($c.Out -match '\[INFO \] In force: TCP 22 from 10\.0\.0\.0/24 \(OpenSSH-Server-In-TCP\)\.' -and $script:R.Firewall -eq 'TCP 22 from 10.0.0.0/24 (OpenSSH-Server-In-TCP)' -and $script:Warnings.Count -eq 0 -and $script:Problems.Count -eq 0 -and $c.Errors.Count -eq 0) ($c.Out + ' | ' + $script:R.Firewall)
Check 'firewall on (every profile), -AllowFrom: the audit line has the profiles on, the row, warnings=0 and no warn field' ((Get-AuditField $c.Audit 'firewallProfiles') -eq 'Domain:on,Private:on,Public:on' -and (Get-AuditField $c.Audit 'firewall') -eq 'TCP 22 from 10.0.0.0/24 (OpenSSH-Server-In-TCP)' -and (Get-AuditField $c.Audit 'warnings') -eq '0' -and $null -eq (Get-AuditField $c.Audit 'warn')) $c.Audit
$c = Invoke-FirewallCase $on3 @() @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP' -Enabled 'False' -Active $false) }
Check 'firewall on (every profile), no -AllowFrom, no rule lets TCP 22 in: the 1.0.4 warning and row' ($script:Warnings.Count -eq 1 -and $script:Warnings[0] -match '^No enabled inbound firewall rule lets TCP 22 in, so SSH connections are most likely blocked\. ' -and $script:R.Firewall -eq 'no enabled rule lets TCP 22 in') (($script:Warnings -join '|') + ' | ' + $script:R.Firewall)
# -WhatIf, and -WhatIf before OpenSSH Server is installed: the would-be row says it too
$c = Invoke-FirewallCase $off3 @('10.0.0.0/24') @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') } -WhatIf
Check 'firewall off (every profile), -AllowFrom -WhatIf: nothing changed, the would-be row says NOT in force, the warning given' ($global:FwLog.Count -eq 0 -and $script:R.Firewall -eq 'would be TCP 22 from 10.0.0.0/24; NOT in force: Windows Firewall is off for every profile (Domain, Private and Public)' -and $script:Warnings.Count -eq 1 -and $script:Warnings[0] -eq $offWarn) ($script:R.Firewall + ' | ' + ($script:Warnings -join '|'))
$c = Invoke-FirewallCase $off3 @('10.0.0.0/24') @{} -WhatIf -Pending
Check 'firewall off (every profile), install pending (-WhatIf), -AllowFrom: the would-be row says NOT in force, the warning given' ($global:FwLog.Count -eq 0 -and $script:R.Firewall -eq 'would be TCP 22 from 10.0.0.0/24; NOT in force: Windows Firewall is off for every profile (Domain, Private and Public)' -and $script:Warnings.Count -eq 1 -and (Get-AuditField $c.Audit 'firewallProfiles') -eq 'Domain:off,Private:off,Public:off') ($script:R.Firewall + ' | ' + ($script:Warnings -join '|'))
Check 'the result object of a remote run carries FirewallProfiles' ((New-Object psobject -Property $script:R).PSObject.Properties.Name -contains 'FirewallProfiles')
$global:Profiles = $on3
# Warnings in the logs: each once, with the step the main block is in; key text never written.
# The script takes no password, so there is none to mask; keys are what it must never log in
# full: a public key's data and private key text are replaced, a SHA256 fingerprint is kept.
Reset-Run; Use-TestLogs; $script:stage = 'keys'
$fp = 'SHA256:' + ('A1b2C3d4E5' * 4) + 'xyz'
$priv = @(New-FakePrivateKey)
$privBody = @($priv | Where-Object { $_ -notmatch '^-----' })
$k1Blob = ($k1 -split ' ')[1]; $k2Blob = ($k2 -split ' ')[1]
& { Add-Warning ('A made-up warning that names a key in full: ' + $k1)
    Add-Warning ('A made-up warning that names a key in full: ' + $k1)
    Add-Warning ('A made-up warning with private key text: ' + ($priv -join ' '))
    Add-Warning ('A made-up warning with a fingerprint: ' + $fp)
    Add-Problem ('A made-up problem that names a key in full: ' + $k2) 'keys'
    Add-Problem '-AllowFrom holds a PRIVATE key. Nothing of it was shown or logged.' 'args' } *> $null
$l = Read-TestLogs 'FAILED'
Remove-Variable -Name stage -Scope Script
$logged = $l.Audit + "`n" + ($l.Errors -join "`n")
$leaks = @(@($k1Blob, $k2Blob) + $privBody | Where-Object { $logged.Contains($_) -or $logged.Contains($_.Substring(0, 40)) })
Check 'logs: a warning given twice is counted and written once' ((Get-AuditField $l.Audit 'warnings') -eq '3' -and @($l.Errors | Where-Object { $_ -match ' \[WARN\] ' }).Count -eq 3 -and $script:Warnings.Count -eq 3) ($l.Audit + ' || ' + ($l.Errors -join ' | '))
Check 'logs: the [WARN] lines carry the step the main block is in' (@($l.Errors | Where-Object { $_ -match '^\S+ \[WARN\] \[keys\] ' }).Count -eq 3) ($l.Errors -join ' | ')
Check 'logs: no public key data and no private key text in the audit line or the error log' ($leaks.Count -eq 0 -and $logged -cnotmatch 'PRIVATE KEY' -and $logged -notmatch 'BEGIN OPENSSH') ('leaked: ' + $leaks.Count)
Check 'logs: key data replaced by a mark, private key text replaced whole, in both logs' ((Get-AuditField $l.Audit 'warn') -match 'names a key in full: ssh-ed25519 \[key data, not logged\] one@example \| \[text that held a private key, not logged\] \| ' -and (Get-AuditField $l.Audit 'detail') -match 'names a key in full: ssh-ed25519 \[key data, not logged\] two@example' -and @($l.Errors | Where-Object { $_ -match '\[key data, not logged\]' }).Count -eq 2 -and @($l.Errors | Where-Object { $_ -match '\[text that held a private key, not logged\]' }).Count -eq 1) ($l.Audit + ' || ' + ($l.Errors -join ' | '))
Check 'logs: a SHA256 fingerprint and "a PRIVATE key" in a message are kept' ($logged.Contains($fp) -and (Get-AuditField $l.Audit 'detail') -match '-AllowFrom holds a PRIVATE key\. Nothing of it was shown or logged\.') $l.Audit
Check 'logs: the screen and the summary keep the warnings as given (only the log files are masked)' ($script:Warnings[0] -eq ('A made-up warning that names a key in full: ' + $k1)) ''
Check 'Protect-LogText: nothing to change in an ordinary line, an empty line stays empty' ((Protect-LogText 'Rule OpenSSH-Server-In-TCP: TCP 22 now only from 10.0.0.0/24.') -eq 'Rule OpenSSH-Server-In-TCP: TCP 22 now only from 10.0.0.0/24.' -and (Protect-LogText '') -eq '') ''
# Review LOG-1 and TEST-1: every logged value stays on one line. A Windows message ends with a line
# break (a NUL can follow it), and a firewall rule's display name, read from the policy in force,
# is not this script's to choose. As first built, 1.0.5 folded white space in detail= and warn=
# but not in firewall=, and no control character anywhere: a line break in a rule's display name
# split the audit entry in two, and a lone CR or a NUL stayed in an [ERROR] line. Each case writes
# the logs as the run does and reads the files back, line by line.
$brk = "first line`r`nsecond`tline  with`0a NUL`rand a lone CR`n"
$folded = 'first line second line with a NUL and a lone CR'
Check 'Format-LogText: line breaks and control characters become single spaces, " | " between lines when asked, empty lines left out, key text still masked' ((Format-LogText "a`r`n`r`nb`tc`0d`r") -ceq 'a b c d' -and (Format-LogText "a`r`n`r`nb`tc`0d`r" ' | ') -ceq 'a | b c d' -and (Format-LogText ('x ' + $k1Blob)) -ceq 'x [key data, not logged]' -and (Format-LogText '') -eq '' -and (Format-LogText "`r`n`t") -eq '') ''
Reset-Run; Use-TestLogs; $script:stage = 'firewall'
& { Add-Warning ('A made-up warning: ' + $brk) } *> $null
$l = Read-TestLogs 'SUCCESS'
Remove-Variable -Name stage -Scope Script
Check 'logs: a warning with line breaks, a tab, a NUL and a lone CR: one audit line, warn= folded to single spaces' ($l.AuditLines -eq 1 -and (Get-AuditField $l.Audit 'warn') -ceq ('A made-up warning: ' + $folded) -and (Get-AuditField $l.Audit 'warnings') -eq '1') $l.Audit
Check 'logs: the same warning: one [WARN] line in the error log, folded the same way' ($l.Errors.Count -eq 1 -and $l.Errors[0] -cmatch ('^\S+ \[WARN\] \[firewall\] ' + [regex]::Escape('A made-up warning: ' + $folded) + '$')) ($l.Errors -join ' || ')
Reset-Run; Use-TestLogs
& { Add-Problem ('A made-up problem: ' + $brk) 'keys' } *> $null
$l = Read-TestLogs 'FAILED'
Check 'logs: a problem with line breaks: one [ERROR] line, its lines joined with " | " and the rest folded; one audit line, detail= folded' ($l.Errors.Count -eq 1 -and $l.Errors[0] -cmatch ('^\S+ \[ERROR\] \[keys\] ' + [regex]::Escape('A made-up problem: first line | second line with a NUL | and a lone CR') + '$') -and $l.AuditLines -eq 1 -and (Get-AuditField $l.Audit 'detail') -ceq ('A made-up problem: ' + $folded)) ($l.Audit + ' || ' + ($l.Errors -join ' | '))
# a rule's display name with a line break, what looks like another audit entry, a tab and key data
$k3Blob = ($k3 -split ' ')[1]
$odd = New-FwRule 'Custom-SSH' -RA @('192.0.2.10')
$odd.DisplayName = "SSH jump`r`n2026-12-12T00:00:00 user=x outcome=SUCCESS`t" + $k3Blob
$c = Invoke-FirewallCase $on3 @() @{ 'Custom-SSH' = $odd }
Check 'logs: a rule display name with a line break, a tab and key data: one audit line, firewall= folded and its key data replaced' ($c.AuditLines -eq 1 -and (Get-AuditField $c.Audit 'firewall') -ceq "TCP 22 from 192.0.2.10 ('SSH jump 2026-12-12T00:00:00 user=x outcome=SUCCESS [key data, not logged]')" -and -not $c.Audit.Contains($k3Blob.Substring(0, 40))) $c.Audit
$odd.DisplayName = 'SSH ' + ($priv -join "`r`n")
$c = Invoke-FirewallCase $on3 @() @{ 'Custom-SSH' = $odd }
Check 'logs: private key text in a rule display name: firewall= replaced whole, on one line' ($c.AuditLines -eq 1 -and (Get-AuditField $c.Audit 'firewall') -ceq '[text that held a private key, not logged]' -and $c.Audit -cnotmatch 'PRIVATE KEY' -and -not $c.Audit.Contains($privBody[0].Substring(0, 40))) $c.Audit
Reset-Run; Use-TestLogs; $script:R.PasswordSignIn = "off, but on for the accounts selected by Match User backup`rx (line 9)"
$l = Read-TestLogs 'SUCCESS'
$script:R.PasswordSignIn = ''
Check 'logs: any other value with a line break (passwordSignIn, from an sshd_config Match line) stays on the line too' ($l.AuditLines -eq 1 -and (Get-AuditField $l.Audit 'passwordSignIn') -ceq 'off, but on for the accounts selected by Match User backup x (line 9)') $l.Audit
# Review LOG-3: on a first install without -AllowFrom the install step warns that the rule it added
# stays open, before C:\ProgramData\ssh is there. As first built, that warning's [WARN] line made
# the folder through the default error log (Test-LogReady), so under -Confirm New-SshFolder found
# it and neither asked nor said "Made ...". The line now waits for the folder and is written once:
# after New-SshFolder made it (the main block), or, when that was declined, when the run ends
# (Complete-Run, which may make it as for the audit line).
$lateDir = Join-Path $work 'ProgramData-ssh-late'
$keep = @{ Dir = $script:SshDir; Err = $script:ErrorPath; Def = $script:ErrorDefault; Admin = $script:IsAdmin }
$global:Steps = New-Object System.Collections.Generic.List[string]
function Invoke-FirstInstallWarning { param([string]$Answer)
    Reset-Run; $script:SshDir = $lateDir; $script:ErrorDefault = $true; $script:IsAdmin = $true; $script:SshDirOpen = ''; $script:LogWarned = $false
    $script:ErrorPath = Join-Path (Join-Path $lateDir 'logs') 'Install-OpenSSHServer-errors.log'
    $script:HeldErrorLines.Clear(); $global:Steps.Clear()
    if (Test-Path -LiteralPath $lateDir) { [System.IO.Directory]::Delete($lateDir, $true) }
    return (& {
        function Get-SshFolderProblem { return $null }
        function Initialize-SshFolder { param([switch]$NoStop)
            $by = ''; if ($NoStop) { $by = ' by the log' }
            if (-not (Test-Path -LiteralPath $script:SshDir)) { $global:Steps.Add('folder made' + $by); $null = [System.IO.Directory]::CreateDirectory($script:SshDir) } }
        function Confirm-Change { param($Target, $Action) $global:Steps.Add('asked: ' + $Action); return ($Answer -eq 'yes') }
        function Read-ErrorLog { if (Test-Path -LiteralPath $script:ErrorPath) { @(Get-Content -LiteralPath $script:ErrorPath | Where-Object { $_ -notlike '#*' }) } else { @() } }
        $stage = 'install'
        Add-Warning 'No -AllowFrom: rule OpenSSH-Server-In-TCP, which the install added, lets TCP 22 in from any address, and stays so. Give -AllowFrom to limit TCP 22 before sshd first starts.' *> $null
        $global:Steps.Add('after the warning: folder ' + (Test-Path -LiteralPath $script:SshDir) + ', held ' + $script:HeldErrorLines.Count)
        $stage = 'folder'
        $said = ((New-SshFolder 6>&1 | Out-String) -replace '\s+', ' ')
        if ($said -match 'Made ') { $global:Steps.Add('said Made') }
        Write-ErrorLogLines @() -Hold
        $global:Steps.Add('after New-SshFolder: [WARN] lines ' + @(Read-ErrorLog).Count + ', held ' + $script:HeldErrorLines.Count)
        Write-ErrorLogLines @() *> $null
        $global:Steps.Add('when the run ends: [WARN] lines ' + @(Read-ErrorLog).Count + ', held ' + $script:HeldErrorLines.Count)
        Read-ErrorLog }) }
$asked = 'asked: Make it as sshd makes it, so that no other account can make it first'
$el = @(Invoke-FirstInstallWarning 'yes')
Check 'first install, -Confirm, yes: the early warning makes no folder; New-SshFolder asks, makes it and says so; the [WARN] line then written once' (($global:Steps -join ' / ') -eq ('after the warning: folder False, held 1 / ' + $asked + ' / folder made / said Made / after New-SshFolder: [WARN] lines 1, held 0 / when the run ends: [WARN] lines 1, held 0') -and $el.Count -eq 1 -and $el[0] -match '^\S+ \[WARN\] \[install\] No -AllowFrom: rule OpenSSH-Server-In-TCP, which the install added') (($global:Steps -join ' / ') + ' || ' + ($el -join ' | '))
$el = @(Invoke-FirstInstallWarning 'no')
Check 'first install, -Confirm, no: the folder is not made then, nor by the log; the [WARN] line waits and is written once when the run ends' (($global:Steps -join ' / ') -eq ('after the warning: folder False, held 1 / ' + $asked + ' / after New-SshFolder: [WARN] lines 0, held 1 / folder made by the log / when the run ends: [WARN] lines 1, held 0') -and $el.Count -eq 1 -and $el[0] -match '^\S+ \[WARN\] \[install\] No -AllowFrom') (($global:Steps -join ' / ') + ' || ' + ($el -join ' | '))
# a named error log has nothing to wait for: its folder was made at the start
Reset-Run; Use-TestLogs; $script:SshDir = $lateDir; $script:HeldErrorLines.Clear()
if (Test-Path -LiteralPath $lateDir) { [System.IO.Directory]::Delete($lateDir, $true) }
& { $stage = 'install'; Add-Warning 'A made-up warning before the folder is there.' } *> $null
$named = @(Get-Content -LiteralPath $script:ErrorPath | Where-Object { $_ -notlike '#*' })
Check 'a named error log (-ErrorLog): the [WARN] line written at once, nothing held, no folder made' ($named.Count -eq 1 -and $script:HeldErrorLines.Count -eq 0 -and -not (Test-Path -LiteralPath $lateDir)) ($named -join ' | ')
$script:ErrorPath = $null; $script:AuditPath = $null; $script:AuditWritten = $false
$script:SshDir = $keep.Dir; $script:ErrorPath = $keep.Err; $script:ErrorDefault = $keep.Def; $script:IsAdmin = $keep.Admin; $script:SshDirOpen = ''; $script:LogWarned = $false
if (Test-Path -LiteralPath $lateDir) { [System.IO.Directory]::Delete($lateDir, $true) }
# -Help says it (the help width is checked by tools/check_scripts.sh), and the version is the new one
Check 'Install-OpenSSHServer.ps1 carries version 1.0.5' ($script:Version -eq '1.0.5') $script:Version
$h = ((Show-Help 6>&1 | Out-String) -replace '\s+', ' ')
Check 'help: Firewall off in NOTES, the new audit fields and [WARN] lines in LOGGING, FirewallProfiles and the exit code in OUTPUT' ($h -match 'Firewall off\. Where Windows Firewall is off for a profile, it filters nothing on networks of that type' -and $h -match 'The script does not turn the firewall on' -and $h -match 'firewallProfiles= \(the state of each profile, as FirewallProfiles under OUTPUT\)' -and $h -match 'warnings= \(how many\) and warn=' -and $h -match 'one \[WARN\] line per warning' -and $h -match 'A warning does not change the exit code') ''
# review FW-1 (d): FirewallProfiles holds more than on and off; LOG-1, LOG-3: one line per entry,
# and a [WARN] line given before C:\ProgramData\ssh is there waits for it
Check 'help: every value FirewallProfiles can hold is named (on, off, on-local-rules-ignored, unknown, unreadable)' ($h -match 'FirewallProfiles is the state of each profile: on, off, on-local-rules-ignored \(on, with Group Policy ignoring local rules there\) or unknown \(not read\), for example Domain:on,Private:off,Public:off; it is unreadable when no profile could be read\.' -and $h -notmatch 'each profile on or off') ''
Check 'help: logged text stays on one line, and an early [WARN] line waits for C:\ProgramData\ssh rather than make it' ($h -match 'Line breaks, tabs and other control characters in what is logged become spaces, so each entry stays on its line\.' -and $h -match 'The \[WARN\] line of a warning given before C:\\ProgramData\\ssh is there waits until it is, or until the run ends, so that the log does not make that folder before the step that makes it') ''
Check 'help: Group Policy ignoring local rules: the In force line and the row say so; the run fails only when the rule is not in the enforced policy' ($h -match 'its In force line and Firewall row say that local rules are not in force on that profile\. With -AllowFrom the run fails when the rule is then not in the policy Windows enforces' -and $h -notmatch 'With -AllowFrom the run then fails, because the limit is not in force') ''

# ---- F8 default shell already PowerShell 7
function Get-ItemProperty { param($Path, $Name, $ErrorAction) if ($global:RegShell) { [pscustomobject]@{ DefaultShell = $global:RegShell } } else { throw 'no value' } }
function New-Item { param($Path, [switch]$Force, $Confirm) }
function New-ItemProperty { param($Path, $Name, $Value, $PropertyType, [switch]$Force, $Confirm) if ($global:FailReg) { throw 'Access denied.' }; $global:RegShell = $Value }
$script:Pwsh7Path = 'C:\Program Files\PowerShell\7\pwsh.exe'; $env:SystemRoot = $work
Reset-Run; $script:Shell = 'None'; $global:RegShell = 'C:\Program Files\PowerShell\7\pwsh.exe'
Set-SshDefaultShell *> $null
Check 'None, pwsh set: warned, unchanged' ($script:R.DefaultShell -eq 'unchanged: C:\Program Files\PowerShell\7\pwsh.exe' -and @($script:Warnings | Where-Object { $_ -like '*PowerShell 7 (C:\Program Files\PowerShell\7\pwsh.exe), left as it is*' }).Count -eq 1) ($script:Warnings -join '|')
Reset-Run; $script:Shell = 'None'; $global:RegShell = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
Set-SshDefaultShell *> $null
Check 'None, Windows PowerShell set: no warning' ($script:Warnings.Count -eq 0)
Reset-Run; $script:Shell = 'None'; $global:RegShell = $null
Set-SshDefaultShell *> $null
Check 'None, nothing set: no warning' ($script:Warnings.Count -eq 0 -and $script:R.DefaultShell -eq 'unchanged: cmd.exe (the Windows default)')
Reset-Run; $script:Shell = 'WindowsPowerShell'; $global:RegShell = 'C:\Program Files\PowerShell\7\pwsh.exe'
Set-SshDefaultShell *> $null
Check 'WindowsPowerShell replaces pwsh: no warning' ($script:Warnings.Count -eq 0 -and $global:RegShell -like '*powershell.exe') ($script:Warnings -join '|')
Reset-Run; $script:Shell = 'WindowsPowerShell'; $global:RegShell = 'C:\Program Files\PowerShell\7\pwsh.exe'; $global:FailReg = $true
Set-SshDefaultShell *> $null
Check 'WindowsPowerShell fails: problem and still-pwsh warning' ($script:Problems.Count -eq 1 -and @($script:Warnings | Where-Object { $_ -like '*still PowerShell 7*' }).Count -eq 1)
$global:FailReg = $false
Reset-Run; $script:Shell = 'PowerShell7'; $global:RegShell = $null
Set-SshDefaultShell *> $null
Check 'PowerShell7: note kept once' (@($script:Warnings | Where-Object { $_ -eq $script:Pwsh7Note }).Count -eq 1)
# review LOG-2: as a warning, the PowerShell 7 note also gets its [WARN] line (help: one [WARN]
# line per warning); as first built, 1.0.5 counted it in warnings= and warn= but wrote no [WARN]
# line for it. Given twice (the step run again), it is still one warning and one line.
Reset-Run; Use-TestLogs; $script:Shell = 'PowerShell7'; $global:RegShell = $null; $script:stage = 'shell'
Set-SshDefaultShell *> $null
Set-SshDefaultShell *> $null
$l = Read-TestLogs 'SUCCESS'
Remove-Variable -Name stage -Scope Script
Check 'PowerShell7: the note counted once, in warn= and as one [WARN] line in the error log' ((Get-AuditField $l.Audit 'warnings') -eq '1' -and (Get-AuditField $l.Audit 'warn') -ceq $script:Pwsh7Note -and $l.Errors.Count -eq 1 -and $l.Errors[0] -cmatch ('^\S+ \[WARN\] \[shell\] ' + [regex]::Escape($script:Pwsh7Note) + '$')) ($l.Audit + ' || ' + ($l.Errors -join ' | '))

# ---- #8 first install: the install's any-address rule is limited before sshd first starts
$script:Cap = [pscustomobject]@{ Name = 'OpenSSH.Server~~~~0.0.1.0' }
$Source = $null; $LimitAccess = $false
function Add-WindowsCapability { param([switch]$Online, $Name, $Source, [switch]$LimitAccess)
    $global:FW['OpenSSH-Server-In-TCP'] = (New-FwRule 'OpenSSH-Server-In-TCP'); $global:FwLog.Add('INSTALLED'); [pscustomobject]@{ RestartNeeded = $false } }
function Get-Service { param($Name, $ErrorAction) [pscustomobject]@{ Name = 'sshd'; Status = 'Stopped' } }
$savedFind = ${function:Find-OpenSshTool}
function Find-OpenSshTool { param($Exe) return ('C:\Windows\System32\OpenSSH\' + $Exe) }
$savedStop = ${function:Stop-Run}
function Stop-Run { param($Message, $Stage) Add-Problem $Message $Stage; throw 'STOPPED' }
function Run-Install { param([string[]]$Allow)
    Reset-Run; $script:Svc = $null; $global:FW = @{}
    $script:Specs = @(); if ($Allow) { $script:Specs = @($Allow | ForEach-Object { ConvertTo-NetSpec $_ }) }
    $global:Stopped = $false
    try { Install-SshServer *> $null } catch { if ("$_" -eq 'STOPPED') { $global:Stopped = $true } else { throw } } }
Run-Install @('10.0.0.0/24')
Check 'install + -AllowFrom: rule limited inside the install step' (($global:FwLog -join '; ') -eq 'INSTALLED; SCOPED OpenSSH-Server-In-TCP 10.0.0.0/24' -and $global:FW['OpenSSH-Server-In-TCP'].Enabled -eq 'True' -and $script:Problems.Count -eq 0 -and $script:R.OpenSSH -eq 'installed now') (($global:FwLog -join '; ') + ' | ' + ($script:Problems -join '|'))
Set-SshFirewallScope *> $null
Check 'install + -AllowFrom: firewall step then finds it limited, changes nothing' (($global:FwLog -join '; ') -eq 'INSTALLED; SCOPED OpenSSH-Server-In-TCP 10.0.0.0/24' -and $script:R.Firewall -eq 'TCP 22 from 10.0.0.0/24 (OpenSSH-Server-In-TCP)' -and $script:Problems.Count -eq 0) (($global:FwLog -join '; ') + ' | ' + $script:R.Firewall)
Reset-Run; $script:Svc = $null; $global:FW = @{}; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24'); $global:FailSet = $true
try { Install-SshServer *> $null } catch { }
Check 'install + -AllowFrom, limit fails: rule disabled before sshd starts, no problem yet' (($global:FwLog -join '; ') -eq 'INSTALLED; DISABLED OpenSSH-Server-In-TCP' -and $global:FW['OpenSSH-Server-In-TCP'].Enabled -eq 'False' -and $script:Problems.Count -eq 0) (($global:FwLog -join '; ') + ' | ' + ($script:Problems -join '|'))
Set-SshFirewallScope *> $null
Check 'install + -AllowFrom, limit fails again at the firewall step: stays disabled, one problem' ($global:FW['OpenSSH-Server-In-TCP'].Enabled -eq 'False' -and $script:Problems.Count -eq 1 -and $script:Problems[0] -match 'It is disabled, and stays so') ($script:Problems -join '|')
$global:FailSet = $false; $script:Problems.Clear(); $global:FwLog.Clear()
Set-SshFirewallScope *> $null
Check 'install + -AllowFrom, disabled rule: firewall step limits, then enables it' (($global:FwLog -join '; ') -eq 'SCOPED OpenSSH-Server-In-TCP 10.0.0.0/24; ENABLED OpenSSH-Server-In-TCP' -and $script:Problems.Count -eq 0) (($global:FwLog -join '; ') + ' | ' + ($script:Problems -join '|'))
Reset-Run; $script:Svc = $null; $global:FW = @{}; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24'); $global:FailSet = $true; $global:FailDisable = $true; $global:Stopped = $false
try { Install-SshServer *> $null } catch { if ("$_" -eq 'STOPPED') { $global:Stopped = $true } }
Check 'install + -AllowFrom, neither limit nor disable: run stops before sshd starts' ($global:Stopped -and $script:Problems.Count -eq 1 -and $script:Problems[0] -match 'neither limited to 10.0.0.0/24' -and $script:Problems[0] -match 'sshd was not started') ($script:Problems -join '|')
Run-Install @()
Check 'install, no -AllowFrom: rule left as the install made it, warned' (($global:FwLog -join '; ') -eq 'INSTALLED' -and $global:FW['OpenSSH-Server-In-TCP'].Enabled -eq 'True' -and $script:Problems.Count -eq 0 -and @($script:Warnings | Where-Object { $_ -match '^No -AllowFrom: rule OpenSSH-Server-In-TCP, which the install added, lets TCP 22 in from any address' }).Count -eq 1) (($global:FwLog -join '; ') + ' | ' + ($script:Warnings -join '|'))
$global:Decline = 'Let TCP 22 in only from*'; $script:Svc = $null; $global:FW = @{}; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24'); $script:Warnings.Clear(); $global:FwLog.Clear()
try { Install-SshServer *> $null } catch { }
Check 'install + -AllowFrom, limit declined (-Confirm): rule untouched, warned' (($global:FwLog -join '; ') -eq 'INSTALLED' -and @($script:Warnings | Where-Object { $_ -match 'was not limited before sshd first starts' }).Count -eq 1) (($global:FwLog -join '; ') + ' | ' + ($script:Warnings -join '|'))
Reset-Run; $script:Svc = $null; $global:FW = @{}; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24'); $script:IsWhatIf = $true
Install-SshServer *> $null
$out = ((Set-SshFirewallScope 6>&1 | Out-String) -replace '\s+', ' ')
Check 'install -WhatIf: nothing installed or changed, said when the limit comes' ($global:FwLog.Count -eq 0 -and $script:Pending -and $script:R.OpenSSH -eq 'would be installed' -and $out -match 'right after the install, before sshd first starts') $out
Reset-Run; $script:Svc = [pscustomobject]@{ Name = 'sshd' }; $script:SshdExe = $null; $script:Specs = @(ConvertTo-NetSpec '10.0.0.0/24')
$global:FW = @{ 'OpenSSH-Server-In-TCP' = (New-FwRule 'OpenSSH-Server-In-TCP') }
Install-SshServer *> $null
Check 'already installed: install step leaves the firewall to its own step' ($global:FwLog.Count -eq 0 -and $script:R.OpenSSH -like 'already installed*') ($global:FwLog -join '; ')
$script:SshdExe = 'C:\Windows\System32\OpenSSH\sshd.exe'
Set-Item -Path function:Find-OpenSshTool -Value $savedFind; Set-Item -Path function:Stop-Run -Value $savedStop
Remove-Item function:Get-Service, function:Add-WindowsCapability
# the order of the steps in the main block (1.0.2): install (which limits the rule), keys,
# firewall and sshd_config, and only then is sshd started
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Script, [ref]$null, [ref]$null)
$mainAt = $text.IndexOf('# ====================================================================== main')
$calls = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | Where-Object { $_.Extent.StartOffset -gt $mainAt })
function First-Call { param([string]$Name) $c = @($calls | Where-Object { $_.GetCommandName() -eq $Name } | Sort-Object { $_.Extent.StartOffset }); if ($c.Count) { return $c[0].Extent.StartOffset }; return -1 }
$iInst = First-Call 'Install-SshServer'; $iStart = First-Call 'Start-SshService'; $iFw = First-Call 'Set-SshFirewallScope'
$iKeys = First-Call 'Add-AdminKeys'; $iCfg = First-Call 'Update-SshdConfig'
Check 'main: install, keys, firewall and sshd_config steps all before sshd is started' ($iInst -gt 0 -and $iKeys -gt $iInst -and $iFw -gt $iKeys -and $iCfg -gt $iFw -and $iStart -gt $iCfg) "install=$iInst keys=$iKeys firewall=$iFw config=$iCfg start=$iStart"
$cfgCalls = @($calls | Where-Object { $_.GetCommandName() -eq 'Update-SshdConfig' } | Sort-Object { $_.Extent.StartOffset })
$after = @($cfgCalls | Where-Object { $_.Extent.StartOffset -gt $iStart })
Check 'main: sshd_config step again after the start only when there was nothing to make it from' ($cfgCalls.Count -eq 2 -and $after.Count -eq 1 -and $after[0].Parent.Parent.Parent.Extent.Text -match 'ConfigAfterStart') (($cfgCalls | ForEach-Object { $_.Extent.StartLineNumber }) -join ',')
$fnInstall = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Install-SshServer' }, $true))[0]
$inner = @($fnInstall.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() })
Check 'Install-SshServer calls Limit-InstallRule and never starts sshd' (($inner -contains 'Limit-InstallRule') -and -not ($inner -contains 'Start-Service') -and -not ($inner -contains 'Start-SshdOnce')) ($inner -join ',')
# review LOG-3: the [WARN] lines wait for C:\ProgramData\ssh (Write-ErrorLogLines -Hold), and only
# they do; the main block writes them right after New-SshFolder, and Complete-Run before the
# audit line, so that each is written once on every way out
function Get-FnCalls { param([string]$Fn, [string]$Cmd)
    $f = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Fn }, $true))[0]
    return @($f.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq $Cmd }, $true) | Sort-Object { $_.Extent.StartOffset }) }
function Test-HoldSwitch { param($Call) return (@($Call.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -eq 'Hold' }).Count -eq 1) }
$wW = @(Get-FnCalls 'Write-WarnEntry' 'Write-ErrorLogLines'); $wE = @(Get-FnCalls 'Write-ErrorEntry' 'Write-ErrorLogLines')
Check 'the [WARN] lines wait for the folder (-Hold), the [ERROR] lines do not' ($wW.Count -eq 1 -and (Test-HoldSwitch $wW[0]) -and $wE.Count -eq 1 -and -not (Test-HoldSwitch $wE[0])) (($wW + $wE | ForEach-Object { $_.Extent.Text }) -join ' | ')
$cF = @(Get-FnCalls 'Complete-Run' 'Write-ErrorLogLines'); $cA = @(Get-FnCalls 'Complete-Run' 'Write-AuditEntry')
Check 'Complete-Run writes the [WARN] lines still waiting, before the audit line' ($cF.Count -eq 1 -and -not (Test-HoldSwitch $cF[0]) -and $cA.Count -eq 1 -and $cF[0].Extent.StartOffset -lt $cA[0].Extent.StartOffset) (($cF | ForEach-Object { $_.Extent.Text }) -join ' | ')
$mainFlush = @($calls | Where-Object { $_.GetCommandName() -eq 'Write-ErrorLogLines' })
$newCall = @($calls | Where-Object { $_.GetCommandName() -eq 'New-SshFolder' })
$nextAfterNew = @($calls | Where-Object { $newCall.Count -and $_.Extent.StartOffset -gt $newCall[0].Extent.EndOffset } | Sort-Object { $_.Extent.StartOffset } | Select-Object -First 1)
Check 'main: right after New-SshFolder, the [WARN] lines that waited for the folder are written (-Hold: only once it is there)' ($mainFlush.Count -eq 1 -and $newCall.Count -eq 1 -and $nextAfterNew.Count -eq 1 -and $nextAfterNew[0].GetCommandName() -eq 'Write-ErrorLogLines' -and (Test-HoldSwitch $nextAfterNew[0])) (($mainFlush | ForEach-Object { $_.Extent.Text + ' (line ' + $_.Extent.StartLineNumber + ')' }) -join ' | ')

# ---- #8 (1.0.2): installed but never started. sshd_config is made from sshd_config_default
# and set before sshd first starts, so sshd first starts with password sign-in off. Since 1.0.3
# that copy of the default is not backed up, so a failed start never puts it back.
$defaultCfg = Join-Path $work 'sshd_config_default'
[System.IO.File]::WriteAllText($defaultCfg, "#PasswordAuthentication yes`r`nSubsystem sftp sftp-server.exe`r`nMatch Group administrators`r`n       AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys`r`n")
$savedFind = ${function:Find-OpenSshTool}
$global:DefaultThere = $true
function Find-OpenSshTool { param($Exe) if ($Exe -eq 'sshd_config_default') { if ($global:DefaultThere) { return $defaultCfg }; return $null }; return ('C:\Windows\System32\OpenSSH\' + $Exe) }
$global:SvcStatus = 'Stopped'
function Get-Service { param($Name, $ErrorAction) [pscustomobject]@{ Name = 'sshd'; Status = $global:SvcStatus } }
function Run-Seed { param([switch]$WhatIf, [switch]$Own, [switch]$NoKey)
    Reset-Run; $script:ConfigChanged = $false; $script:ConfigBackup = $null; $script:ConfigAfterStart = $false; $script:R.Service = ''
    Get-ChildItem -LiteralPath $work -Filter 'sshd_config*' | Where-Object { $_.Name -ne 'sshd_config_default' } | Remove-Item -Force
    # -Own: an sshd_config was there before the run (with sshd stopped), the server's own
    if ($Own) { [System.IO.File]::WriteAllText($script:ConfigFile, [System.IO.File]::ReadAllText($defaultCfg)) }
    # -NoKey: no valid key, so the gate keeps password sign-in on
    $script:ValidKeys = 1; if ($NoKey) { $script:ValidKeys = 0 }
    $script:KeyFileOk = $true; $script:KeysUnreadable = ''; $script:IsWhatIf = [bool]$WhatIf
    return ((Update-SshdConfig 6>&1 | Out-String) -replace '\s+', ' ') }
$out = Run-Seed
$cfg = @(Get-Content $script:ConfigFile -ErrorAction SilentlyContinue)
Check 'never started: sshd_config made from sshd_config_default, password off before the start' ($cfg -contains 'PasswordAuthentication no' -and $cfg -contains 'ChallengeResponseAuthentication no' -and $out -match 'Made sshd_config from' -and $script:ConfigChanged -and $script:R.PasswordSignIn -eq 'off (key sign-in only)' -and $script:Problems.Count -eq 0) ($out + ' | ' + $script:R.PasswordSignIn + ' | ' + ($script:Problems -join '|'))
Check 'never started (1.0.3): the copy of the Windows default not kept as a backup, there was no previous file' (-not $script:ConfigBackup -and @(Get-ChildItem -LiteralPath $work -Filter 'sshd_config.bak-*').Count -eq 0 -and $out -match 'no previous file to keep') ("$($script:ConfigBackup) | " + $out)
$out = Run-Seed -Own
Check 'an sshd_config there before the run, sshd stopped: kept as the backup' ($script:ConfigBackup -and ((Get-Content $script:ConfigBackup) -contains '#PasswordAuthentication yes') -and $out -match 'The previous file is kept as' -and ((Get-Content $script:ConfigFile) -contains 'PasswordAuthentication no')) ("$($script:ConfigBackup) | " + $out)
$out = Run-Seed -WhatIf
Check 'never started, -WhatIf: nothing written, says it would be made from the default' (-not (Test-Path -LiteralPath $script:ConfigFile) -and $out -match 'it would be made from' -and $script:R.PasswordSignIn -eq 'would be off (key sign-in only)') ($out + ' | ' + $script:R.PasswordSignIn)
$global:DefaultThere = $false
$out = Run-Seed
Check 'no sshd_config_default, sshd stopped: config step left for after the start, warned' ($script:ConfigAfterStart -and $script:Problems.Count -eq 0 -and $out -match 'no sshd_config_default beside sshd.exe') $out
[System.IO.File]::WriteAllText($script:ConfigFile, [System.IO.File]::ReadAllText($defaultCfg))
$null = Update-SshdConfig 6>&1
Check 'no sshd_config_default: after the start, sshd_config set (password off)' (-not $script:ConfigAfterStart -and $script:ConfigChanged -and ((Get-Content $script:ConfigFile) -contains 'PasswordAuthentication no')) $script:R.PasswordSignIn
$global:SvcStatus = 'Running'
$out = Run-Seed
Check 'no sshd_config and no default, sshd running: a problem, nothing written' ($script:Problems.Count -eq 1 -and -not $script:ConfigAfterStart -and -not (Test-Path -LiteralPath $script:ConfigFile)) ($script:Problems -join '|')
$global:DefaultThere = $true; $global:SvcStatus = 'Stopped'
# Start-SshService after a changed sshd_config: a first start reads it, no restart needed
$savedStart = ${function:Start-SshdOnce}; $savedHk = ${function:Get-HostKeyFiles}; $savedEv = ${function:Show-SshdEvents}
function Get-CimInstance { param($ClassName, $Filter, $ErrorAction) [pscustomobject]@{ StartMode = 'Auto'; PathName = 'C:\Windows\System32\OpenSSH\sshd.exe' } }
function Get-HostKeyFiles { @([pscustomobject]@{ Name = 'ssh_host_ed25519_key'; FullName = 'x' }) }
function Show-SshdEvents { }
$global:Starts = New-Object System.Collections.Generic.List[string]
function Start-SshdOnce { $global:Starts.Add((@(Get-Content $script:ConfigFile) -contains 'PasswordAuthentication no').ToString()); $r = $global:StartResults[0]; $global:StartResults = @($global:StartResults | Select-Object -Skip 1); return $r }
$null = Run-Seed; $global:Starts.Clear(); $global:StartResults = @($true)
Start-SshService *> $null
Check 'first start: sshd starts with password sign-in already off, no restart needed' (($global:Starts -join ',') -eq 'True' -and -not $script:ConfigChanged -and $script:R.Service -eq 'running, automatic') (($global:Starts -join ',') + ' changed=' + $script:ConfigChanged)
$savedStopRun = ${function:Stop-Run}
function Stop-Run { param($Message, $Stage) Add-Problem $Message $Stage; throw 'STOPPED' }
# 1.0.3: no sshd_config before the run (made from the default): a failed start puts nothing back,
# sshd is not started with the Windows default (password sign-in on) and the run stops
$null = Run-Seed; $global:Starts.Clear(); $global:StartResults = @($false, $true)
$global:SvcOut = New-Object System.Collections.Generic.List[string]
$stopped = $false; try { Start-SshService *>&1 | ForEach-Object { $global:SvcOut.Add([string]$_) } } catch { if ("$_" -eq 'STOPPED') { $stopped = $true } }
$o = ($global:SvcOut -join ' ') -replace '\s+', ' '
$cfg = @(Get-Content $script:ConfigFile)
Check 'first start fails, no sshd_config before the run (1.0.3): nothing put back, sshd not started again, the run stops' ($stopped -and ($global:Starts -join ',') -eq 'True' -and $cfg -contains 'PasswordAuthentication no' -and $cfg -notcontains '#PasswordAuthentication yes' -and @(Get-ChildItem -LiteralPath $work -Filter 'sshd_config.bak-*').Count -eq 0 -and $script:R.PasswordSignIn -eq 'off (key sign-in only)' -and $script:Problems.Count -eq 1 -and $script:Problems[0] -match 'sshd does not start' -and $o -match 'no previous one to put back' -and $o -match 'left stopped') (($global:Starts -join ',') + ' | ' + ($script:Problems -join '|') + ' | ' + $script:R.PasswordSignIn + ' | ' + $o)
# the warning is in the result object too (Stop-Run shows no summary), and so is the service state
Check 'first start fails, no sshd_config before the run: a warning in the result, the service shown not running' (@($script:Warnings | Where-Object { $_ -match 'no previous one to put back' -and $_ -match 'is left stopped' }).Count -eq 1 -and $script:R.Service -eq 'not running, automatic') (($script:Warnings -join '|') + ' | ' + $script:R.Service)
# no valid key: the gate keeps password sign-in on, the file is still changed (PubkeyAuthentication),
# nothing is put back, and the warning makes no claim about password sign-in
$null = Run-Seed -NoKey; $global:Starts.Clear(); $global:StartResults = @($false, $true)
$global:SvcOut = New-Object System.Collections.Generic.List[string]
$stopped = $false; try { Start-SshService *>&1 | ForEach-Object { $global:SvcOut.Add([string]$_) } } catch { if ("$_" -eq 'STOPPED') { $stopped = $true } }
$o = ($global:SvcOut -join ' ') -replace '\s+', ' '
Check 'first start fails, no valid key, no sshd_config before the run: nothing put back, the run stops, the warning neutral' ($stopped -and ($global:Starts -join ',') -eq 'False' -and -not $script:ConfigBackup -and @(Get-ChildItem -LiteralPath $work -Filter 'sshd_config.bak-*').Count -eq 0 -and $script:R.PasswordSignIn -like 'on (*' -and $o -match 'left stopped' -and $o -notmatch 'password' -and $script:R.Service -eq 'not running, automatic') (($global:Starts -join ',') + ' | ' + $script:R.PasswordSignIn + ' | ' + $o)
# an sshd_config of the server's own, there before the run: put back and started, as at a restart
$null = Run-Seed -Own; $global:Starts.Clear(); $global:StartResults = @($false, $true)
try { Start-SshService *> $null } catch { }
Check 'start fails with the new sshd_config: the previous one (there before the run, password on) put back, started, a problem' (($global:Starts -join ',') -eq 'True,False' -and $script:Problems.Count -eq 1 -and $script:Problems[0] -match 'did not start with the new sshd_config' -and $script:R.PasswordSignIn -eq 'on (the previous sshd_config was put back)' -and ((Get-Content $script:ConfigFile) -contains '#PasswordAuthentication yes') -and -not $script:ConfigChanged) (($global:Starts -join ',') + ' | ' + ($script:Problems -join '|') + ' | ' + $script:R.PasswordSignIn)
$null = Run-Seed -Own; $global:Starts.Clear(); $global:StartResults = @($false, $false)
$stopped = $false; try { Start-SshService *> $null } catch { if ("$_" -eq 'STOPPED') { $stopped = $true } }
Check 'start fails with either sshd_config: the run stops' ($stopped -and ($global:Starts.Count -eq 2) -and $script:R.Service -eq 'not running, automatic') (($script:Problems -join '|') + ' | ' + $script:R.Service)
# a first install (1.0.3): no host keys until ssh-keygen -A, which runs after the first start
# fails; the start after it fails too. Nothing is put back and sshd is not started a third time.
$stubHk = ${function:Get-HostKeyFiles}; $savedNative = ${function:Invoke-Native}; $savedKeygen = $script:KeygenExe
$global:KeygenRuns = 0
function Get-HostKeyFiles { if ($global:KeygenRuns) { @([pscustomobject]@{ Name = 'ssh_host_ed25519_key'; FullName = 'x' }) } }
function Invoke-Native { param([string]$FilePath, [string[]]$Arguments) if ($Arguments -contains '-A') { $global:KeygenRuns++ }; [pscustomobject]@{ ExitCode = 0; Output = @() } }
$script:KeygenExe = 'C:\Windows\System32\OpenSSH\ssh-keygen.exe'
$null = Run-Seed; $global:Starts.Clear(); $global:StartResults = @($false, $false)
$global:SvcOut = New-Object System.Collections.Generic.List[string]
$stopped = $false; try { Start-SshService *>&1 | ForEach-Object { $global:SvcOut.Add([string]$_) } } catch { if ("$_" -eq 'STOPPED') { $stopped = $true } }
$o = ($global:SvcOut -join ' ') -replace '\s+', ' '
$cfg = @(Get-Content $script:ConfigFile)
Check 'first install, no host keys, both starts fail (1.0.3): ssh-keygen -A between them, nothing put back, the run stops' ($stopped -and $global:KeygenRuns -eq 1 -and ($global:Starts -join ',') -eq 'True,True' -and $cfg -contains 'PasswordAuthentication no' -and -not $script:ConfigBackup -and @(Get-ChildItem -LiteralPath $work -Filter 'sshd_config.bak-*').Count -eq 0 -and $script:Problems.Count -eq 1 -and $script:Problems[0] -match 'sshd does not start' -and $o -match 'no previous one to put back' -and $script:R.Service -eq 'not running, automatic') ("keygen=$($global:KeygenRuns) starts=" + ($global:Starts -join ',') + ' | ' + ($script:Problems -join '|') + ' | ' + $script:R.Service + ' | ' + $o)
Set-Item -Path function:Invoke-Native -Value $savedNative; $script:KeygenExe = $savedKeygen
# a file made from the default, a first start that works and makes the host keys, one of them put
# right after it (so sshd must restart), then a restart that fails (1.0.3): there is no previous
# file, so nothing is put back and sshd is not started with the Windows default (1.0.2 was)
function Get-HostKeyFiles { if ($global:Starts.Count) { @([pscustomobject]@{ Name = 'ssh_host_ed25519_key'; FullName = 'x' }) } }
function Get-AclProblem { param($Path) return 'an access entry for an admin' }
$null = Run-Seed; $global:Starts.Clear(); $global:StartResults = @($true, $true); $script:HostKeysChanged = $false
Start-SshService *> $null
$hk = $script:HostKeysChanged
function Get-AclProblem { param($Path) return $null }
function Restart-Service { param($Name, [switch]$Force, $Confirm) throw 'Failed to start service sshd.' }
$o = ((Restart-SshServer *>&1 | Out-String) -replace '\s+', ' ')
$cfg = @(Get-Content $script:ConfigFile)
Check 'file made from the default, first start works, the restart fails (1.0.3): nothing put back, sshd not started again' ($hk -and ($global:Starts -join ',') -eq 'True' -and $cfg -contains 'PasswordAuthentication no' -and $cfg -notcontains '#PasswordAuthentication yes' -and @(Get-ChildItem -LiteralPath $work -Filter 'sshd_config.bak-*').Count -eq 0 -and $script:R.Restarted -eq 'failed' -and $script:R.PasswordSignIn -eq 'off (key sign-in only)' -and $script:Problems.Count -eq 1 -and $script:Problems[0] -match 'did not come back after the restart') ("hostkeys changed=$hk starts=" + ($global:Starts -join ',') + ' | ' + $script:R.Restarted + ' | ' + ($script:Problems -join '|') + ' | ' + $o)
Remove-Item function:Restart-Service
Set-Item -Path function:Get-HostKeyFiles -Value $stubHk; $script:HostKeysChanged = $false
# no sshd_config_default (1.0.3): the sshd_config step, the start and the step again, as the
# main block runs them. When there is no start (-WhatIf, or declined at -Confirm), the step
# again says what it would set, or warns; it is no problem, so -WhatIf ends WHATIF, not FAILED.
function Run-NoDefault { param([switch]$WhatIf, [string]$Decline, [string]$After = 'Stopped')
    function Start-SshdOnce { $global:Starts.Add('started'); return $true }   # there is no sshd_config to read
    $global:DefaultThere = $false
    $o = Run-Seed -WhatIf:$WhatIf
    $global:Decline = $Decline; $global:Starts.Clear(); $global:StartResults = @($true)
    $o += ((Start-SshService 6>&1 | Out-String) -replace '\s+', ' ')
    $global:SvcStatus = $After
    if ($script:ConfigAfterStart) { $o += ((Update-SshdConfig 6>&1 | Out-String) -replace '\s+', ' ') }
    $global:DefaultThere = $true; $global:SvcStatus = 'Stopped'
    return $o }
$out = Run-NoDefault -WhatIf
Check 'no sshd_config_default, -WhatIf: no start, the step again says what it would set, no problem' ($script:Problems.Count -eq 0 -and $script:Warnings.Count -eq 0 -and -not $script:ConfigAfterStart -and $global:Starts.Count -eq 0 -and -not (Test-Path -LiteralPath $script:ConfigFile) -and $out -match 'Would set PubkeyAuthentication yes, PasswordAuthentication no and ChallengeResponseAuthentication no in sshd_config right after sshd makes it on its first start' -and $script:R.PasswordSignIn -eq 'would be off' -and $script:R.Service -eq 'would be started, automatic') ($out + ' | ' + ($script:Problems -join '|') + ' | ' + $script:R.PasswordSignIn)
$out = Run-NoDefault -Decline 'Start the service'
Check 'no sshd_config_default, start declined (-Confirm): nothing set, warned, no problem' ($script:Problems.Count -eq 0 -and @($script:Warnings | Where-Object { $_ -match '^sshd was not started, so it has not made sshd_config yet' }).Count -eq 1 -and -not $script:ConfigAfterStart -and $global:Starts.Count -eq 0 -and -not (Test-Path -LiteralPath $script:ConfigFile) -and $script:R.PasswordSignIn -like 'not set:*') ($out + ' | ' + ($script:Problems -join '|') + ' | ' + ($script:Warnings -join '|'))
$out = Run-NoDefault -After 'Running'
Check 'no sshd_config_default, started but no sshd_config made: a problem' ($script:Problems.Count -eq 1 -and $script:Problems[0] -match 'sshd_config was not found' -and -not $script:ConfigAfterStart -and $global:Starts.Count -eq 1) ($out + ' | ' + ($script:Problems -join '|'))
# the install's hint for 0x80072F8F (no trusted connection to Windows Update), seen on a real server
$script:Cap = [pscustomobject]@{ Name = 'OpenSSH.Server~~~~0.0.1.0' }; $Source = $null; $LimitAccess = $false
function Add-WindowsCapability { param([switch]$Online, $Name, $Source, [switch]$LimitAccess) throw 'Add-WindowsCapability failed. Error code = 0x80072f8f' }
Reset-Run; $script:Svc = $null
try { Install-SshServer *> $null } catch { }
Check 'install fails with 0x80072f8f: hint names DNS and Windows Update, not the WSUS policy' ($script:Problems.Count -eq 1 -and $script:Problems[0] -match 'resolves internet names' -and $script:Problems[0] -notmatch 'Specify settings for optional component') ($script:Problems -join '|')
function Add-WindowsCapability { param([switch]$Online, $Name, $Source, [switch]$LimitAccess) throw 'Add-WindowsCapability failed. Error code = 0x800f0954' }
Reset-Run; $script:Svc = $null
try { Install-SshServer *> $null } catch { }
Check 'install fails with another code: the WSUS policy hint as before' ($script:Problems.Count -eq 1 -and $script:Problems[0] -match 'Specify settings for optional component') ($script:Problems -join '|')
Remove-Item function:Add-WindowsCapability
# sshd -t needs host keys: with none yet, the test is skipped and says why
$fnTest = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-SshdConfig' }, $true))[0]
. ([scriptblock]::Create(($fnTest.Extent.Text -replace '^function Test-SshdConfig', 'function Test-SshdConfigReal')))
function Get-HostKeyFiles { @() }
$t = Test-SshdConfigReal 'x'
Check 'sshd -t with no host keys yet: skipped, says why' ($t.State -eq 'skipped' -and $t.Text -match 'no host keys yet') $t.Text
# a first install end to end with the real sshd -t check (1.0.3 help, step 5): no host keys, so
# sshd -t is skipped with a warning and the start is the only check; the first start, ssh-keygen -A
# and a second start fail, nothing is put back, sshd is not started a third time and the run stops
$savedTest = ${function:Test-SshdConfig}; $savedNative = ${function:Invoke-Native}; $savedRepair = ${function:Repair-HostKeyAccess}; $savedKeygen = $script:KeygenExe
Set-Item -Path function:Test-SshdConfig -Value ${function:Test-SshdConfigReal}
$global:HostKeys = @()
function Get-HostKeyFiles { @($global:HostKeys) }
$global:Native = New-Object System.Collections.Generic.List[string]
function Invoke-Native { param([string]$FilePath, [string[]]$Arguments) $global:Native.Add((Split-Path -Leaf $FilePath) + ' ' + ($Arguments -join ' ')); if ($FilePath -like '*ssh-keygen*') { $global:HostKeys = @([pscustomobject]@{ Name = 'ssh_host_ed25519_key'; FullName = 'x' }) }; [pscustomobject]@{ ExitCode = 0; Output = @() } }
function Repair-HostKeyAccess { param([switch]$Quiet) $global:Native.Add('repair') }
$script:KeygenExe = 'C:\Windows\System32\OpenSSH\ssh-keygen.exe'
$out = Run-Seed; $global:Starts.Clear(); $global:StartResults = @($false, $false, $true)
$stopped = $false; try { Start-SshService *> $null } catch { if ("$_" -eq 'STOPPED') { $stopped = $true } }
$cfg = @(Get-Content $script:ConfigFile)
Check 'first install, real sshd -t check: skipped with a warning, the first start, ssh-keygen -A and a second start fail, nothing put back, the run stops' ($stopped -and $out -match 'sshd -t could not test the new file' -and $out -match 'no host keys yet' -and ($global:Starts -join ',') -eq 'True,True' -and ($global:Native -join ',') -eq 'ssh-keygen.exe -A,repair' -and -not $script:ConfigBackup -and @(Get-ChildItem -LiteralPath $work -Filter 'sshd_config.bak-*').Count -eq 0 -and ($cfg -contains 'PasswordAuthentication no') -and -not ($cfg -contains '#PasswordAuthentication yes') -and $script:R.PasswordSignIn -eq 'off (key sign-in only)' -and $script:Problems.Count -eq 1 -and $script:Problems[0] -match 'sshd does not start' -and $script:R.Service -eq 'not running, automatic') (($global:Starts -join ',') + ' | ' + ($global:Native -join ',') + ' | ' + ($script:Problems -join '|') + ' | ' + $script:R.PasswordSignIn + ' | ' + $script:R.Service + ' | ' + $out)
Set-Item -Path function:Test-SshdConfig -Value $savedTest; Set-Item -Path function:Invoke-Native -Value $savedNative; Set-Item -Path function:Repair-HostKeyAccess -Value $savedRepair; $script:KeygenExe = $savedKeygen
Set-Item -Path function:Find-OpenSshTool -Value $savedFind; Set-Item -Path function:Start-SshdOnce -Value $savedStart; Set-Item -Path function:Get-HostKeyFiles -Value $savedHk
Set-Item -Path function:Show-SshdEvents -Value $savedEv; Set-Item -Path function:Stop-Run -Value $savedStopRun
Remove-Item function:Get-Service, function:Get-CimInstance
Remove-Item -LiteralPath $script:ConfigFile -Force -ErrorAction SilentlyContinue

# ---- #7 -WhatIf: loading a module prints no "Set Alias" lines; real changes still honour -WhatIf
$modDir = Join-Path $work 'AliasMod'; $null = [System.IO.Directory]::CreateDirectory($modDir)   # New-Item is a stand-in above
Set-Content -LiteralPath (Join-Path $modDir 'AliasMod.psm1') -Value "function Get-AcuThing { 'x' }`nSet-Alias -Name gacu -Value Get-AcuThing`nExport-ModuleMember -Function Get-AcuThing -Alias gacu"
$fnImport = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Import-UsedModules' }, $true))
$probe = Join-Path $work 'whatif-probe.txt'; $savedModulePath = $env:PSModulePath
$runner = Join-Path $work 'whatif-runner.ps1'
function Run-WhatIfProbe { param([bool]$UseFunction, [string]$How)
    # the stand-in module is found by name, as Windows PowerShell finds CimCmdlets
    $q = "'AliasMod'"
    $body = "[CmdletBinding(SupportsShouldProcess = `$true)] param()`n"
    $body += ($fnImport[0].Extent.Text) + "`n"
    $body += "`$script:UsedModules = @($q)`n"
    if ($UseFunction) { $body += "Import-UsedModules`n" } else { $body += "Import-Module $q`n" }
    $body += "'alias=' + [bool](Get-Command gacu -ErrorAction SilentlyContinue)`n"
    $body += "'pref=' + `$WhatIfPreference + ' global=' + `$global:WhatIfPreference`n"
    $body += "New-Item -ItemType File -Path '" + ($probe -replace "'", "''") + "' | Out-Null`n"
    Set-Content -LiteralPath $runner -Value $body
    $env:PSModulePath = $work + [System.IO.Path]::PathSeparator + $savedModulePath
    if ($How -eq 'file') { return (& pwsh -NoLogo -NoProfile -File $runner -WhatIf 2>&1 | Out-String) }
    $cmd = "& ([scriptblock]::Create((Get-Content -Raw -LiteralPath '" + ($runner -replace "'", "''") + "'))) -WhatIf"
    return (& pwsh -NoLogo -NoProfile -Command $cmd 2>&1 | Out-String) }
Check 'Import-UsedModules is in the script and loads CimCmdlets, NetSecurity, Dism and ServerManager' ($fnImport.Count -eq 1 -and (@($script:UsedModules) -contains 'CimCmdlets') -and (@($script:UsedModules) -contains 'NetSecurity') -and (@($script:UsedModules) -contains 'Dism') -and (@($script:UsedModules) -contains 'ServerManager'))
$o = Run-WhatIfProbe $false 'file'
Check 'stand-in module: a plain load under -WhatIf prints Set Alias (the fault)' ($o -match 'What if: .*"Set Alias"') $o
foreach ($how in 'file', 'scriptblock') {
    $o = Run-WhatIfProbe $true $how
    Check "Import-UsedModules under -WhatIf ($how): no Set Alias line, module loaded" (($o -notmatch 'Set Alias') -and ($o -match 'alias=True')) $o
    Check "Import-UsedModules under -WhatIf ($how): -WhatIf still in force after it" (($o -match 'pref=True') -and ($o -match 'What if: .*"Create File"') -and -not (Test-Path -LiteralPath $probe)) $o }
$env:PSModulePath = $savedModulePath
$iImport = First-Call 'Import-UsedModules'
$cim = @($calls | Where-Object { $_.GetCommandName() -like '*-Cim*' -or $_.GetCommandName() -like '*-WindowsCapability' -or $_.GetCommandName() -like '*-NetFirewall*' } | Sort-Object { $_.Extent.StartOffset })
$firstCim = -1; if ($cim.Count) { $firstCim = $cim[0].Extent.StartOffset }
$iWork = First-Call 'Install-SshServer'
Check 'main: modules loaded before the first CIM, capability or firewall command and before the steps' ($iImport -gt 0 -and $firstCim -gt $iImport -and $iWork -gt $iImport) "import=$iImport firstCim=$firstCim install=$iWork"
$wi = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.VariablePath.UserPath -match '^(global:)?(WhatIfPreference|ConfirmPreference)$' }, $true) | Where-Object { $_.Parent -is [System.Management.Automation.Language.AssignmentStatementAst] -and $_.Parent.Left -eq $_ })
$outside = @($wi | Where-Object { $_.Extent.StartOffset -lt $fnImport[0].Extent.StartOffset -or $_.Extent.EndOffset -gt $fnImport[0].Extent.EndOffset })
Check '-WhatIf and -Confirm preferences are set nowhere but in Import-UsedModules' ($wi.Count -gt 0 -and $outside.Count -eq 0) (($outside | ForEach-Object { $_.Extent.Text + '@' + $_.Extent.StartLineNumber }) -join ', ')

# ---- 1.0.3 the login-alert task ($script:AlertCode): every sign-in after the record kept in the
# registry is reported once, however many other sshd events follow it and however long ago it
# was logged. The task's code runs against stand-ins for the event log (newest first unless
# -Oldest, as Get-WinEvent returns them), the registry and Write-EventLog, in a scope of its own.
$alertBad = New-Object System.Collections.Generic.List[string]   # shared by every case below
function New-AlertSim { param($Bookmark)
    $s = @{ Log = New-Object System.Collections.Generic.List[object]; Reg = $null; Alerts = New-Object System.Collections.Generic.List[string]; Bad = $alertBad; Saves = 0; Reads = 0 }
    if ($null -ne $Bookmark) { $s.Reg = @{ LastRecordId = [long]$Bookmark } }
    return $s }
function Add-SimEvent { param($Sim, [long]$Id, [string]$Text, [int]$MinutesAgo = 1, [int]$EventId = 4, [switch]$InProperties)
    $msg = $Text; $props = @()
    if ($InProperties) { $msg = ''; $props = @([pscustomobject]@{ Value = 'sshd' }, [pscustomobject]@{ Value = $Text }) }
    $Sim.Log.Add([pscustomobject]@{ RecordId = $Id; Id = $EventId; TimeCreated = (Get-Date).AddMinutes(-$MinutesAgo); Message = $msg; Properties = $props }) }
function Invoke-AlertSim { param($Sim)
    $AlertSim = $Sim
    function Test-Path { param($Path) if ($Path -ne 'HKLM:\SOFTWARE\SSHLoginAlert') { $AlertSim.Bad.Add("Test-Path $Path") }; return ($null -ne $AlertSim.Reg) }
    function New-Item { param($Path, [switch]$Force) if ($null -eq $AlertSim.Reg) { $AlertSim.Reg = @{} } }
    function Get-ItemProperty { param($Path, $Name) if ($AlertSim.Reg -and $AlertSim.Reg.ContainsKey($Name)) { [pscustomobject]@{ $Name = $AlertSim.Reg[$Name] } } }
    function New-ItemProperty { param($Path, $Name, $Value, $PropertyType, [switch]$Force) if ($Name -ne 'LastRecordId' -or $PropertyType -ne 'QWord') { $AlertSim.Bad.Add("New-ItemProperty $Name $PropertyType") }; $AlertSim.Reg[$Name] = [long]$Value; $AlertSim.Saves++ }
    function Write-EventLog { param($LogName, $Source, $EventId, $EntryType, $Message) if ($LogName -ne 'Application' -or $Source -ne 'SSHLoginAlert' -or $EventId -ne 1000 -or $EntryType -ne 'Warning') { $AlertSim.Bad.Add("Write-EventLog $LogName $Source $EventId $EntryType") }; $AlertSim.Alerts.Add($Message) }
    function Get-WinEvent { param([string]$LogName, [hashtable]$FilterHashtable, [string]$FilterXPath, [long]$MaxEvents = 0, [switch]$Oldest)
        $wantId = $null; $after = $null; $since = $null
        if ($FilterHashtable) { $LogName = $FilterHashtable['LogName']; $wantId = $FilterHashtable['Id']; $since = $FilterHashtable['StartTime'] }
        if ($FilterXPath) {
            if ($FilterXPath -notmatch '^\*\[System\[\(EventID=(\d+)\) and \(EventRecordID>(\d+)\)\]\]$') { $AlertSim.Bad.Add("XPath $FilterXPath"); return }
            $wantId = [int]$Matches[1]; $after = [long]$Matches[2]; $AlertSim.Reads++ }
        if ($LogName -ne 'OpenSSH/Operational') { $AlertSim.Bad.Add("log $LogName"); return }
        $out = @($AlertSim.Log | Where-Object { ($null -eq $wantId -or $_.Id -eq $wantId) -and ($null -eq $after -or $_.RecordId -gt $after) -and ($null -eq $since -or $_.TimeCreated -ge $since) } | Sort-Object RecordId)
        if (-not $Oldest) { [array]::Reverse($out) }
        if ($MaxEvents -gt 0) { $out = @($out | Select-Object -First $MaxEvents) }
        $out }
    & ([scriptblock]::Create($script:AlertCode)) }
function Get-SimLast { param($Sim) if ($Sim.Reg -and $Sim.Reg.ContainsKey('LastRecordId')) { return [long]$Sim.Reg['LastRecordId'] }; return $null }
$signIn = 'Accepted publickey for admin from 192.0.2.10 port 50000 ssh2: ED25519 SHA256:example'
$noise = 'Connection closed by 192.0.2.20 port 50001 [preauth]'
# the case the review found: a sign-in, then 699 other sshd events before the task reads the log
$sim = New-AlertSim 1000
Add-SimEvent $sim 1001 $signIn
for ($i = 1002; $i -le 1700; $i++) { Add-SimEvent $sim $i $noise }
Invoke-AlertSim $sim *> $null
Check 'login alert: a sign-in followed by 699 other sshd events is reported' ($sim.Alerts.Count -eq 1 -and $sim.Alerts[0] -match '^SSH sign-in on .* UTC: Accepted publickey for admin from 192\.0\.2\.10 ' -and (Get-SimLast $sim) -eq 1700) ("alerts=$($sim.Alerts.Count) last=$(Get-SimLast $sim) " + ($sim.Alerts -join '|'))
Check 'login alert: the log read oldest first, 500 at a time, the record saved after each batch' ($sim.Reads -eq 2 -and $sim.Saves -ge 2) "reads=$($sim.Reads) saves=$($sim.Saves)"
$sim.Alerts.Clear(); Invoke-AlertSim $sim *> $null
Check 'login alert: the next run with nothing new reports nothing and keeps the record' ($sim.Alerts.Count -eq 0 -and (Get-SimLast $sim) -eq 1700) "alerts=$($sim.Alerts.Count) last=$(Get-SimLast $sim)"
Add-SimEvent $sim 1701 $noise; Add-SimEvent $sim 1702 ($signIn -replace 'admin', 'second')
Invoke-AlertSim $sim *> $null
Check 'login alert: a later sign-in is reported once, the earlier one not again' ($sim.Alerts.Count -eq 1 -and $sim.Alerts[0] -match 'for second from' -and (Get-SimLast $sim) -eq 1702) ("last=$(Get-SimLast $sim) " + ($sim.Alerts -join '|'))
# sign-ins spread over three batches, each reported once and in order
$sim = New-AlertSim 10
for ($i = 11; $i -le 1260; $i++) { $t = $noise; if ($i -eq 11) { $t = $signIn -replace 'admin', 'one' } elseif ($i -eq 600) { $t = $signIn -replace 'admin', 'two' } elseif ($i -eq 1260) { $t = $signIn -replace 'admin', 'three' }; Add-SimEvent $sim $i $t }
Invoke-AlertSim $sim *> $null
Check 'login alert: sign-ins in three batches of events each reported once, in order' ($sim.Alerts.Count -eq 3 -and $sim.Alerts[0] -match 'for one ' -and $sim.Alerts[1] -match 'for two ' -and $sim.Alerts[2] -match 'for three ' -and $sim.Reads -eq 3 -and (Get-SimLast $sim) -eq 1260) ("reads=$($sim.Reads) last=$(Get-SimLast $sim) " + ($sim.Alerts -join '|'))
# a sign-in logged more than an hour before the task reads the log (no event since to start it)
$sim = New-AlertSim 50
Add-SimEvent $sim 51 $signIn 180; Add-SimEvent $sim 52 $noise 120
Invoke-AlertSim $sim *> $null
Check 'login alert: a sign-in logged three hours before the run is still reported' ($sim.Alerts.Count -eq 1 -and (Get-SimLast $sim) -eq 52) ("alerts=$($sim.Alerts.Count) last=$(Get-SimLast $sim)")
# no record kept: only the last hour, as before
$sim = New-AlertSim $null
Add-SimEvent $sim 1 ($signIn -replace 'admin', 'old') 180; Add-SimEvent $sim 2 $noise 170; Add-SimEvent $sim 3 ($signIn -replace 'admin', 'new') 10; Add-SimEvent $sim 4 $noise 5
Invoke-AlertSim $sim *> $null
Check 'login alert: no record kept: the sign-ins of the last hour only' ($sim.Alerts.Count -eq 1 -and $sim.Alerts[0] -match 'for new ' -and (Get-SimLast $sim) -eq 4) ("last=$(Get-SimLast $sim) " + ($sim.Alerts -join '|'))
$sim = New-AlertSim 0
Add-SimEvent $sim 7 $signIn 180
Invoke-AlertSim $sim *> $null
Check 'login alert: no record and nothing in the last hour: nothing reported, nothing read' ($sim.Alerts.Count -eq 0 -and $sim.Reads -eq 0 -and (Get-SimLast $sim) -eq 0) ("reads=$($sim.Reads) last=$(Get-SimLast $sim)")
# the log cleared: its numbers start again below the record kept
$sim = New-AlertSim 9000
Add-SimEvent $sim 1 $noise 3; Add-SimEvent $sim 2 $signIn 2; Add-SimEvent $sim 3 $noise 1
Invoke-AlertSim $sim *> $null
Check 'login alert: log cleared (numbers below the record): its sign-ins reported' ($sim.Alerts.Count -eq 1 -and (Get-SimLast $sim) -eq 3) ("alerts=$($sim.Alerts.Count) last=$(Get-SimLast $sim)")
# what is and is not a sign-in
$sim = New-AlertSim 100
Add-SimEvent $sim 101 'Failed password for admin from 192.0.2.30 port 50002 ssh2'
Add-SimEvent $sim 102 $signIn -EventId 2
Add-SimEvent $sim 103 'Accepted password for admin from 192.0.2.40 port 50003 ssh2' -InProperties
Invoke-AlertSim $sim *> $null
Check 'login alert: failed sign-ins and other event IDs raise nothing; text read from the properties' ($sim.Alerts.Count -eq 1 -and $sim.Alerts[0] -match 'UTC: sshd Accepted password for admin from 192\.0\.2\.40 ' -and (Get-SimLast $sim) -eq 103) ("last=$(Get-SimLast $sim) " + ($sim.Alerts -join '|'))
Check 'login alert: every query, registry write and event the task made in these runs is one the stand-ins know' ($alertBad.Count -eq 0) ($alertBad -join '|')
# ---- 1.0.3: a C:\ProgramData\ssh that is already there and that others can change is not used.
# Accounts by SID (Get-SidName shows the SID where it cannot be translated, as here). Access masks:
# full control 0x1F01FF, read and execute 0x1200A9, the "create folders / append data" entry that
# C:\ProgramData gives Users on subfolders 0x116, GENERIC_ALL 0x10000000, GENERIC_READ and
# GENERIC_EXECUTE 0xA0000000, GENERIC_WRITE 0x40000000.
$sy = 'S-1-5-18'; $ba = 'S-1-5-32-544'; $au = 'S-1-5-11'; $users = 'S-1-5-32-545'; $co = 'S-1-3-0'
$ti = 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'; $u1 = 'S-1-5-21-1000-1000-1000-1001'
$F = 2032127; $RX = 1179817
function Rule { param([string]$Sid, [long]$Mask, [bool]$Allow = $true) New-Object psobject -Property @{ Sid = $Sid; Allow = $Allow; Mask = $Mask } }
$sshdOwn = @((Rule $sy $F), (Rule $ba $F), (Rule $au $RX))
$fromProgramData = @((Rule $sy $F), (Rule $ba $F), (Rule $co 268435456), (Rule $users $RX), (Rule $users 278))
Check 'folder ACL: as sshd makes it, nothing wrong' ($null -eq (Get-FolderAclProblem $ba $sshdOwn))
Check 'folder ACL: owned by SYSTEM or TrustedInstaller, nothing wrong' ($null -eq (Get-FolderAclProblem $sy $sshdOwn) -and $null -eq (Get-FolderAclProblem $ti ($sshdOwn + (Rule $ti $F))))
$why = Get-FolderAclProblem $u1 (@((Rule $u1 $F)) + $fromProgramData)
Check 'folder ACL: made by a standard user, owner and both accounts named, CREATOR OWNER not' ($why -match "^owned by $u1" -and $why -match "open to changes by $u1" -and $why -match "open to changes by $users" -and $why -notmatch 'S-1-3-0') $why
$why = Get-FolderAclProblem $ba $fromProgramData
Check 'folder ACL: made by hand by an admin, inheriting from C:\ProgramData: Users named' ($why -eq "open to changes by $users") $why
Check 'folder ACL: owned by another account, permissions as sshd makes them: named' ((Get-FolderAclProblem $u1 $sshdOwn) -eq "owned by $u1")
Check 'folder ACL: owner unreadable: named' ((Get-FolderAclProblem '' $sshdOwn) -eq 'owned by an unknown account')
Check 'folder ACL: GENERIC_READ and GENERIC_EXECUTE (negative Int32) for Users: nothing wrong' ($null -eq (Get-FolderAclProblem $ba ($sshdOwn + (Rule $users ([long]2684354560 - [long]4294967296)))))
Check 'folder ACL: GENERIC_WRITE for Authenticated Users: named' ((Get-FolderAclProblem $ba ($sshdOwn + (Rule $au 1073741824))) -eq "open to changes by $au")
Check 'folder ACL: a deny entry changes nothing' ($null -eq (Get-FolderAclProblem $ba ($sshdOwn + (Rule 'S-1-1-0' $F $false))))
$missed = @(0x2, 0x4, 0x10, 0x40, 0x100, 0x10000, 0x40000, 0x80000, 0x10000000 | Where-Object { $null -eq (Get-FolderAclProblem $ba ($sshdOwn + (Rule $users ($RX + $_)))) })
Check 'folder ACL: each right beyond read and execute named (write, append, attributes, delete child, delete, permissions, owner, all)' ($missed.Count -eq 0) ($missed -join ',')
# Get-SshFolderProblem on a real folder, with a stand-in for Get-Acl (Windows only)
function New-FakeAcl { param([string]$Owner, $Rules)
    $o = [pscustomobject]@{ Owner = $Owner; Aces = @($Rules | ForEach-Object { $m = [long]$_.Mask; if ($m -gt 2147483647) { $m -= [long]4294967296 }
        $t = 'Deny'; if ($_.Allow) { $t = 'Allow' }
        [pscustomobject]@{ IdentityReference = [pscustomobject]@{ Value = $_.Sid }; AccessControlType = $t; FileSystemRights = [int]$m } }) }
    $o | Add-Member -MemberType ScriptMethod -Name GetOwner -Value { param($Type) [pscustomobject]@{ Value = $this.Owner } }
    $o | Add-Member -MemberType ScriptMethod -Name GetAccessRules -Value { param($Explicit, $Inherited, $Type) $this.Aces }
    return $o }
function Get-Acl { param($LiteralPath) if ($global:AclThrows) { throw 'Access is denied.' }; $global:AclRead++; return $global:FakeAcl }
$savedSshDir = $script:SshDir
$script:SshDir = Join-Path $work 'ProgramData-ssh'; $global:AclThrows = $false; $global:AclRead = 0
Check 'folder not there: nothing wrong, permissions not read' ($null -eq (Get-SshFolderProblem) -and $global:AclRead -eq 0)
$null = [System.IO.Directory]::CreateDirectory($script:SshDir)
$global:FakeAcl = New-FakeAcl $ba $sshdOwn
Check 'folder as sshd makes it: nothing wrong' ($null -eq (Get-SshFolderProblem) -and $global:AclRead -eq 1)
$global:FakeAcl = New-FakeAcl $u1 (@((Rule $u1 $F)) + $fromProgramData)
$why = Get-SshFolderProblem
Check 'folder made by a standard user: named from its ACL, CREATOR OWNER passed over' ($why -match "^owned by $u1, open to changes by $u1, open to changes by $users$") $why
$global:FakeAcl = New-FakeAcl $ba ($sshdOwn + (Rule $users ([long]2684354560)))
Check 'folder with a GENERIC_READ entry read back as a negative Int32: nothing wrong' ($null -eq (Get-SshFolderProblem))
$global:AclThrows = $true
Check 'folder permissions unreadable: named' ((Get-SshFolderProblem) -eq 'its permissions cannot be read')
$real = $script:SshDir; $script:SshDir = Join-Path $work 'ProgramData-ssh-link'
$null = [System.IO.Directory]::CreateSymbolicLink($script:SshDir, $real)
Check 'folder is a link to another one: named before its permissions are read' ((Get-SshFolderProblem) -eq 'it is a link (a junction or symbolic link) to another place')
[System.IO.Directory]::Delete($real)
Check 'folder is a link that points nowhere: named' ((Get-SshFolderProblem) -eq 'it is a link (a junction or symbolic link) to another place')
[System.IO.File]::Delete($script:SshDir); $null = [System.IO.Directory]::CreateDirectory($real); $script:SshDir = $real; $global:AclThrows = $false
# Assert-SshFolder: the run stops, and no default log is written into the folder
Set-Item -Path function:Assert-SshFolder -Value ${function:Assert-SshFolderReal}
$savedStopRun = ${function:Stop-Run}
function Stop-Run { param($Message, $Stage) $global:Stop = @{ Message = $Message; Stage = $Stage }; throw 'STOPPED' }
Reset-Run; $script:SshDirOpen = ''; $script:LogWarned = $false; $global:Stop = $null
$global:FakeAcl = New-FakeAcl $ba $sshdOwn
Assert-SshFolder 'precheck' 'Nothing was changed.'
Check 'Assert-SshFolder, folder as sshd makes it: carries on' ($null -eq $global:Stop -and -not $script:SshDirOpen)
$global:FakeAcl = New-FakeAcl $u1 (@((Rule $u1 $F)) + $fromProgramData)
try { Assert-SshFolder 'precheck' 'Nothing was changed.' } catch { if ("$_" -ne 'STOPPED') { throw } }
$msg = [string]$global:Stop.Message
Check 'Assert-SshFolder, folder made by a standard user: the run stops, saying why and what to do' ($global:Stop.Stage -eq 'precheck' -and $msg.StartsWith($script:SshDir + ' is not safe to use: owned by ' + $u1) -and $msg -match 'administrators_authorized_keys' -and $msg -match 'add its own key or turn password sign-in back on' -and $msg -match 'stop sshd \(net stop sshd\); rename the folder aside \(ren C:\\ProgramData\\ssh ssh\.untrusted\)' -and $msg -match 'run this script again at once, which makes a new folder as sshd makes it' -and $msg -match 'leave its host keys there' -and $msg -notmatch 'takeown|icacls' -and $msg -match '-Help \(NOTES\)' -and $msg.EndsWith('Nothing was changed.')) $msg
$defLog = Join-Path (Join-Path $script:SshDir 'logs') 'Install-OpenSSHServer-errors.log'
$out = (Test-LogReady $defLog $true 6>&1 | Out-String)
Check 'no default log is written into a folder that is not safe to use, and the run says so once' ($out -match 'False' -and $out -match 'No log is written in' -and -not (Test-Path -LiteralPath (Join-Path $script:SshDir 'logs')) -and ((Test-LogReady $defLog $true 6>&1 | Out-String) -notmatch 'No log is written')) $out
Check 'a log named on the command line is still written' ((Test-LogReady (Join-Path $work 'named-errors.log') $false) -eq $true)
# The folder is checked before each default log entry, also on a stop before the precheck (bad
# arguments, no capability, no -Source), when nothing has found it unsafe yet. An administrator's
# run, so without that check the logs folder would be made, or written into when it is there.
$savedIsAdmin = $script:IsAdmin; $script:IsAdmin = $true
$script:SshDirOpen = ''; $script:LogWarned = $false
$global:FakeAcl = New-FakeAcl $u1 (@((Rule $u1 $F)) + $fromProgramData)
$out = (Test-LogReady $defLog $true 6>&1 | Out-String)
Check 'default log, folder not checked yet and not safe to use: no logs folder made, the reason kept' ($out -match 'False' -and $out -match 'No log is written in' -and $script:SshDirOpen -match "^owned by $u1" -and -not (Test-Path -LiteralPath (Join-Path $script:SshDir 'logs'))) $out
$logsDir = Join-Path $script:SshDir 'logs'
$null = [System.IO.Directory]::CreateDirectory($logsDir)
$script:SshDirOpen = ''; $script:LogWarned = $false; $script:AuditWritten = $false
$script:ErrorPath = $defLog; $script:ErrorDefault = $true
$script:AuditPath = Join-Path $logsDir 'Install-OpenSSHServer-audit.log'; $script:AuditDefault = $true
$null = (Write-ErrorEntry '-DefaultShell Bash: use None, WindowsPowerShell or PowerShell7. Nothing was changed.' 'args' 6>&1 | Out-String)
$null = (Write-AuditEntry 'FAILED' 'args' 6>&1 | Out-String)
$written = @(Get-ChildItem -LiteralPath $logsDir -Force)
Check 'a stop at args, folder not safe to use and its logs folder there: no error or audit line written' ($written.Count -eq 0 -and $script:SshDirOpen) (($written | ForEach-Object { $_.Name }) -join ',')
$script:SshDirOpen = ''; $script:LogWarned = $false; $script:AuditWritten = $false
$global:FakeAcl = New-FakeAcl $ba $sshdOwn
$null = (Write-ErrorEntry 'example problem' 'args' 6>&1 | Out-String)
$null = (Write-AuditEntry 'FAILED' 'args' 6>&1 | Out-String)
Check 'a stop at args, folder as sshd makes it: the error and audit lines written in its logs folder' ((Test-Path -LiteralPath $defLog) -and (Test-Path -LiteralPath $script:AuditPath) -and -not $script:SshDirOpen)
[System.IO.Directory]::Delete($logsDir, $true)
$script:ErrorPath = $null; $script:AuditPath = $null; $script:ErrorDefault = $false; $script:AuditDefault = $false; $script:AuditWritten = $false
# Initialize-SshFolder itself (elsewhere the suite uses a stand-in): a folder it makes gets sshd's
# permissions and Administrators as its owner, then is checked; one that is already there is
# checked too, because another account may have made it after the last Assert-SshFolder.
$fnInit = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Initialize-SshFolder' }, $true))[0]
. ([scriptblock]::Create(($fnInit.Extent.Text -replace '^function Initialize-SshFolder', 'function Initialize-SshFolderReal')))
$savedInit = ${function:Initialize-SshFolder}; $savedNative = ${function:Invoke-Native}
# the real New-Item (the default-shell cases above left a stand-in that makes nothing)
$savedNewItem = ${function:New-Item}; if ($savedNewItem) { Remove-Item function:New-Item }
Set-Item -Path function:Initialize-SshFolder -Value ${function:Initialize-SshFolderReal}
$global:Native = New-Object System.Collections.Generic.List[string]; $global:NativeFail = ''; $global:NativePlant = $false
function Invoke-Native { param([string]$FilePath, [string[]]$Arguments)
    $line = (Split-Path -Leaf $FilePath) + ' ' + ($Arguments -join ' '); $global:Native.Add($line)
    if ($global:NativePlant) { $global:NativePlant = $false; [System.IO.File]::WriteAllText((Join-Path $script:SshDir 'administrators_authorized_keys'), 'planted') }
    $code = 0; if ($global:NativeFail -and $line -match $global:NativeFail) { $code = 5 }
    [pscustomobject]@{ ExitCode = $code; Output = @('Access is denied.') } }
$fresh = Join-Path $work 'ProgramData-ssh-new'; $script:SshDir = $fresh
$script:SshDirOpen = ''; $global:Stop = $null; $global:FakeAcl = New-FakeAcl $ba $sshdOwn; $n0 = $global:AclRead
Initialize-SshFolder
Check 'Initialize-SshFolder, no folder: made with sshd''s permissions, Administrators made its owner, then checked' ((Test-Path -LiteralPath $fresh) -and $global:Native.Count -eq 2 -and $global:Native[0] -eq "icacls.exe $fresh /inheritance:r /grant *S-1-5-18:(OI)(CI)F /grant *S-1-5-32-544:(OI)(CI)F /grant *S-1-5-11:(OI)(CI)RX" -and $global:Native[1] -eq "icacls.exe $fresh /setowner *S-1-5-32-544" -and $global:AclRead -eq $n0 + 1 -and $null -eq $global:Stop -and -not $script:SshDirOpen) ($global:Native -join ' | ')
$global:Native.Clear(); $n0 = $global:AclRead
Initialize-SshFolder
Check 'Initialize-SshFolder, folder there and safe: left as it is, checked again' ($global:Native.Count -eq 0 -and $global:AclRead -eq $n0 + 1 -and $null -eq $global:Stop) ($global:Native -join ' | ')
$global:FakeAcl = New-FakeAcl $u1 (@((Rule $u1 $F)) + $fromProgramData)
try { Initialize-SshFolder } catch { if ("$_" -ne 'STOPPED') { throw } }
$msg = [string]$global:Stop.Message
Check 'Initialize-SshFolder, folder made by another account since the last check: the run stops, nothing written' ($global:Stop.Stage -eq 'folder' -and $msg.StartsWith($fresh + ' is not safe to use: owned by ' + $u1) -and $msg.EndsWith('Nothing was written into it.') -and $script:SshDirOpen -match "^owned by $u1" -and $global:Native.Count -eq 0) $msg
$global:Stop = $null; $script:SshDirOpen = ''
$err = ''; try { Initialize-SshFolder -NoStop } catch { $err = "$_" }
Check 'Initialize-SshFolder -NoStop (for a log), folder not safe to use: throws, does not stop the run' ($err -eq ($fresh + ' is not safe to use: owned by ' + $u1 + ', open to changes by ' + $u1 + ', open to changes by ' + $users + '.') -and $null -eq $global:Stop -and $script:SshDirOpen) $err
[System.IO.Directory]::Delete($fresh, $true); $global:Native.Clear(); $script:SshDirOpen = ''; $global:Stop = $null
$global:FakeAcl = New-FakeAcl $ba $sshdOwn; $global:NativePlant = $true
try { Initialize-SshFolder } catch { if ("$_" -ne 'STOPPED') { throw } }
Check 'Initialize-SshFolder, a file put in the folder before its permissions were set: the run stops' ($global:Stop.Stage -eq 'folder' -and [string]$global:Stop.Message -match ' is not safe to use: something was put in it while this run made it\. ') ([string]$global:Stop.Message)
[System.IO.Directory]::Delete($fresh, $true); $global:Native.Clear(); $script:SshDirOpen = ''; $global:Stop = $null; $global:NativeFail = '/setowner'
$err = ''; try { Initialize-SshFolder } catch { $err = "$_" }
Check 'Initialize-SshFolder, the owner cannot be set: an error naming why, the folder not used' ($err -match '^icacls could not make Administrators the owner of ' -and $null -eq $global:Stop) $err
$global:NativeFail = ''
$ni = @($fnInit.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'New-Item' }, $true))
Check 'Initialize-SshFolder makes the folder without -Force, so one made meanwhile is not taken over' ($ni.Count -eq 1 -and @($ni[0].CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -eq 'Force' }).Count -eq 0) (($ni | ForEach-Object { $_.Extent.Text }) -join ' | ')
[System.IO.Directory]::Delete($fresh, $true); $global:Native.Clear(); $script:SshDirOpen = ''; $script:LogWarned = $false
$freshLog = Join-Path (Join-Path $fresh 'logs') 'Install-OpenSSHServer-errors.log'
$ok = Test-LogReady $freshLog $true
Check 'default log with no folder yet: the folder made as sshd makes it, then its logs folder' ($ok -eq $true -and (Test-Path -LiteralPath (Join-Path $fresh 'logs')) -and @($global:Native | Where-Object { $_ -match '/setowner' }).Count -eq 1) ($global:Native -join ' | ')
Set-Item -Path function:Initialize-SshFolder -Value $savedInit; Set-Item -Path function:Invoke-Native -Value $savedNative
if ($savedNewItem) { Set-Item -Path function:New-Item -Value $savedNewItem }
$script:IsAdmin = $savedIsAdmin; $script:SshDir = $real
# -Help (NOTES, Folder): the folder is not given back where it is, because the account the run
# named could still add a link to it, make itself its owner again or keep a handle open while a
# repair in place runs (correctness evaluations of the owner-decision build, round 2, and before
# merge, round 1). The repair stops sshd, renames the folder aside, which goes into nothing in
# it, runs the script, which makes a new folder as sshd makes it, and only then takes checked
# text from the renamed folder. No command in the repair goes through what is in the folder or
# sets a permission by hand (takeown, icacls, dir, rmdir, del, move, copy), and there is no
# answer letter of one Windows language (/D Y).
$helpText = (Show-Help 6>&1 | Out-String)
$helpFlat = $helpText -replace '\s+', ' '
$iFix = $helpText.IndexOf('Putting it right'); $iEnd = $helpText.IndexOf('Login alert.')
$iStop = $helpText.IndexOf('net stop sshd'); $iRen = $helpText.IndexOf('ren C:\ProgramData\ssh ssh.untrusted')
$iRunAgain = $helpText.IndexOf('Run this script again at once'); $iTakeOld = $helpText.IndexOf('Take from the renamed folder only')
$fixCmds = @(); if ($iFix -ge 0 -and $iEnd -gt $iFix) { $fixCmds = @(($helpText.Substring($iFix, $iEnd - $iFix) -split "`n") | Where-Object { $_ -match '^\s*(takeown|icacls|dir|rmdir|rd|del|erase|move|copy|xcopy|robocopy|mkdir|md)\s.*[A-Za-z]:\\' }) }
Check 'help: the repair stops sshd, renames the folder aside, runs the script, then takes only checked text from the renamed folder, and no command in it goes through what is in the folder' ($iFix -gt 0 -and $iStop -gt $iFix -and $iRen -gt $iStop -and $iRunAgain -gt $iRen -and $iTakeOld -gt $iRunAgain -and $iEnd -gt $iTakeOld -and $fixCmds.Count -eq 0 -and $helpText -notmatch '/D Y') ("fix=$iFix stop=$iStop ren=$iRen run=$iRunAgain take=$iTakeOld end=$iEnd cmds=" + ($fixCmds -join ' | '))
# Nothing comes back from the renamed folder as a file: a key file given with -PublicKeyFile from
# there would make its keys trusted again, and a host key another account holds a copy of would
# let that account pose as this server.
Check 'help: from the renamed folder only checked text is taken, never a file: no -PublicKeyFile into it, its host keys left there' ($helpFlat -match 'only as text, never as a file' -and $helpFlat -match 'never with -PublicKeyFile pointing into the renamed folder' -and $helpFlat -match 'Leave its host keys there') ''
# The new folder is made by the script (Initialize-SshFolder, cases above: /inheritance:r, full
# control for SYSTEM and Administrators, read and execute for Authenticated Users, Administrators
# its owner, then the check), not by hand. No command in the help has a plain /grant, which adds
# to what an account already has (correctness evaluation of the owner-decision build, round 2).
$plainGrant = @(($helpText -split "`n") | Where-Object { $_ -match '^\s*(icacls|")' -and $_ -match '/grant(?!:r)' })
Check 'help: step 3 says the script makes the new folder as sshd makes it (SYSTEM and Administrators full control, Authenticated Users read and execute, nothing inherited), and no command in the help has a plain /grant' ($helpFlat -match 'the script makes it right after the install step as sshd makes it: owned by Administrators, full control for SYSTEM and Administrators, read and execute for Authenticated Users, nothing else and nothing inherited' -and $plainGrant.Count -eq 0) ('plain=' + ($plainGrant -join ' | '))
Check 'help: why the run stops at such a folder (an account that can write there can add its key or turn password sign-in on)' ($helpFlat -match 'can add its own key there, or turn password sign-in back on' -and $helpFlat -match 'older OpenSSH install' -and $helpFlat -match 'made by hand with mkdir' -and $helpFlat -match 'copied or restored from another computer')
$script:SshDirOpen = ''; $script:LogWarned = $false
Set-Item -Path function:Stop-Run -Value $savedStopRun
Remove-Item function:Get-Acl; $script:SshDir = $savedSshDir
# in the main block: checked before anything is changed, and again right after the install
$asserts = @($calls | Where-Object { $_.GetCommandName() -eq 'Assert-SshFolder' } | Sort-Object { $_.Extent.StartOffset })
$iHk = First-Call 'Test-HostKeys'
Check 'main: the folder checked before the install, and again after it before the host keys and the key file' ($asserts.Count -eq 2 -and $asserts[0].Extent.StartOffset -lt $iInst -and $asserts[0].Extent.Text -match "'precheck'" -and $asserts[1].Extent.StartOffset -gt $iInst -and $asserts[1].Extent.StartOffset -lt $iHk -and $iHk -lt $iKeys) (($asserts | ForEach-Object { $_.Extent.StartLineNumber }) -join ',')

# 1.0.3, from the evaluation of the owner-decision build: on a first install the folder is
# usually not there at the check after the install step, so another account could make it after
# that check and put its own key file or sshd_config in it. The folder is now made right after
# that check (New-SshFolder), and checked again right before each write into it and before sshd
# is started or restarted (Initialize-SshFolder).
$iNew = First-Call 'New-SshFolder'
Check 'main: the folder made, when it is not there, right after the check that follows the install, before the host keys' ($asserts.Count -eq 2 -and $iNew -gt $asserts[1].Extent.StartOffset -and $iNew -lt $iHk) "assert=$($asserts[1].Extent.StartOffset) new=$iNew hostkeys=$iHk"
# Each write into the folder in these steps, and each start or restart of sshd, comes after an
# Initialize-SshFolder in a block that holds it, so that check runs first on every way to it.
$writeCmds = @('Set-AdminOnlyAcl', 'Write-TextLines', 'Copy-Item', 'Remove-Item', 'Invoke-Native', 'Start-SshdOnce', 'Restart-Service')
function Get-UncheckedWrite { param([string]$Fn)
    $f = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Fn }, $true))[0]
    $inits = @($f.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Initialize-SshFolder' }, $true))
    $writes = @($f.FindAll({ param($n) ($n -is [System.Management.Automation.Language.CommandAst] -and $writeCmds -contains $n.GetCommandName()) -or ($n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and "$($n.Member)" -eq 'WriteAllText') }, $true))
    $left = @()
    foreach ($w in $writes) {
        $ok = $false
        foreach ($c in $inits) {
            $stmt = $c.Parent
            while ($stmt -and -not ($stmt.Parent -is [System.Management.Automation.Language.NamedBlockAst] -or $stmt.Parent -is [System.Management.Automation.Language.StatementBlockAst])) { $stmt = $stmt.Parent }
            if (-not $stmt) { continue }
            $blk = $stmt.Parent
            if ($stmt.Extent.EndOffset -le $w.Extent.StartOffset -and $blk.Extent.StartOffset -le $w.Extent.StartOffset -and $blk.Extent.EndOffset -ge $w.Extent.EndOffset) { $ok = $true; break } }
        if (-not $ok) { $left += (($w.Extent.Text -replace '\s+', ' ') + ' (line ' + $w.Extent.StartLineNumber + ')') } }
    return @{ Writes = $writes.Count; Left = $left } }
foreach ($case in @(
        @('Repair-HostKeyAccess', 'a host key limited'),
        @('Add-AdminKeys', 'the key file written or limited'),
        @('Update-SshdConfig', 'sshd_config made, its candidate, backup and new text written, banner.txt written'),
        @('Start-SshService', 'sshd started, ssh-keygen -A run, sshd_config put back'),
        @('Restart-SshServer', 'sshd restarted, sshd_config put back'))) {
    $u = Get-UncheckedWrite $case[0]
    Check ($case[0] + ': ' + $case[1] + ' only after the folder is checked') ($u.Writes -gt 0 -and $u.Left.Count -eq 0) ("writes=$($u.Writes) unchecked: " + ($u.Left -join ' | ')) }
# New-SshFolder: made when it is not there, checked again when it is; nothing made under -WhatIf,
# before OpenSSH Server is installed, or when declined at -Confirm
$newDir = Join-Path $work 'ProgramData-ssh-early'; $savedSshDir = $script:SshDir; $script:SshDir = $newDir
$global:InitSeen = New-Object System.Collections.Generic.List[string]
function Invoke-NewSshFolder { param([switch]$WhatIf, [switch]$Pending, [string]$Decline)
    Reset-Run; $script:IsWhatIf = [bool]$WhatIf; $script:Pending = [bool]$Pending; $global:Decline = $Decline; $global:InitSeen.Clear()
    $o = & {
        function Initialize-SshFolder { param([switch]$NoStop) $global:InitSeen.Add([string](Test-Path -LiteralPath $script:SshDir)); $null = [System.IO.Directory]::CreateDirectory($script:SshDir) }
        New-SshFolder 6>&1 | Out-String }
    Reset-Run
    return ($o -replace '\s+', ' ') }
$o = Invoke-NewSshFolder
Check 'New-SshFolder, no folder after the install step: made at once (Initialize-SshFolder), and said' (($global:InitSeen -join ',') -eq 'False' -and (Test-Path -LiteralPath $newDir) -and $o -match ('Made ' + [regex]::Escape($newDir) + ' as sshd makes it')) ($o + ' | ' + ($global:InitSeen -join ','))
$o = Invoke-NewSshFolder
Check 'New-SshFolder, folder there: checked again (it may have appeared since the check), nothing said' (($global:InitSeen -join ',') -eq 'True' -and $o -notmatch 'Made ') ($o + ' | ' + ($global:InitSeen -join ','))
[System.IO.Directory]::Delete($newDir, $true)
$seen = @()
foreach ($how in @(@{ WhatIf = $true }, @{ Pending = $true }, @{ Decline = 'Make it as sshd makes it*' })) { $null = Invoke-NewSshFolder @how; $seen += ([string]$global:InitSeen.Count + '/' + [string](Test-Path -LiteralPath $newDir)) }
Check 'New-SshFolder: nothing made under -WhatIf, before OpenSSH Server is installed, or when declined at -Confirm' (($seen -join ',') -eq '0/False,0/False,0/False') ($seen -join ',')
$script:SshDir = $savedSshDir
# The two ways the evaluation showed, with the real Initialize-SshFolder and a folder another
# account made after the check that follows the install step (a stand-in for Get-Acl reads its
# owner): the run stops before the key file is limited, before sshd_config is rewritten, and
# before sshd is started.
$global:Limited = New-Object System.Collections.Generic.List[string]; $global:FakeStartMode = 'Auto'
function Invoke-InOpenFolder { param([scriptblock]$Step)
    $global:Stop = $null; $global:Limited.Clear()
    $global:FakeAcl = New-FakeAcl $u1 (@((Rule $u1 $F)) + $fromProgramData)
    return (& {
        function Get-Acl { param($LiteralPath) return $global:FakeAcl }
        function Stop-Run { param($Message, $Stage) $global:Stop = @{ Message = $Message; Stage = $Stage }; throw 'STOPPED' }
        function Initialize-SshFolder { param([switch]$NoStop) Initialize-SshFolderReal -NoStop:$NoStop }
        function Set-AdminOnlyAcl { param($Path) $global:Limited.Add($Path); return $null }
        function Get-AclProblem { param($Path) return 'owned by another account' }
        function Get-CimInstance { param($ClassName, $Filter, $ErrorAction) [pscustomobject]@{ StartMode = $global:FakeStartMode; PathName = 'C:\Windows\System32\OpenSSH\sshd.exe' } }
        function Get-Service { param($Name, $ErrorAction) [pscustomobject]@{ Name = 'sshd'; Status = 'Stopped' } }
        function Set-Service { param($Name, $StartupType, $Confirm) $global:Limited.Add('startup type ' + $StartupType) }
        function Start-SshdOnce { $global:Limited.Add('sshd started'); return $true }
        $stopped = $false
        try { & $Step *> $null } catch { if ("$_" -eq 'STOPPED') { $stopped = $true } else { throw } }
        $stopped }) }
Reset-Run; $PublicKey = @($k1); $PublicKeyFile = @(); $script:InputKeys = @((Get-InputKeys).Keys); $script:KeyFileOk = $false
[System.IO.File]::WriteAllText($script:KeysFile, "$k1`r`n$k2`r`n")
$stopped = Invoke-InOpenFolder { Add-AdminKeys }
Check 'a key file with the admin''s key and one more, in a folder made by another account after the check: the run stops before the file is limited, so its keys are not trusted' ($stopped -and $global:Limited.Count -eq 0 -and $global:Stop.Stage -eq 'folder' -and [string]$global:Stop.Message -match ' is not safe to use: owned by ' -and -not $script:KeyFileOk) ("stopped=$stopped limited=" + ($global:Limited -join ',') + ' | ' + [string]$global:Stop.Message)
Remove-Item -LiteralPath $script:KeysFile -Force
$planted = "StrictModes no`r`nMatch Group administrators`r`n       AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys`r`n"
[System.IO.File]::WriteAllText($script:ConfigFile, $planted)
Reset-Run; $script:ValidKeys = 0; $script:KeyFileOk = $false; $script:KeysUnreadable = ''; $script:ConfigAfterStart = $false; $script:ConfigChanged = $false; $script:ConfigBackup = $null
$stopped = Invoke-InOpenFolder { Update-SshdConfig }
Check 'an sshd_config another account put in a folder it made after the check: the run stops before it is rewritten (no candidate, no backup)' ($stopped -and [System.IO.File]::ReadAllText($script:ConfigFile) -ceq $planted -and @(Get-ChildItem -LiteralPath $work | Where-Object { $_.Name -like 'sshd_config.*' }).Count -eq 0 -and -not $script:ConfigChanged) ("stopped=$stopped changed=$($script:ConfigChanged) " + ((@(Get-ChildItem -LiteralPath $work) | Where-Object { $_.Name -like 'sshd_config*' } | ForEach-Object { $_.Name }) -join ','))
Reset-Run
$stopped = Invoke-InOpenFolder { Start-SshService }
Check 'sshd not started with a folder another account made after the check' ($stopped -and $global:Limited.Count -eq 0 -and $global:Stop.Stage -eq 'folder') ("stopped=$stopped " + ($global:Limited -join ','))
# From the correctness evaluation of the owner-decision build: with the folder declined at
# -Confirm and then made by another account, sshd was set to start with Windows before the check
# that stops the run, so it would read that folder at the next boot. The folder is now checked,
# read only, before the startup type is changed.
Reset-Run; $global:FakeStartMode = 'Manual'
$stopped = Invoke-InOpenFolder { Start-SshService }
Check 'sshd not set to start automatically with a folder another account made after the check' ($stopped -and $global:Limited.Count -eq 0 -and $global:Stop.Stage -eq 'folder' -and [string]$global:Stop.Message -match 'sshd''s startup type was not changed\.$') ("stopped=$stopped " + ($global:Limited -join ',') + ' | ' + [string]$global:Stop.Message)
$global:FakeStartMode = 'Auto'
Remove-Item -LiteralPath $script:ConfigFile -Force; Reset-Run; $global:Stop = $null; $script:SshDirOpen = ''

try { Remove-Item -LiteralPath $work -Recurse -Force } catch { "note: could not remove $work" }
if ($global:Fail) { 'TESTS FAILED'; exit 1 }
'ALL TESTS PASSED'
