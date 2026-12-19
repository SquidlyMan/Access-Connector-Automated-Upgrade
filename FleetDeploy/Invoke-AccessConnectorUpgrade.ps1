<#
.SYNOPSIS
    Automated upgrade of Omnissa Access Connectors, one connector at a time per
    tenant, to the installer version named in the fleet file, with an optional
    Java4Shell patch step (HW-283446) and a health gate.
    Modes: SSH (any OS), WinRM (Windows), Stage (run locally or scheduled),
    Verify (report; installs nothing and changes no connector setting),
    RepairKeytab, RepairCertificate, Discover (draft a spreadsheet).
    -ImportFleet turns a spreadsheet into the fleet file. Run with -Help for
    full usage. Requires PowerShell 7.
#>
[CmdletBinding()]
param(
    [string]$FleetConfig,
    [string]$Fleet,
    [ArgumentCompleter({ param($c, $p, $w) 'SSH','WinRM','Stage','Verify','RepairKeytab','RepairCertificate','Discover' | Where-Object { $_ -like "$w*" } })]
    [string]$Mode = 'SSH',
    [string[]]$Tenant,
    [string[]]$Connector,
    [switch]$DryRun,
    [switch]$ForceReinstall,
    [switch]$ForceUninstallAndReinstall,
    [switch]$RemoveJava,
    [switch]$Reapply,
    [switch]$SkipJavaPatch,
    [switch]$SkipDomainCheck,
    [switch]$AllowPasswordsInEventLog,
    [string]$SshUser,
    [string]$SshKey,
    [string]$RemoteStageDir = 'C:\ProgramData\AccessConnectorUpdate',
    [System.Management.Automation.PSCredential]$Credential,
    [System.Management.Automation.PSCredential]$RunAsCredential,
    [ArgumentCompleter({ param($c, $p, $w) 'Default','Negotiate','Kerberos','CredSSP' | Where-Object { $_ -like "$w*" } })]
    [string]$Authentication = 'Negotiate',
    [switch]$Parallel,
    [switch]$ParallelTenants,
    [switch]$ContinueOtherTenants,
    [switch]$Yes,
    [string]$AuditLog,
    [string]$ErrorLog,
    [string]$ImportFleet,
    [string]$ExportCsv,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
# 'pwsh -File' passes "A,B" as one string, so split comma lists here.
if ($Tenant)    { $Tenant    = @($Tenant    | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
if ($Connector) { $Connector = @($Connector | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
$script:Version  = '1.7.1'
$script:UiWidth  = 78
$script:Name     = 'Invoke-AccessConnectorUpgrade.ps1'
$script:Started  = Get-Date
# The values -Mode and -Authentication take (the completers in the param block list the same).
$script:ModeNames = @('SSH','WinRM','Stage','Verify','RepairKeytab','RepairCertificate','Discover')
$script:AuthNames = @('Default','Negotiate','Kerberos','CredSSP')
$script:AuditPath = $null
$script:ErrorPath = $null
$script:AuditWritten = $false
# Set by Write-AuditEntry, with or without -AuditLog: every planned end of a run calls it. A run that
# ends without it (stopped by Ctrl+C) is caught by the finally at the end of this file.
$script:RunConcluded = $false
# The account names this run signs in with or runs as (never a password), for the audit line.
$script:AuditAccounts = [System.Collections.Generic.List[string]]::new()
$script:SecretValues = [System.Collections.Generic.List[string]]::new()
# The helper's Protect-StageFolder as sent to the connector (Get-StageFolderScript reads it once).
$script:StageFolderText = $null
# Each group's run-as account (filled before the SSH and WinRM runs; empty in Stage and Verify,
# where Get-StageRunAs must not find one left in the caller's session).
$runAs = @{}
$script:Supplied = [System.Collections.Generic.HashSet[string]]::new([string[]]$PSBoundParameters.Keys)
# -AllowPasswordsInEventLog has an effect only in the modes where the helper is given passwords
$script:AllowPasswordsKept = $AllowPasswordsInEventLog.IsPresent -and ($Mode -in @('SSH','WinRM','Stage','RepairKeytab','RepairCertificate')) -and -not $script:Supplied.Contains('ImportFleet')
# Screen spacing: what the last relayed line was, so blank lines go in once and only where wanted.
$script:Rm = @{ Prev = ''; Blank = $false; InBlock = $false; AtGap = $false }
# Older connectors (1.7.0). PathData: upgrade-paths.psd1 as Read-UpgradePaths returns it ($null when
# there is none). Steps: the fleet file's StepInstallers, checked (SSH and WinRM only). RouteOf:
# host (lower case) -> its route (Get-ConnectorRoute). PreStop: host (lower case) -> why it is not
# contacted (-ForceUninstallAndReinstall and a read that failed). PathsAudit and RoutePlan: what the
# audit line adds (Write-AuditEntry).
$script:PathData = $null
$script:Steps = @()
$script:RouteOf = @{}
$script:PreStop = @{}
$script:PathsAudit = $null
$script:RoutePlan = $null

# ---------------------------------------------------------------- UI helpers
function Initialize-UiStyle {
    $useColor = $true
    if ($env:NO_COLOR) { $useColor = $false }
    try { if ([Console]::IsOutputRedirected) { $useColor = $false } } catch { }
    if ($env:OMNISSA_UI_COLOR) { $useColor = $true }
    $e = [char]27
    $script:ui = @{}
    if ($useColor) {
        $script:ui = @{
            Reset="$e[0m"; Banner="$e[1;97;44m"; Section="$e[1;96;100m"; Legal="$e[1;97;41m"
            Rule="$e[38;5;240m"; Cmd="$e[92m"; Flag="$e[1;93m"; Text="$e[38;5;250m"
            Warn="$e[1;91m"; Notice="$e[1;93m"; Ok="$e[92m"; Info="$e[96m"; Dim="$e[38;5;244m"
            # Notice = bold yellow (the UNSUPPORTED notice); Caution = yellow (warnings);
            # Warn = bold red (alerts and errors); Prompt = purple (questions put to the operator).
            Caution="$e[93m"; Prompt="$e[1;38;5;141m"
        }
    } else { foreach ($k in 'Reset','Banner','Section','Legal','Rule','Cmd','Flag','Text','Warn','Notice','Ok','Info','Dim','Caution','Prompt') { $script:ui[$k] = '' } }
}
function Get-WrappedLines {
    param([string]$Text, [int]$Width = 78, [string]$Indent = '')
    $out = [System.Collections.Generic.List[string]]::new(); $cur = ''
    foreach ($w in ($Text -split '\s+' | Where-Object { $_ })) {
        $cand = if ($cur) { "$cur $w" } else { "$Indent$w" }
        if ($cand.Length -le $Width) { $cur = $cand } else { if ($cur) { $out.Add($cur) }; $cur = "$Indent$w" }
    }
    if ($cur) { $out.Add($cur) }
    return $out
}
function Get-HangingLines {
    # Splits one line of text into lines no wider than $Width. Lines after the first start with
    # $Hang spaces. Runs of spaces inside the text are kept, so padded columns stay aligned. A
    # piece too long for a line (a path, a list with no spaces) is cut after a separator.
    param([string]$Text, [int]$Hang = 0, [int]$Width = $script:UiWidth)
    $out = [System.Collections.Generic.List[string]]::new()
    $t = ([string]$Text -replace "`t", '    ').TrimEnd()
    if ($t.Length -le $Width -or $Width -lt 1) { $out.Add($t); return $out }
    $Hang = [Math]::Max(0, [Math]::Min($Hang, $Width - 24))
    # text indented by nearly the whole width: pull it back so there is room to wrap
    $lw = $t.Length - $t.TrimStart().Length
    if ($lw -gt [Math]::Max(0, $Width - 24)) { $t = (' ' * [Math]::Max(0, $Width - 24)) + $t.TrimStart(); if ($t.Length -le $Width) { $out.Add($t); return $out } }
    $pad = ' ' * $Hang; $seps = [char[]]'\/,;=|'
    $cur = ''; $started = $false
    foreach ($m in [regex]::Matches($t, '(\s*)(\S+)')) {
        $ws = $m.Groups[1].Value; $w = $m.Groups[2].Value; $tok = 0
        if (-not $started) { $cur = $ws + $w; $tok = $ws.Length; $started = $true }
        elseif (($cur.Length + $ws.Length + $w.Length) -le $Width) { $cur += $ws + $w; continue }
        elseif ($w.Length -gt ($Width - $Hang)) { $tok = $cur.Length + $ws.Length; $cur += $ws + $w }
        else { $out.Add($cur.TrimEnd()); $cur = $pad + $w; continue }
        # $cur now ends in a piece that does not fit; $tok is where that piece starts
        while ($cur.Length -gt $Width) {
            $i = $cur.LastIndexOfAny($seps, $Width - 1)
            if ($i -ge ($tok + 3) -and $i -ge $Hang) { $cut = $i + 1 }
            elseif ($tok -gt $Hang -and $cur.Substring(0, $tok).Trim()) {
                # no good place to cut on this line: move the whole piece down and try again
                $out.Add($cur.Substring(0, $tok).TrimEnd()); $cur = $pad + $cur.Substring($tok).TrimStart(); $tok = $Hang; continue }
            else { $cut = $Width }
            if ($cut -gt 1 -and [char]::IsHighSurrogate($cur[$cut - 1])) { $cut-- }
            $out.Add($cur.Substring(0, $cut)); $cur = $pad + $cur.Substring($cut); $tok = $Hang
        }
    }
    if ($cur.Trim()) { $out.Add($cur.TrimEnd()) }
    return $out
}
function Reset-UiSpacing { param([switch]$AtGap) $script:Rm = @{ Prev = ''; Blank = $false; InBlock = $false; AtGap = [bool]$AtGap } }
function Write-UiBlank { if (-not $script:Rm.AtGap) { Write-Host '' }; Reset-UiSpacing -AtGap }
function Write-UiRule { Write-Host ($script:ui.Rule + ('-' * $script:UiWidth) + $script:ui.Reset) }
function Write-UiSection { param([string]$Text, [switch]$Legal)
    if (-not $script:Rm.AtGap) { Write-Host '' }
    Reset-UiSpacing
    $tag = if ($Legal) { $script:ui.Legal } else { $script:ui.Section }
    Write-Host ($tag + ' ' + $Text + ' ' + $script:ui.Reset); Write-UiRule }
function Write-UiText { param([string]$T, [string]$I = '  ')
    Reset-UiSpacing
    foreach ($l in (Get-WrappedLines -Text $T -Width $script:UiWidth -Indent $I)) { Write-Host ($script:ui.Text + $l + $script:ui.Reset) } }
function Write-UiWarn { param([string]$T, [string]$I = '  ')
    Reset-UiSpacing
    foreach ($l in (Get-WrappedLines -Text $T -Width $script:UiWidth -Indent $I)) { Write-Host ($script:ui.Warn + $l + $script:ui.Reset) } }
function Write-UiCaption { param([string]$T) Reset-UiSpacing; Write-Host ($script:ui.Dim + '  ' + $T + $script:ui.Reset) }
function Write-UiCmd { param([string]$T) Reset-UiSpacing; Write-Host ($script:ui.Cmd + '  ' + $T + $script:ui.Reset) }
function Write-UiParam { param([string]$Flag, [string]$Desc)
    $col = 26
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
    Reset-UiSpacing -AtGap
}
function Read-UiTyped { param([string]$Prompt, [string]$PromptStyle, [ConsoleColor]$TypedColor, [switch]$Secret)
    # Shows the prompt in its own colour, then reads a line. What the operator types (or the
    # asterisks standing in for a password) is shown in $TypedColor. Plain when colour is off.
    Reset-UiSpacing
    $noTerm = "A prompt needs an answer, but this run has no terminal to type it in: $($Prompt.Trim()). " + $(if ($Prompt -match 'Type YES') { 'Add -Yes to confirm without a prompt' } else { 'Run it from an interactive terminal (passwords are only ever asked at prompts)' + $(if ($Mode -in 'SSH','WinRM' -and -not $script:Supplied.Contains('ImportFleet')) { ', or use -Mode Stage' } else { '' }) }) + '. Nothing was changed.'
    $redirected = $false; try { $redirected = [Console]::IsInputRedirected } catch { }
    if ($redirected -and $Host.Name -eq 'ConsoleHost') { Stop-Run $noTerm 'secrets' }
    try {
        if (-not $script:ui.Reset -or $Host.Name -ne 'ConsoleHost') {
            if ($Secret) { return (Read-Host -AsSecureString $Prompt) } else { return (Read-Host $Prompt) } }
        Write-Host ($PromptStyle + $Prompt + ': ' + $script:ui.Reset) -NoNewline
        try { [Console]::ForegroundColor = $TypedColor } catch { }
        try { if ($Secret) { return (Read-Host -AsSecureString) } else { return (Read-Host) } }
        finally { try { [Console]::ResetColor() } catch { } }
    } catch [System.Management.Automation.PSInvalidOperationException] { Write-Host ''; Stop-Run $noTerm 'secrets' }   # pwsh -NonInteractive
}
function Read-UiSecret  { param([string]$Prompt) Read-UiTyped -Prompt $Prompt -PromptStyle $script:ui.Prompt -TypedColor DarkGray -Secret }
function Read-UiConfirm { param([string]$Prompt) Read-UiTyped -Prompt $Prompt -PromptStyle $script:ui.Warn -TypedColor White }
function Read-UiCredential { param([string]$Message)
    # Replaces Get-Credential so the account prompt follows the same colours as the others.
    Reset-UiSpacing
    Write-Host ($script:ui.Prompt + '  ' + $Message + $script:ui.Reset)
    $u = ([string](Read-UiTyped -Prompt '    User name (DOMAIN\user)' -PromptStyle $script:ui.Prompt -TypedColor White)).Trim()
    if (-not $u) { Stop-Run 'No user name was entered for the connector sign-in.' 'secrets' }
    $p = Read-UiSecret "    Password for $u"
    if ($p.Length -eq 0) { Stop-Run "Empty password for $u." 'secrets' }
    return [pscredential]::new($u, $p) }
function Write-RemoteLine { param([string]$Line)
    # Output relayed from a connector arrives as plain text. Here it is coloured by what it says,
    # wrapped to the divider width (later lines indented under the text they continue), and
    # spaced: one blank line around each framed block, never two in a row. The logs on the
    # connector and their copies keep the original unwrapped lines.
    $t = ((Protect-Text ([string]$Line)) -replace "`t", '    ').TrimEnd()
    $st = $script:Rm
    if ($t -eq '') { $st.Blank = $true; return }
    $w = $script:UiWidth - 4
    $lead = $t.Length - $t.TrimStart().Length
    $c = $script:ui.Text
    if     ($t -match 'UNSUPPORTED - provided|Omnissa nor the author is liable') { $c = $script:ui.Notice }
    elseif ($t -match '\[(ERROR|FAIL\w*|FATAL)\s*\]')                         { $c = $script:ui.Warn }
    elseif ($t -match '^\s*(ERROR|FATAL)\b|^At \S.*:\d+ char:\d+|^\s*\+ (CategoryInfo|FullyQualifiedErrorId)\s*:') { $c = $script:ui.Warn }
    elseif ($t -match '\[WARN\w*\s*\]')                                       { $c = $script:ui.Caution }
    elseif ($t -match '\[OK\s*\]|^\s*Result\s*:\s*SUCCESS')                  { $c = $script:ui.Ok }
    elseif ($t -match '^\s*Result\s*:')                                       { $c = $script:ui.Warn }
    elseif ($t -match '^\s*={5,} \S.* ={5,}$')                                 { $c = $script:ui.Info }
    elseif ($t -match '^\s*[=-]{20,}$')                                        { $c = $script:ui.Rule }
    $kind = 'text'; $hang = $lead + 2; $gap = $false
    if ($c -eq $script:ui.Notice -and $t -match 'UNSUPPORTED - provided|Omnissa nor the author is liable') {
        $kind = 'notice'; $t = $t.TrimStart(); $hang = 0
    }
    elseif ($t -match '^(\s*)([=-])\2{19,}$') {
        # a divider: never wider than the space there is
        $ch = [string]$Matches[2]
        if ($t.Length -gt $w) { $t = (' ' * $lead) + ($ch * [Math]::Max(20, $w - $lead)) }
        if ($ch -eq '=') {
            if ($st.InBlock) { $kind = 'close'; $st.InBlock = $false } else { $kind = 'open'; $gap = $true; $st.InBlock = $true }
        } else { $kind = 'rule'; if (-not $st.InBlock) { $gap = $true; $st.InBlock = $true } }
    }
    elseif ($t -match '^(\s*)(={5,}) (\S.*?) (={5,})$') {
        # a titled divider opens a block
        $kind = 'banner'; $gap = $true; $st.InBlock = $true
        if ($t.Length -gt $w) {
            $title = [string]$Matches[3]
            $side = [Math]::Max(3, [int][Math]::Floor(($w - $lead - $title.Length - 2) / 2))
            $t = (' ' * $lead) + ('=' * $side) + ' ' + $title + ' ' + ('=' * $side)
        }
    }
    elseif ($t -match '^(\s*)\[(?:\d{4}-\d\d-\d\d[ T])?(\d\d:\d\d:\d\d)(?:[.,]\d+)?\] \[([A-Za-z]+)\s*\] ?(.*)$') {
        # a log line: show the time without the date, and continue under the message
        $kind = 'log'; $st.InBlock = $false
        $p = '{0}[{1}] [{2,-5}] ' -f $Matches[1], $Matches[2], $Matches[3]
        $t = $p + $Matches[4]; $hang = $p.Length
    }
    elseif ($t -match '^(\s*\S[^:]{0,26}: +)\S') { $hang = $Matches[1].Length }   # "Name : value" continues under the value
    if ($kind -eq 'log' -and $st.Prev -eq 'text') { $gap = $true }   # back to timed lines after a tool's own output
    if (($gap -or $st.Blank -or $st.Prev -eq 'close') -and -not $st.AtGap) { Write-Host '' }
    foreach ($l in (Get-HangingLines -Text $t -Hang $hang -Width $w)) { Write-Host ('    ' + $c + $l + $script:ui.Reset) }
    $st.Prev = $kind; $st.Blank = $false; $st.AtGap = $false }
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
    Reset-UiSpacing
    Show-Disclaimer
    Write-UiSection 'SYNOPSIS'
    Write-UiText 'Upgrades Omnissa Access Connectors one at a time per tenant, to the version of the installer named in the fleet file, and stops if a connector is not healthy afterwards. When the fleet file names a patch folder (JavaPatchDir) it also applies the hotfix in it (the Java4Shell patch, HW-283446) after the install: on the versions upgrade-paths.psd1 lists it for, or after every install of the current generation when that file is missing.'
    Write-UiText 'On connectors with the Kerberos Auth service and a PFX, an upgrade ends by putting the PFX certificate back on that service and checking that it is the one served: the vendor installer does not carry it through an upgrade and makes a certificate of its own. (Proven inside one real upgrade; -Mode RepairCertificate uses the same routine.)'
    Write-UiSection 'DESCRIPTION'
    Write-UiText 'Reads a fleet file (.psd1) listing tenants and their connectors. For each connector it copies the installer, the tenant config file, the trust certificates, the Kerberos PFX and the patch to local disk on the connector, then runs Invoke-ConnectorUpgradeLocal.ps1 there. That helper runs Install-AccessConnector.ps1, the vendor patch script and a health check.'
    Write-UiText 'Passwords are asked once per tenant at hidden prompts. In SSH mode they travel inside the SSH session on standard input; they are never placed on a command line by this script, in the fleet file or in a log. (The vendor installer itself receives them on its own command line on the connector and records them, base64-encoded, in its own log; that is an installer limitation. This tool replaces them with asterisks in that log after every install. A connector whose event log would keep them is refused: see NOTES.)'
    Write-UiText 'Before anything is asked, an upgrade or dry run over SSH and the two repair modes check the SSH sign-in on every selected connector. When one fails, the run stops there with exit code 1: each failing connector is named with SSH''s own reason and, when that reason suggests one, a hint; nothing is changed and no password is asked.'
    Write-UiSection 'INSTALLER SETTINGS FROM THE FLEET FILE'
    Write-UiText 'Besides the services, certificates, service account and syslog target, a fleet entry can set the install folder (InstallDir), FIPS mode (EnableFips), the four service ports (DirectorySyncPort, UserAuthPort, KerberosAuthPort, VirtualAppPort) and an outbound proxy (ProxyHost, ProxyPort, ProxyUser, NonProxyHosts). They are checked before any connector is contacted and shown in the plan. When ProxyUser is set, the proxy password is asked at run time with the others. A misspelt setting is named in a note.'
    Write-UiSection 'OLDER CONNECTORS AND UPGRADE PATHS'
    Write-UiText 'The supported upgrade paths are data, in upgrade-paths.psd1 beside this script: which installed versions each installer upgrades in place, which versions the hotfix in JavaPatchDir is for, and the last connector version an on-premises Access release supports. Edit it when the vendor publishes a release. Without it, paths are not checked and the hotfix is applied after every install of the current generation (never on the earlier generation), as in earlier releases; -ForceUninstallAndReinstall and StepInstallers then stop the run.'
    Write-UiText 'With the path data file, before YES, over SSH, and over WinRM with -ForceUninstallAndReinstall, the tool reads what is installed on each connector (read-only) and prints ROUTE: the version installed, the path to the group''s installer, how far this run gets and the ways on. A connector whose version has no listed direct upgrade to the group''s installer is refused, untouched, unless an in-between step can be taken.'
    Write-UiText 'Step by step: name the installers of the in-between versions under StepInstallers at the top of the fleet file. Each run takes one listed step per connector and ends with RUN AGAIN; run the same command again until the group''s installer is installed. An in-between step is not taken with -Parallel or -Mode Stage.'
    Write-UiText 'The tool does no Access console work, never restarts a server and never changes JAVA_HOME. It prints what the upgrade procedure recommends, and warns when a service account''s own JAVA_HOME would stop a service.'
    Write-UiText 'A run or a path above the on-premises limit in upgrade-paths.psd1 gets a warning: for on-premises Access, stop at that version. It never stops a run.'
    Write-UiSection 'BUILDING THE FLEET FILE FROM A SPREADSHEET'
    Write-UiText 'Instead of editing the fleet file by hand, fill in a copy of a template (fleet.example.xlsx or fleet.example.csv beside this script, saved under a name of your own: one row per connector, the Group column names the fleet entry) and convert it with -ImportFleet. It accepts .xlsx (first sheet) and .csv, .txt or .tsv saved by Excel in any regional setting. Every value is checked before anything is written; with -DryRun nothing is written. An existing fleet file is kept as a dated copy, and its top-level settings are carried over. Passwords never go in the spreadsheet: a column that looks like one is refused.'
    Write-UiText 'For connectors that are already installed, -Mode Discover reads their settings over SSH (read-only: nothing is copied to or changed on them) and writes a draft spreadsheet to complete and import. Hosts come from -Connector, or from the fleet file.'
    Write-UiSection 'WHICH FLEET FILE IS USED'
    Write-UiText 'So one shared folder can serve several machines, the fleet file is chosen in this order, first match wins: -FleetConfig; -Fleet <name>; fleet.<this computer name>.psd1; fleet.<this computer domain>.psd1; fleet.psd1. The plan shown before any change names the file in use and why.'
    Write-UiSection 'WHEN A TENANT''S FILES ARE IN ANOTHER COPY OF THE FOLDER'
    Write-UiText 'The installer, config file, certificates and PFX are looked for beside the folder this script is run from. When a tenant''s files are not there, the run stops before anything is contacted and the error names another copy of the folder that has them, with the cd command to use. Other copies are looked for on every mounted volume (macOS) or drive (Windows): at this folder''s own path, and at each path listed under StagingFolders in the fleet file.'
    Write-UiSection 'MODES'
    Write-UiParam 'SSH (default)' 'Runs from macOS, Linux or Windows using ssh and scp with key sign-in. Connectors without the Kerberos service: the installer runs as the SSH account. Kerberos connectors: it runs on the connector as a one-time scheduled task under a domain admin account you are asked for (see -RunAsCredential), because only a full sign-in can rebuild the keytab.'
    Write-UiParam 'WinRM' 'Runs from Windows over PowerShell remoting with a domain credential per tenant. Kerberos connectors use the same scheduled task with that sign-in. (-Authentication CredSSP would run them directly instead, but it has never been tried with this tool: see -Authentication.) A sign-in that a connector refuses (a wrong user name or password, say) stops that tenant, and the run unless -ContinueOtherTenants, in a dry run too. On connectors with Kerberos Auth Service WinRM can fail with 0x80090322 (wrong principal); the run then names the likely cause, how to check it, and two ways on: SSH, or Microsoft''s spn_prefix value on this machine (docs/Troubleshooting.md). A run that selects such a group says so in a note before anything is asked.'
    Write-UiParam 'Stage' 'Copies everything and writes Run-Upgrade.cmd on each connector. You then sign in to the connector as a domain admin and run it, or schedule it with -Schedule on the helper. No passwords are asked here.'
    Write-UiParam 'Verify' 'Reports version, services and patch state for each connector over SSH. It installs nothing and changes no connector setting, but it takes the same staging folder step as Stage first (it makes the folder when it is missing, checks and locks it, and can refuse it), then copies only the helper script into it.'
    Write-UiParam 'RepairKeytab' 'Installs nothing. On each Kerberos connector, over SSH, the helper checks the keytab first, as the SSH account. Only where it is empty or missing does it run the vendor setupKerberos.ps1, as a one-time scheduled task under a domain admin account (this resets the connector''s Kerberos AD account password), then restart the Kerberos service. A connector whose keytab holds keys is left as it is and gets no task. The account is asked for once per tenant (or -RunAsCredential) and sent to each connector''s helper, which uses it only for that task. Use it when Verify shows keytab EMPTY. With -DryRun it changes nothing, and tests the account only where a real run would use it.'
    Write-UiParam 'Discover' 'Changes nothing and copies nothing to the connectors. Over SSH, reads each connector''s version, services, service account, syslog target, ports, proxy, install folder, FIPS mode, tenant and served Kerberos certificate, and writes a draft spreadsheet (CSV) for -ImportFleet. Only allow-listed settings leave the connector; the value of any other line, the secrets included, is never kept or sent. Hosts: -Connector (then -Tenant has no effect), else the fleet file (-Tenant filters).'
    Write-UiParam 'RepairCertificate' 'Installs nothing. On each Kerberos connector that has a PFX in the fleet file, over SSH, puts the PFX certificate on the Kerberos Auth service with the vendor installKerberosAuthService.bat -updateConfiguration, restarts that service and confirms it serves the certificate. A connector that already serves the PFX certificate is left as it is, unless -Reapply; only a certificate change cut short there earlier is undone first, which stops that service, puts back its configuration from before that change and starts it again. Use it when Verify shows a certificate made by the installer: the vendor installer does not carry a PFX certificate through an upgrade. Asks for the PFX password only. With -DryRun it tests the PFX and its password and changes nothing.'
    Write-UiSection 'PARAMETERS'
    Write-UiParam '-FleetConfig <path>' 'Fleet definition file, by path (a relative path is taken from the current folder). Overrides the automatic choice below.'
    Write-UiParam '-Fleet <name>' 'Use fleet.<name>.psd1 beside this script, for example -Fleet lab.'
    Write-UiParam '-Mode <name>' 'SSH (default), WinRM, Stage, Verify, RepairKeytab, RepairCertificate or Discover (see MODES). Any other value stops the run before anything is read or contacted, with exit code 1.'
    Write-UiParam '-Tenant <names>' 'Only these tenants (fleet order is kept).'
    Write-UiParam '-Connector <hosts>' 'Only these connector hosts. A host that is not in the fleet file, or is in a group that -Tenant leaves out, stops the run before any connector is contacted (Discover reads hosts that are not in it).'
    Write-UiParam '-DryRun' 'Stage, then run the installer pre-flight only. Nothing is installed. The pre-flight always runs, also on a connector a real run would skip (already on the installer version); the result then says that a real run would skip it. A dry run goes on to every selected connector after one fails, so that each gets its own result in the summary, unless the account or password itself was refused there: a WinRM sign-in the connector refused, a domain admin account that Windows refused when the run-as task was registered, or the service account the domain refused in the pre-flight (with an Install-AccessConnector.ps1 older than 1.6.0 on the connector, which cannot say whether it was refused, any failed pre-flight that checked the account against the domain counts as that). Then the group''s connectors not yet started are not tried, so that the password is not tried on each (it could lock the account); after a refused WinRM sign-in or task, those of the other groups are not tried either, unless -ContinueOtherTenants. With -Parallel every connector starts at once, so each tries the service account; a refused WinRM sign-in or task still leaves the connectors not yet started alone. Over SSH, and in the repair modes, a connector that fails the SSH sign-in check still stops the run before any connector is tried. A real run stops at the first connector that does not succeed, whatever the reason, and with -Parallel or -ParallelTenants a run-as task that cannot be started, for any reason, stops the connectors not yet started as a refused one does.'
    Write-UiParam '-ForceReinstall' 'Same version: uninstall then fresh install.'
    Write-UiParam '-ForceUninstallAndReinstall' 'For a connector that is OLDER than the group''s installer: uninstall it, then install the group''s installer fresh, with the settings and the configuration file of the fleet entry. Use it when the installed version has no supported direct upgrade to the installer and you do not want to upgrade in several steps. Nothing else of the old installation is kept. A Kerberos Auth connector needs a Pfx in its fleet entry. The tool never restarts a server: if the uninstall needs a restart, the run stops before the install. Restart the server and run again. One connector of an Access tenant per run (fleet entries that share a configuration file or a tenant URL count as one tenant); not with -Parallel or -ParallelTenants, and not with -Mode Stage. Over WinRM the sign-in is asked before YES, so that each connector is read first. A connector already on the installer''s version is left alone; that is -ForceReinstall. The tool has no rollback: take a snapshot of the server first.'
    Write-UiParam '-RemoveJava' 'Only with -ForceUninstallAndReinstall. After the connector is uninstalled, also uninstall a Java, JRE or OpenJDK program that is installed inside the connector''s own folder. A Java installed anywhere else is listed and left alone. The run says what it found. When no such program is found, nothing is removed and the connector''s OpenJDK folder is checked after the uninstall. Acts only in the run that uninstalls the connector. If the Java uninstall fails, the run warns and installs anyway.'
    Write-UiParam '-Reapply' 'RepairCertificate only: install the PFX certificate even when the connector already serves it, or when the certificate does not name the connector.'
    Write-UiParam '-SkipJavaPatch' 'Do not run the Java4Shell patch after the upgrade, even when the fleet file names its folder.'
    Write-UiParam '-SkipDomainCheck' 'Kerberos connectors only. Upgrade even when the sign-in used on the connector cannot query Active Directory. The upgrade then leaves an empty keytab, and Kerberos sign-in stays broken until setupKerberos.ps1 is run there by a domain admin.'
    Write-UiParam '-AllowPasswordsInEventLog' 'Do not refuse a connector whose event log would keep the passwords (see NOTES): one where the module logging policy records PowerShell command parameters, or the policy "Include command line in process creation events" records the vendor installer''s command line (event 4688). Off by default. Each such connector prints a WARN naming the policy, its result and both audit logs say the switch was used, and the run ends by naming those connectors: change the passwords afterwards. No effect on a connector where neither policy is on. SSH, WinRM, Stage and the repair modes.'
    Write-UiParam '-SshUser <name>' 'SSH account. Default: per connector in the fleet file, else administrator.'
    Write-UiParam '-SshKey <path>' 'SSH private key file. Default: your ssh configuration or agent.'
    Write-UiParam '-RemoteStageDir <p>' 'Folder on each connector. Default C:\ProgramData\AccessConnectorUpdate. A full path whose folder names hold only letters, digits, dot, dash and underscore (no spaces). A folder that is or holds a link (junction or symbolic link) is refused, whatever its name. Only a folder named AccessConnectorUpdate is locked to Administrators and SYSTEM, over SSH and WinRM alike, and refused when another account owns anything in it, or any account but Administrators and SYSTEM has an entry of its own there. Give a folder whose parent only administrators can change, as C:\ProgramData.'
    Write-UiParam '-Credential <cred>' 'WinRM only: one credential for every tenant. Default: asked per tenant.'
    Write-UiParam '-RunAsCredential <c>' 'Kerberos connectors: the domain admin account the upgrade runs under on each connector, as a one-time scheduled task, so the Kerberos keytab can be rebuilt. Default: asked per tenant in SSH mode; WinRM mode reuses its sign-in.'
    Write-UiParam '-Authentication <a>' 'WinRM only: Negotiate (default), Kerberos, CredSSP or Default. CredSSP has never been tried with this tool. It delegates your credentials to each connector; in Microsoft''s words, "CredSSP caches credentials on the remote server" and "You should enable CredSSP only in the most trusted environments."'
    Write-UiParam '-Parallel' 'Upgrade every selected connector at the same time. Fastest, but each tenant is fully offline while it runs and a failure cannot stop the others, except a WinRM sign-in that a connector refuses, or a run-as task that cannot be started on a Kerberos connector (in a dry run, only where Windows refuses the domain admin account): the connectors not yet started are then left alone. One difference: the first Kerberos connector under each domain admin account starts on its own, a few seconds before the others, which start only once its task has started there. Why: a mistyped password tried on many connectors at once counts as many failed sign-ins and can lock the account out; tried once first, it costs one failed sign-in. If that first connector ends before it gets to its task, or, in a dry run, its task is not started for a reason of that server''s own, the next one is tried on its own too. Over WinRM without -RunAsCredential the account is the sign-in itself, which is already tried one connector at a time.'
    Write-UiParam '-ParallelTenants' 'Run tenants side by side, still one connector at a time inside each tenant, so every tenant with two or more connectors keeps one online. As with -Parallel, the first Kerberos connector under each domain admin account (typed for a tenant, or -RunAsCredential) starts on its own, a few seconds before the others: the same password tried in several tenants at once could lock the account out.'
    Write-UiParam '-ContinueOtherTenants' 'After a failure that stops a tenant, stop that tenant but carry on with the others. Default: stop everything. In a dry run only a refused account or password stops a tenant (see -DryRun), and there a service account the domain refused stops only its own tenant, with or without this switch. Ignored with -Parallel, except in the repair modes, which ignore -Parallel instead and run one connector at a time. Otherwise (one at a time or with -ParallelTenants), a -RunAsCredential that cannot start the task is tried once in each tenant.'
    Write-UiParam '-Yes' 'Do not ask for confirmation before changing connectors. A dry run asks none, so there it has no effect. The passwords are still asked at prompts.'
    Write-UiParam '-ImportFleet <file>' 'Check a spreadsheet (.xlsx, .csv, .txt, .tsv) and write the fleet file from it: -FleetConfig or -Fleet name it, else fleet.psd1. With -DryRun, check only. Replacing a file that holds groups asks for YES (or -Yes); the old one is kept as <file>.bak-<date>.'
    Write-UiParam '-ExportCsv <path>' 'Discover only: file or folder for the draft spreadsheet. Default fleet.discovered_<date>.csv beside this script; a folder gets that name in it. An existing file is never overwritten.'
    Write-UiParam '-AuditLog <path>' 'Append-only audit log (see LOGGING). File or folder: a folder gets connector-fleet-audit.log; missing folders are made. Default: none.'
    Write-UiParam '-ErrorLog <path>' 'Error log, appended (see LOGGING). File or folder: a folder gets connector-fleet-errors.log; missing folders are made. Default: none; errors are still shown on screen.'
    Write-UiParam '-Help' 'Show this help.'
    Write-UiSection 'EXAMPLES'
    Write-UiCaption '# Upgrade every connector in the fleet file over SSH, one at a time: it'
    Write-UiCaption '# shows the plan, checks the sign-in, asks YES, then asks the passwords'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1'
    Write-Host ''
    Write-UiCaption '# Report the state of every connector (no connector setting changed)'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -Mode Verify `'
    Write-UiCmd '    -SshKey ~/.ssh/connector_ed25519'
    Write-Host ''
    Write-UiCaption '# Pre-flight one tenant over SSH (nothing installed)'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun `'
    Write-UiCmd '    -SshKey ~/.ssh/connector_ed25519'
    Write-Host ''
    Write-UiCaption '# An old connector: see what would be uninstalled and lost (nothing changed)'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 `'
    Write-UiCmd '    -Connector connector1.example.local `'
    Write-UiCmd '    -ForceUninstallAndReinstall -DryRun'
    Write-Host ''
    Write-UiCaption '# An old connector, step by step: name the step installers under'
    Write-UiCaption '# StepInstallers in the fleet file; each run takes one step (RUN AGAIN)'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun'
    Write-Host ''
    Write-UiCaption '# Upgrade one tenant over SSH, with audit and error logs'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 `'
    Write-UiCmd '    -SshKey ~/.ssh/connector_ed25519 -AuditLog ./logs/ -ErrorLog ./logs/'
    Write-Host ''
    Write-UiCaption '# Unattended, from a scheduler (cron, Task Scheduler): Verify asks nothing,'
    Write-UiCaption '# and exits 1 when a connector cannot be read or its line is red'
    Write-UiCmd 'pwsh -NoProfile -NonInteractive -File ./Invoke-AccessConnectorUpgrade.ps1 `'
    Write-UiCmd '    -Mode Verify -SshKey ~/.ssh/connector_ed25519 `'
    Write-UiCmd '    -AuditLog ./logs/ -ErrorLog ./logs/'
    Write-Host ''
    Write-UiCaption '# Every connector of one tenant at once (tenant offline meanwhile)'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT2 -Parallel `'
    Write-UiCmd '    -SshKey ~/.ssh/connector_ed25519'
    Write-Host ''
    Write-UiCaption '# Use a named fleet file (fleet.lab.psd1) and report only'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -Fleet lab -Mode Verify'
    Write-Host ''
    Write-UiCaption '# Draft a spreadsheet from connectors already installed (read-only)'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -Mode Discover `'
    Write-UiCmd '    -Connector connector1.example.local,connector2.example.local'
    Write-Host ''
    Write-UiCaption '# Check a spreadsheet, then write fleet.psd1 from it'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx -DryRun'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx'
    Write-Host ''
    Write-UiCaption '# Dry run from Windows over WinRM (a tenant without Kerberos Auth)'
    Write-UiCmd '.\Invoke-AccessConnectorUpgrade.ps1 -Mode WinRM -Tenant TENANT2 -DryRun'
    Write-Host ''
    Write-UiCaption '# Stage only, then run Run-Upgrade.cmd on each connector yourself'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -Mode Stage -Tenant TENANT1'
    Write-Host ''
    Write-UiCaption '# Rebuild an empty Kerberos keytab (asks for a domain admin account)'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -Mode RepairKeytab -Tenant TENANT1 `'
    Write-UiCmd '    -SshKey ~/.ssh/connector_ed25519'
    Write-Host ''
    Write-UiCaption '# Put the PFX certificate back on the Kerberos service after an upgrade'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -Mode RepairCertificate `'
    Write-UiCmd '    -Tenant TENANT1 -SshKey ~/.ssh/connector_ed25519'
    Write-Host ''
    Write-UiCaption '# Upgrade where the connectors keep process command lines (event 4688)'
    Write-UiCaption '# and the policy cannot be lifted: accept that the Security log keeps'
    Write-UiCaption '# the passwords, then change them (see NOTES)'
    Write-UiCmd './Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 `'
    Write-UiCmd '    -SshKey ~/.ssh/connector_ed25519 -AllowPasswordsInEventLog'
    Write-Host ''
    Write-UiCaption '# The connectors that did not succeed in the latest run, from its summary'
    Write-UiCaption '# CSV (CentralLogRoot; FleetLogs beside this script when it is not set)'
    Write-UiCmd 'Get-ChildItem ./FleetLogs/ConnectorUpgrade_*.csv |'
    Write-UiCmd '    Sort-Object LastWriteTime | Select-Object -Last 1 | Import-Csv |'
    Write-UiCmd "    Where-Object Status -notin 'Success','DryRunPassed' |"
    Write-UiCmd '    Format-Table Tenant, Connector, Status, Message -Wrap'
    Write-UiSection 'OUTPUT'
    Write-UiText 'A per-connector line on screen, a summary grouped by tenant, a CSV (ConnectorUpgrade_<date>_<time>.csv: Tenant, Connector, Status, From, To, InstallerExit, PatchExit, Message), and each connector''s logs copied to the central log folder named in the fleet file (CentralLogRoot; FleetLogs beside this script when it is not set). Screen output is wrapped to the divider width; the logs keep the original unwrapped lines. Passwords are masked in the CSV as on screen. Exit code 0 when every selected connector succeeded, otherwise 1.'
    Write-UiText 'A connector that took an in-between step ends Success with RUN AGAIN in its message and its next step after its line in the summary (exit code 0 when nothing else failed). A connector whose uninstall needs a restart ends RestartNeeded.'
    Write-UiText '-ImportFleet writes the fleet file (and keeps a replaced one as <file>.bak-<date>); exit code 0 when it was written, or with -DryRun when the spreadsheet is usable, otherwise 1. -Mode Discover writes the draft spreadsheet; exit code 1 when any host could not be read.'
    Write-UiText '-Mode Verify: exit code 1 when a connector could not be read or its line is red (a service not running, the Kerberos keytab empty or missing, or, for a group with a Pfx, a certificate that is not a proper one), with an error-log entry for each red connector naming what is red. Yellow lines keep exit code 0: nothing installed; a Java process without the patch flag, on a version upgrade-paths.psd1 lists the hotfix for (any current-generation version when that file is missing); a service of the other connector generation still registered.'
    Write-UiSection 'LOGGING'
    Write-UiText 'Audit log (-AuditLog): one appended key=value line per run saying who ran what and the outcome, under a header line written once when the file is made. It names the accounts used on the connectors (accounts=, for example ssh:administrator,runas:EXAMPLE\admin; names only, never a password). Error log (-ErrorLog): the detail of each failure, appended; for an error the script did not expect, also its line, statement and call stack. Passwords are masked in all output and logs, including the vendor installer logs copied back from each connector, also where the white space inside one was changed (two spaces made one, a tab, a line break and an indent). A password shorter than 4 characters, or of only white space, is masked only in those installer logs, because anywhere else it cannot be told from ordinary text; and where the white space inside a password was changed, it is found only when it has 4 or more characters that are not white space.'
    Write-UiText 'In -Mode WinRM, each session that could not be opened also gets one line in the error log, marked [winrm], before the failure''s own entry: the error as PowerShell gave it, as key=value pairs (the connector, the -Authentication value used, the exception type, the transport error code and the HResult as number and 0x hex, WinRM''s own transport message, the error id, inner exceptions, and the error''s message on one line, which holds WinRM''s own text inside PowerShell''s "Connecting to remote server ..." sentence). It is there for a problem report, so that one WinRM failure can be told from another by more than its text. It is written only there, never on screen, and only in a run with -ErrorLog: use that switch in WinRM mode, to have the line when a session fails. The tool does not add the account''s name to the line. It does not remove a name that WinRM''s own text holds either, and the line always names the connector: replace host, domain and account names in it before you send it to anyone.'
    Write-UiText 'With -AuditLog every run writes its line, also a run refused before it starts (a wrong -Mode, or Windows PowerShell 5.1). An error the script did not expect ends with outcome=FAILED and stage=unexpected, and exit code 1; a run stopped by Ctrl+C still writes its line, with outcome=FAILED and stage=interrupted. -Help writes no log.'
    Write-UiText 'With -AllowPasswordsInEventLog the audit line has allowPasswordsInEventLog=True, and its detail names each connector where a policy below was on (passwordsInEventLog=); the helper''s audit line on such a connector names the policies.'
    Write-UiSection 'NOTES - PASSWORDS AND EVENT LOGS'
    Write-UiText 'The vendor installer takes the configuration file, PFX, service account and proxy passwords only on its command line. Two Windows policies on a connector keep them after the run: "Include command line in process creation events", which writes the command line of every new process to the Security event log (event 4688), and PowerShell module logging, which writes the parameters of the commands the helper uses to the PowerShell event log. Those logs are kept, are often forwarded to a central log, and nothing removes the passwords from them.'
    Write-UiText 'So by default the helper refuses an install or upgrade, a dry run too, before any password is read, on a connector where either policy is on: Blocked, or DryRunFailed in a dry run. Module logging also stops a certificate repair, and a keytab repair on a connector whose keytab is empty or missing: both give the helper a password. On any other connector a keytab repair ends before that check, with no password read (since 1.6.0).'
    Write-UiText 'That stops a run on connectors hardened to a baseline that turns on command lines in process creation events (for example the CIS Benchmarks and DISA STIGs for Windows Server) or PowerShell module logging; where a domain Group Policy sets it, so turning it off on the server is undone at the next policy refresh or not allowed by change control; and where the security team is alerted when it changes. There, have the policy lifted for the connectors during the run, or accept the record with -AllowPasswordsInEventLog and change the passwords afterwards (EXAMPLES).'
    Write-UiText '-Yes does not accept it: an unattended run with -Yes is still refused. Nor does -SkipDomainCheck, which is about the Kerberos keytab. The tool cannot see Sysmon or endpoint security software, which can record the same command line whatever this switch says.'
    Write-UiSection 'REQUIREMENTS'
    Write-UiText 'PowerShell 7 or later (pwsh) on the machine running this script; it refuses to start under Windows PowerShell 5.1. The connectors need only the Windows PowerShell 5.1 that Windows Server has. SSH, Stage, Verify and the repair modes need ssh and scp on the PATH and key sign-in to each connector; Discover needs ssh only. -ImportFleet needs neither. WinRM mode needs Windows and PowerShell remoting enabled on the connectors. The staging share must be readable from the machine running this script.'
    Write-UiSection 'ABOUT'
    Write-UiParam 'Name' "$($script:Name), the orchestrator of Access Connector Automated Upgrade"
    Write-UiParam 'Version' "$($script:Version), created 2026-11-21. Released together with Invoke-ConnectorUpgradeLocal.ps1, which carries the same version."
    Write-UiParam 'Author' 'The copyright holder named in the LICENSE file.'
    Write-UiParam 'Licence' 'MIT; see the LICENSE file.'
    Write-UiSection 'DOCUMENTATION'
    Write-UiText 'In this repository, from the folder above FleetDeploy:'
    Write-UiParam 'README.md' 'What the tool does, its status and a quick start.'
    Write-UiParam 'docs/Getting-Started.md' 'From nothing to a first upgrade, step by step (also as Getting-Started.pdf).'
    Write-UiParam 'docs/Command-Reference.md' 'Every mode and switch of the scripts.'
    Write-UiParam 'docs/Fleet-File-Reference.md' 'Every fleet file setting and spreadsheet column.'
    Write-UiParam 'docs/Troubleshooting.md' 'Messages, causes and fixes.'
    Write-UiParam 'docs/Security.md' 'Passwords, logs and what never to attach to a report.'
    Write-UiParam 'docs/AI-Guide.md' 'All of the documents in short, for an AI assistant that helps you run the tool.'
    Write-UiText 'Omnissa (www.omnissa.com): the Access Connector installation guide (silent mode chapter), KB 6001878 and advisory OMSA-2026-0003. Report a vulnerability in the connector itself to Omnissa Security Response (www.omnissa.com).'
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
    if (-not $S) { return '' }
    return [System.Net.NetworkCredential]::new('', $S).Password }
# The wrapper hands these passwords to the vendor installer inside one /v"..." argument and does
# not escape a double quote, so one would end that argument early, after the services are stopped:
# the properties after it (the service account, REBOOT=ReallySuppress, the MSI log) would be lost
# or mangled. Returns the message that stops the run, or '' when no password holds one.
function Get-QuotedSecretProblem { param([System.Collections.IDictionary]$Secrets, [string]$Tenant)
    $names = [ordered]@{ Cfg = 'configuration file'; Pfx = 'Kerberos PFX'; Svc = 'service account'; Proxy = 'proxy' }
    $bad = @(foreach ($k in $names.Keys) { if ($Secrets.Contains($k) -and $Secrets[$k] -and (ConvertTo-PlainText $Secrets[$k]).Contains('"')) { $names[$k] } })
    if ($bad.Count -eq 0) { return '' }
    $what = if ($bad.Count -eq 1) { "$($bad[0]) password for $Tenant contains" } else { (@($bad[0..($bad.Count - 2)]) -join ', ') + " and $($bad[-1]) passwords for $Tenant each contain" }
    return "The $what a double quote, which the installer's command line cannot carry. Nothing was changed." }
# The end of a run that -AllowPasswordsInEventLog let go on where an event log keeps the passwords:
# which connectors and logs, and which passwords to change. $Kept: objects with Host and Logs, as
# the helper's PasswordsInEventLog names them. Module logging also keeps the Windows password of
# the account a scheduled task ran as (Register-ScheduledTask -Password).
function Test-PasswordsInPowerShellLog { param($Result)
    # True when a helper's result says that the PowerShell event log (module logging) may keep the
    # passwords of its run: its field PasswordsInPowerShellLog, which the helper sets from its own
    # list of those logs before the result is masked (1.6.0). The log names in PasswordsInEventLog
    # are masked, so a password that is part of 'PowerShell event log' ('Shell', 'event') would hide
    # a test of the name (before 1.6.0 the advice read the name). A result without the field, from
    # a helper before 1.6.0 or where that log is not among them, is judged by the names, as before.
    if ($null -eq $Result) { return $false }
    $field = $Result.PSObject.Properties['PasswordsInPowerShellLog']
    if ($field) { return ($field.Value -eq $true) }
    $logs = $null; $named = $Result.PSObject.Properties['PasswordsInEventLog']; if ($named) { $logs = $named.Value }
    return [bool](@(@($logs) | Where-Object { [string]$_ -like 'PowerShell event log*' }).Count) }
function Get-PasswordChangeAdvice { param([object[]]$Kept)
    # $Kept: for each connector, Host, Logs (the event logs its result names) and PowerShellLog
    # (Test-PasswordsInPowerShellLog on its result), which adds the run-as account's password to
    # the advice; an entry without PowerShellLog is judged by its Logs.
    $lines = @(foreach ($k in $Kept) { '  ' + $k.Host + ': ' + (@($k.Logs) -join ', ') })
    $task = [bool](@($Kept | Where-Object {
        $said = $_.PSObject.Properties['PowerShellLog']
        if ($said) { $said.Value -eq $true } else { @(@($_.Logs) | Where-Object { [string]$_ -like 'PowerShell event log*' }).Count -gt 0 } }).Count)
    return ("-AllowPasswordsInEventLog: the passwords given to this run may be kept in an event log on $(@($Kept).Count) connector(s):`n" + ($lines -join "`n") + "`n" +
        'Change the passwords this run used, so that what those logs keep is of no use: the configuration file, PFX, service account and proxy passwords, as this run used them' +
        $(if ($task) { ', and the Windows password of the account a scheduled task ran as (-RunAsCredential, its prompt, or the WinRM sign-in), which the PowerShell event log keeps too.' } else { '.' })) }
function Resolve-LogPath { param([string]$Value, [string]$DefaultName)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    $v = $Value.Trim()
    if ((Test-Path -LiteralPath $v -PathType Container) -or $v.EndsWith([IO.Path]::DirectorySeparatorChar) -or $v.EndsWith('/')) { $v = Join-Path $v $DefaultName }
    $dir = Split-Path -Parent $v
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    return $v }
function Say { param([string]$Message, [string]$Level = 'INFO')
    # One timed line, wrapped to the divider width with later lines under the message. A message
    # may hold line breaks; each further line is shown under the message, keeping its own indent.
    $m = Protect-Text $Message
    $c = switch ($Level) { 'OK' { $script:ui.Ok } 'WARN' { $script:ui.Caution } 'ERROR' { $script:ui.Warn } default { $script:ui.Text } }
    # a blank line between output relayed from a connector and this script's own next line
    if (($script:Rm.Prev -or $script:Rm.Blank) -and -not $script:Rm.AtGap) { Write-Host '' }
    Reset-UiSpacing
    $prefix = '[{0}] [{1,-5}] ' -f (Get-Date -Format 'HH:mm:ss'), $Level
    $first = $true
    foreach ($para in (([string]$m).TrimEnd("`r", "`n") -split "`r?`n")) {
        if ($first) { $text = $prefix + $para; $hang = $prefix.Length; $first = $false }
        else {
            if (-not $para.Trim()) { Write-Host ''; continue }
            $lead = $para.Length - $para.TrimStart().Length
            $text = (' ' * $prefix.Length) + $para; $hang = $prefix.Length + $lead + $(if ($lead) { 2 } else { 0 })
        }
        foreach ($l in (Get-HangingLines -Text $text -Hang $hang)) { Write-Host ($c + $l + $script:ui.Reset) }
    }
}
function Write-ErrorEntry { param([string]$Message, [string]$Stage, [System.Management.Automation.ErrorRecord]$Record, [switch]$LogOnly)
    # -LogOnly: the error log only, for a failure the screen already shows in its own way
    $m = Protect-Text $Message
    if (-not $LogOnly) { Say $m 'ERROR' }
    if (-not $script:ErrorPath) { return }
    $stamp = (Get-Date).ToString('o')
    $m = (($m.Trim()) -replace ':\s*\r?\n\s*', ': ') -replace '\s*\r?\n\s*', ' | '   # one line in the log
    $lines = @("$stamp [ERROR]$(if ($Stage) { " [$Stage]" }) $m")
    if ($Record) {
        # each masked before it is trimmed or split into lines
        $lines += "$stamp [ERROR]   at line $($Record.InvocationInfo.ScriptLineNumber): " + (Protect-Text ([string]$Record.InvocationInfo.Line)).Trim()
        # where it was called from: function names, script paths and line numbers, no values
        if ($Record.ScriptStackTrace) { $lines += @(((Protect-Text ([string]$Record.ScriptStackTrace)) -split '\r?\n') | Where-Object { $_.Trim() } | ForEach-Object { "$stamp [TRACE]   " + $_.Trim() }) }
    }
    if (-not (Test-Path -LiteralPath $script:ErrorPath)) { Add-Content -LiteralPath $script:ErrorPath -Encoding utf8 -Value "# $($script:Name) error log - created $stamp" }
    Add-Content -LiteralPath $script:ErrorPath -Value $lines -Encoding utf8 }
function Add-AuditAccount { param([string]$Role, [string]$Name)
    # An account name for the audit line ('ssh:administrator', 'runas:EXAMPLE\admin'), once each.
    if ([string]::IsNullOrWhiteSpace($Name)) { return }
    $v = "${Role}:$($Name.Trim())"
    if (-not ($script:AuditAccounts | Where-Object { $_ -eq $v })) { $script:AuditAccounts.Add($v) } }
function Write-AuditEntry { param([ValidateSet('SUCCESS','FAILED')][string]$Outcome, [string]$Stage, [int]$Rows = -1, [string]$Detail)
    $script:RunConcluded = $true
    if (-not $script:AuditPath -or $script:AuditWritten) { return }
    $f = [ordered]@{ time=(Get-Date).ToString('o'); user=[Environment]::UserName; host=[Environment]::MachineName
        script=$script:Name; version=$script:Version; mode=$(if ($script:Supplied.Contains('ImportFleet')) { 'ImportFleet' } else { $Mode }); dryRun=[bool]$DryRun; outcome=$Outcome }
    if ($script:AllowPasswordsKept) { $f['allowPasswordsInEventLog'] = $true }
    if ($Stage) { $f['stage'] = $Stage }
    if ($Rows -ge 0) { $f['connectors'] = $Rows }
    # the names of the accounts used on the connectors, never a password
    if ($script:AuditAccounts.Count) { $f['accounts'] = Protect-Text (@($script:AuditAccounts) -join ',') }
    $f['durationSec'] = [math]::Round(((Get-Date) - $script:Started).TotalSeconds, 1)
    # 1.7.0: once upgrade-paths.psd1 has been looked for (SSH, WinRM, Stage, Verify), the detail ends
    # with the path data in force (paths=<newest Read>/<first 12 of its SHA-256>, or paths=none) and,
    # in an SSH or WinRM run with it, each planned connector's route (route=<host>:<kind>,...; unread
    # where none was worked out)
    $more = [System.Collections.Generic.List[string]]::new()
    if ($script:PathsAudit) { $more.Add([string]$script:PathsAudit) }
    if ($script:RoutePlan) {
        $kinds = @(foreach ($rx in @($script:RoutePlan)) {
            $rh = [string]$rx.Host; $rk = 'unread'
            if ($script:RouteOf -and $script:RouteOf.ContainsKey($rh.ToLowerInvariant())) { $rk = [string]$script:RouteOf[$rh.ToLowerInvariant()].Kind }
            "${rh}:$rk" })
        if ($kinds.Count) { $more.Add('route=' + ($kinds -join ',')) }
    }
    if ($more.Count) { $Detail = (@(@($Detail) + @($more) | Where-Object { $_ }) -join ' ') }
    # masked before its white space is folded
    if ($Detail) { $f['detail'] = ((Protect-Text $Detail) -replace '\s+', ' ').Trim() }
    $line = ($f.GetEnumerator() | ForEach-Object { $v = [string]$_.Value
        if ($v -match '[\s"]') { '{0}="{1}"' -f $_.Key, ($v -replace '"', "'") } else { '{0}={1}' -f $_.Key, $v } }) -join ' '
    if (-not (Test-Path -LiteralPath $script:AuditPath)) { Add-Content -LiteralPath $script:AuditPath -Encoding utf8 -Value ("# $($script:Name) audit log - append only - created " + (Get-Date).ToString('o')) }
    Add-Content -LiteralPath $script:AuditPath -Value $line -Encoding utf8
    $script:AuditWritten = $true }
function Stop-Run { param([string]$Message, [string]$Stage)
    Write-ErrorEntry $Message $Stage
    Write-AuditEntry -Outcome FAILED -Stage $Stage -Detail $Message
    exit 1 }

# ----------------------------------------------------------------- transport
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
function Show-SshErrors { param($Task, [string]$HostName)
    # ssh's own messages (cannot connect, key refused) arrive apart from the connector's output.
    if (-not $Task) { return }
    $text = ''
    # masked whole, before it is split into lines and each is trimmed and wrapped
    try { $text = Protect-Text ([string]$Task.GetAwaiter().GetResult()) } catch { return }
    foreach ($l in ($text -split "`r?`n")) {
        if ([string]::IsNullOrWhiteSpace($l) -or $l -match '^#< CLIXML|^<Objs ') { continue }
        foreach ($wl in (Get-HangingLines -Text ("ssh ($HostName): " + $l.Trim()) -Hang 4 -Width ($script:UiWidth - 4))) {
            Write-Host ('    ' + $script:ui.Warn + $wl + $script:ui.Reset) }
        Reset-UiSpacing
    }
}
function Get-SshBaseArgs {
    $a = @('-o','LogLevel=ERROR','-o','BatchMode=yes','-o','ConnectTimeout=15','-o','ServerAliveInterval=30','-o','StrictHostKeyChecking=accept-new')
    if ($SshKey) { $a += @('-i', $SshKey) }
    return $a }
function Get-SshTarget { param($Conn) "$($Conn.SshUser)@$($Conn.Host)" }
function ConvertFrom-RemoteErrorText { param([string]$Text)
    # The messages in what ssh passed on from standard error, one per line, trimmed: ssh's own
    # lines as they are, and the text of each error record Windows PowerShell sent as CLIXML (a
    # '#< CLIXML' line, then '<Objs ...>'), without the position lines PowerShell puts under an
    # error. Progress records and terminal colour codes are dropped. Each text is masked before
    # it is changed: ssh's own line as it came; the error elements of one '<Objs ...>' line once
    # they are decoded and put together, each on a line of its own (Windows PowerShell writes an
    # error one line to an element and wraps a long line, so a password can be split across two
    # elements). The CLIXML line itself is not masked, so that a password cannot break its markup.
    $esc = [string][char]27
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($l in ([string]$Text -split '\r\n|\r|\n')) {
        $t = ($l -replace "$esc\[[0-9;?]*[A-Za-z]", '').Trim()
        if (-not $t -or $t -eq '#< CLIXML') { continue }
        if ($t -notmatch '^<Objs ') { $t = ((Protect-Text $l) -replace "$esc\[[0-9;?]*[A-Za-z]", '').Trim(); if ($t) { $out.Add($t) }; continue }
        $rec = ''
        foreach ($m in [regex]::Matches($t, '<S S="Error">(.*?)</S>')) {
            $v = [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value)
            try { $v = [System.Xml.XmlConvert]::DecodeName($v) } catch { }
            $rec += $v
            if ($v -notmatch '[\r\n]$') { $rec += "`n" }
        }
        $rec = Protect-Text $rec
        foreach ($vl in (($rec -replace "$esc\[[0-9;?]*[A-Za-z]", '') -split '\r\n|\r|\n')) {
            $vt = $vl.Trim()
            if ($vt -and $vt -notmatch '^(At line:\d+ char:\d+|At \S.*:\d+ char:\d+|\+( |$))') { $out.Add($vt) }
        }
    }
    return $out.ToArray() }
function Invoke-SshPs { param($Conn, [string]$ScriptText, [int]$TimeoutSec = 0, [switch]$ViaInput)
    # Runs a short Windows PowerShell script on the connector, on its command line
    # (-EncodedCommand); nothing is sent on standard input. With -ViaInput the script goes on
    # standard input instead ('powershell -NoProfile -NonInteractive -Command -', as -Mode
    # Discover's does), for a script too long for a command line (cmd.exe takes 8191 characters):
    # it then runs as if typed, so it must be one block with no blank line inside it.
    # Returns ExitCode (ssh's own: 255 when ssh could not connect or sign in, otherwise the remote
    # one; $null when ssh could not be run or was stopped), Lines (standard output, CLIXML records
    # dropped, as before), Errors (standard error through ConvertFrom-RemoteErrorText: ssh's own
    # reason, or the remote error) and TimedOut. With -TimeoutSec, ssh is stopped after that long.
    $enc = $null; $stdinText = $null
    if ($ViaInput) { $stdinText = "`$ProgressPreference='SilentlyContinue'`n" + ($ScriptText -replace "`r`n", "`n").TrimEnd() + "`n`n`n" }
    else { $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes("`$ProgressPreference='SilentlyContinue';" + $ScriptText)) }
    $res = [pscustomobject]@{ ExitCode = $null; Lines = @(); Errors = @(); TimedOut = $false }
    $p = $null
    try {
        $psi = [System.Diagnostics.ProcessStartInfo]::new('ssh')
        foreach ($x in (Get-SshBaseArgs)) { $psi.ArgumentList.Add($x) }
        $psi.ArgumentList.Add((Get-SshTarget $Conn))
        if ($ViaInput) { $psi.ArgumentList.Add('powershell -NoProfile -NonInteractive -Command -'); $psi.StandardInputEncoding = [System.Text.UTF8Encoding]::new($false) }
        else { $psi.ArgumentList.Add("powershell -NoProfile -EncodedCommand $enc") }
        $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
        $p = [System.Diagnostics.Process]::Start($psi)
        $outTask = $p.StandardOutput.ReadToEndAsync(); $errTask = $p.StandardError.ReadToEndAsync()
        try { if ($ViaInput) { $p.StandardInput.Write($stdinText); $p.StandardInput.Flush() }; $p.StandardInput.Close() } catch { }
        if ($TimeoutSec -gt 0) {
            if (-not $p.WaitForExit($TimeoutSec * 1000)) { $res.TimedOut = $true; try { $p.Kill($true) } catch { }; try { $null = $p.WaitForExit(5000) } catch { } }
        } else { $p.WaitForExit() }
        $outText = ''; $errText = ''
        try { if ($outTask.Wait(10000)) { $outText = [string]$outTask.Result } } catch { }
        try { if ($errTask.Wait(10000)) { $errText = [string]$errTask.Result } } catch { }
        if (-not $res.TimedOut) { $res.ExitCode = $p.ExitCode }
        # the lines as PowerShell would have captured them: no empty line for the last line break
        $lines = [System.Collections.Generic.List[string]]::new()
        foreach ($l in ($outText -split '\r\n|\r|\n')) { $lines.Add($l) }
        if ($lines.Count -and $lines[$lines.Count - 1] -eq '') { $lines.RemoveAt($lines.Count - 1) }
        $res.Lines = @($lines | Where-Object { $_ -notmatch '^#< CLIXML|^<Objs ' })
        $errs = @(ConvertFrom-RemoteErrorText $errText)
        if ($res.TimedOut) { $errs = @("no answer within $TimeoutSec seconds") + $errs }
        $res.Errors = $errs
    } catch {
        $res.Errors = @('ssh could not be run: ' + ((Protect-Text ([string]$_.Exception.Message)) -replace '\s+', ' ').Trim())
    } finally { if ($p) { try { $p.Dispose() } catch { } } }
    return $res }
function Get-SshHint { param([string]$Reason, [string]$User, [string]$HostName, [string]$KeyFile)
    # A short hint for an SSH failure, chosen from ssh's own reason; '' when none fits. Used by
    # every report of an SSH failure: the first SSH step, the sign-in check before the prompts and
    # -Mode Discover. $KeyFile: the -SshKey of the run, if any.
    $r = [string]$Reason
    $u = if ($User) { $User } else { 'administrator' }
    $k = if ([string]$KeyFile -match '\s') { "'$KeyFile'" } else { [string]$KeyFile }
    # user@host for the test command, in single quotes when a shell would change it: zsh and bash
    # drop the backslash of a domain account (EXAMPLE\admin) that is not quoted
    $t = "$u@$HostName"
    if ($t -match '[\\\s''"]') { $t = "'" + ($t -replace "'", "'\''") + "'" }
    if ($r -match 'Too many authentication failures') {
        if ($KeyFile) { return 'too many keys were offered before the one named with -SshKey: set IdentitiesOnly yes for these hosts in the SSH settings file (Getting Started 4.7).' }
        return 'too many keys were offered: name the key with -SshKey, or set IdentitiesOnly for these hosts.' }
    if ($r -match 'Host key verification failed|REMOTE HOST IDENTIFICATION HAS CHANGED') {
        return "the connector's host key changed: remove the old one with ssh-keygen -R $HostName and check the new one (Getting Started 4.6)." }
    if ($r -match 'Permission denied') {
        # The server gives the same answer for an account that does not exist there and for a key
        # it does not accept, so the hint names both. The test command comes last, with nothing
        # after it, so that it can be copied as shown.
        $why = "the connector refused the sign-in for ${u}: the account does not exist there, or its key was not accepted; SSH does not say which. Check the account name (SshUser in the fleet file, or -SshUser)"
        $tell = "An 'Invalid user' line in the connector's OpenSSH/Operational event log means the account does not exist."
        if ($KeyFile) { return "$why and that the public key of $k is authorised for it on the connector (Getting Started 4.4). $tell Test by hand: ssh -i $k $t hostname" }
        return "$why and that its key is authorised on the connector (Getting Started 4.4); name the key with -SshKey <file>, or with an IdentityFile line for these hosts in the SSH settings file (Getting Started 4.7). $tell Test by hand: ssh $t hostname" }
    if ($r -match 'Could not resolve hostname') { return 'the name does not resolve from this machine.' }
    if ($r -match 'Connection timed out|Operation timed out|Connection refused|No route to host') {
        $port = if ($r -match '\bport (\d+)\b') { $Matches[1] } else { '22' }
        return "port $port is not reachable from this machine (firewall, or OpenSSH Server not running)." }
    return '' }
function Add-SshHint { param([string]$Message, [string]$Hint)
    # '<message>. Hint: <hint>', or the message alone when there is no hint
    if (-not $Hint) { return $Message }
    $m = $Message.TrimEnd()
    return $m + $(if ($m -match '[.!?]$') { '' } else { '.' }) + ' Hint: ' + $Hint }
function Get-SshStepError { param($Conn, $Result, [string]$What, [string]$KeyFile, [string]$SignedInEnd)
    # One line, masked, for an Invoke-SshPs step that did not work, told apart by what came back
    # on standard output:
    # - nothing, and ssh could not be run, ended with exit code 255 or ran out of time: ssh did not
    #   connect or sign in. 'cannot reach <host> over SSH: <ssh's own reason>', with a hint when
    #   the reason suggests one.
    # - the step's own success line ('ok', 'signin-ok'), but ssh still failed (the session dropped
    #   after the script had finished, say): 'signed in to <host> over SSH and the step answered,
    #   but ssh then ended with exit code <n>: <reason>', or '... but the session did not end
    #   within <n> seconds'.
    # - anything else: ssh signed in and the script failed. 'signed in to <host> over SSH, but
    #   could not <What>: <the remote error>', then $SignedInEnd when it is given (after a full
    #   stop, once the line is masked; Send-PayloadSsh: ' Nothing was copied.'). The case is known
    #   here, so the caller need not read it from the masked line, where a password that is one of
    #   its words ('signed', 'could') would hide it (before 1.6.0 Send-PayloadSsh matched the line).
    $h = [string]$Conn.Host
    $marks = @('ok', 'signin-ok')
    # each line masked before it is trimmed, joined and cut to 500 characters
    $lines = @(@($Result.Lines) | ForEach-Object { (Protect-Text ([string]$_)).Trim() } | Where-Object { $_ })
    # each line once (a script that fails the same way for each of several folders repeats itself)
    $seen = [System.Collections.Generic.HashSet[string]]::new()
    $out = @($lines | Where-Object { $_ -notin $marks -and $seen.Add($_) })
    $errs = @(@($Result.Errors) | ForEach-Object { (Protect-Text ([string]$_)).Trim() } | Where-Object { $_ -and $seen.Add($_) })
    $answered = @($lines | Where-Object { $_ -in $marks }).Count -gt 0
    $notRun = ($null -eq $Result.ExitCode) -and (-not $Result.TimedOut)
    if ($notRun -or ((($Result.TimedOut) -or ($Result.ExitCode -eq 255)) -and ($lines.Count -eq 0))) {
        $why = $errs -join ' / '
        if (-not $why) { $why = $(if ($null -ne $Result.ExitCode) { "ssh ended with exit code $($Result.ExitCode) and gave no reason" } else { 'ssh gave no reason' }) }
        if ($why.Length -gt 500) { $why = $why.Substring(0, 500) + ' ...' }
        $msg = Add-SshHint "cannot reach $h over SSH: $why" (Get-SshHint -Reason $why -User ([string]$Conn.SshUser) -HostName $h -KeyFile $KeyFile)
    } elseif ($answered) {
        # Invoke-SshPs puts 'no answer within <n> seconds' first after a timeout: not so here
        $limit = ''
        $rest = @(foreach ($e in @($errs + $out)) { if ($e -match '^no answer within (\d+) seconds$') { $limit = $Matches[1] } else { $e } })
        $why = $rest -join ' / '
        if ($why.Length -gt 500) { $why = $why.Substring(0, 500) + ' ...' }
        if ($Result.TimedOut) {
            $msg = "signed in to $h over SSH and the step answered, but the session did not end " + $(if ($limit) { "within $limit seconds" } else { 'in the time allowed' }) + $(if ($why) { ": $why" } else { '' })
        } else {
            $msg = "signed in to $h over SSH and the step answered, but ssh then ended with exit code $($Result.ExitCode)" + $(if ($why) { ": $why" } else { ' and gave no reason' })
        }
    } else {
        $detail = @($errs + $out) -join ' / '
        if ($detail.Length -gt 500) { $detail = $detail.Substring(0, 500) + ' ...' }
        if (-not $detail) { $detail = "the connector did not confirm it (exit code $($Result.ExitCode))" }
        $msg = "signed in to $h over SSH, but could not ${What}: $detail"
        if ($SignedInEnd) {
            $msg = (Protect-Text $msg).TrimEnd()
            if ($msg -notmatch '[.!?]$') { $msg += '.' }
            return ($msg + $SignedInEnd)
        }
    }
    return (Protect-Text $msg) }
function Test-SshSignInCheckNeeded { param([string]$Mode)
    # True for the modes that check the SSH sign-in on every selected connector right after the
    # plan, before YES and before any password or account is asked: the ones that go on to ask
    # (an upgrade or dry run over SSH, and the two repair modes). WinRM signs in its own way;
    # Stage and Verify ask nothing; Discover and -ImportFleet end before this point.
    return ($Mode -in 'SSH','RepairKeytab','RepairCertificate') }
function Test-WinRMSignInRefused { param($Failure)
    # True when a WinRM session (New-PSSession) could not be opened because the connector refused
    # the sign-in: access denied, a logon failure (a wrong user name or password), an account
    # that is locked out, disabled or has an expired password, or credentials Negotiate cannot use
    # (SEC_E_NO_CREDENTIALS, 0x8009030E, "A specified logon session does not exist": seen with an
    # account that does not exist). False when the connector was not reached (name, network,
    # firewall, WinRM not listening) and for anything else. $Failure is an ErrorRecord, an
    # exception or a message.
    if ($null -eq $Failure) { return $false }
    # 0x8009030E as a signed 32-bit HRESULT (-2146893042) and as the same bits read unsigned
    # (2148074254), which never matches a signed 32-bit ErrorCode or HResult. On 2026-12-12 the
    # refused sign-in's ErrorCode was 1312, not in this list: its words made it count.
    $codes = @(5, 1326, 1327, 1330, 1331, 1907, 1909, -2146893042, 2148074254)
    $words = 'access is denied|access denied|logon failure|logon attempt failed|user name or password is incorrect|unknown user name or bad password|account is currently locked out|referenced account is currently locked|account is currently disabled|password has expired|password must be changed|logon session does not exist|0x8009030e'
    # Not matched: 'credentials are not valid on the target server, or if the server identity could
    # not be verified', the general ending of Negotiate errors, which a server-identity fault
    # (a connector not properly reached) gives as well.
    $texts = [System.Collections.Generic.List[string]]::new()
    $ex = $null
    if ($Failure -is [System.Management.Automation.ErrorRecord]) {
        if ([string]$Failure.FullyQualifiedErrorId -match '^(AccessDenied|LogonFailure)\b') { return $true }
        if ($Failure.ErrorDetails -and $Failure.ErrorDetails.Message) { $texts.Add([string]$Failure.ErrorDetails.Message) }
        $ex = $Failure.Exception
    }
    elseif ($Failure -is [System.Exception]) { $ex = $Failure }
    else { $texts.Add([string]$Failure) }
    for ($i = 0; $ex -and $i -lt 10; $i++) {
        if ($ex -is [System.Management.Automation.Remoting.PSRemotingTransportException] -and ([long]$ex.ErrorCode -in $codes)) { return $true }
        if ([long]$ex.HResult -eq -2146893042) { return $true }
        $texts.Add([string]$ex.Message)
        $ex = $ex.InnerException
    }
    foreach ($t in $texts) { if ($t -match $words) { return $true } }
    return $false }
function Test-WinRMWrongPrincipal { param($Failure)
    # True when a WinRM session (New-PSSession) could not be opened because of SEC_E_WRONG_PRINCIPAL
    # (0x80090322): Kerberos made the ticket for an account other than the one the connector's
    # WinRM service runs as (the computer). Seen on 2026-12-09 on connectors with Kerberos Auth
    # Service: the vendor's Kerberos set-up maps HTTP/<host>, the name WinRM asks a ticket for, to
    # an Active Directory user account of its own. Not a refused sign-in: no account or password
    # was refused; the connector did not get as far as judging the account. (Seen on 2026-12-12:
    # the domain controller issued the ticket, so it had accepted the account, and the connector
    # could not decrypt it: Kerberos event 4, KRB_AP_ERR_MODIFIED, on the admin machine. There the
    # exception's ErrorCode was WinRM's own 0x8033809D, so the error was known by the code in
    # WinRM's text.) $Failure is an ErrorRecord, an exception or a message.
    if ($null -eq $Failure) { return $false }
    # 0x80090322 as a signed 32-bit HRESULT (-2146893022) and as the same bits read unsigned
    # (2148074274), which never matches a signed 32-bit ErrorCode or HResult
    $codes = @(-2146893022, 2148074274)
    $texts = [System.Collections.Generic.List[string]]::new()
    $ex = $null
    if ($Failure -is [System.Management.Automation.ErrorRecord]) {
        if ($Failure.ErrorDetails -and $Failure.ErrorDetails.Message) { $texts.Add([string]$Failure.ErrorDetails.Message) }
        $ex = $Failure.Exception
    }
    elseif ($Failure -is [System.Exception]) { $ex = $Failure }
    else { $texts.Add([string]$Failure) }
    for ($i = 0; $ex -and $i -lt 10; $i++) {
        if ($ex -is [System.Management.Automation.Remoting.PSRemotingTransportException] -and ([long]$ex.ErrorCode -in $codes)) { return $true }
        if ([long]$ex.HResult -in $codes) { return $true }
        $texts.Add([string]$ex.Message)
        $ex = $ex.InnerException
    }
    foreach ($t in $texts) { if ($t -match '0x80090322') { return $true } }
    return $false }
function Get-WinRMWrongPrincipalMessage { param([string]$HostName)
    # What a run says for 0x80090322 on a connector of a group with KerberosAuthService. The tool
    # knows only the error and the fleet entry, so the cause is given as the likely one, with the
    # check that shows it, then two ways on (wording approved by the owner on 2026-12-12): -Mode
    # SSH, or Microsoft's spn_prefix value (option 3 of its article on this error) set on the
    # machine that runs this script, so that WinRM asks for WSMAN/<host>, a name that belongs on the
    # connector's computer account (the five lab connectors' accounts held it; setspn -C -L shows
    # it). In the lab WinRM passed dry runs that way; a real upgrade over it is not yet proven.
    # docs/Troubleshooting.md has the check, the steps, what it costs and the undo.
    return ("WinRM could not sign in to $HostName by its name (0x80090322, wrong principal): Kerberos made the ticket " +
        "for another account. Likely cause: this connector's group has Kerberos Auth Service, and its set-up gives " +
        "the name HTTP/$HostName, the name WinRM asks for, to an Active Directory account of its own. To check, run " +
        "setspn -Q HTTP/$HostName on a domain machine: it names the account that holds the name. Use -Mode SSH for " +
        "this group, or set Microsoft's spn_prefix value on this machine so that WinRM asks for WSMAN/$HostName " +
        "instead (see docs/Troubleshooting.md). Nothing was changed on $HostName.") }
function Get-WinRMKerberosNote { param([string]$Group)
    # The plan note of -Mode WinRM for each selected group with Kerberos Auth Service: said before
    # YES and before any account or password is asked, in a dry run too, whatever the
    # -Authentication value. It stops nothing. What happens after a sign-in that fails depends on
    # the run (a dry run goes on to each connector, a real run stops at that connector and, unless
    # -ContinueOtherTenants, starts nothing more; -Parallel has started them all), so the note
    # says only what holds in each: every connector of the group that is tried fails at the
    # sign-in, the first contact with it, with nothing changed there. Its last sentence names the
    # two ways on at the strength each has (wording approved by the owner on 2026-12-12): SSH
    # works, and WinRM has passed dry runs only, with Microsoft's spn_prefix value set on the
    # machine that runs this script.
    return ("[note] -Mode WinRM: $Group has Kerberos Auth Service. WinRM may not be able to sign in to its connectors " +
        "by name (0x80090322): the Kerberos set-up can give the name WinRM asks for to an account of its own. If so, " +
        "each of its connectors the run tries fails at the sign-in, with nothing changed on it. -Mode SSH works for " +
        "such a group; WinRM has passed dry runs with Microsoft's spn_prefix value set on this machine (see " +
        "docs/Troubleshooting.md).") }
function Get-WinRMSignInReason { param($Failure)
    # The connector's own reason in a failed New-PSSession, for the screen, the row (summary and
    # CSV) and the failure's own error-log entry: without PowerShell's '[<host>] ' and
    # 'Connecting to remote server <host> failed with the following error message :' in front,
    # and without WinRM's general advice, the sentences in $advice below, each taken out
    # wherever it is, on its own, and only where it is there word for word (as a whole sentence,
    # in the same letter case, once white space is folded). Kept: everything else, such as the
    # error code and Windows' own reason, PowerShell's 'Other Possible Cause: ...' and the
    # Kerberos 'Possible causes are: ...' list. A text that is advice only is given as it is
    # (after the two prefixes). Masked before its white space is folded and before any sentence
    # is taken out, so that a password with two spaces, a tab or a line break in it is still
    # found, and one that is a word of the advice stays masked. Whether a sign-in was refused is
    # judged on the failure itself (Test-WinRMSignInRefused), and the error log's [winrm] line
    # keeps the whole text.
    $advice = @(
        'This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified.',
        'If you trust the server identity, add the server name to the TrustedHosts list, and then retry the request.',
        'If you trust the server identity, add the server name to the TrustedHosts list, and then try the request again.',
        'Use winrm.cmd to view or edit the TrustedHosts list.',
        'Note that computers in the TrustedHosts list might not be authenticated.',
        'For more information about how to edit the TrustedHosts list, run the following command: winrm help config.',
        'For more information, see the about_Remote_Troubleshooting Help topic.')
    $m = ''
    if ($Failure -is [System.Management.Automation.ErrorRecord]) { $m = $(if ($Failure.ErrorDetails -and $Failure.ErrorDetails.Message) { [string]$Failure.ErrorDetails.Message } else { [string]$Failure.Exception.Message }) }
    elseif ($Failure -is [System.Exception]) { $m = [string]$Failure.Message }
    else { $m = [string]$Failure }
    $m = ((Protect-Text $m) -replace '\s+', ' ').Trim()
    $m = $m -replace '^\[[^\]]+\]\s*', ''
    $m = ($m -replace '^Connecting to remote server \S+ failed with the following error message ?: ?', '').Trim()
    # each sentence with the one space before it, so that the folded text stays folded
    $short = $m
    foreach ($a in $advice) { $short = $short -creplace (' ?(?<!\S)' + [regex]::Escape($a) + '(?!\S)'), '' }
    $short = $short.Trim()
    if ($short) { return $short }
    return $m }
function Get-WinRMFailureDetail { param($Failure, [string]$HostName, [string]$Authentication)
    # The error a failed New-PSSession gave, as it was, in one line of key=value pairs for the
    # error log (values written as the audit line writes them; 'none' where there is none): the
    # connector, the -Authentication value the run used, the exception's full type name, its
    # transport error code (ErrorCode) and its HResult, each as the number and as 0x hex, its
    # transport message (TransportMessage, the text WinRM itself gave, which a transport
    # exception carries; 'none' for an exception without one), the error id
    # (FullyQualifiedErrorId), the type, codes and transport message of up to three inner
    # exceptions, and the exception's message with its white space folded (for New-PSSession,
    # WinRM's own text inside PowerShell's 'Connecting to remote server ...' sentence). Why: for
    # a refused sign-in, and for 0x80090322 on a group with Kerberos Auth, the run shows its own
    # message, and the row of any other failure keeps the text only, so without this line the
    # type, the codes, the transport message and the id are kept nowhere. The account and its
    # password are not given to it; the registered passwords are read only to mask each value.
    # $Failure is an ErrorRecord, an exception or a message.
    $pairs = [System.Collections.Generic.List[string]]::new()
    # Each value is masked before its white space is folded and a double quote in it is turned
    # into a single quote: after that, a password that holds a double quote would no longer be
    # found (Write-ErrorEntry masks the finished line once more). After the mask and before the
    # fold, every control character (\p{Cc}: a NUL, an escape and the like, not only white
    # space) becomes a space, so none reaches the log file. Seen on 2026-12-12: WinRM's
    # TransportMessage ended in white space and a NUL (U+0000), and without this the value
    # was written with a trailing space and the NUL inside its quotes.
    $add = { param([string]$Key, $Value)
        $v = (((Protect-Text ([string]$Value)) -replace '\p{Cc}', ' ') -replace '\s+', ' ').Trim()
        if (-not $v) { $v = 'none' }
        if ($v -match '[\s"]') { $pairs.Add(('{0}="{1}"' -f $Key, ($v -replace '"', "'"))) } else { $pairs.Add("$Key=$v") } }
    # A code as the number and as the eight hex digits Windows and its documents write it in.
    # Only a whole number in the signed 32-bit range gets both, also when it is given as a text
    # that reads back as that number (' 53 '). Anything else (a number outside that range, the
    # same bits read unsigned included, a number with a fraction, True, or a text such as '053',
    # '0x35' or 'E_FAIL 42') is written as it is, with no hex form: the cast would fail, or make
    # a number of it (2 of 2.5, 1 of True, 0 of an empty text) that the error did not give.
    $addCode = { param([string]$Key, $Code)
        $n = $null
        if ($null -ne $Code) { try { $n = [int]$Code; if ([string]$n -ne ([string]$Code).Trim()) { $n = $null } } catch { $n = $null } }
        if ($null -eq $n) { & $add $Key $Code; & $add ($Key + 'Hex') '' }
        else { & $add $Key $n; & $add ($Key + 'Hex') ('0x{0:X8}' -f $n) } }
    # one exception: its type, its ErrorCode (a transport exception has one, and so have some
    # others, a COM error for one), its HResult and its TransportMessage (a transport exception
    # has that property; it is empty, so 'none', when WinRM gave no text)
    $addException = { param([string]$Prefix, $One)
        & $add ($Prefix + 'type') $One.GetType().FullName
        & $addCode ($Prefix + 'code') $(if ($One.PSObject.Properties['ErrorCode']) { $One.ErrorCode })
        & $addCode ($Prefix + 'hresult') $One.HResult
        & $add ($Prefix + 'transport') $(if ($One.PSObject.Properties['TransportMessage']) { $One.TransportMessage }) }
    $ex = $null; $id = ''; $text = ''
    if ($Failure -is [System.Management.Automation.ErrorRecord]) { $ex = $Failure.Exception; $id = [string]$Failure.FullyQualifiedErrorId }
    elseif ($Failure -is [System.Exception]) { $ex = $Failure }
    else { $text = [string]$Failure }
    & $add 'host' $HostName
    & $add 'auth' $Authentication
    if ($ex) { $text = [string]$ex.Message; & $addException '' $ex }
    else { & $add 'type' ''; & $addCode 'code' $null; & $addCode 'hresult' $null; & $add 'transport' '' }
    & $add 'id' $id
    # inner exceptions: how many there are (counted to ten), then the first three
    $inner = @(); $next = $(if ($ex) { $ex.InnerException })
    for ($i = 0; $next -and $i -lt 10; $i++) { $inner += $next; $next = $next.InnerException }
    & $add 'inner' $inner.Count
    for ($i = 0; $i -lt $inner.Count -and $i -lt 3; $i++) { & $addException "inner$($i + 1)." $inner[$i] }
    & $add 'message' $text
    return ($pairs -join ' ') }
function Write-WinRMFailureDetail { param($Failure, [string]$HostName, [string]$Authentication)
    # Get-WinRMFailureDetail's line, to the error log only (stage 'winrm'): nothing on the screen,
    # nothing in the summary, and nothing at all in a run without -ErrorLog. It never throws: a
    # line that cannot be built or written must not change how the failed session itself ends.
    # 'Stop' here, whatever the caller's preference: a write that fails (Add-Content) is an error
    # that does not stop the command, and under 'Continue' it would pass the catch below and
    # reach the screen.
    $ErrorActionPreference = 'Stop'
    if (-not $script:ErrorPath) { return }
    try { Write-ErrorEntry (Get-WinRMFailureDetail -Failure $Failure -HostName $HostName -Authentication $Authentication) 'winrm' -LogOnly } catch { } }
function Copy-ScpTo { param($Conn, [string[]]$LocalFiles, [string]$RemoteDir)
    $dest = (Get-SshTarget $Conn) + ':' + ($RemoteDir -replace '\\', '/') + '/'
    & scp -q @(Get-SshBaseArgs) @LocalFiles $dest 2>$null
    if ($LASTEXITCODE -ne 0) { throw "scp to $($Conn.Host):$RemoteDir failed (exit $LASTEXITCODE)" } }
function Copy-ScpFrom { param($Conn, [string]$RemoteDir, [string]$LocalDir)
    $src = (Get-SshTarget $Conn) + ':' + ($RemoteDir -replace '\\', '/')
    & scp -q -r @(Get-SshBaseArgs) $src $LocalDir 2>$null
    return ($LASTEXITCODE -eq 0) }
function Invoke-SshRunner { param($Conn, [string]$RunnerArgs, [string[]]$StdinLines)
    # Runs the helper on the connector, feeding secrets on stdin, echoing output.
    $psi = [System.Diagnostics.ProcessStartInfo]::new('ssh')
    foreach ($x in (Get-SshBaseArgs)) { $psi.ArgumentList.Add($x) }
    $psi.ArgumentList.Add((Get-SshTarget $Conn))
    $psi.ArgumentList.Add("powershell -NoProfile -ExecutionPolicy Bypass -File $RemoteStageDir\Invoke-ConnectorUpgradeLocal.ps1 $RunnerArgs 2>&1")
    $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
    $p = [System.Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    foreach ($l in $StdinLines) { $p.StandardInput.WriteLine($l) }
    $p.StandardInput.Close()
    $json = $null
    while ($null -ne ($line = $p.StandardOutput.ReadLine())) {
        if ($line -match '^#< CLIXML|^<Objs ') { continue }
        if ($line.StartsWith('RESULT_JSON:')) { $json = $line.Substring(12); continue }
        Write-RemoteLine $line
    }
    $p.WaitForExit()
    Show-SshErrors -Task $errTask -HostName $Conn.Host
    $res = $null
    if ($json) { try { $res = $json | ConvertFrom-Json } catch { } }
    return [pscustomobject]@{ ExitCode = $p.ExitCode; Result = $res } }

# ------------------------------------------------------------ payload + jobs
function Get-Payload { param($T)
    # Local files for one tenant, grouped by remote sub-folder ('' = stage root).
    $root = $script:StagingRoot
    $p = [ordered]@{ '' = [System.Collections.Generic.List[string]]::new() }
    $p[''].Add((Join-Path $script:Here 'Invoke-ConnectorUpgradeLocal.ps1'))
    $p[''].Add((Join-Path $root $script:FleetData.InstallScript))
    $p[''].Add((Join-Path $root $T.ConfigFile))
    if ($T.Pfx) { $p[''].Add((Join-Path $root $T.Pfx)) }
    if ($T.TrustStore) {
        $p['TrustedCerts'] = [System.Collections.Generic.List[string]]::new()
        Get-ChildItem -LiteralPath (Join-Path $root $T.TrustStore) -File | Where-Object { $_.Extension -match '(?i)^\.(pem|cer|crt)$' } | ForEach-Object { $p['TrustedCerts'].Add($_.FullName) }
    }
    if (-not $SkipJavaPatch -and $script:FleetData.JavaPatchDir) {
        $p['Java4shellPatch'] = [System.Collections.Generic.List[string]]::new()
        Get-ChildItem -LiteralPath (Join-Path $root $script:FleetData.JavaPatchDir) -File | ForEach-Object { $p['Java4shellPatch'].Add($_.FullName) }
    }
    return $p }
function New-JobJson { param($T, $Route = $null)
    # $T: the effective tenant (Get-EffectiveTenant: for an in-between step its Installer is the step's
    # file); $Route: the connector's route, or $null (Stage, and runs without the path data).
    $isStep = ($null -ne $Route -and [string]$Route.Kind -eq 'step')
    # the group's installer version as the messages show it: from the route, else worked out here
    # from the path data; '' without the path data, which no step and no message then needs (a run
    # without it writes the 1.7.0 fields at their defaults)
    $target = ''
    if ($null -ne $Route) { $target = [string]$Route.Target }
    elseif ($script:PathData) { $target = Get-TargetDisplay -T $T -Data $script:PathData.Data }
    # -ForceUninstallAndReinstall (and -RemoveJava with it) only for a connector whose route before YES
    # is route B and that the run contacts: one ROUTE shows being uninstalled (Kind
    # uninstallreinstall), or one of route B's refusals, which the connector makes again itself and
    # only with the switch (without it the wrapper would take route A and could upgrade in place).
    # Never for any other route, nor for the route B refusals that are not contacted
    # ($script:PreStop: not read; the installer's version unknown), whatever the connector finds.
    # Without a route (no read before YES) as the switch says.
    $furJob = [bool]($ForceUninstallAndReinstall -and $Mode -in 'SSH','WinRM' -and ($null -eq $Route -or ($Route.RouteB -eq $true -and [string]$Route.Refusal -notin 'notread', 'noversion')))
    $job = [ordered]@{
        Installer = (Split-Path $T.Installer -Leaf); InstallerVersion = $T.InstallerVersion
        ExpectVersionPrefix = $T.ExpectVersionPrefix
        ConfigFile = (Split-Path $T.ConfigFile -Leaf)
        TrustStore = $(if ($T.TrustStore) { 'TrustedCerts' } else { $null })
        Pfx = $(if ($T.Pfx) { Split-Path $T.Pfx -Leaf } else { $null })
        Services = @($T.Services -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        ServiceAccount = $T.ServiceAccount; Syslog = $T.Syslog
        ForceReinstall = [bool]($ForceReinstall -or $T.ForceReinstall)
        DryRun = [bool]$DryRun; ApplyJavaPatch = [bool](-not $SkipJavaPatch -and $script:FleetData.JavaPatchDir)
        SkipDomainCheck = [bool]$SkipDomainCheck
        AllowPasswordsInEventLog = [bool]$AllowPasswordsInEventLog
        # installer settings passed through to Install-AccessConnector.ps1 (null = installer default)
        InstallDir = $(if ($T.InstallDir) { ([string]$T.InstallDir).TrimEnd('\') } else { $null })
        EnableFips = [bool]$T.EnableFips
        DirectorySyncPort = $T.DirectorySyncPort; UserAuthPort = $T.UserAuthPort
        KerberosAuthPort = $T.KerberosAuthPort; VirtualAppPort = $T.VirtualAppPort
        ProxyHost = $T.ProxyHost; ProxyPort = $T.ProxyPort; ProxyUser = $T.ProxyUser; NonProxyHosts = $T.NonProxyHosts
        # 1.7.0: the path data (null without it), the step this run takes toward the group's
        # installer, the two route switches, whether the entry states EnableFips at all, and
        # -SkipJavaPatch (for the reason a listed hotfix is not applied)
        UpgradePaths = $(if ($script:PathData) { $script:PathData.Data } else { $null })
        TargetVersion = $target
        StepVersion = $(if ($isStep) { [string]$Route.StepVersion } else { '' })
        NextStep = $(if ($isStep) { [string]$Route.NextStep } else { '' })
        StepCount = $(if ($isStep) { [int]$Route.StepCount } else { 0 })
        ForceUninstallAndReinstall = $furJob
        RemoveJava = [bool]($RemoveJava -and $furJob)
        FipsStated = [bool]($T -is [System.Collections.IDictionary] -and $T.Contains('EnableFips'))
        SkipJavaPatch = [bool]$SkipJavaPatch
    }
    $f = Join-Path ([IO.Path]::GetTempPath()) ("acjob_" + [guid]::NewGuid().ToString('N') + '.json')
    # deep enough for the path data (without -Depth, nested tables would be cut at depth 2)
    Set-Content -LiteralPath $f -Value ($job | ConvertTo-Json -Depth 8) -Encoding utf8
    return $f }
function Get-StageFolderScript {
    # The text of the helper's Protect-StageFolder, which makes the staging folder on the connector
    # and, for a folder named AccessConnectorUpdate, checks it and locks it to Administrators and
    # SYSTEM (Windows PowerShell 5.1). Both folder steps run it before anything is copied, over
    # SSH (Send-PayloadSsh) and over WinRM (Send-PayloadWinRM), and the helper runs it before a
    # run-as task or -Schedule. Read once per run from the helper beside this script, so that the
    # two cannot differ. Its blank and comment lines are left out: over SSH it goes on standard
    # input, where a blank line would end the block early.
    if (-not $script:StageFolderText) {
        $hp = Join-Path $script:Here 'Invoke-ConnectorUpgradeLocal.ps1'
        $tk = $null; $pe = $null; $fd = @()
        if (Test-Path -LiteralPath $hp) {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($hp, [ref]$tk, [ref]$pe)
            $fd = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Protect-StageFolder' }, $true))
        }
        if (@($pe).Count -or $fd.Count -ne 1) { throw "Protect-StageFolder was not found in ${hp}: use the two FleetDeploy scripts of one release together" }
        $script:StageFolderText = (@($fd[0].Extent.Text -split "`r?`n" | Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') }) -join "`n")
    }
    return $script:StageFolderText }
function Get-StageRunAs { param($T)
    # The group's run-as account, if this run has one: the staging folder step accepts what it owns.
    if ($T -and $T.Name -and $runAs -and $runAs[$T.Name]) { return [string]$runAs[$T.Name].User }
    return '' }
function Reset-StagedCopy { param($Conn)
    # scp may give a file it makes on the connector entries of its own, which the folder's lock
    # does not replace (Windows OpenSSH can set them from the file's mode on this machine; not yet
    # seen on a connector). So, in the tool's own folder, everything below it is reset to take
    # only the folder's lock once the copies are made, and the next run's check finds nothing of
    # the kind. Before that reset, nobody but Administrators and SYSTEM can add to the folder.
    if ((Split-Path -Leaf $RemoteStageDir) -ne 'AccessConnectorUpdate') { return }
    $r = Invoke-SshPs $Conn "`$null = & icacls.exe '$RemoteStageDir\*' /reset /T /C /L /Q 2>&1; if (`$LASTEXITCODE -eq 0) { 'ok' } else { 'icacls exit ' + `$LASTEXITCODE }"
    if ($r.ExitCode -ne 0 -or ($r.Lines -notcontains 'ok')) { throw (Get-SshStepError -Conn $Conn -Result $r -What "reset what was copied to $RemoteStageDir to the folder's lock" -KeyFile $SshKey) } }
function Send-PayloadSsh { param($Conn, $T, [switch]$RunnerOnly, [string[]]$Also = @())
    # First the staging folder, made and, for the tool's own folder, checked and locked by the
    # helper's Protect-StageFolder, as over WinRM. Its script goes to Windows PowerShell on standard
    # input (it is far too long for a command line) and answers on a line of its own. Nothing is
    # copied unless it answers 'ok'.
    $q = { param([string]$s) "'" + $s.Replace("'", "''") + "'" }
    $mark = 'STAGE_FOLDER: '
    $mk = "& {`n" + (Get-StageFolderScript) + "`n'$mark' + (Protect-StageFolder -Path " + (& $q $RemoteStageDir) + ' -RunAs ' + (& $q (Get-StageRunAs $T)) + ")`n}"
    $r = Invoke-SshPs $Conn $mk -ViaInput
    $ans = [string](@($r.Lines | ForEach-Object { [string]$_ } | Where-Object { $_.StartsWith($mark) }) | Select-Object -Last 1)
    # the answer masked before it is trimmed (Get-SshStepError masks the other lines first too)
    if ($ans) { $ans = (Protect-Text $ans.Substring($mark.Length)).Trim() }
    if ($ans -and $ans -ne 'ok') { throw (Protect-Text "signed in to $($Conn.Host) over SSH, but could not prepare ${RemoteStageDir}: $ans. Nothing was copied.") }
    if ($r.ExitCode -ne 0 -or $ans -ne 'ok') {
        $r.Lines = @($r.Lines | ForEach-Object { $l = [string]$_; if ($l.StartsWith($mark)) { (Protect-Text $l.Substring($mark.Length)).Trim() } else { $l } })
        throw (Get-SshStepError -Conn $Conn -Result $r -What "prepare $RemoteStageDir" -KeyFile $SshKey -SignedInEnd ' Nothing was copied.')
    }
    if ($RunnerOnly) { Copy-ScpTo $Conn (@((Join-Path $script:Here 'Invoke-ConnectorUpgradeLocal.ps1')) + @($Also)) $RemoteStageDir; Reset-StagedCopy $Conn; return }
    $payload = Get-Payload $T
    # The installer loads every file in TrustedCerts, so the folder must hold the group's current
    # certificates only: one removed from the staging folder, or left by another group, would be
    # trusted again. Emptied here, before the copy; 'ok' only when no file is left.
    if ($T.TrustStore) {
        $clr = "`$ErrorActionPreference='Stop'; `$d='$RemoteStageDir\TrustedCerts'; Get-ChildItem -LiteralPath `$d -File -Force | Remove-Item -Force; `$left=@(Get-ChildItem -LiteralPath `$d -File -Force); if(`$left.Count){'not removed: ' + ((`$left | ForEach-Object { `$_.Name }) -join ', ')}else{'ok'}"
        $r = Invoke-SshPs $Conn $clr
        if ($r.ExitCode -ne 0 -or ($r.Lines -notcontains 'ok')) { throw (Get-SshStepError -Conn $Conn -Result $r -What "empty $RemoteStageDir\TrustedCerts" -KeyFile $SshKey) }
    }
    foreach ($sub in $payload.Keys) {
        if ($payload[$sub].Count -eq 0) { continue }
        $dir = if ($sub) { "$RemoteStageDir\$sub" } else { $RemoteStageDir }
        Copy-ScpTo $Conn $payload[$sub].ToArray() $dir
    }
    # installer: large, so skip the copy when the same file is already there. A connector whose route
    # takes an in-between step gets that step's installer (1.7.0: Get-EffectiveTenant).
    $route = $null
    if ($script:RouteOf) { $route = $script:RouteOf[([string]$Conn.Host).ToLowerInvariant()] }
    $eff = $T; if ($null -ne $route) { $eff = Get-EffectiveTenant -T $T -Route $route }
    $inst = Join-Path $script:StagingRoot $eff.Installer
    $leaf = Split-Path $inst -Leaf
    if (-not $script:HashCache.ContainsKey($inst)) { Say "Hashing $leaf..."; $script:HashCache[$inst] = (Get-FileHash -LiteralPath $inst -Algorithm SHA256).Hash }
    $want = $script:HashCache[$inst]
    $chk = "`$f='$RemoteStageDir\$leaf'; if(Test-Path `$f){(Get-FileHash `$f -Algorithm SHA256).Hash}else{'absent'}"
    $have = (Invoke-SshPs $Conn $chk).Lines | Select-Object -Last 1
    if ($have -eq $want) { Say "$leaf already staged on $($Conn.Host) (hash matches)." }
    else {
        Say "Copying $leaf to $($Conn.Host) ($([math]::Round((Get-Item -LiteralPath $inst).Length/1MB)) MB)..."
        Copy-ScpTo $Conn @($inst) $RemoteStageDir
        $have = (Invoke-SshPs $Conn $chk).Lines | Select-Object -Last 1
        if ($have -ne $want) { throw "installer hash mismatch on $($Conn.Host) after copy" }
    }
    $job = New-JobJson -T $eff -Route $route
    # The copy must be named job.json, so it goes in a folder of its own: two sessions staging at
    # the same moment would otherwise write the same file and one could send the other's job.
    $tmpDir = Join-Path (Split-Path $job -Parent) ('acjob_' + [guid]::NewGuid().ToString('N'))
    try {
        $null = New-Item -ItemType Directory -Path $tmpDir -Force
        $tmp = Join-Path $tmpDir 'job.json'; Copy-Item -LiteralPath $job -Destination $tmp -Force; Copy-ScpTo $Conn @($tmp) $RemoteStageDir
    }
    finally {
        Remove-Item -LiteralPath $job -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    # Started from a PowerShell 7 window the 5.1 child would inherit PowerShell 7's module path, so clear it.
    $cmd = "Set-Content -LiteralPath '$RemoteStageDir\Run-Upgrade.cmd' -Encoding ascii -Value '@echo off','setlocal','set ""PSModulePath=""','""%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"" -NoProfile -ExecutionPolicy Bypass -File ""%~dp0Invoke-ConnectorUpgradeLocal.ps1"" -Prompt %*','pause'; 'ok'"
    $r = Invoke-SshPs $Conn $cmd
    if ($r.ExitCode -ne 0 -or ($r.Lines -notcontains 'ok')) { throw "could not write Run-Upgrade.cmd on $($Conn.Host)" }
    Reset-StagedCopy $Conn }
function Format-State { param($S)
    if (-not $S) { return 'no state returned' }
    # All running: a count is enough. Otherwise name the ones that are not. With the connector's
    # generation in the state (1.7.0), only the services of that generation count (and one that
    # names no generation); one of the other generation still registered is named on a line of its
    # own. Without it (a helper before 1.7.0), every service counts, as before.
    $g = [string]$S.Generation
    $all = @(@($S.Services) | Where-Object { $null -ne $_ -and (-not $g -or -not [string]$_.Generation -or [string]$_.Generation -eq $g) })
    $other = @(@($S.Services) | Where-Object { $null -ne $_ -and $g -and [string]$_.Generation -and [string]$_.Generation -ne $g })
    $also = ''; if ($other.Count) { $also = "`nalso registered (other generation): " + (@($other | ForEach-Object { "$($_.Name)=$($_.Status)" }) -join ', ') }
    $svc = "services {0}/{1} up" -f @($all | Where-Object { $_.Status -eq 'Running' }).Count, $all.Count
    $down = @($all | Where-Object { $_.Status -ne 'Running' } | ForEach-Object { ($_.Key -replace 'Service$','') + '=' + $_.Status })
    if ($down.Count) { $svc += ' (' + ($down -join ', ') + ')' }
    if ($all.Count -eq 0) { $svc = 'no connector services installed' }
    # A keytab with no keys in it is a few bytes long; a usable one is a few hundred.
    $kt = if ([int]$S.KeytabBytes -ge 32) { 'ok' } elseif ([int]$S.KeytabBytes -ge 0) { "EMPTY ($($S.KeytabBytes) bytes)" } else { 'none' }
    # a connector of the earlier generation shows its product name after the version (1.7.0)
    $ver = [string]$S.InstalledVersion
    if ([string]$S.Generation -eq 'earlier' -and [string]$S.ProductName) { $ver += " ($($S.ProductName))" }
    $line = "v{0} | {1} | java flag {2}/{3}" -f $ver, $svc, $S.JavaWithFlag, $S.JavaCount
    # keytab and certificate matter only where the Kerberos service is installed (of the connector's
    # generation, when the state names it)
    if (-not @($all | Where-Object { $_.Key -eq 'KerberosAuthService' }).Count) { return ($line + $also) }
    return ($line + "`n" + "keytab $kt | certificate " + (Format-Cert $S.Cert) + $also) }
function Test-CertBad { param($C)
    # True when the Kerberos service serves a certificate that is not a proper one for it.
    return ($C -and ((-not $C.Ok) -or $C.Installer -or (-not $C.NamesServer) -or ($C.NotAfter -and ([string]$C.NotAfter -lt (Get-Date -Format 'yyyy-MM-dd'))))) }
function Format-Cert { param($C)
    if (-not $C) { return 'not checked (service not running, or an older helper)' }
    if (-not $C.Ok) { return "NOT READABLE ($($C.Message))" }
    if ($C.Installer) { return "SELF-SIGNED by the installer ('$($C.Subject)')" }
    if (-not $C.NamesServer) { return "DOES NOT NAME THIS SERVER ('$($C.Subject)' from '$($C.Issuer)')" }
    if ($C.NotAfter -and ([string]$C.NotAfter -lt (Get-Date -Format 'yyyy-MM-dd'))) { return "EXPIRED $($C.NotAfter) ('$($C.Subject)')" }
    return "ok ('$($C.Subject)' from '$($C.Issuer)', to $($C.NotAfter))" }
function Get-VerifyVerdict { param($State, [bool]$HasPfx, $Data = $null)
    # -Mode Verify: the colour of a connector's line, and what makes it red. Red (Level ERROR) when
    # a service is not running, when Kerberos Auth is installed and its keytab is empty or missing,
    # or, for a group with a Pfx, when the certificate served is not a proper one. Yellow (WARN)
    # when nothing is installed, a Java process lacks the patch flag or a service of the other
    # generation is still registered. Green (OK) otherwise.
    # A red line makes the run's exit code 1; Red names each red item.
    # $Data (1.7.0): the path data in force. With it, a Java process without the flag makes the line
    # yellow only on a connector of the current generation whose version the hotfix is listed for
    # (Patch.AppliesTo); without it, as in 1.6.0, except on a connector of the earlier generation,
    # where the hotfix is never applied without the path data either.
    # With the connector's generation in the state (1.7.0), only the services of that generation are
    # judged (and one that names no generation), for the count, what is not running and the keytab;
    # one of the other generation still registered makes the line yellow (Format-State names it).
    # Without it (a helper before 1.7.0), every service is judged, as before.
    $g = [string]$State.Generation
    $svcs = @(@($State.Services) | Where-Object { $null -ne $_ -and (-not $g -or -not [string]$_.Generation -or [string]$_.Generation -eq $g) })
    $other = @(@($State.Services) | Where-Object { $null -ne $_ -and $g -and [string]$_.Generation -and [string]$_.Generation -ne $g })
    $red = [System.Collections.Generic.List[string]]::new()
    $down = @($svcs | Where-Object { $_.Status -ne 'Running' } | ForEach-Object { ($_.Key -replace 'Service$', '') + '=' + $_.Status })
    if ($down.Count) { $red.Add('not running: ' + ($down -join ', ')) }
    if (@($svcs | Where-Object { $_.Key -eq 'KerberosAuthService' }).Count -and [int]$State.KeytabBytes -lt 32) {
        $red.Add($(if ([int]$State.KeytabBytes -ge 0) { "keytab EMPTY ($($State.KeytabBytes) bytes)" } else { 'keytab missing' })) }
    # with no Pfx the installer's own certificate is what is meant to be there
    if ($HasPfx -and (Test-CertBad $State.Cert)) { $red.Add('certificate ' + (Format-Cert $State.Cert)) }
    $flagCounts = $true
    if ($null -ne $Data) {
        $flagCounts = $false
        if ([string]$State.Generation -eq 'current') { foreach ($a in @($Data.Patch.AppliesTo)) { if (Test-VersionCovers ([string]$a) ([string]$State.InstalledVersion)) { $flagCounts = $true } } }
    }
    elseif ($g -eq 'earlier') { $flagCounts = $false }
    $level = if ($red.Count) { 'ERROR' } elseif ($svcs.Count -eq 0 -or $other.Count -or ($flagCounts -and [int]$State.JavaWithFlag -lt [int]$State.JavaCount)) { 'WARN' } else { 'OK' }
    return [pscustomobject]@{ Level = $level; Red = @($red) } }

# ------------------------------------------- older connectors: path data and routes (1.7.0)
# The supported upgrade paths are data, in upgrade-paths.psd1 beside this script: no connector
# version is written in this script. Versions are compared by the next three functions, which
# the helper and the wrapper carry too, with the same names and meaning (Get-PathRule as well).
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
    # text that is not a version. (The numbers are in $va and $vb: PowerShell names ignore case, so
    # $a would be the [string] parameter $A and turn the numbers back into one text.)
    $va = ConvertTo-VersionParts $A; $vb = ConvertTo-VersionParts $B
    if ($null -eq $va -or $null -eq $vb) { throw ("not a version: '" + $A + "' or '" + $B + "'") }
    $n = [Math]::Max($va.Count, $vb.Count)
    for ($i = 0; $i -lt $n; $i++) {
        $x = 0; if ($i -lt $va.Count) { $x = $va[$i] }
        $y = 0; if ($i -lt $vb.Count) { $y = $vb[$i] }
        if ($x -lt $y) { return -1 }
        if ($x -gt $y) { return 1 }
    }
    return 0
}
function Test-VersionCovers { param([string]$A, [string]$B)
    # True when the first min(count A, count B, 3) numbers of the two versions are equal.
    $va = ConvertTo-VersionParts $A; $vb = ConvertTo-VersionParts $B
    if ($null -eq $va -or $null -eq $vb) { return $false }
    $n = [Math]::Min([Math]::Min($va.Count, $vb.Count), 3)
    for ($i = 0; $i -lt $n; $i++) { if ($va[$i] -ne $vb[$i]) { return $false } }
    return $true
}
function Get-PathRule { param($Data, [string]$Installed, [string]$Target)
    # 'direct' (I is in the From list of the entry for T), 'nodataentry' (no entry covers T),
    # 'update' (I is named nowhere and shares its first two numbers with a From of T's entry),
    # 'below' (I is below every version the data names), 'nopath' (anything else).
    $entry = $null
    foreach ($e in @($Data.Paths)) { if (Test-VersionCovers ([string]$e.Version) $Target) { $entry = $e; break } }
    if ($null -eq $entry) { return 'nodataentry' }
    foreach ($f in @($entry.From)) { if (Test-VersionCovers ([string]$f) $Installed) { return 'direct' } }
    $named = @()
    foreach ($e in @($Data.Paths)) { $named += [string]$e.Version; foreach ($f in @($e.From)) { $named += [string]$f } }
    foreach ($v in $named) { if (Test-VersionCovers $v $Installed) { return 'nopath' } }
    $i = ConvertTo-VersionParts $Installed
    foreach ($f in @($entry.From)) {
        $p = ConvertTo-VersionParts ([string]$f)
        if ($p.Count -ge 2 -and $i.Count -ge 2 -and $p[0] -eq $i[0] -and $p[1] -eq $i[1]) { return 'update' }
    }
    $lowest = $null
    foreach ($v in $named) { if ($null -eq $lowest -or (Compare-VersionText $v $lowest) -lt 0) { $lowest = $v } }
    if ($null -ne $lowest -and (Compare-VersionText $Installed $lowest) -lt 0) { return 'below' }
    return 'nopath'
}
function ConvertTo-NormVersionText { param([string]$Text)
    # As the wrapper's ConvertTo-NormVersion: the first run of up to four numbers in the text, as four
    # numbers without leading zeros (two numbers get two zeros added); '' when there is none.
    $m = [regex]::Match([string]$Text, '\d+(\.\d+){0,3}')
    if (-not $m.Success) { return '' }
    $p = @($m.Value.Split('.') | ForEach-Object { [int]$_ })
    while ($p.Count -lt 4) { $p += 0 }
    return ($p -join '.') }
function Get-GroupInstallerVersion { param($T)
    # The version of a fleet entry's installer, as four numbers: its InstallerVersion when that is a
    # version, else the last version in the installer's file name (as the wrapper reads it); '' when
    # neither gives one (the wrapper may still read it from the file's details on the connector).
    $iv = ([string]$T.InstallerVersion).Trim()
    if ($iv -and (ConvertTo-VersionParts $iv)) { return (ConvertTo-NormVersionText $iv) }
    $leaf = ([string]$T.Installer -split '[\\/]')[-1]
    $mm = [regex]::Matches([IO.Path]::GetFileNameWithoutExtension($leaf), '\d+\.\d+(\.\d+){0,2}')
    if ($mm.Count) { return (ConvertTo-NormVersionText $mm[$mm.Count - 1].Value) }
    return '' }
function Get-DataVersionFor { param($Data, [string]$Version)
    # The Version text of the path data's entry that covers $Version (Test-VersionCovers), or ''.
    if ($null -eq $Data -or -not $Version) { return '' }
    foreach ($e in @($Data.Paths)) { if ($null -ne $e -and (Test-VersionCovers ([string]$e.Version) $Version)) { return [string]$e.Version } }
    return '' }
function Get-TargetDisplay { param($T, $Data)
    # The group's installer version as the run shows it: the path data's Version that covers it (as
    # the data writes it, two numbers perhaps), else its four numbers; '' when it is not known.
    $tv = Get-GroupInstallerVersion -T $T
    if (-not $tv) { return '' }
    $dv = Get-DataVersionFor -Data $Data -Version $tv
    if ($dv) { return $dv }
    return $tv }
function Get-UpgradePathProblems { param($Data)
    # What keeps the path data (upgrade-paths.psd1, as Import-PowerShellDataFile reads it) from being
    # used, one line each: 'upgrade-paths.psd1: <where>: <what>', <where> being 'top level',
    # 'Paths[<n>] (<Version>)' (n from 1), 'Patch', 'OnPremises', 'Unproven' or 'ReinstallFrom'.
    # Nothing when it is usable. Pure; the rules are those of the build contract, 1.3.
    $out = [System.Collections.Generic.List[string]]::new()
    $add = { param([string]$Where, [string]$What) $out.Add("upgrade-paths.psd1: ${Where}: $What") }
    $isVer = { param($v) ($v -is [string]) -and ($v -match '^\d+(\.\d+){1,3}$') }
    # why a value is not a version: one written without quotes is a number, which drops the zeros at
    # its end (so it is never taken as a version), else the text is not one
    $notVer = { param([string]$What, $v)
        if ($v -is [int] -or $v -is [long] -or $v -is [double] -or $v -is [decimal]) { return "$What $v is a number; write the version in quotes, for example 'n.n.n.n' (a number drops zeros at its end)" }
        return "$What '$v' is not two to four numbers separated by dots" }
    $isText = { param($v) ($v -is [string]) -and [bool]$v.Trim() }
    $isTable = { param($v) $v -is [System.Collections.IDictionary] }
    # a list as given; a single value counts as a list of one
    $asList = { param($v) if ($null -eq $v) { return $null }; return ,@($v) }
    $isDate = { param($v)
        if ($v -isnot [string] -or $v -notmatch '^\d{4}-\d{2}-\d{2}$') { return $false }
        try { $null = [datetime]::ParseExact($v, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture); return $true } catch { return $false } }
    $ascii = { param([string]$Where, [string]$What, $Value)
        foreach ($x in @($Value)) { if ($x -is [string] -and $x -notmatch '^[\x20-\x7E]*$') { & $add $Where "$What holds a character that is not printable ASCII"; return } } }
    $keys = { param([string]$Where, $Table, [string[]]$Required, [string[]]$Optional, [string]$Prefix)
        foreach ($k in @($Table.Keys)) { if ([string]$k -notin @($Required + $Optional)) { & $add $Where ($Prefix + "unknown key $k") } }
        foreach ($k in $Required) { if (-not $Table.Contains($k)) { & $add $Where ($Prefix + "missing $k") } } }
    $sourceRead = { param([string]$Where, $Table, [string]$Prefix)
        if ($Table.Contains('Source')) {
            if (& $isText $Table['Source']) { & $ascii $Where ($Prefix + 'Source') $Table['Source'] } else { & $add $Where ($Prefix + 'Source is not a text') } }
        if ($Table.Contains('Read') -and -not (& $isDate $Table['Read'])) { & $add $Where ($Prefix + "Read '$($Table['Read'])' is not a date written yyyy-MM-dd") } }
    $versionList = { param([string]$Where, [string]$What, $Value, [bool]$MayBeEmpty)
        $l = & $asList $Value
        if ($null -eq $l -or ($l.Count -eq 0 -and -not $MayBeEmpty)) { & $add $Where "$What is not a non-empty list of versions"; return }
        foreach ($v in $l) { if (-not (& $isVer $v)) { & $add $Where (& $notVer "$What item" $v); return } } }
    if (-not (& $isTable $Data)) { & $add 'top level' 'the file does not hold a table @{ ... }'; return $out.ToArray() }
    & $keys 'top level' $Data @('FormatVersion', 'Paths', 'Patch', 'OnPremises') @('Unproven', 'ReinstallFrom') ''
    if ($Data.Contains('FormatVersion') -and -not ($Data['FormatVersion'] -is [int] -and $Data['FormatVersion'] -eq 1)) { & $add 'top level' "FormatVersion is '$($Data['FormatVersion'])', not the number 1" }
    if ($Data.Contains('Paths')) {
        $paths = & $asList $Data['Paths']
        if ($null -eq $paths -or $paths.Count -eq 0) { & $add 'top level' 'Paths is not a non-empty list of tables' }
        $seen = [System.Collections.Generic.List[object]]::new()   # the entries with a good Version so far
        for ($i = 0; $null -ne $paths -and $i -lt $paths.Count; $i++) {
            $e = $paths[$i]
            $vt = ''; if ((& $isTable $e) -and $e['Version'] -is [string]) { $vt = [string]$e['Version'] }
            $w = "Paths[$($i + 1)] ($(if ($vt) { $vt } else { 'no Version' }))"
            if (-not (& $isTable $e)) { & $add $w 'is not a table @{ ... }'; continue }
            & $keys $w $e @('Version', 'From', 'Product', 'Source', 'Read') @('Requires', 'Notes') ''
            $verOk = $false
            if ($e.Contains('Version')) {
                if (& $isVer $e['Version']) { $verOk = $true } else { & $add $w (& $notVer 'Version' $e['Version']) } }
            if ($verOk) {
                $both = @(foreach ($s in $seen) { if (Test-VersionCovers $s.Version $vt) { $s.Where } })
                if ($both.Count) { & $add $w ("Version $vt and the Version of " + ($both -join ', ') + ' cover each other (versions are compared by their first three numbers)') }
                $seen.Add([pscustomobject]@{ Where = $w; Version = $vt })
            }
            if ($e.Contains('From')) {
                $fl = & $asList $e['From']
                if ($null -eq $fl -or $fl.Count -eq 0) { & $add $w 'From is not a non-empty list of versions' }
                else {
                    $fseen = [System.Collections.Generic.List[string]]::new()
                    foreach ($f in $fl) {
                        if (-not (& $isVer $f)) { & $add $w (& $notVer 'From item' $f); continue }
                        if ($verOk -and (Compare-VersionText $f $vt) -ge 0) { & $add $w "From item $f is not below the Version $vt" }
                        foreach ($s in $fseen) { if (Test-VersionCovers $s $f) { & $add $w "From items $s and $f cover each other" } }
                        $fseen.Add([string]$f)
                    }
                }
            }
            if ($e.Contains('Product') -and -not @($ConnectorGenerations | Where-Object { $_.Product -eq [string]$e['Product'] }).Count) {
                & $add $w ("Product '$($e['Product'])' is not a connector product this tool knows (" + (@($ConnectorGenerations | ForEach-Object { $_.Product }) -join ', ') + ')') }
            & $sourceRead $w $e ''
            if ($e.Contains('Requires')) {
                $rq = $e['Requires']
                if (-not (& $isTable $rq)) { & $add $w 'Requires is not a table @{ WindowsBuilds = @(...); Source = ...; Read = ... }' }
                else {
                    & $keys $w $rq @('WindowsBuilds', 'Source', 'Read') @() 'Requires: '
                    if ($rq.Contains('WindowsBuilds')) {
                        $wb = & $asList $rq['WindowsBuilds']
                        $bad = ($null -eq $wb -or $wb.Count -eq 0)
                        if (-not $bad) { foreach ($b in $wb) { if (-not ($b -is [int] -or $b -is [long]) -or [long]$b -le 0) { $bad = $true } } }
                        if ($bad) { & $add $w 'Requires: WindowsBuilds is not a non-empty list of whole numbers above 0' }
                    }
                    & $sourceRead $w $rq 'Requires: '
                }
            }
            if ($e.Contains('Notes')) {
                $nl = & $asList $e['Notes']
                $bad = ($null -eq $nl -or $nl.Count -eq 0)
                if (-not $bad) { foreach ($x in $nl) { if (-not (& $isText $x)) { $bad = $true } } }
                if ($bad) { & $add $w 'Notes is not a non-empty list of texts' } else { & $ascii $w 'Notes' $nl }
            }
        }
    }
    if ($Data.Contains('Patch')) {
        $pt = $Data['Patch']
        if (-not (& $isTable $pt)) { & $add 'Patch' 'is not a table @{ AppliesTo = @(...); Source = ...; Read = ... }' }
        else {
            & $keys 'Patch' $pt @('AppliesTo', 'Source', 'Read') @() ''
            if ($pt.Contains('AppliesTo')) { & $versionList 'Patch' 'AppliesTo' $pt['AppliesTo'] $true }
            & $sourceRead 'Patch' $pt ''
        }
    }
    if ($Data.Contains('OnPremises')) {
        $op = $Data['OnPremises']
        if (-not (& $isTable $op)) { & $add 'OnPremises' 'is not a table @{ LastVersion = ...; Access = ...; Source = ...; Read = ... }' }
        else {
            & $keys 'OnPremises' $op @('LastVersion', 'Access', 'Source', 'Read') @() ''
            if ($op.Contains('LastVersion') -and -not (& $isVer $op['LastVersion'])) { & $add 'OnPremises' (& $notVer 'LastVersion' $op['LastVersion']) }
            if ($op.Contains('Access')) { if (& $isText $op['Access']) { & $ascii 'OnPremises' 'Access' $op['Access'] } else { & $add 'OnPremises' 'Access is not a text' } }
            & $sourceRead 'OnPremises' $op ''
        }
    }
    foreach ($sec in 'Unproven', 'ReinstallFrom') {
        if (-not $Data.Contains($sec)) { continue }
        $st = $Data[$sec]
        if (-not (& $isTable $st)) { & $add $sec 'is not a table @{ Versions = @(...); Source = ...; Read = ... }'; continue }
        & $keys $sec $st @('Versions', 'Source', 'Read') @() ''
        if ($st.Contains('Versions')) { & $versionList $sec 'Versions' $st['Versions'] $false }
        & $sourceRead $sec $st ''
    }
    return $out.ToArray() }
function Read-UpgradePaths {
    # upgrade-paths.psd1 beside this script. $null when there is none (the caller says so, once).
    # A file that cannot be read, or that Get-UpgradePathProblems faults, stops the run before
    # anything is contacted. Else File, Data (the table as read), ReadNewest (its newest Read date)
    # and Sha12 (the first 12 characters of its SHA-256, lower case), for the audit line.
    $file = Join-Path $script:Here 'upgrade-paths.psd1'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }
    $full = (Resolve-Path -LiteralPath $file).ProviderPath
    $data = $null
    try { $data = Import-PowerShellDataFile -LiteralPath $full }
    catch {
        $why = (Protect-Text ([string]$_.Exception.Message)).Trim().TrimEnd('.')
        Stop-Run "The path data file $full could not be read: $why. Nothing was contacted." 'paths'
    }
    $problems = @(Get-UpgradePathProblems -Data $data)
    if ($problems.Count) { Stop-Run ("The path data file $full is not valid. Nothing was contacted:`n" + (($problems | ForEach-Object { "  $_" }) -join "`n")) 'paths' }
    $reads = [System.Collections.Generic.List[string]]::new()
    foreach ($e in @($data.Paths)) { $reads.Add([string]$e.Read); if ($e.Requires) { $reads.Add([string]$e.Requires.Read) } }
    foreach ($k in 'Patch', 'OnPremises', 'Unproven', 'ReinstallFrom') { if ($data.Contains($k)) { $reads.Add([string]$data[$k].Read) } }
    $newest = [string](@($reads | Where-Object { $_ } | Sort-Object -Descending) | Select-Object -First 1)
    $sha = ([string](Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash).Substring(0, 12).ToLowerInvariant()
    return [pscustomobject]@{ File = $full; Data = $data; ReadNewest = $newest; Sha12 = $sha } }
function Get-UpgradeChain { param($Data, [string]$Installed, [string]$Target)
    # The versions a connector on $Installed goes through to reach the path data's entry that
    # covers $Target, one listed in-place upgrade each, the goal last; empty when there is no such
    # chain. From a version, the next ones are the Version of every entry with a From that covers
    # it. Breadth-first, so the shortest chain (at most 20 steps); among equally short ones, the
    # one whose versions are higher at the first place where they differ. Pure.
    $paths = @(@($Data.Paths) | Where-Object { $null -ne $_ })
    $goal = Get-DataVersionFor -Data $Data -Version $Target
    if (-not $goal -or -not $Installed) { return @() }
    $frontier = [System.Collections.Generic.List[object]]::new()
    $frontier.Add([string[]]@($Installed))
    for ($step = 1; $step -le 20 -and $frontier.Count; $step++) {
        $next = [System.Collections.Generic.List[object]]::new()
        foreach ($c in $frontier) {
            $w = $c[$c.Count - 1]
            foreach ($e in $paths) {
                $hit = $false
                foreach ($f in @($e.From)) { if (Test-VersionCovers ([string]$f) $w) { $hit = $true; break } }
                if ($hit) { $next.Add([string[]]@($c + [string]$e.Version)) }
            }
        }
        $best = $null
        foreach ($c in $next) {
            if ($c[$c.Count - 1] -ne $goal) { continue }
            if ($null -eq $best) { $best = $c; continue }
            for ($i = 1; $i -lt $c.Count; $i++) {
                $cmp = Compare-VersionText $c[$i] $best[$i]
                if ($cmp -gt 0) { $best = $c }
                if ($cmp -ne 0) { break }
            }
        }
        if ($null -ne $best) { return @($best[1..($best.Count - 1)]) }
        $frontier = $next
    }
    return @() }
function Get-StepInstallerList { param($Value, $Data)
    # The fleet file's StepInstallers (one text or table, or a list of them), checked: Items (File as
    # written, Version, Given: whether InstallerVersion gave it, DataVersion: the path data's Version
    # that covers it, or ''), Problems (any of them stops the run) and Notes (a file the path data
    # does not list is never used as a step). A text is a path relative to the staging root, its
    # version read from its file name as the wrapper reads it; a table names Installer and
    # InstallerVersion. Pure.
    $items = [System.Collections.Generic.List[object]]::new()
    $problems = [System.Collections.Generic.List[string]]::new()
    $notes = [System.Collections.Generic.List[string]]::new()
    $list = @(); if ($null -ne $Value) { $list = @($Value) }
    foreach ($it in $list) {
        if ($it -is [string] -and $it.Trim()) {
            $path = $it.Trim()
            $leaf = ($path -split '[\\/]')[-1]
            $mm = [regex]::Matches([IO.Path]::GetFileNameWithoutExtension($leaf), '\d+\.\d+(\.\d+){0,2}')
            if (-not $mm.Count) { $problems.Add("${path}: its version could not be read from the file name; give it as @{ Installer = '$path'; InstallerVersion = 'n.n.n.n' }"); continue }
            $items.Add([pscustomobject]@{ File = $path; Version = (ConvertTo-NormVersionText $mm[$mm.Count - 1].Value); Given = $false; DataVersion = '' })
        }
        elseif ($it -is [System.Collections.IDictionary] -and @($it.Keys).Count -eq 2 -and $it.Contains('Installer') -and $it.Contains('InstallerVersion') -and $it['Installer'] -is [string] -and ([string]$it['Installer']).Trim()) {
            $path = ([string]$it['Installer']).Trim(); $v = $it['InstallerVersion']
            # in quotes only: a version written as a bare number loses its trailing zeros (and is
            # named as a number, 1.7.0 fix)
            if ($v -isnot [string] -or $v -notmatch '^\d+(\.\d+){1,3}$') {
                if ($v -is [int] -or $v -is [long] -or $v -is [double] -or $v -is [decimal]) { $problems.Add("${path}: InstallerVersion $v is a number; write the version in quotes, for example 'n.n.n.n' (a number drops zeros at its end)") }
                else { $problems.Add("${path}: InstallerVersion '$v' is not two to four numbers separated by dots") }
                continue }
            $items.Add([pscustomobject]@{ File = $path; Version = [string]$v; Given = $true; DataVersion = '' })
        }
        else {
            $shown = $(if ($it -is [System.Collections.IDictionary]) { '@{ ' + (@($it.Keys | ForEach-Object { "$_ = '$($it[$_])'" }) -join '; ') + ' }' } else { "'$it'" })
            $problems.Add("${shown}: neither a path nor @{ Installer = '<path>'; InstallerVersion = '<version>' }")
        }
    }
    for ($i = 0; $i -lt $items.Count; $i++) {
        for ($j = 0; $j -lt $i; $j++) { if (Test-VersionCovers $items[$j].Version $items[$i].Version) { $problems.Add("$($items[$j].File) and $($items[$i].File) are the same version ($($items[$j].Version))") } }
        $items[$i].DataVersion = Get-DataVersionFor -Data $Data -Version $items[$i].Version
        if (-not $items[$i].DataVersion) { $notes.Add("[note] StepInstallers: $($items[$i].File) ($($items[$i].Version)) is not a version the path data lists, so it is never used as a step.") }
    }
    return [pscustomobject]@{ Items = $items.ToArray(); Problems = $problems.ToArray(); Notes = $notes.ToArray() } }
function Get-StepChoice { param($Data, [string]$Installed, [string]$Target, $Steps = @(), [bool]$NoSteps)
    # The step a run takes for a connector on $Installed whose group's installer is $Target (the
    # build contract, 1.6.3). Kind: direct, nodataentry or update (the group's installer is
    # installed); step (StepVersion from StepFile; Substitute when the step the path names is not
    # named and another listed step toward the target is); nopath (no step can be taken: MissingStep);
    # below or nochain (no chain at all). Chain: the versions to the target; NextStep and NextChain:
    # the versions after this run's step; StepCount: the runs left, this one included; FilesLine: for
    # each version of Chain but the last, the StepInstallers item that covers it, or $null. Pure.
    $r = [pscustomobject]@{ Kind = ''; Rule = ''; Chain = @(); StepVersion = ''; StepFile = ''; StepFileVersion = ''; StepFileVersionGiven = $false
        NextStep = ''; NextChain = @(); StepCount = 0; Substitute = $false; MissingStep = ''; FilesLine = @() }
    $items = @(@($Steps) | Where-Object { $null -ne $_ })
    $r.Rule = Get-PathRule -Data $Data -Installed $Installed -Target $Target
    if ($r.Rule -in 'direct', 'nodataentry', 'update') { $r.Kind = $r.Rule; return $r }
    $chain = @(Get-UpgradeChain -Data $Data -Installed $Installed -Target $Target)
    $r.Chain = $chain
    $r.FilesLine = @(for ($i = 0; $i -lt $chain.Count - 1; $i++) { $hit = $null; foreach ($s in $items) { if (Test-VersionCovers ([string]$s.Version) $chain[$i]) { $hit = $s; break } }; $hit })
    if (-not $chain.Count) { $r.Kind = $(if ($r.Rule -eq 'below') { 'below' } else { 'nochain' }); return $r }
    if (-not $NoSteps) {
        foreach ($s in $items) {
            if (-not (Test-VersionCovers ([string]$s.Version) $chain[0])) { continue }
            $r.Kind = 'step'; $r.StepVersion = $chain[0]; $r.StepFile = [string]$s.File; $r.StepFileVersion = [string]$s.Version; $r.StepFileVersionGiven = [bool]$s.Given
            $r.NextChain = @($chain | Select-Object -Skip 1); $r.NextStep = $(if ($chain.Count -gt 1) { $chain[1] } else { '' }); $r.StepCount = $chain.Count
            return $r
        }
        # another listed step toward the target, from the installed version: the one with the
        # shortest chain on, ties to the highest version
        $pick = $null
        foreach ($s in $items) {
            foreach ($e in @(@($Data.Paths) | Where-Object { $null -ne $_ })) {
                $dv = [string]$e.Version
                if (-not (Test-VersionCovers $dv ([string]$s.Version))) { continue }
                if (-not @(@($e.From) | Where-Object { Test-VersionCovers ([string]$_) $Installed }).Count) { continue }
                if ((Compare-VersionText $dv $Target) -ge 0) { continue }
                $on = @(Get-UpgradeChain -Data $Data -Installed $dv -Target $Target)
                if (-not $on.Count) { continue }
                if ($null -eq $pick -or $on.Count -lt $pick.On.Count -or ($on.Count -eq $pick.On.Count -and (Compare-VersionText $dv $pick.Dv) -gt 0)) { $pick = [pscustomobject]@{ Item = $s; Dv = $dv; On = $on } }
            }
        }
        if ($null -ne $pick) {
            $r.Kind = 'step'; $r.Substitute = $true; $r.StepVersion = $pick.Dv; $r.StepFile = [string]$pick.Item.File
            $r.StepFileVersion = [string]$pick.Item.Version; $r.StepFileVersionGiven = [bool]$pick.Item.Given
            $r.NextChain = @($pick.On); $r.NextStep = $pick.On[0]; $r.StepCount = 1 + $pick.On.Count; $r.MissingStep = $chain[0]
            return $r
        }
    }
    $r.Kind = 'nopath'; $r.MissingStep = $chain[0]; $r.StepCount = $chain.Count
    return $r }
function Get-EffectiveTenant { param($T, $Route)
    # The fleet entry a connector is staged with: for a route that takes an in-between step, a copy
    # of the entry with that step's installer (its InstallerVersion when StepInstallers gave one, and
    # no ExpectVersionPrefix: the helper checks the step's version); else the entry itself.
    if ($null -eq $Route -or [string]$Route.Kind -ne 'step') { return $T }
    $e = @{}
    foreach ($k in @($T.Keys)) { $e[$k] = $T[$k] }
    $e['Installer'] = [string]$Route.StepFile
    $e['InstallerVersion'] = $(if ($Route.StepFileVersionGiven) { [string]$Route.StepFileVersion } else { $null })
    $e['ExpectVersionPrefix'] = $null
    return $e }
function Get-ConnectorRoute {
    # One connector's route, worked out before YES from what the read found (-Read: Host, Ok, Data
    # and Error, as Invoke-ConnectorDiscovery and Read-ConnectorWinRM return them, or $null), its
    # fleet entry (-T) and the path data (-Data). It foretells the wrapper's version gate on the
    # connector (the build contract, 4.1), for -ForceUninstallAndReinstall also the helper's two
    # refusals (-SkipDomainCheck on Kerberos Auth, an unstated FIPS change), and the step a run takes
    # (Get-StepChoice). The connector decides again with what it reads then. $DryRun: its HotfixLine
    # in the words of a dry run (Get-HotfixPlan). Pure.
    param($Read, $T, [string]$HostName, $Data, $Steps = @(), [bool]$NoSteps, [bool]$ForceUninstallAndReinstall,
        [bool]$RemoveJava, [bool]$ForceReinstall, [bool]$SkipDomainCheck, [bool]$SkipJavaPatch, [bool]$JavaPatchDir, [bool]$DryRun = $false)
    $tv = Get-GroupInstallerVersion -T $T
    $target = $tv; $dvT = Get-DataVersionFor -Data $Data -Version $tv; if ($dvT) { $target = $dvT }
    $r = [pscustomobject]@{ Host = $HostName; Tenant = [string]$T.Name; Read = $false; ReadError = ''; Installed = ''; ProductName = ''; Generation = ''
        Target = $target; TargetFull = $tv; InstallerLeaf = ([string]$T.Installer -split '[\\/]')[-1]; Kind = ''; Rule = ''
        Chain = @(); StepVersion = ''; StepFile = ''; StepFileVersion = ''; StepFileVersionGiven = $false; NextStep = ''; NextChain = @(); StepCount = 0
        Substitute = $false; MissingStep = ''; FilesLine = @(); NoSteps = $NoSteps; Refusal = ''; RefusalText = ''; Stops = $false; RouteB = $false
        EndVersion = ''; InstallsVersion = ''; HotfixLine = ''; PatchDue = $false; PatchApplied = $false; PatchWhy = ''; ServerLine = ''
        Unproven = $false; InReinstallList = $null; ForceUninstallAndReinstall = $ForceUninstallAndReinstall; RemoveJava = $RemoveJava
        ReadData = $null; Entry = $T; PathData = $Data; MarkerIgnored = $false }
    $refuse = { param([string]$Code, [string]$Text) $r.Kind = 'refused'; $r.Refusal = $Code; $r.RefusalText = $Text; $r.Stops = $true }
    # a time from the connector: the read's JSON gives it as a text, or PowerShell 7 makes it a date
    $toTime = { param($v)
        if ($null -eq $v -or [string]$v -eq '') { return $null }
        if ($v -is [datetime]) { return [DateTimeOffset]$v }
        if ($v -is [DateTimeOffset]) { return $v }
        $o = [DateTimeOffset]::MinValue
        if ([DateTimeOffset]::TryParse([string]$v, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$o)) { return $o }
        return $null }
    $d = $null
    if ($null -ne $Read -and $Read.Ok -and $null -ne $Read.Data) {
        $d = $Read.Data
        # a read that could not open the uninstall entries does not show what is installed
        $blind = @(@($d.Errors) | Where-Object { [string]$_ -match '^(uninstall entries|registry Registry64)\b' })
        if ($blind.Count) { $r.ReadError = ($blind -join ' / '); $d = $null }
    }
    elseif ($null -ne $Read) { $r.ReadError = [string]$Read.Error }
    if ($null -eq $d) {
        if (-not $r.ReadError) { $r.ReadError = 'no result' }
        $r.Kind = 'notread'
        if ($ForceUninstallAndReinstall) { $r.RouteB = $true; $r.Refusal = 'notread'; $r.RefusalText = 'its state could not be read, so it is not uninstalled (-ForceUninstallAndReinstall).'; $r.Stops = $true }
        return $r
    }
    $r.Read = $true; $r.ReadData = $d
    $instV = [string]$d.InstalledVersion; $prodN = [string]$d.ProductName; $gen = [string]$d.Generation
    $r.Installed = $instV; $r.ProductName = $prodN; $r.Generation = $gen
    $svcWant = @(([string]$T.Services) -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $kerbWant = ($svcWant -contains 'KerberosAuthService')
    $hasPfx = [bool]$T.Pfx
    $nopfx = 'a Kerberos Auth connector is not uninstalled and installed fresh without a PFX in its fleet entry: the fresh install would serve a self-signed certificate that clients do not trust. Add Pfx to the fleet entry.'
    # the wrapper's state file, used only when the read found it trusted as the wrapper trusts it
    # (Locked: its folder locked to Administrators and SYSTEM, neither the folder nor the file a
    # link); otherwise it is ignored here as there, and ROUTE says so (MarkerIgnored)
    $mk = $d.Marker; $mWord = ''; $mReason = ''; $mRoute = ''
    if ($null -ne $mk -and $mk.Locked -ne $true) { $r.MarkerIgnored = $true; $mk = $null }
    if ($null -ne $mk) { $mWord = [string]$mk.Word; $mReason = [string]$mk.RestartReason; $mRoute = [string]$mk.Route }
    if ($null -ne $Data -and $instV -and (ConvertTo-VersionParts $instV)) {
        $r.Unproven = [bool]@(@($Data.Unproven.Versions) | Where-Object { $_ -and (Test-VersionCovers ([string]$_) $instV) }).Count
        if ($null -ne $Data.ReinstallFrom) { $r.InReinstallList = [bool]@(@($Data.ReinstallFrom.Versions) | Where-Object { $_ -and (Test-VersionCovers ([string]$_) $instV) }).Count }
    }
    if (-not $prodN) {
        # no connector product (gate rows 1a to 1f)
        $unk = @(@($d.Unknown) | Where-Object { $null -ne $_ })
        $leg = @(@($d.Legacy) | Where-Object { $null -ne $_ })
        $rem = @(@(@($d.Services) + @($d.OtherServices)) | Where-Object { $null -ne $_ -and [string]$_.Name } | ForEach-Object { [string]$_.Name })
        $boot = & $toTime $d.LastBoot; $mTime = $null; if ($null -ne $mk) { $mTime = & $toTime $mk.Time }
        if ($unk.Count) { & $refuse 'unknown' "a connector-like product this tool does not know is installed: $($unk[0].Name) $($unk[0].Version) ($($unk[0].Publisher))." }
        elseif ($leg.Count) { & $refuse 'legacy' "$($leg[0].Name) $($leg[0].Version) is another product (the legacy family), which no connector installer upgrades." }
        elseif ($mWord -eq 'restart-needed' -and $mReason -in 'exit3010', 'exit1641' -and ($null -eq $boot -or $null -eq $mTime -or $boot -lt $mTime)) {
            # the time as the wrapper prints it (Format-MarkerTime), in the connector's own clock: the
            # read's TimeText, so that the two texts are the same; this machine's form of it only
            # when that is missing ($mTime is kept for the comparison above)
            $when = [string]$mk.TimeText
            if (-not $when) { $when = $(if ($mTime) { $mTime.ToString('yyyy-MM-dd HH:mm:ss') } else { [string]$mk.Time }) }
            & $refuse 'norestart' "the last run uninstalled the connector and stopped for a restart ($when), and the server has not restarted since. Restart the server, then run the same command again." }
        elseif ($rem.Count) { & $refuse 'remnants' ('no connector product is registered, but connector services still are: ' + ($rem -join ', ') + '. A fresh install over them is not attempted. If an uninstall asked for a restart, restart the server; if they stay, remove them by hand.') }
        elseif ($mRoute -eq 'uninstallreinstall' -and $mWord -in 'uninstalling', 'restart-needed', 'install-failed' -and $kerbWant -and -not $hasPfx) { & $refuse 'nopfx' $nopfx }
        else { $r.Kind = 'fresh' }
    }
    else {
        $In = ConvertTo-NormVersionText $instV
        $Iv = $(if (ConvertTo-VersionParts $instV) { $instV } else { $In })
        if (-not $tv) {
            # -ForceUninstallAndReinstall with the path data: the connector would read the installer's
            # version from the file's details and could uninstall this connector, which ROUTE, the YES
            # text and the one-per-tenant stop would not show. So it is refused here, and the main run
            # does not contact it ($script:PreStop).
            if ($ForceUninstallAndReinstall -and $null -ne $Data) { $r.RouteB = $true; & $refuse 'noversion' "the installer's version could not be read from the fleet entry or the file name, so this connector is not uninstalled (-ForceUninstallAndReinstall); set InstallerVersion in the fleet entry." }
            else { $r.Kind = 'unknowntarget' }
        }
        elseif (-not $In) {
            if ($null -ne $Data) { & $refuse 'noversion' "the version of the installed $prodN could not be read ($instV), so the path data cannot be applied." } else { $r.Kind = 'unknowntarget' }
        }
        else {
            $c = Compare-VersionText $tv $In
            if ($c -lt 0) { $r.Kind = 'newer'; $r.Stops = $true }
            elseif ($c -eq 0) { $r.Kind = $(if ($ForceReinstall) { 'forcereinstall' } else { 'same' }) }
            elseif ($ForceUninstallAndReinstall) {
                # route B: the helper's refusals first (B13, B9), then the wrapper's (gate row 2d)
                $r.RouteB = $true
                $genKeys = @(@($d.Services) | Where-Object { $null -ne $_ -and [string]$_.Generation -eq $gen } | ForEach-Object { [string]$_.Key })
                $kerb = $kerbWant -or ($genKeys -contains 'KerberosAuthService')
                $fips = $null
                if ($null -ne $d.Properties -and $null -ne $d.Properties.FIPS_ENABLED) { $fips = [bool]([string]$d.Properties.FIPS_ENABLED -match '^\s*(?i)true') }
                $fipsStated = [bool]($T -is [System.Collections.IDictionary] -and $T.Contains('EnableFips'))
                $propsFile = ([string]$d.InstallRoot).TrimEnd('\') + '\Support\scripts\install.properties'
                $entT = $null; foreach ($e in @($Data.Paths)) { if ($null -ne $e -and (Test-VersionCovers ([string]$e.Version) $tv)) { $entT = $e; break } }
                $builds = @(); if ($null -ne $entT -and $null -ne $entT.Requires) { $builds = @(@($entT.Requires.WindowsBuilds) | ForEach-Object { [long]$_ }) }
                $wb = [long]0; try { $wb = [long]$d.WindowsBuild } catch { }
                $prods = @(@($d.Products) | Where-Object { $null -ne $_ })
                $dropped = @(foreach ($k in $genKeys) { if ($svcWant -notcontains $k) { $k } })
                if ($kerb -and $SkipDomainCheck) { & $refuse 'skipdomaincheck' '-SkipDomainCheck: a Kerberos Auth connector is not uninstalled and reinstalled without the domain sign-in; its keytab could not be rebuilt.' }
                elseif (-not $fipsStated -and $null -eq $fips) { & $refuse 'fips' "the FIPS setting of the installed connector could not be read ($propsFile), and the fleet entry does not state EnableFips. A fresh install sets FIPS mode from the fleet entry, so state it: EnableFips = `$true or `$false." }
                elseif (-not $fipsStated -and $fips -ne [bool]$T.EnableFips) { & $refuse 'fips' "the server's FIPS setting ($(if ($fips) { 'on' } else { 'off' })) differs from the fleet entry, which does not state EnableFips: a fresh install would change it. State it in the fleet entry: EnableFips = `$true or `$false." }
                elseif ($prods.Count -gt 1) { & $refuse 'twoproducts' ('two connector products are registered (' + (@($prods | ForEach-Object { "$($_.Name) $($_.Version)" }) -join ', ') + '); remove the stale one by hand.') }
                elseif ($d.KeyIsProductCode -ne $true) { & $refuse 'notproductcode' "the uninstall entry of $prodN is not a Windows Installer product code ($($d.ProductCode)), and this tool uninstalls only with msiexec /x <product code>." }
                elseif ($builds.Count -and $wb -gt 0 -and $builds -notcontains $wb) { & $refuse 'requires' ("the installer of $target does not support this server (Windows build $wb; the path data lists " + ($builds -join ', ') + '): after the uninstall no connector could be installed.') }
                elseif ($kerb -and -not $hasPfx) { & $refuse 'nopfx' $nopfx }
                elseif ($dropped.Count) { & $refuse 'servicedropped' ("the fleet entry's Services leave out " + ($dropped -join ', ') + ', installed on this server: a fresh install would drop them. Add them to Services, or remove them later with -ForceReinstall and a changed Services.') }
                else { $r.Kind = 'uninstallreinstall'; $r.Rule = Get-PathRule -Data $Data -Installed $Iv -Target $tv }
            }
            elseif ($null -eq $Data) { $r.Kind = 'nodataentry'; $r.Rule = 'nodata' }
            else {
                $sc = Get-StepChoice -Data $Data -Installed $Iv -Target $tv -Steps $Steps -NoSteps $NoSteps
                foreach ($k in 'Kind', 'Rule', 'Chain', 'StepVersion', 'StepFile', 'StepFileVersion', 'StepFileVersionGiven', 'NextStep', 'NextChain', 'StepCount', 'Substitute', 'MissingStep', 'FilesLine') { $r.$k = $sc.$k }
                if ($r.Kind -in 'nopath', 'below', 'nochain') {
                    $r.Stops = $true; $r.Refusal = 'nopath'
                    $r.RefusalText = $(if ($r.Kind -eq 'below') { "no step path is known from ${instV}: it is below every version the path data names. Uninstalling it and installing fresh (-ForceUninstallAndReinstall) is the only route offered, and it is not proven from this version." }
                        else { "there is no listed direct upgrade from $instV to $target in the path data. Upgrade it step by step (the fleet file's StepInstallers), or uninstall it and install fresh (-ForceUninstallAndReinstall)." })
                }
            }
        }
    }
    # the version this run installs, and the one the connector ends the run on
    if ($r.Kind -in 'fresh', 'forcereinstall', 'direct', 'nodataentry', 'update', 'uninstallreinstall') { $r.InstallsVersion = $target; $r.EndVersion = $target }
    elseif ($r.Kind -eq 'step') { $r.InstallsVersion = $r.StepVersion; $r.EndVersion = $r.StepVersion }
    elseif ($r.Kind -eq 'same') { $r.EndVersion = $target }
    elseif ($r.Kind -in 'newer', 'refused', 'nopath', 'below', 'nochain') { $r.EndVersion = $instV }
    if ($null -eq $Data) { return $r }
    # route A: a step of the path whose installer does not support this server's Windows build
    $wbA = [long]0; try { $wbA = [long]$d.WindowsBuild } catch { }
    if (-not $r.RouteB -and $wbA -gt 0 -and $r.Kind -in 'direct', 'nodataentry', 'update', 'step', 'nopath') {
        $onPath = @($r.Chain); if (-not $onPath.Count -and $target) { $onPath = @($target) }
        foreach ($v in $onPath) {
            $en = $null; foreach ($e in @($Data.Paths)) { if ($null -ne $e -and (Test-VersionCovers ([string]$e.Version) $v)) { $en = $e; break } }
            if ($null -eq $en -or $null -eq $en.Requires) { continue }
            $bl = @(@($en.Requires.WindowsBuilds) | ForEach-Object { [long]$_ })
            if ($bl.Count -and $bl -notcontains $wbA) { $r.ServerLine = "Windows build $wbA. The installer of $v on this path does not support it (the path data lists $($bl -join ', ')): this connector cannot reach $target on this server."; break }
        }
    }
    # the hotfix: listed (Patch.AppliesTo) for the version this run installs, and applied or not
    $hp = Get-HotfixPlan -Data $Data -Version ([string]$r.InstallsVersion) -Target $target -IsStep ($r.Kind -eq 'step') -SkipJavaPatch $SkipJavaPatch -JavaPatchDir $JavaPatchDir -DryRun $DryRun
    $r.HotfixLine = $hp.Line; $r.PatchDue = $hp.Due; $r.PatchApplied = $hp.Applied; $r.PatchWhy = $hp.Why
    return $r }
function Get-HotfixPlan { param($Data, [string]$Version, [string]$Target, [bool]$IsStep, [bool]$SkipJavaPatch, [bool]$JavaPatchDir, [bool]$DryRun = $false)
    # What a run that installs $Version does about the hotfix (the build contract, 5.4.1): Line (the
    # text after 'hotfix : '; '' when nothing is installed), Due (the path data lists the hotfix for
    # $Version), Applied (and this run applies it: JavaPatchDir named, no -SkipJavaPatch) and Why
    # (why it does not). $IsStep: $Version is an in-between step toward $Target. $DryRun: Line says
    # what a real run does, not this run. Pure.
    $o = [pscustomobject]@{ Line = ''; Due = $false; Applied = $false; Why = '' }
    if ($null -eq $Data -or -not $Version) { return $o }
    $applies = @(@($Data.Patch.AppliesTo) | Where-Object { $_ } | ForEach-Object { [string]$_ })
    $listed = { param([string]$x) [bool]@($applies | Where-Object { Test-VersionCovers $_ $x }).Count }
    $why = $(if ($SkipJavaPatch) { '-SkipJavaPatch was given' } elseif (-not $JavaPatchDir) { 'the fleet file names no JavaPatchDir' } else { '' })
    if (& $listed $Version) {
        $o.Due = $true; $o.Applied = (-not $why); $o.Why = $why
        $o.Line = $(if ($why) { "listed for $Version; " + $(if ($DryRun) { 'A REAL RUN WILL NOT APPLY IT' } else { 'THIS RUN WILL NOT APPLY IT' }) + ": $why" } else { "listed for $Version; applied after the install (JavaPatchDir is named)." })
    }
    # a step: the run that installs the target applies it, unless that run will not either (the same
    # command, with the same switches and fleet file)
    elseif ($IsStep -and $Target -and (& $listed $Target)) { $o.Line = $(if ($why) { "listed for $Target; the run that installs it will not apply it either: $why" } else { "listed for $Target; applied by the run that installs it." }) }
    else { $o.Line = "not listed for $Version (the path data lists it for $(if ($applies.Count) { $applies -join ', ' } else { 'no version' })); not applied by $(if ($DryRun) { 'a real run' } else { 'this run' })." }
    return $o }
function Get-FleetPlanRouteLines { param($T, $Data, $Steps = @(), [bool]$SkipJavaPatch, [bool]$JavaPatchDir, [bool]$DryRun = $false)
    # -Mode WinRM without -ForceUninstallAndReinstall reads no connector before YES (the build
    # contract, 5.4.4), so ROUTE shows each group once, from the fleet file and the path data, in
    # the layout of Get-RouteEntryLines. $DryRun: in the words of a dry run. Pure.
    $out = [System.Collections.Generic.List[string]]::new()
    $lab = { param([string]$Label, [string]$Text) $out.Add(('      {0,-7}: {1}' -f $Label, $Text)) }
    $out.Add(('  {0,-14} {1}' -f [string]$T.Name, '(installed versions are not read before YES in -Mode WinRM)'))
    $Ts = Get-TargetDisplay -T $T -Data $Data
    if ($Ts) { & $lab 'target' "$Ts (the group's installer)" }
    else { & $lab 'target' ((([string]$T.Installer -split '[\\/]')[-1]) + ' (its version could not be read from the fleet entry or the file name; set InstallerVersion)') }
    $hp = Get-HotfixPlan -Data $Data -Version $Ts -Target $Ts -IsStep $false -SkipJavaPatch $SkipJavaPatch -JavaPatchDir $JavaPatchDir -DryRun $DryRun
    if ($hp.Line) { & $lab 'hotfix' $hp.Line }
    $named = @(@($Steps) | Where-Object { $null -ne $_ })
    if ($named.Count) { & $lab 'files' ('StepInstallers: ' + (@($named | ForEach-Object { $(if ($_.DataVersion) { [string]$_.DataVersion } else { [string]$_.Version }) + ' ' + ([string]$_.File -split '[\\/]')[-1] }) -join ', ')) }
    & $lab 'route' $(if ($DryRun) { "each connector's route is shown when its session opens." } else { "each connector's route is shown when its session opens; a -DryRun shows them all without changing anything." })
    return $out.ToArray() }
function Get-RouteEntryLines { param($Route, [bool]$DryRun = $false, [bool]$StepsBlocked = $false)
    # One connector's ROUTE entry (the build contract, 5.4), as unwrapped lines: the header
    # ('  <tenant> <host>'), label lines ('      <label>: <text>', the text at column 15), lines
    # that go on under a label (at column 15), and the two ways on, 'A. ' and 'B. ' (at column 15;
    # Write-RouteEntry continues them at column 18). $DryRun: what a real run of the same command
    # does, in place of 'this run' (the hotfix line comes from the route: Get-ConnectorRoute
    # -DryRun). Pure.
    $rt = $Route; $d = $rt.ReadData; $data = $rt.PathData
    $out = [System.Collections.Generic.List[string]]::new()
    $lab = { param([string]$Label, [string]$Text) $out.Add(('      {0,-7}: {1}' -f $Label, $Text)) }
    $cont = { param([string]$Text) $out.Add((' ' * 15) + $Text) }
    $leafOf = { param([string]$Path) ([string]$Path -split '[\\/]')[-1] }
    $stop = 'A real run STOPS at this connector. Connectors after it in this run are not attempted (as after any failure). Leave it out with -Connector, or settle it first.'
    # a state file the read found but Get-ConnectorRoute did not trust (Locked false)
    $ignored = 'state file ignored: its folder is not locked to Administrators and SYSTEM, or the file is a link.'
    $T = [string]$rt.Target; if (-not $T) { $T = [string]$rt.InstallerLeaf }
    $instV = [string]$rt.Installed; $prodN = [string]$rt.ProductName
    $wayB = "B. Uninstall and install fresh: run with -ForceUninstallAndReinstall -Connector $($rt.Host). The old connector is uninstalled and $T is installed with the same configuration file. Nothing else of the old installation is kept. Add -RemoveJava to also uninstall a Java program installed in its folder."
    $out.Add(('  {0,-14} {1}' -f $rt.Tenant, $rt.Host))
    # has: what the read found
    if (-not $rt.Read) { & $lab 'has' "NOT READ ($($rt.ReadError))" }
    elseif ($prodN) {
        $also = [System.Collections.Generic.List[string]]::new(); $self = $false
        foreach ($p in @($d.Products)) {
            if ($null -eq $p) { continue }
            if (-not $self -and [string]$p.Name -eq $prodN -and [string]$p.Version -eq $instV) { $self = $true; continue }
            $also.Add("$($p.Name) $($p.Version)")
        }
        & $lab 'has' ("$instV ($prodN)" + $(if ($also.Count) { '; also registered: ' + ($also -join ', ') } else { '' }))
    }
    else {
        $unk = @(@($d.Unknown) | Where-Object { $null -ne $_ }); $leg = @(@($d.Legacy) | Where-Object { $null -ne $_ })
        $rem = @(@(@($d.Services) + @($d.OtherServices)) | Where-Object { $null -ne $_ -and [string]$_.Name } | ForEach-Object { [string]$_.Name })
        if ($unk.Count) { & $lab 'has' ((@($unk | ForEach-Object { "$($_.Name) $($_.Version)" }) -join ', ') + ' (a connector-like product this tool does not know)') }
        elseif ($leg.Count) { & $lab 'has' ((@($leg | ForEach-Object { "$($_.Name) $($_.Version)" }) -join ', ') + ' (another product, not a connector this tool upgrades)') }
        elseif ($rem.Count) { & $lab 'has' ('no connector product; services still registered: ' + ($rem -join ', ')) }
        else { & $lab 'has' 'nothing installed' }
    }
    # route B: -ForceUninstallAndReinstall on a connector older than the group's installer
    if ($rt.RouteB) {
        if ($rt.Read -and $prodN) {
            $short = @(@($d.Services) | Where-Object { $null -ne $_ -and [string]$_.Generation -eq [string]$rt.Generation } | ForEach-Object { ([string]$_.Key) -replace 'Service$', '' })
            $fipsRaw = $null; if ($null -ne $d.Properties) { $fipsRaw = $d.Properties.FIPS_ENABLED }
            $fips = $(if ($null -eq $fipsRaw) { 'not read' } elseif ([string]$fipsRaw -match '^\s*(?i)true') { 'on' } else { 'off' })
            & $cont ('services: ' + $(if ($short.Count) { $short -join ', ' } else { 'none' }) + '      FIPS: ' + $fips)
            & $cont ('folder  : ' + [string]$d.InstallRoot)
            & $cont ('server  : Windows build ' + [string]$d.WindowsBuild + $(if ($d.RebootPending -eq $true) { '; a restart is pending (warning only)' } else { '' }))
        }
        if ($rt.MarkerIgnored) { & $lab 'note' $ignored }
        if ($rt.Refusal) { & $lab 'route' ('REFUSED: ' + $rt.RefusalText); & $cont $stop; return $out.ToArray() }
        & $lab 'route' "UNINSTALL, THEN FRESH INSTALL of $T (-ForceUninstallAndReinstall). Not an upgrade: nothing of the old installation is kept but the configuration file named in the fleet entry."
        if ($rt.Rule -eq 'direct') { & $cont "An in-place upgrade to $T is listed for this version. Leave the switch off for this connector to upgrade in place." }
        $java = @(@($d.JavaEntries) | Where-Object { $null -ne $_ })
        $inside = @($java | Where-Object { $_.Inside -eq $true })
        $jl = [System.Collections.Generic.List[string]]::new()
        if (-not $inside.Count) { $jl.Add("no Java program entry was found in the connector's folder. Its OpenJDK folder is checked after the uninstall and reported if it is still there.") }
        foreach ($j in $inside) {
            $what = "$($j.Name) $($j.Version) in $($j.Location)"
            if ($j.IsProductCode -ne $true) { $jl.Add("$what is not a Windows Installer product, so it is not removed; remove it by hand.") }
            elseif ($rt.RemoveJava) { $jl.Add("$what will be uninstalled after the connector (-RemoveJava).") }
            else { $jl.Add("$what is installed in the connector's folder. Add -RemoveJava to uninstall it after the connector.") }
        }
        foreach ($j in @($java | Where-Object { $_.Inside -ne $true })) { $jl.Add("$($j.Name) $($j.Version) in $(if ([string]$j.Location) { $j.Location } else { '(no location)' }) is outside the connector's folder and is left installed.") }
        for ($i = 0; $i -lt $jl.Count; $i++) { if ($i -eq 0) { & $lab 'java' $jl[$i] } else { & $cont $jl[$i] } }
        & $lab 'config' 'the configuration file of the fleet entry is reused. If the installer rejects it after the uninstall, no connector is installed until a new file is generated in the console; this tool cannot generate it.'
        if ($rt.HotfixLine) { & $lab 'hotfix' $rt.HotfixLine }
        & $lab 'applies' 'from the fleet entry - services, ports, proxy, syslog, trusted roots, PFX, FIPS, install folder.'
        & $lab 'LOST' 'anything set by hand and not in the fleet entry - edited service .xml files (Java memory, JVM arguments), Citrix options, any other custom setting. Record them first; this tool does not restore them.'
        if ($null -ne $rt.InReinstallList) { & $lab 'note' $(if ($rt.InReinstallList) { 'this starting version is in the list the procedure names for this route.' } else { 'this starting version is not in the list the procedure names for this route; not proven.' }) }
        if ($rt.Unproven) { & $lab 'note' 'not proven from this version (upgrade-paths.psd1 lists it as Unproven).' }
        return $out.ToArray()
    }
    # route A and plain runs
    if ($rt.Target) { & $lab 'target' "$($rt.Target) (the group's installer)" }
    else { & $lab 'target' "$($rt.InstallerLeaf) (its version could not be read from the fleet entry or the file name; set InstallerVersion)" }
    $chain = @($rt.Chain)
    if ($null -ne $data -and $rt.Kind -in 'direct', 'nodataentry', 'update', 'step', 'nopath', 'below', 'nochain') {
        if ($rt.Kind -eq 'nodataentry') { & $lab 'path' "not checked: the path data has no entry for $T." }
        elseif ($rt.Kind -eq 'update') { & $lab 'path' "not checked: $instV is not named in the path data; it is taken as a later update of a release that upgrades to $T." }
        elseif ($rt.Kind -in 'below', 'nochain') { & $lab 'path' "none known from $instV to $T in upgrade-paths.psd1." }
        else {
            $runs = $chain; if (-not $runs.Count) { $runs = @($T) }
            & $lab 'path' ("$instV -> " + ($runs -join ' -> ') + ". $($runs.Count) " + $(if ($runs.Count -eq 1) { 'run.' } else { 'runs.' }))
            $entT = $null; foreach ($e in @($data.Paths)) { if ($null -ne $e -and (Test-VersionCovers ([string]$e.Version) ([string]$rt.TargetFull))) { $entT = $e; break } }
            if ($null -ne $entT) { & $cont "(upgrade-paths.psd1; read $($entT.Read))" }
            $last = [string]$data.OnPremises.LastVersion
            if ($last -and @($runs | Where-Object { (ConvertTo-VersionParts $_) -and (Compare-VersionText $_ $last) -gt 0 -and -not (Test-VersionCovers $_ $last) }).Count) { & $cont "(on-premises Access: -> $last and stop)" }
        }
    }
    if ($rt.HotfixLine) { & $lab 'hotfix' $rt.HotfixLine }
    if ($rt.Kind -in 'step', 'nopath' -and $chain.Count) {
        $w = 0; foreach ($v in $chain) { if (([string]$v).Length -gt $w) { $w = ([string]$v).Length } }
        $fl = @($rt.FilesLine)
        for ($i = 0; $i -lt $chain.Count; $i++) {
            $v = ([string]$chain[$i]).PadRight($w + 1)
            $it = $null; if ($i -lt $fl.Count) { $it = $fl[$i] }
            if ($i -eq $chain.Count - 1) { $fileLine = $v + "the group's installer" }
            elseif ($null -ne $it) { $fileLine = $v + (& $leafOf $it.File) + '  (StepInstallers)' }
            elseif ($rt.Substitute -and [string]$chain[$i] -eq [string]$rt.MissingStep) { $fileLine = $v + "NOT NAMED - add it to StepInstallers ($(if ($DryRun) { 'a real run' } else { 'this run' }) takes $($rt.StepVersion): $(& $leafOf $rt.StepFile))" }
            else { $fileLine = $v + 'NOT NAMED - add it to StepInstallers' }
            if ($i -eq 0) { & $lab 'files' $fileLine } else { & $cont $fileLine }
        }
    }
    if ($rt.ServerLine) { & $lab 'server' $rt.ServerLine }
    if ($rt.Unproven) { & $lab 'note' 'not proven from this version (upgrade-paths.psd1 lists it as Unproven).' }
    if ($rt.MarkerIgnored) { & $lab 'note' $ignored }
    $k = [string]$rt.Kind
    if ($k -eq 'fresh') {
        # the state file only where it is trusted (Locked), as in Get-ConnectorRoute
        $mk = $null; if ($null -ne $d -and $null -ne $d.Marker -and $d.Marker.Locked -eq $true) { $mk = $d.Marker }
        $word = ''; if ($null -ne $mk) { $word = [string]$mk.Word }
        $when = ''
        if ($null -ne $mk) {
            # as the wrapper prints the time of the state file (Format-MarkerTime), in the connector's
            # own clock: the read's TimeText; this machine's form of it only when that is missing
            $when = [string]$mk.TimeText
            if (-not $when) {
                $t0 = $mk.Time
                if ($t0 -is [datetime]) { $when = $t0.ToString('yyyy-MM-dd HH:mm:ss') }
                else { $o = [DateTimeOffset]::MinValue; if ([DateTimeOffset]::TryParse([string]$t0, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$o)) { $when = $o.ToString('yyyy-MM-dd HH:mm:ss') } else { $when = [string]$t0 } }
            }
        }
        $rv = ''; if ($null -ne $mk) { $rv = [string]$mk.RemovedVersion }
        if ($word -eq 'restart-needed') { & $lab 'route' "no connector: the last run uninstalled $rv and stopped for a restart ($when). Fresh install of $T from the fleet entry." }
        elseif ($word -eq 'install-failed') { & $lab 'route' "no connector: the last run uninstalled $rv and its install failed ($when). Fresh install of $T from the fleet entry." }
        elseif ($word -eq 'uninstalling') { & $lab 'route' "no connector: the last run was uninstalling $rv and did not finish ($when). Fresh install of $T from the fleet entry." }
        elseif ($word -eq 'upgrade-removed') { & $lab 'route' "no connector: the last run's upgrade removed $rv and failed ($when). Fresh install of $T from the fleet entry; nothing of the old installation is kept." }
        else { & $lab 'route' "FRESH INSTALL of $T." }
        if ($rt.ForceUninstallAndReinstall) { & $cont '-ForceUninstallAndReinstall has nothing to do here.' }
    }
    elseif ($k -eq 'same') {
        & $lab 'route' "already on ${T}: nothing is installed."
        if ($rt.ForceUninstallAndReinstall) { & $cont '-ForceUninstallAndReinstall acts only on an older connector; -ForceReinstall uninstalls and installs this one fresh.' }
    }
    elseif ($k -eq 'forcereinstall') { & $lab 'route' "UNINSTALL, THEN FRESH INSTALL of $T (-ForceReinstall, same version)." }
    elseif ($k -eq 'newer') { & $lab 'route' "STOPPED: $instV is newer than the group's installer; it is not downgraded."; & $cont $stop }
    elseif ($k -eq 'direct') { & $lab 'route' "UPGRADE IN PLACE to $T." }
    elseif ($k -in 'nodataentry', 'update') { & $lab 'route' "UPGRADE IN PLACE to $T; the path is not checked (see path)." }
    elseif ($k -eq 'step') {
        $after = @($rt.NextChain)
        $again = ''
        # a dry run: the next run is the real run of this command, then that again for each version after;
        # a dry run whose real run takes no step (-StepsBlocked: SSH with -Parallel, which stops before
        # YES): the real run without -Parallel
        $blockedDry = ($DryRun -and $StepsBlocked)
        if ($after.Count) { $again = ' Check the connector, then run ' + $(if ($DryRun) { 'it' } else { 'the same command' }) + ' again for ' + $after[0] + (@($after | Select-Object -Skip 1 | ForEach-Object { ", and again for $_" }) -join '') + '.' }
        $thisRun = $(if ($blockedDry) { 'a real run without -Parallel' } elseif ($DryRun) { 'a real run of this command' } else { 'this run' })
        if ($blockedDry) { & $lab 'route' "A REAL RUN OF THIS COMMAND STOPS BEFORE YES: a step is not taken with -Parallel. Without -Parallel a real run reaches $($rt.StepVersion), NOT $T. There is no listed direct upgrade from $instV to $T. Two ways on:" }
        else { & $lab 'route' ($(if ($DryRun) { 'A REAL RUN' } else { 'THIS RUN' }) + " REACHES $($rt.StepVersion), NOT $T. There is no listed direct upgrade from $instV to $T. Two ways on:") }
        if ($rt.Substitute) { & $cont ("A. Step by step (${thisRun}): installs $($rt.StepVersion) in place ($($rt.MissingStep), the step the path names, is not named under StepInstallers)." + $again) }
        else { & $cont ("A. Step by step (${thisRun}): installs $($rt.StepVersion) in place." + $again) }
        & $cont $wayB
    }
    elseif ($k -eq 'nopath') {
        $runs = "$($rt.StepCount) " + $(if ([int]$rt.StepCount -eq 1) { 'run' } else { 'runs' })
        & $lab 'route' "NOT DONE AS THE RUN STANDS. There is no listed direct upgrade from $instV to $T. Two ways on:"
        if ($rt.NoSteps) { & $cont "A. Step by step: run without -Parallel; each run takes one step ($runs)." }
        else { & $cont "A. Step by step: name the installer of $($rt.MissingStep) under StepInstallers in the fleet file, then run the same command; each run takes one step ($runs)." }
        & $cont $wayB
        & $cont $stop
    }
    elseif ($k -in 'below', 'nochain') { & $lab 'route' "NOT DONE AS THE RUN STANDS. No step path is known to this tool from $instV. Uninstall-and-reinstall is the only route offered, and it is not proven from this version: run with -ForceUninstallAndReinstall -Connector $($rt.Host)."; & $cont $stop }
    elseif ($k -eq 'refused') { & $lab 'route' ('REFUSED: ' + $rt.RefusalText); & $cont $stop }
    elseif ($k -eq 'notread') { & $lab 'route' 'decided on the connector by the same rules (the path data and what it finds installed); a refusal there changes nothing.' }
    elseif ($k -eq 'unknowntarget') { & $lab 'route' "decided on the connector: if it cannot read the installer's version either, the run is refused there (set InstallerVersion in the fleet entry)." }
    return $out.ToArray() }
function Write-RouteEntry { param($Route, [string[]]$Lines, [bool]$DryRun = $false, [bool]$StepsBlocked = $false)
    # Get-RouteEntryLines on the screen (or -Lines in that layout): each line masked, then wrapped
    # (under the text of a label line, under the text of a way on, else under its own indent), in
    # the text colour; the route lines of a connector a real run stops at in the warning colour.
    # $DryRun: Get-RouteEntryLines in the words of a dry run; $StepsBlocked: its real run takes no step.
    $inRoute = $false
    if (-not $Lines) { $Lines = @(Get-RouteEntryLines -Route $Route -DryRun $DryRun -StepsBlocked $StepsBlocked) }
    foreach ($l in $Lines) {
        $m = Protect-Text ([string]$l)
        if ($m -match '^      \S') { $inRoute = ($m -match '^      route  :'); $hang = 15 }
        elseif ($m -match '^ {15}[AB]\. ') { $hang = 18 }
        else { $hang = $m.Length - $m.TrimStart().Length }
        $c = $(if ($inRoute -and $Route.Stops) { $script:ui.Warn } else { $script:ui.Text })
        foreach ($wl in (Get-HangingLines -Text $m -Hang $hang)) { Write-Host ($c + $wl + $script:ui.Reset) }
    } }
function Get-DowntimeText { param($Routes, [bool]$Patch = $true)
    # What the YES prompt says about stopped services, from the routes ROUTE showed. A route may
    # install when it names the version it installs, or when only the connector can decide (Kind
    # unknowntarget, or notread on route A); a refused, stopped or up-to-date connector keeps its
    # services. Without routes (WinRM read after YES, or no path data) nothing is known before YES.
    # A connector already on its version still gets the Java4Shell patch when it lacks it, which
    # restarts its services; whether it lacks it is not read before YES. $Patch: the run applies
    # the patch (JavaPatchDir named, no -SkipJavaPatch).
    # Count: how many connectors may be installed on, -1 when not known; Text: the sentence. Pure.
    $all = @(@($Routes) | Where-Object { $null -ne $_ })
    $every = 'Each connector''s services stop for roughly 10 minutes while it upgrades.'
    if (-not $all.Count) { return [pscustomobject]@{ Count = -1; Text = $every } }
    $open = @($all | Where-Object { [string]$_.Kind -eq 'unknowntarget' -or ([string]$_.Kind -eq 'notread' -and -not $_.RouteB) }).Count
    $n = $open + @($all | Where-Object { [string]$_.InstallsVersion }).Count
    $but = $(if ($Patch -and @($all | Where-Object { [string]$_.Kind -eq 'same' }).Count) { ', unless the Java4Shell patch is missing on one: adding it restarts that connector''s services' } else { '' })
    $text = $(if ($n -eq 0) { "ROUTE shows nothing to install on the selected connectors, so no services are expected to stop$but. Each connector is checked again when the run reaches it." }
        elseif ($n -eq $all.Count) { $every }
        else { "Services stop for roughly 10 minutes on $(if ($open) { 'up to ' })$n of the $($all.Count) selected connectors, while each upgrades. ROUTE shows nothing to install on the others, whose services stay up$but." })
    return [pscustomobject]@{ Count = $n; Text = $text } }
function Get-RouteNotes { param($Routes, $Data, [bool]$DryRun = $false, [bool]$StepsBlocked = $false)
    # The notes said once per run after the ROUTE entries (the build contract, 5.5), each a text
    # that starts with 'Note', in the contract's order. $DryRun: the step note says that a real run
    # steps the connector ($StepsBlocked, SSH with -Parallel: a real run without -Parallel). Pure.
    $out = [System.Collections.Generic.List[string]]::new()
    $rs = @(@($Routes) | Where-Object { $null -ne $_ })
    $steps = @($rs | Where-Object { $_.Kind -eq 'step' })
    $routeB = @($rs | Where-Object { $_.Kind -eq 'uninstallreinstall' })
    $svc = { param($Of) [string]$Of.Entry.Services }
    if ($steps.Count) { $out.Add('Note: An in-place upgrade applies the settings of the fleet entry. A custom setting that is not in the fleet entry may be reset.') }
    $seenS = [System.Collections.Generic.List[string]]::new()
    foreach ($rt in $steps) {
        $s = [string]$rt.StepVersion
        if ($s -and -not $seenS.Contains($s)) { $seenS.Add($s); $out.Add("Note: $(if ($DryRun -and $StepsBlocked) { 'After a real run without -Parallel, a connector' } elseif ($DryRun) { 'After a real run, a connector' } else { 'A connector' }) stepped to $s stays on $s until the next run. Whether $s works against your Access service in the meantime was not tested by this tool.") }
    }
    if ($null -ne $Data) {
        $seenV = [System.Collections.Generic.List[string]]::new()
        foreach ($rt in $rs) {
            $v = [string]$rt.InstallsVersion
            if (-not $v -or @($seenV | Where-Object { Test-VersionCovers $_ $v }).Count) { continue }
            $seenV.Add($v)
            foreach ($e in @($Data.Paths)) {
                if ($null -eq $e -or -not (Test-VersionCovers ([string]$e.Version) $v)) { continue }
                foreach ($n in @($e.Notes)) { if ($n) { $out.Add("Note ($v, from upgrade-paths.psd1): $n") } }
                break
            }
        }
    }
    if (@($rs | Where-Object { $_.Kind -in 'step', 'direct', 'nodataentry', 'update' -and [string]$_.Generation -eq 'earlier' }).Count) {
        $out.Add('Note: The existing configuration file is reused. The upgrade procedure limits the reuse of an old file (its password rules, and the release it was generated after); if the installer rejects the file, generate a new one in the Access console and run again. This tool does not generate it.') }
    # route A: the selected User Auth connectors of one group end the run on different versions
    $mixed = $false
    foreach ($g in @($rs | Where-Object { $_.Kind -ne 'uninstallreinstall' -and [string]$_.EndVersion -and ((& $svc $_) -match 'UserAuthService') } | Group-Object -Property Tenant)) {
        $ends = [System.Collections.Generic.List[string]]::new()
        foreach ($rt in $g.Group) { $v = [string]$rt.EndVersion; if (-not @($ends | Where-Object { $_ -eq $v -or (Test-VersionCovers $_ $v) }).Count) { $ends.Add($v) } }
        if ($ends.Count -gt 1) { $mixed = $true }
    }
    if ($mixed) { $out.Add('Note: Access does not support mixed versions of the User Auth service. Take all of them through the same step in the same change window.') }
    if (@($routeB | Where-Object { (& $svc $_) -match 'UserAuthService' }).Count) { $out.Add('Note: Access does not support mixed versions of the User Auth service. Mixed versions are expected for a short time during the change; finish every User Auth connector within one change window.') }
    if ($routeB.Count) { $out.Add('Note: The procedure this route follows restarts the server after the uninstall. This tool does not; it stops only when a restart is reported as needed.') }
    if (@($routeB | Where-Object { (& $svc $_) -match 'KerberosAuthService|VirtualAppService' }).Count) { $out.Add('Note: The procedure this route follows says the service account for Kerberos Auth and Virtual App is in Domain Admins during the install and can be removed from it afterwards. Not tested with this tool''s silent install.') }
    return $out.ToArray() }
function Get-OnPremWarning { param($Data, [string[]]$Versions, [bool]$DryRun = $false)
    # The on-premises warning (the build contract, 5.6) for the highest of $Versions (what this run
    # installs) above the path data's OnPremises.LastVersion, or '' when none is above it. A version
    # the limit covers (a later update of that release) is not above it. $DryRun: what a real run
    # installs. Pure.
    if ($null -eq $Data -or $null -eq $Data.OnPremises) { return '' }
    $last = [string]$Data.OnPremises.LastVersion
    if (-not (ConvertTo-VersionParts $last)) { return '' }
    $top = ''
    foreach ($v in @($Versions | Where-Object { $_ })) {
        if (-not (ConvertTo-VersionParts $v) -or (Compare-VersionText $v $last) -le 0 -or (Test-VersionCovers $v $last)) { continue }
        if (-not $top -or (Compare-VersionText $v $top) -gt 0) { $top = $v }
    }
    if (-not $top) { return '' }
    return ("On-premises Access: $(if ($DryRun) { 'a real run' } else { 'this run' }) installs $top. The path data says $last is the last connector version supporting $($Data.OnPremises.Access) (source: $($Data.OnPremises.Source)). " +
        "If these connectors serve one of those on-premises releases, stop at $last. This tool cannot tell whether a tenant is on-premises. Per Omnissa Interoperability Matrix and Documentation, SaaS Access tenants support the latest Access Connector install.") }
function Get-RouteBTenantStops { param($Routes)
    # The stop for -ForceUninstallAndReinstall: one connector of an Access tenant per run (the build
    # contract, 5.8, B14). Of the routes that uninstall (Kind uninstallreinstall), two are of one
    # tenant when they are of the same fleet entry, when their entries name the same ConfigFile
    # (spaces around it, letter case and / against \ ignored), or when their reads found the same
    # host in TENANT_URL (letter case ignored); and so on through any route two of them share. One
    # STOP line for each tenant with more than one such connector, naming its fleet entries and their
    # connectors, in plan order. Pure.
    $rb = @(@($Routes) | Where-Object { $null -ne $_ -and [string]$_.Kind -eq 'uninstallreinstall' })
    $n = $rb.Count
    $keys = @(foreach ($x in $rb) {
        $k = [System.Collections.Generic.List[string]]::new()
        $nm = ([string]$x.Tenant).Trim().ToLowerInvariant(); if ($nm) { $k.Add("entry:$nm") }
        $cf = ''; if ($null -ne $x.Entry) { $cf = ([string]$x.Entry.ConfigFile).Trim().Replace('/', '\').ToLowerInvariant() }
        if ($cf) { $k.Add("config:$cf") }
        $url = ''; if ($null -ne $x.ReadData -and $null -ne $x.ReadData.Properties) { $url = ([string]$x.ReadData.Properties.TENANT_URL).Trim() }
        if ($url -match '^(?:[A-Za-z][A-Za-z0-9+.-]*://)?([^/:?#\s]+)') { $k.Add('host:' + $Matches[1].ToLowerInvariant()) }
        , $k.ToArray() })
    # each route's group: the lowest index it is joined to
    $grp = [int[]]::new($n); for ($i = 0; $i -lt $n; $i++) { $grp[$i] = $i }
    $top = { param([int]$i) while ($grp[$i] -ne $i) { $i = $grp[$i] }; $i }
    for ($i = 0; $i -lt $n; $i++) {
        for ($j = $i + 1; $j -lt $n; $j++) {
            $ki = @($keys[$i]); $kj = @($keys[$j])
            if (-not @($ki | Where-Object { $kj -contains $_ }).Count) { continue }
            $a = & $top $i; $b = & $top $j
            if ($a -ne $b) { $grp[[Math]::Max($a, $b)] = [Math]::Min($a, $b) }
        }
    }
    $out = [System.Collections.Generic.List[string]]::new()
    $done = @{}
    for ($i = 0; $i -lt $n; $i++) {
        $g = & $top $i
        if ($done.ContainsKey($g)) { continue }
        $done[$g] = $true
        $members = @(for ($j = 0; $j -lt $n; $j++) { if ((& $top $j) -eq $g) { $rb[$j] } })
        if ($members.Count -lt 2) { continue }
        $names = [System.Collections.Generic.List[string]]::new()
        foreach ($m in $members) { if (-not $names.Contains([string]$m.Tenant)) { $names.Add([string]$m.Tenant) } }
        $parts = @(foreach ($nm in $names) { "${nm}: " + (@($members | Where-Object { [string]$_.Tenant -eq $nm } | ForEach-Object { [string]$_.Host }) -join ', ') })
        $out.Add("STOP  -ForceUninstallAndReinstall: $($members.Count) connectors of one Access tenant would be uninstalled in one run (fleet $(if ($names.Count -eq 1) { 'entry' } else { 'entries' }) " + ($parts -join '; ') + '). Name one with -Connector; add it back and verify it before the next.')
    }
    return $out.ToArray() }
function Get-RecommendedLines { param([bool]$RouteB, [bool]$KerberosStep, [bool]$HotfixApplied, [bool]$DryRun = $false)
    # The text under RECOMMENDED - not done by this tool (the build contract, 5.7), line by line as it
    # is printed: the block for any in-place upgrade or step, the block for
    # -ForceUninstallAndReinstall when $RouteB, and the Kerberos Auth notice when $KerberosStep (a
    # Kerberos Auth group has a connector on an in-between step). $HotfixApplied: this run applies
    # the hotfix on every connector it uninstalls and installs fresh, so item 11 may say that the new
    # service files carry its line; otherwise item 11 says that this run does not apply it ($DryRun:
    # that a real run does not). Pure.
    $l = [System.Collections.Generic.List[string]]::new()
    foreach ($x in @(
        '  Recommended before the run, so that sign-in and sync stay available:'
        '  1. Move this connector out of the services it runs:'
        '     - Directory Sync: Integrations > Directories > each directory >'
        '       Sync Settings > Sync Host Service.'
        '     - User Auth and Kerberos Auth: Integrations > Connector'
        '       Authentication Methods > each method > Select Service Hosts.'
        '     - Virtual App Collections: Resources > Virtual Apps Collections >'
        '       each collection > Connector.'
        '  Also, from the upgrade procedure:'
        '  2. Take a snapshot of the connector''s virtual machine before each'
        '     step.'
        '  3. Check that another connector serves each service this one runs.'
        '  4. Instead of moving it out, the procedure for an in-place upgrade'
        '     suspends the connector''s services: Integrations > Connectors >'
        '     the connector > Manage.'
        '  5. Kerberos Auth behind a load balancer: take it out of the pool.'
        '  6. Write down the order of every list before you change it, and put'
        '     the connector back the same way after the run and your checks.'
        '  Suspending the services is the vendor''s stated pre-check for an'
        '  in-place upgrade. Moving the connector out of the lists is field'
        '  practice from the upgrade guide, built on the vendor''s'
        '  high-availability pages. Neither was tested with this tool; further'
        '  testing is needed on what is possible.')) { $l.Add($x) }
    if ($RouteB) {
        $l.Add('')
        # item 11: the hotfix line is in the new service files only where this run applies it
        $item11 = $(if ($HotfixApplied) { @(
            '     services (do not copy old files back: the hotfix line is in the'
            '     new ones), then run -Mode Verify to see that the hotfix flag is'
            '     still there; check the connector is active in the console; add'
            '     it back to every list in the order you wrote down; return it to'
            '     the load balancer pool.') } else { @(
            '     services (do not copy old files back), then run -Mode Verify:'
            $(if ($DryRun) { '     a real run does not apply the hotfix, so Verify shows its flag' } else { '     this run does not apply the hotfix, so Verify shows its flag' })
            '     missing; check the connector is active in the console; add it'
            '     back to every list in the order you wrote down; return it to the'
            '     load balancer pool.') })
        foreach ($x in @(
            '  For the uninstall and reinstall, also from the procedure for this'
            '  route (field practice, built from two vendor procedures):'
            '  7. Take the snapshot before the run. Reverting it restores the'
            '     server only, not changes made in the console.'
            '  8. The procedure takes this connector out of every list, not only'
            '     down the order. Directory Sync and Virtual Apps Collections: put'
            '     another connector first AND remove this connector from the list,'
            '     then save. Authentication methods (Kerberos included): clear it.'
            '     Repeat for every directory, method and collection. The procedure'
            '     then confirms that sync, each sign-in method and a virtual app'
            '     work without it.'
            '  9. The vendor''s uninstall procedure says to delete this connector''s'
            '     services in the console before the uninstall: Integrations >'
            '     Connectors > the connector > Manage > delete each service. The'
            '     procedure says this cannot be undone and a snapshot does not'
            '     bring the services back. This tool cannot check whether you did'
            '     it and does not need it to run. In the lab, with and without'
            '     this step, the connector came back in the console as one entry'
            '     with its services active (connectors without Kerberos Auth).'
            ' 10. Record what the reinstall loses (listed above per connector).'
            ' 11. After the run, in the procedure''s order: apply your recorded'
            '     edits to the service .xml files by hand and restart those') + $item11 + @(
            ' 12. After the last connector: every connector that runs User Auth on'
            '     the same version and the same patch.'
            '  Apart from item 9, none of this was tested with this tool; further'
            '  testing is needed.')) { $l.Add($x) }
    }
    if ($KerberosStep) {
        $l.Add('')
        foreach ($x in @(
            '      Kerberos Auth: on a step that ends below the group''s installer'
            '      this tool may not be able to put the PFX certificate back.'
            '      Until the last step the connector may serve a certificate'
            '      clients do not trust, and Kerberos sign-in through it may fail.'
            '      Recommended: take it out of the Kerberos method''s service hosts'
            '      and the load balancer pool first. Not tested with this tool;'
            '      further testing is needed.')) { $l.Add($x) }
    }
    return $l.ToArray() }
function Get-VerifyUpgradeLine { param($State, $T, $Data = $(if ($script:PathData) { $script:PathData.Data } else { $null }))
    # -Mode Verify: the line under a connector's state that says what an upgrade to its group's
    # installer takes (the build contract, 5.11); '' without the path data or without a known
    # installer version. It never changes the colour of the connector's line. Pure.
    if ($null -eq $Data -or $null -eq $State) { return '' }
    $tv = Get-GroupInstallerVersion -T $T
    if (-not $tv) { return '' }
    $Ts = Get-DataVersionFor -Data $Data -Version $tv; if (-not $Ts) { $Ts = $tv }
    $instV = [string]$State.InstalledVersion
    if (-not $instV) {
        if (@(@($State.Unknown) | Where-Object { $null -ne $_ }).Count) { return 'upgrade: refused (unknown connector-like product)' }
        if (@(@($State.Legacy) | Where-Object { $null -ne $_ }).Count) { return 'upgrade: refused (legacy family)' }
        if (@(@(@($State.Services) + @($State.OtherServices)) | Where-Object { $null -ne $_ }).Count) { return 'upgrade: refused (services without a product)' }
        return "upgrade: nothing installed; a run installs $Ts fresh"
    }
    $In = ConvertTo-NormVersionText $instV
    if (-not $In) { return '' }
    $c = Compare-VersionText $tv $In
    if ($c -lt 0) { return "upgrade: none (the installed version is newer than the group's installer, $Ts)" }
    if ($c -eq 0) { return "upgrade: none needed (on the group's installer, $Ts)" }
    $Iv = $(if (ConvertTo-VersionParts $instV) { $instV } else { $In })
    $rule = Get-PathRule -Data $Data -Installed $Iv -Target $tv
    # a path that is not checked goes straight to the group's installer: the on-premises suffix when
    # that is above the limit (and not a later update of it), as on a chain below
    $last = [string]$Data.OnPremises.LastVersion
    $opT = ''; if ($last -and (ConvertTo-VersionParts $last) -and (ConvertTo-VersionParts $Ts) -and (Compare-VersionText $Ts $last) -gt 0 -and -not (Test-VersionCovers $Ts $last)) { $opT = " (on-premises Access: stop at $last; see upgrade-paths.psd1)" }
    if ($rule -eq 'nodataentry') { return "upgrade: $instV -> ${Ts}: not checked (the path data has no entry for $Ts)$opT" }
    if ($rule -eq 'update') { return "upgrade: $instV -> ${Ts}: not checked (a later update of a listed release)$opT" }
    $chain = @(Get-UpgradeChain -Data $Data -Installed $Iv -Target $tv)
    if (-not $chain.Count) {
        $unproven = [bool]@(@($Data.Unproven.Versions) | Where-Object { $_ -and (Test-VersionCovers ([string]$_) $Iv) }).Count
        return ("upgrade: $instV -> ${Ts}: no step path is known; only -ForceUninstallAndReinstall is offered" + $(if ($rule -eq 'below' -or $unproven) { ' (not proven from this version)' } else { '' }))
    }
    $line = "upgrade: $instV -> $Ts needs $($chain.Count) " + $(if ($chain.Count -eq 1) { 'step' } else { 'steps' }) + ' (' + ($chain -join ', ') + ')'
    $last = [string]$Data.OnPremises.LastVersion
    if ($last -and (ConvertTo-VersionParts $last) -and @($chain | Where-Object { (Compare-VersionText $_ $last) -gt 0 -and -not (Test-VersionCovers $_ $last) }).Count) { $line += " (on-premises Access: stop at $last; see upgrade-paths.psd1)" }
    return $line }
function Read-ConnectorWinRM { param($Session, [string]$HostName)
    # The read of -Mode Discover over an open WinRM session (1.7.0): its script (DiscoverRemoteScript,
    # read-only) runs in the session, and what it writes to the console is caught there, since a
    # remote [Console]::Out does not reach this machine. Returns Host, Ok, Data and Error, as
    # Invoke-ConnectorDiscovery does.
    $res = [pscustomobject]@{ Host = $HostName; Ok = $false; Data = $null; Error = '' }
    try {
        $outText = Invoke-Command -Session $Session -ArgumentList $script:DiscoverRemoteScript -ErrorAction Stop -ScriptBlock { param($t)
            $sw = New-Object System.IO.StringWriter; $old = [Console]::Out; [Console]::SetOut($sw)
            try { & ([scriptblock]::Create($t)) } finally { [Console]::SetOut($old) }; $sw.ToString() }
        $text = (@($outText) | ForEach-Object { [string]$_ }) -join "`n"
        $cands = @(foreach ($line in ($text -split "`r?`n")) { $i = $line.IndexOf('DISCOVER_JSON:'); if ($i -ge 0) { $line.Substring($i + 14).Trim() } })
        $data = $null
        foreach ($j in $cands) { try { $data = $j | ConvertFrom-Json -ErrorAction Stop; if ($null -ne $data) { break } } catch { $data = $null } }
        if ($null -ne $data) { $res.Ok = $true; $res.Data = $data }
        elseif ($cands.Count) { $res.Error = 'the discovery result could not be read' }
        else { $res.Error = 'the connector returned no discovery result' }
    } catch { $res.Error = ((Protect-Text ([string]$_.Exception.Message)) -replace '\s+', ' ').Trim() }
    return $res }
function Get-WinRMCredentialFor { param($T)
    # The WinRM sign-in for one tenant's connectors, asked once per run: -Credential, else the prompt
    # the secrets loop has shown since 1.5. With -ForceUninstallAndReinstall it is asked before
    # ROUTE and YES (1.7.0), so that each connector can be read first; the secrets loop then finds
    # it in $creds and does not ask again.
    $n = [string]$T.Name
    if ($creds.ContainsKey($n)) { return $creds[$n] }
    $c = if ($Credential) { $Credential } else { Read-UiCredential "Domain admin sign-in for tenant $n connectors:" }
    # masked like every other password, should an error text ever echo it
    Register-Secret $c.GetNetworkCredential().Password
    Add-AuditAccount 'winrm' $c.UserName
    $creds[$n] = $c
    return $c }

# >>> connector generations (the same text in the wrapper, the helper, the orchestrator and its Discover script)
$ConnectorGenerations = @(
    [pscustomobject]@{ Key = 'current'; Product = 'Access Connector'; Folder = 'Access Connector'; RegistryKey = 'SOFTWARE\Omnissa\Access Connector'; Services = [ordered]@{ DirectorySyncService = 'AccessDirectorySyncService'; UserAuthService = 'AccessUserAuthService'; KerberosAuthService = 'AccessKerberosAuthService'; VirtualAppService = 'AccessVirtualAppService' } }
    [pscustomobject]@{ Key = 'earlier'; Product = 'Workspace ONE Access Connector'; Folder = 'Workspace ONE Access'; RegistryKey = 'SOFTWARE\VMware\Workspace ONE Access'; Services = [ordered]@{ DirectorySyncService = 'DirectorySyncService'; UserAuthService = 'UserAuthService'; KerberosAuthService = 'KerberosAuthService'; VirtualAppService = 'VirtualAppService' } }
)
$ConnectorLegacyProducts = @('VMware Identity Manager Connector')
$ConnectorServiceFolders = [ordered]@{ DirectorySyncService = 'Directory Sync Service'; UserAuthService = 'User Auth Service'; KerberosAuthService = 'Kerberos Auth Service'; VirtualAppService = 'Virtual App Service' }
# <<< connector generations
$script:TenantKeys = @('Name','Installer','InstallerVersion','ExpectVersionPrefix','ConfigFile','TrustStore','Pfx','Services',
    'ServiceAccount','Syslog','ForceReinstall','Connectors','InstallDir','EnableFips','DirectorySyncPort','UserAuthPort',
    'KerberosAuthPort','VirtualAppPort','ProxyHost','ProxyPort','ProxyUser','NonProxyHosts')
function Get-TenantOptionProblems { param($T)
    # What is wrong with the installer settings of one fleet entry. Nothing is contacted.
    $p = [System.Collections.Generic.List[string]]::new(); $n = $T.Name
    $seen = @{}
    foreach ($k in 'DirectorySyncPort','UserAuthPort','KerberosAuthPort','VirtualAppPort','ProxyPort') {
        if ($null -eq $T[$k] -or [string]$T[$k] -eq '') { continue }
        $v = 0
        if (-not [int]::TryParse([string]$T[$k], [ref]$v) -or $v -lt 1 -or $v -gt 65535) { $p.Add("${n} ${k}: '$($T[$k])' is not a port number (1 to 65535)"); continue }
        if ($k -ne 'ProxyPort') { if ($seen.ContainsKey($v)) { $p.Add("${n} ${k}: port $v is already used by $($seen[$v])") } else { $seen[$v] = $k } }
    }
    if ($null -ne $T.EnableFips -and $T.EnableFips -isnot [bool]) { $p.Add("${n} EnableFips: use `$true or `$false") }
    if ($T.InstallDir -and (([string]$T.InstallDir -notmatch '^[A-Za-z]:\\') -or ([string]$T.InstallDir -match '["%]'))) {
        $p.Add("${n} InstallDir: '$($T.InstallDir)' is not a full Windows path such as 'D:\Program Files' (the connector goes in its Access Connector folder)") }
    foreach ($k in 'ProxyHost','ProxyUser','NonProxyHosts') { if ($T[$k] -and ([string]$T[$k] -match '[\s"]')) { $p.Add("${n} ${k}: spaces and double quotes are not allowed") } }
    if (-not $T.ProxyHost) { foreach ($k in 'ProxyPort','ProxyUser','NonProxyHosts') { if ($T[$k]) { $p.Add("${n} $k is set but ProxyHost is not") } } }
    return ,$p }
function Format-TenantOptions { param($T)
    # The installer settings of one fleet entry, in one line; '' when it uses the installer defaults.
    $parts = @()
    if ($T.InstallDir) { $parts += "install folder $(([string]$T.InstallDir).TrimEnd('\'))\Access Connector" }
    if ($T.EnableFips) { $parts += 'FIPS mode' }
    $ports = @(foreach ($k in @(@('DirectorySyncPort','DS'),@('UserAuthPort','UA'),@('KerberosAuthPort','KA'),@('VirtualAppPort','VA'))) { if ($T[$k[0]]) { "$($k[1])=$($T[$k[0]])" } })
    if ($ports.Count) { $parts += 'ports ' + ($ports -join ' ') }
    if ($T.ProxyHost) {
        $px = 'proxy ' + $T.ProxyHost + $(if ($T.ProxyPort) { ":$($T.ProxyPort)" } else { '' })
        $more = @(); if ($T.ProxyUser) { $more += "user $($T.ProxyUser)" }; if ($T.NonProxyHosts) { $more += "direct to $($T.NonProxyHosts)" }
        if ($more.Count) { $px += ' (' + ($more -join '; ') + ')' }
        $parts += $px
    }
    return ($parts -join ', ') }
function Test-FleetNameSame { param([string]$A, [string]$B)
    # True when two fleet entry Names are one Name to a run: compared without the spaces before and
    # after them, which -Tenant takes off what it is given, and without regard to letter case, as
    # the run compares them (-Tenant by PowerShell's own comparison, the run's tables by the ordinal
    # one); two names that either finds equal are one Name. Get-FleetNameProblems and the draft of
    # -Mode Discover (ConvertTo-DiscoveredRows) compare Names with this.
    $x = ([string]$A).Trim(); $y = ([string]$B).Trim()
    return ([string]::Equals($x, $y, [StringComparison]::OrdinalIgnoreCase) -or $x -eq $y) }
function Get-FleetNameProblems { param([object[]]$Entries)
    # What keeps the fleet entries from each having a Name of its own, one line each: 'entry <n>
    # has no Name' for an entry whose Name is missing or blank, and for each Name that more than
    # one entry has, those entries with the Name as each writes it: "'TENANT1' (entry 1),
    # 'tenant1' (entry 3)". Entries are counted from 1, in the order of the fleet file. Names are
    # compared as the run compares them (Test-FleetNameSame): without regard to letter case and
    # without the spaces before and after them. Nothing when every entry has a Name of its own. An
    # entry that is nothing at all ($null: a fleet file without Tenants gives one) is passed over,
    # its number kept.
    $list = @($Entries)
    $shown = [System.Collections.Generic.List[string]]::new()
    $key = [System.Collections.Generic.List[string]]::new()
    foreach ($e in $list) {
        $n = ''
        if ($e -is [System.Collections.IDictionary] -and $null -ne $e['Name']) { $n = [string]$e['Name'] }
        $shown.Add($n); $key.Add($n.Trim())
    }
    $lines = [System.Collections.Generic.List[string]]::new()
    $told = @{}
    for ($i = 0; $i -lt $list.Count; $i++) {
        if ($null -eq $list[$i]) { continue }
        if (-not $key[$i]) { $lines.Add("entry $($i + 1) has no Name"); continue }
        if ($told.ContainsKey($i)) { continue }
        $same = @($i)
        for ($j = $i + 1; $j -lt $list.Count; $j++) {
            if (-not $key[$j] -or $told.ContainsKey($j)) { continue }
            if (Test-FleetNameSame $key[$i] $key[$j]) { $same += $j }
        }
        if ($same.Count -lt 2) { continue }
        foreach ($j in $same) { $told[$j] = $true }
        $lines.Add((@($same | ForEach-Object { "'" + $shown[$_] + "' (entry " + ($_ + 1) + ')' }) -join ', '))
    }
    return @($lines) }

function Get-StagingGaps { param([string]$Root, $T)
    # The files tenant $T needs that are not under $Root.
    $gaps = [System.Collections.Generic.List[string]]::new()
    foreach ($k in 'Installer','ConfigFile','TrustStore','Pfx') {
        if ($T[$k] -and -not (Test-Path -LiteralPath (Join-Path $Root $T[$k]))) { $gaps.Add("$($T.Name) ${k}: $($T[$k])") }
    }
    return $gaps
}
function Find-StagedCopy { param($T)
    # Another copy of the staging folder (on another share, say) that holds everything tenant $T
    # needs, or nothing. Tried on every mounted volume (macOS) or drive (Windows): this folder's
    # own path, and each path listed under StagingFolders in the fleet file. Entries there that
    # are full paths are tried as they are. Reads only; never slow enough to matter on the
    # error path it serves.
    $trim = [char[]]'/\'
    $here = [string]$script:StagingRoot
    try { $here = (Resolve-Path -LiteralPath $script:StagingRoot -ErrorAction Stop).ProviderPath } catch { }
    $here = $here.TrimEnd($trim)
    $roots = @()
    try {
        if ($IsMacOS) { $roots = @(Get-ChildItem -LiteralPath '/Volumes' -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }) }
        elseif ($IsWindows) { $roots = @([IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady } | ForEach-Object { $_.RootDirectory.FullName }) }
    } catch { }
    $rel = [System.Collections.Generic.List[string]]::new(); $cands = [System.Collections.Generic.List[string]]::new()
    foreach ($v in $roots) {
        $vv = $v.TrimEnd($trim) + [IO.Path]::DirectorySeparatorChar
        if ($here.Length -gt $vv.Length -and $here.StartsWith($vv, [StringComparison]::OrdinalIgnoreCase)) { $rel.Add($here.Substring($vv.Length)); break }
    }
    foreach ($e in @($script:FleetData.StagingFolders)) {
        $e = ([string]$e).Trim(); if (-not $e) { continue }
        if ([IO.Path]::IsPathRooted($e) -or $e -match '^\\\\') { $cands.Add($e) } elseif (-not $rel.Contains($e)) { $rel.Add($e) }
    }
    foreach ($v in $roots) { foreach ($r in $rel) { $cands.Add((Join-Path $v $r)) } }
    foreach ($c in $cands) {
        try {
            if (-not (Test-Path -LiteralPath $c -PathType Container)) { continue }
            $full = (Resolve-Path -LiteralPath $c -ErrorAction Stop).ProviderPath.TrimEnd($trim)
            if ($full -eq $here) { continue }
            if (@(Get-StagingGaps -Root $full -T $T).Count) { continue }
            if (-not $script:FleetData.InstallScript -or -not (Test-Path -LiteralPath (Join-Path $full $script:FleetData.InstallScript))) { continue }
            if (-not $SkipJavaPatch -and $script:FleetData.JavaPatchDir -and -not (Test-Path -LiteralPath (Join-Path $full $script:FleetData.JavaPatchDir 'Java4shellPatch.bat'))) { continue }
            return $full
        } catch { }
    }
    return $null
}

# ------------------------------------------------- spreadsheet import, discovery
# Reading and checking a spreadsheet, and writing the fleet file (-ImportFleet)
# ------------------------------------------------------------ spreadsheet import (-ImportFleet)
# Admin side only (PowerShell 7). Reads a sheet of connectors (.csv, .txt, .tsv or .xlsx), checks it
# by the import rules, turns it into fleet entries, writes the fleet file text and checks what the
# written file reads back as. Nothing here contacts a connector, prints, or stops the run: every
# problem and warning is returned to the caller. The cell values of a column whose header looks
# like a password are never kept, compared, returned or shown.
#
# Use by -ImportFleet:
#   $tbl  = Read-FleetTable -Path $file                             # its Problems/Warnings first
#   $conv = ConvertFrom-FleetRows -Table $tbl -StagingRoot $root    # then these (its own only)
#   any problem: stop, nothing is written
#   $text = ConvertTo-FleetFileText -Tenants $conv.Tenants -TopLevel $top -Source <file name> -Generator <script version> -Stamp <date>
#   write $text as UTF-8 without a BOM (it already has CRLF line ends)
#   $diff = @(Compare-FleetData -Tenants $conv.Tenants -TopLevel $top -Actual (Import-PowerShellDataFile -LiteralPath $target))
# $top is the existing fleet file's top-level settings, or $null for a new file.

$script:FleetColumns = @('Group','Host','SshUser','Installer','InstallerVersion','ExpectVersionPrefix','ConfigFile',
    'Services','ServiceAccount','Pfx','TrustStore','Syslog','ForceReinstall','InstallDir','EnableFips',
    'DirectorySyncPort','UserAuthPort','KerberosAuthPort','VirtualAppPort','ProxyHost','ProxyPort','ProxyUser',
    'NonProxyHosts','Notes')

function Get-FleetImportColumnLetter { param([int]$Number)
    # How a spreadsheet names column $Number: 1 is A, 27 is AA.
    $s = ''; $n = $Number
    while ($n -gt 0) { $m = [int](($n - 1) % 26); $s = [string][char](65 + $m) + $s; $n = [int][math]::Floor(($n - 1) / 26) }
    return $s }

function Get-FleetImportDistance { param([string]$A, [string]$B)
    # Edit distance between two header names, to suggest the column a misspelling was meant to be.
    $prev = [int[]](0..$B.Length)
    for ($i = 1; $i -le $A.Length; $i++) {
        $cur = [int[]]::new($B.Length + 1); $cur[0] = $i
        for ($j = 1; $j -le $B.Length; $j++) {
            $cost = 1; if ($A[$i - 1] -ceq $B[$j - 1]) { $cost = 0 }
            $cur[$j] = [math]::Min([math]::Min($prev[$j] + 1, $cur[$j - 1] + 1), $prev[$j - 1] + $cost)
        }
        $prev = $cur
    }
    return $prev[$B.Length] }

function Get-FleetImportHeaderKey { param([string]$Header)
    # What one header cell means. Kind: Column (Name = canonical column), Ignored (Notes, or a header
    # that starts with #), Password, Empty or Unknown (Hint = the column it was probably meant to be).
    # Case, spaces, underscores, hyphens and dots do not matter.
    $t = ([string]$Header).Replace([string][char]0xFEFF, '').Trim()
    $k = ($t -replace '[\s_.\-]', '').ToLowerInvariant()
    if (-not $t) { return [pscustomobject]@{ Kind = 'Empty'; Name = $null; Hint = $null } }
    # before anything else, so even an ignored '# password' column is refused
    if ($k -match 'pass|pwd|secret|token|credential') { return [pscustomobject]@{ Kind = 'Password'; Name = $null; Hint = $null } }
    if ($t.StartsWith('#')) { return [pscustomobject]@{ Kind = 'Ignored'; Name = $null; Hint = $null } }
    $known = [ordered]@{}
    foreach ($c in $script:FleetColumns) { $known[$c.ToLowerInvariant()] = $c }
    $known['name'] = 'Group'; $known['tenant'] = 'Group'; $known['connector'] = 'Host'; $known['server'] = 'Host'
    if ($known.Contains($k)) {
        if ($known[$k] -eq 'Notes') { return [pscustomobject]@{ Kind = 'Ignored'; Name = 'Notes'; Hint = $null } }
        return [pscustomobject]@{ Kind = 'Column'; Name = $known[$k]; Hint = $null } }
    $best = $null; $bestD = 3
    foreach ($c in $known.Keys) { $d = Get-FleetImportDistance $k $c; if ($d -lt $bestD) { $best = $known[$c]; $bestD = $d } }
    if (-not $best) {
        $long = 0
        foreach ($c in $known.Keys) { if ($c.Length -ge 4 -and $k.Contains($c) -and $c.Length -gt $long) { $best = $known[$c]; $long = $c.Length } }
    }
    return [pscustomobject]@{ Kind = 'Unknown'; Name = $null; Hint = $best } }

function Read-FleetImportBytes { param([string]$Path)
    # The whole file, read even while Excel has it open (Excel keeps it open for writing).
    $share = [IO.FileShare]([int][IO.FileShare]::ReadWrite -bor [int][IO.FileShare]::Delete)
    $fs = [IO.FileStream]::new($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share)
    try { $ms = [IO.MemoryStream]::new(); $fs.CopyTo($ms); return ,$ms.ToArray() } finally { $fs.Dispose() } }

function ConvertFrom-FleetImportBytes { param([byte[]]$Bytes)
    # Text of a delimited file. A byte-order mark decides (UTF-8, UTF-16LE, UTF-16BE); without one,
    # UTF-16 is recognised by its zero bytes, else UTF-8, else Windows-1252 when the bytes are not
    # valid UTF-8 (Excel 'CSV (Comma delimited)' writes the Windows code page).
    $n = $Bytes.Length
    $utf8 = [Text.UTF8Encoding]::new($false)
    if ($n -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        $t = $utf8.GetString($Bytes, 3, $n - 3); return [pscustomobject]@{ Encoding = 'UTF-8 with BOM'; Text = $t } }
    if ($n -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) {
        $t = [Text.Encoding]::Unicode.GetString($Bytes, 2, $n - 2); return [pscustomobject]@{ Encoding = 'UTF-16LE'; Text = $t } }
    if ($n -ge 2 -and $Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF) {
        $t = [Text.Encoding]::BigEndianUnicode.GetString($Bytes, 2, $n - 2); return [pscustomobject]@{ Encoding = 'UTF-16BE'; Text = $t } }
    if ($n -ge 4 -and $Bytes[0] -ne 0 -and $Bytes[1] -eq 0 -and $Bytes[2] -ne 0 -and $Bytes[3] -eq 0) {
        $t = [Text.Encoding]::Unicode.GetString($Bytes); return [pscustomobject]@{ Encoding = 'UTF-16LE (no BOM)'; Text = $t } }
    if ($n -ge 4 -and $Bytes[0] -eq 0 -and $Bytes[1] -ne 0 -and $Bytes[2] -eq 0 -and $Bytes[3] -ne 0) {
        $t = [Text.Encoding]::BigEndianUnicode.GetString($Bytes); return [pscustomobject]@{ Encoding = 'UTF-16BE (no BOM)'; Text = $t } }
    try { $t = [Text.UTF8Encoding]::new($false, $true).GetString($Bytes); return [pscustomobject]@{ Encoding = 'UTF-8'; Text = $t } } catch { }
    $enc = $null
    try { $enc = [Text.Encoding]::GetEncoding(1252) } catch { $enc = [Text.Encoding]::Latin1 }
    $t = $enc.GetString($Bytes)
    return [pscustomobject]@{ Encoding = 'Windows-1252'; Text = $t } }

function Get-FleetImportDelimiter { param([string]$Text)
    # From the first line that holds anything (the header): tab when it has one, else the more
    # frequent of ';' and ',' outside quotes, comma on a tie.
    $tab = 0; $semi = 0; $comma = 0; $content = $false; $inQ = $false
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]
        if ($ch -eq [char]'"') { $inQ = -not $inQ; $content = $true; continue }
        if ($inQ) { continue }
        if ($ch -eq [char]"`r" -or $ch -eq [char]"`n") {
            if ($content) { break }
            $tab = 0; $semi = 0; $comma = 0; continue }
        if ($ch -eq [char]"`t") { $tab++ }
        elseif ($ch -eq [char]';') { $semi++ }
        elseif ($ch -eq [char]',') { $comma++ }
        elseif (-not [char]::IsWhiteSpace($ch)) { $content = $true }
    }
    if ($tab) { return "`t" }
    if ($semi -gt $comma) { return ';' }
    return ',' }

function Split-FleetImportDelimited { param([string]$Text, [char]$Delimiter)
    # Records of delimited text: quoted cells, doubled quotes, delimiters and line breaks inside
    # quotes. A record ends at CRLF, LF or a lone CR. RowNumber counts records from 1, which is the
    # row number a spreadsheet shows (a cell holding a line break does not start a new row).
    $records = [System.Collections.Generic.List[object]]::new()
    $problems = [System.Collections.Generic.List[string]]::new()
    $cells = [System.Collections.Generic.List[string]]::new()
    $sb = [System.Text.StringBuilder]::new()
    $q = [char]'"'
    $specials = [char[]]@($Delimiter, $q, [char]"`r", [char]"`n")
    $row = 1; $inQ = $false; $quoted = $false; $qRow = 0
    $i = 0; $n = $Text.Length
    while ($i -lt $n) {
        if ($inQ) {
            $j = $Text.IndexOf($q, $i)
            if ($j -lt 0) { [void]$sb.Append($Text, $i, $n - $i); $i = $n; break }
            if ($j -gt $i) { [void]$sb.Append($Text, $i, $j - $i) }
            if ($j + 1 -lt $n -and $Text[$j + 1] -eq $q) { [void]$sb.Append($q); $i = $j + 2; continue }
            $inQ = $false; $i = $j + 1; continue
        }
        $j = $Text.IndexOfAny($specials, $i)
        if ($j -lt 0) { [void]$sb.Append($Text, $i, $n - $i); $i = $n; break }
        if ($j -gt $i) { [void]$sb.Append($Text, $i, $j - $i) }
        $ch = $Text[$j]
        if ($ch -eq $q) {
            # a quote opens a quoted cell only at its start (spaces before it are dropped)
            if (-not $quoted -and $sb.ToString().Trim().Length -eq 0) { [void]$sb.Clear(); $inQ = $true; $quoted = $true; $qRow = $row }
            else { [void]$sb.Append($q) }
            $i = $j + 1; continue
        }
        if ($ch -eq $Delimiter) { $cells.Add($sb.ToString()); [void]$sb.Clear(); $quoted = $false; $i = $j + 1; continue }
        $cells.Add($sb.ToString()); [void]$sb.Clear(); $quoted = $false
        $records.Add([pscustomobject]@{ RowNumber = $row; Cells = $cells.ToArray() }); $cells.Clear(); $row++
        if ($ch -eq [char]"`r" -and $j + 1 -lt $n -and $Text[$j + 1] -eq [char]"`n") { $i = $j + 2 } else { $i = $j + 1 }
    }
    if ($inQ) { $problems.Add("row ${qRow}: a quoted cell is not closed (a double quote is missing), so the rest of the file was read as one cell") }
    if ($sb.Length -gt 0 -or $cells.Count -gt 0 -or $quoted) {
        $cells.Add($sb.ToString())
        $records.Add([pscustomobject]@{ RowNumber = $row; Cells = $cells.ToArray() })
    }
    return [pscustomobject]@{ Records = $records.ToArray(); Problems = $problems.ToArray() } }

function Read-FleetImportZipXml { param($Entries, [string]$Name)
    # One XML part of a workbook, or $null when the workbook does not have it. No DTDs, nothing
    # fetched from outside, whitespace kept (a rich-text run may be just a space).
    $e = $Entries[$Name]
    if ($null -eq $e) { return $null }
    $set = [System.Xml.XmlReaderSettings]::new()
    $set.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $set.XmlResolver = $null
    $doc = [System.Xml.XmlDocument]::new(); $doc.PreserveWhitespace = $true; $doc.XmlResolver = $null
    $st = $e.Open()
    try { $rd = [System.Xml.XmlReader]::Create($st, $set); try { $doc.Load($rd) } finally { $rd.Dispose() } } finally { $st.Dispose() }
    return ,$doc }

function Get-FleetImportXlsxText { param($Node)
    # Text of a shared string (<si>) or an inline string (<is>): its own <t>, or the <t> of each
    # rich-text run (<r>). Phonetic guides (<rPh>) are left out; _xHHHH_ escapes are decoded.
    if ($null -eq $Node) { return '' }
    $sb = [System.Text.StringBuilder]::new()
    foreach ($ch in $Node.ChildNodes) {
        if ($ch.LocalName -eq 't') { [void]$sb.Append($ch.InnerText) }
        elseif ($ch.LocalName -eq 'r') { foreach ($rt in $ch.ChildNodes) { if ($rt.LocalName -eq 't') { [void]$sb.Append($rt.InnerText) } } }
    }
    return ($sb.ToString() -replace '_x([0-9A-Fa-f]{4})_', { [string][char][Convert]::ToInt32($_.Groups[1].Value, 16) }) }

function Read-FleetImportXlsx { param([byte[]]$Bytes)
    # Cells of the FIRST worksheet in workbook order (workbook.xml and its relationships, not the
    # part's file name), as records (RowNumber = the real row index; Cells: column A first). Cells
    # are placed by their r reference. Shared strings (plain and rich text), inline strings, cached
    # formula text (t="str"), booleans (TRUE/FALSE) and numbers (invariant culture, at most 15
    # significant digits as Excel shows them, whole numbers without .0). A cell merged down one
    # column gives its value to every row of the merge. Error cells (#REF! ...) are listed.
    $problems = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()
    $records = [System.Collections.Generic.List[object]]::new()
    $errorCells = [System.Collections.Generic.List[object]]::new()
    $sheetName = $null; $sheetCount = 0
    $ms = [IO.MemoryStream]::new($Bytes)
    $zip = $null
    try { $zip = [IO.Compression.ZipArchive]::new($ms, [IO.Compression.ZipArchiveMode]::Read) }
    catch {
        $problems.Add('it is not a readable .xlsx workbook (an older .xls renamed, or a workbook saved with a password?); save it as .xlsx without a password, or as .csv')
        return [pscustomobject]@{ Records = $records.ToArray(); ErrorCells = $errorCells.ToArray(); Problems = $problems.ToArray(); Warnings = $warnings.ToArray(); Sheet = $sheetName; SheetCount = $sheetCount } }
    try {
        $entries = @{}
        foreach ($en in $zip.Entries) { $entries[$en.FullName.Replace('\', '/').TrimStart('/')] = $en }
        $resolve = { param([string]$Dir, [string]$Target)
            # a relationship target as a part name inside the package
            $tg = ([string]$Target).Replace('\', '/')
            if ($tg.StartsWith('/')) { return $tg.TrimStart('/') }
            $parts = [System.Collections.Generic.List[string]]::new()
            $whole = if ($Dir) { $Dir + '/' + $tg } else { $tg }
            foreach ($seg in ($whole -split '/')) {
                if ($seg -eq '..') { if ($parts.Count) { $parts.RemoveAt($parts.Count - 1) } }
                elseif ($seg -and $seg -ne '.') { $parts.Add($seg) }
            }
            return ($parts -join '/') }
        $relsOf = { param([string]$Part)
            # Id -> Type and Target of the relationships of one part ('' = the package itself)
            $dir = ''; $file = $Part
            $cut = $Part.LastIndexOf('/')
            if ($cut -ge 0) { $dir = $Part.Substring(0, $cut); $file = $Part.Substring($cut + 1) }
            $relPath = if ($dir) { $dir + '/_rels/' + $file + '.rels' } else { '_rels/' + $file + '.rels' }
            $map = @{}
            $x = Read-FleetImportZipXml $entries $relPath
            if ($null -ne $x) {
                foreach ($node in $x.DocumentElement.ChildNodes) {
                    if ($node.LocalName -ne 'Relationship') { continue }
                    $map[$node.GetAttribute('Id')] = [pscustomobject]@{ Type = $node.GetAttribute('Type'); Target = (& $resolve $dir $node.GetAttribute('Target')) }
                }
            }
            return $map }
        $wbPath = 'xl/workbook.xml'
        $root = & $relsOf ''
        foreach ($rel in $root.Values) { if ($rel.Type -like '*/officeDocument') { $wbPath = $rel.Target; break } }
        $wb = Read-FleetImportZipXml $entries $wbPath
        if ($null -eq $wb) { $problems.Add('it is not an .xlsx workbook (it has no workbook part); save it as .xlsx or .csv') }
        else {
            $wbRels = & $relsOf $wbPath
            $sheets = @($wb.SelectNodes("//*[local-name()='sheets']/*[local-name()='sheet']"))
            $sheetPath = $null; $hidden = [System.Collections.Generic.List[string]]::new()
            foreach ($sh in $sheets) {
                # the first sheet a user can see: a hidden one is passed over (and named)
                if ($sh.GetAttribute('state') -in 'hidden','veryHidden') { $hidden.Add($sh.GetAttribute('name')); continue }
                $id = $null
                foreach ($at in $sh.Attributes) { if ($at.LocalName -eq 'id' -and $at.NamespaceURI -like '*relationships*') { $id = $at.Value } }
                if ($id -and $wbRels.ContainsKey($id) -and $wbRels[$id].Type -like '*/worksheet') { $sheetPath = $wbRels[$id].Target; $sheetName = $sh.GetAttribute('name'); break }
            }
            $ws = $null
            if ($sheetPath) { $ws = Read-FleetImportZipXml $entries $sheetPath }
            $sheetCount = $sheets.Count
            if ($hidden.Count -and $sheetPath) { $warnings.Add("hidden sheet(s) before it passed over: " + (($hidden | ForEach-Object { "'$_'" }) -join ', ')) }
            if ($null -eq $ws) { $problems.Add('the workbook has no worksheet that could be read') }
            else {
                $sst = [System.Collections.Generic.List[string]]::new()
                $ssPath = $null
                foreach ($rel in $wbRels.Values) { if ($rel.Type -like '*/sharedStrings') { $ssPath = $rel.Target } }
                if (-not $ssPath -and $entries.ContainsKey('xl/sharedStrings.xml')) { $ssPath = 'xl/sharedStrings.xml' }
                if ($ssPath) {
                    $ss = Read-FleetImportZipXml $entries $ssPath
                    if ($null -ne $ss) { foreach ($si in $ss.DocumentElement.ChildNodes) { if ($si.LocalName -eq 'si') { $sst.Add((Get-FleetImportXlsxText $si)) } } }
                }
                $inv = [Globalization.CultureInfo]::InvariantCulture
                $byRow = [System.Collections.Generic.SortedDictionary[int, object]]::new()
                $rowNo = 0
                foreach ($rowNode in $ws.SelectNodes("//*[local-name()='sheetData']/*[local-name()='row']")) {
                    $rv = 0
                    if ([int]::TryParse($rowNode.GetAttribute('r'), [ref]$rv) -and $rv -gt 0) { $rowNo = $rv } else { $rowNo++ }
                    $cells = @{}
                    $col = 0
                    foreach ($c in $rowNode.ChildNodes) {
                        if ($c.LocalName -ne 'c') { continue }
                        $ref = $c.GetAttribute('r')
                        $mt = [regex]::Match($ref, '^([A-Za-z]{1,3})([0-9]+)$')
                        if ($mt.Success) { $col = 0; foreach ($lc in $mt.Groups[1].Value.ToUpperInvariant().ToCharArray()) { $col = $col * 26 + ([int]$lc - 64) } }
                        else { $col++ }
                        $type = $c.GetAttribute('t')
                        $vNode = $null; $isNode = $null
                        foreach ($kid in $c.ChildNodes) { if ($kid.LocalName -eq 'v') { $vNode = $kid } elseif ($kid.LocalName -eq 'is') { $isNode = $kid } }
                        $raw = $null; if ($null -ne $vNode) { $raw = $vNode.InnerText }
                        $text = ''
                        if ($type -eq 'inlineStr') { $text = Get-FleetImportXlsxText $isNode }
                        elseif ($null -eq $raw) { $text = '' }
                        elseif ($type -eq 's') {
                            $ix = -1
                            if ([int]::TryParse($raw, [ref]$ix) -and $ix -ge 0 -and $ix -lt $sst.Count) { $text = $sst[$ix] }
                            else { $problems.Add("cell $(Get-FleetImportColumnLetter $col)${rowNo} refers to a shared string the workbook does not hold") }
                        }
                        elseif ($type -eq 'b') { if ($raw -eq '1') { $text = 'TRUE' } elseif ($raw -eq '0') { $text = 'FALSE' } else { $text = $raw } }
                        elseif ($type -eq 'e') { $text = $raw; $errorCells.Add([pscustomobject]@{ Row = $rowNo; Column = $col; Text = $raw }) }
                        elseif ($type -eq 'str' -or $type -eq 'd') { $text = $raw -replace '_x([0-9A-Fa-f]{4})_', { [string][char][Convert]::ToInt32($_.Groups[1].Value, 16) } }
                        else {
                            $dv = 0.0
                            if ([double]::TryParse($raw, [Globalization.NumberStyles]::Float, $inv, [ref]$dv)) { $text = $dv.ToString('G15', $inv) } else { $text = $raw }
                        }
                        if ($text -ne '') { $cells[$col] = $text }
                    }
                    if ($cells.Count) { $byRow[$rowNo] = $cells }
                }
                # a cell merged down one column (a group name over several rows, say) fills each row
                $lastRow = 0; foreach ($k in $byRow.Keys) { $lastRow = $k }
                foreach ($mc in $ws.SelectNodes("//*[local-name()='mergeCells']/*[local-name()='mergeCell']")) {
                    $mm = [regex]::Match($mc.GetAttribute('ref'), '^([A-Za-z]{1,3})([0-9]+):([A-Za-z]{1,3})([0-9]+)$')
                    if (-not $mm.Success -or $mm.Groups[1].Value -ne $mm.Groups[3].Value) { continue }
                    $mcol = 0; foreach ($lc in $mm.Groups[1].Value.ToUpperInvariant().ToCharArray()) { $mcol = $mcol * 26 + ([int]$lc - 64) }
                    $r1 = [int]$mm.Groups[2].Value; $r2 = [math]::Min([int]$mm.Groups[4].Value, $lastRow)
                    if (-not $byRow.ContainsKey($r1) -or -not $byRow[$r1].ContainsKey($mcol)) { continue }
                    $mv = $byRow[$r1][$mcol]
                    for ($r = $r1 + 1; $r -le $r2; $r++) {
                        if (-not $byRow.ContainsKey($r)) { $byRow[$r] = @{} }
                        if (-not $byRow[$r].ContainsKey($mcol)) { $byRow[$r][$mcol] = $mv }
                    }
                }
                foreach ($rn in @($byRow.Keys)) {
                    $cells = $byRow[$rn]; $max = 0
                    foreach ($k in $cells.Keys) { if ($k -gt $max) { $max = $k } }
                    $arr = [string[]]::new($max)
                    for ($i = 0; $i -lt $max; $i++) { $arr[$i] = '' }
                    foreach ($k in $cells.Keys) { $arr[$k - 1] = [string]$cells[$k] }
                    $records.Add([pscustomobject]@{ RowNumber = [int]$rn; Cells = $arr })
                }
            }
        }
    } finally { if ($zip) { $zip.Dispose() }; $ms.Dispose() }
    return [pscustomobject]@{ Records = $records.ToArray(); ErrorCells = $errorCells.ToArray(); Problems = $problems.ToArray(); Warnings = $warnings.ToArray(); Sheet = $sheetName; SheetCount = $sheetCount } }

function ConvertFrom-FleetImportRecords { param($Records, $ErrorCells, $Problems)
    # Header (the first row that holds anything) and data rows -> canonical columns and, per row,
    # the trimmed value of each column that counts. Adds to the $Problems list it is given.
    $header = $null
    foreach ($rec in @($Records)) { if (@($rec.Cells | Where-Object { ([string]$_).Trim() }).Count) { $header = $rec; break } }
    if ($null -eq $header) {
        $Problems.Add('the sheet is empty: no header row was found')
        return [pscustomobject]@{ Columns = @(); Rows = @() } }
    $data = @($Records | Where-Object { $_.RowNumber -gt $header.RowNumber })
    $width = 0
    for ($i = $header.Cells.Count - 1; $i -ge 0; $i--) { if (([string]$header.Cells[$i]).Trim()) { $width = $i + 1; break } }
    foreach ($rec in $data) { for ($i = $rec.Cells.Count - 1; $i -ge $width; $i--) { if (([string]$rec.Cells[$i]).Trim()) { $width = $i + 1; break } } }
    $map = [object[]]::new($width)
    $where = @{}
    $unknown = 0
    for ($i = 0; $i -lt $width; $i++) {
        $letter = Get-FleetImportColumnLetter ($i + 1)
        $text = ''; if ($i -lt $header.Cells.Count) { $text = ([string]$header.Cells[$i]).Replace([string][char]0xFEFF, '').Trim() }
        $key = Get-FleetImportHeaderKey $text
        if ($key.Kind -eq 'Column') {
            if ($where.ContainsKey($key.Name)) { $Problems.Add("columns $($where[$key.Name]) and $letter are both $($key.Name): keep one of them") }
            else { $where[$key.Name] = $letter; $map[$i] = $key.Name }
        }
        elseif ($key.Kind -eq 'Password') {
            $Problems.Add("column $letter '$text': columns that hold passwords are refused; passwords are asked at run time. Delete the column and save the file again (its cells are not shown or kept)")
        }
        elseif ($key.Kind -eq 'Empty') {
            $hit = 0
            foreach ($rec in $data) { if ($i -lt $rec.Cells.Count -and ([string]$rec.Cells[$i]).Trim()) { $hit = $rec.RowNumber; break } }
            if ($hit) { $Problems.Add("column $letter has no header but holds values (first in row $hit): give it a header, or a header that starts with # to have it ignored") }
        }
        elseif ($key.Kind -eq 'Unknown') {
            $unknown++
            $hint = ''; if ($key.Hint) { $hint = " (did you mean $($key.Hint)?)" }
            $Problems.Add("column $letter '$text' is not a known column$hint; a header that starts with # is ignored")
        }
    }
    if ($unknown) {
        $list = @($script:FleetColumns | Where-Object { $_ -ne 'Notes' }) -join ', '
        $Problems.Add("known columns: $list (Group may also be headed Name or Tenant, Host Connector or Server); Notes and headers that start with # are ignored; case, spaces, dots, dashes and underscores in a header do not matter")
    }
    foreach ($req in 'Group','Host') {
        if (-not $where.ContainsKey($req)) {
            $alias = 'Connector or Server'; if ($req -eq 'Group') { $alias = 'Name or Tenant' }
            $Problems.Add("the header (row $($header.RowNumber)) has no $req column (it may also be headed $alias)")
        }
    }
    foreach ($ec in @($ErrorCells)) {
        if ($null -eq $ec -or $ec.Row -le $header.RowNumber -or $ec.Column -gt $width -or -not $map[$ec.Column - 1]) { continue }
        $Problems.Add("row $($ec.Row) $($map[$ec.Column - 1]): the cell holds the Excel error $($ec.Text); type the value in")
    }
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($rec in $data) {
        $vals = [ordered]@{}; $any = $false
        for ($i = 0; $i -lt $width; $i++) {
            if (-not $map[$i]) { continue }
            $t = ''; if ($i -lt $rec.Cells.Count) { $t = ([string]$rec.Cells[$i]).Trim() }
            # ="26.10": the formula-text trick that stops Excel turning a value into a number
            $fm = [regex]::Match($t, '^="(.*)"$', [System.Text.RegularExpressions.RegexOptions]::Singleline)
            if ($fm.Success) { $t = $fm.Groups[1].Value.Replace('""', '"').Trim() }
            $vals[$map[$i]] = $t
            if ($t) { $any = $true }
        }
        if ($any) { $rows.Add([pscustomobject]@{ RowNumber = [int]$rec.RowNumber; Values = $vals }) }
    }
    return [pscustomobject]@{ Columns = $map; Rows = $rows.ToArray() } }

function Read-FleetTable { param([string]$Path)
    # Reads a sheet of connectors: .csv, .txt or .tsv (delimiter and encoding detected) or .xlsx
    # (first worksheet). Returns Format ('csv' or 'xlsx'), Delimiter and Encoding (text files only),
    # Columns (canonical name per sheet column, $null where the column is ignored), Rows (RowNumber
    # = the spreadsheet row; Values = canonical column -> trimmed text; blank rows left out),
    # Problems and Warnings. Never throws for a bad file; never keeps a password column's cells.
    $problems = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()
    $fmt = $null; $delim = $null; $enc = $null; $cols = @(); $rows = @(); $sheet = $null; $sheets = 0
    $leaf = ''; if ($Path) { $leaf = Split-Path -Leaf $Path }
    try {
        $full = $null
        if ($Path) { try { $full = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).ProviderPath } catch { $full = $null } }
        if (-not $full -or -not (Test-Path -LiteralPath $full -PathType Leaf)) { $problems.Add("'$Path' was not found") }
        else {
            $ext = [IO.Path]::GetExtension($full).ToLowerInvariant()
            if ($ext -eq '.xls') { $problems.Add("${leaf}: an old-format .xls workbook cannot be read; save it as .xlsx or .csv") }
            elseif ($ext -notin '.csv','.txt','.tsv','.xlsx') { $problems.Add("${leaf}: only .csv, .txt, .tsv and .xlsx files can be read; save it as .xlsx or .csv") }
            else {
                $bytes = Read-FleetImportBytes $full
                if ($bytes.Length -eq 0) { $problems.Add("${leaf} is empty") }
                elseif ($ext -eq '.xlsx') {
                    $fmt = 'xlsx'
                    $x = Read-FleetImportXlsx $bytes
                    $sheet = $x.Sheet; $sheets = $x.SheetCount
                    foreach ($p in $x.Problems) { $problems.Add($p) }
                    foreach ($w in $x.Warnings) { $warnings.Add($w) }
                    if ($x.Records.Count -or -not $x.Problems.Count) {
                        $t = ConvertFrom-FleetImportRecords -Records $x.Records -ErrorCells $x.ErrorCells -Problems $problems
                        $cols = $t.Columns; $rows = $t.Rows
                        # the rows may be on another sheet: say which one is read
                        if (-not @($rows).Count -and $x.SheetCount -gt 1) {
                            $problems.Add("only the first sheet of the workbook, '$($x.Sheet)', is read, and it holds no connector rows; the workbook has $($x.SheetCount) sheets: put the rows on the first one, or move their sheet to the front")
                        }
                    }
                }
                else {
                    $zipSig = $bytes.Length -ge 4 -and $bytes[0] -eq 0x50 -and $bytes[1] -eq 0x4B -and $bytes[2] -eq 3 -and $bytes[3] -eq 4
                    $oleSig = $bytes.Length -ge 4 -and $bytes[0] -eq 0xD0 -and $bytes[1] -eq 0xCF -and $bytes[2] -eq 0x11 -and $bytes[3] -eq 0xE0
                    if ($zipSig -or $oleSig) { $problems.Add("${leaf} is an Excel workbook, not text: give it the .xlsx extension, or save it as .csv") }
                    else {
                        $fmt = 'csv'
                        $dec = ConvertFrom-FleetImportBytes $bytes
                        $enc = $dec.Encoding; $text = [string]$dec.Text
                        if ($text.Length -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
                        # 'sep=;' on the first line: Excel's way of naming the delimiter (it hides that line)
                        $sep = [regex]::Match($text, '^sep=([^\r\n])[ \t]*(\r\n|\n|\r|$)')
                        if ($sep.Success) { $delim = $sep.Groups[1].Value; $text = $text.Substring($sep.Length) }
                        else { $delim = Get-FleetImportDelimiter $text }
                        $split = Split-FleetImportDelimited -Text $text -Delimiter ([char]$delim)
                        foreach ($p in $split.Problems) { $problems.Add($p) }
                        # Excel writes an error cell into a text file as its text (#N/A, #REF! ...)
                        $errCells = [System.Collections.Generic.List[object]]::new()
                        foreach ($rec in @($split.Records)) {
                            for ($ci = 0; $ci -lt @($rec.Cells).Count; $ci++) {
                                $ct = ([string]$rec.Cells[$ci]).Trim()
                                if ($ct -match '^#(N/A|REF!|VALUE!|DIV/0!|NAME\?|NUM!|NULL!|SPILL!|CALC!|GETTING_DATA|FIELD!|BLOCKED!|CONNECT!|BUSY!|UNKNOWN!)$') { $errCells.Add([pscustomobject]@{ Row = [int]$rec.RowNumber; Column = $ci + 1; Text = $ct }) }
                            }
                        }
                        $t = ConvertFrom-FleetImportRecords -Records $split.Records -ErrorCells $errCells.ToArray() -Problems $problems
                        $cols = $t.Columns; $rows = $t.Rows
                    }
                }
            }
        }
    } catch { $problems.Add("${leaf} could not be read: $($_.Exception.Message)") }
    return [pscustomobject]@{ Format = $fmt; Delimiter = $delim; Encoding = $enc; Columns = $cols; Rows = $rows; Sheet = $sheet; SheetCount = $sheets
        Problems = [string[]]$problems.ToArray(); Warnings = [string[]]$warnings.ToArray() } }

function ConvertFrom-FleetImportServices { param([string]$Text)
    # Service names from a Services cell, in canonical order without duplicates, and the words that
    # are not a service. Items split on , ; | or line breaks, and within an item on spaces; each name
    # with or without 'Service' or an 'Access' prefix, spaces, case, dots, dashes and underscores
    # ignored ('Directory Sync', 'directorysync', 'DirectorySyncService' are one service).
    $canon = @('DirectorySyncService','UserAuthService','KerberosAuthService','VirtualAppService')
    $map = @{}
    foreach ($c in $canon) { $b = ($c -replace 'Service$', '').ToLowerInvariant(); $map[$b] = $c; $map[$b + 'service'] = $c; $map['access' + $b + 'service'] = $c }
    $found = [System.Collections.Generic.HashSet[string]]::new()
    $unknown = [System.Collections.Generic.List[string]]::new()
    foreach ($piece in ([string]$Text -split '[,;|\r\n]+')) {
        $words = @($piece -split '\s+' | Where-Object { $_ })
        $run = [System.Collections.Generic.List[string]]::new()
        $i = 0
        while ($i -lt $words.Count) {
            $hit = $null; $used = 0
            for ($len = [math]::Min(4, $words.Count - $i); $len -ge 1; $len--) {
                $k = (($words[$i..($i + $len - 1)] -join '') -replace '[_.\-]', '').ToLowerInvariant()
                if ($map.ContainsKey($k)) { $hit = $map[$k]; $used = $len; break }
            }
            if ($hit) {
                if ($run.Count) { $unknown.Add($run -join ' '); $run.Clear() }
                [void]$found.Add($hit); $i += $used
            } else { $run.Add($words[$i]); $i++ }
        }
        if ($run.Count) { $unknown.Add($run -join ' ') }
    }
    return [pscustomobject]@{ Services = [string[]]@($canon | Where-Object { $found.Contains($_) }); Unknown = [string[]]$unknown.ToArray() } }

function ConvertFrom-FleetImportBool { param([string]$Text)
    # $true / $false from TRUE/FALSE, yes/no, y/n, 1/0 or $true/$false (any case); $null otherwise.
    $t = ([string]$Text).Trim()
    if ($t -match '^(true|yes|y|1|\$true)$') { return $true }
    if ($t -match '^(false|no|n|0|\$false)$') { return $false }
    return $null }

function ConvertFrom-FleetImportPath { param([string]$Text)
    # A path below the staging folder: / becomes \, a leading .\ goes. Value, or Problem (the words
    # that follow the quoted cell value in a message) when it is not relative.
    $p = ([string]$Text).Trim().Replace('/', '\')
    if ($p -match '^[A-Za-z]:' -or $p.StartsWith('\')) {
        return [pscustomobject]@{ Value = $null; Problem = 'is not relative to the staging folder; give the path below it, such as Installers\<file> (no drive letter, server or leading \)' } }
    while ($p.StartsWith('.\')) { $p = $p.Substring(2) }
    $p = ($p -replace '\\{2,}', '\').TrimEnd('\')
    if (-not $p) { return [pscustomobject]@{ Value = $null; Problem = 'names no file or folder' } }
    if ($p -match '["*?<>|]') { return [pscustomobject]@{ Value = $null; Problem = 'holds a character a Windows path cannot hold' } }
    return [pscustomobject]@{ Value = $p; Problem = $null } }

function Get-FleetImportVersionHint { param([string]$Prefix)
    # The hint for a version Excel may have turned into a number (26.10 shown as 26.1).
    if ($Prefix -match '^[0-9]+\.[0-9]$') { return "Excel may have turned ${Prefix}0 into ${Prefix}: format the column as Text and type it again" }
    return 'if Excel changed the number, format the column as Text and type it again' }

function Get-FleetImportCompareKey { param([string]$Column, [string]$Value)
    # What a group setting means, so that two rows that say the same thing in different words
    # ('yes' and 'TRUE', two spellings of one service list, / and \) do not count as a conflict.
    $v = ([string]$Value).Trim()
    if ($Column -eq 'Services') { $s = ConvertFrom-FleetImportServices $v; if (-not $s.Unknown.Count) { return ($s.Services -join ',') } }
    elseif ($Column -in 'ForceReinstall','EnableFips') { $b = ConvertFrom-FleetImportBool $v; if ($null -ne $b) { return [string]$b } }
    elseif ($Column -in 'Installer','ConfigFile','Pfx','TrustStore') { $p = ConvertFrom-FleetImportPath $v; if (-not $p.Problem) { return $p.Value.ToLowerInvariant() } }
    elseif ($Column -like '*Port' -and $v -match '^[0-9]+$') { return ('#' + $v.TrimStart('0')) }
    return $v.ToLowerInvariant() }

function ConvertFrom-FleetRows { param($Table, [string]$StagingRoot)
    # The fleet entries a sheet read by Read-FleetTable describes, checked by every import rule.
    # Tenants: one [ordered] entry per Group, in order of first appearance, keys in fleet file order,
    # only keys with values; Connectors in row order. Problems and Warnings are this function's own:
    # the caller adds the table's (Read-FleetTable's) as well. Problems stop an import; warnings do
    # not. With -StagingRoot, files missing under it are warnings (they may be added before a run).
    $problems = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()
    $tenants = [System.Collections.Generic.List[object]]::new()
    $tableBad = [bool]@($Table.Problems | Where-Object { $_ }).Count
    $have = @($Table.Columns | Where-Object { $_ })
    if ($have -notcontains 'Group' -or $have -notcontains 'Host') {
        if (-not $tableBad) { $problems.Add('the sheet needs a Group column and a Host column') }
        return [pscustomobject]@{ Tenants = $tenants; Problems = [string[]]$problems.ToArray(); Warnings = [string[]]$warnings.ToArray() } }
    $rowsIn = @($Table.Rows | Where-Object { $_ })
    if (-not $rowsIn.Count) {
        if (-not $tableBad) { $problems.Add('the sheet holds no connector rows, only a header') }
        return [pscustomobject]@{ Tenants = $tenants; Problems = [string[]]$problems.ToArray(); Warnings = [string[]]$warnings.ToArray() } }
    # Group and Host are matched case-sensitively (-cnotmatch, since 1.6.0), so only the ASCII
    # letters listed pass. Matched without regard to case, as before, a few other letters pass too,
    # matching an ASCII letter when case is ignored (the Kelvin sign matches k): a Group written with
    # the Kelvin sign was a group of its own here, where groups are joined by the ordinal comparison,
    # but the same Name to -Tenant and to the fleet-name check (Get-FleetNameProblems), which compare
    # as PowerShell does. For ASCII names the two comparisons agree.
    $nameRx = '^[A-Za-z0-9][A-Za-z0-9._-]*$'
    $groupCols = @($script:FleetColumns | Where-Object { $_ -notin 'Group','Host','SshUser','Notes' })
    $groups = [System.Collections.Generic.List[object]]::new()
    $byName = [System.Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    $seen = [System.Collections.Generic.Dictionary[string,int]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $rowsIn) {
        $rn = [int]$r.RowNumber; $v = $r.Values
        $cell = @{}
        foreach ($k in @($v.Keys)) { $cell[[string]$k] = ([string]$v[$k]).Trim() }
        $broken = $false
        foreach ($k in @($cell.Keys)) { if ($k -ne 'Services' -and $cell[$k] -match '[\r\n]') { $problems.Add("row $rn ${k}: the cell holds a line break; put the value on one line"); $broken = $true } }
        $hn = [string]$cell['Host']; $gn = [string]$cell['Group']
        if (-not $hn) { $problems.Add("row ${rn}: the row has values but no Host"); continue }
        if (-not $broken -and $hn -cnotmatch $nameRx) { $problems.Add("row $rn Host: '$hn' is not a DNS name or IPv4 address") }
        if ($seen.ContainsKey($hn)) { $problems.Add("row $rn Host: $hn is also in row $($seen[$hn]); list each connector once"); continue }
        $seen[$hn] = $rn
        if (-not $gn) { $problems.Add("row $rn Group: empty; give the group (the fleet entry Name) this connector belongs to"); continue }
        if ($gn -cnotmatch $nameRx) { $problems.Add("row $rn Group: '$gn' may hold only letters, digits, dots, dashes and underscores, and must start with a letter or digit") }
        if ($byName.ContainsKey($gn)) {
            $g = $byName[$gn]
            if ($g.Name -cne $gn) { $warnings.Add("row $rn Group: '$gn' is taken as '$($g.Name)' (row $($g.Rows[0])); group names are not case-sensitive") }
        } else {
            $g = [pscustomobject]@{ Name = $gn; Rows = [System.Collections.Generic.List[int]]::new(); Settings = @{}; Connectors = [System.Collections.Generic.List[object]]::new() }
            $byName[$gn] = $g; $groups.Add($g)
        }
        $g.Rows.Add($rn)
        $conn = [ordered]@{ Host = $hn }
        $su = [string]$cell['SshUser']
        if ($su) {
            if ($su -notmatch '^[A-Za-z0-9_][^\s"'':/]*$') { $problems.Add("row $rn SshUser: '$su' is not an account name (no spaces, quotes, colons or slashes)") }
            $conn['SshUser'] = $su
        }
        $g.Connectors.Add($conn)
        foreach ($col in $groupCols) {
            $val = [string]$cell[$col]
            if (-not $val) { continue }
            if (-not $g.Settings.ContainsKey($col)) { $g.Settings[$col] = [pscustomobject]@{ Value = $val; Row = $rn }; continue }
            $first = $g.Settings[$col]
            if ((Get-FleetImportCompareKey $col $first.Value) -cne (Get-FleetImportCompareKey $col $val)) {
                $problems.Add("group $($g.Name) ${col}: row $($first.Row) says '$($first.Value)' but row $rn says '$val'. A group setting is given once (later rows may leave it blank); for different settings put the connectors in groups of their own")
            }
        }
    }
    $order = @('Installer','InstallerVersion','ExpectVersionPrefix','ConfigFile','TrustStore','Pfx','Services','ServiceAccount',
        'Syslog','ForceReinstall','InstallDir','EnableFips','DirectorySyncPort','UserAuthPort','KerberosAuthPort','VirtualAppPort',
        'ProxyHost','ProxyPort','ProxyUser','NonProxyHosts')
    foreach ($g in $groups) {
        $n = $g.Name; $st = $g.Settings
        $rowsText = "row $($g.Rows[0])"; if ($g.Rows.Count -gt 1) { $rowsText = 'rows ' + ($g.Rows -join ', ') }
        $out = @{}
        foreach ($req in 'Installer','ConfigFile','Services') { if (-not $st.ContainsKey($req)) { $problems.Add("group $n ($rowsText): $req is required and is empty in every row of the group") } }
        # Services first: the rules for ServiceAccount and Pfx depend on them
        $svc = @(); $svcOk = $false
        if ($st.ContainsKey('Services')) {
            $sx = $st['Services']; $ps = ConvertFrom-FleetImportServices $sx.Value
            if ($ps.Unknown.Count) {
                $problems.Add("row $($sx.Row) Services: " + (($ps.Unknown | ForEach-Object { "'$_'" }) -join ', ') + ' is not a service; use DirectorySyncService, UserAuthService, KerberosAuthService or VirtualAppService (the word Service and spaces may be left out)')
            } elseif (-not $ps.Services.Count) { $problems.Add("row $($sx.Row) Services: no service is named") }
            else { $svcOk = $true }
            $svc = @($ps.Services)
            if ($svcOk) { $out['Services'] = $svc -join ',' }
        }
        $kerb = $svc -contains 'KerberosAuthService'; $vapp = $svc -contains 'VirtualAppService'
        foreach ($col in 'Installer','ConfigFile','TrustStore','Pfx') {
            if (-not $st.ContainsKey($col)) { continue }
            $sx = $st[$col]; $pp = ConvertFrom-FleetImportPath $sx.Value
            if ($pp.Problem) { $problems.Add("row $($sx.Row) ${col}: '$($sx.Value)' $($pp.Problem)") } else { $out[$col] = $pp.Value }
        }
        $ver = $null; $pre = $null; $sv = $null; $sp = $null
        if ($st.ContainsKey('InstallerVersion')) {
            $sv = $st['InstallerVersion']
            if ($sv.Value -match '^[0-9]+(\.[0-9]+){1,3}$') { $ver = $sv.Value; $out['InstallerVersion'] = $ver }
            else { $problems.Add("row $($sv.Row) InstallerVersion: '$($sv.Value)' is not a version such as 26.10.0.0") }
        }
        if ($st.ContainsKey('ExpectVersionPrefix')) {
            $sp = $st['ExpectVersionPrefix']
            if ($sp.Value -match '^[0-9]+(\.[0-9]+){0,3}$') { $pre = $sp.Value; $out['ExpectVersionPrefix'] = $pre }
            else { $problems.Add("row $($sp.Row) ExpectVersionPrefix: '$($sp.Value)' is not the start of a version, such as 26.10. " + (Get-FleetImportVersionHint $sp.Value)) }
        }
        if ($ver -and $pre) {
            if (-not ($ver -ceq $pre -or $ver.StartsWith($pre + '.'))) {
                $problems.Add("group $n ExpectVersionPrefix: '$pre' (row $($sp.Row)) does not match InstallerVersion '$ver' (row $($sv.Row)), so the health check would fail on every connector. " + (Get-FleetImportVersionHint $pre))
            }
        } elseif ($pre -and $pre -match '^[0-9]+\.[0-9]$') {
            $warnings.Add("group $n ExpectVersionPrefix: '$pre' (row $($sp.Row)): " + (Get-FleetImportVersionHint $pre))
        }
        if ($ver -and $ver -match '^[0-9]+\.[0-9]$') { $warnings.Add("group $n InstallerVersion: '$ver' (row $($sv.Row)): " + (Get-FleetImportVersionHint $ver)) }
        if ($st.ContainsKey('ServiceAccount')) {
            $sx = $st['ServiceAccount']
            if ($sx.Value -notmatch '^[^\\\s"]+\\[^\\"]+$') { $problems.Add("row $($sx.Row) ServiceAccount: '$($sx.Value)' is not DOMAIN\name, such as EXAMPLE\svc-access") }
            else { $out['ServiceAccount'] = $sx.Value }
            if ($svcOk -and -not $kerb -and -not $vapp) { $warnings.Add("group $n ServiceAccount: not used, because Services has neither KerberosAuthService nor VirtualAppService") }
        } elseif ($kerb -or $vapp) {
            $why = @(); if ($kerb) { $why += 'KerberosAuthService' }; if ($vapp) { $why += 'VirtualAppService' }
            $problems.Add("group $n ($rowsText): ServiceAccount is required with $($why -join ' and '); give it as DOMAIN\name")
        }
        if ($st.ContainsKey('Pfx') -and $svcOk -and -not $kerb) { $warnings.Add("group $n Pfx: not used, because Services has no KerberosAuthService") }
        if ($kerb -and -not $st.ContainsKey('Pfx')) { $warnings.Add("group $n installs KerberosAuthService without a Pfx; the installer will make a self-signed certificate") }
        foreach ($col in 'ForceReinstall','EnableFips') {
            if (-not $st.ContainsKey($col)) { continue }
            $sx = $st[$col]; $b = ConvertFrom-FleetImportBool $sx.Value
            if ($null -eq $b) { $problems.Add("row $($sx.Row) ${col}: '$($sx.Value)' is not TRUE or FALSE (yes/no, y/n and 1/0 are understood too)") } else { $out[$col] = $b }
        }
        foreach ($col in 'DirectorySyncPort','UserAuthPort','KerberosAuthPort','VirtualAppPort','ProxyPort') {
            if (-not $st.ContainsKey($col)) { continue }
            $sx = $st[$col]
            if ($sx.Value -notmatch '^[0-9]+$') { $problems.Add("row $($sx.Row) ${col}: '$($sx.Value)' is not a whole number (a port from 1 to 65535)"); continue }
            $num = 0
            if ([int]::TryParse($sx.Value, [ref]$num)) { $out[$col] = $num } else { $out[$col] = $sx.Value }   # too big: the range check below names it
        }
        foreach ($col in 'Syslog','InstallDir','ProxyHost','ProxyUser','NonProxyHosts') { if ($st.ContainsKey($col)) { $out[$col] = $st[$col].Value } }
        $e = [ordered]@{ Name = $n }
        foreach ($k in $order) { if ($out.ContainsKey($k)) { $e[$k] = $out[$k] } }
        $e['Connectors'] = $g.Connectors.ToArray()
        $known = @($script:TenantKeys)
        foreach ($k in @($e.Keys)) { if ($known -notcontains $k) { $problems.Add("group ${n}: '$k' is not a fleet setting this script knows (the import columns and the fleet settings do not match)") } }
        foreach ($p in @(Get-TenantOptionProblems $e | ForEach-Object { $_ })) { if ($p) { $problems.Add([string]$p) } }
        if ($StagingRoot) {
            foreach ($gap in @(Get-StagingGaps -Root $StagingRoot -T $e | ForEach-Object { $_ })) { if ($gap) { $warnings.Add("not in the staging folder yet (add it before a run): $gap") } }
        }
        $tenants.Add($e)
    }
    return [pscustomobject]@{ Tenants = $tenants; Problems = [string[]]$problems.ToArray(); Warnings = [string[]]$warnings.ToArray() } }

function Get-FleetImportDefaults {
    # Top-level settings of a fleet file made where none existed before.
    return [ordered]@{ CentralLogRoot = 'FleetDeploy\FleetLogs'; InstallScript = 'Silent Install\Install-AccessConnector.ps1' } }

function Get-FleetImportTopKeys {
    # The top-level settings an import carries from the existing fleet file into the new one.
    return @('StagingRoot','StagingFolders','CentralLogRoot','InstallScript','JavaPatchDir','StepInstallers') }

function ConvertTo-FleetImportKey { param([string]$Name)
    # A hashtable key as data-file text: bare when it is a plain name, else quoted.
    if ($Name -match '^[A-Za-z_][A-Za-z0-9_]*$') { return $Name }
    return ConvertTo-FleetImportLiteral $Name }

function ConvertTo-FleetImportLiteral { param($Value, [string]$Indent = '')
    # A value as PowerShell data-file text: strings in single quotes with every quote character
    # doubled (including the typographic ones PowerShell also treats as quotes, which Excel's
    # autocorrect types), $true/$false, bare numbers, @( ) and @{ } over several lines.
    $inv = [Globalization.CultureInfo]::InvariantCulture
    if ($null -eq $Value) { return '$null' }
    if ($Value -is [bool]) { if ($Value) { return '$true' }; return '$false' }
    if ($Value -is [string] -or $Value -is [char]) { return "'" + ([string]$Value -replace "['\u2018\u2019\u201A\u201B]", '$0$0') + "'" }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [int16] -or $Value -is [byte] -or $Value -is [sbyte] -or
        $Value -is [uint16] -or $Value -is [uint32] -or $Value -is [uint64] -or $Value -is [double] -or $Value -is [single] -or $Value -is [decimal]) {
        return $Value.ToString($inv) }
    if ($Value -is [System.Collections.IDictionary]) {
        $lines = [System.Collections.Generic.List[string]]::new(); $lines.Add('@{')
        foreach ($k in @($Value.Keys)) { $lines.Add("$Indent    " + (ConvertTo-FleetImportKey ([string]$k)) + ' = ' + (ConvertTo-FleetImportLiteral $Value[$k] "$Indent    ")) }
        $lines.Add("$Indent}")
        return ($lines -join "`r`n") }
    if ($Value -is [System.Collections.IEnumerable]) {
        $lines = [System.Collections.Generic.List[string]]::new(); $lines.Add('@(')
        foreach ($item in $Value) { $lines.Add("$Indent    " + (ConvertTo-FleetImportLiteral $item "$Indent    ")) }
        $lines.Add("$Indent)")
        return ($lines -join "`r`n") }
    return "'" + ([string]$Value -replace "['\u2018\u2019\u201A\u201B]", '$0$0') + "'" }

function ConvertTo-FleetFileText { param($Tenants, $TopLevel, [string]$Source, [string]$Generator, [string]$Stamp)
    # The fleet file text for these entries, laid out as fleet.example.psd1, CRLF line ends.
    # $TopLevel: the existing file's settings (of its keys, only those Get-FleetImportTopKeys names
    # are carried over), or $null for a new file (CentralLogRoot and InstallScript defaults).
    # StagingRoot, StagingFolders, JavaPatchDir and StepInstallers are written as commented-out
    # examples when not set. Only entry keys with values are written.
    $clean = { param($s) (([string]$s) -replace '[\x00-\x1F\x7F]', ' ').Trim() }
    $top = $TopLevel; if ($null -eq $top) { $top = Get-FleetImportDefaults }
    $carry = Get-FleetImportTopKeys
    $topKeys = @($top.Keys | ForEach-Object { [string]$_ } | Where-Object { $carry -contains $_ })
    $o = [System.Collections.Generic.List[string]]::new()
    $o.Add('@{')
    $o.Add('    # Fleet definition for Invoke-AccessConnectorUpgrade.ps1.')
    $o.Add("    # Generated by $(& $clean $Generator) from $(& $clean $Source) on $(& $clean $Stamp).")
    $o.Add('    # To change it, edit the spreadsheet and import it again (-ImportFleet), or edit this file.')
    $o.Add('    # NO PASSWORDS BELONG IN THIS FILE. They are asked for at run time.')
    $o.Add('    #')
    $o.Add('    # Which file is used (first match wins):')
    $o.Add('    #   -FleetConfig <path>, -Fleet <name> (fleet.<name>.psd1),')
    $o.Add('    #   fleet.<this computer name>.psd1, fleet.<this computer domain>.psd1, fleet.psd1')
    $o.Add('')
    $o.Add('    # StagingRoot: the folder that holds Installers, Configs, ChildCerts, TrustedCerts')
    $o.Add("    # and 'Silent Install'. Leave it out to use the parent of this FleetDeploy folder,")
    $o.Add('    # so the same file works from macOS (/Volumes/...) and Windows (\\server\share\...).')
    $o.Add('    # All paths below are relative to the staging root.')
    if ($topKeys -contains 'StagingRoot') { $o.Add('    StagingRoot = ' + (ConvertTo-FleetImportLiteral $top['StagingRoot'] '    ')) }
    else { $o.Add("    # StagingRoot = '\\fileserver.example.local\Deploy\AccessConnector'") }
    $o.Add('')
    $o.Add('    # StagingFolders (optional): where other copies of the staging folder live. When a')
    $o.Add("    # tenant's files are not in the copy the tool is run from, the error names the copy")
    $o.Add('    # that has them. A path without a drive or server is tried below every mounted')
    $o.Add('    # volume (macOS) or drive (Windows).')
    if ($topKeys -contains 'StagingFolders') { $o.Add('    StagingFolders = ' + (ConvertTo-FleetImportLiteral $top['StagingFolders'] '    ')) }
    else {
        $o.Add('    # StagingFolders = @(')
        $o.Add("    #     'Deploy/AccessConnector'")
        $o.Add("    #     '\\fileserver.example.local\Deploy\AccessConnector'")
        $o.Add('    # )')
    }
    if ($topKeys -contains 'CentralLogRoot' -or $topKeys -contains 'InstallScript') { $o.Add('') }
    if ($topKeys -contains 'CentralLogRoot') { $o.Add(('    CentralLogRoot = {0,-40} # summary CSV + logs copied back' -f (ConvertTo-FleetImportLiteral $top['CentralLogRoot'] '    '))) }
    if ($topKeys -contains 'InstallScript') { $o.Add('    InstallScript  = ' + (ConvertTo-FleetImportLiteral $top['InstallScript'] '    ')) }
    $o.Add('')
    $o.Add('    # JavaPatchDir (optional): folder holding the vendor Java4shellPatch.bat (HW-283446,')
    $o.Add('    # for connector 26.05 and 26.10). Leave it out for versions that do not need it.')
    if ($topKeys -contains 'JavaPatchDir') { $o.Add('    JavaPatchDir   = ' + (ConvertTo-FleetImportLiteral $top['JavaPatchDir'] '    ')) }
    else { $o.Add("    # JavaPatchDir   = 'Installers\Java4shellPatch'") }
    $o.Add('')
    $o.Add('    # StepInstallers (optional): installers of in-between versions, for connectors whose')
    $o.Add("    # version has no listed direct upgrade to their group's installer (the supported paths")
    $o.Add('    # are in upgrade-paths.psd1 beside the scripts). Each run takes one step per connector')
    $o.Add('    # and ends with RUN AGAIN; run the same command again. Paths are relative to the staging')
    $o.Add('    # root; a file whose name carries no version is given as a table. Not used with')
    $o.Add('    # -Mode Stage, and no step is taken with -Parallel.')
    if ($topKeys -contains 'StepInstallers') { $o.Add('    StepInstallers = ' + (ConvertTo-FleetImportLiteral $top['StepInstallers'] '    ')) }
    else {
        $o.Add('    # StepInstallers = @(')
        $o.Add("    #     'Installers\<installer of an in-between version>.exe'")
        $o.Add("    #     @{ Installer = 'Installers\<installer>.exe'; InstallerVersion = '<its version>' }")
        $o.Add('    # )')
    }
    $o.Add('')
    $o.Add('    # Each entry below is a CONNECTOR GROUP: connectors that get the same installer,')
    $o.Add('    # configuration file, services and certificate. Usually that is every connector of')
    $o.Add('    # a tenant. To give one connector, or a few, different services, put them in an')
    $o.Add('    # entry of their own with the same ConfigFile and a different Name and Services.')
    $o.Add('    # List each connector in one entry only.')
    $o.Add('    #')
    $o.Add('    # Entries run top to bottom; connectors inside an entry run one at a time, in the')
    $o.Add('    # order listed, so an entry with two or more connectors keeps one online.')
    $o.Add('    Tenants = @(')
    $order = @('Name','Installer','InstallerVersion','ExpectVersionPrefix','ConfigFile','TrustStore','Pfx','Services','ServiceAccount',
        'Syslog','ForceReinstall','InstallDir','EnableFips','DirectorySyncPort','UserAuthPort','KerberosAuthPort','VirtualAppPort',
        'ProxyHost','ProxyPort','ProxyUser','NonProxyHosts')
    $firstEntry = $true
    foreach ($t in @($Tenants)) {
        if ($null -eq $t) { continue }
        if (-not $firstEntry) { $o.Add('') }
        $firstEntry = $false
        $tk = @($t.Keys | ForEach-Object { [string]$_ })
        $o.Add('        @{')
        $keys = @($order | Where-Object { $tk -contains $_ }) + @($tk | Where-Object { $_ -notin $order -and $_ -ne 'Connectors' })
        foreach ($k in $keys) {
            if ($null -eq $t[$k] -or ($t[$k] -is [string] -and $t[$k] -eq '')) { continue }
            $o.Add(('            {0,-19} = {1}' -f (ConvertTo-FleetImportKey $k), (ConvertTo-FleetImportLiteral $t[$k] '            ')))
        }
        $o.Add('            Connectors = @(')
        foreach ($c in @($t['Connectors'])) {
            if ($null -eq $c) { continue }
            $ck = @($c.Keys | ForEach-Object { [string]$_ })
            $parts = @()
            foreach ($k in (@(@('Host','SshUser') | Where-Object { $ck -contains $_ }) + @($ck | Where-Object { $_ -notin 'Host','SshUser' }))) {
                if ($null -eq $c[$k] -or ($c[$k] -is [string] -and $c[$k] -eq '')) { continue }
                $parts += (ConvertTo-FleetImportKey $k) + ' = ' + (ConvertTo-FleetImportLiteral $c[$k])
            }
            $o.Add('                @{ ' + ($parts -join '; ') + ' }')
        }
        $o.Add('            )')
        $o.Add('        }')
    }
    $o.Add('    )')
    $o.Add('}')
    return (($o -join "`r`n") + "`r`n") }

function Compare-FleetImportValue { param([string]$Label, $Want, $Have, $Diff)
    # Adds to $Diff each way $Have (read back from the file) differs from $Want (what was meant):
    # kind (text, whole number, true/false, list, table), then value; text compared case-sensitively.
    $kind = { param($x)
        if ($null -eq $x) { return 'nothing' }
        if ($x -is [bool]) { return 'true/false' }
        if ($x -is [string] -or $x -is [char]) { return 'text' }
        if ($x -is [int] -or $x -is [long] -or $x -is [int16] -or $x -is [byte] -or $x -is [sbyte] -or $x -is [uint16] -or $x -is [uint32] -or $x -is [uint64]) { return 'whole number' }
        if ($x -is [double] -or $x -is [single] -or $x -is [decimal]) { return 'number' }
        if ($x -is [System.Collections.IDictionary]) { return 'table' }
        if ($x -is [System.Collections.IEnumerable]) { return 'list' }
        return $x.GetType().Name }
    $kw = & $kind $Want; $kh = & $kind $Have
    if ($kw -ne $kh) { $Diff.Add("${Label}: meant $kw $(ConvertTo-FleetImportLiteral $Want), the file holds $kh $(ConvertTo-FleetImportLiteral $Have)"); return }
    if ($kw -eq 'table') {
        $wk = @($Want.Keys | ForEach-Object { [string]$_ }); $hk = @($Have.Keys | ForEach-Object { [string]$_ })
        # a key meant with no value is not written (ConvertTo-FleetFileText writes only keys with values)
        $wk = @($wk | Where-Object { $hk -contains $_ -or -not ($null -eq $Want[$_] -or ($Want[$_] -is [string] -and $Want[$_] -eq '')) })
        foreach ($k in $wk) { if ($hk -notcontains $k) { $Diff.Add("${Label}.${k}: missing from the file") } else { Compare-FleetImportValue "${Label}.${k}" $Want[$k] $Have[$k] $Diff } }
        foreach ($k in $hk) { if ($wk -notcontains $k) { $Diff.Add("${Label}.${k}: in the file, but not meant to be") } }
        return }
    if ($kw -eq 'list') {
        $w = @($Want); $h = @($Have)
        if ($w.Count -ne $h.Count) { $Diff.Add("${Label}: $($w.Count) item(s) meant, the file holds $($h.Count)"); return }
        for ($i = 0; $i -lt $w.Count; $i++) { Compare-FleetImportValue "${Label}[$i]" $w[$i] $h[$i] $Diff }
        return }
    if ($kw -eq 'text') { if (-not ([string]$Want -ceq [string]$Have)) { $Diff.Add("${Label}: meant $(ConvertTo-FleetImportLiteral $Want), the file holds $(ConvertTo-FleetImportLiteral $Have)") }; return }
    if ($kw -eq 'nothing') { return }
    if ($Want -ne $Have) { $Diff.Add("${Label}: meant $(ConvertTo-FleetImportLiteral $Want), the file holds $(ConvertTo-FleetImportLiteral $Have)") } }

function Compare-FleetData { param($Tenants, $TopLevel, $Actual)
    # The differences between the fleet that was meant (the entries and top-level settings given to
    # ConvertTo-FleetFileText) and what the written file reads back as (Import-PowerShellDataFile).
    # Nothing is returned when the file means exactly what was meant; wrap the call in @( ).
    $diff = [System.Collections.Generic.List[string]]::new()
    if ($Actual -isnot [System.Collections.IDictionary]) { $diff.Add('the file did not read back as a fleet definition'); return $diff.ToArray() }
    $top = $TopLevel; if ($null -eq $top) { $top = Get-FleetImportDefaults }
    $carry = Get-FleetImportTopKeys
    $wk = @($top.Keys | ForEach-Object { [string]$_ } | Where-Object { $carry -contains $_ })
    $hk = @($Actual.Keys | ForEach-Object { [string]$_ } | Where-Object { $_ -ne 'Tenants' })
    foreach ($k in $wk) { if ($hk -notcontains $k) { $diff.Add("${k}: missing from the file") } else { Compare-FleetImportValue $k $top[$k] $Actual[$k] $diff } }
    foreach ($k in $hk) { if ($wk -notcontains $k) { $diff.Add("${k}: in the file, but not meant to be") } }
    if (@($Actual.Keys) -notcontains 'Tenants') { $diff.Add('Tenants: missing from the file') }
    else {
        $want = @($Tenants | Where-Object { $null -ne $_ }); $have = @($Actual['Tenants'])
        if ($want.Count -ne $have.Count) { $diff.Add("Tenants: $($want.Count) entries meant, the file holds $($have.Count)") }
        else { for ($i = 0; $i -lt $want.Count; $i++) { Compare-FleetImportValue "Tenants[$i] $($want[$i]['Name'])" $want[$i] $have[$i] $diff } }
    }
    return $diff.ToArray() }

# Reading existing connectors over SSH into a draft spreadsheet (-Mode Discover)
# ------------------------------------------------------------ discovery (-Mode Discover)
# Spreadsheet columns, in order, shared by -ImportFleet and -Mode Discover. Group names the fleet
# entry; Host, SshUser and Notes belong to one connector; every other column is a group setting.

# The script -Mode Discover runs on each connector. It is fed to 'powershell -NoProfile
# -NonInteractive -Command -' on standard input, so it is Windows PowerShell 5.1 and ASCII only.
# It is read-only: it changes nothing, writes no file, and reads only the items named in it.
# install.properties also holds secrets, so each of its lines is matched by name first and the
# value of any other name is never kept. From application.properties only the port line is used.
# It prints one line: DISCOVER_JSON:<json>.
# Standard input runs as if typed and a blank line ends a block, so the whole script is one block
# with no blank line inside it, and the blank lines after it make it run.
$script:DiscoverRemoteScript = @'
& {
$ProgressPreference = 'SilentlyContinue'
$ErrorActionPreference = 'Stop'
# >>> connector generations (the same text in the wrapper, the helper, the orchestrator and its Discover script)
$ConnectorGenerations = @(
    [pscustomobject]@{ Key = 'current'; Product = 'Access Connector'; Folder = 'Access Connector'; RegistryKey = 'SOFTWARE\Omnissa\Access Connector'; Services = [ordered]@{ DirectorySyncService = 'AccessDirectorySyncService'; UserAuthService = 'AccessUserAuthService'; KerberosAuthService = 'AccessKerberosAuthService'; VirtualAppService = 'AccessVirtualAppService' } }
    [pscustomobject]@{ Key = 'earlier'; Product = 'Workspace ONE Access Connector'; Folder = 'Workspace ONE Access'; RegistryKey = 'SOFTWARE\VMware\Workspace ONE Access'; Services = [ordered]@{ DirectorySyncService = 'DirectorySyncService'; UserAuthService = 'UserAuthService'; KerberosAuthService = 'KerberosAuthService'; VirtualAppService = 'VirtualAppService' } }
)
$ConnectorLegacyProducts = @('VMware Identity Manager Connector')
$ConnectorServiceFolders = [ordered]@{ DirectorySyncService = 'Directory Sync Service'; UserAuthService = 'User Auth Service'; KerberosAuthService = 'Kerberos Auth Service'; VirtualAppService = 'Virtual App Service' }
# <<< connector generations
$d = [ordered]@{ Computer = $null; Fqdn = $null; InstalledVersion = $null; InstallLocation = $null; InstallRoot = $null; Services = @(); Registry = [ordered]@{}; Properties = [ordered]@{}; JavaFlag = $false; Cert = $null; Errors = @(); Generation = ''; ProductName = ''; ProductCode = ''; KeyIsProductCode = $false; Products = @(); Legacy = @(); Unknown = @(); OtherServices = @(); JavaEntries = @(); WindowsBuild = 0; LastBoot = ''; RebootPending = $false; Marker = $null }
$fail = { param([string]$Where, $Err)
    $m = ''
    try { $m = ([string]$Err.Exception.Message -replace '\s+', ' ').Trim() } catch { }
    if ($m.Length -gt 200) { $m = $m.Substring(0, 200) }
    $d.Errors += ($Where + ': ' + $m) }
# a version text as its numbers ($null when it is not one), and whether one version text is
# higher than another (one that is not a version is lower than any that is)
$vparts = { param([string]$t)
    $t = ([string]$t).Trim()
    if ($t -notmatch '^\d+(\.\d+)+$') { return $null }
    $o = @(); foreach ($p in $t.Split('.')) { $o += [int]$p }
    return ,$o }
$vhigher = { param([string]$a, [string]$b)
    $x = & $vparts $a; $y = & $vparts $b
    if ($null -eq $x) { return $false }
    if ($null -eq $y) { return $true }
    $n = [Math]::Max($x.Count, $y.Count)
    for ($i = 0; $i -lt $n; $i++) {
        $p = 0; if ($i -lt $x.Count) { $p = $x[$i] }
        $q = 0; if ($i -lt $y.Count) { $q = $y[$i] }
        if ($p -gt $q) { return $true }
        if ($p -lt $q) { return $false }
    }
    return $false }
$codeRx = '^\{[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\}$'
$cur = $null; foreach ($g in $ConnectorGenerations) { if ($g.Key -eq 'current') { $cur = $g } }
try {
    # ---- this server
    try { $d.Computer = [string]$env:COMPUTERNAME } catch { }
    try { if ($env:COMPUTERNAME) { $d.Fqdn = ([string]([System.Net.Dns]::GetHostEntry($env:COMPUTERNAME)).HostName).ToLower() } } catch { & $fail 'dns' $_ }
    try { $d.LastBoot = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime.ToString('o') } catch { }
    try { $d.RebootPending = [bool](Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') } catch { }
    # ---- the 64-bit and 32-bit views of HKLM (opened read-only)
    $hives = @()
    foreach ($rv in @('Registry64', 'Registry32')) {
        try { $hives += [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]$rv) } catch { & $fail ('registry ' + $rv) $_ }
    }
    # ---- the Windows build: CurrentBuildNumber in the registry first, then CIM, then .NET
    # ([Environment]::OSVersion depends on the manifest of the program it runs in, over WinRM
    # wsmprovhost.exe)
    foreach ($hv in $hives) {
        if ($d.WindowsBuild -gt 0) { break }
        $wk = $null
        try {
            $wk = $hv.OpenSubKey('SOFTWARE\Microsoft\Windows NT\CurrentVersion')
            if ($wk) { $bn = [string]$wk.GetValue('CurrentBuildNumber'); if ($bn -match '^\d+$') { $d.WindowsBuild = [int]$bn } }
        } catch { } finally { if ($wk) { $wk.Close() } }
    }
    if ($d.WindowsBuild -le 0) { try { $bn = [string](Get-CimInstance -ClassName Win32_OperatingSystem).BuildNumber; if ($bn -match '^\d+$') { $d.WindowsBuild = [int]$bn } } catch { } }
    if ($d.WindowsBuild -le 0) { try { $d.WindowsBuild = [int][Environment]::OSVersion.Version.Build } catch { } }
    # ---- uninstall entries of both views: the connector products of the two generations, the
    # legacy family, other connector-like products of the two vendors, and Java programs. Name,
    # version, folder, publisher and key name only; the uninstall string is never read.
    $prods = @(); $java = @(); $keysSeen = @{}
    foreach ($hv in $hives) {
        $un = $null
        try {
            $un = $hv.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
            if ($un) {
                foreach ($sub in $un.GetSubKeyNames()) {
                    $ek = $null
                    try {
                        $ek = $un.OpenSubKey($sub)
                        if ($ek) {
                            $dn = [string]$ek.GetValue('DisplayName')
                            $row = $null
                            foreach ($g in $ConnectorGenerations) { if ($dn -and $dn -eq $g.Product) { $row = $g } }
                            if ($row) {
                                if (-not $keysSeen.ContainsKey($sub)) { $keysSeen[$sub] = $true; $prods += [pscustomobject]@{ Name = $dn; Version = [string]$ek.GetValue('DisplayVersion'); Generation = $row.Key; IsProductCode = [bool]($sub -match $codeRx); Key = $sub; Location = [string]$ek.GetValue('InstallLocation') } }
                            }
                            elseif ($dn -and $ConnectorLegacyProducts -contains $dn) { $d.Legacy += [pscustomobject]@{ Name = $dn; Version = [string]$ek.GetValue('DisplayVersion') } }
                            else {
                                $other = $false
                                if ($dn -match '(?i)connector') {
                                    $pub = [string]$ek.GetValue('Publisher')
                                    if ($pub -match '^(?i)\s*(VMware|Omnissa)\b') { $other = $true; $d.Unknown += [pscustomobject]@{ Name = $dn; Version = [string]$ek.GetValue('DisplayVersion'); Publisher = $pub } }
                                }
                                if ((-not $other) -and ($dn -match '(?i)\b(Java|JRE|OpenJDK|JDK)\b')) { $java += [pscustomobject]@{ Name = $dn; Version = [string]$ek.GetValue('DisplayVersion'); Location = [string]$ek.GetValue('InstallLocation'); IsProductCode = [bool]($sub -match $codeRx) } }
                            }
                        }
                    } catch { } finally { if ($ek) { $ek.Close() } }
                }
            }
        } catch { & $fail 'uninstall entries' $_ } finally { if ($un) { $un.Close() } }
    }
    # ---- the connector: the product of the table with the highest version (its generation counts)
    $top = $null
    foreach ($p in $prods) { if ($null -eq $top -or (& $vhigher $p.Version $top.Version)) { $top = $p } }
    $gen = $null
    if ($top) {
        $d.InstalledVersion = $top.Version; $d.InstallLocation = $top.Location
        $d.Generation = $top.Generation; $d.ProductName = $top.Name; $d.ProductCode = $top.Key; $d.KeyIsProductCode = $top.IsProductCode
        foreach ($g in $ConnectorGenerations) { if ($g.Key -eq $top.Generation) { $gen = $g } }
        $d.Products += [pscustomobject]@{ Name = $top.Name; Version = $top.Version; Generation = $top.Generation; IsProductCode = $top.IsProductCode }
    }
    foreach ($p in $prods) { if (-not [object]::ReferenceEquals($p, $top)) { $d.Products += [pscustomobject]@{ Name = $p.Name; Version = $p.Version; Generation = $p.Generation; IsProductCode = $p.IsProductCode } } }
    $regRow = $gen; if (-not $regRow) { $regRow = $cur }
    # ---- the connector's own registry key (of its generation): these value names only, each read by name
    $allowR = @('WS1_SYSLOG_HOSTNAME', 'IS_NET_API_LOGON_USERNAME', 'InstallDir', 'WS1_INSTALLED_SERVICES')
    foreach ($hv in $hives) {
        $ak = $null
        try {
            $ak = $hv.OpenSubKey($regRow.RegistryKey)
            if ($ak) {
                foreach ($vn in $allowR) {
                    if ($vn -match 'PASS') { continue }
                    $vv = $ak.GetValue($vn)
                    if ($null -ne $vv) { $d.Registry[$vn] = [string]$vv }
                }
            }
        } catch { & $fail 'connector registry' $_ } finally { if ($ak) { $ak.Close() } }
        if ($d.Registry.Count) { break }
    }
    # ---- the connector services of both generations: state, the account each runs as, its program
    $svcList = @(); $svcPaths = @(); $tableNames = @()
    foreach ($g in $ConnectorGenerations) {
        foreach ($key in $g.Services.Keys) {
            $sName = $g.Services[$key]; $tableNames += $sName; $state = $null; $account = $null
            try {
                $ci = Get-CimInstance -ClassName Win32_Service -Filter ("Name='" + $sName + "'")
                if ($ci) { $state = [string]$ci.State; $account = [string]$ci.StartName; if ($ci.PathName) { $svcPaths += [pscustomobject]@{ Generation = $g.Key; Path = [string]$ci.PathName } } }
            } catch { & $fail ('service ' + $sName) $_ }
            if (-not $state) { try { $gs = Get-Service -Name $sName; if ($gs) { $state = [string]$gs.Status } } catch { } }
            if ($state) { $svcList += [pscustomobject]@{ Key = $key; Name = $sName; Status = $state; StartName = $account; Generation = $g.Key } }
        }
    }
    $d.Services = $svcList
    # ---- other services that run from a connector folder: name, state and that folder
    $folderRx = ''
    foreach ($g in $ConnectorGenerations) { if ($folderRx) { $folderRx += '|' }; $folderRx += [regex]::Escape($g.Folder) }
    try {
        foreach ($s in @(Get-CimInstance -ClassName Win32_Service | Where-Object { $_.PathName -and ([string]$_.PathName -match ('(?i)\\(' + $folderRx + ')\\')) })) {
            if ($tableNames -contains [string]$s.Name) { continue }
            $folder = ''
            if ([string]$s.PathName -match ('(?i)^"?(.*?\\(' + $folderRx + '))\\')) { $folder = $Matches[1] }
            $d.OtherServices += [pscustomobject]@{ Name = [string]$s.Name; Status = [string]$s.State; Folder = $folder }
        }
    } catch { & $fail 'other services' $_ }
    # ---- the install folder of the connector's generation: from a program path of one of its
    # services, else its uninstall entry's folder (when that holds Support), else the usual place;
    # with no connector installed, the usual place of the current generation
    $root = 'C:\Program Files\Access Connector'
    if ($gen) {
        $found = $null
        foreach ($sp in $svcPaths) {
            if ($found -or $sp.Generation -ne $gen.Key) { continue }
            if ([string]$sp.Path -match ('^"?(.*?\\' + [regex]::Escape($gen.Folder) + ')\\')) { $cand = $Matches[1]; try { if (Test-Path -LiteralPath $cand -PathType Container) { $found = $cand } } catch { } }
        }
        if ((-not $found) -and $d.InstallLocation) {
            $il = ([string]$d.InstallLocation).TrimEnd('\')
            $cand = $il; if ($il -notmatch ('\\' + [regex]::Escape($gen.Folder) + '$')) { $cand = Join-Path $il $gen.Folder }
            try { if (Test-Path -LiteralPath (Join-Path $cand 'Support')) { $found = $cand } } catch { }
        }
        if (-not $found) { $found = Join-Path 'C:\Program Files' $gen.Folder }
        $root = $found
    }
    $d.InstallRoot = $root
    # ---- install.properties: a line is kept only when its NAME is one of these
    $allowP = @('INSTALL_DIR', 'TENANT_URL', 'TRUST_CERTS', 'SYSLOG_CONFIGURATIONS', 'PROXY_HOST', 'PROXY_PORT', 'PROXY_USER', 'NON_PROXY_HOSTS', 'FIPS_ENABLED', 'DIRECTORY_SYNC_SVC_PORT', 'USER_AUTH_SVC_PORT', 'KERBEROS_AUTH_SVC_PORT', 'VIRTUAL_APP_SYNC_SVC_PORT')
    try {
        $pf = Join-Path $root 'Support\scripts\install.properties'
        if (Test-Path -LiteralPath $pf -PathType Leaf) {
            foreach ($ln in @(Get-Content -LiteralPath $pf)) {
                $eq = $ln.IndexOf('=')
                if ($eq -lt 1) { continue }
                $pn = $ln.Substring(0, $eq).Trim().ToUpperInvariant()
                if ($allowP -notcontains $pn) { continue }
                $d.Properties[$pn] = $ln.Substring($eq + 1).Trim()
            }
            $ln = $null
        }
    } catch { & $fail 'install.properties' $_ }
    # ---- the Java4Shell patch flag in the service settings files
    foreach ($key in $ConnectorServiceFolders.Keys) {
        try {
            $xf = Join-Path (Join-Path $root $ConnectorServiceFolders[$key]) ($key + '.xml')
            if ((Test-Path -LiteralPath $xf -PathType Leaf) -and (Select-String -LiteralPath $xf -Pattern 'UseBASE64Intrinsics' -SimpleMatch -Quiet)) { $d.JavaFlag = $true }
        } catch { & $fail ($key + '.xml') $_ }
    }
    # ---- Java programs, and whether each is installed inside the connector's folder (a path with a
    # '.' or '..' part counts as outside it, as in the installer script's Test-InsideFolder)
    $rootN = ([string]$root).Trim().Trim('"').TrimEnd('\') + '\'
    $dotRx = '(^|\\)\.{1,2}(\\|$)'
    foreach ($j in $java) {
        $loc = ([string]$j.Location).Trim().Trim('"')
        $inside = $false
        if ($loc -and ($loc -notmatch $dotRx) -and ($rootN -notmatch $dotRx)) { $inside = ($loc.TrimEnd('\') + '\').StartsWith($rootN, [StringComparison]::OrdinalIgnoreCase) }
        $d.JavaEntries += [pscustomobject]@{ Name = $j.Name; Version = $j.Version; Location = [string]$j.Location; IsProductCode = $j.IsProductCode; Inside = $inside }
    }
    # ---- what the last run of this tool on this server noted (the installer script's state file):
    # these fields only; TimeText, its time as that script prints it (this server's clock); Locked,
    # whether that script trusts the file: its folder no link, owned by Administrators or SYSTEM, with
    # inheritance off and only Allow entries for those two, and the file no link (read from the
    # attributes and the folder's ACL only). A link, the folder or the file, is never followed: the
    # file is then not read, and only Locked (false) is sent with the fields empty.
    if ($env:ProgramData) {
        try {
            $sd = Join-Path $env:ProgramData 'AccessConnectorUpgradeState'
            $mf = Join-Path $sd 'last-change.json'
            if (Test-Path -LiteralPath $mf -PathType Leaf) {
                $rpa = [IO.FileAttributes]::ReparsePoint
                $isLink = $true
                try { $isLink = ((((New-Object System.IO.DirectoryInfo $sd).Attributes -band $rpa) -ne 0) -or (((New-Object System.IO.FileInfo $mf).Attributes -band $rpa) -ne 0)) } catch { }
                $mo = $null
                if (-not $isLink) { $mo = ConvertFrom-Json -InputObject ([string](Get-Content -LiteralPath $mf -Raw)) }
                if ($isLink -or $null -ne $mo) {
                    $mk = [ordered]@{}
                    foreach ($mn in @('Word', 'Time', 'Route', 'RemovedVersion', 'RemovedGeneration', 'RestartReason', 'UninstallExit', 'JavaLeft')) {
                        $mp = $null; if ($null -ne $mo) { $mp = $mo.PSObject.Properties[$mn] }
                        if ($mp) { $mk[$mn] = $mp.Value } else { $mk[$mn] = $null }
                    }
                    $mk['TimeText'] = ''
                    if ([string]$mk['Time']) { try { $mk['TimeText'] = ([datetime]$mk['Time']).ToString('yyyy-MM-dd HH:mm:ss') } catch { } }
                    $lk = $false
                    if (-not $isLink) {
                        try {
                            $acl = Get-Acl -LiteralPath $sd
                            $two = @('S-1-5-32-544', 'S-1-5-18')
                            $lk = (($two -contains [string]$acl.GetOwner([Security.Principal.SecurityIdentifier]).Value) -and [bool]$acl.AreAccessRulesProtected)
                            foreach ($ar in @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))) {
                                if (($two -notcontains [string]$ar.IdentityReference.Value) -or ([string]$ar.AccessControlType -ne 'Allow')) { $lk = $false }
                            }
                        } catch { $lk = $false }
                    }
                    $mk['Locked'] = $lk
                    $d.Marker = $mk
                }
            }
        } catch { & $fail 'state file' $_ }
    }
    # ---- the certificate Kerberos Auth serves (only while it runs): its own TLS 1.2 handshake
    if (@($svcList | Where-Object { $_.Key -eq 'KerberosAuthService' -and $_.Status -eq 'Running' -and $_.Generation -eq $regRow.Key }).Count) {
        $port = 443
        try {
            $ap = Join-Path $root 'Kerberos Auth Service\conf\application.properties'
            if (Test-Path -LiteralPath $ap -PathType Leaf) {
                foreach ($al in @(Get-Content -LiteralPath $ap)) { if ($al -match '^[ \t]*eks\.http\.server\.port[ \t]*[=:][ \t]*(\d+)[ \t]*$') { $port = [int]$Matches[1] } }
                $al = $null
            }
        } catch { & $fail 'application.properties' $_ }
        $ce = [ordered]@{ Ok = $false; Port = $port; Subject = ''; Names = @(); Issuer = ''; NotAfter = ''; SelfSigned = $false; Message = '' }
        $tcp = $null; $ssl = $null
        try {
            $tcp = New-Object System.Net.Sockets.TcpClient
            $iar = $tcp.BeginConnect('localhost', $port, $null, $null)
            if (-not $iar.AsyncWaitHandle.WaitOne(5000)) { throw ('no answer on port ' + $port + ' within 5 seconds') }
            $tcp.EndConnect($iar)
            $tcp.ReceiveTimeout = 5000; $tcp.SendTimeout = 5000
            # any certificate is accepted: it is only read
            $any = [System.Net.Security.RemoteCertificateValidationCallback]{ $true }
            $ssl = New-Object System.Net.Security.SslStream($tcp.GetStream(), $false, $any)
            $ssl.AuthenticateAsClient('localhost', $null, [System.Security.Authentication.SslProtocols]::Tls12, $false)
            if ($null -eq $ssl.RemoteCertificate) { throw 'the service presented no certificate' }
            $der = $ssl.RemoteCertificate.GetRawCertData()
            $c2 = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (,$der)
            $ce.Subject = [string]$c2.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
            $ce.Issuer = [string]$c2.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $true)
            $ce.NotAfter = $c2.NotAfter.ToString('yyyy-MM-dd')
            $dns = @()
            foreach ($ext in $c2.Extensions) { if ($ext.Oid.Value -eq '2.5.29.17') { foreach ($mt in [regex]::Matches([string]$ext.Format($false), '(?i)DNS[^=,]*=[ \t]*([^,\s]+)')) { $dns += $mt.Groups[1].Value.ToLower() } } }
            if ((-not $dns.Count) -and $ce.Subject) { $dns += $ce.Subject.ToLower() }
            $ce.Names = $dns
            # the certificate the installer makes for itself is issued by "Internal Root CA <date>"
            $ce.SelfSigned = [bool]($ce.Issuer -match '^Internal Root CA \d')
            $c2.Reset()
            $ce.Ok = $true
        } catch {
            $ce.Message = ([string]$_.Exception.Message -replace '\s+', ' ').Trim()
            if ($_.Exception.InnerException) { $ce.Message += ' / ' + ([string]$_.Exception.InnerException.Message -replace '\s+', ' ').Trim() }
        } finally { if ($ssl) { try { $ssl.Dispose() } catch { } }; if ($tcp) { try { $tcp.Close() } catch { } } }
        $d.Cert = $ce
    }
} catch { & $fail 'discovery' $_ }
# ---- the one line of output; characters outside ASCII are sent as \u escapes
$json = $null
try { $json = ConvertTo-Json -InputObject $d -Compress -Depth 6 } catch { $json = '{"Errors":["the result could not be converted to JSON"]}' }
$json = [regex]::Replace([string]$json, '[^\x00-\x7F]', { param($ch) '\u{0:x4}' -f [int][char]$ch.Value })
[Console]::Out.WriteLine(('DISCOVER' + '_JSON:') + $json)
[Console]::Out.Flush()
}



'@

function Invoke-ConnectorDiscovery { param($Conn, [int]$TimeoutSec = 120)
    # -Mode Discover, one connector: runs $script:DiscoverRemoteScript over SSH. Nothing is copied
    # to the connector; the script goes to Windows PowerShell on standard input. The process is
    # killed after -TimeoutSec. Returns Host, Ok, Data (the parsed findings, or $null) and Error
    # (ssh's own messages, or why there is no result).
    if ($TimeoutSec -lt 1) { $TimeoutSec = 120 }
    $hostName = [string]$Conn.Host
    $user = [string]$Conn.SshUser; if (-not $user) { $user = 'administrator' }
    $res = [pscustomobject]@{ Host = $hostName; Ok = $false; Data = $null; Error = '' }
    $p = $null
    try {
        $utf8 = [System.Text.UTF8Encoding]::new($false)
        $psi = [System.Diagnostics.ProcessStartInfo]::new('ssh')
        foreach ($x in (Get-SshBaseArgs)) { $psi.ArgumentList.Add($x) }
        $psi.ArgumentList.Add((Get-SshTarget ([pscustomobject]@{ Host = $hostName; SshUser = $user })))
        $psi.ArgumentList.Add('powershell -NoProfile -NonInteractive -Command -')
        $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
        $psi.StandardInputEncoding = $utf8; $psi.StandardOutputEncoding = $utf8; $psi.StandardErrorEncoding = $utf8
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSec)
        $p = [System.Diagnostics.Process]::Start($psi)
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()
        # LF line ends, and blank lines at the end so the last block runs
        $text = (([string]$script:DiscoverRemoteScript) -replace "`r`n", "`n").TrimEnd() + "`n`n`n"
        $bytes = $utf8.GetBytes($text)
        try {
            $w = $p.StandardInput.BaseStream.WriteAsync($bytes, 0, $bytes.Length)
            $ms = [int][Math]::Max(1000, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
            if ($w.Wait($ms)) { $p.StandardInput.BaseStream.Flush(); $p.StandardInput.Close() }
        } catch { }
        $left = [int][Math]::Max(0, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
        $exited = $p.WaitForExit($left)
        if (-not $exited) {
            try { $p.Kill($true) } catch { }
            try { $null = $p.WaitForExit(5000) } catch { }
        }
        $outText = ''; $errText = ''
        try { if ($outTask.Wait(5000)) { $outText = [string]$outTask.Result } } catch { }
        try { if ($errTask.Wait(5000)) { $errText = [string]$errTask.Result } } catch { }
        # the result line; progress records (CLIXML) are dropped
        $cands = @(foreach ($line in ($outText -split "`r?`n")) {
            if ($line -match '^#< CLIXML|^<Objs ') { continue }
            $i = $line.IndexOf('DISCOVER_JSON:')
            if ($i -ge 0) { $line.Substring($i + 14).Trim() }
        })
        $data = $null
        foreach ($j in $cands) { try { $data = $j | ConvertFrom-Json -ErrorAction Stop; if ($null -ne $data) { break } } catch { $data = $null } }
        # ssh's own messages (cannot connect, key refused), without CLIXML records
        $errLines = @(foreach ($l in ($errText -split "`r?`n")) {
            if ([string]::IsNullOrWhiteSpace($l) -or $l -match '^#< CLIXML|^<Objs ') { continue }
            $l.Trim()
        })
        $errShort = $errLines -join ' / '
        if ($errShort.Length -gt 500) { $errShort = $errShort.Substring(0, 500) + ' ...' }
        $code = $null; try { if ($p.HasExited) { $code = $p.ExitCode } } catch { }
        if ($null -ne $data) { $res.Ok = $true; $res.Data = $data }
        elseif (-not $exited) { $res.Error = "no answer within $TimeoutSec seconds" + $(if ($errShort) { " ($errShort)" } else { '' }) }
        elseif ($errShort) { $res.Error = $errShort }
        elseif ($cands.Count) { $res.Error = 'the discovery result could not be read' }
        elseif ($null -ne $code -and $code -ne 0) { $res.Error = "ssh ended with exit code $code and no result" }
        else { $res.Error = 'the connector returned no discovery result' }
    } catch {
        $res.Ok = $false; $res.Data = $null
        $res.Error = 'ssh could not be run: ' + ([string]$_.Exception.Message -replace '\s+', ' ').Trim()
    } finally { if ($p) { try { $p.Dispose() } catch { } } }
    return $res
}

function ConvertTo-DiscoveredRows { param($Results, [string]$StagingRoot, [string]$SshUser)
    # -Mode Discover: what was found on each connector, as spreadsheet rows for -ImportFleet. Each
    # row is an [ordered] dictionary with every column of $script:FleetColumns ('' when blank).
    # -Results: one object per host with Host, SshUser (the fleet connector's, or blank), Ok, Data,
    # Error and Entry (its fleet entry, or $null). In the staging folder only file NAMES are read;
    # no es-config file is opened. Rows come out one at a time in the order of -Results: collect
    # them with @(...).
    $cols = @($script:FleetColumns)
    $groupCols = @($cols | Where-Object { $_ -notin 'Group','Host','SshUser','Notes' })
    $canon = @('DirectorySyncService','UserAuthService','KerberosAuthService','VirtualAppService')
    $portProps = [ordered]@{ DirectorySyncPort = 'DIRECTORY_SYNC_SVC_PORT'; UserAuthPort = 'USER_AUTH_SVC_PORT'; KerberosAuthPort = 'KERBEROS_AUTH_SVC_PORT'; VirtualAppPort = 'VIRTUAL_APP_SYNC_SVC_PORT' }
    $portDefault = @{ DirectorySyncPort = 8080; UserAuthPort = 8090; KerberosAuthPort = 443; VirtualAppPort = 8008 }
    $sep = [string][char]31

    # a property of a parsed object, or a key of a dictionary; $null when absent
    $get = { param($o, [string]$n)
        if ($null -eq $o) { return $null }
        if ($o -is [System.Collections.IDictionary]) { if ($o.Contains($n)) { return $o[$n] }; return $null }
        $pp = $o.PSObject.Properties[$n]; if ($pp) { return $pp.Value }; return $null }
    $str = { param($o, [string]$n) $v = & $get $o $n; if ($null -eq $v) { return '' }; return ([string]$v).Trim() }
    $count = { param($o) if ($null -eq $o) { return 0 }; if ($o -is [System.Collections.IDictionary]) { return $o.Count }; return @($o.PSObject.Properties).Count }
    $isDomainAcct = { param([string]$a) return (($a -match '^[^\\/\s]+\\[^\\/\s]+$') -and ($a -notmatch '^(?i)(\.|BUILTIN|NT AUTHORITY|NT SERVICE)\\')) }
    $normPath = { param([string]$s) $s = ([string]$s).Trim() -replace '/', '\'; if ($s.StartsWith('.\')) { $s = $s.Substring(2) }; return $s.TrimEnd('\') }
    $normSvc = { param([string]$s)
        $set = @{}
        foreach ($tk in ([string]$s -split '[,;|]+')) {
            $t2 = ($tk -replace '[\s_.-]', '').ToLowerInvariant(); if (-not $t2) { continue }
            if (-not $t2.EndsWith('service')) { $t2 += 'service' }
            foreach ($cn in $canon) { if ($cn.ToLowerInvariant() -eq $t2) { $set[$cn] = $true } }
        }
        return (@($canon | Where-Object { $set.ContainsKey($_) }) -join ',') }
    $tenantHostOf = { param([string]$url)
        $u = ([string]$url).Trim(); if (-not $u) { return '' }
        if ($u -match '^[A-Za-z][A-Za-z0-9+.-]*://([^/?#]*)') { $u = $Matches[1] } else { $u = ($u -split '[/?#]')[0] }
        $u = ($u -replace '^.*@', '') -replace ':\d*$', ''
        return $u.Trim().TrimEnd('.').ToLowerInvariant() }
    # file names in one folder of the staging folder (names starting with a dot are left out)
    $listFiles = { param([string]$Sub, [string]$Pattern)
        if (-not $StagingRoot) { return }
        try {
            $dir = Join-Path $StagingRoot $Sub
            if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return }
            Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^\.' -and $_.Extension -match $Pattern } | ForEach-Object { $_.Name } | Sort-Object
        } catch { } }
    $installers = @(& $listFiles 'Installers' '(?i)^\.exe$')
    $configs = @(& $listFiles 'Configs' '(?i)^\.json$')
    $pfxFiles = @(& $listFiles 'ChildCerts' '(?i)^\.pfx$')
    $trusted = @(& $listFiles 'TrustedCerts' '(?i)^\.(pem|cer|crt)$')
    $installer = ''; $installerVersion = ''
    if ($installers.Count -eq 1) {
        $installer = 'Installers\' + $installers[0]
        $tok = @([regex]::Matches([IO.Path]::GetFileNameWithoutExtension($installers[0]), '\d+\.\d+(\.\d+){0,2}') | ForEach-Object { $_.Value })
        if ($tok.Count) { $vp = @($tok[-1] -split '\.'); while ($vp.Count -lt 4) { $vp += '0' }; $installerVersion = $vp -join '.' }
    }

    $items = [System.Collections.Generic.List[object]]::new()
    foreach ($r in @($Results)) {
        if ($null -eq $r) { continue }
        $row = [ordered]@{}; foreach ($c in $cols) { $row[$c] = '' }
        $hostName = & $str $r 'Host'
        $entry = & $get $r 'Entry'
        $row['Host'] = $hostName
        # SshUser: -SshUser, else the fleet connector's, else blank
        $u = ''
        if ($SshUser) { $u = $SshUser }
        else {
            $u = & $str $r 'SshUser'
            if (-not $u -and $entry) { foreach ($fc in @(& $get $entry 'Connectors')) { if ((& $str $fc 'Host') -eq $hostName) { $u = & $str $fc 'SshUser'; break } } }
        }
        $row['SshUser'] = $u
        $data = & $get $r 'Data'
        if (-not [bool](& $get $r 'Ok') -or $null -eq $data) {
            $why = ((& $str $r 'Error') -replace '\s+', ' ').Trim(); if (-not $why) { $why = 'no answer' }
            $row['Notes'] = 'not reached: ' + $why
            $items.Add([pscustomobject]@{ Row = $row; Base = ''; Diff = 0; Sig = '' }); continue
        }
        $props = & $get $data 'Properties'
        $reg = & $get $data 'Registry'
        $propsKnown = (& $count $props) -gt 0
        $regKnown = (& $count $reg) -gt 0
        $found = @(& $get $data 'Services')

        # Services: the installed ones, in the usual order
        $have = @{}
        foreach ($s in $found) { $k = & $str $s 'Key'; foreach ($cn in $canon) { if ($k -eq $cn) { $have[$cn] = $true } } }
        if (-not $have.Count) { foreach ($cn in @((& $normSvc (& $str $reg 'WS1_INSTALLED_SERVICES')) -split ',')) { if ($cn) { $have[$cn] = $true } } }
        $svc = @($canon | Where-Object { $have.ContainsKey($_) })
        $row['Services'] = $svc -join ','
        $kerb = $svc -contains 'KerberosAuthService'
        $needAcct = $kerb -or ($svc -contains 'VirtualAppService')

        # ServiceAccount: the one the installer recorded, else the account Kerberos Auth or Virtual App runs as
        if ($needAcct) {
            $regAcct = & $str $reg 'IS_NET_API_LOGON_USERNAME'
            $startAcct = ''
            foreach ($want in 'KerberosAuthService','VirtualAppService') {
                foreach ($s in $found) { if ((& $str $s 'Key') -eq $want) { $a = & $str $s 'StartName'; if (-not $startAcct -and (& $isDomainAcct $a)) { $startAcct = $a } } }
            }
            if ($regAcct -and (& $isDomainAcct $regAcct)) { $row['ServiceAccount'] = $regAcct }
            elseif ($startAcct) { $row['ServiceAccount'] = $startAcct }
            elseif ($regAcct) { $row['ServiceAccount'] = $regAcct }
        }

        # files in the staging folder, matched by name only
        $row['Installer'] = $installer; $row['InstallerVersion'] = $installerVersion
        $tenantHost = & $tenantHostOf (& $str $props 'TENANT_URL')
        $cfgGuess = ''
        if ($tenantHost) {
            # the tenant's full host name, not part of a longer name (dev.tenant1... is not tenant1...)
            $hx = [regex]::Escape($tenantHost)
            $hits = @($configs | Where-Object { $_ -match "(?i)(^|[^a-z0-9.])$hx(?=\.json$|[^a-z0-9.]|$)" })
            # else the tenant's first name part as a whole word (tenant1-es-config.json for
            # tenant1.example.com), only in a name that holds no other host name, and said so
            if (-not $hits.Count) {
                $label = ($tenantHost -split '\.')[0]
                if ($label) {
                    $lx = [regex]::Escape($label)
                    $hits = @($configs | Where-Object { $_ -match "(?i)(^|[^a-z0-9])$lx([^a-z0-9]|$)" -and ([IO.Path]::GetFileNameWithoutExtension($_) -notmatch '[A-Za-z0-9-]\.[A-Za-z]') })
                    if ($hits.Count -eq 1) { $cfgGuess = $label }
                }
            }
            if ($hits.Count -eq 1) { $row['ConfigFile'] = 'Configs\' + $hits[0] }
        }
        $cert = & $get $data 'Cert'
        $certOk = ($null -ne $cert) -and ((& $get $cert 'Ok') -eq $true)
        $selfSigned = $certOk -and ((& $get $cert 'SelfSigned') -eq $true)
        if ($kerb -and $certOk -and -not $selfSigned) {
            $names = @(@(& $str $cert 'Subject') + @(@(& $get $cert 'Names') | ForEach-Object { ([string]$_).Trim() }) | Where-Object { $_ })
            $hits = @($pfxFiles | Where-Object { $names -contains [IO.Path]::GetFileNameWithoutExtension($_) })
            if ($hits.Count -eq 1) { $row['Pfx'] = 'ChildCerts\' + $hits[0] }
        }
        if ((& $str $props 'TRUST_CERTS') -and $trusted.Count -and -not ($entry -and (& $str $entry 'TrustStore'))) { $row['TrustStore'] = 'TrustedCerts' }

        # installer settings the connector was installed with
        $sys = & $str $reg 'WS1_SYSLOG_HOSTNAME'; if (-not $sys) { $sys = & $str $props 'SYSLOG_CONFIGURATIONS' }
        $row['Syslog'] = $sys
        $dir = & $str $props 'INSTALL_DIR'
        if (-not $dir) { $dir = & $str $reg 'InstallDir' }
        if (-not $dir) { $dir = & $str $data 'InstallLocation' }
        if ($dir -match '\\\\|\\:') { $dir = ($dir -replace '\\\\', '\') -replace '\\:', ':' }
        $dir = ($dir.TrimEnd('\', '/') -replace '(?i)[\\/]+(Access Connector|Workspace ONE Access)$', '').TrimEnd('\', '/')
        if ($dir -match '^[A-Za-z]:$') { $dir += '\' }
        if ($dir -ieq 'C:\Program Files') { $dir = '' }
        $row['InstallDir'] = $dir
        if ((& $str $props 'FIPS_ENABLED') -eq 'true') { $row['EnableFips'] = 'TRUE' }
        foreach ($pc in $portProps.Keys) {
            $v = & $str $props $portProps[$pc]; if (-not $v) { continue }
            $n = 0
            if ([int]::TryParse($v, [ref]$n)) { if ($n -ne $portDefault[$pc]) { $row[$pc] = [string]$n } } else { $row[$pc] = $v }
        }
        if (& $str $props 'PROXY_HOST') {
            $row['ProxyHost'] = & $str $props 'PROXY_HOST'; $row['ProxyPort'] = & $str $props 'PROXY_PORT'
            $row['ProxyUser'] = & $str $props 'PROXY_USER'; $row['NonProxyHosts'] = & $str $props 'NON_PROXY_HOSTS'
        }

        # Group: the fleet entry's name, else the tenant's first name part, else GROUP
        $base = ''
        if ($entry) { $base = & $str $entry 'Name' }
        if (-not $base -and $tenantHost) { $base = ((($tenantHost -split '\.')[0]).ToUpperInvariant() -replace '[^A-Z0-9]', '-').Trim('-') }
        if (-not $base) { $base = 'GROUP' }

        # A host listed in the fleet file: files that could not be matched are taken from its entry
        $fromEntry = @()
        if ($entry) {
            foreach ($k in 'Installer','InstallerVersion','ConfigFile','Pfx','TrustStore') {
                if ($row[$k]) { continue }
                if ($k -eq 'Pfx' -and -not $kerb) { continue }
                if ($k -eq 'TrustStore' -and -not (& $str $props 'TRUST_CERTS')) { continue }
                if ($k -eq 'InstallerVersion' -and $row['Installer'] -and $row['Installer'] -ne (& $normPath (& $str $entry 'Installer'))) { continue }
                $v = & $str $entry $k
                if ($k -in 'Installer','ConfigFile','Pfx','TrustStore') { $v = & $normPath $v }
                if ($k -eq 'InstallerVersion' -and $v -match '^\d+(\.\d+){1,3}$') { $vp = @($v -split '\.'); while ($vp.Count -lt 4) { $vp += '0' }; $v = $vp -join '.' }
                if ($v) { $row[$k] = $v; $fromEntry += $k }
            }
        }

        # Notes
        $nDiff = 0
        $notes = [System.Collections.Generic.List[string]]::new()
        $ver = & $str $data 'InstalledVersion'
        # 1.7.0: the earlier generation shows its product name; with no connector product, a product
        # of the legacy family, an unknown connector-like product, or services left without a product
        $legacyL = @(@(& $get $data 'Legacy') | Where-Object { $null -ne $_ })
        $unknownL = @(@(& $get $data 'Unknown') | Where-Object { $null -ne $_ })
        $leftSvc = @(@(@(& $get $data 'Services') + @(& $get $data 'OtherServices')) | Where-Object { $null -ne $_ } | ForEach-Object { & $str $_ 'Name' } | Where-Object { $_ })
        if ($ver) { $notes.Add("installed $ver" + $(if ((& $str $data 'Generation') -eq 'earlier' -and (& $str $data 'ProductName')) { ' (' + (& $str $data 'ProductName') + ')' } else { '' })) }
        elseif ($legacyL.Count) { $notes.Add((& $str $legacyL[0] 'Name') + ' ' + (& $str $legacyL[0] 'Version') + ' found: another product, not a connector this tool upgrades') }
        elseif (-not $svc.Count -and -not $unknownL.Count -and -not $leftSvc.Count) { $notes.Add('no Access Connector found') }
        if (-not $ver -and $unknownL.Count) { $notes.Add('a connector-like product this tool does not know is installed: ' + (& $str $unknownL[0] 'Name') + ' ' + (& $str $unknownL[0] 'Version')) }
        if (-not $ver -and $leftSvc.Count) { $notes.Add('connector services are registered but no connector product: ' + ($leftSvc -join ', ')) }
        if ($tenantHost) { $notes.Add("tenant $tenantHost") }
        $fill = @(foreach ($k in 'Installer','ConfigFile','Services') { if (-not $row[$k]) { $k } })
        if ($needAcct -and -not $row['ServiceAccount']) { $fill += 'ServiceAccount' }
        if ($fill.Count) { $notes.Add('fill: ' + ($fill -join ', ')) }
        if ($kerb -and -not $row['Pfx'] -and -not $selfSigned) { $notes.Add('set Pfx if a PFX is used: without one the installer makes a self-signed certificate') }
        if ((& $str $props 'TRUST_CERTS') -and -not $row['TrustStore']) { $notes.Add('the connector trusts extra CA certificates: set TrustStore') }
        if ($cfgGuess -and -not ($fromEntry -contains 'ConfigFile')) { $notes.Add("ConfigFile matched by the tenant's first name part only ($cfgGuess): check it") }
        $errs = @(@(& $get $data 'Errors') | ForEach-Object { ([string]$_ -replace '\s+', ' ').Trim() } | Where-Object { $_ })
        if ($errs.Count) { $notes.Add('not read on the connector: ' + ($errs -join ' / ')) }
        if ($fromEntry.Count) { $notes.Add("taken from fleet entry $(& $str $entry 'Name'): " + ($fromEntry -join ', ')) }
        if ((& $get $data 'JavaFlag') -eq $true) { $notes.Add('Java4Shell patch flag present: set JavaPatchDir in the fleet file') }
        if ($kerb -and $selfSigned) { $notes.Add("Kerberos Auth serves the installer's self-signed certificate: set Pfx, then run -Mode RepairCertificate") }
        elseif ($kerb -and $null -ne $cert -and -not $certOk) {
            $why = ((& $str $cert 'Message') -replace '\s+', ' ').Trim(); if (-not $why) { $why = 'no reason given' }
            $notes.Add("Kerberos Auth certificate not read: $why") }
        elseif ($kerb -and $null -eq $cert) { $notes.Add('Kerberos Auth is not running, so its certificate was not read') }

        # differences from the fleet entry the host is listed in (only what the connector showed)
        if ($entry) {
            $diff = @{}
            $ev = { param([string]$n) & $str $entry $n }
            if ($row['Services'] -and ((& $normSvc (& $ev 'Services')) -cne $row['Services'])) { $diff['Services'] = $true }
            if ($row['ServiceAccount'] -and ($row['ServiceAccount'] -ne (& $ev 'ServiceAccount'))) { $diff['ServiceAccount'] = $true }
            if ($row['ConfigFile'] -and ($row['ConfigFile'] -ne (& $normPath (& $ev 'ConfigFile')))) { $diff['ConfigFile'] = $true }
            if ($row['Pfx'] -and ($row['Pfx'] -ne (& $normPath (& $ev 'Pfx')))) { $diff['Pfx'] = $true }
            if ($propsKnown -and ([bool](& $str $props 'TRUST_CERTS') -ne [bool](& $ev 'TrustStore'))) { $diff['TrustStore'] = $true }
            if (($propsKnown -or $regKnown) -and ($row['Syslog'] -ne (& $ev 'Syslog'))) { $diff['Syslog'] = $true }
            if ($propsKnown -and (& $str $props 'INSTALL_DIR')) {
                $ed = (& $ev 'InstallDir').TrimEnd('\', '/'); if ($ed -match '^[A-Za-z]:$') { $ed += '\' }; if ($ed -ieq 'C:\Program Files') { $ed = '' }
                if ($row['InstallDir'] -ne $ed) { $diff['InstallDir'] = $true }
            }
            if (& $str $props 'FIPS_ENABLED') { if ([bool]$row['EnableFips'] -ne ((& $get $entry 'EnableFips') -eq $true)) { $diff['EnableFips'] = $true } }
            foreach ($pc in $portProps.Keys) {
                if (-not (& $str $props $portProps[$pc])) { continue }
                $mine = $row[$pc]; if (-not $mine) { $mine = [string]$portDefault[$pc] }
                $theirs = & $ev $pc; if (-not $theirs) { $theirs = [string]$portDefault[$pc] }
                if ($mine -ne $theirs) { $diff[$pc] = $true }
            }
            if ($propsKnown) { foreach ($pc in 'ProxyHost','ProxyPort','ProxyUser','NonProxyHosts') { if ($row[$pc] -ne (& $ev $pc)) { $diff[$pc] = $true } } }
            $dc = @($groupCols | Where-Object { $diff.ContainsKey($_) })
            if ($dc.Count) { $notes.Add("differs from fleet entry $(& $str $entry 'Name'): " + ($dc -join ', ')) }
            $nDiff = $dc.Count
        }
        $row['Notes'] = $notes -join '; '
        if ($entry) { foreach ($c in $groupCols) { $ev2 = & $str $entry $c; if ($row[$c] -and $ev2 -and ($row[$c] -ieq $ev2) -and ($row[$c] -cne $ev2)) { $row[$c] = $ev2 } } }
        $items.Add([pscustomobject]@{ Row = $row; Base = $base; Diff = $nDiff; Sig = (@($groupCols | ForEach-Object { ([string]$row[$_]).ToLowerInvariant() }) -join $sep) })
    }

    # Rows that would share a Group but differ in any group setting: -2, -3 ... (see the ordering
    # below). Group names are compared as a run compares Names (Test-FleetNameSame), so no two
    # groups of the draft have one Name, also where two fleet entries have one (since 1.6.0; Verify
    # and Discover only note such a fleet file). Before, by the ordinal comparison alone, which
    # keeps apart two names that -Tenant finds equal (the Kelvin sign and a K).
    $used = [System.Collections.Generic.List[string]]::new()
    foreach ($it in $items) { if ($it.Base) { $used.Add($it.Base) } }
    $taken = { param([string]$Name) foreach ($u in $used) { if (Test-FleetNameSame $u $Name) { return $true } }; return $false }
    $seen = [System.Collections.Generic.List[object]]::new()
    # the rows closest to their fleet entry claim its name; rows that differ more take -2, -3 ...
    $order = @($items | Sort-Object -Property Diff -Stable)
    foreach ($it in $order) {
        if (-not $it.Base) { continue }
        $slot = $null; foreach ($s in $seen) { if (Test-FleetNameSame $s.Base $it.Base) { $slot = $s; break } }
        if (-not $slot) { $slot = [pscustomobject]@{ Base = $it.Base; List = [System.Collections.Generic.List[object]]::new() }; $seen.Add($slot) }
        $list = $slot.List
        $hit = $null; foreach ($x in $list) { if ($x.Sig -ceq $it.Sig) { $hit = $x; break } }
        if (-not $hit) {
            $name = $it.Base
            if ($list.Count) { $n = $list.Count + 1; do { $name = "$($it.Base)-$n"; $n++ } while (& $taken $name); $used.Add($name) }
            $hit = [pscustomobject]@{ Sig = $it.Sig; Name = $name }; $list.Add($hit)
        }
        $it.Row['Group'] = $hit.Name
    }
    foreach ($it in $items) { $it.Row }
}

function Export-DiscoveredCsv { param($Rows, [string]$Path)
    # Writes the rows as a spreadsheet Excel opens as it is: UTF-8 with a byte-order mark, comma
    # between fields, every field in double quotes (a quote inside is doubled), CRLF line ends,
    # the header in $script:FleetColumns order. An existing file is never replaced (it throws).
    # Returns the full path written.
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'No path was given for the spreadsheet.' }
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if (Test-Path -LiteralPath $full) { throw "The file already exists and is not overwritten: $full" }
    $dir = Split-Path -Parent $full
    if ($dir -and -not (Test-Path -LiteralPath $dir -PathType Container)) { throw "The folder does not exist: $dir" }
    $cols = @($script:FleetColumns)
    $q = { param($v) '"' + ([string]$v).Replace('"', '""') + '"' }
    $flat = [System.Collections.Generic.List[object]]::new()
    foreach ($x in @($Rows)) {
        if ($null -eq $x) { continue }
        if ($x -is [System.Collections.IDictionary] -or $x -is [System.Management.Automation.PSCustomObject]) { $flat.Add($x) }
        elseif ($x -is [System.Collections.IEnumerable] -and $x -isnot [string]) { foreach ($y in $x) { if ($null -ne $y) { $flat.Add($y) } } }
        else { $flat.Add($x) }
    }
    $sb = [System.Text.StringBuilder]::new()
    $null = $sb.Append((@($cols | ForEach-Object { & $q $_ }) -join ',')).Append("`r`n")
    foreach ($r in $flat) {
        $cells = foreach ($c in $cols) {
            $v = $null
            if ($r -is [System.Collections.IDictionary]) { if ($r.Contains($c)) { $v = $r[$c] } }
            else { $pp = $r.PSObject.Properties[$c]; if ($pp) { $v = $pp.Value } }
            & $q $v
        }
        $null = $sb.Append(($cells -join ',')).Append("`r`n")
    }
    $enc = [System.Text.UTF8Encoding]::new($true)
    $fs = [System.IO.FileStream]::new($full, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try {
        $pre = $enc.GetPreamble(); $fs.Write($pre, 0, $pre.Length)
        $b = $enc.GetBytes($sb.ToString()); $fs.Write($b, 0, $b.Length)
    } finally { $fs.Dispose() }
    return $full
}

# The two entry points
function Invoke-FleetImport {
    # -ImportFleet: spreadsheet (csv, txt, tsv, xlsx) -> checked -> fleet file. Contacts no connector.
    $src = $ImportFleet
    foreach ($n in 'Mode','Tenant','Connector','ForceReinstall','ForceUninstallAndReinstall','RemoveJava','Reapply','SkipJavaPatch','SkipDomainCheck','AllowPasswordsInEventLog','SshUser','SshKey','RemoteStageDir','Credential','RunAsCredential','Authentication','Parallel','ParallelTenants','ContinueOtherTenants','ExportCsv') {
        if ($script:Supplied.Contains($n)) { Say "[ignored] -$n has no effect with -ImportFleet." 'WARN' } }
    if ($Fleet -and $script:Supplied.Contains('FleetConfig')) { Say '[ignored] -Fleet: -FleetConfig names the file directly.' 'WARN' }
    if ($DryRun -and $script:Supplied.Contains('Yes')) { Say '[ignored] -Yes: -DryRun writes nothing, so there is nothing to confirm.' 'WARN' }
    if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { Stop-Run "Spreadsheet not found: $src" 'import' }
    $src = (Resolve-Path -LiteralPath $src).ProviderPath
    # where the fleet file goes: the same names a run would use, as a full path (the temporary file
    # is written with .NET, which does not know PowerShell's current folder)
    if ($FleetConfig) { $target = $FleetConfig; $why = '-FleetConfig' }
    elseif ($Fleet) { $target = Join-Path $script:Here "fleet.$Fleet.psd1"; $why = "-Fleet $Fleet" }
    else { $target = Join-Path $script:Here 'fleet.psd1'; $why = 'the default file' }
    $target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($target)
    if (Test-Path -LiteralPath $target -PathType Container) { Stop-Run "-FleetConfig names a folder: $target. Name the fleet file, for example $(Join-Path $target 'fleet.psd1'). Nothing was written." 'import' }
    $tdir = Split-Path -Parent $target
    if ($tdir -and -not (Test-Path -LiteralPath $tdir -PathType Container)) { Stop-Run "The folder for the fleet file does not exist: $tdir. Nothing was written." 'import' }
    # A run without -Fleet or -FleetConfig prefers fleet.<computer>.psd1 and fleet.<domain>.psd1 to
    # fleet.psd1, so the commands shown at the end must name the file written when one of those exists.
    $shadow = @()
    if (-not $FleetConfig -and -not $Fleet) {
        $dn = $null
        if ($IsWindows) { try { $dn = (Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).Domain } catch { } }
        if (-not $dn) { $dn = $env:USERDNSDOMAIN }
        $shadow = @(@("fleet.$([Environment]::MachineName).psd1", $(if ($dn) { "fleet.$dn.psd1" })) | Where-Object { $_ -and (Test-Path -LiteralPath (Join-Path $script:Here $_) -PathType Leaf) })
    }
    $exists = Test-Path -LiteralPath $target -PathType Leaf
    $top = $null
    if ($exists) {
        try { $old = Import-PowerShellDataFile -LiteralPath $target } catch { Stop-Run ("The fleet file $target exists but could not be read, so it is not replaced: " + $_.Exception.Message) 'import' }
        $top = [ordered]@{}
        $oldNames = @(@($old.Tenants) | ForEach-Object { [string]$_.Name } | Where-Object { $_ })
        $oldByName = @{}; foreach ($ot in @($old.Tenants)) { if ($ot.Name) { $oldByName[[string]$ot.Name] = $ot } }
        $carry = @(Get-FleetImportTopKeys)
        foreach ($k in $carry) { if ($old.ContainsKey($k)) { $top[$k] = $old[$k] } }
        $drop = @($old.Keys | Where-Object { $_ -notin @($carry + 'Tenants') })
        if ($drop.Count) { Say ("[note] The existing fleet file has setting(s) the tool does not use, which the new file leaves out: " + ($drop -join ', ')) 'WARN' }
    }
    $root = if ($top -and $top.StagingRoot) { [string]$top.StagingRoot } else { Split-Path -Parent $script:Here }
    if (-not (Test-Path -LiteralPath $root)) { $root = $null }

    $table = Read-FleetTable -Path $src
    $problems = [System.Collections.Generic.List[string]]::new(); $warnings = [System.Collections.Generic.List[string]]::new()
    foreach ($x in @($table.Problems)) { if ($x) { $problems.Add([string]$x) } }
    foreach ($x in @($table.Warnings)) { if ($x) { $warnings.Add([string]$x) } }
    $conv = $null
    if (-not $problems.Count) {
        $conv = ConvertFrom-FleetRows -Table $table -StagingRoot $root
        foreach ($x in @($conv.Problems)) { if ($x) { $problems.Add([string]$x) } }
        foreach ($x in @($conv.Warnings)) { if ($x) { $warnings.Add([string]$x) } }
    }
    $groups = @(if ($conv) { $conv.Tenants })
    $nConn = 0; foreach ($g in $groups) { $nConn += @($g.Connectors).Count }

    Write-UiSection ('IMPORT - fleet file from a spreadsheet' + $(if ($DryRun) { ' (DRY RUN)' } else { '' }))
    $line = { param([string]$Label, [string]$Value)
        foreach ($l in (Get-HangingLines -Text ('  {0,-11}: {1}' -f $Label, $Value) -Hang 15)) { Write-Host ($script:ui.Dim + $l + $script:ui.Reset) } }
    $how = [string]$table.Format; if ($table.Sheet) { $how += ", sheet '$($table.Sheet)'" + $(if ($table.SheetCount -gt 1) { " of $($table.SheetCount)" } else { '' }) }; if ($table.Delimiter) { $how += ", delimiter '" + $(if ($table.Delimiter -eq "`t") { 'tab' } else { [string]$table.Delimiter }) + "'" }; if ($table.Encoding) { $how += ", $($table.Encoding)" }
    & $line 'Spreadsheet' "$src  ($how)"
    & $line 'Fleet file' ("$target  (" + $(if ($exists) { "replaces the existing file, which is kept as a copy" } else { 'new file' }) + "; chosen by $why)")
    & $line 'Contents' ("{0} group(s), {1} connector(s)" -f $groups.Count, $nConn)
    foreach ($g in $groups) {
        Write-Host ''
        $o = Format-TenantOptions $g
        foreach ($l in (Get-HangingLines -Text ('  {0}  ({1})' -f $g.Name, ([string]$g.Services -replace 'Service(?=,|$)', '')) -Hang 4)) { Write-Host ($script:ui.Text + $l + $script:ui.Reset) }
        $files = @(foreach ($k in @(@('Installer','installer'), @('ConfigFile','config'), @('Pfx','pfx'), @('ServiceAccount','account'), @('Syslog','syslog'), @('TrustStore','trust'))) { if ($g[$k[0]]) { "$($k[1]) " + $(if ($k[0] -in 'Installer','ConfigFile','Pfx') { Split-Path ([string]$g[$k[0]]) -Leaf } else { [string]$g[$k[0]] }) } })
        if ($files.Count) { foreach ($l in (Get-HangingLines -Text ('    ' + ($files -join ' | ')) -Hang 6)) { Write-Host ($script:ui.Dim + $l + $script:ui.Reset) } }
        if ($o) { foreach ($l in (Get-HangingLines -Text ('    ' + $o) -Hang 6)) { Write-Host ($script:ui.Dim + $l + $script:ui.Reset) } }
        foreach ($c in @($g.Connectors)) { Write-Host ($script:ui.Text + '    ' + $c.Host + $(if ($c.SshUser) { "  (ssh as $($c.SshUser))" } else { '' }) + $script:ui.Reset) }
    }
    Write-UiBlank
    # files not there yet are one note, not one each
    $gapRx = '^not in the staging folder yet \(add it before a run\): '
    $gaps = @($warnings | Where-Object { $_ -match $gapRx } | ForEach-Object { $_ -replace $gapRx, '' })
    foreach ($w in @($warnings | Where-Object { $_ -notmatch $gapRx })) { Say "[note] $w" 'WARN' }
    if ($gaps.Count) { Say ("[note] Not in the staging folder yet (add them before a run):`n" + (($gaps | ForEach-Object { "  $_" }) -join "`n")) 'WARN' }
    if ($exists -and $groups.Count) {
        $gone = @($oldNames | Where-Object { $_ -notin @($groups | ForEach-Object { [string]$_.Name }) })
        if ($gone.Count) { Say ("[note] Replacing $(Split-Path -Leaf $target) removes $($gone.Count) group(s) the spreadsheet does not hold: " + ($gone -join ', ') + '. To keep them, add their rows to the sheet, or import into another file with -Fleet or -FleetConfig.') 'WARN' }
        # connectors of the current file that the sheet does not hold (a 'not reached' row deleted, say)
        $newHosts = @(foreach ($g in $groups) { foreach ($c in @($g.Connectors)) { ([string]$c.Host).ToLower() } })
        $lostHosts = @(foreach ($ot in @($old.Tenants)) { if ([string]$ot.Name -in $gone) { continue }; foreach ($c in @($ot.Connectors)) { if (([string]$c.Host).ToLower() -notin $newHosts) { "$($c.Host) ($($ot.Name))" } } })
        if ($lostHosts.Count) { Say ("[note] Replacing $(Split-Path -Leaf $target) removes $($lostHosts.Count) connector(s) the spreadsheet does not hold: " + ($lostHosts -join ', ') + '. To keep them, add their rows to the sheet.') 'WARN' }
        # settings a group has in the current file that the sheet leaves blank (ExpectVersionPrefix after
        # Discover, say); a group Discover split off as <name>-2 is compared with <name>
        foreach ($g in $groups) {
            $ot = $oldByName[[string]$g.Name]
            if (-not $ot -and [string]$g.Name -match '^(.+)-\d+$') { $ot = $oldByName[$Matches[1]] }
            if (-not $ot) { continue }
            $lost = @($ot.Keys | Where-Object { $_ -notin 'Name','Connectors' -and $null -ne $ot[$_] -and [string]$ot[$_] -ne '' -and -not ($ot[$_] -is [bool] -and -not $ot[$_]) -and -not $g.Contains($_) })
            if ($lost.Count) { Say ("[note] $($g.Name): the current fleet file sets " + ($lost -join ', ') + ', which the spreadsheet leaves blank, so the new file will not. Fill the column to keep it.') 'WARN' }
        }
    }
    if ($problems.Count) {
        Stop-Run ("The spreadsheet has $($problems.Count) problem(s). Nothing was written:`n" + (($problems | ForEach-Object { "  $_" }) -join "`n")) 'import'
    }
    if ($DryRun) {
        Say "Dry run: the spreadsheet is usable. Nothing was written. Without -DryRun this writes $target." 'OK'
        Write-AuditEntry -Outcome SUCCESS -Stage 'import-dryrun' -Rows $nConn -Detail "source=$(Split-Path $src -Leaf) target=$target"
        exit 0
    }
    if ($exists -and @($oldNames).Count -and -not $Yes) {
        $interactive = $true; try { if ([Console]::IsInputRedirected) { $interactive = $false } } catch { }
        if (-not $interactive) { Stop-Run 'Not interactive: add -Yes to confirm replacing the fleet file. Nothing was written.' 'import' }
        Write-UiWarn "This replaces $target. The current file is kept beside it as a dated copy."
        $a = Read-UiConfirm '  Type YES to continue'
        if ($a -cne 'YES') { Stop-Run 'Not confirmed. Nothing was written.' 'import' }
    }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $text = ConvertTo-FleetFileText -Tenants $groups -TopLevel $top -Source (Split-Path $src -Leaf) -Generator "$($script:Name) $($script:Version)" -Stamp (Get-Date -Format 'yyyy-MM-dd HH:mm')
    $backup = $null
    try {
        if ($exists) {
            # never replace an earlier copy (two imports in one second would otherwise share a name)
            $backup = "$target.bak-$stamp"; $n = 1
            while (Test-Path -LiteralPath $backup) { $backup = "$target.bak-$stamp-$n"; $n++ }
            [IO.File]::Copy($target, $backup, $false)
            if (-not (Test-Path -LiteralPath $backup -PathType Leaf)) { throw "the copy $backup was not made" }
        }
        # written beside the target first, then moved into place, so a failed write leaves the old file
        $tmp = "$target.importing"
        [IO.File]::WriteAllText($tmp, $text, [Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $tmp -Destination $target -Force -ErrorAction Stop
    } catch { Stop-Run ("The fleet file could not be written: " + $_.Exception.Message + $(if ($backup) { ". The previous file is unchanged or kept as $backup." } else { '' })) 'import' }
    # read it back: it must mean exactly what the spreadsheet said
    $diff = @()
    try { $back = Import-PowerShellDataFile -LiteralPath $target; $diff = @(Compare-FleetData -Tenants $groups -TopLevel $top -Actual $back) }
    catch { $diff = @("it cannot be read: " + $_.Exception.Message) }
    if ($diff.Count) {
        $msg = "The written fleet file does not read back as intended: " + ($diff -join '; ')
        if ($backup) { try { Copy-Item -LiteralPath $backup -Destination $target -Force -ErrorAction Stop; $msg += ". The previous file was put back (and is still kept as $backup)." } catch { $msg += ". The previous file is kept as $backup; put it back by hand." } }
        Stop-Run $msg 'import'
    }
    Say ("Fleet file written: $target ({0} group(s), {1} connector(s))." -f $groups.Count, $nConn) 'OK'
    if ($backup) { Say "The previous fleet file is kept as $backup." }
    Write-UiText 'Next, check it against the connectors (no connector setting is changed), then rehearse:'
    if ($shadow.Count) { Say ("[note] A run without -Fleet or -FleetConfig uses $($shadow[0]) beside this script, not the fleet.psd1 just written. Name the file as below, or rename it.") 'WARN' }
    $fl = if ($FleetConfig -or $shadow.Count) { " -FleetConfig '$target'" } elseif ($Fleet) { " -Fleet $Fleet" } else { '' }
    Write-UiCmd "pwsh ./$($script:Name)$fl -Mode Verify"
    if ($groups.Count) { Write-UiCmd "pwsh ./$($script:Name)$fl -Tenant $($groups[0].Name) -DryRun" }
    Write-AuditEntry -Outcome SUCCESS -Stage 'import' -Rows $nConn -Detail ("source=$(Split-Path $src -Leaf) target=$target" + $(if ($backup) { " backup=$(Split-Path $backup -Leaf)" } else { '' }))
    exit 0
}

function Invoke-FleetDiscover { param([string]$FleetFile, [string]$FleetWhy)
    # -Mode Discover: read existing connectors' settings over SSH into a draft spreadsheet. Read-only:
    # nothing is copied to or changed on the connectors.
    foreach ($exe in 'ssh') { if (-not (Get-Command $exe -ErrorAction SilentlyContinue)) { Stop-Run "$exe was not found on the PATH." 'precheck' } }
    if ($SshKey -and -not (Test-Path -LiteralPath $SshKey)) { Stop-Run "SSH key not found: $SshKey" 'precheck' }
    $allEntries = @($script:FleetData.Tenants)
    $entries = $allEntries
    if ($Tenant -and $Connector) { Say '[ignored] -Tenant: -Connector names the hosts to read. Each is still matched with its fleet entry, whatever group it is in.' 'WARN' }
    elseif ($Tenant) {
        $unknown = @($Tenant | Where-Object { $_ -notin $entries.Name }); if ($unknown) { Stop-Run ("Unknown tenant(s): " + ($unknown -join ', ')) 'fleet' }
        $entries = @($entries | Where-Object { $_.Name -in $Tenant })
    }
    # host -> fleet entry and connector (any entry), for the Group name and the comparison
    $known = @{}
    foreach ($t in $allEntries) { foreach ($c in @($t.Connectors)) { if (-not $known.ContainsKey(([string]$c.Host).ToLower())) { $known[([string]$c.Host).ToLower()] = @{ Entry = $t; Conn = $c } } } }
    $targets = [System.Collections.Generic.List[object]]::new()
    if ($Connector) { foreach ($h in $Connector) { $k = $known[$h.ToLower()]; $targets.Add([pscustomobject]@{ Host = $h; Entry = $(if ($k) { $k.Entry } else { $null }); FleetUser = $(if ($k) { [string]$k.Conn.SshUser } else { '' }) }) } }
    else { foreach ($t in $entries) { foreach ($c in @($t.Connectors)) { $targets.Add([pscustomobject]@{ Host = [string]$c.Host; Entry = $t; FleetUser = [string]$c.SshUser }) } } }
    if (-not $targets.Count) { Stop-Run 'No connectors to discover. Name them with -Connector, or check -Tenant against the fleet file.' 'fleet' }
    $draftName = "fleet.discovered_{0}.csv" -f (Get-Date -Format 'yyyyMMdd_HHmmss')
    if ($ExportCsv) {
        $out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ExportCsv)
        # a folder (existing, or written with a trailing slash) gets a dated file name in it
        if ((Test-Path -LiteralPath $out -PathType Container) -or $ExportCsv.EndsWith('/') -or $ExportCsv.EndsWith('\') -or (-not (Test-Path -LiteralPath $out) -and -not [IO.Path]::GetExtension($out))) { $out = Join-Path $out $draftName }
    }
    else { $out = Join-Path $script:Here $draftName }
    if (Test-Path -LiteralPath $out) { Stop-Run "The output file already exists and is not overwritten: $out. Name another with -ExportCsv." 'discover' }
    $od = Split-Path -Parent $out
    if ($od -and -not (Test-Path -LiteralPath $od -PathType Container)) {
        try { $null = New-Item -ItemType Directory -Path $od -Force -ErrorAction Stop } catch { Stop-Run "The folder for the draft spreadsheet could not be made: $od ($($_.Exception.Message)). Nothing was read." 'discover' } }

    Write-UiSection 'PLAN - mode Discover (read-only)'
    $line = { param([string]$Label, [string]$Value)
        foreach ($l in (Get-HangingLines -Text ('  {0,-10}: {1}' -f $Label, $Value) -Hang 14)) { Write-Host ($script:ui.Dim + $l + $script:ui.Reset) } }
    & $line 'Fleet file' $(if ($FleetFile) { "$(Split-Path $FleetFile -Leaf)  (chosen by $FleetWhy)" } else { $FleetWhy })
    & $line 'Reads' 'version, services, service account, syslog, ports, proxy, install folder, FIPS mode, tenant and the Kerberos certificate served. Nothing is copied to or changed on the connectors.'
    & $line 'Writes' $out
    Write-Host ''
    foreach ($x in $targets) { Write-Host ($script:ui.Text + ('  {0,-14} {1}' -f $(if ($x.Entry) { $x.Entry.Name } else { '(new)' }), $x.Host) + $script:ui.Reset) }
    Write-UiBlank

    $results = [System.Collections.Generic.List[object]]::new(); $bad = 0
    foreach ($x in $targets) {
        $u = if ($SshUser) { $SshUser } elseif ($x.FleetUser) { $x.FleetUser } else { 'administrator' }
        Add-AuditAccount 'ssh' $u
        $r = Invoke-ConnectorDiscovery -Conn ([pscustomobject]@{ Host = $x.Host; SshUser = $u })
        $results.Add([pscustomobject]@{ Host = $x.Host; SshUser = $(if ($SshUser) { $SshUser } else { $x.FleetUser }); Ok = $r.Ok; Data = $r.Data; Error = $r.Error; Entry = $x.Entry })
        if ($r.Ok -and $r.Data) {
            $d = $r.Data
            $svc = @(@($d.Services) | ForEach-Object { ([string]$_.Key) -replace 'Service$', '' }) -join ','
            $tenantHost = ''; try { if ($d.Properties.TENANT_URL) { $tenantHost = ([uri][string]$d.Properties.TENANT_URL).Host } } catch { }
            $acct = [string]$d.Registry.IS_NET_API_LOGON_USERNAME
            # 1.7.0: as the draft's notes, for the earlier generation and when no connector product is there
            $legacyD = @(@($d.Legacy) | Where-Object { $null -ne $_ }); $unknownD = @(@($d.Unknown) | Where-Object { $null -ne $_ })
            $leftD = @(@(@($d.Services) + @($d.OtherServices)) | Where-Object { $null -ne $_ -and [string]$_.Name } | ForEach-Object { [string]$_.Name })
            $parts = @(if ($d.InstalledVersion) { "v$($d.InstalledVersion)" + $(if ([string]$d.Generation -eq 'earlier' -and [string]$d.ProductName) { " ($($d.ProductName))" } else { '' }) }
                if ($svc) { $svc } elseif (-not $d.InstalledVersion -and $legacyD.Count) { "$($legacyD[0].Name) $($legacyD[0].Version) found: another product, not a connector this tool upgrades" } elseif (-not ($unknownD.Count -or $leftD.Count)) { 'no Access Connector found' })
            if (-not $d.InstalledVersion -and $unknownD.Count) { $parts += "a connector-like product this tool does not know is installed: $($unknownD[0].Name) $($unknownD[0].Version)" }
            if (-not $d.InstalledVersion -and $leftD.Count) { $parts += 'connector services are registered but no connector product: ' + ($leftD -join ', ') }
            if ($tenantHost) { $parts += "tenant $tenantHost" }; if ($acct) { $parts += "account $acct" }
            $errs = @(@($d.Errors) | Where-Object { $_ })
            if ($errs.Count) { Say ("{0}`n{1}`nnot read: {2}" -f $x.Host, ($parts -join ' | '), ($errs -join ' / ')) 'WARN' }
            else { Say ("{0}`n{1}" -f $x.Host, ($parts -join ' | ')) 'OK' }
        } else {
            $bad++
            $why = if ($r.Error) { [string]$r.Error } else { 'no result' }
            Write-ErrorEntry (Add-SshHint "$($x.Host): not reached: $why" (Get-SshHint -Reason $why -User $u -HostName $x.Host -KeyFile $SshKey)) 'discover'
        }
    }
    $root = $script:StagingRoot
    $rows = @(ConvertTo-DiscoveredRows -Results $results -StagingRoot $root -SshUser $SshUser)
    # the fleet file in use already names the patch folder: that note has nothing to ask
    if ($script:FleetData.JavaPatchDir) { foreach ($rw in $rows) { $rw['Notes'] = ((@(([string]$rw['Notes']) -split '; ') | Where-Object { $_ -notlike 'Java4Shell patch flag present*' }) -join '; ') } }
    try { $null = Export-DiscoveredCsv -Rows $rows -Path $out } catch { Stop-Run ("The spreadsheet could not be written: " + $_.Exception.Message) 'discover' }
    $todo = @($rows | Where-Object { -not $_['Group'] -or [string]$_['Notes'] -match '(^|; )fill: ' }).Count
    Write-UiSection 'DRAFT SPREADSHEET'
    Write-UiText "Written: $out"
    Write-UiText ("{0} row(s); {1} need values filled in (see the Notes column). It holds site details but no passwords: keep it out of version control and share it as you would the fleet file." -f $rows.Count, $todo)
    Write-UiText 'Next: open it in Excel, fill the blanks (Installer, ConfigFile and Pfx when they could not be matched), check the Group names, then check it and write the fleet file:'
    $shown = if ((Split-Path -Parent $out) -eq $script:Here) { './' + (Split-Path -Leaf $out) } else { $out }
    if ($shown -match '\s') { $shown = "'$shown'" }
    # write back into the fleet file the hosts came from
    $readHosts = @($targets | ForEach-Object { ([string]$_.Host).ToLower() })
    $leftOut = @(foreach ($t in $allEntries) { foreach ($c in @($t.Connectors)) { if (([string]$c.Host).ToLower() -notin $readHosts) { $c.Host } } })
    $partial = $FleetFile -and $leftOut.Count
    if ($partial) {
        # only some of the fleet file was read: importing into it would drop every group not in the
        # draft. So the draft goes to a new file, started here with the original's top-level settings
        # (staging root, patch folder ...) and no groups; the import carries those settings over.
        $srcFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($FleetFile)
        $newFile = Join-Path (Split-Path -Parent $srcFull) ("fleet.discovered_{0}.psd1" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
        $topKeys = [ordered]@{}; foreach ($k in @(Get-FleetImportTopKeys)) { if ($script:FleetData.ContainsKey($k)) { $topKeys[$k] = $script:FleetData[$k] } }
        try {
            $skel = ConvertTo-FleetFileText -Tenants @() -TopLevel $topKeys -Source (Split-Path -Leaf $srcFull) -Generator "$($script:Name) $($script:Version)" -Stamp (Get-Date -Format 'yyyy-MM-dd HH:mm')
            [IO.File]::WriteAllText($newFile, $skel, [Text.UTF8Encoding]::new($false))
            $null = Import-PowerShellDataFile -LiteralPath $newFile
        } catch { Stop-Run ("The new fleet file for this draft could not be started: $newFile ($($_.Exception.Message)). The draft is written: $out") 'discover' }
        Write-UiWarn ("Only part of $(Split-Path -Leaf $FleetFile) was read ($($leftOut.Count) of its connectors left out), so the commands below import this draft into a new fleet file, $(Split-Path -Leaf $newFile), which holds the original's top-level settings and no groups yet. Importing it into $(Split-Path -Leaf $FleetFile) would replace that whole file and drop the groups the draft does not hold.")
        $fl = " -FleetConfig '$newFile'"
    }
    elseif ($Fleet -and -not $script:Supplied.Contains('FleetConfig')) { $fl = " -Fleet $Fleet" }
    elseif ($FleetFile) { $fl = " -FleetConfig '$($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($FleetFile))'" }
    else { $fl = '' }
    Write-UiCmd "pwsh ./$($script:Name) -ImportFleet $shown$fl -DryRun"
    Write-UiCmd "pwsh ./$($script:Name) -ImportFleet $shown$fl"
    Write-AuditEntry -Outcome $(if ($bad) { 'FAILED' } else { 'SUCCESS' }) -Stage 'discover' -Rows $targets.Count -Detail ("notReached=$bad output=$(Split-Path $out -Leaf)")
    exit ([int]($bad -gt 0))
}

# ====================================================================== main
Initialize-UiStyle
Show-LaunchNotice
# PowerShell 7 or later, before anything else (help included). Windows PowerShell 5.1 lacks what
# this script uses to run ssh and to tell the platforms apart. The logs are resolved for it first,
# so that this refusal is in the audit and error logs too.
if ($PSVersionTable.PSVersion.Major -lt 7) {
    try {
        $script:AuditPath = Resolve-LogPath -Value $AuditLog -DefaultName 'connector-fleet-audit.log'
        $script:ErrorPath = Resolve-LogPath -Value $ErrorLog -DefaultName 'connector-fleet-errors.log'
    } catch { }
    Stop-Run ("This script needs PowerShell 7 or later (pwsh). It was started in PowerShell $($PSVersionTable.PSVersion). Install PowerShell 7 and run it with pwsh, for example: pwsh -File .\$($script:Name) -Help") 'precheck'
}
if ($Help) { Show-Help; return }

# The rest of the run is inside this try (not indented, to keep the body as it was). An error that
# nothing below handles is shown and written to both logs (the catch at the end of this file), and
# a run stopped by Ctrl+C still gets its audit line (the finally). Planned exits pass through.
try {
$script:Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:AuditPath = Resolve-LogPath -Value $AuditLog -DefaultName 'connector-fleet-audit.log'
$script:ErrorPath = Resolve-LogPath -Value $ErrorLog -DefaultName 'connector-fleet-errors.log'
$script:HashCache = @{}

# -Mode and -Authentication: checked here rather than at binding (the param block), so a wrong value
# is refused after the notice, with an error-log and an audit entry.
$canon = @($script:ModeNames | Where-Object { $_ -eq $Mode })
if (-not $canon.Count) { Stop-Run ("-Mode $Mode is not a mode. Use one of: " + ($script:ModeNames -join ', ') + '. Nothing was contacted.') 'args' }
$Mode = $canon[0]
$canon = @($script:AuthNames | Where-Object { $_ -eq $Authentication })
if (-not $canon.Count) { Stop-Run ("-Authentication $Authentication is not one of: " + ($script:AuthNames -join ', ') + '. Nothing was contacted.') 'args' }
$Authentication = $canon[0]
# -RemoveJava acts only in the uninstall -ForceUninstallAndReinstall makes (1.7.0): alone it stops
# every mode, -ImportFleet included, before anything is read or contacted.
if ($RemoveJava -and -not $ForceUninstallAndReinstall) { Stop-Run 'STOP  -RemoveJava is only valid together with -ForceUninstallAndReinstall. Nothing was contacted.' 'args' }

# A spreadsheet to turn into a fleet file: no connector is contacted, nothing else runs.
if ($script:Supplied.Contains('ImportFleet')) {
    if ([string]::IsNullOrWhiteSpace($ImportFleet)) { Stop-Run '-ImportFleet needs the name of a spreadsheet file (.xlsx, .csv, .txt or .tsv).' 'import' }
    Invoke-FleetImport
}
if ($script:Supplied.Contains('ExportCsv') -and [string]::IsNullOrWhiteSpace($ExportCsv)) { Stop-Run '-ExportCsv needs a file name.' 'precheck' }
# The commands that start the helper over SSH name the staging folder without quotes, and the
# folder step puts it in single quotes, so a space or a quote would let the files be copied and
# then the helper not start. Only a plain local path is taken, before anything is contacted.
if ($Mode -ne 'Discover') {
    $givenStageDir = $RemoteStageDir
    $RemoteStageDir = ([string]$RemoteStageDir).TrimEnd('\')
    if ($RemoteStageDir -notmatch '^[A-Za-z]:(\\[A-Za-z0-9._-]+)+$' -or $RemoteStageDir -match '\\\.+(\\|$)') {
        Stop-Run "-RemoteStageDir must be a full path on the connector's own drive, such as C:\ProgramData\AccessConnectorUpdate, with folder names of letters, digits, dot, dash and underscore only (no spaces or quotes). Given: $givenStageDir" 'precheck' }
}

$fleetWhy = '-FleetConfig'
if (-not $FleetConfig) {
    $cands = [System.Collections.Generic.List[object]]::new()
    if ($Fleet) { $cands.Add(@("fleet.$Fleet.psd1", "-Fleet $Fleet")) }
    else {
        $hn = [Environment]::MachineName
        $dn = $null
        if ($IsWindows) { try { $dn = (Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).Domain } catch { } }
        if (-not $dn) { $dn = $env:USERDNSDOMAIN }
        $cands.Add(@("fleet.$hn.psd1", "this computer's name, $hn"))
        if ($dn) { $cands.Add(@("fleet.$dn.psd1", "this computer's domain, $dn")) }
        $cands.Add(@('fleet.psd1', 'the default file'))
    }
    foreach ($c in $cands) { $fp = Join-Path $script:Here $c[0]; if (Test-Path -LiteralPath $fp -PathType Leaf) { $FleetConfig = $fp; $fleetWhy = $c[1]; break } }
    # Discovery of hosts named with -Connector needs no fleet file yet: it is how a first one is made.
    if (-not $FleetConfig -and -not ($Mode -eq 'Discover' -and $Connector -and -not $Fleet)) { Stop-Run ("No fleet file found in $($script:Here). Looked for: " + (($cands | ForEach-Object { $_[0] }) -join ', ')) 'precheck' }
}
if ($FleetConfig -and -not (Test-Path -LiteralPath $FleetConfig -PathType Leaf)) { Stop-Run "Fleet file not found: $FleetConfig" 'precheck' }

# ---- switch dependencies and conflicts (silent when clean)
$warn = [System.Collections.Generic.List[string]]::new()
if ($Mode -notin 'WinRM','RepairKeytab') { foreach ($n in 'Credential','Authentication') { if ($script:Supplied.Contains($n)) { $warn.Add("[ignored] -$n applies only to -Mode WinRM.") } } }
if ($Mode -ne 'RepairCertificate' -and $script:Supplied.Contains('Reapply')) { $warn.Add('[ignored] -Reapply applies only to -Mode RepairCertificate.') }
if ($Mode -eq 'RepairCertificate') { foreach ($n in 'ForceReinstall','ForceUninstallAndReinstall','RemoveJava','SkipJavaPatch','SkipDomainCheck','Parallel','ParallelTenants','RunAsCredential') { if ($script:Supplied.Contains($n)) { $warn.Add("[ignored] -$n has no effect with -Mode RepairCertificate.") } } }
if ($Mode -eq 'RepairKeytab') { foreach ($n in 'ForceReinstall','ForceUninstallAndReinstall','RemoveJava','SkipJavaPatch','SkipDomainCheck','Parallel','ParallelTenants','Credential','Authentication') { if ($script:Supplied.Contains($n)) { $warn.Add("[ignored] -$n has no effect with -Mode RepairKeytab.") } } }
if ($Mode -eq 'WinRM')  { foreach ($n in 'SshUser','SshKey') { if ($script:Supplied.Contains($n)) { $warn.Add("[ignored] -$n applies only to SSH, Stage and Verify modes.") } } }
if ($Mode -in 'Verify','Stage') { if ($script:Supplied.Contains('RunAsCredential')) { $warn.Add("[ignored] -RunAsCredential has no effect with -Mode $Mode.") } }
# Only an upgrade can skip the run-as task (RepairKeytab always uses it and ignores -SkipDomainCheck,
# which the RepairKeytab line above names; the other modes name -RunAsCredential themselves).
if (($Mode -in 'SSH','WinRM') -and $script:Supplied.Contains('RunAsCredential')) {
    if ($SkipDomainCheck) { $warn.Add('[ignored] -RunAsCredential: -SkipDomainCheck upgrades from the remote sign-in directly.') }
    elseif ($Mode -eq 'WinRM' -and $Authentication -eq 'CredSSP') { $warn.Add('[ignored] -RunAsCredential: with -Authentication CredSSP the upgrade runs in the WinRM session itself, not as a task.') }
}
if ($DryRun -and ($Mode -in 'SSH','WinRM','RepairKeytab','RepairCertificate') -and $script:Supplied.Contains('Yes')) { $warn.Add('[ignored] -Yes: a dry run asks no confirmation.') }
if ($Mode -eq 'Verify') { foreach ($n in 'DryRun','ForceReinstall','ForceUninstallAndReinstall','RemoveJava','SkipJavaPatch','SkipDomainCheck','AllowPasswordsInEventLog','Yes','ContinueOtherTenants') { if ($script:Supplied.Contains($n)) { $warn.Add("[ignored] -$n has no effect with -Mode Verify.") } } }
if ($Mode -eq 'Stage')  { foreach ($n in 'Yes','ContinueOtherTenants') { if ($script:Supplied.Contains($n)) { $warn.Add("[ignored] -$n has no effect with -Mode Stage.") } }
    if ($DryRun) { $warn.Add('[note] -DryRun with -Mode Stage writes a dry-run job; Run-Upgrade.cmd will then only pre-flight.') } }
if ($Mode -in 'Verify','Stage') { foreach ($n in 'Parallel','ParallelTenants') { if ($script:Supplied.Contains($n)) { $warn.Add("[ignored] -$n has no effect with -Mode $Mode.") } } }
if ($Fleet -and $script:Supplied.Contains('FleetConfig')) { $warn.Add('[ignored] -Fleet: -FleetConfig names the file directly.') }
if ($Parallel -and $ParallelTenants) { $warn.Add('[ignored] -ParallelTenants: -Parallel already runs every selected connector at once.') }
# (not in the repair modes, which ignore -Parallel, run one connector at a time and so honour
# -ContinueOtherTenants: the line above names -Parallel as ignored there)
if ($Parallel -and $ContinueOtherTenants -and $Mode -notin 'RepairKeytab','RepairCertificate') { $warn.Add('[ignored] -ContinueOtherTenants: with -Parallel everything starts together, so there is nothing left to stop; a WinRM sign-in that a connector refuses, or a domain admin account that cannot start the task, stops every connector not yet started.') }
if ($DryRun -and $ForceReinstall) { $warn.Add('[note] -ForceReinstall with -DryRun only changes the planned action shown; nothing is uninstalled.') }
if ($Mode -eq 'Discover') { foreach ($n in 'DryRun','ForceReinstall','ForceUninstallAndReinstall','RemoveJava','SkipJavaPatch','SkipDomainCheck','AllowPasswordsInEventLog','Yes','ContinueOtherTenants','Parallel','ParallelTenants','RunAsCredential','RemoteStageDir') { if ($script:Supplied.Contains($n)) { $warn.Add("[ignored] -$n has no effect with -Mode Discover.") } } }
if ($Mode -ne 'Discover' -and $script:Supplied.Contains('ExportCsv')) { $warn.Add('[ignored] -ExportCsv applies only to -Mode Discover.') }
if ($Mode -ne 'Discover' -and ($RemoteStageDir -split '\\')[-1] -ne 'AccessConnectorUpdate') { $warn.Add("[note] -RemoteStageDir: only a folder named AccessConnectorUpdate is locked to Administrators and SYSTEM, so $RemoteStageDir keeps the permissions it inherits. Make sure only administrators can read or change it.") }
if ($SkipJavaPatch -and -not $DryRun -and $Mode -notin 'Verify','Discover') { $warn.Add('[note] -SkipJavaPatch: an upgrade may reset the service XML files, leaving the connector without the Java4Shell patch.') }
# -ForceUninstallAndReinstall (1.7.0): its STOPs before any line above is said, joined into one;
# then what it means with the other switches given (SSH and WinRM)
$routeStops = [System.Collections.Generic.List[string]]::new()
if ($ForceUninstallAndReinstall -and $Mode -in 'SSH','WinRM') {
    if ($Parallel -or $ParallelTenants) { $routeStops.Add('STOP  -ForceUninstallAndReinstall cannot be used with -Parallel or -ParallelTenants: connectors are uninstalled and installed one at a time. Nothing was contacted.') }
    if (-not (Test-Path -LiteralPath (Join-Path $script:Here 'upgrade-paths.psd1') -PathType Leaf)) { $routeStops.Add('STOP  -ForceUninstallAndReinstall needs the path data file upgrade-paths.psd1 beside this script. Nothing was contacted.') }
}
if ($ForceUninstallAndReinstall -and $Mode -eq 'Stage') { $routeStops.Add('STOP  -ForceUninstallAndReinstall is not offered with -Mode Stage: a staged job is not confirmed and the connector is not read first. Use -Mode SSH or -Mode WinRM. Nothing was contacted.') }
if ($routeStops.Count) { Stop-Run ($routeStops -join "`n") 'args' }
if ($Mode -in 'SSH','WinRM') {
    if ($ForceUninstallAndReinstall -and $DryRun) { $warn.Add('[note] -ForceUninstallAndReinstall with -DryRun only changes the route shown; nothing is uninstalled.') }
    if ($RemoveJava -and $DryRun) { $warn.Add('[note] -RemoveJava with -DryRun: the Java entries that would be uninstalled are listed; nothing is uninstalled.') }
    if ($ForceUninstallAndReinstall -and $ForceReinstall) { $warn.Add('[note] -ForceUninstallAndReinstall and -ForceReinstall: the first acts on connectors older than the installer, the second on connectors already on its version. -RemoveJava acts only with the first.') }
    if ($ForceUninstallAndReinstall -and $SkipJavaPatch) { $warn.Add('[note] -SkipJavaPatch with -ForceUninstallAndReinstall: the fresh installation will not have the hotfix.') }
    if ($ForceUninstallAndReinstall -and $Yes -and -not $DryRun) { $warn.Add('[note] -Yes with -ForceUninstallAndReinstall: the uninstall is not asked about again. Read ROUTE of a dry run first.') }
    if ($ForceUninstallAndReinstall -and $ContinueOtherTenants) { $warn.Add('[note] -ContinueOtherTenants with -ForceUninstallAndReinstall: after a stop in one tenant the run goes on to uninstall in the next.') }
}
foreach ($w in $warn) { Say $w 'WARN' }

# ---- the supported upgrade paths (1.7.0): upgrade-paths.psd1 beside this script, read once for the
# modes that install or report (a fault in it stops the run here); every audit line from here on
# says which data was in force
if ($Mode -in 'SSH','WinRM','Stage','Verify') {
    $script:PathData = Read-UpgradePaths
    if ($script:PathData) { $script:PathsAudit = "paths=$($script:PathData.ReadNewest)/$($script:PathData.Sha12)" }
    else {
        $script:PathsAudit = 'paths=none'
        if ($Mode -eq 'Verify') { Say '[note] No path data file beside this script (upgrade-paths.psd1): Verify shows no upgrade path.' 'WARN' }
        else { Say '[note] No path data file beside this script (upgrade-paths.psd1): upgrade paths are not checked, and the hotfix is applied after every install of the current generation (never on the earlier generation), as in earlier releases of this tool.' 'WARN' }
    }
}

# ---- load and validate the fleet
if ($FleetConfig) { try { $script:FleetData = Import-PowerShellDataFile -LiteralPath $FleetConfig } catch { Stop-Run ("Fleet file could not be read: " + $_.Exception.Message) 'fleet' } }
else { $script:FleetData = @{ Tenants = @() }; $fleetWhy = 'none: hosts named with -Connector' }
# Each entry needs a Name of its own (Get-FleetNameProblems). A run keeps the passwords, the
# accounts, the checks of the settings and files and the stop after a failure by Name
# ($planTenants, $secrets, $runAs, $haltedTenants): two entries of one Name would share the
# passwords, the accounts and the stop, and only the first one's settings and files would be
# checked and shown (in Stage too, which asks no password and does not stop after a failure). So
# the fleet file is refused before the plan, any prompt or any connection, in every mode that acts
# on the groups (a hand-written file; -ImportFleet does not write one).
# Verify and Discover read each connector with its own entry (Verify judges it by that entry;
# Discover takes its Group name from it, and the draft joins two entries of one Name only where
# their settings are the same), so there it is a note. Then spaces around each Name are taken
# off, as -Tenant takes them off what it is given.
$nameProblems = @(Get-FleetNameProblems @($script:FleetData.Tenants))
if ($nameProblems.Count) {
    $nameRule = 'Each fleet entry needs a Name of its own. Names are compared without regard to letter case and to spaces before or after them.'
    $nameList = ($nameProblems | ForEach-Object { "  $_" }) -join "`n"
    $refusers = 'SSH, WinRM, Stage and the repair modes refuse this fleet file'
    if ($Mode -eq 'Verify') { Say ("[note] $nameRule Verify reads each connector with its own entry, so its report is not changed by this; $refusers`:`n" + $nameList) 'WARN' }
    elseif ($Mode -eq 'Discover') { Say ("[note] $nameRule Discover reads each connector with its own entry; in the draft, entries of one Name become one Group when their settings are the same, and otherwise one of them gets a Group name of its own (the name with -2 added); $refusers`:`n" + $nameList) 'WARN' }
    else { Stop-Run ("$nameRule A run keeps the passwords, the accounts, the checks of the settings and files, and the stop after a failure by Name, so two entries of one Name would be mixed. Nothing was contacted:`n" + $nameList) 'fleet' }
}
foreach ($e in @($script:FleetData.Tenants)) { if ($e -is [System.Collections.IDictionary] -and $e['Name'] -is [string]) { $e['Name'] = $e['Name'].Trim() } }
$script:StagingRoot = if ($script:FleetData.StagingRoot) { $script:FleetData.StagingRoot } else { Split-Path -Parent $script:Here }
$centralLog = if ($script:FleetData.CentralLogRoot) { $script:FleetData.CentralLogRoot } else { Join-Path $script:Here 'FleetLogs' }
if (-not [IO.Path]::IsPathRooted($centralLog) -and $centralLog -notmatch '^\\\\') { $centralLog = Join-Path $script:StagingRoot $centralLog }
if (-not (Test-Path -LiteralPath $script:StagingRoot)) { Stop-Run "Staging root not found: $($script:StagingRoot)" 'fleet' }
# StepInstallers (1.7.0): installers of in-between versions, a top-level key of the fleet file. SSH
# and WinRM use them, only with the path data; Stage says it does not; Verify, Discover and the
# repair modes pass them over.
$stepsNamed = ($script:FleetData -is [System.Collections.IDictionary]) -and $script:FleetData.Contains('StepInstallers') -and ($null -ne $script:FleetData['StepInstallers'])
if ($stepsNamed -and $Mode -in 'SSH','WinRM') {
    if (-not $script:PathData) { Stop-Run 'STOP  StepInstallers needs the path data file upgrade-paths.psd1 beside this script. Nothing was contacted.' 'args' }
    $stepList = Get-StepInstallerList -Value $script:FleetData['StepInstallers'] -Data $script:PathData.Data
    if (@($stepList.Problems).Count) { Stop-Run ("StepInstallers in the fleet file cannot be used. Nothing was contacted:`n" + ((@($stepList.Problems) | ForEach-Object { "  $_" }) -join "`n")) 'fleet' }
    foreach ($sn in @($stepList.Notes)) { Say $sn 'WARN' }
    $script:Steps = @($stepList.Items)
    if ($Mode -eq 'WinRM' -and $Parallel) { Say '[note] StepInstallers is not used with -Parallel: an in-between step is not taken with every connector started at once. A connector without a listed direct upgrade to its group''s installer is refused there, with nothing changed.' 'WARN' }
}
elseif ($stepsNamed -and $Mode -eq 'Stage') { Say '[note] StepInstallers is not used with -Mode Stage: the staged job holds the group''s installer only.' 'WARN' }

# Read the settings of existing connectors into a draft spreadsheet; nothing else runs.
if ($Mode -eq 'Discover') { Invoke-FleetDiscover -FleetFile $FleetConfig -FleetWhy $fleetWhy }

$tenants = @($script:FleetData.Tenants)
if ($Tenant) { $unknown = @($Tenant | Where-Object { $_ -notin $tenants.Name }); if ($unknown) { Stop-Run ("Unknown tenant(s): " + ($unknown -join ', ')) 'fleet' }
    $tenants = @($tenants | Where-Object { $_.Name -in $Tenant }) }
$plan = [System.Collections.Generic.List[object]]::new()
foreach ($t in $tenants) {
    foreach ($c in @($t.Connectors)) {
        if ($Connector -and $c.Host -notin $Connector) { continue }
        $u = if ($SshUser) { $SshUser } elseif ($c.SshUser) { $c.SshUser } else { 'administrator' }
        $plan.Add([pscustomobject]@{ Tenant = $t; Host = $c.Host; SshUser = $u })
    }
}
# A -Connector host that selects nothing (a typo, or a host of a group -Tenant leaves out) stops the
# run, as an unknown -Tenant does. Otherwise the others would run and exit 0, and that host would be
# left out without a word.
if ($Connector) {
    $groupsOf = @{}   # host -> every fleet group that lists it; keys compare without regard to case, as -notin does
    foreach ($ft in @($script:FleetData.Tenants)) { foreach ($fc in @($ft.Connectors)) { if ($fc.Host) {
        $k = [string]$fc.Host
        if (-not $groupsOf.ContainsKey($k)) { $groupsOf[$k] = [System.Collections.Generic.List[string]]::new() }
        if ($groupsOf[$k] -notcontains [string]$ft.Name) { $groupsOf[$k].Add([string]$ft.Name) } } } }
    $seen = @{}   # a host named twice, in any upper and lower case, is reported once
    $badHosts = @(foreach ($ch in $Connector) {
        if ($seen.ContainsKey($ch)) { continue }
        $seen[$ch] = $true
        if (-not $groupsOf.ContainsKey($ch)) { "$ch (not in the fleet file in use)" }
        elseif ($ch -notin @($plan.Host)) {
            $g = @($groupsOf[$ch])
            $gs = if ($g.Count -gt 1) { ($g[0..($g.Count - 2)] -join ', ') + ' and ' + $g[-1] } else { $g[0] }
            "$ch (in $gs, which -Tenant leaves out)" } })
    if ($badHosts.Count) { Stop-Run ('Unknown connector(s): ' + ($badHosts -join '; ') + '. Name each by its Host value in the fleet file. Nothing was contacted.') 'fleet' }
}
# The groups a repair mode leaves out, for its note. With -Connector, each with the hosts named there that
# go with it, so that a host named on the command line is never left out without its own name.
$leftOutText = { param([string[]]$Names)
    if (-not $Connector) { return ($Names -join ', ') }
    (@(foreach ($n in $Names) { "$n (" + (@($plan | Where-Object { $_.Tenant.Name -eq $n } | ForEach-Object { $_.Host }) -join ', ') + ')' }) -join '; ') }
# One entry per selected tenant, in fleet order. (Select-Object -Unique cannot compare hashtables.)
$planTenants = [System.Collections.Generic.List[object]]::new()
foreach ($x in $plan) { if ($planTenants.Name -notcontains $x.Tenant.Name) { $planTenants.Add($x.Tenant) } }
if ($Mode -eq 'RepairKeytab') {
    # only connectors that have the Kerberos service
    $skipped = @($planTenants | Where-Object { $_.Services -notmatch 'KerberosAuthService' } | ForEach-Object { $_.Name })
    if ($skipped.Count) { Say ("[note] No Kerberos service, left out: " + (& $leftOutText $skipped)) 'WARN' }
    $keep = @($plan | Where-Object { $_.Tenant.Services -match 'KerberosAuthService' })
    $plan.Clear(); foreach ($x in $keep) { $plan.Add($x) }
    $keepT = @($planTenants | Where-Object { $_.Services -match 'KerberosAuthService' })
    $planTenants.Clear(); foreach ($x in $keepT) { $planTenants.Add($x) }
    if (-not (Test-Path -LiteralPath (Join-Path $script:Here 'Invoke-ConnectorUpgradeLocal.ps1'))) { Stop-Run 'Invoke-ConnectorUpgradeLocal.ps1 was not found beside this script.' 'fleet' }
}
if ($Mode -eq 'RepairCertificate') {
    # only connectors that have the Kerberos service and a PFX to put on it
    $want = { param($t) ($t.Services -match 'KerberosAuthService') -and $t.Pfx }
    $skipped = @($planTenants | Where-Object { -not (& $want $_) } | ForEach-Object { $_.Name })
    if ($skipped.Count) { Say ("[note] No Kerberos service or no Pfx in the fleet file, left out: " + (& $leftOutText $skipped)) 'WARN' }
    $keep = @($plan | Where-Object { & $want $_.Tenant })
    $plan.Clear(); foreach ($x in $keep) { $plan.Add($x) }
    $keepT = @($planTenants | Where-Object { & $want $_ })
    $planTenants.Clear(); foreach ($x in $keepT) { $planTenants.Add($x) }
    if (-not (Test-Path -LiteralPath (Join-Path $script:Here 'Invoke-ConnectorUpgradeLocal.ps1'))) { Stop-Run 'Invoke-ConnectorUpgradeLocal.ps1 was not found beside this script.' 'fleet' }
    foreach ($t in $planTenants) { if ((Split-Path ([string]$t.Pfx) -Leaf) -notmatch '^[A-Za-z0-9._-]+$') { Stop-Run "The PFX file name for $($t.Name) may hold only letters, digits, dot, dash and underscore for this mode." 'fleet' } }
}
if ($plan.Count -eq 0) { Stop-Run 'No connectors selected. Check -Tenant / -Connector against the fleet file.' 'fleet' }
# A connector listed twice among the selected entries would be done once for each listing, with
# that entry's settings. Two of those runs can be at the same moment, sharing its staging folder
# and job.json: with -Parallel (one batch), and with -ParallelTenants when the listings hold the
# same place in two entries (batch i is the i-th connector of each entry). -ImportFleet refuses
# such a fleet; so does a run, before anything is contacted. Verify only reads, so there it is a
# note. The repair modes have already left out the entries they do not repair, so a host is
# refused there only when both listings are kept. Names are compared as written, ignoring case,
# as -Connector compares them.
$twice = @($plan | Group-Object -Property { ([string]$_.Host).ToLowerInvariant() } | Where-Object { $_.Name -and $_.Count -gt 1 } |
    ForEach-Object { "  $($_.Group[0].Host): " + (@($_.Group | ForEach-Object { $_.Tenant.Name }) -join ', ') })
if ($twice.Count) {
    if ($Mode -eq 'Verify') { Say ("[note] A connector is listed more than once in the fleet entries this run selects; Verify reads it once for each listing. An upgrade or Stage run would refuse it, and so would a repair run that keeps both listings. List each connector once, in one entry only:`n" + ($twice -join "`n")) 'WARN' }
    else { Stop-Run ("A connector is listed more than once in the fleet entries this run selects. It would be done once for each listing, and two of those runs can be at the same moment: with -Parallel, or with -ParallelTenants when the listings hold the same place in two entries. List each connector once, in one entry only (when it is in two entries, -Tenant can select one of them). Nothing was contacted:`n" + ($twice -join "`n")) 'fleet' }
}
# A misspelt setting would otherwise be dropped without a word (a proxy that is never set, say).
# Each selected entry once, by the entry itself, not by Name: Verify may run with two of one Name.
$planEntries = [System.Collections.Generic.List[object]]::new()
foreach ($x in $plan) { if (-not $planEntries.Contains($x.Tenant)) { $planEntries.Add($x.Tenant) } }
foreach ($t in $planEntries) {
    $odd = @($t.Keys | Where-Object { $_ -notin $script:TenantKeys })
    if ($odd.Count) { Say "[note] $($t.Name): unknown fleet setting(s) ignored: $($odd -join ', '). Check the spelling against docs/Fleet-File-Reference.md." 'WARN' }
}
if ($Mode -in 'SSH','WinRM','Stage') {
    $optBad = @(foreach ($t in $planTenants) { Get-TenantOptionProblems $t | ForEach-Object { $_ } })
    if ($optBad.Count) { Stop-Run ("Fleet file settings are not valid. Nothing was contacted:`n" + (($optBad | ForEach-Object { "  $_" }) -join "`n")) 'fleet' }
}

if ($Mode -notin 'Verify','RepairKeytab') {
    $missing = [System.Collections.Generic.List[string]]::new()
    $certOnly = ($Mode -eq 'RepairCertificate')
    if ($certOnly) { }
    elseif (-not $script:FleetData.InstallScript -or -not (Test-Path -LiteralPath (Join-Path $script:StagingRoot $script:FleetData.InstallScript))) { $missing.Add("InstallScript: $($script:FleetData.InstallScript)") }
    if (-not (Test-Path -LiteralPath (Join-Path $script:Here 'Invoke-ConnectorUpgradeLocal.ps1'))) { $missing.Add('Invoke-ConnectorUpgradeLocal.ps1 (beside this script)') }
    if (-not $certOnly -and -not $SkipJavaPatch -and $script:FleetData.JavaPatchDir -and -not (Test-Path -LiteralPath (Join-Path $script:StagingRoot $script:FleetData.JavaPatchDir 'Java4shellPatch.bat'))) { $missing.Add("JavaPatchDir: $($script:FleetData.JavaPatchDir)\Java4shellPatch.bat") }
    # every file named under StepInstallers, as for a missing installer (SSH and WinRM, 1.7.0)
    if ($Mode -in 'SSH','WinRM') { foreach ($si in @($script:Steps)) { if (-not (Test-Path -LiteralPath (Join-Path $script:StagingRoot $si.File))) { $missing.Add("StepInstallers: $($si.File)") } } }
    $shared = $missing.Count      # items every tenant needs
    $short = [System.Collections.Generic.List[object]]::new()
    foreach ($t in $planTenants) {
        $gaps = @(Get-StagingGaps -Root $script:StagingRoot -T $t)
        if ($certOnly) { $gaps = @($gaps | Where-Object { $_ -like "$($t.Name) Pfx:*" }) }
        if ($gaps.Count) { $short.Add($t); foreach ($g in $gaps) { $missing.Add($g) } }
        if (-not $certOnly -and (-not $t.Installer -or -not $t.ConfigFile -or -not $t.Services)) { $missing.Add("$($t.Name): Installer, ConfigFile and Services are required") }
        if (($t.Services -match 'KerberosAuthService') -and -not $t.Pfx) { Say "[note] $($t.Name) installs KerberosAuthService without a Pfx; the installer will use a self-signed certificate." 'WARN' }
        # TrustedCerts on the connector is emptied before the group's certificates are copied, so a
        # TrustStore folder holding none (by mistake, or only .der or .p7b files) leaves it empty.
        # A folder this account cannot list gets no warning: Get-Payload names that error for each
        # of the group's connectors, before their folder is emptied.
        if (($Mode -in 'SSH','WinRM','Stage') -and $t.TrustStore) {
            $tsDir = Join-Path $script:StagingRoot $t.TrustStore
            $tsCerts = $null
            if (Test-Path -LiteralPath $tsDir -PathType Container) {
                try { $tsCerts = @(Get-ChildItem -LiteralPath $tsDir -File -ErrorAction Stop | Where-Object { $_.Extension -match '(?i)^\.(pem|cer|crt)$' }) } catch { $tsCerts = $null }
            }
            if ($null -ne $tsCerts -and -not $tsCerts.Count) {
                Say "[note] $($t.Name): its TrustStore folder $($t.TrustStore) holds no .pem, .cer or .crt file, so TrustedCerts on its connectors is emptied and nothing is copied there; the next fresh install or -ForceReinstall then trusts no extra CA certificate. Add the certificates to that folder, or remove TrustStore from the entry if none are wanted." 'WARN'
            }
        }
    }
    if ($missing.Count) {
        $msg = "Files this run needs are missing under $($script:StagingRoot):`n" + (($missing | ForEach-Object { "  $_" }) -join "`n")
        Write-ErrorEntry $msg 'fleet'
        Write-AuditEntry -Outcome FAILED -Stage 'fleet' -Detail ("Files this run needs are missing under $($script:StagingRoot): " + ($missing -join ' | '))
        # Another copy of this folder may hold them (each share has its own). Say which, and how to get there.
        $byRoot = [ordered]@{}
        foreach ($t in $(if ($shared) { @($planTenants) } else { @($short) })) {
            $alt = Find-StagedCopy -T $t
            if ($alt) { if (-not $byRoot.Contains($alt)) { $byRoot[$alt] = [System.Collections.Generic.List[string]]::new() }; $byRoot[$alt].Add([string]$t.Name) }
        }
        foreach ($alt in @($byRoot.Keys)) {
            $names = $byRoot[$alt] -join ', '
            $dir = Join-Path $alt (Split-Path $script:Here -Leaf)
            Write-Host ''
            if ((Test-Path -LiteralPath (Join-Path $dir $script:Name) -PathType Leaf) -and (Test-Path -LiteralPath (Join-Path $dir 'Invoke-ConnectorUpgradeLocal.ps1') -PathType Leaf)) {
                # does that copy also hold the files of the other tenants in this run?
                $rest = @($planTenants | Where-Object { $_.Name -notin $byRoot[$alt] -and @(Get-StagingGaps -Root $alt -T $_).Count })
                if ($rest.Count) { Write-UiText "Everything $names needs is in another copy of this folder. Run it from there for $(if ($byRoot[$alt].Count -gt 1) { 'those tenants' } else { 'that tenant' }) only (-Tenant $($byRoot[$alt] -join ',')):" }
                else { Write-UiText "Everything $names needs is in another copy of this folder. Run the same command from there:" }
                Write-Host ''
                Write-UiCmd ('cd ' + $(if ($dir -match '\s') { "'" + $dir + "'" } else { $dir }))
            } else {
                Write-UiText "Everything $names needs is under this folder instead:"
                Write-Host ''
                Write-UiCmd $alt
            }
        }
        if ($byRoot.Count) { Write-Host '' }
        exit 1
    }
}
if ($Mode -in 'SSH','Stage','Verify','RepairKeytab','RepairCertificate') {
    foreach ($exe in 'ssh','scp') { if (-not (Get-Command $exe -ErrorAction SilentlyContinue)) { Stop-Run "$exe was not found on the PATH." 'precheck' } }
    if ($SshKey -and -not (Test-Path -LiteralPath $SshKey)) { Stop-Run "SSH key not found: $SshKey" 'precheck' }
}
if ($Mode -eq 'WinRM' -and -not $IsWindows) { Stop-Run '-Mode WinRM needs Windows. Use -Mode SSH from this system.' 'precheck' }
# -Mode WinRM and a group with Kerberos Auth Service: WinRM may not sign in to its connectors by
# name (0x80090322, met in the lab). Said once for each such group, with the other notes, before
# YES and before any account or password is asked, in a dry run too; it stops nothing. The test
# of Services is the one the start loop uses before it names that cause, on the group of each
# connector in the plan, as there (so a second group of the same name is not left out).
if ($Mode -eq 'WinRM') {
    $noteGroups = [System.Collections.Generic.List[object]]::new()
    foreach ($ng in $plan) { if (-not $noteGroups.Contains($ng.Tenant)) { $noteGroups.Add($ng.Tenant); if ($ng.Tenant.Services -match 'KerberosAuthService') { Say (Get-WinRMKerberosNote $ng.Tenant.Name) 'WARN' } } } }
if (($Mode -in 'SSH','WinRM') -and ($plan.Tenant.Services -match 'KerberosAuthService')) {
    if ($SkipDomainCheck) { Say '[note] -SkipDomainCheck: Kerberos connectors will be upgraded even if the keytab cannot be rebuilt. Run setupKerberos.ps1 on each one afterwards, signed in as a domain admin.' 'WARN' }
    elseif (-not ($Mode -eq 'WinRM' -and $Authentication -eq 'CredSSP')) { Say 'Kerberos connectors selected: on each one the upgrade runs as a one-time scheduled task under a domain admin account, so the Kerberos keytab can be rebuilt.' } }

# the SSH accounts of the connectors this run reaches, for the audit line (WinRM names its own)
if ($Mode -ne 'WinRM') { foreach ($x in $plan) { Add-AuditAccount 'ssh' $x.SshUser } }
# the connectors whose routes the audit line names (SSH and WinRM with the path data, 1.7.0)
if ($script:PathData -and $Mode -in 'SSH','WinRM') { $script:RoutePlan = @($plan) }

# ---- show the plan
Write-UiSection ("PLAN - mode $Mode" + $(if ($DryRun) { ' (DRY RUN)' } else { '' }))
$planLine = { param([string]$Label, [string]$Value)
    foreach ($l in (Get-HangingLines -Text ('  {0,-10}: {1}' -f $Label, $Value) -Hang 14)) { Write-Host ($script:ui.Dim + $l + $script:ui.Reset) } }
& $planLine 'Fleet file' "$(Split-Path $FleetConfig -Leaf)  (chosen by $fleetWhy)"
if ($Mode -in 'SSH','WinRM') { & $planLine 'Order' $(if ($Parallel) { 'all selected connectors at the same time (-Parallel)' } elseif ($ParallelTenants) { 'tenants side by side, one connector at a time in each (-ParallelTenants)' } else { 'one connector at a time' }) }
# What is done to each connector: said once when it is the same for all of them.
$doing = @(foreach ($x in $plan) {
    if ($Mode -eq 'RepairKeytab') { $(if ($DryRun) { 'keytab check only (the domain admin task is tried only where the keytab is empty or missing)' } else { 'keytab check, then repair only where it is empty or missing' }) }
    elseif ($Mode -eq 'RepairCertificate') {
        $pfxLeaf = [string](Split-Path ([string]$x.Tenant.Pfx) -Leaf)
        $(if ($DryRun) { "check only: $pfxLeaf" } elseif ($Reapply) { "Kerberos certificate from $pfxLeaf, also where it is served already (-Reapply)" } else { "Kerberos certificate from $pfxLeaf, only where it is not served already" }) }
    elseif ($Mode -eq 'Verify') { '' } else { [string](Split-Path ([string]$x.Tenant.Installer) -Leaf) } })
$same = @($doing | Select-Object -Unique)
if ($same.Count -eq 1 -and $same[0]) { & $planLine $(if ($Mode -in 'RepairKeytab','RepairCertificate') { 'Action' } else { 'Installer' }) $same[0] }
if ($Mode -in 'SSH','WinRM','Stage') {
    foreach ($t in $planTenants) { $o = Format-TenantOptions $t; if ($o) { & $planLine 'Settings' "$($t.Name): $o" } }
}
if ($script:AllowPasswordsKept) { & $planLine 'Event logs' '-AllowPasswordsInEventLog: a connector whose event log would keep the passwords (module logging, or process command lines in event 4688) is not refused; it warns, and its passwords are to be changed after the run.' }
Write-Host ''
for ($i = 0; $i -lt $plan.Count; $i++) {
    $x = $plan[$i]
    $row = '  {0,-14} {1}' -f $x.Tenant.Name, $x.Host
    if ($same.Count -gt 1 -and $doing[$i]) { $row = '  {0,-14} {1,-30} {2}' -f $x.Tenant.Name, $x.Host, $doing[$i] }
    foreach ($l in (Get-HangingLines -Text $row -Hang 17)) { Write-Host ($script:ui.Text + $l + $script:ui.Reset) } }
# On-premises Access (1.7.0): where no route is worked out before YES (Stage, and WinRM without
# -ForceUninstallAndReinstall), the last line of the plan warns when a group's installer is above
# the path data's on-premises limit; elsewhere it follows ROUTE.
if ($script:PathData -and ($Mode -eq 'Stage' -or ($Mode -eq 'WinRM' -and -not $ForceUninstallAndReinstall))) {
    $onPrem = Get-OnPremWarning -Data $script:PathData.Data -Versions @($planTenants | ForEach-Object { Get-TargetDisplay -T $_ -Data $script:PathData.Data }) -DryRun ([bool]$DryRun)
    if ($onPrem) { Say $onPrem 'WARN' }
}
Write-UiBlank

# =================================================================== VERIFY
if ($Mode -eq 'Verify') {
    $bad = 0; $redCount = 0
    foreach ($x in $plan) {
        try {
            Send-PayloadSsh -Conn $x -T $x.Tenant -RunnerOnly
            $r = Invoke-SshRunner -Conn $x -RunnerArgs '-VerifyOnly' -StdinLines @()
            if ($r.Result) {
                # Red when a service is not running, the keytab is empty or missing, or (with a
                # Pfx) the certificate is wrong; yellow when nothing is installed or a Java process
                # lacks the patch flag; green otherwise. A red line makes the exit code 1.
                $vs = $r.Result.State
                # with the path data (1.7.0): the flag counts only where the hotfix is listed, and
                # one more line says what an upgrade to the group's installer takes
                $pd = $(if ($script:PathData) { $script:PathData.Data } else { $null })
                $v = Get-VerifyVerdict -State $vs -HasPfx ([bool]$x.Tenant.Pfx) -Data $pd
                $up = ''; if ($null -ne $pd) { $up = Get-VerifyUpgradeLine -State $vs -T $x.Tenant -Data $pd }
                Say ("{0,-14} {1}`n{2}" -f $x.Tenant.Name, $x.Host, ((Format-State $vs) + $(if ($up) { "`n" + $up } else { '' }))) $v.Level
                if ($v.Level -eq 'ERROR') { $redCount++; Write-ErrorEntry ("$($x.Host) ($($x.Tenant.Name)): red in Verify: " + (@($v.Red) -join '; ')) 'verify' -LogOnly }
            } else { $bad++; Write-ErrorEntry "$($x.Host): no result returned" 'verify' }
        } catch { $bad++; Write-ErrorEntry "$($x.Host): $($_.Exception.Message)" 'verify' $_ }
    }
    Write-AuditEntry -Outcome $(if ($bad -or $redCount) { 'FAILED' } else { 'SUCCESS' }) -Stage 'verify' -Rows $plan.Count -Detail "notRead=$bad red=$redCount"
    exit ([int](($bad + $redCount) -gt 0))
}

# ==================================================================== STAGE
if ($Mode -eq 'Stage') {
    $bad = 0
    foreach ($x in $plan) {
        try { Send-PayloadSsh -Conn $x -T $x.Tenant; Say "$($x.Host): staged in $RemoteStageDir" 'OK' }
        catch { $bad++; Write-ErrorEntry "$($x.Host): $($_.Exception.Message)" 'stage' $_ }
    }
    Write-UiSection 'NEXT STEPS ON EACH CONNECTOR'
    Write-UiText 'Sign in as a domain admin, one connector at a time per tenant, and run:'
    Write-UiCmd "$RemoteStageDir\Run-Upgrade.cmd"
    Write-UiText 'or, to schedule it (it asks for the account the job runs as: a domain admin for a connector with the Kerberos Auth service; this works over ssh -t as well):'
    Write-UiCmd "powershell -ExecutionPolicy Bypass -File $RemoteStageDir\Invoke-ConnectorUpgradeLocal.ps1 -Prompt -Schedule `"yyyy-MM-dd HH:mm`""
    Write-UiText 'Afterwards check every connector with: -Mode Verify'
    Write-AuditEntry -Outcome $(if ($bad) { 'FAILED' } else { 'SUCCESS' }) -Stage 'stage' -Rows $plan.Count
    exit ([int]($bad -gt 0))
}

# ========================================================== SSH / WinRM run
# SSH sign-in check, before YES and before any password or account is asked: a run that cannot
# sign in to a connector stops here, with ssh's own reason and a hint, with nothing typed or changed.
if (Test-SshSignInCheckNeeded $Mode) {
    Say "Checking the SSH sign-in on $($plan.Count) connector(s)..."
    $signInBad = [System.Collections.Generic.List[string]]::new(); $signInGood = [System.Collections.Generic.List[string]]::new()
    foreach ($x in $plan) {
        $r = Invoke-SshPs -Conn $x -ScriptText "'signin-ok'" -TimeoutSec 120
        if ($r.ExitCode -eq 0 -and ($r.Lines -contains 'signin-ok')) { if (-not $signInGood.Contains([string]$x.Host)) { $signInGood.Add([string]$x.Host) }; continue }
        $signInBad.Add([string]$x.Host)
        Write-ErrorEntry (Get-SshStepError -Conn $x -Result $r -What 'run Windows PowerShell there' -KeyFile $SshKey) 'signin'
    }
    if ($signInBad.Count) {
        $others = @($signInGood | Where-Object { $_ -notin $signInBad })
        Stop-Run ("The SSH sign-in check failed on $($signInBad.Count) of $($plan.Count) connector(s): $($signInBad -join ', '). Nothing was changed and no password was asked. Fix the sign-in and run again, or leave those connectors out with -Connector" + $(if ($others.Count) { " (for the others: -Connector $($others -join ','))." } else { '.' })) 'signin'
    }
    Say "SSH sign-in checked on $($plan.Count) connector(s)." 'OK'
}
# ---- ROUTE (1.7.0), with the path data and before YES. Over SSH every selected connector is read
# first (read-only: the read of -Mode Discover); over WinRM with -ForceUninstallAndReinstall the
# sign-in is asked first and each connector is read in a session of its own. Then each connector's
# route, the notes, the on-premises warning, the stops a real run makes here, and what the upgrade
# procedure recommends. Over WinRM without the switch the fleet plan is shown instead, and each
# connector is read once its session opens (Start-ConnectorRun).
$creds = @{}
$routes = [System.Collections.Generic.List[object]]::new()
$hotfixSkipped = [System.Collections.Generic.List[object]]::new()   # V and Why of a listed hotfix this run does not apply
if ($script:PathData -and ($Mode -eq 'SSH' -or ($Mode -eq 'WinRM' -and $ForceUninstallAndReinstall))) {
    if ($Mode -eq 'WinRM') {
        foreach ($t in $planTenants) { Write-UiBlank; $null = Get-WinRMCredentialFor -T $t }
        Say "Reading what is installed on $($plan.Count) connector(s), read-only, over WinRM..."
    } else { Say "Reading what is installed on $($plan.Count) connector(s), read-only..." }
    foreach ($x in $plan) {
        $hk = ([string]$x.Host).ToLowerInvariant(); $rd = $null
        if ($Mode -eq 'WinRM') {
            $cred = $creds[$x.Tenant.Name]; $rsn = $null
            try { $rsn = New-PSSession -ComputerName $x.Host -Credential $cred -Authentication $Authentication -ErrorAction Stop }
            catch {
                Write-WinRMFailureDetail -Failure $_ -HostName $x.Host -Authentication $Authentication
                $why = ([string](Get-WinRMSignInReason $_)).TrimEnd().TrimEnd('.')
                if (Test-WinRMSignInRefused $_) { Stop-Run "Could not sign in to $($x.Host) over WinRM as $($cred.UserName) while reading the connectors before YES: $why. Nothing was changed." 'read' }
                $rd = [pscustomobject]@{ Host = $x.Host; Ok = $false; Data = $null; Error = $why }
            }
            if ($rsn) { try { $rd = Read-ConnectorWinRM -Session $rsn -HostName $x.Host } finally { Remove-PSSession $rsn -ErrorAction SilentlyContinue } }
        } else { $rd = Invoke-ConnectorDiscovery -Conn $x }
        $rt = Get-ConnectorRoute -Read $rd -T $x.Tenant -HostName $x.Host -Data $script:PathData.Data -Steps $script:Steps -NoSteps $false `
            -ForceUninstallAndReinstall ([bool]$ForceUninstallAndReinstall) -RemoveJava ([bool]$RemoveJava) -ForceReinstall ([bool]($ForceReinstall -or $x.Tenant.ForceReinstall)) `
            -SkipDomainCheck ([bool]$SkipDomainCheck) -SkipJavaPatch ([bool]$SkipJavaPatch) -JavaPatchDir ([bool]$script:FleetData.JavaPatchDir) -DryRun ([bool]$DryRun)
        $routes.Add($rt); $script:RouteOf[$hk] = $rt
        if (-not $rt.Read) {
            Say "$($x.Host): not read: $($rt.ReadError)" 'WARN'
            # not read means not uninstalled: that connector is not contacted for this run
            if ($ForceUninstallAndReinstall) { $script:PreStop[$hk] = [string]$rt.RefusalText }
        }
        # nor is a connector whose group's installer version this run cannot read: the connector would
        # read it from the file's details and could uninstall it, unseen in ROUTE, YES and B14
        elseif ($ForceUninstallAndReinstall -and $rt.RouteB -and [string]$rt.Refusal -eq 'noversion' -and -not [string]$rt.TargetFull) { $script:PreStop[$hk] = [string]$rt.RefusalText }
    }
    $readCount = @($routes | Where-Object { $_.Read }).Count
    Say "Read $readCount of $($plan.Count) connector(s)." $(if ($readCount -eq $plan.Count) { 'OK' } else { 'WARN' })
    Write-UiSection ('ROUTE' + $(if ($DryRun) { ' (DRY RUN)' } else { '' }))
    $firstEntry = $true
    # a step is not taken over SSH with -Parallel (the STOP below): a dry run says what a real run
    # without -Parallel does
    $stepsBlocked = [bool]($DryRun -and $Mode -eq 'SSH' -and $Parallel)
    foreach ($rt in $routes) { if (-not $firstEntry) { Write-Host '' }; $firstEntry = $false; Write-RouteEntry -Route $rt -DryRun ([bool]$DryRun) -StepsBlocked $stepsBlocked }
    $routeNotes = @(Get-RouteNotes -Routes $routes -Data $script:PathData.Data -DryRun ([bool]$DryRun) -StepsBlocked $stepsBlocked)
    if ($routeNotes.Count) { Write-Host ''; foreach ($rn in $routeNotes) { foreach ($l in (Get-HangingLines -Text ('  ' + $rn) -Hang 8)) { Write-Host ($script:ui.Text + $l + $script:ui.Reset) } } }
    # a route A connector whose read failed is staged with the group's installer and may get it on
    # the connector, so its version counts for the on-premises warning and the hotfix lines at YES,
    # as in the fleet plan of -Mode WinRM
    $mayInstall = { param($Rt) if ([string]$Rt.Kind -eq 'notread' -and -not $Rt.RouteB) { [string]$Rt.Target } else { [string]$Rt.InstallsVersion } }
    $onPrem = Get-OnPremWarning -Data $script:PathData.Data -Versions @($routes | ForEach-Object { & $mayInstall $_ }) -DryRun ([bool]$DryRun)
    if ($onPrem) { Say $onPrem 'WARN' }
    foreach ($rt in $routes) {
        $hv = [string]$rt.InstallsVersion; $hDue = [bool]$rt.PatchDue; $hApplied = [bool]$rt.PatchApplied; $hWhy = [string]$rt.PatchWhy
        if ([string]$rt.Kind -eq 'notread' -and -not $rt.RouteB -and [string]$rt.Target) {
            $hv = [string]$rt.Target
            $hp = Get-HotfixPlan -Data $script:PathData.Data -Version $hv -Target $hv -IsStep $false -SkipJavaPatch ([bool]$SkipJavaPatch) -JavaPatchDir ([bool]$script:FleetData.JavaPatchDir)
            $hDue = [bool]$hp.Due; $hApplied = [bool]$hp.Applied; $hWhy = [string]$hp.Why
        }
        if ($hDue -and -not $hApplied -and -not @($hotfixSkipped | Where-Object { Test-VersionCovers $_.V $hv }).Count) { $hotfixSkipped.Add([pscustomobject]@{ V = $hv; Why = $hWhy }) }
    }
    # the stops known only now: a real run ends here, a dry run says so and goes on
    $routeStop = [System.Collections.Generic.List[string]]::new()
    # one connector of an Access tenant per run: fleet entries of one configuration file or tenant
    # URL are one tenant (Get-RouteBTenantStops)
    if ($ForceUninstallAndReinstall) { foreach ($tStop in @(Get-RouteBTenantStops -Routes $routes)) { $routeStop.Add([string]$tStop) } }
    if ($Mode -eq 'SSH' -and $Parallel) {
        foreach ($g in @($routes | Where-Object { $_.Kind -eq 'step' } | Group-Object -Property Target)) {
            $routeStop.Add("STOP  A step toward $($g.Name) is not taken with -Parallel: " + (@($g.Group | ForEach-Object { $_.Host }) -join ', ') + '. Nothing was changed.')
        }
    }
    if ($routeStop.Count -and -not $DryRun) { Stop-Run ($routeStop -join "`n") 'route' }
    foreach ($rs in $routeStop) { $rsText = $rs -replace '^STOP  ', ''; Say ('[note] A real run would stop here: ' + $rsText) 'WARN' }
    if (@($routes | Where-Object { $_.Kind -in 'direct', 'nodataentry', 'update', 'step', 'uninstallreinstall' }).Count) {
        $anyB = [bool]@($routes | Where-Object { $_.Kind -eq 'uninstallreinstall' }).Count
        $kerbStep = [bool]@($routes | Where-Object { $_.Kind -eq 'step' -and ([string]$_.Entry.Services -match 'KerberosAuthService') }).Count
        # item 11 of the route B block says the new files carry the hotfix line only when this run
        # applies the hotfix on every connector it uninstalls
        $hfApplied = -not [bool]@($routes | Where-Object { $_.Kind -eq 'uninstallreinstall' -and -not $_.PatchApplied }).Count
        Write-UiSection 'RECOMMENDED - not done by this tool (Access console and server)'
        foreach ($l in @(Get-RecommendedLines -RouteB $anyB -KerberosStep $kerbStep -HotfixApplied $hfApplied -DryRun ([bool]$DryRun))) { Write-Host ($script:ui.Text + $l + $script:ui.Reset) }
    }
    Write-UiBlank
}
elseif ($script:PathData -and $Mode -eq 'WinRM') {
    Write-UiSection ('ROUTE' + $(if ($DryRun) { ' (DRY RUN)' } else { '' }))
    $firstEntry = $true
    foreach ($t in $planTenants) {
        if (-not $firstEntry) { Write-Host '' }; $firstEntry = $false
        Write-RouteEntry -Lines @(Get-FleetPlanRouteLines -T $t -Data $script:PathData.Data -Steps $(if ($Parallel) { @() } else { $script:Steps }) -SkipJavaPatch ([bool]$SkipJavaPatch) -JavaPatchDir ([bool]$script:FleetData.JavaPatchDir) -DryRun ([bool]$DryRun))
        $hp = Get-HotfixPlan -Data $script:PathData.Data -Version (Get-TargetDisplay -T $t -Data $script:PathData.Data) -SkipJavaPatch ([bool]$SkipJavaPatch) -JavaPatchDir ([bool]$script:FleetData.JavaPatchDir)
        if ($hp.Due -and -not $hp.Applied -and -not @($hotfixSkipped | Where-Object { Test-VersionCovers $_.V (Get-TargetDisplay -T $t -Data $script:PathData.Data) }).Count) { $hotfixSkipped.Add([pscustomobject]@{ V = (Get-TargetDisplay -T $t -Data $script:PathData.Data); Why = $hp.Why }) }
    }
    # the Kerberos Auth notice where a connector of a selected Kerberos Auth group may take a step
    # (StepInstallers, without -Parallel): its route is known only once its session opens
    $kerbStepW = [bool](-not $Parallel -and @($script:Steps).Count -and @($planTenants | Where-Object { [string]$_.Services -match 'KerberosAuthService' }).Count)
    Write-UiSection 'RECOMMENDED - not done by this tool (Access console and server)'
    foreach ($l in @(Get-RecommendedLines -RouteB $false -KerberosStep $kerbStepW)) { Write-Host ($script:ui.Text + $l + $script:ui.Reset) }
    Write-UiBlank
}
$interactive = $true
try { if ([Console]::IsInputRedirected) { $interactive = $false } } catch { }
if (-not $DryRun -and -not $Yes) {
    if (-not $interactive) { Stop-Run 'Not interactive: add -Yes to confirm changing the connectors.' 'confirm' }
    # Only what will happen (1.6.0; before, both said 'On each connector', though a connector found
    # good is left alone): a keytab is repaired only where it is empty or missing, and a certificate
    # is put on only where the service does not serve it already, unless -Reapply.
    $downtime = Get-DowntimeText -Routes $routes -Patch ([bool]$script:FleetData.JavaPatchDir -and -not $SkipJavaPatch)
    if ($Mode -eq 'RepairKeytab') { Write-UiWarn 'Each connector''s keytab is checked first. Only a connector whose keytab is empty or missing is repaired: there a one-time task under the domain admin account resets the password of its Kerberos AD account and writes a new keytab, and Kerberos sign-in through that connector stops for about a minute while its service restarts. A connector whose keytab holds keys is left as it is, with no task started there.' }
    elseif ($Mode -eq 'RepairCertificate' -and $Reapply) { Write-UiWarn 'On each connector the Kerberos Auth service is stopped, given the certificate from the PFX and started again, also where it already serves that certificate (-Reapply). Kerberos sign-in through that connector stops for a few minutes. The other services keep running.' }
    elseif ($Mode -eq 'RepairCertificate') { Write-UiWarn 'Only on a connector whose Kerberos Auth service does not already serve the certificate in the PFX is that service stopped, given the certificate and started again; Kerberos sign-in through it stops for a few minutes. A connector that already serves it is left as it is, apart from a certificate change cut short there earlier, which is undone first: that stops its Kerberos Auth service, puts back the configuration from before that change and starts it again. The other services keep running.' }
    else { Write-UiWarn $downtime.Text }
    if ($Parallel -and $downtime.Count -ne 0 -and $Mode -notin 'RepairKeytab','RepairCertificate') { Write-UiWarn '-Parallel: ALL selected connectors upgrade at the same time. Each tenant is fully offline until its connectors finish, and one failure cannot stop the others, except a refused sign-in or a domain admin account that cannot start the task. The first Kerberos connector under each domain admin account starts a few seconds before the others, so a mistyped domain admin password is tried once.' }
    if ($script:AllowPasswordsKept) { Write-UiWarn '-AllowPasswordsInEventLog: a connector whose event log would keep the passwords (module logging, or process command lines in event 4688) is not refused. The passwords then stay in that log, and are often forwarded to a central log: change them after the run.' }
    # 1.7.0: the connectors ROUTE showed are uninstalled (-ForceUninstallAndReinstall), and a hotfix
    # the path data lists that this run will not apply
    $toUninstall = @($routes | Where-Object { $_.Kind -eq 'uninstallreinstall' }).Count
    if ($toUninstall -eq 1) { Write-UiWarn '-ForceUninstallAndReinstall: 1 connector will be UNINSTALLED and installed fresh. Its services are down from the uninstall until the install has finished, longer than during an upgrade. If the uninstall asks for a restart the run stops there and the connector stays uninstalled until you restart the server and run again. This tool has no rollback. The only ways back are the install, or reverting a snapshot of the virtual machine that you took before this run. A snapshot does not restore services deleted in the console.' }
    elseif ($toUninstall -gt 1) { Write-UiWarn "-ForceUninstallAndReinstall: $toUninstall connectors will be UNINSTALLED and installed fresh. Their services are down from the uninstall until the install has finished, longer than during an upgrade. If an uninstall asks for a restart the run stops there and that connector stays uninstalled until you restart its server and run again. This tool has no rollback. The only ways back are the install, or reverting a snapshot of the virtual machine that you took before this run. A snapshot does not restore services deleted in the console." }
    foreach ($hx in $hotfixSkipped) { Write-UiWarn "The path data lists a hotfix for $($hx.V), and this run will not apply it: $($hx.Why)." }
    $a = Read-UiConfirm '  Type YES to continue'
    if ($a -cne 'YES') { Stop-Run 'Not confirmed. Nothing was changed.' 'confirm' }
}

# secrets, once per tenant ($creds is set before ROUTE: with -ForceUninstallAndReinstall over WinRM
# the sign-in was asked there, and is not asked again here)
$secrets = @{}; $runAs = @{}
foreach ($t in $planTenants) {
    Write-UiBlank
    $s = @{}
    if ($Mode -eq 'RepairCertificate') {
        Write-Host ($script:ui.Prompt + "  Password for tenant $($t.Name):" + $script:ui.Reset)
        $s = @{ Pfx = Read-UiSecret "    Kerberos PFX password ($(Split-Path $t.Pfx -Leaf))" }
        Register-Secret (ConvertTo-PlainText $s.Pfx)
        if ($s.Pfx.Length -eq 0) { Stop-Run "Empty Kerberos PFX password for $($t.Name). Nothing was changed." 'secrets' }
    }
    elseif ($Mode -ne 'RepairKeytab') {
        Write-Host ($script:ui.Prompt + "  Passwords for tenant $($t.Name):" + $script:ui.Reset)
        $s = @{ Cfg = Read-UiSecret '    Configuration file (es-config) password' }
        if ($t.Pfx) { $s.Pfx = Read-UiSecret "    Kerberos PFX password ($(Split-Path $t.Pfx -Leaf))" }
        if ($t.ServiceAccount -and ($t.Services -match 'KerberosAuthService|VirtualAppService')) { $s.Svc = Read-UiSecret "    Service account password ($($t.ServiceAccount))" }
        if ($t.ProxyHost -and $t.ProxyUser) { $s.Proxy = Read-UiSecret "    Proxy password ($($t.ProxyUser))" }
        foreach ($k in @($s.Keys)) { Register-Secret (ConvertTo-PlainText $s[$k]) }
        # An empty password, or one with a double quote, would reach the installer after the
        # services are stopped, so stop here.
        $names = @{ Cfg = 'configuration file'; Pfx = 'Kerberos PFX'; Svc = 'service account'; Proxy = 'proxy' }
        $quoteProblem = Get-QuotedSecretProblem $s $t.Name
        if ($quoteProblem) { Stop-Run $quoteProblem 'secrets' }
        foreach ($k in @($s.Keys)) { if ($s[$k].Length -eq 0) { Stop-Run "Empty $($names[$k]) password for $($t.Name). Nothing was changed." 'secrets' } }
    }
    $secrets[$t.Name] = $s
    if ($Mode -eq 'WinRM' -and -not $creds.ContainsKey($t.Name)) {
        $creds[$t.Name] = if ($Credential) { $Credential } else { Read-UiCredential "Domain admin sign-in for tenant $($t.Name) connectors:" }
        # masked like every other password, should an error text ever echo it
        Register-Secret $creds[$t.Name].GetNetworkCredential().Password
        Add-AuditAccount 'winrm' $creds[$t.Name].UserName
    }
    # Kerberos connectors: the vendor setup that rebuilds the keytab after an upgrade must query
    # Active Directory, which a remote sign-in cannot. So the upgrade is started on the connector
    # as a one-time scheduled task under a domain admin account. (CredSSP and -SkipDomainCheck
    # go directly instead.)
    if (($Mode -eq 'RepairKeytab') -or (($Mode -ne 'RepairCertificate') -and ($t.Services -match 'KerberosAuthService') -and -not $SkipDomainCheck -and -not ($Mode -eq 'WinRM' -and $Authentication -eq 'CredSSP'))) {
        if ($env:AC_UPGRADE_RUNAS_SYSTEM -and $DryRun) {
            Say '[note] Test aid AC_UPGRADE_RUNAS_SYSTEM is set: this dry run uses the SYSTEM account for the task.' 'WARN' 
            # test aid, dry run only: exercises the task plumbing as SYSTEM with no account password
            $runAs[$t.Name] = @{ User = 'SYSTEM'; Password = $null }
        } else {
            # a keytab repair uses it only on a connector whose keytab is empty or missing (1.6.0); a
            # dry run runs its pre-flight under it (the task starts in a dry run too)
            $what = if ($Mode -eq 'RepairKeytab') { 'keytab repair' } elseif ($DryRun) { 'dry run' } else { 'upgrade' }
            $rc = if ($RunAsCredential) { $RunAsCredential } elseif ($Mode -eq 'WinRM') { $creds[$t.Name] } elseif ($Mode -eq 'RepairKeytab') { Read-UiCredential $(if ($DryRun) { "Domain admin whose sign-in the keytab check tests on the $($t.Name) connectors whose keytab is empty or missing:" } else { "Domain admin that runs the keytab repair on the $($t.Name) connectors whose keytab is empty or missing:" }) } else { Read-UiCredential "Domain admin that runs the $what on the $($t.Name) connectors:" }
            Register-Secret $rc.GetNetworkCredential().Password
            # Key: the connectors that share this account and password. When several connectors start
            # together, the first one under each key is waited for until its task has started (the
            # start loop, Wait-RunAsTaskStart). Over WinRM without -RunAsCredential the account is the
            # sign-in itself, which a refused sign-in already stops at the first connector.
            $key = if ($RunAsCredential) { 'RunAsCredential' } elseif ($Mode -eq 'WinRM') { '' } else { "tenant:$($t.Name)" }
            $runAs[$t.Name] = @{ User = $rc.UserName; Password = $rc.Password; Key = $key }
            Add-AuditAccount 'runas' $rc.UserName
        }
    }
}

$results = [System.Collections.Generic.List[object]]::new()
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$haltedTenants = @{}; $haltAll = $false

function Send-PayloadWinRM { param($Session, $T, $X)
    $payload = Get-Payload $T
    # Then the staging folder, made and, for the tool's own folder, checked and locked by the
    # helper's Protect-StageFolder, as over SSH (Get-StageFolderScript). Nothing is copied unless it
    # answers 'ok'. Up to 1.5.2 WinRM did not lock the folder at all.
    $ru = Get-StageRunAs $T
    $sb = [scriptblock]::Create("param(`$d, `$ru)`n" + (Get-StageFolderScript) + "`nProtect-StageFolder -Path `$d -RunAs `$ru")
    $made = Invoke-Command -Session $Session -ArgumentList $RemoteStageDir, $ru -ScriptBlock $sb
    $made = [string](@($made) | Select-Object -Last 1)
    if (-not $made) { $made = 'the connector gave no answer' }
    if ($made -ne 'ok') { throw "could not prepare $RemoteStageDir on $($X.Host): $made. Nothing was copied." }
    # As over SSH: TrustedCerts is emptied before the copy (the installer loads every file in it),
    # for a group with a TrustStore. The block returns the number of files left there.
    $clear = [bool]$T.TrustStore
    $left = Invoke-Command -Session $Session -ArgumentList $RemoteStageDir, $clear -ScriptBlock { param($d, $c)
        if ($c) { Get-ChildItem -LiteralPath "$d\TrustedCerts" -File -Force | Remove-Item -Force; @(Get-ChildItem -LiteralPath "$d\TrustedCerts" -File -Force).Count } else { 0 } }
    if (@($left)[-1] -ne 0) { throw "could not empty $RemoteStageDir\TrustedCerts on $($X.Host): $(@($left)[-1]) file(s) left there" }
    foreach ($sub in $payload.Keys) { foreach ($f in $payload[$sub]) {
        $d = if ($sub) { Join-Path $RemoteStageDir $sub } else { $RemoteStageDir }
        Copy-Item -ToSession $Session -Force -LiteralPath $f -Destination (Join-Path $d (Split-Path $f -Leaf)) } }
    # installer: large, so skip the copy when the same file is already there. A connector whose route
    # takes an in-between step gets that step's installer (1.7.0: Get-EffectiveTenant).
    $route = $null
    if ($script:RouteOf) { $route = $script:RouteOf[([string]$X.Host).ToLowerInvariant()] }
    $eff = $T; if ($null -ne $route) { $eff = Get-EffectiveTenant -T $T -Route $route }
    $inst = Join-Path $script:StagingRoot $eff.Installer
    $leaf = Split-Path $inst -Leaf
    $remoteInst = Join-Path $RemoteStageDir $leaf
    if (-not $script:HashCache.ContainsKey($inst)) { Say "Hashing $leaf..."; $script:HashCache[$inst] = (Get-FileHash -LiteralPath $inst -Algorithm SHA256).Hash }
    $want = $script:HashCache[$inst]
    $hashBlock = { param($f) if (Test-Path -LiteralPath $f) { (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash } else { 'absent' } }
    $have = Invoke-Command -Session $Session -ArgumentList $remoteInst -ScriptBlock $hashBlock
    if ($have -eq $want) { Say "$leaf already staged on $($X.Host) (hash matches)." }
    else {
        Say "Copying $leaf to $($X.Host) ($([math]::Round((Get-Item -LiteralPath $inst).Length/1MB)) MB)..."
        Copy-Item -ToSession $Session -Force -LiteralPath $inst -Destination $remoteInst
        $have = Invoke-Command -Session $Session -ArgumentList $remoteInst -ScriptBlock $hashBlock
        if ($have -ne $want) { throw "installer hash mismatch on $($X.Host) after copy" }
    }
    $job = New-JobJson -T $eff -Route $route
    try { Copy-Item -ToSession $Session -Force -LiteralPath $job -Destination (Join-Path $RemoteStageDir 'job.json') } finally { Remove-Item -LiteralPath $job -Force -ErrorAction SilentlyContinue }
}

function Start-SshHelperProcess { param($Conn, [string]$Command)
    # ssh to the connector running $Command, with its three pipes redirected
    $psi = [System.Diagnostics.ProcessStartInfo]::new('ssh')
    foreach ($a in (Get-SshBaseArgs)) { $psi.ArgumentList.Add($a) }
    $psi.ArgumentList.Add((Get-SshTarget $Conn))
    $psi.ArgumentList.Add($Command)
    $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
    return [System.Diagnostics.Process]::Start($psi)
}

function Test-TaskNotStarted { param($Result)
    # True when a helper's result (RESULT_JSON, read back) says that its run-as task could not be
    # started with the account given: its field TaskNotStarted, which the helper sets where it
    # makes that result, apart from the message (1.6.0). The message is masked, so a password that
    # is one of its words ('task', 'start') would hide any text test. The helper sets it true only
    # where Windows refused to register the task with the account (the one step that hands it the
    # account's password), and false where the task was not started for a reason of the server's
    # own (an earlier run's task still running there, the staging folder not locked), which tried
    # no account (Test-TaskStartFailed). A result without the field, from a helper before 1.6.0, is
    # judged by its message, as before.
    if ($null -eq $Result) { return $false }
    $field = $Result.PSObject.Properties['TaskNotStarted']
    if ($field) { return ($field.Value -eq $true) }
    return ([string]$Result.Message -like 'Could not start the task as*') }

function Test-TaskStartFailed { param($Result)
    # True when a helper's result (RESULT_JSON, read back) says that its run-as task was not
    # started, for any reason: its field TaskNotStarted is there, true or false. The helper writes
    # that field, either way, only in the result of a task that could not be started (1.6.0), apart
    # from the message, which is masked: true where Windows refused the account
    # (Test-TaskNotStarted), false for a reason of the server's own. A real run stops on either,
    # as up to 1.5.6 it stopped on every task that could not be started (with -Parallel and
    # -ParallelTenants the start loop leaves the connectors not yet started alone); only a dry run
    # tells the two apart, and goes on after the server's own reason. A result without the field,
    # from a helper before 1.6.0, is judged by Test-TaskNotStarted, from its message, which takes
    # every such task for one the account could not start, as before.
    if ($null -eq $Result) { return $false }
    return ($null -ne $Result.PSObject.Properties['TaskNotStarted']) }

function Get-AccountStopKind { param($Result)
    # What a helper's result (RESULT_JSON, read back) says about the account or password itself,
    # from its own fields, never from its message, which is masked: 'task' (the run-as task could
    # not be started with the domain admin account given: Test-TaskNotStarted), 'svc' (its field
    # ServiceAccountRejected, 1.6.0: the domain refused the service account's sign-in in the
    # pre-flight's live check), 'svcunknown' (ServiceAccountUnknown, 1.6.0: that pre-flight failed
    # and its Install-AccessConnector.ps1 did not say whether the domain refused it), or '' for
    # none of them. The health gate stops the connectors not yet started on each, in a dry run too,
    # so that the password is not tried on each of them.
    if ($null -eq $Result) { return '' }
    if (Test-TaskNotStarted $Result) { return 'task' }
    $f = $Result.PSObject.Properties['ServiceAccountRejected']; if ($f -and $f.Value -eq $true) { return 'svc' }
    $f = $Result.PSObject.Properties['ServiceAccountUnknown']; if ($f -and $f.Value -eq $true) { return 'svcunknown' }
    return '' }

function Get-StopLine { param([string]$Connector, [string]$Tenant, [string]$Kind, [string]$Status, [int]$LeftTenant, [int]$LeftOther, [int]$OthersGoOn, [bool]$Parallel, [bool]$DryRun, [bool]$OthersStopped)
    # The health gate's line for a connector whose failure stops others, saying only what is true
    # for this run (1.6.0; before, the lines spoke of other connectors also where none was left):
    # why it stops them, the account or password itself ($Kind 'winrm', 'task', 'svc' or
    # 'svcunknown') or, in a real run, this connector's own failure ($Kind ''); how many connectors
    # not yet started it leaves untried in its own group ($LeftTenant) and, where the stop covers
    # the rest of the run (with -Parallel, or without -ContinueOtherTenants), in the other groups
    # ($LeftOther); and, where it covers its own group only, that the other groups go on
    # ($OthersGoOn: connectors of theirs still to be started, in groups nothing has stopped), or,
    # where another group has stopped too with connectors of it left ($OthersStopped), that the
    # groups that have not stopped go on. Nothing ('') when it leaves no connector untried (its last
    # connector, or -Parallel had started them all): its own error line and the summary say that
    # it failed. $Parallel: -Parallel as the run uses it (not in the repair modes, which ignore it).
    # The group's Name goes into no format string (-f): a fleet file written by hand may give it
    # braces, which -f would read as its own.
    if (($LeftTenant + $LeftOther) -le 0) { return '' }
    $account = ($Kind -in 'winrm', 'task', 'svc', 'svcunknown')
    if ($account) {
        $cause = switch ($Kind) {
            'winrm' { "$Connector refused the WinRM sign-in with the account given" }
            'task'  { "the task could not be started on $Connector with the domain admin account given" }
            'svc'   { "the domain refused the service account's sign-in on $Connector" }
            default { "the pre-flight on $Connector failed without saying whether the domain refused the service account" } }
        $who = $(if ($Kind -like 'svc*') { 'the service account' } else { 'the account' })
        $line = "Stopping: $cause"
        if ($LeftTenant -eq 1) { $line += ", so $who is not tried on the other $Tenant connector not yet started." }
        elseif ($LeftTenant -gt 1) { $line += ", so $who is not tried on the other $LeftTenant $Tenant connectors not yet started." }
        else { $line += '.' }
        $done = 'not tried'
    } else {
        $line = "Stopping: $Connector did not succeed ($Status), and a real run stops at the first connector that does not"
        if ($LeftTenant -eq 1) { $line += ": the other $Tenant connector not yet started is left untouched." }
        elseif ($LeftTenant -gt 1) { $line += ": the other $LeftTenant $Tenant connectors not yet started are left untouched." }
        else { $line += '.' }
        $done = 'left untouched'
    }
    if ($LeftOther -gt 0) {
        $why = $(if ($Parallel) { 'With -Parallel that stops the rest of the run' } else { 'Without -ContinueOtherTenants that stops the rest of the run' })
        $line += " ${why}: " + $(if ($LeftOther -eq 1) { "the connector not yet started in another group is $done." } else { "the $LeftOther connectors not yet started in the other groups are $done." })
    } elseif ($OthersGoOn -gt 0) {
        $goOn = $(if ($OthersStopped) { 'The groups that have not stopped go on' } else { 'The other groups go on' })
        # a dry run stops only the service account's own group, whose password was asked for that group
        $line += $(if ($DryRun -and $Kind -like 'svc*') { " $goOn." } else { " $goOn (-ContinueOtherTenants)." })
    }
    return $line }

function Get-GoOnLine { param([string]$Connector, [string]$Tenant, [int]$Left)
    # A dry run that failed on a connector for any reason but the account or password itself goes on
    # to every selected connector, so that each gets its own result (1.6.0; before, a dry run that
    # ended DryRunFailed, a failed pre-flight or check, left the rest of the group untried whatever
    # its cause, while one that ended Error, a connector not reached, say, already went on). Said
    # once per group, at its first such connector, while $Left connectors of the group are still to
    # be started and nothing has stopped the group or the run; nothing ('') when none is left.
    if ($Left -le 0) { return '' }
    $rest = $(if ($Left -eq 1) { "the other $Tenant connector not yet started is still tried." } else { "the other $Left $Tenant connectors not yet started are still tried." })
    return "The dry run failed on $Connector, but no account was refused there, so it goes on: $rest" }

function Wait-RunAsTaskStart { param($H)
    # Several connectors at once (-Parallel, -ParallelTenants): the helper registers the task with
    # the domain admin password, a real sign-in against the domain. So the first connector under
    # each account is waited for until its helper has started the task, and a wrong password is
    # tried there once, not on every connector at the same moment. Returns 'started', 'refused'
    # (its result says Windows refused to register the task with the account given:
    # Test-TaskNotStarted), 'own' (its result says the task was not started for a reason of the
    # server's own, which no wrong password causes: Test-TaskStartFailed; 1.6.0), or 'ended' (the
    # helper ended, or gave another result, before it got that far). Over SSH the lines read are
    # kept in $H.Pre for Complete-ConnectorRun; over WinRM they stay in the job (Receive-Job -Keep).
    $verdict = { param([string]$Line)
        # The helper's own line once Start-ScheduledTask has run (Invoke-ConnectorUpgradeLocal.ps1):
        # RUNAS_TASK_STARTED, written as it is (1.6.0). Before 1.6.0 there was only its message,
        # which is masked, so a password that is one of its words ('task', 'server') hid it; it
        # still counts, for a helper of an earlier release.
        if ($Line.Trim() -ceq 'RUNAS_TASK_STARTED' -or $Line.Contains('The work is running on this server as a scheduled task under ')) { return 'started' }
        if ($Line.StartsWith('RESULT_JSON:')) {
            $o = $null; try { $o = $Line.Substring(12) | ConvertFrom-Json } catch { }
            if (Test-TaskNotStarted $o) { return 'refused' }
            if (Test-TaskStartFailed $o) { return 'own' }
            return 'ended'
        }
        return '' }
    try {
        if ($H.Proc) {
            $H.Pre = [System.Collections.Generic.List[string]]::new()
            while ($null -ne ($l = $H.Proc.StandardOutput.ReadLine())) {
                $H.Pre.Add($l)
                $v = & $verdict $l
                if ($v) { return $v }
            }
            return 'ended'
        }
        while ($true) {
            $done = [string]$H.Job.State -notin 'NotStarted','Running'
            foreach ($o in @(Receive-Job -Job $H.Job -Keep -ErrorAction SilentlyContinue)) {
                foreach ($l in ([string]$o -split "`r?`n")) { $v = & $verdict $l; if ($v) { return $v } }
            }
            if ($done) { return 'ended' }
            Start-Sleep -Milliseconds 500
        }
    } catch { return 'ended' }
}

function Start-ConnectorRun { param($X, [bool]$Async, [bool]$WaitTaskStart)
    # Stages the payload and launches the helper on the connector. Returns a handle. With
    # -WaitTaskStart, returns only once the helper has started its task under the domain admin
    # account, or could not (TaskStart in the handle: Wait-RunAsTaskStart).
    $t = $X.Tenant; $s = $secrets[$t.Name]
    if ($Mode -in 'SSH','RepairKeytab','RepairCertificate') {
        if ($Mode -eq 'RepairKeytab') { Send-PayloadSsh -Conn $X -T $t -RunnerOnly }
        elseif ($Mode -eq 'RepairCertificate') { Send-PayloadSsh -Conn $X -T $t -RunnerOnly -Also @((Join-Path $script:StagingRoot $t.Pfx)) }
        else { Send-PayloadSsh -Conn $X -T $t }
        # four lines, always in this order (an empty one where a password is not needed)
        $b64 = @(foreach ($k in 'Cfg','Pfx','Svc','Proxy') { [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((ConvertTo-PlainText $s[$k]))) })
        $ra = $runAs[$t.Name]; $extra = ''
        if ($ra) {
            $b64 += [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]$ra.User))
            $b64 += [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((ConvertTo-PlainText $ra.Password)))
            $extra = ' -RunAsTask'
        }
        if ($Mode -eq 'RepairKeytab') { $extra = ' -RepairKeytab' + $(if ($DryRun) { ' -CheckOnly' } else { '' }) + $extra }
        if ($Mode -eq 'RepairCertificate') { $extra = ' -RepairCertificate -CertFile ' + (Split-Path ([string]$t.Pfx) -Leaf) + $(if ($DryRun) { ' -CheckOnly' } else { '' }) + $(if ($Reapply) { ' -Reapply' } else { '' }) }
        # An upgrade has the switch in job.json; a repair sends no job file, so it goes here.
        if ($AllowPasswordsInEventLog -and $Mode -in 'RepairKeytab','RepairCertificate') { $extra += ' -AllowPasswordsInEventLog' }
        $p = Start-SshHelperProcess -Conn $X -Command "powershell -NoProfile -ExecutionPolicy Bypass -File $RemoteStageDir\Invoke-ConnectorUpgradeLocal.ps1 -SecretsFromStdin$extra 2>&1"
        $errTask = $p.StandardError.ReadToEndAsync()
        foreach ($l in $b64) { $p.StandardInput.WriteLine($l) }
        $p.StandardInput.Close()
        # what is started, true whatever the connector then finds (1.6.0: a connector a repair finds
        # good is left alone, so 'repair started' was not true for it)
        if ($Mode -eq 'RepairKeytab') { Say "Keytab check started on $($X.Host)$(if ($DryRun) { '' } else { ' (repaired only if its keytab is empty or missing)' })..." }
        elseif ($Mode -eq 'RepairCertificate') { Say $(if ($DryRun) { "Certificate check started on $($X.Host)..." } elseif ($Reapply) { "Certificate repair started on $($X.Host) (-Reapply: also if it already serves the PFX certificate)..." } else { "Certificate check started on $($X.Host) (the PFX certificate is put on only if the service does not serve it already)..." }) }
        else { Say $(if ($DryRun) { "Dry run started on $($X.Host) (nothing is changed)..." } else { "Upgrade started on $($X.Host) (this takes several minutes)..." }) }
        $h = @{ X = $X; Proc = $p; Task = $null; Err = $errTask; Pre = $null; TaskStart = '' }
        if ($WaitTaskStart -and $ra) {
            Say "Waiting until $($X.Host) has started the task as $($ra.User) before the next connector is started, so that a wrong password is tried only once..."
            $h.TaskStart = Wait-RunAsTaskStart -H $h
        }
        # several at once: drain each output pipe in the background so none can block
        if ($Async) { $h.Task = $p.StandardOutput.ReadToEndAsync() }
        return $h
    }
    # A sign-in the connector refuses is named as such: the health gate then stops the tenant (and
    # the run), in a dry run too, so a wrong password is not tried on every connector.
    $cred = $creds[$t.Name]
    try { $session = New-PSSession -ComputerName $X.Host -Credential $cred -Authentication $Authentication -ErrorAction Stop }
    catch {
        # First the error as New-PSSession gave it, to the error log only: of the three cases
        # below, two put it in the run's own words and the third passes on its text alone. It
        # changes nothing else.
        Write-WinRMFailureDetail -Failure $_ -HostName $X.Host -Authentication $Authentication
        # A refused sign-in is judged on the failure itself and marked on the error thrown
        # (Data['WinRMSignInRefused']), which is what the start loop stops on. Its message is
        # masked, so a password that is one of its words ('sign', 'over') would hide any text
        # test (before 1.6.0 the stop read the message).
        if (Test-WinRMSignInRefused $_) {
            $refused = [System.Management.Automation.RuntimeException]::new((Protect-Text ("Could not sign in to $($X.Host) over WinRM as $($cred.UserName): " + (Get-WinRMSignInReason $_))))
            $refused.Data['WinRMSignInRefused'] = $true
            throw $refused
        }
        # Not a refused sign-in, so it does not stop the connectors not yet started here, as one
        # does: named, with the two ways on. A dry run then goes on to the next connector. In a
        # real run the health gate stops at it as at any connector that does not succeed:
        # the connectors of its tenant not yet started are left alone and, unless
        # -ContinueOtherTenants, every connector not yet started; with -Parallel all were started
        # at once.
        if (($t.Services -match 'KerberosAuthService') -and (Test-WinRMWrongPrincipal $_)) { throw (Protect-Text (Get-WinRMWrongPrincipalMessage $X.Host)) }
        throw
    }
    try {
        # With the path data and without -ForceUninstallAndReinstall, nothing was read before YES over
        # WinRM (1.7.0): the connector is read now, read-only, and its route decides which installer
        # is staged (no in-between step with -Parallel).
        if ($script:PathData -and -not $ForceUninstallAndReinstall) {
            Say "Reading what is installed on $($X.Host), read-only..."
            $rd = Read-ConnectorWinRM -Session $session -HostName $X.Host
            $rt = Get-ConnectorRoute -Read $rd -T $t -HostName $X.Host -Data $script:PathData.Data -Steps $script:Steps -NoSteps ([bool]$Parallel) `
                -ForceUninstallAndReinstall $false -RemoveJava $false -ForceReinstall ([bool]($ForceReinstall -or $t.ForceReinstall)) `
                -SkipDomainCheck ([bool]$SkipDomainCheck) -SkipJavaPatch ([bool]$SkipJavaPatch) -JavaPatchDir ([bool]$script:FleetData.JavaPatchDir) -DryRun ([bool]$DryRun)
            $script:RouteOf[([string]$X.Host).ToLowerInvariant()] = $rt
            Write-RouteEntry -Route $rt -DryRun ([bool]$DryRun)
        }
        Send-PayloadWinRM -Session $session -T $t -X $X
        $ra = $runAs[$t.Name]; $raUser = $null; $raPw = $null
        if ($ra) { $raUser = [string]$ra.User; $raPw = $ra.Password }
        $job = Invoke-Command -Session $session -AsJob -ArgumentList $RemoteStageDir, $s.Cfg, $s.Pfx, $s.Svc, $raUser, $raPw, $s.Proxy -ScriptBlock { param($d, $c, $p, $v, $ru, $rp, $xp)
            Set-ExecutionPolicy Bypass -Scope Process -Force -ErrorAction SilentlyContinue
            $a = @{ ConfigFilePassword = $c }; if ($p) { $a.SslCertPassword = $p }; if ($v) { $a.ServiceAccountPassword = $v }; if ($xp) { $a.ProxyPassword = $xp }
            if ($ru) { $a.RunAsUser = $ru; if ($rp) { $a.RunAsPassword = $rp } }
            & (Join-Path $d 'Invoke-ConnectorUpgradeLocal.ps1') @a *>&1 | ForEach-Object { [string]$_ } }
    } catch { Remove-PSSession $session -ErrorAction SilentlyContinue; throw }
    Say $(if ($DryRun) { "Dry run started on $($X.Host) (nothing is changed)..." } else { "Upgrade started on $($X.Host) (this takes several minutes)..." })
    $h = @{ X = $X; Session = $session; Job = $job; TaskStart = '' }
    if ($WaitTaskStart -and $ra) {
        Say "Waiting until $($X.Host) has started the task as $($ra.User) before the next connector is started, so that a wrong password is tried only once..."
        $h.TaskStart = Wait-RunAsTaskStart -H $h
    }
    return $h
}

function Complete-ConnectorRun { param($H)
    # Waits for one connector, shows its output and returns the helper's result object.
    $state = @{ R = $null }
    $show = { param($line)
        if ($null -eq $line -or $line -match '^#< CLIXML|^<Objs ') { return }
        if ($line.StartsWith('RESULT_JSON:')) { try { $state.R = $line.Substring(12) | ConvertFrom-Json } catch { } ; return }
        # the helper's line for Wait-RunAsTaskStart; its own message says the same on screen
        if ($line.Trim() -ceq 'RUNAS_TASK_STARTED') { return }
        Write-RemoteLine $line }
    if ($H.Proc) {
        # lines already read while waiting for the task to start (Wait-RunAsTaskStart)
        if ($H.Pre) { foreach ($l in $H.Pre) { & $show $l } }
        if ($H.Task) { $H.Proc.WaitForExit(); foreach ($l in ($H.Task.Result -split "`r?`n")) { & $show $l } }
        else { while ($null -ne ($l = $H.Proc.StandardOutput.ReadLine())) { & $show $l }; $H.Proc.WaitForExit() }
        Show-SshErrors -Task $H.Err -HostName $H.X.Host
        $dest = Join-Path $centralLog ("{0}_{1}_{2}" -f $H.X.Tenant.Name, $H.X.Host, $stamp)
        if (-not (Test-Path -LiteralPath $centralLog)) { $null = New-Item -ItemType Directory -Path $centralLog -Force }
        if (-not (Copy-ScpFrom -Conn $H.X -RemoteDir "$RemoteStageDir\Logs" -LocalDir $dest)) { Say "Could not copy logs back from $($H.X.Host)." 'WARN' }
        else {
            # The helper cleans the installer log on the connector. Clean the copies here as well,
            # in case the helper was cut short before it got that far.
            $cleaned = 0
            foreach ($lf in @(Get-ChildItem -LiteralPath $dest -Recurse -File -Filter '*.log' -ErrorAction SilentlyContinue)) {
                $c = Protect-InstallerLog -Path $lf.FullName -Known @($script:SecretValues)
                if ($c -gt 0) { $cleaned += $c }
                elseif ($c -lt 0) {
                    # never keep a copy that could not be checked; the original stays on the connector
                    Remove-Item -LiteralPath $lf.FullName -Force -ErrorAction SilentlyContinue
                    Write-ErrorEntry "$($lf.Name) from $($H.X.Host) could not be checked for recorded passwords, so its copy was not kept here. The original is in $RemoteStageDir\Logs on the connector." 'logs'
                }
            }
            if ($cleaned) { Say "Replaced $cleaned recorded password value(s) in the copied installer log(s) with asterisks." 'WARN' }
        }
    } else {
        try { Receive-Job -Job $H.Job -Wait -AutoRemoveJob -ErrorAction Continue | ForEach-Object { foreach ($pl in ([string]$_ -split "`r?`n")) { & $show $pl } } }
        finally { Remove-PSSession $H.Session -ErrorAction SilentlyContinue }
    }
    return $state.R
}

# Batches: connectors in one batch run together; batches run one after another.
$batches = [System.Collections.Generic.List[object]]::new()
# 1.7.0, by the row (as $stopKind below): the next step a connector's result names after an
# in-between step (SUMMARY shows it), and its result (for a listed hotfix it did not apply)
$nextOf = @{}; $resultOf = @{}
# connectors that -AllowPasswordsInEventLog let go on where an event log keeps the passwords
$passwordsKept = [System.Collections.Generic.List[object]]::new()
# -Parallel as this run uses it: the repair modes ignore it (and say so) and run one connector at
# a time, so there it neither starts the connectors together nor stops the rest of the run, and
# the health gate's lines do not name it (1.6.0).
$parallelRun = [bool]($Parallel -and $Mode -notin 'RepairKeytab','RepairCertificate')
if ($parallelRun) { $batches.Add(@($plan)) }
elseif ($ParallelTenants -and $Mode -notin 'RepairKeytab','RepairCertificate') {
    $groups = @(foreach ($pt in $planTenants) { ,@($plan | Where-Object { $_.Tenant.Name -eq $pt.Name }) })
    $depth = ($groups | ForEach-Object { $_.Count } | Measure-Object -Maximum).Maximum
    for ($i = 0; $i -lt $depth; $i++) { $batches.Add(@($groups | Where-Object { $_.Count -gt $i } | ForEach-Object { $_[$i] })) }
}
else { foreach ($x in $plan) { $batches.Add(@($x)) } }
# Several connectors at once: a Kerberos connector's helper registers its task with the domain
# admin password, a real sign-in against the domain. The first connector under each account
# (Key in $runAs) is waited for until its task has started, and only then is the next connector
# started, so a wrong password is tried once, not on every connector at the same moment. The
# accounts that have started a task in this run:
$runAsStarted = @{}
# The rows of connectors that stop the run because of the account or password itself: 'winrm'
# where the connector refused the WinRM sign-in, 'task' where the run-as task could not be started
# with the account given, 'svc' where the domain refused the service account's sign-in in the
# pre-flight, 'svcunknown' where that pre-flight failed without saying whether it did (1.6.0).
# Taken from the failure itself, before its message is masked: the mark Start-ConnectorRun puts on
# a refused sign-in, and the helper's result (Get-AccountStopKind). The masked message is not read
# for this: a password that is one of its words would change it. Kept here by the row itself
# (PowerShell compares two [pscustomobject] by reference, so each row is a key of its own), not in
# the row, which goes to the summary CSV as it is.
$stopKind = @{}
# For the health gate's lines (1.6.0), which say only what is true for the run: the connectors
# started so far (by their plan entry), the rows whose stop the start loop already acted on (told
# first, so that what it left untried is put down to it), the groups whose untried connectors a
# line has already counted (and whether one counted all of them), and the groups whose dry run a
# line has said goes on.
$begunAt = @{}; $startStop = @{}; $toldStop = @{}; $toldAll = $false; $toldGoOn = @{}

foreach ($batch in $batches) {
    $async = (@($batch).Count -gt 1)
    $running = [System.Collections.Generic.List[object]]::new()
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($x in @($batch)) {
        $t = $x.Tenant
        $row = [pscustomobject]@{ Tenant=$t.Name; Connector=$x.Host; Status='Skipped'; From=''; To=''; InstallerExit=''; PatchExit=''; Message='' }
        $rows.Add($row)
        if ($haltAll -or $haltedTenants.ContainsKey($t.Name)) { $row.Message = 'not attempted - an earlier connector failed'; continue }
        # -ForceUninstallAndReinstall (1.7.0): a connector whose state could not be read before YES is
        # not contacted for this run. It ends Blocked (DryRunFailed in a dry run), and the health
        # gate takes it as any connector that failed.
        if ($script:PreStop -and $script:PreStop.ContainsKey(([string]$x.Host).ToLowerInvariant())) {
            $begunAt[$x] = $true
            $row.Status = $(if ($DryRun) { 'DryRunFailed' } else { 'Blocked' }); $row.Message = [string]$script:PreStop[([string]$x.Host).ToLowerInvariant()]
            Write-ErrorEntry "$($x.Host): $($row.Status) - $($row.Message)" 'upgrade'
            continue
        }
        $begunAt[$x] = $true
        Write-UiSection "$($t.Name) / $($x.Host)"
        $raKey = ''; if ($runAs[$t.Name]) { $raKey = [string]$runAs[$t.Name].Key }
        $waitTask = [bool]($async -and $raKey -and -not $runAsStarted.ContainsKey($raKey))
        try {
            $handle = Start-ConnectorRun -X $x -Async $async -WaitTaskStart $waitTask
            $running.Add(@{ H = $handle; Row = $row })
            # A task that could not be started: as for a refused WinRM sign-in below, the connectors
            # not yet started are left alone where Windows refused the account ('refused', in a dry
            # run too) and, in a real run, also where the task was not started for a reason of that
            # server's own ('own'): a real run keeps its stop rules, and up to 1.5.6 it stopped here
            # on every task that could not be started. A dry run goes on after the server's own
            # reason (1.6.0), and the next connector under the account is waited for on its own.
            # Only 'refused' is put down to the account ($stopKind). The health gate says so, once.
            if ($handle.TaskStart -eq 'started') { $runAsStarted[$raKey] = $true }
            elseif ($handle.TaskStart -eq 'refused' -or ($handle.TaskStart -eq 'own' -and -not $DryRun)) {
                if ($handle.TaskStart -eq 'refused') { $stopKind[$row] = 'task' }
                $startStop[$row] = $true; $haltedTenants[$t.Name] = $true; if ($parallelRun -or -not $ContinueOtherTenants) { $haltAll = $true } }
        }
        catch {
            # the mark Start-ConnectorRun puts on a refused sign-in, read before anything else here
            $failure = $_.Exception
            $signInRefused = ($null -ne $failure -and $null -ne $failure.Data -and $failure.Data['WinRMSignInRefused'] -eq $true)
            $row.Status = 'Error'; $row.Message = Protect-Text $_.Exception.Message; Write-ErrorEntry "$($x.Host): $($_.Exception.Message)" 'upgrade' $_
            # A sign-in the connector refused is known before the next connector is started, so it
            # stops them here, also when they were to start together (-Parallel, which ignores
            # -ContinueOtherTenants): the same account would be tried on each. The health gate
            # below says so, once.
            if ($signInRefused) { $stopKind[$row] = 'winrm'; $startStop[$row] = $true; $haltedTenants[$t.Name] = $true; if ($parallelRun -or -not $ContinueOtherTenants) { $haltAll = $true } }
        }
    }
    if ($async -and $running.Count) { Say $(if ($DryRun) { "$($running.Count) connectors are running the dry run at the same time. Their output is shown as each one is collected." } else { "$($running.Count) connectors are upgrading at the same time. Their output is shown as each one is collected." }) }
    foreach ($e in $running) {
        $x = $e.H.X; $row = $e.Row
        if ($async) { Write-UiSection "RESULT - $($row.Tenant) / $($x.Host)" }
        try {
            $r = Complete-ConnectorRun -H $e.H
            if (-not $r) { throw 'the connector returned no result (see the output above)' }
            # masked here too: this row goes to the summary CSV as it is
            $row.Status = $r.Status; $row.InstallerExit = $r.InstallerExit; $row.PatchExit = $r.PatchExit; $row.Message = Protect-Text ([string]$r.Message)
            $resultOf[$row] = $r
            if ([string]$r.NextStep) { $nextOf[$row] = [string]$r.NextStep }
            # the account or password itself (the run-as task not started, the service account
            # refused by the domain): from the result's own fields (Get-AccountStopKind)
            $accountStop = Get-AccountStopKind $r
            if ($accountStop) { $stopKind[$row] = $accountStop }
            $keptLogs = @($r.PasswordsInEventLog | Where-Object { $_ })
            # PowerShellLog: from the result's own field (Test-PasswordsInPowerShellLog), not from its masked log names
            if ($keptLogs.Count) { $passwordsKept.Add([pscustomobject]@{ Host = $x.Host; Logs = $keptLogs; PowerShellLog = (Test-PasswordsInPowerShellLog $r) }) }
            if ($r.Before) { $row.From = $r.Before.InstalledVersion }; if ($r.After) { $row.To = $r.After.InstalledVersion }
            if ($r.Status -in 'Success','DryRunPassed') {
                Say ("$($x.Host): $($r.Status). " + (Format-State $r.After)) 'OK'
                if ($r.Status -eq 'DryRunPassed' -and $r.Message) { Say ("$($x.Host): note - " + $r.Message) 'WARN' }
                # an in-between step (1.7.0): its message starts with RUN AGAIN
                if ($r.Status -eq 'Success' -and [string]$r.NextStep) { Say "$($x.Host): $($r.Message)" 'WARN' }
            }
            else {
                Write-ErrorEntry "$($x.Host): $($r.Status) - $($r.Message)" 'upgrade'
                if ($r.Status -eq 'RestartNeeded') { Say "To go on with $($x.Host): restart that server, then run the same command again with -Connector $($x.Host)." 'WARN' }
            }
        } catch {
            $row.Status = 'Error'; $row.Message = Protect-Text $_.Exception.Message
            Write-ErrorEntry "$($x.Host): $($_.Exception.Message)" 'upgrade' $_
        }
    }
    foreach ($row in $rows) { $results.Add($row) }
    # HEALTH GATE. What stopped a row comes from $stopKind, never from its masked message.
    # - The account or password itself ($stopKind: a WinRM sign-in the connector refused, a run-as
    #   task that Windows would not register with the account, the service account refused by the
    #   domain, or not known to be refused or not): trying it on more connectors could lock the
    #   account, or is sure to fail the same way. Its group's connectors not yet started are not
    #   tried, in a dry run too, and, for a WinRM sign-in or a run-as task, those of the other groups
    #   too unless -ContinueOtherTenants (with -Parallel the start loop has already stopped them all).
    #   In a dry run the service account stops its own group only: each group's password was asked
    #   apart, as a dry run that ended DryRunFailed (its pre-flight failed) stopped it before 1.6.0.
    # - Any other failure: a real run stops at it, as before (its group, and unless
    #   -ContinueOtherTenants the rest of the run; a run-as task not started for a reason of the
    #   server's own, with -Parallel or -ParallelTenants, has already stopped the connectors not yet
    #   started in the start loop, as a refused one does, and as up to 1.5.6). A dry run goes on to
    #   every selected connector, so that each gets its own result (1.6.0; before, a dry run that
    #   ended DryRunFailed left the rest of its group untried whatever the cause; one that ended
    #   Error, a connector not reached, say, already went on).
    # First every stop of this batch, then the lines (1.6.0): with several connectors in one batch
    # (-Parallel, -ParallelTenants) a line said before a later row of the batch stopped its group or
    # the run would say what that row then makes untrue. A row whose stop the start loop already
    # acted on is told first, so that the connectors it left untried are put down to it, not to a
    # connector started before it.
    $gateOrder = @(@($rows | Where-Object { $startStop.ContainsKey($_) }) + @($rows | Where-Object { -not $startStop.ContainsKey($_) }))
    $failedRows = @($gateOrder | Where-Object { [string]$_.Status -notin 'Success','DryRunPassed','Skipped' })
    foreach ($row in $failedRows) {
        $kind = [string]$stopKind[$row]
        if ($DryRun -and -not $kind) { continue }
        $haltedTenants[$row.Tenant] = $true
        if (-not ($DryRun -and $kind -like 'svc*') -and -not $ContinueOtherTenants) { $haltAll = $true }
    }
    $pending = @($plan | Where-Object { -not $begunAt.ContainsKey($_) })
    foreach ($row in $failedRows) {
        $kind = [string]$stopKind[$row]
        if ($DryRun -and -not $kind) {
            # goes on: said once for the group, while connectors of it are still to be started and
            # no row of this batch (or before it) stopped the group or the run
            if (-not $haltAll -and -not $haltedTenants.ContainsKey($row.Tenant) -and -not $toldGoOn.ContainsKey($row.Tenant)) {
                $toldGoOn[$row.Tenant] = $true
                $goOnLine = Get-GoOnLine -Connector $row.Connector -Tenant $row.Tenant -Left @($pending | Where-Object { $_.Tenant.Name -eq $row.Tenant }).Count
                if ($goOnLine) { Say $goOnLine 'WARN' }
            }
            continue
        }
        # Whether this row's own stop covers the rest of the run: as the start loop decided for a
        # stop it acted on (a refusal, or in a real run a task not started for a reason of the
        # server's own; -Parallel stops everything there), else without -ContinueOtherTenants (in a
        # dry run never for the service account, which stops its own group only).
        $coversAll = $(if ($startStop.ContainsKey($row)) { [bool]($parallelRun -or -not $ContinueOtherTenants) } else { [bool](-not ($DryRun -and $kind -like 'svc*') -and -not $ContinueOtherTenants) })
        # What this stop leaves untried: the connectors not yet started, of its group and, where it
        # covers the rest of the run, of the other groups, that no earlier line has counted; where
        # it covers its group only and nothing stopped the run, how many of the groups nothing has
        # stopped are still to be started, and whether another group stopped with connectors left.
        $leftHere = 0; $leftOther = 0; $goOn = 0; $othersStopped = $false
        if (-not $toldAll) {
            if (-not $toldStop.ContainsKey($row.Tenant)) { $leftHere = @($pending | Where-Object { $_.Tenant.Name -eq $row.Tenant }).Count }
            if ($coversAll) { $leftOther = @($pending | Where-Object { $_.Tenant.Name -ne $row.Tenant -and -not $toldStop.ContainsKey($_.Tenant.Name) }).Count }
            elseif (-not $haltAll) {
                $goOn = @($pending | Where-Object { $_.Tenant.Name -ne $row.Tenant -and -not $haltedTenants.ContainsKey($_.Tenant.Name) }).Count
                $othersStopped = [bool]@($pending | Where-Object { $_.Tenant.Name -ne $row.Tenant -and $haltedTenants.ContainsKey($_.Tenant.Name) }).Count
            }
        }
        $toldStop[$row.Tenant] = $true
        if ($coversAll) { $toldAll = $true }
        $stopLine = Get-StopLine -Connector $row.Connector -Tenant $row.Tenant -Kind $kind -Status $row.Status -LeftTenant $leftHere -LeftOther $leftOther -OthersGoOn $goOn -Parallel $parallelRun -DryRun ([bool]$DryRun) -OthersStopped $othersStopped
        if ($stopLine) { Say $stopLine 'WARN' }
    }
}

Write-UiSection 'SUMMARY'
# Grouped by tenant, in plan order: connector, result, version before -> after; any message below.
$hw = 9; $sw = 7
foreach ($row in $results) { $hw = [Math]::Max($hw, ([string]$row.Connector).Length); $sw = [Math]::Max($sw, ([string]$row.Status).Length) }
$hw = [Math]::Min($hw, 34)
$firstTenant = $true
foreach ($pt in $planTenants) {
    $mine = @($results | Where-Object { $_.Tenant -eq $pt.Name })
    if (-not $mine.Count) { continue }
    if (-not $firstTenant) { Write-Host '' }; $firstTenant = $false
    Write-Host ($script:ui.Text + '  ' + $pt.Name + $script:ui.Reset)
    foreach ($row in $mine) {
        $c = if ($row.Status -in 'Success','DryRunPassed') { $script:ui.Ok } elseif ($row.Status -eq 'Skipped') { $script:ui.Caution } else { $script:ui.Warn }
        $ver = if ($row.From -or $row.To) { "$($row.From) -> $($row.To)" } else { '' }
        $line = '    {0}  {1}  {2}' -f ([string]$row.Connector).PadRight($hw), ([string]$row.Status).PadRight($sw), $ver
        # the next step after an in-between step (1.7.0; on screen only, the CSV keeps its columns)
        if ($nextOf -and $nextOf.ContainsKey($row)) { $line += "  next $($nextOf[$row])" }
        foreach ($l in (Get-HangingLines -Text $line -Hang 6)) { Write-Host ($c + $l + $script:ui.Reset) }
        if ($row.Message) { foreach ($l in (Get-HangingLines -Text ('      ' + (Protect-Text ([string]$row.Message))) -Hang 6)) { Write-Host ($c + $l + $script:ui.Reset) } }
    }
}
Write-Host ''
# 1.7.0: each connector this run took to an in-between step, and each where the path data lists a
# hotfix for the version installed that the run did not apply (a dry run: will not apply)
$noPatchWhy = $(if ($SkipJavaPatch) { '-SkipJavaPatch was given' } elseif (-not $script:FleetData.JavaPatchDir) { 'the fleet file names no JavaPatchDir' } else { '' })
foreach ($row in $results) {
    $rt = $null; if ($script:RouteOf) { $rt = $script:RouteOf[([string]$row.Connector).ToLowerInvariant()] }
    if ($rt -and [string]$rt.Kind -eq 'step' -and $row.Status -eq 'Success') { Say "$($row.Connector): THIS RUN REACHES $($rt.StepVersion), NOT $($rt.Target). Run the same command again for $($rt.NextStep)." 'WARN' }
    # a dry run installed nothing: the next run is the real run to the same step. Over SSH with
    # -Parallel a real run of this command stops before YES (a step is not taken with it).
    elseif ($rt -and [string]$rt.Kind -eq 'step' -and $row.Status -eq 'DryRunPassed') {
        if ($Mode -eq 'SSH' -and $Parallel) { Say "$($row.Connector): A REAL RUN OF THIS COMMAND STOPS BEFORE YES: a step is not taken with -Parallel. Run it without -Parallel and without -DryRun to reach $($rt.StepVersion), then again for $($rt.NextStep)." 'WARN' }
        else { Say "$($row.Connector): A REAL RUN OF THIS COMMAND REACHES $($rt.StepVersion), NOT $($rt.Target). Run it without -DryRun, then again for $($rt.NextStep)." 'WARN' }
    }
    $res = $null; if ($resultOf) { $res = $resultOf[$row] }
    if ($row.Status -eq 'Success' -and $res -and $res.PatchDue -eq $true -and $res.PatchApplied -ne $true -and $noPatchWhy) {
        $pv = $(if ($res.After -and [string]$res.After.InstalledVersion) { [string]$res.After.InstalledVersion } elseif ($rt) { [string]$rt.InstallsVersion } else { '' })
        Say "$($row.Connector): the path data lists a hotfix for $pv; this run did not apply it: $noPatchWhy." 'WARN'
    }
    elseif ($DryRun -and $row.Status -eq 'DryRunPassed' -and $rt -and $rt.PatchDue -and -not $rt.PatchApplied) { Say "$($row.Connector): the path data lists a hotfix for $($rt.InstallsVersion); a real run will not apply it: $($rt.PatchWhy)." 'WARN' }
}
try {
    if (-not (Test-Path -LiteralPath $centralLog)) { $null = New-Item -ItemType Directory -Path $centralLog -Force }
    $csv = Join-Path $centralLog "ConnectorUpgrade_$stamp.csv"
    $results | Export-Csv -LiteralPath $csv
    Write-UiText 'Summary CSV and connector logs:'
    foreach ($l in (Get-HangingLines -Text ('    ' + $centralLog) -Hang 4)) { Write-Host ($script:ui.Text + $l + $script:ui.Reset) }
} catch { Say ("Could not write the summary CSV: " + $_.Exception.Message) 'WARN' }
if ($passwordsKept.Count) { Write-UiBlank; Say (Get-PasswordChangeAdvice $passwordsKept) 'WARN' }
$failed = @($results | Where-Object { $_.Status -notin 'Success','DryRunPassed' }).Count
Write-AuditEntry -Outcome $(if ($failed) { 'FAILED' } else { 'SUCCESS' }) -Stage $(if ($DryRun) { 'dryrun' } elseif ($Mode -eq 'RepairKeytab') { 'repairkeytab' } elseif ($Mode -eq 'RepairCertificate') { 'repaircertificate' } else { 'upgrade' }) -Rows $results.Count -Detail ("failed=$failed tenants=" + (($plan.Tenant.Name | Select-Object -Unique) -join ',') + $(if ($passwordsKept.Count) { ' passwordsInEventLog=' + (@($passwordsKept | ForEach-Object { $_.Host }) -join ',') } else { '' }))
exit ([int]($failed -gt 0))
} catch {
    # An error that nothing above handled. Before 1.5.5 it ended the run with PowerShell's own
    # message and no log entry; the exit code stays 1.
    $unexpected = $_
    $where = if ($script:ErrorPath) { " Where it happened is in the error log, $($script:ErrorPath)." } else { ' Add -ErrorLog to record where it happened.' }
    try { Write-ErrorEntry ("Stopped by an unexpected error: " + $unexpected.Exception.Message + $where) 'unexpected' $unexpected } catch { }
    try { Write-AuditEntry -Outcome FAILED -Stage 'unexpected' -Detail $unexpected.Exception.Message } catch { }
    exit 1
} finally {
    # Every planned end of a run has written its audit line (Write-AuditEntry). A run that gets here
    # without one was stopped from outside, by Ctrl+C for one: write it now. (After Ctrl+C,
    # pwsh -File still reports exit code 0 for this script whatever the exit below says; it is not
    # forced with [Environment]::Exit, which would also close an operator's interactive shell.)
    if (-not $script:RunConcluded) {
        try { Write-AuditEntry -Outcome FAILED -Stage 'interrupted' -Detail 'stopped before the end of the run, by Ctrl+C or another stop from outside' } catch { }
        exit 1
    }
}
