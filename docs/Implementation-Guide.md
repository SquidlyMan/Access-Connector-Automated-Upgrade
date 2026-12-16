# Implementation Guide

How to put the tool into service in an environment and run it as a routine. Read [Getting Started](Getting-Started.md) first; this guide assumes you have done one dry run.

## 1. Plan

### Inventory

For each connector write down:

| Item | Why |
|---|---|
| Server name and domain | Goes in `Connectors` |
| Which Access tenant it belongs to | Decides the `ConfigFile` |
| Which services it runs | Decides `Services`. Connectors with different services go in separate fleet entries (connector groups), even when they belong to the same tenant. |
| Whether Kerberos Auth is really in use there | If not, do not install it. Kerberos Auth brings a certificate, a keytab and an Active Directory account to look after. |
| Service account | `ServiceAccount` |
| Current version | `-Mode Discover` or `-Mode Verify` will tell you |

For connectors that are already installed, `-Mode Discover` fills in most of this for you. It reads each connector's version, services, service account, tenant, syslog target, ports, proxy, install folder and FIPS mode over SSH, changes nothing, and writes a draft spreadsheet in the columns of the fleet file:

```powershell
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -Mode Discover -Connector connector1.example.local,connector2.example.local
```

Complete the blanks the `Notes` column names (usually the installer, the es-config file and, for Kerberos Auth, the PFX), check the group names, and write the fleet file from it with `-ImportFleet <file> -DryRun`, then without `-DryRun`. A server without a connector has no settings to read: fill in its row by hand. With no connectors installed at all, start from the template `FleetDeploy/fleet.example.xlsx` instead. The Fleet File Reference has the rules for both, under "Building the fleet file from a spreadsheet" and "Discovering existing connectors".

If you keep the fleet in the spreadsheet, keep it as the source: change the sheet and import it again, rather than editing the fleet file and the sheet separately. The import replaces every group in the fleet file and keeps a dated copy of the old file; before it does, a note names every group, connector and setting the new file would not have.

`-Mode Verify` against the first fleet file then confirms sign-in to every connector and the state of each.

### Compatibility

Before pointing the fleet file at a new installer, read Omnissa's release notes for that connector version:

- which Access service versions it works with (a connector can be too new for an on-premises Access appliance);
- which versions it can be upgraded from;
- whether a new `es-config.json` must be generated for the upgrade (Omnissa's release notes for 26.05 say so; Getting Started, quick start, "What to have ready", says where to make one);
- which custom settings have to be supplied again.

The tool installs what you give it. It does not check compatibility with the Access service. Up to 1.6.0 it does not check Omnissa's supported upgrade path either: given an older connector, it runs the new installer as an upgrade whatever the gap. When your connectors' version is not among those the new version can be upgraded from, upgrade through one that is, one run per step (Getting Started, 14.18). Omnissa's 24.12 upgrade guide says that Access does not support mixing versions of the User Auth service: upgrade every User Auth connector of a tenant in the same change window.

Since 1.7.0 (built and tested offline; on lab connectors in reads and dry runs, on 2026-12-15 in three real runs that took one connector step by step from 22.09.1.25 to 26.10, and on 2026-12-15 and 2026-12-16 in two real runs that uninstalled two connectors on 21.08.0.1 and installed them fresh) the tool checks the path against `FleetDeploy/upgrade-paths.psd1`, which holds the supported upgrade paths as data: for each installer version, the installed versions it upgrades in place. An older connector with no listed direct upgrade to the group's installer is refused, with nothing touched, and a dry run's ROUTE section shows, per connector, the path and how many runs it takes, before anything is changed. The same file holds the versions the hotfix is for and the last connector version an on-premises Access release supports (a run that installs a version above it gets a warning, never a stop: the tool cannot tell whether a tenant is on-premises). Keep the file current: when Omnissa publishes a release, add its entry from the release notes, and write in it who confirmed the change and when. Without the file the tool checks no path, as up to 1.6.0. How It Works describes the rule.

### Settings the tool carries

| Setting | Carried by the tool |
|---|---|
| Services, service account, tenant configuration | Yes |
| Trusted CA certificates | Yes (`TrustStore`) |
| Kerberos certificate | Yes (`Pfx`), and put back after an upgrade |
| Syslog target | Yes (`Syslog`) |
| Outbound proxy, custom ports, install folder, FIPS mode | Yes, since 1.4.0 (`ProxyHost` and the rest; see the Fleet File Reference). Not yet proven by a real run. |
| Java memory or other hand edits to service files | No. Reapply by hand after an upgrade. `-ForceUninstallAndReinstall` (1.7.0) keeps nothing but what the fleet entry names and the configuration file; its ROUTE lists what is lost. |

## 2. Choose the route per environment

| Situation | Route |
|---|---|
| Admin machine is a Mac or Linux box | SSH |
| Windows admin machine, SSH allowed on the servers | SSH (all modes available) |
| SSH not allowed on the servers | WinRM for installs; no Verify, Discover or repair modes |
| No remote execution allowed at all | `-Mode Stage` needs SSH to copy; otherwise copy the staging folder's files to the connector yourself and run `Invoke-ConnectorUpgradeLocal.ps1 -Prompt` there with a hand-written `job.json` |
| Change window when nobody is present | `-Mode Stage`, then `-Schedule` on each connector |

Kerberos Auth connectors need a domain admin account at run time on every route.

For connectors with Kerberos Auth, SSH works. Over WinRM their sign-in failed in the lab with `0x80090322`, because the Kerberos Auth set-up holds the name WinRM asks Kerberos for, unless Microsoft's `spn_prefix` value was set on the admin machine; with it, WinRM dry runs have passed, and a real upgrade over WinRM to such a connector is not yet proven. The value applies to the whole admin machine ([Troubleshooting](Troubleshooting.md#0x80090322-on-a-kerberos-auth-connector), [Security](Security.md#winrm)).

## 3. Lay out the staging folder

One staging folder per trust boundary. Each holds the tool and that boundary's files:

```
\\fileserver\Deploy\AccessConnector\
    FleetDeploy\
        Invoke-AccessConnectorUpgrade.ps1
        Invoke-ConnectorUpgradeLocal.ps1
        upgrade-paths.psd1
        fleet.psd1
        FleetLogs\
    Silent Install\Install-AccessConnector.ps1
    Installers\
    Configs\
    ChildCerts\
    TrustedCerts\
```

Keep the two scripts and `upgrade-paths.psd1` in `FleetDeploy`, and the wrapper, identical in every copy. Update all copies together. Since 1.5.5 the wrapper carries the same version as the two `FleetDeploy` scripts, so `-Help` on each shows whether a copy is complete. `upgrade-paths.psd1` (1.7.0) is data, not a script: a copy without it still runs, but checks no upgrade path, and refuses `-ForceUninstallAndReinstall` and `StepInstallers` before anything is contacted. The installers of in-between versions, for connectors you take forward step by step, can go in `Installers` too; the fleet file names them under `StepInstallers`, relative to the staging root.

### Several domains or forests

Where domains do not trust each other, a file share in one is usually not readable with accounts from the other. Use one copy of the staging folder per domain:

1. Put a copy on a share in each domain, each with that domain's `Configs` and `ChildCerts`.
2. In each copy, name the fleet file after the domain: `fleet.<domain>.psd1`. A machine joined to that domain picks it up automatically; from elsewhere use `-Fleet <domain>`.
3. List every copy under `StagingFolders` in each fleet file. If you run a tenant from the wrong copy, the error then names the right one and the `cd` command to get there.

### Several admin machines

`fleet.<computer name>.psd1` is chosen before the domain and default files, so each admin machine can have its own view of the fleet in the same shared folder.

## 4. Prepare the connectors

- SSH route: stand up OpenSSH Server with key sign-in on each connector (Getting Started, section 4). `Prerequisites\Install-OpenSSHServer.ps1` does the server's part in one step: on the server, or on several servers through `Invoke-Command` from a Windows admin machine (Getting Started, section 4, "The quick way"). For every connector in one OU, use `Deploy-OpenSSH-GPO.ps1` (below), or push the same script with your configuration tool.
- WinRM route: confirm `Test-WSMan <connector>` answers.
- Check each connector has at least 3 GB free on `C:`. The tool warns below that.
- If a PowerShell module-logging policy applies to the connectors, arrange an exception for the run. The tool refuses to start under it, in the repair modes too.
- If the policy *Include command line in process creation events* (event 4688, turned on by hardening baselines such as the CIS Benchmarks and DISA STIGs for Windows Server) applies to the connectors, arrange an exception for the run as well: the tool refuses an install or upgrade under it, dry runs included (1.5.3), because the vendor installer gets the passwords on its command line and the Security event log would keep them. On one connector, `reg query HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit /v ProcessCreationIncludeCmdLine_Enabled` shows the value the tool reads (1 is on); or ask whoever owns the baseline.
- Where neither exception can be had (a domain Group Policy puts the policy back at the next refresh, change control does not allow it, or the security team is alerted when it changes), decide beforehand whether the run is to accept the record with `-AllowPasswordsInEventLog`, and plan to change the configuration file, PFX, service account and proxy passwords afterwards ([Security](Security.md#when-the-policy-cannot-be-lifted--allowpasswordsineventlog)). `-Yes` does not accept it.
- Sysmon or endpoint security software that records process command lines keeps the passwords too, whatever the tool does; it cannot see them. If the connectors run such software, treat the passwords as recorded and plan to change them after the run.
- If the connectors run an endpoint-protection product with a firewall of its own, open port 22 there as well, for `C:\Windows\System32\OpenSSH\sshd.exe`: it can drop SSH while Windows Firewall lets it in and ping still answers.
- Decide whether Windows Firewall is to be on. The limit that `-AllowFrom` sets, by hand or through the GPO below, is a Windows Firewall rule: it holds only where Windows Firewall is on for the profile of the connector's network, and where Group Policy does not ignore local rules. Where it is off, port 22 is open to every address that can reach the server. `Install-OpenSSHServer.ps1` never turns the firewall on; since 1.0.5 it says which it found (`In force`, `NOT in force` with a warning, or `local rules not in force`), on screen and in its audit line ([Security](Security.md#the-set-up-scripts-in-prerequisites)). On a connector, `Get-NetFirewallProfile -PolicyStore ActiveStore | Format-Table Name, Enabled` shows it.

### Many connectors: Deploy-OpenSSH-GPO.ps1

`Prerequisites\Deploy-OpenSSH-GPO.ps1` makes one Group Policy object (GPO) that runs `Install-OpenSSHServer.ps1` as a computer startup script, with your public keys and the networks allowed to reach port 22, and links it to one organizational unit (OU). Every computer in that OU, and in the OUs under it, runs it at its next restart.

1. Put the connectors' computer accounts in an OU of their own. The script refuses the domain root unless you add `-AllowDomainRoot` and `-AllowDomainControllers`, an OU with a domain controller in it or under it unless you add `-AllowDomainControllers`, and a container such as `CN=Computers`, which Group Policy cannot be linked to.
2. Run it in Windows PowerShell 5.1 on a domain-joined Windows machine that has the Group Policy Management tools and the Active Directory module (on Windows Server: `Install-WindowsFeature GPMC, RSAT-AD-PowerShell`), with an account that may create GPOs, link them on the OU and write to SYSVOL. Show the plan first; `-WhatIf` changes nothing:

```
$ou = 'OU=Access Connectors,DC=example,DC=local'
.\Deploy-OpenSSH-GPO.ps1 -TargetOU $ou -PublicKeyFile .\connector_ed25519.pub `
    -AllowFrom 10.0.0.0/24 -WhatIf
```

3. Run the same command without `-WhatIf`. It shows the plan again and goes on only when you type `YES` (`-Yes` instead, for a run with nobody at the keyboard). It refuses to run without `-AllowFrom`, unless you add `-AllowFromAnyAddress`: a computer where the GPO installs OpenSSH Server then accepts port 22 from any address, through the install's own firewall rule. Rules limited before stay as they are. It writes the payload, a small startup wrapper and a settings file with the keys and networks into the GPO's own folder in SYSVOL, registers the startup script, checks all of it and links the GPO last. If a step fails, a GPO made in that run is deleted again, so nothing is left linked but empty.
4. Restart the connectors when it suits you: a startup script runs only while a computer starts, and `gpupdate` alone does not run it. One restart is enough on Windows Server. Then, elevated on each connector, `gpresult /r /scope computer` must list the GPO under Applied Group Policy Objects. The payload's own logs are in `C:\ProgramData\ssh\logs` there, except when payload 1.0.3 or later found that folder not safe to use and stopped (Troubleshooting, `C:\ProgramData\ssh is not safe to use`); its audit log holds the host key fingerprint as `hostKey=` (Getting Started, section 4.6). Since payload 1.0.5 the audit line also holds the firewall state the run read, `firewallProfiles=` and `firewall=` (which says `NOT in force` where Windows Firewall is off, and `local rules not in force` where Group Policy ignores them), and the warnings, `warnings=` and `warn=`; each warning is also a `[WARN]` line in the error log beside it. An error log after a startup run is then not a failure by itself: read `outcome=` in the audit line.
5. To change the keys or a setting later, run it again with every setting: a rerun replaces the GPO's settings, and its plan lists what changes. For another OU, give it a GPO of its own with `-GpoName`: the script refuses a GPO that is linked to another OU as well, unless you add `-AllowOtherLinks`.

Keys are only added. A key taken out of the GPO stays trusted on the computers that already ran it, until its line is deleted from `C:\ProgramData\ssh\administrators_authorized_keys` there; `Deploy-OpenSSH-GPO.ps1 -Help` (UNDOING IT) has a command for it. Removing the GPO, or its link, does not remove OpenSSH Server or the keys from a computer that already ran it.

Run `Install-OpenSSHServer.ps1` by hand on one connector first, with the same settings: what only a computer can tell, such as a `-Source` folder that is not there, fails on that computer at every startup. Computers that take their updates from WSUS need Windows Update allowed for Features on Demand by policy, or a Features on Demand share the computer accounts can read, given as `-PayloadParameters @{ Source = '\\fileserver.example.local\FoD' }`.

Version 1.0.0 of the script has run against one domain in the lab, for one OU, with `-WhatIf` first; two of its servers, which already had OpenSSH Server, applied the GPO at their next restart. On 2026-12-02 it updated that GPO, `-WhatIf` first, replacing the payload with `Install-OpenSSHServer.ps1` 1.0.2, and on 2026-12-03 with 1.0.3. On 2026-12-09 a server of that OU, already set up, ran payload 1.0.3 at a restart and changed nothing (that it was this GPO's payload is known by elimination; Validation Record). Version 1.0.1 of the deployer has not run against a domain yet, and neither payload 1.0.4 nor the payload 1.0.5 that ships with 1.6.0 has run on a server; a plan made with a new payload shows a new payload hash, and a GPO keeps the payload it has (1.0.3 in the lab) until the deployer runs again. Until then its computers run that payload, which says `In force` where Windows Firewall is off and keeps its warnings in no log. Not yet run: `-PayloadParameters`, and a computer that installs OpenSSH Server through it. Since 1.0.2 the payload starts sshd only after the key, firewall and `sshd_config` steps; run by hand, that is proven on a first install and on a server where OpenSSH Server was installed but had never started, not yet through the GPO at startup. Over SSH with key sign-in, run the deployer on the domain's PDC emulator: the session has no network credentials, and on another domain controller `Get-ADDomain` failed with `Unable to contact the server` (Troubleshooting).

## 5. Take a safety net

The tool keeps copies of the keytab and of the Kerberos Auth configuration before it changes them, and restarts the services if an install fails. It does not snapshot the server. For production connectors, take a virtual machine snapshot or backup before the change window and remove it once the connector is confirmed healthy. Before `-ForceUninstallAndReinstall` (1.7.0) the snapshot is the only way back: the tool has no rollback for an uninstall, and a snapshot does not restore services deleted in the Access console.

## 6. Run the change

A sequence that has worked:

1. **Verify everything.** `-Mode Verify`. Fix anything red before you start.
2. **Dry run the tenant.** `-Tenant <name> -DryRun`. This proves every password and file before any service stops. Since 1.6.0 it goes on to every connector after one fails for a reason of its own, so one dry run shows each connector's result; it stops only where an account or password was refused (and, over SSH, before anything is asked, where a connector fails the sign-in check).
3. **Upgrade the first connector only.** `-Tenant <name> -Connector <first host>`. Sign in through Access and confirm the tenant still works on the remaining connector while this one is down, and on this one when it is back.
4. **Upgrade the rest of the tenant.** `-Tenant <name>`. Connectors already on the new version are skipped by the installer step.
5. **Verify again.** `-Mode Verify`.
6. **Check the Access console.** Connectors page: each connector and service should show as active on the new version.
7. **Test a sign-in** by each method the connector serves, including a Kerberos sign-in where Kerberos Auth is installed.

Allow about ten minutes per connector. In testing each connector took between nine and eighteen minutes.

### Older connectors (1.7.0)

Built and tested offline; on lab connectors Verify, Discover, dry runs (over SSH and WinRM) and a command without `-DryRun` that stopped before `YES` for a step with `-Parallel`, on 2026-12-15 step by step for real on one connector without Kerberos Auth, over SSH, from 22.09.1.25 to 26.10, and on 2026-12-15 and 2026-12-16 an uninstall and fresh install for real on each of two connectors without Kerberos Auth, over SSH, from 21.08.0.1 to 26.05 and to 26.10 (Validation Record). Plan it in a lab first.

1. **Read ROUTE of a dry run.** `-Tenant <name> -DryRun` reads each connector, read-only, before anything is changed (over SSH before anything is asked; over WinRM only with `-ForceUninstallAndReinstall`, after the sign-in, and otherwise ROUTE shows each group's plan) and shows, per connector, the version installed, the path to the group's installer, how many runs it takes, the hotfix, and what a real run does. A connector marked as stopping the run would stop a real run there, and the connectors after it are not attempted: settle it first, or leave it out with `-Connector`.
2. **Choose a way on** for each connector that has no listed direct upgrade:
   - **Step by step:** put the installers of the in-between versions under `Installers` and name them under `StepInstallers` at the top of the fleet file. Each run takes one listed in-place step per connector and ends `Success` with `RUN AGAIN`; check the connector, then run the same command again until the group's installer is installed. Not with `-Parallel` or `-Mode Stage`. On a Kerberos Auth connector a step below the group's installer may not get the PFX certificate back until the last step: take it out of the Kerberos method's service hosts first (RECOMMENDED says so).
   - **Uninstall and install fresh:** `-ForceUninstallAndReinstall -Connector <host>`, one connector of a tenant per run, with a snapshot taken first. Add `-RemoveJava` to also uninstall a Java program installed inside the connector's own folder. ROUTE lists what is lost; record hand edits (Java memory in the service `.xml` files) first. A Kerberos Auth connector needs a `Pfx` in its fleet entry. If the uninstall needs a restart, the run stops before the install (`RestartNeeded`): restart the server yourself, then run the same command again.
3. **Do the console steps yourself.** The tool does no Access console work. RECOMMENDED lists what the upgrade procedure says to do there: move the connector out of the services it runs, and before an uninstall, the vendor's step of deleting its services. In the lab on 2026-12-16 a connector whose two services had been deleted in the console that way came back after a run of `-ForceUninstallAndReinstall` (21.08.0.1 to 26.10.0.0, the same configuration file): one entry, both services active at the new version; after a run of 2026-12-15, a connector whose services were not deleted showed as one entry at its new version too, seen on 2026-12-16 (Validation Record). Tried once each, on connectors without Kerberos Auth.
4. **For on-premises Access**, mind the warning: stop at the last connector version the path data names for your Access release.

### Faster, with more risk

| Switch | Effect |
|---|---|
| `-ParallelTenants` | Fleet entries run side by side, one connector at a time in each. Each multi-connector entry still keeps one online. If an Access tenant is split over two entries (connector groups with different services), one connector from each can be down together. The first Kerberos Auth connector under each domain admin account starts a few seconds before the others, as with `-Parallel`, so a mistyped password costs one failed sign-in, not one per tenant. |
| `-Parallel` | Everything at once. Every tenant is offline until its connectors finish and a failure cannot stop the others, except a WinRM sign-in that a connector refuses, or a domain admin account that cannot start the task on a Kerberos Auth connector: the connectors not yet started are then left alone. One difference (1.5.3): the first Kerberos Auth connector under each domain admin account starts on its own, a few seconds before the others, which start only once its task has started there. Why: the task is registered with that password, a real sign-in against the domain; a mistyped password tried on many connectors at once would count as many failed sign-ins and can lock the account out, while tried once first it costs one. For labs and for single-connector tenants. |

Neither has been through a real run yet (see the Validation Record).

### Unattended

Add `-Yes` to skip the confirmation. Passwords are still asked at prompts unless you pass credentials as objects (`-Credential`, `-RunAsCredential`); the configuration, PFX and service account passwords are always prompted in SSH and WinRM modes. A run started with no terminal (with its input redirected, or with `pwsh -NonInteractive`; start scheduled runs with `pwsh -NonInteractive`, because a scheduler that gives the run a console is not detected otherwise) cannot answer them: it stops at the first prompt with exit code 1, an error-log and an audit entry, before anything is copied to a connector. (An SSH run checks the SSH sign-in on every selected connector before its first prompt, and stops there, naming SSH's reason, if one fails. In 1.4.1 a run with its input redirected ended silently with exit code 0.) For a change window with nobody present, use Stage mode:

1. `-Mode Stage -Tenant <name>` copies everything and writes `Run-Upgrade.cmd`.
2. On each connector, signed in at the console, by Remote Desktop, or over `ssh -t` (since 1.5.2):

```powershell
powershell -ExecutionPolicy Bypass -File C:\ProgramData\AccessConnectorUpdate\Invoke-ConnectorUpgradeLocal.ps1 -Prompt -Schedule "2027-01-15 22:30"
```

It asks for the account the job runs as (a domain admin for a connector with Kerberos Auth; Enter takes the signed-in account where it may) and that account's Windows password, or takes `-RunAsUser`. The passwords are typed now and stored in `secrets.dat`, encrypted for the server and readable by Administrators and SYSTEM only (since 1.5.2; run on 2026-12-01 in an `ssh -t` session signed in by key, on one connector without Kerberos Auth: the job read it under the domain account chosen at the prompt and it was gone afterwards; `-RunAsUser` and a job with Kerberos Auth not yet run); the task runs at the time given, under that account. Stagger the times so two connectors of one tenant do not run together. Check each with `-Mode Verify` afterwards. The task deletes itself, and with it the account's Windows password that Task Scheduler keeps, when the run ends, or 12 hours after the time given if it has not run by then (since 1.5.1; proven at the console with 1.5.1 and over `ssh -t` with 1.5.2, each time on a connector without Kerberos Auth; the expiry not yet run). A time that has already passed on the connector's clock is refused, and so is a new time while an earlier scheduled run there is still running; nothing is written then (both refusals built and tested offline, not yet run on a connector).

## 7. Clean installs and service changes

- **New server:** add it to the fleet entry and run the normal command with `-Connector <host>`. See Getting Started, section 10.
- **Reinstall a broken connector:** `-ForceReinstall -Connector <host>`.
- **An older connector with no listed direct upgrade (1.7.0):** step by step with `StepInstallers`, or `-ForceUninstallAndReinstall -Connector <host>` ([Older connectors](#older-connectors-170) above). `-ForceReinstall` acts only on a connector already on the installer's version.
- **Add or remove a service on an installed connector:** change `Services` in its fleet entry and run with `-ForceReinstall`. Do not try a silent `msiexec ... REMOVE=<feature>`; it fails and damages the connector's saved settings (Engineering Notes).
- **After removing Kerberos Auth:** disable the Active Directory user account named after that connector, which the vendor set-up created.

## 8. Routine operations

| Task | Command |
|---|---|
| Health report | `-Mode Verify` |
| Fleet kept in a spreadsheet | Change the sheet; `-ImportFleet <file> -DryRun`, then without `-DryRun` |
| Next connector release | New installer in `Installers`; update `Installer`, `InstallerVersion`, `ExpectVersionPrefix`; with 1.7.0, add the release's supported upgrade paths to `upgrade-paths.psd1` from its release notes (who confirmed it, and when), if the tool's copy does not list it yet; dry run, and read ROUTE; upgrade |
| Certificate renewal for Kerberos Auth | New PFX in `ChildCerts` (same or new file name in `Pfx`); `-Mode RepairCertificate -DryRun`, then without `-DryRun` |
| Empty keytab | `-Mode RepairKeytab` |
| Audit trail | Run with `-AuditLog <folder>` every time; one line is appended per run, naming the accounts used on the connectors (since 1.5.5 also for a run refused before it starts, an error the tool did not expect, or Ctrl+C) |

Verify marks a certificate that has expired, so a scheduled `-Mode Verify` doubles as a certificate check. Since 1.5.1 its exit code is 1 when any connector could not be read or has a red line (a service down, the keytab empty or missing, a wrong certificate for a group with a `Pfx`), and the error log names what is red; a yellow line (nothing installed, a Java process without the patch flag; since 1.7.0 the flag only on a version the path data lists the hotfix for, and also a service of the other connector generation still registered) keeps exit code 0, so look at the output as well. Since 1.7.0 Verify also says what an upgrade to the group's installer takes, from the path data.

## 9. Rolling back

The tool does not downgrade a connector. If an upgrade leaves a connector unhealthy:

1. Read the message: it names each failed check. Many have a direct fix (`RepairKeytab`, `RepairCertificate`, a restart).
2. If the installer itself failed, the tool has already restarted the services that were running before. Check with `-Mode Verify`.
3. If the connector cannot be recovered, restore the snapshot or backup from step 5, or uninstall and clean install the previous version by pointing a fleet entry at the previous installer.
4. After `-ForceUninstallAndReinstall` (1.7.0) there is no old installation to go back to: if the install failed, the message says that no connector is installed; fix the cause and run the same command again, which installs fresh, or restore the snapshot.

Because the run stops at the first unhealthy connector, the tenant's other connectors are still on the old version and still serving.

## 10. Keeping the tool itself up to date

1. Pull the new version of this repository.
2. Copy `FleetDeploy/Invoke-AccessConnectorUpgrade.ps1`, `FleetDeploy/Invoke-ConnectorUpgradeLocal.ps1`, `FleetDeploy/upgrade-paths.psd1` (since 1.7.0) and `Silent Install/Install-AccessConnector.ps1` to every staging folder, keeping the previous files as dated backups. Without `upgrade-paths.psd1` beside them the scripts check no upgrade path; if you added entries to your copy, compare it with the new one before you replace it. Copy the whole `Silent Install` folder of the same release: since 1.7.0 the helper refuses a job that an `Install-AccessConnector.ps1` of an earlier release cannot take. Copy the spreadsheet templates (`FleetDeploy/fleet.example.xlsx`, `fleet.example.csv`) as well if you use them.
3. Run `-Help` to confirm the version (since 1.5.5 the wrapper's `-Help` shows the same version as the two `FleetDeploy` scripts), then `-Mode Verify`.

Do not update the scripts while a run is in progress.
