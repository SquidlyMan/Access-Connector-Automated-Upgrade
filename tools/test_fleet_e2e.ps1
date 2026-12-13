# End-to-end tests of -ImportFleet, -Mode Discover, the SSH sign-in check, the first SSH step,
# -Mode Stage and -Mode Verify: the real script is run in a temporary copy of the staging folder
# layout. Offline: ssh and scp are replaced by stand-ins put first on the PATH. The ssh stand-in
# logs each call and connects nowhere: the read-only discovery script, and the short scripts sent
# with -EncodedCommand, run here under pwsh (C: is a folder per host); the helper's -VerifyOnly
# gets a canned result; FAKE_SSH_* variables make it fail as ssh, or as Windows PowerShell on the
# connector, would. The scp stand-in copies into that folder. Before those, unit cases (these
# run on any platform) for functions loaded through the syntax tree from the orchestrator, the
# helper and the wrapper, and the orchestrator's own start loop and health gate, run in WinRM
# mode with stand-ins for remoting.
# No connector, domain controller or share is contacted.
#   pwsh -NoLogo -NoProfile -File tools/test_fleet_e2e.ps1
# Prints PASS <name> / FAIL <name>: <why> per case, then ALL TESTS PASSED or TESTS FAILED (exit 0/1).
$ErrorActionPreference = 'Stop'
$repo = if ($env:FLEET_REPO) { $env:FLEET_REPO } else { Split-Path -Parent $PSScriptRoot }

$script:Fails = 0
function Invoke-TestCase { param([string]$Name, [scriptblock]$Body)
    try { & $Body; "PASS $Name" } catch { $script:Fails++; "FAIL ${Name}: $($_.Exception.Message)" } }
function Assert-True { param($Condition, [string]$Why) if (-not $Condition) { throw $Why } }
function Assert-Equal { param($Actual, $Expected, [string]$What)
    if (-not ([string]$Actual -ceq [string]$Expected)) { throw "${What}: expected '$Expected', got '$Actual'" } }

# ================================================================ unit cases (any platform)
$orch = Join-Path $repo 'FleetDeploy/Invoke-AccessConnectorUpgrade.ps1'
$helper = Join-Path $repo 'FleetDeploy/Invoke-ConnectorUpgradeLocal.ps1'
$wrapper = Join-Path $repo 'Silent Install/Install-AccessConnector.ps1'
$unitFns = @('Get-SshHint','Add-SshHint','Get-SshStepError','ConvertFrom-RemoteErrorText','Test-WinRMSignInRefused','Get-WinRMSignInReason','Test-WinRMWrongPrincipal','Get-WinRMWrongPrincipalMessage','Get-WinRMKerberosNote','Get-WinRMFailureDetail','Write-WinRMFailureDetail','Get-VerifyVerdict','Test-CertBad','Format-Cert','Protect-Text','Register-Secret','Protect-InstallerLog','Test-SshSignInCheckNeeded','Start-ConnectorRun','Test-TaskNotStarted','Test-TaskStartFailed','Get-AccountStopKind','Get-StopLine','Get-GoOnLine','Wait-RunAsTaskStart','Complete-ConnectorRun','ConvertTo-PlainText','Get-QuotedSecretProblem','Get-Payload','Send-PayloadWinRM','Send-PayloadSsh','Get-StageFolderScript','Get-StageRunAs','Reset-StagedCopy','New-JobJson','Test-PasswordsInPowerShellLog','Get-PasswordChangeAdvice','Test-FleetNameSame','Get-FleetNameProblems')
$helperFns = @('Get-TaskCommand','Get-SelfDeletingTaskArgument','Get-ScheduleProblem','Get-ScheduleAccountProblem','Protect-LogFolder','Protect-JsonText','Test-SecretHasQuote','Test-CommandLineAuditing','Get-PasswordLogNote','Get-PasswordLogCheck','Test-PowerShellLogListed','Write-Result','Add-TaskPasswordLog','Read-VendorCertOutput','Get-KeytabRepairPlan')   # from the helper (pwsh parses it)
$wrapperFns = @('Test-ServiceAccount')   # from the wrapper
$tk = $null; $pe = $null; $he = $null; $we = $null
$oast = [System.Management.Automation.Language.Parser]::ParseFile($orch, [ref]$tk, [ref]$pe)
$hast = [System.Management.Automation.Language.Parser]::ParseFile($helper, [ref]$tk, [ref]$he)
$wast = [System.Management.Automation.Language.Parser]::ParseFile($wrapper, [ref]$tk, [ref]$we)
$defs = @{}
foreach ($fd in $oast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $unitFns }, $true)) { if (-not $defs.ContainsKey($fd.Name)) { $defs[$fd.Name] = $fd.Extent.Text } }
foreach ($fd in $hast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $helperFns }, $true)) { if (-not $defs.ContainsKey($fd.Name)) { $defs[$fd.Name] = $fd.Extent.Text } }
foreach ($fd in $wast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $wrapperFns }, $true)) { if (-not $defs.ContainsKey($fd.Name)) { $defs[$fd.Name] = $fd.Extent.Text } }
$notFound = @(@($unitFns + $helperFns + $wrapperFns) | Where-Object { -not $defs.ContainsKey($_) })
if ($pe.Count -or $he.Count -or $we.Count -or $notFound.Count) { "FAIL load: " + $(if ($pe.Count) { "$orch does not parse" } elseif ($he.Count) { "$helper does not parse" } elseif ($we.Count) { "$wrapper does not parse" } else { 'not found: ' + ($notFound -join ', ') }); 'TESTS FAILED'; exit 1 }
. ([scriptblock]::Create((@($defs.Values) -join "`n")))
$script:SecretValues = [System.Collections.Generic.List[string]]::new()
$orchText = [IO.File]::ReadAllText($orch)
# The orchestrator's own Write-ErrorEntry, by its text: Invoke-RunLoop loads it only where a case
# asks for it (-ErrorLog, or -NoErrorLog for a run without the switch), so every other case keeps
# its stand-in.
$script:ErrorEntryText = [string]($oast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Write-ErrorEntry' }, $true)).Extent.Text
$helperText = [IO.File]::ReadAllText($helper)
$wrapperText = [IO.File]::ReadAllText($wrapper)
# 1.6.0: passwords that are words of the run's own messages. Up to 1.5.6 the stop after a refused
# WinRM sign-in read the row's masked message ('Could not sign in to * over WinRM as *'), the stop
# after a run-as task that could not be started read the helper's masked message ('Could not start
# the task as*'), and the wait for the task read the helper's masked line ('... a scheduled task
# under ...'), so a password that is one of those words hid them. Made-up passwords.
$script:WordPasswords = @('sign', 'Could', 'over', 'WinRM', 'in to', 'task', 'start')
# how Protect-Text finds a password of 4 or more characters that are not white space, also with
# its white space changed: its pieces, in order, with any white space between them
$script:PasswordRx = { param([string]$Pw) (@(($Pw.Trim() -split '\s+') | Where-Object { $_ } | ForEach-Object { [regex]::Escape($_) }) -join '\s+') }
$script:SignInRefusedText = 'Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: Access is denied.'
$script:NotAttempted = 'not attempted - an earlier connector failed'

Invoke-TestCase 'versions: the orchestrator, the helper and the wrapper carry one version (they are released together), the one the newest CHANGELOG.md section names' {
    $vOf = { param([string]$Text, [string]$Who)
        $m = [regex]::Matches($Text, "(?m)^\`$script:Version\s*=\s*'([^']*)'")
        if ($m.Count -ne 1) { throw "the $Who sets `$script:Version $($m.Count) times at the start of a line" }
        $m[0].Groups[1].Value }
    $vo = & $vOf $orchText 'orchestrator'; $vh = & $vOf $helperText 'helper'; $vw = & $vOf $wrapperText 'wrapper'
    Assert-True ($vo -match '^\d+\.\d+\.\d+$') "the orchestrator's version: '$vo'"
    Assert-Equal $vh $vo "the helper's version (the orchestrator's is $vo)"
    Assert-Equal $vw $vo "the wrapper's version (the orchestrator's is $vo)"
    $top = [regex]::Match([IO.File]::ReadAllText((Join-Path $repo 'CHANGELOG.md')), '(?m)^## (\d+\.\d+\.\d+)\b')
    Assert-True $top.Success 'CHANGELOG.md has no section headed with a version'
    Assert-Equal $vo $top.Groups[1].Value 'the version of the newest CHANGELOG.md section'
}
Invoke-TestCase 'hint: each ssh reason gets its hint, with the user and host; any other reason none' {
    $h = 'connector1.example.local'
    $want = [ordered]@{
        'administrator@connector1.example.local: Permission denied (publickey).' = 'the connector refused the sign-in for ops: the account does not exist there, or its key was not accepted; SSH does not say which. Check the account name (SshUser in the fleet file, or -SshUser) and that its key is authorised on the connector (Getting Started 4.4); name the key with -SshKey <file>, or with an IdentityFile line for these hosts in the SSH settings file (Getting Started 4.7). An ''Invalid user'' line in the connector''s OpenSSH/Operational event log means the account does not exist. Test by hand: ssh ops@connector1.example.local hostname'
        'Host key verification failed.' = "the connector's host key changed: remove the old one with ssh-keygen -R connector1.example.local and check the new one (Getting Started 4.6)."
        '@@@@@@@@@@@ / @    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @ / @@@@@@@@@@@' = "the connector's host key changed: remove the old one with ssh-keygen -R connector1.example.local and check the new one (Getting Started 4.6)."
        'ssh: Could not resolve hostname connector1.example.local: nodename nor servname provided, or not known' = 'the name does not resolve from this machine.'
        'ssh: connect to host connector1.example.local port 22: Connection timed out' = 'port 22 is not reachable from this machine (firewall, or OpenSSH Server not running).'
        'ssh: connect to host connector1.example.local port 22: Operation timed out' = 'port 22 is not reachable from this machine (firewall, or OpenSSH Server not running).'
        'ssh: connect to host connector1.example.local port 2222: Connection refused' = 'port 2222 is not reachable from this machine (firewall, or OpenSSH Server not running).'
        'ssh: connect to host connector1.example.local port 22: No route to host' = 'port 22 is not reachable from this machine (firewall, or OpenSSH Server not running).'
        'Received disconnect from 192.0.2.10 port 22:2: Too many authentication failures / Disconnected from 192.0.2.10 port 22' = 'too many keys were offered: name the key with -SshKey, or set IdentitiesOnly for these hosts.'
        'kex_exchange_identification: Connection closed by remote host' = ''
        'no answer within 120 seconds' = ''
        '' = ''
    }
    foreach ($r in $want.Keys) { Assert-Equal (Get-SshHint -Reason $r -User 'ops' -HostName $h) $want[$r] "hint for '$r'" }
    Assert-Equal (Get-SshHint -Reason 'Permission denied (publickey).' -User '' -HostName $h) 'the connector refused the sign-in for administrator: the account does not exist there, or its key was not accepted; SSH does not say which. Check the account name (SshUser in the fleet file, or -SshUser) and that its key is authorised on the connector (Getting Started 4.4); name the key with -SshKey <file>, or with an IdentityFile line for these hosts in the SSH settings file (Getting Started 4.7). An ''Invalid user'' line in the connector''s OpenSSH/Operational event log means the account does not exist. Test by hand: ssh administrator@connector1.example.local hostname' 'no user: administrator'
}
Invoke-TestCase 'hint: with -SshKey the key is named and the test command uses it' {
    Assert-Equal (Get-SshHint -Reason 'Permission denied (publickey).' -User 'ops' -HostName 'connector1.example.local' -KeyFile '~/.ssh/connector_ed25519') 'the connector refused the sign-in for ops: the account does not exist there, or its key was not accepted; SSH does not say which. Check the account name (SshUser in the fleet file, or -SshUser) and that the public key of ~/.ssh/connector_ed25519 is authorised for it on the connector (Getting Started 4.4). An ''Invalid user'' line in the connector''s OpenSSH/Operational event log means the account does not exist. Test by hand: ssh -i ~/.ssh/connector_ed25519 ops@connector1.example.local hostname' 'Permission denied'
    Assert-True ((Get-SshHint -Reason 'Permission denied' -User 'ops' -HostName 'c1' -KeyFile '/keys/my key') -match "ssh -i '/keys/my key' ops@c1 hostname$") 'a key path with a space is not quoted'
    Assert-Equal (Get-SshHint -Reason 'Too many authentication failures' -HostName 'c1' -KeyFile 'k') 'too many keys were offered before the one named with -SshKey: set IdentitiesOnly yes for these hosts in the SSH settings file (Getting Started 4.7).' 'Too many'
}
Invoke-TestCase 'hint: a domain account in the test command is quoted, so that zsh and bash keep its backslash' {
    Assert-Equal (Get-SshHint -Reason 'Permission denied (publickey).' -User 'EXAMPLE\admin' -HostName 'connector1.example.local') 'the connector refused the sign-in for EXAMPLE\admin: the account does not exist there, or its key was not accepted; SSH does not say which. Check the account name (SshUser in the fleet file, or -SshUser) and that its key is authorised on the connector (Getting Started 4.4); name the key with -SshKey <file>, or with an IdentityFile line for these hosts in the SSH settings file (Getting Started 4.7). An ''Invalid user'' line in the connector''s OpenSSH/Operational event log means the account does not exist. Test by hand: ssh ''EXAMPLE\admin@connector1.example.local'' hostname' 'without -SshKey'
    Assert-Equal (Get-SshHint -Reason 'Permission denied (publickey).' -User 'EXAMPLE\admin' -HostName 'connector1.example.local' -KeyFile '~/.ssh/connector_ed25519') 'the connector refused the sign-in for EXAMPLE\admin: the account does not exist there, or its key was not accepted; SSH does not say which. Check the account name (SshUser in the fleet file, or -SshUser) and that the public key of ~/.ssh/connector_ed25519 is authorised for it on the connector (Getting Started 4.4). An ''Invalid user'' line in the connector''s OpenSSH/Operational event log means the account does not exist. Test by hand: ssh -i ~/.ssh/connector_ed25519 ''EXAMPLE\admin@connector1.example.local'' hostname' 'with -SshKey'
}
Invoke-TestCase 'hint (#5, #6): Permission denied names both the account and the key, says how to tell which, and ends with the test command, nothing after it' {
    $cases = @(
        @{ User = 'nosuchuser'; Key = ''; Cmd = 'ssh nosuchuser@connector1.example.local hostname' },
        @{ User = 'nosuchuser'; Key = '~/.ssh/connector_ed25519'; Cmd = 'ssh -i ~/.ssh/connector_ed25519 nosuchuser@connector1.example.local hostname' },
        @{ User = 'EXAMPLE\svc-access'; Key = ''; Cmd = "ssh 'EXAMPLE\svc-access@connector1.example.local' hostname" },
        @{ User = 'ops'; Key = '/keys/my key'; Cmd = "ssh -i '/keys/my key' ops@connector1.example.local hostname" })
    foreach ($c in $cases) {
        $hint = Get-SshHint -Reason 'nosuchuser@connector1.example.local: Permission denied (publickey,keyboard-interactive).' -User $c.User -HostName 'connector1.example.local' -KeyFile $c.Key
        Assert-True ($hint.EndsWith('Test by hand: ' + $c.Cmd)) "the hint does not end with the test command ($($c.User), key '$($c.Key)'): $hint"
        Assert-True ($hint -notmatch 'the key was not accepted:') "the hint still puts it on the key alone: $hint"
        Assert-True ($hint.Contains("the connector refused the sign-in for $($c.User): the account does not exist there, or its key was not accepted; SSH does not say which.")) "both causes not named: $hint"
        Assert-True ($hint.Contains('Check the account name (SshUser in the fleet file, or -SshUser)')) "the account name is not to be checked: $hint"
        Assert-True ($hint.Contains("An 'Invalid user' line in the connector's OpenSSH/Operational event log means the account does not exist.")) "how to tell which is not said: $hint"
        # as the run shows it: Add-SshHint adds nothing after the hint
        $m = Add-SshHint 'cannot reach connector1.example.local over SSH: Permission denied (publickey).' $hint
        Assert-True ($m.EndsWith(' hostname')) "the message does not end with the command: $m"
    }
    # no other hint ends with a command followed by a full stop
    foreach ($r in 'Host key verification failed.', 'Too many authentication failures', 'Could not resolve hostname x', 'Connection refused') {
        foreach ($k in '', 'k') { $x = Get-SshHint -Reason $r -User 'ops' -HostName 'connector1.example.local' -KeyFile $k
            Assert-True ($x -notmatch '(hostname|-R connector1\.example\.local)\.$') "a command followed by a full stop: $x" }
    }
}
Invoke-TestCase 'first SSH step message: ssh not reached (with the hint), or signed in and the script failed; masked' {
    $c = [pscustomobject]@{ Host = 'connector1.example.local'; SshUser = 'administrator' }
    $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 255; Lines = @(); Errors = @('administrator@connector1.example.local: Permission denied (publickey).'); TimedOut = $false }) -What 'create C:\ProgramData\AccessConnectorUpdate'
    Assert-Equal $m 'cannot reach connector1.example.local over SSH: administrator@connector1.example.local: Permission denied (publickey). Hint: the connector refused the sign-in for administrator: the account does not exist there, or its key was not accepted; SSH does not say which. Check the account name (SshUser in the fleet file, or -SshUser) and that its key is authorised on the connector (Getting Started 4.4); name the key with -SshKey <file>, or with an IdentityFile line for these hosts in the SSH settings file (Getting Started 4.7). An ''Invalid user'' line in the connector''s OpenSSH/Operational event log means the account does not exist. Test by hand: ssh administrator@connector1.example.local hostname' 'Permission denied'
    $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 255; Lines = @(); Errors = @('ssh: connect to host connector1.example.local port 22: Connection refused'); TimedOut = $false }) -What 'create X'
    Assert-Equal $m 'cannot reach connector1.example.local over SSH: ssh: connect to host connector1.example.local port 22: Connection refused. Hint: port 22 is not reachable from this machine (firewall, or OpenSSH Server not running).' 'Connection refused'
    $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 255; Lines = @(); Errors = @(); TimedOut = $false }) -What 'create X'
    Assert-Equal $m 'cannot reach connector1.example.local over SSH: ssh ended with exit code 255 and gave no reason' 'no reason'
    $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = $null; Lines = @(); Errors = @('no answer within 120 seconds'); TimedOut = $true }) -What 'create X'
    Assert-Equal $m 'cannot reach connector1.example.local over SSH: no answer within 120 seconds' 'timeout'
    $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = $null; Lines = @(); Errors = @('ssh could not be run: not found'); TimedOut = $false }) -What 'create X'
    Assert-Equal $m 'cannot reach connector1.example.local over SSH: ssh could not be run: not found' 'ssh not run'
    $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 0; Lines = @('not made: C:\ProgramData\AccessConnectorUpdate'); Errors = @("New-Item : Access to the path 'C:\ProgramData\AccessConnectorUpdate' is denied."); TimedOut = $false }) -What 'create C:\ProgramData\AccessConnectorUpdate'
    Assert-Equal $m "signed in to connector1.example.local over SSH, but could not create C:\ProgramData\AccessConnectorUpdate: New-Item : Access to the path 'C:\ProgramData\AccessConnectorUpdate' is denied. / not made: C:\ProgramData\AccessConnectorUpdate" 'signed in, folder not made'
    $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 1; Lines = @(); Errors = @("'powershell' is not recognized as an internal or external command,"); TimedOut = $false }) -What 'create X'
    Assert-True ($m -like 'signed in to connector1.example.local over SSH, but could not create X: *not recognized*') "remote shell error: $m"
    $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 0; Lines = @(); Errors = @(); TimedOut = $false }) -What 'create X'
    Assert-Equal $m 'signed in to connector1.example.local over SSH, but could not create X: the connector did not confirm it (exit code 0)' 'no confirmation'
    $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 0; Lines = @('not made: X, X\Logs'); Errors = @('New-Item : denied.', 'New-Item : denied.', 'New-Item : denied.'); TimedOut = $false }) -What 'create X'
    Assert-Equal $m 'signed in to connector1.example.local over SSH, but could not create X: New-Item : denied. / not made: X, X\Logs' 'a repeated error is given once'
    Register-Secret 'Pa55word-in-a-message'
    try {
        $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 1; Lines = @(); Errors = @('it said Pa55word-in-a-message'); TimedOut = $false }) -What 'create X'
        Assert-True ($m -notmatch 'Pa55word' -and $m -match '\*{8}') "not masked: $m"
    } finally { $script:SecretValues.Clear() }
}
Invoke-TestCase 'first SSH step message: the step answered and only the end of the session failed, so ssh did sign in' {
    $c = [pscustomobject]@{ Host = 'connector1.example.local'; SshUser = 'administrator' }
    $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 255; Lines = @('ok'); Errors = @('client_loop: send disconnect: Broken pipe'); TimedOut = $false }) -What 'create C:\ProgramData\AccessConnectorUpdate'
    Assert-Equal $m 'signed in to connector1.example.local over SSH and the step answered, but ssh then ended with exit code 255: client_loop: send disconnect: Broken pipe' 'ok, then the session dropped'
    $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 255; Lines = @('ok'); Errors = @(); TimedOut = $false }) -What 'create X'
    Assert-Equal $m 'signed in to connector1.example.local over SSH and the step answered, but ssh then ended with exit code 255 and gave no reason' 'ok, then exit code 255 and no reason'
    $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = $null; Lines = @('signin-ok'); Errors = @('no answer within 120 seconds'); TimedOut = $true }) -What 'run Windows PowerShell there'
    Assert-Equal $m 'signed in to connector1.example.local over SSH and the step answered, but the session did not end within 120 seconds' 'signin-ok, then the time ran out'
    $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = $null; Lines = @('not made: X'); Errors = @('no answer within 120 seconds'); TimedOut = $true }) -What 'create X'
    Assert-Equal $m 'signed in to connector1.example.local over SSH, but could not create X: no answer within 120 seconds / not made: X' 'other output, then the time ran out'
}
Invoke-TestCase 'remote error text: CLIXML error records decoded, position lines, progress and colour codes dropped' {
    $w51 = "#< CLIXML`r`n" + '<Objs Version="1.1.0.1" xmlns="http://schemas.microsoft.com/powershell/2004/04"><Obj S="progress" RefId="0"><TN RefId="0"><T>System.Management.Automation.PSCustomObject</T></TN><MS><I64 N="SourceId">1</I64><PR N="Record"><AV>Preparing modules for first use.</AV></PR></MS></Obj><S S="Error">New-Item : Access to the path ''C:\ProgramData\AccessConnectorUpdate'' is denied._x000D__x000A_</S><S S="Error">At line:1 char:88_x000D__x000A_</S><S S="Error">+ ... foreach($d in $dirs){if(-not(Test-Path $d)){$null=New-Item -ItemType D ..._x000D__x000A_</S><S S="Error">+                                                       ~~~~~~~~~~~~~~~~~~~~~_x000D__x000A_</S><S S="Error">    + CategoryInfo          : PermissionDenied: (C:\ProgramData\AccessConnectorUpdate:String) [New-Item], UnauthorizedAccessException_x000D__x000A_</S><S S="Error">    + FullyQualifiedErrorId : CreateDirectoryUnauthorizedAccessError,Microsoft.PowerShell.Commands.NewItemCommand_x000D__x000A_</S><S S="Error"> _x000D__x000A_</S></Objs>' + "`r`n"
    $got = @(ConvertFrom-RemoteErrorText $w51)
    Assert-Equal ($got -join ' | ') "New-Item : Access to the path 'C:\ProgramData\AccessConnectorUpdate' is denied." 'Windows PowerShell 5.1 record'
    $pw = "#< CLIXML`n" + '<Objs Version="1.1.0.1" xmlns="http://schemas.microsoft.com/powershell/2004/04"><S S="Error">_x001B_[31;1mNew-Item: _x001B_[31;1mAccess to the path &apos;/x&apos; is denied &amp; more &lt;here&gt;._x001B_[0m_x000A_</S></Objs>' + "`n"
    Assert-Equal (@(ConvertFrom-RemoteErrorText $pw) -join ' | ') "New-Item: Access to the path '/x' is denied & more <here>." 'PowerShell 7 record'
    $mixed = "administrator@connector1.example.local: Permission denied (publickey).`r`n`r`n" + [char]27 + "[31mcoloured ssh line" + [char]27 + "[0m`n"
    Assert-Equal (@(ConvertFrom-RemoteErrorText $mixed) -join ' | ') 'administrator@connector1.example.local: Permission denied (publickey). | coloured ssh line' 'plain lines'
    Assert-True (@(ConvertFrom-RemoteErrorText '').Count -eq 0 -and @(ConvertFrom-RemoteErrorText "#< CLIXML`n").Count -eq 0) 'empty input'
}
Invoke-TestCase 'fleet entry names (1.6.0): two entries of one Name, compared without regard to letter case and to the spaces around it, are named with their entry numbers, each Name as written; an entry without a Name is named; distinct names give nothing' {
    $e = { param($Name) $h = @{ Connectors = @(@{ Host = 'h.example.invalid' }) }; if ($null -ne $Name) { $h['Name'] = $Name }; $h }
    Assert-Equal (@(Get-FleetNameProblems @((& $e 'TENANT1'), (& $e 'TENANT2'), (& $e 'TENANT1-KERB'))) -join ' | ') '' 'distinct names'
    Assert-Equal (@(Get-FleetNameProblems @()) -join ' | ') '' 'no entries'
    Assert-Equal (@(Get-FleetNameProblems @((& $e 'TENANT1'), (& $e 'TENANT2'), (& $e 'tenant1'))) -join ' | ') "'TENANT1' (entry 1), 'tenant1' (entry 3)" 'letter case'
    Assert-Equal (@(Get-FleetNameProblems @((& $e 'TENANT1'), (& $e 'TENANT1'))) -join ' | ') "'TENANT1' (entry 1), 'TENANT1' (entry 2)" 'the same case twice'
    Assert-Equal (@(Get-FleetNameProblems @((& $e 'TENANT1'), (& $e ' TENANT1 '), (& $e "Tenant1`t"))) -join ' | ') "'TENANT1' (entry 1), ' TENANT1 ' (entry 2), 'Tenant1`t' (entry 3)" 'spaces around a name, three entries'
    Assert-Equal (@(Get-FleetNameProblems @((& $e 'A'), (& $e 'B'), (& $e 'a'), (& $e 'b'), (& $e 'C'))) -join ' | ') "'A' (entry 1), 'a' (entry 3) | 'B' (entry 2), 'b' (entry 4)" 'two names, each twice, in the order of their first entry'
    Assert-Equal (@(Get-FleetNameProblems @((& $e 'TENANT1'), (& $e $null), (& $e '   '), (& $e ''), 'not an entry')) -join ' | ') 'entry 2 has no Name | entry 3 has no Name | entry 4 has no Name | entry 5 has no Name' 'no Name, a blank one, and an entry that is not a table'
    Assert-Equal (@(Get-FleetNameProblems @((& $e 1), (& $e '1'))) -join ' | ') "'1' (entry 1), '1' (entry 2)" 'a number and the same as text'
    # nothing at all (a fleet file without Tenants gives @($null)) is passed over, the numbers kept
    Assert-Equal (@(Get-FleetNameProblems @($null)) -join ' | ') '' 'a fleet file without Tenants'
    Assert-Equal (@(Get-FleetNameProblems @((& $e 'A'), $null, (& $e 'a'))) -join ' | ') "'A' (entry 1), 'a' (entry 3)" 'nothing at all between two entries'
    Assert-Equal (@(Get-FleetNameProblems @((& $e 'TENANT 1'), (& $e 'TENANT  1'))) -join ' | ') '' 'white space inside a name is part of it'
    # as PowerShell compares (-Tenant): the Kelvin sign is a k; the ordinal comparison of the run's tables would not say so
    $kelvin = [string][char]0x212A + 'X'
    Assert-Equal (@(Get-FleetNameProblems @((& $e $kelvin), (& $e 'kx'))) -join ' | ') "'$kelvin' (entry 1), 'kx' (entry 2)" 'two names PowerShell finds equal'
}
Invoke-TestCase 'WinRM sign-in classification: refused sign-ins are true, connectors not reached are false' {
    $tx = { param([string]$Message, [int]$Code) $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new($Message); $e.ErrorCode = $Code; $e }
    $rec = { param($Ex, [string]$Fqid) [System.Management.Automation.ErrorRecord]::new($Ex, $Fqid, [System.Management.Automation.ErrorCategory]::OpenError, $null) }
    $denied = 'Connecting to remote server connector1.example.local failed with the following error message : Access is denied. For more information, see the about_Remote_Troubleshooting Help topic.'
    $yes = [ordered]@{
        'ErrorCode 5 in an ErrorRecord'      = (& $rec (& $tx $denied 5) 'AccessDenied,PSSessionOpenFailed')
        'ErrorCode 5, other words'           = (& $rec (& $tx 'Connecting to remote server failed.' 5) 'x,PSSessionOpenFailed')
        'ErrorCode 1326'                     = (& $tx 'Connecting failed.' 1326)
        'FullyQualifiedErrorId AccessDenied' = (& $rec ([Exception]::new('failed')) 'AccessDenied,PSSessionOpenFailed')
        'user name or password'              = (& $rec (& $tx 'Connecting to remote server c1 failed with the following error message : The user name or password is incorrect.' 0) 'x,PSSessionOpenFailed')
        'logon failure (text)'               = 'Logon failure: unknown user name or bad password.'
        'Kerberos logon attempt failed'      = (& $tx 'WinRM cannot process the request. The following error with errorcode 0x8009030c occurred while using Kerberos authentication: The logon attempt failed.' -2144108387)
        'locked out'                         = (& $tx 'The referenced account is currently locked out and may not be logged on to.' 0)
        'inner exception'                    = [Exception]::new('outer', (& $tx $denied 5))
        'access denied (text)'               = 'Access is denied.'
    }
    $no = [ordered]@{
        'network (53)'       = (& $rec (& $tx 'WinRM cannot complete the operation. Verify that the specified computer name is valid, that the computer is accessible over the network, and that a firewall exception for the WinRM service is enabled and allows access from this computer.' 53) 'WinRMOperationTimeout,PSSessionOpenFailed')
        'name not resolved'  = (& $tx 'The WinRM client cannot process the request because the server name cannot be resolved.' -2144108103)
        'no logon servers'   = (& $tx 'WinRM cannot process the request. The following error with errorcode 0x80090311 occurred while using Kerberos authentication: There are currently no logon servers available to service the logon request.' -2144108387)
        'TrustedHosts'       = 'The WinRM client cannot process the request. If the authentication scheme is different from Kerberos, or if the client computer is not joined to a domain, then HTTPS transport must be used or the destination machine must be added to the TrustedHosts configuration setting.'
        'nothing'            = $null
    }
    foreach ($k in $yes.Keys) { Assert-True (Test-WinRMSignInRefused $yes[$k]) "not taken as refused: $k" }
    foreach ($k in $no.Keys) { Assert-True (-not (Test-WinRMSignInRefused $no[$k])) "taken as refused: $k" }
    Assert-Equal (Get-WinRMSignInReason (& $rec (& $tx $denied 5) 'AccessDenied,PSSessionOpenFailed')) 'Access is denied.' 'reason without the boilerplate'
    Assert-Equal (Get-WinRMSignInReason "[connector1.example.local] $denied") 'Access is denied.' 'reason with the host prefix'
}
Invoke-TestCase 'WinRM sign-in classification (#14): 0x8009030E, "A specified logon session does not exist", is a refused sign-in as a string, an exception and an ErrorRecord' {
    $tx = { param([string]$Message, [int]$Code) $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new($Message); $e.ErrorCode = $Code; $e }
    $rec = { param($Ex, [string]$Fqid) [System.Management.Automation.ErrorRecord]::new($Ex, $Fqid, [System.Management.Automation.ErrorCategory]::OpenError, $null) }
    # the message seen from a Windows admin machine with an account that does not exist
    $seen = 'Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot process the request. The following error with error code 0x8009030e occurred while using Negotiate authentication: A specified logon session does not exist. It may already have been terminated. This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified. If you trust the server identity, add the server name to the TrustedHosts list, and then try the request again. For more information, see the about_Remote_Troubleshooting Help topic.'
    $yes = [ordered]@{
        'the message as a string'                     = $seen
        'the message in a transport exception'        = (& $tx $seen 0)
        'the message in an ErrorRecord'               = (& $rec (& $tx $seen 0) 'PSSessionOpenFailed')
        'ErrorCode -2146893042, other words'          = (& $rec (& $tx 'Connecting to remote server failed.' -2146893042) 'x,PSSessionOpenFailed')
        'HRESULT 0x8009030E on an inner exception'    = [Exception]::new('outer', [System.Runtime.InteropServices.COMException]::new('failed', -2146893042))
        'only the words'                              = 'A specified logon session does not exist.'
        'only the code, upper case'                   = 'The following error with errorcode 0x8009030E occurred while using Negotiate authentication.'
        'in ErrorDetails'                             = $(& { $r = & $rec ([Exception]::new('failed')) 'x,PSSessionOpenFailed'; $r.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($seen); $r })
    }
    foreach ($k in $yes.Keys) { Assert-True (Test-WinRMSignInRefused $yes[$k]) "not taken as refused: $k" }
    $no = [ordered]@{
        'name not resolved (string)'    = 'Connecting to remote server connector9.example.local failed with the following error message : The WinRM client cannot process the request because the server name cannot be resolved. For more information, see the about_Remote_Troubleshooting Help topic.'
        'name not resolved (record)'    = (& $rec (& $tx 'The WinRM client cannot process the request because the server name cannot be resolved.' -2144108103) 'ComputerNotFound,PSSessionOpenFailed')
        'port closed (record)'          = (& $rec (& $tx 'WinRM cannot complete the operation. Verify that the specified computer name is valid, that the computer is accessible over the network, and that a firewall exception for the WinRM service is enabled and allows access from this computer.' 53) 'WinRMOperationTimeout,PSSessionOpenFailed')
        'server identity, same ending'  = (& $tx 'WinRM cannot process the request. The following error with errorcode 0x80090322 occurred while using Negotiate authentication: An unknown security error occurred. This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified.' -2144108387)
    }
    foreach ($k in $no.Keys) { Assert-True (-not (Test-WinRMSignInRefused $no[$k])) "taken as refused: $k" }
    # without the remoting boilerplate and (since 2026-12-12) without WinRM's general advice
    Assert-Equal (Get-WinRMSignInReason (& $rec (& $tx $seen 0) 'PSSessionOpenFailed')) 'WinRM cannot process the request. The following error with error code 0x8009030e occurred while using Negotiate authentication: A specified logon session does not exist. It may already have been terminated.' 'reason without the boilerplate'
}
Invoke-TestCase 'WinRM (1.6.0): a refused sign-in is marked on the error thrown and the start loop and health gate stop on that mark and on the helper''s TaskNotStarted, never on a masked message, in dry runs too (static)' {
    Assert-True ($orchText.Contains('Could not sign in to $($X.Host) over WinRM as $($cred.UserName): ')) 'Start-ConnectorRun does not throw the sign-in message'
    Assert-True ($orchText.Contains("`$refused.Data['WinRMSignInRefused'] = `$true") -and $orchText.Contains("`$failure.Data['WinRMSignInRefused'] -eq `$true")) 'the refused sign-in is not marked on the error, or the start loop does not read that mark'
    # no text test of a message for a stop: the only one left is Test-TaskNotStarted's, for a result without the field
    Assert-True (-not $orchText.Contains("-like 'Could not sign in to")) 'a message is still matched for a refused sign-in'
    $likes = @([regex]::Matches($orchText, "-like 'Could not start the task as\*'"))
    $fn = [string]($oast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-TaskNotStarted' }, $true)).Extent.Text
    Assert-True ($likes.Count -eq 1 -and $fn.Contains("-like 'Could not start the task as*'")) "the task message is matched outside Test-TaskNotStarted ($($likes.Count))"
    # 1.6.0: the gate takes the kind of stop from $stopKind and nothing else; a dry run goes on only
    # where there is none (Get-AccountStopKind fills it from the helper's own fields)
    Assert-True ($orchText.Contains('$kind = [string]$stopKind[$row]') -and $orchText.Contains('if ($DryRun -and -not $kind) {')) 'the health gate does not read $stopKind, or a dry run does not go on only where there is no account stop'
    Assert-True ($orchText.Contains('$accountStop = Get-AccountStopKind $r') -and $orchText.Contains('if ($accountStop) { $stopKind[$row] = $accountStop }')) 'the collection does not take the account stop from the result''s own fields'
    Assert-True (-not $orchText.Contains('The same passwords would be used on the other')) 'the dry-run line of 1.5.6 is still there'
}
# The orchestrator's own start loop and health gate (its text from '# Batches:' to the summary),
# run with the real Start-ConnectorRun and Wait-RunAsTaskStart. In WinRM mode stand-ins replace
# remoting (New-PSSession and what follows it), the result of each connector and the screen.
# Errors are made up in the shape PowerShell remoting gives them. In SSH mode a stand-in replaces
# the ssh process (its output is the helper's, made up per connector), and the real
# Complete-ConnectorRun reads it. Two groups of two connectors (more where a case asks).
$i0 = $orchText.IndexOf('# Batches:'); $i1 = $orchText.IndexOf("Write-UiSection 'SUMMARY'")
$script:RunLoop = $null
# The orchestrator's other screen functions, by name (Write-UiText, Write-UiBlank and the rest;
# the start loop itself uses only Write-UiSection of them). Invoke-RunLoop makes a stand-in of
# each that notes its call: without one, a call from the start loop would fail here, and a catch
# round it would hide that.
$script:UiOthers = @($oast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -like 'Write-Ui*' -and $n.Name -ne 'Write-UiSection' }, $true) | ForEach-Object { $_.Name } | Select-Object -Unique)
if ($i0 -ge 0 -and $i1 -gt $i0 -and $orchText.IndexOf('# Batches:', $i0 + 1) -lt 0) { $script:RunLoop = [scriptblock]::Create($orchText.Substring($i0, $i1 - $i0)) }
# The words a Windows admin machine (PowerShell 7.6) gave on 2026-12-09 for WinRM to a connector
# with Kerberos Auth Service, SEC_E_WRONG_PRINCIPAL (its line break included), as noted from that
# run. RECORDED on 2026-12-12 on such a machine (PowerShell 7.6, WinRM over HTTP to a connector
# whose group has Kerberos Auth Service, -Authentication Negotiate), from the run's error log
# ([winrm] line) and the exception read by hand: type PSRemotingTransportException, ErrorCode
# -2144108387 (0x8033809D), HResult -2146233087 (0x80131501), error id
# '-2144108387,PSSessionOpenFailed', no inner exception, TransportMessage 'An unknown security
# error occurred.' then white space and a NUL (U+0000; the logged value ended in the character
# codes 100 46 32 0), and the exception's message word for word this text inside 'Connecting to
# remote server <host> failed with the following error message : ... For more information, see
# the about_Remote_Troubleshooting Help topic.' The 'wrongprincipal' stand-in below has these.
# ASSUMED: the white space before the NUL is CR LF (the log showed it folded to one space); the
# category (OpenError) and ErrorDetails ('[<host>] ' before the message), which are in the shape
# PowerShell's source gives a failed New-PSSession and were not recorded. The stand-ins for a
# refused sign-in and a connector not reached have ErrorDetails in that shape too, and a refused
# sign-in's reason is read from them. (Before, the id ended ',PSSessionStateBroken', which is
# Invoke-Command's. Whether the cause is named does not depend on the id or the category: the
# case '0x80090322 in the real start loop (1.5.6): named for a group with KerberosAuthService'
# runs this error under that id, under 'x' and under two other categories. The [winrm] line only
# writes the id down.)
$script:WrongPrincipalText = "WinRM cannot process the request. The following error with error code 0x80090322 occurred while using Negotiate authentication: An unknown security error occurred.`n This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified.  If you trust the server identity, add the server name to the TrustedHosts list, and then retry the request. Use winrm.cmd to view or edit the TrustedHosts list. Note that computers in the TrustedHosts list might not be authenticated. For more information about how to edit the TrustedHosts list, run the following command: winrm help config."
# The same failure with -Authentication Kerberos, seen on the screen on 2026-12-12 (each line
# break as seen; whether each is CR LF or LF is not known, LF here): 'errorcode' with no space,
# and the Kerberos list of possible causes, whose first line names an invalid user name or
# password although no account or password was refused. Only this message was seen: its codes,
# error id, type, inner exception and transport message were not recorded. The
# 'wrongprincipalkerberos' stand-in has the Negotiate ones above (the transport message with its
# CR LF and NUL ending included), ASSUMED for this variant.
$script:WrongPrincipalKerberosText = "WinRM cannot process the request. The following error with errorcode 0x80090322 occurred while using Kerberos authentication: An unknown security error occurred. `n Possible causes are:`n  -The user name or password specified are invalid.`n  -Kerberos is used when no authentication method and no user name are specified.`n  -Kerberos accepts domain user names, but not local user names.`n  -The Service Principal Name (SPN) for the remote computer name and port does not exist.`n  -The client and remote computers are in different domains and there is no trust between the two domains.`n After checking for the above issues, try the following:`n  -Check the Event Viewer for events related to authentication.`n  -Change the authentication method; add the destination computer to the WinRM TrustedHosts configuration setting or use HTTPS transport.`n Note that computers in the TrustedHosts list might not be authenticated.`n   -For more information about WinRM configuration, run the following command: winrm help config."
# A refused sign-in RECORDED on 2026-12-12 on the same route (an account that does not exist,
# -Authentication Negotiate): ErrorCode 1312 (0x00000520), HResult -2146233087, error id
# '1312,PSSessionOpenFailed', no inner exception, TransportMessage 'A specified logon session
# does not exist. It may already have been terminated.' then white space (one space in the log).
# ASSUMED: a NUL after it (very likely, as recorded for 0x80090322) and the white space being
# CR LF (assumed for 0x80090322 too).
# Its message was seen folded in the log, word for word 'Connecting to remote server <host>
# failed with the following error message : ' + this text + ' For more information, see the
# about_Remote_Troubleshooting Help topic.'; the line break after 'terminated.' and the two
# spaces after 'verified.' are ASSUMED as in the 0x80090322 text, which has the same advice.
# The reason the run showed (from ErrorDetails) was that text and then PowerShell's 'Other
# Possible Cause: ...' tail, seen as one line on the screen ($script:OtherCauseText; its white
# space assumed). The 'nosession' stand-in has these.
$script:LogonSessionText = "WinRM cannot process the request. The following error with error code 0x8009030e occurred while using Negotiate authentication: A specified logon session does not exist. It may already have been terminated.`n This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified.  If you trust the server identity, add the server name to the TrustedHosts list, and then retry the request. Use winrm.cmd to view or edit the TrustedHosts list. Note that computers in the TrustedHosts list might not be authenticated. For more information about how to edit the TrustedHosts list, run the following command: winrm help config."
$script:OtherCauseText = 'Other Possible Cause: -The domain or computer name was not included with the specified credential, for example: DOMAIN\UserName or COMPUTER\UserName.'
$script:WinRMError = { param([string]$HostName, [string]$Kind)
    $recorded = @{
        'wrongprincipal'         = @{ Text = $script:WrongPrincipalText; Code = -2144108387; Transport = 'An unknown security error occurred.'; Tail = '' }
        'wrongprincipalkerberos' = @{ Text = $script:WrongPrincipalKerberosText; Code = -2144108387; Transport = 'An unknown security error occurred.'; Tail = '' }
        'nosession'              = @{ Text = $script:LogonSessionText; Code = 1312; Transport = 'A specified logon session does not exist. It may already have been terminated.'; Tail = ' ' + $script:OtherCauseText } }
    if ($recorded.ContainsKey($Kind)) {
        $o = $recorded[$Kind]
        $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new("Connecting to remote server $HostName failed with the following error message : $($o.Text) For more information, see the about_Remote_Troubleshooting Help topic.")
        $e.ErrorCode = $o.Code
        # WinRM's text, then CR LF (assumed) and the NUL (recorded for 0x80090322 under
        # Negotiate; assumed for the other two)
        $e.TransportMessage = $o.Transport + "`r`n" + [char]0
        $r = [System.Management.Automation.ErrorRecord]::new($e, "$($o.Code),PSSessionOpenFailed", [System.Management.Automation.ErrorCategory]::OpenError, $null)
        $r.ErrorDetails = [System.Management.Automation.ErrorDetails]::new("[$HostName] " + $e.Message + $o.Tail)
        return $r }
    $msg = if ($Kind -eq 'refused') { 'Access is denied.' } else { 'WinRM cannot complete the operation. Verify that the specified computer name is valid, that the computer is accessible over the network, and that a firewall exception for the WinRM service is enabled and allows access from this computer.' }
    $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new("Connecting to remote server $HostName failed with the following error message : $msg For more information, see the about_Remote_Troubleshooting Help topic.")
    # Not reached: the code PowerShell's source gives the error id 'WinRMOperationTimeout' for,
    # -2144108250 (0x80338126, ERROR_WSMAN_SENDDATA_CANNOT_COMPLETE). Before 2026-12-10 the code
    # here was 53, which that source names 'NetworkPathNotFound'. The pair is read in the source,
    # not taken from a failure. The health gate case runs this error under that earlier pair, and
    # under 'x' with another code and category, and gets the same rows and stops (the [winrm] line
    # writes the code and the id down).
    $e.ErrorCode = $(if ($Kind -eq 'refused') { 5 } else { -2144108250 })
    $r = [System.Management.Automation.ErrorRecord]::new($e, $(if ($Kind -eq 'refused') { 'AccessDenied,PSSessionOpenFailed' } else { 'WinRMOperationTimeout,PSSessionOpenFailed' }), [System.Management.Automation.ErrorCategory]::OpenError, $null)
    $r.ErrorDetails = [System.Management.Automation.ErrorDetails]::new("[$HostName] " + $e.Message)
    $r }
$script:TaskRefusedText = 'Could not start the task as EXAMPLE\admin: The user name or password is incorrect.'
# 1.6.0: a run-as task not started for a reason of the server's own, which tried no account (an
# earlier run's task still running there), as the helper words it; its result carries
# TaskNotStarted false
$script:TaskBusyText = 'Could not start the task as EXAMPLE\admin: a task named AccessConnectorUpgrade-RunAs is already running on this server (an earlier run is still working); nothing was started'
# 1.6.0: a dry run that failed for a cause of the connector's own, and the service account refused
# by the domain in the pre-flight (or not known), as the helper words them in its result
$script:OwnCauseText = 'Not started: this server writes the command line of every new process to its Security event log (made up)'
$script:SvcRejectedText = "pre-flight exit 1; the domain refused the service account's sign-in"
$script:SvcUnknownText = 'pre-flight exit 1; the installer script did not say whether the domain refused the service account'
$script:TaskStartedText = 'The work is running on this server as a scheduled task under EXAMPLE\admin. Its output follows.'
$script:HelperLines = { param([string]$HostName, [string]$Outcome, [bool]$DryRun)
    # the helper's output on a connector, as the start loop reads it: 'started' (the task started
    # under the domain admin account: its line RUNAS_TASK_STARTED, then its message), 'refused' (it
    # could not be started: TaskNotStarted in its result), 'ended' (the helper ended before it got
    # that far); 'started-old' and 'refused-old': the same from a helper before 1.6.0 (no
    # RUNAS_TASK_STARTED line; no TaskNotStarted field). 1.6.0: 'dryfail' (a cause of the
    # connector's own: DryRunFailed in a dry run, Blocked in a real run, no mark), 'svcrejected'
    # (the domain refused the service account in the pre-flight: ServiceAccountRejected),
    # 'svcunknown' (that pre-flight failed and its script did not say: ServiceAccountUnknown),
    # 'keytabgood' (a keytab repair that found keys, as the helper's check before its task says
    # it) and 'busy' (its task not started for a reason of the server's own, which tried no
    # account: TaskNotStarted false). Masked as the helper masks it, with the passwords registered here: each message as its
    # Say does (the message, not the time and level), and the result as its Write-Result does
    # (Protect-JsonText).
    $ok = $(if ($DryRun) { 'DryRunPassed' } else { 'Success' })
    $say = { param([string]$Level, [string]$Text) ('[10:00:02] [{0,-5}] ' -f $Level) + (Protect-Text $Text) }
    $res = { param($Object) 'RESULT_JSON:' + (Protect-JsonText (ConvertTo-Json -Compress -InputObject $Object)) }
    switch ($Outcome) {
        'refused' { @((& $say 'INFO' "checks on $HostName"), (& $res ([ordered]@{ Status = 'Error'; Message = (Protect-Text $script:TaskRefusedText); TaskNotStarted = $true }))) }
        'refused-old' { @((& $say 'INFO' "checks on $HostName"), (& $res ([ordered]@{ Status = 'Error'; Message = (Protect-Text $script:TaskRefusedText) }))) }
        'busy' { @((& $say 'INFO' "checks on $HostName"), (& $res ([ordered]@{ Status = 'Error'; Message = (Protect-Text $script:TaskBusyText); TaskNotStarted = $false }))) }
        'ended' { @((& $say 'INFO' "checks on $HostName"), (& $res ([ordered]@{ Status = $(if ($DryRun) { 'DryRunFailed' } else { 'Blocked' }); Message = 'not started' }))) }
        'dryfail' { @((& $say 'INFO' "checks on $HostName"), (& $res ([ordered]@{ Status = $(if ($DryRun) { 'DryRunFailed' } else { 'Blocked' }); Message = $script:OwnCauseText }))) }
        'svcrejected' { @((& $say 'INFO' "checks on $HostName"), (& $res ([ordered]@{ Status = $(if ($DryRun) { 'DryRunFailed' } else { 'Failed' }); Message = $script:SvcRejectedText; ServiceAccountRejected = $true }))) }
        'svcunknown' { @((& $say 'INFO' "checks on $HostName"), (& $res ([ordered]@{ Status = 'DryRunFailed'; Message = $script:SvcUnknownText; ServiceAccountUnknown = $true }))) }
        'keytabgood' { @((& $say 'INFO' "Keytab check on $HostName, running as EXAMPLE\administrator, before any task is started: the keytab is 340 bytes."), (& $say 'OK' $(if ($DryRun) { 'Check only: the keytab already holds keys (340 bytes), so a real run leaves this server alone and starts no task here. Nothing was changed.' } else { 'The keytab on this server already holds keys (340 bytes), so it is left as it is: no task was started and the domain admin account was not used here. Nothing was changed.' })), (& $res ([ordered]@{ Status = $ok; Message = $(if ($DryRun) { '' } else { 'keytab already usable (340 bytes); not changed, no task started' }) }))) }
        'started-old' { @((& $say 'INFO' "checks on $HostName"), (& $say 'INFO' $script:TaskStartedText), (& $say 'OK' "upgraded $HostName"), (& $res ([ordered]@{ Status = $ok; Message = '' }))) }
        default {
            # in Invoke-RunLoop, a connector in its $Kept: the logs, as the helper's Write-Result adds them
            $done = [ordered]@{ Status = $ok; Message = '' }
            if ($Kept -is [hashtable] -and $Kept.ContainsKey($HostName)) {
                $done['PasswordsInEventLog'] = @($Kept[$HostName])
                if (-not $KeptOld -and @(@($Kept[$HostName]) | Where-Object { [string]$_ -like 'PowerShell event log*' }).Count) { $done['PasswordsInPowerShellLog'] = $true }
            }
            @((& $say 'INFO' "checks on $HostName"), 'RUNAS_TASK_STARTED', (& $say 'INFO' $script:TaskStartedText), (& $say 'OK' "upgraded $HostName"), (& $res $done)) }
    } }
function Invoke-RunLoop { param($Services = '', $Services2 = $null, [hashtable]$Fail = @{}, [hashtable]$Later = @{}, [bool]$DryRun = $true, [bool]$Parallel = $false, [bool]$ParallelTenants = $false, [bool]$ContinueOtherTenants = $false, [string]$LoopMode = 'WinRM', [hashtable]$Task = @{}, [string]$RunAsKind = '', [hashtable]$Kept = @{}, [bool]$KeptOld = $false, [string]$Auth = 'Negotiate', [string]$ErrorLog = '', [bool]$NoErrorLog = $false, [string]$WriteFails = '', [string]$FirstHost = 'connector1.example.local', [int]$PerGroup = 2, [string[]]$Only = @(), [int]$GroupCount = 2)
    # $Only (1.6.0): only these hosts stay in the plan (one connector selected, say), in plan order.
    # $GroupCount (1.6.0): how many groups (two unless given), TENANT1, TENANT2, TENANT3 ..., each
    # of $PerGroup connectors, numbered on from connector1; a group after TENANT2 has $Services.
    # (Not $Groups: the start loop has a $groups of its own, and PowerShell names ignore case.)
    # $Services: the groups' Services ('' for none named; a text, or a list as a fleet file written
    # by hand may hold). $Services2: the second group's (TENANT2) Services, when it is given; then
    # $Services is the first group's only. $Fail: host -> 'refused', 'unreachable',
    # 'wrongprincipal', 'wrongprincipalkerberos' or 'nosession' (the stand-ins of
    # $script:WinRMError), the error New-PSSession gives for it, or an ErrorRecord, thrown as it is.
    # $Later: host -> 'copy', 'start' or 'collect', the step that fails there after its session
    # did open (the copy to the connector, in WinRM and in SSH mode; in WinRM mode also the start
    # of the helper, or the collection of its result: the stand-in for Complete-ConnectorRun
    # throws).
    # $Kept: host -> the event logs its result names (PasswordsInEventLog, -AllowPasswordsInEventLog),
    # masked as the helper masks its result, with PasswordsInPowerShellLog (true) where the
    # PowerShell event log is one of them, as the 1.6.0 helper says it; $KeptOld: without that
    # field, as a helper before 1.6.0 (WinRM: the result read back; SSH: the helper's result line).
    # $Auth: the run's -Authentication value.
    # $FirstHost: the name of the first connector of the plan (TENANT1), as a fleet file gives it.
    # $PerGroup: the connectors in each group (two unless given): connector1 (named as $FirstHost
    # gives it) to connector<$GroupCount x $PerGroup>.example.local, the first $PerGroup TENANT1.
    # The error log: a stand-in that keeps nothing, unless $ErrorLog names a file (the
    # orchestrator's own Write-ErrorEntry then writes it, as in a run with -ErrorLog) or
    # $NoErrorLog is set (its own Write-ErrorEntry as in a run without the switch). With either,
    # every write the error log makes is noted (Written in the result; what is watched is
    # Add-Content, the one command Write-ErrorEntry writes with), and one of a line that matches
    # $WriteFails fails, as a log that cannot be written would.
    # The screen: the start loop says its messages through Say (Said in the result), prints its
    # headings through Write-UiSection (Headings) and a connector's lines through Write-RemoteLine
    # (Shown); all three are stand-ins here that keep the text. Screen is whatever else came out:
    # a call of another of the orchestrator's screen functions ($script:UiOthers), as
    # '<its name>: <what it was given>'; anything on PowerShell's own streams (Write-Host, a
    # warning, an error that did not stop the loop, and output of the loop's own statements), as
    # '<its type>: <its text>'; and text written straight to the console ([Console]::Out and
    # [Console]::Error, both pointed at a buffer while the loop runs), as 'Console: <the text>'.
    # The start loop uses none of these, so Screen is empty. Not seen: a progress display,
    # $Host.UI and Out-Host; nor output of a function whose result the loop assigns
    # (Start-ConnectorRun, and so whatever it calls while a session is opened), which that
    # assignment takes, here as in a real run.
    # $Task: host -> 'started' (default), 'refused' or 'ended', what the helper does there with the
    # domain admin account ($script:HelperLines); 'started-old' and 'refused-old' as a helper before
    # 1.6.0 says the same
    # $RunAsKind: '' no domain admin account (no Kerberos Auth), 'tenant' one per tenant (typed at the
    # SSH prompt), 'shared' one for both (-RunAsCredential), 'signin' the WinRM sign-in reused;
    # given to both groups, also when $Services2 gives them different Services
    if (-not $script:RunLoop) { throw "the start loop was not found in the orchestrator (between '# Batches:' and the summary)" }
    $Mode = $LoopMode; $Authentication = $Auth; $RemoteStageDir = 'C:\ProgramData\AccessConnectorUpdate'; $Reapply = $false
    $t1 = @{ Name = 'TENANT1'; Services = $Services }; $t2 = @{ Name = 'TENANT2'; Services = $(if ($PSBoundParameters.ContainsKey('Services2')) { $Services2 } else { $Services }) }
    $tAll = [System.Collections.Generic.List[object]]::new(); $tAll.Add($t1); $tAll.Add($t2)
    for ($g = 3; $g -le $GroupCount; $g++) { $tAll.Add(@{ Name = "TENANT$g"; Services = $Services }) }
    $plan = [System.Collections.Generic.List[object]]::new()
    $hosts = @($FirstHost) + @(2..($tAll.Count * $PerGroup) | ForEach-Object { "connector$_.example.local" })
    for ($n = 0; $n -lt $hosts.Count; $n++) { if ($Only.Count -and $hosts[$n] -notin $Only) { continue }; $plan.Add([pscustomobject]@{ Tenant = $tAll[[int][Math]::Floor($n / $PerGroup)]; Host = $hosts[$n]; SshUser = 'administrator' }) }
    $planTenants = [System.Collections.Generic.List[object]]::new(); foreach ($pt in $tAll) { if (@($plan | Where-Object { $_.Tenant -eq $pt }).Count) { $planTenants.Add($pt) } }
    $acct = [pscustomobject]@{ UserName = 'EXAMPLE\admin' }   # Start-ConnectorRun reads only the name
    $secrets = @{}; $creds = @{}; $runAs = @{}
    foreach ($pt in $tAll) { $secrets[$pt.Name] = @{}; $creds[$pt.Name] = $acct }
    if ($RunAsKind) { foreach ($tn in @($tAll | ForEach-Object { $_.Name })) { $runAs[$tn] = @{ User = 'EXAMPLE\admin'; Password = $null; Key = $(switch ($RunAsKind) { 'tenant' { "tenant:$tn" } 'shared' { 'RunAsCredential' } default { '' } }) } } }
    $results = [System.Collections.Generic.List[object]]::new(); $haltedTenants = @{}; $haltAll = $false
    $tried = [System.Collections.Generic.List[string]]::new(); $said = [System.Collections.Generic.List[string]]::new(); $shown = [System.Collections.Generic.List[string]]::new()
    $headings = [System.Collections.Generic.List[string]]::new(); $other = [System.Collections.Generic.List[string]]::new()
    $written = [System.Collections.Generic.List[string]]::new()   # the file of each write, with a real error log
    $events = [System.Collections.Generic.List[string]]::new()   # SSH: 'start:<host>' when its helper is started, 'task:<host>' when its line saying the task started is read
    $centralLog = [IO.Path]::GetTempPath(); $stamp = 'test'   # Complete-ConnectorRun: the folder exists, and nothing is copied into it
    function New-PSSession { param($ComputerName, $Credential, $Authentication)
        $tried.Add([string]$ComputerName)
        if ($Fail.ContainsKey([string]$ComputerName)) {
            $f = $Fail[[string]$ComputerName]
            if ($f -is [System.Management.Automation.ErrorRecord]) { throw $f }
            throw (& $script:WinRMError ([string]$ComputerName) $f) }
        [pscustomobject]@{ ComputerName = $ComputerName } }
    function Send-PayloadWinRM { param($Session, $T, $X) if ([string]$Later[[string]$X.Host] -eq 'copy') { throw 'the copy to the connector failed (made up)' } }
    function Invoke-Command { param($Session, [switch]$AsJob, $ArgumentList, $ScriptBlock)
        if ([string]$Later[[string]$Session.ComputerName] -eq 'start') { throw 'the helper could not be started (made up)' }
        $o = [string]$Task[[string]$Session.ComputerName]
        [pscustomobject]@{ ComputerName = [string]$Session.ComputerName; State = $(if ($o -in 'ended', 'busy') { 'Completed' } else { 'Running' }) } }
    function Receive-Job { param($Job, [switch]$Keep, [switch]$Wait, [switch]$AutoRemoveJob)
        if (-not $Keep) { throw 'Receive-Job without -Keep while waiting for the task' }
        & $script:HelperLines $Job.ComputerName ([string]$Task[$Job.ComputerName]) $DryRun }
    function Remove-PSSession { param($Session) }
    if ($LoopMode -eq 'WinRM') {
        function Complete-ConnectorRun { param($H)
            if ([string]$Later[[string]$H.X.Host] -eq 'collect') { throw 'the result could not be collected (made up)' }
            # the helper's result read back (its message masked there); TaskNotStarted only from a 1.6.0 helper
            if ([string]$Task[[string]$H.X.Host] -eq 'refused') { return [pscustomobject]@{ Status = 'Error'; Before = $null; After = $null; InstallerExit = $null; PatchExit = $null; Message = (Protect-Text $script:TaskRefusedText); TaskNotStarted = $true } }
            if ([string]$Task[[string]$H.X.Host] -eq 'refused-old') { return [pscustomobject]@{ Status = 'Error'; Before = $null; After = $null; InstallerExit = $null; PatchExit = $null; Message = (Protect-Text $script:TaskRefusedText) } }
            # 1.6.0: the result read back, its fields as the helper writes them
            switch ([string]$Task[[string]$H.X.Host]) {
                'dryfail' { return [pscustomobject]@{ Status = $(if ($DryRun) { 'DryRunFailed' } else { 'Blocked' }); Before = $null; After = $null; InstallerExit = $null; PatchExit = $null; Message = (Protect-Text $script:OwnCauseText) } }
                'svcrejected' { return [pscustomobject]@{ Status = $(if ($DryRun) { 'DryRunFailed' } else { 'Failed' }); Before = $null; After = $null; InstallerExit = 1; PatchExit = $null; Message = (Protect-Text $script:SvcRejectedText); ServiceAccountRejected = $true } }
                'svcunknown' { return [pscustomobject]@{ Status = 'DryRunFailed'; Before = $null; After = $null; InstallerExit = 1; PatchExit = $null; Message = (Protect-Text $script:SvcUnknownText); ServiceAccountUnknown = $true } }
                'busy' { return [pscustomobject]@{ Status = 'Error'; Before = $null; After = $null; InstallerExit = $null; PatchExit = $null; Message = (Protect-Text $script:TaskBusyText); TaskNotStarted = $false } }
            }
            $o = [pscustomobject]@{ Status = $(if ($DryRun) { 'DryRunPassed' } else { 'Success' }); Before = $null; After = $null; InstallerExit = 0; PatchExit = 0; Message = '' }
            if ($Kept.ContainsKey([string]$H.X.Host)) {
                $names = @($Kept[[string]$H.X.Host])
                $o | Add-Member -NotePropertyName PasswordsInEventLog -NotePropertyValue @($names | ForEach-Object { Protect-Text ([string]$_) })
                if (-not $KeptOld -and @($names | Where-Object { [string]$_ -like 'PowerShell event log*' }).Count) { $o | Add-Member -NotePropertyName PasswordsInPowerShellLog -NotePropertyValue $true }
            }
            $o }
    }
    # SSH: the ssh process, its output the helper's
    function Send-PayloadSsh { param($Conn, $T, [switch]$RunnerOnly, $Also) if ([string]$Later[[string]$Conn.Host] -eq 'copy') { throw 'the copy to the connector failed (made up)' } }
    function ConvertTo-PlainText { param($Secure) '' }
    function Start-SshHelperProcess { param($Conn, [string]$Command)
        $tried.Add([string]$Conn.Host)
        $events.Add('start:' + [string]$Conn.Host)
        $out = (& $script:HelperLines ([string]$Conn.Host) ([string]$Task[[string]$Conn.Host]) $DryRun) -join "`r`n"
        # the helper's output, read line by line (logged, once, when the line saying the task started
        # is read: RUNAS_TASK_STARTED, or before 1.6.0 its message) or to the end
        $rd = [pscustomobject]@{ R = [IO.StringReader]::new($out + "`r`n"); Ev = $events; H = [string]$Conn.Host; Seen = $false }
        $rd | Add-Member -MemberType ScriptMethod -Name ReadLine -Value { $l = $this.R.ReadLine(); if ($null -ne $l -and -not $this.Seen -and ($l.Trim() -ceq 'RUNAS_TASK_STARTED' -or $l.Contains('The work is running on this server as a scheduled task under '))) { $this.Seen = $true; $this.Ev.Add('task:' + $this.H) }; return $l }
        $rd | Add-Member -MemberType ScriptMethod -Name ReadToEndAsync -Value { $this.R.ReadToEndAsync() }
        $pr = [pscustomobject]@{ StandardInput = [IO.StringWriter]::new(); StandardOutput = $rd; StandardError = [IO.StringReader]::new('') }
        $pr | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { }
        $pr }
    function Show-SshErrors { param($Task, $HostName) }
    function Copy-ScpFrom { param($Conn, $RemoteDir, $LocalDir) $false }
    function Write-RemoteLine { param([string]$Line) $shown.Add($Line) }
    function Format-State { param($S) 'state' }
    function Write-UiSection { param([string]$Text) $headings.Add([string]$Text) }
    function Say { param([string]$Message, [string]$Level) $said.Add([string]$Message) }
    foreach ($n in $script:UiOthers) { . ([scriptblock]::Create("function $n { `$other.Add('${n}: ' + (@(`$args) -join ' ')) }")) }
    if ($ErrorLog -or $NoErrorLog) {
        if (-not $script:ErrorEntryText) { throw 'Write-ErrorEntry was not found in the orchestrator' }
        . ([scriptblock]::Create($script:ErrorEntryText))
        function Add-Content { param([string]$LiteralPath, $Value, $Encoding)
            foreach ($v in @($Value)) { if ($WriteFails -and ([string]$v -match $WriteFails)) { throw "the stand-in could not write to $LiteralPath" } }
            $written.Add($LiteralPath)
            Microsoft.PowerShell.Management\Add-Content -LiteralPath $LiteralPath -Value $Value -Encoding $Encoding }
    }
    else { function Write-ErrorEntry { param([string]$Message, [string]$Stage, $Record) } }
    # $script:ErrorPath is what Write-WinRMFailureDetail and the real Write-ErrorEntry read; put back after the run
    $keepLog = @{ ErrorPath = $script:ErrorPath; Name = $script:Name; Out = [Console]::Out; Error = [Console]::Error }
    $console = [IO.StringWriter]::new()
    try {
        $script:ErrorPath = $(if ($ErrorLog) { $ErrorLog } else { $null }); $script:Name = 'Invoke-AccessConnectorUpgrade.ps1'
        [Console]::SetOut($console); [Console]::SetError($console)
        $came = @(. $script:RunLoop *>&1)
    } finally { [Console]::SetOut($keepLog.Out); [Console]::SetError($keepLog.Error); $script:ErrorPath = $keepLog.ErrorPath; $script:Name = $keepLog.Name }
    $screen = @($other) + @($came | ForEach-Object { $(if ($null -eq $_) { 'null' } else { $_.GetType().Name }) + ': ' + [string]$_ })
    if ($console.ToString()) { $screen += 'Console: ' + $console.ToString().TrimEnd() }
    [pscustomobject]@{ Tried = (@($tried) -join ','); Status = (@($results | ForEach-Object { $_.Status }) -join ','); Rows = @($results); Stops = (@($said | Where-Object { $_ -like 'Stopping:*' }) -join ' | '); Said = @($said); Headings = @($headings); Screen = $screen; Written = @($written)
        Waited = (@($said | Where-Object { $_ -like 'Waiting until *' } | ForEach-Object { ($_ -split ' ')[2] }) -join ','); Shown = @($shown); Events = (@($events) -join ','); Kept = (@($passwordsKept | ForEach-Object { $_.Host + '=' + (@($_.Logs) -join '+') }) -join ',')
        PsLog = (@($passwordsKept | ForEach-Object { $_.Host + '=' + $_.PowerShellLog }) -join ','); Advice = $(if ($passwordsKept.Count) { Get-PasswordChangeAdvice $passwordsKept } else { '' }) } }
$script:All4 = 'connector1.example.local,connector2.example.local,connector3.example.local,connector4.example.local'
# The health gate's lines (1.6.0): each says only what is true for the run: why (the account or
# password itself, or in a real run the connector's own failure), how many connectors not yet
# started it leaves untried in its group and in the other groups, and the -Parallel and
# -ContinueOtherTenants cases. Here for two groups of two, the first connector stopping.
$script:Untried1 = 'so the account is not tried on the other TENANT1 connector not yet started.'
$script:RestNoContinue = ' Without -ContinueOtherTenants that stops the rest of the run: the 2 connectors not yet started in the other groups are not tried.'
$script:RestParallel = ' With -Parallel that stops the rest of the run: the 2 connectors not yet started in the other groups are not tried.'
$script:Stop1 = 'Stopping: connector1.example.local refused the WinRM sign-in with the account given, ' + $script:Untried1 + $script:RestNoContinue
$script:Stop1P = 'Stopping: connector1.example.local refused the WinRM sign-in with the account given, ' + $script:Untried1 + $script:RestParallel
$script:Stop1C = 'Stopping: connector1.example.local refused the WinRM sign-in with the account given, ' + $script:Untried1 + ' The other groups go on (-ContinueOtherTenants).'
$script:StopOwn1 = 'Stopping: connector1.example.local did not succeed (Error), and a real run stops at the first connector that does not: the other TENANT1 connector not yet started is left untouched. Without -ContinueOtherTenants that stops the rest of the run: the 2 connectors not yet started in the other groups are left untouched.'
$script:StopOwn1C = 'Stopping: connector1.example.local did not succeed (Error), and a real run stops at the first connector that does not: the other TENANT1 connector not yet started is left untouched. The other groups go on (-ContinueOtherTenants).'
Invoke-TestCase 'WinRM health gate, the real start loop: a refused sign-in stops the tenant and the run, in a dry run too (its reason read from ErrorDetails, or from the exception when there are none); a connector not reached stops only a real run, under each error id, code and category tried' {
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' }
    Assert-Equal $r.Tried 'connector1.example.local' 'dry run, first refused: connectors tried'
    Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' 'dry run, first refused: statuses'
    Assert-Equal $r.Rows[0].Message 'Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: Access is denied.' 'the refused row'
    Assert-Equal $r.Rows[3].Message 'not attempted - an earlier connector failed' 'a connector not started'
    Assert-Equal $r.Stops $script:Stop1 'dry run, first refused: the stop is said once'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -ContinueOtherTenants $true
    Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local,connector4.example.local' '-ContinueOtherTenants: connectors tried'
    Assert-Equal $r.Stops $script:Stop1C '-ContinueOtherTenants: the stop'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'unreachable' }
    Assert-Equal $r.Tried $script:All4 'dry run, first not reached: connectors tried'
    Assert-Equal $r.Status 'Error,DryRunPassed,DryRunPassed,DryRunPassed' 'dry run, first not reached: statuses'
    Assert-True ($r.Rows[0].Message -like 'Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot complete the operation.*') "the not-reached row keeps its own error: $($r.Rows[0].Message)"
    Assert-Equal $r.Stops '' 'a dry run stopped on a connector not reached'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'unreachable' } -DryRun $false
    Assert-Equal $r.Tried 'connector1.example.local' 'real run, first not reached: connectors tried'
    Assert-Equal $r.Stops $script:StopOwn1 'real run, first not reached: the stop'
    $r = Invoke-RunLoop -Fail @{ 'connector2.example.local' = 'refused' } -DryRun $false
    Assert-Equal $r.Status 'Success,Error,Skipped,Skipped' 'real run, second refused: statuses'
    # the refused stand-in has ErrorDetails in the shape PowerShell's source gives a failed
    # New-PSSession; without them the reason is read from the exception's own text, and the row
    # and the stop are the same
    $s = & $script:WinRMError 'connector1.example.local' 'refused'
    Assert-Equal $s.ErrorDetails.Message ('[connector1.example.local] ' + $s.Exception.Message) 'the refused stand-in has no ErrorDetails in the shape PowerShell gives them'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = [System.Management.Automation.ErrorRecord]::new($s.Exception, 'AccessDenied,PSSessionOpenFailed', [System.Management.Automation.ErrorCategory]::OpenError, $null) }
    Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' 'refused, no ErrorDetails: statuses'
    Assert-Equal $r.Rows[0].Message 'Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: Access is denied.' 'refused, no ErrorDetails: the row'
    Assert-Equal $r.Stops $script:Stop1 'refused, no ErrorDetails: the stop'
    # ErrorDetails that differ from the exception's text: the reason is read from them
    $d = & $script:WinRMError 'connector1.example.local' 'refused'
    $d.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('[connector1.example.local] Connecting to remote server connector1.example.local failed with the following error message : The user name or password is incorrect. For more information, see the about_Remote_Troubleshooting Help topic.')
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = $d }
    Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' 'refused, ErrorDetails other than the exception: statuses'
    Assert-Equal $r.Rows[0].Message 'Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: The user name or password is incorrect.' 'refused, ErrorDetails other than the exception: the row'
    # Not reached, under the error id and code of the stand-in before 2026-12-10 (53,
    # 'NetworkPathNotFound') and under the id 'x' with another code and the category
    # NotSpecified: the same connectors tried, statuses, rows and stops as with the stand-in's own
    # (WinRMOperationTimeout, -2144108250, OpenError), in a dry run and a real run
    $u = & $script:WinRMError 'connector1.example.local' 'unreachable'
    foreach ($o in @(@{ Code = 53; Id = 'NetworkPathNotFound,PSSessionOpenFailed'; Cat = 'OpenError' }, @{ Code = -2144108103; Id = 'x'; Cat = 'NotSpecified' })) {
        $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new($u.Exception.Message); $e.ErrorCode = $o.Code
        $other = [System.Management.Automation.ErrorRecord]::new($e, $o.Id, [System.Management.Automation.ErrorCategory]$o.Cat, $null); $other.ErrorDetails = $u.ErrorDetails
        foreach ($real in $false, $true) {
            $want = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'unreachable' } -DryRun (-not $real)
            $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = $other } -DryRun (-not $real)
            $sum = { param($R) "$($R.Tried) / $($R.Status) / $($R.Stops) / " + (@($R.Rows | ForEach-Object { $_.Message }) -join ' | ') }
            Assert-Equal (& $sum $r) (& $sum $want) "not reached, code $($o.Code), id $($o.Id), category $($o.Cat), real=${real}"
        }
    }
}
Invoke-TestCase 'WinRM 0x80090322 (wrong principal, 1.5.6): recognised as a string, an exception and an ErrorRecord (by the code in a text, by the transport error code, or by an HResult, each on any of the first ten exceptions of a chain, tried at every depth from 0 to 9, and none of the three at depth 10; in an ErrorRecord also when its ErrorDetails do not hold it), not as a refused sign-in' {
    $tx = { param([string]$Message, [int]$Code) $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new($Message); $e.ErrorCode = $Code; $e }
    $rec = { param($Ex, [string]$Fqid) [System.Management.Automation.ErrorRecord]::new($Ex, $Fqid, [System.Management.Automation.ErrorCategory]::OpenError, $null) }
    $seen = "Connecting to remote server connector1.example.local failed with the following error message : $script:WrongPrincipalText For more information, see the about_Remote_Troubleshooting Help topic."
    $yes = [ordered]@{
        'the message as a string'                  = $seen
        'the message in a transport exception'     = (& $tx $seen -2144108387)
        'the message in an ErrorRecord'            = (& $rec (& $tx $seen -2144108387) '-2144108387,PSSessionOpenFailed')
        'ErrorCode -2146893022, other words'       = (& $tx 'Connecting to remote server failed.' -2146893022)
        'HRESULT 0x80090322 on an inner exception' = [Exception]::new('outer', [System.Runtime.InteropServices.COMException]::new('failed', -2146893022))
        'only the code, upper case'                = 'The following error with error code 0X80090322 occurred while using Kerberos authentication.'
        'in ErrorDetails'                          = $(& { $r = & $rec ([Exception]::new('failed')) 'x,PSSessionOpenFailed'; $r.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($seen); $r })
    }
    # Made up: an ErrorRecord whose ErrorDetails repeat a text without the code, as PowerShell
    # gives them ('[<host>] ' before the message), while its exception has the number: the
    # exception is read too, not only the ErrorDetails.
    $plain = 'Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot process the request. An unknown security error occurred. For more information, see the about_Remote_Troubleshooting Help topic.'
    $yes['ErrorDetails without the code, ErrorCode -2146893022'] = $(& { $r = & $rec (& $tx $plain -2146893022) '-2146893022,PSSessionOpenFailed'; $r.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('[connector1.example.local] ' + $plain); $r })
    # Made up: the code on any of the first ten exceptions of a chain, the middle of one
    # included; depth 0 is the exception given. In each of the three ways it is recognised: as
    # the HResult of a COMException whose text lacks it ('hresult'), in WinRM's text in an
    # exception whose codes are not it ('text'), and as the error code of a transport exception
    # whose text lacks it ('transport'). Each at every depth from 0 to 9 (0 of 1, 0 of 3, 1 of 2,
    # 2 of 3, 2 of 4, 3 of 5, 4 of 6, 5 of 8, 6 of 9, 7 of 10, 8 of 11, 9 of 12), alone and
    # inside an ErrorRecord; at depth 10 of 12, past the ten looked at, none is taken (below).
    $new = { param([type]$Type, [string]$Message, $Inner) if ($Inner) { $Type::new($Message, [Exception]$Inner) } else { $Type::new($Message) } }
    $chain = { param([int]$At, [int]$Len, [string]$Way = 'hresult')
        $e = $null
        for ($d = $Len - 1; $d -ge 0; $d--) {
            if ($d -ne $At) { $e = & $new ([InvalidOperationException]) "e$d" $e }
            elseif ($Way -eq 'hresult') { $e = & $new ([System.Runtime.InteropServices.COMException]) "e$d" $e; $e.HResult = -2146893022 }
            elseif ($Way -eq 'text') { $e = & $new ([InvalidOperationException]) "e$d WinRM cannot process the request. The following error with error code 0x80090322 occurred while using Negotiate authentication: An unknown security error occurred." $e }
            else { $e = & $new ([System.Management.Automation.Remoting.PSRemotingTransportException]) "e$d" $e; $e.ErrorCode = -2146893022 } }
        $e }
    # where in a chain the code is, in any of the three ways, and how long the chain is
    $where = { param($E) $at = @(); $n = 0
        for (; $E; $n++) { if ([long]$E.HResult -eq -2146893022 -or [string]$E.Message -match '0x80090322' -or ($E -is [System.Management.Automation.Remoting.PSRemotingTransportException] -and [long]$E.ErrorCode -eq -2146893022)) { $at += $n }; $E = $E.InnerException }
        "at $($at -join ',') of $n" }
    foreach ($way in 'hresult', 'text', 'transport') {
        foreach ($c in @(@(0, 1), @(0, 3), @(1, 2), @(2, 3), @(2, 4), @(3, 5), @(4, 6), @(5, 8), @(6, 9), @(7, 10), @(8, 11), @(9, 12))) {
            $one = & $chain $c[0] $c[1] $way
            Assert-Equal (& $where $one) "at $($c[0]) of $($c[1])" "the made-up chain ($way, depth $($c[0]) of $($c[1])) does not hold the code at that depth alone, so the lines below would test nothing"
            $yes["$way, the code at depth $($c[0]) of a chain of $($c[1])"] = $one
            $yes["$way, the code at depth $($c[0]) of a chain of $($c[1]), in an ErrorRecord"] = (& $rec (& $chain $c[0] $c[1] $way) 'x,PSSessionOpenFailed')
        }
    }
    foreach ($k in $yes.Keys) {
        Assert-True (Test-WinRMWrongPrincipal $yes[$k]) "not taken as wrong principal: $k"
        Assert-True (-not (Test-WinRMSignInRefused $yes[$k])) "taken as a refused sign-in: $k"
    }
    $no = [ordered]@{
        'logon session does not exist' = 'WinRM cannot process the request. The following error with error code 0x8009030e occurred while using Negotiate authentication: A specified logon session does not exist.'
        'access denied'                = (& $rec (& $tx 'Access is denied.' 5) 'AccessDenied,PSSessionOpenFailed')
        'name not resolved'            = (& $tx 'The WinRM client cannot process the request because the server name cannot be resolved.' -2144108103)
        'no logon servers'             = (& $tx 'WinRM cannot process the request. The following error with errorcode 0x80090311 occurred while using Kerberos authentication: There are currently no logon servers available to service the logon request.' -2144108387)
        'nothing'                      = $null
        'a chain of twelve, no code'   = (& $chain -1 12)
        'ErrorDetails and exception without the code' = $(& { $r = & $rec (& $tx $plain -2144108387) '-2144108387,PSSessionOpenFailed'; $r.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('[connector1.example.local] ' + $plain); $r })
    }
    # past the first ten: the code at depth 10 of a chain of twelve, in each of the three ways
    foreach ($way in 'hresult', 'text', 'transport') {
        Assert-Equal (& $where (& $chain 10 12 $way)) 'at 10 of 12' "the made-up chain ($way, depth 10 of 12) does not hold the code at that depth alone"
        $no["$way, the code at depth 10 of a chain of 12, past the ten looked at"] = (& $chain 10 12 $way)
        $no["$way, the code at depth 10 of a chain of 12, in an ErrorRecord"] = (& $rec (& $chain 10 12 $way) 'x,PSSessionOpenFailed')
    }
    foreach ($k in $no.Keys) { Assert-True (-not (Test-WinRMWrongPrincipal $no[$k])) "taken as wrong principal: $k" }
    $m = Get-WinRMWrongPrincipalMessage 'connector1.example.local'
    foreach ($w in 'connector1.example.local by its name (0x80090322', 'HTTP/connector1.example.local', 'Kerberos Auth Service', 'Use -Mode SSH', 'spn_prefix', 'WSMAN/connector1.example.local', 'Nothing was changed on connector1.example.local.') { Assert-True ($m.Contains($w)) "the message lacks '$w': $m" }
    Assert-True (-not ($m -like 'Could not sign in to * over WinRM as *')) 'the message would stop the tenant as a refused sign-in'
}
Invoke-TestCase 'WinRM 0x80090322 in the real start loop (1.5.6): named for a group with KerberosAuthService (also an error known only by its number: the transport error code, an inner HResult, or the exception of an ErrorRecord whose ErrorDetails do not hold the code; also under another error id or category; the connector named as the fleet file gives it, letter case kept), the error as it is otherwise; neither stops a dry run' {
    $r = Invoke-RunLoop -Services 'DirectorySyncService,UserAuthService,KerberosAuthService' -Fail @{ 'connector1.example.local' = 'wrongprincipal' } -RunAsKind 'signin'
    Assert-Equal $r.Tried $script:All4 'Kerberos Auth, dry run: connectors tried'
    Assert-Equal $r.Status 'Error,DryRunPassed,DryRunPassed,DryRunPassed' 'Kerberos Auth, dry run: statuses'
    Assert-Equal $r.Rows[0].Message (Get-WinRMWrongPrincipalMessage 'connector1.example.local') 'Kerberos Auth: the row'
    Assert-Equal $r.Stops '' 'Kerberos Auth: a dry run stopped'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'wrongprincipal' }
    Assert-Equal $r.Status 'Error,DryRunPassed,DryRunPassed,DryRunPassed' 'no Kerberos Auth, dry run: statuses'
    Assert-True ($r.Rows[0].Message -like 'Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot process the request.*0x80090322*') "no Kerberos Auth: the row keeps its own error: $($r.Rows[0].Message)"
    $r = Invoke-RunLoop -Services 'DirectorySyncService,UserAuthService,KerberosAuthService' -Fail @{ 'connector1.example.local' = 'wrongprincipal' } -RunAsKind 'signin' -DryRun $false
    Assert-Equal $r.Tried 'connector1.example.local' 'Kerberos Auth, real run: connectors tried'
    Assert-Equal $r.Stops $script:StopOwn1 'Kerberos Auth, real run: the stop'
    # Made up: 0x80090322 known only by its number, WinRM's text without the code. The start
    # loop gives the gate the error itself, not its text, so each is named, in a dry run and a
    # real run; a group without Kerberos Auth keeps the error's own text.
    $plain = 'Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot process the request. An unknown security error occurred. For more information, see the about_Remote_Troubleshooting Help topic.'
    $byNumber = [ordered]@{
        'the transport error code' = { $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new($plain); $e.ErrorCode = -2146893022
            [System.Management.Automation.ErrorRecord]::new($e, '-2146893022,PSSessionOpenFailed', [System.Management.Automation.ErrorCategory]::OpenError, $null) }
        'an inner HResult' = { $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new($plain, [System.Runtime.InteropServices.COMException]::new('failed', -2146893022)); $e.ErrorCode = -2144108387
            [System.Management.Automation.ErrorRecord]::new($e, '-2144108387,PSSessionOpenFailed', [System.Management.Automation.ErrorCategory]::OpenError, $null) }
        'ErrorDetails without the code' = { $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new($plain); $e.ErrorCode = -2146893022
            $r = [System.Management.Automation.ErrorRecord]::new($e, '-2146893022,PSSessionOpenFailed', [System.Management.Automation.ErrorCategory]::OpenError, $null)
            $r.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('[connector1.example.local] ' + $plain); $r } }
    foreach ($n in $byNumber.Keys) {
        Assert-True ((& $byNumber[$n]).ToString() -notmatch '0x80090322') "only the number, ${n}: the text holds the code, so the lines below would test nothing"
        foreach ($real in $false, $true) {
            $r = Invoke-RunLoop -Services 'DirectorySyncService,UserAuthService,KerberosAuthService' -Fail @{ 'connector1.example.local' = (& $byNumber[$n]) } -RunAsKind 'signin' -DryRun (-not $real)
            Assert-Equal $r.Rows[0].Status 'Error' "only the number, $n, real=${real}: the status"
            Assert-Equal $r.Rows[0].Message (Get-WinRMWrongPrincipalMessage 'connector1.example.local') "only the number, $n, real=${real}: the row"
        }
        $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = (& $byNumber[$n]) }
        Assert-Equal $r.Rows[0].Message $plain "only the number, $n, no Kerberos Auth: the row"
    }
    # The stand-in's exception and ErrorDetails under another error id (the one it had before,
    # Invoke-Command's ',PSSessionStateBroken', and 'x') or another category (NotSpecified,
    # ConnectionError): the cause is named all the same, in a dry run and a real run. The id and
    # the category PowerShell gives this failure are read in its source, not seen in a failure.
    $wp = & $script:WinRMError 'connector1.example.local' 'wrongprincipal'
    foreach ($o in @(@{ Id = '-2144108387,PSSessionStateBroken'; Cat = 'OpenError' }, @{ Id = 'x'; Cat = 'OpenError' }, @{ Id = '-2144108387,PSSessionOpenFailed'; Cat = 'NotSpecified' }, @{ Id = '-2144108387,PSSessionOpenFailed'; Cat = 'ConnectionError' })) {
        $other = [System.Management.Automation.ErrorRecord]::new($wp.Exception, $o.Id, [System.Management.Automation.ErrorCategory]$o.Cat, $null); $other.ErrorDetails = $wp.ErrorDetails
        Assert-Equal "$($other.FullyQualifiedErrorId) $($other.CategoryInfo.Category)" "$($o.Id) $($o.Cat)" 'the made-up record does not have the id and category given'
        foreach ($real in $false, $true) {
            $r = Invoke-RunLoop -Services 'DirectorySyncService,UserAuthService,KerberosAuthService' -Fail @{ 'connector1.example.local' = $other } -RunAsKind 'signin' -DryRun (-not $real)
            Assert-Equal $r.Rows[0].Message (Get-WinRMWrongPrincipalMessage 'connector1.example.local') "id $($o.Id), category $($o.Cat), real=${real}: the row"
        }
    }
    # the connector named as the fleet file gives it (made up: a name in upper and lower case),
    # in a dry run and a real run
    $h = 'CONNECTOR1.Example.Local'
    foreach ($real in $false, $true) {
        $r = Invoke-RunLoop -FirstHost $h -Services 'DirectorySyncService,UserAuthService,KerberosAuthService' -Fail @{ $h = 'wrongprincipal' } -RunAsKind 'signin' -DryRun (-not $real)
        Assert-Equal $r.Tried.Split(',')[0] $h "letter case, real=${real}: the first connector tried"
        Assert-Equal $r.Rows[0].Message (Get-WinRMWrongPrincipalMessage $h) "letter case, real=${real}: the row"
        Assert-True ($r.Rows[0].Message.Contains('HTTP/CONNECTOR1.Example.Local ')) "letter case, real=${real}: the name is not kept in the row: $($r.Rows[0].Message)"
    }
}
Invoke-TestCase 'WinRM 0x80090322 (wrong principal, 1.5.6): the message word for word (reworded 2026-12-11: the cause as the likely one, with the setspn check; 2026-12-12: two ways on, SSH or Microsoft''s spn_prefix value, in the words the owner approved)' {
    # The start loop cases compare a row with what Get-WinRMWrongPrincipalMessage itself returns,
    # so they follow any rewording, and the case 'recognised as a string, an exception and an
    # ErrorRecord' holds seven fragments. Here every word is
    # held: a change to the message (the cause, the check, the ways on, 'Nothing was
    # changed') has to change this case too.
    Assert-Equal (Get-WinRMWrongPrincipalMessage 'connector1.example.local') 'WinRM could not sign in to connector1.example.local by its name (0x80090322, wrong principal): Kerberos made the ticket for another account. Likely cause: this connector''s group has Kerberos Auth Service, and its set-up gives the name HTTP/connector1.example.local, the name WinRM asks for, to an Active Directory account of its own. To check, run setspn -Q HTTP/connector1.example.local on a domain machine: it names the account that holds the name. Use -Mode SSH for this group, or set Microsoft''s spn_prefix value on this machine so that WinRM asks for WSMAN/connector1.example.local instead (see docs/Troubleshooting.md). Nothing was changed on connector1.example.local.' 'the message'
    # the end the owner approved on 2026-12-12, exactly, for the host given, and only once, at the end
    foreach ($h in 'connector1.example.local', 'connector2.example.local', 'CONNECTOR1.Example.Local') {
        $m = Get-WinRMWrongPrincipalMessage $h
        $tail = "Use -Mode SSH for this group, or set Microsoft's spn_prefix value on this machine so that WinRM asks for WSMAN/$h instead (see docs/Troubleshooting.md). Nothing was changed on $h."
        Assert-True ($m.EndsWith(' ' + $tail)) "the approved end, for ${h}: $m"
        Assert-Equal ([regex]::Matches($m, [regex]::Escape($tail)).Count) 1 "the approved end once, for $h"
    }
    # the host is the one given, in each of its five places (the sign-in, the name, the check, the WSMAN name, nothing changed)
    $m = Get-WinRMWrongPrincipalMessage 'connector2.example.local'
    Assert-Equal ([regex]::Matches($m, 'connector2\.example\.local').Count) 5 "the host given, in the message: $m"
    Assert-True ($m.Contains('setspn -Q HTTP/connector2.example.local on a domain machine')) "the check does not name the host given: $m"
    Assert-True ($m.Contains('so that WinRM asks for WSMAN/connector2.example.local instead')) "the WSMAN name is not the host given: $m"
    Assert-True ($m -notmatch 'connector1') "another host in the message: $m"
    # the cause is not stated as fact any more
    Assert-True ($m -notmatch 'cannot read the ticket|whose set-up gives') "the earlier wording, which stated the cause as fact: $m"
    # the earlier end (SSH as the only way, 'for this group.' then 'Nothing was changed') is gone
    Assert-True ($m -notmatch 'for this group\. Nothing was changed|proven route|Use SSH for those') "the earlier end: $m"
}
Invoke-TestCase 'WinRM 0x80090322 (wrong principal, 1.5.6): a neighbouring security code is not taken for it, as text or as a number' {
    $tx = { param([string]$Message, [int]$Code) $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new($Message); $e.ErrorCode = $Code; $e }
    # Made up: the two wordings this suite uses (Negotiate with 'error code', Kerberos with
    # 'errorcode'), each with the code beside 0x80090322 or one that shares most of its digits.
    $words = { param([string]$Code)
        "WinRM cannot process the request. The following error with error code $Code occurred while using Negotiate authentication: An unknown security error occurred."
        "WinRM cannot process the request. The following error with errorcode $Code occurred while using Kerberos authentication: An unknown security error occurred." }
    foreach ($c in '0x80090320', '0x80090321', '0x80090323', '0x80090324', '0x80090328', '0x8009032f', '0x80090302', '0x80090332', '0x80090022') {
        foreach ($w in @(& $words $c)) {
            Assert-True (-not (Test-WinRMWrongPrincipal $w)) "taken as wrong principal, as text: $w"
            Assert-True (-not (Test-WinRMWrongPrincipal (& $tx "Connecting to remote server connector1.example.local failed with the following error message : $w" -2144108387))) "taken as wrong principal, in a transport exception: $w"
        }
    }
    # the numbers either side of -2146893022, as a transport error code and as an HResult
    foreach ($n in -2146893024, -2146893023, -2146893021, -2146893020) {
        Assert-True (-not (Test-WinRMWrongPrincipal (& $tx 'Connecting to remote server failed.' $n))) "taken as wrong principal: ErrorCode $n"
        Assert-True (-not (Test-WinRMWrongPrincipal ([Exception]::new('outer', [System.Runtime.InteropServices.COMException]::new('failed', $n))))) "taken as wrong principal: HResult $n"
    }
    # the same lines with the code itself are taken for it, so the lines above test the code and not the wording
    foreach ($w in @(& $words '0x80090322')) {
        Assert-True (Test-WinRMWrongPrincipal $w) "not taken as wrong principal, as text: $w"
        Assert-True (Test-WinRMWrongPrincipal (& $tx "Connecting to remote server connector1.example.local failed with the following error message : $w" -2144108387)) "not taken as wrong principal, in a transport exception: $w"
    }
    Assert-True (Test-WinRMWrongPrincipal (& $tx 'Connecting to remote server failed.' -2146893022)) 'not taken as wrong principal: ErrorCode -2146893022'
}
Invoke-TestCase 'WinRM 0x80090322 in the real start loop (1.5.6): a Kerberos Auth group with another WinRM error keeps that error: a refused sign-in still stops the tenant, a connector not reached is not called wrong principal' {
    $k = 'DirectorySyncService,UserAuthService,KerberosAuthService'
    $r = Invoke-RunLoop -Services $k -Fail @{ 'connector1.example.local' = 'refused' } -RunAsKind 'signin'
    Assert-Equal $r.Tried 'connector1.example.local' 'Kerberos Auth, refused, dry run: connectors tried'
    Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' 'Kerberos Auth, refused, dry run: statuses'
    Assert-Equal $r.Rows[0].Message 'Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: Access is denied.' 'Kerberos Auth, refused: the row'
    Assert-Equal $r.Stops $script:Stop1 'Kerberos Auth, refused, dry run: the stop'
    $r = Invoke-RunLoop -Services $k -Fail @{ 'connector2.example.local' = 'refused' } -RunAsKind 'signin' -DryRun $false
    Assert-Equal $r.Tried 'connector1.example.local,connector2.example.local' 'Kerberos Auth, second refused, real run: connectors tried'
    Assert-Equal $r.Status 'Success,Error,Skipped,Skipped' 'Kerberos Auth, second refused, real run: statuses'
    $r = Invoke-RunLoop -Services $k -Fail @{ 'connector1.example.local' = 'unreachable' } -RunAsKind 'signin'
    Assert-Equal $r.Tried $script:All4 'Kerberos Auth, not reached, dry run: connectors tried'
    Assert-Equal $r.Status 'Error,DryRunPassed,DryRunPassed,DryRunPassed' 'Kerberos Auth, not reached, dry run: statuses'
    Assert-True ($r.Rows[0].Message -like 'Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot complete the operation.*') "Kerberos Auth, not reached: the row does not keep its own error: $($r.Rows[0].Message)"
    Assert-True ($r.Rows[0].Message -notmatch '0x80090322|wrong principal|-Mode SSH') "Kerberos Auth, not reached: the row is called wrong principal: $($r.Rows[0].Message)"
    Assert-Equal $r.Stops '' 'Kerberos Auth, not reached: a dry run stopped'
}
Invoke-TestCase 'WinRM in the real start loop: an error that is both a refused sign-in and 0x80090322 is taken as refused, so the tenant stops (the order of the two tests)' {
    # A shape nobody has seen, made up so that both tests are true: access denied by its code and
    # its id, with the words of 0x80090322. In doubt the tenant stops, so that an account the
    # connector may have refused is not tried on the next one.
    $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new("Connecting to remote server connector1.example.local failed with the following error message : $script:WrongPrincipalText For more information, see the about_Remote_Troubleshooting Help topic.")
    $e.ErrorCode = 5
    $both = [System.Management.Automation.ErrorRecord]::new($e, 'AccessDenied,PSSessionOpenFailed', [System.Management.Automation.ErrorCategory]::OpenError, $null)
    Assert-True ((Test-WinRMSignInRefused $both) -and (Test-WinRMWrongPrincipal $both)) 'the made-up error is not both a refused sign-in and wrong principal'
    $r = Invoke-RunLoop -Services 'DirectorySyncService,UserAuthService,KerberosAuthService' -Fail @{ 'connector1.example.local' = $both } -RunAsKind 'signin'
    Assert-Equal $r.Tried 'connector1.example.local' 'both, Kerberos Auth, dry run: connectors tried'
    Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' 'both, Kerberos Auth, dry run: statuses'
    Assert-True ($r.Rows[0].Message -like 'Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: WinRM cannot process the request. The following error with error code 0x80090322 occurred while using Negotiate authentication: *') "both: the row is not the refused sign-in: $($r.Rows[0].Message)"
    Assert-Equal $r.Stops $script:Stop1 'both, Kerberos Auth, dry run: the stop'
}
Invoke-TestCase 'WinRM 0x80090322 in the real start loop (1.5.6): a group that names services, but not Kerberos Auth, keeps WinRM''s own error' {
    foreach ($s in 'DirectorySyncService,UserAuthService', 'UserAuthService', 'DirectorySyncService,UserAuthService,VirtualAppService') {
        $r = Invoke-RunLoop -Services $s -Fail @{ 'connector1.example.local' = 'wrongprincipal' }
        Assert-Equal $r.Tried $script:All4 "Services ${s}: connectors tried"
        Assert-Equal $r.Status 'Error,DryRunPassed,DryRunPassed,DryRunPassed' "Services ${s}: statuses"
        Assert-True ($r.Rows[0].Message -like 'Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot process the request.*0x80090322*') "Services ${s}: the row does not keep its own error: $($r.Rows[0].Message)"
        Assert-True ($r.Rows[0].Message -notmatch 'Kerberos Auth Service|-Mode SSH') "Services ${s}: the row names Kerberos Auth: $($r.Rows[0].Message)"
    }
    # the same error with Kerberos Auth among the services is named, so the lines above test the services
    $r = Invoke-RunLoop -Services 'DirectorySyncService,UserAuthService,KerberosAuthService' -Fail @{ 'connector1.example.local' = 'wrongprincipal' } -RunAsKind 'signin'
    Assert-Equal $r.Rows[0].Message (Get-WinRMWrongPrincipalMessage 'connector1.example.local') 'with Kerberos Auth: the row'
}
Invoke-TestCase 'WinRM 0x80090322 in the real start loop (1.5.6): Kerberos Auth is found in Services in any letter case, in any place among the services (the example fleet file names it third of four), and in Services written as a list (Kerberos Auth first, in the middle or last, and in other letter case), as the run''s other tests of Services find it' {
    # A fleet file written by hand may name the services in other upper and lower case (the
    # wrapper takes any letter case, and -ImportFleet writes the usual one). The run's other tests
    # for Kerberos Auth (the domain admin account, the keytab and certificate modes) do not look
    # at letter case, so a group they take as Kerberos Auth must be named here too.
    foreach ($s in 'directorysyncservice,userauthservice,kerberosauthservice', 'KERBEROSAUTHSERVICE', 'DirectorySyncService, kerberosAuthService') {
        $r = Invoke-RunLoop -Services $s -Fail @{ 'connector1.example.local' = 'wrongprincipal' } -RunAsKind 'signin'
        Assert-Equal $r.Tried $script:All4 "Services ${s}: connectors tried"
        Assert-Equal $r.Status 'Error,DryRunPassed,DryRunPassed,DryRunPassed' "Services ${s}: statuses"
        Assert-Equal $r.Rows[0].Message (Get-WinRMWrongPrincipalMessage 'connector1.example.local') "Services ${s}: the row"
    }
    # the same in a real run
    $r = Invoke-RunLoop -Services 'kerberosauthservice' -Fail @{ 'connector1.example.local' = 'wrongprincipal' } -RunAsKind 'signin' -DryRun $false
    Assert-Equal $r.Rows[0].Message (Get-WinRMWrongPrincipalMessage 'connector1.example.local') 'lower case, real run: the row'
    # Kerberos Auth anywhere among the services, not only last: the order of the example fleet
    # file (FleetDeploy/fleet.example.psd1 names it third of four), first, and between two others
    # with spaces after the commas; in a dry run and a real run
    foreach ($s in 'DirectorySyncService,UserAuthService,KerberosAuthService,VirtualAppService', 'KerberosAuthService,UserAuthService', 'DirectorySyncService, KerberosAuthService, VirtualAppService') {
        foreach ($real in $false, $true) {
            $r = Invoke-RunLoop -Services $s -Fail @{ 'connector1.example.local' = 'wrongprincipal' } -RunAsKind 'signin' -DryRun (-not $real)
            Assert-Equal $r.Rows[0].Status 'Error' "Services ${s}, real=${real}: the status"
            Assert-Equal $r.Rows[0].Message (Get-WinRMWrongPrincipalMessage 'connector1.example.local') "Services ${s}, real=${real}: the row"
        }
    }
    Assert-True ((Get-Content -Raw -LiteralPath (Join-Path $repo 'FleetDeploy/fleet.example.psd1')) -match "Services\s*=\s*'DirectorySyncService,UserAuthService,KerberosAuthService,VirtualAppService'") 'the example fleet file no longer names the services in the order tried above'
    # Services written as a list (Services = @('...', '...') in a fleet file written by hand; the
    # Fleet File Reference describes one comma-separated text, and -ImportFleet writes that). The
    # run's -match tests of Services (the domain admin account, the keytab and certificate modes)
    # take a list as they take the text, so a group they take as Kerberos Auth is named here too,
    # and a list without Kerberos Auth keeps WinRM's own error. (Its one -notmatch test, the
    # RepairKeytab note of groups left out, does not: such a list is named there as left out, and
    # still repaired.)
    Assert-True ((Get-Command Invoke-RunLoop).Parameters['Services'].ParameterType -eq [object]) 'Invoke-RunLoop would turn a list of services into one text, so the lines below would test nothing'
    # Kerberos Auth last, first and in the middle of a list, and a list in other letter case
    $lists = @(@('DirectorySyncService', 'UserAuthService', 'KerberosAuthService'), @('KerberosAuthService', 'UserAuthService'), @('DirectorySyncService', 'KerberosAuthService', 'VirtualAppService'), @('directorysyncservice', 'KERBEROSAUTHSERVICE', 'virtualappservice'))
    foreach ($list in $lists) {
        foreach ($real in $false, $true) {
            $kind = "$(if ($real) { 'real' } else { 'dry' }) run, list $($list -join '|')"
            $r = Invoke-RunLoop -Services $list -Fail @{ 'connector1.example.local' = 'wrongprincipal' } -RunAsKind 'signin' -DryRun (-not $real)
            Assert-Equal $r.Rows[0].Status 'Error' "Services as a list, ${kind}: the status"
            Assert-Equal $r.Rows[0].Message (Get-WinRMWrongPrincipalMessage 'connector1.example.local') "Services as a list, ${kind}: the row"
        }
    }
    $r = Invoke-RunLoop -Services @('DirectorySyncService', 'UserAuthService') -Fail @{ 'connector1.example.local' = 'wrongprincipal' }
    Assert-Equal $r.Status 'Error,DryRunPassed,DryRunPassed,DryRunPassed' 'Services as a list without Kerberos Auth: statuses'
    Assert-True ($r.Rows[0].Message -like 'Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot process the request.*0x80090322*') "Services as a list without Kerberos Auth: the row does not keep its own error: $($r.Rows[0].Message)"
    Assert-True ($r.Rows[0].Message -notmatch 'Kerberos Auth Service|-Mode SSH') "Services as a list without Kerberos Auth: the row names Kerberos Auth: $($r.Rows[0].Message)"
    # and by the text: no test of Services for Kerberos Auth in the orchestrator looks at letter case
    Assert-True ($orchText -notmatch '-c(not)?(match|like|contains|eq|ne|in)\s+''[^'']*KerberosAuth') 'a test for KerberosAuthService in the orchestrator looks at letter case'
    Assert-True ([regex]::Matches($orchText, '\.Services\s+-(not)?match\s+''KerberosAuthService').Count -ge 2) 'the tests of Services for KerberosAuthService were not found in the orchestrator, so the line above proves nothing'
}
Invoke-TestCase 'WinRM 0x80090322 in the real start loop (1.5.6): the cause is named whatever the -Authentication value of the run (Negotiate, Kerberos, Default, CredSSP)' {
    # The failure of 2026-12-09 came with Negotiate, the default. The test for the cause does not
    # look at the value, so a Kerberos Auth group is named with the three others too. (Made up:
    # the stand-in's words say Negotiate whatever the value; what WinRM says for 0x80090322 with
    # another value has not been seen. With CredSSP the run asks for no domain admin account.)
    $k = 'DirectorySyncService,UserAuthService,KerberosAuthService'
    foreach ($a in 'Negotiate', 'Kerberos', 'Default', 'CredSSP') {
        $kind = $(if ($a -eq 'CredSSP') { '' } else { 'signin' })
        $r = Invoke-RunLoop -Services $k -Fail @{ 'connector1.example.local' = 'wrongprincipal' } -RunAsKind $kind -Auth $a
        Assert-Equal $r.Tried $script:All4 "-Authentication ${a}, dry run: connectors tried"
        Assert-Equal $r.Status 'Error,DryRunPassed,DryRunPassed,DryRunPassed' "-Authentication ${a}, dry run: statuses"
        Assert-Equal $r.Rows[0].Message (Get-WinRMWrongPrincipalMessage 'connector1.example.local') "-Authentication ${a}, dry run: the row"
        Assert-Equal $r.Stops '' "-Authentication ${a}, dry run: a stop"
        $r = Invoke-RunLoop -Services $k -Fail @{ 'connector1.example.local' = 'wrongprincipal' } -RunAsKind $kind -Auth $a -DryRun $false
        Assert-Equal $r.Tried 'connector1.example.local' "-Authentication ${a}, real run: connectors tried"
        Assert-Equal $r.Rows[0].Message (Get-WinRMWrongPrincipalMessage 'connector1.example.local') "-Authentication ${a}, real run: the row"
        # and a group without Kerberos Auth keeps WinRM's own error with that value
        $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'wrongprincipal' } -Auth $a
        Assert-True ($r.Rows[0].Message -like 'Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot process the request.*0x80090322*') "-Authentication ${a}, no Kerberos Auth: the row does not keep its own error: $($r.Rows[0].Message)"
    }
}
Invoke-TestCase 'WinRM 0x80090322 in the real start loop (1.5.6): both connectors of one Kerberos Auth group fail with 0x80090322 (what the lab dry run of 2026-12-09 met): each row named; a dry run goes on to the other group, a real run stops at the first' {
    $k = 'DirectorySyncService,UserAuthService,KerberosAuthService'
    $two = @{ 'connector1.example.local' = 'wrongprincipal'; 'connector2.example.local' = 'wrongprincipal' }
    $m1 = Get-WinRMWrongPrincipalMessage 'connector1.example.local'; $m2 = Get-WinRMWrongPrincipalMessage 'connector2.example.local'
    $later = 'not attempted - an earlier connector failed'
    $stop = $script:StopOwn1
    # a dry run: both are tried, both fail, the other group goes on; no stop
    $r = Invoke-RunLoop -Services $k -Fail $two -RunAsKind 'signin'
    Assert-Equal $r.Tried $script:All4 'dry run: connectors tried'
    Assert-Equal $r.Status 'Error,Error,DryRunPassed,DryRunPassed' 'dry run: statuses'
    Assert-Equal $r.Rows[0].Message $m1 'dry run: the first row'
    Assert-Equal $r.Rows[1].Message $m2 'dry run: the second row'
    Assert-Equal "$($r.Rows[2].Message)|$($r.Rows[3].Message)" '|' 'dry run: the rows of the other group'
    Assert-Equal $r.Stops '' 'dry run: a stop'
    $r = Invoke-RunLoop -Services $k -Fail $two -RunAsKind 'signin' -Parallel $true
    Assert-Equal $r.Tried $script:All4 'dry run, -Parallel: connectors tried'
    Assert-Equal $r.Status 'Error,Error,DryRunPassed,DryRunPassed' 'dry run, -Parallel: statuses'
    Assert-Equal "$($r.Rows[0].Message)|$($r.Rows[1].Message)" "$m1|$m2" 'dry run, -Parallel: the rows'
    Assert-Equal $r.Stops '' 'dry run, -Parallel: a stop'
    # a real run: the first is named too, and as for any connector that does not succeed
    # the ones not yet started are left alone, the second of the group among them
    $r = Invoke-RunLoop -Services $k -Fail $two -RunAsKind 'signin' -DryRun $false
    Assert-Equal $r.Tried 'connector1.example.local' 'real run: connectors tried'
    Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' 'real run: statuses'
    Assert-Equal $r.Rows[0].Message $m1 'real run: the first row'
    Assert-Equal "$($r.Rows[1].Message)|$($r.Rows[2].Message)|$($r.Rows[3].Message)" "$later|$later|$later" 'real run: the rows not started'
    Assert-Equal $r.Stops $stop 'real run: the stop'
    $r = Invoke-RunLoop -Services $k -Fail $two -RunAsKind 'signin' -DryRun $false -ContinueOtherTenants $true
    Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local,connector4.example.local' 'real run, -ContinueOtherTenants: connectors tried'
    Assert-Equal $r.Status 'Error,Skipped,Success,Success' 'real run, -ContinueOtherTenants: statuses'
    Assert-Equal "$($r.Rows[0].Message)|$($r.Rows[1].Message)" "$m1|$later" 'real run, -ContinueOtherTenants: the rows of the group'
    Assert-Equal $r.Stops $script:StopOwn1C 'real run, -ContinueOtherTenants: the stop'
    # -Parallel starts all four together, so both of the group are tried and both rows are named;
    # no connector is left to stop, so no stop is said (1.6.0; before, one for each failed row)
    $r = Invoke-RunLoop -Services $k -Fail $two -RunAsKind 'signin' -DryRun $false -Parallel $true
    Assert-Equal $r.Tried $script:All4 'real run, -Parallel: connectors tried'
    Assert-Equal $r.Status 'Error,Error,Success,Success' 'real run, -Parallel: statuses'
    Assert-Equal "$($r.Rows[0].Message)|$($r.Rows[1].Message)" "$m1|$m2" 'real run, -Parallel: the rows'
    Assert-Equal $r.Stops '' 'real run, -Parallel: a stop said with no connector left to stop'
}
Invoke-TestCase 'WinRM 0x80090322 in the real start loop (1.5.6): two groups in one run, one with Kerberos Auth and one without, both failing with 0x80090322: only the connector whose own group has Kerberos Auth is named, the other keeps WinRM''s own error; either group first, one connector at a time, with -Parallel and with -ParallelTenants, in a dry run and a real run' {
    # The example fleet file has such a pair: one group with Kerberos Auth, one without. The
    # test is of each connector's own group, not of the groups the run selected: a connector of
    # the group without Kerberos Auth is not told that its group has it.
    $k = 'DirectorySyncService,UserAuthService,KerberosAuthService,VirtualAppService'
    $nok = 'DirectorySyncService,UserAuthService,VirtualAppService'
    $own = 'Connecting to remote server connector?.example.local failed with the following error message : WinRM cannot process the request.*0x80090322*'
    # the first connector of each group fails; a real run one at a time goes on to the other
    # group only with -ContinueOtherTenants, so that both groups are tried
    $fail = @{ 'connector1.example.local' = 'wrongprincipal'; 'connector3.example.local' = 'wrongprincipal' }
    $shapes = [ordered]@{ 'dry run' = @{}; 'real run, -ContinueOtherTenants' = @{ DryRun = $false; ContinueOtherTenants = $true }
        'dry run, -Parallel' = @{ Parallel = $true }; 'real run, -Parallel' = @{ DryRun = $false; Parallel = $true }
        'dry run, -ParallelTenants' = @{ ParallelTenants = $true }; 'real run, -ParallelTenants' = @{ DryRun = $false; ParallelTenants = $true } }
    # a connector's row (with -ParallelTenants the rows are in the order the connectors started)
    $row = { param($R, [string]$HostName) @($R.Rows | Where-Object { $_.Connector -eq $HostName })[0] }
    foreach ($first in 'with', 'without') {
        if ($first -eq 'with') { $s1 = $k; $s2 = $nok; $named = 'connector1.example.local'; $plain = 'connector3.example.local' }
        else { $s1 = $nok; $s2 = $k; $named = 'connector3.example.local'; $plain = 'connector1.example.local' }
        foreach ($shape in $shapes.Keys) {
            $b = $shapes[$shape]; $p = "Kerberos Auth in the $(if ($first -eq 'with') { 'first' } else { 'second' }) group, $shape"
            $r = Invoke-RunLoop -Services $s1 -Services2 $s2 -Fail $fail -RunAsKind 'signin' @b
            Assert-True ($r.Tried -match 'connector1\.example\.local' -and $r.Tried -match 'connector3\.example\.local') "${p}: both failed connectors were not tried: $($r.Tried)"
            Assert-Equal "$((& $row $r $named).Status),$((& $row $r $plain).Status)" 'Error,Error' "${p}: the statuses of the two failed connectors"
            Assert-Equal (& $row $r $named).Message (Get-WinRMWrongPrincipalMessage $named) "${p}: the row of $named, whose group has Kerberos Auth"
            $m = [string](& $row $r $plain).Message
            Assert-True ($m -like $own -and $m.Contains($plain)) "${p}: the row of $plain, whose group has no Kerberos Auth, does not keep its own error: $m"
            Assert-True ($m -notmatch 'Kerberos Auth Service|-Mode SSH|wrong principal') "${p}: the row of $plain, whose group has no Kerberos Auth, names Kerberos Auth: $m"
            # neither is a refused sign-in, so no group is stopped for it in a dry run
            if (-not $b.ContainsKey('DryRun')) { Assert-Equal $r.Stops '' "${p}: a stop" }
        }
    }
    # the harness gives the second group its own Services (so the lines above test something)
    $r = Invoke-RunLoop -Services $k -Services2 '' -Fail $fail -RunAsKind 'signin'
    Assert-Equal (& $row $r 'connector1.example.local').Message (Get-WinRMWrongPrincipalMessage 'connector1.example.local') 'second group without Services: the row of the first'
    Assert-True ([string](& $row $r 'connector3.example.local').Message -like $own) "second group without Services: the harness gave it the first group's Services: $((& $row $r 'connector3.example.local').Message)"
}
Invoke-TestCase 'WinRM error-log line (1.5.6): one line of key=value pairs with the type, the codes as number and 0x hex, the error id, -Authentication, up to three inner exceptions (counted to ten) and the text on one line, every run of white space in a value (a line break, a tab, a form feed, a no-break space) one space; none of the odd inputs tried makes it throw' {
    $tx = { param([string]$Message, [int]$Code) $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new($Message); $e.ErrorCode = $Code; $e }
    $rec = { param($Ex, [string]$Fqid) [System.Management.Automation.ErrorRecord]::new($Ex, $Fqid, [System.Management.Automation.ErrorCategory]::OpenError, $null) }
    # the 0x80090322 stand-in of the start loop cases: its text has a line break and double spaces
    $d = Get-WinRMFailureDetail -Failure (& $script:WinRMError 'connector1.example.local' 'wrongprincipal') -HostName 'connector1.example.local' -Authentication 'Negotiate'
    Assert-Equal $d ('host=connector1.example.local auth=Negotiate type=System.Management.Automation.Remoting.PSRemotingTransportException code=-2144108387 codeHex=0x8033809D hresult=-2146233087 hresultHex=0x80131501 transport="An unknown security error occurred." id=-2144108387,PSSessionOpenFailed inner=0 message="Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot process the request. The following error with error code 0x80090322 occurred while using Negotiate authentication: An unknown security error occurred. This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified. If you trust the server identity, add the server name to the TrustedHosts list, and then retry the request. Use winrm.cmd to view or edit the TrustedHosts list. Note that computers in the TrustedHosts list might not be authenticated. For more information about how to edit the TrustedHosts list, run the following command: winrm help config. For more information, see the about_Remote_Troubleshooting Help topic."') 'the 0x80090322 stand-in (its transport message as recorded on 2026-12-12, the CR LF and NUL at its end gone)'
    Assert-True ($script:WrongPrincipalText -match '\n' -and $script:WrongPrincipalText -match '  ') 'the stand-in text no longer has a line break and double spaces to fold'
    # a refused sign-in under another -Authentication value
    Assert-Equal (Get-WinRMFailureDetail -Failure (& $rec (& $tx 'Access is denied.' 5) 'AccessDenied,PSSessionOpenFailed') -HostName 'connector2.example.local' -Authentication 'Kerberos') 'host=connector2.example.local auth=Kerberos type=System.Management.Automation.Remoting.PSRemotingTransportException code=5 codeHex=0x00000005 hresult=-2146233087 hresultHex=0x80131501 transport=none id=AccessDenied,PSSessionOpenFailed inner=0 message="Access is denied."' 'a refused sign-in'
    # an inner exception with a code of its own; an exception without an ErrorCode has none
    Assert-Equal (Get-WinRMFailureDetail -Failure ([Exception]::new('outer', [System.Runtime.InteropServices.COMException]::new('failed', -2146893022))) -HostName 'c1' -Authentication 'CredSSP') 'host=c1 auth=CredSSP type=System.Exception code=none codeHex=none hresult=-2146233088 hresultHex=0x80131500 transport=none id=none inner=1 inner1.type=System.Runtime.InteropServices.COMException inner1.code=-2146893022 inner1.codeHex=0x80090322 inner1.hresult=-2146893022 inner1.hresultHex=0x80090322 inner1.transport=none message=outer' 'an inner exception'
    # five inner exceptions: all counted, the first three given
    $deep = [Exception]::new('e5'); foreach ($n in 4..0) { $deep = [InvalidOperationException]::new("e$n", $deep) }
    $d = Get-WinRMFailureDetail -Failure $deep -HostName 'c1' -Authentication 'Default'
    Assert-True ($d.StartsWith('host=c1 auth=Default type=System.InvalidOperationException code=none codeHex=none hresult=-2146233079 hresultHex=0x80131509 transport=none id=none inner=5 inner1.type=System.InvalidOperationException ') -and $d.EndsWith(' inner3.hresultHex=0x80131509 inner3.transport=none message=e0')) "five inner exceptions: $d"
    Assert-True ($d -match ' inner3\.type=' -and $d -notmatch 'inner4\.') "not the first three inner exceptions: $d"
    # twelve inner exceptions: counted to ten and no further, the first three given
    $deep = [Exception]::new('e12'); foreach ($n in 11..0) { $deep = [InvalidOperationException]::new("e$n", $deep) }
    $d = Get-WinRMFailureDetail -Failure $deep -HostName 'c1' -Authentication 'Default'
    Assert-True ($d -match ' id=none inner=10 inner1\.type=System\.InvalidOperationException ' -and $d -match ' inner3\.type=' -and $d -notmatch 'inner4\.' -and $d.EndsWith(' message=e0')) "twelve inner exceptions: $d"
    # a value with white space is quoted, a double quote in it becomes a single quote ('), a line break a space
    $d = Get-WinRMFailureDetail -Failure (& $rec (& $tx "The server said `"no`".`r`n   Try again." 0) 'two words,PSSessionOpenFailed') -HostName 'c1' -Authentication 'Negotiate'
    Assert-True ($d.EndsWith(' code=0 codeHex=0x00000000 hresult=-2146233087 hresultHex=0x80131501 transport=none id="two words,PSSessionOpenFailed" inner=0 message="The server said ''no''. Try again."')) "quoting: $d"
    # a value with a double quote and no white space is in double quotes too, its quote a single quote
    Assert-Equal (Get-WinRMFailureDetail -Failure (& $rec ([Exception]::new('plain')) 'a"b,PSSessionOpenFailed') -HostName 'c1' -Authentication 'Negotiate') 'host=c1 auth=Negotiate type=System.Exception code=none codeHex=none hresult=-2146233088 hresultHex=0x80131500 transport=none id="a''b,PSSessionOpenFailed" inner=0 message=plain' 'a double quote and no white space'
    # an error code outside the signed 32-bit range is written as it is, with no hex form (made up: an
    # exception given an ErrorCode of its own; no error of New-PSSession is known to have such a code)
    $long = [Exception]::new('a long code'); $long | Add-Member -NotePropertyName ErrorCode -NotePropertyValue ([long]2148074274)
    Assert-Equal (Get-WinRMFailureDetail -Failure $long -HostName 'c1' -Authentication 'Negotiate') 'host=c1 auth=Negotiate type=System.Exception code=2148074274 codeHex=none hresult=-2146233088 hresultHex=0x80131500 transport=none id=none inner=0 message="a long code"' 'a code beyond 32 bits'
    # A code that is not a whole number is written as it is too, never as the number a cast would
    # make of it (2 of 2.5, 1 of True, 65 of the letter A, 0 of an empty text, 53 of '0x35'); a
    # whole number of any number type, or as text that reads back as that number (' 53 ',
    # '-2146893022'), keeps its number and its hex form; a text such as '053', '+53' or '5.0' is
    # written as it is, with no hex form.
    $codes = @(
        @{ Code = 2.5; Want = 'code=2.5 codeHex=none' }, @{ Code = 6.5; Want = 'code=6.5 codeHex=none' }, @{ Code = $true; Want = 'code=True codeHex=none' },
        @{ Code = [char]'A'; Want = 'code=A codeHex=none' }, @{ Code = ''; Want = 'code=none codeHex=none' }, @{ Code = '0x35'; Want = 'code=0x35 codeHex=none' },
        @{ Code = [long]53; Want = 'code=53 codeHex=0x00000035' }, @{ Code = [double]53; Want = 'code=53 codeHex=0x00000035' }, @{ Code = ' 53 '; Want = 'code=53 codeHex=0x00000035' },
        @{ Code = [int16]-1; Want = 'code=-1 codeHex=0xFFFFFFFF' }, @{ Code = '-2146893022'; Want = 'code=-2146893022 codeHex=0x80090322' }, @{ Code = 0; Want = 'code=0 codeHex=0x00000000' },
        @{ Code = '053'; Want = 'code=053 codeHex=none' }, @{ Code = '+53'; Want = 'code=+53 codeHex=none' }, @{ Code = '5.0'; Want = 'code=5.0 codeHex=none' })
    foreach ($c in $codes) {
        $odd = [Exception]::new('an odd code'); $odd | Add-Member -NotePropertyName ErrorCode -NotePropertyValue $c.Code
        Assert-Equal (Get-WinRMFailureDetail -Failure $odd -HostName 'c1' -Authentication 'Negotiate') "host=c1 auth=Negotiate type=System.Exception $($c.Want) hresult=-2146233088 hresultHex=0x80131500 transport=none id=none inner=0 message=`"an odd code`"" "an error code of type $($c.Code.GetType().Name), '$($c.Code)'"
    }
    $words = [Exception]::new('a code in words'); $words | Add-Member -NotePropertyName ErrorCode -NotePropertyValue 'E_FAIL 42'
    Assert-Equal (Get-WinRMFailureDetail -Failure ([Exception]::new('outer', $words)) -HostName 'c1' -Authentication 'Negotiate') 'host=c1 auth=Negotiate type=System.Exception code=none codeHex=none hresult=-2146233088 hresultHex=0x80131500 transport=none id=none inner=1 inner1.type=System.Exception inner1.code="E_FAIL 42" inner1.codeHex=none inner1.hresult=-2146233088 inner1.hresultHex=0x80131500 inner1.transport=none message=outer' 'a code in words, on an inner exception'
    # three inner exceptions of three types: inner1, inner2 and inner3 are the first, the second and the third
    $d = Get-WinRMFailureDetail -Failure ([InvalidOperationException]::new('outer', [ArgumentException]::new('a', [FormatException]::new('f', [TimeoutException]::new('t'))))) -HostName 'c1' -Authentication 'Negotiate'
    Assert-Equal $d 'host=c1 auth=Negotiate type=System.InvalidOperationException code=none codeHex=none hresult=-2146233079 hresultHex=0x80131509 transport=none id=none inner=3 inner1.type=System.ArgumentException inner1.code=none inner1.codeHex=none inner1.hresult=-2147024809 inner1.hresultHex=0x80070057 inner1.transport=none inner2.type=System.FormatException inner2.code=none inner2.codeHex=none inner2.hresult=-2146233033 inner2.hresultHex=0x80131537 inner2.transport=none inner3.type=System.TimeoutException inner3.code=none inner3.codeHex=none inner3.hresult=-2146233083 inner3.hresultHex=0x80131505 inner3.transport=none message=outer' 'three inner exceptions of three types'
    # An ErrorRecord whose exception has an inner one, as a transport error may have (made up):
    # type, code and hresult are those of the exception New-PSSession gave, not of the innermost
    # one, which follows as inner1.
    $te = [System.Management.Automation.Remoting.PSRemotingTransportException]::new('Connecting to remote server c1 failed.', [System.Runtime.InteropServices.COMException]::new('inner', -2146893022)); $te.ErrorCode = -2144108387
    Assert-Equal (Get-WinRMFailureDetail -Failure (& $rec $te '-2144108387,PSSessionOpenFailed') -HostName 'c1' -Authentication 'Negotiate') 'host=c1 auth=Negotiate type=System.Management.Automation.Remoting.PSRemotingTransportException code=-2144108387 codeHex=0x8033809D hresult=-2146233087 hresultHex=0x80131501 transport=none id=-2144108387,PSSessionOpenFailed inner=1 inner1.type=System.Runtime.InteropServices.COMException inner1.code=-2146893022 inner1.codeHex=0x80090322 inner1.hresult=-2146893022 inner1.hresultHex=0x80090322 inner1.transport=none message="Connecting to remote server c1 failed."' 'a record whose exception has an inner one'
    # white space at the ends of a value is dropped, and a value of only white space is none
    Assert-Equal (Get-WinRMFailureDetail -Failure ([Exception]::new("  The session ended.`r`n")) -HostName ' c1 ' -Authentication "Negotiate`t") 'host=c1 auth=Negotiate type=System.Exception code=none codeHex=none hresult=-2146233088 hresultHex=0x80131500 transport=none id=none inner=0 message="The session ended."' 'white space at the ends of a value'
    Assert-Equal (Get-WinRMFailureDetail -Failure " `t`r`n " -HostName 'c1' -Authentication 'Negotiate') 'host=c1 auth=Negotiate type=none code=none codeHex=none hresult=none hresultHex=none transport=none id=none inner=0 message=none' 'a text of only white space'
    # inside a value, a tab, a form feed and a no-break space are white space too: each run of
    # them, mixed or not, becomes one space
    Assert-Equal (Get-WinRMFailureDetail -Failure ([Exception]::new("a`tb`fc" + [char]0x00A0 + "d`t`te")) -HostName 'c1' -Authentication 'Negotiate') 'host=c1 auth=Negotiate type=System.Exception code=none codeHex=none hresult=-2146233088 hresultHex=0x80131500 transport=none id=none inner=0 message="a b c d e"' 'a tab, a form feed and a no-break space inside a value'
    # anything else: a line, not an error
    Assert-Equal (Get-WinRMFailureDetail -Failure 'only a message' -HostName 'c1' -Authentication 'Negotiate') 'host=c1 auth=Negotiate type=none code=none codeHex=none hresult=none hresultHex=none transport=none id=none inner=0 message="only a message"' 'a message'
    Assert-Equal (Get-WinRMFailureDetail -Failure $null -HostName '' -Authentication '') 'host=none auth=none type=none code=none codeHex=none hresult=none hresultHex=none transport=none id=none inner=0 message=none' 'nothing'
    foreach ($odd in @(1, 2), @{ a = 1 }, [Exception]::new($null), (& $rec ([Exception]::new('x')) '')) {
        $d = $null; try { $d = Get-WinRMFailureDetail -Failure $odd -HostName 'c1' -Authentication 'Negotiate' } catch { throw "it threw for $($odd.GetType().Name): $($_.Exception.Message)" }
        Assert-True ($d -match '^host=c1 auth=Negotiate type=\S+ code=\S+ codeHex=\S+ hresult=\S+ hresultHex=\S+ transport=\S+ id=\S+ inner=0 message=' -and $d -notmatch '[\r\n]') "an odd input: $d"
    }
}
Invoke-TestCase 'WinRM error-log line in the real start loop (1.5.6): one [winrm] line per failed session on each of the three paths (a refused sign-in, 0x80090322 named, any other error), before the row''s own entry; rows, statuses and stops as without an error log; no account name in it; the connector named as the fleet file gives it (letter case kept)' {
    $k = 'DirectorySyncService,UserAuthService,KerberosAuthService'
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acwinrm_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $w -Force
    # the [winrm] lines of an error log, without the time (the mark in lower case, as -Help and the
    # documents write it: a search of the log may look at letter case); where the first line that
    # matches is; and the line right after it
    $detail = { param([string]$File) @(Get-Content -LiteralPath $File | Where-Object { $_ -cmatch '^\S+ \[ERROR\] \[winrm\] ' } | ForEach-Object { $_ -creplace '^\S+ \[ERROR\] \[winrm\] ', '' }) }
    $at = { param([string]$File, [string]$Pattern) $n = 0; foreach ($l in @(Get-Content -LiteralPath $File)) { if ($l -cmatch $Pattern) { return $n }; $n++ }; -1 }
    $next = { param([string]$File, [string]$Pattern) $all = @(Get-Content -LiteralPath $File); $n = & $at $File $Pattern; if ($n -lt 0 -or $n + 1 -ge $all.Count) { return '' }; [string]$all[$n + 1] }
    # the outcome of a run with an error log against the same run with the stand-in that keeps nothing
    $same = { param($With, $Without, [string]$What)
        Assert-Equal $With.Tried $Without.Tried "${What}: connectors tried"
        Assert-Equal $With.Status $Without.Status "${What}: statuses"
        Assert-Equal (@($With.Rows | ForEach-Object { $_.Message }) -join "`n") (@($Without.Rows | ForEach-Object { $_.Message }) -join "`n") "${What}: rows"
        Assert-Equal $With.Stops $Without.Stops "${What}: stops" }
    # The stand-in of each path has ErrorDetails in the shape PowerShell's source gives a failed
    # New-PSSession ('[<host>] ' before the message), and a refused sign-in's reason is read from
    # them: so a change the line made to them would show in the rows compared below.
    foreach ($kind in 'refused', 'wrongprincipal', 'unreachable') {
        $s = & $script:WinRMError 'connector1.example.local' $kind
        Assert-Equal $s.ErrorDetails.Message ('[connector1.example.local] ' + $s.Exception.Message) "the $kind stand-in: its ErrorDetails"
    }
    try {
        # a refused sign-in, with -Authentication Kerberos
        $f = Join-Path $w 'refused.log'
        $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -Auth 'Kerberos' -ErrorLog $f
        & $same $r (Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -Auth 'Kerberos') 'refused'
        Assert-Equal $r.Rows[0].Message 'Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: Access is denied.' 'refused: the row'
        $d = @(& $detail $f)
        Assert-Equal $d.Count 1 'refused: [winrm] lines'
        Assert-Equal $d[0] 'host=connector1.example.local auth=Kerberos type=System.Management.Automation.Remoting.PSRemotingTransportException code=5 codeHex=0x00000005 hresult=-2146233087 hresultHex=0x80131501 transport=none id=AccessDenied,PSSessionOpenFailed inner=0 message="Connecting to remote server connector1.example.local failed with the following error message : Access is denied. For more information, see the about_Remote_Troubleshooting Help topic."' 'refused: the line'
        Assert-True ($d[0] -notmatch 'EXAMPLE\\|\badmin\b') "refused: the line names the account: $($d[0])"
        $own = & $at $f '^\S+ \[ERROR\] \[upgrade\] connector1\.example\.local: Could not sign in to connector1\.example\.local over WinRM as EXAMPLE\\admin: Access is denied\.$'
        Assert-True ($own -gt (& $at $f ' \[winrm\] host=connector1\.example\.local ')) "refused: the row's own entry is missing, or not after the [winrm] line (line $own)"
        Assert-Equal (@($r.Written | Select-Object -Unique) -join ',') $f 'refused: files written'
        # The whole log: its header, the [winrm] line, which is one line (the record is not given
        # with it, so no 'at line' and no call stack follow it), then the row's own entry with
        # where it was caught. Nothing else.
        $all = @(Get-Content -LiteralPath $f)
        Assert-True ($all.Count -ge 4 -and $all[0] -cmatch '^# Invoke-AccessConnectorUpgrade\.ps1 error log - created \S+$' -and $all[1] -cmatch '^\S+ \[ERROR\] \[winrm\] host=connector1\.example\.local ' -and $all[2] -cmatch '^\S+ \[ERROR\] \[upgrade\] connector1\.example\.local: Could not sign in to ' -and $all[3] -cmatch '^\S+ \[ERROR\]   at line \d+: ') "refused: the first four lines of the error log: $(@($all | Select-Object -First 4) -join ' || ')"
        $rest = @($all | Select-Object -Skip 4 | Where-Object { $_ -cnotmatch '^\S+ \[TRACE\]   ' })
        Assert-Equal ($rest -join ' || ') '' 'refused: lines of the error log after the first four that are not the call stack'
        # 0x80090322 on both connectors of a Kerberos Auth group: a line for each failed session
        $f = Join-Path $w 'wrongprincipal.log'
        $two = @{ 'connector1.example.local' = 'wrongprincipal'; 'connector2.example.local' = 'wrongprincipal' }
        $r = Invoke-RunLoop -Services $k -Fail $two -RunAsKind 'signin' -ErrorLog $f
        & $same $r (Invoke-RunLoop -Services $k -Fail $two -RunAsKind 'signin') '0x80090322'
        Assert-Equal $r.Rows[1].Message (Get-WinRMWrongPrincipalMessage 'connector2.example.local') '0x80090322: the second row'
        $d = @(& $detail $f)
        Assert-Equal $d.Count 2 '0x80090322: [winrm] lines'
        foreach ($n in 1, 2) {
            $l = $d[$n - 1]
            Assert-True ($l.StartsWith("host=connector$n.example.local auth=Negotiate type=System.Management.Automation.Remoting.PSRemotingTransportException code=-2144108387 codeHex=0x8033809D hresult=-2146233087 hresultHex=0x80131501 transport=`"An unknown security error occurred.`" id=-2144108387,PSSessionOpenFailed inner=0 message=`"Connecting to remote server connector$n.example.local failed with the following error message : WinRM cannot process the request. The following error with error code 0x80090322 occurred while using Negotiate authentication: An unknown security error occurred. This can occur if ")) "0x80090322: line ${n}: $l"
            Assert-True ($l -notmatch 'EXAMPLE\\|\badmin\b') "0x80090322: line $n names the account: $l"
            $own = & $at $f ('^\S+ \[ERROR\] \[upgrade\] connector' + $n + '\.example\.local: WinRM could not sign in to connector' + $n + '\.example\.local by its name \(0x80090322, wrong principal\)')
            Assert-True ($own -gt (& $at $f (' \[winrm\] host=connector' + $n + '\.example\.local '))) "0x80090322: the own entry of row $n is missing, or not after its [winrm] line (line $own)"
            $after = & $next $f (' \[winrm\] host=connector' + $n + '\.example\.local ')
            Assert-True ($after -cmatch ('^\S+ \[ERROR\] \[upgrade\] connector' + $n + '\.example\.local: WinRM could not sign in to ')) "0x80090322: the line right after the [winrm] line of row $n is not the row's own entry: $after"
        }
        # any other error (a connector not reached), with -Authentication CredSSP
        $f = Join-Path $w 'other.log'
        $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'unreachable' } -Auth 'CredSSP' -ErrorLog $f
        & $same $r (Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'unreachable' } -Auth 'CredSSP') 'not reached'
        $d = @(& $detail $f)
        Assert-Equal $d.Count 1 'not reached: [winrm] lines'
        Assert-Equal $d[0] 'host=connector1.example.local auth=CredSSP type=System.Management.Automation.Remoting.PSRemotingTransportException code=-2144108250 codeHex=0x80338126 hresult=-2146233087 hresultHex=0x80131501 transport=none id=WinRMOperationTimeout,PSSessionOpenFailed inner=0 message="Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot complete the operation. Verify that the specified computer name is valid, that the computer is accessible over the network, and that a firewall exception for the WinRM service is enabled and allows access from this computer. For more information, see the about_Remote_Troubleshooting Help topic."' 'not reached: the line'
        $own = & $at $f '^\S+ \[ERROR\] \[upgrade\] connector1\.example\.local: Connecting to remote server connector1\.example\.local failed with the following error message : WinRM cannot complete the operation\.'
        Assert-True ($own -gt (& $at $f ' \[winrm\] host=connector1\.example\.local ')) "not reached: the row's own entry is missing, or not after the [winrm] line (line $own)"
        $after = & $next $f ' \[winrm\] host=connector1\.example\.local '
        Assert-True ($after -cmatch '^\S+ \[ERROR\] \[upgrade\] connector1\.example\.local: Connecting to remote server ') "not reached: the line right after the [winrm] line is not the row's own entry: $after"
        # host= names the connector as the fleet file gives it, in its letter case (made up: a name
        # in upper and lower case)
        $f = Join-Path $w 'case.log'
        $null = Invoke-RunLoop -FirstHost 'CONNECTOR1.Example.Local' -Fail @{ 'CONNECTOR1.Example.Local' = 'unreachable' } -ErrorLog $f
        $d = @(& $detail $f)
        Assert-Equal $d.Count 1 'letter case: [winrm] lines'
        Assert-Equal $d[0] (Get-WinRMFailureDetail -Failure (& $script:WinRMError 'CONNECTOR1.Example.Local' 'unreachable') -HostName 'CONNECTOR1.Example.Local' -Authentication 'Negotiate') 'letter case: the line'
        Assert-True ($d[0].StartsWith('host=CONNECTOR1.Example.Local auth=Negotiate ')) "letter case: host= is not the name as given: $($d[0])"
        # a run in which every session opens writes no such line (and here no error log at all)
        $f = Join-Path $w 'none.log'
        $r = Invoke-RunLoop -ErrorLog $f
        Assert-Equal $r.Status 'DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed' 'no failure: statuses'
        Assert-True (-not (Test-Path -LiteralPath $f)) 'no failure: an error log was written'
    } finally { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'WinRM error-log line in the real start loop (1.5.6): a [winrm] line for every session that failed and for no other, each the whole line the builder gives for its error: in a real run as in a dry run, with -Parallel and -ParallelTenants, in both groups, whether or not the group has Kerberos Auth (0x80090322 on either kind, and a refused sign-in on a group with it), for an error that is not a transport error, and for each of eight sessions that all fail in one run (two groups of four); none for a session that opened and failed afterwards (at the copy, the start of the helper or the collection of its result), one connector at a time, with -Parallel and with -ParallelTenants, and none in SSH mode for a connector whose start fails (the copy)' {
    $k = 'DirectorySyncService,UserAuthService,KerberosAuthService'
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acwinrm_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $w -Force
    # the connectors that have a [winrm] line in an error log, by their number, in the order
    # written; only lines with the run's -Authentication value count
    $lines = { param([string]$File, [string]$Auth = 'Negotiate') (@(Get-Content -LiteralPath $File | Where-Object { $_ -cmatch ('^\S+ \[ERROR\] \[winrm\] host=connector(\d)\.example\.local auth=' + $Auth + ' type=') } | ForEach-Object { $Matches[1] }) -join ',') }
    # each [winrm] line whole, against what Get-WinRMFailureDetail gives for the same error (the
    # stand-in's error for that connector) with the run's -Authentication value: a line that
    # lost a field or a value, the error id among them, fails here in every run shape
    $whole = { param([string]$File, [hashtable]$Fail, [string]$What, [string]$Auth = 'Negotiate')
        $all = @(Get-Content -LiteralPath $File | Where-Object { $_ -cmatch '^\S+ \[ERROR\] \[winrm\] ' } | ForEach-Object { $_ -creplace '^\S+ \[ERROR\] \[winrm\] ', '' })
        Assert-True ($all.Count -gt 0) "${What}: no [winrm] line to compare"
        foreach ($l in $all) {
            $h = $(if ($l -cmatch '^host=(\S+) ') { $Matches[1] } else { '' })
            Assert-True ($Fail.ContainsKey($h)) "${What}: a [winrm] line for a connector that did not fail: $l"
            Assert-Equal $l (Get-WinRMFailureDetail -Failure (& $script:WinRMError $h $Fail[$h]) -HostName $h -Authentication $Auth) "${What}: the [winrm] line of $h"
        } }
    try {
        # every session fails: not reached, 0x80090322 named, 0x80090322 named, not reached
        $four = @{ 'connector1.example.local' = 'unreachable'; 'connector2.example.local' = 'wrongprincipal'; 'connector3.example.local' = 'wrongprincipal'; 'connector4.example.local' = 'unreachable' }
        # a real run, all four started together
        $f = Join-Path $w 'real-parallel.log'
        $r = Invoke-RunLoop -Services $k -Fail $four -RunAsKind 'signin' -DryRun $false -Parallel $true -ErrorLog $f
        Assert-Equal $r.Tried $script:All4 'real run, -Parallel: connectors tried'
        Assert-Equal $r.Status 'Error,Error,Error,Error' 'real run, -Parallel: statuses'
        Assert-Equal (& $lines $f) '1,2,3,4' 'real run, -Parallel: the connectors with a [winrm] line'
        & $whole $f $four 'real run, -Parallel'
        # a dry run, all four started together
        $f = Join-Path $w 'dry-parallel.log'
        $r = Invoke-RunLoop -Services $k -Fail $four -RunAsKind 'signin' -Parallel $true -ErrorLog $f
        Assert-Equal $r.Tried $script:All4 'dry run, -Parallel: connectors tried'
        Assert-Equal (& $lines $f) '1,2,3,4' 'dry run, -Parallel: the connectors with a [winrm] line'
        & $whole $f $four 'dry run, -Parallel'
        # a dry run, one at a time: it goes on, into the other group too
        $f = Join-Path $w 'dry.log'
        $r = Invoke-RunLoop -Services $k -Fail $four -RunAsKind 'signin' -ErrorLog $f
        Assert-Equal $r.Tried $script:All4 'dry run: connectors tried'
        Assert-Equal (& $lines $f) '1,2,3,4' 'dry run: the connectors with a [winrm] line'
        & $whole $f $four 'dry run'
        # a real run, one at a time: the first failure stops it, and that one session has its line
        $f = Join-Path $w 'real.log'
        $r = Invoke-RunLoop -Services $k -Fail $four -RunAsKind 'signin' -DryRun $false -ErrorLog $f
        Assert-Equal $r.Tried 'connector1.example.local' 'real run: connectors tried'
        Assert-Equal (& $lines $f) '1' 'real run: the connectors with a [winrm] line'
        & $whole $f $four 'real run'
        # a real run, one at a time, where the first session opens and the second fails: the
        # second has its line, and the run stops there
        $f = Join-Path $w 'real-second.log'
        $second = @{ 'connector2.example.local' = 'wrongprincipal'; 'connector3.example.local' = 'unreachable' }
        $r = Invoke-RunLoop -Services $k -Fail $second -RunAsKind 'signin' -DryRun $false -ErrorLog $f
        Assert-Equal $r.Tried 'connector1.example.local,connector2.example.local' 'real run, the second fails: connectors tried'
        Assert-Equal $r.Status 'Success,Error,Skipped,Skipped' 'real run, the second fails: statuses'
        Assert-Equal (& $lines $f) '2' 'real run, the second fails: the connectors with a [winrm] line'
        & $whole $f $second 'real run, the second fails'
        # a real run that goes on to the other group: the first connector of each
        $f = Join-Path $w 'real-continue.log'
        $r = Invoke-RunLoop -Services $k -Fail $four -RunAsKind 'signin' -DryRun $false -ContinueOtherTenants $true -ErrorLog $f
        Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local' 'real run, -ContinueOtherTenants: connectors tried'
        Assert-Equal (& $lines $f) '1,3' 'real run, -ContinueOtherTenants: the connectors with a [winrm] line'
        & $whole $f $four 'real run, -ContinueOtherTenants'
        # -ParallelTenants: one connector of each group at a time, the two together. A dry run goes
        # on to the second of each; a real run stops after the first two.
        $f = Join-Path $w 'dry-paralleltenants.log'
        $r = Invoke-RunLoop -Services $k -Fail $four -RunAsKind 'signin' -ParallelTenants $true -ErrorLog $f
        Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local,connector2.example.local,connector4.example.local' 'dry run, -ParallelTenants: connectors tried'
        Assert-Equal (& $lines $f) '1,3,2,4' 'dry run, -ParallelTenants: the connectors with a [winrm] line'
        & $whole $f $four 'dry run, -ParallelTenants'
        $f = Join-Path $w 'real-paralleltenants.log'
        $r = Invoke-RunLoop -Services $k -Fail $four -RunAsKind 'signin' -DryRun $false -ParallelTenants $true -ErrorLog $f
        Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local' 'real run, -ParallelTenants: connectors tried'
        Assert-Equal (& $lines $f) '1,3' 'real run, -ParallelTenants: the connectors with a [winrm] line'
        & $whole $f $four 'real run, -ParallelTenants'
        # only the sessions that failed: in a real run with -Parallel where two of the four open
        # (and with -Authentication Default: whether the line is written does not depend on the value)
        $f = Join-Path $w 'real-parallel-two.log'
        $two = @{ 'connector2.example.local' = 'wrongprincipal'; 'connector4.example.local' = 'unreachable' }
        $r = Invoke-RunLoop -Services $k -Fail $two -RunAsKind 'signin' -DryRun $false -Parallel $true -Auth 'Default' -ErrorLog $f
        Assert-Equal $r.Status 'Success,Error,Success,Error' 'real run, -Parallel, two fail: statuses'
        Assert-Equal (& $lines $f 'Default') '2,4' 'real run, -Parallel, two fail: the connectors with a [winrm] line'
        Assert-Equal (@(Get-Content -LiteralPath $f | Where-Object { $_ -match ' \[winrm\] ' }).Count) 2 'real run, -Parallel, two fail: [winrm] lines in all'
        & $whole $f $two 'real run, -Parallel, two fail' 'Default'
        # More than the four connectors of the other runs: eight in two groups of four, every
        # session failing (not reached and 0x80090322 in turn), one at a time in a dry run and
        # all together in a real run: each of the eight has its line, in the order they failed.
        $eight = @{}; foreach ($n in 1..8) { $eight["connector$n.example.local"] = $(if ($n % 2) { 'unreachable' } else { 'wrongprincipal' }) }
        foreach ($o in @(@{ What = 'eight, dry run'; B = @{} }, @{ What = 'eight, real run, -Parallel'; B = @{ DryRun = $false; Parallel = $true } })) {
            $b = $o.B
            $f = Join-Path $w (($o.What -replace '\W', '') + '.log')
            $r = Invoke-RunLoop -PerGroup 4 -Services $k -Fail $eight -RunAsKind 'signin' -ErrorLog $f @b
            Assert-Equal $r.Tried ((1..8 | ForEach-Object { "connector$_.example.local" }) -join ',') "$($o.What): connectors tried"
            Assert-Equal $r.Status ((1..8 | ForEach-Object { 'Error' }) -join ',') "$($o.What): statuses"
            Assert-Equal (& $lines $f) '1,2,3,4,5,6,7,8' "$($o.What): the connectors with a [winrm] line"
            & $whole $f $eight $o.What
        }
        # Whether or not the group has Kerberos Auth. In one dry run the first group has none and
        # the second has it, and the first connector of each fails with 0x80090322: the first
        # passes on WinRM's own error, the second is named; each has its line.
        $nok = 'DirectorySyncService,UserAuthService,VirtualAppService'
        $both = @{ 'connector1.example.local' = 'wrongprincipal'; 'connector3.example.local' = 'wrongprincipal' }
        $f = Join-Path $w 'groups-wrongprincipal.log'
        $r = Invoke-RunLoop -Services $nok -Services2 $k -Fail $both -RunAsKind 'signin' -ErrorLog $f
        Assert-Equal $r.Status 'Error,DryRunPassed,Error,DryRunPassed' '0x80090322, a group without Kerberos Auth and one with it: statuses'
        Assert-True ($r.Rows[0].Message -like 'Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot process the request.*0x80090322*' -and $r.Rows[2].Message -eq (Get-WinRMWrongPrincipalMessage 'connector3.example.local')) "0x80090322, a group without Kerberos Auth and one with it: the rows: $($r.Rows[0].Message) | $($r.Rows[2].Message)"
        Assert-Equal (& $lines $f) '1,3' '0x80090322, a group without Kerberos Auth and one with it: the connectors with a [winrm] line'
        & $whole $f $both '0x80090322, a group without Kerberos Auth and one with it'
        # A refused sign-in on a group with Kerberos Auth (the run stops there), in a dry run and a
        # real run; a refused one on a group without it is in the case on the three paths.
        foreach ($real in $false, $true) {
            $kind = $(if ($real) { 'real' } else { 'dry' })
            $f = Join-Path $w "refused-kerberos-$kind.log"
            $refused = @{ 'connector1.example.local' = 'refused' }
            $r = Invoke-RunLoop -Services $k -Fail $refused -RunAsKind 'signin' -DryRun (-not $real) -ErrorLog $f
            Assert-Equal $r.Rows[0].Message 'Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: Access is denied.' "refused, a group with Kerberos Auth, $kind run: the row"
            Assert-Equal $r.Stops $script:Stop1 "refused, a group with Kerberos Auth, $kind run: the stop"
            Assert-Equal (& $lines $f) '1' "refused, a group with Kerberos Auth, $kind run: the connectors with a [winrm] line"
            & $whole $f $refused "refused, a group with Kerberos Auth, $kind run"
        }
        # Every session that failed, whatever the error: one that is not a transport error (made
        # up: an InvalidOperationException; which errors of New-PSSession are not transport errors
        # has not been looked into) has its line too, in a dry run and in a real run.
        foreach ($real in $false, $true) {
            $kind = $(if ($real) { 'real' } else { 'dry' })
            $f = Join-Path $w "not-transport-$kind.log"
            $io = [System.Management.Automation.ErrorRecord]::new([InvalidOperationException]::new('The session could not be made (made up).'), 'InvalidOperation,PSSessionOpenFailed', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
            $r = Invoke-RunLoop -Services $k -Fail @{ 'connector1.example.local' = $io } -RunAsKind 'signin' -DryRun (-not $real) -ErrorLog $f
            Assert-Equal $r.Rows[0].Status 'Error' "not a transport error, $kind run: the status"
            Assert-Equal $r.Rows[0].Message 'The session could not be made (made up).' "not a transport error, $kind run: the row"
            $d = @(Get-Content -LiteralPath $f | Where-Object { $_ -match ' \[winrm\] ' })
            Assert-Equal $d.Count 1 "not a transport error, $kind run: [winrm] lines"
            Assert-True ($d[0] -cmatch '^\S+ \[ERROR\] \[winrm\] host=connector1\.example\.local auth=Negotiate type=System\.InvalidOperationException code=none codeHex=none hresult=-2146233079 hresultHex=0x80131509 transport=none id=InvalidOperation,PSSessionOpenFailed inner=0 message="The session could not be made \(made up\)\."$') "not a transport error, $kind run: the line: $($d[0])"
        }
        # And for no other: a session that did open has no such line, also when the copy to the
        # connector, the start of the helper or the collection of its result fails after it. That
        # failure has its own entry only. One connector at a time, and with -Parallel and
        # -ParallelTenants (connectors started together, their results collected after all of the
        # batch have started), in a dry run and a real run; the row found by the connector's name.
        $after = @{ copy = 'the copy to the connector failed (made up)'; start = 'the helper could not be started (made up)'; collect = 'the result could not be collected (made up)' }
        $opened = [ordered]@{ 'dry run' = @{}; 'real run' = @{ DryRun = $false }; 'dry run, -Parallel' = @{ Parallel = $true }; 'real run, -Parallel' = @{ DryRun = $false; Parallel = $true }
            'dry run, -ParallelTenants' = @{ ParallelTenants = $true }; 'real run, -ParallelTenants' = @{ DryRun = $false; ParallelTenants = $true } }
        foreach ($step in 'copy', 'start', 'collect') {
            foreach ($shape in $opened.Keys) {
                $b = $opened[$shape]
                $f = Join-Path $w ("later-$step-" + ($shape -replace '\W', '') + '.log')
                $r = Invoke-RunLoop -Services $k -Later @{ 'connector1.example.local' = $step } -RunAsKind 'signin' -ErrorLog $f @b
                Assert-True ($r.Tried.StartsWith('connector1.example.local')) "the $step fails, ${shape}: the session of the first connector was not opened: $($r.Tried)"
                $row1 = @($r.Rows | Where-Object { $_.Connector -eq 'connector1.example.local' })
                Assert-Equal $row1.Count 1 "the $step fails, ${shape}: rows of the first connector"
                Assert-Equal $row1[0].Status 'Error' "the $step fails, ${shape}: the status"
                Assert-Equal $row1[0].Message $after[$step] "the $step fails, ${shape}: the row"
                $text = Get-Content -Raw -LiteralPath $f
                Assert-True ($text -cmatch ('\[ERROR\] \[upgrade\] connector1\.example\.local: ' + [regex]::Escape($after[$step]))) "the $step fails, ${shape}: the failure's own entry is not in the error log: $text"
                Assert-True ($text -notmatch '\[winrm\]') "the $step fails, ${shape}: a [winrm] line was written for a session that did open: $text"
            }
        }
        # In SSH mode there is no WinRM session: a connector whose start fails (the copy to it,
        # made up) has the failure's own entry and no [winrm] line, one connector at a time and
        # with -Parallel, in a dry run and a real run.
        foreach ($shape in 'dry run', 'real run', 'dry run, -Parallel', 'real run, -Parallel') {
            $b = $opened[$shape]
            $f = Join-Path $w ('ssh-copy-' + ($shape -replace '\W', '') + '.log')
            $r = Invoke-RunLoop -LoopMode SSH -Services $k -Later @{ 'connector1.example.local' = 'copy' } -ErrorLog $f @b
            $row1 = @($r.Rows | Where-Object { $_.Connector -eq 'connector1.example.local' })
            Assert-Equal "$($row1.Count) $($row1[0].Status)" '1 Error' "SSH, the copy fails, ${shape}: the row of the first connector"
            Assert-Equal $row1[0].Message $after['copy'] "SSH, the copy fails, ${shape}: the row"
            $text = Get-Content -Raw -LiteralPath $f
            Assert-True ($text -cmatch ('\[ERROR\] \[upgrade\] connector1\.example\.local: ' + [regex]::Escape($after['copy']))) "SSH, the copy fails, ${shape}: the failure's own entry is not in the error log: $text"
            Assert-True ($text -notmatch '\[winrm\]') "SSH, the copy fails, ${shape}: a [winrm] line was written: $text"
        }
    } finally { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'WinRM error-log line in the real start loop (1.5.6): without -ErrorLog nothing is written (no error log, the line not in the audit log of a run with -AuditLog, no file in the temp folder or the current folder), and with it nothing new is on the screen as far as the suite sees it, on each of the three paths, in a dry run and a real run, one connector at a time, with -Parallel and with -ParallelTenants' {
    $k = 'DirectorySyncService,UserAuthService,KerberosAuthService'
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acwinrm_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $w -Force
    try {
        $paths = [ordered]@{
            'refused'     = @{ Fail = @{ 'connector1.example.local' = 'refused' } }
            '0x80090322'  = @{ Services = $k; RunAsKind = 'signin'; Fail = @{ 'connector1.example.local' = 'wrongprincipal' } }
            'not reached' = @{ Fail = @{ 'connector1.example.local' = 'unreachable' } } }
        # First, that this case sees each way to the screen it says nothing new comes by. Made up:
        # a Write-WinRMFailureDetail that puts a word out in each way (a function made here is found
        # before the script's), called by the start loop for the one session that fails.
        Assert-True (($script:UiOthers -contains 'Write-UiText') -and ($script:UiOthers -contains 'Write-UiBlank')) "the orchestrator's other screen functions were not found, so no stand-in notes a call of one: $($script:UiOthers -join ', ')"
        & {
            function Write-WinRMFailureDetail { param($Failure, [string]$HostName, [string]$Authentication)
                Say 'by Say'; Write-UiSection 'by Write-UiSection'; Write-RemoteLine 'by Write-RemoteLine'; Write-UiText 'by Write-UiText'
                Write-Host 'by Write-Host'; Write-Warning 'by Write-Warning'
                [Console]::Out.WriteLine('by the console'); [Console]::Error.WriteLine('by the error stream of the console') }
            $seen = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'unreachable' } -NoErrorLog $true
            Assert-True ($seen.Said -ccontains 'by Say') "not seen: Say ($($seen.Said -join ' | '))"
            Assert-True ($seen.Headings -ccontains 'by Write-UiSection') "not seen: Write-UiSection ($($seen.Headings -join ' | '))"
            Assert-True ($seen.Shown -ccontains 'by Write-RemoteLine') "not seen: Write-RemoteLine ($($seen.Shown -join ' | '))"
            foreach ($way in 'Write-UiText: by Write-UiText', 'InformationRecord: by Write-Host', 'WarningRecord: by Write-Warning') { Assert-True ($seen.Screen -ccontains $way) "not seen: '$way' ($($seen.Screen -join ' | '))" }
            $console = [string]($seen.Screen | Where-Object { $_ -like 'Console: *' })
            Assert-True ($console.Contains('by the console') -and $console.Contains('by the error stream of the console')) "not seen: text written straight to the console ($($seen.Screen -join ' | '))"
        }
        # A run without -ErrorLog, with the temp folder (TMPDIR, TMP and TEMP) and the current
        # folder (PowerShell's and the process's) pointed at two empty folders of this case: a file
        # the run writes there, through Add-Content or any other way, is found afterwards. The run
        # has an audit log too (-AuditLog; $script:AuditPath, which the start loop never writes),
        # a file in the temp folder that is not there before the run, and must not be after it.
        $bare = { param([hashtable]$A, [hashtable]$B, [string]$What)
            $tmp = Join-Path $w ('tmp-' + [guid]::NewGuid().ToString('N')); $cwd = Join-Path $w ('cwd-' + [guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path $tmp -Force; $null = New-Item -ItemType Directory -Path $cwd -Force
            $audit = Join-Path $tmp 'connector-fleet-audit.log'
            $keep = @{ TMPDIR = $env:TMPDIR; TMP = $env:TMP; TEMP = $env:TEMP; Dir = [Environment]::CurrentDirectory; AuditPath = $script:AuditPath }
            Push-Location -LiteralPath $cwd
            try {
                foreach ($v in 'TMPDIR', 'TMP', 'TEMP') { [Environment]::SetEnvironmentVariable($v, $tmp) }
                [Environment]::CurrentDirectory = $cwd
                $script:AuditPath = $audit
                Assert-True ([IO.Path]::GetTempPath().TrimEnd('\', '/') -eq $tmp.TrimEnd('\', '/')) "${What}: the temp folder was not moved for the run, so the check below would prove nothing: $([IO.Path]::GetTempPath())"
                $r = Invoke-RunLoop @A @B -NoErrorLog $true
            } finally {
                foreach ($v in 'TMPDIR', 'TMP', 'TEMP') { [Environment]::SetEnvironmentVariable($v, $keep[$v]) }
                [Environment]::CurrentDirectory = $keep.Dir; $script:AuditPath = $keep.AuditPath; Pop-Location }
            Assert-True (-not (Test-Path -LiteralPath $audit)) "${What}, no -ErrorLog: the audit log was written: $(Get-Content -Raw -LiteralPath $audit -ErrorAction SilentlyContinue)"
            $left = @(Get-ChildItem -LiteralPath $tmp, $cwd -Recurse -Force | ForEach-Object { $_.FullName.Substring($w.Length) })
            Assert-Equal ($left -join ', ') '' "${What}, no -ErrorLog: files written in the temp folder or the current folder"
            $r }
        # each path as a dry run and as a real run, one connector at a time and several started together
        $shapes = [ordered]@{ 'dry run' = @{}; 'real run' = @{ DryRun = $false }; 'dry run, -Parallel' = @{ Parallel = $true }; 'real run, -Parallel' = @{ DryRun = $false; Parallel = $true }
            'dry run, -ParallelTenants' = @{ ParallelTenants = $true }; 'real run, -ParallelTenants' = @{ DryRun = $false; ParallelTenants = $true } }
        foreach ($path in $paths.Keys) { foreach ($shape in $shapes.Keys) {
            $a = $paths[$path]; $b = $shapes[$shape]; $p = "$path, $shape"
            # the orchestrator's own Write-ErrorEntry both times: as a run without -ErrorLog has it, then with the file
            $none = & $bare $a $b $p
            $f = Join-Path $w (($p -replace '\W', '') + '.log')
            $with = Invoke-RunLoop @a @b -ErrorLog $f
            Assert-Equal $none.Written.Count 0 "${p}, no -ErrorLog: writes to a file ($($none.Written -join ', '))"
            # the run with the file did write the line, so the two runs differ in the log and must not on the screen
            Assert-True ((Get-Content -Raw -LiteralPath $f) -match '\[ERROR\] \[winrm\] host=connector1\.example\.local ') "${p}, -ErrorLog: no [winrm] line was written"
            Assert-True (@($none.Said | Where-Object { $_ -like 'connector1.example.local: *' }).Count -eq 1) "${p}: the row's own error is not on the screen once: $($none.Said -join ' | ')"
            Assert-Equal ($with.Said -join "`n") ($none.Said -join "`n") "${p}: the screen with -ErrorLog against the screen without"
            # and nothing reaches the screen any other way (Write-Host, a warning, text written to the console)
            Assert-Equal ($with.Screen -join "`n") '' "${p}, -ErrorLog: something came out of the start loop other than through Say"
            Assert-Equal ($none.Screen -join "`n") '' "${p}, no -ErrorLog: something came out of the start loop other than through Say"
            foreach ($s in @($with.Said) + @($none.Said)) { Assert-True ($s -notmatch 'codeHex=|hresult=|auth=|\[winrm\]|PSRemotingTransportException|PSSessionOpenFailed') "${p}: the line is on the screen: $s" }
            # the headings and the lines relayed from a connector, which do not go through Say
            Assert-True ($none.Headings -ccontains 'TENANT1 / connector1.example.local') "${p}: the heading of the first connector was not kept: $($none.Headings -join ' | ')"
            Assert-Equal ($with.Headings -join "`n") ($none.Headings -join "`n") "${p}: the headings with -ErrorLog against the headings without"
            Assert-Equal ($with.Shown -join "`n") ($none.Shown -join "`n") "${p}: the lines relayed from a connector with -ErrorLog against those without"
        } }
    } finally { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'WinRM error-log line in the real start loop (1.5.6): a registered password in WinRM''s text or in the error id is masked in it' {
    # Made up: no WinRM error is known to hold a password. The line passes through the same
    # masking as every entry of the error log, wherever in it the password is.
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acwinrm_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $w -Force
    Register-Secret 'Pa55word-in-a-winrm-error'
    try {
        $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new('Connecting to remote server connector1.example.local failed with the following error message : The password Pa55word-in-a-winrm-error was not taken. For more information, see the about_Remote_Troubleshooting Help topic.')
        $e.ErrorCode = 53
        $f = Join-Path $w 'errors.log'
        $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = [System.Management.Automation.ErrorRecord]::new($e, 'Pa55word-in-a-winrm-error,PSSessionOpenFailed', [System.Management.Automation.ErrorCategory]::OpenError, $null) } -ErrorLog $f
        $text = Get-Content -Raw -LiteralPath $f
        Assert-True ($text -notmatch 'Pa55word') "the password is in the error log: $text"
        $d = @(Get-Content -LiteralPath $f | Where-Object { $_ -match ' \[ERROR\] \[winrm\] ' })
        Assert-Equal $d.Count 1 '[winrm] lines'
        Assert-True ($d[0] -match ' id=\*{8},PSSessionOpenFailed ' -and $d[0] -match 'The password \*{8} was not taken\.') "not masked in the id and in the text: $($d[0])"
        Assert-True ($r.Rows[0].Message -notmatch 'Pa55word') "the password is in the row: $($r.Rows[0].Message)"
    } finally { $script:SecretValues.Clear(); Microsoft.PowerShell.Management\Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'WinRM error-log line in the real start loop (1.5.6): a registered password with a double quote, two spaces, a tab or a line break in it is masked too (each value is masked before it is folded and quoted)' {
    # Made up, as above. The line folds white space and turns a double quote into a single quote,
    # after which such a password would no longer be found: so each value is masked first.
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acwinrm_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $w -Force
    try {
        $n = 0
        foreach ($pw in 'Pa55"word-with-a-quote', 'Pa55  word-two-spaces', "Pa55`tword-a-tab", "Pa55`r`nword-a-line-break", ' Pa55word-spaces-round-it ') {
            $script:SecretValues.Clear(); Register-Secret $pw; $n++
            $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new("Connecting to remote server connector1.example.local failed with the following error message : The password <$pw> was not taken. For more information, see the about_Remote_Troubleshooting Help topic.")
            $e.ErrorCode = -2144108250
            $f = Join-Path $w "errors$n.log"
            $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = [System.Management.Automation.ErrorRecord]::new($e, "<$pw>,PSSessionOpenFailed", [System.Management.Automation.ErrorCategory]::OpenError, $null) } -ErrorLog $f
            $text = Get-Content -Raw -LiteralPath $f
            Assert-True ($text -notmatch 'Pa55|word-') "password ${n}: it, or a part of it, is in the error log: $text"
            $d = @(Get-Content -LiteralPath $f | Where-Object { $_ -match ' \[ERROR\] \[winrm\] ' })
            Assert-Equal $d.Count 1 "password ${n}: [winrm] lines"
            Assert-True ($d[0] -match ' id=<\*{8}>,PSSessionOpenFailed ' -and $d[0] -match 'The password <\*{8}> was not taken\.') "password ${n}: not masked whole in the id and in the text: $($d[0])"
            Assert-True ($r.Rows[0].Message -notmatch 'Pa55|word-') "password ${n}: it is in the row: $($r.Rows[0].Message)"
        }
        # A password with one space in it, and a text that holds it with a line break and an
        # indent where the space is (made up). Since 2026-12-11 Protect-Text finds a password
        # whose white space was changed, so the [winrm] line, the failure's own entry in the same
        # log, the row and the screen all mask it (before, only the [winrm] line did, once it was
        # folded).
        $script:SecretValues.Clear(); Register-Secret 'Pa55 word-one-space'
        $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new("Connecting to remote server connector1.example.local failed with the following error message : The password <Pa55`r`n   word-one-space> was not taken.")
        $f = Join-Path $w 'errors-folded.log'
        $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = [System.Management.Automation.ErrorRecord]::new($e, 'X,PSSessionOpenFailed', [System.Management.Automation.ErrorCategory]::OpenError, $null) } -ErrorLog $f
        $d = @(Get-Content -LiteralPath $f | Where-Object { $_ -match ' \[ERROR\] \[winrm\] ' })
        Assert-Equal $d.Count 1 'found after the fold: [winrm] lines'
        Assert-True ($d[0] -match 'The password <\*{8}> was not taken\.' -and $d[0] -notmatch 'Pa55|word-') "found after the fold: the finished line is not masked: $($d[0])"
        $text = Get-Content -Raw -LiteralPath $f
        Assert-True ($text -notmatch 'Pa55|word-') "line break and indent: the password, or a part of it, is in the error log: $text"
        Assert-True ($text -cmatch '\[ERROR\] \[upgrade\] connector1\.example\.local: [^\r\n]*The password <\*{8}> was not taken\.') "line break and indent: the failure's own entry is not masked: $text"
        Assert-True ($r.Rows[0].Message -match 'The password <\*{8}> was not taken\.' -and $r.Rows[0].Message -notmatch 'Pa55|word-') "line break and indent: the row is not masked: $($r.Rows[0].Message)"
        foreach ($s in $r.Said) { Assert-True ($s -notmatch 'Pa55|word-') "line break and indent: the password is on the screen: $s" }
        # the builder by itself gives the value masked, whatever is done with its line afterwards
        $script:SecretValues.Clear(); Register-Secret 'Pa55"word-with-a-quote'
        Assert-Equal (Get-WinRMFailureDetail -Failure 'it said Pa55"word-with-a-quote here' -HostName 'c1' -Authentication 'Negotiate') 'host=c1 auth=Negotiate type=none code=none codeHex=none hresult=none hresultHex=none transport=none id=none inner=0 message="it said ******** here"' 'the builder by itself'
    } finally { $script:SecretValues.Clear(); Microsoft.PowerShell.Management\Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'WinRM error-log line (transport= added 2026-12-11): WinRM''s own transport message (TransportMessage) right after the codes, folded, quoted and masked as every value; none when the exception has no such property or it is empty; for inner exceptions too; in the real start loop the [winrm] line has it, and the row and the screen are as before' {
    # Made up: the transport messages here (when this case was written no failed New-PSSession
    # had been seen with one; the two recorded on 2026-12-12 are in the stand-ins and in the
    # cases after this one). PowerShell's transport exception has the property, settable, and
    # empty unless set.
    $tx = { param([string]$Message, [int]$Code, $Transport) $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new($Message); $e.ErrorCode = $Code; if ($null -ne $Transport) { $e.TransportMessage = [string]$Transport }; $e }
    $rec = { param($Ex, [string]$Fqid) [System.Management.Automation.ErrorRecord]::new($Ex, $Fqid, [System.Management.Automation.ErrorCategory]::OpenError, $null) }
    Assert-True ([System.Management.Automation.Remoting.PSRemotingTransportException]::new('x').PSObject.Properties['TransportMessage']) 'the transport exception has no TransportMessage, so the cases below test nothing'
    # WinRM's text, with a line break, two spaces and a double quote in it
    $wt = "WinRM cannot process the request. The following error with error code 0x80090322 occurred while using Negotiate authentication: An unknown security error occurred.`r`n  Run `"winrm help config`"."
    $d = Get-WinRMFailureDetail -Failure (& $rec (& $tx 'Connecting to remote server c1 failed.' -2144108387 $wt) '-2144108387,PSSessionOpenFailed') -HostName 'c1' -Authentication 'Negotiate'
    Assert-Equal $d 'host=c1 auth=Negotiate type=System.Management.Automation.Remoting.PSRemotingTransportException code=-2144108387 codeHex=0x8033809D hresult=-2146233087 hresultHex=0x80131501 transport="WinRM cannot process the request. The following error with error code 0x80090322 occurred while using Negotiate authentication: An unknown security error occurred. Run ''winrm help config''." id=-2144108387,PSSessionOpenFailed inner=0 message="Connecting to remote server c1 failed."' 'a transport message'
    # one word: no quotes
    Assert-True ((Get-WinRMFailureDetail -Failure (& $tx 'm' 5 'Denied.') -HostName 'c1' -Authentication 'Negotiate').Contains(' hresultHex=0x80131501 transport=Denied. id=none ')) 'a transport message of one word'
    # none: a transport exception whose TransportMessage is not set, is empty or only white space; an exception of another type
    foreach ($o in @(@{ W = 'not set'; E = (& $tx 'm' 5 $null) }, @{ W = 'empty'; E = (& $tx 'm' 5 '') }, @{ W = 'only white space'; E = (& $tx 'm' 5 " `t`r`n ") }, @{ W = 'another type'; E = [InvalidOperationException]::new('m') })) {
        $d = Get-WinRMFailureDetail -Failure $o.E -HostName 'c1' -Authentication 'Negotiate'
        Assert-True ($d -cmatch ' hresultHex=0x[0-9A-F]{8} transport=none id=none inner=0 message=m$') "transport, $($o.W): $d"
    }
    # inner exceptions: each has its own transport= after its codes (inner1 a transport exception
    # with a message, inner2 one without, inner3 of another type)
    $i3 = [FormatException]::new('third'); $i2 = [System.Management.Automation.Remoting.PSRemotingTransportException]::new('second', $i3); $i1 = [System.Management.Automation.Remoting.PSRemotingTransportException]::new('first', $i2); $i1.TransportMessage = 'The WinRM client cannot process the request.'; $i1.ErrorCode = 53
    $d = Get-WinRMFailureDetail -Failure ([InvalidOperationException]::new('outer', $i1)) -HostName 'c1' -Authentication 'Negotiate'
    Assert-Equal $d 'host=c1 auth=Negotiate type=System.InvalidOperationException code=none codeHex=none hresult=-2146233079 hresultHex=0x80131509 transport=none id=none inner=3 inner1.type=System.Management.Automation.Remoting.PSRemotingTransportException inner1.code=53 inner1.codeHex=0x00000035 inner1.hresult=-2146233087 inner1.hresultHex=0x80131501 inner1.transport="The WinRM client cannot process the request." inner2.type=System.Management.Automation.Remoting.PSRemotingTransportException inner2.code=0 inner2.codeHex=0x00000000 inner2.hresult=-2146233087 inner2.hresultHex=0x80131501 inner2.transport=none inner3.type=System.FormatException inner3.code=none inner3.codeHex=none inner3.hresult=-2146233033 inner3.hresultHex=0x80131537 inner3.transport=none message=outer' 'inner exceptions'
    # masked: a registered password in it, also with its white space changed, on the exception and on an inner one
    try {
        $script:SecretValues.Clear(); Register-Secret ('Pa55' + '  ' + 'word-in-transport')
        foreach ($in in ('Pa55' + '  ' + 'word-in-transport'), "Pa55`r`n    word-in-transport", "Pa55`tword-in-transport") {
            $d = Get-WinRMFailureDetail -Failure (& $tx 'outer' 5 "The password <$in> was refused.") -HostName 'c1' -Authentication 'Negotiate'
            Assert-True ($d.Contains(' transport="The password <********> was refused." ') -and $d -notmatch 'Pa55|word-') "masked in transport=: $d"
            $d = Get-WinRMFailureDetail -Failure ([Exception]::new('outer', (& $tx 'inner' 5 "The password <$in> was refused."))) -HostName 'c1' -Authentication 'Negotiate'
            Assert-True ($d.Contains(' inner1.transport="The password <********> was refused." ') -and $d -notmatch 'Pa55|word-') "masked in inner1.transport=: $d"
        }
    } finally { $script:SecretValues.Clear() }
    # in the real start loop: the 0x80090322 stand-in and a connector not reached, each with WinRM's
    # text as its transport message; the [winrm] line has it, the rows and the screen are as
    # with the stand-in's own transport message (none for the connector not reached), in a dry
    # run and a real run
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acwinrm_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $w -Force
    try {
        $k = 'DirectorySyncService,UserAuthService,KerberosAuthService'
        foreach ($kind in 'wrongprincipal', 'unreachable') {
            foreach ($real in $false, $true) {
                $s = & $script:WinRMError 'connector1.example.local' $kind
                $s.Exception.TransportMessage = $(if ($kind -eq 'wrongprincipal') { $script:WrongPrincipalText } else { 'WinRM cannot complete the operation.' })
                $f = Join-Path $w "$kind-$real.log"
                $with = Invoke-RunLoop -Services $k -RunAsKind 'signin' -Fail @{ 'connector1.example.local' = $s } -DryRun (-not $real) -ErrorLog $f
                $plain = Invoke-RunLoop -Services $k -RunAsKind 'signin' -Fail @{ 'connector1.example.local' = $kind } -DryRun (-not $real) -ErrorLog (Join-Path $w "$kind-$real-plain.log")
                $line = @(Get-Content -LiteralPath $f | Where-Object { $_ -match ' \[ERROR\] \[winrm\] ' })
                Assert-Equal $line.Count 1 "$kind, real=${real}: [winrm] lines"
                $want = ' transport="' + (($s.Exception.TransportMessage -replace '\s+', ' ').Trim()) + '" id='
                Assert-True ($line[0].Contains(' hresultHex=0x80131501' + $want)) "$kind, real=${real}: the transport message is not right after the codes: $($line[0])"
                Assert-Equal ($line[0] -creplace '^\S+ \[ERROR\] \[winrm\] ', '') (Get-WinRMFailureDetail -Failure $s -HostName 'connector1.example.local' -Authentication 'Negotiate') "$kind, real=${real}: the whole line"
                Assert-Equal ((@($with.Rows | ForEach-Object { $_.Message }) -join "`n") + '|' + $with.Status + '|' + $with.Stops) ((@($plain.Rows | ForEach-Object { $_.Message }) -join "`n") + '|' + $plain.Status + '|' + $plain.Stops) "$kind, real=${real}: rows, statuses and stops"
                Assert-Equal ($with.Said -join "`n") ($plain.Said -join "`n") "$kind, real=${real}: the screen"
                foreach ($x in $with.Said) { Assert-True ($x -notmatch 'transport=') "$kind, real=${real}: the line is on the screen: $x" }
            }
        }
    } finally { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'WinRM error-log line (2026-12-12): a control character in a value (the NUL WinRM''s transport message ended in, an escape, a bell, DEL and the like) becomes a space, after the mask and before the fold, in every value: transport="An unknown security error occurred." for the ending seen on 2026-12-12 (white space, assumed CR LF, and a NUL), the message, the id and an inner exception clean too; in the real start loop no [winrm] line holds a control character and the error log no NUL, for each of the three 2026-12-12 stand-ins' {
    $tx = { param([string]$Message, [int]$Code, $Transport) $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new($Message); $e.ErrorCode = $Code; if ($null -ne $Transport) { $e.TransportMessage = [string]$Transport }; $e }
    $rec = { param($Ex, [string]$Fqid) [System.Management.Automation.ErrorRecord]::new($Ex, $Fqid, [System.Management.Automation.ErrorCategory]::OpenError, $null) }
    $nul = [string][char]0
    # the control characters in a text (U+0000 to U+001F and U+007F to U+009F), counted
    $bad = { param([string]$Line) @($Line.ToCharArray() | Where-Object { [int]$_ -lt 0x20 -or ([int]$_ -ge 0x7F -and [int]$_ -le 0x9F) }).Count }
    # the ending recorded on 2026-12-12: WinRM's text, then white space (assumed CR LF) and a NUL
    $d = Get-WinRMFailureDetail -Failure (& $rec (& $tx 'Connecting to remote server c1 failed.' -2144108387 ("An unknown security error occurred.`r`n" + $nul)) '-2144108387,PSSessionOpenFailed') -HostName 'c1' -Authentication 'Negotiate'
    Assert-Equal $d 'host=c1 auth=Negotiate type=System.Management.Automation.Remoting.PSRemotingTransportException code=-2144108387 codeHex=0x8033809D hresult=-2146233087 hresultHex=0x80131501 transport="An unknown security error occurred." id=-2144108387,PSSessionOpenFailed inner=0 message="Connecting to remote server c1 failed."' 'the recorded ending'
    Assert-Equal (& $bad $d) 0 "the recorded ending: control characters in the line: $d"
    # as the log file showed it before the fix: one space, then the NUL
    Assert-True ((Get-WinRMFailureDetail -Failure (& $tx 'm' 5 ('An unknown security error occurred. ' + $nul)) -HostName 'c1' -Authentication 'Negotiate').Contains(' transport="An unknown security error occurred." id=')) 'one space and a NUL'
    # a NUL in the message, in the error id and in an inner exception's transport message
    $d = Get-WinRMFailureDetail -Failure (& $rec ([Exception]::new("Access is${nul}denied.", (& $tx 'inner' 5 ('Denied.' + $nul)))) "x${nul}y,PSSessionOpenFailed") -HostName 'c1' -Authentication 'Negotiate'
    Assert-Equal $d 'host=c1 auth=Negotiate type=System.Exception code=none codeHex=none hresult=-2146233088 hresultHex=0x80131500 transport=none id="x y,PSSessionOpenFailed" inner=1 inner1.type=System.Management.Automation.Remoting.PSRemotingTransportException inner1.code=5 inner1.codeHex=0x00000005 inner1.hresult=-2146233087 inner1.hresultHex=0x80131501 inner1.transport=Denied. message="Access is denied."' 'a NUL in the message, the id and an inner transport message'
    # an escape, a bell, DEL, U+009F, a NUL and a vertical tab: each a space, then folded
    $mix = 'a' + [char]0x1B + 'b' + [char]7 + 'c' + [char]0x7F + 'd' + [char]0x9F + $nul + 'e' + [char]0x0B + 'f'
    Assert-Equal (Get-WinRMFailureDetail -Failure ([Exception]::new($mix)) -HostName 'c1' -Authentication 'Negotiate') 'host=c1 auth=Negotiate type=System.Exception code=none codeHex=none hresult=-2146233088 hresultHex=0x80131500 transport=none id=none inner=0 message="a b c d e f"' 'other control characters'
    # a value of only control characters is none
    Assert-True ((Get-WinRMFailureDetail -Failure (& $tx 'm' 5 ("`r`n" + $nul + $nul)) -HostName 'c1' -Authentication 'Negotiate').Contains(' transport=none id=')) 'a transport message of only control characters'
    # masked first: a password with a tab in it (a control character too) is masked as typed, then the NUL after it is cleaned
    try {
        $script:SecretValues.Clear(); Register-Secret "Pa55`tword-and-a-nul"
        $d = Get-WinRMFailureDetail -Failure (& $tx 'm' 5 ("The password <Pa55`tword-and-a-nul> was refused.`r`n" + $nul)) -HostName 'c1' -Authentication 'Negotiate'
        Assert-True ($d.Contains(' transport="The password <********> was refused." id=') -and $d -notmatch 'Pa55|word-' -and (& $bad $d) -eq 0) "masked, then cleaned: $d"
    } finally { $script:SecretValues.Clear() }
    # the real start loop, with -ErrorLog, for each of the three stand-ins of 2026-12-12
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acwinrm_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $w -Force
    try {
        $k = 'DirectorySyncService,UserAuthService,KerberosAuthService'
        foreach ($kind in 'wrongprincipal', 'wrongprincipalkerberos', 'nosession') {
            Assert-True ((& $script:WinRMError 'connector1.example.local' $kind).Exception.TransportMessage.EndsWith("`r`n" + $nul)) "the $kind stand-in no longer ends its transport message in CR LF and a NUL, so the lines below would test nothing"
            $f = Join-Path $w "$kind.log"
            $null = Invoke-RunLoop -Services $k -RunAsKind 'signin' -Fail @{ 'connector1.example.local' = $kind } -ErrorLog $f
            Assert-True (-not ([IO.File]::ReadAllText($f)).Contains($nul)) "${kind}: a NUL in the error log"
            $d = @(Get-Content -LiteralPath $f | Where-Object { $_ -match ' \[ERROR\] \[winrm\] ' })
            Assert-Equal $d.Count 1 "${kind}: [winrm] lines"
            Assert-Equal (& $bad $d[0]) 0 "${kind}: control characters in the [winrm] line: $($d[0])"
            $want = $(if ($kind -eq 'nosession') { 'A specified logon session does not exist. It may already have been terminated.' } else { 'An unknown security error occurred.' })
            Assert-True ($d[0].Contains(' hresultHex=0x80131501 transport="' + $want + '" id=')) "${kind}: the transport message: $($d[0])"
        }
    } finally { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'WinRM stand-ins (2026-12-12): the 0x80090322 and refused sign-in stand-ins carry what the lab recorded (type, ErrorCode, HResult, error id, no inner exception, transport text and message) and the assumed CR LF + NUL ending of the transport message (the NUL recorded for 0x80090322 only); the forced-Kerberos one the Negotiate values (assumed: only its message was seen); ErrorDetails in the shape PowerShell gives them, the refused one with PowerShell''s ''Other Possible Cause'' tail' {
    $h = 'connector1.example.local'
    $nul = [string][char]0
    $want = @(
        @{ Kind = 'wrongprincipal'; Code = -2144108387; Id = '-2144108387,PSSessionOpenFailed'; Transport = "An unknown security error occurred.`r`n$nul"; Text = $script:WrongPrincipalText; Tail = '' },
        @{ Kind = 'wrongprincipalkerberos'; Code = -2144108387; Id = '-2144108387,PSSessionOpenFailed'; Transport = "An unknown security error occurred.`r`n$nul"; Text = $script:WrongPrincipalKerberosText; Tail = '' },
        @{ Kind = 'nosession'; Code = 1312; Id = '1312,PSSessionOpenFailed'; Transport = "A specified logon session does not exist. It may already have been terminated.`r`n$nul"; Text = $script:LogonSessionText; Tail = ' Other Possible Cause: -The domain or computer name was not included with the specified credential, for example: DOMAIN\UserName or COMPUTER\UserName.' })
    foreach ($o in $want) {
        $s = & $script:WinRMError $h $o.Kind
        $p = "the $($o.Kind) stand-in"
        Assert-Equal $s.Exception.GetType().FullName 'System.Management.Automation.Remoting.PSRemotingTransportException' "${p}: the type"
        Assert-Equal $s.Exception.ErrorCode $o.Code "${p}: ErrorCode"
        Assert-Equal $s.Exception.HResult -2146233087 "${p}: HResult"
        Assert-Equal $s.FullyQualifiedErrorId $o.Id "${p}: the error id"
        Assert-True ($null -eq $s.Exception.InnerException) "${p}: an inner exception"
        Assert-Equal $s.Exception.TransportMessage $o.Transport "${p}: the transport message"
        Assert-Equal $s.Exception.Message ("Connecting to remote server $h failed with the following error message : " + $o.Text + ' For more information, see the about_Remote_Troubleshooting Help topic.') "${p}: the message"
        Assert-Equal $s.ErrorDetails.Message ("[$h] " + $s.Exception.Message + $o.Tail) "${p}: ErrorDetails"
    }
    # the refused sign-in's words as recorded (folded), so that a change to the stand-in shows
    Assert-Equal ($script:LogonSessionText -replace '\s+', ' ') 'WinRM cannot process the request. The following error with error code 0x8009030e occurred while using Negotiate authentication: A specified logon session does not exist. It may already have been terminated. This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified. If you trust the server identity, add the server name to the TrustedHosts list, and then retry the request. Use winrm.cmd to view or edit the TrustedHosts list. Note that computers in the TrustedHosts list might not be authenticated. For more information about how to edit the TrustedHosts list, run the following command: winrm help config.' 'the refused sign-in text'
}
Invoke-TestCase 'WinRM refused sign-in as recorded on 2026-12-12 (an account that does not exist, Negotiate: 1312, ''1312,PSSessionOpenFailed'', ErrorDetails with PowerShell''s ''Other Possible Cause'' tail): refused and not wrong principal; in the real start loop, for a group with Kerberos Auth and one without, in a dry run and a real run, the tenant stops (the Stopping line, the next connectors Skipped), the row has the shortened reason, and the [winrm] line has the recorded codes, id and transport message and the whole message' {
    $h = 'connector1.example.local'
    $s = & $script:WinRMError $h 'nosession'
    foreach ($o in @(@{ W = 'the ErrorRecord'; F = $s }, @{ W = 'its exception'; F = $s.Exception }, @{ W = 'its message as a text'; F = $s.Exception.Message }, @{ W = 'its ErrorDetails as a text'; F = $s.ErrorDetails.Message })) {
        Assert-True (Test-WinRMSignInRefused $o.F) "not taken as a refused sign-in: $($o.W)"
        Assert-True (-not (Test-WinRMWrongPrincipal $o.F)) "taken as wrong principal: $($o.W)"
    }
    $reason = 'WinRM cannot process the request. The following error with error code 0x8009030e occurred while using Negotiate authentication: A specified logon session does not exist. It may already have been terminated. Other Possible Cause: -The domain or computer name was not included with the specified credential, for example: DOMAIN\UserName or COMPUTER\UserName.'
    $row = 'Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: ' + $reason
    $line = 'host=connector1.example.local auth=Negotiate type=System.Management.Automation.Remoting.PSRemotingTransportException code=1312 codeHex=0x00000520 hresult=-2146233087 hresultHex=0x80131501 transport="A specified logon session does not exist. It may already have been terminated." id=1312,PSSessionOpenFailed inner=0 message="Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot process the request. The following error with error code 0x8009030e occurred while using Negotiate authentication: A specified logon session does not exist. It may already have been terminated. This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified. If you trust the server identity, add the server name to the TrustedHosts list, and then retry the request. Use winrm.cmd to view or edit the TrustedHosts list. Note that computers in the TrustedHosts list might not be authenticated. For more information about how to edit the TrustedHosts list, run the following command: winrm help config. For more information, see the about_Remote_Troubleshooting Help topic."'
    $later = 'not attempted - an earlier connector failed'
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acwinrm_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $w -Force
    try {
        foreach ($services in '', 'DirectorySyncService,UserAuthService,KerberosAuthService') {
            foreach ($real in $false, $true) {
                $p = "$(if ($services) { 'with' } else { 'without' }) Kerberos Auth, $(if ($real) { 'real' } else { 'dry' }) run"
                $f = Join-Path $w (($p -replace '\W', '') + '.log')
                $r = Invoke-RunLoop -Services $services -RunAsKind $(if ($services) { 'signin' } else { '' }) -Fail @{ $h = 'nosession' } -DryRun (-not $real) -ErrorLog $f
                Assert-Equal $r.Tried $h "${p}: connectors tried"
                Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' "${p}: statuses"
                Assert-Equal $r.Stops $script:Stop1 "${p}: the stop"
                Assert-Equal $r.Rows[0].Message $row "${p}: the row"
                Assert-Equal "$($r.Rows[1].Message)|$($r.Rows[2].Message)|$($r.Rows[3].Message)" "$later|$later|$later" "${p}: the rows not started"
                $d = @(Get-Content -LiteralPath $f | Where-Object { $_ -cmatch '^\S+ \[ERROR\] \[winrm\] ' } | ForEach-Object { $_ -creplace '^\S+ \[ERROR\] \[winrm\] ', '' })
                Assert-Equal $d.Count 1 "${p}: [winrm] lines"
                Assert-Equal $d[0] $line "${p}: the [winrm] line"
                $text = Get-Content -Raw -LiteralPath $f
                Assert-True ($text -cmatch ('\[ERROR\] \[upgrade\] connector1\.example\.local: ' + [regex]::Escape($row) + '\r?\n')) "${p}: the failure's own entry: $text"
            }
        }
    } finally { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'WinRM 0x80090322 with -Authentication Kerberos, as seen on 2026-12-12 (''errorcode'', the Kerberos list of possible causes, whose first line names an invalid user name or password): wrong principal and not a refused sign-in, as a text, an exception and an ErrorRecord; in the real start loop with -Authentication Kerberos a group with Kerberos Auth is named and a dry run does not stop (a real run stops as for any connector not healthy), and a group without keeps WinRM''s own error' {
    $h = 'connector1.example.local'
    $s = & $script:WinRMError $h 'wrongprincipalkerberos'
    # This text names an invalid user name or password: it guards that line against a future,
    # looser list of refused words.
    Assert-True ($s.Exception.Message.Contains('-The user name or password specified are invalid.') -and $s.Exception.Message.Contains('errorcode 0x80090322 occurred while using Kerberos authentication')) 'the stand-in no longer has the words seen, so the lines below would test less'
    foreach ($o in @(@{ W = 'the ErrorRecord'; F = $s }, @{ W = 'its exception'; F = $s.Exception }, @{ W = 'its message as a text'; F = $s.Exception.Message }, @{ W = 'its ErrorDetails as a text'; F = $s.ErrorDetails.Message }, @{ W = 'WinRM''s text alone'; F = $script:WrongPrincipalKerberosText })) {
        Assert-True (-not (Test-WinRMSignInRefused $o.F)) "taken as a refused sign-in: $($o.W)"
        Assert-True (Test-WinRMWrongPrincipal $o.F) "not taken as wrong principal: $($o.W)"
    }
    $k = 'DirectorySyncService,UserAuthService,KerberosAuthService'
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acwinrm_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $w -Force
    try {
        $f = Join-Path $w 'kerberos.log'
        $r = Invoke-RunLoop -Services $k -Fail @{ $h = 'wrongprincipalkerberos' } -RunAsKind 'signin' -Auth 'Kerberos' -ErrorLog $f
        Assert-Equal $r.Tried $script:All4 'Kerberos Auth, dry run: connectors tried'
        Assert-Equal $r.Status 'Error,DryRunPassed,DryRunPassed,DryRunPassed' 'Kerberos Auth, dry run: statuses'
        Assert-Equal $r.Rows[0].Message (Get-WinRMWrongPrincipalMessage $h) 'Kerberos Auth, dry run: the row'
        Assert-Equal $r.Stops '' 'Kerberos Auth, dry run: a stop'
        Assert-True (@($r.Said | Where-Object { $_ -like 'Stopping*' }).Count -eq 0) "Kerberos Auth, dry run: Stopping was said: $($r.Said -join ' | ')"
        $d = @(Get-Content -LiteralPath $f | Where-Object { $_ -cmatch '^\S+ \[ERROR\] \[winrm\] ' } | ForEach-Object { $_ -creplace '^\S+ \[ERROR\] \[winrm\] ', '' })
        Assert-Equal $d.Count 1 'Kerberos Auth, dry run: [winrm] lines'
        Assert-True ($d[0].StartsWith('host=connector1.example.local auth=Kerberos type=System.Management.Automation.Remoting.PSRemotingTransportException code=-2144108387 codeHex=0x8033809D hresult=-2146233087 hresultHex=0x80131501 transport="An unknown security error occurred." id=-2144108387,PSSessionOpenFailed inner=0 message="Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot process the request. The following error with errorcode 0x80090322 occurred while using Kerberos authentication: An unknown security error occurred. Possible causes are: -The user name or password specified are invalid. ')) "Kerberos Auth, dry run: the [winrm] line: $($d[0])"
    } finally { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
    $r = Invoke-RunLoop -Services $k -Fail @{ $h = 'wrongprincipalkerberos' } -RunAsKind 'signin' -Auth 'Kerberos' -DryRun $false
    Assert-Equal $r.Tried $h 'Kerberos Auth, real run: connectors tried'
    Assert-Equal $r.Rows[0].Message (Get-WinRMWrongPrincipalMessage $h) 'Kerberos Auth, real run: the row'
    Assert-Equal $r.Stops $script:StopOwn1 'Kerberos Auth, real run: the stop'
    # a group without Kerberos Auth keeps WinRM's own error, and a dry run does not stop
    $r = Invoke-RunLoop -Fail @{ $h = 'wrongprincipalkerberos' } -Auth 'Kerberos'
    Assert-Equal $r.Status 'Error,DryRunPassed,DryRunPassed,DryRunPassed' 'no Kerberos Auth, dry run: statuses'
    Assert-True ($r.Rows[0].Message -like 'Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot process the request. The following error with errorcode 0x80090322 occurred while using Kerberos authentication: *') "no Kerberos Auth: the row does not keep its own error: $($r.Rows[0].Message)"
    Assert-True ($r.Rows[0].Message -notmatch 'Kerberos Auth Service|-Mode SSH|wrong principal') "no Kerberos Auth: the row names Kerberos Auth: $($r.Rows[0].Message)"
    Assert-Equal $r.Stops '' 'no Kerberos Auth, dry run: a stop'
}
Invoke-TestCase 'WinRM refused sign-in reason (shortened 2026-12-12): WinRM''s general advice is taken out, each sentence on its own, wherever it is and only word for word; the error code, Windows'' own reason, PowerShell''s ''Other Possible Cause'' and the Kerberos list of possible causes are kept; a reason with none of it is unchanged, one of advice only is given unshortened; masked first, so a password that is a word of the advice stays masked and the tenant still stops' {
    $h = 'connector1.example.local'
    $pre = "Connecting to remote server $h failed with the following error message : "
    $end = ' For more information, see the about_Remote_Troubleshooting Help topic.'
    $other = 'Other Possible Cause: -The domain or computer name was not included with the specified credential, for example: DOMAIN\UserName or COMPUTER\UserName.'
    $head = 'WinRM cannot process the request. The following error with error code 0x8009030e occurred while using Negotiate authentication: A specified logon session does not exist. It may already have been terminated.'
    # the refused sign-in recorded on 2026-12-12: from its ErrorDetails (as the run reads it),
    # from them as a text, and from its exception (no ErrorDetails, so no 'Other Possible Cause')
    $s = & $script:WinRMError $h 'nosession'
    Assert-Equal (Get-WinRMSignInReason $s) "$head $other" 'the recorded refused sign-in'
    Assert-Equal (Get-WinRMSignInReason $s.ErrorDetails.Message) "$head $other" 'its ErrorDetails as a text'
    Assert-Equal (Get-WinRMSignInReason $s.Exception) $head 'its exception'
    # each sentence on its own: after Windows' reason, before it, and in the middle with its white space changed
    $advice = @(
        'This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified.',
        'If you trust the server identity, add the server name to the TrustedHosts list, and then retry the request.',
        'If you trust the server identity, add the server name to the TrustedHosts list, and then try the request again.',
        'Use winrm.cmd to view or edit the TrustedHosts list.',
        'Note that computers in the TrustedHosts list might not be authenticated.',
        'For more information about how to edit the TrustedHosts list, run the following command: winrm help config.',
        'For more information, see the about_Remote_Troubleshooting Help topic.')
    foreach ($a in $advice) {
        Assert-Equal (Get-WinRMSignInReason "Access is denied. $a") 'Access is denied.' "after the reason: $a"
        Assert-Equal (Get-WinRMSignInReason "$a Access is denied.") 'Access is denied.' "before the reason: $a"
        Assert-Equal (Get-WinRMSignInReason ("[$h] $pre" + "Access is denied.`r`n  " + ($a -replace ' ', "`r`n ") + " $other")) "Access is denied. $other" "in the middle, its white space changed: $a"
        # not word for word, so kept: in other letter case, without its full stop, joined to a word before or after it, with a word more
        foreach ($near in ($a.Substring(0, 1).ToLower() + $a.Substring(1)), $a.TrimEnd('.'), ('x' + $a), ($a + 'x'), ($a.TrimEnd('.') + ' now.')) {
            Assert-Equal (Get-WinRMSignInReason "Access is denied. $near") "Access is denied. $near" "not word for word, so kept: $near"
        }
    }
    # none of it: unchanged (a Kerberos refusal with its list of possible causes among them)
    foreach ($t in 'Access is denied.', 'The user name or password is incorrect.', 'WinRM cannot process the request. The following error with errorcode 0x8009030c occurred while using Kerberos authentication: The logon attempt failed. Possible causes are: -The user name or password specified are invalid. -Kerberos accepts domain user names, but not local user names.') {
        Assert-Equal (Get-WinRMSignInReason $t) $t "none of the advice, unchanged: $t"
        Assert-Equal (Get-WinRMSignInReason "[$h] $pre$t") $t "none of the advice, with the two prefixes: $t"
    }
    # the Kerberos text seen on 2026-12-12: its list kept, only the two sentences of the advice in it taken out
    Assert-Equal (Get-WinRMSignInReason ($pre + $script:WrongPrincipalKerberosText + $end)) 'WinRM cannot process the request. The following error with errorcode 0x80090322 occurred while using Kerberos authentication: An unknown security error occurred. Possible causes are: -The user name or password specified are invalid. -Kerberos is used when no authentication method and no user name are specified. -Kerberos accepts domain user names, but not local user names. -The Service Principal Name (SPN) for the remote computer name and port does not exist. -The client and remote computers are in different domains and there is no trust between the two domains. After checking for the above issues, try the following: -Check the Event Viewer for events related to authentication. -Change the authentication method; add the destination computer to the WinRM TrustedHosts configuration setting or use HTTPS transport. -For more information about WinRM configuration, run the following command: winrm help config.' 'the Kerberos list'
    # advice only: given unshortened (after the two prefixes), never empty
    $only = "[$h] $pre" + "This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified.`r`n  Use winrm.cmd to view or edit the TrustedHosts list." + $end
    Assert-Equal (Get-WinRMSignInReason $only) 'This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified. Use winrm.cmd to view or edit the TrustedHosts list. For more information, see the about_Remote_Troubleshooting Help topic.' 'advice only'
    Assert-Equal (Get-WinRMSignInReason ($pre.TrimEnd() + $end)) 'For more information, see the about_Remote_Troubleshooting Help topic.' 'the closing sentence only'
    # Masked first (made-up passwords). One that is a word of the advice: the sentences that hold
    # it no longer read word for word, so they stay, masked; the others go.
    try {
        $script:SecretValues.Clear(); Register-Secret 'TrustedHosts'
        $got = Get-WinRMSignInReason $s
        Assert-Equal $got "$head If you trust the server identity, add the server name to the ******** list, and then retry the request. Use winrm.cmd to view or edit the ******** list. Note that computers in the ******** list might not be authenticated. For more information about how to edit the ******** list, run the following command: winrm help config. $other" 'a password that is a word of the advice'
        # the run: the row masked, and the tenant stops as before
        $r = Invoke-RunLoop -Fail @{ $h = 'nosession' }
        Assert-Equal $r.Rows[0].Message "Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: $got" 'a password that is a word of the advice: the row'
        Assert-Equal $r.Stops $script:Stop1 'a password that is a word of the advice: the stop'
        foreach ($x in @($r.Said) + @($r.Rows | ForEach-Object { $_.Message })) { Assert-True ($x -notmatch 'TrustedHosts') "a password that is a word of the advice: shown: $x" }
        # one with two spaces where Windows' own reason has one: masked, and the advice still goes
        $script:SecretValues.Clear(); Register-Secret ('logon' + '  ' + 'session')
        Assert-Equal (Get-WinRMSignInReason $s) "WinRM cannot process the request. The following error with error code 0x8009030e occurred while using Negotiate authentication: A specified ******** does not exist. It may already have been terminated. $other" 'a password in Windows'' own reason, its white space changed'
    } finally { $script:SecretValues.Clear() }
}
Invoke-TestCase 'masking (2026-12-11): a password that holds white space is masked where that white space was changed (folded to one space, a tab, a line break and an indent, cut off its ends), by the Protect-Text and Register-Secret of each of the three scripts; a password whose pieces lie inside another password, as typed or with its white space changed, never leaves a part of that other one shown, in either order of registration; characters that mean something in a regular expression are taken as they are; one with fewer than 4 characters that are not white space is found only as typed, and one of only white space not at all, so neither hides ordinary text (the run''s own messages included)' {
    # Every password here is made up at run time. Each script's own Protect-Text and
    # Register-Secret are loaded by themselves (the case that compares the three texts would
    # also catch a difference).
    $sp = ' '
    foreach ($src in @(@{ N = 'orchestrator'; A = $oast }, @{ N = 'helper'; A = $hast }, @{ N = 'wrapper'; A = $wast })) {
        $fn = $src.A.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Protect-Text' }, $true)
        Assert-True $fn "the $($src.N) has no Protect-Text"
        $rs = $src.A.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Register-Secret' }, $true)
        Assert-True $rs "the $($src.N) has no Register-Secret"
        $n = $src.N
        & {
            . ([scriptblock]::Create($fn.Extent.Text))
            . ([scriptblock]::Create($rs.Extent.Text))
            try {
                # the core of a password with its white space replaced by $Ws
                $vary = { param([string]$S, [string]$Ws) ($S.Trim() -split '\s+') -join $Ws }
                $pws = @(('Pa55' + $sp + $sp + 'word-two-spaces'), ('Pa55' + "`t" + 'word-a-tab'), ('Pa55' + "`r`n" + 'word-a-line-break'), ($sp + 'Pa55' + $sp + 'word-spaces-round-it' + $sp), ('Pa55' + $sp + 'two' + $sp + $sp + $sp + 'gaps'))
                foreach ($pw in $pws) {
                    $script:SecretValues.Clear(); Register-Secret $pw
                    $label = ($pw -replace "`r", '\r' -replace "`n", '\n' -replace "`t", '\t')
                    $texts = @("said <$pw> here", ('said <' + $pw.Trim() + '> here'))
                    foreach ($ws in ' ', "`t", "`r`n    ", "`n`t", '   ', ("`r`n" + $sp + $sp)) { $texts += ('said <' + (& $vary $pw $ws) + '> here') }
                    foreach ($t in $texts) {
                        $m = Protect-Text $t
                        Assert-Equal $m 'said <********> here' "${n}, password '$label', text '$($t -replace "`r", '\r' -replace "`n", '\n' -replace "`t", '\t')'"
                    }
                    # at the very start and end of a text, and twice in one text
                    Assert-Equal (Protect-Text (& $vary $pw ' ')) '********' "${n}, password '$label': the whole text, folded"
                    Assert-Equal (Protect-Text ((& $vary $pw "`t") + ' / ' + (& $vary $pw "`n  "))) '******** / ********' "${n}, password '$label': twice"
                    # not a password: the same pieces with other text between them
                    $other = ($pw.Trim() -split '\s+') -join ' x '
                    Assert-Equal (Protect-Text "said <$other> here") "said <$other> here" "${n}, password '$label': other text between its pieces"
                }
                # characters that mean something in a regular expression ('.', '*', '(', '$1', a backslash), in a password with white space
                $script:SecretValues.Clear()
                $meta = 'P.5*(' + $sp + $sp + 'x$1\y'
                Register-Secret $meta
                Assert-Equal (Protect-Text 'a P.5*( x$1\y b') 'a ******** b' "${n}: regular-expression characters, folded"
                Assert-Equal (Protect-Text "a P.5*(`r`n  x`$1\y b") 'a ******** b' "${n}: regular-expression characters, a line break"
                foreach ($t in 'a PA5*( x$1\y b', 'a P.55( x$1\y b', 'a P.5*( x$1y b', 'a P.5*( x1\y b', 'a P.5*(x$1\y b') { Assert-Equal (Protect-Text $t) $t "${n}: taken as a pattern, '$t' was masked" }
                # the replacement is the same eight asterisks, never what '$1' would put there
                Assert-Equal (Protect-Text ('[' + $meta + ']')) '[********]' "${n}: as registered"
                # longest first: a password that holds another, with its white space changed, is masked whole
                $script:SecretValues.Clear(); Register-Secret ('Pa55' + $sp + $sp + 'word'); Register-Secret ('Pa55' + $sp + $sp + 'word' + $sp + $sp + 'more')
                Assert-Equal (Protect-Text "x Pa55 word`tmore y") 'x ******** y' "${n}: the longer password, folded, masked whole"
                # Two passwords where the pieces of one lie inside the other (as typed, or with its
                # white space changed), the first of each pair as long as the other or longer as
                # typed, through white space of its own: in either order of registration the other
                # is masked whole, as typed and with its white space changed. With the list kept by
                # full length, the first one's looser search would run first and leave the other's
                # end shown ('********1', '********-longer').
                $pairs = @(
                    @(('foo' + $sp + $sp + 'bar'), ('foo' + $sp + 'bar1')),
                    @(($sp + $sp + $sp + $sp + 'Summer' + $sp + '2026'), ('Summer' + $sp + '2026!x')),
                    @(('Pa55' + ($sp * 10) + 'word'), ('Pa55' + $sp + 'word-longer')),
                    @(('Spring' + $sp + $sp + 'Rain'), ('Spring' + $sp + 'Rain!')),
                    @(('Blue' + ($sp * 8) + 'Sky1'), ('Blue' + $sp + 'Sky1-Extra')))
                foreach ($pr in $pairs) {
                    foreach ($order in @(@($pr[0], $pr[1]), @($pr[1], $pr[0]))) {
                        $script:SecretValues.Clear(); foreach ($pw in $order) { Register-Secret $pw }
                        $label = ($order -join ' + ')
                        $other = $pr[1]
                        foreach ($t in @($other, ($other -replace ' ', '  '), ($other -replace ' ', "`t"), ($other -replace ' ', "`r`n    "))) {
                            Assert-Equal (Protect-Text "said <$t> here") 'said <********> here' "${n}: registered '$label', text '$($t -replace "`r", '\r' -replace "`n", '\n' -replace "`t", '\t')'"
                        }
                        Assert-Equal (Protect-Text ('said <' + $pr[0] + '> here')) 'said <********> here' "${n}: registered '$label', the first as typed"
                    }
                }
                # The list: longest first by the characters that are not white space, then by full
                # length; once each; one of only white space last
                $script:SecretValues.Clear(); foreach ($pw in ('foo' + $sp + $sp + 'bar'), 'abcd', ('foo' + $sp + 'bar1'), '   ', ($sp + 'foobar'), 'foobar') { Register-Secret $pw }
                Assert-Equal ($script:SecretValues -join '|') ('foo bar1|foo  bar|' + $sp + 'foobar|foobar|abcd|   ') "${n}: the order of the list"
                # Fewer than 4 characters that are not white space: masked only as registered, never
                # with its white space changed, so it hides no ordinary text; one of only white space
                # not at all. The run's own messages are among that text (two letters and two spaces,
                # as 'n  t', would otherwise hide 'n t' in 'sign in to'). Up to 1.5.6 the stop after a
                # refused WinRM sign-in or run-as task, and the wait for the task, read them; since
                # 1.6.0 they read marks set apart from the messages, which are only shown.
                $script:SecretValues.Clear(); Register-Secret ('a b' + $sp); Register-Secret ($sp + $sp + 'cd'); Register-Secret ('    '); Register-Secret ($sp + 'ab' + $sp + 'c')
                foreach ($t in "grab a`tbite", 'a  b c', "x`tcd y", 'abcd', "a    b`tc", "x ab`tc y", 'x ab  c y') { Assert-Equal (Protect-Text $t) $t "${n}: a password with fewer than 4 characters that are not white space, or one of only white space, hid ordinary text in '$t'" }
                Assert-Equal (Protect-Text 'x a b y') 'x ********y' "${n}: a short trimmed password is still masked as registered (4 characters)"
                Assert-Equal (Protect-Text 'x ab c y') 'x******** y' "${n}: 3 characters that are not white space, still masked as registered"
                $msgs = @('Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: Access is denied.', 'Could not start the task as EXAMPLE\admin: The user name or password is incorrect.', 'The work is running on this server as a scheduled task under EXAMPLE\admin.', 'transport=none id=none inner=0')
                foreach ($pw in ('n' + $sp + $sp + 't'), ('t' + $sp + $sp + 't'), ('s' + $sp + $sp + 'a'), ('e' + $sp + $sp + 'i'), ('as' + "`t" + 'a')) {
                    $script:SecretValues.Clear(); Register-Secret $pw
                    foreach ($t in $msgs) { Assert-Equal (Protect-Text $t) $t "${n}: password '$($pw -replace "`t", '\t')' hid part of '$t'" }
                    Assert-Equal (Protect-Text "x${pw}y") 'x********y' "${n}: password '$($pw -replace "`t", '\t')' as typed"
                }
                # 4 characters that are not white space: found with its white space changed
                $script:SecretValues.Clear(); Register-Secret ($sp + 'ab' + $sp + 'cd')
                Assert-Equal (Protect-Text "x ab`tcd y") 'x ******** y' "${n}: 4 characters that are not white space, a tab"
                $script:SecretValues.Clear(); Register-Secret ('a' + $sp + 'b' + $sp + 'c' + $sp + 'd')
                Assert-Equal (Protect-Text "x a  b`tc`r`n d y") 'x ******** y' "${n}: 4 one-character pieces, white space changed"
                # nothing registered, an empty text, $null: unchanged
                $script:SecretValues.Clear()
                Assert-Equal (Protect-Text "a  b`tc") "a  b`tc" "${n}: nothing registered"
                Assert-Equal (Protect-Text '') '' "${n}: an empty text"
            } finally { $script:SecretValues.Clear() }
        }
    }
}
Invoke-TestCase 'masking (2026-12-11): a refused WinRM sign-in whose WinRM text holds a password with two spaces, a tab, or a line break and an indent where its space is: masked on the screen, in the row (the CSV and the summary), in the failure''s own error-log entry and in the [winrm] line (its message and its transport message), in a dry run and a real run; and in the audit line''s detail' {
    # Made up: no WinRM error is known to hold a password. Before 2026-12-11 the reason of a
    # refused sign-in was folded before it was masked, so such a password stayed in the row and
    # on the screen.
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acwinrm_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $w -Force
    $sp = ' '
    $keep = @{ AuditPath = $script:AuditPath; AuditWritten = $script:AuditWritten; RunConcluded = $script:RunConcluded; Supplied = $script:Supplied; Started = $script:Started; Name = $script:Name; Version = $script:Version; AuditAccounts = $script:AuditAccounts }
    try {
        # Bit: a part of the password that must be nowhere. The last: a password whose trimmed
        # form is under 4 characters, as typed in the text, so that only masking before the fold
        # finds it.
        $shapes = @(
            @{ Pw = ('Pa55' + $sp + $sp + 'word-two-spaces'); In = ('Pa55' + $sp + $sp + 'word-two-spaces'); Bit = 'Pa55|word-' },
            @{ Pw = ('Pa55' + $sp + $sp + 'word-two-spaces'); In = ('Pa55' + $sp + 'word-two-spaces'); Bit = 'Pa55|word-' },
            @{ Pw = ('Pa55' + "`t" + 'word-a-tab'); In = ('Pa55' + "`t" + 'word-a-tab'); Bit = 'Pa55|word-' },
            @{ Pw = ('Pa55' + $sp + 'word-one-space'); In = ('Pa55' + "`r`n    " + 'word-one-space'); Bit = 'Pa55|word-' },
            @{ Pw = ('Pq7' + $sp + $sp); In = ('Pq7' + $sp + $sp); Bit = 'Pq7' })
        $n = 0
        foreach ($o in $shapes) {
            foreach ($real in $false, $true) {
                $n++
                $script:SecretValues.Clear(); Register-Secret $o.Pw
                $winrm = "Access is denied for <$($o.In)>."
                $text = "Connecting to remote server connector1.example.local failed with the following error message : $winrm`r`n  For more information, see the about_Remote_Troubleshooting Help topic."
                $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new($text); $e.ErrorCode = 5; $e.TransportMessage = $winrm
                $rec = [System.Management.Automation.ErrorRecord]::new($e, 'AccessDenied,PSSessionOpenFailed', [System.Management.Automation.ErrorCategory]::OpenError, $null)
                $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new("[connector1.example.local] $text")
                $f = Join-Path $w "errors$n.log"
                $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = $rec } -DryRun (-not $real) -ErrorLog $f
                $p = "shape $n (real=$real)"
                # refused, so the tenant and the run stop as before
                Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' "${p}: statuses"
                Assert-Equal $r.Stops $script:Stop1 "${p}: the stop"
                # the row, which is the CSV's Message and the summary's line (the summary masks it once more)
                Assert-Equal $r.Rows[0].Message 'Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: Access is denied for <********>.' "${p}: the row"
                Assert-Equal (Protect-Text $r.Rows[0].Message) $r.Rows[0].Message "${p}: the summary line"
                # the screen (the failure's own entry is said there)
                Assert-True (@($r.Said | Where-Object { $_ -like 'connector1.example.local: Could not sign in to * Access is denied for <`*`*`*`*`*`*`*`*>.' }).Count -eq 1) "${p}: the failure is not on the screen, masked: $($r.Said -join ' | ')"
                foreach ($s in $r.Said) { Assert-True ($s -notmatch $o.Bit) "${p}: the password is on the screen: $s" }
                # the error log: nowhere in it; its own entry and the [winrm] line masked
                $all = Get-Content -Raw -LiteralPath $f
                Assert-True ($all -notmatch $o.Bit) "${p}: the password, or a part of it, is in the error log: $all"
                Assert-True ($all -cmatch '\[ERROR\] \[upgrade\] connector1\.example\.local: Could not sign in to connector1\.example\.local over WinRM as EXAMPLE\\admin: Access is denied for <\*{8}>\.') "${p}: the failure's own entry: $all"
                $d = @(Get-Content -LiteralPath $f | Where-Object { $_ -match ' \[ERROR\] \[winrm\] ' })
                Assert-Equal $d.Count 1 "${p}: [winrm] lines"
                Assert-True ($d[0].Contains(' transport="Access is denied for <********>." ') -and $d[0].Contains(': Access is denied for <********>. For more information')) "${p}: the [winrm] line: $($d[0])"
            }
        }
        # The audit line's detail (the orchestrator's own Write-AuditEntry, by its text): a detail
        # is folded to one line, so it is masked before that. A run's detail can hold an error's
        # text (Stop-Run gives its message; an unexpected error gives the exception's).
        $wa = $oast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Write-AuditEntry' }, $true)
        Assert-True $wa 'the orchestrator has no Write-AuditEntry'
        $m = 0
        foreach ($o in $shapes) {
            $m++
            & {
                . ([scriptblock]::Create($wa.Extent.Text))
                $Mode = 'WinRM'; $DryRun = $true
                $script:SecretValues.Clear(); Register-Secret $o.Pw
                $script:AuditPath = Join-Path $w "audit$m.log"; $script:AuditWritten = $false; $script:RunConcluded = $false
                $script:Supplied = [System.Collections.Generic.HashSet[string]]::new(); $script:Started = Get-Date; $script:Name = 'Invoke-AccessConnectorUpgrade.ps1'; $script:Version = 'test'
                $script:AuditAccounts = [System.Collections.Generic.List[string]]::new()
                Write-AuditEntry -Outcome FAILED -Stage 'unexpected' -Detail ("Could not sign in to connector1.example.local over WinRM: Access is denied for <$($o.In)>.`r`n  Try again.")
                $line = @(Get-Content -LiteralPath $script:AuditPath)[-1]
                Assert-True ($line -notmatch $o.Bit) "audit shape ${m}: the password is in the audit line: $line"
                Assert-True ($line.EndsWith(' detail="Could not sign in to connector1.example.local over WinRM: Access is denied for <********>. Try again."')) "audit shape ${m}: the detail: $line"
            }
        }
    } finally {
        $script:SecretValues.Clear()
        foreach ($k in $keep.Keys) { Set-Variable -Scope Script -Name $k -Value $keep[$k] }
        Microsoft.PowerShell.Management\Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue
    }
}
Invoke-TestCase 'masking order (2026-12-11, by the syntax tree of the three scripts): Protect-Text is never given a text that was trimmed, folded, split or had text replaced in the same expression, and neither is a function that masks what it is given (Say, Write-ErrorEntry, Write-AuditEntry, Write-Audit, Stop-Run, Write-RemoteLine); an error''s text (an exception message, ErrorDetails, the failing line, the call stack) is changed only after it is masked; and every fold of white space masks first, except in Discover, which asks no password' {
    $isPT = { param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Protect-Text' }
    $fnOf = { param($n) $p = $n; while ($p -and $p -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $p = $p.Parent }; if ($p) { $p.Name } else { '<main>' } }
    $changes = { param($n, [string[]]$Members) ($n -is [System.Management.Automation.Language.BinaryExpressionAst] -and "$($n.Operator)" -match 'replace$|split$') -or ($n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and "$($n.Member.Extent.Text)" -in $Members) }
    # Discover reads connectors with no password asked or registered, so nothing there is masked
    $discover = @('Invoke-ConnectorDiscovery', 'ConvertTo-DiscoveredRows')
    $bad = [System.Collections.Generic.List[string]]::new(); $calls = 0; $folds = 0; $sinkCalls = 0
    $sinks = @('Say', 'Write-ErrorEntry', 'Write-AuditEntry', 'Write-Audit', 'Stop-Run', 'Write-RemoteLine')
    foreach ($src in @(@{ N = 'orchestrator'; A = $oast }, @{ N = 'helper'; A = $hast }, @{ N = 'wrapper'; A = $wast })) {
        foreach ($c in $src.A.FindAll($isPT, $true)) {
            $calls++
            foreach ($el in @($c.CommandElements | Select-Object -Skip 1)) {
                if ($el.Find({ param($n) & $changes $n @('Trim', 'TrimEnd', 'TrimStart', 'Split', 'Replace') }, $true)) { $bad.Add("$($src.N) line $($c.Extent.StartLineNumber) ($(& $fnOf $c)), changed before it is masked: $($c.Extent.Text)") }
            }
        }
        # The functions that mask what they are given: a text changed in their arguments is changed
        # before it is masked, unless what is changed was masked first. The one exception, a text
        # the wrapper builds itself from versions and fixed words, holds no password.
        $fixed = @("`$installAction.TrimEnd('.')")
        foreach ($c in $src.A.FindAll({ param($x) $x -is [System.Management.Automation.Language.CommandAst] -and $x.GetCommandName() -in $sinks }, $true)) {
            if ((& $fnOf $c) -in $discover) { continue }
            $sinkCalls++
            foreach ($el in @($c.CommandElements | Select-Object -Skip 1)) {
                foreach ($h in @($el.FindAll({ param($n) & $changes $n @('Trim', 'TrimEnd', 'TrimStart', 'Split', 'Replace') }, $true))) {
                    $target = $(if ($h -is [System.Management.Automation.Language.BinaryExpressionAst]) { $h.Left } else { $h.Expression })
                    if ($target.Find($isPT, $true) -or $h.Extent.Text -in $fixed) { continue }
                    # one inside a call of Protect-Text is reported above
                    $q = $h.Parent; $under = $false
                    while ($q -and $q -ne $c) { if (& $isPT $q) { $under = $true; break }; $q = $q.Parent }
                    if (-not $under) { $bad.Add("$($src.N) line $($h.Extent.StartLineNumber) ($(& $fnOf $c)), changed before $($c.GetCommandName()) masks it: $($h.Extent.Text)") }
                }
            }
        }
        foreach ($n in $src.A.FindAll({ param($x) & $changes $x @('Trim', 'TrimEnd', 'TrimStart', 'Substring', 'Split', 'Replace') }, $true)) {
            if ((& $fnOf $n) -in $discover) { continue }
            $target = $(if ($n -is [System.Management.Automation.Language.BinaryExpressionAst]) { $n.Left } else { $n.Expression })
            if ($target.Extent.Text -match '\.Exception\.Message|InvocationInfo\.Line|ScriptStackTrace|ErrorDetails\.Message' -and -not $target.Find($isPT, $true)) { $bad.Add("$($src.N) line $($n.Extent.StartLineNumber) ($(& $fnOf $n)), an error's text changed before it is masked: $($n.Extent.Text)") }
        }
        foreach ($b in $src.A.FindAll({ param($x) $x -is [System.Management.Automation.Language.BinaryExpressionAst] -and "$($x.Operator)" -match 'replace$' -and $x.Right.Extent.Text -match "^@?\(?'\\s\+',\s*' '" }, $true)) {
            $folds++
            if ((& $fnOf $b) -in $discover) { continue }
            if (-not $b.Left.Find($isPT, $true)) { $bad.Add("$($src.N) line $($b.Extent.StartLineNumber) ($(& $fnOf $b)), white space folded before it is masked: $($b.Extent.Text)") }
        }
    }
    Assert-True ($calls -ge 30 -and $folds -ge 15 -and $sinkCalls -ge 300) "too few calls of Protect-Text ($calls), folds ($folds) or calls of the functions that mask ($sinkCalls) were found, so the lines above prove little"
    Assert-Equal ($bad -join ' || ') '' 'text changed before it is masked'
}
Invoke-TestCase 'masking order (2026-12-11): the first SSH step''s message is masked before it is cut to 500 characters, each line the connector wrote is masked before it is trimmed, the staging folder step''s answer before it is trimmed, and an error record ssh passed on is masked once decoded and its elements put together, before it is split into lines' {
    try {
        $c = [pscustomobject]@{ Host = 'connector1.example.local'; SshUser = 'administrator' }
        $script:SecretValues.Clear(); Register-Secret 'Pa55word-in-a-long-message'
        # the password across the 500th character: cut first, its first part would stay
        $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 1; Lines = @(); Errors = @(('x' * 490) + ' Pa55word-in-a-long-message tail'); TimedOut = $false }) -What 'create X'
        Assert-True ($m -notmatch 'Pa55|word-in' -and $m.Contains(' ********')) "cut, then masked: $m"
        # ssh not reached: the same
        $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 255; Lines = @(); Errors = @(('y' * 495) + ' Pa55word-in-a-long-message'); TimedOut = $false }) -What 'create X'
        Assert-True ($m -notmatch 'Pa55|word-in') "ssh not reached, cut, then masked: $m"
        # a password with a short trimmed core and white space at its end, at the end of a line that is trimmed
        $script:SecretValues.Clear(); Register-Secret ('Pq7' + '  ')
        $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 1; Lines = @(); Errors = @('it said Pq7  '); TimedOut = $false }) -What 'create X'
        Assert-True ($m -notmatch 'Pq7' -and $m.EndsWith('it said ********')) "trimmed, then masked: $m"
        # the same at the end of a line the connector wrote on standard output, which is trimmed
        $m = Get-SshStepError -Conn $c -Result ([pscustomobject]@{ ExitCode = 1; Lines = @('it said Pq7  ', 'and more'); Errors = @(); TimedOut = $false }) -What 'create X'
        Assert-True ($m -notmatch 'Pq7' -and $m.Contains('it said ******** / and more')) "a line on standard output, trimmed, then masked: $m"
        # the staging folder step's answer, at its end (the answer is trimmed)
        & {
            function Invoke-SshPs { param($Conn, [string]$ScriptText, [int]$TimeoutSec, [switch]$ViaInput) [pscustomobject]@{ ExitCode = 0; Lines = @('STAGE_FOLDER: refused for Pq7  '); Errors = @(); TimedOut = $false } }
            function Get-StageFolderScript { '' }
            $RemoteStageDir = 'C:\ProgramData\AccessConnectorUpdate'; $SshKey = ''; $runAs = @{}
            $e = $null
            try { Send-PayloadSsh -Conn $c -T @{ Name = 'TENANT1' } } catch { $e = $_.Exception.Message }
            Assert-True ($e -and $e -notmatch 'Pq7' -and $e.Contains(': refused for ********. Nothing was copied.')) "the staging folder step's answer, trimmed, then masked: $e"
        }
        # a CLIXML error record that holds a password with a line break and an indent where its space is
        $script:SecretValues.Clear(); Register-Secret 'Pa55 word-in-a-record'
        $x = "#< CLIXML`r`n" + '<Objs Version="1.1.0.1" xmlns="http://schemas.microsoft.com/powershell/2004/04"><S S="Error">it said Pa55_x000D__x000A_    word-in-a-record there_x000D__x000A_</S></Objs>' + "`r`n"
        $out = @(ConvertFrom-RemoteErrorText $x)
        Assert-Equal ($out -join ' / ') 'it said ******** there' 'a record: masked before it is split'
        # the same password split across two elements at its space, as Windows PowerShell writes a
        # long line it wraps; and the next element of the record still on a line of its own
        $x2 = "#< CLIXML`r`n" + '<Objs Version="1.1.0.1" xmlns="http://schemas.microsoft.com/powershell/2004/04"><S S="Error">it said Pa55 _x000D__x000A_</S><S S="Error">word-in-a-record there_x000D__x000A_</S><S S="Error">At line:1 char:1_x000D__x000A_</S><S S="Error">no line break</S><S S="Error">next</S></Objs>' + "`r`n"
        Assert-Equal (@(ConvertFrom-RemoteErrorText $x2) -join ' / ') 'it said ******** there / no line break / next' 'a record split across two elements: masked once they are put together'
        $script:SecretValues.Clear()
        Assert-Equal (@(ConvertFrom-RemoteErrorText $x2) -join ' / ') 'it said Pa55 / word-in-a-record there / no line break / next' 'nothing registered: each element on a line of its own, as before'
        # an ssh line with the short password at its end, trimmed
        $script:SecretValues.Clear(); Register-Secret ('Pq7' + '  ')
        Assert-Equal (@(ConvertFrom-RemoteErrorText "ssh: it said Pq7  `r`n") -join ' / ') 'ssh: it said ********' 'an ssh line: masked before it is trimmed'
        # nothing registered: as before
        $script:SecretValues.Clear()
        Assert-Equal (@(ConvertFrom-RemoteErrorText $x) -join ' / ') 'it said Pa55 / word-in-a-record there' 'nothing registered: the record as before'
    } finally { $script:SecretValues.Clear() }
}
Invoke-TestCase 'staging folder step over SSH (1.6.0): ''Nothing was copied.'' ends the message of a step that signed in and failed whatever password is registered (signed, could, prepare, over, but could, denied.), and not that of a step ssh could not sign in for; the message masked' {
    $c = [pscustomobject]@{ Host = 'connector1.example.local'; SshUser = 'administrator' }
    $err = "New-Item : Access to the path 'C:\ProgramData\AccessConnectorUpdate' is denied."
    $raw = "signed in to connector1.example.local over SSH, but could not prepare C:\ProgramData\AccessConnectorUpdate: $err"
    $step = { param($Result)
        & {
            function Invoke-SshPs { param($Conn, [string]$ScriptText, [int]$TimeoutSec, [switch]$ViaInput) $Result }
            function Get-StageFolderScript { '' }
            $RemoteStageDir = 'C:\ProgramData\AccessConnectorUpdate'; $SshKey = ''; $runAs = @{}
            try { Send-PayloadSsh -Conn $c -T @{ Name = 'TENANT1' }; 'no error' } catch { $_.Exception.Message }
        } }
    try {
        foreach ($pw in '', 'signed', 'could', 'prepare', 'over', 'but could', 'denied.') {
            $script:SecretValues.Clear(); if ($pw) { Register-Secret $pw }
            # the rule before 1.6.0, applied to the masked line: a full stop when it has none, then the words
            $m = (Protect-Text $raw).TrimEnd(); if ($m -notmatch '[.!?]$') { $m += '.' }
            $e = & $step ([pscustomobject]@{ ExitCode = 1; Lines = @(); Errors = @($err); TimedOut = $false })
            Assert-Equal $e ($m + ' Nothing was copied.') "'$pw': signed in, the step failed"
            if ($pw) { Assert-True ($e -cnotmatch (& $script:PasswordRx $pw)) "'$pw': not masked: $e" }
            $e = & $step ([pscustomobject]@{ ExitCode = 255; Lines = @(); Errors = @('administrator@connector1.example.local: Permission denied (publickey).'); TimedOut = $false })
            Assert-True ($e.StartsWith('cannot reach connector1.example.local ') -and $e -notmatch 'Nothing was copied') "'$pw': ssh did not sign in: $e"
        }
    } finally { $script:SecretValues.Clear() }
    Assert-True (-not $orchText.Contains('-like "signed in to * over SSH, but could not prepare *"')) 'Send-PayloadSsh still matches the masked line'
}
# The orchestrator's part from the line after its '-Mode WinRM needs Windows' stop (this suite
# runs where that stop would end a WinRM run) to the end of the prompts for passwords and accounts
# ('$results = ...'): the notes before the plan, the plan, the SSH sign-in check, YES and the
# prompts. Invoke-PromptPart runs it with stand-ins that note each call, in order (Events):
# 'say:<level>:<text>' for Say, 'warn:<text>' for Write-UiWarn, 'section:<text>' for a heading,
# 'yes' for the YES prompt, 'cred:<message>' for an account prompt, 'secret:<prompt>' for a
# password prompt, 'stop:<message>' for Stop-Run (which throws). Two changes to its text, made
# by its syntax tree: [Console]::IsInputRedirected reads $false (the suite's own input may be
# redirected), and an exit statement throws (it would end the suite).
$script:PromptPart = $null
$j0 = $orchText.IndexOf("if (`$Mode -eq 'WinRM' -and -not `$IsWindows) { Stop-Run ")
if ($j0 -ge 0 -and $orchText.IndexOf("if (`$Mode -eq 'WinRM' -and -not `$IsWindows) { Stop-Run ", $j0 + 1) -lt 0) {
    $j0 = $orchText.IndexOf("`n", $j0) + 1
    $j1 = $orchText.IndexOf("`n`$results = [System.Collections.Generic.List[object]]::new()`n", $j0)
    if ($j1 -gt $j0) {
        $pt = $orchText.Substring($j0, $j1 - $j0)
        $ptAst = [scriptblock]::Create($pt).Ast
        $swap = @(@($ptAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.ExitStatementAst] }, $true) | ForEach-Object { @{ At = $_.Extent.StartOffset; End = $_.Extent.EndOffset; Text = "throw 'EXIT'" } }) +
            @($ptAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.MemberExpressionAst] -and $n.Extent.Text -eq '[Console]::IsInputRedirected' }, $true) | ForEach-Object { @{ At = $_.Extent.StartOffset; End = $_.Extent.EndOffset; Text = '$false' } }))
        foreach ($s in @($swap | Sort-Object { $_.At } -Descending)) { $pt = $pt.Substring(0, $s.At) + $s.Text + $pt.Substring($s.End) }
        $script:PromptPart = [scriptblock]::Create($pt)
    }
}
function Invoke-PromptPart { param([string]$PartMode = 'WinRM', [object[]]$Groups, [bool]$DryRun = $true, [string]$Auth = 'Negotiate', [bool]$WithYes = $false, [bool]$WithReapply = $false)
    # $Groups: the selected fleet groups (hashtables with Name, Services, Installer, ConfigFile and,
    # for a Kerberos group, Pfx), two connectors each, connector1 to connector<2n>.example.local.
    # $planTenants keeps the first group of each name, as the orchestrator's does.
    if (-not $script:PromptPart) { throw "the part between the WinRM stop and the end of the prompts was not found in the orchestrator" }
    $Mode = $PartMode; $Authentication = $Auth; $Yes = $WithYes; $Reapply = $WithReapply; $Parallel = $false; $ParallelTenants = $false; $SkipDomainCheck = $false
    $Credential = $null; $RunAsCredential = $null; $Connector = $null; $SshKey = ''; $RemoteStageDir = 'C:\ProgramData\AccessConnectorUpdate'
    $FleetConfig = 'fleet.psd1'; $fleetWhy = 'a test'
    $plan = [System.Collections.Generic.List[object]]::new(); $planTenants = [System.Collections.Generic.List[object]]::new()
    $c = 0
    foreach ($g in $Groups) { if ($planTenants.Name -notcontains $g.Name) { $planTenants.Add($g) }; foreach ($i in 1, 2) { $c++; $plan.Add([pscustomobject]@{ Tenant = $g; Host = "connector$c.example.local"; SshUser = 'administrator' }) } }
    $events = [System.Collections.Generic.List[string]]::new()
    # a made-up password, new at each prompt
    $pw = { $s = [securestring]::new(); foreach ($ch in ('made-up-' + [guid]::NewGuid().ToString('N').Substring(0, 12)).ToCharArray()) { $s.AppendChar($ch) }; $s }
    function Say { param([string]$Message, [string]$Level = 'INFO') $events.Add("say:${Level}:$Message") }
    function Write-UiWarn { param([string]$T, [string]$I) $events.Add("warn:$T") }
    function Write-UiSection { param([string]$Text) $events.Add("section:$Text") }
    function Read-UiConfirm { param([string]$Prompt) $events.Add('yes'); 'YES' }
    function Read-UiSecret { param([string]$Prompt) $events.Add('secret:' + $Prompt.Trim()); & $pw }
    function Read-UiCredential { param([string]$Message) $events.Add("cred:$Message"); [pscredential]::new('EXAMPLE\admin', (& $pw)) }
    function Stop-Run { param([string]$Message, [string]$Stage) $events.Add("stop:$Message"); throw "Stop-Run: $Message" }
    function Write-ErrorEntry { param([string]$Message, [string]$Stage, $Record, [switch]$LogOnly) $events.Add("error:$Message") }
    function Write-UiBlank { }
    $hostLines = [System.Collections.Generic.List[string]]::new()   # what goes to the screen otherwise: the plan
    function Write-Host { param($Object, [switch]$NoNewline) $hostLines.Add([string]$Object) }
    function Get-HangingLines { param([string]$Text, [int]$Hang, [int]$Width) $Text }
    function Format-TenantOptions { param($T) '' }
    function Add-AuditAccount { param([string]$Role, [string]$Name) }
    function Invoke-SshPs { param($Conn, [string]$ScriptText, [int]$TimeoutSec, [switch]$ViaInput) [pscustomobject]@{ ExitCode = 0; Lines = @('signin-ok'); Errors = @(); TimedOut = $false } }
    $keepEnv = $env:AC_UPGRADE_RUNAS_SYSTEM; $stopped = ''
    try {
        Remove-Item -LiteralPath Env:AC_UPGRADE_RUNAS_SYSTEM -ErrorAction SilentlyContinue
        try { . $script:PromptPart } catch { $stopped = $_.Exception.Message }
    } finally { if ($null -ne $keepEnv) { $env:AC_UPGRADE_RUNAS_SYSTEM = $keepEnv }; $script:SecretValues.Clear() }
    $ev = @($events)
    $first = { param([string]$Like) for ($i = 0; $i -lt $ev.Count; $i++) { if ($ev[$i] -like $Like) { return $i } }; -1 }
    $prompts = @(for ($i = 0; $i -lt $ev.Count; $i++) { if ($ev[$i] -like 'cred:*' -or $ev[$i] -like 'secret:*') { $i } })
    [pscustomobject]@{ Events = $ev; Stopped = $stopped
        Notes = @($ev | Where-Object { $_ -like 'say:*:`[note`] -Mode WinRM:*' } | ForEach-Object { $_ -replace '^say:[A-Z]+:', '' })
        NoteLevels = @($ev | Where-Object { $_ -like 'say:*:`[note`] -Mode WinRM:*' } | ForEach-Object { ($_ -split ':')[1] })
        LastNote = $(for ($i = $ev.Count - 1; $i -ge 0; $i--) { if ($ev[$i] -like 'say:*:`[note`] -Mode WinRM:*') { $i; break } }) -as [int]
        Yes = (& $first 'yes'); FirstPrompt = $(if ($prompts.Count) { $prompts[0] } else { -1 }); Prompts = $prompts.Count
        Creds = @($ev | Where-Object { $_ -like 'cred:*' }).Count
        Warns = @($ev | Where-Object { $_ -like 'warn:*' } | ForEach-Object { $_.Substring(5) }); HostLines = @($hostLines) } }
Invoke-TestCase '-Mode WinRM note (2026-12-11): a group with Kerberos Auth Service gets a note, word for word, before the plan, before YES and before the first account or password prompt, in a dry run and a real run; once for each such group, in plan order, a second group of the same name included; for every -Authentication value; never for -Mode SSH or a group without it; it stops nothing' {
    $k = @{ Name = 'TENANT1'; Services = 'DirectorySyncService,UserAuthService,KerberosAuthService,VirtualAppService'; Installer = 'Installers/connector.exe'; ConfigFile = 'Configs/es-config.json'; Pfx = 'ChildCerts/connector.pfx' }
    $nok = @{ Name = 'TENANT2'; Services = 'DirectorySyncService,UserAuthService,VirtualAppService'; Installer = 'Installers/connector.exe'; ConfigFile = 'Configs/es-config.json' }
    $k3 = @{ Name = 'TENANT3'; Services = 'kerberosauthservice,UserAuthService'; Installer = 'Installers/connector.exe'; ConfigFile = 'Configs/es-config.json' }
    # word for word, with the group's name
    $want1 = '[note] -Mode WinRM: TENANT1 has Kerberos Auth Service. WinRM may not be able to sign in to its connectors by name (0x80090322): the Kerberos set-up can give the name WinRM asks for to an account of its own. If so, each of its connectors the run tries fails at the sign-in, with nothing changed on it. -Mode SSH works for such a group; WinRM has passed dry runs with Microsoft''s spn_prefix value set on this machine (see docs/Troubleshooting.md).'
    Assert-Equal (Get-WinRMKerberosNote 'TENANT1') $want1 'the note'
    Assert-Equal (Get-WinRMKerberosNote 'TENANT3') ($want1 -replace 'TENANT1', 'TENANT3') 'the note names the group given'
    # the last sentence the owner approved on 2026-12-12, exactly, once, at the end; the earlier
    # one ('the proven route') gone
    $last = "-Mode SSH works for such a group; WinRM has passed dry runs with Microsoft's spn_prefix value set on this machine (see docs/Troubleshooting.md)."
    foreach ($g in 'TENANT1', 'TENANT3') {
        $n = Get-WinRMKerberosNote $g
        Assert-True ($n.EndsWith(' ' + $last)) "the approved last sentence, for ${g}: $n"
        Assert-Equal ([regex]::Matches($n, [regex]::Escape($last)).Count) 1 "the approved last sentence once, for $g"
        Assert-True ($n -notmatch 'proven route|Use SSH for those') "the earlier last sentence, for ${g}: $n"
    }
    # a dry run and a real run (asked YES), the Kerberos group first or second
    foreach ($order in @(@($k, $nok), @($nok, $k))) {
        foreach ($real in $false, $true) {
            $p = "groups $(($order | ForEach-Object { $_.Name }) -join ','), real=$real"
            $r = Invoke-PromptPart -Groups $order -DryRun (-not $real)
            Assert-Equal $r.Stopped '' "${p}: the part stopped"
            Assert-Equal ($r.Notes -join ' || ') $want1 "${p}: the notes"
            Assert-Equal ($r.NoteLevels -join ',') 'WARN' "${p}: the note's level"
            Assert-True ($r.LastNote -lt (& { for ($i = 0; $i -lt $r.Events.Count; $i++) { if ($r.Events[$i] -like 'section:PLAN - mode WinRM*') { return $i } }; 99999 })) "${p}: the note is not before the plan: $($r.Events -join ' | ')"
            Assert-True ($r.FirstPrompt -gt $r.LastNote) "${p}: the note is not before the first account or password prompt: $($r.Events -join ' | ')"
            Assert-Equal $r.Creds 2 "${p}: the WinRM sign-in was not asked for each group (the note stopped something)"
            if ($real) { Assert-True ($r.Yes -gt $r.LastNote -and $r.Yes -lt $r.FirstPrompt) "${p}: the note is not before YES, or YES not before the prompts: $($r.Events -join ' | ')" }
            else { Assert-Equal $r.Yes -1 "${p}: a dry run asked YES" }
        }
    }
    # with -Yes a real run asks no YES; the note still comes before the prompts
    $r = Invoke-PromptPart -Groups @($k, $nok) -DryRun $false -WithYes $true
    Assert-True ($r.Notes.Count -eq 1 -and $r.Yes -eq -1 -and $r.FirstPrompt -gt $r.LastNote) "-Yes: $($r.Events -join ' | ')"
    # two groups with Kerberos Auth (Services in other letter case for the second): two notes, in plan order, both before YES and the prompts
    $r = Invoke-PromptPart -Groups @($k, $nok, $k3) -DryRun $false
    Assert-Equal ($r.Notes -join ' || ') ($want1 + ' || ' + ($want1 -replace 'TENANT1', 'TENANT3')) 'two Kerberos groups: the notes'
    Assert-True ($r.Yes -gt $r.LastNote -and $r.FirstPrompt -gt $r.LastNote) "two Kerberos groups: a note after YES or a prompt: $($r.Events -join ' | ')"
    Assert-Equal $r.Creds 3 'two Kerberos groups: the sign-in of each group'
    # two groups of one name (a fleet file written by hand can hold them), only the second with
    # Kerberos Auth: its note is still said, once, as the start loop names the cause for its
    # connectors (the plan's list of groups keeps only the first of each name)
    $dupA = @{ Name = 'TENANT1'; Services = 'DirectorySyncService,UserAuthService'; Installer = 'Installers/connector.exe'; ConfigFile = 'Configs/es-config.json' }
    $r = Invoke-PromptPart -Groups @($dupA, $k)
    Assert-Equal ($r.Notes -join ' || ') $want1 'two groups of one name, the second with Kerberos Auth: the notes'
    Assert-True ($r.Stopped -eq '' -and $r.FirstPrompt -gt $r.LastNote) "two groups of one name: $($r.Stopped) $($r.Events -join ' | ')"
    # Services written as a list, as the start loop's test takes it
    $kl = @{ Name = 'TENANT4'; Services = @('DirectorySyncService', 'KerberosAuthService'); Installer = 'Installers/connector.exe'; ConfigFile = 'Configs/es-config.json' }
    $r = Invoke-PromptPart -Groups @($kl)
    Assert-Equal ($r.Notes -join ' || ') ($want1 -replace 'TENANT1', 'TENANT4') 'Services as a list'
    # every -Authentication value
    foreach ($a in 'Negotiate', 'Kerberos', 'Default', 'CredSSP') {
        foreach ($real in $false, $true) {
            $r = Invoke-PromptPart -Groups @($k, $nok) -Auth $a -DryRun (-not $real)
            Assert-Equal ($r.Notes -join ' || ') $want1 "-Authentication $a, real=${real}: the notes"
            Assert-True ($r.Stopped -eq '' -and $r.FirstPrompt -gt $r.LastNote) "-Authentication $a, real=${real}: $($r.Stopped) $($r.Events -join ' | ')"
        }
    }
    # none: a WinRM run of groups without Kerberos Auth; an SSH run of a Kerberos group (dry and real)
    $r = Invoke-PromptPart -Groups @($nok)
    Assert-True ($r.Stopped -eq '' -and $r.Notes.Count -eq 0 -and $r.Prompts -gt 0) "WinRM, no Kerberos group: $($r.Events -join ' | ')"
    foreach ($real in $false, $true) {
        $r = Invoke-PromptPart -PartMode 'SSH' -Groups @($k, $k3) -DryRun (-not $real)
        Assert-Equal $r.Stopped '' "SSH, real=${real}: the part stopped"
        Assert-Equal $r.Notes.Count 0 "SSH, real=${real}: a WinRM note in an SSH run"
        Assert-True (@($r.Events | Where-Object { $_ -match '0x80090322|WinRM may not' }).Count -eq 0) "SSH, real=${real}: WinRM named: $($r.Events -join ' | ')"
        Assert-True ($r.Prompts -gt 0) "SSH, real=${real}: no prompt reached, so the lines above prove little"
    }
}
Invoke-TestCase 'repair modes before YES (1.6.0): the warnings and the plan line say only what will happen: a keytab is repaired only where it is empty or missing, a certificate is put on only where it is not served already (or everywhere with -Reapply); the domain admin prompt says where it is used; a dry run asks nothing and says check only' {
    $k = @{ Name = 'TENANT1'; Services = 'DirectorySyncService,UserAuthService,KerberosAuthService,VirtualAppService'; Installer = 'Installers/connector.exe'; ConfigFile = 'Configs/es-config.json'; Pfx = 'ChildCerts/connector.example.local.pfx' }
    $planOf = { param($R) @($R.HostLines | Where-Object { $_ -match '^\s+Action\s+: ' } | ForEach-Object { ($_ -replace '^\s+Action\s+: ', '').Trim() }) -join ' | ' }
    # a keytab repair
    $r = Invoke-PromptPart -PartMode 'RepairKeytab' -Groups @($k) -DryRun $false
    Assert-Equal $r.Stopped '' 'keytab repair: the part stopped'
    Assert-Equal ($r.Warns -join ' | ') 'Each connector''s keytab is checked first. Only a connector whose keytab is empty or missing is repaired: there a one-time task under the domain admin account resets the password of its Kerberos AD account and writes a new keytab, and Kerberos sign-in through that connector stops for about a minute while its service restarts. A connector whose keytab holds keys is left as it is, with no task started there.' 'keytab repair: the warning before YES'
    Assert-Equal (& $planOf $r) 'keytab check, then repair only where it is empty or missing' 'keytab repair: the plan line'
    Assert-True (@($r.Events) -ccontains 'cred:Domain admin that runs the keytab repair on the TENANT1 connectors whose keytab is empty or missing:') "keytab repair: the account prompt: $(@($r.Events | Where-Object { $_ -like 'cred:*' }) -join ' | ')"
    Assert-True ($r.Yes -ge 0 -and $r.Yes -lt $r.FirstPrompt) 'keytab repair: YES is not asked before the account'
    $r = Invoke-PromptPart -PartMode 'RepairKeytab' -Groups @($k) -DryRun $true
    Assert-Equal "$($r.Warns.Count)|$($r.Yes)" '0|-1' 'keytab check: a warning or YES in a dry run'
    # a dry run repairs nothing: the account only signs in to the check's task, where a real run would use it
    Assert-Equal (@($r.Events | Where-Object { $_ -like 'cred:*' }) -join ' | ') 'cred:Domain admin whose sign-in the keytab check tests on the TENANT1 connectors whose keytab is empty or missing:' 'keytab check: the account prompt'
    Assert-Equal (& $planOf $r) 'keytab check only (the domain admin task is tried only where the keytab is empty or missing)' 'keytab check: the plan line'
    # a certificate repair, without and with -Reapply
    $r = Invoke-PromptPart -PartMode 'RepairCertificate' -Groups @($k) -DryRun $false
    Assert-Equal $r.Stopped '' 'certificate repair: the part stopped'
    # (a certificate change cut short there earlier is undone first, whatever the service serves:
    # Invoke-CertificateRepair runs Resume-InterruptedCertChange -Fix before it looks)
    Assert-Equal ($r.Warns -join ' | ') 'Only on a connector whose Kerberos Auth service does not already serve the certificate in the PFX is that service stopped, given the certificate and started again; Kerberos sign-in through it stops for a few minutes. A connector that already serves it is left as it is, apart from a certificate change cut short there earlier, which is undone first: that stops its Kerberos Auth service, puts back the configuration from before that change and starts it again. The other services keep running.' 'certificate repair: the warning before YES'
    $fnCert = [string]($hast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-CertificateRepair' }, $true)).Extent.Text
    Assert-True ($fnCert.IndexOf('Resume-InterruptedCertChange -Here $Here -Root $root -Fix (-not $Check)') -gt 0 -and $fnCert.IndexOf('Resume-InterruptedCertChange') -lt $fnCert.IndexOf('if ($plan.Current -and -not $Reapply)')) 'the undo of a change cut short no longer comes before the already-serves check: the warning says more than happens'
    Assert-Equal (& $planOf $r) 'Kerberos certificate from connector.example.local.pfx, only where it is not served already' 'certificate repair: the plan line'
    $r = Invoke-PromptPart -PartMode 'RepairCertificate' -Groups @($k) -DryRun $false -WithReapply $true
    Assert-Equal ($r.Warns -join ' | ') 'On each connector the Kerberos Auth service is stopped, given the certificate from the PFX and started again, also where it already serves that certificate (-Reapply). Kerberos sign-in through that connector stops for a few minutes. The other services keep running.' 'certificate repair, -Reapply: the warning before YES'
    Assert-Equal (& $planOf $r) 'Kerberos certificate from connector.example.local.pfx, also where it is served already (-Reapply)' 'certificate repair, -Reapply: the plan line'
    $r = Invoke-PromptPart -PartMode 'RepairCertificate' -Groups @($k) -DryRun $true
    Assert-Equal "$($r.Warns.Count)|$(& $planOf $r)" '0|check only: connector.example.local.pfx' 'certificate check: no warning, the plan line'
    # no warning of a repair mode says 'On each connector' without -Reapply any more
    foreach ($m in 'RepairKeytab', 'RepairCertificate') {
        $r = Invoke-PromptPart -PartMode $m -Groups @($k) -DryRun $false
        Assert-True (-not (@($r.Warns) -match '^On each connector')) "${m}: a warning says On each connector: $($r.Warns -join ' | ')"
    }
}
Invoke-TestCase 'repair modes in the start loop (1.6.0): a keytab check is said to start, with the repair only where needed in a real run; a connector whose keytab holds keys ends with its own truthful lines and result, and a dry run of the group goes on to every connector' {
    foreach ($dry in $true, $false) {
        $r = Invoke-RunLoop -LoopMode 'RepairKeytab' -RunAsKind 'tenant' -DryRun $dry -Task @{ 'connector1.example.local' = 'keytabgood' }
        $kind = $(if ($dry) { 'dry run' } else { 'real run' })
        Assert-Equal $r.Tried $script:All4 "${kind}: connectors tried"
        $started = @($r.Said | Where-Object { $_ -like 'Keytab check started on connector1.example.local*' })
        Assert-Equal ($started -join ' | ') $(if ($dry) { 'Keytab check started on connector1.example.local...' } else { 'Keytab check started on connector1.example.local (repaired only if its keytab is empty or missing)...' }) "${kind}: the line"
        Assert-Equal @($r.Said | Where-Object { $_ -like 'Keytab repair started*' }).Count 0 "${kind}: said a repair started"
        Assert-Equal $r.Rows[0].Status $(if ($dry) { 'DryRunPassed' } else { 'Success' }) "${kind}: the good keytab's status"
        Assert-Equal $r.Rows[0].Message $(if ($dry) { '' } else { 'keytab already usable (340 bytes); not changed, no task started' }) "${kind}: the good keytab's message"
        Assert-True (@($r.Shown) -match 'no task (was started|here)') "${kind}: the helper's own line is not shown: $(@($r.Shown) -join ' / ')"
    }
    # a dry run where the first keytab check fails for a cause of the server's own goes on
    $r = Invoke-RunLoop -LoopMode 'RepairKeytab' -RunAsKind 'tenant' -Task @{ 'connector1.example.local' = 'dryfail' }
    Assert-Equal "$($r.Tried) | $($r.Status) | $($r.Stops)" "$($script:All4) | DryRunFailed,DryRunPassed,DryRunPassed,DryRunPassed | " 'a failed keytab check: the dry run goes on'
    # and the account refused stops it, as before
    $r = Invoke-RunLoop -LoopMode 'RepairKeytab' -RunAsKind 'tenant' -Task @{ 'connector1.example.local' = 'refused' }
    Assert-Equal "$($r.Tried) | $($r.Stops)" ('connector1.example.local | Stopping: the task could not be started on connector1.example.local with the domain admin account given, ' + $script:Untried1 + $script:RestNoContinue) 'the task refused: the stop'
}
Invoke-TestCase 'WinRM error-log line (1.5.6): a line that cannot be written, or cannot be built, changes nothing and is left out without a word: each of the three paths ends as without it, and the next session that fails in the same run still gets its line; the function that writes the line, run by itself, says nothing and writes nothing when the line cannot be built or written, also under ErrorActionPreference Continue with a real write that fails' {
    $k = 'DirectorySyncService,UserAuthService,KerberosAuthService'
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acwinrm_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $w -Force
    try {
        $paths = [ordered]@{
            'refused'     = @{ Fail = @{ 'connector1.example.local' = 'refused' } }
            '0x80090322'  = @{ Services = $k; RunAsKind = 'signin'; Fail = @{ 'connector1.example.local' = 'wrongprincipal' } }
            'not reached' = @{ Fail = @{ 'connector1.example.local' = 'unreachable' } } }
        $want = @{
            'refused'     = 'Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: Access is denied.'
            '0x80090322'  = (Get-WinRMWrongPrincipalMessage 'connector1.example.local')
            'not reached' = 'Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot complete the operation. Verify that the specified computer name is valid, that the computer is accessible over the network, and that a firewall exception for the WinRM service is enabled and allows access from this computer. For more information, see the about_Remote_Troubleshooting Help topic.' }
        # The same runs without the line, dry and real: with the stand-in that keeps nothing (rows,
        # statuses, stops), and with the orchestrator's own Write-ErrorEntry as in a run without
        # -ErrorLog (the screen: it shows each failure's own entry and nothing of the line).
        $plain = @{}; $none = @{}
        foreach ($p in $paths.Keys) {
            $a = $paths[$p]
            foreach ($real in $true, $false) { $plain["$p/$real"] = Invoke-RunLoop @a -DryRun (-not $real); $none["$p/$real"] = Invoke-RunLoop @a -DryRun (-not $real) -NoErrorLog $true }
        }
        # a run that should have written the line and could not, against those two
        $check = { param($R, [string]$P, [bool]$Real, [string]$File, [string]$What)
            $q = $plain["$P/$Real"]
            Assert-Equal $R.Tried $q.Tried "${What}: connectors tried"
            Assert-Equal $R.Status $q.Status "${What}: statuses"
            Assert-Equal (@($R.Rows | ForEach-Object { $_.Message }) -join "`n") (@($q.Rows | ForEach-Object { $_.Message }) -join "`n") "${What}: rows"
            Assert-Equal $R.Stops $q.Stops "${What}: stops"
            Assert-Equal $R.Rows[0].Message $want[$P] "${What}: the first row"
            # nothing is said about the line that was left out: no warning, no error, by any way to the screen
            Assert-True (@($R.Said | Where-Object { $_ -like 'connector1.example.local: *' }).Count -eq 1) "${What}: the row's own error is not on the screen once: $($R.Said -join ' | ')"
            Assert-Equal ($R.Said -join "`n") ($none["$P/$Real"].Said -join "`n") "${What}: the screen against the screen of a run without -ErrorLog"
            Assert-Equal ($R.Screen -join "`n") '' "${What}: something came out of the start loop other than through Say"
            Assert-Equal ($R.Headings -join "`n") ($none["$P/$Real"].Headings -join "`n") "${What}: the headings against those of a run without -ErrorLog"
            Assert-Equal ($R.Shown -join "`n") ($none["$P/$Real"].Shown -join "`n") "${What}: the lines relayed from a connector against those of a run without -ErrorLog"
            $text = Get-Content -Raw -LiteralPath $File
            Assert-True ($text -notmatch '\[winrm\]') "${What}: a [winrm] line was written"
            Assert-True ($text -match '\[ERROR\] \[upgrade\] connector1\.example\.local: ') "${What}: the row's own entry is not in the error log"
            # and nothing takes the line's place in the error log: the header first, and under it
            # only the row's own entry (one entry), with where it was caught
            $all = @(Get-Content -LiteralPath $File)
            Assert-True ($all[0] -cmatch '^# Invoke-AccessConnectorUpgrade\.ps1 error log - created \S+$') "${What}: the first line of the error log is not its header: $($all[0])"
            Assert-Equal (@($all | Where-Object { $_ -cmatch '^\S+ \[ERROR\] \[' }).Count) 1 "${What}: entries in the error log (only the row's own)"
            $odd = @($all | Where-Object { $_ -cnotmatch '^# Invoke-AccessConnectorUpgrade\.ps1 error log - created \S+$' -and $_ -cnotmatch '^\S+ \[ERROR\] \[upgrade\] connector1\.example\.local: ' -and $_ -cnotmatch '^\S+ \[ERROR\]   at line \d+: ' -and $_ -cnotmatch '^\S+ \[TRACE\]   ' })
            Assert-Equal ($odd -join ' || ') '' "${What}: lines in the error log that are not its header or the row's own entry" }
        foreach ($p in $paths.Keys) {
            $a = $paths[$p]
            foreach ($real in $true, $false) {
                $kind = $(if ($real) { 'real' } else { 'dry' })
                # the write of the [winrm] line fails (the stand-in refuses it); every other write goes through
                $f = Join-Path $w (($p -replace '\W', '') + "-$kind-write.log")
                $r = Invoke-RunLoop @a -DryRun (-not $real) -ErrorLog $f -WriteFails '\[winrm\]'
                & $check $r $p $real $f "${p}, $kind run, the write fails"
            }
        }
        # A line that cannot be written does not stop the next one: two sessions fail in one run,
        # the write of the first one's line fails, and the second still gets its own, whole (a dry
        # run one at a time, not reached; a real run with -Parallel, 0x80090322 named)
        $winrmLines = { param([string]$File) @(Get-Content -LiteralPath $File | Where-Object { $_ -cmatch '^\S+ \[ERROR\] \[winrm\] ' } | ForEach-Object { $_ -creplace '^\S+ \[ERROR\] \[winrm\] ', '' }) }
        foreach ($o in @(@{ What = 'dry run, not reached'; Kind = 'unreachable'; A = @{}; Status = 'Error,Error,DryRunPassed,DryRunPassed' }, @{ What = 'real run, -Parallel, 0x80090322'; Kind = 'wrongprincipal'; A = @{ Services = $k; RunAsKind = 'signin'; DryRun = $false; Parallel = $true }; Status = 'Error,Error,Success,Success' })) {
            $a = $o.A
            $f = Join-Path $w (($o.What -replace '\W', '') + '-next.log')
            $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = $o.Kind; 'connector2.example.local' = $o.Kind } -ErrorLog $f -WriteFails '\[winrm\] host=connector1\.' @a
            Assert-Equal $r.Status $o.Status "the first line cannot be written, $($o.What): statuses"
            Assert-Equal ((& $winrmLines $f) -join "`n") (Get-WinRMFailureDetail -Failure (& $script:WinRMError 'connector2.example.local' $o.Kind) -HostName 'connector2.example.local' -Authentication 'Negotiate') "the first line cannot be written, $($o.What): the [winrm] lines written"
            $text = Get-Content -Raw -LiteralPath $f
            foreach ($n in 1, 2) { Assert-True ($text -cmatch ('\[ERROR\] \[upgrade\] connector' + $n + '\.example\.local: ')) "the first line cannot be written, $($o.What): the own entry of connector$n is not in the error log: $text" }
        }
        # A real write that fails (the error log's folder is a file), with the orchestrator's own
        # Write-ErrorEntry and no stand-in for Add-Content, under ErrorActionPreference 'Continue'
        # (the script runs under 'Stop'; the function sets 'Stop' for itself): it does not throw,
        # puts nothing out (no error record) and writes nothing.
        $keepLog = @{ ErrorPath = $script:ErrorPath; Name = $script:Name }
        try {
            $blocker = Join-Path $w 'blocker.txt'; Set-Content -LiteralPath $blocker -Value 'a file, not a folder'
            $script:ErrorPath = Join-Path $blocker 'errors.log'; $script:Name = 'Invoke-AccessConnectorUpgrade.ps1'
            $res = & {
                . ([scriptblock]::Create($script:ErrorEntryText))
                $said = [System.Collections.Generic.List[string]]::new()
                function Say { param([string]$Message, [string]$Level) $said.Add($Message) }
                $ErrorActionPreference = 'Continue'
                $threw = ''; $out = @()
                try { $out = @(Write-WinRMFailureDetail -Failure (& $script:WinRMError 'connector1.example.local' 'unreachable') -HostName 'connector1.example.local' -Authentication 'Negotiate' *>&1) } catch { $threw = $_.Exception.Message }
                # the same write by Write-ErrorEntry itself, under 'Continue', does put errors out
                $direct = @(Write-ErrorEntry 'host=x' 'winrm' -LogOnly *>&1)
                @{ Threw = $threw; Out = $out; Direct = $direct; Said = @($said) } }
            Assert-True (@($res.Direct | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }).Count -gt 0) "under Continue a write that fails puts no error out, so the lines below would test nothing: $(@($res.Direct | ForEach-Object { [string]$_ }) -join ' | ')"
            Assert-Equal $res.Threw '' 'a real write that fails, under Continue: it threw'
            Assert-Equal @($res.Out).Count 0 "a real write that fails, under Continue: something was put out: $(@($res.Out | ForEach-Object { [string]$_ }) -join ' | ')"
            Assert-Equal (@($res.Said) -join ' | ') '' 'a real write that fails, under Continue: something was said'
            Assert-True (-not (Test-Path -LiteralPath $script:ErrorPath)) 'a real write that fails, under Continue: a file was written'
        } finally { $script:ErrorPath = $keepLog.ErrorPath; $script:Name = $keepLog.Name }
        # The line cannot be built: a builder that throws, which the start loop's own
        # Write-WinRMFailureDetail then calls (a function made here is found before the script's).
        & {
            $built = [System.Collections.Generic.List[string]]::new()
            function Get-WinRMFailureDetail { param($Failure, [string]$HostName, [string]$Authentication) $built.Add($HostName); throw 'the line cannot be built' }
            foreach ($p in $paths.Keys) {
                $a = $paths[$p]
                foreach ($real in $true, $false) {
                    $kind = $(if ($real) { 'real' } else { 'dry' })
                    $f = Join-Path $w (($p -replace '\W', '') + "-$kind-build.log")
                    $built.Clear()
                    $r = Invoke-RunLoop @a -DryRun (-not $real) -ErrorLog $f
                    Assert-Equal ($built -join ',') 'connector1.example.local' "${p}, $kind run: the builder that throws was not called once, for the failed session"
                    & $check $r $p $real $f "${p}, $kind run, the line cannot be built"
                }
            }
        }
        # Write-WinRMFailureDetail by itself, with a builder that throws: it does not throw, writes
        # nothing (no file at the error log's path, which does not exist) and says nothing (Say,
        # Write-Host, a warning)
        $keep = $script:ErrorPath
        try {
            $script:ErrorPath = Join-Path $w 'unbuilt.log'
            $calls = [System.Collections.Generic.List[string]]::new()
            function Get-WinRMFailureDetail { param($Failure, [string]$HostName, [string]$Authentication) $calls.Add('build'); throw 'the line cannot be built' }
            function Write-ErrorEntry { param([string]$Message, [string]$Stage, $Record) $calls.Add('write') }
            function Say { param([string]$Message, [string]$Level) $calls.Add('say') }
            $threw = ''; $out = @()
            try { $out = @(Write-WinRMFailureDetail -Failure 'x' -HostName 'connector1.example.local' -Authentication 'Negotiate' *>&1) } catch { $threw = $_.Exception.Message }
            Assert-Equal $threw '' 'a line that cannot be built: it threw'
            Assert-Equal ($calls -join ',') 'build' 'a line that cannot be built: calls'
            Assert-Equal $out.Count 0 "a line that cannot be built: something was put out: $(@($out | ForEach-Object { [string]$_ }) -join ' | ')"
            Assert-True (-not (Test-Path -LiteralPath $script:ErrorPath)) "a line that cannot be built: a file was written: $(Get-Content -Raw -LiteralPath $script:ErrorPath -ErrorAction SilentlyContinue)"
            # a write that fails, the same
            $calls.Clear()
            function Get-WinRMFailureDetail { param($Failure, [string]$HostName, [string]$Authentication) $calls.Add('build'); 'host=x' }
            function Write-ErrorEntry { param([string]$Message, [string]$Stage, $Record) $calls.Add('write'); throw 'the line cannot be written' }
            $threw = ''; $out = @()
            try { $out = @(Write-WinRMFailureDetail -Failure 'x' -HostName 'connector1.example.local' -Authentication 'Negotiate' *>&1) } catch { $threw = $_.Exception.Message }
            Assert-Equal $threw '' 'a line that cannot be written: it threw'
            Assert-Equal ($calls -join ',') 'build,write' 'a line that cannot be written: calls'
            Assert-Equal $out.Count 0 "a line that cannot be written: something was put out: $(@($out | ForEach-Object { [string]$_ }) -join ' | ')"
            Assert-True (-not (Test-Path -LiteralPath $script:ErrorPath)) "a line that cannot be written: a file was written: $(Get-Content -Raw -LiteralPath $script:ErrorPath -ErrorAction SilentlyContinue)"
            # and with no error log it is not built at all
            $script:ErrorPath = $null; $calls.Clear()
            Write-WinRMFailureDetail -Failure 'x' -HostName 'connector1.example.local' -Authentication 'Negotiate'
            Assert-Equal ($calls -join ',') '' 'no -ErrorLog: calls'
        } finally { $script:ErrorPath = $keep }
    } finally { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'WinRM health gate with -Parallel and -ParallelTenants: a refused sign-in leaves the connectors not yet started alone' {
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -Parallel $true
    Assert-Equal $r.Tried 'connector1.example.local' '-Parallel, first refused: connectors tried'
    Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' '-Parallel, first refused: statuses'
    Assert-Equal $r.Stops $script:Stop1P '-Parallel, first refused: the stop is said once'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -Parallel $true -ContinueOtherTenants $true
    Assert-Equal $r.Tried 'connector1.example.local' '-Parallel ignores -ContinueOtherTenants'
    Assert-Equal $r.Stops $script:Stop1P '-Parallel -ContinueOtherTenants: the stop names -Parallel'
    $r = Invoke-RunLoop -Fail @{ 'connector2.example.local' = 'refused' } -Parallel $true
    Assert-Equal $r.Tried 'connector1.example.local,connector2.example.local' '-Parallel, second refused: connectors tried'
    Assert-Equal $r.Status 'DryRunPassed,Error,Skipped,Skipped' '-Parallel, second refused: the one already started is collected'
    # (1.6.0) the first was started before the refusal, so it is not among the connectors left untried
    Assert-Equal $r.Stops ('Stopping: connector2.example.local refused the WinRM sign-in with the account given.' + $script:RestParallel) '-Parallel, second refused: the stop'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'unreachable' } -Parallel $true
    Assert-Equal $r.Tried $script:All4 '-Parallel, first not reached: connectors tried'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -ParallelTenants $true
    Assert-Equal $r.Tried 'connector1.example.local' '-ParallelTenants, first refused: connectors tried'
    Assert-Equal $r.Stops $script:Stop1 '-ParallelTenants, first refused: the stop (the other group''s first connector, beside it in the batch, was not started either)'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -ParallelTenants $true -ContinueOtherTenants $true
    Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local,connector4.example.local' '-ParallelTenants -ContinueOtherTenants: connectors tried'
    Assert-Equal $r.Stops $script:Stop1C '-ParallelTenants -ContinueOtherTenants: the stop'
}
# The staging folder step (1.5.3): the helper's Protect-StageFolder, which both folder steps run on
# the connector before anything is copied, runs here under pwsh on a temporary folder (a link is a
# junction on Windows and a symbolic link elsewhere), through either transport: -Transport WinRM
# runs Send-PayloadWinRM with a stand-in for remoting, -Transport SSH runs Send-PayloadSsh with a
# stand-in Invoke-SshPs that runs the text it would send on standard input. Stand-ins for
# icacls.exe and Get-Acl keep a small model: the owner of each item (Administrators unless -Owners
# names another), the entries on the folder itself (-Rules; an entry with Inherited = $true is one
# it inherits), and the entries of its own an item below it has (-Explicit). icacls records each
# call and changes the model as Windows would, unless told to fail (-IcaclsExit) or to change
# nothing (-IcaclsNoEffect); -OnIcacls runs a script block during a call (given the folder, a
# folder outside it and the model). -Setup makes files and links first. -RunAsSid gives the group
# a run-as account with that SID. -AfterMake runs a script block just after the step makes the
# folder; -OnFirstWalk runs one when the step first lists what is in the folder, just before the
# listing. The payload and the copies are stand-ins; a copy is recorded by its file name.
# The step runs here in a scope below the stand-ins, so the model's variables have names it does not
# use ($tOwner, $tOwn, $tModel).
$script:LinkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
$script:Here = Join-Path $repo 'FleetDeploy'
function Join-Rel { param([string]$Base, [string]$Rel) $p = $Base; foreach ($s in @($Rel -split '/' | Where-Object { $_ })) { $p = Join-Path $p $s }; $p }
function New-TestLink { param([string]$Path, [string]$Target) $null = New-Item -ItemType $script:LinkType -Path $Path -Target $Target }
function Invoke-FolderStep { param([ValidateSet('WinRM', 'SSH')][string]$Transport = 'WinRM', [string]$Leaf = 'AccessConnectorUpdate', [hashtable]$IcaclsExit = @{}, [string[]]$IcaclsNoEffect = @(), [hashtable]$OnIcacls = @{}, [scriptblock]$Setup, [hashtable]$Owners = @{}, [object[]]$Rules = @(), [string[]]$Unreadable = @(), [hashtable]$Explicit = @{}, [string]$RunAsSid, [scriptblock]$AfterMake, [scriptblock]$OnFirstWalk, [switch]$FileInTheWay)
    $base = Join-Path ([IO.Path]::GetTempPath()) ('acstage_' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $base -Force
    try {
        $RemoteStageDir = Join-Path $base $Leaf
        $outside = Join-Path $base 'elsewhere'; $null = New-Item -ItemType Directory -Path $outside -Force
        if ($FileInTheWay) { Set-Content -LiteralPath $RemoteStageDir -Value 'a file where the folder should be' }
        if ($Setup) { & $Setup $RemoteStageDir $outside }
        $events = [System.Collections.Generic.List[string]]::new()
        $tOwner = @{}; foreach ($k in $Owners.Keys) { $tOwner[(Join-Rel $RemoteStageDir $k)] = $Owners[$k] }
        $tOwn = @{}; foreach ($k in $Explicit.Keys) { $tOwn[(Join-Rel $RemoteStageDir $k)] = $Explicit[$k] }
        $locked = @($Unreadable | ForEach-Object { Join-Rel $RemoteStageDir $_ })
        $tModel = @{ Protected = $false; Rules = @(foreach ($r in $Rules) { @{ Sid = $r.Sid; Type = $r.Type; Inherited = [bool]$r.Inherited } }) }
        $ctx = @{ Events = $events; Owner = $tOwner; Explicit = $tOwn; Folder = $tModel }
        $script:StagingRoot = $base; $script:HashCache = @{ (Join-Path $base 'installer.exe') = 'HASH1' }
        $runAs = @{}
        if ($RunAsSid) {
            $runAs = @{ TENANT1 = @{ User = 'EXAMPLE\svc-access' } }
            function New-Object { param([string]$TypeName, $ArgumentList, $Property)
                if ($TypeName -eq 'Security.Principal.NTAccount') {
                    $events.Add("lookup $ArgumentList")
                    $a = [pscustomobject]@{ Sid = $RunAsSid }
                    $a | Add-Member -MemberType ScriptMethod -Name Translate -Value { param($Type) [pscustomobject]@{ Value = $this.Sid } }
                    return $a }
                $p = @{ TypeName = $TypeName }; if ($null -ne $ArgumentList) { $p.ArgumentList = $ArgumentList }; if ($Property) { $p.Property = $Property }
                , (Microsoft.PowerShell.Utility\New-Object @p) }
        }
        function icacls.exe {
            $events.Add('icacls ' + ($args -join ' ')); $k = [string]$args[1]
            if ($OnIcacls.ContainsKey($k)) { & $OnIcacls[$k] $RemoteStageDir $outside $ctx }
            if ($IcaclsNoEffect -notcontains $k -and -not $IcaclsExit.ContainsKey($k)) {
                $s = ([string]$args[2]).TrimStart('*')
                switch ($k) {
                    '/setowner' { foreach ($p in @($tOwner.Keys)) { $tOwner[$p] = 'S-1-5-32-544' } }
                    '/inheritance:r' { $tModel.Protected = $true; $tModel.Rules = @($tModel.Rules | Where-Object { -not $_.Inherited -and -not ($_.Type -eq 'Allow' -and $_.Sid -in 'S-1-5-32-544', 'S-1-5-18') }) + @(@{ Sid = 'S-1-5-32-544'; Type = 'Allow'; Inherited = $false }, @{ Sid = 'S-1-5-18'; Type = 'Allow'; Inherited = $false }) }
                    '/remove' { $tModel.Rules = @($tModel.Rules | Where-Object { $_.Sid -ne $s }) }
                    '/remove:d' { $tModel.Rules = @($tModel.Rules | Where-Object { -not ($_.Sid -eq $s -and $_.Type -eq 'Deny') }) }
                    '/reset' { $tOwn.Clear() } } }
            $global:LASTEXITCODE = $(if ($IcaclsExit.ContainsKey($k)) { $IcaclsExit[$k] } else { 0 }) }
        function Get-Acl { param([string]$LiteralPath)
            if ($locked -contains $LiteralPath) { throw 'Attempted to perform an unauthorized operation.' }
            $dir = ($LiteralPath -eq $RemoteStageDir); $x = $tOwn[$LiteralPath]
            $o = [pscustomobject]@{
                Owner = $(if ($tOwner.ContainsKey($LiteralPath)) { $tOwner[$LiteralPath] } else { 'S-1-5-32-544' })
                AreAccessRulesProtected = $(if ($dir) { $tModel.Protected } elseif ($x) { [bool]$x.Protected } else { $false })
                Rules = @(if ($dir) { foreach ($r in $tModel.Rules) { @{ Sid = $r.Sid; Type = $r.Type; Inherited = [bool]$r.Inherited } } } elseif ($x) { foreach ($r in @($x.Rules)) { @{ Sid = $r.Sid; Type = $r.Type; Inherited = $false } } }) }
            $o | Add-Member -MemberType ScriptMethod -Name GetOwner -Value { param($Type) [pscustomobject]@{ Value = $this.Owner } }
            $o | Add-Member -MemberType ScriptMethod -Name GetAccessRules -Value { param($Explicit, $Inherited, $Type) foreach ($r in $this.Rules) { if (($r.Inherited -and $Inherited) -or (-not $r.Inherited -and $Explicit)) { [pscustomobject]@{ IdentityReference = [pscustomobject]@{ Value = $r.Sid }; AccessControlType = $r.Type; IsInherited = $r.Inherited } } } }
            $o }
        function Get-Payload { param($T) $p = [ordered]@{ '' = [System.Collections.Generic.List[string]]::new() }; $p[''].Add((Join-Path $base 'es-config.json')); $p }
        function New-JobJson { param($T) Join-Path $base 'acjob_test.json' }
        function Say { param([string]$Message, [string]$Level) if ($Level -eq 'WARN') { $events.Add("say $Level $Message") } }
        if ($Transport -eq 'WinRM') {
            function Invoke-Command { param($Session, $ArgumentList, $ScriptBlock)
                if ([string]@($ArgumentList)[0] -eq $RemoteStageDir) { & $ScriptBlock @ArgumentList } else { 'HASH1' } }
            function Copy-Item { param($ToSession, [switch]$Force, $LiteralPath, $Destination) $events.Add('copy ' + (Split-Path -Leaf $LiteralPath)) }
        } else {
            # what the connector would run: the folder step's text (standard input) and the reset of
            # the copies run here; the hash check and Run-Upgrade.cmd only answer
            function Invoke-SshPs { param($Conn, [string]$ScriptText, [int]$TimeoutSec = 0, [switch]$ViaInput)
                if ($ViaInput) { $events.Add('ssh standard input'); $sent.Text = $ScriptText }
                $lines = @()
                if ($ViaInput -or $ScriptText.Contains('icacls.exe')) { $lines = @(& ([scriptblock]::Create($ScriptText)) | ForEach-Object { [string]$_ }) }
                elseif ($ScriptText.Contains('Get-FileHash')) { $lines = @('HASH1') } else { $lines = @('ok') }
                [pscustomobject]@{ ExitCode = 0; Lines = $lines; Errors = @(); TimedOut = $false } }
            function Copy-ScpTo { param($Conn, [string[]]$LocalFiles, [string]$RemoteDir) foreach ($f in $LocalFiles) { $events.Add('copy ' + (Split-Path -Leaf $f)) } }
            function Copy-Item { param([switch]$Force, $LiteralPath, $Destination) }
        }
        $sent = @{ Text = '' }
        if ($OnFirstWalk) {
            $walked = @{ Done = $false }
            function Get-ChildItem { $at = [array]::IndexOf(@($args | ForEach-Object { [string]$_ }), '-LiteralPath'); if (-not $walked.Done -and $at -ge 0 -and [string]$args[$at + 1] -eq $RemoteStageDir) { $walked.Done = $true; & $OnFirstWalk $RemoteStageDir $outside $ctx }; Microsoft.PowerShell.Management\Get-ChildItem @args } }
        if ($AfterMake) {
            function New-Item { $i = Microsoft.PowerShell.Management\New-Item @args; $at = [array]::IndexOf(@($args | ForEach-Object { [string]$_ }), '-Path'); if ($at -ge 0 -and [string]$args[$at + 1] -eq $RemoteStageDir) { & $AfterMake $RemoteStageDir $outside $ctx }; $i } }
        $err = $null
        $tenant = @{ Name = 'TENANT1'; Installer = 'installer.exe' }; $conn = @{ Host = 'connector1.example.local' }
        try {
            if ($Transport -eq 'WinRM') { Send-PayloadWinRM -Session 'session' -T $tenant -X $conn }
            else { Send-PayloadSsh -Conn $conn -T $tenant }
        } catch { $err = $_.Exception.Message }
        $subs = @('Logs', 'TrustedCerts', 'Java4shellPatch' | Where-Object { Test-Path -LiteralPath (Join-Path $RemoteStageDir $_) -PathType Container })
        $made = @(Get-ChildItem -LiteralPath $outside -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
        $ownersAfter = @{}; foreach ($k in $tOwner.Keys) { $ownersAfter[$k] = $tOwner[$k] }
        [pscustomobject]@{ Transport = $Transport; Events = @($events | Where-Object { $_ -ne 'ssh standard input' }); Error = $err; Dir = $RemoteStageDir; Subs = ($subs -join ','); Outside = $outside; MadeOutside = ($made -join ','); OwnersAfter = $ownersAfter; Sent = $sent.Text }
    } finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue } }
function Get-FolderStepIcacls { param($R) @($R.Events | Where-Object { $_ -like 'icacls *' }) }
function Get-FolderStepCopies { param($R) @($R.Events | Where-Object { $_ -like 'copy *' }) }
function Get-FolderStepError { param($R, [string]$What)
    if ($R.Transport -eq 'WinRM') { return "could not prepare $($R.Dir) on connector1.example.local: $What. Nothing was copied." }
    return "signed in to connector1.example.local over SSH, but could not prepare $($R.Dir): $What. Nothing was copied." }
function Get-FolderStepTail { param($R, [switch]$Locked)
    # what follows a folder step that worked: the copies (and, over SSH in the tool's own folder, the reset of them)
    if ($R.Transport -eq 'WinRM') { return 'copy es-config.json | copy acjob_test.json' }
    return 'copy es-config.json | copy job.json' + $(if ($Locked) { " | icacls $($R.Dir)\* /reset /T /C /L /Q" } else { '' }) }
$script:LockCall = '/inheritance:r /grant:r *S-1-5-32-544:(OI)(CI)F *S-1-5-18:(OI)(CI)F /L /Q'
$script:User1 = 'S-1-5-21-1-2-3-1001'
$script:Advice = 'Another account may have changed what is in it. Rename the folder or delete it (rd /s /q removes a link, not what it points to), keeping a copy of its KeytabBackup and CertBackup folders if you need them, and stage again: the tool then makes the folder anew and locks it'
$script:Others = 'items in it are owned by an account other than Administrators, SYSTEM, the signed-in account or the run-as account, or have entries of their own for an account other than Administrators and SYSTEM: '
$script:Transports = @('WinRM', 'SSH')
$script:Swapped = "it was replaced by a link (junction or symbolic link) while it was being checked or locked, which is never followed. $script:Advice"
Invoke-TestCase 'staging folder (1.5.3), both transports: the folder is locked, walked again, the missing subfolders made, all given to Administrators and reset, before anything is copied; another name is left as it is' {
    foreach ($tr in $script:Transports) {
        $probe = @{ '/inheritance:r' = { param($d, $o, $m) $m.Events.Add('Logs at the lock: ' + (Test-Path -LiteralPath (Join-Path $d 'Logs'))) } }
        $r = Invoke-FolderStep -Transport $tr -OnIcacls $probe
        $d = $r.Dir
        Assert-Equal $r.Error '' "${tr}: an error"
        Assert-Equal $r.Subs 'Logs,TrustedCerts,Java4shellPatch' "${tr}: the subfolders made"
        Assert-Equal ($r.Events -join ' | ') ("icacls $d $script:LockCall | Logs at the lock: False | icacls $d /setowner *S-1-5-32-544 /T /C /L /Q | icacls $d\* /reset /T /C /L /Q | " + (Get-FolderStepTail $r -Locked)) "${tr}: the steps, in order"
        $r = Invoke-FolderStep -Transport $tr -Setup { param($d, $o) foreach ($f in 'TrustedCerts/a.pem', 'Logs/old.log', 'KeytabBackup/20261120_101010/krb5.keytab') { $p = Join-Rel $d $f; $null = New-Item -ItemType Directory -Path (Split-Path -Parent $p) -Force; Set-Content -LiteralPath $p -Value 'x' } }
        Assert-Equal $r.Error '' "${tr}: a folder already there, its items owned by Administrators: an error"
        Assert-Equal ((Get-FolderStepIcacls $r | Select-Object -First 3) -join ' | ') ("icacls $($r.Dir) $script:LockCall | icacls $($r.Dir) /setowner *S-1-5-32-544 /T /C /L /Q | icacls $($r.Dir)\* /reset /T /C /L /Q") "${tr}: a folder already there: the steps"
        Assert-Equal (Get-FolderStepCopies $r).Count 2 "${tr}: a folder already there: the copies"
        $r = Invoke-FolderStep -Transport $tr -Leaf 'OtherStage' -Owners @{ '' = $script:User1 }
        Assert-Equal $r.Error '' "${tr}: another folder name: an error"
        Assert-Equal $r.Subs 'Logs,TrustedCerts,Java4shellPatch' "${tr}: another folder name: the subfolders made"
        Assert-Equal ($r.Events -join ' | ') (Get-FolderStepTail $r) "${tr}: another folder name: its permissions and owners are left as they are, and the payload is copied"
    }
}
Invoke-TestCase 'staging folder (1.5.3), both transports: a step that fails stops the steps after it, and nothing is copied' {
    foreach ($tr in $script:Transports) {
        foreach ($c in @(@('/inheritance:r', 5, 'icacls could not lock the folder (exit 5)', 1), @('/setowner', 1, 'icacls could not give it to Administrators (exit 1)', 2), @('/reset', 2, "icacls could not reset what is below it to the folder's lock (exit 2)", 3))) {
            $r = Invoke-FolderStep -Transport $tr -IcaclsExit @{ $c[0] = $c[1] }
            Assert-Equal $r.Error (Get-FolderStepError $r "not locked to Administrators and SYSTEM: $($c[2])") "${tr}: icacls $($c[0]) failing: the error"
            Assert-Equal (Get-FolderStepIcacls $r).Count $c[3] "${tr}: icacls $($c[0]) failing: icacls calls: $($r.Events -join ' | ')"
            Assert-Equal (Get-FolderStepCopies $r).Count 0 "${tr}: icacls $($c[0]) failing: copied anyway"
        }
        Assert-Equal $r.Subs 'Logs,TrustedCerts,Java4shellPatch' "${tr}: the reset failing: the subfolders"
        $r = Invoke-FolderStep -Transport $tr -IcaclsExit @{ '/inheritance:r' = 5 }
        Assert-Equal $r.Subs '' "${tr}: the lock failing: subfolders made in a folder that is not locked"
        $r = Invoke-FolderStep -Transport $tr -FileInTheWay
        Assert-Equal $r.Error (Get-FolderStepError $r "not made: $($r.Dir) (a file of that name is there)") "${tr}: a file where the folder should be: the error"
        Assert-Equal ($r.Events -join ' | ') '' "${tr}: a file where the folder should be: icacls run, or a copy made"
        $r = Invoke-FolderStep -Transport $tr -Setup { param($d, $o) $null = New-Item -ItemType Directory -Path $d -Force; Set-Content -LiteralPath (Join-Path $d 'Logs') -Value 'x' }
        Assert-Equal $r.Error (Get-FolderStepError $r "not made: $($r.Dir)\Logs") "${tr}: a file where Logs should be: the error"
        Assert-Equal ($r.Events -join ' | ') "icacls $($r.Dir) $script:LockCall" "${tr}: a file where Logs should be: the folder is locked first, and nothing after"
    }
}
Invoke-TestCase 'staging folder (1.5.3), both transports: a folder that is a link is refused before anything is made or changed, for any folder name' {
    foreach ($tr in $script:Transports) {
        foreach ($leaf in 'AccessConnectorUpdate', 'OtherStage') {
            foreach ($to in 'a folder', 'nothing') {
                $setup = if ($to -eq 'a folder') { { param($d, $o) New-TestLink $d $o } } else { { param($d, $o) $g = Join-Path $o 'gone'; $null = New-Item -ItemType Directory -Path $g; New-TestLink $d $g; Remove-Item -LiteralPath $g -Force } }
                $r = Invoke-FolderStep -Transport $tr -Leaf $leaf -Setup $setup
                Assert-Equal $r.Error (Get-FolderStepError $r "it is a link (junction or symbolic link), which is never followed. $script:Advice") "${tr}, $leaf, a link to $($to): the error"
                Assert-Equal ($r.Events -join ' | ') '' "${tr}, $leaf, a link to $($to): icacls run, or a copy made"
                Assert-Equal $r.MadeOutside '' "${tr}, $leaf, a link to $($to): made in the link's target"
            }
        }
    }
}
Invoke-TestCase 'staging folder (1.5.3), both transports: a link anywhere below the folder is refused before anything is made or changed, and one made during the lock or later; the walk does not go into links' {
    foreach ($tr in $script:Transports) {
        $setup = { param($d, $o)
            $null = New-Item -ItemType Directory -Path (Join-Rel $d 'KeytabBackup/deep') -Force
            New-TestLink (Join-Rel $d 'KeytabBackup/deep/x') $o
            New-TestLink (Join-Path $o 'loop') (Split-Path -Parent $o) }
        $r = Invoke-FolderStep -Transport $tr -Setup $setup
        Assert-Equal $r.Error (Get-FolderStepError $r "it holds links (junctions or symbolic links), which are never followed: $(Join-Rel $r.Dir 'KeytabBackup/deep/x'). $script:Advice") "${tr}: the error"
        Assert-Equal ($r.Events -join ' | ') '' "${tr}: icacls run, or a copy made"
        Assert-Equal $r.Subs '' "${tr}: subfolders made in a refused folder"
        $r = Invoke-FolderStep -Transport $tr -Leaf 'OtherStage' -Setup { param($d, $o) $null = New-Item -ItemType Directory -Path $d -Force; New-TestLink (Join-Path $d 'TrustedCerts') $o }
        Assert-Equal $r.Error (Get-FolderStepError $r "it holds links (junctions or symbolic links), which are never followed: $(Join-Path $r.Dir 'TrustedCerts'). $script:Advice") "${tr}: another folder name: the error"
        Assert-Equal ($r.Events -join ' | ') '' "${tr}: another folder name: a copy made"
        # made during the lock: found by the walk right after it, before anything is given to Administrators
        $r = Invoke-FolderStep -Transport $tr -Setup { param($d, $o) $null = New-Item -ItemType Directory -Path (Join-Path $d 'Logs') -Force } -OnIcacls @{ '/inheritance:r' = { param($d, $o) New-TestLink (Join-Rel $d 'Logs/evil') $o } }
        Assert-Equal $r.Error (Get-FolderStepError $r "links (junctions or symbolic links) were made in it while it was being locked: $(Join-Rel $r.Dir 'Logs/evil'). $script:Advice") "${tr}: a link made during the lock: the error"
        Assert-Equal ((Get-FolderStepIcacls $r) -join ' | ') "icacls $($r.Dir) $script:LockCall" "${tr}: a link made during the lock: icacls after the lock"
        # made later (by a handle opened before the lock, say): found by the last walk
        $r = Invoke-FolderStep -Transport $tr -OnIcacls @{ '/setowner' = { param($d, $o) New-TestLink (Join-Rel $d 'Logs/evil') $o } }
        Assert-Equal $r.Error (Get-FolderStepError $r "links (junctions or symbolic links) were made in it while it was being locked: $(Join-Rel $r.Dir 'Logs/evil'). $script:Advice") "${tr}: a link made after the walk: the error"
        Assert-Equal (Get-FolderStepCopies $r).Count 0 "${tr}: a link made after the walk: copied anyway"
    }
}
Invoke-TestCase 'staging folder (1.5.3), both transports: anything owned by another account is refused before anything is changed; the run-as account is accepted' {
    foreach ($tr in $script:Transports) {
        $r = Invoke-FolderStep -Transport $tr -Owners @{ '' = $script:User1 }
        Assert-Equal $r.Error (Get-FolderStepError $r ($script:Others + "$($r.Dir) (owner $script:User1). $script:Advice")) "${tr}: the folder: the error"
        Assert-Equal ($r.Events -join ' | ') '' "${tr}: the folder: icacls run, or a copy made"
        Assert-Equal $r.Subs '' "${tr}: the folder: subfolders made"
        $r = Invoke-FolderStep -Transport $tr -Setup { param($d, $o) $null = New-Item -ItemType Directory -Path (Join-Path $d 'Logs') -Force } -Owners @{ 'Logs' = $script:User1 }
        Assert-Equal $r.Error (Get-FolderStepError $r ($script:Others + "$(Join-Path $r.Dir 'Logs') (owner $script:User1). $script:Advice")) "${tr}: Logs: the error"
        Assert-True (($r.Events -join ' | ') -eq '' -and $r.Subs -eq 'Logs') "${tr}: Logs: changed or made: $($r.Events -join ' | '); $($r.Subs)"
        $setup = { param($d, $o)
            foreach ($f in 'TrustedCerts/rogue.pem', 'Logs/locked.log', 'mine.txt') { $p = Join-Rel $d $f; $null = New-Item -ItemType Directory -Path (Split-Path -Parent $p) -Force; Set-Content -LiteralPath $p -Value 'x' } }
        $r = Invoke-FolderStep -Transport $tr -Setup $setup -Owners @{ 'TrustedCerts/rogue.pem' = $script:User1; 'mine.txt' = 'S-1-5-18' } -Unreadable @('Logs/locked.log')
        Assert-True ([string]$r.Error).StartsWith((Get-FolderStepError $r ($script:Others + 'X')).Split('X')[0]) "${tr}: files: $($r.Error)"
        Assert-True ($r.Error.Contains("$(Join-Rel $r.Dir 'TrustedCerts/rogue.pem') (owner $script:User1)") -and $r.Error.Contains("$(Join-Rel $r.Dir 'Logs/locked.log') (permissions unreadable)")) "${tr}: files: what is named: $($r.Error)"
        Assert-True (-not $r.Error.Contains('mine.txt')) "${tr}: files: a file SYSTEM owns named: $($r.Error)"
        Assert-Equal ($r.Events -join ' | ') '' "${tr}: files: icacls run, or a copy made"
        $many = @{}; foreach ($i in 1..12) { $many["TrustedCerts/c$i.pem"] = $script:User1 }
        $r = Invoke-FolderStep -Transport $tr -Owners $many -Setup { param($d, $o) $null = New-Item -ItemType Directory -Path (Join-Path $d 'TrustedCerts') -Force; foreach ($i in 1..12) { Set-Content -LiteralPath (Join-Path (Join-Path $d 'TrustedCerts') "c$i.pem") -Value 'x' } }
        Assert-True ($r.Error.Contains(" and 2 more. $script:Advice")) "${tr}: twelve: $($r.Error)"
        Assert-Equal @([regex]::Matches($r.Error, [regex]::Escape("(owner $script:User1)"))).Count 10 "${tr}: twelve: named"
        $keys = { param($d, $o) $null = New-Item -ItemType Directory -Path (Join-Rel $d 'KeytabBackup/20261120_101010') -Force }
        $r = Invoke-FolderStep -Transport $tr -Setup $keys -Owners @{ 'KeytabBackup' = 'S-1-5-21-1-2-3-1002'; 'KeytabBackup/20261120_101010' = 'S-1-5-21-1-2-3-1002' } -RunAsSid 'S-1-5-21-1-2-3-1002'
        Assert-Equal $r.Error '' "${tr}: the run-as account's folders: an error"
        Assert-True ($r.Events -contains 'lookup EXAMPLE\svc-access') "${tr}: the run-as account: not looked up: $($r.Events -join ' | ')"
        Assert-Equal (Get-FolderStepCopies $r).Count 2 "${tr}: the run-as account's folders: the copies"
        $r = Invoke-FolderStep -Transport $tr -Setup $keys -Owners @{ 'KeytabBackup' = 'S-1-5-21-1-2-3-1002' } -RunAsSid 'S-1-5-21-1-2-3-1003'
        Assert-True ([string]$r.Error).Contains("$(Join-Path $r.Dir 'KeytabBackup') (owner S-1-5-21-1-2-3-1002)") "${tr}: another run-as account: $($r.Error)"
        $r = Invoke-FolderStep -Transport $tr -Setup $keys -Owners @{ 'KeytabBackup' = 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464' }
        Assert-True ([string]$r.Error).Contains("$(Join-Path $r.Dir 'KeytabBackup') (owner ") "${tr}: TrustedInstaller is not accepted: $($r.Error)"
    }
}
Invoke-TestCase 'staging folder (1.5.3), both transports: an entry of its own for another account, on the folder or anything in it, is refused before anything is changed; an inherited one is not, and the lock removes it' {
    foreach ($tr in $script:Transports) {
        $r = Invoke-FolderStep -Transport $tr -Rules @(@{ Sid = 'S-1-5-21-1-2-3-1005'; Type = 'Allow' })
        Assert-Equal $r.Error (Get-FolderStepError $r ($script:Others + "$($r.Dir) (entry for S-1-5-21-1-2-3-1005). $script:Advice")) "${tr}: an entry on the folder: the error"
        Assert-Equal ($r.Events -join ' | ') '' "${tr}: an entry on the folder: icacls run, or a copy made"
        # a file someone put there, which a run-as task then gave to Administrators: its entry is left
        $planted = { param($d, $o) $p = Join-Rel $d 'TrustedCerts/rogue.pem'; $null = New-Item -ItemType Directory -Path (Split-Path -Parent $p) -Force; Set-Content -LiteralPath $p -Value 'x' }
        $r = Invoke-FolderStep -Transport $tr -Setup $planted -Explicit @{ 'TrustedCerts/rogue.pem' = @{ Protected = $false; Rules = @(@{ Sid = $script:User1; Type = 'Allow' }, @{ Sid = 'S-1-5-21-1-2-3-1006'; Type = 'Deny' }) } }
        Assert-Equal $r.Error (Get-FolderStepError $r ($script:Others + "$(Join-Rel $r.Dir 'TrustedCerts/rogue.pem') (entry for $script:User1, entry for S-1-5-21-1-2-3-1006). $script:Advice")) "${tr}: entries on a file Administrators own: the error"
        Assert-Equal ($r.Events -join ' | ') '' "${tr}: entries on a file Administrators own: icacls run, or a copy made"
        Assert-True ($r.Error.Contains('Nothing was copied.')) "${tr}: says nothing was copied"
        # Administrators and SYSTEM may have entries of their own (KeytabBackup has); the run-as account may own
        # what is there, but an entry of its own is refused: the tool never gives it one
        $kb = { param($d, $o) $null = New-Item -ItemType Directory -Path (Join-Path $d 'KeytabBackup') -Force }
        $r = Invoke-FolderStep -Transport $tr -Setup $kb -Explicit @{ 'KeytabBackup' = @{ Protected = $true; Rules = @(@{ Sid = 'S-1-5-32-544'; Type = 'Allow' }, @{ Sid = 'S-1-5-18'; Type = 'Allow' }) } } -RunAsSid 'S-1-5-21-1-2-3-1002'
        Assert-Equal $r.Error '' "${tr}: entries of Administrators and SYSTEM: an error"
        $r = Invoke-FolderStep -Transport $tr -Setup $kb -Owners @{ 'KeytabBackup' = 'S-1-5-21-1-2-3-1002' } -Explicit @{ 'KeytabBackup' = @{ Protected = $true; Rules = @(@{ Sid = 'S-1-5-32-544'; Type = 'Allow' }, @{ Sid = 'S-1-5-18'; Type = 'Allow' }, @{ Sid = 'S-1-5-21-1-2-3-1002'; Type = 'Allow' }) } } -RunAsSid 'S-1-5-21-1-2-3-1002'
        Assert-Equal $r.Error (Get-FolderStepError $r ($script:Others + "$(Join-Path $r.Dir 'KeytabBackup') (entry for S-1-5-21-1-2-3-1002). $script:Advice")) "${tr}: an entry of the run-as account, on a folder it owns: the error"
        Assert-True ((Get-FolderStepIcacls $r).Count -eq 0 -and (Get-FolderStepCopies $r).Count -eq 0) "${tr}: an entry of the run-as account: icacls run, or a copy made: $($r.Events -join ' | ')"
        # entries the folder only inherits (from C:\ProgramData: a folder an older WinRM run made) are no reason to refuse
        $inh = @(@{ Sid = 'S-1-5-32-545'; Type = 'Allow'; Inherited = $true }, @{ Sid = 'S-1-3-0'; Type = 'Allow'; Inherited = $true }, @{ Sid = 'S-1-5-32-544'; Type = 'Allow'; Inherited = $true })
        $r = Invoke-FolderStep -Transport $tr -Rules $inh -Setup { param($d, $o) $null = New-Item -ItemType Directory -Path (Join-Path $d 'Logs') -Force }
        Assert-Equal $r.Error '' "${tr}: inherited entries: an error"
        Assert-Equal ((Get-FolderStepIcacls $r | Select-Object -First 3) -join ' | ') ("icacls $($r.Dir) $script:LockCall | icacls $($r.Dir) /setowner *S-1-5-32-544 /T /C /L /Q | icacls $($r.Dir)\* /reset /T /C /L /Q") "${tr}: inherited entries: the lock alone removes them"
    }
}
Invoke-TestCase 'staging folder (1.5.3), both transports: after the lock, every other entry on the folder and any deny entry of Administrators or SYSTEM is removed, and the lock checked before the reset' {
    foreach ($tr in $script:Transports) {
        $ra = 'S-1-5-21-1-2-3-1002'
        $rules = @(@{ Sid = 'S-1-5-32-545'; Type = 'Allow'; Inherited = $true }, @{ Sid = 'S-1-5-18'; Type = 'Deny' })
        # an entry for another account that reaches the folder while it is being locked (step 3 refuses one that is there before)
        $late = @{ '/inheritance:r' = { param($d, $o, $m) $m.Folder.Rules = @($m.Folder.Rules) + @(@{ Sid = 'S-1-5-21-1-2-3-1002'; Type = 'Allow'; Inherited = $false }) } }
        $r = Invoke-FolderStep -Transport $tr -Rules $rules -OnIcacls $late
        $d = $r.Dir
        Assert-Equal $r.Error '' "${tr}: an error"
        Assert-Equal ((Get-FolderStepIcacls $r | Select-Object -First 5) -join ' | ') ("icacls $d $script:LockCall | icacls $d /remove:d *S-1-5-18 /L /Q | icacls $d /remove *$ra /L /Q | icacls $d /setowner *S-1-5-32-544 /T /C /L /Q | icacls $d\* /reset /T /C /L /Q") "${tr}: the steps, in order"
        Assert-Equal (Get-FolderStepCopies $r).Count 2 "${tr}: the copies"
        $r = Invoke-FolderStep -Transport $tr -Rules $rules -IcaclsExit @{ '/remove:d' = 5 }
        Assert-Equal $r.Error (Get-FolderStepError $r 'not locked to Administrators and SYSTEM: the entry for S-1-5-18 could not be removed (icacls exit 5)') "${tr}: a removal failing: the error"
        Assert-True (-not ($r.Events -match '/setowner|/reset') -and (Get-FolderStepCopies $r).Count -eq 0 -and $r.Subs -eq '') "${tr}: a removal failing: went on: $($r.Events -join ' | '); $($r.Subs)"
        foreach ($c in @(@('/remove:d', 'Deny entry for S-1-5-18'), @('/setowner', 'owner S-1-5-18'), @('/inheritance:r', 'inheritance on'))) {
            $rs = if ($c[0] -eq '/inheritance:r') { @(@{ Sid = 'S-1-5-18'; Type = 'Deny' }) } else { $rules }
            $r = Invoke-FolderStep -Transport $tr -Owners @{ '' = 'S-1-5-18' } -Rules $rs -OnIcacls $late -IcaclsNoEffect $c[0]
            Assert-Equal $r.Error (Get-FolderStepError $r "not locked to Administrators and SYSTEM: the check after the lock found $($c[1])") "${tr}: icacls $($c[0]) changing nothing: the error"
            Assert-True (-not ($r.Events -match '/reset') -and (Get-FolderStepCopies $r).Count -eq 0) "${tr}: icacls $($c[0]) changing nothing: reset or copied: $($r.Events -join ' | ')"
        }
        # an entry for another account that the removal leaves on the folder: refused by the walk right after the lock
        $r = Invoke-FolderStep -Transport $tr -Rules $rules -OnIcacls $late -IcaclsNoEffect '/remove'
        Assert-Equal $r.Error (Get-FolderStepError $r ($script:Others + "$($r.Dir) (entry for $ra). $script:Advice")) "${tr}: icacls /remove changing nothing: the error"
        Assert-True (-not ($r.Events -match '/setowner|/reset') -and (Get-FolderStepCopies $r).Count -eq 0) "${tr}: icacls /remove changing nothing: given to Administrators, reset or copied: $($r.Events -join ' | ')"
    }
}
Invoke-TestCase 'staging folder (1.5.3), both transports: what appears between the first walk and the lock is refused by the walk right after the lock, before anything is given to Administrators, and is refused again by the next run' {
    foreach ($tr in $script:Transports) {
        # a folder already there, as an earlier run left it: KeytabBackup made by a user during the lock
        $old = { param($d, $o) foreach ($s in 'Logs', 'TrustedCerts', 'Java4shellPatch') { $null = New-Item -ItemType Directory -Path (Join-Path $d $s) -Force } }
        $plant = @{ '/inheritance:r' = { param($d, $o, $m) $p = Join-Path $d 'KeytabBackup'; $null = New-Item -ItemType Directory -Path $p; $m.Owner[$p] = 'S-1-5-21-1-2-3-1001' } }
        $r = Invoke-FolderStep -Transport $tr -Setup $old -OnIcacls $plant
        $k = Join-Path $r.Dir 'KeytabBackup'
        Assert-Equal $r.Error (Get-FolderStepError $r "items this run did not make appeared in it while it was being locked: $k. $script:Advice") "${tr}: KeytabBackup made during the lock: the error"
        Assert-Equal ((Get-FolderStepIcacls $r) -join ' | ') "icacls $($r.Dir) $script:LockCall" "${tr}: KeytabBackup made during the lock: given to Administrators or reset"
        Assert-Equal $r.OwnersAfter[$k] $script:User1 "${tr}: KeytabBackup made during the lock: its owner"
        Assert-Equal (Get-FolderStepCopies $r).Count 0 "${tr}: KeytabBackup made during the lock: copied anyway"
        # the next run, on the folder as that run left it
        $r = Invoke-FolderStep -Transport $tr -Setup { param($d, $o) foreach ($s in 'Logs', 'TrustedCerts', 'Java4shellPatch', 'KeytabBackup') { $null = New-Item -ItemType Directory -Path (Join-Path $d $s) -Force } } -Owners @{ 'KeytabBackup' = $script:User1 }
        Assert-Equal $r.Error (Get-FolderStepError $r ($script:Others + "$(Join-Path $r.Dir 'KeytabBackup') (owner $script:User1). $script:Advice")) "${tr}: the next run: the error"
        Assert-Equal ($r.Events -join ' | ') '' "${tr}: the next run: icacls run, or a copy made"
        # a certificate in TrustedCerts, and Logs in a folder this step made
        $r = Invoke-FolderStep -Transport $tr -Setup $old -OnIcacls @{ '/inheritance:r' = { param($d, $o, $m) $p = Join-Rel $d 'TrustedCerts/rogue.pem'; Set-Content -LiteralPath $p -Value 'x'; $m.Owner[$p] = 'S-1-5-21-1-2-3-1001' } }
        Assert-Equal $r.Error (Get-FolderStepError $r "items this run did not make appeared in it while it was being locked: $(Join-Rel $r.Dir 'TrustedCerts/rogue.pem'). $script:Advice") "${tr}: a certificate put in TrustedCerts during the lock: the error"
        Assert-True (-not ($r.Events -match '/setowner|/reset') -and (Get-FolderStepCopies $r).Count -eq 0) "${tr}: a certificate put in TrustedCerts during the lock: went on: $($r.Events -join ' | ')"
        $r = Invoke-FolderStep -Transport $tr -OnIcacls @{ '/inheritance:r' = { param($d, $o, $m) $p = Join-Path $d 'Logs'; $null = New-Item -ItemType Directory -Path $p; $m.Owner[$p] = 'S-1-5-21-1-2-3-1001' } }
        Assert-Equal $r.Error (Get-FolderStepError $r "items this run did not make appeared in it while it was being locked: $(Join-Path $r.Dir 'Logs'). $script:Advice") "${tr}: Logs made in a new folder during the lock: the error"
        Assert-Equal $r.Subs 'Logs' "${tr}: Logs made in a new folder during the lock: the other subfolders made"
        Assert-True (-not ($r.Events -match '/setowner|/reset')) "${tr}: Logs made in a new folder during the lock: went on: $($r.Events -join ' | ')"
        $r = Invoke-FolderStep -Transport $tr -AfterMake { param($d, $o) Set-Content -LiteralPath (Join-Path $d 'early.txt') -Value 'x' }
        Assert-Equal $r.Error (Get-FolderStepError $r "items this run did not make appeared in it while it was being locked: $(Join-Path $r.Dir 'early.txt'). $script:Advice") "${tr}: a file put in the new folder before the first walk: the error"
        Assert-Equal ((Get-FolderStepIcacls $r) -join ' | ') "icacls $($r.Dir) $script:LockCall" "${tr}: a file put in the new folder before the first walk: went on after the lock"
        # an entry put on an item already there, between the first walk and the lock
        $r = Invoke-FolderStep -Transport $tr -Setup $old -OnIcacls @{ '/inheritance:r' = { param($d, $o, $m) $m.Explicit[(Join-Path $d 'Logs')] = @{ Protected = $false; Rules = @(@{ Sid = 'S-1-5-21-1-2-3-1006'; Type = 'Allow' }) } } }
        Assert-Equal $r.Error (Get-FolderStepError $r ($script:Others + "$(Join-Path $r.Dir 'Logs') (entry for S-1-5-21-1-2-3-1006). $script:Advice")) "${tr}: an entry put on Logs during the lock: the error"
        Assert-True (-not ($r.Events -match '/setowner|/reset')) "${tr}: an entry put on Logs during the lock: went on: $($r.Events -join ' | ')"
    }
}
Invoke-TestCase 'staging folder (1.5.3), both transports: a folder swapped for a link during the step (at the first walk, at the lock or at the reset) is refused by the next walk, with nothing made in the link''s target and nothing copied' {
    foreach ($tr in $script:Transports) {
        # the folder renamed away and a link of its name made, pointing to a folder of the same user's
        $swap = { param($d, $o, $m) Rename-Item -LiteralPath $d -NewName 'moved-away'; $t = Join-Path $o 'T'; $null = New-Item -ItemType Directory -Path $t; New-TestLink $d $t }
        $there = { param($d, $o) $null = New-Item -ItemType Directory -Path $d -Force }
        # between the check of the folder itself and the first listing of what is in it
        $r = Invoke-FolderStep -Transport $tr -Setup $there -OnFirstWalk $swap
        Assert-Equal $r.Error (Get-FolderStepError $r $script:Swapped) "${tr}: swapped at the first walk: the error"
        Assert-Equal ((Get-FolderStepIcacls $r) -join ' | ') "icacls $($r.Dir) $script:LockCall" "${tr}: swapped at the first walk: given to Administrators or reset through the link"
        Assert-Equal $r.MadeOutside 'T' "${tr}: swapped at the first walk: made in the link's target"
        Assert-Equal (Get-FolderStepCopies $r).Count 0 "${tr}: swapped at the first walk: copied anyway"
        # during the lock
        $r = Invoke-FolderStep -Transport $tr -Setup $there -OnIcacls @{ '/inheritance:r' = $swap }
        Assert-Equal $r.Error (Get-FolderStepError $r $script:Swapped) "${tr}: swapped at the lock: the error"
        Assert-Equal ((Get-FolderStepIcacls $r) -join ' | ') "icacls $($r.Dir) $script:LockCall" "${tr}: swapped at the lock: given to Administrators or reset through the link"
        Assert-Equal $r.MadeOutside 'T' "${tr}: swapped at the lock: made in the link's target"
        Assert-Equal (Get-FolderStepCopies $r).Count 0 "${tr}: swapped at the lock: copied anyway"
        # during the reset (in C:\ProgramData no one else can, once the walk after the lock has passed; the last walk checks it too)
        $r = Invoke-FolderStep -Transport $tr -OnIcacls @{ '/reset' = $swap }
        Assert-Equal $r.Error (Get-FolderStepError $r $script:Swapped) "${tr}: swapped at the reset: the error"
        Assert-Equal (Get-FolderStepCopies $r).Count 0 "${tr}: swapped at the reset: copied anyway"
    }
}
Invoke-TestCase 'staging folder (1.5.3), both transports: after the reset, an item that was not there and that the step did not make, an item not owned by Administrators, or one with entries of its own, is refused' {
    foreach ($tr in $script:Transports) {
        $plant = @{ '/setowner' = { param($d, $o) Set-Content -LiteralPath (Join-Rel $d 'TrustedCerts/rogue.pem') -Value 'x' } }
        foreach ($there in $false, $true) {
            $setup = if ($there) { { param($d, $o) $null = New-Item -ItemType Directory -Path (Join-Path $d 'TrustedCerts') -Force; Set-Content -LiteralPath (Join-Rel $d 'TrustedCerts/a.pem') -Value 'x' } } else { $null }
            $r = Invoke-FolderStep -Transport $tr -Setup $setup -OnIcacls $plant
            Assert-Equal $r.Error (Get-FolderStepError $r "items this run did not make appeared in it while it was being locked: $(Join-Rel $r.Dir 'TrustedCerts/rogue.pem'). $script:Advice") "${tr}: a certificate put in TrustedCerts after the walk (folder already there: $there): the error"
            Assert-Equal (Get-FolderStepCopies $r).Count 0 "${tr}: a certificate put in TrustedCerts after the walk (folder already there: $there): copied anyway"
        }
        $old = { param($d, $o) $null = New-Item -ItemType Directory -Path (Join-Path $d 'Logs') -Force; Set-Content -LiteralPath (Join-Rel $d 'Logs/old.log') -Value 'x' }
        $r = Invoke-FolderStep -Transport $tr -Setup $old -OnIcacls @{ '/reset' = { param($d, $o, $m) $m.Owner[(Join-Rel $d 'Logs/old.log')] = 'S-1-5-21-1-2-3-1001' } }
        Assert-Equal $r.Error (Get-FolderStepError $r "not locked to Administrators and SYSTEM: the check after the reset found $(Join-Rel $r.Dir 'Logs/old.log') (owner $script:User1)") "${tr}: a file made again by another account after it was given to Administrators: the error"
        Assert-Equal (Get-FolderStepCopies $r).Count 0 "${tr}: a file made again: copied anyway"
        $entries = @{ 'Logs' = @{ Protected = $true; Rules = @(@{ Sid = 'S-1-5-32-544'; Type = 'Allow' }, @{ Sid = 'S-1-5-18'; Type = 'Allow' }) } }
        $r = Invoke-FolderStep -Transport $tr -Setup $old -Explicit $entries -IcaclsNoEffect '/reset'
        Assert-Equal $r.Error (Get-FolderStepError $r "not locked to Administrators and SYSTEM: the check after the reset found $(Join-Path $r.Dir 'Logs') (entries of its own)") "${tr}: a reset that changed nothing: the error"
        Assert-Equal (Get-FolderStepCopies $r).Count 0 "${tr}: a reset that changed nothing: copied anyway"
        $r = Invoke-FolderStep -Transport $tr -Setup $old -Explicit $entries
        Assert-Equal $r.Error '' "${tr}: entries of its own, removed by the reset: an error"
    }
}
Invoke-TestCase 'staging folder (1.5.3): SSH sends the helper''s Protect-StageFolder on standard input as one block with no blank line, and resets what scp copied, in the tool''s own folder only' {
    $r = Invoke-FolderStep -Transport SSH
    Assert-True ($r.Sent.StartsWith("& {`nfunction Protect-StageFolder {") -and $r.Sent.EndsWith("`n'STAGE_FOLDER: ' + (Protect-StageFolder -Path '$($r.Dir)' -RunAs '')`n}")) "the text sent: $($r.Sent.Substring(0, 60)) ... $($r.Sent.Substring($r.Sent.Length - 120))"
    Assert-True (-not ($r.Sent -split "`n" | Where-Object { -not $_.Trim() -or $_.Trim().StartsWith('#') })) 'a blank or comment line is sent'
    $tk = $null; $pe = $null; $null = [System.Management.Automation.Language.Parser]::ParseInput($r.Sent, [ref]$tk, [ref]$pe)
    Assert-Equal @($pe).Count 0 'the text sent does not parse'
    $fn = $hast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Protect-StageFolder' }, $true)
    $want = (@($fn.Extent.Text -split "`r?`n" | Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') }) -join "`n")
    Assert-True ($r.Sent.Contains($want)) 'the text sent is not the helper''s function'
    Assert-Equal @($r.Sent.ToCharArray() | Where-Object { [int]$_ -gt 127 }).Count 0 'non-ASCII characters sent'
    $r = Invoke-FolderStep -Transport SSH -RunAsSid 'S-1-5-21-1-2-3-1002'
    Assert-True ($r.Sent.Contains("-RunAs 'EXAMPLE\svc-access')")) 'the run-as account is not passed'
    # the copies are reset to the folder's lock once made; another name is left as it is
    $r = Invoke-FolderStep -Transport SSH
    Assert-Equal ($r.Events | Select-Object -Last 1) "icacls $($r.Dir)\* /reset /T /C /L /Q" 'the copies are not reset last'
    $r = Invoke-FolderStep -Transport SSH -Leaf 'OtherStage'
    Assert-True (-not ($r.Events -match '/reset')) "another name: reset: $($r.Events -join ' | ')"
    # a reset that fails stops the run, with icacls's exit code
    $RemoteStageDir = 'C:\ProgramData\AccessConnectorUpdate'
    function Invoke-SshPs { param($Conn, [string]$ScriptText) $script:ResetSent = $ScriptText; [pscustomobject]@{ ExitCode = 0; Lines = @('icacls exit 5'); Errors = @(); TimedOut = $false } }
    $e = $null; try { Reset-StagedCopy @{ Host = 'connector1.example.local' } } catch { $e = $_.Exception.Message }
    Assert-Equal $e "signed in to connector1.example.local over SSH, but could not reset what was copied to C:\ProgramData\AccessConnectorUpdate to the folder's lock: icacls exit 5" 'a failing reset of the copies'
    Assert-True ($script:ResetSent.Contains("& icacls.exe 'C:\ProgramData\AccessConnectorUpdate\*' /reset /T /C /L /Q")) "the reset sent: $script:ResetSent"
}
Invoke-TestCase 'staging folder (1.5.3): one function for every path; it is ASCII and uses nothing Windows PowerShell 5.1 lacks; the helper runs it before a run-as task or -Schedule writes anything' {
    $fn = $hast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Protect-StageFolder' }, $true)
    Assert-True ($null -ne $fn) 'Protect-StageFolder is not in the helper'
    $new = @($fn.FindAll({ param($n) $n.GetType().Name -in 'TernaryExpressionAst', 'PipelineChainAst' -or ($n -is [System.Management.Automation.Language.BinaryExpressionAst] -and "$($n.Operator)" -in 'QuestionQuestion', 'QuestionQuestionEquals') -or ($n -is [System.Management.Automation.Language.AssignmentStatementAst] -and "$($n.Operator)" -eq 'QuestionQuestionEquals') -or (($n -is [System.Management.Automation.Language.MemberExpressionAst] -or $n -is [System.Management.Automation.Language.IndexExpressionAst]) -and $n.NullConditional) }, $true))
    Assert-Equal $new.Count 0 'PowerShell 7-only constructs'
    Assert-Equal @($fn.Extent.Text.ToCharArray() | Where-Object { [int]$_ -gt 127 }).Count 0 'non-ASCII characters'
    Assert-Equal @($fn.FindAll({ param($n) $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -and $n.StringConstantType -eq 'DoubleQuotedHereString' -or ($n -is [System.Management.Automation.Language.StringConstantExpressionAst] -and "$($n.StringConstantType)" -like '*HereString') }, $true)).Count 0 'a here-string (its lines would be changed on the way)'
    # it calls nothing of the helper's own
    $own = @($hast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false) | ForEach-Object { $_.Name })
    $inner = @($fn.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
    $calls = @($fn.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -and $own -contains $_ -and $inner -notcontains $_ })
    Assert-Equal ($calls -join ',') '' 'functions of the helper it calls'
    # both folder steps run it before their first copy, and the old lock is gone from the orchestrator
    foreach ($s in @(@('Send-PayloadSsh', 'Copy-ScpTo'), @('Send-PayloadWinRM', 'Copy-Item'))) {
        $f = $oast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $s[0] }, $true)
        $c = @($f.Body.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))
        $g = @($c | Where-Object { $_.GetCommandName() -eq 'Get-StageFolderScript' } | Select-Object -First 1)
        $cp = @($c | Where-Object { $_.GetCommandName() -eq $s[1] } | Select-Object -First 1)
        Assert-True ($g.Count -and $cp.Count -and $g[0].Extent.StartOffset -lt $cp[0].Extent.StartOffset) "$($s[0]): Get-StageFolderScript is not called before $($s[1])"
    }
    Assert-True (-not $orchText.Contains("/inheritance:r /grant:r")) 'the orchestrator still has a lock of its own'
    # the helper: the run-as task and -Schedule lock with it, before the secrets file and the task, and -Schedule before the password
    $c = @($hast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))
    $locks = @($c | Where-Object { $_.GetCommandName() -eq 'Protect-StageFolder' })
    Assert-Equal $locks.Count 2 'the helper''s calls of Protect-StageFolder'
    Assert-True (-not @($c | Where-Object { $_.GetCommandName() -eq 'icacls.exe' -and $_.Extent.Text -match '\$here\b' }).Count) 'the helper still runs icacls on the folder itself'
    $first = { param([string]$Name, [string]$Like) @($c | Where-Object { $_.GetCommandName() -eq $Name -and $_.Extent.Text -like $Like } | Sort-Object { $_.Extent.StartOffset } | Select-Object -First 1) }
    $runAsLock = $locks[0]; $schedLock = $locks[1]
    Assert-True ($runAsLock.Extent.Text -like '*-RunAs $RunAsUser*' -and $schedLock.Extent.Text -like '*-RunAs $acct*') "the run-as accounts passed: $($runAsLock.Extent.Text) / $($schedLock.Extent.Text)"
    $rs = & $first 'Set-Content' '*$sfPath*'; $rg = & $first 'Register-ScheduledTask' '*'
    Assert-True ($rs.Count -and $rg.Count -and $runAsLock.Extent.StartOffset -lt $rs[0].Extent.StartOffset -and $runAsLock.Extent.StartOffset -lt $rg[0].Extent.StartOffset) 'the run-as task: not locked before secrets or the task'
    $sch = $hast.Find({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -eq '$Schedule' }, $true)
    Assert-True ($sch -and $schedLock.Extent.StartOffset -gt $sch.Extent.StartOffset -and $schedLock.Extent.EndOffset -lt $sch.Extent.EndOffset) '-Schedule: not locked in its block'
    $acctCheck = $sch.Extent.Text.IndexOf('$why = Get-ScheduleAccountProblem -Account $acct'); $pw = $sch.Extent.Text.IndexOf('Read-UiSecret'); $at = $schedLock.Extent.StartOffset - $sch.Extent.StartOffset
    Assert-True ($acctCheck -gt 0 -and $acctCheck -lt $at -and $at -lt $pw) '-Schedule: not locked after the account check and before the password'
    Assert-True ($helperText.Contains("if (`$step -eq 'lock') { `$what = `"Could not lock the staging folder `$here to Administrators and SYSTEM`" }") -and $helperText.Contains("if (`$step -eq 'lock') { `$done = ' Nothing was written and no task was registered.' }")) '-Schedule: the lock step has no message of its own'
    # a helper without the function is named, not run
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('acstage_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $tmp
    $keep = $script:Here; $keepText = $script:StageFolderText
    try {
        Set-Content -LiteralPath (Join-Path $tmp 'Invoke-ConnectorUpgradeLocal.ps1') -Value 'function Other { }'
        $script:Here = $tmp; $script:StageFolderText = $null; $e = $null
        try { $null = Get-StageFolderScript } catch { $e = $_.Exception.Message }
        Assert-Equal $e "Protect-StageFolder was not found in $(Join-Path $tmp 'Invoke-ConnectorUpgradeLocal.ps1'): use the two FleetDeploy scripts of one release together" 'a helper without the function'
    } finally { $script:Here = $keep; $script:StageFolderText = $keepText; Remove-Item -LiteralPath $tmp -Recurse -Force }
}
$script:StopTask = 'Stopping: the task could not be started on connector1.example.local with the domain admin account given, ' + $script:Untried1 + $script:RestNoContinue
$script:StopTaskP = 'Stopping: the task could not be started on connector1.example.local with the domain admin account given, ' + $script:Untried1 + $script:RestParallel
$script:StopTaskC = 'Stopping: the task could not be started on connector1.example.local with the domain admin account given, ' + $script:Untried1 + ' The other groups go on (-ContinueOtherTenants).'
Invoke-TestCase 'domain admin account with -Parallel over SSH: the first connector under it is waited for until its task has started; a refused one leaves the others alone, in a dry run too' {
    # the account typed per tenant: the first connector of each tenant is waited for
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true
    Assert-Equal $r.Tried $script:All4 'all started: connectors tried'
    Assert-Equal $r.Waited 'connector1.example.local,connector3.example.local' 'all started: connectors waited for'
    Assert-Equal $r.Status 'DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed' 'all started: statuses'
    Assert-Equal $r.Stops '' 'all started: a stop'
    # a wrong password: the task is not started on connector1, and nothing else is started
    foreach ($dry in $true, $false) {
        $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true -DryRun $dry -Task @{ 'connector1.example.local' = 'refused'; 'connector2.example.local' = 'refused' }
        Assert-Equal $r.Tried 'connector1.example.local' "refused (dry run $dry): connectors tried"
        Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' "refused (dry run $dry): statuses"
        Assert-Equal $r.Rows[0].Message $script:TaskRefusedText "refused (dry run $dry): the row"
        Assert-Equal $r.Rows[2].Message 'not attempted - an earlier connector failed' "refused (dry run $dry): a connector not started"
        Assert-Equal $r.Stops $script:StopTaskP "refused (dry run $dry): the stop is said once"
    }
    # -Parallel ignores -ContinueOtherTenants, as for a refused WinRM sign-in
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true -ContinueOtherTenants $true -Task @{ 'connector1.example.local' = 'refused' }
    Assert-Equal $r.Tried 'connector1.example.local' 'refused with -ContinueOtherTenants: connectors tried'
    # refused on the second connector of the first tenant: the first proved nothing about it only if it ended early
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true -Task @{ 'connector1.example.local' = 'ended'; 'connector2.example.local' = 'refused' }
    Assert-Equal $r.Tried 'connector1.example.local,connector2.example.local' 'ended, then refused: connectors tried'
    Assert-Equal $r.Waited 'connector1.example.local,connector2.example.local' 'ended, then refused: connectors waited for'
    Assert-Equal $r.Status 'DryRunFailed,Error,Skipped,Skipped' 'ended, then refused: statuses'
}
Invoke-TestCase 'masking and the run''s stops (2026-12-11): with a password registered whose pieces are one or two letters with white space between them (n, two spaces, t; s, two spaces, a), a refused WinRM sign-in still stops the run (also a real one with -Parallel), a run-as task that cannot be started still stops it, and the first connector under a domain admin account is still waited for until its task has started' {
    # Up to 1.5.6 the stops and the wait read the run's own messages after they were masked;
    # since 1.6.0 they read marks kept apart from them (the next cases). Made-up passwords. Were
    # the looser search run for these, 'n t' in 'sign in to' and 's a' in 'as a' would be masked
    # (and, up to 1.5.6, nothing would have stopped).
    $sp = ' '
    try {
        foreach ($pw in ('n' + $sp + $sp + 't'), ('t' + $sp + $sp + 't'), ('s' + $sp + $sp + 'a'), ('in' + "`t" + 'o')) {
            $l = ($pw -replace "`t", '\t')
            $script:SecretValues.Clear(); Register-Secret $pw
            $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' }
            Assert-Equal ($r.Status + ' | ' + $r.Stops) ('Error,Skipped,Skipped,Skipped | ' + $script:Stop1) "'$l', WinRM refused, dry run"
            Assert-True ($r.Rows[0].Message -like 'Could not sign in to connector1.example.local over WinRM as *') "'$l', WinRM refused: the row: $($r.Rows[0].Message)"
            $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -DryRun $false -Parallel $true
            Assert-Equal ($r.Tried + ' | ' + $r.Status) 'connector1.example.local | Error,Skipped,Skipped,Skipped' "'$l', WinRM refused, real, -Parallel"
            $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Task @{ 'connector1.example.local' = 'refused' }
            Assert-Equal ($r.Tried + ' | ' + $r.Stops) ('connector1.example.local | ' + $script:StopTask) "'$l', the task refused over SSH"
            $r = Invoke-RunLoop -LoopMode WinRM -RunAsKind shared -Parallel $true -Task @{ 'connector1.example.local' = 'refused' }
            Assert-Equal $r.Tried 'connector1.example.local' "'$l', the task refused over WinRM, -Parallel: connectors tried"
            $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true
            Assert-Equal ($r.Tried + ' | ' + $r.Waited + ' | ' + $r.Status) ($script:All4 + ' | connector1.example.local,connector3.example.local | DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed') "'$l', the wait for the task"
        }
    } finally { $script:SecretValues.Clear() }
}
Invoke-TestCase 'masking and the stops (1.6.0): with a password registered that is a word of the message (sign, Could, over, WinRM, in to, task, start), a refused WinRM sign-in still stops the run as designed: in a dry run and a real run, with -ContinueOtherTenants (only that tenant), with -Parallel (also when the second connector refuses), with -ParallelTenants (with and without -ContinueOtherTenants), each stop said once and the others Skipped as not attempted; the message masked in the row, on screen and in the error log' {
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acmask_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $w -Force
    try {
        foreach ($pw in $script:WordPasswords) {
            $script:SecretValues.Clear(); Register-Secret $pw
            $rx = & $script:PasswordRx $pw
            $row0 = Protect-Text $script:SignInRefusedText
            Assert-True ($row0 -cnotmatch $rx) "'$pw': Protect-Text left it in the message: $row0"
            foreach ($real in $false, $true) {
                $what = "'$pw', " + $(if ($real) { 'real run' } else { 'dry run' })
                $ok = $(if ($real) { 'Success' } else { 'DryRunPassed' })
                $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -DryRun (-not $real)
                Assert-Equal $r.Tried 'connector1.example.local' "${what}: connectors tried"
                Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' "${what}: statuses"
                Assert-Equal $r.Stops $script:Stop1 "${what}: the stop"
                Assert-Equal $r.Rows[0].Message $row0 "${what}: the row"
                foreach ($i in 1..3) { Assert-Equal $r.Rows[$i].Message $script:NotAttempted "${what}: row $i" }
                # -ContinueOtherTenants: only TENANT1 stops; TENANT2 goes on
                $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -DryRun (-not $real) -ContinueOtherTenants $true
                Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local,connector4.example.local' "${what}, -ContinueOtherTenants: connectors tried"
                Assert-Equal $r.Status "Error,Skipped,$ok,$ok" "${what}, -ContinueOtherTenants: statuses"
                Assert-Equal $r.Stops $script:Stop1C "${what}, -ContinueOtherTenants: the stop"
                Assert-Equal $r.Rows[1].Message $script:NotAttempted "${what}, -ContinueOtherTenants: the other TENANT1 connector"
                # -Parallel: the connectors not yet started are left alone
                $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -DryRun (-not $real) -Parallel $true
                Assert-Equal ($r.Tried + ' | ' + $r.Status + ' | ' + $r.Stops) ('connector1.example.local | Error,Skipped,Skipped,Skipped | ' + $script:Stop1P) "${what}, -Parallel"
                $r = Invoke-RunLoop -Fail @{ 'connector2.example.local' = 'refused' } -DryRun (-not $real) -Parallel $true
                Assert-Equal ($r.Tried + ' | ' + $r.Status) "connector1.example.local,connector2.example.local | $ok,Error,Skipped,Skipped" "${what}, -Parallel, the second refused"
                Assert-Equal $r.Stops ('Stopping: connector2.example.local refused the WinRM sign-in with the account given.' + $script:RestParallel) "${what}, -Parallel, the second refused: the stop"
                # -ParallelTenants: the first of TENANT1 and of TENANT2 together; the one not yet
                # started is left alone, and so is every later one (with -ContinueOtherTenants, only TENANT1's)
                $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -DryRun (-not $real) -ParallelTenants $true
                Assert-Equal ($r.Tried + ' | ' + $r.Status + ' | ' + $r.Stops) ('connector1.example.local | Error,Skipped,Skipped,Skipped | ' + $script:Stop1) "${what}, -ParallelTenants"
                Assert-Equal $r.Rows[0].Message $row0 "${what}, -ParallelTenants: the row"
                foreach ($i in 1..3) { Assert-Equal $r.Rows[$i].Message $script:NotAttempted "${what}, -ParallelTenants: row $i" }
                $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -DryRun (-not $real) -ParallelTenants $true -ContinueOtherTenants $true
                Assert-Equal ($r.Tried + ' | ' + $r.Status) "connector1.example.local,connector3.example.local,connector4.example.local | Error,$ok,Skipped,$ok" "${what}, -ParallelTenants -ContinueOtherTenants"
                Assert-Equal $r.Stops $script:Stop1C "${what}, -ParallelTenants -ContinueOtherTenants: the stop"
                Assert-Equal $r.Rows[2].Message $script:NotAttempted "${what}, -ParallelTenants -ContinueOtherTenants: the other TENANT1 connector"
            }
            # with -ErrorLog: the failure's entry and its line on screen (the orchestrator's own
            # Write-ErrorEntry) are masked, and the stop is as without the log
            $f = Join-Path $w ('errors-' + [guid]::NewGuid().ToString('N') + '.log')
            $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -ErrorLog $f
            Assert-Equal ($r.Status + ' | ' + $r.Stops) ('Error,Skipped,Skipped,Skipped | ' + $script:Stop1) "'$pw', -ErrorLog: as without it"
            $log = Get-Content -Raw -LiteralPath $f
            Assert-True ($log -cnotmatch $rx) "'$pw': the error log holds the password: $log"
            Assert-True ($log.Contains("[upgrade] connector1.example.local: $row0")) "'$pw': the row's entry is not in the error log: $log"
            Assert-True (@($r.Said) -ccontains "connector1.example.local: $row0") "'$pw': the line on screen: $(@($r.Said) -join ' | ')"
            # Say masks the stop on the screen as it masks every line
            Assert-True ((Protect-Text $r.Stops) -cnotmatch $rx) "'$pw': the stop on the screen holds the password"
        }
    } finally { $script:SecretValues.Clear(); Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'masking and the stops (1.6.0): with a password registered that is a word of the message (sign, Could, over, WinRM, in to, task, start), a run-as task that cannot be started still stops the run as designed: over SSH one at a time, with -Parallel and with -ParallelTenants, over WinRM one at a time and with -Parallel, in a dry run and a real run, -ContinueOtherTenants stopping only that tenant; the stop said once, the others Skipped as not attempted, the message masked in the row, on screen and in the error log' {
    $runs = @(
        @{ Label = 'SSH, one at a time'; Args = @{ LoopMode = 'SSH'; RunAsKind = 'tenant' }; Stop = $script:StopTask },
        @{ Label = 'SSH, -Parallel'; Args = @{ LoopMode = 'SSH'; RunAsKind = 'tenant'; Parallel = $true }; Stop = $script:StopTaskP },
        @{ Label = 'SSH, -RunAsCredential, -ParallelTenants'; Args = @{ LoopMode = 'SSH'; RunAsKind = 'shared'; ParallelTenants = $true }; Stop = $script:StopTask },
        @{ Label = 'WinRM, -RunAsCredential, one at a time'; Args = @{ LoopMode = 'WinRM'; RunAsKind = 'shared' }; Stop = $script:StopTask },
        @{ Label = 'WinRM, -RunAsCredential, -Parallel'; Args = @{ LoopMode = 'WinRM'; RunAsKind = 'shared'; Parallel = $true }; Stop = $script:StopTaskP })
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acmask_' + [guid]::NewGuid().ToString('N')); $null = New-Item -ItemType Directory -Path $w -Force
    try {
        foreach ($pw in $script:WordPasswords) {
            $script:SecretValues.Clear(); Register-Secret $pw
            $rx = & $script:PasswordRx $pw
            $row0 = Protect-Text $script:TaskRefusedText
            Assert-True ($row0 -cnotmatch $rx) "'$pw': Protect-Text left it in the message: $row0"
            foreach ($real in $false, $true) {
                $what = "'$pw', " + $(if ($real) { 'real run' } else { 'dry run' })
                $ok = $(if ($real) { 'Success' } else { 'DryRunPassed' })
                foreach ($run in $runs) {
                    $a = $run.Args
                    $r = Invoke-RunLoop @a -DryRun (-not $real) -Task @{ 'connector1.example.local' = 'refused' }
                    $l = "${what}, $($run.Label)"
                    Assert-Equal $r.Tried 'connector1.example.local' "${l}: connectors tried"
                    Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' "${l}: statuses"
                    Assert-Equal $r.Stops $run.Stop "${l}: the stop"
                    Assert-Equal $r.Rows[0].Message $row0 "${l}: the row"
                    foreach ($i in 1..3) { Assert-Equal $r.Rows[$i].Message $script:NotAttempted "${l}: row $i" }
                }
                # -ContinueOtherTenants, one at a time: only TENANT1 stops
                $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -DryRun (-not $real) -ContinueOtherTenants $true -Task @{ 'connector1.example.local' = 'refused' }
                Assert-Equal ($r.Tried + ' | ' + $r.Status + ' | ' + $r.Stops) ("connector1.example.local,connector3.example.local,connector4.example.local | Error,Skipped,$ok,$ok | " + $script:StopTaskC) "${what}, -ContinueOtherTenants"
                # -ParallelTenants -ContinueOtherTenants: the first of TENANT2 refused; TENANT1 goes on
                $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -ParallelTenants $true -ContinueOtherTenants $true -DryRun (-not $real) -Task @{ 'connector3.example.local' = 'refused' }
                Assert-Equal ($r.Tried + ' | ' + $r.Status) "connector1.example.local,connector3.example.local,connector2.example.local | $ok,Error,$ok,Skipped" "${what}, -ParallelTenants -ContinueOtherTenants"
                Assert-Equal $r.Stops 'Stopping: the task could not be started on connector3.example.local with the domain admin account given, so the account is not tried on the other TENANT2 connector not yet started. The other groups go on (-ContinueOtherTenants).' "${what}, -ParallelTenants -ContinueOtherTenants: the stop"
            }
            # with -ErrorLog, in each of the runs above: the failure's entry and its line on screen
            # (the orchestrator's own Write-ErrorEntry, '<host>: Error - <message>') are masked, and
            # the stop is as without the log
            foreach ($run in $runs) {
                $a = $run.Args
                $f = Join-Path $w ('errors-' + [guid]::NewGuid().ToString('N') + '.log')
                $r = Invoke-RunLoop @a -Task @{ 'connector1.example.local' = 'refused' } -ErrorLog $f
                $l = "'$pw', $($run.Label), -ErrorLog"
                Assert-Equal ($r.Tried + ' | ' + $r.Status + ' | ' + $r.Stops) ('connector1.example.local | Error,Skipped,Skipped,Skipped | ' + $run.Stop) "${l}: as without it"
                $log = Get-Content -Raw -LiteralPath $f
                Assert-True ($log -cnotmatch $rx) "${l}: the error log holds the password: $log"
                Assert-True ($log.Contains("[upgrade] connector1.example.local: Error - $row0")) "${l}: the row's entry is not in the error log: $log"
                Assert-True (@($r.Said) -ccontains "connector1.example.local: Error - $row0") "${l}: the line on screen: $(@($r.Said) -join ' | ')"
                Assert-True (@($r.Said | Where-Object { (Protect-Text $_) -cmatch $rx }).Count -eq 0) "${l}: a line on the screen holds the password"
            }
        }
    } finally { $script:SecretValues.Clear(); Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'masking and the wait (1.6.0): with a password registered that is a word of the helper''s message (task, work, this, server, running, under, scheduled task), the first connector under a domain admin account is still waited for only until its task has started (RUNAS_TASK_STARTED), and the others start then, as designed; the message is still shown, masked, and the line for the orchestrator is not' {
    $c = { param([string]$List) ($List -split ',' | ForEach-Object { $_ -replace '\.example\.local$', '' }) -join ',' }
    try {
        foreach ($pw in 'task', 'work', 'this', 'server', 'running', 'under', 'scheduled task') {
            $script:SecretValues.Clear(); Register-Secret $pw
            $rx = & $script:PasswordRx $pw
            $said = '[10:00:02] [INFO ] ' + (Protect-Text $script:TaskStartedText)
            Assert-True (-not $said.Contains('The work is running on this server as a scheduled task under ')) "'$pw' does not hide the helper's message, so this case tests nothing"
            $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true
            Assert-Equal ($r.Tried + ' | ' + $r.Waited + ' | ' + $r.Status + ' | ' + $r.Stops) ($script:All4 + ' | connector1.example.local,connector3.example.local | DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed | ') "'$pw', SSH, -Parallel"
            Assert-Equal (& $c $r.Events) 'start:connector1,task:connector1,start:connector2,start:connector3,task:connector3,start:connector4' "'$pw', SSH, -Parallel: the order"
            Assert-True (@($r.Shown) -cnotcontains 'RUNAS_TASK_STARTED') "'$pw': the line for the orchestrator is shown"
            Assert-Equal @($r.Shown | Where-Object { $_ -ceq $said }).Count 4 "'$pw': the helper's message, masked, once for each connector"
            Assert-True (@($r.Shown | Where-Object { $_ -cmatch $rx }).Count -eq 0) "'$pw': a line shown holds the password"
            $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -ParallelTenants $true
            Assert-Equal ($r.Tried + ' | ' + $r.Waited) 'connector1.example.local,connector3.example.local,connector2.example.local,connector4.example.local | connector1.example.local,connector3.example.local' "'$pw', SSH, -ParallelTenants"
            Assert-Equal (& $c $r.Events) 'start:connector1,task:connector1,start:connector3,task:connector3,start:connector2,start:connector4' "'$pw', SSH, -ParallelTenants: the order"
            $r = Invoke-RunLoop -LoopMode WinRM -RunAsKind shared -Parallel $true
            Assert-Equal ($r.Tried + ' | ' + $r.Waited + ' | ' + $r.Status) ($script:All4 + ' | connector1.example.local | DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed') "'$pw', WinRM, -RunAsCredential, -Parallel"
        }
        # a helper before 1.6.0 (no RUNAS_TASK_STARTED): its message, when it is not masked, still counts
        $script:SecretValues.Clear()
        $old = @{ 'connector1.example.local' = 'started-old'; 'connector2.example.local' = 'started-old'; 'connector3.example.local' = 'started-old'; 'connector4.example.local' = 'started-old' }
        $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true -Task $old
        Assert-Equal ($r.Waited + ' | ' + (& $c $r.Events)) 'connector1.example.local,connector3.example.local | start:connector1,task:connector1,start:connector2,start:connector3,task:connector3,start:connector4' 'a helper before 1.6.0'
    } finally { $script:SecretValues.Clear() }
}
Invoke-TestCase 'Test-TaskNotStarted and Test-TaskStartFailed (1.6.0): the helper''s field TaskNotStarted decides, its value whether Windows refused the account, its being there whether the task was not started at all (what stops a real run, as up to 1.5.6); a result without it, from a helper before 1.6.0, is judged by its message' {
    # the task not started at all: the field there, true or false, whatever its message says
    Assert-True (Test-TaskStartFailed ([pscustomobject]@{ Status = 'Error'; Message = '********'; TaskNotStarted = $true })) 'started: the field true'
    Assert-True (Test-TaskStartFailed ('{"Status":"Error","Message":"Could not ******** the ******** as EXAMPLE\\admin: x","TaskNotStarted":false}' | ConvertFrom-Json)) 'started: the field false, read back from the result line'
    Assert-True (Test-TaskStartFailed ([pscustomobject]@{ Status = 'Error'; Message = '********'; TaskNotStarted = 'false' })) 'started: the field as the text false'
    # without the field, Test-TaskNotStarted alone decides (from the message), so this says no
    Assert-True (-not (Test-TaskStartFailed ([pscustomobject]@{ Status = 'Error'; Message = $script:TaskBusyText }))) 'started: no field (a helper before 1.6.0)'
    Assert-True (-not (Test-TaskStartFailed ([pscustomobject]@{ Status = 'Blocked'; Message = $script:OwnCauseText }))) 'started: another result'
    Assert-True (-not (Test-TaskStartFailed $null)) 'started: no result'
    Assert-True (Test-TaskNotStarted ([pscustomobject]@{ Status = 'Error'; Message = $script:TaskBusyText })) 'a task not started, no field: the message, as before 1.6.0'
    Assert-True (Test-TaskNotStarted ([pscustomobject]@{ Status = 'Error'; Message = '********'; TaskNotStarted = $true })) 'the field, the message masked whole'
    Assert-True (Test-TaskNotStarted ('{"Status":"Error","Message":"Could not ******** the ******** as EXAMPLE\\admin: x","TaskNotStarted":true}' | ConvertFrom-Json)) 'the field, read back from the result line'
    Assert-True (-not (Test-TaskNotStarted ([pscustomobject]@{ Status = 'Error'; Message = $script:TaskRefusedText; TaskNotStarted = $false }))) 'the field false: the message does not count'
    Assert-True (-not (Test-TaskNotStarted ([pscustomobject]@{ Status = 'Error'; Message = $script:TaskRefusedText; TaskNotStarted = 'false' }))) 'the field as the text false'
    Assert-True (Test-TaskNotStarted ([pscustomobject]@{ Status = 'Error'; Message = $script:TaskRefusedText })) 'no field: the message (a helper before 1.6.0)'
    Assert-True (-not (Test-TaskNotStarted ([pscustomobject]@{ Status = 'Unhealthy'; Message = 'only 2 of 3 services running' }))) 'another result'
    Assert-True (-not (Test-TaskNotStarted ([pscustomobject]@{ Status = 'Error'; Message = 'the task as EXAMPLE\admin ended without a result; see C:\x.log on this server' }))) 'a task that started and ended without a result'
    Assert-True (-not (Test-TaskNotStarted $null)) 'no result'
    # a helper before 1.6.0, its message masked: still not stopped on, as before 1.6.0 (the field is what fixes it)
    Assert-True (-not (Test-TaskNotStarted ([pscustomobject]@{ Status = 'Error'; Message = 'Could not ******** the task as EXAMPLE\admin: x' }))) 'no field, the message masked'
    # in the start loop: a helper before 1.6.0 still stops the run by its message
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Task @{ 'connector1.example.local' = 'refused-old' }
    Assert-Equal ($r.Tried + ' | ' + $r.Status + ' | ' + $r.Stops) ('connector1.example.local | Error,Skipped,Skipped,Skipped | ' + $script:StopTask) 'a helper before 1.6.0, over SSH'
    $r = Invoke-RunLoop -LoopMode WinRM -RunAsKind shared -Parallel $true -Task @{ 'connector1.example.local' = 'refused-old' }
    Assert-Equal ($r.Tried + ' | ' + $r.Status + ' | ' + $r.Stops) ('connector1.example.local | Error,Skipped,Skipped,Skipped | ' + $script:StopTaskP) 'a helper before 1.6.0, over WinRM, -Parallel'
}
Invoke-TestCase 'stop line (1.6.0): Get-StopLine says only what is true: nothing when no connector is left untried; why (the account or password itself, by kind, or a real run''s own failure with its status); how many of its own group and of the other groups are left, one or several; -Parallel or -ContinueOtherTenants as the reason the rest of the run stops; the other groups going on' {
    $c = 'connector1.example.local'
    $p = @{ Connector = $c; Tenant = 'TENANT1'; Status = 'Error' }
    # nothing left untried: no line, for every kind, with or without groups going on
    foreach ($k in 'winrm', 'task', 'svc', 'svcunknown', '') {
        foreach ($dry in $true, $false) { Assert-Equal (Get-StopLine @p -Kind $k -LeftTenant 0 -LeftOther 0 -OthersGoOn 3 -Parallel $false -DryRun $dry) '' "kind '$k', dry $dry, nothing left: a line" }
    }
    $causes = [ordered]@{
        winrm      = "Stopping: $c refused the WinRM sign-in with the account given, so the account is not tried on "
        task       = "Stopping: the task could not be started on $c with the domain admin account given, so the account is not tried on "
        svc        = "Stopping: the domain refused the service account's sign-in on $c, so the service account is not tried on "
        svcunknown = "Stopping: the pre-flight on $c failed without saying whether the domain refused the service account, so the service account is not tried on " }
    foreach ($k in $causes.Keys) {
        Assert-Equal (Get-StopLine @p -Kind $k -LeftTenant 1 -LeftOther 0 -OthersGoOn 0 -Parallel $false -DryRun $true) ($causes[$k] + 'the other TENANT1 connector not yet started.') "$k, one of its group left"
        Assert-Equal (Get-StopLine @p -Kind $k -LeftTenant 3 -LeftOther 0 -OthersGoOn 0 -Parallel $false -DryRun $false) ($causes[$k] + 'the other 3 TENANT1 connectors not yet started.') "$k, three of its group left"
        Assert-Equal (Get-StopLine @p -Kind $k -LeftTenant 1 -LeftOther 2 -OthersGoOn 0 -Parallel $false -DryRun $false) ($causes[$k] + 'the other TENANT1 connector not yet started. Without -ContinueOtherTenants that stops the rest of the run: the 2 connectors not yet started in the other groups are not tried.') "$k, others stopped"
        Assert-Equal (Get-StopLine @p -Kind $k -LeftTenant 1 -LeftOther 1 -OthersGoOn 0 -Parallel $true -DryRun $true) ($causes[$k] + 'the other TENANT1 connector not yet started. With -Parallel that stops the rest of the run: the connector not yet started in another group is not tried.') "$k, -Parallel, one of another group"
        # its own group done (its last connector), the other groups stopped: the cause, then the rest
        $head = $causes[$k].Substring(0, $causes[$k].IndexOf(', so the '))
        Assert-Equal (Get-StopLine @p -Kind $k -LeftTenant 0 -LeftOther 2 -OthersGoOn 0 -Parallel $false -DryRun $false) ($head + '. Without -ContinueOtherTenants that stops the rest of the run: the 2 connectors not yet started in the other groups are not tried.') "$k, the last of its group, others stopped"
    }
    # the other groups go on: -ContinueOtherTenants, or in a dry run the service account's own group only
    Assert-Equal (Get-StopLine @p -Kind 'winrm' -LeftTenant 1 -LeftOther 0 -OthersGoOn 2 -Parallel $false -DryRun $true) ($causes.winrm + 'the other TENANT1 connector not yet started. The other groups go on (-ContinueOtherTenants).') 'winrm, -ContinueOtherTenants'
    Assert-Equal (Get-StopLine @p -Kind 'task' -LeftTenant 2 -LeftOther 0 -OthersGoOn 1 -Parallel $false -DryRun $false) ($causes.task + 'the other 2 TENANT1 connectors not yet started. The other groups go on (-ContinueOtherTenants).') 'task, -ContinueOtherTenants'
    Assert-Equal (Get-StopLine @p -Kind 'svc' -LeftTenant 2 -LeftOther 0 -OthersGoOn 3 -Parallel $false -DryRun $true) ($causes.svc + 'the other 2 TENANT1 connectors not yet started. The other groups go on.') 'svc, dry run: its own group only'
    Assert-Equal (Get-StopLine @p -Kind 'svcunknown' -LeftTenant 1 -LeftOther 0 -OthersGoOn 3 -Parallel $false -DryRun $true) ($causes.svcunknown + 'the other TENANT1 connector not yet started. The other groups go on.') 'svcunknown, dry run: its own group only'
    Assert-Equal (Get-StopLine @p -Kind 'svc' -LeftTenant 2 -LeftOther 0 -OthersGoOn 3 -Parallel $false -DryRun $false) ($causes.svc + 'the other 2 TENANT1 connectors not yet started. The other groups go on (-ContinueOtherTenants).') 'svc, real run, -ContinueOtherTenants'
    # a real run's own failure: its status, the rule, and the connectors left untouched
    $own = "Stopping: $c did not succeed (Unhealthy), and a real run stops at the first connector that does not"
    $q = @{ Connector = $c; Tenant = 'TENANT1'; Status = 'Unhealthy'; Kind = ''; DryRun = $false }
    Assert-Equal (Get-StopLine @q -LeftTenant 1 -LeftOther 0 -OthersGoOn 0 -Parallel $false) ($own + ': the other TENANT1 connector not yet started is left untouched.') 'own, one left'
    Assert-Equal (Get-StopLine @q -LeftTenant 2 -LeftOther 3 -OthersGoOn 0 -Parallel $false) ($own + ': the other 2 TENANT1 connectors not yet started are left untouched. Without -ContinueOtherTenants that stops the rest of the run: the 3 connectors not yet started in the other groups are left untouched.') 'own, others stopped'
    Assert-Equal (Get-StopLine @q -LeftTenant 0 -LeftOther 1 -OthersGoOn 0 -Parallel $false) ($own + '. Without -ContinueOtherTenants that stops the rest of the run: the connector not yet started in another group is left untouched.') 'own, the last of its group'
    Assert-Equal (Get-StopLine @q -LeftTenant 1 -LeftOther 0 -OthersGoOn 2 -Parallel $false) ($own + ': the other TENANT1 connector not yet started is left untouched. The other groups go on (-ContinueOtherTenants).') 'own, -ContinueOtherTenants'
    Assert-Equal (Get-StopLine -Connector $c -Tenant 'TENANT1' -Status 'Blocked' -Kind '' -LeftTenant 1 -LeftOther 0 -OthersGoOn 0 -Parallel $false -DryRun $false) "Stopping: $c did not succeed (Blocked), and a real run stops at the first connector that does not: the other TENANT1 connector not yet started is left untouched." 'own, the status named'
    # no line says 'did not finish healthy' or 'not tried on the other connectors' any more
    foreach ($k in 'winrm', 'task', 'svc', 'svcunknown', '') { foreach ($lt in 0, 1, 2) { foreach ($lo in 0, 1, 2) { foreach ($par in $true, $false) {
        $l = Get-StopLine @p -Kind $k -LeftTenant $lt -LeftOther $lo -OthersGoOn 1 -Parallel $par -DryRun ($k -ne '')
        Assert-True ($l -notmatch 'finish healthy|tried on the other connectors|left untouched\.\s*Connectors') "an old wording: $l"
        if ($lt -eq 0) { Assert-True ($l -notmatch 'TENANT1 connector') "a group connector left where none is: $l" }
        if ($lo -eq 0) { Assert-True ($l -notmatch 'in the other groups|in another group') "another group's connectors where none is left: $l" } } } } }
}
Invoke-TestCase 'stop line (1.6.0): a group Name with braces (a fleet file written by hand may hold one) is said as it is, never read as a format string, in every line and count; where another group has stopped too, the groups that have not stopped are said to go on' {
    foreach ($tn in 'EU{west}', 'T{0}', '{1}', 'a{0}{1}b', 'x}{') {
        foreach ($k in 'winrm', 'task', 'svc', 'svcunknown', '') {
            foreach ($lt in 1, 2, 3) {
                $l = Get-StopLine -Connector 'connector1.example.local' -Tenant $tn -Kind $k -Status 'Blocked' -LeftTenant $lt -LeftOther 2 -OthersGoOn 0 -Parallel $false -DryRun ($k -ne '')
                $want = $(if ($lt -eq 1) { "the other $tn connector not yet started" } else { "the other $lt $tn connectors not yet started" })
                Assert-True ($l.Contains($want) -and $l.EndsWith('the 2 connectors not yet started in the other groups are ' + $(if ($k) { 'not tried.' } else { 'left untouched.' }))) "'$tn', kind '$k', $lt left: $l"
            }
        }
        Assert-Equal (Get-GoOnLine -Connector 'connector1.example.local' -Tenant $tn -Left 2) "The dry run failed on connector1.example.local, but no account was refused there, so it goes on: the other 2 $tn connectors not yet started are still tried." "'$tn': the go-on line"
        Assert-Equal (Get-GoOnLine -Connector 'connector1.example.local' -Tenant $tn -Left 1) "The dry run failed on connector1.example.local, but no account was refused there, so it goes on: the other $tn connector not yet started is still tried." "'$tn': the go-on line, one left"
    }
    $p = @{ Connector = 'connector1.example.local'; Tenant = 'TENANT1'; Status = 'Blocked'; LeftTenant = 1; LeftOther = 0; OthersGoOn = 2; Parallel = $false }
    Assert-Equal (Get-StopLine @p -Kind '' -DryRun $false -OthersStopped $true) 'Stopping: connector1.example.local did not succeed (Blocked), and a real run stops at the first connector that does not: the other TENANT1 connector not yet started is left untouched. The groups that have not stopped go on (-ContinueOtherTenants).' 'another group stopped too, a real run'
    Assert-Equal (Get-StopLine @p -Kind 'svc' -DryRun $true -OthersStopped $true) "Stopping: the domain refused the service account's sign-in on connector1.example.local, so the service account is not tried on the other TENANT1 connector not yet started. The groups that have not stopped go on." 'another group stopped too, the service account in a dry run'
    Assert-Equal (Get-StopLine @p -Kind 'winrm' -DryRun $true -OthersStopped $false) 'Stopping: connector1.example.local refused the WinRM sign-in with the account given, so the account is not tried on the other TENANT1 connector not yet started. The other groups go on (-ContinueOtherTenants).' 'no other group stopped'
    # where the stop covers the rest of the run, or no other group goes on, that says nothing
    Assert-Equal (Get-StopLine @p -Kind '' -DryRun $false -OthersStopped $true -OthersGoOn 0) 'Stopping: connector1.example.local did not succeed (Blocked), and a real run stops at the first connector that does not: the other TENANT1 connector not yet started is left untouched.' 'another group stopped, none goes on'
    # the format operator is used nowhere in it
    $fn = [string]$defs['Get-StopLine']; $t9 = $null; $e9 = $null
    Assert-True (-not @([System.Management.Automation.Language.Parser]::ParseInput($fn, [ref]$t9, [ref]$e9).FindAll({ param($n) $n -is [System.Management.Automation.Language.BinaryExpressionAst] -and "$($n.Operator)" -eq 'Format' }, $true)).Count) 'Get-StopLine uses -f'
}
Invoke-TestCase 'dry run goes on (1.6.0): Get-GoOnLine names the group and how many of it are still tried, one or several, and says nothing when none is left; Get-AccountStopKind takes the kind from the result''s own fields only' {
    Assert-Equal (Get-GoOnLine -Connector 'connector1.example.local' -Tenant 'TENANT1' -Left 1) 'The dry run failed on connector1.example.local, but no account was refused there, so it goes on: the other TENANT1 connector not yet started is still tried.' 'one left'
    Assert-Equal (Get-GoOnLine -Connector 'connector1.example.local' -Tenant 'TENANT1' -Left 2) 'The dry run failed on connector1.example.local, but no account was refused there, so it goes on: the other 2 TENANT1 connectors not yet started are still tried.' 'two left'
    Assert-Equal (Get-GoOnLine -Connector 'connector1.example.local' -Tenant 'TENANT1' -Left 0) '' 'none left'
    Assert-Equal (Get-AccountStopKind ([pscustomobject]@{ Status = 'Error'; Message = 'x'; TaskNotStarted = $true })) 'task' 'TaskNotStarted'
    Assert-Equal (Get-AccountStopKind ([pscustomobject]@{ Status = 'DryRunFailed'; Message = 'x'; ServiceAccountRejected = $true })) 'svc' 'ServiceAccountRejected'
    Assert-Equal (Get-AccountStopKind ([pscustomobject]@{ Status = 'DryRunFailed'; Message = 'x'; ServiceAccountUnknown = $true })) 'svcunknown' 'ServiceAccountUnknown'
    Assert-Equal (Get-AccountStopKind ([pscustomobject]@{ Status = 'DryRunFailed'; Message = 'x'; ServiceAccountRejected = $false; ServiceAccountUnknown = $false })) '' 'both false'
    # the message is never read for the service account: its words, unmasked or masked, decide nothing
    Assert-Equal (Get-AccountStopKind ([pscustomobject]@{ Status = 'DryRunFailed'; Message = $script:SvcRejectedText })) '' 'the words of the message alone'
    Assert-Equal (Get-AccountStopKind ([pscustomobject]@{ Status = 'DryRunFailed'; Message = 'pre-flight exit 1' })) '' 'a pre-flight failure without a mark'
    Assert-Equal (Get-AccountStopKind $null) '' 'no result'
    # read back from the helper's line as Write-Result writes it, a password that is a word of the message registered
    try {
        foreach ($pw in 'domain', 'refused', 'service', 'account', 'true', 'ServiceAccountRejected') {
            $script:SecretValues.Clear(); Register-Secret $pw
            $line = [string](Write-Result -Result ([pscustomobject]@{ Status = 'DryRunFailed'; Message = (Protect-Text $script:SvcRejectedText); ServiceAccountRejected = $true }) -LogDir $null 6>&1)
            Assert-Equal (Get-AccountStopKind ($line.Substring(12) | ConvertFrom-Json)) 'svc' "'$pw': the field read back: $line"
        }
    } finally { $script:SecretValues.Clear() }
}
Invoke-TestCase 'stop lines in the real start loop (1.6.0): no line where no connector is left untried (one connector selected, the last connector, -Parallel with every connector started); the last of a group names only the other groups; each said once' {
    foreach ($mode in 'WinRM', 'SSH') {
        $acct = $(if ($mode -eq 'SSH') { 'tenant' } else { '' })
        # one connector selected: a refused account and a real run's own failure stop nothing, and say nothing
        $r = Invoke-RunLoop -LoopMode $mode -RunAsKind 'tenant' -Only @('connector1.example.local') -Task @{ 'connector1.example.local' = 'refused' }
        Assert-Equal "$($r.Tried) | $($r.Status) | $($r.Stops)" 'connector1.example.local | Error | ' "${mode}, one connector, the task refused"
        $r = Invoke-RunLoop -LoopMode $mode -RunAsKind $acct -Only @('connector1.example.local') -Task @{ 'connector1.example.local' = 'svcrejected' }
        Assert-Equal "$($r.Tried) | $($r.Status) | $($r.Stops)" 'connector1.example.local | DryRunFailed | ' "${mode}, one connector, the service account refused"
        $r = Invoke-RunLoop -LoopMode $mode -RunAsKind $acct -Only @('connector1.example.local') -Task @{ 'connector1.example.local' = 'dryfail' } -DryRun $false
        Assert-Equal "$($r.Tried) | $($r.Status) | $($r.Stops)" 'connector1.example.local | Blocked | ' "${mode}, one connector, a real run's own failure"
        $r = Invoke-RunLoop -LoopMode $mode -RunAsKind $acct -Only @('connector1.example.local') -Task @{ 'connector1.example.local' = 'dryfail' }
        Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local | DryRunFailed' "${mode}, one connector, a dry run's own failure"
        Assert-Equal @($r.Said | Where-Object { $_ -like 'The dry run failed on *' }).Count 0 "${mode}, one connector: a dry run said to go on with no connector left"
        # the last connector of the run: nothing left
        $r = Invoke-RunLoop -LoopMode $mode -RunAsKind 'tenant' -Task @{ 'connector4.example.local' = 'refused' }
        Assert-Equal "$($r.Tried) | $($r.Stops)" "$($script:All4) | " "${mode}, the last connector, the task refused"
        $r = Invoke-RunLoop -LoopMode $mode -RunAsKind $acct -Task @{ 'connector4.example.local' = 'dryfail' } -DryRun $false
        Assert-Equal "$($r.Tried) | $($r.Stops)" "$($script:All4) | " "${mode}, the last connector, a real run's own failure"
        # the last of its group: only the other groups are named
        $r = Invoke-RunLoop -LoopMode $mode -RunAsKind 'tenant' -Task @{ 'connector2.example.local' = 'refused' }
        Assert-Equal $r.Stops ('Stopping: the task could not be started on connector2.example.local with the domain admin account given.' + $script:RestNoContinue) "${mode}, the last of TENANT1, the task refused"
        $r = Invoke-RunLoop -LoopMode $mode -RunAsKind 'tenant' -Task @{ 'connector2.example.local' = 'refused' } -ContinueOtherTenants $true
        Assert-Equal "$($r.Tried) | $($r.Stops)" "$($script:All4) | " "${mode}, the last of TENANT1, -ContinueOtherTenants: nothing left to stop"
        $r = Invoke-RunLoop -LoopMode $mode -RunAsKind $acct -Task @{ 'connector2.example.local' = 'dryfail' } -DryRun $false
        Assert-Equal $r.Stops 'Stopping: connector2.example.local did not succeed (Blocked), and a real run stops at the first connector that does not. Without -ContinueOtherTenants that stops the rest of the run: the 2 connectors not yet started in the other groups are left untouched.' "${mode}, the last of TENANT1, a real run's own failure"
    }
    # -Parallel with every connector started: a task refused at collection (not waited for: the
    # account had started a task on connector1), the service account refused, a real run's own
    # failures: no connector is left, so no line; each row keeps its own result
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind 'shared' -Parallel $true -Task @{ 'connector3.example.local' = 'refused' }
    Assert-Equal "$($r.Tried) | $($r.Status) | $($r.Stops)" "$($script:All4) | DryRunPassed,DryRunPassed,Error,DryRunPassed | " '-Parallel, the task refused at collection'
    $r = Invoke-RunLoop -LoopMode WinRM -Parallel $true -Task @{ 'connector1.example.local' = 'svcrejected'; 'connector3.example.local' = 'svcrejected' } -DryRun $false
    Assert-Equal "$($r.Tried) | $($r.Status) | $($r.Stops)" "$($script:All4) | Failed,Success,Failed,Success | " '-Parallel, the service account refused on two'
    $r = Invoke-RunLoop -LoopMode WinRM -Parallel $true -Task @{ 'connector1.example.local' = 'dryfail'; 'connector2.example.local' = 'dryfail' } -DryRun $false
    Assert-Equal "$($r.Tried) | $($r.Status) | $($r.Stops)" "$($script:All4) | Blocked,Blocked,Success,Success | " '-Parallel, a real run''s own failures'
    # a real run, -Parallel: the first started fails, the second refuses the sign-in: the
    # connectors not started are put down to the refusal, and said once
    $r = Invoke-RunLoop -Parallel $true -DryRun $false -Fail @{ 'connector3.example.local' = 'refused' } -Task @{ 'connector1.example.local' = 'dryfail' }
    Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local,connector2.example.local,connector3.example.local | Blocked,Success,Error,Skipped' '-Parallel, own failure then a refusal: tried and statuses'
    Assert-Equal $r.Stops 'Stopping: connector3.example.local refused the WinRM sign-in with the account given, so the account is not tried on the other TENANT2 connector not yet started.' '-Parallel, own failure then a refusal: the stop'
}
Invoke-TestCase 'dry run tests every connector (1.6.0): a group of three whose first connector fails for a cause of its own: all three are tried, each with its own result, the run goes on in one line; a real run still stops there' {
    foreach ($mode in 'WinRM', 'SSH') {
        foreach ($acct in '', 'tenant') {
            if ($mode -eq 'WinRM' -and $acct) { continue }
            $l = "$mode$(if ($acct) { ', domain admin account' })"
            $r = Invoke-RunLoop -LoopMode $mode -RunAsKind $acct -PerGroup 3 -Task @{ 'connector1.example.local' = 'dryfail' }
            Assert-Equal $r.Tried 'connector1.example.local,connector2.example.local,connector3.example.local,connector4.example.local,connector5.example.local,connector6.example.local' "${l}: connectors tried"
            Assert-Equal $r.Status 'DryRunFailed,DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed' "${l}: statuses"
            Assert-Equal $r.Rows[0].Message $script:OwnCauseText "${l}: the first row keeps its own cause"
            Assert-Equal "$($r.Rows[1].Message)|$($r.Rows[2].Message)" '|' "${l}: the other two of the group have their own results"
            Assert-Equal $r.Stops '' "${l}: a stop"
            Assert-Equal (@($r.Said | Where-Object { $_ -like 'The dry run failed on *' }) -join ' | ') 'The dry run failed on connector1.example.local, but no account was refused there, so it goes on: the other 2 TENANT1 connectors not yet started are still tried.' "${l}: the line"
            # every connector of the group failing for a cause of its own: all tried, the line once
            $r = Invoke-RunLoop -LoopMode $mode -RunAsKind $acct -PerGroup 3 -Task @{ 'connector1.example.local' = 'dryfail'; 'connector2.example.local' = 'dryfail'; 'connector3.example.local' = 'dryfail' }
            Assert-Equal $r.Status 'DryRunFailed,DryRunFailed,DryRunFailed,DryRunPassed,DryRunPassed,DryRunPassed' "${l}, all three fail: statuses"
            Assert-Equal @($r.Said | Where-Object { $_ -like 'The dry run failed on *' }).Count 1 "${l}, all three fail: the line once"
            # a real run: unchanged, the first one stops the rest
            $r = Invoke-RunLoop -LoopMode $mode -RunAsKind $acct -PerGroup 3 -Task @{ 'connector1.example.local' = 'dryfail' } -DryRun $false
            Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local | Blocked,Skipped,Skipped,Skipped,Skipped,Skipped' "${l}, real run: tried and statuses"
            Assert-Equal $r.Stops 'Stopping: connector1.example.local did not succeed (Blocked), and a real run stops at the first connector that does not: the other 2 TENANT1 connectors not yet started are left untouched. Without -ContinueOtherTenants that stops the rest of the run: the 3 connectors not yet started in the other groups are left untouched.' "${l}, real run: the stop"
        }
    }
    # a connector not reached (WinRM) and a copy that fails (SSH) are the connector's own too
    $r = Invoke-RunLoop -PerGroup 3 -Fail @{ 'connector1.example.local' = 'unreachable' }
    Assert-Equal "$($r.Status) | $($r.Stops)" 'Error,DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed | ' 'not reached: statuses and a stop'
    Assert-Equal @($r.Said | Where-Object { $_ -like 'The dry run failed on connector1.example.local, but no account was refused there, so it goes on: the other 2 TENANT1 connectors*' }).Count 1 'not reached: the line'
    $r = Invoke-RunLoop -LoopMode SSH -PerGroup 3 -Later @{ 'connector2.example.local' = 'copy' }
    Assert-Equal "$($r.Status) | $($r.Stops)" 'DryRunPassed,Error,DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed | ' 'a copy that fails: statuses and a stop'
    Assert-Equal @($r.Said | Where-Object { $_ -like 'The dry run failed on connector2.example.local, but no account was refused there, so it goes on: the other TENANT1 connector not yet started is still tried.' }).Count 1 'a copy that fails: the line'
    # -ParallelTenants: the line for each group whose connector failed; -Parallel: none (nothing left)
    $r = Invoke-RunLoop -PerGroup 3 -ParallelTenants $true -Task @{ 'connector1.example.local' = 'dryfail'; 'connector4.example.local' = 'dryfail' }
    Assert-Equal $r.Status 'DryRunFailed,DryRunFailed,DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed' '-ParallelTenants: statuses'
    Assert-Equal @($r.Said | Where-Object { $_ -like 'The dry run failed on *' }).Count 2 '-ParallelTenants: a line for each group'
    $r = Invoke-RunLoop -PerGroup 3 -Parallel $true -Task @{ 'connector1.example.local' = 'dryfail' }
    Assert-Equal "$($r.Status) | $($r.Stops)" 'DryRunFailed,DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed | ' '-Parallel: statuses and a stop'
    Assert-Equal @($r.Said | Where-Object { $_ -like 'The dry run failed on *' }).Count 0 '-Parallel: a line with every connector started'
    # the gate has no rule of its own for a mode any more: a certificate repair's dry run, which
    # never stopped (it has no account to refuse), goes on by the same rule as every dry run
    Assert-True (-not $orchText.Contains("if (`$DryRun -and `$Mode -eq 'RepairCertificate') { }")) 'the certificate repair''s own rule in the gate is still there'
    $g0 = $orchText.IndexOf('# HEALTH GATE'); $g1 = $orchText.IndexOf("Write-UiSection 'SUMMARY'")
    Assert-True ($g0 -gt 0 -and $g1 -gt $g0 -and $orchText.Substring($g0, $g1 - $g0) -notmatch '\$Mode') 'the health gate reads -Mode'
}
Invoke-TestCase 'dry run stops on the account (1.6.0): a group of three whose first connector fails on the account or password itself (a WinRM sign-in refused, a run-as task not started, the service account refused by the domain, or not known to be): the others of the group are Skipped, with the line naming the cause and how many; the other groups as the cause decides' {
    $all6 = 'connector1.example.local,connector2.example.local,connector3.example.local,connector4.example.local,connector5.example.local,connector6.example.local'
    $rest3 = ' Without -ContinueOtherTenants that stops the rest of the run: the 3 connectors not yet started in the other groups are not tried.'
    # a WinRM sign-in refused: the group and the rest of the run, or the group only with -ContinueOtherTenants
    $r = Invoke-RunLoop -PerGroup 3 -Fail @{ 'connector1.example.local' = 'refused' }
    Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local | Error,Skipped,Skipped,Skipped,Skipped,Skipped' 'WinRM refused: tried and statuses'
    Assert-Equal $r.Stops ('Stopping: connector1.example.local refused the WinRM sign-in with the account given, so the account is not tried on the other 2 TENANT1 connectors not yet started.' + $rest3) 'WinRM refused: the stop'
    foreach ($i in 1..5) { Assert-Equal $r.Rows[$i].Message $script:NotAttempted "WinRM refused: row $i" }
    $r = Invoke-RunLoop -PerGroup 3 -Fail @{ 'connector1.example.local' = 'refused' } -ContinueOtherTenants $true
    Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local,connector4.example.local,connector5.example.local,connector6.example.local | Error,Skipped,Skipped,DryRunPassed,DryRunPassed,DryRunPassed' 'WinRM refused, -ContinueOtherTenants: tried and statuses'
    Assert-Equal $r.Stops 'Stopping: connector1.example.local refused the WinRM sign-in with the account given, so the account is not tried on the other 2 TENANT1 connectors not yet started. The other groups go on (-ContinueOtherTenants).' 'WinRM refused, -ContinueOtherTenants: the stop'
    # a run-as task not started, over SSH and WinRM
    foreach ($mode in 'SSH', 'WinRM') {
        $r = Invoke-RunLoop -LoopMode $mode -RunAsKind $(if ($mode -eq 'SSH') { 'tenant' } else { 'shared' }) -PerGroup 3 -Task @{ 'connector1.example.local' = 'refused' }
        Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local | Error,Skipped,Skipped,Skipped,Skipped,Skipped' "${mode}, task not started: tried and statuses"
        Assert-Equal $r.Stops ('Stopping: the task could not be started on connector1.example.local with the domain admin account given, so the account is not tried on the other 2 TENANT1 connectors not yet started.' + $rest3) "${mode}, task not started: the stop"
    }
    # the service account refused by the domain: its group only, in a dry run; the rest of the
    # run in a real run, as every real failure
    foreach ($mode in 'WinRM', 'SSH') {
        $r = Invoke-RunLoop -LoopMode $mode -PerGroup 3 -Task @{ 'connector1.example.local' = 'svcrejected' }
        Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local,connector4.example.local,connector5.example.local,connector6.example.local | DryRunFailed,Skipped,Skipped,DryRunPassed,DryRunPassed,DryRunPassed' "${mode}, service account refused: tried and statuses"
        Assert-Equal $r.Stops "Stopping: the domain refused the service account's sign-in on connector1.example.local, so the service account is not tried on the other 2 TENANT1 connectors not yet started. The other groups go on." "${mode}, service account refused: the stop"
        Assert-Equal "$($r.Rows[1].Message)|$($r.Rows[2].Message)" "$($script:NotAttempted)|$($script:NotAttempted)" "${mode}, service account refused: the rows not tried"
        Assert-Equal @($r.Said | Where-Object { $_ -like 'The dry run failed on *' }).Count 0 "${mode}, service account refused: said to go on"
        $r = Invoke-RunLoop -LoopMode $mode -PerGroup 3 -Task @{ 'connector1.example.local' = 'svcunknown' }
        Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local,connector4.example.local,connector5.example.local,connector6.example.local | DryRunFailed,Skipped,Skipped,DryRunPassed,DryRunPassed,DryRunPassed' "${mode}, not known: tried and statuses"
        Assert-Equal $r.Stops 'Stopping: the pre-flight on connector1.example.local failed without saying whether the domain refused the service account, so the service account is not tried on the other 2 TENANT1 connectors not yet started. The other groups go on.' "${mode}, not known: the stop"
        $r = Invoke-RunLoop -LoopMode $mode -PerGroup 3 -Task @{ 'connector1.example.local' = 'svcrejected' } -DryRun $false
        Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local | Failed,Skipped,Skipped,Skipped,Skipped,Skipped' "${mode}, service account refused, real run: tried and statuses"
        Assert-Equal $r.Stops ("Stopping: the domain refused the service account's sign-in on connector1.example.local, so the service account is not tried on the other 2 TENANT1 connectors not yet started." + $rest3) "${mode}, service account refused, real run: the stop"
    }
    # the second of the group refused after the first failed for a cause of its own: the first
    # does not stop the dry run, the second does
    $r = Invoke-RunLoop -LoopMode SSH -PerGroup 3 -Task @{ 'connector1.example.local' = 'dryfail'; 'connector2.example.local' = 'svcrejected' }
    Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local,connector2.example.local,connector4.example.local,connector5.example.local,connector6.example.local | DryRunFailed,DryRunFailed,Skipped,DryRunPassed,DryRunPassed,DryRunPassed' 'own, then the service account: tried and statuses'
    Assert-Equal $r.Stops "Stopping: the domain refused the service account's sign-in on connector2.example.local, so the service account is not tried on the other TENANT1 connector not yet started. The other groups go on." 'own, then the service account: the stop'
    # a password that is a word of the message decides nothing: the mark is a field of its own
    try {
        foreach ($pw in 'domain', 'refused', 'service', 'account', 'pre-flight') {
            $script:SecretValues.Clear(); Register-Secret $pw
            foreach ($mode in 'WinRM', 'SSH') {
                $r = Invoke-RunLoop -LoopMode $mode -PerGroup 3 -Task @{ 'connector1.example.local' = 'svcrejected' }
                Assert-Equal $r.Status 'DryRunFailed,Skipped,Skipped,DryRunPassed,DryRunPassed,DryRunPassed' "'$pw', ${mode}: statuses"
                Assert-True ([string]$r.Rows[0].Message -cnotmatch (& $script:PasswordRx $pw)) "'$pw', ${mode}: the row is not masked: $($r.Rows[0].Message)"
            }
        }
    } finally { $script:SecretValues.Clear() }
    Assert-Equal $all6.Split(',').Count 6 'the six connectors'
}
Invoke-TestCase 'run-as task not started for a reason of the server''s own (1.6.0): its result''s TaskNotStarted is false (an earlier run''s task still running there, say), which tried no account, so a dry run takes it for that connector''s own failure: it goes on to every connector, and the next connector under the account is waited for on its own; a real run stops there as at any failure, and as up to 1.5.6 (with -Parallel and -ParallelTenants: the next case); only a task Windows refused with the account stops a dry run' {
    $all6 = 'connector1.example.local,connector2.example.local,connector3.example.local,connector4.example.local,connector5.example.local,connector6.example.local'
    foreach ($m in @(@{ Mode = 'SSH'; Kind = 'tenant' }, @{ Mode = 'WinRM'; Kind = 'shared' })) {
        $l = "$($m.Mode), the account $($m.Kind)"
        # a dry run, one connector at a time: all tried, said once, nothing stopped
        $r = Invoke-RunLoop -LoopMode $m.Mode -RunAsKind $m.Kind -PerGroup 3 -Task @{ 'connector1.example.local' = 'busy' }
        Assert-Equal "$($r.Tried) | $($r.Status) | $($r.Stops)" "$all6 | Error,DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed | " "${l}, dry run"
        Assert-Equal $r.Rows[0].Message $script:TaskBusyText "${l}, dry run: the row"
        Assert-Equal (@($r.Said | Where-Object { $_ -like 'The dry run failed on *' }) -join ' | ') 'The dry run failed on connector1.example.local, but no account was refused there, so it goes on: the other 2 TENANT1 connectors not yet started are still tried.' "${l}, dry run: the line"
        # a real run: stops there as at any failure, the line naming the status, not the account
        $r = Invoke-RunLoop -LoopMode $m.Mode -RunAsKind $m.Kind -PerGroup 3 -DryRun $false -Task @{ 'connector1.example.local' = 'busy' }
        Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local | Error,Skipped,Skipped,Skipped,Skipped,Skipped' "${l}, real run"
        Assert-Equal $r.Stops 'Stopping: connector1.example.local did not succeed (Error), and a real run stops at the first connector that does not: the other 2 TENANT1 connectors not yet started are left untouched. Without -ContinueOtherTenants that stops the rest of the run: the 3 connectors not yet started in the other groups are left untouched.' "${l}, real run: the stop"
    }
    # a dry run with -Parallel over SSH, the account typed per tenant: the first under it proves
    # nothing, so the next is waited for on its own, and nothing is left alone
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true -Task @{ 'connector1.example.local' = 'busy' }
    Assert-Equal "$($r.Tried) | $($r.Waited) | $($r.Status) | $($r.Stops)" "$($script:All4) | connector1.example.local,connector2.example.local,connector3.example.local | Error,DryRunPassed,DryRunPassed,DryRunPassed | " '-Parallel over SSH, dry run'
    Assert-Equal @($r.Said | Where-Object { $_ -like 'The dry run failed on *' }).Count 0 '-Parallel over SSH, dry run: a line with every connector started'
    # a dry run with -Parallel over WinRM with -RunAsCredential, and -ParallelTenants over SSH with it: the same
    $r = Invoke-RunLoop -LoopMode WinRM -RunAsKind shared -Parallel $true -Task @{ 'connector1.example.local' = 'busy' }
    Assert-Equal "$($r.Tried) | $($r.Waited) | $($r.Stops)" "$($script:All4) | connector1.example.local,connector2.example.local | " '-Parallel over WinRM'
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind shared -ParallelTenants $true -Task @{ 'connector1.example.local' = 'busy' }
    Assert-Equal "$($r.Tried) | $($r.Waited) | $($r.Stops)" 'connector1.example.local,connector3.example.local,connector2.example.local,connector4.example.local | connector1.example.local,connector3.example.local | ' '-ParallelTenants over SSH'
    # the account refused as the task was registered: a refusal, as before, in the same runs
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -PerGroup 3 -Task @{ 'connector1.example.local' = 'refused' }
    Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local | Error,Skipped,Skipped,Skipped,Skipped,Skipped' 'the account refused, dry run'
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true -DryRun $false -Task @{ 'connector1.example.local' = 'refused' }
    Assert-Equal "$($r.Tried) | $($r.Stops)" ('connector1.example.local | ' + $script:StopTaskP) 'the account refused, real run, -Parallel'
    $r = Invoke-RunLoop -LoopMode WinRM -RunAsKind shared -Parallel $true -Task @{ 'connector1.example.local' = 'refused' }
    Assert-Equal "$($r.Tried) | $($r.Stops)" ('connector1.example.local | ' + $script:StopTaskP) 'the account refused, WinRM, -Parallel'
}
# 1.6.0 keeps a real run's stop rules (the owner's decision of 2026-12-12). Up to 1.5.6 every run-as
# task that could not be started ('Could not start the task as ...') left the connectors not yet
# started alone in the start loop with -Parallel and -ParallelTenants, whatever the reason after
# the colon. A real run still does; only a dry run goes on after a reason of the server's own. A
# task not started for the server's own reason ('busy', TaskNotStarted false) and one Windows
# refused with the account ('refused', TaskNotStarted true), which 1.5.6 took alike, leave the same
# connectors alone in a real run; what each run below expects is what the start loop of 1.5.6
# (52bce77), with its own Wait-RunAsTaskStart and a 1.5.6 helper's output, gave for it when the two
# were compared on 2026-12-12. Only the stop line differs: it names the status, not the account.
Invoke-TestCase 'run-as task not started for a reason of the server''s own, with -Parallel and -ParallelTenants (1.6.0): a real run leaves the connectors not yet started alone exactly as up to 1.5.6, as for a task Windows refused with the account, its line naming the status, not the account; a dry run of the same goes on to every connector, the next under the account waited for on its own' {
    $own = { param([string]$C, [string]$Left, [string]$Rest) "Stopping: $C did not succeed (Error), and a real run stops at the first connector that does not: $Left.$Rest" }
    $c1 = 'connector1.example.local'
    $one1 = 'the other TENANT1 connector not yet started is left untouched'
    $restP = ' With -Parallel that stops the rest of the run: the 2 connectors not yet started in the other groups are left untouched.'
    $restN = ' Without -ContinueOtherTenants that stops the rest of the run: the 2 connectors not yet started in the other groups are left untouched.'
    $goOn1 = 'The dry run failed on connector1.example.local, but no account was refused there, so it goes on: the other TENANT1 connector not yet started is still tried.'
    $pt4 = 'connector1.example.local,connector3.example.local,connector2.example.local,connector4.example.local'
    # each run: the task not started there (At); a real run's connectors tried, waited for and
    # statuses as 1.5.6 gave them (Real) and its line (Stop); a dry run's (Dry) and its line (GoOn)
    $runs = @(
        @{ L = '-Parallel over SSH, the account typed per tenant'; A = @{ LoopMode = 'SSH'; RunAsKind = 'tenant'; Parallel = $true }; At = $c1
           Real = "$c1 | $c1 | Error,Skipped,Skipped,Skipped"; Stop = (& $own $c1 $one1 $restP)
           Dry = "$($script:All4) | $c1,connector2.example.local,connector3.example.local | Error,DryRunPassed,DryRunPassed,DryRunPassed"; GoOn = '' },
        @{ L = '-Parallel over SSH, the account per tenant, -ContinueOtherTenants (which -Parallel ignores)'; A = @{ LoopMode = 'SSH'; RunAsKind = 'tenant'; Parallel = $true; ContinueOtherTenants = $true }; At = $c1
           Real = "$c1 | $c1 | Error,Skipped,Skipped,Skipped"; Stop = (& $own $c1 $one1 $restP)
           Dry = "$($script:All4) | $c1,connector2.example.local,connector3.example.local | Error,DryRunPassed,DryRunPassed,DryRunPassed"; GoOn = '' },
        @{ L = '-Parallel over SSH, the first of TENANT2 under its own account'; A = @{ LoopMode = 'SSH'; RunAsKind = 'tenant'; Parallel = $true }; At = 'connector3.example.local'
           Real = "$c1,connector2.example.local,connector3.example.local | $c1,connector3.example.local | Success,Success,Error,Skipped"; Stop = (& $own 'connector3.example.local' 'the other TENANT2 connector not yet started is left untouched' '')
           Dry = "$($script:All4) | $c1,connector3.example.local,connector4.example.local | DryRunPassed,DryRunPassed,Error,DryRunPassed"; GoOn = '' },
        @{ L = '-Parallel over SSH, one account for both (-RunAsCredential)'; A = @{ LoopMode = 'SSH'; RunAsKind = 'shared'; Parallel = $true }; At = $c1
           Real = "$c1 | $c1 | Error,Skipped,Skipped,Skipped"; Stop = (& $own $c1 $one1 $restP)
           Dry = "$($script:All4) | $c1,connector2.example.local | Error,DryRunPassed,DryRunPassed,DryRunPassed"; GoOn = '' },
        @{ L = '-Parallel over WinRM, -RunAsCredential'; A = @{ LoopMode = 'WinRM'; RunAsKind = 'shared'; Parallel = $true }; At = $c1
           Real = "$c1 | $c1 | Error,Skipped,Skipped,Skipped"; Stop = (& $own $c1 $one1 $restP)
           Dry = "$($script:All4) | $c1,connector2.example.local | Error,DryRunPassed,DryRunPassed,DryRunPassed"; GoOn = '' },
        @{ L = '-Parallel over WinRM, the sign-in reused (nothing waited for, so nothing is known before the others start)'; A = @{ LoopMode = 'WinRM'; RunAsKind = 'signin'; Parallel = $true }; At = $c1
           Real = "$($script:All4) |  | Error,Success,Success,Success"; Stop = ''
           Dry = "$($script:All4) |  | Error,DryRunPassed,DryRunPassed,DryRunPassed"; GoOn = '' },
        @{ L = '-ParallelTenants over SSH, -RunAsCredential'; A = @{ LoopMode = 'SSH'; RunAsKind = 'shared'; ParallelTenants = $true }; At = $c1
           Real = "$c1 | $c1 | Error,Skipped,Skipped,Skipped"; Stop = (& $own $c1 $one1 $restN)
           Dry = "$pt4 | $c1,connector3.example.local | Error,DryRunPassed,DryRunPassed,DryRunPassed"; GoOn = $goOn1 },
        @{ L = '-ParallelTenants over SSH, -RunAsCredential, -ContinueOtherTenants'; A = @{ LoopMode = 'SSH'; RunAsKind = 'shared'; ParallelTenants = $true; ContinueOtherTenants = $true }; At = $c1
           Real = "$c1,connector3.example.local,connector4.example.local | $c1,connector3.example.local | Error,Success,Skipped,Success"; Stop = (& $own $c1 $one1 ' The other groups go on (-ContinueOtherTenants).')
           Dry = "$pt4 | $c1,connector3.example.local | Error,DryRunPassed,DryRunPassed,DryRunPassed"; GoOn = $goOn1 },
        @{ L = '-ParallelTenants over SSH, the account per tenant, groups of three, the first of TENANT2'; A = @{ LoopMode = 'SSH'; RunAsKind = 'tenant'; ParallelTenants = $true; PerGroup = 3 }; At = 'connector4.example.local'
           Real = "$c1,connector4.example.local | $c1,connector4.example.local | Success,Error,Skipped,Skipped,Skipped,Skipped"; Stop = (& $own 'connector4.example.local' 'the other 2 TENANT2 connectors not yet started are left untouched' $restN)
           Dry = "$c1,connector4.example.local,connector2.example.local,connector5.example.local,connector3.example.local,connector6.example.local | $c1,connector4.example.local,connector5.example.local | DryRunPassed,Error,DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed"; GoOn = 'The dry run failed on connector4.example.local, but no account was refused there, so it goes on: the other 2 TENANT2 connectors not yet started are still tried.' },
        @{ L = '-ParallelTenants over WinRM, -RunAsCredential'; A = @{ LoopMode = 'WinRM'; RunAsKind = 'shared'; ParallelTenants = $true }; At = $c1
           Real = "$c1 | $c1 | Error,Skipped,Skipped,Skipped"; Stop = (& $own $c1 $one1 $restN)
           Dry = "$pt4 | $c1,connector3.example.local | Error,DryRunPassed,DryRunPassed,DryRunPassed"; GoOn = $goOn1 })
    foreach ($x in $runs) {
        $a = $x.A
        # a real run: as up to 1.5.6
        $r = Invoke-RunLoop @a -DryRun $false -Task @{ $x.At = 'busy' }
        Assert-Equal "$($r.Tried) | $($r.Waited) | $($r.Status)" $x.Real "$($x.L), real run: tried, waited for, statuses"
        Assert-Equal $r.Stops $x.Stop "$($x.L), real run: the stop"
        Assert-Equal @($r.Rows | Where-Object { $_.Message -eq $script:NotAttempted }).Count @($r.Rows | Where-Object { $_.Status -eq 'Skipped' }).Count "$($x.L), real run: a connector skipped that was attempted"
        Assert-Equal @($r.Said | Where-Object { $_ -like 'The dry run failed on *' }).Count 0 "$($x.L), real run: a dry run's line"
        # and as for a task Windows refused with the account there, which 1.5.6 did not tell apart:
        # the same connectors tried, waited for and (over SSH) started in the same order
        $rr = Invoke-RunLoop @a -DryRun $false -Task @{ $x.At = 'refused' }
        Assert-Equal "$($rr.Tried) | $($rr.Waited) | $($rr.Status) | $($rr.Events)" "$($r.Tried) | $($r.Waited) | $($r.Status) | $($r.Events)" "$($x.L), real run: not as for the account refused"
        # a dry run of the same: every connector tried, the next under the account waited for on its own
        $d = Invoke-RunLoop @a -Task @{ $x.At = 'busy' }
        Assert-Equal "$($d.Tried) | $($d.Waited) | $($d.Status)" $x.Dry "$($x.L), dry run: tried, waited for, statuses"
        Assert-Equal "$($d.Stops) | $(@($d.Said | Where-Object { $_ -like 'The dry run failed on *' }) -join ' | ')" " | $($x.GoOn)" "$($x.L), dry run: the lines"
        Assert-Equal @($d.Rows | Where-Object { $_.Message -eq $script:NotAttempted }).Count 0 "$($x.L), dry run: connectors left alone"
    }
    # the row of the task not started keeps the helper's message, and no account is blamed
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true -DryRun $false -Task @{ $c1 = 'busy' }
    Assert-Equal $r.Rows[0].Message $script:TaskBusyText 'the row of the task not started'
    Assert-True ($r.Stops -notlike '*account*') "the line blames the account: $($r.Stops)"
    Assert-Equal $r.Events "start:$c1" 'the order over SSH: nothing started after the first'
}
Invoke-TestCase 'stop lines with -ParallelTenants (1.6.0): a batch with several failed rows is judged whole before any line is said, so no line says that connectors are still tried, or that the other groups go on, where another row of the same batch stops them' {
    $own = { param([string]$C, [string]$T, [string]$Rest) "Stopping: $C did not succeed (Blocked), and a real run stops at the first connector that does not: the other $T connector not yet started is left untouched.$Rest" }
    # (1) a dry run without -ContinueOtherTenants: connector1 fails for a cause of its own while
    # connector4, in the same batch, refuses the WinRM sign-in (or, over SSH, its task the account)
    $r = Invoke-RunLoop -ParallelTenants $true -PerGroup 3 -Task @{ 'connector1.example.local' = 'dryfail' } -Fail @{ 'connector4.example.local' = 'refused' }
    Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local,connector4.example.local | DryRunFailed,Error,Skipped,Skipped,Skipped,Skipped' 'WinRM refused beside an own failure: tried and statuses'
    Assert-Equal $r.Stops 'Stopping: connector4.example.local refused the WinRM sign-in with the account given, so the account is not tried on the other 2 TENANT2 connectors not yet started. Without -ContinueOtherTenants that stops the rest of the run: the 2 connectors not yet started in the other groups are not tried.' 'WinRM refused beside an own failure: the stop'
    Assert-Equal @($r.Said | Where-Object { $_ -like 'The dry run failed on *' }).Count 0 'WinRM refused beside an own failure: said to go on'
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -ParallelTenants $true -PerGroup 3 -Task @{ 'connector1.example.local' = 'dryfail'; 'connector4.example.local' = 'refused' }
    Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local,connector4.example.local | DryRunFailed,Error,Skipped,Skipped,Skipped,Skipped' 'the task refused beside an own failure: tried and statuses'
    Assert-Equal $r.Stops 'Stopping: the task could not be started on connector4.example.local with the domain admin account given, so the account is not tried on the other 2 TENANT2 connectors not yet started. Without -ContinueOtherTenants that stops the rest of the run: the 2 connectors not yet started in the other groups are not tried.' 'the task refused beside an own failure: the stop'
    Assert-Equal @($r.Said | Where-Object { $_ -like 'The dry run failed on *' }).Count 0 'the task refused beside an own failure: said to go on'
    # with -ContinueOtherTenants the group whose own failure did not stop it goes on, and says so
    $r = Invoke-RunLoop -ParallelTenants $true -ContinueOtherTenants $true -PerGroup 3 -Fail @{ 'connector1.example.local' = 'refused' } -Task @{ 'connector4.example.local' = 'dryfail' }
    Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local,connector4.example.local,connector5.example.local,connector6.example.local | Error,DryRunFailed,Skipped,DryRunPassed,Skipped,DryRunPassed' 'WinRM refused, -ContinueOtherTenants, beside an own failure: tried and statuses'
    Assert-Equal $r.Stops 'Stopping: connector1.example.local refused the WinRM sign-in with the account given, so the account is not tried on the other 2 TENANT1 connectors not yet started. The other groups go on (-ContinueOtherTenants).' 'WinRM refused, -ContinueOtherTenants, beside an own failure: the stop'
    Assert-Equal (@($r.Said | Where-Object { $_ -like 'The dry run failed on *' }) -join ' | ') 'The dry run failed on connector4.example.local, but no account was refused there, so it goes on: the other 2 TENANT2 connectors not yet started are still tried.' 'WinRM refused, -ContinueOtherTenants, beside an own failure: the line'
    # (2) a dry run: the service account refused on the first connector of both groups (two groups
    # sharing one service account, the same wrong password typed for each): neither line says that
    # the other groups go on
    $r = Invoke-RunLoop -ParallelTenants $true -Task @{ 'connector1.example.local' = 'svcrejected'; 'connector3.example.local' = 'svcrejected' }
    Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local,connector3.example.local | DryRunFailed,DryRunFailed,Skipped,Skipped' 'two service accounts refused: tried and statuses'
    Assert-Equal $r.Stops "Stopping: the domain refused the service account's sign-in on connector1.example.local, so the service account is not tried on the other TENANT1 connector not yet started. | Stopping: the domain refused the service account's sign-in on connector3.example.local, so the service account is not tried on the other TENANT2 connector not yet started." 'two service accounts refused: the stops'
    # beside a group whose dry run failed for a cause of its own, which goes on
    $r = Invoke-RunLoop -ParallelTenants $true -PerGroup 3 -Task @{ 'connector1.example.local' = 'svcrejected'; 'connector4.example.local' = 'dryfail' }
    Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local,connector4.example.local,connector5.example.local,connector6.example.local | DryRunFailed,DryRunFailed,Skipped,DryRunPassed,Skipped,DryRunPassed' 'a service account beside an own failure: tried and statuses'
    Assert-Equal $r.Stops "Stopping: the domain refused the service account's sign-in on connector1.example.local, so the service account is not tried on the other 2 TENANT1 connectors not yet started. The other groups go on." 'a service account beside an own failure: the stop'
    Assert-Equal (@($r.Said | Where-Object { $_ -like 'The dry run failed on *' }) -join ' | ') 'The dry run failed on connector4.example.local, but no account was refused there, so it goes on: the other 2 TENANT2 connectors not yet started are still tried.' 'a service account beside an own failure: the line'
    # (3) a real run with -ContinueOtherTenants: both first connectors fail; neither line says that
    # the other groups go on. Without the switch the first line counts every connector left, once.
    $r = Invoke-RunLoop -ParallelTenants $true -ContinueOtherTenants $true -DryRun $false -Task @{ 'connector1.example.local' = 'dryfail'; 'connector3.example.local' = 'dryfail' }
    Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local,connector3.example.local | Blocked,Blocked,Skipped,Skipped' 'real, -ContinueOtherTenants, two failures: tried and statuses'
    Assert-Equal $r.Stops ((& $own 'connector1.example.local' 'TENANT1' '') + ' | ' + (& $own 'connector3.example.local' 'TENANT2' '')) 'real, -ContinueOtherTenants, two failures: the stops'
    $r = Invoke-RunLoop -ParallelTenants $true -DryRun $false -Task @{ 'connector1.example.local' = 'dryfail'; 'connector3.example.local' = 'dryfail' }
    Assert-Equal $r.Stops (& $own 'connector1.example.local' 'TENANT1' ' Without -ContinueOtherTenants that stops the rest of the run: the connector not yet started in another group is left untouched.') 'real, two failures: one stop, every connector left counted once'
    # (4) three groups: two stop in one batch and the third goes on, so the lines say that the
    # groups that have not stopped go on
    $r = Invoke-RunLoop -GroupCount 3 -ParallelTenants $true -ContinueOtherTenants $true -DryRun $false -Task @{ 'connector1.example.local' = 'dryfail'; 'connector3.example.local' = 'dryfail' }
    Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local,connector3.example.local,connector5.example.local,connector6.example.local | Blocked,Blocked,Success,Skipped,Skipped,Success' 'three groups, real, -ContinueOtherTenants: tried and statuses'
    Assert-Equal $r.Stops ((& $own 'connector1.example.local' 'TENANT1' ' The groups that have not stopped go on (-ContinueOtherTenants).') + ' | ' + (& $own 'connector3.example.local' 'TENANT2' ' The groups that have not stopped go on (-ContinueOtherTenants).')) 'three groups, real, -ContinueOtherTenants: the stops'
    $r = Invoke-RunLoop -GroupCount 3 -ParallelTenants $true -Task @{ 'connector1.example.local' = 'svcrejected'; 'connector3.example.local' = 'svcrejected' }
    Assert-Equal "$($r.Tried) | $($r.Stops)" "connector1.example.local,connector3.example.local,connector5.example.local,connector6.example.local | Stopping: the domain refused the service account's sign-in on connector1.example.local, so the service account is not tried on the other TENANT1 connector not yet started. The groups that have not stopped go on. | Stopping: the domain refused the service account's sign-in on connector3.example.local, so the service account is not tried on the other TENANT2 connector not yet started. The groups that have not stopped go on." 'three groups, dry run, two service accounts refused'
    # one at a time, three groups: a group stopped earlier, with a connector of it left, is not among
    # those that go on either
    $r = Invoke-RunLoop -GroupCount 3 -ContinueOtherTenants $true -DryRun $false -Task @{ 'connector1.example.local' = 'dryfail'; 'connector3.example.local' = 'dryfail' }
    Assert-Equal "$($r.Tried) | $($r.Stops)" ('connector1.example.local,connector3.example.local,connector5.example.local,connector6.example.local | ' + (& $own 'connector1.example.local' 'TENANT1' ' The other groups go on (-ContinueOtherTenants).') + ' | ' + (& $own 'connector3.example.local' 'TENANT2' ' The groups that have not stopped go on (-ContinueOtherTenants).')) 'three groups one at a time, real, -ContinueOtherTenants'
    # (5) a later batch, the accounts proven in the first: the service account refused on one group's
    # connector and, beside it, the task refused at collection on another's (not waited for, its
    # account having started a task): the task's stop covers the rest of the run, so the line of
    # the service account does not say that any group goes on, though a third still had connectors
    $r = Invoke-RunLoop -GroupCount 3 -PerGroup 3 -LoopMode SSH -RunAsKind tenant -ParallelTenants $true -Task @{ 'connector2.example.local' = 'svcrejected'; 'connector5.example.local' = 'refused' }
    Assert-Equal "$($r.Tried) | $($r.Waited)" 'connector1.example.local,connector4.example.local,connector7.example.local,connector2.example.local,connector5.example.local,connector8.example.local | connector1.example.local,connector4.example.local,connector7.example.local' 'a later batch: tried and waited for'
    Assert-Equal $r.Status 'DryRunPassed,DryRunPassed,DryRunPassed,DryRunFailed,Error,DryRunPassed,Skipped,Skipped,Skipped' 'a later batch: statuses'
    Assert-Equal $r.Stops "Stopping: the domain refused the service account's sign-in on connector2.example.local, so the service account is not tried on the other TENANT1 connector not yet started. | Stopping: the task could not be started on connector5.example.local with the domain admin account given, so the account is not tried on the other TENANT2 connector not yet started. Without -ContinueOtherTenants that stops the rest of the run: the connector not yet started in another group is not tried." 'a later batch: the stops'
    # the harness: three groups of two, numbered on
    $r = Invoke-RunLoop -GroupCount 3
    Assert-Equal "$($r.Tried) | $(@($r.Rows | ForEach-Object { $_.Tenant }) -join ',')" 'connector1.example.local,connector2.example.local,connector3.example.local,connector4.example.local,connector5.example.local,connector6.example.local | TENANT1,TENANT1,TENANT2,TENANT2,TENANT3,TENANT3' 'three groups: the plan'
}
# The orchestrator's switch-conflict lines (from '$warn = ...' to the loop that says them), run for
# a mode and the switches given, as on a command line.
$k0 = $orchText.IndexOf('$warn = [System.Collections.Generic.List[string]]::new()'); $k1 = $orchText.IndexOf("foreach (`$w in `$warn) { Say `$w 'WARN' }")
$script:SwitchWarnBlock = $null
if ($k0 -ge 0 -and $k1 -gt $k0) { $script:SwitchWarnBlock = [scriptblock]::Create($orchText.Substring($k0, $k1 - $k0) + "`n`$warn") }
function Get-SwitchWarnings { param([string]$M, [string[]]$Given = @())
    if (-not $script:SwitchWarnBlock) { throw "the switch-conflict lines were not found in the orchestrator (from '`$warn = ...' to the loop that says them)" }
    $keep = $script:Supplied
    try {
        $script:Supplied = [System.Collections.Generic.HashSet[string]]::new([string[]]$Given)
        $Mode = $M; $Authentication = 'Negotiate'; $RemoteStageDir = 'C:\ProgramData\AccessConnectorUpdate'; $Fleet = ''
        foreach ($n in 'DryRun', 'ForceReinstall', 'SkipJavaPatch', 'SkipDomainCheck', 'Parallel', 'ParallelTenants', 'ContinueOtherTenants', 'Yes') { Set-Variable -Name $n -Value ([bool]($Given -contains $n)) }
        @(& $script:SwitchWarnBlock)
    } finally { $script:Supplied = $keep }
}
Invoke-TestCase 'repair modes with -Parallel (1.6.0): the repair modes ignore -Parallel and run one connector at a time, so a stop line there does not name it, and -ContinueOtherTenants is honoured, with no line that says it is ignored; SSH and WinRM still say -Parallel ignores it' {
    # (the start loop's harness has no PFX for a certificate repair, which runs through the same
    # start loop and health gate as a keytab repair; both modes ignore -Parallel alike: $parallelRun)
    Assert-True ($orchText.Contains("`$parallelRun = [bool](`$Parallel -and `$Mode -notin 'RepairKeytab','RepairCertificate')")) 'the -Parallel the run uses is not -Parallel outside the repair modes'
    foreach ($m in 'RepairKeytab') {
        $acct = 'tenant'
        $r = Invoke-RunLoop -LoopMode $m -RunAsKind $acct -Parallel $true -DryRun $false -Task @{ 'connector1.example.local' = 'dryfail' }
        Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local | Blocked,Skipped,Skipped,Skipped' "${m}, -Parallel: one at a time, stopped"
        Assert-Equal $r.Stops 'Stopping: connector1.example.local did not succeed (Blocked), and a real run stops at the first connector that does not: the other TENANT1 connector not yet started is left untouched. Without -ContinueOtherTenants that stops the rest of the run: the 2 connectors not yet started in the other groups are left untouched.' "${m}, -Parallel: the stop"
        $r = Invoke-RunLoop -LoopMode $m -RunAsKind $acct -Parallel $true -ContinueOtherTenants $true -DryRun $false -Task @{ 'connector1.example.local' = 'dryfail' }
        Assert-Equal "$($r.Tried) | $($r.Status)" 'connector1.example.local,connector3.example.local,connector4.example.local | Blocked,Skipped,Success,Success' "${m}, -Parallel -ContinueOtherTenants: tried and statuses"
        Assert-Equal $r.Stops 'Stopping: connector1.example.local did not succeed (Blocked), and a real run stops at the first connector that does not: the other TENANT1 connector not yet started is left untouched. The other groups go on (-ContinueOtherTenants).' "${m}, -Parallel -ContinueOtherTenants: the stop"
    }
    foreach ($m in 'RepairKeytab', 'RepairCertificate') {
        $w = Get-SwitchWarnings -M $m -Given @('Parallel', 'ContinueOtherTenants')
        Assert-True (@($w) -ccontains "[ignored] -Parallel has no effect with -Mode $m.") "${m}: -Parallel not named as ignored: $(@($w) -join ' | ')"
        Assert-True (-not (@($w) -match 'ContinueOtherTenants')) "${m}: -ContinueOtherTenants named as ignored: $(@($w) -join ' | ')"
    }
    # a keytab repair's account refused, with -Parallel given: the same rule, without -Parallel in the line
    $r = Invoke-RunLoop -LoopMode RepairKeytab -RunAsKind tenant -Parallel $true -Task @{ 'connector1.example.local' = 'refused' }
    Assert-Equal "$($r.Tried) | $($r.Stops)" ('connector1.example.local | ' + $script:StopTask) 'RepairKeytab, -Parallel, the account refused'
    foreach ($m in 'SSH', 'WinRM') {
        $w = Get-SwitchWarnings -M $m -Given @('Parallel', 'ContinueOtherTenants')
        Assert-Equal @($w | Where-Object { $_ -like '`[ignored`] -ContinueOtherTenants: with -Parallel everything starts together*' }).Count 1 "${m}: $(@($w) -join ' | ')"
        Assert-Equal @(Get-SwitchWarnings -M $m -Given @('ContinueOtherTenants')).Count 0 "${m}: -ContinueOtherTenants alone"
    }
}
Invoke-TestCase 'summary CSV (1.6.0): the rows written to it keep their eight columns, in order, whatever stopped the run (what stopped it is kept apart from the rows)' {
    $want = '"Tenant","Connector","Status","From","To","InstallerExit","PatchExit","Message"'
    try {
        $script:SecretValues.Clear(); Register-Secret 'task'
        $all = @(
            @{ Label = 'all passed'; R = (Invoke-RunLoop) },
            @{ Label = 'WinRM refused'; R = (Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' }) },
            @{ Label = 'WinRM refused, real, -Parallel'; R = (Invoke-RunLoop -Fail @{ 'connector2.example.local' = 'refused' } -DryRun $false -Parallel $true) },
            @{ Label = 'task refused over SSH'; R = (Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Task @{ 'connector1.example.local' = 'refused' }) },
            @{ Label = 'task refused over SSH, -Parallel'; R = (Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true -Task @{ 'connector1.example.local' = 'refused' }) },
            @{ Label = 'task refused over WinRM'; R = (Invoke-RunLoop -LoopMode WinRM -RunAsKind shared -Task @{ 'connector1.example.local' = 'refused' }) })
        foreach ($x in $all) {
            $r = $x.R
            Assert-Equal @($r.Rows).Count 4 "$($x.Label): rows"
            foreach ($row in $r.Rows) { Assert-Equal (@($row.PSObject.Properties.Name) -join ',') 'Tenant,Connector,Status,From,To,InstallerExit,PatchExit,Message' "$($x.Label): the columns of the row for $($row.Connector)" }
            $lines = @($r.Rows | ConvertTo-Csv -NoTypeInformation)
            Assert-Equal $lines[0] $want "$($x.Label): the CSV header"
            Assert-Equal $lines.Count 5 "$($x.Label): the CSV lines"
        }
    } finally { $script:SecretValues.Clear() }
    Assert-True ($orchText.Contains('$row = [pscustomobject]@{ Tenant=$t.Name; Connector=$x.Host; Status=''Skipped''; From=''''; To=''''; InstallerExit=''''; PatchExit=''''; Message='''' }') -and $orchText.Contains('$results | Export-Csv -LiteralPath $csv -NoTypeInformation')) 'the row or the CSV written from it changed'
    # two rows with the same values are two keys of the table that holds what stopped them
    $a = [pscustomobject]@{ Tenant = 'TENANT1'; Connector = 'connector1.example.local'; Status = 'Error' }; $b = [pscustomobject]@{ Tenant = 'TENANT1'; Connector = 'connector1.example.local'; Status = 'Error' }
    $k = @{}; $k[$a] = 'winrm'
    Assert-True ($k.ContainsKey($a) -and -not $k.ContainsKey($b) -and [string]$k[$b] -eq '') 'two rows with the same values share a key'
}
Invoke-TestCase 'domain admin account with -Parallel over SSH: a helper that ends before its task proves nothing, so the next connector under the account is waited for too' {
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true -Task @{ 'connector1.example.local' = 'ended' }
    Assert-Equal $r.Tried $script:All4 'connectors tried'
    Assert-Equal $r.Waited 'connector1.example.local,connector2.example.local,connector3.example.local' 'connectors waited for'
    Assert-Equal $r.Status 'DryRunFailed,DryRunPassed,DryRunPassed,DryRunPassed' 'statuses'
}
Invoke-TestCase 'domain admin account shared by the tenants (-RunAsCredential): waited for once; refused, it is tried on one connector, or one per group with -ParallelTenants -ContinueOtherTenants' {
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind shared -Parallel $true
    Assert-Equal $r.Tried $script:All4 '-Parallel, all started: connectors tried'
    Assert-Equal $r.Waited 'connector1.example.local' '-Parallel, all started: connectors waited for'
    $all = @{ 'connector1.example.local' = 'refused'; 'connector2.example.local' = 'refused'; 'connector3.example.local' = 'refused'; 'connector4.example.local' = 'refused' }
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind shared -Parallel $true -Task $all
    Assert-Equal $r.Tried 'connector1.example.local' '-Parallel, refused: connectors tried'
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind shared -ParallelTenants $true -Task $all
    Assert-Equal $r.Tried 'connector1.example.local' '-ParallelTenants, refused: connectors tried'
    Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' '-ParallelTenants, refused: statuses'
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind shared -ParallelTenants $true -ContinueOtherTenants $true -Task $all
    Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local' '-ParallelTenants -ContinueOtherTenants, refused: one per group'
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind shared -ParallelTenants $true
    Assert-Equal $r.Waited 'connector1.example.local' '-ParallelTenants, all started: connectors waited for'
    Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local,connector2.example.local,connector4.example.local' '-ParallelTenants, all started: connectors tried'
}
Invoke-TestCase 'domain admin account: nothing is waited for one connector at a time, or without the account' {
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant
    Assert-Equal $r.Waited '' 'one at a time: connectors waited for'
    Assert-Equal $r.Tried $script:All4 'one at a time: connectors tried'
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Task @{ 'connector1.example.local' = 'refused' }
    Assert-Equal $r.Tried 'connector1.example.local' 'one at a time, refused: connectors tried'
    Assert-Equal $r.Stops $script:StopTask 'one at a time, refused: the stop'
    $r = Invoke-RunLoop -LoopMode SSH -Parallel $true
    Assert-Equal $r.Waited '' 'no account: connectors waited for'
    Assert-Equal $r.Tried $script:All4 'no account: connectors tried'
}
Invoke-TestCase 'domain admin account with -Parallel over SSH: the helper''s output is shown whole and in order, the lines read while waiting first; its RESULT_JSON and RUNAS_TASK_STARTED lines are not shown' {
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true
    $want = @(foreach ($n in 1..4) { $h = "connector$n.example.local"; @(& $script:HelperLines $h 'started' $true) | Where-Object { -not $_.StartsWith('RESULT_JSON:') -and $_ -cne 'RUNAS_TASK_STARTED' } })
    Assert-Equal (@($r.Shown | Where-Object { $_ }) -join ' / ') ($want -join ' / ') 'the lines shown'
    Assert-True (@(& $script:HelperLines 'c1' 'started' $true) -ccontains 'RUNAS_TASK_STARTED') 'the stand-in does not write the line, so this case tests nothing'
    # one connector at a time: the lines are read by Complete-ConnectorRun alone
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant
    Assert-True (@($r.Shown) -cnotcontains 'RUNAS_TASK_STARTED' -and @($r.Shown | Where-Object { $_ -like 'RESULT_JSON:*' }).Count -eq 0) "one at a time: a line for the orchestrator is shown: $(@($r.Shown) -join ' / ')"
    Assert-Equal @($r.Shown | Where-Object { $_ -like '*The work is running on this server*' }).Count 4 'one at a time: the helper''s own message, once for each connector'
}
Invoke-TestCase 'domain admin account over WinRM: -RunAsCredential is waited for in the job''s output and a refused one leaves the others alone; the sign-in reused is not waited for' {
    $r = Invoke-RunLoop -LoopMode WinRM -RunAsKind shared -Parallel $true -Task @{ 'connector1.example.local' = 'refused' }
    Assert-Equal $r.Tried 'connector1.example.local' 'refused: connectors tried'
    Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' 'refused: statuses'
    Assert-Equal $r.Stops $script:StopTaskP 'refused: the stop'
    $r = Invoke-RunLoop -LoopMode WinRM -RunAsKind shared -Parallel $true -Task @{ 'connector1.example.local' = 'ended' }
    Assert-Equal $r.Waited 'connector1.example.local,connector2.example.local' 'ended, then started: connectors waited for'
    $r = Invoke-RunLoop -LoopMode WinRM -RunAsKind signin -Parallel $true
    Assert-Equal $r.Waited '' 'the sign-in reused: connectors waited for'
    Assert-Equal $r.Tried $script:All4 'the sign-in reused: connectors tried'
}
Invoke-TestCase 'domain admin account: the line waited for is the helper''s, said only once its task has started; the account key is set per run (static)' {
    $i = $helperText.IndexOf('Start-ScheduledTask -TaskName $taskName -ErrorAction Stop'); $j = $helperText.IndexOf('Say "The work is running on this server as a scheduled task under $RunAsUser. Its output follows."')
    Assert-True ($i -gt 0 -and $j -gt $i) 'the helper does not say the line after Start-ScheduledTask'
    # 1.6.0: RUNAS_TASK_STARTED, written as it is, between the two and nowhere else in the helper
    $k = $helperText.IndexOf("Write-Host 'RUNAS_TASK_STARTED'")
    Assert-True ($k -gt $i -and $k -lt $j -and $helperText.IndexOf("Write-Host 'RUNAS_TASK_STARTED'", $k + 1) -lt 0 -and @([regex]::Matches($helperText, 'RUNAS_TASK_STARTED')).Count -eq @([regex]::Matches($helperText, "Write-Host 'RUNAS_TASK_STARTED'")).Count + 1) 'the helper does not write RUNAS_TASK_STARTED once, as it is, after Start-ScheduledTask and before its message (its help names it too)'
    Assert-True ($helperText.Contains('$msg = Protect-Text ("Could not start the task as $RunAsUser" + '': '' +')) 'the helper''s task error is not the one waited for'
    # 1.6.0: TaskNotStarted true only where Register-ScheduledTask, given the account and its
    # password, failed: the mark set right before that call and cleared right after it, nowhere else
    Assert-True ($helperText.Contains('Message=$msg; TaskNotStarted=[bool]$accountTried })')) 'the helper''s result for a task that could not be started has no TaskNotStarted, or not from the mark'
    $iMark = $helperText.IndexOf("`$accountTried = `$true`n            Register-ScheduledTask -TaskName `$taskName -Action `$action -User `$RunAsUser -Password `$runPlain -RunLevel Highest -Force -ErrorAction Stop | Out-Null`n            `$accountTried = `$false")
    Assert-True ($iMark -gt 0 -and @([regex]::Matches($helperText, '\$accountTried = \$true')).Count -eq 1 -and @([regex]::Matches($helperText, '\$accountTried = \$false')).Count -eq 2) 'the mark is not set right around the Register-ScheduledTask that is given the password, and only there'
    Assert-Equal (Wait-RunAsTaskStart -H @{ Proc = [pscustomobject]@{ StandardOutput = [IO.StringReader]::new((@(& $script:HelperLines 'c1' 'started' $true) -join "`n")) } }) 'started' 'the helper''s line'
    Assert-Equal (Wait-RunAsTaskStart -H @{ Proc = [pscustomobject]@{ StandardOutput = [IO.StringReader]::new((@(& $script:HelperLines 'c1' 'refused' $true) -join "`n")) } }) 'refused' 'the helper''s error'
    # 1.6.0: a task not started for a reason of the server's own (TaskNotStarted false)
    Assert-Equal (Wait-RunAsTaskStart -H @{ Proc = [pscustomobject]@{ StandardOutput = [IO.StringReader]::new((@(& $script:HelperLines 'c1' 'busy' $true) -join "`n")) } }) 'own' 'the helper''s error for a reason of the server''s own'
    Assert-Equal (Wait-RunAsTaskStart -H @{ Proc = [pscustomobject]@{ StandardOutput = [IO.StringReader]::new((@(& $script:HelperLines 'c1' 'ended' $true) -join "`n")) } }) 'ended' 'another result'
    # a helper before 1.6.0: its message, and its result without the field
    Assert-Equal (Wait-RunAsTaskStart -H @{ Proc = [pscustomobject]@{ StandardOutput = [IO.StringReader]::new((@(& $script:HelperLines 'c1' 'started-old' $true) -join "`n")) } }) 'started' 'the line of a helper before 1.6.0'
    Assert-Equal (Wait-RunAsTaskStart -H @{ Proc = [pscustomobject]@{ StandardOutput = [IO.StringReader]::new((@(& $script:HelperLines 'c1' 'refused-old' $true) -join "`n")) } }) 'refused' 'the error of a helper before 1.6.0'
    Assert-Equal (Wait-RunAsTaskStart -H @{ Proc = [pscustomobject]@{ StandardOutput = [IO.StringReader]::new("only a line`n") } }) 'ended' 'no result'
    Assert-True ($orchText.Contains('$key = if ($RunAsCredential) { ''RunAsCredential'' } elseif ($Mode -eq ''WinRM'') { '''' } else { "tenant:$($t.Name)" }')) 'the account key'
    Assert-True ($orchText.Contains('$runAs[$t.Name] = @{ User = $rc.UserName; Password = $rc.Password; Key = $key }')) 'the key is not kept with the account'
}
Invoke-TestCase 'domain admin account with -Parallel over SSH: the others under an account start only after its first connector has said its task started' {
    $c = { param([string]$List) ($List -split ',' | ForEach-Object { $_ -replace '\.example\.local$', '' }) -join ',' }
    # one account per tenant: connector1, then connector2 once connector1's task has started; the same for TENANT2
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true
    Assert-Equal (& $c $r.Events) 'start:connector1,task:connector1,start:connector2,start:connector3,task:connector3,start:connector4' 'one account per tenant: the order'
    # one account for both tenants (-RunAsCredential): the rest start once connector1's task has started
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind shared -Parallel $true
    Assert-Equal (& $c $r.Events) 'start:connector1,task:connector1,start:connector2,start:connector3,start:connector4' 'one account for both: the order'
    # the first ends before its task: the next under the account is started alone and waited for
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind shared -Parallel $true -Task @{ 'connector1.example.local' = 'ended' }
    Assert-Equal (& $c $r.Events) 'start:connector1,start:connector2,task:connector2,start:connector3,start:connector4' 'the first ended early: the order'
    # refused: nothing else is started
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind shared -Parallel $true -Task @{ 'connector1.example.local' = 'refused' }
    Assert-Equal (& $c $r.Events) 'start:connector1' 'refused: the order'
}
Invoke-TestCase 'domain admin account typed per tenant with -ParallelTenants over SSH: the first connector of each tenant is waited for, the next set is not; a refused one stops the run, or its tenant with -ContinueOtherTenants' {
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -ParallelTenants $true
    Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local,connector2.example.local,connector4.example.local' 'all started: connectors tried'
    Assert-Equal $r.Waited 'connector1.example.local,connector3.example.local' 'all started: connectors waited for'
    Assert-Equal $r.Status 'DryRunPassed,DryRunPassed,DryRunPassed,DryRunPassed' 'all started: statuses'
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -ParallelTenants $true -Task @{ 'connector3.example.local' = 'refused' }
    Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local' 'TENANT2 refused: connectors tried'
    Assert-Equal $r.Status 'DryRunPassed,Error,Skipped,Skipped' 'TENANT2 refused: statuses'
    Assert-Equal $r.Stops 'Stopping: the task could not be started on connector3.example.local with the domain admin account given, so the account is not tried on the other TENANT2 connector not yet started. Without -ContinueOtherTenants that stops the rest of the run: the connector not yet started in another group is not tried.' 'TENANT2 refused: the stop'
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -ParallelTenants $true -ContinueOtherTenants $true -Task @{ 'connector3.example.local' = 'refused' }
    Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local,connector2.example.local' 'TENANT2 refused, -ContinueOtherTenants: connectors tried'
    Assert-Equal $r.Waited 'connector1.example.local,connector3.example.local' 'TENANT2 refused, -ContinueOtherTenants: connectors waited for'
}
Invoke-TestCase 'domain admin account with -Parallel and -ParallelTenants: the help and the YES warning say the first connector starts on its own, and why (static)' {
    $param = { param([string]$Flag)
        $call = @($oast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Write-UiParam' -and $n.CommandElements.Count -ge 3 -and $n.CommandElements[1].Extent.Text -eq "'$Flag'" }, $true))
        if ($call.Count -ne 1) { throw "the help has $($call.Count) lines for $Flag" }
        [string]$call[0].CommandElements[2].SafeGetValue() }
    $p = & $param '-Parallel'
    foreach ($w in 'the first Kerberos connector under each domain admin account starts on its own, a few seconds before the others', 'which start only once its task has started there', 'Why: a mistyped password tried on many connectors at once counts as many failed sign-ins and can lock the account out', 'tried once first, it costs one failed sign-in', 'the next one is tried on its own too') {
        Assert-True ($p.Contains($w)) "the -Parallel help does not say: $w" }
    $pt = & $param '-ParallelTenants'
    foreach ($w in 'As with -Parallel, the first Kerberos connector under each domain admin account (typed for a tenant, or -RunAsCredential) starts on its own, a few seconds before the others', 'could lock the account out') {
        Assert-True ($pt.Contains($w)) "the -ParallelTenants help does not say: $w" }
    Assert-True ((& $param '-ContinueOtherTenants').Contains('Ignored with -Parallel, except in the repair modes, which ignore -Parallel instead and run one connector at a time. Otherwise (one at a time or with -ParallelTenants), a -RunAsCredential that cannot start the task is tried once in each tenant.')) 'the -ContinueOtherTenants help does not say that a shared account is tried once per tenant, or that the repair modes honour it'
    Assert-True ($orchText.Contains('The first Kerberos connector under each domain admin account starts a few seconds before the others, so a mistyped domain admin password is tried once.')) 'the -Parallel YES warning does not say it'
    Assert-True ($orchText.Contains('one failure cannot stop the others, except a refused sign-in or a domain admin account that cannot start the task.')) 'the -Parallel YES warning does not name the two exceptions'
}
Invoke-TestCase 'orchestrator: a connector whose result says the passwords may be kept in an event log is collected, and the run ends by naming it and the passwords to change' {
    $r = Invoke-RunLoop -DryRun $false -Kept @{ 'connector2.example.local' = @('Security event log (event 4688)'); 'connector3.example.local' = @('PowerShell event log (module logging)', 'Security event log (event 4688)'); 'connector4.example.local' = @() }
    Assert-Equal $r.Status 'Success,Success,Success,Success' 'statuses'
    Assert-Equal $r.Kept 'connector2.example.local=Security event log (event 4688),connector3.example.local=PowerShell event log (module logging)+Security event log (event 4688)' 'collected'
    Assert-Equal (Invoke-RunLoop -DryRun $false).Kept '' 'collected when no result names a log'
    $k = @([pscustomobject]@{ Host = 'connector2.example.local'; Logs = @('Security event log (event 4688)') })
    Assert-Equal (Get-PasswordChangeAdvice $k) ("-AllowPasswordsInEventLog: the passwords given to this run may be kept in an event log on 1 connector(s):`n  connector2.example.local: Security event log (event 4688)`nChange the passwords this run used, so that what those logs keep is of no use: the configuration file, PFX, service account and proxy passwords, as this run used them.") 'the advice, command lines'
    $k += [pscustomobject]@{ Host = 'connector3.example.local'; Logs = @('PowerShell event log (module logging)') }
    $adv = Get-PasswordChangeAdvice $k
    Assert-True ($adv.StartsWith("-AllowPasswordsInEventLog: the passwords given to this run may be kept in an event log on 2 connector(s):`n  connector2.example.local: Security event log (event 4688)`n  connector3.example.local: PowerShell event log (module logging)`n")) "the advice, two: $adv"
    Assert-True ($adv.EndsWith('as this run used them, and the Windows password of the account a scheduled task ran as (-RunAsCredential, its prompt, or the WinRM sign-in), which the PowerShell event log keeps too.')) "the advice, module logging: $adv"
    $i = $orchText.IndexOf("if (`$passwordsKept.Count) { Write-UiBlank; Say (Get-PasswordChangeAdvice `$passwordsKept) 'WARN' }")
    Assert-True ($i -gt $orchText.IndexOf("Write-UiSection 'SUMMARY'") -and $i -lt $orchText.LastIndexOf('Write-AuditEntry -Outcome')) 'the advice is not given after the summary'
    Assert-True ($orchText.Contains("`$(if (`$passwordsKept.Count) { ' passwordsInEventLog=' + (@(`$passwordsKept | ForEach-Object { `$_.Host }) -join ',') } else { '' })")) 'the audit detail does not name them'
}
Invoke-TestCase 'SSH sign-in check: made by an upgrade or dry run over SSH and the two repair modes, and by no other mode' {
    $want = [ordered]@{ SSH = $true; WinRM = $false; Stage = $false; Verify = $false; RepairKeytab = $true; RepairCertificate = $true; Discover = $false }
    # since 1.5.5 -Mode is checked in the body against $script:ModeNames (no [ValidateSet], so a wrong
    # value gets the notice and the log entries); its tab completer lists the same modes
    $namesAst = @($oast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:ModeNames' }, $false))[0]
    $set = @($namesAst.Right.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { $_.Value })
    Assert-Equal (@($set | Sort-Object) -join ',') (@($want.Keys | Sort-Object) -join ',') 'the modes of -Mode'
    $modeParam = @($oast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'Mode' })[0]
    Assert-True (-not @($modeParam.Attributes | Where-Object { $_.TypeName.Name -eq 'ValidateSet' }).Count) '-Mode has a [ValidateSet] again'
    $completer = @($modeParam.Attributes | Where-Object { $_.TypeName.Name -eq 'ArgumentCompleter' })[0]
    $comp = @($completer.PositionalArguments[0].FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $n.StringConstantType -eq 'SingleQuoted' }, $true) | ForEach-Object { $_.Value })
    Assert-Equal (@($comp | Sort-Object) -join ',') (@($want.Keys | Sort-Object) -join ',') 'the modes of the -Mode completer'
    foreach ($m in $want.Keys) { Assert-True ((Test-SshSignInCheckNeeded $m) -eq $want[$m]) "mode ${m}: expected $($want[$m])" }
    Assert-True ($orchText.Contains('if (Test-SshSignInCheckNeeded $Mode) {')) 'the run does not decide with Test-SshSignInCheckNeeded'
}
Invoke-TestCase 'secrets: a double quote in any password the installer gets is refused before anything changes, with the names of those passwords' {
    $ss = { param([string]$Text) $x = [securestring]::new(); foreach ($ch in $Text.ToCharArray()) { $x.AppendChar($ch) }; $x }
    $s = @{ Cfg = (& $ss 'Made-up1Config!x'); Pfx = (& $ss 'made-up pfx (1)'); Svc = (& $ss 'Made-up/Svc=1'); Proxy = (& $ss 'made-up proxy') }
    Assert-Equal (Get-QuotedSecretProblem $s 'TENANT1') '' 'no double quote'
    Assert-Equal (Get-QuotedSecretProblem @{ Cfg = (& $ss 'x') } 'TENANT1') '' 'only the configuration file password'
    $s.Proxy = & $ss 'made"up'
    Assert-Equal (Get-QuotedSecretProblem $s 'TENANT1') "The proxy password for TENANT1 contains a double quote, which the installer's command line cannot carry. Nothing was changed." 'proxy (the message of 1.5.2)'
    $s.Proxy = & $ss 'made-up proxy'; $s.Pfx = & $ss 'Ab1"x9'
    Assert-Equal (Get-QuotedSecretProblem $s 'TENANT1') "The Kerberos PFX password for TENANT1 contains a double quote, which the installer's command line cannot carry. Nothing was changed." 'PFX'
    $s.Svc = & $ss '"made-up"'
    Assert-Equal (Get-QuotedSecretProblem $s 'TENANT1') "The Kerberos PFX and service account passwords for TENANT1 each contain a double quote, which the installer's command line cannot carry. Nothing was changed." 'PFX and service account'
    $s.Cfg = & $ss 'a"b'; $s.Proxy = & $ss '"'
    Assert-Equal (Get-QuotedSecretProblem $s 'TENANT1') "The configuration file, Kerberos PFX, service account and proxy passwords for TENANT1 each contain a double quote, which the installer's command line cannot carry. Nothing was changed." 'all four'
    Assert-Equal (Get-QuotedSecretProblem @{ Svc = (& $ss 'a"b'); Pfx = $null } 'TENANT1') "The service account password for TENANT1 contains a double quote, which the installer's command line cannot carry. Nothing was changed." 'a PFX password not asked'
    # the run asks it for every mode that runs the installer, before the empty-password check and before anything is copied
    $i = $orchText.IndexOf('$quoteProblem = Get-QuotedSecretProblem $s $t.Name'); $e = $orchText.IndexOf('Stop-Run "Empty $($names[$k]) password for $($t.Name). Nothing was changed."')
    Assert-True ($i -gt 0 -and $e -gt $i) 'the secrets block does not call Get-QuotedSecretProblem before the empty-password check'
    Assert-True ($orchText.Contains("if (`$quoteProblem) { Stop-Run `$quoteProblem 'secrets' }")) 'the problem does not stop the run'
    Assert-True (-not $orchText.Contains('if ($s.Proxy -and (ConvertTo-PlainText $s.Proxy) -match')) 'the proxy-only check is still there'
}
Invoke-TestCase 'wrapper pre-flight: a double quote in the service account or PFX password fails it, before the services are stopped' {
    $r = Test-ServiceAccount -Account 'EXAMPLE\svc-access' -Password 'Ab1"x9'
    Assert-True ((-not $r.Ok) -and $r.HardFail) "a double quote: Ok $($r.Ok), HardFail $($r.HardFail)"
    Assert-True (@($r.Messages) -contains "password contains a double quote, which the installer's command line cannot carry") "message: $($r.Messages -join ' / ')"
    Assert-True (-not (@($r.Messages) -match 'Ab1')) 'the password is in a message'
    $r = Test-ServiceAccount -Account 'EXAMPLE\svc-access' -Password 'Made-up~1'
    Assert-True ($r.Ok -and -not $r.HardFail) "another character outside the Kerberos set is still a warning only: Ok $($r.Ok), HardFail $($r.HardFail)"
    Assert-True (@($r.Messages) -match 'outside the Kerberos-allowed set') "the warning: $($r.Messages -join ' / ')"
    $r = Test-ServiceAccount -Account 'EXAMPLE\svc-access' -Password 'Made1up!'
    Assert-True ($r.Ok -and -not $r.HardFail -and -not (@($r.Messages) -match 'double quote|outside')) "a plain password: $($r.Messages -join ' / ')"
    # -Live (-ValidateServiceAccount): no domain sign-in once the offline checks have failed the
    # pre-flight. Add-Type stands in, so nothing is contacted whichever way it goes.
    function Add-Type { throw 'the live check was reached' }
    $r = Test-ServiceAccount -Account 'EXAMPLE\svc-access' -Password 'Ab1"x9' -Live
    Assert-True ((-not $r.Ok) -and $r.HardFail) "a double quote with -Live: Ok $($r.Ok), HardFail $($r.HardFail)"
    Assert-True ((@($r.Messages) -match '^live AD credential check skipped: ').Count -eq 1 -and -not (@($r.Messages) -match 'was reached|could not run')) "a double quote with -Live tried the domain: $($r.Messages -join ' / ')"
    $r = Test-ServiceAccount -Account 'EXAMPLE\svc\access' -Password 'Made1up!' -Live
    Assert-True ($r.HardFail -and (@($r.Messages) -match '^live AD credential check skipped: ').Count -eq 1 -and -not (@($r.Messages) -match 'was reached')) "an account not in DOMAIN\user format with -Live tried the domain: $($r.Messages -join ' / ')"
    $r = Test-ServiceAccount -Account 'EXAMPLE\svc-access' -Password 'Made1up!' -Live
    Assert-True ($r.Ok -and (@($r.Messages) -match 'the live check was reached').Count -eq 1 -and -not (@($r.Messages) -match 'skipped')) "a plain password with -Live did not reach the live check: $($r.Messages -join ' / ')"
    # the PFX check: refused after Test-Pfx, with the pre-flight failed, and the pre-flight comes before any service is stopped
    $pfxLine = 'elseif ($pfxPw -match ''"'') { Write-Audit -Level ERROR -Message "PFX pre-flight FAILED - the password opens the PFX, but it contains a double quote'
    $iPfx = $wrapperText.IndexOf($pfxLine); $iTest = $wrapperText.IndexOf('$pfx = Test-Pfx -Path $SslCertPath -Password $SslCertPassword')
    Assert-True ($iTest -gt 0 -and $iPfx -gt $iTest) 'the PFX pre-flight does not refuse a double quote after opening the PFX'
    Assert-True ($wrapperText.Substring($iPfx, 400) -match 'Export the PFX again with a password without one\."; \$preflightOk = \$false \}') 'the PFX refusal does not fail the pre-flight'
    $iProxy = $wrapperText.IndexOf('elseif ($proxyPw -match ''"'')'); $iSvc = $wrapperText.IndexOf('$sa = Test-ServiceAccount -Account $ServiceAccount -Password $svcPw')
    $iStop = $wrapperText.IndexOf('Stop-ConnectorServices', $wrapperText.IndexOf('# -- PRE-FLIGHT'))
    $iAbort = $wrapperText.IndexOf('elseif (-not $preflightOk) {')
    Assert-True ($iProxy -gt 0 -and $iSvc -gt 0 -and $iAbort -gt [Math]::Max($iPfx, [Math]::Max($iSvc, $iProxy)) -and $iStop -gt $iAbort) "order: PFX $iPfx, service account $iSvc, proxy $iProxy, abort on failed pre-flight $iAbort, first service stop $iStop"
    # a bare double quote in -ExtraMsiProperties fails the pre-flight too, before the abort; one written \" does not
    $iExtra = $wrapperText.IndexOf('if ($ExtraMsiProperties -match ''(?<!\\)"'') { Write-Audit -Level ERROR')
    Assert-True ($iExtra -gt 0 -and $iExtra -lt $iAbort -and $wrapperText.Substring($iExtra, 500).Contains('$preflightOk = $false }')) 'the extra MSI properties check is not in the pre-flight'
    Assert-True (('A="x' -match '(?<!\\)"') -and -not ('A=\"x y\"' -match '(?<!\\)"') -and -not ('REBOOT=ReallySuppress' -match '(?<!\\)"')) 'the double quote rule'
}
Invoke-TestCase 'wrapper pre-flight (2026-12-12): a live service account check that passed is printed at OK; one rejected, skipped, not requested or that could not run, and every other service account message, at WARN (Test-ServiceAccount gives each in its own list; the wrapper''s own pre-flight block for the service account, taken from its syntax tree, run with stand-ins for the domain and the screen)' {
    # Made up: the domain's answer. Add-Type and New-Object stand in for the domain, so nothing
    # is contacted; Write-Audit for the screen and the logs.
    $blk = $wast.Find({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses.Count -ge 1 -and $n.Clauses[0].Item1.Extent.Text -eq '$ServiceAccount -and $needServiceAccount' }, $true)
    Assert-True $blk 'the service account pre-flight block was not found in the wrapper'
    # $Answer: what the domain says ($true or $false), or 'throw' when the check cannot run
    $run = { param([string]$Password, [bool]$Live, $Answer)
        & {
            $said = [System.Collections.Generic.List[string]]::new()
            function Write-Audit { param([string]$Level, [string]$Message) $said.Add("$Level $Message") }
            function Add-Type { if ([string]$Answer -eq 'throw') { throw 'no domain controller (made up)' } }
            function New-Object {
                $o = [pscustomobject]@{ Answer = $Answer }
                $o | Add-Member -MemberType ScriptMethod -Name ValidateCredentials -Value { param($u, $p) [bool]$this.Answer }
                $o | Add-Member -MemberType ScriptMethod -Name Dispose -Value { }
                $o }
            $ServiceAccount = 'EXAMPLE\svc-access'; $needServiceAccount = $true; $svcPw = $Password; $ValidateServiceAccount = [switch]$Live; $preflightOk = $true
            . ([scriptblock]::Create($blk.Extent.Text))
            @($said)
        } }
    $ok = "OK Service account: credentials validated against domain 'EXAMPLE'"
    $cases = [ordered]@{
        'passed'                                        = @{ Pw = 'Made1up!'; Live = $true; Answer = $true; Want = @($ok, 'OK Service account pre-flight passed.') }
        'passed, with a character outside the Kerberos set' = @{ Pw = 'Made-up~1'; Live = $true; Answer = $true; Want = @('WARN Service account: password contains characters outside the Kerberos-allowed set (install may fail silently)', $ok, 'OK Service account pre-flight passed.') }
        'rejected'                                      = @{ Pw = 'Made1up!'; Live = $true; Answer = $false; Want = @("WARN Service account: domain 'EXAMPLE' rejected the credentials for 'EXAMPLE\svc-access' (wrong username or password)", 'ERROR Service account pre-flight FAILED.') }
        'skipped'                                       = @{ Pw = 'Ab1"x9'; Live = $true; Answer = $true; Want = @("WARN Service account: password contains a double quote, which the installer's command line cannot carry", 'WARN Service account: live AD credential check skipped: the checks above already fail the pre-flight, so no sign-in was attempted', 'ERROR Service account pre-flight FAILED.') }
        'could not run'                                 = @{ Pw = 'Made1up!'; Live = $true; Answer = 'throw'; Want = @('WARN Service account: live credential check could not run (no DC reachable or AccountManagement unavailable): no domain controller (made up) - deferred to installer', 'OK Service account pre-flight passed.') }
        'not requested'                                 = @{ Pw = 'Made1up!'; Live = $false; Answer = $true; Want = @('WARN Service account: live AD credential check not requested (add -ValidateServiceAccount to authenticate against the domain)', 'OK Service account pre-flight passed.') } }
    foreach ($c in $cases.Keys) {
        $o = $cases[$c]
        $got = @(& $run $o.Pw $o.Live $o.Answer)
        Assert-Equal ($got -join ' || ') ($o.Want -join ' || ') "$c, what was printed"
        foreach ($l in $got) { Assert-True (-not $l.Contains($o.Pw)) "${c}: the password is printed: $l" }
    }
    # by Test-ServiceAccount itself: the success in Passed, never in Messages; a refusal in Messages
    function Add-Type { }
    function New-Object { $o = [pscustomobject]@{}; $o | Add-Member -MemberType ScriptMethod -Name ValidateCredentials -Value { param($u, $p) $true }; $o | Add-Member -MemberType ScriptMethod -Name Dispose -Value { }; $o }
    $r = Test-ServiceAccount -Account 'EXAMPLE\svc-access' -Password 'Made1up!' -Live
    Assert-Equal "$(@($r.Passed) -join ' / ')|$(@($r.Messages) -join ' / ')|$($r.Ok)" "credentials validated against domain 'EXAMPLE'||True" 'passed: Passed, Messages and Ok'
    $r = Test-ServiceAccount -Account 'EXAMPLE\svc-access' -Password 'Made1up!'
    Assert-Equal "$(@($r.Passed).Count)|$(@($r.Messages) -join ' / ')" '0|live AD credential check not requested (add -ValidateServiceAccount to authenticate against the domain)' 'not requested: Passed and Messages'
}
Invoke-TestCase 'wrapper: nothing is Mandatory or validated by PowerShell, so the notice comes first; -AuditLog and -ErrorLog; one audit line from the finally block; ERROR lines feed the error log' {
    $bad = @(foreach ($p in $wast.ParamBlock.Parameters) { foreach ($at in $p.Attributes) {
        if ($at -is [System.Management.Automation.Language.AttributeAst] -and ($at.TypeName.Name -like 'Validate*' -or @($at.NamedArguments | Where-Object { $_.ArgumentName -in 'Mandatory', 'ParameterSetName' }).Count)) { $p.Name.VariablePath.UserPath } } })
    Assert-True ($bad.Count -eq 0) "parameters PowerShell asks for or refuses before the notice: $($bad -join ', ')"
    foreach ($n in 'AuditLog', 'ErrorLog', 'InstallerPath', 'ConfigFilePath', 'Services', 'LogPath', 'DryRun') { Assert-True (@($wast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq $n }).Count -eq 1) "no -$n" }
    Assert-True ([regex]::IsMatch($wrapperText, '\nInitialize-UiStyle\r?\nShow-LaunchNotice\r?\nif \(\$Help\) \{')) 'the notice does not come right after the style is set, before -Help'
    Assert-True ($wrapperText.Contains("if (`$Level -eq 'ERROR' -and -not `$NoErrorLog) { Write-ErrorEntry")) 'an ERROR line does not go to the error log'
    Assert-True ([regex]::IsMatch($wrapperText, "finally \{[\s\S]*Write-AuditEntry -Outcome 'SUCCESS'[\s\S]*Write-AuditEntry -Outcome 'FAILED'[^\n]*\r?\n\}\r?\n\r?\nexit \`$exitCode")) 'the audit line is not written at the end of the finally block'
    # the per-run log keeps its name, so the helper still finds a dry run's note in it
    Assert-True ($wrapperText.Contains('$script:AuditLogPath = Join-Path $LogPath "AccessConnector_Audit_$stamp.log"') -and $wrapperText.Contains('Write-Audit -Level WARN -Message "DRY RUN note: $realRunNote"')) 'the per-run log or its DRY RUN note changed'
}
Invoke-TestCase 'wrapper: the switch report says nothing for what the helper passes, and names each contradiction' {
    $f = $wast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Get-SwitchConflict' }, $true)
    Assert-True $f 'the wrapper has no Get-SwitchConflict'
    . ([scriptblock]::Create($f.Extent.Text))
    $ss = [securestring]::new()
    $common = @{ InstallerPath = 'C:\x\inst.exe'; ConfigFilePath = 'C:\x\t1.json'; ConfigFilePassword = $ss; LogPath = 'C:\x\Logs'; ExtraMsiProperties = 'REBOOT=ReallySuppress' }
    $kas = @('DirectorySyncService', 'UserAuthService', 'KerberosAuthService', 'VirtualAppService')
    # what the helper's splat holds (Invoke-ConnectorUpgradeLocal.ps1): each password only with its partner
    # switch, -ValidateServiceAccount only with -ServiceAccount and Kerberos Auth or Virtual App
    $helperCalls = @(
        @{ S = @('DirectorySyncService', 'UserAuthService'); B = @{} },
        @{ S = @('DirectorySyncService', 'UserAuthService'); B = @{ DryRun = $true; TrustStoreCertsPath = 'C:\x\TrustedCerts'; SyslogHost = 'syslog.example.local:514'; InstallerVersion = '1.2.3.4' } },
        @{ S = $kas; B = @{ SslCertPath = 'C:\x\c.pfx'; SslCertPassword = $ss; ServiceAccount = 'EXAMPLE\svc-access'; ServiceAccountPassword = $ss; ValidateServiceAccount = $true } },
        @{ S = $kas; B = @{ SslCertPath = 'C:\x\c.pfx'; SslCertPassword = $ss; ServiceAccount = 'EXAMPLE\svc-access'; DryRun = $true } },
        @{ S = @('VirtualAppService'); B = @{ ServiceAccount = 'EXAMPLE\svc-access'; ServiceAccountPassword = $ss; ValidateServiceAccount = $true } },
        @{ S = @('UserAuthService'); B = @{ ProxyHost = 'proxy.example.local'; ProxyPort = 3128; ProxyUser = 'proxyuser'; ProxyPassword = $ss; NonProxyHosts = 'a|b'; InstallDir = 'D:\Apps'; EnableFips = $true; UserAuthPort = 8091 } },
        @{ S = $kas; B = @{ ServiceAccount = 'EXAMPLE\svc-access'; ServiceAccountPassword = $ss; ForceReinstall = $true; KerberosAuthPort = 8443 }; A = 'forcereinstall' })
    foreach ($c in $helperCalls) {
        $b = @{} + $common; foreach ($k in $c.B.Keys) { $b[$k] = $c.B[$k] }; $b.Services = $c.S
        $r = @(Get-SwitchConflict -Bound $b -Services $c.S -Action $c.A)
        Assert-True ($r.Count -eq 0) "a call the helper makes got: $($r -join ' / ')"
    }
    $want = @(
        @{ S = @('UserAuthService'); B = @{ SslCertPassword = $ss }; M = '[ignored] -SslCertPassword: there is no -SslCertPath, so there is no PFX to open.' },
        @{ S = @('UserAuthService'); B = @{ ServiceAccountPassword = $ss }; M = '[ignored] -ServiceAccountPassword: there is no -ServiceAccount.' },
        @{ S = @('UserAuthService'); B = @{ ServiceAccount = 'EXAMPLE\svc-access' }; M = '[ignored] -ServiceAccount: neither Kerberos Auth nor Virtual App is selected, so the account and its password are not used.' },
        @{ S = @('KerberosAuthService'); B = @{}; M = '[note] Kerberos Auth or Virtual App is selected without -ServiceAccount: Kerberos initialization will fail after the install until a domain account is set.' },
        @{ S = @('UserAuthService'); B = @{ ValidateServiceAccount = $true }; M = '[ignored] -ValidateServiceAccount: there is no -ServiceAccount to check.' },
        @{ S = @('UserAuthService'); B = @{ ProxyPassword = $ss }; M = '[ignored] -ProxyPassword: there is no -ProxyUser.' },
        @{ S = @('UserAuthService'); B = @{ ProxyPort = 3128; NonProxyHosts = 'a|b' }; M = '[note] -ProxyPort, -NonProxyHosts need -ProxyHost: without it the proxy is not turned on, and the pre-flight fails.' },
        @{ S = @('UserAuthService'); B = @{ ShowInstallerUI = $true; DryRun = $true }; M = '[ignored] -ShowInstallerUI: -DryRun runs no installer.' },
        @{ S = @('UserAuthService'); B = @{ SkipKeytab = $true }; M = '[ignored] -SkipKeytab: Kerberos Auth is not selected, so there is no keytab step.' },
        @{ S = $kas; B = @{ ServiceAccount = 'EXAMPLE\svc-access'; SkipKeytab = $true; DryRun = $true }; M = '[ignored] -SkipKeytab: -DryRun runs no installer, so there is no keytab step to skip.' },
        @{ S = @('UserAuthService'); B = @{ VirtualAppPort = 8009 }; M = '[note] -VirtualAppPort: Virtual App is not selected; the port is still passed to the installer.' },
        @{ S = @('UserAuthService'); B = @{ SslCertPath = 'C:\x\c.pfx'; SslCertPassword = $ss }; M = '[note] -SslCertPath: the PFX is for the Kerberos Auth service, which is not selected; it is still checked and passed to the installer.' },
        @{ S = @('UserAuthService'); B = @{ ForceReinstall = $true }; A = 'upgrade'; M = "[note] -ForceReinstall acts only on a connector already on the installer's version; the version gate chose an upgrade." })
    foreach ($c in $want) {
        $b = @{} + $common; foreach ($k in $c.B.Keys) { $b[$k] = $c.B[$k] }
        Assert-Equal (@(Get-SwitchConflict -Bound $b -Services $c.S -Action $c.A) -join ' / ') $c.M ("with " + (@($c.B.Keys) -join ', '))
    }
    Assert-Equal (@(Get-SwitchConflict -Bound @{ Help = $true; InstallerPath = 'x'; DryRun = $true; Verbose = $true } -HelpOnly) -join ' / ') '[ignored] -DryRun, -InstallerPath: -Help only shows the help; nothing is checked or run.' '-Help with others'
    Assert-Equal @(Get-SwitchConflict -Bound @{ Help = $true } -HelpOnly).Count 0 '-Help alone'
    Assert-Equal @(Get-SwitchConflict -Bound @{ SkipKeytab = [switch]$false; VirtualAppPort = 0; SslCertPassword = $null; ServiceAccount = '' } -Services @('UserAuthService')).Count 0 'values that are not set'
}
Invoke-TestCase 'wrapper (run offline): the notice first in every mode; a missing or wrong item, or a -LogPath that is a file, stops before any check (exit 1, 2) with one audit line each, header once, and the errors in the error log' {
    $d = Join-Path ([IO.Path]::GetTempPath()) ('acu-test-wrapper-' + $PID)
    $null = New-Item -ItemType Directory -Force -Path $d
    # standard input is redirected, as over SSH: nothing is asked
    $run = { param([string[]]$A)
        $o = @('' | & pwsh -NoLogo -NoProfile -File $wrapper @A 2>&1 | ForEach-Object { [string]$_ })
        [pscustomobject]@{ Exit = $LASTEXITCODE; Text = ($o -join "`n"); Lines = @($o | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim() }) } }
    $notice = 'UNSUPPORTED - provided "AS IS", NO WARRANTY. Use at your own risk. Neither'
    try {
        $logs = Join-Path $d 'logs'; $auditDir = Join-Path $d 'audit'; $auditArg = $auditDir + [IO.Path]::DirectorySeparatorChar
        $audit = Join-Path $auditDir 'Install-AccessConnector-audit.log'; $errs = Join-Path $logs 'Install-AccessConnector-errors.log'
        $cfgFile = Join-Path $d 't1.json'; Set-Content -LiteralPath $cfgFile -Value '{}'
        # -Help: the notice, the banner, then the house standard's sections; no log
        $r = & $run @('-Help')
        Assert-True ($r.Exit -eq 0 -and $r.Lines[0] -ceq $notice) "-Help: exit $($r.Exit), first line '$($r.Lines[0])'"
        Assert-True ($r.Lines[2] -match '^Install-AccessConnector\.ps1  v\d+\.\d+\.\d+$') "-Help: the banner is '$($r.Lines[2])'"
        foreach ($s in 'LEGAL DISCLAIMER - UNSUPPORTED, USE AT YOUR OWN RISK', 'SYNOPSIS', 'DESCRIPTION', 'PARAMETERS', 'EXAMPLES', 'OUTPUT', 'LOGGING', 'REQUIREMENTS', 'ABOUT', 'DOCUMENTATION') { Assert-True ($r.Lines -ccontains $s) "-Help has no $s section" }
        Assert-True (-not @($r.Lines | Where-Object { $_ -like '`[ignored]*' }).Count -and $r.Text -notmatch '\x1b') '-Help alone names something ignored, or is coloured when redirected'
        Assert-True (@($r.Lines | Where-Object { $_ -match '^-AuditLog <path> ' -or $_ -match '^-ErrorLog <path> ' }).Count -eq 2) '-AuditLog and -ErrorLog are not in the help'
        # -Help with other parameters: the notice, what it ignores, then the help
        $r = & $run @('-Help', '-DryRun', '-InstallerPath', 'x.exe')
        Assert-True ($r.Exit -eq 0 -and $r.Lines[0] -ceq $notice -and $r.Lines[2] -ceq '[ignored] -DryRun, -InstallerPath: -Help only shows the help; nothing is checked or run.') "-Help with others: exit $($r.Exit): $($r.Lines[0..3] -join ' | ')"
        # nothing given and no console to ask on: each required item named, exit 1, nothing started
        $r = & $run @('-LogPath', $logs, '-AuditLog', $auditArg)
        Assert-True ($r.Exit -eq 1 -and $r.Lines[0] -ceq $notice) "no items: exit $($r.Exit), first line '$($r.Lines[0])'"
        foreach ($m in '-InstallerPath is required', '-ConfigFilePath is required', '-Services is required') { Assert-True ($r.Text.Contains($m)) "not said: $m" }
        Assert-True ($r.Text -notmatch 'Supply values|Running pre-flight|Planned action') "PowerShell asked, or work started: $($r.Text)"
        Assert-True (@(Get-ChildItem -LiteralPath $logs -Filter 'AccessConnector_Audit_*.log').Count -eq 0) 'a run log was made for a run that did not start'
        # wrong items: a missing installer and an unknown service, in one comma-separated item as powershell -File passes it
        $r = & $run @('-InstallerPath', (Join-Path $d 'missing.exe'), '-ConfigFilePath', $cfgFile, '-Services', 'Bogus,userauthservice', '-LogPath', $logs, '-AuditLog', $auditArg)
        Assert-True ($r.Exit -eq 1 -and $r.Lines[0] -ceq $notice -and $r.Text.Contains('-InstallerPath: file not found:') -and $r.Text.Contains('-Services: unknown service name(s): Bogus.') -and -not $r.Text.Contains('-ConfigFilePath')) "wrong items: exit $($r.Exit): $($r.Text)"
        # -LogPath a file: exit 2, with the audit line and the error log named by the switches
        $file = Join-Path $d 'afile.txt'; Set-Content -LiteralPath $file -Value 'x'
        $el = Join-Path (Join-Path $d 'errors') 'run.log'
        $r = & $run @('-InstallerPath', $file, '-ConfigFilePath', $cfgFile, '-Services', 'UserAuthService', '-LogPath', $file, '-AuditLog', $auditArg, '-ErrorLog', $el)
        Assert-True ($r.Exit -eq 2 -and $r.Lines[0] -ceq $notice -and $r.Text.Contains('-LogPath must be a folder. A file path was supplied:')) "-LogPath a file: exit $($r.Exit): $($r.Text)"
        # the audit log: made in the folder given (created), appended, its header once, one line per run
        $al = @(Get-Content -LiteralPath $audit)
        Assert-True ($al.Count -eq 4 -and $al[0] -like '# Install-AccessConnector.ps1 audit log - append only - created *' -and @($al | Where-Object { $_ -like '#*' }).Count -eq 1) "audit log: $($al -join ' | ')"
        foreach ($i in 1, 2) { Assert-True ($al[$i] -match '^time=\S+ user=\S* host=\S+ script=Install-AccessConnector\.ps1 version=\d+\.\d+\.\d+ outcome=FAILED stage=parameters mode=Install exit=1 ' -and $al[$i] -notmatch 'runLog=') "audit line ${i}: $($al[$i])" }
        Assert-True ($al[3] -match ' outcome=FAILED stage=logpath mode=Install exit=2 ' -and $al[3] -match 'detail="-LogPath must be a folder') "audit line 3: $($al[3])"
        # the error log: made at the first error, its header once, each error with its stage
        $ev = @(Get-Content -LiteralPath $errs)
        Assert-True ($ev[0] -like '# Install-AccessConnector.ps1 error log - created *' -and @($ev | Where-Object { $_ -like '#*' }).Count -eq 1 -and @($ev | Where-Object { $_ -match ' \[ERROR\] \[parameters\] -' }).Count -eq 5) "error log: $($ev -join ' | ')"
        Assert-True ((Get-Content -Raw -LiteralPath $el) -match '\[ERROR\] \[logpath\] -LogPath must be a folder') 'the -ErrorLog file'
        # the default names match none that the fleet helper reads or picks by name, and end in .log
        foreach ($n in (Split-Path -Leaf $audit), (Split-Path -Leaf $errs)) {
            foreach ($p in 'AccessConnector_Audit_*', 'AccessConnector_MSI_*', 'AccessConnector_Uninstall_*', 'keytab-console_*', 'run-keytab_*', 'task-console_*', 'connector-upgrade-*') { Assert-True ($n -notlike $p) "$n matches $p" }
            Assert-True ($n -like '*.log') "$n does not end in .log"
        }
    } finally { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'helper: a double quote in a password typed on the connector stops the run there, before a -Schedule job is booked' {
    $ss = { param([string]$Text) $x = [securestring]::new(); foreach ($ch in $Text.ToCharArray()) { $x.AppendChar($ch) }; $x }
    Assert-True (Test-SecretHasQuote (& $ss 'Ab1"x9')) 'a double quote not found'
    Assert-True (Test-SecretHasQuote (& $ss '"')) 'a lone double quote not found'
    Assert-True (-not (Test-SecretHasQuote (& $ss "made-up pass'word"))) 'a password without one refused'
    Assert-True (-not (Test-SecretHasQuote ([securestring]::new()))) 'an empty password refused here (the empty-password check names it)'
    Assert-True (-not (Test-SecretHasQuote $null)) 'no password refused here'
    # each password is checked when the empty-password check asks for it, and the run stops with the names
    foreach ($l in @("if (Test-SecretHasQuote `$ConfigFilePassword) { `$quotedOnes += 'configuration file' }",
                     "if (`$job.Pfx -and (Test-SecretHasQuote `$SslCertPassword)) { `$quotedOnes += 'Kerberos PFX' }",
                     "if (`$needSvc -and `$job.ServiceAccount -and (Test-SecretHasQuote `$ServiceAccountPassword)) { `$quotedOnes += 'service account' }",
                     "if (`$needProxy -and (Test-SecretHasQuote `$ProxyPassword)) { `$quotedOnes += 'proxy' }",
                     "if (`$quotedOnes.Count) { Write-ErrorEntry ('Password with a double quote, which the installer''s command line cannot carry: ' + (`$quotedOnes -join ', ') + '. Nothing was changed.') 'secrets'; Write-AuditEntry 'FAILED' 'secrets'; exit 1 }")) {
        Assert-True ($helperText.Contains($l)) "not in the helper: $l"
    }
    # in the same block as the empty-password check (upgrades, not the repairs), after it, and before
    # the run-as task and the -Schedule block that writes secrets.dat
    $parentIf = { param($Left) $a = @($hast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Operator -eq 'Equals' -and $n.Left.Extent.Text -eq $Left }, $true))
        if ($a.Count -ne 1) { return $null }; $n = $a[0].Parent; while ($n -and -not ($n -is [System.Management.Automation.Language.IfStatementAst])) { $n = $n.Parent }; $n }
    $qIf = & $parentIf '$quotedOnes'; $eIf = & $parentIf '$emptyOnes'
    Assert-True ($qIf -and $eIf -and [object]::ReferenceEquals($qIf, $eIf) -and $qIf.Clauses[1].Item1.Extent.Text -eq '-not $RepairKeytab') 'the double-quote check is not in the block of the empty-password check'
    $iEmpty = $helperText.IndexOf('if ($emptyOnes.Count) {'); $iQuote = $helperText.IndexOf('if ($quotedOnes.Count) {')
    $iRunAs = $helperText.IndexOf('$scheduleRun = [bool]$Schedule')
    $sIf = @($hast.FindAll({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -eq '$Schedule' }, $true))
    Assert-True ($iEmpty -gt 0 -and $iQuote -gt $iEmpty -and $iRunAs -gt $iQuote -and $sIf.Count -eq 1 -and $sIf[0].Extent.StartOffset -gt $iRunAs) "order: empty $iEmpty, double quote $iQuote, run-as $iRunAs, -Schedule $($sIf.Extent.StartOffset)"
}
Invoke-TestCase 'helper: the command line of a task, and the self-deleting task argument (exact text)' {
    $inner = Get-TaskCommand -ScriptPath 'C:\ProgramData\AccessConnectorUpdate\Invoke-ConnectorUpgradeLocal.ps1' -JobFile 'C:\ProgramData\AccessConnectorUpdate\job.json' -SecretsFile 'C:\ProgramData\AccessConnectorUpdate\secrets.dat'
    Assert-Equal $inner 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\ProgramData\AccessConnectorUpdate\Invoke-ConnectorUpgradeLocal.ps1" -JobFile "C:\ProgramData\AccessConnectorUpdate\job.json" -SecretsFile "C:\ProgramData\AccessConnectorUpdate\secrets.dat"' 'job'
    Assert-Equal (Get-TaskCommand -ScriptPath 'C:\S\h.ps1' -JobFile 'C:\S\job.json' -SecretsFile 'C:\S\secrets.dat' -SkipDomainCheck -AuditLog 'C:\Logs\audit.log' -ErrorLog 'C:\Logs\errors.log') 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\S\h.ps1" -JobFile "C:\S\job.json" -SecretsFile "C:\S\secrets.dat" -SkipDomainCheck -AuditLog "C:\Logs\audit.log" -ErrorLog "C:\Logs\errors.log"' 'job with -SkipDomainCheck and the logs'
    Assert-Equal (Get-TaskCommand -ScriptPath 'C:\S\h.ps1' -Extra ' -RepairKeytab -CheckOnly') 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\S\h.ps1" -RepairKeytab -CheckOnly' 'keytab check'
    Assert-Equal (Get-SelfDeletingTaskArgument -Inner $inner -ConsoleLog 'C:\ProgramData\AccessConnectorUpdate\Logs\task-console_20261124_2230.log' -TaskName 'AccessConnectorUpgrade') ('/s /c "' + $inner + ' < NUL > "C:\ProgramData\AccessConnectorUpdate\Logs\task-console_20261124_2230.log" 2>&1 & schtasks.exe /Delete /TN "AccessConnectorUpgrade" /F >NUL 2>&1"') 'task argument'
    Assert-Equal (Get-SelfDeletingTaskArgument -Inner 'run' -ConsoleLog 'C:\L\c.log' -TaskName 'T') '/s /c "run < NUL > "C:\L\c.log" 2>&1 & schtasks.exe /Delete /TN "T" /F >NUL 2>&1"' 'task argument, literal'
}
Invoke-TestCase 'helper, -Schedule (by the syntax tree): checks before secrets.dat, a self-deleting cmd.exe action, a trigger that expires, -DeleteExpiredTaskAfter' {
    $ifs = @($hast.FindAll({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -eq '$Schedule' }, $true))
    Assert-True ($ifs.Count -eq 1) "blocks if (`$Schedule): $($ifs.Count)"
    $body = $ifs[0].Clauses[0].Item2
    $cmds = @($body.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))
    $named = { param([string]$Name) @($cmds | Where-Object { $_.GetCommandName() -eq $Name }) }
    $assigned = { param([string]$Left) @($body.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq $Left }, $true)) }
    $reg = @(& $named 'Register-ScheduledTask')
    Assert-True ($reg.Count -eq 1 -and $reg[0].Extent.Text -match ' -Settings \$settings ') "Register-ScheduledTask without -Settings `$settings: $($reg.Extent.Text)"
    $set = @(& $assigned '$settings')
    Assert-True ($set.Count -eq 1 -and $set[0].Right.Extent.Text -match '^New-ScheduledTaskSettingsSet -DeleteExpiredTaskAfter ') "settings: $($set.Right.Extent.Text)"
    Assert-True (@(& $assigned '$trigger.EndBoundary').Count -eq 1) 'the trigger has no EndBoundary'
    $act = @(& $named 'New-ScheduledTaskAction')
    Assert-True ($act.Count -eq 1 -and $act[0].Extent.Text -match "-Execute 'cmd\.exe' -Argument \(Get-SelfDeletingTaskArgument -Inner \`$inner ") "action: $($act.Extent.Text)"
    $inner = @(& $assigned '$inner')
    Assert-True ($inner.Count -eq 1 -and $inner[0].Right.Extent.Text -match '^Get-TaskCommand .*-JobFile \$JobFile .*-SkipDomainCheck:\$SkipDomainCheck -AuditLog \$script:TaskAuditLog -ErrorLog \$script:TaskErrorLog$') "inner: $($inner.Right.Extent.Text)"
    $checks = @(& $named 'Get-ScheduleProblem'); $write = @(& $named 'Set-Content')
    Assert-True ($checks.Count -eq 2 -and $write.Count -ge 1 -and @($write | Where-Object { $_.Extent.StartOffset -lt $checks[1].Extent.StartOffset }).Count -eq 0 -and $checks[1].Extent.StartOffset -gt (& $named 'Read-UiSecret')[0].Extent.StartOffset) 'the checks are not made before secrets.dat is written, and again after the password prompt'
    # one construction of the self-deleting argument, used by the run-as task and by -Schedule
    Assert-True (@([regex]::Matches($helperText, 'schtasks\.exe /Delete')).Count -eq 1) 'the delete command is written in more than one place'
    Assert-True (@($hast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Get-SelfDeletingTaskArgument' }, $true)).Count -eq 2) 'the run-as task and -Schedule do not both use Get-SelfDeletingTaskArgument'
    Assert-True ($helperText.Contains('$JobFile = (Resolve-Path -LiteralPath $JobFile).ProviderPath')) 'the job file is not made a full path'
}
Invoke-TestCase 'helper, -Schedule (by the syntax tree, #11): secrets.dat has machine-scope protection, no ConvertFrom-SecureString, access restricted, removed on failure; the error names the step' {
    $body = @($hast.FindAll({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -eq '$Schedule' }, $true))[0].Clauses[0].Item2
    $cmds = @($body.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))
    $named = { param([string]$Name) @($cmds | Where-Object { $_.GetCommandName() -eq $Name }) }
    Assert-True (@(& $named 'ConvertFrom-SecureString').Count -eq 0) 'the -Schedule block still uses ConvertFrom-SecureString (user-scope protection, refused in an SSH key session)'
    $prot = @(& $named 'Protect-MachineText')
    Assert-True ($prot.Count -eq 4) "Protect-MachineText calls (Cfg, Pfx, Svc, Proxy): $($prot.Count)"
    $hash = @($body.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$o' -and $n.Right.Extent.Text -match '^@\{' }, $true))
    Assert-True ($hash.Count -eq 1 -and $hash[0].Right.Extent.Text -match "Scope = 'Machine'" -and $hash[0].Right.Extent.Text -match 'Cfg = \(Protect-MachineText ') "the secrets are not marked Scope = 'Machine': $($hash.Right.Extent.Text)"
    $write = @(& $named 'Set-Content'); $acl = @($cmds | Where-Object { $_.GetCommandName() -eq 'icacls.exe' })
    Assert-True ($write.Count -eq 2 -and $acl.Count -eq 1 -and $write[0].Extent.StartOffset -lt $acl[0].Extent.StartOffset -and $acl[0].Extent.StartOffset -lt $write[1].Extent.StartOffset) 'secrets.dat is not made empty, restricted with icacls, then written'
    Assert-True ($acl[0].Extent.Text -match "/inheritance:r /grant:r '\*S-1-5-32-544:F' '\*S-1-5-18:F'") "icacls: $($acl.Extent.Text)"
    Assert-True ($prot[-1].Extent.StartOffset -lt $write[0].Extent.StartOffset) 'the passwords are protected after the file is written'
    $catch = @($hast.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] -and $n.Extent.StartOffset -gt $body.Extent.StartOffset -and $n.Extent.EndOffset -le $body.Extent.EndOffset }, $true))[0].CatchClauses[0].Body.Extent.Text
    Assert-True ($catch.Contains('Could not protect the passwords for the scheduled task') -and $catch.Contains('Could not write the secrets file') -and $catch.Contains('Could not register the scheduled task') -and $catch.Contains("'Not scheduled'")) 'the error does not name the step that failed'
    Assert-True ($catch -match 'if \(\$madeSecrets\) \{\s*Remove-Item -LiteralPath \$sfPath') 'secrets.dat is not removed when a later step fails'
    # an earlier -Schedule's secrets.dat (its task may still be pending) is moved aside before the
    # new file is made, deleted only after the new task is registered, and put back on failure
    $mv = @(& $named 'Move-Item'); $reg = @(& $named 'Register-ScheduledTask')
    $bakRm = @(& $named 'Remove-Item' | Where-Object { $_.Extent.Text -match '-LiteralPath \$bakPath' })
    Assert-True ($mv.Count -ge 1 -and $mv[0].Extent.Text -match '-LiteralPath \$sfPath -Destination \$bakPath' -and $mv[0].Extent.StartOffset -lt $write[0].Extent.StartOffset) "the earlier secrets.dat is not moved aside before the new one is made: $($mv.Extent.Text)"
    Assert-True ($bakRm.Count -eq 1 -and $bakRm[0].Extent.StartOffset -gt $reg[0].Extent.StartOffset) 'the earlier secrets.dat is not deleted only after the new task is registered'
    Assert-True ($catch -match 'Move-Item -LiteralPath \$bakPath -Destination \$sfPath') 'the earlier secrets.dat is not put back when this run fails'
    $steps = @($body.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$step' }, $true) | ForEach-Object { $_.Right.Extent.Text })
    Assert-Equal ($steps -join ',') "'check','lock','check','protect','write','register'" 'the steps, in order (1.5.3: the folder locked after the account check, before the password)'
    # the reader: a Machine-scope file is read with Unprotect-MachineText, and deleted before it is decrypted
    $rd = $helperText.IndexOf('$sf = Get-Content -Raw -LiteralPath $SecretsFile | ConvertFrom-Json')
    $rm = $helperText.IndexOf('Remove-Item -LiteralPath $SecretsFile -Force', [Math]::Max($rd, 0))
    $mc = $helperText.IndexOf("if (`$sf.Scope -eq 'Machine') {", [Math]::Max($rd, 0))
    $un = $helperText.IndexOf('ConvertTo-SecureString (Unprotect-MachineText $sf.Cfg) -AsPlainText -Force', [Math]::Max($rd, 0))
    Assert-True ($rd -gt 0 -and $rm -gt $rd -and $mc -gt $rm -and $un -gt $mc) 'the -SecretsFile reader does not delete the file, then read a Machine-scope file with Unprotect-MachineText'
}
Invoke-TestCase 'helper, -Schedule (by the syntax tree, #12): the task runs as the chosen account with highest privileges; a local account for a Kerberos job is refused before anything is written' {
    $body = @($hast.FindAll({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -eq '$Schedule' }, $true))[0].Clauses[0].Item2
    $cmds = @($body.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))
    $named = { param([string]$Name) @($cmds | Where-Object { $_.GetCommandName() -eq $Name }) }
    $reg = @(& $named 'Register-ScheduledTask')
    Assert-True ($reg.Count -eq 1 -and $reg[0].Extent.Text -match ' -User \$acct -Password \$plain -RunLevel Highest ') "Register-ScheduledTask: $($reg.Extent.Text)"
    $acctSet = @($body.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$acct' }, $true) | ForEach-Object { $_.Right.Extent.Text })
    Assert-True ($acctSet -contains '([string]$RunAsUser).Trim()' -and $acctSet -contains '$typed' -and $acctSet -contains '$offer') "the account is not -RunAsUser, the answer, or the signed-in account: $($acctSet -join ' | ')"
    Assert-True (@($acctSet | Where-Object { $_ -match 'GetCurrent' }).Count -eq 0) 'the account is still taken straight from the signed-in account'
    $ask = @(& $named 'Read-UiLine')
    Assert-True ($ask.Count -eq 1 -and $ask[0].Extent.Text -eq 'Read-UiLine $q') "the account question: $($ask.Extent.Text)"
    Assert-True ($body.Extent.Text.Contains("`$q = 'Account the scheduled job runs as (DOMAIN\user)'")) 'the account question text'
    $nd = @($body.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$needsDomain' }, $true))
    Assert-True ($nd.Count -eq 1 -and $nd[0].Right.Extent.Text -eq "('KerberosAuthService' -in @(`$job.Services))") "a Kerberos job: $($nd.Right.Extent.Text)"
    $chk = @(& $named 'Get-ScheduleAccountProblem' | Where-Object { $_.Extent.Text -match '-Account \$acct ' })
    $first = @(@(& $named 'Set-Content') + @($cmds | Where-Object { $_.GetCommandName() -eq 'icacls.exe' }) + @(& $named 'Register-ScheduledTask') + @(& $named 'Protect-MachineText') + @(& $named 'Read-UiSecret') | Sort-Object { $_.Extent.StartOffset })[0]
    Assert-True ($chk.Count -eq 1 -and $chk[0].Extent.Text -match '-NeedsDomain \$needsDomain' -and $chk[0].Extent.StartOffset -lt $first.Extent.StartOffset) 'the account is not checked before its password is asked and anything is written'
    $after = $body.Extent.Text.Substring($chk[0].Extent.EndOffset - $body.Extent.StartOffset, 40)
    Assert-True ($after -match '^\s*\$why = |^\s*if \(\$why\) \{ throw \$why \}') "a refused account does not stop the block: $after"
    $say = @(& $named 'Say' | Where-Object { $_.Extent.Text -match 'Task Scheduler keeps the Windows password of \$acct until the task deletes itself' })
    Assert-True ($say.Count -eq 1 -and $say[0].Extent.StartOffset -lt @(& $named 'Read-UiSecret')[0].Extent.StartOffset) 'it is not said, before the password is asked, that Task Scheduler keeps the password until the task deletes itself'
    # -Schedule with -RunAsUser is no longer refused, and then does not start the run-as task now
    Assert-True ($helperText.Contains("if (`$Schedule -and `$RunAsTask) {") -and -not $helperText.Contains('if ($Schedule -and ($RunAsUser -or $RunAsTask))')) 'the -Schedule/-RunAsUser conflict is still there, or the -RunAsTask one is gone'
    Assert-True ($helperText.Contains('if (($RunAsTask -or $RunAsUser) -and -not $RepairCertificate -and -not $scheduleRun) {') -and $helperText.Contains('$scheduleRun = [bool]$Schedule -and -not ($RepairKeytab -or $RepairCertificate)')) 'with -Schedule, -RunAsUser would start the run-as task now'
}
Invoke-TestCase 'helper, -Schedule account (#12): a local account is refused for a Kerberos job, a domain account is not; a built-in account is always refused' {
    $local = @('administrator', '.\administrator', 'CONNECTOR1\administrator', 'connector1\admin', '\admin', 'NT AUTHORITY\admin', 'BUILTIN\Administrators', 'admin@example.local')
    foreach ($a in $local) {
        $m = Get-ScheduleAccountProblem -Account $a -NeedsDomain $true -Computer 'CONNECTOR1'
        Assert-True ($m -like "$a is not a domain account. This job includes the Kerberos Auth service*give the account as DOMAIN\user") "a local account for a Kerberos job, ${a}: '$m'"
        Assert-Equal (Get-ScheduleAccountProblem -Account $a -NeedsDomain $false -Computer 'CONNECTOR1') '' "a local account for a job without Kerberos, $a"
    }
    foreach ($a in 'EXAMPLE\svc-access', 'EXAMPLE\admin', ' EXAMPLE\admin ') {
        Assert-Equal (Get-ScheduleAccountProblem -Account $a -NeedsDomain $true -Computer 'CONNECTOR1') '' "a domain account, $a"
    }
    foreach ($a in 'SYSTEM', 'NT AUTHORITY\SYSTEM', 'nt authority\network service', 'LocalSystem') {
        foreach ($nd in $true, $false) { Assert-True ((Get-ScheduleAccountProblem -Account $a -NeedsDomain $nd -Computer 'CONNECTOR1') -like '*is a built-in service account*') "a built-in account, $a ($nd)" }
    }
    Assert-Equal (Get-ScheduleAccountProblem -Account '' -NeedsDomain $false -Computer 'CONNECTOR1') 'no account was given for the scheduled job' 'no account'
    Assert-Equal (Get-ScheduleAccountProblem -Account '   ' -NeedsDomain $true -Computer 'CONNECTOR1') 'no account was given for the scheduled job' 'blank account'
}
Invoke-TestCase 'helper, -Schedule: a time that has passed, and a task of that name that is running, are refused; a later time is not' {
    $state = $null
    function Get-ScheduledTask { [CmdletBinding()] param([string]$TaskName) if ($state) { [pscustomobject]@{ TaskName = $TaskName; State = $state } } }
    $m = Get-ScheduleProblem -When (Get-Date).AddMinutes(-1) -Text '2026-11-21 22:30' -TaskName 'AccessConnectorUpgrade'
    Assert-True ($m -match "^the time given, 2026-11-21 22:30, has already passed on this server's clock \(now \d{4}-\d\d-\d\d \d\d:\d\d\)$") "past: $m"
    $later = (Get-Date).AddDays(1)
    Assert-Equal (Get-ScheduleProblem -When $later -Text 'x' -TaskName 'AccessConnectorUpgrade') '' 'later, no task'
    $state = 'Ready'
    Assert-Equal (Get-ScheduleProblem -When $later -Text 'x' -TaskName 'AccessConnectorUpgrade') '' 'later, a task waiting'
    $state = 'Running'
    Assert-Equal (Get-ScheduleProblem -When $later -Text 'x' -TaskName 'AccessConnectorUpgrade') 'a task named AccessConnectorUpgrade is running on this server now (an earlier scheduled run is still working); schedule again when it has ended' 'later, a task running'
}
Invoke-TestCase 'helper: the policy that puts command lines in process creation events (4688) is read from HKLM; 1 is on, anything else or unreadable is off' {
    $script:auditRead = @(); $script:auditValue = $null
    function Get-ItemProperty { [CmdletBinding()] param([string]$LiteralPath)
        $script:auditRead += $LiteralPath
        if ($script:auditValue -eq 'no key') { throw "Cannot find path '$LiteralPath' because it does not exist." }
        if ($script:auditValue -eq 'no value') { return [pscustomobject]@{ PSPath = $LiteralPath } }
        [pscustomobject]@{ ProcessCreationIncludeCmdLine_Enabled = $script:auditValue } }
    $cases = @(@('no key', $false), @('no value', $false), @(0, $false), @(1, $true), @('1', $true), @(2, $false), @('not a number', $false))
    foreach ($c in $cases) { $script:auditValue = $c[0]; Assert-Equal (Test-CommandLineAuditing) $c[1] "value '$($c[0])'" }
    Assert-Equal ((@($script:auditRead) | Select-Object -Unique) -join ' | ') 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit' 'the key read'
}
# The texts of the helper's event-log check (Get-PasswordLogCheck), as the operator reads them.
$script:PwML = 'this server writes PowerShell command parameters to its event log (the module logging policy), so the passwords given to this script would be recorded there'
$script:PwCL = 'this server writes the command line of every new process to its Security event log (the policy "Include command line in process creation events"), and the vendor installer is given the passwords on its command line, so they would be recorded there'
$script:PwAdvice = ' Nothing was changed. Turn {0} off for this server while the upgrade runs, or run again with -AllowPasswordsInEventLog to accept that the passwords are kept there, and change them afterwards.'
$script:PwWarnML = '-AllowPasswordsInEventLog: this server writes PowerShell command parameters to its event log (the module logging policy). The run goes on, and the passwords given to this script will be kept in its PowerShell event log. Change them after the run.'
$script:PwWarnCL = '-AllowPasswordsInEventLog: this server writes the command line of every new process to its Security event log (the policy "Include command line in process creation events"). The run goes on, and the passwords given to the vendor installer on its command line will be kept in that log (event 4688). Change them after the run.'
$script:PwWarnCLDry = '-AllowPasswordsInEventLog: this server writes the command line of every new process to its Security event log (the policy "Include command line in process creation events"). A dry run starts no installer, so no password is kept there now; a real run with this switch keeps them there (event 4688).'
Invoke-TestCase 'helper: where an event log would keep the passwords, refused by default; -AllowPasswordsInEventLog goes on with a warning per policy; neither policy on, nothing either way' {
    $c = { param($ML, $CL, $Allow, $Dry) Get-PasswordLogCheck -ParameterLogging $ML -CommandLineAuditing $CL -Allow $Allow -DryRun $Dry }
    $show = { param($r) ($r.Refuse, $r.Reason, (@($r.Warnings) -join ' | '), (@($r.Policies) -join ','), (@($r.Logs) -join ','), $r.Note) -join ' # ' }
    foreach ($a in $false, $true) { foreach ($d in $false, $true) { Assert-Equal (& $show (& $c $false $false $a $d)) ' #  #  #  #  # ' "neither on, allow $a, dry run $d" } }
    foreach ($d in $false, $true) {
        $r = & $c $true $false $false $d
        Assert-Equal $r.Refuse ("Not started: $script:PwML." + ($script:PwAdvice -f 'that policy')) "refused, module logging, dry run $d"
        Assert-Equal $r.Reason $script:PwML 'refused, module logging: the reason'
        Assert-True (-not @($r.Warnings).Count -and -not @($r.Policies).Count -and -not @($r.Logs).Count -and -not $r.Note) 'refused, but also warned or noted'
        Assert-Equal (& $c $false $true $false $d).Refuse ("Not started: $script:PwCL." + ($script:PwAdvice -f 'that policy')) "refused, command lines, dry run $d"
        $r = & $c $true $true $false $d
        Assert-Equal $r.Refuse ("Not started: $script:PwML; and $script:PwCL." + ($script:PwAdvice -f 'those policies')) "refused, both, dry run $d"
        Assert-Equal $r.Reason "$script:PwML; and $script:PwCL" 'refused, both: the reason'
    }
    $mayML = '-AllowPasswordsInEventLog: the passwords of this run may be kept in the PowerShell event log (module logging) of this server; change them'
    Assert-Equal (& $show (& $c $true $false $true $false)) " #  # $script:PwWarnML # moduleLogging # PowerShell event log (module logging) # $mayML" 'allowed, module logging'
    Assert-Equal (& $show (& $c $false $true $true $false)) " #  # $script:PwWarnCL # processCommandLines # Security event log (event 4688) # -AllowPasswordsInEventLog: the passwords of this run may be kept in the Security event log (event 4688) of this server; change them" 'allowed, command lines'
    Assert-Equal (& $show (& $c $true $true $true $false)) " #  # $script:PwWarnML | $script:PwWarnCL # moduleLogging,processCommandLines # PowerShell event log (module logging),Security event log (event 4688) # -AllowPasswordsInEventLog: the passwords of this run may be kept in the PowerShell event log (module logging) and the Security event log (event 4688) of this server; change them" 'allowed, both'
    # a dry run starts no installer: the process command lines keep no password then; module logging does
    Assert-Equal (& $show (& $c $false $true $true $true)) " #  # $script:PwWarnCLDry # processCommandLines #  # -AllowPasswordsInEventLog: this server keeps process command lines; a real run keeps the passwords in its Security event log (event 4688)" 'allowed, dry run, command lines'
    Assert-Equal (& $show (& $c $true $true $true $true)) " #  # $script:PwWarnML | $script:PwWarnCLDry # moduleLogging,processCommandLines # PowerShell event log (module logging) # $mayML" 'allowed, dry run, both'
}
# The helper's main block from the event-log check to where the secrets are collected, run with
# stand-ins for the two policy readers and for what it writes ('exit 1' becomes a throw).
$i0 = $helperText.IndexOf('# ---- a server that records command parameters'); $i1 = $helperText.IndexOf('# ---- collect secrets')
$script:PwBlock = $null
if ($i0 -ge 0 -and $i1 -gt $i0) { $script:PwBlock = [scriptblock]::Create(($helperText.Substring($i0, $i1 - $i0) -creplace '\bexit 1\b', "throw 'EXIT 1'")) }
function Invoke-PwBlock { param([bool]$ML, [bool]$CL, [hashtable]$Switches = @{}, $Job = $null)
    if (-not $script:PwBlock) { throw "the event-log check was not found in the helper (from '# ---- a server that records command parameters' to '# ---- collect secrets')" }
    $RepairKeytab = [bool]$Switches.RepairKeytab; $RepairCertificate = [bool]$Switches.RepairCertificate
    $RunAsTask = [bool]$Switches.RunAsTask; $RunAsUser = [string]$Switches.RunAsUser
    $AllowPasswordsInEventLog = [bool]$Switches.Allow; $SecretsFile = [string]$Switches.SecretsFile
    $job = $Job; if ($null -eq $job) { $job = [pscustomobject]@{ DryRun = $false } }
    $out = [ordered]@{ Asked = [System.Collections.Generic.List[string]]::new(); Said = [System.Collections.Generic.List[string]]::new(); Error = ''; Result = $null; Audit = ''; Removed = ''; Exit = $false }
    function Test-ParameterLogging { $out.Asked.Add('ML'); $ML }
    function Test-CommandLineAuditing { $out.Asked.Add('CL'); $CL }
    function Say { param([string]$Message, [string]$Level) $out.Said.Add("[$Level] $Message") }
    function Write-ErrorEntry { param([string]$Message, [string]$Stage) $out.Error = "[$Stage] $Message" }
    function Write-Result { param($Result, [string]$LogDir) $out.Result = $Result }
    function Write-AuditEntry { param([string]$Outcome, [string]$Stage, [string]$Detail) $out.Audit = "$Outcome $Stage $Detail" }
    function Remove-Item { param([string]$LiteralPath, [switch]$Force, $ErrorAction) $out.Removed = $LiteralPath }
    $script:PasswordLogPolicies = @(); $script:PasswordLogs = @(); $script:PasswordLogNote = ''
    try { . $script:PwBlock } catch { if ($_.Exception.Message -eq 'EXIT 1') { $out.Exit = $true } else { throw } }
    $out.Policies = @($script:PasswordLogPolicies) -join ','; $out.Logs = @($script:PasswordLogs) -join ','; $out.Note = $script:PasswordLogNote
    $script:PasswordLogPolicies = @(); $script:PasswordLogs = @(); $script:PasswordLogNote = ''
    [pscustomobject]$out }
Invoke-TestCase 'helper (its main block): refused before any password is read, or with -AllowPasswordsInEventLog (the switch or the job) warned, noted and gone on; which runs ask which policy' {
    $r = Invoke-PwBlock -ML $false -CL $true -Switches @{ SecretsFile = 'C:\S\secrets-runas_1.dat' }
    Assert-True $r.Exit 'an upgrade where the command lines are kept was not stopped'
    Assert-Equal $r.Error ("[precheck] Not started: $script:PwCL." + ($script:PwAdvice -f 'that policy')) 'the error'
    Assert-Equal "$($r.Result.Status) | $($r.Result.Message)" "Blocked | $script:PwCL" 'the result'
    Assert-Equal $r.Audit "FAILED precheck $script:PwCL" 'the audit entry'
    Assert-Equal $r.Removed 'C:\S\secrets-runas_1.dat' 'the secrets file was not removed'
    Assert-Equal ($r.Asked -join ',') 'ML,CL' 'the policies asked'
    Assert-Equal "$($r.Said.Count)|$($r.Policies)|$($r.Note)" '0||' 'refused, but warned or noted'
    $r = Invoke-PwBlock -ML $true -CL $false -Job ([pscustomobject]@{ DryRun = $true })
    Assert-True ($r.Exit -and $r.Result.Status -eq 'DryRunFailed' -and $r.Result.Message -eq $script:PwML -and $r.Removed -eq '') "a dry run: $($r.Result.Status)"
    foreach ($how in 'switch', 'job') {
        $sw = @{}; $j = [pscustomobject]@{ DryRun = $false }
        if ($how -eq 'switch') { $sw.Allow = $true } else { $j = [pscustomobject]@{ DryRun = $false; AllowPasswordsInEventLog = $true } }
        $r = Invoke-PwBlock -ML $true -CL $true -Switches $sw -Job $j
        Assert-True (-not $r.Exit -and -not $r.Error -and $null -eq $r.Result -and -not $r.Audit) "${how}: stopped: $($r.Error)"
        Assert-Equal ($r.Said -join ' | ') "[WARN] $script:PwWarnML | [WARN] $script:PwWarnCL" "${how}: the warnings"
        Assert-Equal $r.Policies 'moduleLogging,processCommandLines' "${how}: the policies"
        Assert-Equal $r.Logs 'PowerShell event log (module logging),Security event log (event 4688)' "${how}: the logs"
        Assert-True ($r.Note -like '-AllowPasswordsInEventLog: the passwords of this run may be kept in the PowerShell event log*') "${how}: the note: $($r.Note)"
    }
    $r = Invoke-PwBlock -ML $false -CL $false -Switches @{ Allow = $true }
    Assert-Equal "$($r.Exit)|$($r.Said.Count)|$($r.Policies)|$($r.Logs)|$($r.Note)" 'False|0|||' 'the switch where neither policy is on'
    # a certificate repair asks only module logging; a keytab repair only when it reads the run-as account
    $r = Invoke-PwBlock -ML $false -CL $true -Switches @{ RepairCertificate = $true }
    Assert-Equal "$($r.Exit)|$($r.Asked -join ',')" 'False|ML' 'certificate repair, command lines kept'
    $r = Invoke-PwBlock -ML $true -CL $true -Switches @{ RepairCertificate = $true }
    Assert-True ($r.Exit -and $r.Result.Message -eq $script:PwML) 'certificate repair under module logging not refused'
    $r = Invoke-PwBlock -ML $true -CL $true -Switches @{ RepairCertificate = $true; Allow = $true }
    Assert-Equal "$($r.Exit)|$($r.Policies)|$($r.Said.Count)" 'False|moduleLogging|1' 'certificate repair, allowed'
    $r = Invoke-PwBlock -ML $true -CL $true -Switches @{ RepairKeytab = $true }
    Assert-Equal "$($r.Exit)|$($r.Asked -join ',')" 'False|' 'keytab repair in its task'
    $r = Invoke-PwBlock -ML $true -CL $true -Switches @{ RepairKeytab = $true; RunAsTask = $true }
    Assert-Equal "$($r.Exit)|$($r.Asked -join ',')|$($r.Result.Message)" "True|ML|$script:PwML" 'keytab repair started remotely'
    $iCheck = $helperText.IndexOf('$pwLog = Get-PasswordLogCheck')
    Assert-True ($iCheck -gt $helperText.IndexOf('$job = Get-Content -Raw -LiteralPath $JobFile') -and $iCheck -lt $helperText.IndexOf('# ---- collect secrets') -and $iCheck -gt $helperText.IndexOf('if (-not $isAdmin)')) 'the check is not made after the job is read and before the secrets are collected'
}
Invoke-TestCase 'helper: the result notes where -AllowPasswordsInEventLog let the passwords be kept (PasswordsInEventLog); without it, or with no message, the line is as before' {
    try {
        $script:PasswordLogNote = ''; $script:PasswordLogs = @()
        Assert-Equal ([string](Write-Result -Result ([pscustomobject]@{ Status = 'Success'; Message = '' }) -LogDir $null 6>&1)) 'RESULT_JSON:{"Status":"Success","Message":""}' 'no note'
        $script:PasswordLogNote = 'NOTE'; $script:PasswordLogs = @('Security event log (event 4688)')
        Assert-Equal ([string](Write-Result -Result ([pscustomobject]@{ Status = 'Success'; Message = '' }) -LogDir $null 6>&1)) 'RESULT_JSON:{"Status":"Success","Message":"NOTE","PasswordsInEventLog":["Security event log (event 4688)"]}' 'a success'
        Assert-Equal ([string](Write-Result -Result ([pscustomobject]@{ Status = 'Unhealthy'; Message = 'only 2 of 3 services running' }) -LogDir $null 6>&1)) 'RESULT_JSON:{"Status":"Unhealthy","Message":"only 2 of 3 services running; NOTE","PasswordsInEventLog":["Security event log (event 4688)"]}' 'a message is kept'
        $script:PasswordLogs = @()
        Assert-Equal ([string](Write-Result -Result ([pscustomobject]@{ Status = 'DryRunPassed'; Message = '' }) -LogDir $null 6>&1)) 'RESULT_JSON:{"Status":"DryRunPassed","Message":"NOTE","PasswordsInEventLog":[]}' 'a dry run'
        Assert-Equal ([string](Write-Result -Result ([pscustomobject]@{ Status = 'Verified'; State = 1 }) -LogDir $null 6>&1)) 'RESULT_JSON:{"Status":"Verified","State":1}' 'Verify'
    } finally { $script:PasswordLogNote = ''; $script:PasswordLogs = @() }
}
Invoke-TestCase 'helper (1.6.0): the result of a run-as task that could not be started carries TaskNotStarted as a JSON true, which masking leaves whole whatever password is registered (task, start, Could, true, TaskNotStarted), while the message is masked' {
    try {
        $script:PasswordLogNote = ''; $script:PasswordLogs = @()
        foreach ($pw in 'task', 'start', 'Could', 'true', 'TaskNotStarted', 'Error') {
            $script:SecretValues.Clear(); Register-Secret $pw
            $msg = Protect-Text $script:TaskRefusedText
            $line = [string](Write-Result -Result ([pscustomobject]@{ Status = 'Error'; Computer = 'CONNECTOR1'; Before = $null; After = $null; InstallerExit = $null; PatchExit = $null; Message = $msg; TaskNotStarted = $true }) -LogDir $null 6>&1)
            Assert-True ($line.StartsWith('RESULT_JSON:') -and $line.EndsWith(',"TaskNotStarted":true}')) "'$pw': the line: $line"
            $o = $line.Substring(12) | ConvertFrom-Json
            Assert-True ($o.TaskNotStarted -eq $true -and (Test-TaskNotStarted $o)) "'$pw': read back, the field is not true: $line"
            Assert-Equal $o.Status 'Error' "'$pw': the status"
            Assert-True ([string]$o.Message -cnotmatch (& $script:PasswordRx $pw)) "'$pw': the message is not masked: $line"
        }
        # with the -AllowPasswordsInEventLog note the field is kept too
        $script:SecretValues.Clear(); $script:PasswordLogNote = 'NOTE'; $script:PasswordLogs = @('Security event log (event 4688)')
        $line = [string](Write-Result -Result ([pscustomobject]@{ Status = 'Error'; Message = 'm'; TaskNotStarted = $true }) -LogDir $null 6>&1)
        Assert-Equal $line 'RESULT_JSON:{"Status":"Error","Message":"m; NOTE","TaskNotStarted":true,"PasswordsInEventLog":["Security event log (event 4688)"]}' 'with the note'
    } finally { $script:SecretValues.Clear(); $script:PasswordLogNote = ''; $script:PasswordLogs = @() }
}
# The helper's run-as block, from its start to the relay of the task's output, run with stand-ins
# for Task Scheduler, the log writers, Say and Write-Host (which keeps each line written); 'exit 1'
# becomes a throw. Its own Write-Result writes the result line. A keytab repair, so that no
# secrets file is written.
$i0 = $helperText.IndexOf('# ---- run as a one-time scheduled task under another account')
$i1 = $(if ($i0 -ge 0) { $helperText.IndexOf('$script:RunAsSawResult = $false', $i0) } else { -1 })
$script:RunAsBlock = $null
if ($i0 -ge 0 -and $i1 -gt $i0) { $script:RunAsBlock = [scriptblock]::Create(($helperText.Substring($i0, $i1 - $i0) -creplace '\bexit 1\b', "throw 'EXIT 1'") + "`n}") }
function Invoke-RunAsBlock { param([string]$Fails = '', [switch]$Upgrade, [bool]$DryRun = $false)
    # $Fails: '' (the task starts), 'register' (Register-ScheduledTask refuses the account, as for
    # a wrong password) or 'start' (Start-ScheduledTask fails after the task was registered); and
    # (1.6.0) failures before the account is given to Windows, which try no account: 'running' (an
    # earlier run's task of that name still running on the server), 'unregister' (that old task
    # cannot be removed), 'lock' (the staging folder lock refused), 'noaccount' and 'nopassword'
    # (none given), 'icacls' (an upgrade's secrets file cannot be restricted, with -Upgrade).
    # -Upgrade: an upgrade or its dry run ($DryRun), which writes a secrets file for the task; else
    # a keytab repair, which writes none.
    if (-not $script:RunAsBlock) { throw "the run-as block was not found in the helper (from '# ---- run as a one-time scheduled task under another account' to its relay)" }
    $out = [ordered]@{ Lines = [System.Collections.Generic.List[string]]::new(); Exit = $false; Error = ''; Audit = ''; Registered = 0; Unregistered = 0 }
    $RunAsTask = $true; $RunAsUser = $(if ($Fails -eq 'noaccount') { '' } else { 'EXAMPLE\admin' }); $RepairKeytab = (-not $Upgrade); $RepairCertificate = $false; $CheckOnly = $false; $Schedule = $null
    $RunAsPassword = [securestring]::new(); if ($Fails -ne 'nopassword') { foreach ($ch in 'Made-up-Pw-1234'.ToCharArray()) { $RunAsPassword.AppendChar($ch) } }
    $ConfigFilePassword = [securestring]::new(); foreach ($ch in 'Made-up-Cfg-5678'.ToCharArray()) { $ConfigFilePassword.AppendChar($ch) }
    $here = Join-Path ([IO.Path]::GetTempPath()) 'AccessConnectorUpdate'; $logDir = Join-Path $here 'Logs'; $job = [pscustomobject]@{ DryRun = $DryRun }
    $script:TaskAuditLog = ''; $script:TaskErrorLog = ''; $script:PasswordLogNote = ''; $script:PasswordLogs = @()
    function Write-Host { param($Object) $out.Lines.Add([string]$Object) }
    function Say { param([string]$Message, [string]$Level = 'INFO') $out.Lines.Add(('[10:00:02] [{0,-5}] ' -f $Level) + (Protect-Text $Message)) }
    function Write-ErrorEntry { param([string]$Message, [string]$Stage, $Record) $out.Error = "[$Stage] $Message" }
    function Write-AuditEntry { param([string]$Outcome, [string]$Stage, [string]$Detail) $out.Audit = "$Outcome $Stage $Detail" }
    function Get-ScheduledTask { param($TaskName, $ErrorAction) if ($Fails -in 'running', 'unregister') { [pscustomobject]@{ State = $(if ($Fails -eq 'running') { 'Running' } else { 'Ready' }) } } else { $null } }
    function Unregister-ScheduledTask { param($TaskName, $Confirm, $ErrorAction) if ($Fails -eq 'unregister') { throw 'Access is denied (made up).' }; $out.Unregistered++ }
    function Protect-StageFolder { param($Path, $RunAs) if ($Fails -eq 'lock') { 'items in it are owned by an account other than Administrators (made up)' } else { 'ok' } }
    function New-ScheduledTaskAction { param($Execute, $Argument) [pscustomobject]@{ Execute = $Execute } }
    function New-ScheduledTaskPrincipal { param($UserId, $LogonType, $RunLevel) $null }
    function Register-ScheduledTask { param($TaskName, $Action, $User, $Password, $RunLevel, $Principal, [switch]$Force, $ErrorAction)
        if ($Fails -eq 'register') { throw 'The user name or password is incorrect.' }
        $out.Registered++ }
    function Start-ScheduledTask { param($TaskName, $ErrorAction) if ($Fails -eq 'start') { throw 'The task could not be started.' } }
    function Remove-Item { param($LiteralPath, [switch]$Force, $ErrorAction) }
    # an upgrade's secrets file (written nowhere here) and its access, through icacls
    function Set-Content { param($LiteralPath, $Value, $Encoding, $ErrorAction) }
    function icacls.exe { $global:LASTEXITCODE = $(if ($Fails -eq 'icacls') { 5 } else { 0 }) }
    function Protect-MachineText { param([string]$Text) 'protected (made up)' }
    try { . $script:RunAsBlock } catch { if ($_.Exception.Message -eq 'EXIT 1') { $out.Exit = $true } else { throw } }
    [pscustomobject]$out }
Invoke-TestCase 'helper, run-as task (1.6.0): its own start block, run with stand-ins, writes RUNAS_TASK_STARTED before its message once the task has started; when the task could not be started, its result line carries TaskNotStarted, true only where Windows refused to register the task with the account (the one step that hands it the password) and false for every other failure, which no wrong password causes (Start-ScheduledTask after the account was accepted, an earlier run''s task still running, the old task not removed, the staging folder lock refused, no account or password, the secrets file not restricted), whatever word password is registered (task, start, Could, sign); the orchestrator reads both' {
    $cases = @(
        @{ Fails = 'register'; Account = $true; Reg = '0|0' },
        @{ Fails = 'start'; Account = $false; Reg = '1|1' },
        @{ Fails = 'running'; Account = $false; Reg = '0|0' },
        @{ Fails = 'unregister'; Account = $false; Reg = '0|0' },
        @{ Fails = 'lock'; Account = $false; Reg = '0|0' },
        @{ Fails = 'noaccount'; Account = $false; Reg = '0|0' },
        @{ Fails = 'nopassword'; Account = $false; Reg = '0|0' },
        @{ Fails = 'icacls'; Account = $false; Reg = '0|0'; Upgrade = $true },
        @{ Fails = 'register'; Account = $true; Reg = '0|0'; Upgrade = $true; DryRun = $true },
        @{ Fails = 'running'; Account = $false; Reg = '0|0'; Upgrade = $true; DryRun = $true })
    try {
        foreach ($pw in '', 'task', 'start', 'Could', 'sign') {
            $script:SecretValues.Clear(); if ($pw) { Register-Secret $pw }
            $rx = $(if ($pw) { & $script:PasswordRx $pw } else { '\A\z' })
            foreach ($c in $cases) {
                $what = "'$pw', $($c.Fails)$(if ($c.Upgrade) { ', an upgrade' })$(if ($c.DryRun) { ' (dry run)' })"
                $r = Invoke-RunAsBlock -Fails $c.Fails -Upgrade:([bool]$c.Upgrade) -DryRun ([bool]$c.DryRun)
                Assert-True $r.Exit "${what}: the block did not end with exit 1"
                $res = @($r.Lines | Where-Object { $_.StartsWith('RESULT_JSON:') })
                Assert-True ($res.Count -eq 1 -and @($r.Lines) -cnotcontains 'RUNAS_TASK_STARTED') "${what}: the lines: $(@($r.Lines) -join ' / ')"
                $o = $res[0].Substring(12) | ConvertFrom-Json
                # the field is there, true or false, never left out: a result without it is judged by its message, which starts the same way
                Assert-True ($null -ne $o.PSObject.Properties['TaskNotStarted'] -and $o.TaskNotStarted -is [bool] -and $o.TaskNotStarted -eq $c.Account -and $o.Status -eq 'Error') "${what}: the result: $($res[0])"
                if (-not $pw) { Assert-True ([string]$o.Message -like 'Could not start the task as *') "${what}: the message: $($o.Message)" }
                Assert-Equal (Test-TaskNotStarted $o) $c.Account "${what}: the orchestrator's Test-TaskNotStarted"
                # the task not started, whatever the cause: what stops a real run, as up to 1.5.6
                Assert-True (Test-TaskStartFailed $o) "${what}: the orchestrator's Test-TaskStartFailed"
                Assert-Equal (Get-AccountStopKind $o) $(if ($c.Account) { 'task' } else { '' }) "${what}: the orchestrator's kind"
                Assert-Equal (Wait-RunAsTaskStart -H @{ Proc = [pscustomobject]@{ StandardOutput = [IO.StringReader]::new((@($r.Lines) -join "`n")) } }) $(if ($c.Account) { 'refused' } else { 'own' }) "${what}: the wait"
                if ($pw) { Assert-True ([string]$o.Message -cnotmatch $rx -and $r.Error -cnotmatch $rx -and $r.Audit -cnotmatch $rx) "${what}: not masked: $($o.Message) | $($r.Error) | $($r.Audit)" }
                Assert-True ($r.Error.StartsWith('[runas] ') -and $r.Audit.StartsWith('FAILED runas ')) "${what}: the error entry or the audit entry: $($r.Error) | $($r.Audit)"
                Assert-Equal "$($r.Registered)|$($r.Unregistered)" $c.Reg "${what}: registered and removed"
            }
            # the causes named in the message, as the helper gives them (the account's own name stays)
            $r = Invoke-RunAsBlock -Fails 'running'
            Assert-True (@($r.Lines) -match [regex]::Escape((Protect-Text 'is already running on this server (an earlier run is still working); nothing was started'))) "'$pw', running: the cause: $(@($r.Lines) -join ' / ')"
            foreach ($up in $false, $true) {
                $r = Invoke-RunAsBlock -Upgrade:$up
                Assert-True (-not $r.Exit -and $r.Registered -eq 1 -and $r.Unregistered -eq 0) "'$pw', started (upgrade $up): exit $($r.Exit), registered $($r.Registered), removed $($r.Unregistered)"
                Assert-Equal @($r.Lines | Where-Object { $_.StartsWith('RESULT_JSON:') }).Count 0 "'$pw', started (upgrade $up): a result line"
                $k = [array]::IndexOf(@($r.Lines), 'RUNAS_TASK_STARTED')
                Assert-True ($k -ge 0 -and $k -lt @($r.Lines).Count - 1 -and @($r.Lines)[$k + 1] -ceq ('[10:00:02] [INFO ] ' + (Protect-Text 'The work is running on this server as a scheduled task under EXAMPLE\admin. Its output follows.'))) "'$pw', started (upgrade $up): RUNAS_TASK_STARTED, then the message: $(@($r.Lines) -join ' / ')"
                Assert-Equal (Wait-RunAsTaskStart -H @{ Proc = [pscustomobject]@{ StandardOutput = [IO.StringReader]::new((@($r.Lines) -join "`n")) } }) 'started' "'$pw', started (upgrade $up): the wait"
            }
        }
    } finally { $script:SecretValues.Clear(); $script:PasswordLogNote = ''; $script:PasswordLogs = @() }
}
# 1.6.0: a keytab repair checks the keytab first, before its run-as task. The helper's block for it
# (from its comment to the event-log check), run with stand-ins for what the server answers
# (Get-ConnectorState, Test-Path, Get-Module) and for what it writes; 'exit n' becomes a throw.
# Get-KeytabRepairPlan is the helper's own.
$i0 = $helperText.IndexOf('# ---- keytab repair through the run-as task (-RunAsTask, -RunAsUser)'); $i1 = $helperText.IndexOf('# ---- a server that records command parameters')
$script:KeytabFirstBlock = $null
if ($i0 -ge 0 -and $i1 -gt $i0) { $script:KeytabFirstBlock = [scriptblock]::Create(($helperText.Substring($i0, $i1 - $i0) -creplace '\bexit ([01])\b', "throw 'EXIT `$1'")) }
function Invoke-KeytabFlow { param([int]$Keytab = 340, [bool]$Kerberos = $true, [bool]$HasVendorScript = $true, [bool]$HasKtpass = $true, [bool]$AdModule = $true, [bool]$Check = $false, [string]$RegisterFails = '')
    # One connector of a keytab repair started remotely (-RunAsTask): the helper's check-first block
    # and, when it does not end the run, its run-as block ($script:RunAsBlock), as a real run reaches
    # it (the event-log check and the reading of standard input in between are left out). Returns
    # the exit, the lines written, the result, the error and audit entries, and how many tasks were
    # registered and started.
    if (-not $script:KeytabFirstBlock) { throw "the check-first block was not found in the helper (from '# ---- keytab repair through the run-as task' to '# ---- a server that records command parameters')" }
    if (-not $script:RunAsBlock) { throw 'the run-as block was not found in the helper' }
    $out = [ordered]@{ Lines = [System.Collections.Generic.List[string]]::new(); Exit = ''; Error = ''; Audit = ''; Result = $null; Registered = 0; Started = 0 }
    $RepairKeytab = $true; $RepairCertificate = $false; $RunAsTask = $true; $RunAsUser = 'EXAMPLE\admin'; $CheckOnly = $Check; $Schedule = $null
    $RunAsPassword = [securestring]::new(); foreach ($ch in 'Made-up-Pw-1234'.ToCharArray()) { $RunAsPassword.AppendChar($ch) }
    $here = Join-Path ([IO.Path]::GetTempPath()) 'AccessConnectorUpdate'; $logDir = Join-Path $here 'Logs'; $job = [pscustomobject]@{ DryRun = $Check }
    $script:TaskAuditLog = ''; $script:TaskErrorLog = ''; $script:PasswordLogNote = ''; $script:PasswordLogs = @()
    $svc = @(if ($Kerberos) { [pscustomobject]@{ Key = 'KerberosAuthService'; Name = 'AccessKerberosAuthService'; Status = 'Running' } }) + @([pscustomobject]@{ Key = 'UserAuthService'; Name = 'AccessUserAuthService'; Status = 'Running' })
    function Get-ConnectorState { [pscustomobject]@{ Computer = 'CONNECTOR1'; InstalledVersion = '26.10.0.0'; InstallRoot = 'C:\Program Files\Access Connector'; Services = $svc; KeytabBytes = $Keytab; WhoAmI = 'example\administrator'; Cert = $null } }
    function Test-Path { param([string]$LiteralPath, $PathType)
        if ($LiteralPath -like '*setupKerberos.ps1') { return $HasVendorScript }
        if ($LiteralPath -like '*ktpass.exe') { return $HasKtpass }
        return $true }
    function Get-Module { param([switch]$ListAvailable, [string]$Name) if ($AdModule -and $Name -eq 'ActiveDirectory') { [pscustomobject]@{ Name = 'ActiveDirectory' } } }
    # a Windows path, which Join-Path refuses where there is no C: drive
    function Join-Path { param($Path, $ChildPath) if ([string]$Path -match '^[A-Za-z]:') { ([string]$Path).TrimEnd('\') + '\' + $ChildPath } else { Microsoft.PowerShell.Management\Join-Path -Path $Path -ChildPath $ChildPath } }
    function Write-Host { param($Object) $out.Lines.Add([string]$Object) }
    function Say { param([string]$Message, [string]$Level = 'INFO') $out.Lines.Add("[$Level] " + (Protect-Text $Message)) }
    function Write-ErrorEntry { param([string]$Message, [string]$Stage, $Record) $out.Error = "[$Stage] $Message"; $out.Lines.Add("[ERROR] $Message") }
    function Write-AuditEntry { param([string]$Outcome, [string]$Stage, [string]$Detail) $out.Audit = "$Outcome $Stage $Detail" }
    function Get-ScheduledTask { param($TaskName, $ErrorAction) $null }
    function Unregister-ScheduledTask { param($TaskName, $Confirm, $ErrorAction) }
    function Protect-StageFolder { param($Path, $RunAs) 'ok' }
    function New-ScheduledTaskAction { param($Execute, $Argument) [pscustomobject]@{ Execute = $Execute } }
    function New-ScheduledTaskPrincipal { param($UserId, $LogonType, $RunLevel) $null }
    function Register-ScheduledTask { param($TaskName, $Action, $User, $Password, $RunLevel, $Principal, [switch]$Force, $ErrorAction)
        if ($RegisterFails) { throw $RegisterFails }
        $out.Registered++ }
    function Start-ScheduledTask { param($TaskName, $ErrorAction) $out.Started++ }
    function Remove-Item { param($LiteralPath, [switch]$Force, $ErrorAction) }
    $keepEnv = @{ SystemRoot = $env:SystemRoot; COMPUTERNAME = $env:COMPUTERNAME }
    try {
        $env:SystemRoot = 'C:\Windows'; $env:COMPUTERNAME = 'CONNECTOR1'
        try { . $script:KeytabFirstBlock; . $script:RunAsBlock } catch { if ($_.Exception.Message -like 'EXIT *') { $out.Exit = $_.Exception.Message } else { throw } }
    } finally { $env:SystemRoot = $keepEnv.SystemRoot; $env:COMPUTERNAME = $keepEnv.COMPUTERNAME; $script:SecretValues.Clear() }
    $res = @($out.Lines | Where-Object { $_.StartsWith('RESULT_JSON:') })
    if ($res.Count) { $out.Result = $res[-1].Substring(12) | ConvertFrom-Json }
    [pscustomobject]$out }
Invoke-TestCase 'keytab repair checks first (1.6.0): Get-KeytabRepairPlan: needed only where the keytab is empty or missing and nothing keeps a repair from running; the checks that need no domain, in order, are problems, a keytab with keys included' {
    # (the stand-ins' own variables have names Get-KeytabRepairPlan does not use: PowerShell looks a
    # name up through the functions that called it, so a $vendor of its own would be taken)
    $run = { param([int]$Keytab, [bool]$HasKerberos = $true, [bool]$HasVendorScript = $true, [bool]$HasKtpass = $true, [bool]$HasAdModule = $true)
        & {
            $svc = @(if ($HasKerberos) { [pscustomobject]@{ Key = 'KerberosAuthService'; Name = 'AccessKerberosAuthService'; Status = 'Running' } })
            function Get-ConnectorState { [pscustomobject]@{ InstallRoot = 'C:\Program Files\Access Connector'; Services = $svc; KeytabBytes = $Keytab; WhoAmI = 'example\administrator' } }
            function Test-Path { param([string]$LiteralPath) if ($LiteralPath -like '*setupKerberos.ps1') { $HasVendorScript } elseif ($LiteralPath -like '*ktpass.exe') { $HasKtpass } else { $true } }
            function Get-Module { param([switch]$ListAvailable, [string]$Name) if ($HasAdModule) { 'ActiveDirectory' } }
            # a Windows path, which Join-Path refuses where there is no C: drive
            function Join-Path { param($Path, $ChildPath) if ([string]$Path -match '^[A-Za-z]:') { ([string]$Path).TrimEnd('\') + '\' + $ChildPath } else { Microsoft.PowerShell.Management\Join-Path -Path $Path -ChildPath $ChildPath } }
            $keep = $env:SystemRoot
            try { $env:SystemRoot = 'C:\Windows'; Get-KeytabRepairPlan } finally { $env:SystemRoot = $keep }
        } }
    $p = & $run 340; Assert-Equal "$($p.Needed)|$(@($p.Problems).Count)|$($p.State.KeytabBytes)" 'False|0|340' 'keys: not needed'
    $p = & $run 32; Assert-Equal "$($p.Needed)|$(@($p.Problems).Count)" 'False|0' '32 bytes: keys (the size the rest of the tool takes as usable)'
    $p = & $run 31; Assert-Equal "$($p.Needed)|$(@($p.Problems).Count)" 'True|0' '31 bytes: needed'
    $p = & $run 6; Assert-Equal "$($p.Needed)|$(@($p.Problems).Count)" 'True|0' 'empty: needed'
    $p = & $run -1; Assert-Equal "$($p.Needed)|$(@($p.Problems).Count)" 'True|0' 'missing: needed'
    $p = & $run 340 $false; Assert-Equal "$($p.Needed)|$(@($p.Problems) -join '; ')" 'False|the Kerberos Auth service is not installed on this server' 'no Kerberos Auth service, an old keytab file there: a problem, never good'
    $p = & $run 6 $true $false $false $false
    Assert-Equal "$($p.Needed)|$(@($p.Problems) -join '; ')" 'False|the vendor script was not found: C:\Program Files\Access Connector\Support\scripts\setupKerberos.ps1; ktpass.exe is not on this server (Windows feature RSAT-ADDS-Tools); the ActiveDirectory PowerShell module is not installed (Windows feature RSAT-AD-PowerShell)' 'the other three, in order'
    $p = & $run 340 $true $true $true $false; Assert-Equal "$($p.Needed)|$(@($p.Problems).Count)" 'False|1' 'keys, but the ActiveDirectory module missing: a problem, as the task found before 1.6.0'
    # Invoke-KeytabRepair, in the task, takes the same checks from it, in the same order, then its own
    $fn = [string]($hast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-KeytabRepair' }, $true)).Extent.Text
    Assert-True ($fn.Contains('$plan = Get-KeytabRepairPlan') -and $fn.Contains('$problems = @($plan.Problems)') -and $fn.Contains("a built-in service account cannot reset the AD account password")) 'Invoke-KeytabRepair does not take its checks from Get-KeytabRepairPlan'
    Assert-True (-not $fn.Contains("'the Kerberos Auth service is not installed on this server'")) 'Invoke-KeytabRepair keeps a second copy of the checks'
}
Invoke-TestCase 'keytab repair checks first (1.6.0): a group with one good and one bad keytab: the domain admin task is registered only on the bad one; the good one is checked and left alone with a line that says so, in a real run and a dry run' {
    foreach ($check in $false, $true) {
        $kind = $(if ($check) { 'dry run' } else { 'real run' })
        $good = Invoke-KeytabFlow -Keytab 340 -Check $check
        $bad = Invoke-KeytabFlow -Keytab 6 -Check $check
        Assert-Equal "$($good.Registered)|$($good.Started)" '0|0' "${kind}, good keytab: tasks registered and started"
        Assert-Equal "$($bad.Registered)|$($bad.Started)" '1|1' "${kind}, bad keytab: tasks registered and started"
        Assert-Equal $good.Exit 'EXIT 0' "${kind}, good keytab: the exit"
        Assert-Equal $bad.Exit '' "${kind}, bad keytab: the run went on into its task"
        Assert-True (@($good.Lines) -cnotcontains 'RUNAS_TASK_STARTED') "${kind}, good keytab: a task said started"
        Assert-True (@($bad.Lines) -ccontains 'RUNAS_TASK_STARTED') "${kind}, bad keytab: the task not said started"
        $first = '[INFO] Keytab check on CONNECTOR1, running as example\administrator, before any task is started: the keytab is 340 bytes.'
        if ($check) {
            Assert-Equal "$($good.Result.Status)|$($good.Result.Message)|$($good.Result.DryRun)" 'DryRunPassed||True' 'dry run, good keytab: the result'
            Assert-Equal (@($good.Lines | Where-Object { -not $_.StartsWith('RESULT_JSON:') }) -join ' / ') ($first + ' / [OK] Check only: the keytab already holds keys (340 bytes), so a real run leaves this server alone and starts no task here. Nothing was changed.') 'dry run, good keytab: the lines'
            Assert-Equal $good.Audit 'SUCCESS keytab check only: keytab holds keys (340 bytes); no task started' 'dry run, good keytab: the audit entry'
            Assert-True (@($bad.Lines) -ccontains '[INFO] Keytab check on CONNECTOR1: the keytab is 6 bytes, so the check goes on in a one-time task under the domain admin account, which it tests, unless a check before that task refuses it.') "dry run, bad keytab: the line: $(@($bad.Lines) -join ' / ')"
        } else {
            Assert-Equal "$($good.Result.Status)|$($good.Result.Message)" 'Success|keytab already usable (340 bytes); not changed, no task started' 'real run, good keytab: the result'
            Assert-Equal (@($good.Lines | Where-Object { -not $_.StartsWith('RESULT_JSON:') }) -join ' / ') ($first + ' / [OK] The keytab on this server already holds keys (340 bytes), so it is left as it is: no task was started and the domain admin account was not used here. Nothing was changed.') 'real run, good keytab: the lines'
            Assert-Equal $good.Audit 'SUCCESS keytab keytab already usable (340 bytes); not changed, no task started' 'real run, good keytab: the audit entry'
            Assert-True (@($bad.Lines) -ccontains '[INFO] Keytab check on CONNECTOR1: the keytab is 6 bytes, so the repair goes on, in a one-time task under the domain admin account, unless a check before that task refuses it.') "real run, bad keytab: the line: $(@($bad.Lines) -join ' / ')"
        }
        # no line says that a repair resets anything on the good one, and no error is written for it
        Assert-True (-not (@($good.Lines) -match 'resets|Running the vendor')) "${kind}, good keytab: a line speaks of a repair: $(@($good.Lines) -join ' / ')"
        Assert-Equal $good.Error '' "${kind}, good keytab: an error entry"
        # a keytab that is missing is repaired too
        $gone = Invoke-KeytabFlow -Keytab -1 -Check $check
        Assert-Equal "$($gone.Registered)|$($gone.Exit)" '1|' "${kind}, missing keytab: through the task"
        Assert-True (@($gone.Lines) -match 'the keytab is missing, so the') "${kind}, missing keytab: the line: $(@($gone.Lines) -join ' / ')"
        # a server a repair cannot run on: refused before any task, as the task refused it before 1.6.0
        $no = Invoke-KeytabFlow -Keytab 340 -Kerberos $false -Check $check
        Assert-Equal "$($no.Registered)|$($no.Exit)|$($no.Result.Status)" ("0|EXIT 1|" + $(if ($check) { 'DryRunFailed' } else { 'Blocked' })) "${kind}, no Kerberos Auth service: refused before a task"
        # (a dry run says what a real run would do: it starts no repair, so none is 'not started')
        Assert-Equal $no.Error $(if ($check) { '[keytab] Keytab check: a real run would not repair this server: the Kerberos Auth service is not installed on this server. Nothing was changed.' } else { '[keytab] Keytab repair not started: the Kerberos Auth service is not installed on this server. Nothing was changed.' }) "${kind}, no Kerberos Auth service: the error entry"
        Assert-Equal $no.Audit 'FAILED keytab the Kerberos Auth service is not installed on this server' "${kind}, no Kerberos Auth service: the audit entry"
        $noAd = Invoke-KeytabFlow -Keytab 6 -AdModule $false -Check $check
        Assert-Equal "$($noAd.Registered)|$($noAd.Exit)" '0|EXIT 1' "${kind}, an empty keytab, no ActiveDirectory module: refused before a task"
        # the task refused for the bad one: TaskNotStarted, as before
        $refused = Invoke-KeytabFlow -Keytab 6 -Check $check -RegisterFails 'The user name or password is incorrect.'
        Assert-True ($refused.Exit -eq 'EXIT 1' -and $refused.Result.TaskNotStarted -eq $true -and (Get-AccountStopKind $refused.Result) -eq 'task') "${kind}, bad keytab, the account refused: $($refused.Exit) $($refused.Result | ConvertTo-Json -Compress)"
    }
    # the block comes before the event-log check and before standard input is read, so the
    # account's password is not read on a server whose keytab holds keys; and before the task
    $kb = $helperText.IndexOf('# ---- keytab repair through the run-as task (-RunAsTask, -RunAsUser)')
    Assert-True ($kb -gt $helperText.IndexOf('if (-not $isAdmin)') -and $kb -lt $helperText.IndexOf('# ---- a server that records command parameters') -and $kb -lt $helperText.IndexOf('# ---- collect secrets') -and $kb -lt $helperText.IndexOf('# ---- run as a one-time scheduled task under another account')) 'the check-first block is not after the elevation check and before the event-log check, the secrets and the task'
}
Invoke-TestCase 'keytab repair wording (1.6.0): the helper no longer says ''The repair resets it.'' where the keytab holds keys; the orchestrator says ''Keytab check started'', and the repair modes'' YES warnings and plan lines say only what will happen' {
    Assert-True (-not $helperText.Contains('The repair resets it.')) 'the helper still says The repair resets it.'
    Assert-True ($helperText.Contains("The keytab on this server holds keys, so the account is left as it is.") -and $helperText.Contains("A repair resets it.")) 'the AD account line is not told apart by the keytab'
    $fn = [string]($hast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-KeytabRepair' }, $true)).Extent.Text
    Assert-True ($fn -match "if \(\`$before\.KeytabBytes -ge 32\) \{ Say \(""AD account '\{0\}' exists; its password was last set \{1\}\. The keytab on this server holds keys") 'the AD account line does not test the keytab size'
    Assert-True ($fn.Contains("was not found. The keytab on this server holds keys, so this run leaves it as it is.")) 'the line for an AD account not found does not test the keytab size'
    Assert-True (-not $orchText.Contains('Keytab repair started on')) 'the orchestrator still says Keytab repair started'
    Assert-True ($orchText.Contains('Say "Keytab check started on $($X.Host)$(if ($DryRun) { '''' } else { '' (repaired only if its keytab is empty or missing)'' })..."')) 'the keytab check line'
    Assert-True (-not $orchText.Contains("Write-UiWarn 'On each connector the Kerberos AD account password is reset")) 'the keytab repair YES warning still says On each connector'
    Assert-True (-not $orchText.Contains("{ 'Kerberos certificate from ' }")) 'the certificate repair plan line still has no condition'
    # the task of a check (-CheckOnly) says it is a check, and a check that a real run would refuse
    # says that, not that a repair was not started: Invoke-KeytabRepair itself, with stand-ins for a
    # server without the Kerberos Auth service
    $ikr = [string]($hast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-KeytabRepair' }, $true)).Extent.Text
    foreach ($chk in $true, $false) {
        $o = & {
            $said = [System.Collections.Generic.List[string]]::new(); $errs = [System.Collections.Generic.List[string]]::new()
            . ([scriptblock]::Create($ikr))
            function Get-ConnectorState { [pscustomobject]@{ InstallRoot = 'C:\Program Files\Access Connector'; Services = @(); KeytabBytes = 6; WhoAmI = 'example\administrator' } }
            function Test-Path { param([string]$LiteralPath) $true }
            function Get-Module { param([switch]$ListAvailable, [string]$Name) 'ActiveDirectory' }
            function Join-Path { param($Path, $ChildPath) ([string]$Path).TrimEnd('\') + '\' + $ChildPath }
            function Say { param([string]$Message, [string]$Level = 'INFO') $said.Add("[$Level] $Message") }
            function Write-Host { param($Object) $said.Add([string]$Object) }
            function Write-ErrorEntry { param([string]$Message, [string]$Stage, $Record) $errs.Add("[$Stage] $Message") }
            function Write-AuditEntry { param([string]$Outcome, [string]$Stage, [string]$Detail) }
            $keepEnv = @{ SystemRoot = $env:SystemRoot; COMPUTERNAME = $env:COMPUTERNAME }
            try {
                $env:SystemRoot = 'C:\Windows'; $env:COMPUTERNAME = 'CONNECTOR1'
                $code = Invoke-KeytabRepair -Here ([IO.Path]::GetTempPath()) -LogDir $null -Check $chk
            } finally { $env:SystemRoot = $keepEnv.SystemRoot; $env:COMPUTERNAME = $keepEnv.COMPUTERNAME }
            [pscustomobject]@{ Code = $code; Said = @($said); Errors = @($errs) } }
        $what = $(if ($chk) { 'check' } else { 'repair' })
        Assert-Equal $o.Code 1 "${what}: the exit code"
        Assert-Equal $o.Said[0] ("[INFO] Keytab $what on CONNECTOR1, running as example\administrator. The keytab is 6 bytes now.") "${what}: the first line"
        Assert-Equal ($o.Errors -join ' | ') $(if ($chk) { '[keytab] Keytab check: a real run would not repair this server: the Kerberos Auth service is not installed on this server. Nothing was changed.' } else { '[keytab] Keytab repair not started: the Kerberos Auth service is not installed on this server. Nothing was changed.' }) "${what}: the error entry"
    }
    # module logging stops a keytab repair only where its keytab needs repair: the orchestrator's
    # help says so as the helper's does (since 1.6.0 the helper ends before that check elsewhere)
    Assert-True ($orchText.Contains("Module logging also stops a certificate repair, and a keytab repair on a connector whose keytab is empty or missing: both give the helper a password. On any other connector a keytab repair ends before that check, with no password read (since 1.6.0).") -and -not $orchText.Contains('Module logging also stops the repair modes')) 'the orchestrator''s NOTES on module logging and the repairs'
    Assert-True ($helperText.Contains('on a server whose keytab is empty or missing; on any other server that keytab repair ends before a password is read')) 'the helper''s NOTES on module logging and the keytab repair'
}
# The helper's handling of the wrapper's result (from the exit codes to the line after a failed
# install), run with stand-ins; the wrapper's object is set as a wrapper of 1.6.0 leaves it, or not
# at all, as an earlier one leaves it. 'exit' becomes a throw.
$i0 = $helperText.IndexOf('$okCodes = 0, 3010, 1641'); $i1 = $helperText.IndexOf('Say "Installer finished (exit $($result.InstallerExit))." ''OK''')
$script:AfterWrapperBlock = $null
if ($i0 -ge 0 -and $i1 -gt $i0) {
    $bt = $helperText.Substring($i0, $i1 - $i0)
    $ba = [scriptblock]::Create($bt).Ast
    foreach ($x in @($ba.FindAll({ param($n) $n -is [System.Management.Automation.Language.ExitStatementAst] }, $true) | Sort-Object { $_.Extent.StartOffset } -Descending)) { $bt = $bt.Substring(0, $x.Extent.StartOffset) + "throw 'EXIT'" + $bt.Substring($x.Extent.EndOffset) }
    $script:AfterWrapperBlock = [scriptblock]::Create($bt)
}
function Invoke-AfterWrapper { param([int]$Exit = 1, [bool]$DryRun = $true, [bool]$Live = $true, $Said = 'none')
    # $Said: 'none' (no object: a wrapper before 1.6.0), $true or $false (ServiceAccountRejected)
    if (-not $script:AfterWrapperBlock) { throw 'the block after the wrapper call was not found in the helper' }
    $out = [ordered]@{ Lines = [System.Collections.Generic.List[string]]::new(); Result = $null; Audit = '' }
    $result = [ordered]@{ Status = 'Pending'; Computer = 'CONNECTOR1'; Before = $null; After = $null; InstallerExit = $Exit; PatchExit = $null; Message = ''; DryRun = $DryRun }
    $job = [pscustomobject]@{ DryRun = $DryRun; ExpectVersionPrefix = $null }
    $splat = @{}; if ($Live) { $splat.ValidateServiceAccount = $true }
    $logDir = [IO.Path]::GetTempPath(); $installStarted = Get-Date; $before = $null; $ktCopy = $null; $script:RealRunNote = ''
    $script:PasswordLogNote = ''; $script:PasswordLogs = @()
    function Write-Host { param($Object) $out.Lines.Add([string]$Object) }
    function Say { param([string]$Message, [string]$Level = 'INFO') $out.Lines.Add("[$Level] $Message") }
    function Write-ErrorEntry { param([string]$Message, [string]$Stage, $Record) }
    function Write-AuditEntry { param([string]$Outcome, [string]$Stage, [string]$Detail) $out.Audit = "$Outcome $Stage $Detail" }
    function Get-ConnectorState { $null }
    function Get-ChildItem { param($LiteralPath, $Filter, [switch]$File, $ErrorAction) @() }
    function Restore-AfterFailedInstall { param($Before, $KeytabCopy, $Since) @() }
    function Set-Content { param($LiteralPath, $Value, $Encoding) }   # Write-Result's result.json
    $keep = $global:InstallAccessConnectorResult
    try {
        $global:InstallAccessConnectorResult = $(if ($Said -is [bool]) { [pscustomobject]@{ Version = '1.6.0'; ServiceAccountRejected = $Said } } else { $null })
        try { . $script:AfterWrapperBlock } catch { if ($_.Exception.Message -ne 'EXIT') { throw } }
    } finally { $global:InstallAccessConnectorResult = $keep }
    $res = @($out.Lines | Where-Object { $_.StartsWith('RESULT_JSON:') })
    if ($res.Count) { $out.Result = $res[-1].Substring(12) | ConvertFrom-Json; $out.Line = $res[-1] }
    [pscustomobject]$out }
Invoke-TestCase 'service account refused (1.6.0): the wrapper''s Test-ServiceAccount says Rejected only when the domain answers no; its pre-flight block marks the run''s object then; the helper carries it in its result (ServiceAccountRejected), or ServiceAccountUnknown where an earlier wrapper said nothing, never from text' {
    # the wrapper's function: the domain's answer, made up (Add-Type and New-Object stand in)
    $ask = { param($Answer, [string]$Password = 'Made1up!', [bool]$Live = $true)
        & {
            function Add-Type { if ([string]$Answer -eq 'throw') { throw 'no domain controller (made up)' } }
            function New-Object { $o = [pscustomobject]@{ A = $Answer }; $o | Add-Member -MemberType ScriptMethod -Name ValidateCredentials -Value { param($u, $p) [bool]$this.A }; $o | Add-Member -MemberType ScriptMethod -Name Dispose -Value { }; $o }
            Test-ServiceAccount -Account 'EXAMPLE\svc-access' -Password $Password -Live:$Live
        } }
    Assert-Equal (& $ask $false).Rejected $true 'the domain says no'
    Assert-Equal (& $ask $true).Rejected $false 'the domain says yes'
    Assert-Equal (& $ask 'throw').Rejected $false 'the check could not run'
    Assert-Equal (& $ask $false 'Ab1"x9').Rejected $false 'skipped: the offline checks failed first, no sign-in'
    Assert-Equal (& $ask $false 'Made1up!' $false).Rejected $false 'not asked for'
    # the wrapper's pre-flight block for the service account, from its syntax tree: it marks the
    # object when there is one, and changes nothing without one
    $blk = $wast.Find({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses.Count -ge 1 -and $n.Clauses[0].Item1.Extent.Text -eq '$ServiceAccount -and $needServiceAccount' }, $true)
    $mark = { param($Answer, [bool]$WithObject)
        $keep = $global:InstallAccessConnectorResult
        try {
            $global:InstallAccessConnectorResult = $(if ($WithObject) { [pscustomobject]@{ Version = 'x'; ServiceAccountRejected = $false } } else { $null })
            & {
                function Write-Audit { param([string]$Level, [string]$Message) }
                function Add-Type { }
                function New-Object { $o = [pscustomobject]@{ A = $Answer }; $o | Add-Member -MemberType ScriptMethod -Name ValidateCredentials -Value { param($u, $p) [bool]$this.A }; $o | Add-Member -MemberType ScriptMethod -Name Dispose -Value { }; $o }
                $ServiceAccount = 'EXAMPLE\svc-access'; $needServiceAccount = $true; $svcPw = 'Made1up!'; $ValidateServiceAccount = [switch]$true; $preflightOk = $true
                . ([scriptblock]::Create($blk.Extent.Text))
            }
            $global:InstallAccessConnectorResult
        } finally { $global:InstallAccessConnectorResult = $keep } }
    Assert-Equal (& $mark $false $true).ServiceAccountRejected $true 'refused: the object marked'
    Assert-Equal (& $mark $true $true).ServiceAccountRejected $false 'accepted: the object not marked'
    Assert-True ($null -eq (& $mark $false $false)) 'no object: one made'
    # the object is made at the start of every run, before anything can fail, and the helper
    # clears it before it calls the wrapper and reads it afterwards
    $iMake = $wrapperText.IndexOf('$global:InstallAccessConnectorResult = [pscustomobject]@{ Version = $script:Version; ServiceAccountRejected = $false }')
    Assert-True ($iMake -gt 0 -and $iMake -lt $wrapperText.IndexOf("`$script:Stage = 'logpath'`nif (`$DryRun)") -and $iMake -lt $wrapperText.IndexOf('# -- PRE-FLIGHT')) 'the wrapper does not make its object at the start of the run'
    $iClear = $helperText.IndexOf('$global:InstallAccessConnectorResult = $null'); $iCall = $helperText.IndexOf('& $installScript @splat'); $iRead = $helperText.IndexOf('$wrapperSaid = $global:InstallAccessConnectorResult')
    Assert-True ($iClear -gt 0 -and $iClear -lt $iCall -and $iRead -gt $iCall) 'the helper does not clear the object before the call and read it after'
    # the helper's result: a dry run
    $r = Invoke-AfterWrapper -Exit 1 -Said $true
    Assert-Equal "$($r.Result.Status)|$($r.Result.ServiceAccountRejected)|$($r.Result.Message)" "DryRunFailed|True|pre-flight exit 1; the domain refused the service account's sign-in" 'dry run, refused'
    Assert-Equal (Get-AccountStopKind $r.Result) 'svc' 'dry run, refused: the orchestrator''s kind'
    $r = Invoke-AfterWrapper -Exit 1 -Said $false
    Assert-True ($r.Result.Status -eq 'DryRunFailed' -and -not $r.Result.PSObject.Properties['ServiceAccountRejected'] -and -not $r.Result.PSObject.Properties['ServiceAccountUnknown']) "dry run, failed for another reason: $($r.Line)"
    Assert-Equal (Get-AccountStopKind $r.Result) '' 'dry run, failed for another reason: no kind'
    $r = Invoke-AfterWrapper -Exit 0 -Said $false
    Assert-True ($r.Result.Status -eq 'DryRunPassed' -and -not $r.Line.Contains('ServiceAccount')) "dry run, passed: $($r.Line)"
    # an earlier wrapper (no object): not known, where the live check was asked for and the dry run failed
    $r = Invoke-AfterWrapper -Exit 1 -Said 'none'
    Assert-Equal "$($r.Result.ServiceAccountUnknown)|$(Get-AccountStopKind $r.Result)" 'True|svcunknown' 'no object, live check, failed'
    Assert-True ($r.Result.Message.EndsWith('; the installer script did not say whether the domain refused the service account')) "no object: the message: $($r.Result.Message)"
    foreach ($o in @(@{ Exit = 1; Live = $false; Why = 'no live check' }, @{ Exit = 0; Live = $true; Why = 'passed' })) {
        $r = Invoke-AfterWrapper -Exit $o.Exit -Live $o.Live -Said 'none'
        Assert-True (-not $r.Line.Contains('ServiceAccount')) "no object, $($o.Why): $($r.Line)"
    }
    # a real run: the mark carried for the stop line; an earlier wrapper is not marked (a real run stops anyway)
    $r = Invoke-AfterWrapper -Exit 1 -DryRun $false -Said $true
    Assert-Equal "$($r.Result.Status)|$($r.Result.ServiceAccountRejected)|$(Get-AccountStopKind $r.Result)" 'Failed|True|svc' 'real run, refused'
    $r = Invoke-AfterWrapper -Exit 1 -DryRun $false -Said 'none'
    Assert-True ($r.Result.Status -eq 'Failed' -and -not $r.Line.Contains('ServiceAccount')) "real run, no object: $($r.Line)"
    # a password that is a word of the message, or of the field's name, masks the message only
    try {
        foreach ($pw in 'domain', 'refused', 'service', 'true', 'ServiceAccountRejected', 'pre-flight') {
            $script:SecretValues.Clear(); Register-Secret $pw
            $r = Invoke-AfterWrapper -Exit 1 -Said $true
            Assert-Equal (Get-AccountStopKind $r.Result) 'svc' "'$pw': the kind read back: $($r.Line)"
            Assert-True ([string]$r.Result.Message -cnotmatch (& $script:PasswordRx $pw)) "'$pw': the message is not masked: $($r.Line)"
        }
    } finally { $script:SecretValues.Clear() }
}
Invoke-TestCase 'event-log advice (1.6.0): the helper says in PasswordsInPowerShellLog, from its own list before the result is masked, that the PowerShell event log may keep the passwords, and the relay keeps or sets it; the orchestrator reads it (Test-PasswordsInPowerShellLog), so a password that is part of that log''s name (Shell, event, Power, PowerShell event) no longer leaves the run-as account out of the advice; a result without the field is judged by the names' {
    $ml = 'PowerShell event log (module logging)'; $cl = 'Security event log (event 4688)'
    $tail = ', and the Windows password of the account a scheduled task ran as (-RunAsCredential, its prompt, or the WinRM sign-in), which the PowerShell event log keeps too.'
    $res = { param($Message) [string](Write-Result -Result ([pscustomobject]@{ Status = 'Success'; Message = $Message }) -LogDir $null 6>&1) }
    try {
        foreach ($pw in '', 'Shell', 'event', 'Power', 'PowerShell event') {
            $script:SecretValues.Clear(); if ($pw) { Register-Secret $pw }
            if ($pw) { Assert-True ((Protect-Text $ml) -notlike 'PowerShell event log*') "'$pw' does not hide the name, so this case tests nothing" }
            # the helper's result line
            $script:PasswordLogNote = Get-PasswordLogNote @($ml, $cl); $script:PasswordLogs = @($ml, $cl)
            $line = & $res ''
            $o = $line.Substring(12) | ConvertFrom-Json
            Assert-True ($o.PasswordsInPowerShellLog -eq $true -and (Test-PasswordsInPowerShellLog $o)) "'$pw': the field: $line"
            Assert-Equal @($o.PasswordsInEventLog).Count 2 "'$pw': the logs named"
            $script:PasswordLogNote = Get-PasswordLogNote @($cl); $script:PasswordLogs = @($cl)
            $line = & $res ''
            Assert-True (-not $line.Contains('PasswordsInPowerShellLog') -and -not (Test-PasswordsInPowerShellLog ($line.Substring(12) | ConvertFrom-Json))) "'$pw', the command lines only: $line"
            # the relay: the task's result as the task masked it; this process under module logging
            $script:PasswordLogNote = Get-PasswordLogNote @($ml); $script:PasswordLogs = @($ml)
            $task = (& $res 'keytab rebuilt').Substring(12)
            $rel = Add-TaskPasswordLog $task
            Assert-True (Test-PasswordsInPowerShellLog ($rel | ConvertFrom-Json)) "'$pw', relayed: $rel"
            $rel = Add-TaskPasswordLog '{"Status":"Success","Message":"keytab rebuilt"}'
            Assert-True (($rel | ConvertFrom-Json).PasswordsInPowerShellLog -eq $true) "'$pw', a result that names no log (a keytab repair checks nothing in its task): $rel"
            # the task found module logging (its field), this process the command lines only: kept
            $script:PasswordLogNote = Get-PasswordLogNote @($cl); $script:PasswordLogs = @($cl)
            $rel = Add-TaskPasswordLog $task
            Assert-True (($rel | ConvertFrom-Json).PasswordsInPowerShellLog -eq $true) "'$pw', the task's field: $rel"
            $script:PasswordLogNote = ''; $script:PasswordLogs = @()
            # the orchestrator's start loop and its advice at the end, over WinRM and SSH: the
            # results' log names masked as the helper masks them
            foreach ($mode in 'WinRM', 'SSH') {
                $r = Invoke-RunLoop -LoopMode $mode -DryRun $false -Kept @{ 'connector2.example.local' = @($cl); 'connector3.example.local' = @($ml, $cl) }
                Assert-Equal $r.PsLog 'connector2.example.local=False,connector3.example.local=True' "'$pw', ${mode}: what each result says"
                Assert-True ($r.Advice.EndsWith($tail)) "'$pw', ${mode}: the advice leaves out the run-as account: $($r.Advice)"
                $r = Invoke-RunLoop -LoopMode $mode -DryRun $false -Kept @{ 'connector2.example.local' = @($cl) }
                Assert-True ($r.Advice.EndsWith('as this run used them.')) "'$pw', ${mode}, the command lines only: $($r.Advice)"
                # a helper before 1.6.0 (no field): judged by the names, which a password can hide
                $r = Invoke-RunLoop -LoopMode $mode -DryRun $false -KeptOld $true -Kept @{ 'connector3.example.local' = @($ml) }
                Assert-Equal $r.PsLog "connector3.example.local=$(-not $pw)" "'$pw', ${mode}, a helper before 1.6.0"
            }
        }
        Assert-True (-not (Test-PasswordsInPowerShellLog ([pscustomobject]@{ PasswordsInEventLog = @($ml); PasswordsInPowerShellLog = $false }))) 'the field false: the names do not count'
        Assert-True (Test-PasswordsInPowerShellLog ([pscustomobject]@{ PasswordsInEventLog = @($cl, $ml) })) 'no field: the names'
        Assert-True (-not (Test-PasswordsInPowerShellLog ([pscustomobject]@{ PasswordsInEventLog = @('Power******** event log (module logging)') }))) 'no field, the name masked (as before 1.6.0)'
        Assert-True (-not (Test-PasswordsInPowerShellLog ([pscustomobject]@{ Status = 'Success' })) -and -not (Test-PasswordsInPowerShellLog $null)) 'no logs, no result'
        # Get-PasswordChangeAdvice: PowerShellLog decides; an entry without it is judged by its Logs
        $one = { param($Logs, $Ps) $o = [pscustomobject]@{ Host = 'connector3.example.local'; Logs = @($Logs) }; if ($null -ne $Ps) { $o | Add-Member -NotePropertyName PowerShellLog -NotePropertyValue $Ps }; $o }
        Assert-True ((Get-PasswordChangeAdvice @((& $one @('Power******** event log (module logging)') $true))).EndsWith($tail)) 'PowerShellLog true, the name masked'
        Assert-True ((Get-PasswordChangeAdvice @((& $one @($ml) $false))).EndsWith('as this run used them.')) 'PowerShellLog false'
        Assert-True ((Get-PasswordChangeAdvice @((& $one @($ml) $null))).EndsWith($tail)) 'no PowerShellLog: the name'
        Assert-True ($helperText.Contains("if (Test-PowerShellLogListed `$script:PasswordLogs) { `$Result | Add-Member -NotePropertyName 'PasswordsInPowerShellLog' -NotePropertyValue `$true -Force }") -and $orchText.Contains('PowerShellLog = (Test-PasswordsInPowerShellLog $r)')) 'the helper does not set the field in Write-Result, or the start loop does not read it'
    } finally { $script:SecretValues.Clear(); $script:PasswordLogNote = ''; $script:PasswordLogs = @() }
}
Invoke-TestCase 'helper, certificate change (1.6.0): the vendor script''s exit code and its failure line are read from its output before any password is masked in it, so a password that is part of those words (EXIT, VENDOR, Failed, install, Kerberos Auth, Service), registered or as the PFX password, hides neither; what is kept is masked' {
    $sec = { param([string]$P) $s = [securestring]::new(); foreach ($ch in $P.ToCharArray()) { $s.AppendChar($ch) }; $s }
    $worked = "Updating the configuration...`r`nthe service already exists`r`n__VENDOR_EXIT__=1`r`n"
    $failed = "Importing the certificate...`r`nFailed to install the Kerberos Auth Service`r`n__VENDOR_EXIT__=0`r`n"
    try {
        $script:SecretValues.Clear()
        $o = Read-VendorCertOutput -Text $worked -Password (& $sec 'Pfx-Pass-1234')
        Assert-Equal "$($o.Code)|$($o.Failed)" '1|False' 'nothing masked: a change that worked'
        Assert-Equal $o.Text $worked 'nothing masked: the output kept'
        $o = Read-VendorCertOutput -Text $failed -Password (& $sec 'Pfx-Pass-1234')
        Assert-Equal "$($o.Code)|$($o.Failed)" '0|True' 'nothing masked: a change that failed'
        $o = Read-VendorCertOutput -Text "no end line`r`n" -Password (& $sec 'Pfx-Pass-1234')
        Assert-True ($null -eq $o.Code -and -not $o.Failed) "no exit line: code '$($o.Code)', failed $($o.Failed)"
        foreach ($pw in 'EXIT', 'VENDOR', '__VENDOR_EXIT__', 'Failed', 'install', 'Kerberos Auth', 'Service') {
            $rx = & $script:PasswordRx $pw
            # registered, as the run's other passwords are
            $script:SecretValues.Clear(); Register-Secret $pw
            $o = Read-VendorCertOutput -Text $worked -Password (& $sec 'Pfx-Pass-1234')
            Assert-Equal "$($o.Code)|$($o.Failed)" '1|False' "'$pw' registered: a change that worked"
            Assert-True ($o.Text -cnotmatch $rx) "'$pw' registered: not masked in the output kept: $($o.Text)"
            $o = Read-VendorCertOutput -Text $failed -Password (& $sec 'Pfx-Pass-1234')
            Assert-Equal "$($o.Code)|$($o.Failed)" '0|True' "'$pw' registered: a change that failed"
            Assert-True ($o.Text -cnotmatch $rx) "'$pw' registered: not masked in the output kept: $($o.Text)"
            # as the PFX password, which is masked first, whatever its length
            $script:SecretValues.Clear()
            $o = Read-VendorCertOutput -Text $failed -Password (& $sec $pw)
            Assert-Equal "$($o.Code)|$($o.Failed)" '0|True' "'$pw' as the PFX password: a change that failed"
            Assert-True (-not $o.Text.Contains($pw)) "'$pw' as the PFX password: not masked in the output kept: $($o.Text)"
        }
        # a PFX password too short to mask reliably: only the two lines are kept
        $o = Read-VendorCertOutput -Text ("the password ab was used`r`n" + $failed) -Password (& $sec 'ab')
        Assert-Equal "$($o.Code)|$($o.Failed)" '0|True' 'a short PFX password: what the script said'
        Assert-Equal $o.Text "(output not kept: the password is too short to mask reliably)`r`n__VENDOR_EXIT__=0`r`nFailed to install the Kerberos Auth Service" 'a short PFX password: the output kept'
    } finally { $script:SecretValues.Clear() }
    # Invoke-VendorCertImport takes both from it, and reads no text of its own for them
    $fn = [string]($hast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-VendorCertImport' }, $true)).Extent.Text
    Assert-True ($fn.Contains('$seen = Read-VendorCertOutput -Text') -and $fn.Contains('$r.Code = $seen.Code; $r.Failed = $seen.Failed; $r.Text = $seen.Text') -and -not $fn.Contains('__VENDOR_EXIT__=(') -and -not $fn.Contains("-match 'Failed to install")) 'Invoke-VendorCertImport does not take the exit code and the failure line from Read-VendorCertOutput'
}
Invoke-TestCase 'helper: the run-as task''s result, relayed, gets the logs and the note of the process that started it (a keytab repair checks nothing in its task); one that names them already is relayed as it is' {
    $ml = 'PowerShell event log (module logging)'; $cl = 'Security event log (event 4688)'
    $noteML = Get-PasswordLogNote @($ml)
    Assert-Equal $noteML '-AllowPasswordsInEventLog: the passwords of this run may be kept in the PowerShell event log (module logging) of this server; change them' 'the note'
    $task = '{"Status":"Success","Computer":"C1","Before":{"InstalledVersion":"1"},"Message":"keytab rebuilt"}'
    try {
        # no note in this process (no switch, or neither policy on): every line as it is
        $script:PasswordLogNote = ''; $script:PasswordLogs = @()
        Assert-Equal (Add-TaskPasswordLog $task) $task 'no note'
        # a keytab repair: this process was given the run-as password under module logging; the task checked nothing
        $script:PasswordLogNote = $noteML; $script:PasswordLogs = @($ml)
        Assert-Equal (Add-TaskPasswordLog $task) ('{"Status":"Success","Computer":"C1","Before":{"InstalledVersion":"1"},"Message":"keytab rebuilt; ' + $noteML + '","PasswordsInEventLog":["' + $ml + '"],"PasswordsInPowerShellLog":true}') 'keytab repair'
        Assert-Equal (Add-TaskPasswordLog '{"Status":"DryRunPassed","Message":""}') ('{"Status":"DryRunPassed","Message":"' + $noteML + '","PasswordsInEventLog":["' + $ml + '"],"PasswordsInPowerShellLog":true}') 'an empty message'
        # the task saw the same policy: as it is, with one note (1.6.0: with PasswordsInPowerShellLog,
        # which a result of the 1.6.0 helper carries; one without it gets it)
        foreach ($same in @(('{"Status":"Success","Message":"done; ' + $noteML + '","PasswordsInEventLog":["' + $ml + '"],"PasswordsInPowerShellLog":true}'), ('{"Status":"Success","Message":"' + $noteML + '","PasswordsInEventLog":["' + $ml + '"],"PasswordsInPowerShellLog":true}'))) {
            Assert-Equal (Add-TaskPasswordLog $same) $same 'already noted'
            $without = $same.Replace(',"PasswordsInPowerShellLog":true', '')
            Assert-Equal (Add-TaskPasswordLog $without) $same 'already noted, without the field' }
        # the task saw the command lines only, this process module logging too (set for the signed-in user only): one note naming both
        $script:PasswordLogNote = Get-PasswordLogNote @($ml, $cl); $script:PasswordLogs = @($ml, $cl)
        $both = Add-TaskPasswordLog ('{"Status":"Unhealthy","Message":"only 2 of 3 services running; ' + (Get-PasswordLogNote @($cl)) + '","PasswordsInEventLog":["' + $cl + '"]}')
        Assert-Equal $both ('{"Status":"Unhealthy","Message":"only 2 of 3 services running; -AllowPasswordsInEventLog: the passwords of this run may be kept in the Security event log (event 4688) and the PowerShell event log (module logging) of this server; change them","PasswordsInEventLog":["' + $cl + '","' + $ml + '"],"PasswordsInPowerShellLog":true}') 'one note naming both'
        # a dry run where this process saw only the command lines: no log, its note added once
        $script:PasswordLogNote = '-AllowPasswordsInEventLog: this server keeps process command lines; a real run keeps the passwords in its Security event log (event 4688)'; $script:PasswordLogs = @()
        Assert-Equal (Add-TaskPasswordLog '{"Status":"DryRunPassed","Message":""}') ('{"Status":"DryRunPassed","Message":"' + $script:PasswordLogNote + '","PasswordsInEventLog":[]}') 'a dry run, command lines'
        $dry = '{"Status":"DryRunPassed","Message":"' + $script:PasswordLogNote + '","PasswordsInEventLog":[]}'
        Assert-Equal (Add-TaskPasswordLog $dry) $dry 'a dry run, noted by the task'
        Assert-Equal (Add-TaskPasswordLog '{"Status":"Verified","State":1}') '{"Status":"Verified","State":1}' 'no message'
        Assert-Equal (Add-TaskPasswordLog 'not a result') 'not a result' 'not JSON'
        # the relay itself (from the helper): the line the orchestrator reads, its status, and the advice at the end
        $ra = $hast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$relay' }, $true)
        Assert-True ($null -ne $ra) 'the relay was not found in the helper'
        $relay = & ([scriptblock]::Create($ra.Right.Extent.Text))
        $script:relayed = [System.Collections.Generic.List[string]]::new()
        function Write-Host { param($Object) $script:relayed.Add([string]$Object) }
        $script:PasswordLogNote = $noteML; $script:PasswordLogs = @($ml); $script:RunAsSawResult = $false; $script:RunAsStatus = ''
        & $relay 'Keytab rebuilt.'
        & $relay ('RESULT_JSON:' + $task)
        Assert-Equal ($script:relayed -join ' | ') ('Keytab rebuilt. | RESULT_JSON:{"Status":"Success","Computer":"C1","Before":{"InstalledVersion":"1"},"Message":"keytab rebuilt; ' + $noteML + '","PasswordsInEventLog":["' + $ml + '"],"PasswordsInPowerShellLog":true}') 'the relayed lines'
        Assert-Equal "$($script:RunAsSawResult)|$($script:RunAsStatus)" 'True|Success' 'the status read'
        $r = $script:relayed[1].Substring(12) | ConvertFrom-Json
        $kept = @($r.PasswordsInEventLog | Where-Object { $_ })
        Assert-True ((Get-PasswordChangeAdvice @([pscustomobject]@{ Host = 'connector1.example.local'; Logs = $kept })).EndsWith('which the PowerShell event log keeps too.')) 'the advice does not name the run-as account'
        Assert-True ((Get-PasswordChangeAdvice @([pscustomobject]@{ Host = 'connector1.example.local'; Logs = $kept; PowerShellLog = (Test-PasswordsInPowerShellLog $r) })).EndsWith('which the PowerShell event log keeps too.')) 'the advice, from the field, does not name the run-as account'
    } finally { $script:PasswordLogNote = ''; $script:PasswordLogs = @(); $script:RunAsSawResult = $false; $script:RunAsStatus = '' }
}
Invoke-TestCase 'helper: the audit line names the policies -AllowPasswordsInEventLog overrode, and only then' {
    $wa = $hast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Write-AuditEntry' }, $true)
    . ([scriptblock]::Create(($wa.Extent.Text -creplace '^function Write-AuditEntry', 'function Write-HelperAuditEntry')))
    $f = Join-Path ([IO.Path]::GetTempPath()) ("acu-test-audit-$PID.log")
    $was = @{ AuditPath = $script:AuditPath; AuditWritten = $script:AuditWritten; Name = $script:Name; Version = $script:Version; Started = $script:Started }
    try {
        $script:AuditPath = $f; $script:Name = 'Invoke-ConnectorUpgradeLocal.ps1'; $script:Version = '1.5.3'; $script:Started = Get-Date
        foreach ($p in @(@(), @('processCommandLines'), @('moduleLogging', 'processCommandLines'))) {
            $script:AuditWritten = $false; $script:PasswordLogPolicies = $p
            Write-HelperAuditEntry 'SUCCESS' 'upgrade' 'from=1 to=2'
        }
        $lines = @(Get-Content -LiteralPath $f | Where-Object { $_ -notmatch '^#' })
        Assert-True ($lines.Count -eq 3) "lines: $($lines.Count)"
        Assert-True ($lines[0] -notmatch 'allowPasswordsInEventLog' -and $lines[0] -match ' outcome=SUCCESS stage=upgrade ') "no policy: $($lines[0])"
        Assert-True ($lines[1] -match ' outcome=SUCCESS allowPasswordsInEventLog=processCommandLines stage=upgrade ') "one policy: $($lines[1])"
        Assert-True ($lines[2] -match ' outcome=SUCCESS allowPasswordsInEventLog=moduleLogging,processCommandLines stage=upgrade ') "both: $($lines[2])"
    } finally {
        foreach ($k in $was.Keys) { Set-Variable -Scope Script -Name $k -Value $was[$k] }
        $script:PasswordLogPolicies = @(); Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
    }
}
Invoke-TestCase 'helper: -AllowPasswordsInEventLog goes on to the run-as task and the -Schedule task, and is ignored with -VerifyOnly' {
    Assert-Equal (Get-TaskCommand -ScriptPath 'C:\S\h.ps1' -JobFile 'C:\S\job.json' -SecretsFile 'C:\S\secrets.dat' -AllowPasswordsInEventLog -SkipDomainCheck) 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\S\h.ps1" -JobFile "C:\S\job.json" -SecretsFile "C:\S\secrets.dat" -AllowPasswordsInEventLog -SkipDomainCheck' 'the task command'
    $withJob = @($hast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Get-TaskCommand' -and $n.Extent.Text -match '-JobFile \$JobFile' }, $true))
    Assert-True ($withJob.Count -eq 2 -and @($withJob | Where-Object { $_.Extent.Text -match ' -AllowPasswordsInEventLog:\$AllowPasswordsInEventLog ' }).Count -eq 2) "an upgrade task does not get the switch: $(@($withJob | ForEach-Object { $_.Extent.Text }) -join ' | ')"
    Assert-True ($helperText.Contains("foreach (`$n in 'SecretsFromStdin','Prompt','SecretsFile','Schedule','JobFile','AllowPasswordsInEventLog') { if (`$PSBoundParameters.ContainsKey(`$n)) { Say `"[ignored] -`$n has no effect with -VerifyOnly.`" 'WARN' } }")) '-VerifyOnly does not name the switch as ignored'
}
Invoke-TestCase 'orchestrator: job.json carries -AllowPasswordsInEventLog as it carries -SkipDomainCheck; a repair gets it on the helper''s command line' {
    $was = $script:FleetData
    try {
        $script:FleetData = @{ JavaPatchDir = $null }
        $T = @{ Installer = 'Installers\a.exe'; ConfigFile = 'Configs\c.json'; Services = 'DirectorySyncService' }
        $SkipDomainCheck = [switch]$false; $DryRun = [switch]$false; $ForceReinstall = [switch]$false; $SkipJavaPatch = [switch]$false
        foreach ($v in $true, $false) {
            $AllowPasswordsInEventLog = [switch]$v
            $f = New-JobJson $T
            try { $j = Get-Content -Raw -LiteralPath $f | ConvertFrom-Json } finally { Remove-Item -LiteralPath $f -Force }
            Assert-True ($j.AllowPasswordsInEventLog -eq $v -and $j.SkipDomainCheck -eq $false) "switch ${v}: job.json says $($j.AllowPasswordsInEventLog)"
        }
    } finally { $script:FleetData = $was }
    $s = $orchText.IndexOf("if (`$Mode -eq 'RepairCertificate') { `$extra = ' -RepairCertificate")
    $a = $orchText.IndexOf("if (`$AllowPasswordsInEventLog -and `$Mode -in 'RepairKeytab','RepairCertificate') { `$extra += ' -AllowPasswordsInEventLog' }")
    $u = $orchText.IndexOf('Invoke-ConnectorUpgradeLocal.ps1 -SecretsFromStdin$extra 2>&1')
    Assert-True ($s -gt 0 -and $a -gt $s -and $u -gt $a) "a repair does not get the switch on the helper's command line ($s, $a, $u)"
}
Invoke-TestCase 'orchestrator: the switch is shown in the plan and before YES, recorded in the audit line, and ignored where no password is given' {
    Assert-True ($orchText.Contains("`$script:AllowPasswordsKept = `$AllowPasswordsInEventLog.IsPresent -and (`$Mode -in @('SSH','WinRM','Stage','RepairKeytab','RepairCertificate')) -and -not `$script:Supplied.Contains('ImportFleet')")) 'the modes it applies to'
    Assert-True ($orchText.Contains("if (`$script:AllowPasswordsKept) { & `$planLine 'Event logs' '-AllowPasswordsInEventLog: ")) 'not in the plan'
    $gate = @($oast.FindAll({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Clauses[0].Item1.Extent.Text -eq '-not $DryRun -and -not $Yes' }, $true))
    $body = $(if ($gate.Count -eq 1) { $gate[0].Clauses[0].Item2.Extent.Text } else { '' })
    $w = $body.IndexOf("if (`$script:AllowPasswordsKept) { Write-UiWarn '-AllowPasswordsInEventLog: "); $yes = $body.IndexOf("`$a = Read-UiConfirm '  Type YES to continue'")
    Assert-True ($w -gt 0 -and $yes -gt $w) "not shown with the YES prompt ($($gate.Count) blocks, $w, $yes)"
    Assert-True ($orchText.Contains("if (`$script:AllowPasswordsKept) { `$f['allowPasswordsInEventLog'] = `$true }")) 'not in the audit line'
    foreach ($m in 'Verify', 'Discover') { Assert-True ($orchText -match "if \(\`$Mode -eq '$m'\) \{ foreach \(\`$n in [^)]*'AllowPasswordsInEventLog'") "not named as ignored with -Mode $m" }
    Assert-True ($orchText -match "foreach \(\`$n in 'Mode',[^)]*'AllowPasswordsInEventLog'[^)]*\) \{\s*if \(\`$script:Supplied.Contains\(\`$n\)\) \{ Say `"\[ignored\] -\`$n has no effect with -ImportFleet") 'not named as ignored with -ImportFleet'
}
Invoke-TestCase 'Verify verdict: red items named, yellow and green as the line is coloured' {
    $svc = { param([string[]]$Keys, [string]$Stopped = '') @(foreach ($k in $Keys) { [pscustomobject]@{ Key = $k; Name = "Access$k"; Status = $(if ($k -eq $Stopped) { 'Stopped' } else { 'Running' }) } }) }
    $four = @('DirectorySyncService','UserAuthService','KerberosAuthService','VirtualAppService'); $three = @('DirectorySyncService','UserAuthService','VirtualAppService')
    $good = [pscustomobject]@{ Ok = $true; Installer = $false; NamesServer = $true; NotAfter = '2099-01-01'; Subject = 'connector.example.local'; Issuer = 'EXAMPLE-CA'; Message = '' }
    $self = [pscustomobject]@{ Ok = $true; Installer = $true; NamesServer = $true; NotAfter = '2099-01-01'; Subject = 'connector1'; Issuer = 'Internal Root CA 2026'; Message = '' }
    $old = [pscustomobject]@{ Ok = $true; Installer = $false; NamesServer = $true; NotAfter = '2001-01-01'; Subject = 'connector.example.local'; Issuer = 'EXAMPLE-CA'; Message = '' }
    $st = { param($Svc, [int]$Keytab = 412, $Cert = $good, [int]$Java = 4, [int]$Flag = 4) [pscustomobject]@{ Services = $Svc; KeytabBytes = $Keytab; Cert = $Cert; JavaCount = $Java; JavaWithFlag = $Flag } }
    $v = Get-VerifyVerdict (& $st (& $svc $four)) $true; Assert-True ($v.Level -eq 'OK' -and @($v.Red).Count -eq 0) "healthy: $($v.Level)"
    $v = Get-VerifyVerdict (& $st (& $svc $four 'KerberosAuthService')) $true; Assert-True ($v.Level -eq 'ERROR' -and ($v.Red -join ';') -eq 'not running: KerberosAuth=Stopped') "service down: $($v.Red -join ';')"
    $v = Get-VerifyVerdict (& $st (& $svc $four) 6) $true; Assert-True ($v.Level -eq 'ERROR' -and ($v.Red -join ';') -eq 'keytab EMPTY (6 bytes)') "keytab empty: $($v.Red -join ';')"
    $v = Get-VerifyVerdict (& $st (& $svc $four) -1) $true; Assert-True ($v.Level -eq 'ERROR' -and ($v.Red -join ';') -eq 'keytab missing') "keytab missing: $($v.Red -join ';')"
    $v = Get-VerifyVerdict (& $st (& $svc $three) -1 $null) $false; Assert-True ($v.Level -eq 'OK') "no Kerberos: a missing keytab does not count ($($v.Level))"
    $v = Get-VerifyVerdict (& $st (& $svc $four) 412 $self) $true; Assert-True ($v.Level -eq 'ERROR' -and ($v.Red -join ';') -like 'certificate SELF-SIGNED by the installer*') "self-signed with a Pfx: $($v.Red -join ';')"
    $v = Get-VerifyVerdict (& $st (& $svc $four) 412 $self) $false; Assert-True ($v.Level -eq 'OK') "self-signed without a Pfx is meant to be there ($($v.Level))"
    $v = Get-VerifyVerdict (& $st (& $svc $four) 412 $old) $true; Assert-True ($v.Level -eq 'ERROR' -and ($v.Red -join ';') -like 'certificate EXPIRED 2001-01-01*') "expired: $($v.Red -join ';')"
    $v = Get-VerifyVerdict (& $st (& $svc $four 'UserAuthService') 6 $self) $true; Assert-True (@($v.Red).Count -eq 3) "three red items: $($v.Red -join ';')"
    $v = Get-VerifyVerdict (& $st @() -1 $null 0 0) $false; Assert-True ($v.Level -eq 'WARN' -and @($v.Red).Count -eq 0) "nothing installed: $($v.Level)"
    $v = Get-VerifyVerdict (& $st (& $svc $three) 412 $null 2 1) $false; Assert-True ($v.Level -eq 'WARN' -and @($v.Red).Count -eq 0) "java flag 1/2: $($v.Level)"
}
Invoke-TestCase 'masking: every password registered whatever its length, longest first; output masks 4 characters or more, and a password containing another whole' {
    try {
        foreach ($v in 'Passw0rd', 'Passw0rd!x', 'abc', 'abcd', 'Passw0rd', '', '   ') { Register-Secret $v }
        Assert-Equal ($script:SecretValues -join '|') 'Passw0rd!x|Passw0rd|abcd|abc|   ' 'the list: longest first, once each, the empty one left out, one of only white space kept for the installer logs'
        Assert-Equal (Protect-Text 'pfx=Passw0rd!x cfg=Passw0rd') 'pfx=******** cfg=********' 'the longer of two nested passwords, registered second'
        Assert-Equal (Protect-Text 'svc=abcd') 'svc=********' 'four characters'
        # under 4 characters: kept for the installer logs, but not masked in free text, where it
        # would hide ordinary text such as the helper's result line
        Assert-Equal (Protect-Text 'proxy=abc') 'proxy=abc' 'three characters in free text'
        $script:SecretValues.Clear()
        Register-Secret '    '
        Assert-Equal (Protect-Text 'a    b') 'a    b' 'four spaces in free text'
        $script:SecretValues.Clear()
        Register-Secret '1'
        Assert-Equal (Protect-Text '{"ExitCode":1,"Status":"Succeeded"}') '{"ExitCode":1,"Status":"Succeeded"}' 'a one-character password does not break the result line'
        Register-Secret 'Abcdefgh1234!X'; Register-Secret 'Abcdefgh1234!Xzz'; Register-Secret 'abcde'
        Assert-Equal (Protect-Text 'pfx=Abcdefgh1234!Xzz x abcde y') 'pfx=******** x ******** y' 'nested, registered shorter first; five characters'
    } finally { $script:SecretValues.Clear() }
}
Invoke-TestCase 'installer log: every password given is replaced whatever its length (1 to 3 characters too): base64 of UTF-8 and UTF-16, and as typed, in an ANSI and a Unicode log; date kept' {
    $d = Join-Path ([IO.Path]::GetTempPath()) ('acu-test-mask-' + $PID)
    $null = New-Item -ItemType Directory -Path $d -Force
    try {
        foreach ($k in 'a', 'ab', 'abc', 'abcd', 'abcde', 'Abcdef12') {
            $u8 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($k))
            $u16 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($k))
            $text = "MSI (s) (A0:B4) [10:00:00:000]: Adding AWTESTPROP property. Its value is '$u8'.`r`n" +
                "MSI (s) (A0:B4) [10:00:00:000]: Adding AWOTHERPROP property. Its value is 'C:\Program Files\x;$u16'.`r`n" +
                "CustomActionData: WS1_PROXY_PASSWORD=$k;NEXT=1`r`nProperty(S): INSTALLLEVEL = 1`r`n"
            foreach ($enc in [Text.Encoding]::GetEncoding(28591), [Text.Encoding]::Unicode) {
                $f = Join-Path $d 'AccessConnector_MSI_test.log'
                $bom = if ($enc.CodePage -eq 1200) { [byte[]](0xFF, 0xFE) } else { [byte[]]@() }
                [IO.File]::WriteAllBytes($f, [byte[]]($bom + $enc.GetBytes($text)))
                $when = (Get-Date).Date.AddDays(-3); (Get-Item -LiteralPath $f).LastWriteTime = $when
                $n = Protect-InstallerLog -Path $f -Known @($k)
                $after = $enc.GetString([IO.File]::ReadAllBytes($f))
                $what = "'$k' in a $($enc.WebName) log"
                Assert-Equal $n 3 "$what, values replaced"
                Assert-True (-not $after.Contains("'$u8'") -and -not $after.Contains(";$u16'") -and -not $after.Contains("=$k;")) "${what}: a value is still there"
                Assert-True ($after.Contains("is '********'.") -and $after.Contains('Files\x;********') -and $after.Contains('WS1_PROXY_PASSWORD=********;NEXT=1') -and $after.Contains('INSTALLLEVEL = 1')) "${what}: not as expected: $after"
                Assert-True ((Get-Item -LiteralPath $f).LastWriteTime -eq $when) "${what}: the date was not kept"
            }
        }
        # without the password, a value of 1 to 3 characters cannot be told from other text
        $f = Join-Path $d 'AccessConnector_MSI_test.log'
        [IO.File]::WriteAllText($f, "Adding AWTESTPROP property. Its value is 'YWJj'.`r`n")
        Assert-Equal (Protect-InstallerLog -Path $f -Known @()) 0 'no password given'
        # a password of only white space: by its encoded forms, never as typed
        $u8 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('   ')); $u16 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes('   '))
        [IO.File]::WriteAllText($f, "Adding AWTESTPROP property. Its value is '$u8'.`r`nAdding AWOTHERPROP property. Its value is '$u16'.`r`nCustomActionData: NOTE=   ;X=1`r`n")
        Assert-Equal (Protect-InstallerLog -Path $f -Known @('   ')) 2 'only white space, values replaced'
        $after = [IO.File]::ReadAllText($f)
        Assert-True ($after.Contains("is '********'.") -and -not $after.Contains($u8) -and -not $after.Contains($u16) -and $after.Contains('NOTE=   ;X=1')) "only white space: not as expected: $after"
        # any other log: a password of 1 to 3 characters is not looked for, one of 4 or more is
        $f = Join-Path $d 'connector-upgrade-audit.log'
        [IO.File]::WriteAllText($f, "version=1.5.3 outcome=SUCCESS durationSec=1.5 detail=MQ== x=abcd`r`n")
        Assert-Equal (Protect-InstallerLog -Path $f -Known @('1')) 0 'one character, the audit log'
        Assert-Equal (Protect-InstallerLog -Path $f -Known @('abcd')) 1 'four characters, the audit log'
        Assert-Equal ([IO.File]::ReadAllText($f)) "version=1.5.3 outcome=SUCCESS durationSec=1.5 detail=MQ== x=********`r`n" 'the audit log'
    } finally { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'masking: the helper and the wrapper carry the same three functions, and the scripts clean the logs with every password registered' {
    foreach ($n in 'Register-Secret', 'Protect-Text', 'Protect-InstallerLog') {
        $h = $hast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $true)
        Assert-True ($h -and $h.Extent.Text -ceq $defs[$n]) "the helper's $n differs from the orchestrator's"
        $w = $wast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $true)
        Assert-True ($w -and $w.Extent.Text -ceq $defs[$n]) "the wrapper's $n differs from the orchestrator's"
    }
    Assert-True ($orchText.Contains('Protect-InstallerLog -Path $lf.FullName -Known @($script:SecretValues)')) 'the orchestrator does not clean its copies with every password registered'
    Assert-True ($helperText.Contains('$known = @($script:SecretValues)') -and $helperText.Contains('Protect-InstallerLog -Path $f.FullName -Known $known')) 'the helper does not clean its logs with every password registered'
    # the wrapper: each password registered as soon as it is plain text; its MSI and uninstall logs cleaned in its finally block
    Assert-True ($wrapperText.Contains('foreach ($pw in @($cfgPw, $pfxPw, $svcPw, $proxyPw)) { Register-Secret $pw }')) 'the wrapper does not register every password'
    Assert-True ([regex]::IsMatch($wrapperText, 'finally \{[\s\S]*foreach \(\$vl in @\(\$MsiLogPath, \$uninstLog\)\)[\s\S]*Protect-InstallerLog -Path \$vl -Known @\(\$script:SecretValues\)')) 'the wrapper does not clean its MSI and uninstall logs with every password registered'
    Assert-True ([regex]::IsMatch($helperText, 'Register-Secret \(ConvertTo-PlainText \$s\) \} \}\r?\n(#[^\n]*\n)*Protect-LogFolder \$logDir')) 'the helper does not clean its logs again once the passwords are registered'
    Assert-True ($helperText.Contains('$json = Protect-JsonText $json') -and $helperText.Contains("`$rj = Add-TaskPasswordLog `$line.Substring(12)") -and $helperText.Contains("Write-Host ('RESULT_JSON:' + (Protect-JsonText `$rj))")) 'the helper does not mask its result line as JSON'
}
Invoke-TestCase 'log folder: a password of 1 to 3 characters is cleaned from the vendor installer logs only; the audit, error and wrapper logs stay as written' {
    $d = Join-Path ([IO.Path]::GetTempPath()) ('acu-test-logdir-' + $PID)
    $null = New-Item -ItemType Directory -Path $d -Force
    $said = [System.Collections.Generic.List[string]]::new()
    function Say { param([string]$Message, [string]$Level) $said.Add([string]$Message) }
    try {
        $kept = [ordered]@{
            'connector-upgrade-audit.log' = "time=2026-12-01T10:00:00.0000000+00:00 user=ops host=CONNECTOR1 script=Invoke-ConnectorUpgradeLocal.ps1 version=1.5.3 outcome=SUCCESS stage=install durationSec=1.5`r`n"
            'connector-upgrade-errors.log' = "2026-12-01 10:00:00 [precheck] Job file not found (attempt=1)`r`n"
            'AccessConnector_Audit_20261201_100000.log' = "[10:00:00] WS1_PROXY_PASSWORD=*** port=1;`r`n" }
        foreach ($n in $kept.Keys) { [IO.File]::WriteAllText((Join-Path $d $n), $kept[$n]) }
        $msi = Join-Path $d 'AccessConnector_MSI_20261201_100000.log'
        [IO.File]::WriteAllText($msi, "Adding AWTESTPROP property. Its value is 'MQ=='.`r`nAdding AWOTHERPROP property. Its value is 'MQA='.`r`nCustomActionData: WS1_PROXY_PASSWORD=1;NEXT=yes`r`n")
        $un = Join-Path $d 'AccessConnector_Uninstall_20261201_100000.log'
        [IO.File]::WriteAllText($un, "Adding AWTESTPROP property. Its value is 'MQ=='.`r`n")
        Register-Secret '1'
        Protect-LogFolder $d
        foreach ($n in $kept.Keys) { Assert-Equal ([IO.File]::ReadAllText((Join-Path $d $n))) $kept[$n] $n }
        $after = [IO.File]::ReadAllText($msi)
        Assert-True (-not $after.Contains("'MQ=='") -and -not $after.Contains("'MQA='") -and $after.Contains('WS1_PROXY_PASSWORD=********;NEXT=yes')) "the MSI log was not cleaned: $after"
        Assert-True (-not ([IO.File]::ReadAllText($un)).Contains('MQ==')) 'the uninstall log was not cleaned'
        Assert-Equal ($said -join ' / ') 'Replaced 4 recorded password value(s) in the installer log(s) with asterisks.' 'the message'
    } finally { $script:SecretValues.Clear(); Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'result line: passwords masked inside string values only, so keys, numbers, true and a Status stay; an escaped password or a broken escape masks the whole value' {
    try {
        foreach ($v in 'Stat', '1603', 'true', 'Pa&ss9', 'u0026x', 'Pass') { Register-Secret $v }
        Assert-Equal (Protect-JsonText '{"Status":"DryRunPassed","Message":"pfx Pass","Services":[{"Key":"A","Status":"Running"}]}') '{"Status":"DryRunPassed","Message":"pfx ********","Services":[{"Key":"A","Status":"Running"}]}' 'a Status is one of the script''s own words'
        $j = '{"Status":"Success","InstallerExit":1603,"Ok":true,"Message":"cfg Stat x","State":{"KeytabBytes":16030,"Services":[{"Key":"A","Status":"Running"}]},"Esc":"pfx Pa\u0026ss9 failed","Split":"a\u0026x b","Path":"C:\\Program Files\\x","N":null}'
        $o = Protect-JsonText $j
        Assert-Equal $o '{"Status":"Success","InstallerExit":1603,"Ok":true,"Message":"cfg ******** x","State":{"KeytabBytes":16030,"Services":[{"Key":"A","Status":"Running"}]},"Esc":"********","Split":"********","Path":"C:\\Program Files\\x","N":null}' 'the result line'
        $p = $o | ConvertFrom-Json
        Assert-True ($p.Status -eq 'Success' -and $p.InstallerExit -eq 1603 -and $p.Ok -eq $true -and $p.State.KeytabBytes -eq 16030) 'the masked line does not read back'
        Assert-Equal (Protect-JsonText '{"Message":"abc Stat def') '{"Message":"abc ******** def' 'a line cut short is masked as text'
        Assert-Equal (Protect-JsonText "{'Message':'Stat'}") "{'Message':'********'}" 'single quotes are masked as text'
        Assert-Equal (Protect-JsonText '') '' 'empty'
    } finally { $script:SecretValues.Clear() }
}
Invoke-TestCase 'WinRM payload: TrustedCerts on the connector is emptied before the copy, for a group with a TrustStore only; a file left there stops it before the copy' {
    # The real Get-Payload and Send-PayloadWinRM; stand-ins run the remote blocks here (the
    # connector is a temporary folder) and copy with the file system's own Copy-Item.
    $w = Join-Path ([IO.Path]::GetTempPath()) ('acu-test-payload-' + $PID)
    try {
        $script:StagingRoot = Join-Path $w 'share'; $script:Here = Join-Path $script:StagingRoot 'FleetDeploy'
        $script:FleetData = @{ InstallScript = 'Silent Install/Install-AccessConnector.ps1'; JavaPatchDir = $null }; $script:HashCache = @{}
        foreach ($f in 'FleetDeploy/Invoke-ConnectorUpgradeLocal.ps1','Silent Install/Install-AccessConnector.ps1','Installers/inst.exe','Configs/t1.json','TrustedCerts/B/new-ca.pem','TrustedCerts/B/issuing.crt','TrustedCerts/B/notes.txt') { $null = New-Item -ItemType File -Force -Path (Join-Path $script:StagingRoot $f) }
        # the staging folder step comes from the helper beside the script: the real one
        Microsoft.PowerShell.Management\Copy-Item -LiteralPath $helper -Destination (Join-Path $script:Here 'Invoke-ConnectorUpgradeLocal.ps1') -Force; $keepText = $script:StageFolderText; $script:StageFolderText = $null
        $RemoteStageDir = Join-Path $w 'connector'; $SkipJavaPatch = $false
        $tc = Join-Path $RemoteStageDir 'TrustedCerts'; $null = New-Item -ItemType Directory -Force -Path $tc
        foreach ($f in 'retired-ca.pem','group-a.cer','new-ca.pem','old.txt') { Set-Content -LiteralPath (Join-Path $tc $f) -Value 'old' }
        function Invoke-Command { param($Session, $ArgumentList, $ScriptBlock) $a = @($ArgumentList); & $ScriptBlock @a }
        function Copy-Item { param([switch]$Force, $ToSession, $LiteralPath, $Destination) Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Force }
        function New-JobJson { param($T) $j = Join-Path $w 'job-local.json'; Set-Content -LiteralPath $j -Value '{}'; $j }
        function Say { param([string]$Message, [string]$Level) }
        $names = { @(Get-ChildItem -LiteralPath $tc -File | ForEach-Object { $_.Name } | Sort-Object) -join ',' }
        $t = @{ Name = 'TENANT1'; Installer = 'Installers/inst.exe'; ConfigFile = 'Configs/t1.json'; TrustStore = 'TrustedCerts/B' }
        Send-PayloadWinRM -Session 's' -T $t -X @{ Host = 'connector1.example.local' }
        Assert-Equal (& $names) 'issuing.crt,new-ca.pem' 'TrustedCerts after a run with a TrustStore'
        Assert-Equal (Get-Content -Raw -LiteralPath (Join-Path $tc 'new-ca.pem')) '' 'new-ca.pem is the staging folder''s copy'
        Assert-True (Test-Path -LiteralPath (Join-Path $RemoteStageDir 'job.json')) 'job.json not copied'
        Set-Content -LiteralPath (Join-Path $tc 'kept.pem') -Value 'old'
        $t.TrustStore = $null
        Send-PayloadWinRM -Session 's' -T $t -X @{ Host = 'connector1.example.local' }
        Assert-Equal (& $names) 'issuing.crt,kept.pem,new-ca.pem' 'TrustedCerts after a run without a TrustStore (not passed to the installer, left alone)'
        # A file that cannot be removed (the stand-in for Remove-Item leaves locked.pem): the block
        # reports one file left, and Send-PayloadWinRM stops before anything is copied.
        Remove-Item -LiteralPath (Join-Path $RemoteStageDir 'job.json') -Force
        Set-Content -LiteralPath (Join-Path $tc 'locked.pem') -Value 'old'
        function Remove-Item { param([switch]$Force, [Parameter(ValueFromPipeline)]$InputObject)
            process { if ($InputObject.Name -ne 'locked.pem') { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $InputObject.FullName -Force } } }
        $t.TrustStore = 'TrustedCerts/B'; $msg = $null
        try { Send-PayloadWinRM -Session 's' -T $t -X @{ Host = 'connector1.example.local' } } catch { $msg = $_.Exception.Message }
        Assert-Equal $msg "could not empty $RemoteStageDir\TrustedCerts on connector1.example.local: 1 file(s) left there" 'error when a file is left'
        Assert-Equal (& $names) 'locked.pem' 'TrustedCerts after the emptying failed (no certificate copied)'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $RemoteStageDir 'job.json'))) 'job.json was copied after the emptying failed'
    } finally { $script:StageFolderText = $keepText; Microsoft.PowerShell.Management\Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
}

# ================================================================ the real script (not on Windows)
if ($IsWindows) {
    'PASS end-to-end cases skipped on Windows (the stand-ins for ssh and scp are shell scripts)'
    if ($script:Fails) { 'TESTS FAILED'; exit 1 }; 'ALL TESTS PASSED'; exit 0 }

$base = Join-Path ([IO.Path]::GetTempPath()) ('acu-test-e2e-' + $PID)
$fd = Join-Path $base 'FleetDeploy'
foreach ($d in 'FleetDeploy','Silent Install','Installers','Configs','ChildCerts','TrustedCerts','fakebin','sheets','remote','results') { $null = New-Item -ItemType Directory -Force -Path (Join-Path $base $d) }
Copy-Item -LiteralPath (Join-Path $repo 'FleetDeploy/Invoke-AccessConnectorUpgrade.ps1') -Destination $fd
Copy-Item -LiteralPath (Join-Path $repo 'FleetDeploy/Invoke-ConnectorUpgradeLocal.ps1') -Destination $fd
Copy-Item -LiteralPath (Join-Path $repo 'Silent Install/Install-AccessConnector.ps1') -Destination (Join-Path $base 'Silent Install')
foreach ($f in 'fleet.example.csv','fleet.example.xlsx') { Copy-Item -LiteralPath (Join-Path $repo "FleetDeploy/$f") -Destination (Join-Path $base 'sheets') }
$sshLog = Join-Path $base 'ssh-calls.log'
$scpLog = Join-Path $base 'scp-calls.log'
$remote = Join-Path $base 'remote'
$results = Join-Path $base 'results'
# The ssh stand-in. FAKE_SSH_FAIL_HOST / FAKE_SSH_FAIL_TEXT: for that host, write the text on
# standard error and exit 255, as ssh does when it cannot connect or sign in. FAKE_SSH_PS_ERROR:
# answer every -EncodedCommand script, and the staging folder step, with that text in a Windows
# PowerShell 5.1 CLIXML error record and exit 1, as a connector does when the script fails there.
# The staging folder step comes on standard input (it holds Protect-StageFolder): it is kept in
# ssh-stdin.log and runs with C: as the host's folder and a stand-in Get-Acl (pwsh has Get-Acl on
# Windows only): every item owned by FAKE_ACL_OWNER (Administrators when unset), the folder
# itself locked to Administrators and SYSTEM, everything below it inheriting that. The stand-in
# icacls.exe logs its calls in icacls-calls.log and changes nothing. Other standard input (the
# discovery script) runs as before.
$fakeSsh = @'
#!/bin/sh
echo "$*" >> '__SSHLOG__'
last=''; target=''
for a in "$@"; do last="$a"; case "$a" in *@*) target="${a#*@}";; esac; done
case "$target" in *down*) echo "ssh: connect to host $target port 22: Connection refused" >&2; exit 255;; esac
if [ -n "${FAKE_SSH_FAIL_HOST:-}" ]; then
  case "$target" in *"$FAKE_SSH_FAIL_HOST"*) printf '%s\r\n' "$FAKE_SSH_FAIL_TEXT" >&2; exit 255;; esac
fi
case "$last" in
  "powershell -NoProfile -EncodedCommand "*)
    if [ -n "${FAKE_SSH_PS_ERROR:-}" ]; then
      printf '#< CLIXML\r\n<Objs Version="1.1.0.1" xmlns="http://schemas.microsoft.com/powershell/2004/04"><S S="Error">%s_x000D__x000A_</S><S S="Error">At line:1 char:60_x000D__x000A_</S></Objs>\r\n' "$FAKE_SSH_PS_ERROR" >&2
      exit 1
    fi
    root='__REMOTE__'/"$target"; mkdir -p "$root"
    ENC="${last#powershell -NoProfile -EncodedCommand }" FAKE_ROOT="$root" exec pwsh -NoLogo -NoProfile -NonInteractive -Command '. ''__FAKEACL__''; $null = New-PSDrive -Name C -PSProvider FileSystem -Root $env:FAKE_ROOT; Set-Location C:\; Invoke-Expression ([Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($env:ENC)))' ;;
  "powershell -NoProfile -NonInteractive -Command -")
    in="$(mktemp)"; cat > "$in"
    if grep -q 'Protect-StageFolder' "$in"; then
      cat "$in" >> '__STDINLOG__'
      if [ -n "${FAKE_SSH_PS_ERROR:-}" ]; then
        rm -f "$in"
        printf '#< CLIXML\r\n<Objs Version="1.1.0.1" xmlns="http://schemas.microsoft.com/powershell/2004/04"><S S="Error">%s_x000D__x000A_</S><S S="Error">At line:1 char:60_x000D__x000A_</S></Objs>\r\n' "$FAKE_SSH_PS_ERROR" >&2
        exit 1
      fi
      root='__REMOTE__'/"$target"; mkdir -p "$root"
      { printf '%s\n' ". '__FAKEACL__'; \$null = New-PSDrive -Name C -PSProvider FileSystem -Root '$root'; Set-Location C:\\"; cat "$in"; } | pwsh -NoLogo -NoProfile -NonInteractive -Command -
      rc=$?; rm -f "$in"; exit $rc
    fi
    pwsh -NoProfile -NonInteractive -Command - < "$in"; rc=$?; rm -f "$in"; exit $rc ;;
  *"Invoke-ConnectorUpgradeLocal.ps1 -VerifyOnly"*)
    printf 'output of the helper\r\n'
    if [ -f '__RESULTS__'/"$target.json" ]; then printf 'RESULT_JSON:'; cat '__RESULTS__'/"$target.json"; printf '\r\n'; fi
    exit 0 ;;
esac
exec pwsh -NoProfile -NonInteractive -Command -
'@
$fakeScp = @'
#!/bin/sh
# stand-in scp: copies the files into the host's folder under remote/ (C: there)
echo "$*" >> '__SCPLOG__'
dest=''; for a in "$@"; do dest="$a"; done
case "$dest" in
  *@*:*) h="${dest#*@}"; h="${h%%:*}"; p="${dest#*:}"; p="${p#C:/}"; d='__REMOTE__'/"$h/$p"; mkdir -p "$d"
         skip=0
         for a in "$@"; do
           if [ "$skip" = 1 ]; then skip=0; continue; fi
           case "$a" in -o|-i|-P|-F) skip=1; continue;; -*) continue;; esac
           [ "$a" = "$dest" ] && continue
           if [ -f "$a" ]; then cp "$a" "$d"; fi
         done ;;
esac
exit 0
'@
$stdinLog = Join-Path $base 'ssh-stdin.log'
$aclLog = Join-Path $base 'icacls-calls.log'
$fakeAcl = Join-Path $base 'fakebin/fake-acl.ps1'
[IO.File]::WriteAllText($fakeAcl, @'
function Get-Acl { param([string]$LiteralPath)
    $top = (@($LiteralPath -split '[\\/]' | Where-Object { $_ })[-1] -eq 'AccessConnectorUpdate')
    $o = [pscustomobject]@{ Owner = $(if ($env:FAKE_ACL_OWNER) { $env:FAKE_ACL_OWNER } else { 'S-1-5-32-544' }); AreAccessRulesProtected = $top; Inherited = (-not $top) }
    $o | Add-Member -MemberType ScriptMethod -Name GetOwner -Value { param($Type) [pscustomobject]@{ Value = $this.Owner } }
    $o | Add-Member -MemberType ScriptMethod -Name GetAccessRules -Value { param($Explicit, $Inherited, $Type)
        if (($this.Inherited -and $Inherited) -or (-not $this.Inherited -and $Explicit)) { foreach ($s in 'S-1-5-32-544', 'S-1-5-18') { [pscustomobject]@{ IdentityReference = [pscustomobject]@{ Value = $s }; AccessControlType = 'Allow'; IsInherited = $this.Inherited } } } }
    $o }
'@)
$sub = { param([string]$Text) $Text.Replace('__SSHLOG__', $sshLog).Replace('__SCPLOG__', $scpLog).Replace('__REMOTE__', $remote).Replace('__RESULTS__', $results).Replace('__STDINLOG__', $stdinLog).Replace('__FAKEACL__', $fakeAcl).Replace('__ACLLOG__', $aclLog).Replace("`r`n", "`n") }
[IO.File]::WriteAllText((Join-Path $base 'fakebin/ssh'), (& $sub $fakeSsh))
[IO.File]::WriteAllText((Join-Path $base 'fakebin/scp'), (& $sub $fakeScp))
[IO.File]::WriteAllText((Join-Path $base 'fakebin/icacls.exe'), (& $sub "#!/bin/sh`necho `"`$*`" >> '__ACLLOG__'`nexit 0`n"))
foreach ($f in 'ssh','scp','icacls.exe') { & chmod +x (Join-Path $base "fakebin/$f") }
$env:PATH = (Join-Path $base 'fakebin') + [IO.Path]::PathSeparator + $env:PATH
$env:NO_COLOR = '1'
$script = Join-Path $fd 'Invoke-AccessConnectorUpgrade.ps1'
$csv = Join-Path $base 'sheets/fleet.example.csv'
$xlsx = Join-Path $base 'sheets/fleet.example.xlsx'

function Invoke-Tool { param([string[]]$ToolArgs, [string]$Cwd = $fd, [switch]$NoInput, [string[]]$PwshArgs = @())
    # runs the script in its own pwsh, from $Cwd; -NoInput pipes in nothing; returns output and exit code
    Push-Location $Cwd
    try {
        $pa = @('-NoLogo', '-NoProfile') + $PwshArgs + @('-File', $script)
        $out = if ($NoInput) { '' | & pwsh @pa @ToolArgs 2>&1 } else { & pwsh @pa @ToolArgs 2>&1 }
        # the screen wraps long lines at 78 columns: match on the text with line breaks collapsed
        $t = (@($out | ForEach-Object { [string]$_ }) -join "`n")
        return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($t -replace '\s*\n\s*', ' ') }
    } finally { Pop-Location } }
function Clear-Fleet { Get-ChildItem -LiteralPath $fd -File | Where-Object { $_.Name -like 'fleet*' } | Remove-Item -Force }
function Clear-Calls { foreach ($f in $sshLog, $scpLog, $stdinLog, $aclLog) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f } } }
function Get-Calls { param([string]$Log) if (Test-Path -LiteralPath $Log) { @(Get-Content -LiteralPath $Log) } else { @() } }
function Get-SentScript { param([string]$Call)
    # the script an ssh call sent with -EncodedCommand, or $null
    if ($Call -match '-EncodedCommand (\S+)$') { return [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($Matches[1])) }
    return $null }
function Set-FakeSsh { param([hashtable]$Vars)
    foreach ($k in 'FAKE_SSH_FAIL_HOST','FAKE_SSH_FAIL_TEXT','FAKE_SSH_PS_ERROR','FAKE_ACL_OWNER') { Remove-Item -LiteralPath "Env:$k" -ErrorAction SilentlyContinue }
    foreach ($k in $Vars.Keys) { Set-Item -LiteralPath "Env:$k" -Value $Vars[$k] } }
function New-VerifyResult { param([string]$HostName, [string[]]$Services, [string]$Stopped = '', [int]$Keytab = 412, [switch]$SelfSigned, [int]$Java = 4, [int]$Flag = 4)
    # a canned -VerifyOnly result, shaped like the helper's, for the stand-in ssh to return
    $svc = @(foreach ($k in $Services) { [ordered]@{ Key = $k; Name = "Access$k"; Status = $(if ($k -eq $Stopped) { 'Stopped' } else { 'Running' }) } })
    $cert = $null
    if ($Services -contains 'KerberosAuthService') { $cert = [ordered]@{ Ok = $true; Thumbprint = 'AB12'; Subject = $(if ($SelfSigned) { 'CONNECTOR1' } else { 'connector.example.local' }); Issuer = $(if ($SelfSigned) { 'Internal Root CA 2026' } else { 'EXAMPLE-CA' }); NotAfter = '2099-01-01'; Installer = [bool]$SelfSigned; NamesServer = $true; Message = '' } }
    $st = [ordered]@{ Computer = 'CONNECTOR'; InstalledVersion = '26.10.0.0'; InstallRoot = 'C:\Program Files\Access Connector'; Services = $svc; Xml = @(); JavaCount = $Java; JavaWithFlag = $Flag; KeytabBytes = $Keytab; Cert = $cert; FreeGB = 40; RebootPending = $false; WhoAmI = 'example\administrator' }
    [IO.File]::WriteAllText((Join-Path $results "$HostName.json"), (ConvertTo-Json -InputObject ([ordered]@{ Status = 'Verified'; State = $st }) -Depth 6 -Compress)) }
$four = @('DirectorySyncService','UserAuthService','KerberosAuthService','VirtualAppService')
$three = @('DirectorySyncService','UserAuthService','VirtualAppService')

# ---------------------------------------------------------------- -ImportFleet
Invoke-TestCase 'blank -ImportFleet stops; nothing else runs' {
    $r = Invoke-Tool @('-ImportFleet', '')
    Assert-True ($r.Code -eq 1) "exit $($r.Code)"
    Assert-True ($r.Text -match '-ImportFleet needs the name of a spreadsheet file') 'message'
    Assert-True ($r.Text -notmatch 'PLAN - mode') 'an upgrade plan was shown'
}
Invoke-TestCase 'dry run writes nothing; the sheet read is named' {
    Clear-Fleet
    $r = Invoke-Tool @('-ImportFleet', $xlsx, '-DryRun')
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match "\(xlsx, sheet 'Fleet' of 3\)") 'sheet not named'
    Assert-True (-not (Test-Path (Join-Path $fd 'fleet.psd1'))) 'a file was written'
}
Invoke-TestCase 'import writes fleet.psd1 that equals the example; audit says mode=ImportFleet' {
    Clear-Fleet
    $audit = Join-Path $base 'audit.log'
    $r = Invoke-Tool @('-ImportFleet', $csv, '-AuditLog', $audit)
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    $a = Import-PowerShellDataFile (Join-Path $fd 'fleet.psd1'); $b = Import-PowerShellDataFile (Join-Path $repo 'FleetDeploy/fleet.example.psd1')
    Assert-True ((ConvertTo-Json $a.Tenants -Depth 10 -Compress) -eq (ConvertTo-Json $b.Tenants -Depth 10 -Compress)) 'tenants differ from fleet.example.psd1'
    $line = @(Get-Content $audit | Where-Object { $_ -notmatch '^#' })[-1]
    Assert-True ($line -match ' mode=ImportFleet ' -and $line -match ' stage=import ') "audit line: $line"
}
Invoke-TestCase 'replacing needs -Yes when not interactive; two quick replacements keep two distinct copies' {
    $orig = Get-Content -Raw (Join-Path $fd 'fleet.psd1')
    $r = Invoke-Tool @('-ImportFleet', $xlsx) -NoInput
    Assert-True ($r.Code -eq 1 -and $r.Text -match 'Not interactive: add -Yes') "no -Yes: exit $($r.Code)"
    $r1 = Invoke-Tool @('-ImportFleet', $xlsx, '-Yes'); $r2 = Invoke-Tool @('-ImportFleet', $csv, '-Yes')
    Assert-True ($r1.Code -eq 0 -and $r2.Code -eq 0) 'a replacement failed'
    $baks = @(Get-ChildItem -LiteralPath $fd -Filter 'fleet.psd1.bak-*')
    Assert-True ($baks.Count -eq 2) "backups: $($baks.Count)"
    Assert-True (@($baks | Where-Object { (Get-Content -Raw $_.FullName) -eq $orig }).Count -ge 1) 'the original file is not among the copies'
}
Invoke-TestCase 'a relative -FleetConfig is resolved against the current folder; no stray temporary file' {
    Clear-Fleet
    $sheets = Join-Path $base 'sheets'
    $r = Invoke-Tool @('-ImportFleet', 'fleet.example.csv', '-FleetConfig', 'fleet.rel.psd1') -Cwd $sheets
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    Assert-True (Test-Path (Join-Path $sheets 'fleet.rel.psd1')) 'not written in the current folder'
    Assert-True (-not @(Get-ChildItem -Recurse -LiteralPath $base -Filter '*.importing').Count) 'a .importing file was left'
}
Invoke-TestCase '-FleetConfig naming a folder, or a folder that does not exist, stops with nothing written' {
    $r = Invoke-Tool @('-ImportFleet', $csv, '-FleetConfig', (Join-Path $base 'sheets'))
    Assert-True ($r.Code -eq 1 -and $r.Text -match '-FleetConfig names a folder') "folder: $($r.Text)"
    $r = Invoke-Tool @('-ImportFleet', $csv, '-FleetConfig', (Join-Path $base 'nowhere/fleet.psd1'))
    Assert-True ($r.Code -eq 1 -and $r.Text -match 'folder for the fleet file does not exist') "missing folder: $($r.Text)"
}
Invoke-TestCase 'fleet.<computer>.psd1 beside the script: warning, and the next commands name the file written' {
    Clear-Fleet
    $mine = Join-Path $fd ("fleet.$([Environment]::MachineName).psd1")
    Set-Content -LiteralPath $mine -Value "@{ Tenants = @() }"
    try {
        $r = Invoke-Tool @('-ImportFleet', $csv)
        Assert-True ($r.Code -eq 0) "exit $($r.Code)"
        Assert-True ($r.Text -match 'A run without -Fleet or -FleetConfig uses fleet\.') 'no warning'
        Assert-True ($r.Text -match "-FleetConfig '[^']*fleet\.psd1' -Mode Verify") 'next command does not name the file'
    } finally { Remove-Item -LiteralPath $mine -Force }
}
Invoke-TestCase '-Fleet with -FleetConfig is named as ignored' {
    Clear-Fleet
    $r = Invoke-Tool @('-ImportFleet', $csv, '-Fleet', 'lab', '-FleetConfig', (Join-Path $fd 'fleet.x.psd1'), '-DryRun')
    Assert-True ($r.Text -match '\[ignored\] -Fleet: -FleetConfig names the file directly') 'not named'
}

Invoke-TestCase 'replacing a fleet file names the groups it removes' {
    $one = Join-Path $base 'sheets/one-group.csv'
    (Get-Content -LiteralPath $csv) | Where-Object { $_ -notmatch 'TENANT2' } | Set-Content -LiteralPath $one -Encoding utf8BOM
    Clear-Fleet; $null = Invoke-Tool @('-ImportFleet', $csv)
    $r = Invoke-Tool @('-ImportFleet', $one, '-DryRun')
    Assert-True ($r.Text -match 'removes 1 group\(s\) the spreadsheet does not hold: TENANT2') "no note: $($r.Text)"
    $noPrefix = Join-Path $base 'sheets/no-prefix.csv'
    $rows = @(Import-Csv -LiteralPath $csv); foreach ($x in $rows) { $x.ExpectVersionPrefix = '' }
    $rows | Export-Csv -LiteralPath $noPrefix -NoTypeInformation -Encoding utf8BOM
    $r = Invoke-Tool @('-ImportFleet', $noPrefix, '-DryRun')
    Assert-True ($r.Text -match 'TENANT1: the current fleet file sets ExpectVersionPrefix, which the spreadsheet leaves blank') "no lost-setting note: $($r.Text)"
    Assert-True ($r.Text -notmatch 'sets [^.]*ForceReinstall') 'a false ForceReinstall was named'
    # a connector left out (a 'not reached' row deleted), and a group split off as TENANT1-2
    $rows = @(Import-Csv -LiteralPath $csv)
    $kept = @($rows | Where-Object { $_.Host -ne 'connector4.example.local' })
    foreach ($x in $kept) { if ($x.Host -eq 'connector2.example.local') { $x.Group = 'TENANT1-2'; $x.ExpectVersionPrefix = '' } }
    $edited = Join-Path $base 'sheets/edited.csv'; $kept | Export-Csv -LiteralPath $edited -NoTypeInformation -Encoding utf8BOM
    $r = Invoke-Tool @('-ImportFleet', $edited, '-DryRun')
    Assert-True ($r.Text -match 'removes 1 connector\(s\) the spreadsheet does not hold: connector4\.example\.local \(TENANT2\)') "no removed-connector note: $($r.Text)"
    Assert-True ($r.Text -match 'TENANT1-2: the current fleet file sets ExpectVersionPrefix') 'split-off group not compared with its entry'
}
Invoke-TestCase 'a password prompt with no terminal stops with exit 1; before it, only the SSH sign-in check reaches the connectors' {
    Clear-Fleet; $null = Invoke-Tool @('-ImportFleet', $csv)
    # empty placeholders, so the run gets past the missing-files check to the password prompt
    foreach ($f in 'Installers/Access-Connector-Installer.exe','Configs/tenant2-es-config.json','TrustedCerts/ca.pem') { $null = New-Item -ItemType File -Force -Path (Join-Path $base $f) }
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Tenant', 'TENANT2', '-DryRun') -NoInput
    Assert-True ($r.Code -eq 1) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match 'SSH sign-in checked on 2 connector\(s\)') "no sign-in check line: $($r.Text)"
    Assert-True ($r.Text -match 'no terminal to type it in') 'message'
    Assert-True ($r.Text -match 'or use -Mode Stage') 'Stage not offered in SSH mode'
    $calls = @(Get-Calls $sshLog)
    Assert-True ($calls.Count -eq 2) "ssh calls: $($calls.Count)"
    foreach ($c in $calls) { Assert-True ((Get-SentScript $c) -match "^\`$ProgressPreference='SilentlyContinue';'signin-ok'$") "not the sign-in check: $c" }
    Assert-True (@(Get-Calls $scpLog).Count -eq 0) 'scp was called'
    $r = Invoke-Tool @('-Tenant', 'TENANT2', '-DryRun') -PwshArgs @('-NonInteractive')
    Assert-True ($r.Code -eq 1 -and $r.Text -match 'no terminal to type it in') "pwsh -NonInteractive: exit $($r.Code): $($r.Text)"
    $r = Invoke-Tool @('-Tenant', 'TENANT2') -PwshArgs @('-NonInteractive')
    # with no terminal either check may answer first; both must say to add -Yes
    Assert-True ($r.Code -eq 1 -and $r.Text -match '(Not interactive: add -Yes|Add -Yes to confirm without a prompt)') "YES prompt under -NonInteractive: $($r.Text)"
}

# ---------------------------------------------------------------- SSH sign-in check, first SSH step, Stage
Invoke-TestCase 'SSH sign-in check: a refused key stops the run before any prompt, with ssh''s reason, the hint and exit 1' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    $err = Join-Path $base 'signin-errors.log'; $audit = Join-Path $base 'signin-audit.log'
    Set-FakeSsh @{ FAKE_SSH_FAIL_HOST = 'connector4.example.local'; FAKE_SSH_FAIL_TEXT = 'Permission denied (publickey).' }; Clear-Calls
    try { $r = Invoke-Tool @('-Tenant', 'TENANT2', '-DryRun', '-ErrorLog', $err, '-AuditLog', $audit) -NoInput } finally { Set-FakeSsh @{} }
    Assert-True ($r.Code -eq 1) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text.Contains('cannot reach connector4.example.local over SSH: Permission denied (publickey). Hint: the connector refused the sign-in for administrator: the account does not exist there, or its key was not accepted; SSH does not say which. Check the account name (SshUser in the fleet file, or -SshUser) and that its key is authorised on the connector (Getting Started 4.4); name the key with -SshKey <file>, or with an IdentityFile line for these hosts in the SSH settings file (Getting Started 4.7). An ''Invalid user'' line in the connector''s OpenSSH/Operational event log means the account does not exist. Test by hand: ssh administrator@connector4.example.local hostname')) "no reason or hint: $($r.Text)"
    Assert-True ($r.Text -notmatch 'administrator@connector4\.example\.local hostname\.') "the test command is followed by a full stop: $($r.Text)"
    Assert-True ($r.Text -match 'The SSH sign-in check failed on 1 of 2 connector\(s\): connector4\.example\.local\. Nothing was changed and no password was asked\.') 'no stop message'
    Assert-True ($r.Text -match 'leave those connectors out with -Connector \(for the others: -Connector connector3\.example\.local\)') 'the others are not offered'
    Assert-True ($r.Text -notmatch 'no terminal to type it in' -and $r.Text -notmatch 'Passwords for tenant' -and $r.Text -notmatch 'SSH sign-in checked on') 'it went on to a prompt'
    Assert-True (@(Get-Calls $sshLog).Count -eq 2 -and @(Get-Calls $scpLog).Count -eq 0) 'more than the sign-in check was run'
    $el = Get-Content -Raw -LiteralPath $err
    Assert-True ($el -match '\[signin\] cannot reach connector4\.example\.local over SSH: Permission denied' -and $el -match '\[signin\] The SSH sign-in check failed') "error log: $el"
    $line = @(Get-Content $audit | Where-Object { $_ -notmatch '^#' })[-1]
    Assert-True ($line -match ' outcome=FAILED ' -and $line -match ' stage=signin ') "audit line: $line"
}
Invoke-TestCase 'SSH sign-in check comes before YES: RepairKeytab with a changed host key stops at the check, not at "add -Yes"' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    Set-FakeSsh @{ FAKE_SSH_FAIL_HOST = 'connector2.example.local'; FAKE_SSH_FAIL_TEXT = 'Host key verification failed.' }; Clear-Calls
    try { $r = Invoke-Tool @('-Mode', 'RepairKeytab', '-Tenant', 'TENANT1') -NoInput } finally { Set-FakeSsh @{} }
    Assert-True ($r.Code -eq 1) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match "Host key verification failed\. Hint: the connector's host key changed: remove the old one with ssh-keygen -R connector2\.example\.local and check the new one \(Getting Started 4\.6\)\.") "no hint: $($r.Text)"
    Assert-True ($r.Text -notmatch 'Not interactive: add -Yes' -and $r.Text -notmatch 'Type YES') 'it reached the YES prompt'
    Assert-True ($r.Text -match '-Connector connector1\.example\.local\)') 'the others are not offered'
}
Invoke-TestCase 'SSH sign-in check in -Mode RepairCertificate: a changed host key stops the run before YES and the PFX password' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    $null = New-Item -ItemType File -Force -Path (Join-Path $base 'ChildCerts/connector.example.local.pfx')   # an empty placeholder
    Set-FakeSsh @{ FAKE_SSH_FAIL_HOST = 'connector2.example.local'; FAKE_SSH_FAIL_TEXT = 'Host key verification failed.' }; Clear-Calls
    try { $r = Invoke-Tool @('-Mode', 'RepairCertificate', '-Tenant', 'TENANT1') -NoInput } finally { Set-FakeSsh @{} }
    Assert-True ($r.Code -eq 1) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match "cannot reach connector2\.example\.local over SSH: Host key verification failed\. Hint: the connector's host key changed: remove the old one with ssh-keygen -R connector2\.example\.local and check the new one \(Getting Started 4\.6\)\.") "no reason or hint: $($r.Text)"
    Assert-True ($r.Text -match 'The SSH sign-in check failed on 1 of 2 connector\(s\): connector2\.example\.local\.' -and $r.Text -match '-Connector connector1\.example\.local\)') 'the stop does not offer the other connector'
    Assert-True ($r.Text -notmatch 'Password for tenant' -and $r.Text -notmatch 'Not interactive: add -Yes') 'it went on to YES or the PFX password'
    $calls = @(Get-Calls $sshLog)
    Assert-True ($calls.Count -eq 2 -and @(Get-Calls $scpLog).Count -eq 0) "more than the sign-in check was run: $($calls.Count) ssh calls"
}
Invoke-TestCase 'Stage: the first SSH step names ssh''s reason and the hint; the connector that answers is staged' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    Set-FakeSsh @{ FAKE_SSH_FAIL_HOST = 'connector3.example.local'; FAKE_SSH_FAIL_TEXT = 'ssh: connect to host connector3.example.local port 22: Connection refused' }; Clear-Calls
    try { $r = Invoke-Tool @('-Mode', 'Stage', '-Tenant', 'TENANT2') } finally { Set-FakeSsh @{} }
    Assert-True ($r.Code -eq 1) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match 'connector3\.example\.local: cannot reach connector3\.example\.local over SSH: ssh: connect to host connector3\.example\.local port 22: Connection refused\. Hint: port 22 is not reachable from this machine \(firewall, or OpenSSH Server not running\)\.') "first-step message: $($r.Text)"
    Assert-True ($r.Text -notmatch 'cannot reach connector3\.example\.local over SSH or create') 'the old message is shown'
    Assert-True ($r.Text -match 'connector4\.example\.local: staged in C:\\ProgramData\\AccessConnectorUpdate') "connector4 not staged: $($r.Text)"
    Assert-True ($r.Text -notmatch 'SSH sign-in checked') 'Stage ran the sign-in check'
    $stage4 = Join-Path $remote 'connector4.example.local/ProgramData/AccessConnectorUpdate'
    foreach ($f in 'Invoke-ConnectorUpgradeLocal.ps1','Access-Connector-Installer.exe','job.json','Run-Upgrade.cmd','Logs','TrustedCerts/ca.pem') { Assert-True (Test-Path -LiteralPath (Join-Path $stage4 $f)) "not on connector4: $f" }
}
Invoke-TestCase 'Stage: TrustedCerts on the connector is emptied before the copy: a certificate gone from the staging folder is not left there' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    foreach ($f in 'Installers/Access-Connector-Installer.exe','Configs/tenant2-es-config.json','TrustedCerts/ca.pem') { $null = New-Item -ItemType File -Force -Path (Join-Path $base $f) }
    $tc = Join-Path $remote 'connector4.example.local/ProgramData/AccessConnectorUpdate/TrustedCerts'
    $null = New-Item -ItemType Directory -Force -Path $tc
    foreach ($f in 'retired-ca.pem','other-group.cer','notes.txt') { Set-Content -LiteralPath (Join-Path $tc $f) -Value 'old' }
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Mode', 'Stage', '-Tenant', 'TENANT2', '-Connector', 'connector4.example.local')
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    Assert-Equal (@(Get-ChildItem -LiteralPath $tc -File | ForEach-Object { $_.Name }) -join ',') 'ca.pem' 'TrustedCerts on connector4'
    $empty = @(Get-Calls $sshLog | Where-Object { (Get-SentScript $_) -like "*AccessConnectorUpdate\TrustedCerts'; Get-ChildItem*" })
    Assert-True ($empty.Count -eq 1) "TrustedCerts emptied $($empty.Count) time(s)"
    Assert-True ($r.Text -notmatch 'holds no \.pem') 'warned about a TrustStore folder that holds a certificate'
    # The emptying fails (a folder whose files cannot be removed): the connector's error is named
    # and no certificate is copied. Not as root, who may remove them anyway.
    if ((& id -u) -ne '0') {
        Set-Content -LiteralPath (Join-Path $tc 'retired-ca.pem') -Value 'old'
        & chmod 555 $tc
        try {
            Clear-Calls
            $r = Invoke-Tool @('-Mode', 'Stage', '-Tenant', 'TENANT2', '-Connector', 'connector4.example.local')
        } finally { & chmod 755 $tc }
        Assert-True ($r.Code -eq 1) "exit $($r.Code): $($r.Text)"
        Assert-True ($r.Text -match 'signed in to connector4\.example\.local over SSH, but could not empty C:\\ProgramData\\AccessConnectorUpdate\\TrustedCerts: ') "message: $($r.Text)"
        Assert-True (-not (@(Get-Calls $scpLog) -match 'ca\.pem')) 'a certificate was copied'
    }
    # A TrustStore folder with no .pem, .cer or .crt file in it (here only a .der): the plan warns,
    # and the connector's folder is still emptied, with nothing copied there.
    Set-Content -LiteralPath (Join-Path $tc 'retired-ca.pem') -Value 'old'
    Rename-Item -LiteralPath (Join-Path $base 'TrustedCerts/ca.pem') -NewName 'ca.der'
    try {
        Clear-Calls
        $r = Invoke-Tool @('-Mode', 'Stage', '-Tenant', 'TENANT2', '-Connector', 'connector4.example.local')
    } finally { Rename-Item -LiteralPath (Join-Path $base 'TrustedCerts/ca.der') -NewName 'ca.pem' }
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match '\[note\] TENANT2: its TrustStore folder TrustedCerts holds no \.pem, \.cer or \.crt file, so TrustedCerts on its connectors is emptied') "no warning: $($r.Text)"
    Assert-Equal (@(Get-ChildItem -LiteralPath $tc -File | ForEach-Object { $_.Name }) -join ',') '' 'TrustedCerts on connector4 when the staging folder holds no certificate'
    # A TrustStore folder this account cannot list: no warning and no raw error before the plan;
    # Get-Payload names the error for the connector, which stops before its folder is emptied.
    # Not as root, who may list it anyway.
    if ((& id -u) -ne '0') {
        Set-Content -LiteralPath (Join-Path $tc 'retired-ca.pem') -Value 'old'
        & chmod 000 (Join-Path $base 'TrustedCerts')
        try {
            Clear-Calls
            $r = Invoke-Tool @('-Mode', 'Stage', '-Tenant', 'TENANT2', '-Connector', 'connector4.example.local')
        } finally { & chmod 755 (Join-Path $base 'TrustedCerts') }
        Assert-True ($r.Code -eq 1) "unreadable TrustStore folder: exit $($r.Code): $($r.Text)"
        Assert-True ($r.Text -notmatch 'holds no \.pem') "unreadable TrustStore folder: warned: $($r.Text)"
        Assert-True ($r.Text -match 'connector4\.example\.local: .*denied') "unreadable TrustStore folder: connector's error: $($r.Text)"
        $empty = @(Get-Calls $sshLog | Where-Object { (Get-SentScript $_) -like "*AccessConnectorUpdate\TrustedCerts'; Get-ChildItem*" })
        Assert-True ($empty.Count -eq 0) "unreadable TrustStore folder: TrustedCerts emptied $($empty.Count) time(s)"
        Assert-Equal (@(Get-ChildItem -LiteralPath $tc -File | ForEach-Object { $_.Name }) -join ',') 'retired-ca.pem' 'TrustedCerts on connector4 when the TrustStore folder cannot be listed'
        Remove-Item -LiteralPath (Join-Path $tc 'retired-ca.pem') -Force
    }
    # A group without TrustStore (a hand-written fleet file whose TENANT2 has none): the folder is
    # not passed to the installer, so it is left as it is and the emptying script is never sent.
    $noTs = Join-Path $fd 'fleet.notruststore.psd1'
    [IO.File]::WriteAllText($noTs, @"
@{
    InstallScript = 'Silent Install\Install-AccessConnector.ps1'
    Tenants = @(
        @{ Name = 'TENANT2'; Installer = 'Installers\Access-Connector-Installer.exe'; ConfigFile = 'Configs\tenant2-es-config.json'; Services = 'DirectorySyncService,UserAuthService,VirtualAppService'; ServiceAccount = 'EXAMPLE\svc-access'
           Connectors = @( @{ Host = 'connector4.example.local' } ) }
    )
}
"@)
    Set-Content -LiteralPath (Join-Path $tc 'kept.pem') -Value 'old'
    try {
        Clear-Calls
        $r = Invoke-Tool @('-Fleet', 'notruststore', '-Mode', 'Stage', '-Connector', 'connector4.example.local')
    } finally { Remove-Item -LiteralPath $noTs -Force -ErrorAction SilentlyContinue }
    Assert-True ($r.Code -eq 0 -and $r.Text -match 'connector4\.example\.local: staged in ') "without TrustStore: exit $($r.Code): $($r.Text)"
    $empty = @(Get-Calls $sshLog | Where-Object { (Get-SentScript $_) -like "*AccessConnectorUpdate\TrustedCerts'; Get-ChildItem*" })
    Assert-True ($empty.Count -eq 0) "without TrustStore: TrustedCerts emptied $($empty.Count) time(s)"
    Assert-Equal (@(Get-ChildItem -LiteralPath $tc -File | ForEach-Object { $_.Name }) -join ',') 'kept.pem' 'TrustedCerts on connector4 for a group without TrustStore'
}
Invoke-TestCase 'Stage: signed in, but the folder could not be made: the connector''s own error is named' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    Set-FakeSsh @{ FAKE_SSH_PS_ERROR = "New-Item : Access to the path 'C:\ProgramData\AccessConnectorUpdate' is denied." }; Clear-Calls
    try { $r = Invoke-Tool @('-Mode', 'Stage', '-Tenant', 'TENANT2', '-Connector', 'connector3.example.local') } finally { Set-FakeSsh @{} }
    Assert-True ($r.Code -eq 1) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match "signed in to connector3\.example\.local over SSH, but could not prepare C:\\ProgramData\\AccessConnectorUpdate: New-Item : Access to the path 'C:\\ProgramData\\AccessConnectorUpdate' is denied\. Nothing was copied\.") "message: $($r.Text)"
    Assert-True ($r.Text -notmatch 'At line:1 char:60') 'a position line is shown'
    Assert-True (@(Get-Calls $scpLog).Count -eq 0) 'scp was called'
}
Invoke-TestCase 'Stage: the folder script answers ok only when the folders are there (a file where the folder should be)' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    # A regular file named ProgramData on the stand-in C: drive: New-Item makes no folder under it,
    # with no error, whatever the account running the suite (root included).
    $root = Join-Path $remote 'connector3.example.local'
    $null = New-Item -ItemType Directory -Force -Path $root
    $pd = Join-Path $root 'ProgramData'
    if (Test-Path -LiteralPath $pd) { Remove-Item -LiteralPath $pd -Recurse -Force }
    Set-Content -LiteralPath $pd -Value 'a file where the folder should be'
    try {
        Set-FakeSsh @{}; Clear-Calls
        $r = Invoke-Tool @('-Mode', 'Stage', '-Tenant', 'TENANT2', '-Connector', 'connector3.example.local')
        Assert-True ($r.Code -eq 1) "exit $($r.Code): $($r.Text)"
        Assert-True ($r.Text -match 'signed in to connector3\.example\.local over SSH, but could not prepare C:\\ProgramData\\AccessConnectorUpdate: not made: C:\\ProgramData\\AccessConnectorUpdate\. Nothing was copied\.') "message: $($r.Text)"
        Assert-True (@(Get-Calls $scpLog).Count -eq 0) 'it went on to copy files'
    } finally { Remove-Item -LiteralPath $pd -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'Stage (1.5.3): the folder step goes on standard input; a folder another account owns is refused with nothing changed or copied; otherwise locked, and the copies reset' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    foreach ($f in 'Installers/Access-Connector-Installer.exe','Configs/tenant2-es-config.json','TrustedCerts/ca.pem') { if (-not (Test-Path -LiteralPath (Join-Path $base $f))) { $null = New-Item -ItemType File -Force -Path (Join-Path $base $f) } }
    $dir = 'C:\ProgramData\AccessConnectorUpdate'
    Set-FakeSsh @{ FAKE_ACL_OWNER = 'S-1-5-21-1000-2000-3000-1105' }; Clear-Calls
    try { $r = Invoke-Tool @('-Mode', 'Stage', '-Tenant', 'TENANT2', '-Connector', 'connector4.example.local') } finally { Set-FakeSsh @{} }
    Assert-True ($r.Code -eq 1) "another owner: exit $($r.Code): $($r.Text)"
    $want = "connector4.example.local: signed in to connector4.example.local over SSH, but could not prepare ${dir}: items in it are owned by an account other than Administrators, SYSTEM, the signed-in account or the run-as account, or have entries of their own for an account other than Administrators and SYSTEM: "
    Assert-True ($r.Text.Contains($want) -and $r.Text.Contains('(owner S-1-5-21-1000-2000-3000-1105)') -and $r.Text.Contains('and stage again: the tool then makes the folder anew and locks it. Nothing was copied.')) "another owner: message: $($r.Text)"
    Assert-True (@(Get-Calls $scpLog).Count -eq 0) 'another owner: scp was called'
    Assert-True (-not (Test-Path -LiteralPath $aclLog)) "another owner: icacls was run: $(Get-Content -Raw -LiteralPath $aclLog -ErrorAction SilentlyContinue)"
    $calls = @(Get-Calls $sshLog)
    Assert-True ($calls.Count -eq 1 -and $calls[0].EndsWith('powershell -NoProfile -NonInteractive -Command -')) "another owner: ssh calls: $($calls -join ' | ')"
    # the same connector, every item owned by Administrators
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Mode', 'Stage', '-Tenant', 'TENANT2', '-Connector', 'connector4.example.local')
    Assert-True ($r.Code -eq 0 -and $r.Text.Contains("connector4.example.local: staged in $dir")) "Administrators: exit $($r.Code): $($r.Text)"
    $ic = @(Get-Content -LiteralPath $aclLog)
    $lock = "$dir /inheritance:r /grant:r *S-1-5-32-544:(OI)(CI)F *S-1-5-18:(OI)(CI)F /L /Q"
    Assert-Equal ($ic -join ' | ') "$lock | $dir /setowner *S-1-5-32-544 /T /C /L /Q | $dir\* /reset /T /C /L /Q | $dir\* /reset /T /C /L /Q" 'Administrators: the icacls calls (the lock, then the copies reset)'
    $calls = @(Get-Calls $sshLog)
    Assert-True ($calls[0].EndsWith('powershell -NoProfile -NonInteractive -Command -') -and (Get-SentScript $calls[-1]).Contains("& icacls.exe '$dir\*' /reset /T /C /L /Q")) "Administrators: ssh calls: first $($calls[0]); last $(Get-SentScript $calls[-1])"
    $sent = Get-Content -Raw -LiteralPath $stdinLog
    Assert-True ($sent.StartsWith("`$ProgressPreference='SilentlyContinue'`n& {`nfunction Protect-StageFolder {") -and $sent.TrimEnd().EndsWith("'STAGE_FOLDER: ' + (Protect-StageFolder -Path '$dir' -RunAs '')`n}")) "Administrators: what went on standard input: $($sent.Substring(0, 80))"
}
Invoke-TestCase '-RemoteStageDir (1.5.3): a space, a quote, no drive or a dot folder stops before any connector is contacted, in every mode that uses it' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    $err = Join-Path $base 'stagedir-errors.log'; $audit = Join-Path $base 'stagedir-audit.log'
    $cases = @(
        @{ Mode = 'Stage'; Dir = 'D:\Access Connector Update' }, @{ Mode = 'Verify'; Dir = 'D:\Access Connector Update' },
        @{ Mode = 'SSH'; Dir = 'D:\Access Connector Update' }, @{ Mode = 'RepairKeytab'; Dir = 'D:\Access Connector Update' },
        @{ Mode = 'WinRM'; Dir = 'D:\Access Connector Update' },
        @{ Mode = 'Stage'; Dir = "C:\Connector's stage" }, @{ Mode = 'Stage'; Dir = 'AccessConnectorUpdate' },
        @{ Mode = 'Stage'; Dir = 'C:\' }, @{ Mode = 'Stage'; Dir = '\\server\share\stage' },
        @{ Mode = 'Stage'; Dir = 'C:/ProgramData/stage' }, @{ Mode = 'Stage'; Dir = 'C:\..\stage' }, @{ Mode = 'Stage'; Dir = 'C:\stage&calc' })
    foreach ($c in $cases) {
        Set-FakeSsh @{}; Clear-Calls
        $r = Invoke-Tool @('-Mode', $c.Mode, '-Tenant', 'TENANT2', '-RemoteStageDir', $c.Dir, '-ErrorLog', $err, '-AuditLog', $audit) -NoInput
        $what = "-Mode $($c.Mode) -RemoteStageDir '$($c.Dir)'"
        Assert-True ($r.Code -eq 1) "${what}: exit $($r.Code): $($r.Text)"
        Assert-True ($r.Text.Contains("-RemoteStageDir must be a full path on the connector's own drive, such as C:\ProgramData\AccessConnectorUpdate, with folder names of letters, digits, dot, dash and underscore only (no spaces or quotes). Given: $($c.Dir)")) "${what}: no message: $($r.Text)"
        Assert-True (@(Get-Calls $sshLog).Count -eq 0 -and @(Get-Calls $scpLog).Count -eq 0) "${what}: a connector was contacted"
        Assert-True ($r.Text -notmatch 'SSH sign-in check' -and $r.Text -notmatch 'Type YES' -and $r.Text -notmatch 'Passwords? for tenant' -and $r.Text -notmatch 'no terminal to type it in') "${what}: it went on: $($r.Text)"
        $line = @(Get-Content $audit | Where-Object { $_ -notmatch '^#' })[-1]
        Assert-True ($line -match ' outcome=FAILED ' -and $line -match ' stage=precheck ') "${what}: audit line: $line"
    }
    Assert-True (@(Get-Content -LiteralPath $err | Where-Object { $_ -match '\[precheck\] -RemoteStageDir must be a full path' }).Count -eq $cases.Count) 'not one error-log entry per run'
}
Invoke-TestCase '-RemoteStageDir (1.5.3): a plain folder of another name is used, trailing backslash dropped, with a note that it is not locked; the default name gets no note' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    foreach ($f in 'Installers/Access-Connector-Installer.exe','Configs/tenant2-es-config.json','TrustedCerts/ca.pem') { if (-not (Test-Path -LiteralPath (Join-Path $base $f))) { $null = New-Item -ItemType File -Force -Path (Join-Path $base $f) } }
    $note = '[note] -RemoteStageDir: only a folder named AccessConnectorUpdate is locked to Administrators and SYSTEM, so C:\Stage-2.x_test keeps the permissions it inherits. Make sure only administrators can read or change it.'
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Mode', 'Stage', '-Tenant', 'TENANT2', '-Connector', 'connector4.example.local', '-RemoteStageDir', 'C:\Stage-2.x_test\')
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text.Contains($note)) "no note: $($r.Text)"
    Assert-True ($r.Text.Contains('connector4.example.local: staged in C:\Stage-2.x_test ') -and $r.Text.Contains('C:\Stage-2.x_test\Run-Upgrade.cmd') -and $r.Text.Contains('-File C:\Stage-2.x_test\Invoke-ConnectorUpgradeLocal.ps1 -Prompt')) "folder not named as given: $($r.Text)"
    Assert-True (-not $r.Text.Contains('Stage-2.x_test\\')) 'the trailing backslash was kept'
    Assert-True (@(Get-Calls $sshLog)[0].EndsWith('powershell -NoProfile -NonInteractive -Command -')) "the folder step is not the first ssh call, on standard input: $(@(Get-Calls $sshLog)[0])"
    $mk = Get-Content -Raw -LiteralPath $stdinLog
    Assert-True ($mk.Contains("'STAGE_FOLDER: ' + (Protect-StageFolder -Path 'C:\Stage-2.x_test' -RunAs '')")) "folder script: $mk"
    Assert-True (-not (Test-Path -LiteralPath $aclLog)) "icacls was run on a folder of another name: $(Get-Content -Raw -LiteralPath $aclLog -ErrorAction SilentlyContinue)"
    $stage = Join-Path $remote 'connector4.example.local/Stage-2.x_test'
    foreach ($f in 'Invoke-ConnectorUpgradeLocal.ps1','job.json','Run-Upgrade.cmd','Logs') { Assert-True (Test-Path -LiteralPath (Join-Path $stage $f)) "not staged: $f" }
    # Verify starts the helper from the same folder
    New-VerifyResult 'connector4.example.local' $three
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Mode', 'Verify', '-Connector', 'connector4.example.local', '-RemoteStageDir', 'C:\Stage-2.x_test')
    Assert-True ($r.Code -eq 0) "Verify: exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text.Contains($note)) 'Verify: no note'
    Assert-True (@(Get-Calls $sshLog | Where-Object { $_.EndsWith('powershell -NoProfile -ExecutionPolicy Bypass -File C:\Stage-2.x_test\Invoke-ConnectorUpgradeLocal.ps1 -VerifyOnly 2>&1') }).Count -eq 1) "Verify: the helper was not started from the folder: $(@(Get-Calls $sshLog) -join ' | ')"
    # the default name, written with a trailing backslash: no note
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Mode', 'Stage', '-Tenant', 'TENANT2', '-Connector', 'connector4.example.local', '-RemoteStageDir', 'C:\ProgramData\AccessConnectorUpdate\')
    Assert-True ($r.Code -eq 0) "default: exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -notmatch '\[note\] -RemoteStageDir') "default: a note: $($r.Text)"
    Assert-True ($r.Text.Contains('connector4.example.local: staged in C:\ProgramData\AccessConnectorUpdate ')) "default: $($r.Text)"
    # WinRM mode locks only a folder of that name too (since 1.5.3), so the same note there (here it then stops: WinRM needs Windows)
    $r = Invoke-Tool @('-Mode', 'WinRM', '-Tenant', 'TENANT2', '-RemoteStageDir', 'C:\Stage-2.x_test') -NoInput
    Assert-True ($r.Code -eq 1 -and $r.Text -match '-Mode WinRM needs Windows' -and $r.Text.Contains($note)) "WinRM: exit $($r.Code): $($r.Text)"
    # Discover ignores the switch and does not check it
    $r = Invoke-Tool @('-Mode', 'Discover', '-Connector', 'connector1.example.local', '-RemoteStageDir', 'D:\Access Connector Update', '-ExportCsv', (Join-Path $base 'sheets/stagedir-discover.csv'))
    Assert-True ($r.Code -eq 0) "Discover: exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match '\[ignored\] -RemoteStageDir has no effect with -Mode Discover\.' -and $r.Text -notmatch 'must be a full path') "Discover: $($r.Text)"
}
Invoke-TestCase '-AllowPasswordsInEventLog: in the plan and the audit line, staged in job.json as -SkipDomainCheck is; ignored with Verify and -ImportFleet' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    foreach ($f in 'Installers/Access-Connector-Installer.exe','Configs/tenant2-es-config.json','TrustedCerts/ca.pem') { if (-not (Test-Path -LiteralPath (Join-Path $base $f))) { $null = New-Item -ItemType File -Force -Path (Join-Path $base $f) } }
    $audit = Join-Path $base 'eventlog-audit.log'
    $plan = 'Event logs: -AllowPasswordsInEventLog: a connector whose event log would keep the passwords (module logging, or process command lines in event 4688) is not refused; it warns, and its passwords are to be changed after the run.'
    $jobFile = Join-Path $remote 'connector4.example.local/ProgramData/AccessConnectorUpdate/job.json'
    foreach ($on in $true, $false) {
        Set-FakeSsh @{}; Clear-Calls
        $a = @('-Mode', 'Stage', '-Tenant', 'TENANT2', '-Connector', 'connector4.example.local', '-AuditLog', $audit)
        if ($on) { $a += '-AllowPasswordsInEventLog' }
        $r = Invoke-Tool $a
        Assert-True ($r.Code -eq 0) "Stage, switch ${on}: exit $($r.Code): $($r.Text)"
        Assert-True ($r.Text.Contains($plan) -eq $on) "Stage, switch ${on}: the plan: $($r.Text)"
        $j = Get-Content -Raw -LiteralPath $jobFile | ConvertFrom-Json
        Assert-True ($j.AllowPasswordsInEventLog -eq $on -and $j.SkipDomainCheck -eq $false) "Stage, switch ${on}: job.json says $($j.AllowPasswordsInEventLog)"
        $line = @(Get-Content $audit | Where-Object { $_ -notmatch '^#' })[-1]
        Assert-True ((($line -match ' allowPasswordsInEventLog=True ') -eq $on) -and $line -match ' stage=stage ') "Stage, switch ${on}: audit line: $line"
    }
    # an SSH dry run: in the plan, before the sign-in check; with no terminal it then stops at the first password
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Tenant', 'TENANT2', '-DryRun', '-AllowPasswordsInEventLog', '-AuditLog', $audit) -NoInput
    Assert-True ($r.Code -eq 1 -and $r.Text.Contains($plan) -and $r.Text -match 'no terminal to type it in') "SSH dry run: exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text.IndexOf($plan) -lt $r.Text.IndexOf('Checking the SSH sign-in')) 'SSH dry run: the plan line after the sign-in check'
    $line = @(Get-Content $audit | Where-Object { $_ -notmatch '^#' })[-1]
    Assert-True ($line -match ' allowPasswordsInEventLog=True ') "SSH dry run: audit line: $line"
    # Verify gives no password: ignored, and not in the plan or the audit line
    New-VerifyResult 'connector4.example.local' $three
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Mode', 'Verify', '-Connector', 'connector4.example.local', '-AllowPasswordsInEventLog', '-AuditLog', $audit)
    Assert-True ($r.Code -eq 0 -and $r.Text.Contains('[ignored] -AllowPasswordsInEventLog has no effect with -Mode Verify.') -and -not $r.Text.Contains('Event logs:')) "Verify: exit $($r.Code): $($r.Text)"
    $line = @(Get-Content $audit | Where-Object { $_ -notmatch '^#' })[-1]
    Assert-True ($line -match ' stage=verify ' -and $line -notmatch 'allowPasswordsInEventLog') "Verify: audit line: $line"
    $r = Invoke-Tool @('-ImportFleet', $csv, '-DryRun', '-AllowPasswordsInEventLog')
    Assert-True ($r.Code -eq 0 -and $r.Text.Contains('[ignored] -AllowPasswordsInEventLog has no effect with -ImportFleet.')) "-ImportFleet: exit $($r.Code): $($r.Text)"
}
Invoke-TestCase '-Help of both FleetDeploy scripts: -AllowPasswordsInEventLog, the NOTES on why the default refuses and where that stops a run, and a worked example' {
    foreach ($p in $script, (Join-Path $fd 'Invoke-ConnectorUpgradeLocal.ps1')) {
        $h = (@(& pwsh -NoLogo -NoProfile -File $p -Help 2>&1 | ForEach-Object { [string]$_ }) -join "`n") -replace '\s*\n\s*', ' '
        $n = Split-Path -Leaf $p
        foreach ($want in 'NOTES - PASSWORDS AND EVENT LOGS', 'only on its command line', 'Security event log (event 4688)', 'often forwarded to a central log', 'the CIS Benchmarks and DISA STIGs for Windows Server', 'PowerShell module logging', 'undone at the next policy refresh or not allowed by change control', 'the security team is alerted when it changes', 'Sysmon or endpoint security software', ' -AllowPasswordsInEventLog ') {
            Assert-True ($h.Contains($want)) "${n}: no '$want'"
        }
        Assert-True ($h -match '\.\\Invoke-ConnectorUpgradeLocal\.ps1 -Prompt -AllowPasswordsInEventLog|-SshKey ~/\.ssh/connector_ed25519 -AllowPasswordsInEventLog') "${n}: no worked example"
    }
}
Invoke-TestCase '-Help of the orchestrator (1.5.6): -Mode WinRM names 0x80090322 on connectors with Kerberos Auth Service, the likely cause and the note before anything is asked; CredSSP is marked never tried, with Microsoft''s caution, and is no longer an example; LOGGING: the [winrm] line with the transport message, and masking where white space was changed; two ways on for 0x80090322, SSH or Microsoft''s spn_prefix value (2026-12-12)' {
    $h = (@(& pwsh -NoLogo -NoProfile -File $script -Help 2>&1 | ForEach-Object { [string]$_ }) -join "`n") -replace '\s*\n\s*', ' '
    foreach ($want in 'Runs from Windows over PowerShell remoting with a domain credential per tenant.',
        'On connectors with Kerberos Auth Service WinRM can fail with 0x80090322 (wrong principal); the run then names the likely cause, how to check it, and two ways on: SSH, or Microsoft''s spn_prefix value on this machine (docs/Troubleshooting.md). A run that selects such a group says so in a note before anything is asked.',
        'Kerberos connectors use the same scheduled task with that sign-in. (-Authentication CredSSP would run them directly instead, but it has never been tried with this tool: see -Authentication.)',
        'WinRM only: Negotiate (default), Kerberos, CredSSP or Default. CredSSP has never been tried with this tool. It delegates your credentials to each connector; in Microsoft''s words, "CredSSP caches credentials on the remote server" and "You should enable CredSSP only in the most trusted environments."',
        '# Dry run from Windows over WinRM (a tenant without Kerberos Auth) .\Invoke-AccessConnectorUpgrade.ps1 -Mode WinRM -Tenant TENANT2 -DryRun',
        'Passwords are masked in all output and logs, including the vendor installer logs copied back from each connector, also where the white space inside one was changed (two spaces made one, a tab, a line break and an indent). A password shorter than 4 characters, or of only white space, is masked only in those installer logs, because anywhere else it cannot be told from ordinary text; and where the white space inside a password was changed, it is found only when it has 4 or more characters that are not white space.',
        'In -Mode WinRM, each session that could not be opened also gets one line in the error log, marked [winrm], before the failure''s own entry: the error as PowerShell gave it, as key=value pairs (the connector, the -Authentication value used, the exception type, the transport error code and the HResult as number and 0x hex, WinRM''s own transport message, the error id, inner exceptions, and the error''s message on one line, which holds WinRM''s own text inside PowerShell''s "Connecting to remote server ..." sentence). It is there for a problem report, so that one WinRM failure can be told from another by more than its text. It is written only there, never on screen, and only in a run with -ErrorLog: use that switch in WinRM mode, to have the line when a session fails. The tool does not add the account''s name to the line. It does not remove a name that WinRM''s own text holds either, and the line always names the connector: replace host, domain and account names in it before you send it to anyone.') {
        Assert-True ($h.Contains($want)) "the help has no '$want'"
    }
    # CredSSP is no example any more (it was the help's only WinRM example, a whole-fleet run), and
    # the examples still hold at least four runnable commands
    $ex = $h.Substring($h.IndexOf(' EXAMPLES ')); $ex = $ex.Substring(0, $ex.IndexOf(' OUTPUT '))
    Assert-True ($ex -notmatch 'CredSSP' -and $h -notmatch 'Whole fleet from Windows over WinRM') "CredSSP is still an example: $ex"
    Assert-True ([regex]::Matches($ex, '[./\\]Invoke-AccessConnectorUpgrade\.ps1 ').Count -ge 4) "fewer than four runnable examples: $ex"
    Assert-True ($h -notmatch 'the run then says why') 'the help still says the run gives the cause as fact'
    # SSH is no longer the only way named (the sentence before 2026-12-12), nor called the proven route
    Assert-True ($h -notmatch 'Use SSH for those|proven route') 'the help still names SSH as the only way for connectors with Kerberos Auth Service'
}
Invoke-TestCase 'helper: -Schedule with -RunAsTask is refused before anything is asked or written' {
    $hp = Join-Path $fd 'Invoke-ConnectorUpgradeLocal.ps1'
    $err = Join-Path $base 'helper-errors.log'; $audit = Join-Path $base 'helper-audit.log'
    $out = '' | & pwsh -NoLogo -NoProfile -File $hp -Prompt -Schedule '2099-01-01 22:30' -RunAsTask -AuditLog $audit -ErrorLog $err 2>&1
    $code = $LASTEXITCODE; $t = (@($out | ForEach-Object { [string]$_ }) -join "`n") -replace '\s*\n\s*', ' '
    Assert-True ($code -eq 1) "exit ${code}: $t"
    Assert-True ($t -match '-Schedule cannot be used with -RunAsTask: -RunAsTask starts the work now\. To schedule the job under another account, use -Prompt -Schedule, and give the account at its prompt or with -RunAsUser\.') "message: $t"
    Assert-True ($t -notmatch 'password') "a password was asked: $t"
    Assert-True ((Get-Content -Raw -LiteralPath $err) -match '\[ERROR\] \[args\] -Schedule cannot be used with -RunAsTask') 'error log'
    $line = @(Get-Content $audit | Where-Object { $_ -notmatch '^#' })[-1]
    Assert-True ($line -match ' outcome=FAILED ' -and $line -match ' stage=args') "audit line: $line"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $fd 'secrets.dat'))) 'secrets.dat was written'
}
Invoke-TestCase 'helper: -Schedule with -RunAsUser is no longer refused as a switch conflict (it names the account of the scheduled job)' {
    $hp = Join-Path $fd 'Invoke-ConnectorUpgradeLocal.ps1'
    $err = Join-Path $base 'helper-errors-2.log'; $audit = Join-Path $base 'helper-audit-2.log'
    # past the switch checks, this stops at the elevation check (not Windows, or not elevated): nothing asked or written
    $out = '' | & pwsh -NoLogo -NoProfile -File $hp -Prompt -Schedule '2099-01-01 22:30' -RunAsUser 'EXAMPLE\svc-access' -AuditLog $audit -ErrorLog $err 2>&1
    $code = $LASTEXITCODE; $t = (@($out | ForEach-Object { [string]$_ }) -join "`n") -replace '\s*\n\s*', ' '
    Assert-True ($code -eq 1) "exit ${code}: $t"
    Assert-True ($t -notmatch 'cannot be used with') "refused as a conflict: $t"
    $line = @(Get-Content $audit | Where-Object { $_ -notmatch '^#' })[-1]
    Assert-True ($line -notmatch ' stage=args') "audit line: $line"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $fd 'secrets.dat'))) 'secrets.dat was written'
}

# ---------------------------------------------------------------- -Mode Verify exit code
Invoke-TestCase 'Verify: a red line gives exit 1 and one error-log entry naming what is red; green and yellow lines do not' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    New-VerifyResult 'connector1.example.local' $four -Keytab 6 -SelfSigned
    New-VerifyResult 'connector2.example.local' $four
    New-VerifyResult 'connector3.example.local' $three -Java 2 -Flag 1
    New-VerifyResult 'connector4.example.local' $three -Java 2 -Flag 2
    $err = Join-Path $base 'verify-errors.log'; $audit = Join-Path $base 'verify-audit.log'
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Mode', 'Verify', '-ErrorLog', $err, '-AuditLog', $audit)
    Assert-True ($r.Code -eq 1) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match '\[ERROR\] TENANT1 +connector1\.example\.local v26\.10\.0\.0 \| services 4/4 up \| java flag 4/4 keytab EMPTY \(6 bytes\) \| certificate SELF-SIGNED') "connector1 line: $($r.Text)"
    Assert-True ($r.Text -match '\[OK +\] TENANT1 +connector2\.example\.local' -and $r.Text -match '\[WARN +\] TENANT2 +connector3\.example\.local' -and $r.Text -match '\[OK +\] TENANT2 +connector4\.example\.local') 'colours of the other lines'
    $entries = @(Get-Content -LiteralPath $err | Where-Object { $_ -match '\[verify\]' })
    Assert-True ($entries.Count -eq 1) "error-log entries: $($entries -join ' | ')"
    Assert-True ($entries[0] -match 'connector1\.example\.local \(TENANT1\): red in Verify: keytab EMPTY \(6 bytes\); certificate SELF-SIGNED by the installer') "entry: $($entries[0])"
    Assert-True (@([regex]::Matches($r.Text, 'red in Verify')).Count -eq 0) 'the entry was also shown on screen'
    $line = @(Get-Content $audit | Where-Object { $_ -notmatch '^#' })[-1]
    Assert-True ($line -match ' outcome=FAILED ' -and $line -match ' stage=verify ' -and $line -match 'detail="notRead=0 red=1"') "audit line: $line"
    Assert-True ($r.Text -notmatch 'SSH sign-in checked') 'Verify ran the sign-in check'
    # Verify copies the helper only: TrustedCerts on the connectors is left alone, also for a
    # group with TrustStore (connector4, TENANT2), and its emptying script is never sent.
    Assert-True (@(Get-Calls $sshLog | Where-Object { $_ -match 'connector4\.example\.local' }).Count -gt 0) 'Verify did not reach connector4'
    $empty = @(Get-Calls $sshLog | Where-Object { (Get-SentScript $_) -like "*AccessConnectorUpdate\TrustedCerts'; Get-ChildItem*" })
    Assert-True ($empty.Count -eq 0) "Verify emptied TrustedCerts $($empty.Count) time(s)"
}
Invoke-TestCase 'Verify: green and yellow lines only: exit 0, nothing in the error log' {
    $err = Join-Path $base 'verify-errors-2.log'
    $r = Invoke-Tool @('-Mode', 'Verify', '-Connector', 'connector2.example.local,connector3.example.local,connector4.example.local', '-ErrorLog', $err)
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    Assert-True (-not (Test-Path -LiteralPath $err)) 'an error was logged'
}
Invoke-TestCase 'Verify: a service that is not running is red: exit 1' {
    New-VerifyResult 'connector2.example.local' $four -Stopped 'UserAuthService'
    $err = Join-Path $base 'verify-errors-3.log'
    $r = Invoke-Tool @('-Mode', 'Verify', '-Connector', 'connector2.example.local', '-ErrorLog', $err)
    Assert-True ($r.Code -eq 1) "exit $($r.Code): $($r.Text)"
    Assert-True ((Get-Content -Raw -LiteralPath $err) -match 'red in Verify: not running: UserAuth=Stopped') 'entry'
}

# ---------------------------------------------------------------- a connector listed twice in a hand-written fleet file
# connector1 in two Kerberos entries (the second in capitals), connector4 twice in one entry.
$twiceFleet = Join-Path $fd 'fleet.twice.psd1'
$kerb = "Installer = 'Installers\Access-Connector-Installer.exe'; ConfigFile = 'Configs\tenant2-es-config.json'; Pfx = 'ChildCerts\connector.example.local.pfx'; ServiceAccount = 'EXAMPLE\svc-access'"
[IO.File]::WriteAllText($twiceFleet, @"
@{
    InstallScript = 'Silent Install\Install-AccessConnector.ps1'
    Tenants = @(
        @{ Name = 'TENANT1'; $kerb; Services = 'DirectorySyncService,UserAuthService,KerberosAuthService,VirtualAppService'
           Connectors = @( @{ Host = 'connector1.example.local' }; @{ Host = 'connector2.example.local' } ) }
        @{ Name = 'TENANT1-KERB'; $kerb; Services = 'UserAuthService,KerberosAuthService'
           Connectors = @( @{ Host = 'CONNECTOR1.example.local' } ) }
        @{ Name = 'TENANT2'; Installer = 'Installers\Access-Connector-Installer.exe'; ConfigFile = 'Configs\tenant2-es-config.json'; Services = 'DirectorySyncService,UserAuthService,VirtualAppService'
           Connectors = @( @{ Host = 'connector3.example.local' }; @{ Host = 'connector4.example.local' }; @{ Host = 'Connector4.Example.Local' } ) }
    )
}
"@)
foreach ($f in 'Installers/Access-Connector-Installer.exe','Configs/tenant2-es-config.json','TrustedCerts/ca.pem','ChildCerts/connector.example.local.pfx') { $p = Join-Path $base $f; if (-not (Test-Path -LiteralPath $p)) { $null = New-Item -ItemType File -Force -Path $p } }
Invoke-TestCase 'a connector listed twice among the selected fleet entries (any case): every mode that changes or stages a connector refuses the run, naming it and its entries, before anything is contacted' {
    $err = Join-Path $base 'twice-errors.log'; $audit = Join-Path $base 'twice-audit.log'
    $runs = @(
        @('-DryRun', '-ParallelTenants', '-ErrorLog', $err, '-AuditLog', $audit),
        @('-ParallelTenants', '-Yes'),
        @('-Parallel', '-Yes'),
        @('-Mode', 'Stage'),
        @('-Mode', 'WinRM', '-DryRun', '-Parallel'),
        @('-Mode', 'RepairKeytab', '-DryRun'),
        @('-Mode', 'RepairCertificate', '-Yes'))
    foreach ($a in $runs) {
        Set-FakeSsh @{}; Clear-Calls
        $r = Invoke-Tool (@('-Fleet', 'twice') + $a) -NoInput
        $what = $a -join ' '
        Assert-True ($r.Code -eq 1) "${what}: exit $($r.Code): $($r.Text)"
        Assert-True ($r.Text -match 'A connector is listed more than once in the fleet entries this run selects\. It would be done once for each listing, and two of those runs can be at the same moment: with -Parallel, or with -ParallelTenants when the listings hold the same place in two entries\. List each connector once, in one entry only \(when it is in two entries, -Tenant can select one of them\)\. Nothing was contacted:') "${what}: no refusal: $($r.Text)"
        Assert-True ($r.Text -match 'connector1\.example\.local: TENANT1, TENANT1-KERB') "${what}: connector1 and its two entries not named: $($r.Text)"
        Assert-True ($r.Text -notmatch 'connector2\.example\.local: ' -and $r.Text -notmatch 'connector3\.example\.local: ') "${what}: a connector listed once is named"
        Assert-True ($r.Text -notmatch 'PLAN - mode' -and $r.Text -notmatch 'SSH sign-in checked') "${what}: it went on to the plan or the sign-in check"
        Assert-True (@(Get-Calls $sshLog).Count -eq 0 -and @(Get-Calls $scpLog).Count -eq 0) "${what}: ssh or scp was called"
        if ($a -notcontains 'RepairKeytab' -and $a -notcontains 'RepairCertificate') {
            Assert-True ($r.Text -match 'connector4\.example\.local: TENANT2, TENANT2') "${what}: connector4, twice in one entry, not named: $($r.Text)"
        } else {
            # the repair modes leave out TENANT2, which has no Kerberos Auth, before the check
            Assert-True ($r.Text -notmatch 'connector4\.example\.local: ') "${what}: connector4, in an entry the mode leaves out, is named: $($r.Text)"
        }
    }
    $el = Get-Content -Raw -LiteralPath $err
    Assert-True ($el -match '\[fleet\] A connector is listed more than once' -and $el -match 'connector1\.example\.local: TENANT1, TENANT1-KERB') "error log: $el"
    $line = @(Get-Content $audit | Where-Object { $_ -notmatch '^#' })[-1]
    Assert-True ($line -match ' outcome=FAILED ' -and $line -match ' stage=fleet ') "audit line: $line"
    # -Connector alone selects both entries of connector1, and only it
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Fleet', 'twice', '-Mode', 'Stage', '-Connector', 'connector1.example.local')
    Assert-True ($r.Code -eq 1 -and $r.Text -match 'connector1\.example\.local: TENANT1, TENANT1-KERB' -and $r.Text -notmatch 'connector4\.example\.local: ') "-Connector: $($r.Text)"
    Assert-True (@(Get-Calls $sshLog).Count -eq 0) '-Connector: ssh was called'
    # -Tenant naming the entry that lists connector4 twice is refused too
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Fleet', 'twice', '-Mode', 'Stage', '-Tenant', 'TENANT2')
    Assert-True ($r.Code -eq 1 -and $r.Text -match 'connector4\.example\.local: TENANT2, TENANT2' -and $r.Text -notmatch 'connector1\.example\.local: ') "-Tenant TENANT2: $($r.Text)"
    Assert-True (@(Get-Calls $sshLog).Count -eq 0 -and @(Get-Calls $scpLog).Count -eq 0) '-Tenant TENANT2: ssh or scp was called'
}
Invoke-TestCase 'a connector listed twice: -Tenant selecting one of its entries runs, with that entry''s job' {
    Set-FakeSsh @{}; Clear-Calls
    $stage1 = Join-Path $remote 'CONNECTOR1.example.local/ProgramData/AccessConnectorUpdate'
    $r = Invoke-Tool @('-Fleet', 'twice', '-Mode', 'Stage', '-Tenant', 'TENANT1-KERB')
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -notmatch 'listed more than once') 'refused or noted'
    Assert-True ($r.Text -match 'CONNECTOR1\.example\.local: staged in C:\\ProgramData\\AccessConnectorUpdate') "not staged: $($r.Text)"
    $job = Get-Content -Raw -LiteralPath (Join-Path $stage1 'job.json') | ConvertFrom-Json
    Assert-Equal (@($job.Services) -join ',') 'UserAuthService,KerberosAuthService' 'the staged job''s services'
}
Invoke-TestCase 'a connector listed twice: Verify only reads, so it notes the connector and reads it once for each listing' {
    New-VerifyResult 'connector1.example.local' $four
    New-VerifyResult 'CONNECTOR1.example.local' $four
    New-VerifyResult 'connector2.example.local' $four   # an earlier case left it red
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Fleet', 'twice', '-Mode', 'Verify', '-Connector', 'connector1.example.local')
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match '\[WARN +\] \[note\] A connector is listed more than once in the fleet entries this run selects; Verify reads it once for each listing\. An upgrade or Stage run would refuse it, and so would a repair run that keeps both listings\. List each connector once, in one entry only: connector1\.example\.local: TENANT1, TENANT1-KERB') "no note: $($r.Text)"
    Assert-True ($r.Text -match '\[OK +\] TENANT1 +connector1\.example\.local' -and $r.Text -match '\[OK +\] TENANT1-KERB +CONNECTOR1\.example\.local') "not read once for each listing: $($r.Text)"
    $r = Invoke-Tool @('-Fleet', 'twice', '-Mode', 'Verify', '-Connector', 'connector2.example.local')
    Assert-True ($r.Code -eq 0 -and $r.Text -notmatch 'listed more than once') "a connector listed once is noted: $($r.Text)"
}
Remove-Item -LiteralPath $twiceFleet -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------- two fleet entries of one Name (1.6.0)
# TENANT1 (Kerberos Auth, connector1), TENANT2 (connector3) and tenant1 (connector2, with a
# misspelt setting): two entries of one Name, compared without regard to letter case.
$dupFleet = Join-Path $fd 'fleet.dupname.psd1'
$plain3 = "Installer = 'Installers\Access-Connector-Installer.exe'; ConfigFile = 'Configs\tenant2-es-config.json'; Services = 'DirectorySyncService,UserAuthService,VirtualAppService'"
# the second entry of the Name has a configuration file of its own (so its draft row differs from TENANT1's)
$plain3b = "Installer = 'Installers\Access-Connector-Installer.exe'; ConfigFile = 'Configs\tenant1-es-config.json'; Services = 'DirectorySyncService,UserAuthService,VirtualAppService'"
[IO.File]::WriteAllText($dupFleet, @"
@{
    InstallScript = 'Silent Install\Install-AccessConnector.ps1'
    Tenants = @(
        @{ Name = 'TENANT1'; $kerb; Services = 'DirectorySyncService,UserAuthService,KerberosAuthService,VirtualAppService'
           Connectors = @( @{ Host = 'connector1.example.local' } ) }
        @{ Name = 'TENANT2'; $plain3
           Connectors = @( @{ Host = 'connector3.example.local' } ) }
        @{ Name = 'tenant1'; $plain3b; ProxyHots = 'proxy.example.local'
           Connectors = @( @{ Host = 'connector2.example.local' } ) }
    )
}
"@)
$script:NameRule = 'Each fleet entry needs a Name of its own\. Names are compared without regard to letter case and to spaces before or after them\.'
$script:NameRefusal = $script:NameRule + ' A run keeps the passwords, the accounts, the checks of the settings and files, and the stop after a failure by Name, so two entries of one Name would be mixed\. Nothing was contacted:'
foreach ($f in 'Installers/Access-Connector-Installer.exe','Configs/tenant2-es-config.json','TrustedCerts/ca.pem','ChildCerts/connector.example.local.pfx') { $p = Join-Path $base $f; if (-not (Test-Path -LiteralPath $p)) { $null = New-Item -ItemType File -Force -Path $p } }
Invoke-TestCase 'two fleet entries of one Name (1.6.0): a dry run, a real run, Stage, the repair modes and WinRM mode refuse the fleet file before the plan, any prompt or any connection, naming both entries; also when -Tenant selects neither; in both logs' {
    $err = Join-Path $base 'dupname-errors.log'; $audit = Join-Path $base 'dupname-audit.log'
    $runs = @(
        @('-DryRun', '-ErrorLog', $err, '-AuditLog', $audit),
        @('-Yes'),
        @(),
        @('-ParallelTenants', '-DryRun'),
        @('-Parallel', '-Yes'),
        @('-Mode', 'Stage'),
        @('-Mode', 'RepairKeytab', '-DryRun'),
        @('-Mode', 'RepairKeytab'),
        @('-Mode', 'RepairCertificate', '-DryRun'),
        @('-Mode', 'RepairCertificate', '-Yes'),
        @('-Mode', 'WinRM', '-DryRun'),
        @('-Mode', 'WinRM', '-Yes'),
        @('-Tenant', 'TENANT2', '-DryRun'),
        @('-Tenant', 'TENANT1', '-Mode', 'Stage'),
        @('-Connector', 'connector3.example.local', '-Mode', 'Stage'))
    foreach ($a in $runs) {
        Set-FakeSsh @{}; Clear-Calls
        $r = Invoke-Tool (@('-Fleet', 'dupname') + $a) -NoInput
        $what = $(if ($a.Count) { $a -join ' ' } else { 'a real run, no switches' })
        Assert-True ($r.Code -eq 1) "${what}: exit $($r.Code): $($r.Text)"
        Assert-True ($r.Text -match ($script:NameRefusal + " 'TENANT1' \(entry 1\), 'tenant1' \(entry 3\)")) "${what}: no refusal naming both entries: $($r.Text)"
        Assert-True ($r.Text -notmatch "'TENANT2'") "${what}: an entry with a Name of its own is named"
        Assert-True ($r.Text -notmatch 'PLAN - mode' -and $r.Text -notmatch 'SSH sign-in check' -and $r.Text -notmatch 'Type YES' -and $r.Text -notmatch 'no terminal to type it in' -and $r.Text -notmatch 'needs Windows') "${what}: it went on to the plan, a check, a prompt or another refusal: $($r.Text)"
        Assert-True (@(Get-Calls $sshLog).Count -eq 0 -and @(Get-Calls $scpLog).Count -eq 0) "${what}: ssh or scp was called"
    }
    $el = Get-Content -Raw -LiteralPath $err
    Assert-True ($el -match ('\[fleet\] ' + $script:NameRule) -and $el -match "'TENANT1' \(entry 1\), 'tenant1' \(entry 3\)") "error log: $el"
    $line = @(Get-Content $audit | Where-Object { $_ -notmatch '^#' })[-1]
    Assert-True ($line -match ' outcome=FAILED ' -and $line -match ' stage=fleet ' -and $line -match "'TENANT1' \(entry 1\), 'tenant1' \(entry 3\)") "audit line: $line"
}
Invoke-TestCase 'two fleet entries of one Name (1.6.0): the same case twice, spaces around one Name, and an entry with no Name are refused too' {
    $one = "Installer = 'Installers\Access-Connector-Installer.exe'; ConfigFile = 'Configs\tenant2-es-config.json'; Services = 'DirectorySyncService,UserAuthService'"
    $cases = [ordered]@{
        'same' = @{ Body = "@{ Name = 'TENANT1'; $one; Connectors = @( @{ Host = 'connector1.example.local' } ) }`n@{ Name = 'TENANT1'; $one; Connectors = @( @{ Host = 'connector2.example.local' } ) }"; Want = "'TENANT1' \(entry 1\), 'TENANT1' \(entry 2\)" }
        'space' = @{ Body = "@{ Name = 'TENANT2'; $one; Connectors = @( @{ Host = 'connector3.example.local' } ) }`n@{ Name = 'TENANT1'; $one; Connectors = @( @{ Host = 'connector1.example.local' } ) }`n@{ Name = ' TENANT1 '; $one; Connectors = @( @{ Host = 'connector2.example.local' } ) }"; Want = "'TENANT1' \(entry 2\), ' TENANT1 ' \(entry 3\)" }
        'noname' = @{ Body = "@{ Name = 'TENANT1'; $one; Connectors = @( @{ Host = 'connector1.example.local' } ) }`n@{ $one; Connectors = @( @{ Host = 'connector2.example.local' } ) }"; Want = 'entry 2 has no Name' }
    }
    foreach ($k in $cases.Keys) {
        $file = Join-Path $fd "fleet.dup$k.psd1"
        [IO.File]::WriteAllText($file, "@{`n    InstallScript = 'Silent Install\Install-AccessConnector.ps1'`n    Tenants = @(`n" + $cases[$k].Body + "`n    )`n}`n")
        try {
            foreach ($a in @(@('-DryRun'), @('-Mode', 'Stage'), @('-Mode', 'WinRM', '-DryRun'))) {
                Set-FakeSsh @{}; Clear-Calls
                $r = Invoke-Tool (@('-Fleet', "dup$k") + $a) -NoInput
                Assert-True ($r.Code -eq 1 -and $r.Text -match ($script:NameRefusal + ' ' + $cases[$k].Want)) "${k}, $($a -join ' '): $($r.Text)"
                Assert-True (@(Get-Calls $sshLog).Count -eq 0 -and @(Get-Calls $scpLog).Count -eq 0) "${k}, $($a -join ' '): ssh or scp was called"
            }
        } finally { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
    }
}
Invoke-TestCase 'two fleet entries of one Name (1.6.0): Verify reads each connector with its own entry, so it notes the fleet file and goes on: each line under its own entry, each entry''s unknown settings named; -Tenant selects both' {
    New-VerifyResult 'connector1.example.local' $four
    New-VerifyResult 'connector2.example.local' $three
    New-VerifyResult 'connector3.example.local' $three
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Fleet', 'dupname', '-Mode', 'Verify')
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match ('\[WARN +\] \[note\] ' + $script:NameRule + " Verify reads each connector with its own entry, so its report is not changed by this; SSH, WinRM, Stage and the repair modes refuse this fleet file: 'TENANT1' \(entry 1\), 'tenant1' \(entry 3\)")) "no note: $($r.Text)"
    Assert-True ($r.Text -match '\[OK +\] TENANT1 +connector1\.example\.local' -and $r.Text -match '\[OK +\] TENANT2 +connector3\.example\.local' -and $r.Text -match '\[OK +\] tenant1 +connector2\.example\.local') "not each under its own entry: $($r.Text)"
    # the misspelt setting of the second entry of the Name is named (by the entry, not by the Name)
    Assert-True ($r.Text -match '\[note\] tenant1: unknown fleet setting\(s\) ignored: ProxyHots') "the second entry's unknown setting is not named: $($r.Text)"
    $r = Invoke-Tool @('-Fleet', 'dupname', '-Mode', 'Verify', '-Tenant', 'TENANT1')
    Assert-True ($r.Code -eq 0 -and $r.Text -match '\[OK +\] TENANT1 +connector1\.example\.local' -and $r.Text -match '\[OK +\] tenant1 +connector2\.example\.local' -and $r.Text -notmatch 'connector3\.example\.local') "-Tenant TENANT1: $($r.Text)"
}
Invoke-TestCase 'two fleet entries of one Name (1.6.0): Discover notes the fleet file and goes on; its draft never gives two groups one Group name (the second entry of the Name, with other settings, gets a name of its own), and its import writes a fleet file whose Names are distinct' {
    $out = Join-Path $base 'sheets/dupname-draft.csv'
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Fleet', 'dupname', '-Mode', 'Discover', '-ExportCsv', $out)
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match ('\[WARN +\] \[note\] ' + $script:NameRule + " Discover reads each connector with its own entry; in the draft, entries of one Name become one Group when their settings are the same, and otherwise one of them gets a Group name of its own \(the name with -2 added\); SSH, WinRM, Stage and the repair modes refuse this fleet file: 'TENANT1' \(entry 1\), 'tenant1' \(entry 3\)")) "no note: $($r.Text)"
    $rows = @(Import-Csv -LiteralPath $out)
    $groups = @($rows | ForEach-Object { $_.Group })
    Assert-Equal ($groups -join ',') 'TENANT1,TENANT2,tenant1-2' 'the Group names in the draft'
    # imported (the stand-in ssh finds no connector, so Services is filled in by hand)
    foreach ($x in $rows) { $x.Services = 'DirectorySyncService,UserAuthService' }
    $good = Join-Path $base 'sheets/dupname-good.csv'; $rows | Export-Csv -LiteralPath $good -NoTypeInformation -Encoding utf8BOM
    $new = Join-Path $base 'sheets/fleet.from-dupname.psd1'
    $i = Invoke-Tool @('-ImportFleet', $good, '-FleetConfig', $new) -NoInput
    Assert-True ($i.Code -eq 0) "import: exit $($i.Code): $($i.Text)"
    $names = @((Import-PowerShellDataFile -LiteralPath $new).Tenants | ForEach-Object { [string]$_.Name })
    Assert-Equal ($names -join ',') 'TENANT1,TENANT2,tenant1-2' 'the Names written'
    Assert-Equal @(Get-FleetNameProblems @((Import-PowerShellDataFile -LiteralPath $new).Tenants)).Count 0 'two Names written are one'
}
Invoke-TestCase 'fleet entry names (1.6.0): spaces around a Name are not part of it: -Tenant selects the entry by the Name without them, and the run shows it so' {
    $file = Join-Path $fd 'fleet.padded.psd1'
    [IO.File]::WriteAllText($file, "@{`n    InstallScript = 'Silent Install\Install-AccessConnector.ps1'`n    Tenants = @(`n        @{ Name = ' TENANT2 '; $plain3; Connectors = @( @{ Host = 'connector3.example.local' } ) }`n    )`n}`n")
    try {
        New-VerifyResult 'connector3.example.local' $three
        Set-FakeSsh @{}; Clear-Calls
        $r = Invoke-Tool @('-Fleet', 'padded', '-Mode', 'Verify', '-Tenant', 'TENANT2')
        Assert-True ($r.Code -eq 0 -and $r.Text -notmatch 'Unknown tenant' -and $r.Text -match '\[OK +\] TENANT2 +connector3\.example\.local' -and $r.Text -notmatch '\[note\] Each fleet entry') "exit $($r.Code): $($r.Text)"
    } finally { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
}
Remove-Item -LiteralPath $dupFleet -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------- -Connector names that select nothing
Invoke-TestCase '-Connector: a host not in the fleet file, or in a group -Tenant leaves out, stops the run before any connector is contacted; case does not matter' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    $err = Join-Path $base 'connector-errors.log'; $audit = Join-Path $base 'connector-audit.log'
    Set-FakeSsh @{}; Clear-Calls
    $r = Invoke-Tool @('-Mode', 'Verify', '-Tenant', 'TENANT1', '-Connector', 'connector1.example.local,conector2.example.local', '-ErrorLog', $err, '-AuditLog', $audit)
    Assert-True ($r.Code -eq 1) "typo: exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match 'Unknown connector\(s\): conector2\.example\.local \(not in the fleet file in use\)\. Name each by its Host value in the fleet file\. Nothing was contacted\.') "typo: message: $($r.Text)"
    Assert-True ($r.Text -notmatch 'PLAN - mode') 'typo: a plan was shown'
    Assert-True (@(Get-Calls $sshLog).Count -eq 0 -and @(Get-Calls $scpLog).Count -eq 0) 'typo: a connector was contacted'
    Assert-True ((Get-Content -Raw -LiteralPath $err) -match '\[fleet\] Unknown connector\(s\): conector2\.example\.local') 'typo: error log'
    $line = @(Get-Content $audit | Where-Object { $_ -notmatch '^#' })[-1]
    Assert-True ($line -match ' outcome=FAILED ' -and $line -match ' stage=fleet ') "typo: audit line: $line"
    $r = Invoke-Tool @('-Mode', 'Stage', '-Tenant', 'TENANT1', '-Connector', 'connector1.example.local,connector3.example.local,nosuch.example.invalid')
    Assert-True ($r.Code -eq 1) "other group: exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match 'Unknown connector\(s\): connector3\.example\.local \(in TENANT2, which -Tenant leaves out\); nosuch\.example\.invalid \(not in the fleet file in use\)\.') "other group: message: $($r.Text)"
    Assert-True (@(Get-Calls $sshLog).Count -eq 0 -and @(Get-Calls $scpLog).Count -eq 0) 'other group: a connector was contacted'
    # a plan that -Tenant leaves empty gets this message too, not the general 'No connectors selected'
    $r = Invoke-Tool @('-Mode', 'Verify', '-Tenant', 'TENANT1', '-Connector', 'connector3.example.local')
    Assert-True ($r.Code -eq 1) "empty plan: exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match 'Unknown connector\(s\): connector3\.example\.local \(in TENANT2, which -Tenant leaves out\)\. Name each' -and $r.Text -notmatch 'No connectors selected') "empty plan: message: $($r.Text)"
    Assert-True (@(Get-Calls $sshLog).Count -eq 0 -and @(Get-Calls $scpLog).Count -eq 0) 'empty plan: a connector was contacted'
    # the fleet file's spelling is matched without regard to case, as before; a host of a group named with -Tenant passes
    New-VerifyResult 'connector4.example.local' $three
    $r = Invoke-Tool @('-Mode', 'Verify', '-Tenant', 'TENANT2', '-Connector', 'CONNECTOR4.Example.Local')
    Assert-True ($r.Code -eq 0) "case: exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -notmatch 'Unknown connector' -and $r.Text -match '\[OK +\] TENANT2 +connector4\.example\.local') "case: $($r.Text)"
    # a hand-written fleet file may list a host in two groups: both are named; a host named twice, in any case, is named once
    $two = Join-Path $base 'fleet-two-groups.psd1'
    Set-Content -LiteralPath $two -Value "@{ Tenants = @(`n  @{ Name = 'GROUPA'; Connectors = @( @{ Host = 'h1.example.invalid' } ) }`n  @{ Name = 'GROUPB'; Connectors = @( @{ Host = 'h2.example.invalid' } ) }`n  @{ Name = 'GROUPC'; Connectors = @( @{ Host = 'h2.example.invalid' } ) }`n) }"
    Clear-Calls
    try { $r = Invoke-Tool @('-Mode', 'Verify', '-FleetConfig', $two, '-Tenant', 'GROUPA', '-Connector', 'h1.example.invalid,h2.example.invalid,H2.EXAMPLE.INVALID,nope.example.invalid,NOPE.example.invalid') }
    finally { Remove-Item -LiteralPath $two -Force }
    Assert-True ($r.Code -eq 1) "two groups: exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match 'Unknown connector\(s\): h2\.example\.invalid \(in GROUPB and GROUPC, which -Tenant leaves out\); nope\.example\.invalid \(not in the fleet file in use\)\. Name each') "two groups: message: $($r.Text)"
    Assert-True (@(Get-Calls $sshLog).Count -eq 0 -and @(Get-Calls $scpLog).Count -eq 0) 'two groups: a connector was contacted'
}
Invoke-TestCase '-Connector in the repair modes: a host of a group the mode leaves out is named in the note; without -Connector the note names groups only' {
    if (-not (Test-Path -LiteralPath (Join-Path $fd 'fleet.psd1'))) { $null = Invoke-Tool @('-ImportFleet', $csv) }
    $null = New-Item -ItemType File -Force -Path (Join-Path $base 'ChildCerts/connector.example.local.pfx')   # an empty placeholder
    # the sign-in check fails on the host the mode keeps, so each run stops there, before YES and any password
    Set-FakeSsh @{ FAKE_SSH_FAIL_HOST = 'connector1.example.local'; FAKE_SSH_FAIL_TEXT = 'Host key verification failed.' }; Clear-Calls
    try {
        $rk = Invoke-Tool @('-Mode', 'RepairKeytab', '-Connector', 'connector1.example.local,connector3.example.local') -NoInput
        $rc = Invoke-Tool @('-Mode', 'RepairCertificate', '-Connector', 'connector1.example.local,connector3.example.local,connector4.example.local') -NoInput
        $rn = Invoke-Tool @('-Mode', 'RepairKeytab') -NoInput
    } finally { Set-FakeSsh @{} }
    Assert-True ($rk.Text -match '\[note\] No Kerberos service, left out: TENANT2 \(connector3\.example\.local\)') "RepairKeytab: $($rk.Text)"
    Assert-True ($rk.Text -match 'cannot reach connector1\.example\.local over SSH' -and $rk.Text -notmatch 'Unknown connector') "RepairKeytab did not go on with connector1: $($rk.Text)"
    Assert-True ($rc.Text -match '\[note\] No Kerberos service or no Pfx in the fleet file, left out: TENANT2 \(connector3\.example\.local, connector4\.example\.local\)') "RepairCertificate: $($rc.Text)"
    Assert-True ($rn.Text -match '\[note\] No Kerberos service, left out: TENANT2(?! \()') "no -Connector: $($rn.Text)"
    Assert-True (@(Get-Calls $sshLog | Where-Object { $_ -match 'connector[34]\.example\.local' }).Count -eq 0) 'a connector the mode leaves out was contacted'
}

# ---------------------------------------------------------------- -Mode Discover
$null = Invoke-Tool @('-ImportFleet', $csv, '-Yes')   # fleet.psd1 = the example (connector1..4.example.local)
Invoke-TestCase 'Discover: an -ExportCsv folder that does not exist is made, as for the logs' {
    $out = Join-Path $base 'made/here/x.csv'
    $r = Invoke-Tool @('-Mode', 'Discover', '-Connector', 'connector1.example.local', '-ExportCsv', $out)
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    Assert-True (Test-Path -LiteralPath $out) 'draft not written'
}
Invoke-TestCase 'Discover: a -Fleet whose file does not exist stops, even with -Connector' {
    $r = Invoke-Tool @('-Mode', 'Discover', '-Fleet', 'nosuch', '-Connector', 'connector1.example.local')
    Assert-True ($r.Code -eq 1 -and $r.Text -match 'No fleet file found') "exit $($r.Code): $($r.Text)"
}
Invoke-TestCase 'Discover: -Tenant with -Connector is named as ignored; hosts keep their fleet group; unreachable host is exit 1, with the hint on screen only' {
    $out = Join-Path $base 'sheets/d1.csv'
    $r = Invoke-Tool @('-Mode', 'Discover', '-Tenant', 'TENANT2', '-Connector', 'connector1.example.local,down.example.invalid', '-ExportCsv', $out)
    Assert-True ($r.Code -eq 1) "exit $($r.Code)"
    Assert-True ($r.Text -match '\[ignored\] -Tenant: -Connector names the hosts') 'not named'
    Assert-True ($r.Text -match 'TENANT1 +connector1\.example\.local') 'connector1 not shown under TENANT1'
    Assert-True ($r.Text -match 'down\.example\.invalid: not reached: ssh: connect to host down\.example\.invalid port 22: Connection refused\. Hint: port 22 is not reachable from this machine') "no hint on screen: $($r.Text)"
    $rows = @(Import-Csv -LiteralPath $out)
    Assert-True ($rows.Count -eq 2) "rows: $($rows.Count)"
    Assert-True ($rows[0].Group -eq 'TENANT1') "group: $($rows[0].Group)"
    Assert-True ($rows[1].Group -eq '' -and $rows[1].Notes -match '^not reached: ' -and $rows[1].Notes -notmatch 'Hint:') "unreachable row: $($rows[1].Notes)"
    Assert-True ($r.Text -match 'Only part of fleet\.psd1 was read') 'no partial-read warning'
    $m = [regex]::Match($r.Text, "-ImportFleet \S+d1\.csv -FleetConfig '([^']*fleet\.discovered_\d{8}_\d{6}\.psd1)' -DryRun")
    Assert-True $m.Success 'a partial draft is not sent to a new fleet file'
    $new = $m.Groups[1].Value
    $skel = Import-PowerShellDataFile -LiteralPath $new
    $orig = Import-PowerShellDataFile -LiteralPath (Join-Path $fd 'fleet.psd1')
    Assert-True (@($skel.Tenants).Count -eq 0) 'the new file already holds groups'
    foreach ($k in 'CentralLogRoot','InstallScript','JavaPatchDir') { Assert-True ([string]$skel[$k] -eq [string]$orig[$k]) "top-level $k not carried: '$($skel[$k])' vs '$($orig[$k])'" }
    # the shown import works without -Yes (the new file holds no groups to lose) and keeps the settings
    $good = Join-Path $base 'sheets/d1-good.csv'
    # as an admin would: the stand-in ssh finds no connector here, so Services is filled in by hand
    $gr = @(Import-Csv -LiteralPath (Join-Path $base 'sheets/d1.csv') | Where-Object { $_.Group }); foreach ($x in $gr) { $x.Services = 'DirectorySyncService,UserAuthService' }
    $gr | Export-Csv -LiteralPath $good -NoTypeInformation -Encoding utf8BOM
    $i = Invoke-Tool @('-ImportFleet', $good, '-FleetConfig', $new) -NoInput
    Assert-True ($i.Code -eq 0) "import into the new file: exit $($i.Code): $($i.Text)"
    $done = Import-PowerShellDataFile -LiteralPath $new
    Assert-True (@($done.Tenants).Name -contains 'TENANT1') 'TENANT1 not written'
    Assert-True ([string]$done.JavaPatchDir -eq [string]$orig.JavaPatchDir) "JavaPatchDir lost: '$($done.JavaPatchDir)'"
}
Invoke-TestCase 'Discover: -ExportCsv naming a missing path with no extension makes it a folder' {
    $dir = Join-Path $base 'sheets/newdrafts'
    $r = Invoke-Tool @('-Mode', 'Discover', '-Connector', 'connector1.example.local', '-ExportCsv', $dir)
    Assert-True ($r.Code -eq 0) "exit $($r.Code)"
    Assert-True ((Test-Path -LiteralPath $dir -PathType Container) -and @(Get-ChildItem -LiteralPath $dir -Filter 'fleet.discovered_*.csv').Count -eq 1) 'not a folder with a dated draft'
}
Invoke-TestCase 'Discover: naming every host of the fleet file is not a partial read' {
    $out = Join-Path $base 'sheets/all-named.csv'
    $r = Invoke-Tool @('-Mode', 'Discover', '-Connector', 'connector1.example.local,connector2.example.local,connector3.example.local,connector4.example.local', '-ExportCsv', $out)
    Assert-True ($r.Code -eq 0) "exit $($r.Code)"
    Assert-True ($r.Text -notmatch 'Only part of') 'called partial'
    Assert-True ($r.Text -match "-FleetConfig '[^']*FleetDeploy/fleet\.psd1' -DryRun") 'next command does not name the fleet file'
}
Invoke-TestCase 'Discover: a full read points back at the fleet file; -ExportCsv may name a folder' {
    $dir = Join-Path $base 'sheets/drafts'; $null = New-Item -ItemType Directory -Force -Path $dir
    $r = Invoke-Tool @('-Mode', 'Discover', '-ExportCsv', $dir)
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    Assert-True (@(Get-ChildItem -LiteralPath $dir -Filter 'fleet.discovered_*.csv').Count -eq 1) 'no dated draft in the folder'
    Assert-True ($r.Text -match "-FleetConfig '[^']*FleetDeploy/fleet\.psd1' -DryRun") 'next command does not name the fleet file'
    Assert-True ($r.Text -notmatch 'Only part of') 'partial warning on a full read'
}
Invoke-TestCase 'Discover: an existing output file is never overwritten' {
    $out = Join-Path $base 'sheets/d1.csv'
    $before = Get-Content -Raw $out
    $r = Invoke-Tool @('-Mode', 'Discover', '-Connector', 'connector1.example.local', '-ExportCsv', $out)
    Assert-True ($r.Code -eq 1 -and $r.Text -match 'already exists and is not overwritten') "exit $($r.Code)"
    Assert-True ((Get-Content -Raw $out) -eq $before) 'the file changed'
}
Invoke-TestCase 'Discover: no fleet file needed when hosts are named; nothing is copied to them' {
    Clear-Fleet
    Clear-Calls
    $out = Join-Path $base 'sheets/d2.csv'
    $r = Invoke-Tool @('-Mode', 'Discover', '-Connector', 'connector9.example.local', '-ExportCsv', $out)
    Assert-True ($r.Code -eq 0) "exit $($r.Code): $($r.Text)"
    Assert-True ($r.Text -match 'none: hosts named with -Connector') 'plan'
    $calls = @(Get-Calls $sshLog)
    Assert-True ($calls.Count -eq 1 -and $calls[0] -match 'powershell -NoProfile -NonInteractive -Command -$') "ssh calls: $($calls -join ' | ')"
    Assert-True (@(Get-Calls $scpLog).Count -eq 0 -and $r.Text -notmatch 'scp') 'scp called or mentioned'
}
Invoke-TestCase 'wrapper (run offline, called as the helper calls it): a dry run, -Services as one comma-separated item; one audit line per run, header once; no error log; contradictions named before the pre-flight; the password nowhere' {
    # Not on Windows (this section): there the dry run would read the real uninstall registry.
    $d = Join-Path ([IO.Path]::GetTempPath()) ('acu-test-wrapper-dry-' + $PID)
    $null = New-Item -ItemType Directory -Force -Path $d
    try {
        $inst = Join-Path $d 'Access-Connector-Installer.exe'; Set-Content -LiteralPath $inst -Value ''
        $cfgFile = Join-Path $d 't1.json'
        Set-Content -LiteralPath $cfgFile -Value '{"tenantURL":"https://tenant1.example.local","passwordHash":"1:1000:0123456789abcdef:fedcba9876543210:0123456789abcdef0123456789abcdef"}'
        $logs = Join-Path $d 'Logs'
        # The made-up password is made inside the driver, in the same process as the wrapper (as the
        # helper calls it), never on a command line.
        $drv = Join-Path $d 'drive.ps1'
        Set-Content -LiteralPath $drv -Value @'
param([string]$Wrapper, [string]$Inst, [string]$Cfg, [string]$Logs, [switch]$Odd)
$pw = ConvertTo-SecureString 'MadeUpPass1234!' -AsPlainText -Force
$splat = @{ InstallerPath = $Inst; ConfigFilePath = $Cfg; Services = @('userauthservice, DirectorySyncService'); ConfigFilePassword = $pw; LogPath = $Logs; ExtraMsiProperties = 'REBOOT=ReallySuppress'; DryRun = $true }
if ($Odd) { $splat.SkipKeytab = $true; $splat.ShowInstallerUI = $true }
& $Wrapper @splat
exit $LASTEXITCODE
'@
        $run = { param([switch]$Odd)
            $a = @('-Wrapper', $wrapper, '-Inst', $inst, '-Cfg', $cfgFile, '-Logs', $logs); if ($Odd) { $a += '-Odd' }
            $o = @('' | & pwsh -NoLogo -NoProfile -File $drv @a 2>&1 | ForEach-Object { [string]$_ })
            [pscustomobject]@{ Exit = $LASTEXITCODE; Text = ($o -join "`n"); Lines = @($o | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim() }) } }
        $r = & $run
        Assert-True ($r.Exit -eq 0 -and $r.Lines[0] -ceq 'UNSUPPORTED - provided "AS IS", NO WARRANTY. Use at your own risk. Neither') "dry run: exit $($r.Exit): $($r.Text)"
        Assert-True ($r.Text.Contains('DRY RUN complete - pre-flight passed. Planned action: Fresh install.') -and $r.Text.Contains('ADDLOCAL=UserAuthService,DirectorySyncService ') -and $r.Text.Contains('WS1_CONFIG_FILE_PASSWORD=*** ') -and $r.Text.Contains('REBOOT=ReallySuppress')) "dry run output: $($r.Text)"
        Assert-True ($r.Text -notmatch '\[ignored\]|\[note\]') "a clean command line got a switch report: $($r.Text)"
        Start-Sleep -Milliseconds 1100   # a new second: each run has its own run log
        $r2 = & $run -Odd
        Assert-True ($r2.Exit -eq 0) "dry run with contradictions: exit $($r2.Exit): $($r2.Text)"
        $iPlan = $r2.Text.IndexOf('Planned action'); $iUi = $r2.Text.IndexOf('[ignored] -ShowInstallerUI: -DryRun runs no installer.'); $iKt = $r2.Text.IndexOf('[ignored] -SkipKeytab: -DryRun runs no installer, so there is no keytab step to skip.'); $iPre = $r2.Text.IndexOf('Running pre-flight checks')
        Assert-True ($iPlan -gt 0 -and $iUi -gt $iPlan -and $iKt -gt $iPlan -and $iPre -gt [Math]::Max($iUi, $iKt)) "the [ignored] lines are not between the header and the pre-flight: $($r2.Text)"
        # one run log each (the helper takes the newest AccessConnector_Audit_*.log); the audit log is not one of them
        $runLogs = @(Get-ChildItem -LiteralPath $logs -Filter 'AccessConnector_Audit_*.log' | Sort-Object LastWriteTime)
        Assert-True ($runLogs.Count -eq 2 -and (Get-Content -Raw -LiteralPath $runLogs[1].FullName).Contains('[ignored] -ShowInstallerUI')) "run logs: $(@($runLogs | ForEach-Object { $_.Name }) -join ', ')"
        $al = @(Get-Content -LiteralPath (Join-Path $logs 'Install-AccessConnector-audit.log'))
        Assert-True ($al.Count -eq 3 -and @($al | Where-Object { $_ -like '#*' }).Count -eq 1 -and @($al | Where-Object { $_ -like 'time=*' }).Count -eq 2) "audit log: $($al -join ' | ')"
        foreach ($i in 1, 2) { Assert-True ($al[$i] -match ' outcome=SUCCESS stage=dryrun mode=DryRun action=fresh installed=none installer=unknown services=UserAuthService,DirectorySyncService exit=0 runLog=\S+AccessConnector_Audit_\d{8}_\d{6}\.log durationSec=[\d.]+$') "audit line ${i}: $($al[$i])" }
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $logs 'Install-AccessConnector-errors.log'))) 'a clean run made an error log'
        # the password, as typed and base64-encoded, in no output and no file; no colour code in any file
        $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('MadeUpPass1234!'))
        Assert-True (-not ($r.Text + $r2.Text).Contains('MadeUpPass1234!')) 'the password is in the output'
        foreach ($f in @(Get-ChildItem -LiteralPath $logs -File)) {
            $t = Get-Content -Raw -LiteralPath $f.FullName
            Assert-True (-not $t.Contains('MadeUpPass1234!') -and -not $t.Contains($b64) -and $t -notmatch '\x1b') "$($f.Name) holds the password or a colour code"
        }
    } finally { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
}
Invoke-TestCase 'existing modes still need a fleet file' {
    Clear-Fleet
    $r = Invoke-Tool @('-Mode', 'Verify')
    Assert-True ($r.Code -eq 1 -and $r.Text -match 'No fleet file found') "exit $($r.Code): $($r.Text)"
}

try { Remove-Item -LiteralPath $base -Recurse -Force } catch { "note: could not remove $base" }
if ($script:Fails) { 'TESTS FAILED'; exit 1 }
'ALL TESTS PASSED'
exit 0
