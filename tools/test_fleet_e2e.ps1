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
$unitFns = @('Get-SshHint','Add-SshHint','Get-SshStepError','ConvertFrom-RemoteErrorText','Test-WinRMSignInRefused','Get-WinRMSignInReason','Test-WinRMWrongPrincipal','Get-WinRMWrongPrincipalMessage','Get-VerifyVerdict','Test-CertBad','Format-Cert','Protect-Text','Register-Secret','Protect-InstallerLog','Test-SshSignInCheckNeeded','Start-ConnectorRun','Wait-RunAsTaskStart','Complete-ConnectorRun','ConvertTo-PlainText','Get-QuotedSecretProblem','Get-Payload','Send-PayloadWinRM','Send-PayloadSsh','Get-StageFolderScript','Get-StageRunAs','Reset-StagedCopy','New-JobJson','Get-PasswordChangeAdvice')
$helperFns = @('Get-TaskCommand','Get-SelfDeletingTaskArgument','Get-ScheduleProblem','Get-ScheduleAccountProblem','Protect-LogFolder','Protect-JsonText','Test-SecretHasQuote','Test-CommandLineAuditing','Get-PasswordLogNote','Get-PasswordLogCheck','Write-Result','Add-TaskPasswordLog')   # from the helper (pwsh parses it)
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
$helperText = [IO.File]::ReadAllText($helper)
$wrapperText = [IO.File]::ReadAllText($wrapper)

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
    Assert-Equal (Get-WinRMSignInReason (& $rec (& $tx $seen 0) 'PSSessionOpenFailed')) 'WinRM cannot process the request. The following error with error code 0x8009030e occurred while using Negotiate authentication: A specified logon session does not exist. It may already have been terminated. This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified. If you trust the server identity, add the server name to the TrustedHosts list, and then try the request again.' 'reason without the boilerplate'
}
Invoke-TestCase 'WinRM: the refused sign-in message is the one the health gate stops on, in dry runs too (static)' {
    Assert-True ($orchText.Contains('Could not sign in to $($X.Host) over WinRM as $($cred.UserName): ')) 'Start-ConnectorRun does not throw the sign-in message'
    Assert-True ($orchText.Contains("-like 'Could not sign in to * over WinRM as *'")) 'the health gate does not match it'
    Assert-True ($orchText -match '\$badSignIn = \$badTask -or \$badWinRM' -and $orchText -match 'elseif \(\$badSignIn -or \(-not \$DryRun') 'a refused sign-in does not stop a dry run'
}
# The orchestrator's own start loop and health gate (its text from '# Batches:' to the summary),
# run with the real Start-ConnectorRun and Wait-RunAsTaskStart. In WinRM mode stand-ins replace
# remoting (New-PSSession and what follows it), the result of each connector and the screen.
# Errors are made up in the shape PowerShell remoting gives them. In SSH mode a stand-in replaces
# the ssh process (its output is the helper's, made up per connector), and the real
# Complete-ConnectorRun reads it. Two groups of two connectors.
$i0 = $orchText.IndexOf('# Batches:'); $i1 = $orchText.IndexOf("Write-UiSection 'SUMMARY'")
$script:RunLoop = $null
if ($i0 -ge 0 -and $i1 -gt $i0 -and $orchText.IndexOf('# Batches:', $i0 + 1) -lt 0) { $script:RunLoop = [scriptblock]::Create($orchText.Substring($i0, $i1 - $i0)) }
# the words a Windows admin machine (PowerShell 7.6) gave on 2026-12-09 for WinRM to a connector with
# Kerberos Auth Service, SEC_E_WRONG_PRINCIPAL (its line break included)
$script:WrongPrincipalText = "WinRM cannot process the request. The following error with error code 0x80090322 occurred while using Negotiate authentication: An unknown security error occurred.`n This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified.  If you trust the server identity, add the server name to the TrustedHosts list, and then retry the request. Use winrm.cmd to view or edit the TrustedHosts list. Note that computers in the TrustedHosts list might not be authenticated. For more information about how to edit the TrustedHosts list, run the following command: winrm help config."
$script:WinRMError = { param([string]$HostName, [string]$Kind)
    if ($Kind -eq 'wrongprincipal') {
        $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new("Connecting to remote server $HostName failed with the following error message : $script:WrongPrincipalText For more information, see the about_Remote_Troubleshooting Help topic.")
        $e.ErrorCode = -2144108387
        return [System.Management.Automation.ErrorRecord]::new($e, '-2144108387,PSSessionStateBroken', [System.Management.Automation.ErrorCategory]::OpenError, $null) }
    $msg = if ($Kind -eq 'refused') { 'Access is denied.' } else { 'WinRM cannot complete the operation. Verify that the specified computer name is valid, that the computer is accessible over the network, and that a firewall exception for the WinRM service is enabled and allows access from this computer.' }
    $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new("Connecting to remote server $HostName failed with the following error message : $msg For more information, see the about_Remote_Troubleshooting Help topic.")
    $e.ErrorCode = $(if ($Kind -eq 'refused') { 5 } else { 53 })
    [System.Management.Automation.ErrorRecord]::new($e, $(if ($Kind -eq 'refused') { 'AccessDenied,PSSessionOpenFailed' } else { 'WinRMOperationTimeout,PSSessionOpenFailed' }), [System.Management.Automation.ErrorCategory]::OpenError, $null) }
$script:TaskRefusedText = 'Could not start the task as EXAMPLE\admin: The user name or password is incorrect.'
$script:HelperLines = { param([string]$HostName, [string]$Outcome, [bool]$DryRun)
    # the helper's output on a connector, as the start loop reads it: 'started' (the task started
    # under the domain admin account), 'refused' (it could not be started), 'ended' (the helper
    # ended before it got that far)
    $ok = $(if ($DryRun) { 'DryRunPassed' } else { 'Success' })
    switch ($Outcome) {
        'refused' { @("[10:00:01] [INFO ] checks on $HostName", ('RESULT_JSON:' + (ConvertTo-Json -Compress -InputObject ([ordered]@{ Status = 'Error'; Message = $script:TaskRefusedText })))) }
        'ended' { @("[10:00:01] [INFO ] checks on $HostName", ('RESULT_JSON:' + (ConvertTo-Json -Compress -InputObject ([ordered]@{ Status = $(if ($DryRun) { 'DryRunFailed' } else { 'Blocked' }); Message = 'not started' })))) }
        default { @("[10:00:01] [INFO ] checks on $HostName", '[10:00:02] [INFO ] The work is running on this server as a scheduled task under EXAMPLE\admin. Its output follows.', "[10:09:00] [OK   ] upgraded $HostName", ('RESULT_JSON:' + (ConvertTo-Json -Compress -InputObject ([ordered]@{ Status = $ok; Message = '' })))) }
    } }
function Invoke-RunLoop { param([string]$Services = '', [hashtable]$Fail = @{}, [bool]$DryRun = $true, [bool]$Parallel = $false, [bool]$ParallelTenants = $false, [bool]$ContinueOtherTenants = $false, [string]$LoopMode = 'WinRM', [hashtable]$Task = @{}, [string]$RunAsKind = '', [hashtable]$Kept = @{})
    # $Services: the groups' Services ('' for none named). $Fail: host -> 'refused', 'unreachable' or
    # 'wrongprincipal', the error New-PSSession gives for it. $Kept: host ->
    # the event logs its result names (PasswordsInEventLog, -AllowPasswordsInEventLog).
    # $Task: host -> 'started' (default), 'refused' or 'ended', what the helper does there with the
    # domain admin account ($script:HelperLines)
    # $RunAsKind: '' no domain admin account (no Kerberos Auth), 'tenant' one per tenant (typed at the
    # SSH prompt), 'shared' one for both (-RunAsCredential), 'signin' the WinRM sign-in reused
    if (-not $script:RunLoop) { throw "the start loop was not found in the orchestrator (between '# Batches:' and the summary)" }
    $Mode = $LoopMode; $Authentication = 'Negotiate'; $RemoteStageDir = 'C:\ProgramData\AccessConnectorUpdate'; $Reapply = $false
    $t1 = @{ Name = 'TENANT1'; Services = $Services }; $t2 = @{ Name = 'TENANT2'; Services = $Services }
    $plan = [System.Collections.Generic.List[object]]::new()
    foreach ($p in @(@($t1, 'connector1.example.local'), @($t1, 'connector2.example.local'), @($t2, 'connector3.example.local'), @($t2, 'connector4.example.local'))) { $plan.Add([pscustomobject]@{ Tenant = $p[0]; Host = $p[1]; SshUser = 'administrator' }) }
    $planTenants = [System.Collections.Generic.List[object]]::new(); $planTenants.Add($t1); $planTenants.Add($t2)
    $acct = [pscustomobject]@{ UserName = 'EXAMPLE\admin' }   # Start-ConnectorRun reads only the name
    $secrets = @{ TENANT1 = @{}; TENANT2 = @{} }; $creds = @{ TENANT1 = $acct; TENANT2 = $acct }; $runAs = @{}
    if ($RunAsKind) { foreach ($tn in 'TENANT1', 'TENANT2') { $runAs[$tn] = @{ User = 'EXAMPLE\admin'; Password = $null; Key = $(switch ($RunAsKind) { 'tenant' { "tenant:$tn" } 'shared' { 'RunAsCredential' } default { '' } }) } } }
    $results = [System.Collections.Generic.List[object]]::new(); $haltedTenants = @{}; $haltAll = $false
    $tried = [System.Collections.Generic.List[string]]::new(); $said = [System.Collections.Generic.List[string]]::new(); $shown = [System.Collections.Generic.List[string]]::new()
    $events = [System.Collections.Generic.List[string]]::new()   # SSH: 'start:<host>' when its helper is started, 'task:<host>' when its line saying the task started is read
    $centralLog = [IO.Path]::GetTempPath(); $stamp = 'test'   # Complete-ConnectorRun: the folder exists, and nothing is copied into it
    function New-PSSession { param($ComputerName, $Credential, $Authentication)
        $tried.Add([string]$ComputerName)
        if ($Fail.ContainsKey([string]$ComputerName)) { throw (& $script:WinRMError ([string]$ComputerName) $Fail[[string]$ComputerName]) }
        [pscustomobject]@{ ComputerName = $ComputerName } }
    function Send-PayloadWinRM { param($Session, $T, $X) }
    function Invoke-Command { param($Session, [switch]$AsJob, $ArgumentList, $ScriptBlock)
        $o = [string]$Task[[string]$Session.ComputerName]
        [pscustomobject]@{ ComputerName = [string]$Session.ComputerName; State = $(if ($o -eq 'ended') { 'Completed' } else { 'Running' }) } }
    function Receive-Job { param($Job, [switch]$Keep, [switch]$Wait, [switch]$AutoRemoveJob)
        if (-not $Keep) { throw 'Receive-Job without -Keep while waiting for the task' }
        & $script:HelperLines $Job.ComputerName ([string]$Task[$Job.ComputerName]) $DryRun }
    function Remove-PSSession { param($Session) }
    if ($LoopMode -eq 'WinRM') {
        function Complete-ConnectorRun { param($H)
            if ([string]$Task[[string]$H.X.Host] -eq 'refused') { return [pscustomobject]@{ Status = 'Error'; Before = $null; After = $null; InstallerExit = $null; PatchExit = $null; Message = $script:TaskRefusedText } }
            $o = [pscustomobject]@{ Status = $(if ($DryRun) { 'DryRunPassed' } else { 'Success' }); Before = $null; After = $null; InstallerExit = 0; PatchExit = 0; Message = '' }
            if ($Kept.ContainsKey([string]$H.X.Host)) { $o | Add-Member -NotePropertyName PasswordsInEventLog -NotePropertyValue @($Kept[[string]$H.X.Host]) }
            $o }
    }
    # SSH: the ssh process, its output the helper's
    function Send-PayloadSsh { param($Conn, $T, [switch]$RunnerOnly, $Also) }
    function ConvertTo-PlainText { param($Secure) '' }
    function Start-SshHelperProcess { param($Conn, [string]$Command)
        $tried.Add([string]$Conn.Host)
        $events.Add('start:' + [string]$Conn.Host)
        $out = (& $script:HelperLines ([string]$Conn.Host) ([string]$Task[[string]$Conn.Host]) $DryRun) -join "`r`n"
        # the helper's output, read line by line (logged when the task-started line is read) or to the end
        $rd = [pscustomobject]@{ R = [IO.StringReader]::new($out + "`r`n"); Ev = $events; H = [string]$Conn.Host }
        $rd | Add-Member -MemberType ScriptMethod -Name ReadLine -Value { $l = $this.R.ReadLine(); if ($null -ne $l -and $l.Contains('The work is running on this server as a scheduled task under ')) { $this.Ev.Add('task:' + $this.H) }; return $l }
        $rd | Add-Member -MemberType ScriptMethod -Name ReadToEndAsync -Value { $this.R.ReadToEndAsync() }
        $pr = [pscustomobject]@{ StandardInput = [IO.StringWriter]::new(); StandardOutput = $rd; StandardError = [IO.StringReader]::new('') }
        $pr | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { }
        $pr }
    function Show-SshErrors { param($Task, $HostName) }
    function Copy-ScpFrom { param($Conn, $RemoteDir, $LocalDir) $false }
    function Write-RemoteLine { param([string]$Line) $shown.Add($Line) }
    function Format-State { param($S) 'state' }
    function Write-UiSection { param([string]$Text) }
    function Say { param([string]$Message, [string]$Level) $said.Add([string]$Message) }
    function Write-ErrorEntry { param([string]$Message, [string]$Stage, $Record) }
    . $script:RunLoop
    [pscustomobject]@{ Tried = (@($tried) -join ','); Status = (@($results | ForEach-Object { $_.Status }) -join ','); Rows = @($results); Stops = (@($said | Where-Object { $_ -like 'Stopping:*' }) -join ' | ')
        Waited = (@($said | Where-Object { $_ -like 'Waiting until *' } | ForEach-Object { ($_ -split ' ')[2] }) -join ','); Shown = @($shown); Events = (@($events) -join ','); Kept = (@($passwordsKept | ForEach-Object { $_.Host + '=' + (@($_.Logs) -join '+') }) -join ',') } }
$script:All4 = 'connector1.example.local,connector2.example.local,connector3.example.local,connector4.example.local'
$script:Stop1 = 'Stopping: connector1.example.local refused the WinRM sign-in with the account given, so it is not tried on the other connectors.'
Invoke-TestCase 'WinRM health gate, the real start loop: a refused sign-in stops the tenant and the run, in a dry run too; a connector not reached stops only a real run' {
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' }
    Assert-Equal $r.Tried 'connector1.example.local' 'dry run, first refused: connectors tried'
    Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' 'dry run, first refused: statuses'
    Assert-Equal $r.Rows[0].Message 'Could not sign in to connector1.example.local over WinRM as EXAMPLE\admin: Access is denied.' 'the refused row'
    Assert-Equal $r.Rows[3].Message 'not attempted - an earlier connector failed' 'a connector not started'
    Assert-Equal $r.Stops $script:Stop1 'dry run, first refused: the stop is said once'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -ContinueOtherTenants $true
    Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local,connector4.example.local' '-ContinueOtherTenants: connectors tried'
    Assert-Equal $r.Stops 'Stopping: connector1.example.local refused the WinRM sign-in with the account given, so it is not tried on the other TENANT1 connectors.' '-ContinueOtherTenants: the stop'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'unreachable' }
    Assert-Equal $r.Tried $script:All4 'dry run, first not reached: connectors tried'
    Assert-Equal $r.Status 'Error,DryRunPassed,DryRunPassed,DryRunPassed' 'dry run, first not reached: statuses'
    Assert-True ($r.Rows[0].Message -like 'Connecting to remote server connector1.example.local failed with the following error message : WinRM cannot complete the operation.*') "the not-reached row keeps its own error: $($r.Rows[0].Message)"
    Assert-Equal $r.Stops '' 'a dry run stopped on a connector not reached'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'unreachable' } -DryRun $false
    Assert-Equal $r.Tried 'connector1.example.local' 'real run, first not reached: connectors tried'
    Assert-Equal $r.Stops 'Stopping: connector1.example.local did not finish healthy. Connectors not yet started are left untouched.' 'real run, first not reached: the stop'
    $r = Invoke-RunLoop -Fail @{ 'connector2.example.local' = 'refused' } -DryRun $false
    Assert-Equal $r.Status 'Success,Error,Skipped,Skipped' 'real run, second refused: statuses'
}
Invoke-TestCase 'WinRM 0x80090322 (wrong principal, 1.5.6): recognised as a string, an exception and an ErrorRecord, not as a refused sign-in' {
    $tx = { param([string]$Message, [int]$Code) $e = [System.Management.Automation.Remoting.PSRemotingTransportException]::new($Message); $e.ErrorCode = $Code; $e }
    $rec = { param($Ex, [string]$Fqid) [System.Management.Automation.ErrorRecord]::new($Ex, $Fqid, [System.Management.Automation.ErrorCategory]::OpenError, $null) }
    $seen = "Connecting to remote server connector1.example.local failed with the following error message : $script:WrongPrincipalText For more information, see the about_Remote_Troubleshooting Help topic."
    $yes = [ordered]@{
        'the message as a string'                  = $seen
        'the message in a transport exception'     = (& $tx $seen -2144108387)
        'the message in an ErrorRecord'            = (& $rec (& $tx $seen -2144108387) '-2144108387,PSSessionStateBroken')
        'ErrorCode -2146893022, other words'       = (& $tx 'Connecting to remote server failed.' -2146893022)
        'HRESULT 0x80090322 on an inner exception' = [Exception]::new('outer', [System.Runtime.InteropServices.COMException]::new('failed', -2146893022))
        'only the code, upper case'                = 'The following error with error code 0X80090322 occurred while using Kerberos authentication.'
        'in ErrorDetails'                          = $(& { $r = & $rec ([Exception]::new('failed')) 'x,PSSessionOpenFailed'; $r.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($seen); $r })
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
    }
    foreach ($k in $no.Keys) { Assert-True (-not (Test-WinRMWrongPrincipal $no[$k])) "taken as wrong principal: $k" }
    $m = Get-WinRMWrongPrincipalMessage 'connector1.example.local'
    foreach ($w in 'connector1.example.local by its name (0x80090322', 'HTTP/connector1.example.local', 'Kerberos Auth Service', 'Use -Mode SSH', 'Nothing was changed on connector1.example.local.') { Assert-True ($m.Contains($w)) "the message lacks '$w': $m" }
    Assert-True (-not ($m -like 'Could not sign in to * over WinRM as *')) 'the message would stop the tenant as a refused sign-in'
}
Invoke-TestCase 'WinRM 0x80090322 in the real start loop (1.5.6): named for a group with KerberosAuthService, the error as it is otherwise; neither stops a dry run' {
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
    Assert-Equal $r.Stops 'Stopping: connector1.example.local did not finish healthy. Connectors not yet started are left untouched.' 'Kerberos Auth, real run: the stop'
}
Invoke-TestCase 'WinRM health gate with -Parallel and -ParallelTenants: a refused sign-in leaves the connectors not yet started alone' {
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -Parallel $true
    Assert-Equal $r.Tried 'connector1.example.local' '-Parallel, first refused: connectors tried'
    Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' '-Parallel, first refused: statuses'
    Assert-Equal $r.Stops $script:Stop1 '-Parallel, first refused: the stop is said once'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -Parallel $true -ContinueOtherTenants $true
    Assert-Equal $r.Tried 'connector1.example.local' '-Parallel ignores -ContinueOtherTenants'
    $r = Invoke-RunLoop -Fail @{ 'connector2.example.local' = 'refused' } -Parallel $true
    Assert-Equal $r.Tried 'connector1.example.local,connector2.example.local' '-Parallel, second refused: connectors tried'
    Assert-Equal $r.Status 'DryRunPassed,Error,Skipped,Skipped' '-Parallel, second refused: the one already started is collected'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'unreachable' } -Parallel $true
    Assert-Equal $r.Tried $script:All4 '-Parallel, first not reached: connectors tried'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -ParallelTenants $true
    Assert-Equal $r.Tried 'connector1.example.local' '-ParallelTenants, first refused: connectors tried'
    $r = Invoke-RunLoop -Fail @{ 'connector1.example.local' = 'refused' } -ParallelTenants $true -ContinueOtherTenants $true
    Assert-Equal $r.Tried 'connector1.example.local,connector3.example.local,connector4.example.local' '-ParallelTenants -ContinueOtherTenants: connectors tried'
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
$script:StopTask = 'Stopping: the task could not be started on connector1.example.local with the account given, so it is not tried on the other connectors.'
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
        Assert-Equal $r.Stops $script:StopTask "refused (dry run $dry): the stop is said once"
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
Invoke-TestCase 'domain admin account with -Parallel over SSH: the helper''s output is shown whole and in order, the lines read while waiting first' {
    $r = Invoke-RunLoop -LoopMode SSH -RunAsKind tenant -Parallel $true
    $want = @(foreach ($n in 1..4) { $h = "connector$n.example.local"; @(& $script:HelperLines $h 'started' $true) | Where-Object { -not $_.StartsWith('RESULT_JSON:') } })
    Assert-Equal (@($r.Shown | Where-Object { $_ }) -join ' / ') ($want -join ' / ') 'the lines shown'
}
Invoke-TestCase 'domain admin account over WinRM: -RunAsCredential is waited for in the job''s output and a refused one leaves the others alone; the sign-in reused is not waited for' {
    $r = Invoke-RunLoop -LoopMode WinRM -RunAsKind shared -Parallel $true -Task @{ 'connector1.example.local' = 'refused' }
    Assert-Equal $r.Tried 'connector1.example.local' 'refused: connectors tried'
    Assert-Equal $r.Status 'Error,Skipped,Skipped,Skipped' 'refused: statuses'
    Assert-Equal $r.Stops $script:StopTask 'refused: the stop'
    $r = Invoke-RunLoop -LoopMode WinRM -RunAsKind shared -Parallel $true -Task @{ 'connector1.example.local' = 'ended' }
    Assert-Equal $r.Waited 'connector1.example.local,connector2.example.local' 'ended, then started: connectors waited for'
    $r = Invoke-RunLoop -LoopMode WinRM -RunAsKind signin -Parallel $true
    Assert-Equal $r.Waited '' 'the sign-in reused: connectors waited for'
    Assert-Equal $r.Tried $script:All4 'the sign-in reused: connectors tried'
}
Invoke-TestCase 'domain admin account: the line waited for is the helper''s, said only once its task has started; the account key is set per run (static)' {
    $i = $helperText.IndexOf('Start-ScheduledTask -TaskName $taskName -ErrorAction Stop'); $j = $helperText.IndexOf('Say "The work is running on this server as a scheduled task under $RunAsUser. Its output follows."')
    Assert-True ($i -gt 0 -and $j -gt $i) 'the helper does not say the line after Start-ScheduledTask'
    Assert-True ($helperText.Contains('$msg = Protect-Text ("Could not start the task as $RunAsUser" + '': '' +')) 'the helper''s task error is not the one waited for'
    Assert-Equal (Wait-RunAsTaskStart -H @{ Proc = [pscustomobject]@{ StandardOutput = [IO.StringReader]::new((@(& $script:HelperLines 'c1' 'started' $true) -join "`n")) } }) 'started' 'the helper''s line'
    Assert-Equal (Wait-RunAsTaskStart -H @{ Proc = [pscustomobject]@{ StandardOutput = [IO.StringReader]::new((@(& $script:HelperLines 'c1' 'refused' $true) -join "`n")) } }) 'refused' 'the helper''s error'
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
    Assert-Equal $r.Stops 'Stopping: the task could not be started on connector3.example.local with the account given, so it is not tried on the other connectors.' 'TENANT2 refused: the stop'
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
    Assert-True ((& $param '-ContinueOtherTenants').Contains('Ignored with -Parallel. Otherwise (one at a time or with -ParallelTenants), a -RunAsCredential that cannot start the task is tried once in each tenant.')) 'the -ContinueOtherTenants help does not say that a shared account is tried once per tenant'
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
        Assert-Equal (Add-TaskPasswordLog $task) ('{"Status":"Success","Computer":"C1","Before":{"InstalledVersion":"1"},"Message":"keytab rebuilt; ' + $noteML + '","PasswordsInEventLog":["' + $ml + '"]}') 'keytab repair'
        Assert-Equal (Add-TaskPasswordLog '{"Status":"DryRunPassed","Message":""}') ('{"Status":"DryRunPassed","Message":"' + $noteML + '","PasswordsInEventLog":["' + $ml + '"]}') 'an empty message'
        # the task saw the same policy: as it is, with one note
        foreach ($same in @(('{"Status":"Success","Message":"done; ' + $noteML + '","PasswordsInEventLog":["' + $ml + '"]}'), ('{"Status":"Success","Message":"' + $noteML + '","PasswordsInEventLog":["' + $ml + '"]}'))) {
            Assert-Equal (Add-TaskPasswordLog $same) $same 'already noted' }
        # the task saw the command lines only, this process module logging too (set for the signed-in user only): one note naming both
        $script:PasswordLogNote = Get-PasswordLogNote @($ml, $cl); $script:PasswordLogs = @($ml, $cl)
        $both = Add-TaskPasswordLog ('{"Status":"Unhealthy","Message":"only 2 of 3 services running; ' + (Get-PasswordLogNote @($cl)) + '","PasswordsInEventLog":["' + $cl + '"]}')
        Assert-Equal $both ('{"Status":"Unhealthy","Message":"only 2 of 3 services running; -AllowPasswordsInEventLog: the passwords of this run may be kept in the Security event log (event 4688) and the PowerShell event log (module logging) of this server; change them","PasswordsInEventLog":["' + $cl + '","' + $ml + '"]}') 'one note naming both'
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
        Assert-Equal ($script:relayed -join ' | ') ('Keytab rebuilt. | RESULT_JSON:{"Status":"Success","Computer":"C1","Before":{"InstalledVersion":"1"},"Message":"keytab rebuilt; ' + $noteML + '","PasswordsInEventLog":["' + $ml + '"]}') 'the relayed lines'
        Assert-Equal "$($script:RunAsSawResult)|$($script:RunAsStatus)" 'True|Success' 'the status read'
        $r = $script:relayed[1].Substring(12) | ConvertFrom-Json
        $kept = @($r.PasswordsInEventLog | Where-Object { $_ })
        Assert-True ((Get-PasswordChangeAdvice @([pscustomobject]@{ Host = 'connector1.example.local'; Logs = $kept })).EndsWith('which the PowerShell event log keeps too.')) 'the advice does not name the run-as account'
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
