<#
.SYNOPSIS
    Runs ON an Access Connector server. Upgrades the connector with
    Install-AccessConnector.ps1 to the staged installer version, applies the
    Java4Shell patch (HW-283446) when the job asks for it and checks health.
    Called by Invoke-AccessConnectorUpgrade.ps1 (SSH and WinRM modes), or run
    by hand / as a scheduled task (Stage mode).

    Run with -Help for usage. Windows PowerShell 5.1 compatible.
#>
[CmdletBinding()]
param(
    [string]$JobFile,
    [switch]$SecretsFromStdin,
    [switch]$Prompt,
    [string]$SecretsFile,
    [securestring]$ConfigFilePassword,
    [securestring]$SslCertPassword,
    [securestring]$ServiceAccountPassword,
    [securestring]$ProxyPassword,
    [string]$Schedule,
    [switch]$VerifyOnly,
    [switch]$SkipDomainCheck,
    [switch]$AllowPasswordsInEventLog,
    [switch]$RunAsTask,
    [string]$RunAsUser,
    [securestring]$RunAsPassword,
    [switch]$RepairKeytab,
    [switch]$RepairCertificate,
    [string]$CertFile,
    [switch]$Reapply,
    [switch]$CheckOnly,
    [string]$AuditLog,
    [string]$ErrorLog,
    [switch]$Help
)

$script:Version  = '1.7.1'
$script:UiWidth  = 78
$script:Name     = 'Invoke-ConnectorUpgradeLocal.ps1'
$script:Started  = Get-Date
$script:AuditPath = $null
$script:ErrorPath = $null
$script:AuditWritten = $false
$script:SecretValues = New-Object System.Collections.Generic.List[string]
# Set when -AllowPasswordsInEventLog lets a run go on where an event log keeps the passwords: the
# policies it overrode (audit log), where the passwords may be kept and the note (the result).
$script:PasswordLogPolicies = @(); $script:PasswordLogs = @(); $script:PasswordLogNote = ''

# ---------------------------------------------------------------- UI helpers
function Initialize-UiStyle {
    $useColor = $true
    if ($env:NO_COLOR) { $useColor = $false }
    try { if ([Console]::IsOutputRedirected) { $useColor = $false } } catch { }
    try { if (-not $Host.UI.SupportsVirtualTerminal) { $useColor = $false } } catch { }
    if ($env:OMNISSA_UI_COLOR) { $useColor = $true }
    $e = [char]27
    $script:ui = @{}
    $keys = 'Reset','Banner','Section','Legal','Rule','Cmd','Flag','Text','Warn','Notice','Ok','Info','Caution','Prompt','Dim'
    if ($useColor) {
        $script:ui = @{
            Reset="$e[0m"; Banner="$e[1;97;44m"; Section="$e[1;96;100m"; Legal="$e[1;97;41m"
            Rule="$e[38;5;240m"; Cmd="$e[92m"; Flag="$e[1;93m"; Text="$e[38;5;250m"
            Warn="$e[1;91m"; Notice="$e[1;93m"; Ok="$e[92m"; Info="$e[96m"; Dim="$e[38;5;244m"
            # Notice = bold yellow (the UNSUPPORTED notice); Caution = yellow (warnings);
            # Warn = bold red (alerts and errors); Prompt = purple (questions put to the operator).
            Caution="$e[93m"; Prompt="$e[1;38;5;141m"
        }
    } else { foreach ($k in $keys) { $script:ui[$k] = '' } }
}
function Get-WrappedLines {
    param([string]$Text, [int]$Width = 78, [string]$Indent = '')
    $out = New-Object System.Collections.Generic.List[string]; $cur = ''
    foreach ($w in ($Text -split '\s+' | Where-Object { $_ })) {
        if ($cur) { $cand = "$cur $w" } else { $cand = "$Indent$w" }
        if ($cand.Length -le $Width) { $cur = $cand }
        else { if ($cur) { $out.Add($cur) }; $cur = "$Indent$w" }
    }
    if ($cur) { $out.Add($cur) }
    return $out
}
function Write-UiRule { Write-Host ($script:ui.Rule + ('-' * $script:UiWidth) + $script:ui.Reset) }
function Write-UiSection { param([string]$Text, [switch]$Legal)
    Write-Host ''
    if ($Legal) { $tag = $script:ui.Legal } else { $tag = $script:ui.Section }
    Write-Host ($tag + ' ' + $Text + ' ' + $script:ui.Reset); Write-UiRule }
function Write-UiText { param([string]$T, [string]$I = '  ')
    foreach ($l in (Get-WrappedLines -Text $T -Width $script:UiWidth -Indent $I)) { Write-Host ($script:ui.Text + $l + $script:ui.Reset) } }
function Write-UiWarn { param([string]$T, [string]$I = '  ')
    foreach ($l in (Get-WrappedLines -Text $T -Width $script:UiWidth -Indent $I)) { Write-Host ($script:ui.Warn + $l + $script:ui.Reset) } }
function Write-UiCmd { param([string]$T) Write-Host ($script:ui.Cmd + '  ' + $T + $script:ui.Reset) }
# the comment line above an example, dim (as in the orchestrator)
function Write-UiCaption { param([string]$T) Write-Host ($script:ui.Dim + '  ' + $T + $script:ui.Reset) }
function Write-UiParam { param([string]$Flag, [string]$Desc)
    $col = 24
    $lines = @(Get-WrappedLines -Text $Desc -Width ($script:UiWidth - $col))
    $pad = "  $Flag".PadRight($col); $first = $true
    # a flag too long for its column goes on a line of its own, the text under it
    if (("  $Flag").Length -ge $col) { Write-Host ($script:ui.Flag + "  $Flag" + $script:ui.Reset); $first = $false }
    foreach ($l in $lines) {
        if ($first) { Write-Host ($script:ui.Flag + $pad + $script:ui.Reset + $script:ui.Text + $l + $script:ui.Reset); $first = $false }
        else { Write-Host ($script:ui.Text + (' ' * $col) + $l + $script:ui.Reset) }
    }
}
function Show-LaunchNotice {
    Write-Host ''
    Write-Host ($script:ui.Notice + '  UNSUPPORTED - provided "AS IS", NO WARRANTY. Use at your own risk. Neither' + $script:ui.Reset)
    Write-Host ($script:ui.Notice + '  Omnissa nor the author is liable for any damages. Full text: -Help' + $script:ui.Reset)
    Write-Host ''
}
function Read-UiSecret { param([string]$Prompt)
    # Prompt in the prompt colour; the asterisks standing in for the password are gray.
    # On anything but a colour console this is exactly the plain Read-Host call.
    if (-not $script:ui.Reset -or $Host.Name -ne 'ConsoleHost') { return (Read-Host -AsSecureString $Prompt) }
    Write-Host ($script:ui.Prompt + $Prompt + ': ' + $script:ui.Reset) -NoNewline
    try { [Console]::ForegroundColor = [ConsoleColor]::DarkGray } catch { }
    try { return (Read-Host -AsSecureString) }
    finally { try { [Console]::ResetColor() } catch { } }
}
function Read-UiLine { param([string]$Prompt)
    # A question that is not a secret, in the prompt colour. On anything but a colour console this
    # is exactly the plain Read-Host call.
    if (-not $script:ui.Reset -or $Host.Name -ne 'ConsoleHost') { return (Read-Host $Prompt) }
    Write-Host ($script:ui.Prompt + $Prompt + ': ' + $script:ui.Reset) -NoNewline
    return (Read-Host)
}
function Show-Disclaimer {
    Write-UiSection 'LEGAL DISCLAIMER - UNSUPPORTED, USE AT YOUR OWN RISK' -Legal
    Write-UiWarn 'This script is an UNSUPPORTED utility. It is NOT an Omnissa product or offering, and it is not covered by any Omnissa support, maintenance, or service-level agreement.'
    Write-UiWarn 'It is provided "AS IS" and "AS AVAILABLE", WITHOUT WARRANTY OF ANY KIND, express or implied, including but not limited to the implied warranties of merchantability, fitness for a particular purpose, title, and non-infringement.'
    Write-UiWarn 'YOU USE IT ENTIRELY AT YOUR OWN RISK. You are solely responsible for validating its behaviour, for safeguarding the credentials you supply to it, and for any effect it has on your environment or data.'
    Write-UiWarn 'TO THE MAXIMUM EXTENT PERMITTED BY LAW, NEITHER OMNISSA NOR THE AUTHOR SHALL BE LIABLE FOR ANY CLAIM, LOSS, OR DAMAGES WHATSOEVER - direct, indirect, incidental, special, exemplary, or consequential (including loss of data, revenue, or profits) - arising from or in connection with the use of, or inability to use, this script.'
    Write-UiWarn 'Use of the Omnissa products is governed by your agreement with Omnissa; customers assume all responsibility for automated changes to them.'
}
function Show-Help {
    Write-Host ($script:ui.Banner + (" $($script:Name)  v$($script:Version) ").PadRight($script:UiWidth) + $script:ui.Reset)
    Show-Disclaimer
    Write-UiSection 'SYNOPSIS'
    Write-UiText 'Runs on an Access Connector server: upgrades the connector to the staged installer version, applies the Java4Shell patch (HW-283446) when the job asks for it, and checks health.'
    Write-UiText 'After an upgrade of a connector with the Kerberos Auth service and a PFX, it also puts the PFX certificate back: the vendor installer does not carry it through an upgrade and makes a certificate of its own instead. (Proven inside one real upgrade; -RepairCertificate uses the same routine.)'
    Write-UiSection 'DESCRIPTION'
    Write-UiText 'Reads a job file written by Invoke-AccessConnectorUpgrade.ps1 and runs Install-AccessConnector.ps1 from the same folder against locally staged files. When the job asks for it, it then applies the hotfix in JavaPatchDir (the vendor Java4shellPatch.bat) after the install. It confirms the connector services are running and, where it applied the hotfix, that -XX:-UseBASE64Intrinsics is active.'
    Write-UiText 'The job file can also carry installer settings from the fleet file (install folder, FIPS mode, service ports, outbound proxy); they are passed to Install-AccessConnector.ps1 unchanged. A connector already installed with a different FIPS setting is refused: FIPS mode cannot be changed after install.'
    Write-UiText 'The job file can also carry the supported upgrade paths (UpgradePaths), the step a run takes toward the group''s installer (StepVersion, NextStep), and -ForceUninstallAndReinstall and -RemoveJava. They are passed to Install-AccessConnector.ps1, which decides again with what it reads on this server. With the path data the hotfix runs only on a current-generation connector whose version the data lists for it; without the path data, after every install of the current generation.'
    Write-UiText 'Secrets arrive on standard input (SSH mode), as SecureString parameters (WinRM mode), from hidden prompts (-Prompt) or from a secrets file for a scheduled task, encrypted for this server (machine-scope data protection), readable by Administrators and SYSTEM only and deleted when the task reads it.'
    Write-UiSection 'PARAMETERS'
    Write-UiParam '-JobFile <path>' 'Job JSON staged beside this script. Default: job.json in this script folder.'
    Write-UiParam '-Prompt' 'Ask for the passwords at hidden prompts. Use when run by hand. An empty password, or one with a double quote (the installer''s command line cannot carry one), stops the run before anything is changed or, with -Schedule, written.'
    Write-UiParam '-SecretsFromStdin' 'Read four base64 lines (config, PFX, service account, proxy; empty where not needed) from standard input. Used by SSH mode.'
    Write-UiParam '-Schedule <when>' 'With -Prompt: register a one-time scheduled task for the given local time (yyyy-MM-dd HH:mm) instead of running now. It asks for the account the job runs as (DOMAIN\user; Enter takes the signed-in account) and its Windows password, or takes -RunAsUser (and -RunAsPassword). The task runs under that account with highest privileges, so the account must be an administrator of this server. A job with the Kerberos Auth service needs a domain admin (its keytab step queries and changes Active Directory): a local account is refused, even with -SkipDomainCheck. Task Scheduler keeps that password until the task deletes itself: when the run ends, or 12 hours after that time if it has not run by then. The passwords for the job go to secrets.dat, encrypted for this server, so -Schedule works over SSH with key sign-in as well as at the console. Output: Logs\task-console_<yyyyMMdd_HHmm>.log. Refused, with nothing written: a time that has passed, a time given while an earlier scheduled run is still running, and an account the job cannot use. Before the password is asked, the staging folder (AccessConnectorUpdate only) is checked and locked to Administrators and SYSTEM, as when it was staged; a folder that is or holds a link, in which another account owns anything, or in which any account but Administrators and SYSTEM has an entry of its own, is refused, with no task registered. Not with -RunAsTask.'
    Write-UiParam '-SecretsFile <path>' 'Secrets file written by -Schedule or -RunAsUser. Deleted when read.'
    Write-UiParam '-...Password <s>' 'Four SecureString parameters, -ConfigFilePassword, -SslCertPassword, -ServiceAccountPassword and -ProxyPassword, carry the passwords when another script calls this one (WinRM mode).'
    Write-UiParam '-VerifyOnly' 'Install nothing and change no connector setting; report version, services and patch state. Only this script''s own logs are written. (The orchestrator''s -Mode Verify checks and locks the staging folder before it copies this script there.)'
    Write-UiParam '-SkipDomainCheck' 'Kerberos connectors only. Upgrade even when this sign-in cannot query Active Directory. The keytab is then left empty until setupKerberos.ps1 is run by a domain admin. It does not relax the account rule of -Schedule: a job with the Kerberos Auth service is still scheduled under a domain account only.'
    Write-UiParam '-AllowPasswordsInEventLog' 'Go on where this server would keep the passwords in an event log, instead of refusing (see NOTES). A yellow WARN names each such policy, the result and the audit log say the switch was used, and the passwords stay in that log: change them after the run. Off by default; no effect where neither policy is on. The orchestrator''s switch of the same name sets it in the job file.'
    Write-UiParam '-RunAsUser <acct>' 'Do the work in a one-time scheduled task under this account (a domain admin) and show its output here. Used by the SSH and WinRM modes for Kerberos connectors, because only a full sign-in can rebuild the keytab. With -RunAsPassword, or -RunAsTask to read both from standard input after the four secrets. With -Schedule: the account the scheduled job runs as (its password is asked unless -RunAsPassword is given). Before the task is registered, the staging folder (AccessConnectorUpdate only) is checked and locked again, as when it was staged; a refused folder starts nothing.'
    Write-UiParam '-RunAsPassword <s>' 'SecureString password for -RunAsUser (ignored without it). It is stored by Task Scheduler only while the task exists; the task removes itself when the work ends.'
    Write-UiParam '-RunAsTask' 'With -SecretsFromStdin, which it needs: read the -RunAsUser account and its password as two more base64 lines, after the four secrets. Without -SecretsFromStdin the run stops before anything is asked; by hand, use -RunAsUser.'
    Write-UiParam '-CheckOnly' 'With -RepairKeytab: check the keytab and change nothing; with -RunAsTask or -RunAsUser the sign-in of that account is tested only where the keytab is empty or missing (see -RepairKeytab). With -RepairCertificate: test the PFX and its password and change nothing.'
    Write-UiParam '-RepairCertificate' 'Do not install anything. Put the certificate from the PFX named by -CertFile on the Kerberos Auth service, using the vendor installKerberosAuthService.bat -updateConfiguration, restart that service and confirm it serves the certificate. A service that already serves that certificate is left as it is (unless -Reapply); only a certificate change cut short there earlier is undone first, which stops that service, puts back its configuration from before that change and starts it again. The service configuration is copied first and put back if the result is not right. Needs the PFX password (-Prompt, -SecretsFromStdin or -SslCertPassword).'
    Write-UiParam '-CertFile <name>' 'With -RepairCertificate: the PFX file, staged in this script folder.'
    Write-UiParam '-Reapply' 'With -RepairCertificate: install the PFX certificate even when the service already serves it, or when the certificate does not name this server.'
    Write-UiParam '-RepairKeytab' 'Do not install anything. Where the keytab is empty or missing, run the vendor setupKerberos.ps1 to write a new Kerberos keytab (this resets the connector AD account password), then restart the Kerberos service. A keytab that holds keys is left as it is. Needs a domain admin sign-in, so use it with -RunAsUser (or -RunAsTask) from a remote session: then the keytab is checked first, as the signed-in account, and the one-time task under that account is started only where the keytab is empty or missing; where it holds keys, or the server lacks what a repair needs (the Kerberos Auth service, the vendor script, ktpass, the ActiveDirectory module), no task is started and that account is not used. Add -CheckOnly to check and change nothing.'
    Write-UiParam '-AuditLog <path>' 'Append-only audit log (see LOGGING). File or folder: a folder gets connector-upgrade-audit.log; missing folders are made. Default: Logs\connector-upgrade-audit.log beside this script.'
    Write-UiParam '-ErrorLog <path>' 'Error log, appended (see LOGGING). File or folder: a folder gets connector-upgrade-errors.log; missing folders are made. Default: Logs\connector-upgrade-errors.log beside this script.'
    Write-UiParam '-Help' 'Show this help.'
    Write-UiSection 'EXAMPLES'
    Write-UiText 'In an elevated Windows PowerShell, in the staging folder (by default C:\ProgramData\AccessConnectorUpdate) after -Mode Stage has filled it.'
    Write-Host ''
    Write-UiCaption '# Run now, signed in as a domain admin, typing the passwords'
    Write-UiCmd 'powershell -ep Bypass -File .\Invoke-ConnectorUpgradeLocal.ps1 -Prompt'
    Write-Host ''
    Write-UiCaption '# Schedule it for a later local time; asks for the account the job runs as'
    Write-UiCmd '.\Invoke-ConnectorUpgradeLocal.ps1 -Prompt -Schedule "yyyy-MM-dd HH:mm"'
    Write-Host ''
    Write-UiCaption '# The same, over ssh -t, under a domain admin (Kerberos Auth)'
    Write-UiCmd '.\Invoke-ConnectorUpgradeLocal.ps1 -Prompt -Schedule "yyyy-MM-dd HH:mm" `'
    Write-UiCmd '    -RunAsUser EXAMPLE\admin'
    Write-Host ''
    Write-UiCaption '# Upgrade where the Security log keeps command lines (event 4688),'
    Write-UiCaption '# accepting that it keeps the passwords; change them afterwards'
    Write-UiCmd '.\Invoke-ConnectorUpgradeLocal.ps1 -Prompt -AllowPasswordsInEventLog'
    Write-Host ''
    Write-UiCaption '# Report state only (asks nothing: also unattended)'
    Write-UiCmd '.\Invoke-ConnectorUpgradeLocal.ps1 -VerifyOnly'
    Write-Host ''
    Write-UiCaption '# Put the PFX certificate back on the Kerberos service'
    Write-UiCmd '.\Invoke-ConnectorUpgradeLocal.ps1 -RepairCertificate -Prompt `'
    Write-UiCmd '    -CertFile connector.example.local.pfx'
    Write-Host ''
    Write-UiCaption '# Upgrade with the audit and error logs in a folder of your own'
    Write-UiCmd '.\Invoke-ConnectorUpgradeLocal.ps1 -Prompt -AuditLog C:\Logs\ `'
    Write-UiCmd '    -ErrorLog C:\Logs\'
    Write-Host ''
    Write-UiCaption '# The outcome of the last upgrade or dry run on this server'
    Write-UiCmd 'Get-Content -Raw .\Logs\result.json | ConvertFrom-Json |'
    Write-UiCmd '    Select-Object Status, InstallerExit, PatchExit, Message'
    Write-Host ''
    Write-UiCaption '# The last five runs on this server that failed, from the audit log'
    Write-UiCmd "Select-String -Path .\Logs\connector-upgrade-audit.log ' outcome=FAILED ' |"
    Write-UiCmd '    Select-Object -Last 5 -ExpandProperty Line'
    Write-UiSection 'OUTPUT'
    Write-UiText 'Progress on screen, a result.json in the Logs folder, and a final line starting RESULT_JSON: that the orchestrator parses. When the work runs in the run-as task (-RunAsTask or -RunAsUser; not a certificate repair, which runs without it, nor an upgrade with -Schedule, where -RunAsUser is the scheduled job''s account), also a line RUNAS_TASK_STARTED once that task has started, which the orchestrator waits for. When the task could not be started, the RESULT_JSON line carries TaskNotStarted: true where Windows refused to register it with the account given (the one step that hands Windows the account''s password), false where it was not started for a reason of this server''s own, which no wrong password causes (an earlier run''s task still running here, the staging folder not locked, and the like). When the domain refused the service account''s sign-in in the live check of Install-AccessConnector.ps1, the result carries ServiceAccountRejected (true), taken from the object that script leaves, not from its text; when that script left none (one before 1.6.0) and its dry run failed with that check asked for, ServiceAccountUnknown (true). Where -AllowPasswordsInEventLog let the run go on, the result names the event logs that may keep the passwords (PasswordsInEventLog), and carries PasswordsInPowerShellLog (true) when the PowerShell event log is one of them. Exit code 0 = success, 1 = failed.'
    Write-UiText 'The result also carries Action (what the installer script decided), Refusal (why a connector was refused, nothing touched: Blocked), Generation, NextStep and the message RUN AGAIN after an in-between step, RestartNeeded (status RestartNeeded: the uninstall needs a restart, nothing installed), PatchDue and PatchApplied, JavaRemoved, JavaLeft, PathRemoved (the machine Path entries the installer script removed after a good install, their folders gone) and Warnings: what is still so after the run, including a failed machine Path change; after a good install the installer script''s warnings are checked again first.'
    Write-UiSection 'LOGGING'
    Write-UiText 'Audit log (-AuditLog; default Logs\connector-upgrade-audit.log beside this script): one key=value line per run, appended, never truncated, under a header line written once when the file is made. A run refused for its switches says why in its detail. Error log (-ErrorLog; default Logs\connector-upgrade-errors.log): the detail of each failure, one line each, appended; where an error was caught, also its line, statement and call stack. Passwords are masked in both, as on screen, also where the white space inside one was changed (two spaces made one, a tab, a line break). A password shorter than 4 characters, or of only white space, is masked only in the vendor installer''s logs, because anywhere else it cannot be told from ordinary text; and where the white space inside a password was changed, it is found only when it has 4 or more characters that are not white space.'
    Write-UiText 'The vendor installer records the passwords it was given, base64-encoded, in its own AccessConnector_MSI log. After every install this script replaces them with asterisks in the logs in its Logs folder.'
    Write-UiText 'With -AllowPasswordsInEventLog, on a server where a policy below is on, the audit line has allowPasswordsInEventLog= with the policies, and the result says where the passwords may be kept. When the work runs in the run-as task (-RunAsTask, -RunAsUser), the result relayed from the task also names the logs this script found before starting it: the task runs under another account, and a keytab repair checks no policy there.'
    Write-UiSection 'NOTES - PASSWORDS AND EVENT LOGS'
    Write-UiText 'The vendor installer takes the configuration file, PFX, service account and proxy passwords only on its command line. Two Windows policies keep them after the run: "Include command line in process creation events", which writes the command line of every new process to the Security event log (event 4688), and PowerShell module logging, which writes the parameters of the commands this script uses to the PowerShell event log. Those logs are kept, are often forwarded to a central log, and nothing removes the passwords from them.'
    Write-UiText 'So by default this script refuses an install or upgrade, a dry run too, before any password is read, where either policy is on: Blocked, or DryRunFailed in a dry run. Module logging also stops a repair that reads a password (a certificate repair, and a keytab repair started with -RunAsTask or -RunAsUser on a server whose keytab is empty or missing; on any other server that keytab repair ends before a password is read); the process command lines do not, because a repair gives none of the passwords typed for the run to a command line.'
    Write-UiText 'That stops a run on servers hardened to a baseline that turns on command lines in process creation events (for example the CIS Benchmarks and DISA STIGs for Windows Server) or PowerShell module logging; where a domain Group Policy sets it, so turning it off here is undone at the next policy refresh or not allowed by change control; and where the security team is alerted when it changes. There, have the policy lifted for this server during the run, or accept the record with -AllowPasswordsInEventLog and change the passwords afterwards.'
    Write-UiText 'This script cannot see Sysmon or endpoint security software, which can record the same command line whatever this switch says.'
    Write-UiSection 'REQUIREMENTS'
    Write-UiText 'Windows PowerShell 5.1, an elevated session, and the staged payload in this folder. A domain admin sign-in is needed only if the Kerberos keytab must be rebuilt.'
    Write-UiSection 'ABOUT'
    Write-UiParam 'Name' "$($script:Name), the connector-side helper of Access Connector Automated Upgrade"
    Write-UiParam 'Version' "$($script:Version), created 2026-11-21. Released together with Invoke-AccessConnectorUpgrade.ps1, which carries the same version."
    Write-UiParam 'Author' 'The copyright holder named in the LICENSE file.'
    Write-UiParam 'Licence' 'MIT; see the LICENSE file.'
    Write-UiSection 'DOCUMENTATION'
    Write-UiText 'In the tool''s repository (the folder above FleetDeploy):'
    Write-UiParam 'README.md' 'What the tool does, its status and a quick start.'
    Write-UiParam 'docs/Getting-Started.md' 'From nothing to a first upgrade, step by step; it covers Stage and -Schedule (also as Getting-Started.pdf).'
    Write-UiParam 'docs/Command-Reference.md' 'Every mode and switch of the scripts.'
    Write-UiParam 'docs/Troubleshooting.md' 'Messages, causes and fixes.'
    Write-UiText 'Omnissa (www.omnissa.com): KB 6001878 (CVE-2026-114938 impact) and the Access Connector installation guide.'
    Write-Host ''
}

# ------------------------------------------------------------ secrets + logs
function Register-Secret { param([string]$Value)
    # Every password is kept, whatever its length, so that the installer logs are cleaned of it,
    # one of only white space too. The list is kept longest first, by the characters that are
    # not white space, then by full length: a password that contains another, as typed or with
    # its white space changed, comes before it, so it is masked whole.
    if ([string]::IsNullOrEmpty($Value) -or $script:SecretValues.Contains($Value)) { return }
    $n = ($Value -replace '\s', '').Length
    $i = 0
    while ($i -lt $script:SecretValues.Count) {
        $o = $script:SecretValues[$i]; $on = ($o -replace '\s', '').Length
        if ($on -lt $n -or ($on -eq $n -and $o.Length -lt $Value.Length)) { break }
        $i++ }
    $script:SecretValues.Insert($i, $Value) }
function Protect-Text { param([string]$Text)
    # Masks every password of 4 characters or more, in the order Register-Secret keeps them. One
    # that holds white space and 4 or more characters that are not is also found where that
    # white space was changed (two spaces folded to one, a tab, a line break and an indent, or
    # cut off its ends): by the pieces between its white space, in order, with any run of white
    # space between them. A shorter password, or one of only white space, would hide ordinary
    # text wherever it occurs, so it is masked only in the vendor installer's logs, where
    # Protect-InstallerLog finds it by its encoded forms; for the same reason one with fewer
    # than 4 characters that are not white space is found only as typed. Mask a text before it
    # is folded, trimmed, cut or split.
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    foreach ($sv in $script:SecretValues) {
        if ($sv.Length -lt 4 -or -not $sv.Trim()) { continue }
        $Text = $Text.Replace($sv, '********')
        if ($sv -match '\s' -and ($sv -replace '\s', '').Length -ge 4) {
            $parts = foreach ($p in ($sv.Trim() -split '\s+')) { if ($p) { [regex]::Escape($p) } }
            $Text = [regex]::Replace($Text, (@($parts) -join '\s+'), '********')
        }
    }
    return $Text }
function ConvertTo-PlainText { param([securestring]$S)
    if (-not $S) { return $null }
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($S)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) } }
# The wrapper gives the installer its passwords inside one /v"..." argument and does not escape a
# double quote, so one would end that argument early, after the services are stopped.
function Test-SecretHasQuote { param([securestring]$S)
    $p = ConvertTo-PlainText $S
    return ([bool]$p -and $p.Contains('"')) }
function Resolve-LogPath { param([string]$Value, [string]$DefaultName)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    $v = $Value.Trim()
    if ((Test-Path -LiteralPath $v -PathType Container) -or $v.EndsWith('\') -or $v.EndsWith('/')) { $v = Join-Path $v $DefaultName }
    $dir = Split-Path -Parent $v
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    return $v }
function Say { param([string]$Message, [string]$Level = 'INFO')
    $m = Protect-Text $Message
    $c = $script:ui.Text
    if ($Level -eq 'OK') { $c = $script:ui.Ok } elseif ($Level -eq 'WARN') { $c = $script:ui.Caution } elseif ($Level -eq 'ERROR') { $c = $script:ui.Warn }
    Write-Host ($c + ('[{0}] [{1,-5}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $m) + $script:ui.Reset) }
function Write-ErrorEntry { param([string]$Message, [string]$Stage, [System.Management.Automation.ErrorRecord]$Record)
    # $Record (optional): the error caught, whose line, statement and call stack go to the file only
    $m = Protect-Text $Message
    Say $m 'ERROR'
    if (-not $script:ErrorPath) { return }
    $stamp = (Get-Date).ToString('o')
    if (-not (Test-Path -LiteralPath $script:ErrorPath)) { Add-Content -LiteralPath $script:ErrorPath -Encoding utf8 -Value ("# $($script:Name) error log - created $stamp") }
    $st = ''; if ($Stage) { $st = " [$Stage]" }
    $m = (([string]$m).Trim() -replace ':\s*\r?\n\s*', ': ') -replace '\s*\r?\n\s*', ' | '   # one line in the log
    $lines = @("$stamp [ERROR]$st $m")
    if ($Record) {
        # each masked before it is trimmed or split into lines
        if ($Record.InvocationInfo -and $Record.InvocationInfo.ScriptLineNumber) { $lines += "$stamp [ERROR]   at line $($Record.InvocationInfo.ScriptLineNumber): " + (Protect-Text ([string]$Record.InvocationInfo.Line)).Trim() }
        # where it was called from: function names, script paths and line numbers, no values
        if ($Record.ScriptStackTrace) { foreach ($tl in ((Protect-Text ([string]$Record.ScriptStackTrace)) -split '\r?\n')) { if ($tl.Trim()) { $lines += "$stamp [TRACE]   " + $tl.Trim() } } }
    }
    Add-Content -LiteralPath $script:ErrorPath -Encoding utf8 -Value $lines }
function Write-AuditEntry { param([string]$Outcome, [string]$Stage, [string]$Detail)
    if (-not $script:AuditPath -or $script:AuditWritten) { return }
    $f = [ordered]@{ time=(Get-Date).ToString('o'); user=[Environment]::UserName; host=[Environment]::MachineName
        script=$script:Name; version=$script:Version; outcome=$Outcome }
    # -AllowPasswordsInEventLog let this run go on where these policies keep the passwords
    if (@($script:PasswordLogPolicies).Count) { $f['allowPasswordsInEventLog'] = (@($script:PasswordLogPolicies) -join ',') }
    if ($Stage) { $f['stage'] = $Stage }
    $f['durationSec'] = [math]::Round(((Get-Date) - $script:Started).TotalSeconds, 1)
    # masked before its white space is folded
    if ($Detail) { $f['detail'] = ((Protect-Text $Detail) -replace '\s+', ' ').Trim() }
    $line = ($f.GetEnumerator() | ForEach-Object { $v = [string]$_.Value
        if ($v -match '[\s"]') { '{0}="{1}"' -f $_.Key, ($v -replace '"', "'") } else { '{0}={1}' -f $_.Key, $v } }) -join ' '
    if (-not (Test-Path -LiteralPath $script:AuditPath)) { Add-Content -LiteralPath $script:AuditPath -Encoding utf8 -Value ("# $($script:Name) audit log - append only - created " + (Get-Date).ToString('o')) }
    Add-Content -LiteralPath $script:AuditPath -Value $line -Encoding utf8
    $script:AuditWritten = $true }

# ------------------------------------------------------------- state checks
# Version texts (1.7.0): the same three functions in the orchestrator, this script and the wrapper.
function ConvertTo-VersionParts { param([string]$Text)
    # '22.09.1.25' -> 22,9,1,25; '24.07' -> 24,7. $null for anything that is not two or more
    # whole numbers separated by dots (white space around it is ignored).
    $t = ([string]$Text).Trim()
    if ($t -notmatch '^\d+(\.\d+)+$') { return $null }
    $parts = @()
    foreach ($p in $t.Split('.')) { $parts += [int]$p }
    return ,([int[]]$parts)
}
function Compare-VersionText { param([string]$A, [string]$B)
    # -1, 0 or 1. Every number is compared; the shorter version is padded with zeros. Throws for a
    # text that is not a version. (The parts are $pa and $pb: PowerShell names ignore case, so $a
    # would be the [string] parameter $A, and the numbers would become one text.)
    $pa = ConvertTo-VersionParts $A; $pb = ConvertTo-VersionParts $B
    if ($null -eq $pa -or $null -eq $pb) { throw ("not a version: '" + $A + "' or '" + $B + "'") }
    $n = [Math]::Max($pa.Count, $pb.Count)
    for ($i = 0; $i -lt $n; $i++) {
        $x = 0; if ($i -lt $pa.Count) { $x = $pa[$i] }
        $y = 0; if ($i -lt $pb.Count) { $y = $pb[$i] }
        if ($x -lt $y) { return -1 }
        if ($x -gt $y) { return 1 }
    }
    return 0
}
function Test-VersionCovers { param([string]$A, [string]$B)
    # True when the first min(count A, count B, 3) numbers of the two versions are equal.
    # ($pa and $pb, not $a and $b: see Compare-VersionText.)
    $pa = ConvertTo-VersionParts $A; $pb = ConvertTo-VersionParts $B
    if ($null -eq $pa -or $null -eq $pb) { return $false }
    $n = [Math]::Min([Math]::Min($pa.Count, $pb.Count), 3)
    for ($i = 0; $i -lt $n; $i++) { if ($pa[$i] -ne $pb[$i]) { return $false } }
    return $true
}
function Get-UninstallEntries {
    # The uninstall entries of both registry views (64-bit and WOW6432Node), 1.7.0: the key name,
    # DisplayName, DisplayVersion, InstallLocation and Publisher of each, nothing else (the
    # uninstall string is never read). Get-ConnectorState sorts them by the table below.
    $list = @()
    foreach ($view in 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall') {
        $top = $null
        try { $top = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($view) } catch { $top = $null }
        if ($null -eq $top) { continue }
        try {
            foreach ($name in @($top.GetSubKeyNames())) {
                $k = $null
                try {
                    $k = $top.OpenSubKey($name)
                    if ($null -ne $k) { $list += [pscustomobject]@{ Key = [string]$name; DisplayName = [string]$k.GetValue('DisplayName'); DisplayVersion = [string]$k.GetValue('DisplayVersion'); InstallLocation = [string]$k.GetValue('InstallLocation'); Publisher = [string]$k.GetValue('Publisher') } }
                } catch { } finally { if ($null -ne $k) { $k.Close() } }
            }
        } finally { $top.Close() }
    }
    return $list
}
function Get-GenerationRow { param([string]$Generation)
    # The row of the generation table below for a generation key ('current' when none is given).
    $key = 'current'; if ($Generation) { $key = $Generation }
    foreach ($g in $ConnectorGenerations) { if ($g.Key -eq $key) { return $g } }
    return $null
}
function Get-GenerationServiceName { param([string]$Generation, [string]$Key)
    # The name of the service $Key (DirectorySyncService ...) in a generation ('current' when none
    # is given); '' for a key the table does not have.
    $row = Get-GenerationRow $Generation
    if ($row -and $Key) { return [string]$row.Services[$Key] }
    return ''
}
# >>> connector generations (the same text in the wrapper, the helper, the orchestrator and its Discover script)
$ConnectorGenerations = @(
    [pscustomobject]@{ Key = 'current'; Product = 'Access Connector'; Folder = 'Access Connector'; RegistryKey = 'SOFTWARE\Omnissa\Access Connector'; Services = [ordered]@{ DirectorySyncService = 'AccessDirectorySyncService'; UserAuthService = 'AccessUserAuthService'; KerberosAuthService = 'AccessKerberosAuthService'; VirtualAppService = 'AccessVirtualAppService' } }
    [pscustomobject]@{ Key = 'earlier'; Product = 'Workspace ONE Access Connector'; Folder = 'Workspace ONE Access'; RegistryKey = 'SOFTWARE\VMware\Workspace ONE Access'; Services = [ordered]@{ DirectorySyncService = 'DirectorySyncService'; UserAuthService = 'UserAuthService'; KerberosAuthService = 'KerberosAuthService'; VirtualAppService = 'VirtualAppService' } }
)
$ConnectorLegacyProducts = @('VMware Identity Manager Connector')
$ConnectorServiceFolders = [ordered]@{ DirectorySyncService = 'Directory Sync Service'; UserAuthService = 'User Auth Service'; KerberosAuthService = 'Kerberos Auth Service'; VirtualAppService = 'Virtual App Service' }
# <<< connector generations
function Get-ConnectorState {
    # What is installed, for both generations of the table above (1.7.0; before, the current one
    # only). The connector is the table product with the highest version (one whose version cannot
    # be read counts lowest); its row is the connector's generation, which decides the folder, the
    # services the certificate is read from and the version. Products, Legacy and Unknown list the
    # uninstall entries found: every table product, the legacy family (another product), and a
    # connector-like entry of a vendor this table does not know. Services: the services of every
    # generation, by their table names; OtherServices: any other service run from a connector folder.
    $products = @(); $legacy = @(); $unknown = @()
    foreach ($e in @(Get-UninstallEntries)) {
        $dn = [string]$e.DisplayName
        if (-not $dn) { continue }
        $row = $null
        foreach ($g in $ConnectorGenerations) { if ($dn -eq $g.Product) { $row = $g; break } }
        if ($row) { $products += [pscustomobject]@{ Name = $dn; Version = [string]$e.DisplayVersion; Generation = $row.Key; Key = [string]$e.Key; InstallLocation = [string]$e.InstallLocation } }
        elseif ($ConnectorLegacyProducts -contains $dn) { $legacy += [pscustomobject]@{ Name = $dn; Version = [string]$e.DisplayVersion } }
        elseif ($dn -match '(?i)connector' -and [string]$e.Publisher -match '^(?i)\s*(VMware|Omnissa)\b') { $unknown += [pscustomobject]@{ Name = $dn; Version = [string]$e.DisplayVersion; Publisher = [string]$e.Publisher } }
    }
    $top = $null
    foreach ($p in $products) {
        if ($null -eq $top) { $top = $p; continue }
        if ($null -eq (ConvertTo-VersionParts $p.Version)) { continue }
        if ($null -eq (ConvertTo-VersionParts $top.Version) -or (Compare-VersionText $p.Version $top.Version) -gt 0) { $top = $p }
    }
    $gen = ''; $genRow = $null
    if ($top) { $gen = [string]$top.Generation; $genRow = Get-GenerationRow $gen }
    $cim = @(Get-CimInstance -ClassName Win32_Service -ErrorAction SilentlyContinue)
    $tableNames = @(); foreach ($g in $ConnectorGenerations) { foreach ($k in @($g.Services.Keys)) { $tableNames += [string]$g.Services[$k] } }
    $services = @()
    foreach ($g in $ConnectorGenerations) {
        foreach ($k in @($g.Services.Keys)) {
            $s = Get-Service -Name $g.Services[$k] -ErrorAction SilentlyContinue
            if ($s) {
                $c = @($cim | Where-Object { [string]$_.Name -eq [string]$s.Name }) | Select-Object -First 1
                $services += [pscustomobject]@{ Key=$k; Name=$s.Name; Status=[string]$s.Status; Generation=$g.Key; StartName=$(if ($c) { [string]$c.StartName } else { '' }) }
            }
        }
    }
    $other = @()
    foreach ($c in $cim) {
        if ($tableNames -contains [string]$c.Name) { continue }
        if ([string]$c.PathName -match '(?i)^"?(.*?\\(Workspace ONE Access|Access Connector))\\') { $other += [pscustomobject]@{ Name = [string]$c.Name; Status = [string]$c.State; Folder = $Matches[1] } }
    }
    # Where the connector is installed: the folder a service of its generation runs from (when that
    # folder exists), then the installer's record, then the folder the job names (each only where it
    # holds Support), then the default folder of its generation. No connector: the default.
    $root = 'C:\Program Files\Access Connector'
    if ($genRow) {
        $folder = [string]$genRow.Folder; $found = $null
        foreach ($k in @($genRow.Services.Keys)) {
            $c = @($cim | Where-Object { [string]$_.Name -eq [string]$genRow.Services[$k] }) | Select-Object -First 1
            if ($c -and [string]$c.PathName -match ('^"?(.*?\\' + [regex]::Escape($folder) + ')\\')) {
                $sf = $Matches[1]
                if (Test-Path -LiteralPath $sf) { $found = $sf; break }
            }
        }
        if (-not $found) {
            $cands = @()
            $loc = ([string]$top.InstallLocation).Trim().TrimEnd('\')
            if ($loc) { $cands += ($loc + '\' + $folder); if ($loc -match ('\\' + [regex]::Escape($folder) + '$')) { $cands += $loc } }
            if ($script:JobInstallDir) { $cands += (([string]$script:JobInstallDir).TrimEnd('\') + '\' + $folder) }
            foreach ($cd in $cands) { if (Test-Path -LiteralPath ($cd + '\Support')) { $found = $cd; break } }
        }
        if (-not $found) { $found = 'C:\Program Files\' + $folder }
        $root = $found
    }
    $xml = @()
    foreach ($k in @($ConnectorServiceFolders.Keys)) {
        $f = $root + '\' + $ConnectorServiceFolders[$k] + '\' + $k + '.xml'
        if (Test-Path -LiteralPath $f) { $xml += [pscustomobject]@{ Key=$k; Flag=[bool](Select-String -LiteralPath $f -Pattern 'UseBASE64Intrinsics' -Quiet) } }
    }
    $java = @(Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'Access Connector|Workspace ONE Access' })
    $ver = ''; $pname = ''; $pcode = ''
    if ($top) { $ver = [string]$top.Version; $pname = [string]$top.Name; $pcode = [string]$top.Key }
    $keytab = $root + '\Kerberos Auth Service\conf\krb5.keytab'
    # the certificate the Kerberos service of the connector's generation serves right now (only
    # when that service is running)
    $cert = $null
    if (@($services | Where-Object { $_.Key -eq 'KerberosAuthService' -and $_.Generation -eq $gen -and $_.Status -eq 'Running' }).Count) {
        $sc = Get-ServedCertificate -Port (Get-EksPort $root) -TimeoutMs 5000
        $cert = [pscustomobject]@{ Ok=$sc.Ok; Thumbprint=$sc.Thumbprint; Subject=$sc.Subject; Issuer=$sc.Issuer; NotAfter=$sc.NotAfter
            Installer=$sc.Installer; NamesServer=(Test-NameCoversServer -Names $sc.Names -Fqdn (Get-ServerFqdn)); Message=$sc.Message }
    }
    [pscustomobject]@{
        Computer = $env:COMPUTERNAME; InstalledVersion = $ver; InstallRoot = $root
        Services = $services; Xml = $xml
        JavaCount = $java.Count
        JavaWithFlag = @($java | Where-Object { $_.CommandLine -match 'UseBASE64Intrinsics' }).Count
        KeytabBytes = $(if (Test-Path -LiteralPath $keytab) { (Get-Item -LiteralPath $keytab).Length } else { -1 })
        Cert = $cert
        FreeGB = [math]::Round((Get-PSDrive C).Free / 1GB, 1)
        RebootPending = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
        WhoAmI = (whoami)
        Generation = $gen; ProductName = $pname; ProductCode = $pcode
        Products = @($products | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Version = $_.Version; Generation = $_.Generation } })
        Legacy = $legacy; Unknown = $unknown; OtherServices = $other
    }
}
function Test-DomainReach {
    # True when this session can query Active Directory as the signed-in account. It runs what
    # the vendor setupKerberos.ps1 runs first (Get-ADDomain, which needs AD Web Services), and
    # falls back to an LDAP search when the ActiveDirectory module is not installed yet.
    # A local account, or a remote session that cannot pass its sign-in on, cannot.
    $script:DomainReachDetail = ''
    try {
        if (Get-Module -ListAvailable -Name ActiveDirectory) {
            Import-Module ActiveDirectory -ErrorAction Stop -WarningAction SilentlyContinue
            $null = Get-ADDomain -ErrorAction Stop
            return $true
        }
        $s = New-Object System.DirectoryServices.DirectorySearcher
        $s.Filter = '(objectClass=domainDNS)'; $s.SizeLimit = 1; $s.ClientTimeout = [TimeSpan]::FromSeconds(15)
        if ($s.FindOne()) { return $true }
        $script:DomainReachDetail = 'the directory search returned nothing'
        return $false
    } catch { $script:DomainReachDetail = ((Protect-Text ([string]$_.Exception.Message)) -replace '\s+', ' ').Trim(); return $false }
}
# Protect-StageFolder makes the staging folder $Path when it is missing, with its Logs,
# TrustedCerts and Java4shellPatch subfolders, and, for a folder named AccessConnectorUpdate,
# locks it to Administrators and SYSTEM. It returns 'ok', or why not. The folder holds scripts
# that run with high privilege and, during an install, the vendor log with the passwords in it,
# and any user may make a folder in C:\ProgramData, or a link (junction or symbolic link) there,
# before the tool does. So it fails closed: what another account may already have touched is
# refused, never repaired. Each step runs only when the one before it worked:
#  1. The folder is made when it is missing; it is refused when it is a link or not a folder.
#  2. It is walked, never into a link, and refused when it holds a link, or when the folder itself
#     has become a link since step 1 (every walk checks that). Steps 1 and 2 hold for any folder
#     name; a folder of another name then only gets its missing subfolders.
#  3. Before anything is changed: it is refused when anything in it is owned by an account other
#     than Administrators, SYSTEM, the account this runs as and the run-as account ($RunAs), or has
#     an entry of its own for any account but Administrators and SYSTEM. Windows checks access when
#     an item is opened, so such an account can keep a handle it opened then and undo the lock with
#     it later; and it may have changed the files. The tool gives entries of their own to
#     Administrators and SYSTEM only, so any other one was put there by hand or by another program.
#     Entries an item only inherits (from C:\ProgramData, on a folder an older WinRM run made) are
#     no reason: the lock replaces them.
#  4. The folder is locked (inheritance removed, full control for Administrators and SYSTEM), and
#     every other entry on it, and any deny entry of those two, removed.
#  5. It is walked again, before anything is given to Administrators. From the lock on, only
#     Administrators and SYSTEM can add to it, so this sees whatever anyone else added since the
#     first walk: the folder become a link, a link in it, an item that was not there then (when
#     step 1 made the folder: anything at all), or an item that fails step 3, is refused. That item
#     keeps its owner, so the next run refuses it again. Once the folder passes this walk, only
#     Administrators and SYSTEM can delete it or put a link in its place, as long as its parent is
#     one that only they can change (C:\ProgramData is).
#  6. The missing subfolders are made; they take the folder's lock.
#  7. The folder and everything in it is given to Administrators, and the folder checked: owned
#     by Administrators, inheritance off, only Administrators and SYSTEM allowed.
#  8. Everything below it is reset to take only that lock.
#  9. It is walked a last time: the folder become a link, a link in it, an item that was not there
#     and that this did not make, an item not owned by Administrators, or one with entries of its
#     own, is refused.
# Every icacls call has /L, so that it acts on a link itself, never on its target. Hard links are
# not detected, and a handle opened before the lock keeps the access it was opened with.
# The orchestrator reads this function from this file and runs it on the connector before it
# copies anything there: over SSH on standard input, without its blank and comment lines, and
# over WinRM. This script runs it before a run-as task or -Schedule. So it uses no other function
# of this script and no here-string, and it is ASCII and Windows PowerShell 5.1.
function Protect-StageFolder { param([string]$Path, [string]$RunAs)
    $d = $Path
    $admins = 'S-1-5-32-544'; $system = 'S-1-5-18'
    $advice = 'Another account may have changed what is in it. Rename the folder or delete it (rd /s /q removes a link, not what it points to), keeping a copy of its KeytabBackup and CertBackup folders if you need them, and stage again: the tool then makes the folder anew and locks it'
    $others = 'items in it are owned by an account other than Administrators, SYSTEM, the signed-in account or the run-as account, or have entries of their own for an account other than Administrators and SYSTEM: '
    $swapped = "it was replaced by a link (junction or symbolic link) while it was being checked or locked, which is never followed. $advice"
    function Get-StageTree { param([string]$Root)
        # Everything at and below $Root, and the links among them. A link is never walked into, nor
        # is $Root when it has become one since step 1 (Swapped): Get-ChildItem and Get-Acl would
        # read its target, while icacls with /L acts on the link.
        $items = @(); $links = @()
        $top = Get-Item -LiteralPath $Root -Force -ErrorAction Stop
        $items += $top.FullName
        if ($top.Attributes -band [IO.FileAttributes]::ReparsePoint) { return (New-Object psobject -Property @{ Items = $items; Links = @($top.FullName); Swapped = $true }) }
        $todo = New-Object System.Collections.Queue
        $todo.Enqueue($top.FullName)
        while ($todo.Count -gt 0) {
            foreach ($i in @(Get-ChildItem -LiteralPath $todo.Dequeue() -Force -ErrorAction Stop)) {
                $items += $i.FullName
                if ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) { $links += $i.FullName }
                elseif ($i.PSIsContainer) { $todo.Enqueue($i.FullName) } } }
        New-Object psobject -Property @{ Items = $items; Links = $links; Swapped = $false } }
    function Get-ShortList { param($List)
        $more = ''; if (@($List).Count -gt 10) { $more = ' and ' + (@($List).Count - 10) + ' more' }
        (@($List | Select-Object -First 10) -join ', ') + $more }
    function Get-SidName { param([string]$Sid)
        $n = $Sid; try { $n = [string]([Security.Principal.SecurityIdentifier]$Sid).Translate([Security.Principal.NTAccount]).Value } catch { }
        $n }
    function Get-OtherHand { param($Items, $Owners, $Entries)
        # Each item owned by an account not in $Owners, or with an entry of its own for an account
        # not in $Entries, with why.
        $odd = @()
        foreach ($p in @($Items)) {
            $o = $null; $rules = @()
            try {
                $a = Get-Acl -LiteralPath $p -ErrorAction Stop
                $o = [string]$a.GetOwner([Security.Principal.SecurityIdentifier]).Value
                $rules = @($a.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]))
            } catch { $o = $null }
            if (-not $o) { $odd += "$p (permissions unreadable)"; continue }
            $why = @()
            if ($Owners -notcontains $o) { $why += 'owner ' + (Get-SidName $o) }
            foreach ($r in $rules) {
                $s = [string]$r.IdentityReference.Value
                if ($Entries -notcontains $s) { $e = 'entry for ' + (Get-SidName $s); if ($why -notcontains $e) { $why += $e } } }
            if ($why.Count) { $odd += "$p (" + ($why -join ', ') + ')' } }
        $odd }
    try {
        # 1. The folder itself.
        $new = $false
        if (-not (Get-Item -LiteralPath $d -Force -ErrorAction SilentlyContinue)) { $null = New-Item -ItemType Directory -Path $d -Force -ErrorAction SilentlyContinue; $new = $true }
        $top = Get-Item -LiteralPath $d -Force -ErrorAction SilentlyContinue
        if (-not $top) { return "not made: $d" }
        if ($top.Attributes -band [IO.FileAttributes]::ReparsePoint) { return "it is a link (junction or symbolic link), which is never followed. $advice" }
        if (-not $top.PSIsContainer) { return "not made: $d (a file of that name is there)" }
        # 2. Links below it.
        $tree = Get-StageTree $d
        if ($tree.Swapped) { return $swapped }
        if (@($tree.Links).Count) { return ('it holds links (junctions or symbolic links), which are never followed: ' + (Get-ShortList $tree.Links) + ". $advice") }
        $lock = ((Split-Path -Leaf $d) -eq 'AccessConnectorUpdate')
        # what may be there later: what was there at the first walk, or, when this made the folder, the folder alone
        $before = @($tree.Items); if ($new) { $before = @($tree.Items[0]) }
        if ($lock) {
            # 3. Owners and entries, before anything is changed.
            $me = $null; try { $me = [string][Security.Principal.WindowsIdentity]::GetCurrent().User.Value } catch { }
            $ra = $null; if ($RunAs) { try { $ra = [string](New-Object Security.Principal.NTAccount($RunAs)).Translate([Security.Principal.SecurityIdentifier]).Value } catch { } }
            $known = @($admins, $system, $me, $ra); $plain = @($admins, $system)
            $odd = @(Get-OtherHand $tree.Items $known $plain)
            if ($odd.Count) { return ($others + (Get-ShortList $odd) + ". $advice") }
            # 4. The lock. /grant:r replaces only the entries of the two it names: take every other
            # entry off, and any deny entry of those two.
            $null = & icacls.exe $d /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' /L /Q 2>&1
            if ($LASTEXITCODE -ne 0) { return "not locked to Administrators and SYSTEM: icacls could not lock the folder (exit $LASTEXITCODE)" }
            $done = @()
            foreach ($r in @((Get-Acl -LiteralPath $d -ErrorAction Stop).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))) {
                $sid = [string]$r.IdentityReference.Value; $how = $null
                if ($sid -ne $admins -and $sid -ne $system) { $how = '/remove' } elseif ([string]$r.AccessControlType -ne 'Allow') { $how = '/remove:d' }
                if ($how -and $done -notcontains "$how $sid") {
                    $done += "$how $sid"
                    $null = & icacls.exe $d $how "*$sid" /L /Q 2>&1
                    if ($LASTEXITCODE -ne 0) { return "not locked to Administrators and SYSTEM: the entry for $sid could not be removed (icacls exit $LASTEXITCODE)" } } }
            # 5. The walk after the lock.
            $now = Get-StageTree $d
            if ($now.Swapped) { return $swapped }
            if (@($now.Links).Count) { return ('links (junctions or symbolic links) were made in it while it was being locked: ' + (Get-ShortList $now.Links) + ". $advice") }
            $extra = @($now.Items | Where-Object { $before -notcontains $_ })
            if ($extra.Count) { return ('items this run did not make appeared in it while it was being locked: ' + (Get-ShortList $extra) + ". $advice") }
            $odd = @(Get-OtherHand $now.Items $known $plain)
            if ($odd.Count) { return ($others + (Get-ShortList $odd) + ". $advice") }
        }
        # 6. The missing subfolders.
        $ours = @()
        foreach ($p in "$d\Logs", "$d\TrustedCerts", "$d\Java4shellPatch") {
            if (-not (Test-Path -LiteralPath $p)) {
                $null = New-Item -ItemType Directory -Path $p -Force -ErrorAction SilentlyContinue
                $i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue; if ($i) { $ours += $i.FullName } }
            if (-not (Test-Path -LiteralPath $p -PathType Container)) { return "not made: $p" } }
        if (-not $lock) { return 'ok' }
        # 7. Owner, and the check of the folder.
        $null = & icacls.exe $d /setowner '*S-1-5-32-544' /T /C /L /Q 2>&1
        if ($LASTEXITCODE -ne 0) { return "not locked to Administrators and SYSTEM: icacls could not give it to Administrators (exit $LASTEXITCODE)" }
        $acl = Get-Acl -LiteralPath $d -ErrorAction Stop
        $bad = @()
        $owner = [string]$acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
        if ($owner -ne $admins) { $bad += "owner $owner" }
        if (-not $acl.AreAccessRulesProtected) { $bad += 'inheritance on' }
        foreach ($r in @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))) {
            $sid = [string]$r.IdentityReference.Value
            if (($sid -ne $admins -and $sid -ne $system) -or [string]$r.AccessControlType -ne 'Allow') { $bad += ([string]$r.AccessControlType + ' entry for ' + $sid) } }
        if ($bad.Count) { return ('not locked to Administrators and SYSTEM: the check after the lock found ' + ($bad -join ', ')) }
        # 8. Everything below it.
        $null = & icacls.exe "$d\*" /reset /T /C /L /Q 2>&1
        if ($LASTEXITCODE -ne 0) { return "not locked to Administrators and SYSTEM: icacls could not reset what is below it to the folder's lock (exit $LASTEXITCODE)" }
        # 9. The last walk.
        $after = Get-StageTree $d
        if ($after.Swapped) { return $swapped }
        if (@($after.Links).Count) { return ('links (junctions or symbolic links) were made in it while it was being locked: ' + (Get-ShortList $after.Links) + ". $advice") }
        $extra = @($after.Items | Where-Object { $before -notcontains $_ -and $ours -notcontains $_ })
        if ($extra.Count) { return ('items this run did not make appeared in it while it was being locked: ' + (Get-ShortList $extra) + ". $advice") }
        $bad = @()
        foreach ($p in @($after.Items | Select-Object -Skip 1)) {
            $a = Get-Acl -LiteralPath $p -ErrorAction Stop
            $o = [string]$a.GetOwner([Security.Principal.SecurityIdentifier]).Value
            if ($o -ne $admins) { $bad += "$p (owner $o)" }
            if ($a.AreAccessRulesProtected -or @($a.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier])).Count) { $bad += "$p (entries of its own)" } }
        if ($bad.Count) { return ('not locked to Administrators and SYSTEM: the check after the reset found ' + (Get-ShortList $bad)) }
        'ok'
    } catch { return ('could not check or lock it: ' + $_.Exception.Message) } }
function Get-PrivateFolder { param([string]$Here, [string]$Name = 'KeytabBackup', [switch]$Strict)
    # A folder beside this script that only Administrators and SYSTEM can read. With -Strict it
    # throws when that protection could not be set (the folder then holds copies of private keys).
    $base = Join-Path $Here $Name
    $isNew = -not (Test-Path -LiteralPath $base)
    if ($isNew) { $null = New-Item -ItemType Directory -Path $base -Force }
    if ($isNew -or $Strict) {
        $ok = $false; $keep = $global:LASTEXITCODE
        try { $null = & icacls.exe $base /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' 2>&1; $ok = ($LASTEXITCODE -eq 0) } catch { }
        $global:LASTEXITCODE = $keep
        if ($Strict -and -not $ok) { throw "could not restrict $base to Administrators and SYSTEM" }
    }
    return $base }
function Backup-Keytab { param([string]$Root, [string]$Here)
    # Keeps a copy of a usable keytab before anything replaces it. Returns the folder it was
    # copied to, or $null when there was no usable keytab to keep.
    try {
        $conf = Join-Path $Root 'Kerberos Auth Service\conf'
        $kt = Get-Item -LiteralPath (Join-Path $conf 'krb5.keytab') -ErrorAction SilentlyContinue
        if (-not $kt -or $kt.Length -lt 32) { return $null }
        $dest = Join-Path (Get-PrivateFolder $Here) (Get-Date -Format 'yyyyMMdd_HHmmss')
        $null = New-Item -ItemType Directory -Path $dest -Force -ErrorAction Stop
        Copy-Item -LiteralPath $kt.FullName -Destination $dest -Force -ErrorAction Stop
        $copy = Get-Item -LiteralPath (Join-Path $dest 'krb5.keytab') -ErrorAction Stop
        if ($copy.Length -ne $kt.Length) { return $null }
        return $dest
    } catch { return $null }
}
function Get-KeytabRepairPlan {
    # What a keytab repair would do on this server, from what any elevated sign-in can read (no
    # domain access is needed). State: Get-ConnectorState. Problems: what keeps a repair from
    # running here at all, the checks that need no domain, in this order: the Kerberos Auth service
    # installed, the vendor setupKerberos.ps1, ktpass.exe, the ActiveDirectory module. Needed: no
    # problem and the keytab empty or missing (under 32 bytes, or -1 when there is no file); a
    # keytab that holds keys is never repaired, because a repair resets the AD account password.
    # Used before the run-as task is started (1.6.0: the task, and with it the domain admin
    # account, only where the keytab needs repair) and by Invoke-KeytabRepair, in that task.
    # A connector of the earlier generation is a problem of its own, first (1.7.0): the repair
    # restarts the Kerberos service by its current-generation name. The Kerberos Auth service counts
    # only as the one of the connector's own generation (the current one where no connector is
    # registered): a service left over from the other generation does not. (A service that names
    # no generation, as in a state read before 1.7.0, counts as before.)
    $st = Get-ConnectorState
    $vendor = Join-Path $st.InstallRoot 'Support\scripts\setupKerberos.ps1'
    $problems = @()
    if ($st.Generation -eq 'earlier') { $problems += "this connector is of the earlier generation ($($st.ProductName)); this tool repairs the keytab of the current generation only" }
    $ownGen = [string]$st.Generation; if (-not $ownGen) { $ownGen = 'current' }
    if (-not @($st.Services | Where-Object { $_.Key -eq 'KerberosAuthService' -and (-not [string]$_.Generation -or [string]$_.Generation -eq $ownGen) }).Count) { $problems += 'the Kerberos Auth service is not installed on this server' }
    if (-not (Test-Path -LiteralPath $vendor)) { $problems += "the vendor script was not found: $vendor" }
    if (-not (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\ktpass.exe'))) { $problems += 'ktpass.exe is not on this server (Windows feature RSAT-ADDS-Tools)' }
    if (-not (Get-Module -ListAvailable -Name ActiveDirectory)) { $problems += 'the ActiveDirectory PowerShell module is not installed (Windows feature RSAT-AD-PowerShell)' }
    return [pscustomobject]@{ State = $st; Problems = @($problems); Needed = ((@($problems).Count -eq 0) -and ($st.KeytabBytes -lt 32)) }
}
function Invoke-KeytabRepair { param([string]$Here, [string]$LogDir, [bool]$Check)
    # Runs in a domain admin sign-in. Writes a new Kerberos keytab with the vendor script
    # (which resets the connector's AD account password) and restarts the Kerberos service.
    # Returns the process exit code.
    $result = [ordered]@{ Status='Pending'; Computer=$env:COMPUTERNAME; Before=$null; After=$null; InstallerExit=$null; PatchExit=$null; Message=''; DryRun=$Check }
    $plan = Get-KeytabRepairPlan
    $before = $plan.State; $result.Before = $before; $result.After = $before
    $root = $before.InstallRoot
    $conf = Join-Path $root 'Kerberos Auth Service\conf'
    $vendor = Join-Path $root 'Support\scripts\setupKerberos.ps1'
    $account = ([string]$env:COMPUTERNAME).ToLower()
    # a check (-CheckOnly) is said to be one (1.6.0; before, 'Keytab repair on' for a check too)
    Say ("{0} on {1}, running as {2}. The keytab is {3} bytes now." -f $(if ($Check) { 'Keytab check' } else { 'Keytab repair' }), $env:COMPUTERNAME, $before.WhoAmI, $before.KeytabBytes)
    $problems = @($plan.Problems)
    if (-not $Check -and $before.WhoAmI -match '(?i)^nt authority\\') { $problems += 'a built-in service account cannot reset the AD account password; use a domain admin account' }
    if (-not $problems.Count) {
        if (Test-DomainReach) {
            Say 'This sign-in can query Active Directory.' 'OK'
            # Reading the directory is not the same as being allowed to reset a password in it.
            $sids = @([Security.Principal.WindowsIdentity]::GetCurrent().Groups | ForEach-Object { $_.Value })
            # (not said for the built-in account test aid, which only ever checks)
            if ($before.WhoAmI -notmatch '(?i)^nt authority\\' -and -not @($sids | Where-Object { $_ -match '-(512|519)$' -or $_ -eq 'S-1-5-32-548' }).Count) {
                Say 'This account is not in Domain Admins, Enterprise Admins or Account Operators. Active Directory may refuse the password reset.' 'WARN'
            }
            try {
                $u = Get-ADUser -Identity $account -Properties PasswordLastSet -ErrorAction Stop
                # What is true for this server: a keytab that holds keys is left alone below, and
                # with it the account (before 1.6.0 the line said the repair resets it, either way).
                if ($before.KeytabBytes -ge 32) { Say ("AD account '{0}' exists; its password was last set {1}. The keytab on this server holds keys, so the account is left as it is." -f $u.SamAccountName, $u.PasswordLastSet) }
                else { Say ("AD account '{0}' exists; its password was last set {1}. A repair resets it." -f $u.SamAccountName, $u.PasswordLastSet) }
            } catch {
                if ($before.KeytabBytes -ge 32) { Say ("AD account '{0}' was not found. The keytab on this server holds keys, so this run leaves it as it is." -f $account) 'WARN' }
                else { Say ("AD account '{0}' was not found; the vendor script creates it." -f $account) 'WARN' }
            }
        } else { $problems += "this sign-in ($($before.WhoAmI)) cannot query Active Directory: $($script:DomainReachDetail)" }
    }
    if ($problems.Count) {
        $result.Status = $(if ($Check) { 'DryRunFailed' } else { 'Blocked' }); $result.Message = ($problems -join '; ')
        Write-ErrorEntry ($(if ($Check) { 'Keytab check: a real run would not repair this server: ' } else { 'Keytab repair not started: ' }) + $result.Message + ". Nothing was changed.") 'keytab'
        Write-Result -Result ([pscustomobject]$result) -LogDir $null
        Write-AuditEntry 'FAILED' 'keytab' $result.Message
        return 1
    }
    if ($Check) {
        $result.Status = 'DryRunPassed'
        if ($before.KeytabBytes -ge 32) { Say ("Check only: the keytab already holds keys ({0} bytes), so a real run would leave this server alone. Nothing was changed." -f $before.KeytabBytes) 'OK' }
        else { Say 'Check only: the keytab is empty and the repair can run from this sign-in. Nothing was changed.' 'OK' }
        Write-Result -Result ([pscustomobject]$result) -LogDir $null
        Write-AuditEntry 'SUCCESS' 'keytab' 'check only'
        return 0
    }

    if ($before.KeytabBytes -ge 32) {
        # A repair resets the AD account password. A keytab that already holds keys is left alone.
        $result.Status = 'Success'; $result.Message = "keytab already usable ($($before.KeytabBytes) bytes); not changed"
        Say ("The keytab on this server already holds keys ({0} bytes). Nothing was changed." -f $before.KeytabBytes) 'OK'
        Write-Result -Result ([pscustomobject]$result) -LogDir $null
        Write-AuditEntry 'SUCCESS' 'keytab' $result.Message
        return 0
    }
    $setupLog = Join-Path $conf 'krb5-setup.log'
    $logBefore = 0
    if (Test-Path -LiteralPath $setupLog) { try { $logBefore = ([string](Get-Content -Raw -LiteralPath $setupLog)).Length } catch { } }
    $work = Get-PrivateFolder $Here
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $runner = Join-Path $work "run-keytab_$stamp.ps1"
    $out = Join-Path $work "keytab-console_$stamp.log"
    $empty = Join-Path $work "empty_$stamp.txt"
    Set-Content -LiteralPath $empty -Value '' -Encoding ASCII
    Set-Content -LiteralPath $runner -Encoding ASCII -Value @(
        "`$ErrorActionPreference = 'Continue'",
        "`$env:KERBEROS_AUTH_SVC_CONF_DIR = '$conf'",
        "& '$vendor' -confDir '$conf'",
        "exit `$LASTEXITCODE")
    $ps51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Say 'Running the vendor setupKerberos.ps1 (resets the AD account password and writes a new keytab)...'
    $code = $null
    try {
        $p = Start-Process -FilePath $ps51 -ArgumentList ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}"' -f $runner) -PassThru -NoNewWindow -RedirectStandardInput $empty -RedirectStandardOutput $out -RedirectStandardError "$out.err"
        $null = $p.Handle
        if ($p.WaitForExit(600000)) { $code = $p.ExitCode }
        else { try { $p.Kill() } catch { }; $problems += 'the vendor script did not finish within 10 minutes and was stopped' }
    } catch { $problems += ('the vendor script could not be started: ' + $_.Exception.Message) }
    Remove-Item -LiteralPath $runner, $empty -Force -ErrorAction SilentlyContinue

    # What the vendor script added to its own log in this run, without lines that could print
    # key material or a password.
    $added = ''
    if (Test-Path -LiteralPath $setupLog) {
        try { $all = [string](Get-Content -Raw -LiteralPath $setupLog); if ($all.Length -gt $logBefore) { $added = $all.Substring($logBefore) } else { $added = $all } } catch { }
    }
    $safe = { param($l) ($l -notmatch '(?i)keylength|0x[0-9a-f]{12}|[-/]pass') }
    @($added -split "`r?`n") | Where-Object { $_ -match 'RESULT|ERROR|exit code|[Ff]ailed' -and (& $safe $_) } | Select-Object -Last 8 | ForEach-Object { Say ('  vendor log: ' + (Protect-Text ([string]$_)).Trim()) }
    $after = Get-ConnectorState
    # Judge the vendor run by what it reported, not only by the size of the file it left.
    if ($null -ne $code -and $code -ne 0) { $problems += "the vendor script ended with exit code $code" }
    if ($added -match 'Password set failed') { $problems += "the vendor log reports 'Password set failed' (the keytab would not match the AD account)" }
    if ($after.KeytabBytes -lt 32) { $problems += "the keytab is still empty ($($after.KeytabBytes) bytes)" }
    if ($problems.Count) {
        # show the end of the vendor script's own console output, which often names the cause
        foreach ($f in $out, "$out.err") {
            if (Test-Path -LiteralPath $f) { Get-Content -LiteralPath $f -Tail 6 | Where-Object { $_ -and (& $safe $_) } | ForEach-Object { Say ('  vendor output: ' + (Protect-Text ([string]$_)).Trim()) 'WARN' } }
        }
        $problems += "see $out, $out.err and $setupLog on this server"
    } else {
        Say ("New keytab written: {0} bytes (vendor script exit code {1})." -f $after.KeytabBytes, $code) 'OK'
        try { Restart-Service -Name AccessKerberosAuthService -Force -ErrorAction Stop; Say 'Restarted AccessKerberosAuthService to load the new keytab.' 'OK' }
        catch { $problems += ('could not restart AccessKerberosAuthService: ' + $_.Exception.Message) }
        $until = (Get-Date).AddSeconds(90)
        do { Start-Sleep -Seconds 3; $svc = Get-Service -Name AccessKerberosAuthService -ErrorAction SilentlyContinue } while ($svc -and $svc.Status -ne 'Running' -and (Get-Date) -lt $until)
        if (-not $svc -or $svc.Status -ne 'Running') { $problems += 'AccessKerberosAuthService is not running after the restart' }
        $after = Get-ConnectorState
    }
    $result.After = $after
    if ($problems.Count) {
        $result.Status = 'Unhealthy'; $result.Message = ($problems -join '; ')
        Write-ErrorEntry ("Keytab repair failed: " + $result.Message) 'keytab'
        Write-Result -Result ([pscustomobject]$result) -LogDir $null
        Write-AuditEntry 'FAILED' 'keytab' $result.Message
        return 1
    }
    $result.Status = 'Success'
    Say ("Keytab repaired: {0} bytes; AccessKerberosAuthService is running." -f $after.KeytabBytes) 'OK'
    Write-Result -Result ([pscustomobject]$result) -LogDir $null
    Write-AuditEntry 'SUCCESS' 'keytab' ("keytab bytes " + $after.KeytabBytes)
    return 0
}
function Get-EksPort { param([string]$Root)
    # The port the Kerberos Auth service listens on (443 unless its settings say otherwise).
    $port = 443
    try {
        $t = [string](Get-Content -Raw -LiteralPath (Join-Path $Root 'Kerberos Auth Service\conf\application.properties') -ErrorAction Stop)
        if ($t -match '(?m)^\s*eks\.http\.server\.port\s*=\s*(\d+)') { $port = [int]$Matches[1] }
    } catch { }
    return $port }
function Get-ServerFqdn {
    try { return ([string]([System.Net.Dns]::GetHostEntry($env:COMPUTERNAME)).HostName).ToLower() } catch { return ([string]$env:COMPUTERNAME).ToLower() } }
function Get-CertNames { param($Cert)
    # The DNS names a certificate is valid for. When it lists alternative names, only those count
    # (that is how the Kerberos service's own check, and browsers, read it); otherwise its common name.
    $names = @()
    foreach ($e in $Cert.Extensions) {
        if ($e.Oid.Value -eq '2.5.29.17') { foreach ($m in [regex]::Matches([string]$e.Format($false), '(?i)DNS[^=,]*=\s*([^,\s]+)')) { $names += $m.Groups[1].Value.ToLower() } }
    }
    if (-not $names.Count) {
        $cn = [string]$Cert.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
        if ($cn) { $names += $cn.ToLower() }
    }
    return $names }
function Test-NameCoversServer { param([string[]]$Names, [string]$Fqdn)
    foreach ($n in @($Names)) {
        if (-not $n) { continue }
        if ($n -eq $Fqdn) { return $true }
        if ($n.StartsWith('*.') -and $Fqdn.Contains('.') -and ($Fqdn.Substring($Fqdn.IndexOf('.')) -eq $n.Substring(1))) { return $true }
    }
    return $false }
function Get-ServedCertificate { param([int]$Port = 443, [int]$TimeoutMs = 15000)
    # The certificate the Kerberos Auth service presents on this server, read with a TLS handshake
    # of its own. (Taking it from a web request's validation callback does not work on Windows
    # PowerShell: the object handed to the callback is emptied as soon as the callback returns.)
    $r = [pscustomobject]@{ Ok=$false; Thumbprint=''; Subject=''; Issuer=''; NotAfter=''; Names=@(); Installer=$false; Message='' }
    $tcp = $null; $ssl = $null
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $iar = $tcp.BeginConnect('localhost', $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs)) { throw "no answer on port $Port within $([int]($TimeoutMs / 1000)) seconds" }
        $tcp.EndConnect($iar)
        $tcp.ReceiveTimeout = $TimeoutMs; $tcp.SendTimeout = $TimeoutMs
        $any = [System.Net.Security.RemoteCertificateValidationCallback]{ $true }
        $ssl = New-Object System.Net.Security.SslStream($tcp.GetStream(), $false, $any)
        $ssl.AuthenticateAsClient('localhost', $null, [System.Security.Authentication.SslProtocols]::Tls12, $false)
        if ($null -eq $ssl.RemoteCertificate) { throw 'the service presented no certificate' }
        $der = $ssl.RemoteCertificate.GetRawCertData()
        $sha = [System.Security.Cryptography.SHA1]::Create()
        try { $r.Thumbprint = ([System.BitConverter]::ToString($sha.ComputeHash($der))).Replace('-', '') } finally { $sha.Dispose() }
        $c2 = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (,$der)
        $r.Subject = [string]$c2.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
        $r.Issuer  = [string]$c2.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $true)
        $r.NotAfter = $c2.NotAfter.ToString('yyyy-MM-dd')
        $r.Names = @(Get-CertNames $c2)
        # the certificate the installer makes for itself is issued by "Internal Root CA <date and time>"
        $r.Installer = [bool]($r.Issuer -match '^Internal Root CA \d')
        $c2.Reset()
        if ($r.Thumbprint -notmatch '^[0-9A-F]{40}$') { throw 'the certificate could not be read' }
        $r.Ok = $true
    } catch {
        $r.Message = ((Protect-Text ([string]$_.Exception.Message)) -replace '\s+', ' ').Trim()
        if ($_.Exception.InnerException) { $r.Message += ' / ' + ((Protect-Text ([string]$_.Exception.InnerException.Message)) -replace '\s+', ' ').Trim() }
    } finally { if ($ssl) { try { $ssl.Dispose() } catch { } }; if ($tcp) { try { $tcp.Close() } catch { } } }
    return $r }
function Wait-ServedCertificate { param([int]$Port, [int]$Seconds = 180)
    # Waits for the service to answer after a start or restart, then returns what it serves.
    $until = (Get-Date).AddSeconds($Seconds); $s = $null
    do { $s = Get-ServedCertificate -Port $Port; if ($s.Ok) { break }; Start-Sleep -Seconds 5 } while ((Get-Date) -lt $until)
    return $s }
function Get-EksHealth { param([int]$Port)
    # The text the service's own health page returns ('true' when healthy).
    try {
        $req = [System.Net.HttpWebRequest]::Create("https://localhost:$Port/eks/health/")
        $req.Timeout = 15000
        $req.ServerCertificateValidationCallback = [System.Net.Security.RemoteCertificateValidationCallback]{ $true }
        $resp = $null
        try { $resp = $req.GetResponse() } catch [System.Net.WebException] { if ($_.Exception.Response) { $resp = $_.Exception.Response } else { throw } }
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
        $b = ([string]$sr.ReadToEnd()).Trim(); $sr.Dispose(); $resp.Close()
        return $b
    } catch { return ('no answer: ' + ((Protect-Text ([string]$_.Exception.Message)) -replace '\s+', ' ').Trim()) } }
function Read-PfxInfo { param([string]$Path, [securestring]$Password)
    # Opens the PFX in memory only (nothing is added to a Windows certificate store).
    $r = [pscustomobject]@{ Ok=$false; Thumbprint=''; Subject=''; Issuer=''; NotBefore=$null; NotAfter=$null; Names=@(); Count=0; Message='' }
    $col = $null
    try {
        $flags = [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet
        $col = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2Collection
        $col.Import($Path, (ConvertTo-PlainText $Password), $flags)
        $r.Count = $col.Count
        $leaf = $null
        foreach ($c in $col) { if ($c.HasPrivateKey) { $leaf = $c; break } }
        if (-not $leaf) { throw 'the file holds no certificate with a private key' }
        $r.Thumbprint = [string]$leaf.Thumbprint
        $r.Subject = [string]$leaf.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
        $r.Issuer  = [string]$leaf.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $true)
        $r.NotBefore = $leaf.NotBefore; $r.NotAfter = $leaf.NotAfter
        $r.Names = @(Get-CertNames $leaf)
        $r.Ok = $true
    } catch { $r.Message = ((Protect-Text ([string]$_.Exception.Message)) -replace '\s+', ' ').Trim() }
    finally { if ($col) { foreach ($c in $col) { try { $c.Reset() } catch { } } } }
    return $r }
function Test-CertificatePlan { param([string]$Root, [string]$PfxPath, [securestring]$Password, [bool]$Reapply, [int]$WaitSeconds = 60, [string]$ServiceName = 'AccessKerberosAuthService')
    # Everything that can be checked before the certificate is changed. Changes nothing.
    # $ServiceName (1.7.0): the Kerberos Auth service of the generation Get-ConnectorState reports,
    # so that on the earlier generation the check of the vendor scripts below says why not.
    $o = [pscustomobject]@{ Problems=@(); Warnings=@(); Pfx=$null; Served=$null; Current=$false; NamesServer=$true; HealthBefore=''; Fqdn=(Get-ServerFqdn) }
    $bat = Join-Path $Root 'Support\installKerberosAuthService.bat'
    $common = Join-Path $Root 'Support\install-common.bat'
    if (-not $ServiceName) { $ServiceName = 'AccessKerberosAuthService' }
    if (-not (Get-Service -Name $ServiceName -ErrorAction SilentlyContinue)) { $o.Problems += 'the Kerberos Auth service is not installed on this server'; return $o }
    if (-not (Test-Path -LiteralPath $PfxPath -PathType Leaf)) { $o.Problems += "the PFX file was not found: $PfxPath"; return $o }
    if (-not $Password -or $Password.Length -eq 0) { $o.Problems += 'no PFX password was given'; return $o }
    $pfx = Read-PfxInfo -Path $PfxPath -Password $Password
    $o.Pfx = $pfx
    if (-not $pfx.Ok) { $o.Problems += "the PFX could not be opened with that password ($($pfx.Message))"; return $o }
    $port = Get-EksPort $Root
    $o.Served = Wait-ServedCertificate -Port $port -Seconds $WaitSeconds
    if ($o.Served.Ok) { $o.HealthBefore = Get-EksHealth -Port $port }
    if ($o.Served.Ok -and $o.Served.Thumbprint -eq $pfx.Thumbprint) { $o.Current = $true }
    $o.NamesServer = [bool](Test-NameCoversServer -Names $pfx.Names -Fqdn $o.Fqdn)
    $nameText = "the PFX certificate does not name this server ($($o.Fqdn)); it names: " + (@($pfx.Names) -join ', ')
    $now = Get-Date
    if ($pfx.NotAfter -lt $now) { $o.Problems += "the PFX certificate expired on $($pfx.NotAfter.ToString('yyyy-MM-dd'))" }
    elseif ($pfx.NotAfter -lt $now.AddDays(30)) { $o.Warnings += "the PFX certificate expires on $($pfx.NotAfter.ToString('yyyy-MM-dd'))" }
    if ($pfx.NotBefore -gt $now) { $o.Problems += "the PFX certificate is not valid until $($pfx.NotBefore.ToString('yyyy-MM-dd'))" }
    if ($pfx.Count -lt 2) { $o.Warnings += 'the PFX holds only the server certificate, not the certificate of the authority that issued it' }
    if ($o.Current -and -not $Reapply) {
        # nothing will be changed, so what follows only matters as a note
        if (-not $o.NamesServer) { $o.Warnings += $nameText + '. The service''s own health check fails with it and the Access console shows a warning.' }
        return $o
    }
    # ---- from here on: checks for a change that is about to be made
    if (-not (Test-Path -LiteralPath $bat) -or -not (Test-Path -LiteralPath $common)) { $o.Problems += "the vendor scripts were not found under $Root\Support" }
    else {
        # this relies on how the vendor scripts of this connector version take a certificate
        $t1 = [string](Get-Content -Raw -LiteralPath $bat); $t2 = [string](Get-Content -Raw -LiteralPath $common)
        if ($t1 -notmatch '-updateConfiguration' -or $t2 -notmatch '-sslCertPass' -or $t2 -notmatch 'ImportCertCmd') { $o.Problems += 'the vendor install scripts on this server do not take a certificate the way this tool expects (another connector version?)' }
    }
    $props = Join-Path $Root 'Support\scripts\install.properties'
    if ((Test-Path -LiteralPath $props) -and ([string](Get-Content -Raw -LiteralPath $props) -match '(?mi)^[ \t]*FIPS_ENABLED[ \t]*=[ \t]*true')) { $o.Problems += 'this connector runs in FIPS mode, which this tool has not been tested with' }
    if ((Test-Path -LiteralPath $props) -and ([string](Get-Content -Raw -LiteralPath $props) -match '(?mi)^[ \t]*PROXY_USER[ \t]*=[ \t]*\S')) { $o.Problems += 'this connector uses a proxy with a user name; the vendor script would clear the stored proxy password, so use the installer''s Add/Remove Services instead' }
    if (-not $o.NamesServer) {
        if ($Reapply) { $o.Warnings += $nameText + ' (continuing because -Reapply was given; the service''s own health check will fail with it, so that check is not applied)' }
        else { $o.Problems += $nameText + '. With it the service''s own health check fails and the Access console shows a warning.' }
    }
    # The vendor script receives the password and the file name as text typed to cmd.exe. Only plain
    # printable characters arrive unchanged, and %, ^ and the double quote are changed on the way.
    # (It deletes the current certificate before importing, so a changed password must be caught here.)
    $plain = ConvertTo-PlainText $Password
    if ($plain -match '[^\x20-\x7E]' -or $plain -match '[%^"]') { $o.Problems += 'the PFX password contains a character the vendor script cannot pass on unchanged (%, ^, a double quote, or a character outside plain printable text); export the PFX again with a password without those' }
    $plain = $null
    if ($PfxPath -match '[^\x20-\x7E]' -or $PfxPath -match '[%^"!]') { $o.Problems += "the PFX path contains a character the vendor script cannot take: $PfxPath" }
    if (-not $o.Served.Ok) { $o.Warnings += "the Kerberos service does not answer on port $port now ($($o.Served.Message))" }
    elseif ($o.HealthBefore -ne 'true') { $o.Warnings += "the service health page returns '$($o.HealthBefore)' before the change, so it is not used to judge the result" }
    return $o }
function Invoke-VendorCertImport { param([string]$Root, [string]$PfxPath, [securestring]$Password)
    # Runs the vendor installKerberosAuthService.bat -updateConfiguration (what the installer's own
    # maintenance mode runs). The command is typed to cmd.exe on its standard input, so the password
    # is not on any process command line; the vendor script hands it to its Java tool in a variable.
    $bat = Join-Path $Root 'Support\installKerberosAuthService.bat'
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $env:SystemRoot 'System32\cmd.exe'
    $psi.Arguments = '/d /q /v:off /k'
    $psi.WorkingDirectory = Join-Path $Root 'Support'
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $so = $p.StandardOutput.ReadToEndAsync(); $se = $p.StandardError.ReadToEndAsync()
    # One line, so nothing the vendor script starts can swallow a later one. %^errorlevel% is read
    # by "call" after the script has ended. Written as plain bytes (no byte-order mark).
    $plain = ConvertTo-PlainText $Password
    $line = '"{0}" -updateConfiguration -sslCert "{1}" -sslCertPass "{2}" & call echo __VENDOR_EXIT__=%^errorlevel%& exit' -f $bat, $PfxPath, $plain
    $bytes = [System.Text.Encoding]::ASCII.GetBytes($line + "`r`n")
    $line = $null
    $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length); $p.StandardInput.BaseStream.Flush()
    [Array]::Clear($bytes, 0, $bytes.Length)
    $p.StandardInput.Close()
    $r = @{ Code = $null; TimedOut = $false; Failed = $false; Text = '' }
    if (-not $p.WaitForExit(600000)) {
        # stop cmd.exe and everything it started, so nothing keeps writing in the service folder
        try { $null = & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /PID $p.Id /T /F 2>&1 } catch { }
        try { if (-not $p.HasExited) { $p.Kill() } } catch { }
        $r.TimedOut = $true; $plain = $null; return $r
    }
    $p.WaitForExit()
    $plain = $null
    $seen = Read-VendorCertOutput -Text (([string]$so.Result) + "`r`n" + ([string]$se.Result)) -Password $Password
    $r.Code = $seen.Code; $r.Failed = $seen.Failed; $r.Text = $seen.Text
    return $r }
function Read-VendorCertOutput { param([string]$Text, [securestring]$Password)
    # What the vendor installKerberosAuthService.bat said (Invoke-VendorCertImport), and its output
    # to keep. Code: the exit code it echoed (__VENDOR_EXIT__=<n>), or $null when that line is
    # missing (it did not run to its end). Failed: it printed 'Failed to install the Kerberos Auth
    # Service', which it does whenever its configuration step (which holds the import) fails. Its
    # exit code is NOT a sign of failure: with -updateConfiguration the last thing it runs is the
    # service wrapper's "install", which reports an error because the service already exists.
    # Both are read from the output as it came, before any password is masked in it (1.6.0):
    # a password that is part of those words ('EXIT', 'Service') would hide them, and a change that
    # worked would be taken for one that did not run to its end, or a failed one for a success.
    # Text: the output with the PFX password ($Password) masked whatever its length, then every
    # password this script knows; when the PFX password is too short to mask reliably, only those
    # two lines are kept.
    $o = @{ Code = $null; Failed = $false; Text = '' }
    if ($Text -match '__VENDOR_EXIT__=(-?\d+)') { $o.Code = [int]$Matches[1] }
    $o.Failed = [bool]($Text -match 'Failed to install the Kerberos Auth Service')
    $plain = ConvertTo-PlainText $Password
    if ($plain -and $plain.Length -ge 4) { $Text = $Text.Replace($plain, '********') }
    elseif ($plain) { $Text = '(output not kept: the password is too short to mask reliably)' + $(if ($null -ne $o.Code) { "`r`n__VENDOR_EXIT__=" + $o.Code } else { '' }) + $(if ($o.Failed) { "`r`nFailed to install the Kerberos Auth Service" } else { '' }) }
    $plain = $null
    $o.Text = Protect-Text $Text
    return $o }
function Get-FolderPrint { param([string]$Dir)
    # name -> "length:sha256" for every file below a folder (logs left out)
    $map = @{}
    foreach ($f in @(Get-ChildItem -LiteralPath $Dir -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        $rel = $f.FullName.Substring($Dir.Length).TrimStart('\')
        if ($rel -match '^(logs|temp|tmp)\\') { continue }
        $h = ''
        try { $h = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256 -ErrorAction Stop).Hash } catch { $h = 'unreadable' }
        $map[$rel.ToLower()] = "$($f.Length):$h"
    }
    return $map }
function Get-PropertyMap { param([string]$File)
    $map = @{}
    foreach ($l in @(Get-Content -LiteralPath $File -ErrorAction SilentlyContinue)) {
        if ($l -match '^\s*[#!]' -or $l -notmatch '=') { continue }
        $k = $l.Substring(0, $l.IndexOf('=')).Trim(); if ($k) { $map[$k] = $l.Substring($l.IndexOf('=') + 1).Trim() }
    }
    return $map }
function Stop-KerberosService {
    # Stops the service and waits until Windows reports it stopped. Returns '' or what went wrong.
    try { Stop-Service -Name AccessKerberosAuthService -Force -ErrorAction Stop } catch { $first = $_.Exception.Message }
    $until = (Get-Date).AddSeconds(90)
    do { $svc = Get-Service -Name AccessKerberosAuthService -ErrorAction SilentlyContinue; if ($svc -and $svc.Status -eq 'Stopped') { return '' }; Start-Sleep -Seconds 2 } while ((Get-Date) -lt $until)
    if ($first) { return [string]$first }
    return "the service is still $($svc.Status) after 90 seconds" }
function Start-KerberosService {
    try { Start-Service -Name AccessKerberosAuthService -ErrorAction Stop } catch { $first = $_.Exception.Message }
    $until = (Get-Date).AddSeconds(120)
    do { $svc = Get-Service -Name AccessKerberosAuthService -ErrorAction SilentlyContinue; if ($svc -and $svc.Status -eq 'Running') { return '' }; Start-Sleep -Seconds 3 } while ((Get-Date) -lt $until)
    if ($first) { return [string]$first }
    return "the service is $($svc.Status) after 120 seconds" }
function Restore-KerberosConf { param([string]$Root, [string]$Backup, $ServedBefore)
    # Puts a copied configuration back: stops the service, moves aside files that were not there
    # before, copies the saved files over, checks them, and starts the service. Returns a note.
    $svcDir = Join-Path $Root 'Kerberos Auth Service'
    $conf = Join-Path $svcDir 'conf'
    $saved = Join-Path $Backup 'conf'
    $notes = @(); $bad = $false
    $e = Stop-KerberosService
    if ($e) { return [pscustomobject]@{ Ok=$false; Note="the previous configuration was NOT put back, because the service could not be stopped ($e); it is in $Backup" } }
    try {
        # files the failed change created are moved next to the copy, not deleted
        $have = Get-FolderPrint $saved
        $aside = Join-Path $Backup 'created-by-the-failed-change'
        foreach ($f in @(Get-ChildItem -LiteralPath $conf -Recurse -File -Force -ErrorAction SilentlyContinue)) {
            $rel = $f.FullName.Substring($conf.Length).TrimStart('\')
            if (-not $have.ContainsKey($rel.ToLower())) {
                $dest = Join-Path $aside $rel; $dd = Split-Path -Parent $dest
                if (-not (Test-Path -LiteralPath $dd)) { $null = New-Item -ItemType Directory -Path $dd -Force }
                Move-Item -LiteralPath $f.FullName -Destination $dest -Force -ErrorAction Stop
            }
        }
        Copy-Item -Path (Join-Path $saved '*') -Destination $conf -Recurse -Force -ErrorAction Stop
        $xml = Join-Path $Backup 'KerberosAuthService.xml'
        if (Test-Path -LiteralPath $xml) { Copy-Item -LiteralPath $xml -Destination (Join-Path $svcDir 'KerberosAuthService.xml') -Force -ErrorAction Stop }
        $now = Get-FolderPrint $conf
        $diff = @($have.Keys | Where-Object { $now[$_] -ne $have[$_] })
        if ($diff.Count) { $bad = $true; $notes += ("after copying back, these files still differ from the copy: " + ($diff -join ', ')) }
    } catch { $bad = $true; $notes += ("copying the previous configuration back failed: " + $_.Exception.Message) }
    $e = Start-KerberosService
    if ($e) { $bad = $true; $notes += "the service did not start afterwards ($e)" }
    else {
        $back = Wait-ServedCertificate -Port (Get-EksPort $Root) -Seconds 180
        if (-not $back.Ok) { $bad = $true; $notes += "the service does not answer on its port yet ($($back.Message))" }
        elseif ($ServedBefore -and $ServedBefore.Ok -and $back.Thumbprint -ne $ServedBefore.Thumbprint) { $bad = $true; $notes += "the service serves '$($back.Subject)' issued by '$($back.Issuer)', not what it served before" }
        else { $notes += "the service serves '$($back.Subject)' issued by '$($back.Issuer)' again" }
    }
    if ($bad) { return [pscustomobject]@{ Ok=$false; Note=('the previous configuration could not be fully put back: ' + ($notes -join '; ') + "; the copy is in $Backup") } }
    return [pscustomobject]@{ Ok=$true; Note=('the previous configuration was put back; ' + ($notes -join '; ')) } }
function Resume-InterruptedCertChange { param([string]$Here, [string]$Root, [bool]$Fix)
    # A certificate change that was cut short (a dropped session) leaves a marker file naming the
    # copy of the configuration. Reports it; with $Fix, puts the copy back.
    $marker = Join-Path $Here 'cert-change-in-progress.json'
    if (-not (Test-Path -LiteralPath $marker)) { return }
    $m = $null; try { $m = Get-Content -Raw -LiteralPath $marker | ConvertFrom-Json } catch { }
    if (-not $m -or -not $m.Backup -or -not (Test-Path -LiteralPath (Join-Path ([string]$m.Backup) 'conf'))) {
        Say "A certificate change on this server was cut short earlier, but its record ($marker) cannot be used. Check the Kerberos Auth service by hand." 'WARN'; return }
    Say ("A certificate change started {0} on this server did not finish. The configuration from before it is in {1}." -f $m.Started, $m.Backup) 'WARN'
    if (-not $Fix) { return }
    $r = Restore-KerberosConf -Root $Root -Backup ([string]$m.Backup) -ServedBefore $null
    if ($r.Ok) { Say ('Unfinished change undone: ' + $r.Note + '.') 'OK'; Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue }
    else { Say ('Unfinished change: ' + $r.Note + '.') 'WARN' } }
function Set-KerberosCertificate { param([string]$Root, [string]$PfxPath, [securestring]$Password, [string]$Here, $Plan)
    # Puts the PFX certificate on the Kerberos Auth service with the vendor's own script. The
    # service's conf folder is copied first and put back if the result is not right.
    $o = [pscustomobject]@{ Ok=$false; Message=''; Served=$null; Restored=$false; Backup=$null }
    $svcName = 'AccessKerberosAuthService'
    $svcDir = Join-Path $Root 'Kerberos Auth Service'
    $conf = Join-Path $svcDir 'conf'
    $port = Get-EksPort $Root
    $pfx = $Plan.Pfx
    $acctBefore = [string](Get-CimInstance Win32_Service -Filter "Name='$svcName'" -ErrorAction SilentlyContinue).StartName
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $work = $null
    try { $work = Get-PrivateFolder $Here 'CertBackup' -Strict } catch { $o.Message = 'no private folder for the copy of the configuration could be made, so nothing was changed: ' + $_.Exception.Message; return $o }
    $bk = Join-Path $work "change_$stamp"
    if (Test-Path -LiteralPath $bk) { $o.Message = "the folder for the copy already exists ($bk), so nothing was changed; run again"; return $o }
    $printBefore = $null
    try {
        $null = New-Item -ItemType Directory -Path $bk -Force -ErrorAction Stop
        Copy-Item -LiteralPath $conf -Destination (Join-Path $bk 'conf') -Recurse -Force -ErrorAction Stop
        $xml = Join-Path $svcDir 'KerberosAuthService.xml'
        if (Test-Path -LiteralPath $xml) { Copy-Item -LiteralPath $xml -Destination $bk -Force -ErrorAction Stop }
        $printBefore = Get-FolderPrint $svcDir
        $saved = Get-FolderPrint (Join-Path $bk 'conf')
        $confNow = Get-FolderPrint $conf
        $miss = @($confNow.Keys | Where-Object { $saved[$_] -ne $confNow[$_] })
        if ($miss.Count) { throw ("the copy does not match for: " + ($miss -join ', ')) }
    } catch { $o.Message = 'the service configuration could not be copied before the change, so nothing was changed: ' + $_.Exception.Message; return $o }
    $o.Backup = $bk
    Say ("The Kerberos service configuration ({0} files) was copied to {1}" -f $confNow.Count, $bk)
    $propsBefore = Get-PropertyMap (Join-Path $conf 'application.properties')

    $e = Stop-KerberosService
    if ($e) {
        $e2 = Start-KerberosService
        $o.Message = "could not stop ${svcName} ($e), so nothing was changed" + $(if ($e2) { "; it is not running now ($e2)" } else { '' }); return $o
    }
    Say "Stopped $svcName."
    # from here until the end a cut-short run leaves this marker, and the next run puts the copy back
    $marker = Join-Path $Here 'cert-change-in-progress.json'
    try { Set-Content -LiteralPath $marker -Encoding ASCII -Value (([pscustomobject]@{ Started=(Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); Backup=$bk }) | ConvertTo-Json -Compress) } catch { }

    $problems = @(); $fatal = $false
    Say 'Running the vendor installKerberosAuthService.bat -updateConfiguration with the PFX...'
    $run = $null
    try { $run = Invoke-VendorCertImport -Root $Root -PfxPath $PfxPath -Password $Password }
    catch { $problems += ('the vendor script could not be started: ' + $_.Exception.Message); $fatal = $true }
    $out = Join-Path $work "cert-console_$stamp.log"
    if ($run) {
        try { Set-Content -LiteralPath $out -Value ([string]$run.Text) -Encoding utf8 } catch { }
        if ($run.TimedOut) { $problems += 'the vendor script did not finish within 10 minutes and was stopped'; $fatal = $true }
        elseif ($null -eq $run.Code) { $problems += 'the vendor script did not run to its end'; $fatal = $true }
        elseif ($run.Failed) { $problems += "the vendor script reported 'Failed to install the Kerberos Auth Service'"; $fatal = $true }
        elseif ($run.Code -ne 0) { Say ("The vendor script ended with exit code {0}. That code comes from its last step, which re-registers the Windows service that already exists; the result is judged by what the service serves." -f $run.Code) }
        if ($fatal) { @(([string]$run.Text) -split "`r?`n") | Where-Object { $_.Trim() -and $_ -notmatch '__VENDOR_EXIT__|(?i)passw' } | Select-Object -Last 8 | ForEach-Object { Say ('  vendor output: ' + (Protect-Text ([string]$_)).Trim()) 'WARN' } }
    }

    $served = $null
    if (-not $fatal) {
        # what the vendor script changed besides the certificate (it rewrites several settings)
        $propsAfter = Get-PropertyMap (Join-Path $conf 'application.properties')
        $keys = @(@($propsBefore.Keys) + @($propsAfter.Keys) | Sort-Object -Unique | Where-Object { $_ -ne 'eks.keystore.password.encrypted' -and ([string]$propsBefore[$_]) -ne ([string]$propsAfter[$_]) })
        if ($keys.Count) { $problems += ("the vendor script changed other settings of the service: " + ($keys -join ', ')) }
        $printMid = Get-FolderPrint $svcDir
        foreach ($f in 'conf\proxy.json', 'conf\master.key', 'conf\krb5.keytab', 'kerberosauthservice.xml') {
            if ($printBefore.ContainsKey($f) -and $printMid[$f] -ne $printBefore[$f]) { $problems += "the vendor script changed $f" }
        }
        $touched = @(@($printBefore.Keys) + @($printMid.Keys) | Sort-Object -Unique | Where-Object { $printBefore[$_] -ne $printMid[$_] })
        if ($touched.Count) { Say ("Files the vendor script changed, added or removed: " + ($touched -join ', ')) }

        $e = Start-KerberosService
        if ($e) { $problems += "$svcName did not start after the change ($e)" } else { Say "Started $svcName." }
        $served = Wait-ServedCertificate -Port $port -Seconds 180
        $o.Served = $served
        if (-not $served.Ok) { $problems += "the service does not answer on port $port after the change ($($served.Message))" }
        elseif ($served.Thumbprint -ne $pfx.Thumbprint) { $problems += "the service serves a different certificate than the PFX (it serves '$($served.Subject)' issued by '$($served.Issuer)')" }
        elseif ($Plan.HealthBefore -eq 'true' -and $Plan.NamesServer) {
            # the health page needs the service fully up; give it up to three minutes
            $until = (Get-Date).AddSeconds(180); $h = ''
            do { $h = Get-EksHealth -Port $port; if ($h -eq 'true') { break }; Start-Sleep -Seconds 5 } while ((Get-Date) -lt $until)
            if ($h -ne 'true') { $problems += "the service health page returns '$h' instead of 'true'" }
        }
        $acctAfter = [string](Get-CimInstance Win32_Service -Filter "Name='$svcName'" -ErrorAction SilentlyContinue).StartName
        if ($acctBefore -and $acctAfter -ne $acctBefore) { $problems += "the service now runs as '$acctAfter' instead of '$acctBefore' (set it back in Services)" }
    }

    if (-not $problems.Count) {
        Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue
        $o.Ok = $true
        $o.Message = "serving '$($served.Subject)' issued by '$($served.Issuer)', valid to $($served.NotAfter)"
        return $o
    }
    # ---- not right: put the copied configuration back
    Say ('The certificate change did not end well: ' + ($problems -join '; ') + '. Putting the previous configuration back...') 'WARN'
    $back = Restore-KerberosConf -Root $Root -Backup $bk -ServedBefore $Plan.Served
    $o.Restored = [bool]$back.Ok
    if ($back.Ok) { Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue }
    $o.Message = ($problems -join '; ') + '; ' + $back.Note + "; vendor output: $out"
    return $o }
function Invoke-CertificateRepair { param([string]$Here, [string]$LogDir, [bool]$Check, [string]$PfxPath, [securestring]$Password, [bool]$Reapply)
    # Installs nothing. Puts the PFX certificate on the Kerberos Auth service of this server and
    # proves it by reading the certificate the service then serves. Returns the process exit code.
    $result = [ordered]@{ Status='Pending'; Computer=$env:COMPUTERNAME; Before=$null; After=$null; InstallerExit=$null; PatchExit=$null; Message=''; DryRun=$Check }
    $before = Get-ConnectorState; $result.Before = $before; $result.After = $before
    $root = $before.InstallRoot
    Say ("Kerberos certificate on {0}, running as {1}." -f $env:COMPUTERNAME, $before.WhoAmI)
    # (1.7.0) A connector of the earlier generation is refused first, as the keytab repair refuses it
    # (Get-KeytabRepairPlan), before any PFX is read, any wait, or an earlier change is undone: the
    # change stops and starts the Kerberos service by its current-generation name.
    if ($before.Generation -eq 'earlier') {
        $result.Status = $(if ($Check) { 'DryRunFailed' } else { 'Blocked' }); $result.Message = "this connector is of the earlier generation ($($before.ProductName)); this tool repairs the certificate of the current generation only"
        Write-ErrorEntry ("Certificate not changed: " + $result.Message + ". Nothing was changed.") 'certificate'
        Write-Result -Result ([pscustomobject]$result) -LogDir $null
        Write-AuditEntry 'FAILED' 'certificate' $result.Message
        return 1
    }
    Resume-InterruptedCertChange -Here $Here -Root $root -Fix (-not $Check)
    $plan = Test-CertificatePlan -Root $root -PfxPath $PfxPath -Password $Password -Reapply $Reapply -ServiceName (Get-GenerationServiceName -Generation $before.Generation -Key 'KerberosAuthService')
    if ($plan.Served -and $plan.Served.Ok) { Say ("Serving now: '{0}' issued by '{1}', valid to {2}{3}." -f $plan.Served.Subject, $plan.Served.Issuer, $plan.Served.NotAfter, $(if ($plan.Served.Installer) { ' (the installer''s own certificate)' } else { '' })) }
    if ($plan.Pfx -and $plan.Pfx.Ok) { Say ("PFX: '{0}' issued by '{1}', valid to {2}; names: {3}." -f $plan.Pfx.Subject, $plan.Pfx.Issuer, $plan.Pfx.NotAfter.ToString('yyyy-MM-dd'), (@($plan.Pfx.Names) -join ', ')) }
    foreach ($w in $plan.Warnings) { Say ('Note: ' + $w) 'WARN' }
    if ($plan.Problems.Count) {
        $result.Status = $(if ($Check) { 'DryRunFailed' } else { 'Blocked' }); $result.Message = ($plan.Problems -join '; ')
        Write-ErrorEntry ("Certificate not changed: " + $result.Message + ". Nothing was changed.") 'certificate'
        Write-Result -Result ([pscustomobject]$result) -LogDir $null
        Write-AuditEntry 'FAILED' 'certificate' $result.Message
        return 1
    }
    if ($plan.Current -and -not $Reapply) {
        $result.Status = $(if ($Check) { 'DryRunPassed' } else { 'Success' }); $result.Message = 'already serving the PFX certificate; not changed'
        Say 'The service already serves the PFX certificate. Nothing was changed.' 'OK'
        Write-Result -Result ([pscustomobject]$result) -LogDir $null
        Write-AuditEntry 'SUCCESS' 'certificate' $result.Message
        return 0
    }
    if ($Check) {
        $result.Status = 'DryRunPassed'
        Say 'Check only: the PFX opens with that password and a real run would put its certificate on the service. Nothing was changed.' 'OK'
        Write-Result -Result ([pscustomobject]$result) -LogDir $null
        Write-AuditEntry 'SUCCESS' 'certificate' 'check only'
        return 0
    }
    $set = Set-KerberosCertificate -Root $root -PfxPath $PfxPath -Password $Password -Here $Here -Plan $plan
    $result.After = Get-ConnectorState
    if (-not $set.Ok) {
        $result.Status = 'Unhealthy'; $result.Message = $set.Message
        Write-ErrorEntry ("Certificate change failed: " + $set.Message) 'certificate'
        Write-Result -Result ([pscustomobject]$result) -LogDir $null
        Write-AuditEntry 'FAILED' 'certificate' $set.Message
        return 1
    }
    $result.Status = 'Success'; $result.Message = $set.Message
    Say ("Certificate installed: " + $set.Message + ".") 'OK'
    Write-Result -Result ([pscustomobject]$result) -LogDir $null
    Write-AuditEntry 'SUCCESS' 'certificate' $set.Message
    return 0
}
function Protect-InstallerLog { param([string]$Path, [string[]]$Known = @(), [switch]$CountOnly)
    # The vendor installer writes the passwords it was given into its own log, base64-encoded, in
    # the lines that set up its custom actions. This replaces every copy of those values with
    # asterisks and keeps the file's encoding and date. Returns how many were replaced (or found,
    # with -CountOnly); -1 when the file could not be handled, in which case it is left as it was.
    $tmp = $null
    try {
        $bytes = [IO.File]::ReadAllBytes($Path)
        if ($bytes.Length -lt 4) { return 0 }
        if ($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
            $enc = [Text.Encoding]::Unicode
            $txt = $enc.GetString($bytes)
            # only rewrite a file that comes back byte for byte the same
            if (-not [System.Linq.Enumerable]::SequenceEqual([byte[]]$enc.GetBytes($txt), [byte[]]$bytes)) { return -1 }
        } else {
            # one byte = one character, both ways, whatever the file's real code page is
            $enc = [Text.Encoding]::GetEncoding(28591)
            $txt = $enc.GetString($bytes)
        }
        $vals = New-Object System.Collections.Generic.List[string]
        foreach ($m in [regex]::Matches($txt, "Adding AW\w+ property\. Its value is '([^']*)'")) {
            foreach ($f in $m.Groups[1].Value.Split(';')) {
                if ($f -notmatch '^[A-Za-z0-9+/]{6,}={0,2}$' -or ($f.Length % 4)) { continue }
                try { $d = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($f)) } catch { continue }
                # a real value decodes to ordinary text; a name that merely looks encoded does not
                if ($d.Length -ge 4 -and $d -notmatch '[^\x20-\x7E]' -and $d -notmatch '^[A-Za-z]:\\' -and -not $vals.Contains($f)) { $vals.Add($f) }
            }
        }
        # The vendor installer's own logs (AccessConnector_MSI_*, AccessConnector_Uninstall_*) are
        # cleaned of every password given, whatever its length: one of 1 to 3 characters encodes
        # to only 4 characters, too few for the search above to tell it from other text. Any other
        # log, such as this tool's own audit log, only of those of 4 characters or more, as
        # Protect-Text masks them: a shorter one would match ordinary values there (version=1.5.2).
        $vendorLog = ([IO.Path]::GetFileName($Path) -match '^AccessConnector_(MSI|Uninstall)_')
        $plain = New-Object System.Collections.Generic.List[string]
        foreach ($k in $Known) {
            if (-not $k -or ($k.Length -lt 4 -and -not $vendorLog)) { continue }
            # one of only white space by its encoded forms only: as typed, it would match the
            # spaces of ordinary lines
            if ($k.Trim() -and -not $plain.Contains($k)) { $plain.Add($k) }
            foreach ($v in [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($k)), [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($k))) { if (-not $vals.Contains($v)) { $vals.Add($v) } }
        }
        $n = 0
        foreach ($v in @($vals | Sort-Object -Property Length -Descending)) {
            $c = [regex]::Matches($txt, [regex]::Escape($v)).Count
            if ($c) { $n += $c; if (-not $CountOnly) { $txt = $txt.Replace($v, '********') } }
        }
        # the password as typed: only where it stands as a value (after = ; or a quote), so a
        # password that is also an ordinary word does not blank that word throughout the log
        foreach ($v in @($plain | Sort-Object -Property Length -Descending)) {
            $rx = '(?<=[=;''"])' + [regex]::Escape($v) + '(?![A-Za-z0-9])'
            $c = [regex]::Matches($txt, $rx).Count
            if ($c) { $n += $c; if (-not $CountOnly) { $txt = [regex]::Replace($txt, $rx, '********') } }
        }
        if ($n -and -not $CountOnly) {
            $when = (Get-Item -LiteralPath $Path).LastWriteTime
            # write beside the log and swap it in, so a failed write cannot damage the original
            $tmp = $Path + '.cleaning'
            [IO.File]::WriteAllBytes($tmp, $enc.GetBytes($txt))
            try { [IO.File]::Replace($tmp, $Path, [NullString]::Value) }
            catch { [IO.File]::Copy($tmp, $Path, $true); [IO.File]::Delete($tmp) }
            $tmp = $null
            try { (Get-Item -LiteralPath $Path).LastWriteTime = $when } catch { }
        }
        return $n
    } catch {
        if ($tmp) { try { [IO.File]::Delete($tmp) } catch { } }
        return -1
    }
}
function Protect-LogFolder { param([string]$Dir)
    # Cleans every log in the folder. Never stops the run; a file that cannot be handled is named.
    $known = @($script:SecretValues)
    $n = 0
    foreach ($f in @(Get-ChildItem -LiteralPath $Dir -File -Filter '*.log' -ErrorAction SilentlyContinue)) {
        # task-console_* is this script's own output, still being written, and already masked
        if ($f.Name -like 'task-console_*') { continue }
        $c = Protect-InstallerLog -Path $f.FullName -Known $known
        if ($c -gt 0) { $n += $c } elseif ($c -lt 0) { Say "Could not check $($f.Name) for recorded passwords; it was left as it is." 'WARN' }
    }
    if ($n) { Say "Replaced $n recorded password value(s) in the installer log(s) with asterisks." }
}
function Test-ParameterLogging {
    # True when Windows PowerShell is set by policy to write the parameters of the commands this
    # script uses into the event log (module logging). The passwords would be among them.
    $mods = 'Microsoft.PowerShell.Security', 'Microsoft.PowerShell.Management', 'ScheduledTasks'
    foreach ($hive in 'HKLM:', 'HKCU:') {
        $k = "$hive\SOFTWARE\Policies\Microsoft\Windows\PowerShell\ModuleLogging"
        try {
            if ([int](Get-ItemProperty -LiteralPath $k -ErrorAction Stop).EnableModuleLogging -ne 1) { continue }
            foreach ($pattern in @((Get-Item -LiteralPath "$k\ModuleNames" -ErrorAction Stop).Property)) {
                foreach ($m in $mods) { if ($m -like $pattern) { return $true } }
            }
        } catch { }
    }
    return $false }
function Test-CommandLineAuditing {
    # True when Windows is set by policy to write the command line of every new process into the
    # Security event log (event 4688, "Include command line in process creation events"). The
    # vendor installer is given the passwords on its command line, so they would be recorded
    # there, and that log is kept and often forwarded. Only a machine policy sets this.
    $k = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit'
    try { return ([int](Get-ItemProperty -LiteralPath $k -ErrorAction Stop).ProcessCreationIncludeCmdLine_Enabled -eq 1) } catch { return $false } }
function Get-PasswordLogNote { param([string[]]$Logs)
    # The note a result carries where -AllowPasswordsInEventLog let the run go on and $Logs (the
    # event logs, as Get-PasswordLogCheck names them) may keep the passwords.
    return ('-AllowPasswordsInEventLog: the passwords of this run may be kept in the ' + (@($Logs) -join ' and the ') + ' of this server; change them') }
function Test-PowerShellLogListed { param([string[]]$Logs)
    # True when $Logs, this script's own list of the event logs that may keep the passwords (as
    # Get-PasswordLogCheck names them, before anything is masked), holds the PowerShell event log
    # (module logging). Write-Result and Add-TaskPasswordLog say so in PasswordsInPowerShellLog.
    return [bool]@(@($Logs) | Where-Object { [string]$_ -like 'PowerShell event log*' }).Count }
function Get-PasswordLogCheck { param([bool]$ParameterLogging, [bool]$CommandLineAuditing, [bool]$Allow, [bool]$DryRun)
    # What a run does where an event log would keep the passwords (Test-ParameterLogging,
    # Test-CommandLineAuditing). By default it is refused: Refuse is the message, Reason its short
    # form for the result and the audit log. With -AllowPasswordsInEventLog ($Allow) it goes on:
    # Warnings name each policy that is on, Policies name them for the audit log, Logs say where
    # the passwords may be kept and Note says so in the result. A dry run starts no installer, so
    # the process command lines keep no password then. Neither policy on: all empty.
    $why = @(); $warn = @(); $pol = @(); $logs = @(); $note = ''
    if ($ParameterLogging) {
        $why += 'this server writes PowerShell command parameters to its event log (the module logging policy), so the passwords given to this script would be recorded there'
        $warn += '-AllowPasswordsInEventLog: this server writes PowerShell command parameters to its event log (the module logging policy). The run goes on, and the passwords given to this script will be kept in its PowerShell event log. Change them after the run.'
        $pol += 'moduleLogging'; $logs += 'PowerShell event log (module logging)'
    }
    if ($CommandLineAuditing) {
        $why += 'this server writes the command line of every new process to its Security event log (the policy "Include command line in process creation events"), and the vendor installer is given the passwords on its command line, so they would be recorded there'
        if ($DryRun) { $warn += '-AllowPasswordsInEventLog: this server writes the command line of every new process to its Security event log (the policy "Include command line in process creation events"). A dry run starts no installer, so no password is kept there now; a real run with this switch keeps them there (event 4688).' }
        else {
            $warn += '-AllowPasswordsInEventLog: this server writes the command line of every new process to its Security event log (the policy "Include command line in process creation events"). The run goes on, and the passwords given to the vendor installer on its command line will be kept in that log (event 4688). Change them after the run.'
            $logs += 'Security event log (event 4688)'
        }
        $pol += 'processCommandLines'
    }
    if ($why.Count -and -not $Allow) {
        $reason = $why -join '; and '
        $that = 'that policy'; if ($why.Count -gt 1) { $that = 'those policies' }
        return [pscustomobject]@{ Refuse = "Not started: $reason. Nothing was changed. Turn $that off for this server while the upgrade runs, or run again with -AllowPasswordsInEventLog to accept that the passwords are kept there, and change them afterwards."; Reason = $reason; Warnings = @(); Policies = @(); Logs = @(); Note = '' }
    }
    if ($logs.Count) { $note = Get-PasswordLogNote $logs }
    elseif ($pol.Count) { $note = '-AllowPasswordsInEventLog: this server keeps process command lines; a real run keeps the passwords in its Security event log (event 4688)' }
    return [pscustomobject]@{ Refuse = ''; Reason = ''; Warnings = @($warn); Policies = @($pol); Logs = @($logs); Note = $note }
}
function Restore-AfterFailedInstall { param($Before, [string]$KeytabCopy, [datetime]$Since)
    # Install-AccessConnector.ps1 stops the connector services before the installer runs and
    # starts them again only after a successful install. After a failed one, put back what was
    # there before, so the connector is not left offline. Returns notes for the result message.
    $notes = @()
    try {
        $now = Get-ConnectorState
        # The keytab: only when the version did not change, the keytab is now unusable, a copy was
        # taken in this run, and the vendor Kerberos setup has not run since (it would have reset
        # the AD account password, and the old keytab would no longer match it).
        if ($KeytabCopy -and $now.InstalledVersion -eq $Before.InstalledVersion -and $now.KeytabBytes -lt 32) {
            $conf = Join-Path $now.InstallRoot 'Kerberos Auth Service\conf'
            $sl = Get-Item -LiteralPath (Join-Path $conf 'krb5-setup.log') -ErrorAction SilentlyContinue
            if ($sl -and $sl.LastWriteTime -ge $Since) {
                $notes += 'the keytab is empty and was NOT put back, because the Kerberos setup ran during the failed install: use -Mode RepairKeytab'
            } elseif (Test-Path -LiteralPath $conf) {
                try {
                    Copy-Item -LiteralPath (Join-Path $KeytabCopy 'krb5.keytab') -Destination (Join-Path $conf 'krb5.keytab') -Force -ErrorAction Stop
                    $notes += 'the Kerberos keytab copied before the install was put back'
                } catch { $notes += ('the Kerberos keytab could not be put back: ' + $_.Exception.Message) }
            }
        }
        $want = @($Before.Services | Where-Object { $_.Status -eq 'Running' } | ForEach-Object { $_.Name })
        $down = @($now.Services | Where-Object { $_.Name -in $want -and $_.Status -ne 'Running' })
        if ($down.Count) {
            Say ("Starting the service(s) that were running before the install: " + (($down | ForEach-Object { $_.Name }) -join ', '))
            foreach ($s in $down) {
                # started without waiting, so a service stuck in 'starting' cannot hold up the result
                try { (Get-Service -Name $s.Name -ErrorAction Stop).Start() } catch { Say ("Could not start $($s.Name): " + $_.Exception.Message) 'WARN' }
            }
            $until = (Get-Date).AddMinutes(3)
            do {
                Start-Sleep -Seconds 5
                $now = Get-ConnectorState
                $up = @($now.Services | Where-Object { $_.Name -in $want -and $_.Status -eq 'Running' }).Count
            } while ($up -lt $want.Count -and (Get-Date) -lt $until)
            $notes += "$up of the $($want.Count) services that were running before are running again"
        }
    } catch { $notes += ('could not put the services back: ' + $_.Exception.Message) }
    return $notes
}
# ------------------------------------------------- older connectors (1.7.0)
# The job may carry the supported upgrade paths (UpgradePaths, the data of the orchestrator's
# upgrade-paths.psd1), an in-between step toward the group's installer (StepVersion, NextStep,
# StepCount, TargetVersion) and the route switches (ForceUninstallAndReinstall, RemoveJava).
# Install-AccessConnector.ps1 decides again with what it reads on this server; these functions are
# what this script decides and says around it.
function Get-JobInstallerVersion { param($Job, [string]$InstallerPath)
    # The version of the job's installer as text, '' when unknown: InstallerVersion when it is a
    # version, else the last version in the installer's file name, else (with $InstallerPath, the
    # staged file) the version in the file's details, as Install-AccessConnector.ps1 reads it.
    $v = ([string]$Job.InstallerVersion).Trim()
    if ($null -ne (ConvertTo-VersionParts $v)) { return $v }
    $mm = [regex]::Matches([IO.Path]::GetFileNameWithoutExtension([string]$Job.Installer), '\d+\.\d+(\.\d+){0,2}')
    if ($mm.Count) { return $mm[$mm.Count - 1].Value }
    if ($InstallerPath) {
        try {
            $vi = (Get-Item -LiteralPath $InstallerPath -ErrorAction Stop).VersionInfo
            foreach ($c in @($vi.ProductVersion, $vi.FileVersion)) {
                $m = [regex]::Match([string]$c, '\d+(\.\d+){0,3}')
                if (-not $m.Success) { continue }
                $p = @($m.Value.Split('.') | ForEach-Object { [int]$_ })
                while ($p.Count -lt 4) { $p += 0 }
                if ($p[0] -gt 0) { return ($p -join '.') }
            }
        } catch { }
    }
    return ''
}
function Test-RouteBApplies { param($Job, $State, [string]$InstallerVersion)
    # True when this run uninstalls the connector and installs the group's installer fresh: the job
    # has ForceUninstallAndReinstall, a connector is installed, and the installer's version
    # (Get-JobInstallerVersion) is known and higher. Unknown versions: false (the installer script
    # then refuses the run itself).
    if ($Job.ForceUninstallAndReinstall -ne $true) { return $false }
    $i = [string]$State.InstalledVersion
    if ($null -eq (ConvertTo-VersionParts $i) -or $null -eq (ConvertTo-VersionParts $InstallerVersion)) { return $false }
    return ((Compare-VersionText $InstallerVersion $i) -gt 0)
}
function Get-FipsRefusal { param($State, $Job, $PropertiesText)
    # B9: why a connector is not uninstalled and installed fresh for its FIPS setting, or '' when it
    # may be. $PropertiesText: the connector's Support\scripts\install.properties as read, $null
    # when it is missing or could not be read. A fresh install takes FIPS mode from the fleet entry:
    # one that states EnableFips (job FipsStated) is the operator's choice; one that does not must
    # match the server, whose setting must then be readable.
    if ($Job.FipsStated -eq $true) { return '' }
    $file = ([string]$State.InstallRoot).TrimEnd('\') + '\Support\scripts\install.properties'
    $text = [string]$PropertiesText
    if ($null -eq $PropertiesText -or $text -notmatch '(?mi)^[ \t]*FIPS_ENABLED[ \t]*=') {
        return ('the FIPS setting of the installed connector could not be read (' + $file + '), and the fleet entry does not state EnableFips. A fresh install sets FIPS mode from the fleet entry, so state it: EnableFips = $true or $false.')
    }
    $on = [bool]($text -match '(?mi)^[ \t]*FIPS_ENABLED[ \t]*=[ \t]*true')
    if ($on -ne [bool]$Job.EnableFips) {
        $now = 'off'; if ($on) { $now = 'on' }
        return ('the server''s FIPS setting (' + $now + ') differs from the fleet entry, which does not state EnableFips: a fresh install would change it. State it in the fleet entry: EnableFips = $true or $false.')
    }
    return ''
}
function Complete-Refusal { param($Result, $Before, [string]$Code, [string]$Text, [bool]$DryRun, [string]$LogDir)
    # Ends a run this script refuses before Install-AccessConnector.ps1 is called: the job's
    # RemoveJava without ForceUninstallAndReinstall (args), B13 (skipdomaincheck), B9 (fips), an
    # installer script of an earlier release (wrapper). Nothing was touched: Blocked, or in a dry
    # run DryRunFailed with what a real run would do. Returns the exit code.
    if ($DryRun) { $Result.Status = 'DryRunFailed'; $Result.Message = 'A real run would STOP here: ' + $Text }
    else { $Result.Status = 'Blocked'; $Result.Message = $Text }
    $Result.Refusal = $Code; $Result.After = $Before
    Write-ErrorEntry ('Not upgraded: ' + $Text + ' Nothing was changed.') 'gate'
    Write-Result -Result ([pscustomobject]$Result) -LogDir $LogDir
    Write-AuditEntry 'FAILED' 'gate' ($Code + ': ' + $Text)
    return 1
}
function Get-RunAgainText { param([string]$StepVersion, [string]$NextStep)
    # The message of a run that took an in-between step and ended well.
    return ('RUN AGAIN: this connector is on ' + $StepVersion + '. Next step: ' + $NextStep + '. Check it (section "Verify after each upgrade" of your procedure), then run the same command again.')
}
function Get-StepDryRunNote { param([string]$StepVersion, [string]$TargetVersion, $StepCount)
    # What the dry run of an in-between step says a real run would do (it is always step 1).
    return ('A real run would install ' + $StepVersion + ', a step toward ' + $TargetVersion + ' (step 1 of ' + $StepCount + ').')
}
# The parts of a result message as one line, joined with '; ' (empty ones left out). The full stop at
# the end of a part is dropped where another part follows, so that no '.;' is shown (1.7.1). Pure.
function Join-ResultText { param($Parts)
    $p = @(@($Parts) | Where-Object { $_ } | ForEach-Object { [string]$_ })
    for ($i = 0; $i -lt $p.Count - 1; $i++) { $p[$i] = $p[$i] -replace '(?<!\.)\.$', '' }
    return ($p -join '; ')
}

function Get-WrapperOutcome { param($Wrapper, $ExitCode, $Job, [bool]$InstallOk, [string]$RealRunNote, [string]$InstalledBefore)
    # How the run ends, from the object Install-AccessConnector.ps1 leaves ($Wrapper:
    # $global:InstallAccessConnectorResult, $null from one before 1.6.0) and its exit code, read
    # before the exit code is judged. Kind:
    #   refused    it refused the connector (its Refusal): nothing was touched, nothing is put back
    #   dryrun     any other dry run
    #   restart    a real run whose uninstall needs a restart: nothing installed, nothing put back
    #   failed     a real run whose install failed: the caller puts back what it can first, and
    #              its notes go after Message, then Tail
    #   installed  a real run whose install ended well: the checks after the install follow
    # $InstallOk: exit 0, 3010 or 1641, or the installer finished (the caller's check).
    # $RealRunNote: the wrapper's DRY RUN note. $InstalledBefore: the version before this run.
    $o = [pscustomobject]@{ Kind = ''; Status = ''; Message = ''; Tail = ''; Refusal = ''; RestartNeeded = $false }
    $dry = [bool]$Job.DryRun
    $refusal = ''; $action = ''
    if ($null -ne $Wrapper) { $refusal = [string]$Wrapper.Refusal; $action = [string]$Wrapper.Action }
    if ($refusal) {
        $o.Kind = 'refused'; $o.Refusal = $refusal
        if (-not $dry) { $o.Status = 'Blocked'; $o.Message = [string]$Wrapper.RefusalText; return $o }
        $note = $RealRunNote; if (-not $note) { $note = 'A real run would STOP here: ' + [string]$Wrapper.RefusalText }
        $o.Status = 'DryRunFailed'
        if ($Wrapper.PreflightOk -eq $true) { $o.Message = $note } else { $o.Message = "pre-flight exit $ExitCode; " + $note }
        return $o
    }
    if ($dry) {
        $o.Kind = 'dryrun'
        if ($InstallOk) {
            $o.Status = 'DryRunPassed'; $o.Message = $RealRunNote
            if ($action -eq 'step' -and [string]$Job.StepVersion) { $o.Message = Get-StepDryRunNote -StepVersion ([string]$Job.StepVersion) -TargetVersion ([string]$Job.TargetVersion) -StepCount $Job.StepCount }
        } else { $o.Status = 'DryRunFailed'; $o.Message = "pre-flight exit $ExitCode" + $(if ($RealRunNote) { '; ' + $RealRunNote } else { '' }) }
        return $o
    }
    if ($null -ne $Wrapper -and $Wrapper.RestartNeeded -eq $true) {
        $o.Kind = 'restart'; $o.Status = 'RestartNeeded'; $o.Message = [string]$Wrapper.RestartText; $o.RestartNeeded = $true
        return $o
    }
    if ($InstallOk) { $o.Kind = 'installed'; return $o }
    $o.Kind = 'failed'; $o.Status = 'Failed'; $o.Message = "installer exit $ExitCode"
    if ($null -eq $Wrapper) { return $o }
    if ($action -eq 'uninstallreinstall' -and $Wrapper.Uninstalled -ne $true -and $null -ne $Wrapper.UninstallExit) {
        # F8: the uninstall itself failed (a failure before it, the pre-flight say, keeps the text above)
        $o.Message = "the uninstall failed (exit $($Wrapper.UninstallExit))"
        $o.Tail = '; read the log before you run again: ' + [string]$Wrapper.UninstallLog
    } elseif ($Wrapper.Uninstalled -eq $true -and -not (@(0, 3010, 1641) -contains $Wrapper.InstallExit)) {
        # F12: uninstalled, and the install after it failed: the vendor installer's own exit code
        # (InstallExit) is not 0, 3010 or 1641, or it did not run. One that ended well, with a check
        # of the wrapper's after it failing, is not F12: the check after the install takes it as
        # installed where the job's version is registered, else the text above stays.
        $o.Message = "installer exit $ExitCode; the connector was uninstalled and the install failed: no connector is installed. Fix the cause, then run the same command again: it installs fresh. If the installer log shows the configuration file was rejected, generate a new file in the Access console, put it where the fleet entry names it, and run again. This tool cannot generate it."
    } elseif ($Wrapper.UpgradeRemoved -eq $true) {
        # F14: the in-place install removed the connector and failed
        $removed = [string]$Wrapper.RemovedVersion; if (-not $removed) { $removed = $InstalledBefore }
        $o.Message = "installer exit $ExitCode; the upgrade removed $removed and failed: no connector is installed. A rerun is a fresh install from the fleet entry; nothing of the old installation is kept. Read the installer log first."
    }
    return $o
}
function Get-HotfixDecision { param($State, $Job)
    # Whether the hotfix (the job's ApplyJavaPatch: JavaPatchDir named, no -SkipJavaPatch) is run
    # after this install, from the state after it. With the path data (job UpgradePaths): due only
    # on a connector of the current generation whose version a Patch.AppliesTo item covers; never
    # on the earlier generation, whose services the vendor script cannot restart. Without it: due
    # after every install, as before, but never on the earlier generation either (design 6.3 rule
    # 3: the vendor script works on the current generation's folder and service names), and
    # PatchDue false (nothing says it is due). Asked: due and the job applies it; only then the
    # vendor script runs and the health check asks for its flag. Line: what is said about it (''
    # for nothing), at Level; it also goes into the result's Warnings.
    $o = [pscustomobject]@{ Due = ([string]$State.Generation -ne 'earlier'); Asked = $false; PatchDue = $false; Line = ''; Level = 'INFO' }
    $paths = $Job.UpgradePaths
    if ($null -eq $paths) {
        if ($Job.ApplyJavaPatch -and -not $o.Due) { $o.Line = 'Hotfix not applied: this connector is of the earlier generation (' + [string]$State.ProductName + '), and the vendor script works on the current generation''s folder and service names.' }
    } else {
        $applies = @(); if ($null -ne $paths.Patch) { $applies = @(@($paths.Patch.AppliesTo) | Where-Object { $_ } | ForEach-Object { [string]$_ }) }
        $ver = [string]$State.InstalledVersion
        $listed = $false
        foreach ($a in $applies) { if (Test-VersionCovers $a $ver) { $listed = $true } }
        $o.Due = ($listed -and $State.Generation -eq 'current')
        $o.PatchDue = $o.Due
        if ($Job.ApplyJavaPatch -and -not $o.Due) {
            if ($listed -and $State.Generation -eq 'earlier') { $o.Line = 'Hotfix not applied: this connector is of the earlier generation (' + [string]$State.ProductName + '); the vendor script would change its files but could not restart its services.' }
            else {
                $list = 'no version'; if ($applies.Count) { $list = $applies -join ', ' }
                $o.Line = 'Hotfix not applied: the path data lists it for ' + $list + '; this connector is on ' + $ver + '.'
            }
        } elseif ($o.Due -and -not $Job.ApplyJavaPatch) {
            $why = 'the fleet file names no JavaPatchDir'; if ($Job.SkipJavaPatch) { $why = '-SkipJavaPatch was given' }
            $o.Line = 'the path data lists a hotfix for ' + $ver + '; this run will not apply it: ' + $why; $o.Level = 'WARN'
        }
    }
    $o.Asked = ([bool]$Job.ApplyJavaPatch -and $o.Due)
    return $o
}
function Test-CertCapability { param([string]$Root)
    # True when the vendor scripts under $Root\Support take a certificate the way this tool puts one
    # on (Set-KerberosCertificate): the test Test-CertificatePlan makes before a change.
    $bat = Join-Path $Root 'Support\installKerberosAuthService.bat'
    $common = Join-Path $Root 'Support\install-common.bat'
    if (-not (Test-Path -LiteralPath $bat) -or -not (Test-Path -LiteralPath $common)) { return $false }
    try { $t1 = [string](Get-Content -Raw -LiteralPath $bat -ErrorAction Stop); $t2 = [string](Get-Content -Raw -LiteralPath $common -ErrorAction Stop) } catch { return $false }
    return ($t1 -match '-updateConfiguration' -and $t2 -match '-sslCertPass' -and $t2 -match 'ImportCertCmd')
}
function Get-JavaHomeInfo { param([string[]]$Accounts = @())
    # JAVA_HOME as the connector services see it, read only, nothing changed: the machine value,
    # and for each account in $Accounts (the StartName of a connector service; LocalSystem and the
    # NT AUTHORITY and NT SERVICE accounts are left out) its own value, which wins over the
    # machine's and can be read only while its profile is loaded (Readable). Exists:
    # <value>\bin\java.exe is there, the value trimmed of spaces and double quotes first, as the
    # installer script tests it (Value itself is kept as read). A path is printed, never a secret.
    $mv = ''
    try { $mv = [string](Get-ItemProperty -LiteralPath 'Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' -Name JAVA_HOME -ErrorAction Stop).JAVA_HOME } catch { $mv = '' }
    $machine = [pscustomobject]@{ Value = $mv; Exists = ([bool]$mv -and (Test-Path -LiteralPath ($mv.Trim().Trim('"').TrimEnd('\') + '\bin\java.exe'))) }
    $list = @()
    foreach ($a in @($Accounts | Where-Object { $_ -and [string]$_ -notmatch '^(?i)(localsystem|nt authority\\.*|nt service\\.*)$' })) {
        $name = [string]$a
        if ($name.StartsWith('.\')) { $name = $env:COMPUTERNAME + $name.Substring(1) }
        $sid = ''; $readable = $false; $v = ''
        try { $sid = [string](New-Object Security.Principal.NTAccount($name)).Translate([Security.Principal.SecurityIdentifier]).Value } catch { $sid = '' }
        if ($sid) {
            $readable = [bool](Test-Path -LiteralPath ('Registry::HKEY_USERS\' + $sid))
            if ($readable) { try { $v = [string](Get-ItemProperty -LiteralPath ('Registry::HKEY_USERS\' + $sid + '\Environment') -Name JAVA_HOME -ErrorAction Stop).JAVA_HOME } catch { $v = '' } }
        }
        $list += [pscustomobject]@{ Account = [string]$a; Sid = $sid; Readable = $readable; Value = $v; Exists = ([bool]$v -and (Test-Path -LiteralPath ($v.Trim().Trim('"').TrimEnd('\') + '\bin\java.exe'))) }
    }
    return [pscustomobject]@{ Machine = $machine; Accounts = @($list) }
}
function Get-JavaHomeAfterWarnings { param($Info)
    # What is said when a connector service is not running after the install (Get-JavaHomeInfo):
    # each account whose JAVA_HOME points at a folder without bin\java.exe or could not be read,
    # and a machine value without it. Each: Text (a WARN line), Commands (written under it, four
    # spaces in) and Short (its one-line form for the result's Warnings).
    $out = @()
    foreach ($a in @($Info.Accounts)) {
        if (-not $a) { continue }
        $cmds = @(('runas /user:' + $a.Account + ' cmd.exe'), 'reg query HKCU\Environment /v JAVA_HOME', 'reg delete HKCU\Environment /v JAVA_HOME /f', 'then restart the server.')
        if (-not $a.Readable) { $out += [pscustomobject]@{ Text = 'JAVA_HOME of the service account ' + $a.Account + ' could not be read (its profile is not loaded). If a service does not start after this change, check it:'; Commands = $cmds; Short = 'JAVA_HOME of ' + $a.Account + ' could not be read' } }
        elseif ($a.Value -and -not $a.Exists) { $out += [pscustomobject]@{ Text = 'JAVA_HOME of the service account ' + $a.Account + ' is ' + $a.Value + '. No bin\java.exe is there, and a service that runs as this account does not start.'; Commands = $cmds; Short = 'JAVA_HOME of ' + $a.Account + ' is ' + $a.Value + ': check it (see the run log)' } }
    }
    $m = $Info.Machine
    if ($m -and $m.Value -and -not $m.Exists) { $out += [pscustomobject]@{ Text = 'The machine JAVA_HOME is ' + $m.Value + '. No bin\java.exe is there, so the connector services cannot start Java. Check it with:'; Commands = @('reg query "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment" /v JAVA_HOME'); Short = 'JAVA_HOME of the machine is ' + $m.Value + ': check it (see the run log)' } }
    return $out
}
function Protect-MachineText { param([string]$Plain)
    # Machine-scope protection: only code running on this server can read it back.
    Add-Type -AssemblyName System.Security
    $b = [System.Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($Plain), $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
    return [Convert]::ToBase64String($b) }
function Unprotect-MachineText { param([string]$Cipher)
    Add-Type -AssemblyName System.Security
    $b = [System.Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($Cipher), $null, [System.Security.Cryptography.DataProtectionScope]::LocalMachine)
    return [Text.Encoding]::UTF8.GetString($b) }
function Protect-JsonText { param([string]$Json)
    # Protect-Text for the result line: passwords are masked only inside string values, so one
    # that is also part of a key, a number or a word such as true leaves the JSON whole, and not
    # in a Status, which is always one of this script's own words (DryRunPassed). A value
    # whose masked text would no longer be valid JSON, or that still holds a password once its
    # escapes are read (Windows PowerShell writes & as \u0026), is replaced whole. Text with
    # anything outside its strings but numbers, true, false, null and JSON punctuation (a line
    # cut short) is masked as any other text.
    if ([string]::IsNullOrEmpty($Json)) { return $Json }
    $sb = New-Object System.Text.StringBuilder
    $gaps = New-Object System.Text.StringBuilder
    $at = 0; $key = ''
    foreach ($m in [regex]::Matches($Json, '"((?:[^"\\]|\\.)*)"(\s*:)?')) {
        $gap = $Json.Substring($at, $m.Index - $at)
        $null = $sb.Append($gap); $null = $gaps.Append($gap + ' ')
        $at = $m.Index + $m.Length
        if ($m.Groups[2].Success) { $null = $sb.Append($m.Value); $key = $m.Groups[1].Value; continue }
        if ($key -ceq 'Status') { $null = $sb.Append($m.Value); $key = ''; continue }
        $key = ''
        $v = Protect-Text $m.Groups[1].Value
        $ok = ($v -cmatch '^(?:[^"\\]|\\(?:["\\/bfnrt]|u[0-9A-Fa-f]{4}))*\z')
        if ($ok) { try { $d = [regex]::Unescape($v); $ok = ((Protect-Text $d) -ceq $d) } catch { $ok = $false } }
        if (-not $ok) { $v = '********' }
        $null = $sb.Append('"' + $v + '"')
    }
    $null = $sb.Append($Json.Substring($at)); $null = $gaps.Append($Json.Substring($at))
    if (($gaps.ToString() -creplace '\b(true|false|null)\b', '') -cnotmatch '^[\s{}\[\]:,0-9.eE+-]*\z') { return (Protect-Text $Json) }
    return $sb.ToString()
}
function Write-Result { param($Result, [string]$LogDir)
    # A run that -AllowPasswordsInEventLog let go on where an event log keeps the passwords says so
    # in its result: a note in its message, and where (PasswordsInEventLog, for the orchestrator).
    if ($script:PasswordLogNote -and $Result.PSObject.Properties['Message']) {
        $Result.Message = (@([string]$Result.Message, $script:PasswordLogNote) | Where-Object { $_ }) -join '; '
        $Result | Add-Member -NotePropertyName 'PasswordsInEventLog' -NotePropertyValue @($script:PasswordLogs) -Force
        # PasswordsInPowerShellLog (1.6.0), only when it is so: the PowerShell event log is one of
        # them, said apart from its name, which is masked below with the rest of the result, so a
        # password that is part of the name ('Shell', 'event') cannot hide it from the orchestrator,
        # whose advice then names the run-as account's password too.
        if (Test-PowerShellLogListed $script:PasswordLogs) { $Result | Add-Member -NotePropertyName 'PasswordsInPowerShellLog' -NotePropertyValue $true -Force }
    }
    $json = $Result | ConvertTo-Json -Depth 6 -Compress
    $json = Protect-JsonText $json
    if ($LogDir) { try { Set-Content -LiteralPath (Join-Path $LogDir 'result.json') -Value $json -Encoding utf8 } catch { } }
    Write-Host ('RESULT_JSON:' + $json)
}
function Add-TaskPasswordLog { param([string]$Json)
    # The result of the run-as task, as this process relays it. Where -AllowPasswordsInEventLog let
    # this process go on where an event log keeps what it was given (its note is set), the task may
    # not know: a keytab repair checks no policy in the task, though this process was given the
    # run-as password, and module logging set for the signed-in user only does not reach the
    # task's account. So this process's logs are added to the result's PasswordsInEventLog, and
    # the note in its message names them all, once. A result that names them all already, and
    # anything that is not a result with a message, is relayed as it is. PasswordsInPowerShellLog
    # (1.6.0): kept as the task gave it, and set where this process's own logs hold the PowerShell
    # event log (Test-PowerShellLogListed), from its own list: the task's log names are masked.
    if (-not $script:PasswordLogNote) { return $Json }
    try { $r = $Json | ConvertFrom-Json } catch { return $Json }
    if ($null -eq $r -or -not $r.PSObject.Properties['Message']) { return $Json }
    $had = @(); if ($r.PSObject.Properties['PasswordsInEventLog']) { $had = @(@($r.PasswordsInEventLog) | ForEach-Object { [string]$_ } | Where-Object { $_ }) }
    $logs = @($had) + @(@($script:PasswordLogs) | Where-Object { $_ -and ($had -notcontains $_) })
    $psLog = Test-PowerShellLogListed $script:PasswordLogs
    $psSaid = [bool]$r.PSObject.Properties['PasswordsInPowerShellLog']
    $msg = [string]$r.Message
    $at = -1
    if ($msg.StartsWith('-AllowPasswordsInEventLog: ')) { $at = 0 } else { $at = $msg.LastIndexOf('; -AllowPasswordsInEventLog: ') }
    if ($at -ge 0 -and $logs.Count -eq $had.Count) {
        # named already: as it is, unless this process knows of the PowerShell event log and the field is missing
        if ($psSaid -or -not $psLog) { return $Json }
    } else {
        if ($at -ge 0) { $msg = $msg.Substring(0, $at) }
        $note = $script:PasswordLogNote; if ($logs.Count) { $note = Get-PasswordLogNote $logs }
        $r.Message = (@($msg, $note) | Where-Object { $_ }) -join '; '
        $r | Add-Member -NotePropertyName 'PasswordsInEventLog' -NotePropertyValue @($logs) -Force
    }
    if ($psLog) { $r | Add-Member -NotePropertyName 'PasswordsInPowerShellLog' -NotePropertyValue $true -Force }
    return ($r | ConvertTo-Json -Depth 6 -Compress) }
function Get-TaskCommand { param([string]$ScriptPath, [string]$JobFile, [string]$SecretsFile, [string]$Extra, [switch]$AllowPasswordsInEventLog, [switch]$SkipDomainCheck, [string]$AuditLog, [string]$ErrorLog)
    # The command a one-time task runs (the run-as task, -Schedule): this script again under
    # Windows PowerShell, -NonInteractive (anything that would ask a question fails at once instead
    # of waiting where nobody can answer), the job and secrets files when given, $Extra (such as
    # ' -RepairKeytab'), and the switches of this run that the task needs. Every path must be a
    # full path: a task starts in System32.
    $c = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $ScriptPath + '"'
    if ($JobFile) { $c += ' -JobFile "' + $JobFile + '"' }
    if ($SecretsFile) { $c += ' -SecretsFile "' + $SecretsFile + '"' }
    if ($Extra) { $c += $Extra }
    if ($AllowPasswordsInEventLog) { $c += ' -AllowPasswordsInEventLog' }
    if ($SkipDomainCheck) { $c += ' -SkipDomainCheck' }
    if ($AuditLog) { $c += ' -AuditLog "' + $AuditLog + '"' }
    if ($ErrorLog) { $c += ' -ErrorLog "' + $ErrorLog + '"' }
    return $c
}
function Get-SelfDeletingTaskArgument { param([string]$Inner, [string]$ConsoleLog, [string]$TaskName)
    # The cmd.exe argument of a one-time task: run $Inner with no standard input and its output in
    # $ConsoleLog, then delete the task by name, and with it the Windows password Task Scheduler
    # keeps for it, however the run ended. The run-as task and -Schedule both use this.
    return ('/s /c "' + $Inner + ' < NUL > "' + $ConsoleLog + '" 2>&1 & schtasks.exe /Delete /TN "' + $TaskName + '" /F >NUL 2>&1"')
}
function Get-ScheduleProblem { param([datetime]$When, [string]$Text, [string]$TaskName)
    # Why -Schedule must not register its task now, or '' when it may. A time that has passed: a
    # one-time task whose start time is past never runs. A task of that name that is running: an
    # earlier scheduled run, which deletes the task by name when it ends, and so would delete the
    # new registration too, leaving its secrets.dat behind.
    $now = Get-Date
    if ($When -le $now) { return ("the time given, $Text, has already passed on this server's clock (now " + $now.ToString('yyyy-MM-dd HH:mm') + ')') }
    $old = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($old -and [string]$old.State -eq 'Running') { return "a task named $TaskName is running on this server now (an earlier scheduled run is still working); schedule again when it has ended" }
    return ''
}
function Get-ScheduleAccountProblem { param([string]$Account, [bool]$NeedsDomain, [string]$Computer)
    # Why -Schedule must not register its task under $Account, or '' when it may. Task Scheduler
    # needs an account with a password, so not a built-in service account. A job with the Kerberos
    # Auth service needs a domain account, because its keytab step queries and changes Active
    # Directory: an account with no domain part, '.\user', '<this computer>\user' and the
    # built-in domains are local, and refused.
    $a = ([string]$Account).Trim()
    if (-not $a) { return 'no account was given for the scheduled job' }
    if ($a -match '(?i)^((nt authority|builtin)\\)?(system|localsystem|local service|localservice|network service|networkservice)$') { return "$a is a built-in service account, which has no password for Task Scheduler to keep; give an administrator account of this server and its password" }
    if (-not $NeedsDomain) { return '' }
    $i = $a.IndexOf('\')
    $dom = ''
    if ($i -gt 0) { $dom = $a.Substring(0, $i) }
    if ($i -lt 1 -or $dom -eq '.' -or $dom -ieq [string]$Computer -or $dom -match '(?i)^(nt authority|builtin)$') {
        return "$a is not a domain account. This job includes the Kerberos Auth service, whose keytab step queries and changes Active Directory, so it must run as a domain admin: give the account as DOMAIN\user"
    }
    return ''
}

# ====================================================================== main
Initialize-UiStyle
Show-LaunchNotice
if ($Help) { Show-Help; return }

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
$logDir = Join-Path $here 'Logs'
if (-not (Test-Path -LiteralPath $logDir)) { $null = New-Item -ItemType Directory -Path $logDir -Force }
if (-not $AuditLog) { $AuditLog = $logDir + '\' }
if (-not $ErrorLog) { $ErrorLog = $logDir + '\' }
$script:AuditPath = Resolve-LogPath -Value $AuditLog -DefaultName 'connector-upgrade-audit.log'
$script:ErrorPath = Resolve-LogPath -Value $ErrorLog -DefaultName 'connector-upgrade-errors.log'
# The log switches given, as full paths, for a task that runs this script again (Get-TaskCommand).
# Without them, the task would write to the Logs folder beside this script.
$script:TaskAuditLog = ''; $script:TaskErrorLog = ''
try {
    if ($PSBoundParameters.ContainsKey('AuditLog') -and $script:AuditPath) { $script:TaskAuditLog = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($script:AuditPath) }
    if ($PSBoundParameters.ContainsKey('ErrorLog') -and $script:ErrorPath) { $script:TaskErrorLog = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($script:ErrorPath) }
} catch { }

# switch conflicts
$modes = @($SecretsFromStdin.IsPresent, $Prompt.IsPresent, [bool]$SecretsFile, [bool]$ConfigFilePassword) | Where-Object { $_ }
if ($VerifyOnly) {
    foreach ($n in 'SecretsFromStdin','Prompt','SecretsFile','Schedule','JobFile','AllowPasswordsInEventLog') { if ($PSBoundParameters.ContainsKey($n)) { Say "[ignored] -$n has no effect with -VerifyOnly." 'WARN' } }
    # the repairs, the run-as task and the passwords: -VerifyOnly wins over them all
    foreach ($n in 'RepairKeytab','RepairCertificate','CertFile','Reapply','CheckOnly','SkipDomainCheck','RunAsTask','RunAsUser','RunAsPassword','ConfigFilePassword','SslCertPassword','ServiceAccountPassword','ProxyPassword') { if ($PSBoundParameters.ContainsKey($n)) { Say "[ignored] -$n has no effect with -VerifyOnly." 'WARN' } }
} elseif ($RepairCertificate) {
    # only the PFX password is needed, and the work runs in this sign-in (no Active Directory access is needed)
    foreach ($n in 'SecretsFile','Schedule','JobFile','RunAsTask','RunAsUser','RunAsPassword','SkipDomainCheck','ConfigFilePassword','ServiceAccountPassword','ProxyPassword') { if ($PSBoundParameters.ContainsKey($n)) { Say "[ignored] -$n has no effect with -RepairCertificate." 'WARN' } }
    $why = ''
    if ($RepairKeytab) { $why = 'Use -RepairCertificate or -RepairKeytab, not both.' }
    elseif (-not $CertFile) { $why = '-RepairCertificate needs -CertFile <name of the PFX in this folder>.' }
    elseif (-not ($SecretsFromStdin -or $Prompt -or $SslCertPassword)) { $why = 'No source for the PFX password. Use -Prompt when running by hand (see -Help).' }
    if ($why) { Write-ErrorEntry $why 'args'; Write-AuditEntry 'FAILED' 'args' $why; exit 1 }
} elseif ($RepairKeytab) {
    # no install secrets are needed; standard input is read only for the run-as account
    foreach ($n in 'Prompt','SecretsFile','Schedule','JobFile','CertFile','Reapply','SkipDomainCheck','ConfigFilePassword','SslCertPassword','ServiceAccountPassword','ProxyPassword') { if ($PSBoundParameters.ContainsKey($n)) { Say "[ignored] -$n has no effect with -RepairKeytab." 'WARN' } }
    if ($PSBoundParameters.ContainsKey('RunAsPassword') -and -not $RunAsUser -and -not $RunAsTask) { Say '[ignored] -RunAsPassword: give -RunAsUser with it.' 'WARN' }
    if ($RunAsTask -and -not $SecretsFromStdin) { $why = '-RunAsTask reads the account from standard input and needs -SecretsFromStdin; by hand, use -RunAsUser.'; Write-ErrorEntry $why 'args'; Write-AuditEntry 'FAILED' 'args' $why; exit 1 }
} else {
    if ($CheckOnly) { Say '[ignored] -CheckOnly applies only to -RepairKeytab and -RepairCertificate. A dry run of an upgrade is set in the job file.' 'WARN' }
    foreach ($n in 'CertFile','Reapply') { if ($PSBoundParameters.ContainsKey($n)) { Say "[ignored] -$n applies only to -RepairCertificate." 'WARN' } }
    if ($PSBoundParameters.ContainsKey('RunAsPassword') -and -not $RunAsUser -and -not $RunAsTask) { Say '[ignored] -RunAsPassword: give -RunAsUser with it.' 'WARN' }
    $why = ''
    if ($modes.Count -gt 1) { $why = 'Use only one of -SecretsFromStdin, -Prompt, -SecretsFile or the password parameters.' }
    elseif ($modes.Count -eq 0) { $why = 'No secret source given. Use -Prompt when running by hand (see -Help).' }
    elseif ($Schedule -and -not $Prompt) { $why = '-Schedule needs -Prompt (the passwords are collected now and stored for the task).' }
    elseif ($Schedule -and $RunAsTask) { $why = '-Schedule cannot be used with -RunAsTask: -RunAsTask starts the work now. To schedule the job under another account, use -Prompt -Schedule, and give the account at its prompt or with -RunAsUser.' }
    elseif ($RunAsTask -and -not $SecretsFromStdin) { $why = '-RunAsTask reads the account from standard input and needs -SecretsFromStdin; by hand, use -RunAsUser.' }
    if ($why) { Write-ErrorEntry $why 'args'; Write-AuditEntry 'FAILED' 'args' $why; exit 1 }
}

$isAdmin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if ($VerifyOnly) {
    $st = Get-ConnectorState
    Resume-InterruptedCertChange -Here $here -Root $st.InstallRoot -Fix $false
    Say ("Version {0}; services: {1}; java with flag {2}/{3}; keytab bytes {4}" -f $st.InstalledVersion, (($st.Services | ForEach-Object { $_.Key + '=' + $_.Status }) -join ', '), $st.JavaWithFlag, $st.JavaCount, $st.KeytabBytes)
    # no result.json here: it would replace the record of the last upgrade
    Write-Result -Result ([pscustomobject]@{ Status='Verified'; State=$st }) -LogDir $null
    Write-AuditEntry 'SUCCESS' 'verify' ("version=" + $st.InstalledVersion)
    exit 0
}

if (-not $isAdmin) { Write-ErrorEntry 'This must run elevated (Run as Administrator).' 'precheck'; Write-AuditEntry 'FAILED' 'precheck'; exit 1 }
# Installer logs left by an earlier run may still hold recorded passwords. Clean them first.
Protect-LogFolder $logDir
if ($RepairKeytab -or $RepairCertificate) {
    # a keytab or certificate repair installs nothing, so it has no job file
    $job = [pscustomobject]@{ Services = @('KerberosAuthService'); DryRun = [bool]$CheckOnly; Pfx = $null; ServiceAccount = $null }
    if ($RepairCertificate) { $job.Pfx = Split-Path ([string]$CertFile) -Leaf }
} else {
    if (-not $JobFile) { $JobFile = Join-Path $here 'job.json' }
    # A refusal here deletes the secrets file of a scheduled job, as the event-log refusal below does.
    if (-not (Test-Path -LiteralPath $JobFile)) { Write-ErrorEntry "Job file not found: $JobFile" 'precheck'; Write-AuditEntry 'FAILED' 'precheck'; if ($SecretsFile) { Remove-Item -LiteralPath $SecretsFile -Force -ErrorAction SilentlyContinue }; exit 1 }
    # a full path, for a task that runs this script again: a task starts in System32
    $JobFile = (Resolve-Path -LiteralPath $JobFile).ProviderPath
    # A job.json that cannot be read, or that names no installer, configuration file or services
    # (edited by hand, cut short), is refused here: before, the run went on without the domain and
    # FIPS checks that read it and failed late in Install-AccessConnector.ps1, or asked for its values.
    $job = $null
    try { $job = Get-Content -Raw -LiteralPath $JobFile -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop } catch { $job = $null }
    if (-not $job -or -not $job.Installer -or -not $job.ConfigFile -or -not @(@($job.Services) | Where-Object { $_ }).Count) {
        Write-ErrorEntry "Job file $JobFile could not be read, or names no Installer, ConfigFile or Services. Stage the connector again (-Mode Stage). Nothing was changed." 'precheck'
        Write-AuditEntry 'FAILED' 'precheck' 'job file unreadable or incomplete'
        if ($SecretsFile) { Remove-Item -LiteralPath $SecretsFile -Force -ErrorAction SilentlyContinue }
        exit 1
    }
}
$needSvc = [bool](@($job.Services) | Where-Object { $_ -in 'KerberosAuthService','VirtualAppService' })
$needProxy = [bool]($job.ProxyHost -and $job.ProxyUser)
if ($job.InstallDir) { $script:JobInstallDir = [string]$job.InstallDir }

# ---- keytab repair through the run-as task (-RunAsTask, -RunAsUser): the keytab is checked here
# first, as this sign-in (1.6.0; before, every connector got the task). The one-time task under
# the domain admin account is registered only where the keytab is empty or missing. A keytab that
# holds keys is left as it is and no task is started, so the domain admin account is not used on
# this server; a server a repair cannot run on (Get-KeytabRepairPlan: no Kerberos Auth service,
# the vendor script, ktpass or the ActiveDirectory module missing) is refused here, as the task
# would refuse it. A dry run (-CheckOnly) does the same: it tests the account only where a real
# run would use it. All before the event-log check and before standard input is read, so on such
# a server the account's password is not even read. In the task, Invoke-KeytabRepair checks it all
# again, with the domain checks that this sign-in cannot make.
if ($RepairKeytab -and ($RunAsTask -or $RunAsUser)) {
    $kp = Get-KeytabRepairPlan
    $kst = $kp.State
    $ktSize = $(if ($kst.KeytabBytes -lt 0) { 'missing' } else { "$($kst.KeytabBytes) bytes" })
    if (-not $kp.Needed) {
        $kres = [ordered]@{ Status='Pending'; Computer=$env:COMPUTERNAME; Before=$kst; After=$kst; InstallerExit=$null; PatchExit=$null; Message=''; DryRun=[bool]$CheckOnly }
        Say ("Keytab check on {0}, running as {1}, before any task is started: the keytab is {2}." -f $env:COMPUTERNAME, $kst.WhoAmI, $ktSize)
        if (@($kp.Problems).Count) {
            $kres.Status = $(if ($CheckOnly) { 'DryRunFailed' } else { 'Blocked' }); $kres.Message = (@($kp.Problems) -join '; ')
            Write-ErrorEntry ($(if ($CheckOnly) { 'Keytab check: a real run would not repair this server: ' } else { 'Keytab repair not started: ' }) + $kres.Message + ". Nothing was changed.") 'keytab'
            Write-Result -Result ([pscustomobject]$kres) -LogDir $null
            Write-AuditEntry 'FAILED' 'keytab' $kres.Message
            exit 1
        }
        if ($CheckOnly) {
            $kres.Status = 'DryRunPassed'
            Say ("Check only: the keytab already holds keys ({0} bytes), so a real run leaves this server alone and starts no task here. Nothing was changed." -f $kst.KeytabBytes) 'OK'
            Write-Result -Result ([pscustomobject]$kres) -LogDir $null
            Write-AuditEntry 'SUCCESS' 'keytab' ("check only: keytab holds keys ($($kst.KeytabBytes) bytes); no task started")
        } else {
            $kres.Status = 'Success'; $kres.Message = "keytab already usable ($($kst.KeytabBytes) bytes); not changed, no task started"
            Say ("The keytab on this server already holds keys ({0} bytes), so it is left as it is: no task was started and the domain admin account was not used here. Nothing was changed." -f $kst.KeytabBytes) 'OK'
            Write-Result -Result ([pscustomobject]$kres) -LogDir $null
            Write-AuditEntry 'SUCCESS' 'keytab' $kres.Message
        }
        exit 0
    }
    # (the event-log check and the staging folder lock, before the task, can still refuse it)
    if ($CheckOnly) { Say ("Keytab check on {0}: the keytab is {1}, so the check goes on in a one-time task under the domain admin account, which it tests, unless a check before that task refuses it." -f $env:COMPUTERNAME, $ktSize) }
    else { Say ("Keytab check on {0}: the keytab is {1}, so the repair goes on, in a one-time task under the domain admin account, unless a check before that task refuses it." -f $env:COMPUTERNAME, $ktSize) }
}

# ---- a server that records command parameters, or the command lines of new processes, would
# keep the passwords. Refused (Get-PasswordLogCheck), unless -AllowPasswordsInEventLog, here or in
# the job, accepts that. Only an install gives them to the vendor installer on its command line
# (a certificate repair types the PFX password to a command prompt; a keytab repair takes none).
$takesSecrets = (-not $RepairKeytab) -or $RunAsTask -or $RunAsUser
$pwLog = Get-PasswordLogCheck -ParameterLogging ($takesSecrets -and (Test-ParameterLogging)) -CommandLineAuditing ((-not ($RepairKeytab -or $RepairCertificate)) -and (Test-CommandLineAuditing)) -Allow ([bool]$AllowPasswordsInEventLog -or [bool]$job.AllowPasswordsInEventLog) -DryRun ([bool]$job.DryRun)
if ($pwLog.Refuse) {
    if ($SecretsFile) { Remove-Item -LiteralPath $SecretsFile -Force -ErrorAction SilentlyContinue }
    Write-ErrorEntry $pwLog.Refuse 'precheck'
    Write-Result -Result ([pscustomobject]@{ Status=$(if ($job.DryRun) { 'DryRunFailed' } else { 'Blocked' }); Computer=$env:COMPUTERNAME; Before=$null; After=$null; InstallerExit=$null; PatchExit=$null; Message=$pwLog.Reason }) -LogDir $null
    Write-AuditEntry 'FAILED' 'precheck' $pwLog.Reason
    exit 1
}
foreach ($w in $pwLog.Warnings) { Say $w 'WARN' }
$script:PasswordLogPolicies = @($pwLog.Policies); $script:PasswordLogs = @($pwLog.Logs); $script:PasswordLogNote = $pwLog.Note

# ---- collect secrets
try {
    if ($SecretsFromStdin) {
        $vals = @()
        for ($i = 0; $i -lt 4; $i++) { $l = [Console]::In.ReadLine(); if ($null -eq $l) { $l = '' }
            $vals += [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($l.Trim())) }
        if ($vals[0]) { $ConfigFilePassword     = ConvertTo-SecureString $vals[0] -AsPlainText -Force }
        if ($vals[1]) { $SslCertPassword        = ConvertTo-SecureString $vals[1] -AsPlainText -Force }
        if ($vals[2]) { $ServiceAccountPassword = ConvertTo-SecureString $vals[2] -AsPlainText -Force }
        if ($vals[3]) { $ProxyPassword          = ConvertTo-SecureString $vals[3] -AsPlainText -Force }
        $vals = $null
        if ($RunAsTask) {
            # two more lines: the account for the task and its password
            $ru = [Console]::In.ReadLine(); $rp = [Console]::In.ReadLine()
            if ($ru) { $RunAsUser = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($ru.Trim())) }
            if ($rp) { $rpPlain = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($rp.Trim()))
                if ($rpPlain) { $RunAsPassword = ConvertTo-SecureString $rpPlain -AsPlainText -Force }; $rpPlain = $null }
        }
    } elseif ($Prompt -and $RepairCertificate) {
        $SslCertPassword = Read-UiSecret 'Kerberos SSL PFX password'
    } elseif ($Prompt -and -not $RepairKeytab) {
        $ConfigFilePassword = Read-UiSecret 'Configuration file (es-config) password'
        if ($job.Pfx) { $SslCertPassword = Read-UiSecret 'Kerberos SSL PFX password' }
        if ($needSvc -and $job.ServiceAccount) { $ServiceAccountPassword = Read-UiSecret ("Service account password for " + $job.ServiceAccount) }
        if ($needProxy) { $ProxyPassword = Read-UiSecret ("Proxy password for " + $job.ProxyUser) }
    } elseif ($SecretsFile -and -not $RepairKeytab -and -not $RepairCertificate) {
        $sf = Get-Content -Raw -LiteralPath $SecretsFile | ConvertFrom-Json
        Remove-Item -LiteralPath $SecretsFile -Force -ErrorAction SilentlyContinue
        if ($sf.Scope -eq 'Machine') {
            # written on this server by -RunAsUser or -Schedule for a task, which may run under
            # another account than the one that wrote it
            if ($sf.Cfg) { $ConfigFilePassword     = ConvertTo-SecureString (Unprotect-MachineText $sf.Cfg) -AsPlainText -Force }
            if ($sf.Pfx) { $SslCertPassword        = ConvertTo-SecureString (Unprotect-MachineText $sf.Pfx) -AsPlainText -Force }
            if ($sf.Svc) { $ServiceAccountPassword = ConvertTo-SecureString (Unprotect-MachineText $sf.Svc) -AsPlainText -Force }
            if ($sf.Proxy) { $ProxyPassword        = ConvertTo-SecureString (Unprotect-MachineText $sf.Proxy) -AsPlainText -Force }
        } else {
            # user scope: a secrets.dat written by -Schedule before 1.5.2
            if ($sf.Cfg) { $ConfigFilePassword     = ConvertTo-SecureString $sf.Cfg }
            if ($sf.Pfx) { $SslCertPassword        = ConvertTo-SecureString $sf.Pfx }
            if ($sf.Svc) { $ServiceAccountPassword = ConvertTo-SecureString $sf.Svc }
            if ($sf.Proxy) { $ProxyPassword        = ConvertTo-SecureString $sf.Proxy }
        }
    }
} catch { Write-ErrorEntry ("Could not read the secrets: " + $_.Exception.Message) 'secrets' -Record $_; Write-AuditEntry 'FAILED' 'secrets'; if ($SecretsFile) { Remove-Item -LiteralPath $SecretsFile -Force -ErrorAction SilentlyContinue }; exit 1 }
foreach ($s in @($ConfigFilePassword, $SslCertPassword, $ServiceAccountPassword, $ProxyPassword)) { if ($s) { Register-Secret (ConvertTo-PlainText $s) } }
# Clean again now that the passwords are known: an installer log left by a run that was cut short
# may hold one of 1 to 3 characters, which only its value finds, and a repair ends before the
# cleaning after the install.
Protect-LogFolder $logDir
if ($RepairCertificate) {
    if (-not $SslCertPassword -or $SslCertPassword.Length -eq 0) { Write-ErrorEntry 'Empty PFX password. Nothing was changed.' 'secrets'; Write-AuditEntry 'FAILED' 'secrets'; exit 1 }
} elseif (-not $RepairKeytab) {
    # An empty password must stop here: the installer would run with it after the services are stopped.
    $emptyOnes = @()
    if (-not $ConfigFilePassword -or $ConfigFilePassword.Length -eq 0) { $emptyOnes += 'configuration file' }
    if ($job.Pfx -and (-not $SslCertPassword -or $SslCertPassword.Length -eq 0)) { $emptyOnes += 'Kerberos PFX' }
    if ($needSvc -and $job.ServiceAccount -and (-not $ServiceAccountPassword -or $ServiceAccountPassword.Length -eq 0)) { $emptyOnes += 'service account' }
    if ($needProxy -and (-not $ProxyPassword -or $ProxyPassword.Length -eq 0)) { $emptyOnes += 'proxy' }
    if ($emptyOnes.Count) { Write-ErrorEntry ('Empty password: ' + ($emptyOnes -join ', ') + '. Nothing was changed.') 'secrets'; Write-AuditEntry 'FAILED' 'secrets'; exit 1 }
    # A double quote would end the installer's /v"..." argument early, after the services are
    # stopped. The main script refuses one when it is typed there; this catches one typed here
    # (-Prompt, and -Prompt -Schedule before the job is booked).
    $quotedOnes = @()
    if (Test-SecretHasQuote $ConfigFilePassword) { $quotedOnes += 'configuration file' }
    if ($job.Pfx -and (Test-SecretHasQuote $SslCertPassword)) { $quotedOnes += 'Kerberos PFX' }
    if ($needSvc -and $job.ServiceAccount -and (Test-SecretHasQuote $ServiceAccountPassword)) { $quotedOnes += 'service account' }
    if ($needProxy -and (Test-SecretHasQuote $ProxyPassword)) { $quotedOnes += 'proxy' }
    if ($quotedOnes.Count) { Write-ErrorEntry ('Password with a double quote, which the installer''s command line cannot carry: ' + ($quotedOnes -join ', ') + '. Nothing was changed.') 'secrets'; Write-AuditEntry 'FAILED' 'secrets'; exit 1 }
}

# ---- run as a one-time scheduled task under another account
# A remote sign-in (ssh key, WinRM) cannot query Active Directory, so the vendor Kerberos setup
# cannot rebuild the keytab from it. A scheduled task with a stored password is a full sign-in.
# This process starts the task, shows its output as it is written, and returns its result.
# With -Schedule (an upgrade, not a repair), -RunAsUser names the account of the scheduled job
# instead, below.
$scheduleRun = [bool]$Schedule -and -not ($RepairKeytab -or $RepairCertificate)
if (($RunAsTask -or $RunAsUser) -and -not $RepairCertificate -and -not $scheduleRun) {
    $taskName = 'AccessConnectorUpgrade-RunAs'
    $sfPath = Join-Path $here ('secrets-runas_' + [guid]::NewGuid().ToString('N') + '.dat')
    $conLog = Join-Path $logDir ("task-console_{0}.log" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
    # built-in service accounts: allowed for a dry run or a check only (test aid)
    $asSystem = ([string]$RunAsUser -match '(?i)^(nt authority\\)?(system|localsystem|local service|network service)$')
    $runPlain = $null; $madeSecrets = $false; $madeTask = $false
    $startError = $null
    # Set only while Register-ScheduledTask is given the account and its password, the one step
    # here that hands them to Windows, which checks them (1.6.0): a failure there is what
    # TaskNotStarted (true) says, and what the orchestrator stops on, in a dry run too, so that the
    # password is not tried on each connector. Any other failure here (no account or password given,
    # an earlier run's task still running on this server, the old task not removed, the staging
    # folder not locked, the secrets file not written) tried no account, and Start-ScheduledTask
    # comes after Windows accepted it: no wrong password causes either, so each is this server's own
    # (TaskNotStarted false), which a dry run goes on after. A real run stops on both, as before.
    $accountTried = $false
    try {
        if (-not $RunAsUser) { throw 'no account was given for the task' }
        if ($asSystem -and -not ($job.DryRun -or ($RepairKeytab -and $CheckOnly))) { throw 'a built-in service account is allowed for a dry run only' }
        if ($asSystem) { $RunAsUser = 'SYSTEM' }
        else {
            $runPlain = ConvertTo-PlainText $RunAsPassword
            if (-not $runPlain) { throw "no password was given for $RunAsUser" }
            Register-Secret $runPlain
        }
        $old = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
        if ($old -and [string]$old.State -eq 'Running') { throw "a task named $taskName is already running on this server (an earlier run is still working); nothing was started" }
        if ($old) { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction Stop }
        # The scripts in this folder are about to run under a privileged account, so make sure
        # only Administrators and SYSTEM can change or read anything in it: checked and locked
        # again (Protect-StageFolder, as when the folder was staged), and refused when another
        # account owns anything in it, or any account but those two has an entry of its own there.
        # Done only for the tool's own staging folder, never for an arbitrary folder someone copied the script to.
        if ((Split-Path -Leaf $here) -eq 'AccessConnectorUpdate') {
            $lockWhy = Protect-StageFolder -Path $here -RunAs $RunAsUser
            if ($lockWhy -ne 'ok') { throw "could not lock $here to Administrators and SYSTEM: $lockWhy" }
        } else { Say "This folder is not named AccessConnectorUpdate, so its permissions are left as they are. Make sure only administrators can write to $here." 'WARN' }
        # -NonInteractive and an empty standard input: anything that tries to ask a question fails
        # at once instead of waiting where nobody can answer.
        if ($RepairKeytab) {
            $inner = Get-TaskCommand -ScriptPath $MyInvocation.MyCommand.Path -Extra $(if ($CheckOnly) { ' -RepairKeytab -CheckOnly' } else { ' -RepairKeytab' }) -AuditLog $script:TaskAuditLog -ErrorLog $script:TaskErrorLog
        } else {
            # Secrets for the task: machine-scope protected, readable by Administrators and SYSTEM
            # only, and deleted by the task as soon as it has read them.
            Set-Content -LiteralPath $sfPath -Value '' -Encoding ascii -ErrorAction Stop
            $madeSecrets = $true
            $null = & icacls.exe $sfPath /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' /Q 2>&1
            if ($LASTEXITCODE -ne 0) { throw "could not restrict access to the secrets file (icacls exit $LASTEXITCODE)" }
            $o = @{ Scope = 'Machine'; Cfg = (Protect-MachineText (ConvertTo-PlainText $ConfigFilePassword)) }
            if ($SslCertPassword)        { $o.Pfx = Protect-MachineText (ConvertTo-PlainText $SslCertPassword) }
            if ($ServiceAccountPassword) { $o.Svc = Protect-MachineText (ConvertTo-PlainText $ServiceAccountPassword) }
            if ($ProxyPassword)          { $o.Proxy = Protect-MachineText (ConvertTo-PlainText $ProxyPassword) }
            Set-Content -LiteralPath $sfPath -Value ($o | ConvertTo-Json) -Encoding ascii -ErrorAction Stop
            $inner = Get-TaskCommand -ScriptPath $MyInvocation.MyCommand.Path -JobFile $JobFile -SecretsFile $sfPath -AllowPasswordsInEventLog:$AllowPasswordsInEventLog -SkipDomainCheck:$SkipDomainCheck -AuditLog $script:TaskAuditLog -ErrorLog $script:TaskErrorLog
        }
        # The task removes itself, and with it the stored password, as soon as the work ends. That
        # way cleanup does not depend on this process surviving a dropped connection or Ctrl+C.
        $action = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument (Get-SelfDeletingTaskArgument -Inner $inner -ConsoleLog $conLog -TaskName $taskName)
        if ($asSystem) {
            $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
            Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Force -ErrorAction Stop | Out-Null
        } else {
            $accountTried = $true
            Register-ScheduledTask -TaskName $taskName -Action $action -User $RunAsUser -Password $runPlain -RunLevel Highest -Force -ErrorAction Stop | Out-Null
            $accountTried = $false
        }
        $madeTask = $true
        $runPlain = $null
        Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
    } catch { $startError = $_ }
    if ($startError) {
        $runPlain = $null
        # remove only what this run created
        if ($madeSecrets) { Remove-Item -LiteralPath $sfPath -Force -ErrorAction SilentlyContinue }
        if ($madeTask) { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue }
        # the error masked before its white space is folded
        $startWhy = ((Protect-Text ([string]$startError.Exception.Message)) -replace '\s+', ' ').Trim()
        $msg = Protect-Text ("Could not start the task as $RunAsUser" + ': ' + $startWhy)
        Write-ErrorEntry $msg 'runas' -Record $startError
        # TaskNotStarted, apart from the message, is what the orchestrator stops on (1.6.0): the
        # message is masked, so a password that is one of its words ('task', 'start') would hide it.
        # True only where Windows was given the account and refused the task ($accountTried, above);
        # false, not left out, for any other failure: the field itself, true or false, tells the
        # orchestrator that the task was not started, which stops a real run as before (with
        # -Parallel the connectors not yet started are left alone), while it judges a result
        # without the field (a helper before 1.6.0) by its message, which starts the same way.
        Write-Result -Result ([pscustomobject]@{ Status='Error'; Computer=$env:COMPUTERNAME; Before=$null; After=$null; InstallerExit=$null; PatchExit=$null; Message=$msg; TaskNotStarted=[bool]$accountTried }) -LogDir $null
        Write-AuditEntry 'FAILED' 'runas' $msg
        exit 1
    }

    # The line the orchestrator waits for (Wait-RunAsTaskStart), written as it is: the message
    # below is masked, so a password that is one of its words ('task', 'server') would hide it.
    # It holds these fixed words only. (1.6.0; before, the orchestrator read the message.)
    Write-Host 'RUNAS_TASK_STARTED'
    Say "The work is running on this server as a scheduled task under $RunAsUser. Its output follows."
    $script:RunAsSawResult = $false; $script:RunAsStatus = ''
    $relay = { param($line)
        if ($line -match 'UNSUPPORTED - provided|Omnissa nor the author is liable') { return }
        if ($line.StartsWith('RESULT_JSON:')) {
            $script:RunAsSawResult = $true
            $rj = Add-TaskPasswordLog $line.Substring(12)
            try { $script:RunAsStatus = [string]($rj | ConvertFrom-Json).Status } catch { }
            Write-Host ('RESULT_JSON:' + (Protect-JsonText $rj))
        } else { Write-Host (Protect-Text $line) } }
    $enc = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
    $offset = [long]0; $carry = ''; $seenRunning = $false; $timedOut = $false; $idleSamples = 0
    $started = Get-Date; $deadline = $started.AddMinutes(120)
    while ($true) {
        $state = [string](Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue).State
        if ($state -eq 'Running' -or (Test-Path -LiteralPath $conLog)) { $seenRunning = $true }
        # two samples in a row that are not Running, so one failed query cannot end the wait early
        if ($seenRunning -and $state -ne 'Running') { $idleSamples++ } else { $idleSamples = 0 }
        $finished = ($idleSamples -ge 2) -or ((-not $seenRunning) -and ((Get-Date) - $started).TotalSeconds -gt 90)
        if (Test-Path -LiteralPath $conLog) {
            $fs = $null
            try {
                $fs = [IO.File]::Open($conLog, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
                if ($fs.Length -gt $offset) {
                    $null = $fs.Seek($offset, [IO.SeekOrigin]::Begin)
                    $buf = New-Object byte[] ([int]($fs.Length - $offset))
                    $n = $fs.Read($buf, 0, $buf.Length); $offset += $n
                    $parts = ($carry + $enc.GetString($buf, 0, $n)) -split "`r?`n"
                    $carry = $parts[$parts.Count - 1]
                    for ($i = 0; $i -lt ($parts.Count - 1); $i++) { & $relay $parts[$i] }
                }
            } catch { } finally { if ($fs) { $fs.Close() } }
        }
        if ($finished) { break }
        if ((Get-Date) -gt $deadline) { $timedOut = $true; break }
        Start-Sleep -Seconds 2
    }
    if ($carry) { & $relay $carry }

    if ($timedOut) {
        $msg = "the task is still running after 120 minutes and was left running (it removes itself when it ends); check $conLog on this server"
        Write-ErrorEntry $msg 'runas'
        Write-Result -Result ([pscustomobject]@{ Status='Error'; Computer=$env:COMPUTERNAME; Before=$null; After=$null; InstallerExit=$null; PatchExit=$null; Message=$msg }) -LogDir $null
        Write-AuditEntry 'FAILED' 'runas' $msg
        exit 1
    }
    # The task removes itself when it ends; this covers the case where that did not happen.
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $sfPath -Force -ErrorAction SilentlyContinue
    if (-not $script:RunAsSawResult) {
        # the result line can be missed if the console log could not be read; use the saved result
        $rj = Join-Path $logDir 'result.json'
        if ((Test-Path -LiteralPath $rj) -and (Get-Item -LiteralPath $rj).LastWriteTime -ge $started) {
            try { & $relay ('RESULT_JSON:' + ((Get-Content -Raw -LiteralPath $rj) -replace '\s+$', '')) } catch { }
        }
    }
    if (-not $script:RunAsSawResult) {
        $msg = "the task as $RunAsUser ended without a result; see $conLog on this server"
        Write-ErrorEntry $msg 'runas'
        Write-Result -Result ([pscustomobject]@{ Status='Error'; Computer=$env:COMPUTERNAME; Before=$null; After=$null; InstallerExit=$null; PatchExit=$null; Message=$msg }) -LogDir $null
        Write-AuditEntry 'FAILED' 'runas' $msg
        exit 1
    }
    $ok = ($script:RunAsStatus -in 'Success','DryRunPassed')
    if ($ok) { Write-AuditEntry 'SUCCESS' 'runas' ("task as $RunAsUser, status " + $script:RunAsStatus) }
    else     { Write-AuditEntry 'FAILED'  'runas' ("task as $RunAsUser, status " + $script:RunAsStatus) }
    exit ([int](-not $ok))
}

# ---- keytab repair only (this sign-in must be a domain admin; remote callers arrive here inside the task)
if ($RepairKeytab) { exit (Invoke-KeytabRepair -Here $here -LogDir $logDir -Check ([bool]$CheckOnly)) }

# ---- certificate repair only (any elevated sign-in will do)
if ($RepairCertificate) { exit (Invoke-CertificateRepair -Here $here -LogDir $logDir -Check ([bool]$CheckOnly) -PfxPath (Join-Path $here $job.Pfx) -Password $SslCertPassword -Reapply ([bool]$Reapply)) }

# ---- schedule instead of running now
if ($Schedule) {
    $taskName = 'AccessConnectorUpgrade'
    $sfPath = Join-Path $here 'secrets.dat'
    # A secrets.dat already here belongs to an earlier -Schedule whose task may still be pending
    # (Get-ScheduleProblem refuses only a running one). It is moved aside, not overwritten, and
    # put back if this run fails, so that the earlier task can still read it; it is deleted only
    # once the new task has replaced the earlier one.
    $bakPath = $sfPath + '.previous'
    $madeSecrets = $false; $movedOld = $false; $plain = $null; $acct = ''
    # what is being done, for the error message: check, lock, protect, write, register
    $step = 'check'
    try {
        $when = [datetime]::ParseExact($Schedule, 'yyyy-MM-dd HH:mm', $null)
        $expires = $when.AddHours(12)
        # Refused before anything is written: a time that has passed, or a task of this name that
        # is running now (Get-ScheduleProblem). Checked again after the password prompt below.
        $why = Get-ScheduleProblem -When $when -Text $Schedule -TaskName $taskName
        if ($why) { throw $why }
        # The account the job runs as: -RunAsUser, or asked (Enter takes the signed-in account).
        # A job with the Kerberos Auth service needs a domain admin, since its keytab step queries
        # and changes Active Directory; a local account is refused here, before anything is
        # written. Over SSH the signed-in account is whichever account the key signs in as.
        $needsDomain = ('KerberosAuthService' -in @($job.Services))
        $signedIn = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $acct = ([string]$RunAsUser).Trim()
        if (-not $acct) {
            $offer = $signedIn
            if (Get-ScheduleAccountProblem -Account $signedIn -NeedsDomain $needsDomain -Computer $env:COMPUTERNAME) { $offer = '' }
            $q = 'Account the scheduled job runs as (DOMAIN\user)'
            if ($offer) { $q += "; Enter for $offer" }
            $typed = ([string](Read-UiLine $q)).Trim()
            $acct = $typed
            if (-not $acct) { $acct = $offer }
        }
        $why = Get-ScheduleAccountProblem -Account $acct -NeedsDomain $needsDomain -Computer $env:COMPUTERNAME
        if ($why) { throw $why }
        # The task runs the scripts in this folder later, as $acct with highest privileges, and
        # secrets.dat waits here until then: check and lock the folder now, as the run-as task
        # does (Protect-StageFolder), before the password is asked and before anything is written.
        # Done only for the tool's own staging folder, never for an arbitrary folder someone copied the script to.
        $step = 'lock'
        if ((Split-Path -Leaf $here) -eq 'AccessConnectorUpdate') {
            $lockWhy = Protect-StageFolder -Path $here -RunAs $acct
            if ($lockWhy -ne 'ok') { throw $lockWhy }
        } else { Say "This folder is not named AccessConnectorUpdate, so its permissions are left as they are. Make sure only administrators can write to $here." 'WARN' }
        $step = 'check'
        Say "The job will run as $acct. Task Scheduler keeps the Windows password of $acct until the task deletes itself: when the run ends, or at $($expires.ToString('yyyy-MM-dd HH:mm')) if it has not run by then."
        if ($RunAsUser -and $RunAsPassword) { $acctPw = $RunAsPassword }
        else { $acctPw = Read-UiSecret "Windows password for $acct (kept by Task Scheduler until the task deletes itself)" }
        $plain = ConvertTo-PlainText $acctPw
        if (-not $plain) { throw "no password was given for $acct" }
        Register-Secret $plain
        $why = Get-ScheduleProblem -When $when -Text $Schedule -TaskName $taskName
        if ($why) { throw $why }
        # The passwords for the job, with machine-scope protection (as the run-as task does): the
        # job's account can read them back, and it works in an SSH session signed in by key, where
        # user-scope protection (ConvertFrom-SecureString) is refused with 'Access is denied'.
        $step = 'protect'
        $o = @{ Scope = 'Machine'; Cfg = (Protect-MachineText (ConvertTo-PlainText $ConfigFilePassword)) }
        if ($SslCertPassword)        { $o.Pfx = Protect-MachineText (ConvertTo-PlainText $SslCertPassword) }
        if ($ServiceAccountPassword) { $o.Svc = Protect-MachineText (ConvertTo-PlainText $ServiceAccountPassword) }
        if ($ProxyPassword)          { $o.Proxy = Protect-MachineText (ConvertTo-PlainText $ProxyPassword) }
        # readable by Administrators and SYSTEM only, and deleted by the job as soon as it has read it
        $step = 'write'
        if (Test-Path -LiteralPath $sfPath) {
            Move-Item -LiteralPath $sfPath -Destination $bakPath -Force -ErrorAction Stop
            $movedOld = $true
        }
        Set-Content -LiteralPath $sfPath -Value '' -Encoding ascii -ErrorAction Stop
        $madeSecrets = $true
        $null = & icacls.exe $sfPath /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' /Q 2>&1
        if ($LASTEXITCODE -ne 0) { throw "could not restrict access to it (icacls exit $LASTEXITCODE)" }
        Set-Content -LiteralPath $sfPath -Value ($o | ConvertTo-Json) -Encoding ascii -ErrorAction Stop
        $o = $null
        $step = 'register'
        $conLog = Join-Path $logDir ("task-console_{0}.log" -f $when.ToString('yyyyMMdd_HHmm'))
        # As the run-as task does: the task deletes itself, and with it the stored Windows password,
        # as soon as the run ends. -NonInteractive and an empty standard input make anything that
        # would ask a question fail at once, so the run always ends and the delete always comes.
        # -AllowPasswordsInEventLog, -SkipDomainCheck and the log switches given here are passed on to the run.
        $inner = Get-TaskCommand -ScriptPath $MyInvocation.MyCommand.Path -JobFile $JobFile -SecretsFile $sfPath -AllowPasswordsInEventLog:$AllowPasswordsInEventLog -SkipDomainCheck:$SkipDomainCheck -AuditLog $script:TaskAuditLog -ErrorLog $script:TaskErrorLog
        $action  = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument (Get-SelfDeletingTaskArgument -Inner $inner -ConsoleLog $conLog -TaskName $taskName)
        $trigger = New-ScheduledTaskTrigger -Once -At $when
        # And if it never runs (the server is off at that time, say), Task Scheduler deletes it
        # once the trigger has expired, 12 hours after the start time: far longer than a run takes.
        $trigger.EndBoundary = $expires.ToString('s')
        $settings = New-ScheduledTaskSettingsSet -DeleteExpiredTaskAfter (New-TimeSpan -Seconds 1)
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -User $acct -Password $plain -RunLevel Highest -Force -ErrorAction Stop | Out-Null
        $plain = $null
        # the earlier task, if any, is replaced now: its secrets are no longer needed
        if ($movedOld) { Remove-Item -LiteralPath $bakPath -Force -ErrorAction SilentlyContinue }
        Say ("Scheduled task '$taskName' registered for $Schedule as $acct. It deletes itself, and with it the stored Windows password, when the run ends, or at " + $expires.ToString('yyyy-MM-dd HH:mm') + " if it has not run by then. Result will be in $logDir\result.json, its output in $conLog.") 'OK'
        Write-AuditEntry 'SUCCESS' 'schedule' ("when=$Schedule expires=" + $expires.ToString('yyyy-MM-dd HH:mm') + " account=$acct")
        exit 0
    } catch {
        $plain = $null; $o = $null
        $schedError = $_
        $reason = ((Protect-Text ([string]$_.Exception.Message)) -replace '\s+', ' ').Trim()
        # remove only what this run wrote
        $left = ''
        if ($madeSecrets) {
            Remove-Item -LiteralPath $sfPath -Force -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath $sfPath) { $left = " $sfPath could not be removed: delete it by hand." }
        }
        # put back the secrets.dat of an earlier -Schedule, whose task is still registered
        $back = ''
        if ($movedOld) {
            if (-not (Test-Path -LiteralPath $sfPath)) { Move-Item -LiteralPath $bakPath -Destination $sfPath -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $bakPath) { $back = " The secrets.dat of an earlier -Schedule could not be put back from ${bakPath}: rename it to secrets.dat by hand, or a task $taskName registered before this run cannot read its passwords." }
            else { $back = " The secrets.dat of an earlier -Schedule was put back, so a task $taskName registered before this run still runs as booked." }
        }
        $what = 'Not scheduled'
        if ($step -eq 'lock') { $what = "Could not lock the staging folder $here to Administrators and SYSTEM" }
        elseif ($step -eq 'protect') { $what = 'Could not protect the passwords for the scheduled task (machine-scope data protection)' }
        elseif ($step -eq 'write') { $what = "Could not write the secrets file $sfPath" }
        elseif ($step -eq 'register') { $what = 'Could not register the scheduled task' + $(if ($acct) { " as $acct" } else { '' }) }
        $done = ' Nothing was written.'
        if ($step -eq 'lock') { $done = ' Nothing was written and no task was registered.' }
        if ($madeSecrets) { $done = ' secrets.dat was removed and no task was registered.' }
        if ($left) { $done = ' No task was registered.' + $left }
        if ($movedOld -and -not $madeSecrets) { $done = ' No task was registered.' }
        if ($back) { $done += $back }
        if ($reason -notmatch '[.!?]$') { $reason += '.' }
        Write-ErrorEntry (Protect-Text ($what + ': ' + $reason + $done)) 'schedule' -Record $schedError
        Write-AuditEntry 'FAILED' 'schedule' ("step=$step")
        exit 1
    }
}

# ---- run
# (1.7.0: Action to Warnings are in every result of this run; the orchestrator takes a missing one
# as its default)
$result = [ordered]@{ Status='Pending'; Computer=$env:COMPUTERNAME; Before=$null; After=$null; InstallerExit=$null; PatchExit=$null; Message=''; DryRun=[bool]$job.DryRun
    Action=''; Refusal=''; Generation=''; NextStep=''; RestartNeeded=$false; PatchDue=$false; PatchApplied=$false; JavaRemoved=@(); JavaLeft=@(); PathRemoved=@(); Warnings=@() }
$before = Get-ConnectorState
$result.Before = $before
$result.Generation = [string]$before.Generation
# the product's name after the version for the earlier generation (1.7.0)
$beforeVer = [string]$before.InstalledVersion; if ($before.Generation -eq 'earlier') { $beforeVer += ' (' + [string]$before.ProductName + ')' }
Say ("Before: version {0}, running as {1}, free C: {2} GB" -f $beforeVer, $before.WhoAmI, $before.FreeGB)
# Services that are already stopped (for example after a cancelled manual install) are not an
# error: note them and continue. The upgrade stops the rest and starts them all afterwards.
$stoppedBefore = @($before.Services | Where-Object { $_.Status -ne 'Running' })
if ($before.Services.Count -eq 0) { Say 'No connector services are registered on this server yet - continuing.' 'WARN' }
foreach ($sv in $stoppedBefore) { Say ("Service {0} is already {1} - continuing." -f $sv.Name, $sv.Status.ToLower()) 'WARN' }
if ($before.FreeGB -lt 3) { Say 'Less than 3 GB free on C:. The installer may fail.' 'WARN' }
if ($before.RebootPending) { Say 'A Windows reboot is pending on this server.' 'WARN' }

# ---- 1.7.0: refusals of this script's own, each before anything is touched (Complete-Refusal).
# A job that asks for -RemoveJava without -ForceUninstallAndReinstall (the orchestrator stops such
# a run; a job written by hand can still hold it).
if ($job.RemoveJava -and -not $job.ForceUninstallAndReinstall) { exit (Complete-Refusal -Result $result -Before $before -Code 'args' -Text 'the job asks for -RemoveJava without -ForceUninstallAndReinstall.' -DryRun ([bool]$job.DryRun) -LogDir $logDir) }
# Route B: this run uninstalls the connector and installs the group's installer fresh (the job's
# ForceUninstallAndReinstall, on a connector older than the installer). B13: not for a Kerberos
# Auth connector without the domain sign-in that rebuilds its keytab.
$routeB = $false
if ($job.ForceUninstallAndReinstall) { $routeB = Test-RouteBApplies -Job $job -State $before -InstallerVersion (Get-JobInstallerVersion -Job $job -InstallerPath (Join-Path $here ([string]$job.Installer))) }
if ($routeB -and ($SkipDomainCheck -or $job.SkipDomainCheck)) {
    $kerberosHere = ('KerberosAuthService' -in @($job.Services)) -or [bool]@($before.Services | Where-Object { $_.Key -eq 'KerberosAuthService' -and $_.Generation -eq $before.Generation }).Count
    if ($kerberosHere) { exit (Complete-Refusal -Result $result -Before $before -Code 'skipdomaincheck' -Text '-SkipDomainCheck: a Kerberos Auth connector is not uninstalled and reinstalled without the domain sign-in; its keytab could not be rebuilt.' -DryRun ([bool]$job.DryRun) -LogDir $logDir) }
}

# ---- Kerberos: refuse to upgrade from a sign-in that cannot rebuild the keytab
$domainOk = $false
$asLocalSystem = ($before.WhoAmI -match '(?i)^nt authority\\')
if ('KerberosAuthService' -in @($job.Services)) {
    if ($asLocalSystem -and -not $job.DryRun) {
        $result.Status = 'Blocked'; $result.Message = 'a built-in service account cannot rebuild the Kerberos keytab; use a domain admin account'
        $result.After = $before
        Write-ErrorEntry ("Not upgraded: " + $result.Message + ". Nothing was changed.") 'precheck'
        Write-Result -Result ([pscustomobject]$result) -LogDir $logDir
        Write-AuditEntry 'FAILED' 'precheck' $result.Message
        exit 1
    }
    if (Test-DomainReach) { $domainOk = $true; Say 'This sign-in can query Active Directory, which the Kerberos keytab step needs.' 'OK' }
    elseif ($SkipDomainCheck -or $job.SkipDomainCheck) {
        if ($job.DryRun) { Say 'This sign-in cannot query Active Directory. -SkipDomainCheck is set, so a real run would continue; the keytab would be empty until setupKerberos.ps1 is run here by a domain admin.' 'WARN' }
        else { Say 'This sign-in cannot query Active Directory. -SkipDomainCheck is set, so the upgrade continues; the keytab will be empty until setupKerberos.ps1 is run here by a domain admin.' 'WARN' }
    } else {
        $result.Status = $(if ($job.DryRun) { 'DryRunFailed' } else { 'Blocked' })
        $result.Message = "this sign-in ($($before.WhoAmI)) cannot query Active Directory, so the Kerberos keytab could not be rebuilt after the upgrade ($($script:DomainReachDetail))"
        $result.After = $before
        Write-ErrorEntry ("Not upgraded: " + $result.Message + ". Nothing was changed. Use -Mode Stage and run Run-Upgrade.cmd here signed in as a domain admin, or add -SkipDomainCheck and rebuild the keytab by hand afterwards.") 'precheck'
        Write-Result -Result ([pscustomobject]$result) -LogDir $logDir
        Write-AuditEntry 'FAILED' 'precheck' $result.Message
        exit 1
    }
}

# ---- FIPS mode cannot be changed on an installed connector. Refuse a job that asks for the other
# setting, unless the connector is uninstalled first (-ForceReinstall), or none is installed yet.
# On route B (1.7.0, B9) the fresh install takes the setting of the fleet entry: refused only where
# the entry does not state EnableFips and the server's setting differs or cannot be read.
if ($routeB) {
    $props = Join-Path $before.InstallRoot 'Support\scripts\install.properties'
    $propsText = $null
    if (Test-Path -LiteralPath $props) { try { $propsText = [string](Get-Content -Raw -LiteralPath $props -ErrorAction Stop) } catch { $propsText = $null } }
    $fipsWhy = Get-FipsRefusal -State $before -Job $job -PropertiesText $propsText
    if ($fipsWhy) { exit (Complete-Refusal -Result $result -Before $before -Code 'fips' -Text $fipsWhy -DryRun ([bool]$job.DryRun) -LogDir $logDir) }
} elseif ($before.InstalledVersion -and -not $job.ForceReinstall) {
    $props = Join-Path $before.InstallRoot 'Support\scripts\install.properties'
    if (Test-Path -LiteralPath $props) {
        $fipsNow = [bool]([string](Get-Content -Raw -LiteralPath $props) -match '(?mi)^[ \t]*FIPS_ENABLED[ \t]*=[ \t]*true')
        if ($fipsNow -ne [bool]$job.EnableFips) {
            $result.Status = $(if ($job.DryRun) { 'DryRunFailed' } else { 'Blocked' })
            $result.Message = $(if ($fipsNow) { 'this connector is installed in FIPS mode; set EnableFips = $true in its fleet entry' } else { 'the fleet entry asks for FIPS mode, but this connector is installed without it, and FIPS mode cannot be changed after install; to change it, upgrade it first with EnableFips = $false, then run with -ForceReinstall (uninstall, then fresh install)' })
            $result.After = $before
            Write-ErrorEntry ("Not upgraded: " + $result.Message + ". Nothing was changed.") 'precheck'
            Write-Result -Result ([pscustomobject]$result) -LogDir $logDir
            Write-AuditEntry 'FAILED' 'precheck' $result.Message
            exit 1
        }
    }
}
if ($before.InstalledVersion -and $job.InstallDir) {
    # (1.7.0: the folder of the installed connector's generation)
    $wantRoot = Join-Path ([string]$job.InstallDir) ([string](Get-GenerationRow $before.Generation).Folder)
    if ($wantRoot.TrimEnd('\') -ne ([string]$before.InstallRoot).TrimEnd('\')) { Say ("The fleet entry names the install folder {0}, but this connector is installed in {1}. An upgrade normally stays where it is; use -ForceReinstall to move it." -f $wantRoot, $before.InstallRoot) 'WARN' }
}

$installScript = Join-Path $here 'Install-AccessConnector.ps1'
$installStarted = Get-Date
if (-not (Test-Path -LiteralPath $installScript)) { Write-ErrorEntry "Install-AccessConnector.ps1 not found in $here" 'precheck'; Write-AuditEntry 'FAILED' 'precheck'; exit 1 }
# 1.7.0: an installer script of an earlier release lacks the parameters this job needs; refused
# here, untouched, instead of failing on them inside the call. (Its parameters not readable: the
# call goes ahead as before.)
$needParams = @()
if ($null -ne $job.UpgradePaths)     { $needParams += 'UpgradePaths' }
if ([string]$job.StepVersion)        { $needParams += 'TargetVersion' }
if ($job.ForceUninstallAndReinstall) { $needParams += 'ForceUninstallAndReinstall' }
if ($job.RemoveJava)                 { $needParams += 'RemoveJava' }
if ($needParams.Count) {
    $takes = $null
    try { $takes = (Get-Command -Name $installScript -ErrorAction Stop).Parameters } catch { $takes = $null }
    if ($null -ne $takes) {
        $lacks = @($needParams | Where-Object { -not $takes.ContainsKey($_) })
        if ($lacks.Count) { exit (Complete-Refusal -Result $result -Before $before -Code 'wrapper' -Text "Install-AccessConnector.ps1 in $here is from an earlier release: it does not take -$($lacks[0]). Stage the 'Silent Install' folder of the same release as the FleetDeploy scripts." -DryRun ([bool]$job.DryRun) -LogDir $logDir) }
    }
}

# The installer removes the keytab. Keep a copy of a usable one first. (1.7.0: after this script's
# own refusals, so that a run it refuses writes no copy; still before the call, as the wrapper's
# refusals cannot be known here.)
$ktCopy = $null
if (('KerberosAuthService' -in @($job.Services)) -and -not $job.DryRun) {
    $ktCopy = Backup-Keytab -Root $before.InstallRoot -Here $here
    if ($ktCopy) { Say "The current Kerberos keytab ($($before.KeytabBytes) bytes) was copied to $ktCopy" }
}

$splat = @{
    InstallerPath      = Join-Path $here $job.Installer
    ConfigFilePath     = Join-Path $here $job.ConfigFile
    Services           = @($job.Services)
    ConfigFilePassword = $ConfigFilePassword
    LogPath            = $logDir
}
if ($job.TrustStore)       { $splat.TrustStoreCertsPath = Join-Path $here $job.TrustStore }
if ($job.Pfx)              { $splat.SslCertPath = Join-Path $here $job.Pfx; $splat.SslCertPassword = $SslCertPassword }
if ($job.ServiceAccount)   { $splat.ServiceAccount = $job.ServiceAccount; if ($ServiceAccountPassword) { $splat.ServiceAccountPassword = $ServiceAccountPassword } }
if ($job.Syslog)           { $splat.SyslogHost = $job.Syslog }
if ($job.InstallerVersion) { $splat.InstallerVersion = $job.InstallerVersion }
if ($job.ForceReinstall)   { $splat.ForceReinstall = $true }
# installer settings from the fleet file
if ($job.InstallDir)       { $splat.InstallDir = [string]$job.InstallDir }
if ($job.EnableFips)       { $splat.EnableFips = $true }
foreach ($k in 'DirectorySyncPort','UserAuthPort','KerberosAuthPort','VirtualAppPort','ProxyPort') { if ($job.$k) { $splat[$k] = [int]$job.$k } }
foreach ($k in 'ProxyHost','ProxyUser','NonProxyHosts') { if ($job.$k) { $splat[$k] = [string]$job.$k } }
if ($needProxy)            { $splat.ProxyPassword = $ProxyPassword }
if ($job.DryRun)           { $splat.DryRun = $true }
# 1.7.0: the path data, the version an in-between step leads toward, and the route switches
if ($null -ne $job.UpgradePaths)     { $splat.UpgradePaths = (ConvertTo-Json -InputObject $job.UpgradePaths -Depth 8 -Compress) }
if ([string]$job.StepVersion)        { $splat.TargetVersion = [string]$job.TargetVersion }
if ($job.ForceUninstallAndReinstall) { $splat.ForceUninstallAndReinstall = $true }
if ($job.RemoveJava)                 { $splat.RemoveJava = $true }
# A silent install may otherwise restart the server by itself when Windows Installer wants a reboot.
$splat.ExtraMsiProperties = 'REBOOT=ReallySuppress'
# With a domain sign-in, have the pre-flight really test the service account password (one sign-in
# attempt), so a typing mistake stops before the services are touched. Not for the SYSTEM test aid.
if ($domainOk -and $needSvc -and $job.ServiceAccount -and -not $asLocalSystem) { $splat.ValidateServiceAccount = $true }

Say ("Running Install-AccessConnector.ps1 (installer {0}{1})..." -f $job.Installer, $(if ($job.DryRun) { ', DRY RUN' } else { '' }))
$global:LASTEXITCODE = $null
$script:RealRunNote = ''
# What the wrapper tells this script apart from its text (1.6.0): an object it makes anew at the
# start of each of its runs, so it is cleared here first; still missing afterwards when the
# wrapper did not say (one before 1.6.0).
$global:InstallAccessConnectorResult = $null
try {
    & $installScript @splat 2>&1 | ForEach-Object {
        $relayStyle = $script:ui.Text; if ($_ -is [System.Management.Automation.ErrorRecord]) { $relayStyle = $script:ui.Warn }
        Write-Host ($relayStyle + (Protect-Text ([string]$_)) + $script:ui.Reset) }
    $result.InstallerExit = $LASTEXITCODE
    $ktLogs = @(Get-ChildItem -LiteralPath $logDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'keytab-console_*' -or $_.Name -like 'run-keytab_*' })
    if ($ktLogs.Count) { $pf = Get-PrivateFolder $here; foreach ($k in $ktLogs) { Move-Item -LiteralPath $k.FullName -Destination $pf -Force -ErrorAction SilentlyContinue } }
} catch {
    $result.InstallerExit = -1
    Write-ErrorEntry ("Install-AccessConnector.ps1 threw: " + $_.Exception.Message) 'install' -Record $_
}
# The vendor installer records the passwords it was given in its own log. Clean that now, before
# anything copies the Logs folder.
Protect-LogFolder $logDir
$okCodes = 0, 3010, 1641
$installOk = ($result.InstallerExit -in $okCodes)
# The service account refused by the domain in the wrapper's live check (-ValidateServiceAccount),
# from the object the wrapper leaves (1.6.0), never from its text, which is masked: a password that
# is a word of that text would hide it. Carried in the result as ServiceAccountRejected (a JSON
# true, which masking leaves whole). A dry run stops the group's other connectors on it (the
# orchestrator), so that the password is not tried on each; trying it again could lock the account.
# A wrapper that left no object (one before 1.6.0) does not say. Where its live check was asked for
# and its dry run failed, the result carries ServiceAccountUnknown instead, and the orchestrator
# stops as for a refusal: the safe side, as a dry run whose pre-flight failed (DryRunFailed) stopped
# its group before 1.6.0.
$wrapperSaid = $global:InstallAccessConnectorResult
$svcRejected = [bool]($null -ne $wrapperSaid -and $wrapperSaid.ServiceAccountRejected -eq $true)
$svcUnknown = [bool]($null -eq $wrapperSaid -and $splat.ValidateServiceAccount -and $job.DryRun -and -not $installOk)
# 1.7.0: what the wrapper decided and did, from the same object, read before the exit code is
# judged (a wrapper before 1.7.0 leaves none of it): its action, a refusal (nothing touched), a
# stop for a restart after its uninstall (Get-WrapperOutcome below), the Java entries it removed or
# left, and its warnings (what an uninstall left, JAVA_HOME before the change), which go into this
# result's Warnings and its message. After an install that ended well, the wrapper's lists hold
# only what is still so (it checks them again); PathProblem is a failed machine Path change (a
# wrapper without the field adds nothing).
$wRefused = $false; $wRestart = $false; $warnings = @()
if ($null -ne $wrapperSaid) {
    $result.Action = [string]$wrapperSaid.Action
    $wRefused = [bool][string]$wrapperSaid.Refusal
    $wRestart = ($wrapperSaid.RestartNeeded -eq $true)
    $result.JavaRemoved = @(@($wrapperSaid.JavaRemoved) | Where-Object { $_ } | ForEach-Object { [string]$_ })
    $result.JavaLeft = @(@($wrapperSaid.JavaLeft) | Where-Object { $_ } | ForEach-Object { [string]$_ })
    # the machine Path entries the wrapper removed after a good install (none from one before that)
    $result.PathRemoved = @(@($wrapperSaid.PathRemoved) | Where-Object { $_ } | ForEach-Object { [string]$_ })
    foreach ($t in @(@($wrapperSaid.Leftovers) + @($wrapperSaid.JavaHomeWarnings) + @([string]$wrapperSaid.PathProblem))) { if ($t) { $warnings += [string]$t } }
    foreach ($t in @($result.JavaLeft)) { $warnings += ('Java entry left installed: ' + $t) }
}
# Install-AccessConnector.ps1 also returns non-zero when the installer itself succeeded but one of
# its checks afterwards did not (a service slow to start, the keytab step). The connector is then
# already upgraded, so the patch and the health check below must still run. (1.7.0: on an
# in-between step the version is compared by its numbers with the step's; not after a refusal or
# a stop for a restart, which installed nothing. After the wrapper uninstalled the connector
# (-ForceUninstallAndReinstall) and its installer itself ended 0, 3010 or 1641 (InstallExit), the
# connector counts as installed when the version registered now is the job's installer version by
# its numbers: the uninstall was confirmed gone before the install, so it is this run's install.)
$postInstallProblem = $null
$freshInstalled = [bool]($null -ne $wrapperSaid -and $wrapperSaid.Uninstalled -eq $true -and (@(0, 3010, 1641) -contains $wrapperSaid.InstallExit))
if (-not $installOk -and -not $job.DryRun -and -not $wRefused -and -not $wRestart -and ([string]$job.StepVersion -or $job.ExpectVersionPrefix -or $freshInstalled)) {
    $mid = Get-ConnectorState
    if ($freshInstalled) { $jobVer = Get-JobInstallerVersion -Job $job -InstallerPath (Join-Path $here ([string]$job.Installer)); $nowOn = [bool]($jobVer -and (Test-VersionCovers $jobVer ([string]$mid.InstalledVersion))) }
    elseif ([string]$job.StepVersion) { $nowOn = ((Test-VersionCovers ([string]$job.StepVersion) ([string]$mid.InstalledVersion)) -and -not (Test-VersionCovers ([string]$job.StepVersion) ([string]$before.InstalledVersion))) }
    else { $want = [string]$job.ExpectVersionPrefix; $nowOn = (([string]$mid.InstalledVersion).StartsWith($want) -and -not ([string]$before.InstalledVersion).StartsWith($want)) }
    if ($nowOn) {
        $postInstallProblem = "the installer finished, but Install-AccessConnector.ps1 reported a problem afterwards (exit $($result.InstallerExit)); see its AccessConnector_Audit log"
        Say ("The connector is now on {0}, but Install-AccessConnector.ps1 exited {1}. Continuing with the patch and the health check." -f $mid.InstalledVersion, $result.InstallerExit) 'WARN'
        $installOk = $true
    }
}

if ($job.DryRun) {
    # The wrapper's dry run says when a real run would skip or refuse this connector. Its lines go
    # to the console with Write-Host, which the pipe above does not receive under Windows
    # PowerShell 5.1, so read the note from the wrapper's own audit log of this run.
    try {
        $wal = @(Get-ChildItem -LiteralPath $logDir -Filter 'AccessConnector_Audit_*.log' -File -ErrorAction Stop | Where-Object { $_.LastWriteTime -ge $installStarted } | Sort-Object LastWriteTime)
        if ($wal.Count) {
            $hit = @(Select-String -LiteralPath $wal[$wal.Count - 1].FullName -Pattern 'DRY RUN note: (.+)$') | Select-Object -Last 1
            if ($hit) { $script:RealRunNote = $hit.Matches[0].Groups[1].Value.Trim() }
        }
    } catch { }
    # (1.7.0: a refusal by the wrapper, and the note of an in-between step, by Get-WrapperOutcome)
    $outcome = Get-WrapperOutcome -Wrapper $wrapperSaid -ExitCode $result.InstallerExit -Job $job -InstallOk $installOk -RealRunNote $script:RealRunNote -InstalledBefore ([string]$before.InstalledVersion)
    $result.Status = $outcome.Status; $result.Message = $outcome.Message; $result.Refusal = $outcome.Refusal
    # the two marks (above), apart from the message, which only shows them
    if ($svcRejected -and -not $installOk) { $result['ServiceAccountRejected'] = $true; $result.Message += "; the domain refused the service account's sign-in" }
    if ($svcUnknown) { $result['ServiceAccountUnknown'] = $true; $result.Message += '; the installer script did not say whether the domain refused the service account' }
    if ($outcome.Kind -ne 'refused' -and $warnings.Count) { $result.Warnings = @($warnings); $result.Message = Join-ResultText (@($result.Message) + @($warnings)) }
    $result.After = Get-ConnectorState
    Write-Result -Result ([pscustomobject]$result) -LogDir $logDir
    if ($outcome.Kind -eq 'refused') { Write-AuditEntry 'FAILED' 'gate' ($outcome.Refusal + ': ' + [string]$wrapperSaid.RefusalText); exit 1 }
    if ($installOk) { Write-AuditEntry 'SUCCESS' 'dryrun' } else { Write-AuditEntry 'FAILED' 'dryrun' $result.Message }
    exit ([int](-not $installOk))
}

$outcome = Get-WrapperOutcome -Wrapper $wrapperSaid -ExitCode $result.InstallerExit -Job $job -InstallOk $installOk -RealRunNote '' -InstalledBefore ([string]$before.InstalledVersion)
if ($outcome.Kind -eq 'refused') {
    # 1.7.0: the wrapper refused this connector before it touched anything: nothing to put back
    $result.Status = $outcome.Status; $result.Message = $outcome.Message; $result.Refusal = $outcome.Refusal
    if ($svcRejected) { $result['ServiceAccountRejected'] = $true; $result.Message += "; the domain refused the service account's sign-in" }
    Write-ErrorEntry ('Not upgraded: ' + $outcome.Message + ' Nothing was changed.') 'gate'
    $result.After = Get-ConnectorState
    Write-Result -Result ([pscustomobject]$result) -LogDir $logDir
    Write-AuditEntry 'FAILED' 'gate' ($outcome.Refusal + ': ' + $outcome.Message)
    exit 1
}
if ($outcome.Kind -eq 'restart') {
    # 1.7.0: the wrapper uninstalled the connector and stopped before the install, for a restart.
    # Nothing was installed, so nothing is put back or checked; the rerun after the restart installs
    # fresh.
    $result.Status = $outcome.Status; $result.Message = $outcome.Message; $result.RestartNeeded = $true
    Write-ErrorEntry ('Restart needed: ' + $outcome.Message) 'restart'
    $result.After = Get-ConnectorState
    Write-Result -Result ([pscustomobject]$result) -LogDir $logDir
    Write-AuditEntry 'FAILED' 'restart' $result.Message
    exit 1
}
if ($outcome.Kind -eq 'failed') {
    # (1.7.0: the message says when the uninstall failed, when the connector was uninstalled and the
    # install failed, or when an upgrade removed it: Get-WrapperOutcome)
    $result.Status = 'Failed'; $result.Message = $outcome.Message
    # a real run stops at any failure anyway; the mark lets the orchestrator say why (1.6.0)
    if ($svcRejected) { $result['ServiceAccountRejected'] = $true; $result.Message += "; the domain refused the service account's sign-in" }
    if ($outcome.Tail) { Write-ErrorEntry ("The uninstall failed with exit code " + $wrapperSaid.UninstallExit + ". See its log " + $wrapperSaid.UninstallLog + ".") 'install' }
    else { Write-ErrorEntry ("Installer failed with exit code " + $result.InstallerExit + ". See the audit and MSI logs in $logDir.") 'install' }
    $put = @(Restore-AfterFailedInstall -Before $before -KeytabCopy $ktCopy -Since $installStarted)
    foreach ($note in $put) { Say ("After the failed install: " + $note) 'WARN' }
    if ($put.Count) { $result.Message += '; ' + ($put -join '; ') }
    $result.Message += $outcome.Tail
    if ($warnings.Count) { $result.Warnings = @($warnings); $result.Message = Join-ResultText (@($result.Message) + @($warnings)) }
    $result.After = Get-ConnectorState
    Write-Result -Result ([pscustomobject]$result) -LogDir $logDir
    Write-AuditEntry 'FAILED' 'install' $result.Message
    exit 1
}
Say "Installer finished (exit $($result.InstallerExit))." 'OK'

# ---- Kerberos certificate
# An upgrade does not carry a PFX certificate over: the vendor installer drops that setting and
# makes a certificate of its own. Put the PFX certificate back with the vendor's maintenance script.
$certProblem = $null; $pfxThumb = $null
if (('KerberosAuthService' -in @($job.Services)) -and $job.Pfx -and $SslCertPassword) {
    $certState = Get-ConnectorState
    $certRoot = $certState.InstallRoot
    if ([string]$job.StepVersion -and ($certState.Generation -ne 'current' -or -not (Test-CertCapability -Root $certRoot))) {
        # 1.7.0: an in-between step whose vendor scripts do not take a certificate the way this tool
        # puts one on (or of the earlier generation): skipped, a warning and no problem; the step that
        # installs the group's installer puts the PFX certificate on, as on any other run.
        $certSkip = "Kerberos certificate: the PFX certificate was not put on: the vendor scripts of $($job.StepVersion) do not take one the way this tool expects; the last step does it."
        Say $certSkip 'WARN'; $warnings += $certSkip
    } else {
        $certPath = Join-Path $here $job.Pfx
        Resume-InterruptedCertChange -Here $here -Root $certRoot -Fix $false
        # the service may still be starting after the install: give it three minutes to answer
        # (1.7.0: the Kerberos Auth service of the generation installed now)
        $plan = Test-CertificatePlan -Root $certRoot -PfxPath $certPath -Password $SslCertPassword -Reapply $false -WaitSeconds 180 -ServiceName (Get-GenerationServiceName -Generation $certState.Generation -Key 'KerberosAuthService')
        if ($plan.Pfx -and $plan.Pfx.Ok) { $pfxThumb = $plan.Pfx.Thumbprint }
        foreach ($w in $plan.Warnings) { Say ('Kerberos certificate: ' + $w) 'WARN' }
        if ($plan.Problems.Count) { $certProblem = 'Kerberos certificate: ' + ($plan.Problems -join '; '); Say $certProblem 'WARN' }
        elseif ($plan.Current) { Say ("The Kerberos service serves the PFX certificate ('{0}', valid to {1})." -f $plan.Served.Subject, $plan.Served.NotAfter) 'OK' }
        elseif (-not ($plan.Served -and $plan.Served.Ok)) {
            # no answer, so there is no telling what it serves: change nothing and say so
            $certProblem = "Kerberos certificate: the service did not answer on its port within 3 minutes after the install, so its certificate was not checked or changed; run -Mode RepairCertificate when it is up"
            Say $certProblem 'WARN'
        }
        else {
            Say ("After the install the Kerberos service serves '{0}' issued by '{1}', not the PFX certificate. Installing the PFX certificate..." -f $plan.Served.Subject, $plan.Served.Issuer) 'WARN'
            $set = Set-KerberosCertificate -Root $certRoot -PfxPath $certPath -Password $SslCertPassword -Here $here -Plan $plan
            if ($set.Ok) { Say ('Kerberos certificate installed: ' + $set.Message + '.') 'OK' }
            else { $certProblem = 'Kerberos certificate: ' + $set.Message; Say $certProblem 'WARN' }
        }
    }
}

# ---- Java4Shell patch
# 1.7.0: with the path data, only on a connector of the current generation whose version the data
# lists for it (Get-HotfixDecision), and the health check asks for its flag only then; without it,
# after every install of the current generation, as before. What is not applied, and why, goes
# into the result's Warnings.
$hotAsked = [bool]$job.ApplyJavaPatch
if ($job.ApplyJavaPatch -or $null -ne $job.UpgradePaths) {
    $state = Get-ConnectorState
    $hot = Get-HotfixDecision -State $state -Job $job
    $hotAsked = [bool]$hot.Asked; $result.PatchDue = [bool]$hot.PatchDue
    if ($hot.Line) { Say $hot.Line $hot.Level; $warnings += $hot.Line }
}
if ($hotAsked) {
    $bat = Join-Path $here 'Java4shellPatch\Java4shellPatch.bat'
    if (-not (Test-Path -LiteralPath $bat)) {
        Say 'Java4shellPatch.bat is not staged; patch skipped.' 'WARN'; $result.PatchExit = -2
    } else {
        Say 'Applying the Java4Shell patch (vendor Java4shellPatch.bat)...'
        $p = Start-Process -FilePath 'cmd.exe' -ArgumentList ('/c ""{0}" "{1}""' -f $bat, $state.InstallRoot) -Wait -PassThru -NoNewWindow
        $result.PatchExit = $p.ExitCode
        if ($p.ExitCode -eq 0) { Say 'Patch script finished (exit 0).' 'OK' } else { Write-ErrorEntry "Java4shellPatch.bat exit code $($p.ExitCode)." 'patch' }
    }
}
$result.PatchApplied = [bool]($hotAsked -and $result.PatchExit -ne -2)

# ---- health: wait up to 4 minutes for the expected services (1.7.0: by the names of the
# generation installed now)
$deadline = (Get-Date).AddMinutes(4); $after = $null; $expected = @()
do {
    Start-Sleep -Seconds 10
    $after = Get-ConnectorState
    $expected = @($job.Services | ForEach-Object { Get-GenerationServiceName -Generation $after.Generation -Key ([string]$_) })
    $running = @($after.Services | Where-Object { $_.Status -eq 'Running' -and $_.Name -in $expected }).Count
    $flagsOk = (-not $hotAsked) -or ($after.JavaCount -ge $expected.Count -and $after.JavaWithFlag -eq $after.JavaCount)
} while (($running -lt $expected.Count -or -not $flagsOk) -and (Get-Date) -lt $deadline)
$result.After = $after

$problems = @()
if ($postInstallProblem) { $problems += $postInstallProblem }
if ($running -lt $expected.Count) {
    $problems += "only $running of $($expected.Count) services running"
    # 1.7.0 (read only): JAVA_HOME of the machine and of the accounts the stopped services run as,
    # which wins over the machine's; a value without bin\java.exe stops a service from starting.
    $accts = @()
    foreach ($s in @($after.Services | Where-Object { $_.Name -in $expected -and $_.Status -ne 'Running' })) {
        $a = ([string]$s.StartName).Trim()
        if ($a -and $accts -notcontains $a) { $accts += $a }
    }
    # (each one-line form once: the installer script's check after the install may have kept the same)
    foreach ($jw in @(Get-JavaHomeAfterWarnings -Info (Get-JavaHomeInfo -Accounts $accts))) {
        Say $jw.Text 'WARN'
        foreach ($c in @($jw.Commands)) { Write-Host (Protect-Text ('    ' + $c)) }
        if (@($warnings) -notcontains $jw.Short) { $warnings += $jw.Short }
    }
}
if ($hotAsked -and -not $flagsOk) { $problems += "java processes with flag $($after.JavaWithFlag)/$($after.JavaCount)" }
if ([string]$job.StepVersion) {
    # an in-between step (1.7.0): its version by numbers (a step version of two numbers covers the
    # four the installer registers, leading zeros aside)
    if (-not (Test-VersionCovers ([string]$job.StepVersion) ([string]$after.InstalledVersion))) { $problems += "installed version is $($after.InstalledVersion), expected $($job.StepVersion)" }
} elseif ($job.ExpectVersionPrefix -and -not ([string]$after.InstalledVersion).StartsWith([string]$job.ExpectVersionPrefix)) { $problems += "installed version is $($after.InstalledVersion), expected $($job.ExpectVersionPrefix)*" }
# A keytab with no keys in it is a few bytes long; a usable one is a few hundred.
if (('KerberosAuthService' -in @($job.Services)) -and $after.KeytabBytes -lt 32) { $problems += "Kerberos keytab missing or empty ($($after.KeytabBytes) bytes): run setupKerberos.ps1 on this server signed in as a domain admin" }
# The patch above restarted the services: check what the Kerberos service serves at the very end.
if ($certProblem) { $problems += $certProblem }
elseif ($pfxThumb) {
    $fin = Wait-ServedCertificate -Port (Get-EksPort $after.InstallRoot) -Seconds 90
    if (-not $fin.Ok) { $problems += "the Kerberos service does not answer on its port ($($fin.Message))" }
    elseif ($fin.Thumbprint -ne $pfxThumb) { $problems += "the Kerberos service serves '$($fin.Subject)' issued by '$($fin.Issuer)', not the PFX certificate: use -Mode RepairCertificate" }
    # the state above was read before this last look: refresh only the certificate in it
    try { $after.Cert = (Get-ConnectorState).Cert } catch { }
}
if ($result.InstallerExit -in 3010, 1641) {
    Say 'The installer reports a reboot is required.' 'WARN'
    $problems += 'the installer needs this server restarted: restart it, then run -Mode Verify (and -Mode RepairKeytab if the keytab is empty)'
}

# 1.7.0: every warning still so at the end of the run is in Warnings and also at the end of the
# message, so the summary carries it: the wrapper's (checked again after a good install), a failed
# machine Path change, the hotfix line, the certificate skip at a step, and JAVA_HOME, each once.
$result.Warnings = @($warnings)
if ($problems.Count) {
    $result.Status = 'Unhealthy'; $result.Message = ($problems -join '; ')
    Write-ErrorEntry ("Post-upgrade check failed: " + $result.Message) 'health'
    if ($warnings.Count) { $result.Message = Join-ResultText (@($result.Message) + @($warnings)) }
    Write-Result -Result ([pscustomobject]$result) -LogDir $logDir
    Write-AuditEntry 'FAILED' 'health' $result.Message
    exit 1
}
$result.Status = 'Success'
# An in-between step (1.7.0): the connector is on the step's version; the same command takes the next.
$runAgain = ''
if ([string]$job.StepVersion) { $result.NextStep = [string]$job.NextStep; $runAgain = Get-RunAgainText -StepVersion ([string]$job.StepVersion) -NextStep ([string]$job.NextStep) }
$result.Message = Join-ResultText (@($runAgain) + @($warnings))
Say ("After: version {0}; {1} services running; java with flag {2}/{3}" -f $after.InstalledVersion, $running, $after.JavaWithFlag, $after.JavaCount) 'OK'
if ($runAgain) { Say $runAgain 'OK' }
Write-Result -Result ([pscustomobject]$result) -LogDir $logDir
Write-AuditEntry 'SUCCESS' 'upgrade' ("from=" + $before.InstalledVersion + " to=" + $after.InstalledVersion + $(if ($result.Action) { ' action=' + $result.Action } else { '' }) + $(if ($result.NextStep) { ' next=' + $result.NextStep } else { '' }))
exit 0
