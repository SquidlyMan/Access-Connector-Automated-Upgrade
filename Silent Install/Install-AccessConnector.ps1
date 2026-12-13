<#
.SYNOPSIS
    Silent install wrapper for the Omnissa Access Connector, with pre-flight
    validation and an audit trail.

.DESCRIPTION
    UNSUPPORTED: NOT an Omnissa product or offering, and not covered by any
    Omnissa support. Provided "AS IS", WITHOUT WARRANTY OF ANY KIND; use it at
    your own risk. The full disclaimer is at the top of -Help.

    Builds and runs the Access Connector silent install command with a single
    parameterized call. Supply everything up front via switches for unattended
    runs, or omit the passwords and get secure prompts. Secrets are held as
    SecureString and converted to plaintext only where the installer requires it
    on the command line. -InstallerPath, -ConfigFilePath and -Services are
    required: one left out is asked for on a console, and otherwise stops the
    run (exit 1). A password is asked for only when the run will use it.

    Runs through Start-Process (never cmd.exe), so service account passwords
    containing cmd metacharacters ( & % ( ) ) pass cleanly - the failure mode a
    .bat/.cmd hits silently on Kerberos Auth installs.

    Pre-flight checks (run in both -DryRun and real installs):
      - PFX  : loads the Kerberos SSL PFX with the supplied password. A true,
               reliable offline correctness check - wrong password fails here.
      - Config: confirms es-config.json is valid JSON, is a real es-config
               (tenant + passwordHash present), the passwordHash is well-formed,
               and the supplied config password meets Omnissa's documented rules.
               It does NOT verify the password against the stored hash: the hash
               is an application-specific salted/peppered scheme with no published
               algorithm, so it cannot be reproduced offline. A rules violation is
               flagged as a definite wrong password; a rules pass is only a hint.
               The installer remains the sole authority on password correctness,
               and the output/audit log say so explicitly.

    -DryRun runs pre-flight and prints the constructed command, then stops. A
    real run aborts before launching the installer if pre-flight hard-fails.
    A dry run ALWAYS runs the pre-flight checks, also for a connector that a
    real run would skip (already on the installer's version) or refuse (newer
    than the installer), and then says so in a "DRY RUN note" line.

    Switches that contradict each other, or that the run cannot use, are named
    before any work starts, as [ignored] or [note] lines; a command line that
    holds together prints none.

    Logs: every run writes its own log, AccessConnector_Audit_<stamp>.log, to
    the log folder (see -LogPath), alongside the MSI verbose log, and adds one
    line to an append-only audit log (-AuditLog). Errors are also written to an
    error log (-ErrorLog), made at the first error. Passwords are masked in all
    of them (one shorter than 4 characters, or of only white space, only in the
    MSI and uninstall logs). After a real run, the passwords the vendor
    installer recorded in its MSI and uninstall logs (base64-encoded) are
    replaced with asterisks.

    Version handling: the installed connector version (from the uninstall
    registry) is compared to the installer version (from -InstallerVersion, or
    the installer filename, or file metadata). Older installed -> upgrade; same
    version -> skip by default (this installer has no supported silent
    reconfigure; a plain same-version run is a no-op, and forcing REINSTALL is
    destructive - it deletes and recreates the services and leaves them stopped);
    same version with -ForceReinstall -> uninstall then fresh-install, which
    reapplies certs/creds and lets the installer start the services; newer
    installed -> stop and log, no downgrade.

    Service control: the four connector services (AccessDirectorySyncService,
    AccessKerberosAuthService, AccessUserAuthService, AccessVirtualAppService)
    are explicitly stopped before the installer runs and started afterward, with
    per-service pass/fail logged. On a reboot-pending exit code, the explicit
    start is skipped (services start after the reboot).

    Paths: all path parameters are resolved to absolute before the installer
    runs. MSI custom actions execute as SYSTEM from C:\WINDOWS\Installer, so a
    relative path would resolve there and silently fail - the es-config import
    and truststore load in particular.

    Kerberos verification: after a successful install with KerberosAuthService,
    the script verifies three things - (1) krb5.keytab exists and is non-empty,
    (2) krb5-setup.log carries no failure signatures ('Password set failed' is
    the PowerShell 7 empty-password symptom; a non-zero RESULT code is a ktpass
    failure), and (3) the certificate the eks service actually presents on its
    port matches the provided PFX by thumbprint (catching the case where the
    installer's self-signed cert is active instead). If the keytab is missing,
    empty, or /eks/health reports it missing, the script generates it by running
    the UNMODIFIED vendor setupKerberos.ps1 under Windows PowerShell 5.1 (the
    engine it was written for - it fails under PowerShell 7), restarts the
    Kerberos service, and re-probes /eks/health expecting 'true'. When the
    first probe already returns 'true', the Kerberos service is restarted once
    and re-verified, confirming it comes back healthy from a clean start with
    the keytab and certificate loaded. Requires
    domain rights (create machine account, ktpass, setspn). Only the lines the
    vendor script added to krb5-setup.log during this run are judged (it
    appends on every run). The served certificate is read by a TLS handshake of
    its own, which works under Windows PowerShell 5.1. A mismatch after a fresh
    install is an error. After an UPGRADE it is expected: the installer does not
    carry a PFX through an upgrade and serves a certificate of its own, so it is
    reported as a warning; put the PFX back with the fleet tool's
    -Mode RepairCertificate (its upgrades do this by themselves, with the
    same routine, proven inside one real upgrade).
    Suppress the whole step with -SkipKeytab.

    Conditional by design:
      - Service account (IS_NET_API_LOGON_*) is added only when Kerberos Auth
        or Virtual App is selected.
      - The Kerberos SSL PFX is added only when -SslCertPath is supplied.

    Note on the installer: passwords land on the process argument list at run
    time (a documented installer limitation - all silent passwords go on the
    command line). Anything that records process command lines keeps them
    after the run: the Security event log when the policy "Include command
    line in process creation events" is on (event 4688), Sysmon, or endpoint
    security software. Run on a trusted host where nothing records them. The
    fleet helper refuses to start an install where that policy is on, unless
    it is given -AllowPasswordsInEventLog; this script on its own does not
    refuse, but a real run warns where that policy is on.

    Run with -Help for the full help: parameters, worked examples, exit codes
    and logs.

.PARAMETER Help
    Show the help (parameters, worked examples, exit codes and logs) and exit.
    Nothing is checked or run; other parameters given with it are named as
    [ignored].

.PARAMETER InstallerPath
    Full path or UNC to the versioned Access Connector installer .exe. Pick the
    build here - version selection is nothing more than pointing at a different exe.
    Required: asked for when left out on a console; otherwise the run stops
    (exit 1).

.PARAMETER ConfigFilePath
    Path to the es-config.json downloaded from the Access console for this connector.
    Required: asked for when left out on a console; otherwise the run stops
    (exit 1).

.PARAMETER Services
    Comma-separated list of enterprise services to install. Valid values:
    DirectorySyncService, UserAuthService, KerberosAuthService, VirtualAppService.
    Any letter case. One comma-separated argument works too (powershell -File).
    Required: asked for when left out on a console; an unknown name stops the
    run (exit 1).

.PARAMETER ConfigFilePassword
    SecureString password for es-config.json. Omit to be prompted (masked).
    Allowed characters: letters, digits, and  @ ! , # $ { } ( ) _ + . < > ? *

.PARAMETER SslCertPassword
    SecureString password for the Kerberos SSL PFX. Omit to be prompted when
    -SslCertPath is supplied. A password with a double quote is refused by the
    pre-flight: the installer's command line cannot carry one.

.PARAMETER ServiceAccountPassword
    SecureString password for the domain service account. Omit to be prompted when
    -ServiceAccount is supplied and Kerberos Auth or Virtual App is selected.
    Allowed characters: letters, digits, and ! ( & % @ / = ? * , . #
    Others give a warning; a double quote is refused by the pre-flight,
    because the installer's command line cannot carry one.

.PARAMETER ProxyPassword
    SecureString password for an authenticated proxy. Omit to be prompted when
    -ProxyHost and -ProxyUser are supplied. A password with a double quote is
    refused by the pre-flight: the installer's command line cannot carry one.

.PARAMETER InstallDir
    Installation directory. Defaults to C:\Program Files\ when omitted.

.PARAMETER TrustStoreCertsPath
    Folder of CA certs (PEM/CER) to load into the connector truststore. Every cert
    in the folder is uploaded - keep identity PFX files out of this folder.

.PARAMETER SslCertPath
    Path to the Kerberos Auth SSL identity cert in PFX format. Only relevant with
    KerberosAuthService; given without it, it is still checked and passed to the
    installer, and a [note] says so.

.PARAMETER ServiceAccount
    Domain account to run Kerberos Auth / Virtual App, format DOMAIN\user.

.PARAMETER EnableFips
    Install in FIPS mode (Omnissa Access FedRAMP tenants only). Cannot be changed
    after install.

.PARAMETER DirectorySyncPort
    Directory Sync service port. Default 8080.

.PARAMETER UserAuthPort
    User Auth service port. Default 8090.

.PARAMETER KerberosAuthPort
    Kerberos Auth service port. Default 443. This is the only inbound port.

.PARAMETER VirtualAppPort
    Virtual App service port. Default 8008.

.PARAMETER ProxyHost
    Proxy server FQDN or IP. Adding this enables the proxy.

.PARAMETER ProxyPort
    Proxy server port.

.PARAMETER ProxyUser
    Proxy username. Adding this switches the proxy to Basic (authenticated).

.PARAMETER NonProxyHosts
    Hosts to reach directly, pipe-delimited, e.g. host1|host2.

.PARAMETER SyslogHost
    Syslog target(s), host:port, comma-separated for multiple.

.PARAMETER LogPath
    FOLDER for this run's own log (AccessConnector_Audit_<stamp>.log), the MSI
    verbose log and, when they run, the uninstall log and the keytab step's
    files. All are written here with timestamped names. Defaults to the current
    working folder. The folder is created if it does not exist. A folder only:
    a file is refused (exit 2).

.PARAMETER AuditLog
    Append-only audit log: one key=value line per run (time, user, host, script,
    version, outcome, stage, mode, action, versions, services, service account
    name, exit code, this run's own log, duration, and the first error of a
    failed run), never truncated; a header line is written once, when the file
    is made. A file, or a folder for Install-AccessConnector-audit.log; parent
    folders are created. Default: Install-AccessConnector-audit.log in -LogPath.

.PARAMETER ErrorLog
    Error log: each error with its time and the stage it stopped in, and for an
    unhandled error the line and stack trace. Appended; made only at the first
    error, so a clean run leaves none. A file, or a folder for
    Install-AccessConnector-errors.log; parent folders are created. Default:
    Install-AccessConnector-errors.log in -LogPath.

.PARAMETER ShowInstallerUI
    Show the basic MSI progress UI (/qb) during the install instead of fully
    silent (/qn). The basic UI has no interactive prompts, so the run stays
    unattended. No effect under -DryRun (nothing is executed).

.PARAMETER ValidateServiceAccount
    Additionally perform a live Active Directory bind to confirm the service
    account credentials authenticate (equivalent of the PFX check, for the
    domain account). Requires a reachable DC. Runs in -DryRun and real installs.
    CAUTION: this is a real authentication attempt - a wrong password on
    repeated runs can contribute to account lockout. Offline format and
    password-rule checks always run without this switch. When the domain
    refuses the sign-in, the run sets ServiceAccountRejected in the global
    object $InstallAccessConnectorResult, which the fleet helper reads.

.PARAMETER InstallerVersion
    Override the installer version used by the version gate (four numbers,
    n.n.n.n). If omitted, it is derived from the installer filename, then file
    metadata. Compared against the installed version: older installed ->
    upgrade, same -> skip (or uninstall and install fresh with -ForceReinstall),
    newer installed -> stop and log.

.PARAMETER ForceReinstall
    For a same-version box, uninstall the existing connector and then fresh-
    install, which reapplies certs/creds and lets the installer start the
    services. Without it, a same-version run is skipped (a plain rerun is a
    no-op, and REINSTALL is destructive for this installer). The connector
    re-registers with the Access console on reinstall, so refresh the
    Connectors page afterward. No effect when the version gate picks an
    upgrade or a fresh install (a [note] says so).

.PARAMETER ExtraMsiProperties
    A string of additional MSI properties appended verbatim to the installer's
    /v" ... " argument blob (e.g. "AWUPLOADCERT=1"). Intended for testing
    wizard-only internal InstallShield properties that the UI sequence sets but
    silent mode skips. Quote a value with spaces yourself, as \"value\"; a
    double quote without a backslash before it is refused by the pre-flight,
    because it would end the /v" ... " argument early. Shown in the log.

.PARAMETER SkipKeytab
    Skip the post-install Kerberos verification and remediation step (keytab
    check, krb5-setup.log check, served-certificate compare, and keytab
    generation via the vendor script under Windows PowerShell 5.1).

.PARAMETER DryRun
    Run pre-flight checks, write the logs, print the constructed command
    (passwords masked), then exit without installing.

.EXAMPLE
    # Asks for each required item and password left out
    .\Install-AccessConnector.ps1

.EXAMPLE
    # Directory Sync and User Auth with a truststore; asks for the
    # configuration file password
    .\Install-AccessConnector.ps1 `
        -InstallerPath C:\Staging\Installers\Access-Connector-Installer.exe `
        -ConfigFilePath C:\Staging\Configs\es-config.json `
        -Services DirectorySyncService,UserAuthService `
        -TrustStoreCertsPath C:\Staging\TrustedCerts

.EXAMPLE
    # Dry run of a Kerberos Auth connector: opens the PFX, signs in to the
    # domain with the service account and checks the configuration file;
    # installs nothing and touches no service
    .\Install-AccessConnector.ps1 -DryRun `
        -InstallerPath C:\Staging\Installers\Access-Connector-Installer.exe `
        -ConfigFilePath C:\Staging\Configs\es-config.json `
        -Services UserAuthService,KerberosAuthService `
        -SslCertPath C:\Staging\ChildCerts\connector1.example.local.pfx `
        -ServiceAccount EXAMPLE\svc-access -ValidateServiceAccount

.EXAMPLE
    # Unattended, with the audit and error logs in C:\Logs (the password
    # typed once into a variable, never on the command line)
    $cfg = Read-Host -AsSecureString 'es-config.json password'
    .\Install-AccessConnector.ps1 -ConfigFilePassword $cfg `
        -InstallerPath C:\Staging\Installers\Access-Connector-Installer.exe `
        -ConfigFilePath C:\Staging\Configs\es-config.json `
        -Services DirectorySyncService,UserAuthService `
        -LogPath C:\Logs -AuditLog C:\Logs\ -ErrorLog C:\Logs\

.EXAMPLE
    # Already on the installer's version: uninstall, then install fresh
    .\Install-AccessConnector.ps1 -ForceReinstall `
        -InstallerPath C:\Staging\Installers\Access-Connector-Installer.exe `
        -ConfigFilePath C:\Staging\Configs\es-config.json `
        -Services DirectorySyncService,UserAuthService

.EXAMPLE
    REM From cmd.exe: the comma-separated list works with -File
    powershell -ExecutionPolicy Bypass -File Install-AccessConnector.ps1 ^
      -InstallerPath C:\Staging\Installers\Access-Connector-Installer.exe ^
      -ConfigFilePath C:\Staging\Configs\es-config.json ^
      -Services DirectorySyncService,UserAuthService -DryRun

.EXAMPLE
    # The last five failed runs, from the audit log
    Select-String -Path C:\Logs\Install-AccessConnector-audit.log `
        -Pattern 'outcome=FAILED' | Select-Object -Last 5
#>

[CmdletBinding(PositionalBinding = $false)]
param(
    # Shows the help. The three items below are required, but checked in the script body, not by
    # PowerShell: a parameter PowerShell asks for itself would be asked before the notice.
    [switch]$Help,

    [string]$InstallerPath,

    [string]$ConfigFilePath,

    # One name per item, or one item of names separated by commas (as powershell -File passes it)
    [string[]]$Services,

    # Passwords - omit any of these to be prompted securely
    [securestring]$ConfigFilePassword,
    [securestring]$SslCertPassword,
    [securestring]$ServiceAccountPassword,
    [securestring]$ProxyPassword,

    [string]$InstallDir,
    [string]$TrustStoreCertsPath,

    # Kerberos Auth SSL identity cert (PFX). Only relevant with KerberosAuthService.
    [string]$SslCertPath,

    # Domain account for Kerberos Auth / Virtual App, format DOMAIN\user
    [string]$ServiceAccount,

    [switch]$EnableFips,

    [int]$DirectorySyncPort,
    [int]$UserAuthPort,
    [int]$KerberosAuthPort,
    [int]$VirtualAppPort,

    [string]$ProxyHost,
    [int]$ProxyPort,
    [string]$ProxyUser,
    [string]$NonProxyHosts,     # host1|host2

    [string]$SyslogHost,        # host:port  or  host:port,host:port

    # FOLDER for this run's own log + MSI verbose log. Default = working folder.
    [string]$LogPath = (Get-Location).Path,

    # Show the basic MSI progress UI (/qb) instead of fully silent (/qn)
    [switch]$ShowInstallerUI,

    # Live AD bind to verify the service account credentials (opt-in)
    [switch]$ValidateServiceAccount,

    # Override the installer version for the version gate (n.n.n.n).
    # If omitted, it is derived from the installer filename, then file metadata.
    [string]$InstallerVersion,

    # Same-version reapply: uninstall the existing connector, then fresh-install.
    # A plain same-version run is a no-op, and this installer has no supported
    # silent reconfigure. Fresh install reapplies certs/creds and starts services.
    [switch]$ForceReinstall,

    # Extra MSI properties appended verbatim to the /v" ... " blob, e.g.
    # "AWUPLOADCERT=1" - for testing wizard-only internal properties in silent mode.
    [string]$ExtraMsiProperties,

    # Skip the post-install Kerberos keytab generation/verification step.
    [switch]$SkipKeytab,

    [switch]$DryRun,

    # Append-only audit log and error log: a file, or a folder for the default name. Default: in -LogPath.
    [string]$AuditLog,
    [string]$ErrorLog
)

# The wrapper is released with the two FleetDeploy scripts and carries their version.
$script:Name         = 'Install-AccessConnector.ps1'
$script:Version      = '1.6.0'
$script:UiWidth      = 78
$script:Started      = Get-Date
$script:AuditPath    = $null     # -AuditLog: one line per run, append only
$script:ErrorPath    = $null     # -ErrorLog: made at the first error
$script:AuditWritten = $false
$script:AuditLogPath = $null     # this run's own log, AccessConnector_Audit_<stamp>.log (the fleet helper reads it)
$script:Stage        = 'logpath'
$script:FailStage    = ''
$script:Action       = ''
$script:RunMode      = 'Install'   # not $script:Mode: the main block's $mode is that same variable
$script:InstalledText = ''; $script:InstallerText = ''; $script:ServicesText = ''; $script:AccountText = ''
$script:FirstError   = ''
$script:LogWarned    = @{}
$script:SecretValues = New-Object System.Collections.Generic.List[string]

# --- screen: launch notice, disclaimer and help ---------------------------
# The same look as the fleet scripts: the notice at the top of every run, the full disclaimer in
# red at the top of -Help. Colour only on a console that shows it; plain text when the output is
# redirected (over SSH, in a task's console log) or NO_COLOR is set. All of it goes to the host
# with Write-Host only. The logs get plain text only: no colour code ever reaches a file.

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
function Write-UiCaption { param([string]$T) Write-Host ($script:ui.Dim + '  ' + $T + $script:ui.Reset) }
function Write-UiGroup { param([string]$T) Write-Host ''; Write-Host ($script:ui.Info + '  ' + $T + $script:ui.Reset) }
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
    Write-UiText 'Installs, upgrades or reinstalls the Omnissa Access Connector on this server with the vendor installer, silently, after pre-flight checks of the files and passwords, and keeps a record of each run. The installer it is pointed at decides the version installed.'
    Write-UiSection 'DESCRIPTION'
    Write-UiText 'Builds the installer''s silent command from these parameters and runs it with Start-Process (never cmd.exe), so passwords with cmd characters such as & % ( ) pass cleanly. Passwords are held as SecureString and turned into plain text only for the checks and the installer''s command line.'
    Write-UiText 'Run it by hand on one server, or let the fleet tool''s helper (Invoke-ConnectorUpgradeLocal.ps1) run it, which passes every item. -InstallerPath, -ConfigFilePath and -Services are required: one left out is asked for on a console, and otherwise stops the run. A password left out is asked for, masked, when the run will use it.'
    Write-UiText 'The version gate compares the installed connector with the installer (VERSION HANDLING). The connector services are stopped before the installer runs and started after it. -DryRun runs the pre-flight checks and prints the command (passwords masked), then stops; it runs them also for a connector a real run would skip or refuse, and says so in a "DRY RUN note" line.'
    Write-UiText 'After a successful install with the Kerberos Auth service, the keytab, the vendor''s krb5-setup.log and the certificate the service presents (by thumbprint, against the PFX) are checked. A missing or empty keytab is made with the unmodified vendor setupKerberos.ps1 under Windows PowerShell 5.1, which needs domain rights. After an upgrade, a certificate that is not the PFX''s is a warning: the installer does not carry a PFX through an upgrade (put it back with the fleet tool''s -Mode RepairCertificate). -SkipKeytab skips this step.'
    Write-UiText 'Every path is made absolute before the installer runs: its custom actions run as SYSTEM from C:\Windows\Installer, where a relative path would point elsewhere.'
    Write-UiSection 'PARAMETERS'
    Write-UiGroup 'Required (asked for when left out on a console)'
    Write-UiParam '-InstallerPath <path>' 'Full path or UNC path of the Access Connector installer (.exe). The version installed is this file''s: to install another version, point at another installer.'
    Write-UiParam '-ConfigFilePath <path>' 'The es-config.json downloaded from the Access console for this connector.'
    Write-UiParam '-Services <list>' 'The connector services to install, separated by commas: DirectorySyncService, UserAuthService, KerberosAuthService, VirtualAppService. Any letter case; an unknown name stops the run.'
    Write-UiGroup 'Passwords (SecureString; left out, asked for, masked)'
    Write-UiParam '-ConfigFilePassword <s>' 'Password of the es-config.json. Allowed characters: letters, digits and @ ! , # $ { } ( ) _ + . < > ? *'
    Write-UiParam '-SslCertPassword <s>' 'Password of the PFX; asked for only with -SslCertPath. A double quote is refused by the pre-flight: the installer''s command line cannot carry one.'
    Write-UiParam '-ServiceAccountPassword <s>' 'Password of -ServiceAccount; asked for only when the account is used (Kerberos Auth or Virtual App selected). Allowed characters: letters, digits and ! ( & % @ / = ? * , . # (others give a warning; a double quote is refused).'
    Write-UiParam '-ProxyPassword <s>' 'Password of -ProxyUser; asked for only with -ProxyHost and -ProxyUser. A double quote is refused.'
    Write-UiGroup 'Certificates and the service account'
    Write-UiParam '-TrustStoreCertsPath <dir>' 'Folder of CA certificates (.pem, .cer, .crt) loaded into the connector truststore. All of them are loaded: keep identity PFX files out of it.'
    Write-UiParam '-SslCertPath <pfx>' 'The Kerberos Auth service''s identity certificate, as a PFX. Meant for KerberosAuthService; given without it, it is still checked and passed to the installer, and a [note] says so.'
    Write-UiParam '-ServiceAccount <acct>' 'Domain account that runs the Kerberos Auth and Virtual App services, as DOMAIN\user. Not used when neither is selected (an [ignored] line says so).'
    Write-UiParam '-ValidateServiceAccount' 'Also sign in to Active Directory with the service account, to prove its password (needs a domain controller). A real sign-in: a wrong password, repeated, can lock the account. Skipped when the offline checks already fail.'
    Write-UiGroup 'Installer settings'
    Write-UiParam '-InstallDir <path>' 'Install folder. Default: C:\Program Files\.'
    Write-UiParam '-EnableFips' 'Install in FIPS mode (FedRAMP tenants only). It cannot be changed after the install.'
    Write-UiParam '-DirectorySyncPort <n>' 'Directory Sync service port. Default 8080.'
    Write-UiParam '-UserAuthPort <n>' 'User Auth service port. Default 8090.'
    Write-UiParam '-KerberosAuthPort <n>' 'Kerberos Auth service port, the only inbound one. Default 443.'
    Write-UiParam '-VirtualAppPort <n>' 'Virtual App service port. Default 8008.'
    Write-UiParam '-ProxyHost <host>' 'Proxy server name or IP address. Turns the outbound proxy on.'
    Write-UiParam '-ProxyPort <n>' 'Proxy port. Needs -ProxyHost.'
    Write-UiParam '-ProxyUser <name>' 'Proxy user name; makes the proxy authenticated (Basic). Needs -ProxyHost.'
    Write-UiParam '-NonProxyHosts <list>' 'Hosts reached directly, separated by |, for example host1|host2. Needs -ProxyHost.'
    Write-UiParam '-SyslogHost <host:port>' 'Syslog target as host:port; several separated by commas.'
    Write-UiParam '-ExtraMsiProperties <s>' 'More MSI properties, added as given to the installer''s /v"..." argument, for example AWUPLOADCERT=1. Quote a value with spaces as \"value\"; a double quote without a backslash before it is refused by the pre-flight. Shown in the log.'
    Write-UiGroup 'Version gate and run'
    Write-UiParam '-InstallerVersion <ver>' 'The installer version the version gate uses, as n.n.n.n. Default: read from the installer''s file name, then from its file details.'
    Write-UiParam '-ForceReinstall' 'For a connector already on the installer''s version: uninstall it, then install it fresh, which applies the certificates and passwords again and starts the services. It registers with the Access console again; refresh the Connectors page afterwards. No effect when the gate picks an upgrade or a fresh install (a [note] says so).'
    Write-UiParam '-SkipKeytab' 'Skip the checks of the Kerberos keytab, setup log and served certificate after the install, and the keytab generation.'
    Write-UiParam '-ShowInstallerUI' 'Show the installer''s basic progress window (/qb) instead of none (/qn). It asks nothing, so the run stays unattended. No effect with -DryRun.'
    Write-UiParam '-DryRun' 'Run the pre-flight checks, write the logs and print the command (passwords masked), then stop. Nothing is installed and no service is touched.'
    Write-UiGroup 'Logs'
    Write-UiParam '-LogPath <folder>' 'Folder for this run''s own log, the installer''s log and the keytab step''s files. A folder only (a file is refused); created when missing. Default: the current folder.'
    Write-UiParam '-AuditLog <path>' 'Append-only audit log, one line per run. A file, or a folder for Install-AccessConnector-audit.log; parent folders are created. Default: that file in -LogPath.'
    Write-UiParam '-ErrorLog <path>' 'Error log, made at the first error. A file, or a folder for Install-AccessConnector-errors.log; parent folders are created. Default: that file in -LogPath.'
    Write-UiParam '-Help' 'Show this help. Nothing is checked or run.'
    Write-UiSection 'EXAMPLES'
    Write-UiCaption '# Asks for each required item and password left out'
    Write-UiCmd '.\Install-AccessConnector.ps1'
    Write-Host ''
    Write-UiCaption '# Directory Sync and User Auth with a truststore; asks for the'
    Write-UiCaption '# configuration file password'
    Write-UiCmd '.\Install-AccessConnector.ps1 `'
    Write-UiCmd '    -InstallerPath C:\Staging\Installers\Access-Connector-Installer.exe `'
    Write-UiCmd '    -ConfigFilePath C:\Staging\Configs\es-config.json `'
    Write-UiCmd '    -Services DirectorySyncService,UserAuthService `'
    Write-UiCmd '    -TrustStoreCertsPath C:\Staging\TrustedCerts'
    Write-Host ''
    Write-UiCaption '# Dry run of a Kerberos Auth connector: opens the PFX, signs in to the'
    Write-UiCaption '# domain with the service account and checks the configuration file;'
    Write-UiCaption '# installs nothing and touches no service'
    Write-UiCmd '.\Install-AccessConnector.ps1 -DryRun `'
    Write-UiCmd '    -InstallerPath C:\Staging\Installers\Access-Connector-Installer.exe `'
    Write-UiCmd '    -ConfigFilePath C:\Staging\Configs\es-config.json `'
    Write-UiCmd '    -Services UserAuthService,KerberosAuthService `'
    Write-UiCmd '    -SslCertPath C:\Staging\ChildCerts\connector1.example.local.pfx `'
    Write-UiCmd '    -ServiceAccount EXAMPLE\svc-access -ValidateServiceAccount'
    Write-Host ''
    Write-UiCaption '# Unattended, with the audit and error logs in C:\Logs (the password'
    Write-UiCaption '# typed once into a variable, never on the command line)'
    Write-UiCmd '$cfg = Read-Host -AsSecureString ''es-config.json password'''
    Write-UiCmd '.\Install-AccessConnector.ps1 -ConfigFilePassword $cfg `'
    Write-UiCmd '    -InstallerPath C:\Staging\Installers\Access-Connector-Installer.exe `'
    Write-UiCmd '    -ConfigFilePath C:\Staging\Configs\es-config.json `'
    Write-UiCmd '    -Services DirectorySyncService,UserAuthService `'
    Write-UiCmd '    -LogPath C:\Logs -AuditLog C:\Logs\ -ErrorLog C:\Logs\'
    Write-Host ''
    Write-UiCaption '# Already on the installer''s version: uninstall, then install fresh'
    Write-UiCmd '.\Install-AccessConnector.ps1 -ForceReinstall `'
    Write-UiCmd '    -InstallerPath C:\Staging\Installers\Access-Connector-Installer.exe `'
    Write-UiCmd '    -ConfigFilePath C:\Staging\Configs\es-config.json `'
    Write-UiCmd '    -Services DirectorySyncService,UserAuthService'
    Write-Host ''
    Write-UiCaption 'REM From cmd.exe: the comma-separated list works with -File'
    Write-UiCmd 'powershell -ExecutionPolicy Bypass -File Install-AccessConnector.ps1 ^'
    Write-UiCmd '  -InstallerPath C:\Staging\Installers\Access-Connector-Installer.exe ^'
    Write-UiCmd '  -ConfigFilePath C:\Staging\Configs\es-config.json ^'
    Write-UiCmd '  -Services DirectorySyncService,UserAuthService -DryRun'
    Write-Host ''
    Write-UiCaption '# The last five failed runs, from the audit log'
    Write-UiCmd 'Select-String -Path C:\Logs\Install-AccessConnector-audit.log `'
    Write-UiCmd '    -Pattern ''outcome=FAILED'' | Select-Object -Last 5'
    Write-Host ''
    Write-UiCaption '# Every error line of the runs'' own logs in C:\Logs'
    Write-UiCmd 'Select-String -Path C:\Logs\AccessConnector_Audit_*.log -Pattern ''\[ERROR'''
    Write-UiSection 'OUTPUT'
    Write-UiText 'Each step on screen, as it is written to this run''s own log. Exit code:'
    Write-UiParam '0' 'Success; a skip (already on the installer''s version); or a dry run whose pre-flight passed.'
    Write-UiParam '1' 'A required item missing or wrong; the pre-flight failed; stopped because the installed version is newer than the installer (a dry run of such a connector too); a service did not start; the keytab or certificate check failed; or an unhandled error.'
    Write-UiParam '2' '-LogPath, -AuditLog or -ErrorLog cannot be used.'
    Write-UiParam '3010, 1641' 'Success; a reboot is required (3010) or was started (1641).'
    Write-UiParam 'Any other' 'The installer''s or msiexec''s own exit code: the install, or the uninstall of -ForceReinstall, failed.'
    Write-UiText 'Every run (not -Help) also leaves the object $InstallAccessConnectorResult in the global scope, for a script that runs this one in the same PowerShell session, as the fleet helper does: its ServiceAccountRejected is true when the domain refused the service account''s live sign-in (-ValidateServiceAccount). It is set from the domain''s answer, not from a message, so a password masked in the messages cannot hide it.'
    Write-UiSection 'LOGGING'
    Write-UiText 'In -LogPath, for each run: AccessConnector_Audit_<stamp>.log, this run''s own log (the settings, every check and step, the result; a dry run''s "DRY RUN note:" line, which the fleet helper reads); AccessConnector_MSI_<stamp>.log, the vendor installer''s verbose log; AccessConnector_Uninstall_<stamp>.log with -ForceReinstall; run-keytab_<stamp>.ps1 and keytab-console_<stamp>.log when the keytab is made.'
    Write-UiText 'Audit log (-AuditLog; default Install-AccessConnector-audit.log in -LogPath): one key=value line per run on every exit path, appended, never truncated; its header line is written once. It holds the time, user, host, script, version, outcome (SUCCESS or FAILED), stage, mode, action, installed and installer versions, services, the service account''s name, exit code, this run''s own log, duration and, for a failure, the first error.'
    Write-UiText 'Error log (-ErrorLog; default Install-AccessConnector-errors.log in -LogPath): made at the first error only; each error with its time and stage, and for an unhandled error the line and stack trace.'
    Write-UiText 'Every message, on screen and in every log, is masked: a password is replaced with asterisks, also where the white space inside it was changed (two spaces made one, a tab, a line break). A password shorter than 4 characters, or of only white space, is masked only in the vendor installer''s logs below, because anywhere else it cannot be told from ordinary text; and where the white space inside a password was changed, it is found only when it has 4 or more characters that are not white space. The vendor installer itself records the passwords it was given, base64-encoded, in its MSI and uninstall logs; after a real run this script replaces them there with asterisks and says how many.'
    Write-UiSection 'VERSION HANDLING'
    Write-UiText 'The installed version (uninstall registry) against the installer''s (-InstallerVersion, else its file name, else its file details):'
    Write-UiParam 'Not installed' 'Fresh install.'
    Write-UiParam 'Older installed' 'Upgrade.'
    Write-UiParam 'Same version' 'Skip: nothing installed, no service touched (exit 0). With -ForceReinstall: uninstall, then a fresh install.'
    Write-UiParam 'Newer installed' 'Stop and log (exit 1); no downgrade.'
    Write-UiParam 'Not readable' 'Install without the gate; give -InstallerVersion.'
    Write-UiText 'A -DryRun runs the pre-flight checks in every case and says in a "DRY RUN note" line when a real run would skip or stop.'
    Write-UiSection 'SERVICES'
    Write-UiText 'Stopped before the installer runs and started after it: AccessDirectorySyncService, AccessKerberosAuthService, AccessUserAuthService, AccessVirtualAppService. On a reboot-pending exit code they are not started; they start after the reboot.'
    Write-UiSection 'PRE-FLIGHT'
    Write-UiText 'Runs in -DryRun and real installs; a real run stops before the services are touched when a check fails:'
    Write-UiParam 'PFX' 'Opened with its password (a true offline check). A password with a double quote is refused.'
    Write-UiParam 'Config' 'Valid JSON, an es-config (tenant and passwordHash), the hash''s shape, and the password''s complexity. The password is NOT checked against the stored hash (no published algorithm): only the installer can confirm it.'
    Write-UiParam 'Account' 'DOMAIN\user form and the characters Kerberos allows (offline; a double quote is refused, others give a warning). -ValidateServiceAccount adds a live sign-in, skipped when these already fail.'
    Write-UiParam 'Truststore' 'The folder exists; a warning when it holds no .pem, .cer or .crt file.'
    Write-UiParam 'Proxy' '-ProxyHost given with -ProxyPort, -ProxyUser or -NonProxyHosts; a proxy password given, without a double quote.'
    Write-UiParam 'Extra MSI' 'No double quote without a backslash before it.'
    Write-UiSection 'NOTES - PASSWORDS AND EVENT LOGS'
    Write-UiText 'The vendor installer takes the passwords only on its command line. Anything that records process command lines keeps them after the run: the Security event log when the policy "Include command line in process creation events" is on (event 4688), Sysmon, or endpoint security software. Run where nothing records them.'
    Write-UiText 'Where that policy is on, a real run of this script warns and goes on. The fleet helper refuses such a run unless it is given -AllowPasswordsInEventLog. Neither can see Sysmon or endpoint security software.'
    Write-UiSection 'REQUIREMENTS'
    Write-UiText 'Windows PowerShell 5.1, in an elevated session on the connector server. For the keytab step of a Kerberos Auth install: domain rights (create a computer account, ktpass, setspn). For -ValidateServiceAccount: a domain controller in reach.'
    Write-UiSection 'ABOUT'
    Write-UiText "Version $($script:Version), released with the fleet tool's Invoke-AccessConnectorUpgrade.ps1 and Invoke-ConnectorUpgradeLocal.ps1 of the same version. MIT License; see the LICENSE file. Comment-based help: Get-Help .\Install-AccessConnector.ps1 -Full"
    Write-UiSection 'DOCUMENTATION'
    Write-UiText 'The Omnissa Access Connector installation guide of your connector version (silent install properties), and, in this tool''s docs folder, How-It-Works.md, Command-Reference.md and Troubleshooting.md.'
    Write-Host ''
}

# The [ignored] and [note] lines: what the bound parameters ask for that this run cannot do, or
# will not do the way it looks. No side effects: from the bound parameters (a dictionary), the
# selected services (canonical names), and the version gate's action (fresh, upgrade, skip,
# blocked, forcereinstall, undetermined; empty when not yet decided). -HelpOnly: only the
# parameters that -Help ignores. A command line that holds together gets nothing.
function Get-SwitchConflict {
    param($Bound, [string[]]$Services, [string]$Action, [switch]$HelpOnly)
    $common = 'Verbose','Debug','ErrorAction','WarningAction','InformationAction','ErrorVariable','WarningVariable','InformationVariable','OutVariable','OutBuffer','PipelineVariable'
    $on = @{}
    foreach ($k in @($Bound.Keys)) {
        if ($common -contains $k) { continue }
        $v = $Bound[$k]
        if ($v -is [System.Management.Automation.SwitchParameter]) { $v = $v.IsPresent }
        if ($null -eq $v) { continue }
        if ($v -is [bool] -and -not $v) { continue }
        if ($v -is [string] -and $v -eq '') { continue }
        if ($v -is [int] -and $v -eq 0) { continue }
        $on[$k] = $true
    }
    $out = @()
    if ($HelpOnly) {
        $rest = @($on.Keys | Where-Object { $_ -ne 'Help' } | Sort-Object)
        if ($rest.Count) { $out += ('[ignored] ' + (($rest | ForEach-Object { '-' + $_ }) -join ', ') + ': -Help only shows the help; nothing is checked or run.') }
        return $out
    }
    $kas = (@($Services) -contains 'KerberosAuthService')
    $needSvc = $kas -or (@($Services) -contains 'VirtualAppService')
    if ($on['SslCertPassword'] -and -not $on['SslCertPath']) { $out += '[ignored] -SslCertPassword: there is no -SslCertPath, so there is no PFX to open.' }
    if ($on['ServiceAccountPassword'] -and -not $on['ServiceAccount']) { $out += '[ignored] -ServiceAccountPassword: there is no -ServiceAccount.' }
    if ($on['ServiceAccount'] -and -not $needSvc) { $out += '[ignored] -ServiceAccount: neither Kerberos Auth nor Virtual App is selected, so the account and its password are not used.' }
    if ($needSvc -and -not $on['ServiceAccount']) { $out += '[note] Kerberos Auth or Virtual App is selected without -ServiceAccount: Kerberos initialization will fail after the install until a domain account is set.' }
    if ($on['ValidateServiceAccount']) {
        if (-not $on['ServiceAccount']) { $out += '[ignored] -ValidateServiceAccount: there is no -ServiceAccount to check.' }
        elseif (-not $needSvc) { $out += '[ignored] -ValidateServiceAccount: the service account is not used (neither Kerberos Auth nor Virtual App is selected), so it is not checked.' }
    }
    if ($on['ProxyPassword'] -and -not $on['ProxyUser']) { $out += '[ignored] -ProxyPassword: there is no -ProxyUser.' }
    if (-not $on['ProxyHost']) {
        $px = @('ProxyPort', 'ProxyUser', 'NonProxyHosts' | Where-Object { $on[$_] } | ForEach-Object { '-' + $_ })
        if ($px.Count) { $out += ('[note] ' + ($px -join ', ') + ' need -ProxyHost: without it the proxy is not turned on, and the pre-flight fails.') }
    }
    if ($on['ShowInstallerUI'] -and $on['DryRun']) { $out += '[ignored] -ShowInstallerUI: -DryRun runs no installer.' }
    if ($on['SkipKeytab']) {
        if ($on['DryRun']) { $out += '[ignored] -SkipKeytab: -DryRun runs no installer, so there is no keytab step to skip.' }
        elseif (-not $kas) { $out += '[ignored] -SkipKeytab: Kerberos Auth is not selected, so there is no keytab step.' }
    }
    foreach ($p in @(@('DirectorySyncPort', 'DirectorySyncService', 'Directory Sync'), @('UserAuthPort', 'UserAuthService', 'User Auth'),
                     @('KerberosAuthPort', 'KerberosAuthService', 'Kerberos Auth'), @('VirtualAppPort', 'VirtualAppService', 'Virtual App'))) {
        if ($on[$p[0]] -and (@($Services) -notcontains $p[1])) { $out += ('[note] -' + $p[0] + ': ' + $p[2] + ' is not selected; the port is still passed to the installer.') }
    }
    if ($on['SslCertPath'] -and -not $kas) { $out += '[note] -SslCertPath: the PFX is for the Kerberos Auth service, which is not selected; it is still checked and passed to the installer.' }
    if ($on['ForceReinstall'] -and $Action -and $Action -ne 'forcereinstall') {
        $what = @{ fresh = 'a fresh install (no connector is installed)'; upgrade = 'an upgrade'; skip = 'a skip'
                   blocked = 'no install (the installed version is newer than the installer)'; undetermined = 'an install without the version gate (a version could not be read)' }[$Action]
        if (-not $what) { $what = $Action }
        $out += ("[note] -ForceReinstall acts only on a connector already on the installer's version; the version gate chose " + $what + '.')
    }
    return $out
}

# --- entry point: the notice comes first in every run, -Help included -------
# Nothing is Mandatory and nothing is validated by PowerShell, so nothing is asked or refused
# before the notice: the required items are checked below, in the body.
Initialize-UiStyle
Show-LaunchNotice
if ($Help) {
    foreach ($c in @(Get-SwitchConflict -Bound $PSBoundParameters -HelpOnly)) { Write-Host ($script:ui.Caution + $c + $script:ui.Reset) }
    Show-Help
    return
}

# --- secrets, audit log, error log and this run's own log --------------------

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
function Resolve-LogPath { param([string]$Value, [string]$DefaultName)
    # A file, or a folder (an existing one, or a path ending in \ or /) for the default name.
    # Parent folders are created; a folder that cannot be created throws.
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    $v = $Value.Trim()
    if ((Test-Path -LiteralPath $v -PathType Container) -or $v.EndsWith('\') -or $v.EndsWith('/')) { $v = Join-Path $v $DefaultName }
    $dir = Split-Path -Parent $v
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop }
    return $v }
function Write-LogWarning { param([string]$Path, $ErrorRecord)
    # A log that cannot be written is said once per file, on screen; the run goes on.
    if (-not $Path -or $script:LogWarned.ContainsKey($Path)) { return }
    $script:LogWarned[$Path] = $true
    $why = ''; if ($ErrorRecord) { $why = ': ' + $ErrorRecord.Exception.Message }
    $line = "[{0}] [{1,-5}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), 'WARN', (Protect-Text ("Could not write the log $Path$why. The run goes on; this log is not reported again."))
    Write-Host ($script:ui.Caution + $line + $script:ui.Reset) }
function Write-ErrorEntry { param([string]$Message, [string[]]$Detail)
    # The error log (-ErrorLog): made at the first error, with its header once; appended, never
    # truncated. One line per error with its stage; $Detail (an unhandled error's line and stack
    # trace) goes here only. Masked like every other output.
    $m = Protect-Text $Message
    if (-not $script:FirstError) { $script:FirstError = $m }
    if (-not $script:ErrorPath) { return }
    try {
        $stamp = (Get-Date).ToString('o')
        $st = ''; if ($script:Stage) { $st = " [$($script:Stage)]" }
        $lines = @("$stamp [ERROR]$st $m")
        # each detail masked before it is split into lines and trimmed
        foreach ($d in @($Detail)) { if ($d) { foreach ($dl in ((Protect-Text ([string]$d)) -split "`r?`n")) { if ($dl.Trim()) { $lines += ("$stamp [TRACE]   " + $dl.TrimEnd()) } } } }
        if (-not (Test-Path -LiteralPath $script:ErrorPath)) { Add-Content -LiteralPath $script:ErrorPath -Encoding utf8 -Value ("# $($script:Name) error log - created $stamp") -ErrorAction Stop }
        Add-Content -LiteralPath $script:ErrorPath -Encoding utf8 -Value $lines -ErrorAction Stop
    } catch { Write-LogWarning $script:ErrorPath $_ } }
function Write-AuditEntry { param([string]$Outcome, [int]$Exit, [string]$Detail)
    # The audit log (-AuditLog): one key=value line per run, on every exit path; appended, never
    # truncated, its header written once, when the file is made. Names an account, never a password.
    if (-not $script:AuditPath -or $script:AuditWritten) { return }
    $script:AuditWritten = $true
    try {
        $f = [ordered]@{ time = (Get-Date).ToString('o'); user = [Environment]::UserName; host = [Environment]::MachineName
            script = $script:Name; version = $script:Version; outcome = $Outcome }
        if ($script:Stage) { $f['stage'] = $script:Stage }
        $f['mode'] = $script:RunMode
        if ($script:Action) { $f['action'] = $script:Action }
        if ($script:InstalledText) { $f['installed'] = $script:InstalledText }
        if ($script:InstallerText) { $f['installer'] = $script:InstallerText }
        if ($script:ServicesText) { $f['services'] = $script:ServicesText }
        if ($script:AccountText) { $f['serviceAccount'] = $script:AccountText }
        $f['exit'] = $Exit
        if ($script:AuditLogPath -and (Test-Path -LiteralPath $script:AuditLogPath)) { $f['runLog'] = $script:AuditLogPath }
        $f['durationSec'] = [math]::Round(((Get-Date) - $script:Started).TotalSeconds, 1)
        # masked before its white space is folded
        if ($Detail) { $f['detail'] = ((Protect-Text $Detail) -replace '\s+', ' ').Trim() }
        $line = ($f.GetEnumerator() | ForEach-Object { $v = Protect-Text ([string]$_.Value)
            if ($v -match '[\s"]') { '{0}="{1}"' -f $_.Key, ($v -replace '"', "'") } else { '{0}={1}' -f $_.Key, $v } }) -join ' '
        if (-not (Test-Path -LiteralPath $script:AuditPath)) { Add-Content -LiteralPath $script:AuditPath -Encoding utf8 -Value ("# $($script:Name) audit log - append only - created " + (Get-Date).ToString('o')) -ErrorAction Stop }
        Add-Content -LiteralPath $script:AuditPath -Value $line -Encoding utf8 -ErrorAction Stop
    } catch { Write-LogWarning $script:AuditPath $_ } }

# This run's own log (AccessConnector_Audit_<stamp>.log) and the screen: the same plain line in
# both; the screen line is coloured from $script:ui, which is empty when colour is off.
function Add-AuditRaw {
    param([string]$Text)
    $t = Protect-Text $Text
    if ($script:AuditLogPath) { try { Add-Content -Path $script:AuditLogPath -Value $t -ErrorAction Stop } catch { Write-LogWarning $script:AuditLogPath $_ } }
    Write-Host $t
}

function Write-Audit {
    param(
        [ValidateSet('INFO','OK','WARN','ERROR')][string]$Level='INFO',
        [Parameter(Mandatory)][string]$Message,
        # an ERROR goes to the error log too; -ErrorDetail goes there only, -NoErrorLog keeps it out
        [string[]]$ErrorDetail,
        [switch]$NoErrorLog
    )
    $m = Protect-Text $Message
    $line = "[{0}] [{1,-5}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $m
    if ($script:AuditLogPath) { try { Add-Content -Path $script:AuditLogPath -Value $line -ErrorAction Stop } catch { Write-LogWarning $script:AuditLogPath $_ } }
    if ($Level -eq 'ERROR' -and -not $NoErrorLog) { Write-ErrorEntry -Message $m -Detail $ErrorDetail }
    $c = $script:ui.Text
    if ($Level -eq 'OK') { $c = $script:ui.Ok } elseif ($Level -eq 'WARN') { $c = $script:ui.Caution } elseif ($Level -eq 'ERROR') { $c = $script:ui.Warn }
    Write-Host ($c + $line + $script:ui.Reset)
}

# --- helpers -------------------------------------------------------------

$DQ = [char]34   # avoids PowerShell quote-escaping pain in the /v" ... " blob

function ConvertTo-Plain {
    param([securestring]$Secure)
    if (-not $Secure) { return $null }
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try   { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

# Wrap only values containing whitespace in escaped quotes for the MSI /v blob.
# A double quote inside a value is NOT escaped: it would end the /v argument early,
# so the pre-flight refuses a password that holds one (configuration file by its
# complexity rule, PFX, service account and proxy by their own checks).
function Protect-Value {
    param([string]$Value)
    if ($Value -match '\s') { "\$DQ$Value\$DQ" } else { $Value }
}

# PFX pre-flight - loads the PFX with its password. Uses the SecureString overload
# so the password is not turned into plaintext for the check itself.
function Test-Pfx {
    param([string]$Path,[securestring]$Password)
    $r = [pscustomobject]@{ Ok=$false; Message='' }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        $r.Message = "file not found: $Path"; return $r
    }
    if (-not $Password) { $Password = (New-Object System.Security.SecureString) }
    $cert = $null
    try {
        $flags = [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet
        $cert  = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([string]$Path, $Password, $flags)
        $r.Ok  = $true
        $r.Message = "opened OK - Subject '$($cert.Subject)', Thumbprint $($cert.Thumbprint), NotAfter $($cert.NotAfter.ToString('yyyy-MM-dd'))"
    }
    catch [System.Security.Cryptography.CryptographicException] {
        $r.Message = "password rejected or file unreadable: $($_.Exception.Message)"
    }
    catch {
        $r.Message = "load error: $($_.Exception.Message)"
    }
    finally { if ($cert) { $cert.Dispose() } }
    return $r
}

# Config pre-flight - JSON validity, es-config structure, password-hash SHAPE,
# and a password COMPLEXITY gate. It does NOT verify the password against the
# stored hash. The hash ("version:iterations:salt:salt2:digest", 73-byte digest)
# is an application-specific salted/peppered scheme with no published algorithm,
# so it cannot be reproduced offline - the installer is the only authority on
# whether the password is actually correct. What this DOES catch: a corrupt or
# wrong file, an edited/truncated hash, and a password that cannot possibly be
# correct because it violates Omnissa's documented complexity rules.
function Test-ConfigFile {
    param([string]$Path,[string]$Password)
    $r = [pscustomobject]@{ Ok=$false; HardFail=$true; Messages=@(); Notes=@() }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        $r.Messages += "file not found: $Path"; return $r
    }
    try {
        $raw  = Get-Content -Raw -LiteralPath $Path -ErrorAction Stop
        $json = $raw | ConvertFrom-Json -ErrorAction Stop
    } catch {
        $r.Messages += "not valid JSON (corrupt or wrong file): $($_.Exception.Message)"; return $r
    }

    $hasTenant = [bool]($json.tenantURL -or $json.tenantId -or ($raw -match '(?i)tenant'))
    $hashVal   = "$($json.passwordHash)"
    $hasHash   = -not [string]::IsNullOrEmpty($hashVal)
    if (-not $hasTenant) { $r.Messages += "no tenant field found - may not be an es-config.json" }
    if (-not $hasHash)   { $r.Messages += "no passwordHash field found - may not be an es-config.json" }

    # passwordHash SHAPE check (catches a truncated/edited hash). Not a password check.
    $shapeOk = $false
    if ($hasHash) {
        if ($hashVal -match '^\d+:\d+:[0-9a-fA-F]{16,}:[0-9a-fA-F]{16,}:[0-9a-fA-F]{32,}$') {
            $shapeOk = $true
            $r.Notes += "passwordHash shape OK (version:iterations:salt:salt2:digest)."
        } else {
            $r.Messages += "passwordHash is present but malformed (unexpected shape) - file may be edited or corrupt"
        }
    }

    # Password COMPLEXITY gate - a violation means the password cannot be correct,
    # since Omnissa enforces these rules when it generates the file. A pass here is
    # only a format hint; it is NOT proof the password matches the stored hash.
    $complexityFail = $false
    if ([string]::IsNullOrEmpty($Password)) {
        $r.Messages += "no config password supplied"
        $complexityFail = $true
    } else {
        $issues = @()
        if ($Password.Length -lt 14)                                       { $issues += "under 14 characters" }
        if ($Password -notmatch '[0-9]')                                   { $issues += "no digit" }
        if ($Password -notmatch '[A-Z]')                                   { $issues += "no uppercase" }
        if ($Password -notmatch '[@!,#\$\{\}\(\)_\+\.\<\>\?\*]')           { $issues += "no allowed special character" }
        if ($Password -match    '[^A-Za-z0-9@!,#\$\{\}\(\)_\+\.\<\>\?\*]') { $issues += "contains a disallowed character" }
        if ($issues.Count) {
            $r.Messages += "config password CANNOT be correct - it violates the documented rules ($($issues -join ', '))"
            $complexityFail = $true
        } else {
            $r.Notes += "config password meets documented complexity rules (format hint only - NOT proof it is the correct password)."
        }
    }

    $structuralOk = ($hasTenant -and $hasHash -and $shapeOk)
    $r.Ok       = ($structuralOk -and -not $complexityFail)
    $r.HardFail = (-not $structuralOk -or $complexityFail)
    return $r
}

# Service account pre-flight - DOMAIN\user format + Kerberos-allowed password
# chars (offline). With -Live, also binds to AD to confirm the credentials
# authenticate. CAUTION: a live check with a wrong password is a real auth
# attempt and, repeated, can contribute to account lockout. So it is skipped
# when the offline checks have already failed the pre-flight.
# Messages: every warning or problem, and the checks skipped, not requested
# or that could not run (printed at WARN).
# Passed: what a check that ran found right (printed at OK).
function Test-ServiceAccount {
    param([string]$Account,[string]$Password,[switch]$Live)
    # Rejected (1.6.0): the domain refused the live sign-in (-Live), taken from the answer of
    # ValidateCredentials itself, not from a message, which is masked where it is shown. Only then:
    # not for a check that was skipped, not requested or could not run.
    $r = [pscustomobject]@{ Ok=$true; HardFail=$false; Messages=@(); Passed=@(); Rejected=$false }

    if ($Account -notmatch '^[^\\/@]+\\[^\\/@]+$') {
        $r.Messages += "username is not in DOMAIN\user format: '$Account'"
        $r.Ok = $false; $r.HardFail = $true
    }

    if ([string]::IsNullOrEmpty($Password)) {
        $r.Messages += "no service account password supplied"
    } elseif ($Password -match '"') {
        # it would end the installer's /v"..." argument early, after the services are stopped
        $r.Messages += "password contains a double quote, which the installer's command line cannot carry"
        $r.Ok = $false; $r.HardFail = $true
    } elseif ($Password -match '[^A-Za-z0-9!\(\)&%@/=\?\*,\.#]') {
        $r.Messages += "password contains characters outside the Kerberos-allowed set (install may fail silently)"
    }

    if ($Live -and $r.HardFail) {
        $r.Messages += "live AD credential check skipped: the checks above already fail the pre-flight, so no sign-in was attempted"
    } elseif ($Live -and $Account -match '\\') {
        $domain, $user = $Account -split '\\', 2
        try {
            Add-Type -AssemblyName System.DirectoryServices.AccountManagement -ErrorAction Stop
            $ctx = New-Object System.DirectoryServices.AccountManagement.PrincipalContext('Domain', $domain)
            try {
                if ($ctx.ValidateCredentials($user, $Password)) {
                    $r.Passed += "credentials validated against domain '$domain'"
                } else {
                    $r.Messages += "domain '$domain' rejected the credentials for '$Account' (wrong username or password)"
                    $r.Ok = $false; $r.HardFail = $true; $r.Rejected = $true
                }
            } finally { $ctx.Dispose() }
        } catch {
            $r.Messages += "live credential check could not run (no DC reachable or AccountManagement unavailable): $($_.Exception.Message) - deferred to installer"
        }
    } elseif (-not $Live) {
        $r.Messages += "live AD credential check not requested (add -ValidateServiceAccount to authenticate against the domain)"
    }

    return $r
}

# --- version detection + service control ---------------------------------

$ConnectorServices = @(
    'AccessDirectorySyncService',
    'AccessKerberosAuthService',
    'AccessUserAuthService',
    'AccessVirtualAppService'
)

# Normalize a version string to a 4-part [version] (drops leading zeros, pads).
function ConvertTo-NormVersion {
    param([string]$Value)
    if (-not $Value) { return $null }
    $m = [regex]::Match($Value, '\d+(\.\d+){0,3}')
    if (-not $m.Success) { return $null }
    $parts = @($m.Value.Split('.') | ForEach-Object { [int]$_ })
    while ($parts.Count -lt 4) { $parts += 0 }
    return [version]("{0}.{1}.{2}.{3}" -f $parts[0],$parts[1],$parts[2],$parts[3])
}

# Installer version: explicit override > filename version token > file metadata.
function Get-InstallerVersion {
    param([string]$Path,[string]$Override)
    if ($Override) { return (ConvertTo-NormVersion $Override) }
    $name = [System.IO.Path]::GetFileNameWithoutExtension($Path)
    $mm = [regex]::Matches($name, '\d+\.\d+(\.\d+){0,2}')
    if ($mm.Count) { return (ConvertTo-NormVersion $mm[$mm.Count-1].Value) }
    try {
        $vi = (Get-Item -LiteralPath $Path).VersionInfo
        foreach ($c in @($vi.ProductVersion,$vi.FileVersion)) {
            $nv = ConvertTo-NormVersion $c
            if ($nv -and $nv.Major -gt 0) { return $nv }
        }
    } catch { }
    return $null
}

# Installed connector (highest match) from the uninstall registry keys.
function Get-InstalledConnectorVersion {
    $roots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    $found = @()
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
            $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
            if ($p.DisplayName -and $p.DisplayName -match '(?i)(access connector|identity manager connector)') {
                $found += [pscustomobject]@{
                    Name        = $p.DisplayName
                    Version     = $p.DisplayVersion
                    Norm        = (ConvertTo-NormVersion $p.DisplayVersion)
                    ProductCode = $_.PSChildName
                    Uninstall   = $p.UninstallString
                }
            }
        }
    }
    return $found
}

# Stop the connector services that exist (installer also stops them, but stopping
# first avoids file locks; sometimes the installer's own stop/start is unreliable).
function Stop-ConnectorServices {
    foreach ($n in $ConnectorServices) {
        $svc = Get-Service -Name $n -ErrorAction SilentlyContinue
        if (-not $svc) { continue }
        if ($svc.Status -eq 'Stopped') { Write-Audit -Level INFO -Message "Service $n already stopped."; continue }
        try {
            Stop-Service -Name $n -Force -ErrorAction Stop
            Write-Audit -Level OK -Message "Stopped service $n."
        } catch {
            Write-Audit -Level ERROR -Message "Failed to stop service ${n}: $($_.Exception.Message)"
        }
    }
}

# Start the connector services that exist. Returns the names that failed to start.
function Start-ConnectorServices {
    $failed = @()
    foreach ($n in $ConnectorServices) {
        $svc = Get-Service -Name $n -ErrorAction SilentlyContinue
        if (-not $svc) { continue }
        if ($svc.Status -eq 'Running') { Write-Audit -Level INFO -Message "Service $n already running."; continue }
        try {
            Start-Service -Name $n -ErrorAction Stop
            Write-Audit -Level OK -Message "Started service $n."
        } catch {
            Write-Audit -Level ERROR -Message "Failed to start service ${n}: $($_.Exception.Message)"
            $failed += $n
        }
    }
    return $failed
}

# Uninstall the installed connector via its MSI ProductCode. Used only by the
# -ForceReinstall same-version reapply path (a fresh install then follows).
function Uninstall-Connector {
    param([string]$ProductCode,[string]$UninstallLog)
    if (-not $ProductCode) { throw "No ProductCode found for the installed connector - cannot uninstall." }
    $ui  = if ($ShowInstallerUI) { '/qb' } else { '/qn' }
    $dq  = [char]34
    $a   = "/x $ProductCode $ui /norestart /l*v $dq$UninstallLog$dq"
    $p   = Start-Process -FilePath 'msiexec.exe' -ArgumentList $a -Wait -PassThru -NoNewWindow
    return $p.ExitCode
}

# --- resolve all paths to absolute ---------------------------------------
# MSI deferred custom actions run as SYSTEM with CWD = C:\WINDOWS\Installer,
# so relative paths (..\Configs, ..\TrustedCerts) silently resolve THERE and
# fail - the es-config import and truststore load get the wrong location and
# the install "succeeds" while applying nothing. Resolve everything to absolute
# against the caller's current directory first (in the parameters step below).
function Resolve-FullPath {
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return $Path }
    $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

# Locate the connector install root by finding the vendor keytab script under it.
function Get-ConnectorRoot {
    param([string]$InstallDir)
    $candidates = @()
    if ($InstallDir) { $candidates += (Join-Path $InstallDir 'Access Connector') }
    $candidates += 'C:\Program Files\Access Connector'
    try {
        $svc = Get-CimInstance Win32_Service -Filter "Name='AccessKerberosAuthService'" -ErrorAction SilentlyContinue
        if ($svc.PathName) {
            $exe  = ($svc.PathName -replace '^"','' -replace '".*$','')
            $root = ($exe -replace '(?i)\\Kerberos Auth Service\\.*$','')
            if ($root) { $candidates += $root }
        }
    } catch { }
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $c 'Support\scripts\setupKerberos.ps1')) { return $c }
    }
    return $null
}

# Generate the Kerberos keytab by running the UNMODIFIED vendor setupKerberos.ps1
# under Windows PowerShell 5.1. The vendor script uses [System.Web.Security.
# Membership]::GeneratePassword(), which does not exist in PowerShell 7 (.NET
# Core) - under 7 the password comes back empty and ktpass writes a bad keytab.
# 5.1 is always present on a connector host, so we invoke it explicitly and leave
# the signed vendor script untouched (it would be overwritten on upgrade anyway).
function Invoke-KeytabSetup {
    param([string]$ConnectorRoot,[string]$LogFolder,[string]$Stamp)
    $r = [pscustomobject]@{ Ok=$false; Message='' }
    $confDir  = Join-Path $ConnectorRoot 'Kerberos Auth Service\conf'
    $vendorPs = Join-Path $ConnectorRoot 'Support\scripts\setupKerberos.ps1'
    $keytab   = Join-Path $confDir 'krb5.keytab'
    $ps51     = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

    if (-not (Test-Path -LiteralPath $vendorPs)) { $r.Message = "vendor script not found: $vendorPs"; return $r }
    if (-not (Test-Path -LiteralPath $ps51))     { $r.Message = "Windows PowerShell 5.1 not found at $ps51"; return $r }

    # Write a tiny runner and invoke via -File to avoid quoting issues with spaces.
    $runner = Join-Path $LogFolder "run-keytab_$Stamp.ps1"
    $outLog = Join-Path $LogFolder "keytab-console_$Stamp.log"
    $body = @"
`$ErrorActionPreference = 'Continue'
if (-not (Get-Module -ListAvailable -Name ActiveDirectory)) {
    try { Import-Module ServerManager -ErrorAction Stop; Add-WindowsFeature RSAT-AD-PowerShell -ErrorAction Stop | Out-Null }
    catch { Write-Output "WARN: could not add RSAT-AD-PowerShell: `$(`$_.Exception.Message)" }
}
`$env:KERBEROS_AUTH_SVC_CONF_DIR = '$confDir'
& '$vendorPs' -confDir '$confDir'
exit `$LASTEXITCODE
"@
    Set-Content -LiteralPath $runner -Value $body -Encoding ASCII
    $logFrom = Get-SetupLogLength -ConnectorRoot $ConnectorRoot

    Start-Process -FilePath $ps51 `
                  -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$runner`"" `
                  -Wait -NoNewWindow `
                  -RedirectStandardOutput $outLog -RedirectStandardError "$outLog.err" | Out-Null

    Start-Sleep -Milliseconds 500
    $item = Get-Item -LiteralPath $keytab -ErrorAction SilentlyContinue
    # The vendor script blanks the keytab first (6 bytes); a usable one is a few hundred bytes.
    if ($item -and $item.Length -ge 32) {
        $added = [string](Get-SetupLogText -ConnectorRoot $ConnectorRoot -From $logFrom)
        if ($added -match 'Password set failed') {
            $r.Message = "keytab written ($($item.Length) bytes) but krb5-setup.log shows 'Password set failed' - likely a bad keytab (wrong PowerShell edition?). Console: $outLog"
        } else {
            $r.Ok = $true
            $r.Message = "keytab generated ($($item.Length) bytes). Console: $outLog"
        }
    } else {
        $r.Message = "keytab still missing or empty after the run. Console: $outLog / $outLog.err"
    }
    return $r
}

# The SHA-1 thumbprint of the certificate the service on localhost:<Port> presents, read with a
# TLS 1.2 handshake of its own and a hash of the raw certificate bytes. '' when it cannot be read.
function Get-ServedThumbprint {
    param([int]$Port = 443, [int]$TimeoutMs = 15000)
    $tcp = $null; $ssl = $null
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $iar = $tcp.BeginConnect('localhost', $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs)) { return '' }
        $tcp.EndConnect($iar)
        $tcp.ReceiveTimeout = $TimeoutMs; $tcp.SendTimeout = $TimeoutMs
        $any = [System.Net.Security.RemoteCertificateValidationCallback]{ $true }
        $ssl = New-Object System.Net.Security.SslStream($tcp.GetStream(), $false, $any)
        $ssl.AuthenticateAsClient('localhost', $null, [System.Security.Authentication.SslProtocols]::Tls12, $false)
        if ($null -eq $ssl.RemoteCertificate) { return '' }
        $der = $ssl.RemoteCertificate.GetRawCertData()
        $sha = [System.Security.Cryptography.SHA1]::Create()
        try { $t = ([System.BitConverter]::ToString($sha.ComputeHash($der))).Replace('-', '') } finally { $sha.Dispose() }
        if ($t -notmatch '^[0-9A-F]{40}$') { return '' }
        return $t
    } catch { return '' }
    finally { if ($ssl) { try { $ssl.Dispose() } catch { } }; if ($tcp) { try { $tcp.Close() } catch { } } }
}

# The text of krb5-setup.log from character $From on: what the vendor script added since then.
# The vendor script appends on every run, so older runs must not be judged again.
function Get-SetupLogText {
    param([string]$ConnectorRoot, [int]$From = 0)
    $log = Join-Path $ConnectorRoot 'Kerberos Auth Service\conf\krb5-setup.log'
    if (-not (Test-Path -LiteralPath $log)) { return $null }
    $all = [string](Get-Content -Raw -LiteralPath $log -ErrorAction SilentlyContinue)
    if ($From -gt 0 -and $all.Length -ge $From) { return $all.Substring($From) }
    return $all
}
function Get-SetupLogLength {
    param([string]$ConnectorRoot)
    $t = Get-SetupLogText -ConnectorRoot $ConnectorRoot
    if ($null -eq $t) { return 0 }
    return $t.Length
}

# Probe the eks health endpoint locally and capture the certificate the service
# actually presents. Body 'true' = healthy; 'Keytab file is missing' = keytab
# problem. Comparing the served cert's thumbprint against the provided PFX is
# the definitive check for "is MY cert loaded" vs the installer's self-signed.
function Test-EksHealth {
    param([string]$ConnectorRoot,[string]$ExpectedThumbprint)
    $r = [pscustomobject]@{ Reachable=$false; Healthy=$false; Body=''; ServedThumbprint=''; CertMatch=$null; Message='' }
    $props = Join-Path $ConnectorRoot 'Kerberos Auth Service\conf\application.properties'
    $port = '443'
    if (Test-Path -LiteralPath $props) {
        $txt = Get-Content -Raw -LiteralPath $props
        if ($txt -match '(?m)^eks\.http\.server\.port=(\d+)') { $port = $Matches[1] }
    }
    try {
        $req = [System.Net.HttpWebRequest]::Create("https://localhost:$port/eks/health/")
        $req.Timeout = 15000
        $req.ServerCertificateValidationCallback = [System.Net.Security.RemoteCertificateValidationCallback]{ $true }
        try { $resp = $req.GetResponse() }
        catch [System.Net.WebException] { if ($_.Exception.Response) { $resp = $_.Exception.Response } else { throw } }
        $r.Reachable = $true
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
        $r.Body = $sr.ReadToEnd().Trim()
        $sr.Dispose(); $resp.Close()
        # The certificate cannot be taken from the callback above: on Windows PowerShell 5.1 the
        # object handed to it is emptied once it returns. Read it with a handshake of its own.
        $r.ServedThumbprint = Get-ServedThumbprint -Port ([int]$port)
        $r.Healthy = ($r.Body -eq 'true')
        if ($ExpectedThumbprint -and $r.ServedThumbprint) {
            $r.CertMatch = ($r.ServedThumbprint -eq $ExpectedThumbprint)
        }
    } catch { $r.Message = $_.Exception.Message }
    return $r
}

# Inspect krb5-setup.log for the two failure signatures we have actually hit:
# 'Password set failed' (PowerShell 7 empty-password keytab) and a non-zero
# RESULT exit code. Absence of the log with a keytab present means the keytab
# was made outside the vendor script - noted, not failed.
function Test-KeytabSetupLog {
    param([string]$ConnectorRoot, [int]$From = 0)
    # Judges only what the vendor script wrote from character $From on (this run). When this run
    # wrote nothing, the newest RESULT line in the log is judged instead, and the message says so.
    $r = [pscustomobject]@{ Exists=$false; Ok=$false; Message='' }
    $all = Get-SetupLogText -ConnectorRoot $ConnectorRoot
    if ($null -eq $all) { $r.Message = "krb5-setup.log not present"; return $r }
    $r.Exists = $true
    $txt = Get-SetupLogText -ConnectorRoot $ConnectorRoot -From $From
    $scope = 'in this run'
    if (-not ([string]$txt).Trim()) {
        # nothing new: judge the newest entry only, which starts after the RESULT line before it
        $scope = 'in its newest entry (nothing was added in this run)'
        $all_r = [regex]::Matches($all, '(?m)^RESULT: exit code (-?\d+)[ \t]*\r?$')
        $txt = $all
        if ($all_r.Count -ge 2) { $prev = $all_r[$all_r.Count - 2]; $txt = $all.Substring($prev.Index + $prev.Length) }
    }
    $results = [regex]::Matches($txt, '(?m)^RESULT: exit code (-?\d+)[ \t]*\r?$')
    $last = if ($results.Count) { $results[$results.Count - 1].Groups[1].Value } else { $null }
    $pwFail = ($txt -match 'Password set failed')
    if ($pwFail) {
        $r.Message = "krb5-setup.log shows 'Password set failed' $scope - the keytab was written with a bad or empty password (PowerShell 7 symptom)"
    } elseif ($null -ne $last -and $last -ne '0') {
        $r.Message = "krb5-setup.log RESULT exit code is $last $scope"
    } else {
        $r.Ok = $true
        $r.Message = "krb5-setup.log shows no failure signatures $scope"
    }
    return $r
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
function Test-CommandLineAuditing {
    # True when Windows is set by policy to write the command line of every new process into the
    # Security event log (event 4688, "Include command line in process creation events"). The
    # vendor installer is given the passwords on its command line, so they would be recorded
    # there, and that log is kept and often forwarded. Only a machine policy sets this.
    $k = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit'
    try { return ([int](Get-ItemProperty -LiteralPath $k -ErrorAction Stop).ProcessCreationIncludeCmdLine_Enabled -eq 1) } catch { return $false } }

# --- what this run tells a caller in the same session (1.6.0) -----------------
# The fleet helper runs this script in its own PowerShell session (& .\Install-AccessConnector.ps1)
# and reads this object afterwards, apart from any text: ServiceAccountRejected is set when the
# domain refuses the service account's live sign-in (-ValidateServiceAccount), from the answer
# itself, so a password that is a word of a message cannot hide it. A dry run of the fleet tool
# stops the group's other connectors on it, so that the password is not tried on each. Made anew
# by every run, here at its start; a helper that finds no object knows that this script did not
# say (one before 1.6.0, or a run stopped before it got here).
$global:InstallAccessConnectorResult = [pscustomobject]@{ Version = $script:Version; ServiceAccountRejected = $false }

# --- logs: -LogPath, then the audit and error logs ---------------------------
# Before the main try, so that every later step can log. A folder or log switch that cannot be
# used stops the run here (exit 2), with an audit and an error entry where one can be written.

$script:Stage = 'logpath'
if ($DryRun) { $script:RunMode = 'DryRun' }
$logProblems = @()
try {
    $LogPath = Resolve-FullPath $LogPath
    if (-not (Test-Path -LiteralPath $LogPath)) {
        New-Item -ItemType Directory -Path $LogPath -Force -ErrorAction Stop | Out-Null
        $logFolderCreated = $true
    } elseif (-not (Test-Path -LiteralPath $LogPath -PathType Container)) {
        $logProblems += "-LogPath must be a folder. A file path was supplied: $LogPath"
    }
} catch {
    $logProblems += "Unable to create log folder '$LogPath': $($_.Exception.Message)"
}
$logPathOk = ($logProblems.Count -eq 0)

# Named by -AuditLog and -ErrorLog (a file, or a folder for the default name), else in -LogPath.
# These names must match none that the fleet helper reads or picks by name: it takes the newest
# AccessConnector_Audit_*.log for a dry run's note, and cleans the vendor's AccessConnector_MSI_*
# and AccessConnector_Uninstall_* logs. They end in .log, so the helper cleans them and the
# orchestrator brings them back with the other logs.
$auditName = 'Install-AccessConnector-audit.log'
$errorName = 'Install-AccessConnector-errors.log'
try {
    if ($AuditLog) { $script:AuditPath = Resolve-FullPath (Resolve-LogPath -Value $AuditLog -DefaultName $auditName) }
    elseif ($logPathOk) { $script:AuditPath = Join-Path $LogPath $auditName }
} catch { $logProblems += "-AuditLog cannot be used ($AuditLog): $($_.Exception.Message)" }
try {
    if ($ErrorLog) { $script:ErrorPath = Resolve-FullPath (Resolve-LogPath -Value $ErrorLog -DefaultName $errorName) }
    elseif ($logPathOk) { $script:ErrorPath = Join-Path $LogPath $errorName }
} catch { $logProblems += "-ErrorLog cannot be used ($ErrorLog): $($_.Exception.Message)" }
if ($logProblems.Count) {
    foreach ($m in $logProblems) { Write-ErrorEntry -Message $m }
    Write-AuditEntry -Outcome 'FAILED' -Exit 2 -Detail $logProblems[0]
    foreach ($m in $logProblems) { Write-Error $m }
    exit 2
}

# --- parameters: the three required items ----------------------------------------
# Checked here and not by PowerShell, so that the notice comes first, and a run by hand on a
# console is asked for what is missing. A problem stops the run before any check or change
# (exit 1). -Services takes one name per item or names separated by commas (powershell -File
# passes A,B as one item), in any letter case; each is given to the installer as spelt here.

$script:Stage = 'parameters'
$validServices = 'DirectorySyncService', 'UserAuthService', 'KerberosAuthService', 'VirtualAppService'
$canAsk = $false
try { $canAsk = [Environment]::UserInteractive -and -not [Console]::IsInputRedirected } catch { }
if ($canAsk -and -not $InstallerPath) { try { $InstallerPath = "$(Read-UiLine 'Installer (.exe), full path')".Trim().Trim('"') } catch { } }
if ($canAsk -and -not $ConfigFilePath) { try { $ConfigFilePath = "$(Read-UiLine 'Configuration file (es-config.json), full path')".Trim().Trim('"') } catch { } }
if ($canAsk -and -not (@($Services) -join '').Trim()) {
    Write-UiText ('Services: ' + ($validServices -join ', ') + '.')
    try { $Services = @("$(Read-UiLine 'Services to install, separated by commas')".Trim()) } catch { }
}
$paramProblems = @()
if (-not $InstallerPath) { $paramProblems += '-InstallerPath is required: the full path of the Access Connector installer (.exe).' }
else {
    try {
        $InstallerPath = Resolve-FullPath $InstallerPath
        if (-not (Test-Path -LiteralPath $InstallerPath -PathType Leaf)) { $paramProblems += "-InstallerPath: file not found: $InstallerPath" }
    } catch { $paramProblems += "-InstallerPath cannot be used ($InstallerPath): $($_.Exception.Message)" }
}
if (-not $ConfigFilePath) { $paramProblems += '-ConfigFilePath is required: the es-config.json downloaded from the Access console for this connector.' }
else {
    try {
        $ConfigFilePath = Resolve-FullPath $ConfigFilePath
        if (-not (Test-Path -LiteralPath $ConfigFilePath -PathType Leaf)) { $paramProblems += "-ConfigFilePath: file not found: $ConfigFilePath" }
    } catch { $paramProblems += "-ConfigFilePath cannot be used ($ConfigFilePath): $($_.Exception.Message)" }
}
$svcList = @(); $unknown = @()
foreach ($s in @($Services)) {
    foreach ($part in ([string]$s).Split(',')) {
        $n = $part.Trim()
        if (-not $n) { continue }
        $hit = @($validServices | Where-Object { $_ -eq $n })
        if ($hit.Count) { if ($svcList -notcontains $hit[0]) { $svcList += $hit[0] } } else { $unknown += $n }
    }
}
if ($unknown.Count) { $paramProblems += ('-Services: unknown service name(s): ' + ($unknown -join ', ') + '. Use ' + ($validServices -join ', ') + ', separated by commas.') }
elseif (-not $svcList.Count) { $paramProblems += ('-Services is required: one or more of ' + ($validServices -join ', ') + ', separated by commas.') }
$Services = $svcList
if ($paramProblems.Count) {
    foreach ($m in $paramProblems) { Write-Audit -Level ERROR -Message $m }
    Write-Audit -Level INFO -Message 'Stopped before any check: nothing was installed and no service was touched. Parameters and examples: -Help.'
    Write-AuditEntry -Outcome 'FAILED' -Exit 1 -Detail $script:FirstError
    exit 1
}
$script:ServicesText = ($Services -join ',')
if ($ServiceAccount) { $script:AccountText = $ServiceAccount }
if ($SslCertPath)         { $SslCertPath         = Resolve-FullPath $SslCertPath }
if ($TrustStoreCertsPath) { $TrustStoreCertsPath = Resolve-FullPath $TrustStoreCertsPath }
if ($InstallDir)          { $InstallDir          = Resolve-FullPath $InstallDir
    # 'D:\Apps\' would end in \" inside the installer's quoted argument; 'D:\' stays as it is
    if ($InstallDir.Length -gt 3) { $InstallDir = $InstallDir.TrimEnd('\') } }

$stamp               = Get-Date -Format 'yyyyMMdd_HHmmss'
$script:AuditLogPath = Join-Path $LogPath "AccessConnector_Audit_$stamp.log"
$MsiLogPath          = Join-Path $LogPath "AccessConnector_MSI_$stamp.log"
$uninstLog           = $null

# --- main -----------------------------------------------------------------

$exitCode = 0
# The local health checks speak TLS 1.2; Windows PowerShell 5.1 may not offer it by default.
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
try {
    $needServiceAccount = ($Services -contains 'KerberosAuthService') -or ($Services -contains 'VirtualAppService')
    $mode = if ($DryRun) { 'DryRun (pre-flight only - installer NOT executed)' } else { 'Install' }
    $portSummary = if ($DirectorySyncPort -or $UserAuthPort -or $KerberosAuthPort -or $VirtualAppPort) {
        "custom (DS=$DirectorySyncPort UA=$UserAuthPort KAS=$KerberosAuthPort VA=$VirtualAppPort)"
    } else { 'default (8080/8090/443/8008)' }

    # -- version detection + action decision -------------------------------
    $script:Stage  = 'versiongate'
    $installerVer  = Get-InstallerVersion -Path $InstallerPath -Override $InstallerVersion
    $installedInfo = Get-InstalledConnectorVersion | Sort-Object Norm -Descending | Select-Object -First 1
    $installedVer  = if ($installedInfo) { $installedInfo.Norm } else { $null }
    $installerVerStr = if ($installerVer)  { $installerVer.ToString() } else { 'unknown' }
    $installedVerStr = if ($installedInfo) { "$($installedInfo.Version) [$($installedInfo.Name)]" } else { 'not installed' }

    $blocked = $false; $skip = $false; $doUninstallFirst = $false; $isUpgrade = $false
    if (-not $installedInfo) {
        $installAction = 'Fresh install'
    } elseif (-not $installerVer -or -not $installedVer) {
        $installAction = 'Install (version gate skipped - version undetermined; pass -InstallerVersion)'
    } else {
        $c = $installerVer.CompareTo($installedVer)
        if ($c -gt 0) {
            $isUpgrade = $true
            $installAction = "Upgrade ($installedVer -> $installerVer)"
        } elseif ($c -eq 0) {
            if ($ForceReinstall) {
                $installAction = "Force reinstall: uninstall + fresh install (same version $installerVer)"
                $doUninstallFirst = $true
            } else {
                $installAction = "Skip - already at $installerVer. Silent reconfigure is not supported by this installer; use -ForceReinstall (uninstall + fresh install) or the installer's modify flow to change certs/creds."
                $skip = $true
            }
        } else {
            $installAction = "BLOCKED - installed ($installedVer) is newer than installer ($installerVer)"
            $blocked = $true
        }
    }
    # for the audit log: the action in one word, and the two versions
    if (-not $installedInfo) { $script:Action = 'fresh' }
    elseif ($blocked) { $script:Action = 'blocked' }
    elseif ($skip) { $script:Action = 'skip' }
    elseif ($doUninstallFirst) { $script:Action = 'forcereinstall' }
    elseif ($isUpgrade) { $script:Action = 'upgrade' }
    else { $script:Action = 'undetermined' }
    $script:InstallerText = $installerVerStr
    if ($installedInfo) { $script:InstalledText = [string]$installedInfo.Version } else { $script:InstalledText = 'none' }

    $header = @"
====================== Omnissa Access Connector Install ======================
 Timestamp         : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
 Run by            : $env:USERDOMAIN\$env:USERNAME
 Computer          : $env:COMPUTERNAME
 Mode              : $mode
 Audit log         : $script:AuditLogPath
 MSI log           : $MsiLogPath
------------------------------------------------------------------------------
 Installer         : $InstallerPath
 Config file       : $ConfigFilePath
 Services          : $($Services -join ', ')
 Install dir       : $(if($InstallDir){$InstallDir}else{'default (C:\Program Files\)'})
 Truststore folder : $(if($TrustStoreCertsPath){$TrustStoreCertsPath}else{'(none)'})
 Kerberos PFX      : $(if($SslCertPath){$SslCertPath}else{'(none)'})
 Service account   : $(if($ServiceAccount){$ServiceAccount}else{'(none)'})
 Syslog            : $(if($SyslogHost){$SyslogHost}else{'(disabled)'})
 Proxy             : $(if($ProxyHost){$ProxyHost}else{'(disabled)'})
 FIPS              : $(if($EnableFips){'Enabled'}else{'Disabled'})
 Ports             : $portSummary
 Installer UI      : $(if($ShowInstallerUI){'Basic progress (/qb)'}else{'Silent (/qn)'})
 Svc acct check    : $(if($ValidateServiceAccount){'Live AD bind + offline'}else{'Offline only (format + password rules)'})
 Installed version : $installedVerStr
 Installer version : $installerVerStr
 Planned action    : $installAction
==============================================================================
"@
    Add-AuditRaw $header
    if ($logFolderCreated) { Write-Audit -Level INFO -Message "Created log folder: $LogPath" }
    Write-Audit -Level INFO -Message "Append-only audit log (one line per run): $script:AuditPath. Error log (made at the first error): $script:ErrorPath"

    # Switches that contradict each other, or that this run cannot use: said before any work
    # starts, in every mode (a skip and a stop too). A command line that holds together gets none.
    foreach ($c in @(Get-SwitchConflict -Bound $PSBoundParameters -Services $Services -Action $script:Action)) { Write-Audit -Level WARN -Message $c }

    # A dry run always runs the pre-flight checks, so it proves the passwords and files even for a
    # connector that a real run would skip or refuse; it then says what a real run would do.
    $realRunNote = ''
    if ($blocked) {
        $realRunNote = "A real run would STOP here: the installed version ($installedVer) is newer than the installer ($installerVer), and the connector is not downgraded."
        if ($DryRun) { Write-Audit -Level WARN -Message "$realRunNote The dry run carries on with the pre-flight checks." }
        else { Write-Audit -Level ERROR -Message "Installed version is newer than the installer - stopping. The connector will not be downgraded. No services were stopped and nothing was installed." }
        $exitCode = 1
    }
    elseif ($skip) {
        $realRunNote = "A real run would SKIP this connector: it is already at $installerVer and -ForceReinstall is not set, so nothing would be installed. Add -ForceReinstall to uninstall it and install it fresh."
        if ($DryRun) { Write-Audit -Level WARN -Message "$realRunNote The dry run carries on with the pre-flight checks." }
        else { Write-Audit -Level INFO -Message "Same version already installed and -ForceReinstall not set - nothing to do. No services were touched. For cert/cred changes, use -ForceReinstall or the installer's modify flow."; $script:Stage = 'skip' }
        $exitCode = 0
    }

    if ($DryRun -or (-not $blocked -and -not $skip)) {

    # -- prompt for any missing secrets ------------------------------------
    # Only for a password the run will use: the service account's when Kerberos Auth or Virtual
    # App is selected, the proxy's when the proxy is on. (The [ignored] lines above name the rest.)
    if (-not $ConfigFilePassword) {
        $ConfigFilePassword = Read-Host -AsSecureString "Configuration file (es-config.json) password"
    }
    if ($SslCertPath -and -not $SslCertPassword) {
        $SslCertPassword = Read-Host -AsSecureString "Kerberos SSL PFX password"
    }
    if ($ServiceAccount -and $needServiceAccount -and -not $ServiceAccountPassword) {
        $ServiceAccountPassword = Read-Host -AsSecureString "Service account password for $ServiceAccount"
    }
    if ($ProxyUser -and $ProxyHost -and -not $ProxyPassword) {
        $ProxyPassword = Read-Host -AsSecureString "Proxy password for $ProxyUser"
    }

    # -- resolve plaintext where the installer needs it --------------------
    $cfgPw   = ConvertTo-Plain $ConfigFilePassword
    $pfxPw   = if ($SslCertPath)   { ConvertTo-Plain $SslCertPassword }        else { $null }
    $svcPw   = if ($ServiceAccount){ ConvertTo-Plain $ServiceAccountPassword } else { $null }
    $proxyPw = if ($ProxyUser)     { ConvertTo-Plain $ProxyPassword }          else { $null }
    # Masked from here on in every line on screen and in every log, should one ever carry it.
    foreach ($pw in @($cfgPw, $pfxPw, $svcPw, $proxyPw)) { Register-Secret $pw }

    # -- PRE-FLIGHT --------------------------------------------------------
    $script:Stage = 'preflight'
    Write-Audit -Level INFO -Message "Running pre-flight checks..."
    $preflightOk = $true

    if ($SslCertPath) {
        $pfx = Test-Pfx -Path $SslCertPath -Password $SslCertPassword
        if (-not $pfx.Ok) { Write-Audit -Level ERROR -Message "PFX pre-flight FAILED - $($pfx.Message)"; $preflightOk = $false }
        elseif ($pfxPw -match '"') { Write-Audit -Level ERROR -Message "PFX pre-flight FAILED - the password opens the PFX, but it contains a double quote, which the installer's command line cannot carry. Export the PFX again with a password without one."; $preflightOk = $false }
        else { Write-Audit -Level OK -Message "PFX pre-flight passed - $($pfx.Message)" }
    } else {
        Write-Audit -Level INFO -Message "PFX pre-flight skipped (no -SslCertPath)."
    }

    $cfg = Test-ConfigFile -Path $ConfigFilePath -Password $cfgPw
    foreach ($n in $cfg.Notes)    { Write-Audit -Level INFO -Message "Config: $n" }
    foreach ($m in $cfg.Messages) { Write-Audit -Level WARN -Message "Config: $m" }
    if ($cfg.Ok) {
        Write-Audit -Level OK -Message "Config file pre-flight passed (valid es-config JSON, hash shape OK, password meets complexity rules)."
    } else {
        Write-Audit -Level ERROR -Message "Config file pre-flight FAILED - see the warnings above."
    }
    if ($cfg.HardFail) { $preflightOk = $false }
    Write-Audit -Level WARN -Message "Config PASSWORD correctness is NOT verified here. The stored hash uses an application-specific salted/peppered scheme with no published algorithm - only the installer can confirm the password is right."

    if ($TrustStoreCertsPath) {
        if (-not (Test-Path -LiteralPath $TrustStoreCertsPath -PathType Container)) {
            Write-Audit -Level ERROR -Message "Truststore folder not found: $TrustStoreCertsPath"
            $preflightOk = $false
        } else {
            $tsCerts = @(Get-ChildItem -LiteralPath $TrustStoreCertsPath -File -ErrorAction SilentlyContinue |
                         Where-Object { $_.Extension -match '(?i)^\.(pem|cer|crt)$' })
            if ($tsCerts.Count -eq 0) {
                Write-Audit -Level WARN -Message "Truststore folder has no .pem/.cer/.crt files: $TrustStoreCertsPath"
            } else {
                Write-Audit -Level OK -Message "Truststore folder OK ($($tsCerts.Count) cert file(s)): $TrustStoreCertsPath"
            }
        }
    }

    if ($ServiceAccount -and $needServiceAccount) {
        $sa = Test-ServiceAccount -Account $ServiceAccount -Password $svcPw -Live:$ValidateServiceAccount
        # for the fleet helper, from the domain's answer, before any message is written (see the top of the run)
        if ($sa.Rejected -and $null -ne $global:InstallAccessConnectorResult) { $global:InstallAccessConnectorResult.ServiceAccountRejected = $true }
        foreach ($m in $sa.Messages) { Write-Audit -Level WARN -Message "Service account: $m" }
        foreach ($m in $sa.Passed)   { Write-Audit -Level OK -Message "Service account: $m" }
        if ($sa.Ok) {
            Write-Audit -Level OK -Message "Service account pre-flight passed."
        } else {
            Write-Audit -Level ERROR -Message "Service account pre-flight FAILED."
            if ($sa.HardFail) { $preflightOk = $false }
        }
    } elseif ($ServiceAccount) {
        Write-Audit -Level INFO -Message "Service account supplied but not required by the selected services - skipping service account pre-flight."
    } else {
        Write-Audit -Level INFO -Message "Service account pre-flight skipped (no -ServiceAccount)."
    }

    # (without -ProxyHost no proxy password is asked for: the next check fails that case)
    if ($ProxyUser -and $ProxyHost) {
        if ([string]::IsNullOrEmpty($proxyPw)) { Write-Audit -Level ERROR -Message "Proxy pre-flight FAILED - no proxy password supplied for $ProxyUser."; $preflightOk = $false }
        elseif ($proxyPw -match '"') { Write-Audit -Level ERROR -Message "Proxy pre-flight FAILED - the proxy password contains a double quote, which the installer's command line cannot carry."; $preflightOk = $false }
    }
    if (($ProxyPort -or $ProxyUser -or $NonProxyHosts) -and -not $ProxyHost) { Write-Audit -Level ERROR -Message "Proxy pre-flight FAILED - -ProxyPort, -ProxyUser or -NonProxyHosts given without -ProxyHost."; $preflightOk = $false }

    # A bare double quote would end the installer's /v"..." argument early, after the services are
    # stopped. A quote written \" is how a value with spaces is quoted inside it, and stays allowed.
    if ($ExtraMsiProperties -match '(?<!\\)"') { Write-Audit -Level ERROR -Message 'Extra MSI properties pre-flight FAILED - -ExtraMsiProperties holds a double quote without a backslash before it, which would end the installer''s /v"..." argument early. Quote a value with spaces as \"value\".'; $preflightOk = $false }

    # The installer is given the passwords on its command line. A run by hand is warned where Windows
    # keeps every command line in the Security event log; the fleet helper refuses such a run unless
    # given -AllowPasswordsInEventLog. A dry run starts no installer.
    if (-not $DryRun -and (Test-CommandLineAuditing)) { Write-Audit -Level WARN -Message 'This server writes the command line of every new process to its Security event log (the policy "Include command line in process creation events", event 4688). The installer is given the passwords on its command line, so that log will keep them: change them after the run, or stop now and have the policy lifted for this server during the install.' }

    # -- build the property list (real + masked for display) ---------------
    $props   = [System.Collections.Generic.List[string]]::new()
    $display = [System.Collections.Generic.List[string]]::new()

    function Add-Prop {
        param([string]$Name,[string]$Value,[switch]$Secret)
        $real = "$Name=$(Protect-Value $Value)"
        $props.Add($real)
        if ($Secret) { $display.Add("$Name=***") } else { $display.Add($real) }
    }

    Add-Prop 'ADDLOCAL' ($Services -join ',')
    Add-Prop 'WS1_CONFIG_FILE_PATH' $ConfigFilePath
    Add-Prop 'WS1_CONFIG_FILE_PASSWORD' $cfgPw -Secret

    if ($InstallDir) { Add-Prop 'INSTALLDIR' $InstallDir; Add-Prop 'TARGETDIR' $InstallDir }
    if ($EnableFips) { Add-Prop 'WS1_ENABLE_FIPS' '1' }
    if ($TrustStoreCertsPath) { Add-Prop 'WS1_TRUSTSTORE_CERTS_PATH' $TrustStoreCertsPath }

    if ($DirectorySyncPort) { Add-Prop 'WS1_DIRECTORY_SYNC_PORT' "$DirectorySyncPort" }
    if ($UserAuthPort)      { Add-Prop 'WS1_USER_AUTH_PORT'       "$UserAuthPort" }
    if ($KerberosAuthPort)  { Add-Prop 'WS1_KERBEROS_AUTH_PORT'   "$KerberosAuthPort" }
    if ($VirtualAppPort)    { Add-Prop 'WS1_APP_SYNC_PORT'        "$VirtualAppPort" }

    if ($SslCertPath) {
        Add-Prop 'WS1_ADD_SSL_CERT'      '1'
        Add-Prop 'WS1_CERT_TYPE'         'pfx'
        Add-Prop 'WS1_SSL_CERT'          $SslCertPath
        Add-Prop 'WS1_SSL_CERT_PASSWORD' $pfxPw -Secret
    }

    if ($ServiceAccount -and $needServiceAccount) {
        Add-Prop 'IS_NET_API_LOGON_USERNAME' $ServiceAccount
        Add-Prop 'IS_NET_API_LOGON_PASSWORD' $svcPw -Secret
    }

    if ($ProxyHost) {
        Add-Prop 'WS1_IS_PROXY_ENABLED' '1'
        Add-Prop 'WS1_PROXY_HOSTNAME'   $ProxyHost
        if ($ProxyPort)     { Add-Prop 'WS1_PROXY_PORT'       "$ProxyPort" }
        if ($NonProxyHosts) { Add-Prop 'WS1_NON_PROXY_HOSTS'  $NonProxyHosts }
        if ($ProxyUser) {
            Add-Prop 'WS1_IS_PROXY_AUTHENTICATED' '2'
            Add-Prop 'WS1_PROXY_USERNAME'         $ProxyUser
            Add-Prop 'WS1_PROXY_PASSWORD'         $proxyPw -Secret
        }
    }

    if ($SyslogHost) {
        Add-Prop 'WS1_IS_SYSLOG_ENABLED' '1'
        Add-Prop 'WS1_SYSLOG_HOSTNAME'   $SyslogHost
    }

    if ($ExtraMsiProperties) {
        Write-Audit -Level WARN -Message "Appending extra MSI properties verbatim (shown in the command below): $ExtraMsiProperties"
        $props.Add($ExtraMsiProperties)
        $display.Add($ExtraMsiProperties)
    }

    $uiLevel          = if ($ShowInstallerUI) { '/qb' } else { '/qn' }
    $inner            = "$uiLevel " + ($props   -join ' ') + " /l*v " + (Protect-Value $MsiLogPath)
    $innerDisplay     = "$uiLevel " + ($display -join ' ') + " /l*v " + (Protect-Value $MsiLogPath)
    $argString        = "/s /v$DQ$inner$DQ"
    $argStringDisplay = "/s /v$DQ$innerDisplay$DQ"

    Write-Audit -Level INFO -Message "Constructed command (passwords masked):"
    Add-AuditRaw "  $InstallerPath $argStringDisplay"

    # -- execute or dry run ------------------------------------------------
    if ($DryRun) {
        if ($preflightOk) { $script:Stage = 'dryrun' }
        if ($preflightOk -and $blocked) {
            Write-Audit -Level ERROR -Message "DRY RUN complete - pre-flight passed, but $realRunNote Installer NOT executed; services not touched."
            Write-Audit -Level WARN -Message "DRY RUN note: $realRunNote"
            $exitCode = 1
        } elseif ($preflightOk) {
            Write-Audit -Level OK -Message "DRY RUN complete - pre-flight passed. Planned action: $($installAction.TrimEnd('.')). Installer NOT executed; services not touched."
            if ($realRunNote) { Write-Audit -Level WARN -Message "DRY RUN note: $realRunNote" }
            $exitCode = 0
        } else {
            Write-Audit -Level ERROR -Message "DRY RUN complete - pre-flight FAILED. Fix the issues above before a real run."
            if ($realRunNote) { Write-Audit -Level WARN -Message "DRY RUN note: $realRunNote" }
            $exitCode = 1
        }
    }
    elseif (-not $preflightOk) {
        Write-Audit -Level ERROR -Message "Aborting install - pre-flight failed. No installer was executed; services not touched."
        $exitCode = 1
    }
    else {
        Write-Audit -Level INFO -Message "Action: $installAction"

        $proceedInstall = $true
        if ($doUninstallFirst) {
            $script:Stage = 'uninstall'
            $uninstLog = Join-Path $LogPath "AccessConnector_Uninstall_$stamp.log"
            Write-Audit -Level WARN -Message "Force reinstall - uninstalling the existing connector first (ProductCode $($installedInfo.ProductCode)). It re-registers with the Access console on reinstall; refresh the Connectors page afterward."
            Write-Audit -Level INFO -Message "Stopping connector services before uninstall..."
            Stop-ConnectorServices
            $uxc = Uninstall-Connector -ProductCode $installedInfo.ProductCode -UninstallLog $uninstLog
            if ($uxc -in 0,3010,1641) {
                Write-Audit -Level OK -Message "Uninstall completed (exit $uxc). Log: $uninstLog"
            } else {
                Write-Audit -Level ERROR -Message "Uninstall FAILED (exit $uxc) - aborting before reinstall. Log: $uninstLog"
                $exitCode = $uxc; $proceedInstall = $false
            }
        } else {
            $script:Stage = 'install'
            Write-Audit -Level INFO -Message "Stopping connector services before install..."
            Stop-ConnectorServices
        }

        if ($proceedInstall) {
            $script:Stage = 'install'
            # Where krb5-setup.log ends now, so only what this install adds to it is judged later.
            $setupLogFrom = 0
            $rootBefore = Get-ConnectorRoot -InstallDir $InstallDir
            if ($rootBefore) { $setupLogFrom = Get-SetupLogLength -ConnectorRoot $rootBefore }
            Write-Audit -Level INFO -Message "Starting installer..."
            $proc = Start-Process -FilePath $InstallerPath -ArgumentList $argString -Wait -PassThru -NoNewWindow
            $exitCode = $proc.ExitCode
            switch ($exitCode) {
                0    { Write-Audit -Level OK    -Message "Installer succeeded (exit 0)." }
                3010 { Write-Audit -Level OK    -Message "Installer succeeded, reboot required (exit 3010)." }
                1641 { Write-Audit -Level OK    -Message "Installer succeeded, reboot initiated (exit 1641)." }
                default { Write-Audit -Level ERROR -Message "Installer FAILED or returned unexpected code $exitCode. See MSI log: $MsiLogPath" }
            }

            if ($exitCode -eq 0) {
                $script:Stage = 'services'
                Write-Audit -Level INFO -Message "Ensuring connector services are started..."
                $startFailed = @(Start-ConnectorServices)
                if ($startFailed.Count) {
                    Write-Audit -Level ERROR -Message "Service(s) failed to start: $($startFailed -join ', '). Check <InstallDir>\Access Connector\<Service>\logs and Event Viewer > Application."
                    $exitCode = 1
                    # the Kerberos step below still runs; the audit entry names this stage
                    $script:FailStage = 'services'
                }

                if (($Services -contains 'KerberosAuthService') -and -not $SkipKeytab) {
                    $script:Stage = 'keytab'
                    $connRoot = Get-ConnectorRoot -InstallDir $InstallDir
                    if (-not $connRoot) {
                        Write-Audit -Level WARN -Message "Kerberos selected but could not locate the connector install root - skipping Kerberos verification. If /eks/health reports 'Keytab file is missing', run setupKerberos.ps1 under Windows PowerShell 5.1."
                    } else {
                        Write-Audit -Level INFO -Message "Verifying Kerberos Auth Service (keytab, setup log, served certificate)..."

                        # Expected thumbprint from the provided PFX, for the served-cert compare
                        $expectedThumb = $null
                        if ($SslCertPath) {
                            try {
                                $flags = [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet
                                $pfxCert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([string]$SslCertPath, $SslCertPassword, $flags)
                                $expectedThumb = $pfxCert.Thumbprint
                                $pfxCert.Dispose()
                            } catch { Write-Audit -Level WARN -Message "Could not reopen the PFX for the cert compare: $($_.Exception.Message)" }
                        }

                        # 1) keytab file check
                        $keytabPath = Join-Path $connRoot 'Kerberos Auth Service\conf\krb5.keytab'
                        $ktItem = Get-Item -LiteralPath $keytabPath -ErrorAction SilentlyContinue
                        $keytabOk = ($ktItem -and $ktItem.Length -ge 32)   # under 32 bytes = blanked, no keys
                        if ($keytabOk) { Write-Audit -Level OK   -Message "Keytab present and non-empty ($($ktItem.Length) bytes): $keytabPath" }
                        else           { Write-Audit -Level WARN -Message "Keytab missing or empty: $keytabPath" }

                        # 2) krb5-setup.log content check
                        $slog = Test-KeytabSetupLog -ConnectorRoot $connRoot -From $setupLogFrom
                        if ($slog.Exists -and $slog.Ok)      { Write-Audit -Level OK   -Message "Setup log: $($slog.Message)" }
                        elseif ($slog.Exists)                { Write-Audit -Level WARN -Message "Setup log: $($slog.Message)"; $keytabOk = $false }
                        elseif ($keytabOk)                   { Write-Audit -Level INFO -Message "Setup log: $($slog.Message) (keytab exists - likely generated outside the vendor script)" }
                        else                                 { Write-Audit -Level INFO -Message "Setup log: $($slog.Message)" }

                        # 3) live health + served-cert check
                        $eks = Test-EksHealth -ConnectorRoot $connRoot -ExpectedThumbprint $expectedThumb
                        if ($eks.Reachable) {
                            if ($eks.Healthy) { Write-Audit -Level OK   -Message "/eks/health returned 'true'." }
                            else              { Write-Audit -Level WARN -Message "/eks/health returned: '$($eks.Body)'" }
                            if ($null -ne $eks.CertMatch) {
                                if ($eks.CertMatch) { Write-Audit -Level OK -Message "Served certificate matches the provided PFX (thumbprint $($eks.ServedThumbprint))." }
                                elseif ($isUpgrade) { Write-Audit -Level WARN -Message "Served certificate does not match the provided PFX (served $($eks.ServedThumbprint), expected $expectedThumb). Expected after an upgrade: the installer does not carry a PFX through an upgrade and serves a certificate of its own. Put the PFX back with Invoke-AccessConnectorUpgrade.ps1 -Mode RepairCertificate (its upgrades do this by themselves)." }
                                else { Write-Audit -Level ERROR -Message "Served certificate does NOT match the provided PFX after a fresh install (served $($eks.ServedThumbprint), expected $expectedThumb) - the service is presenting a different certificate. Check the PFX, or put it on the service with Invoke-AccessConnectorUpgrade.ps1 -Mode RepairCertificate."; $exitCode = 1 }
                            } elseif ($expectedThumb -and -not $eks.ServedThumbprint) {
                                Write-Audit -Level WARN -Message "Could not read the certificate the Kerberos service presents, so it was not compared with the PFX."
                            } elseif ($eks.ServedThumbprint) {
                                Write-Audit -Level INFO -Message "Served certificate thumbprint: $($eks.ServedThumbprint) (no PFX supplied to compare)."
                            }
                        } else {
                            Write-Audit -Level WARN -Message "Could not reach /eks/health locally: $($eks.Message)"
                        }

                        # Healthy on first probe -> restart the service and confirm it
                        # comes back healthy from a clean start with keytab + cert loaded.
                        if ($eks.Reachable -and $eks.Healthy) {
                            try {
                                Restart-Service -Name 'AccessKerberosAuthService' -Force -ErrorAction Stop
                                Write-Audit -Level INFO -Message "Health confirmed - restarted AccessKerberosAuthService for a clean start; re-verifying..."
                                Start-Sleep -Seconds 20
                                $eksR = Test-EksHealth -ConnectorRoot $connRoot -ExpectedThumbprint $expectedThumb
                                if ($eksR.Reachable -and $eksR.Healthy) { Write-Audit -Level OK -Message "/eks/health returns 'true' after restart - Kerberos Auth Service verified healthy." }
                                elseif ($eksR.Reachable) { Write-Audit -Level WARN -Message "/eks/health after restart returned: '$($eksR.Body)' - the service may still be initializing; re-check shortly, and see eks-service.log if it persists." }
                                else { Write-Audit -Level WARN -Message "Could not re-probe /eks/health after restart: $($eksR.Message) - the service may still be starting." }
                            } catch {
                                Write-Audit -Level WARN -Message "Health confirmed but could not restart AccessKerberosAuthService: $($_.Exception.Message)"
                            }
                        }

                        # 4) remediate keytab if needed, then re-probe
                        if (-not $keytabOk -or ($eks.Reachable -and -not $eks.Healthy -and $eks.Body -match '(?i)keytab')) {
                            Write-Audit -Level INFO -Message "Generating the keytab via the vendor setupKerberos.ps1 under Windows PowerShell 5.1 (PowerShell 7 lacks System.Web, which breaks the keytab's password step)..."
                            $kt = Invoke-KeytabSetup -ConnectorRoot $connRoot -LogFolder $LogPath -Stamp $stamp
                            if ($kt.Ok) {
                                Write-Audit -Level OK -Message "Keytab OK - $($kt.Message)"
                                try {
                                    Restart-Service -Name 'AccessKerberosAuthService' -Force -ErrorAction Stop
                                    Write-Audit -Level OK -Message "Restarted AccessKerberosAuthService to load the new keytab."
                                    Start-Sleep -Seconds 20
                                    $eks2 = Test-EksHealth -ConnectorRoot $connRoot -ExpectedThumbprint $expectedThumb
                                    if ($eks2.Reachable -and $eks2.Healthy) { Write-Audit -Level OK -Message "/eks/health now returns 'true' - Kerberos Auth Service is healthy." }
                                    elseif ($eks2.Reachable) { Write-Audit -Level WARN -Message "/eks/health still returns: '$($eks2.Body)' - the service may need more time; re-check, and see eks-service.log if it persists." }
                                    else { Write-Audit -Level WARN -Message "Could not re-probe /eks/health: $($eks2.Message)" }
                                } catch {
                                    Write-Audit -Level WARN -Message "Keytab generated but could not restart AccessKerberosAuthService: $($_.Exception.Message). Restart it manually and check /eks/health."
                                }
                            } else {
                                Write-Audit -Level ERROR -Message "Keytab generation did not complete - $($kt.Message)"
                                $exitCode = 1
                            }
                        }
                    }
                }

                Write-Audit -Level INFO -Message "Verify Active state on the Connectors page in the Access console:"
                foreach ($s in $Services) { Write-Audit -Level INFO -Message "  - $s" }
                if ($exitCode -eq 0) { $script:Stage = 'done' }
            }
            elseif ($exitCode -in 3010,1641) {
                Write-Audit -Level WARN -Message "Reboot pending - skipping explicit service start. Services should start after the reboot; re-check status afterward."
                $script:Stage = 'done'
            }
        }
    }
    }
}
catch {
    # The run's own log keeps both lines as before; the error log also gets the line and statement.
    $err = $_
    $at = @()
    if ($err.InvocationInfo -and $err.InvocationInfo.ScriptLineNumber) { $at += ('at ' + $err.InvocationInfo.ScriptLineNumber + ': ' + (Protect-Text ([string]$err.InvocationInfo.Line)).Trim()) }
    if ($err.ScriptStackTrace) { $at += [string]$err.ScriptStackTrace }
    Write-Audit -Level ERROR -Message "Unhandled error: $($err.Exception.Message)" -ErrorDetail $at
    if ($err.ScriptStackTrace) { Write-Audit -Level ERROR -Message $err.ScriptStackTrace -NoErrorLog }
    $exitCode = 1
}
finally {
    # The vendor installer records the passwords it was given, base64-encoded, in its own MSI and
    # uninstall logs. Replace them with asterisks there now, as the fleet helper does afterwards
    # (it then finds nothing left), so that a run by hand leaves none either. The count only;
    # never the lines.
    if (-not $DryRun) {
        foreach ($vl in @($MsiLogPath, $uninstLog)) {
            if (-not $vl -or -not (Test-Path -LiteralPath $vl -PathType Leaf)) { continue }
            $n = Protect-InstallerLog -Path $vl -Known @($script:SecretValues)
            if ($n -gt 0) { Write-Audit -Level INFO -Message "Replaced $n recorded password value(s) in $(Split-Path -Leaf $vl) with asterisks." }
            elseif ($n -lt 0) { Write-Audit -Level WARN -Message "Could not check $(Split-Path -Leaf $vl) for recorded passwords; it was left as it is. The vendor installer writes the passwords it was given into it, base64-encoded: delete it, or keep it where only administrators can read it." }
        }
    }
    $result = switch ($exitCode) {
        0    { 'SUCCESS' }
        3010 { 'SUCCESS (reboot required)' }
        1641 { 'SUCCESS (reboot initiated)' }
        default { 'FAILED' }
    }
    Add-AuditRaw "------------------------------------------------------------------------------"
    Add-AuditRaw " Result   : $result (exit $exitCode)"
    Add-AuditRaw " Ended    : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
    Add-AuditRaw " Audit log: $script:AuditLogPath"
    Add-AuditRaw "=============================================================================="
    # One line in the append-only audit log, on every path through the main block: a skip is a
    # SUCCESS with stage=skip; a failure names the stage it stopped in and its first error.
    if ($script:FailStage) { $script:Stage = $script:FailStage }
    if ($exitCode -in 0, 3010, 1641) { Write-AuditEntry -Outcome 'SUCCESS' -Exit $exitCode }
    else { Write-AuditEntry -Outcome 'FAILED' -Exit $exitCode -Detail $script:FirstError }
}

exit $exitCode
