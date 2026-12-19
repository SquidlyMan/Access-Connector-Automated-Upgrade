# Access Connector Automated Upgrade

[![Checks](https://github.com/SquidlyMan/Access-Connector-Automated-Upgrade/actions/workflows/checks.yml/badge.svg)](https://github.com/SquidlyMan/Access-Connector-Automated-Upgrade/actions/workflows/checks.yml)

Install, upgrade and repair Omnissa Access Connectors from one command, one connector at a time per tenant, with checks before and after every change.

It is for Omnissa Access administrators who run Access Connectors (the Directory Sync, User Auth, Kerberos Auth and Virtual App services) on Windows Server and want to upgrade them all the same way from one admin machine. Omnissa Access was formerly VMware Workspace ONE Access, and before that VMware Identity Manager. The tool needs PowerShell 7 on the admin machine, SSH or PowerShell remoting (WinRM) to each connector, the connector installer, each tenant's configuration file and, for Kerberos Auth, a PFX and a domain admin account ([Requirements](#requirements)).

The tool is not tied to one connector version: it installs whichever installer file your fleet file names, for an upgrade, a clean install on a new server, or a same-version reinstall. So far it has been run with 24.12, 26.05 and 26.10, and on one connector with 24.07, which the tool up to 1.6.0 does not recognise as a connector: it installed 24.07 and upgraded it, but reported the install `Unhealthy` and no version before the upgrade ([Validation Record](docs/Validation-Record.md)); and, with 1.7.0, with 21.08.0.1 in reads and dry runs (2026-12-14 and 2026-12-15) and on two connectors uninstalled from it and installed fresh at 26.05 and at 26.10 (2026-12-15 and 2026-12-16), and on one connector from 22.09.1.25 step by step through 24.07 and 24.12.1.0 to 26.10 in three real runs (2026-12-15). Up to 1.6.0 it does not check which versions Omnissa supports upgrading from. Version 1.7.0, built and tested offline and run on lab connectors so far in Verify, Discover, dry runs and those five real runs, recognises that earlier generation of the connector and checks each upgrade against the supported upgrade paths in `FleetDeploy/upgrade-paths.psd1`, a data file to be edited when Omnissa publishes a release: an older connector with no listed direct upgrade to the installer is refused, untouched, and the run names two ways on (step by step, or uninstall and install fresh). Read Omnissa's release notes for the version you install either way.

> **Unsupported.** This is an independent community tool. It is not an Omnissa product, it is not affiliated with or endorsed by Omnissa, and it is not covered by Omnissa support ([NOTICE](NOTICE.md)). It is provided "as is", with no warranty. Use it at your own risk and test it in a lab first. Each script of the tool and in `Prerequisites` shows the full disclaimer with `-Help`.

## What it does

- **Upgrades** existing connectors to the version of the installer you name.
- **Clean installs** a connector on a server that has none, with the same command.
- **Reinstalls** at the same version with `-ForceReinstall` (uninstall, then fresh install).
- **Checks the upgrade path** (1.7.0; built and tested offline; on lab connectors Verify, Discover and dry runs, over SSH and WinRM, 2026-12-14 to 2026-12-16, and real runs over SSH: three on one connector, 2026-12-15, and one on each of two others, 2026-12-15 and 2026-12-16). The supported upgrade paths, the versions the hotfix is for and the last connector version an on-premises Access release supports are data in `FleetDeploy/upgrade-paths.psd1`, not code; edit that file when Omnissa publishes a release, and write in the entry who confirmed the change and when. Before `YES` (over SSH, and over WinRM with `-ForceUninstallAndReinstall`; otherwise over WinRM as each session opens) the tool reads what is installed on each connector, read-only, and shows its route (ROUTE): the version installed, the path to the group's installer, how far this run gets and the ways on. An older connector with no listed direct upgrade to the group's installer is refused, untouched. A run that would install a version above the on-premises limit gets a warning, never a stop: the tool cannot tell whether a tenant is on-premises. Without the file the tool still runs, but checks no path, as up to 1.6.0.
- **Takes older connectors forward** (1.7.0; built and tested offline; step by step proven on one lab connector without Kerberos Auth, over SSH, 22.09.1.25 -> 24.07 -> 24.12.1.0 -> 26.10, 2026-12-15; the uninstall and fresh install proven on two lab connectors without Kerberos Auth, over SSH, 21.08.0.1 -> 26.05 and 21.08.0.1 -> 26.10, 2026-12-15 and 2026-12-16), two ways: step by step, one listed in-place upgrade per run with the installers named under `StepInstallers` in the fleet file (the run ends `Success` with `RUN AGAIN`; run the same command again), or uninstall and install fresh with `-ForceUninstallAndReinstall`, with the fleet entry's settings and the same configuration file (with `-RemoveJava`, also a Java program installed inside the connector's own folder). It recognises both generations of the connector, `Access Connector` and the earlier `Workspace ONE Access Connector`, and refuses, untouched, a server where it finds instead another product (`VMware Identity Manager Connector`), a connector-like product it does not know, or connector services left without a product. It never restarts a server (a run whose uninstall needs a restart stops before the install), never changes `JAVA_HOME` (it warns when one would stop a service), changes the machine `Path` only to remove, after an install that ended well, entries whose folder does not exist (the old connector folder's `OpenJDK/bin`, which a step to the other generation leaves, or a bare `/bin`), saving the value first (2026-12-15; run after the uninstall and fresh install on those two connectors, where it removed the old folder's entry; not yet on other routes), does no Access console work (it prints what the upgrade procedure recommends), and has no rollback for an uninstall: take a snapshot first.
- **Installs the services you choose**, for a single connector or a group of connectors: Directory Sync, User Auth, Kerberos Auth, Virtual App.
- **Keeps tenants online**: connectors in a tenant are done one at a time, and the run stops if one does not come back healthy (that stop has not yet been seen in a real run). It does not check a tenant's other connectors before it takes one down: fix whatever `-Mode Verify` shows in red first.
- **Reaches connectors over SSH or WinRM.** Proven so far: SSH from a Mac, and WinRM from Windows for connectors without Kerberos Auth. For connectors with Kerberos Auth, SSH works; WinRM works for dry runs with Microsoft's `spn_prefix` value set on the admin machine (without it the sign-in fails with `0x80090322`; [Troubleshooting](docs/Troubleshooting.md#0x80090322-on-a-kerberos-auth-connector)); a real upgrade over WinRM to such a connector is not yet proven. Built, not yet proven: SSH from Windows or Linux.
- **Covers the Kerberos Auth steps a silent upgrade leaves out**: runs the install under a domain admin account so the keytab is rebuilt, checks the keytab, and puts your PFX certificate back after an upgrade (the vendor installer replaces it with a self-signed one). The put-back has run at the end of a real upgrade once (1.5.5, 2026-12-09), and `-Mode RepairCertificate`, which uses the same routine, is proven. After an upgrade, look at the certificate column of `-Mode Verify`, and run `-Mode RepairCertificate` if it shows `SELF-SIGNED by the installer`.
- **Repairs** an empty keytab (`-Mode RepairKeytab`) or a wrong certificate (`-Mode RepairCertificate`) without reinstalling.
- **Reports** the state of every connector (`-Mode Verify`), with exit code 1 when a connector could not be read or has a red line. It installs nothing and changes no connector setting; on each connector it makes, checks and locks its own staging folder and copies its helper there.
- **Checks the SSH sign-in first**: before it asks for anything, an upgrade, dry run or repair over SSH signs in to every selected connector and stops if one fails, with SSH's own reason and, when that reason suggests one, a hint.
- **Rehearses** with `-DryRun`: copies the files and runs every pre-flight check on every connector, installs nothing, and says when a real run would skip a connector. As in a real run, the copy first empties `TrustedCerts` in the connector's staging folder for a group with `TrustStore`.
- **Carries the installer settings** from the fleet file: install folder, FIPS mode, service ports and an outbound proxy. Built; no connector has yet been installed with any of them.
- **Builds the fleet file from a spreadsheet** (`-ImportFleet`): one row per connector in an Excel workbook or a CSV file, checked before anything is written. An existing fleet file is kept as a dated copy. Templates are in `FleetDeploy`. Run so far on a Mac only.
- **Discovers connectors already installed** (`-Mode Discover`): reads their current settings over SSH, copying and changing nothing, into a draft spreadsheet for the import. Run so far from a Mac only.
- **Protects passwords**: asked at hidden prompts, never stored, masked in all output, also where the white space inside one was changed (one shorter than 4 characters, or of only white space, only in the vendor installer's log; one whose white space was changed only when it has 4 or more characters that are not white space; see [Security](docs/Security.md)), and removed from the vendor installer's own log after each install. A connector whose event log would keep them (PowerShell module logging, or process command lines in event 4688) is refused, unless the run is given `-AllowPasswordsInEventLog` ([Security](docs/Security.md#why-the-default-refuses)).
- **Comes with set-up scripts** in `Prerequisites`: PowerShell 7 for a Windows or macOS admin machine, and OpenSSH Server with key-only sign-in for one connector, or for every connector in an organizational unit (OU) through Group Policy. In the lab the OpenSSH scripts have set up key-only sign-in by hand (with 1.0.2, a first install of OpenSSH Server included; 1.0.3 has run only on servers already set up, and neither 1.0.4 nor the 1.0.5 that ships with 1.6.0 on any) and through Group Policy (payload 1.0.0, at startup on servers that already had OpenSSH Server). On 2026-12-09 payload 1.0.3 ran at startup on two servers already set up, from a Group Policy startup script, and found nothing to change; payloads 1.0.4 and 1.0.5 have not yet been seen at startup. The limit that `-AllowFrom` puts on port 22 holds only where Windows Firewall is on: on a lab server where it is on, port 22 answered the allowed address and not a second one (2026-12-12); on the lab's connectors it is off, so no limit is in force there, and from 1.0.5 on the script says so (built, not yet run on a server). The macOS PowerShell 7 script (2.1.2, the version that ships) has upgraded PowerShell 7 on a Mac; the Windows one has run as 1.0.2, on a Windows admin machine already on the newest PowerShell 7 that had an MSI (the newest release then, 7.7.1, had none), and changed nothing: it has not yet installed anything, and the 1.0.3 that ships with 1.6.0 has not yet run on Windows. See [Status](#status).

## Status

Version 1.7.0, not yet released, is about older connectors, on the owner's decisions of 2026-12-13. It builds on 1.6.0. It recognises the earlier generation of the connector (`Workspace ONE Access Connector`, with its own service names and folder), keeps the supported upgrade paths as data in `FleetDeploy/upgrade-paths.psd1`, shows each connector's route before `YES`, and takes a connector with no listed direct upgrade forward step by step (`StepInstallers`) or by uninstalling it and installing fresh (`-ForceUninstallAndReinstall`, with `-RemoveJava`). Eight changes reach real runs that use no new switch: among them, an older connector with no listed direct upgrade is refused instead of upgraded across the gap, the hotfix is applied only on the versions the data file lists it for, a product the tool does not know is refused, and (asked for on 2026-12-15) after an install that ended well the machine `Path` entries whose folder does not exist are removed ([Changelog](CHANGELOG.md)). It is built and tested offline. On 2026-12-14 it ran on three cloned lab connectors of the earlier generation (21.08.0.1 and 22.09.1.25), under Windows PowerShell 5.1 there, in `-Mode Verify`, `-Mode Discover` and dry runs only, apart from a command without `-DryRun` that stopped before `YES` (a step with `-Parallel`). On 2026-12-15 it ran Verify and dry runs again (over WinRM too) and its first real runs: three runs of one command over SSH took one of them step by step from 22.09.1.25 to 26.10, the hotfix applied at 26.10 ([Validation Record](docs/Validation-Record.md)). Two changes of that day came after those runs: the machine `Path` cleanup and the words of a dry run, which now say what a real run of the same command does. With them, on 2026-12-15 and 2026-12-16, it uninstalled the two 21.08.0.1 connectors and installed them fresh (`-ForceUninstallAndReinstall`), at 26.05 and at 26.10, each after its dry run: the hotfix applied, the old folder's `Path` entry removed, and in the Access console one entry each, the second also after its services had been deleted there ([Validation Record](docs/Validation-Record.md)). On 2026-12-17 and 2026-12-18, as committed locally on 2026-12-16 (commit `c62a4b0`), it ran again over SSH on two connectors without Kerberos Auth: a rerun on a connector already on its target, which installed nothing and restarted no service, dry runs of both force switches, and its first real `-ForceReinstall`, at 26.10.0.0; the check of 2026-12-16 of the warnings after a good install had no earlier warning to judge in that install, so it stays built, not proven. No clean install on a server without a connector has run with it. The `Prerequisites` scripts are unchanged.

Version 1.6.0, not yet released, fixes two faults found by review: what stops a run (a WinRM sign-in that a connector refuses, a domain admin account that cannot start the task) is no longer read from a message that masking can change, and a fleet file with two entries of one `Name` is refused before anything is asked or contacted. It also changes three things the owner asked for: a dry run goes on to every selected connector after one fails, so that each gets its own result, and stops only where the account or password itself was refused (a WinRM sign-in, the domain admin task, or the service account, which the domain refusing now stops too; over SSH a connector that fails the sign-in check still stops the run before anything is asked); `-Mode RepairKeytab` checks each connector's keytab first and uses the domain admin account only where the keytab is empty or missing; and the run's stop lines and the repair modes' warnings say only what is true for the run ([Changelog](CHANGELOG.md)). It is built and tested offline and has not run on a connector. Two set-up scripts change with it: `Install-OpenSSHServer.ps1` 1.0.5 says `NOT in force` where Windows Firewall is off, where no limit on port 22 holds, and keeps its warnings in its logs; the launcher `Install-PowerShell7.cmd` 1.0.3 keeps a window of its own open after a success, and the window that asks for elevation gives back the elevated window's exit code. Both are built and tested offline; neither has run on Windows.

Version 1.5.6 is about WinRM and connectors with Kerberos Auth. When WinRM cannot sign in to such a connector (`0x80090322`), the run names the likely cause, with a check, and two ways on: SSH, or Microsoft's `spn_prefix` value on the admin machine ([Troubleshooting](docs/Troubleshooting.md#0x80090322-on-a-kerberos-auth-connector)). A WinRM run says before anything is asked when it selects a group with Kerberos Auth, and a run with `-ErrorLog` writes one more line to the error log for every WinRM session that could not be opened. It also masks a password where the white space inside it was changed, shortens the reason of a refused WinRM sign-in, and marks `-Authentication CredSSP` as never tried. Its orchestrator made two WinRM dry runs of a Kerberos Auth group in the lab (2026-12-12, before that day's last changes), which opened no session, as expected without the value. As released it then ran `-Mode Verify` on all ten connectors, so its helper has run on each, and a dry run over SSH of a Kerberos Auth group through the scheduled task, which passed and in which its wrapper ran the pre-flight on both connectors (2026-12-12); the Validation Record holds no install, upgrade or real repair with it (a same-version forced reinstall made with it in the lab on 2026-12-14 is not yet recorded there). Version 1.5.5 brought the scripts up to the author's script standards: help in sections with worked examples, the disclaimer and the notice on every run, audit and error logs (the install wrapper gains its own), passwords masked everywhere (with the limits [Security](docs/Security.md) names), and contradicting switches named before the work starts. 1.5.5 ran in the lab from 2026-12-08 to 2026-12-12: dry runs over SSH and WinRM (over WinRM on a Kerberos Auth group too, with Microsoft's `spn_prefix` value), a forced reinstall, a clean install of a Kerberos Auth connector through the scheduled task and its version upgrade, with the PFX certificate put back at the end of it, upgrades of one connector from 24.07 through 24.12.1 to 26.10, and keytab and certificate repairs that found nothing to change. The project started in November 2026. Every real run so far was in one lab: ten connectors on Windows Server, four Access tenants (three cloud, one on-premises) and two Active Directory forests.

| Last real run of each kind | Tool version | Date |
|---|---|---|
| Uninstall and fresh install (`-ForceUninstallAndReinstall`) of two connectors of the earlier generation without Kerberos Auth, over SSH: 21.08.0.1 to 26.05 (with `-RemoveJava`) and to 26.10, each with the hotfix (not released) | 1.7.0 | 2026-12-16 |
| Version upgrades step by step on one connector of the earlier generation without Kerberos Auth, over SSH, with `StepInstallers`: 22.09.1.25 to 24.07 and 24.12.1.0, then to 26.10 with the hotfix (not released) | 1.7.0 | 2026-12-15 |
| Install and version upgrades on one connector without Kerberos Auth, over SSH: a clean install of 24.07, then upgrades to 24.12.1 and to 26.10 (the tool did not recognise 24.07: Validation Record) | 1.5.5 | 2026-12-10 |
| Version upgrade: 26.05 to 26.10, a Kerberos Auth connector, over SSH through the scheduled task, the PFX certificate put back at the end | 1.5.5 | 2026-12-09 |
| Install: a clean install of 26.05 with Kerberos Auth on a server with no connector, over SSH through the scheduled task | 1.5.5 | 2026-12-09 |
| Install: a forced reinstall (uninstall, then fresh install) of a connector without Kerberos Auth, over SSH | 1.5.5 | 2026-12-09 |
| Clean install on servers with no connector, over SSH as a local administrator (their Kerberos Auth keytabs were left empty and repaired later) | 1.0.x | 2026-11-21 |
| Repair that found nothing to change: `-Mode RepairCertificate` and `-Mode RepairKeytab` on a Kerberos Auth group, each connector skipped as designed | 1.5.5 | 2026-12-09 |
| Repair that changed a connector: `-Mode RepairCertificate` (`-Mode RepairKeytab`: 1.2.x, the same day) | 1.3.0 | 2026-11-22 |
| `-Mode Verify` on all ten connectors, from both staging copies | 1.5.6 | 2026-12-12 |

- With 1.5.1 to 1.5.4 only Verify, dry runs and refused sign-ins have run; 1.5.5 has made the upgrades and installs above, and real repairs that found nothing to change. 1.5.6 has made the two WinRM dry runs above, which opened no session, and, as released, `-Mode Verify` on all ten connectors and a dry run over SSH through the scheduled task (2026-12-12); no install, upgrade or real repair with it is recorded yet. 1.6.0 has not run on a connector; 1.7.0 has, unreleased, in Verify, Discover and dry runs, and in the real step-by-step upgrade, the two uninstalls and fresh installs and the forced reinstall above. The runs above were made with the versions named, and the [Changelog](CHANGELOG.md) lists what has changed since.
- Proven so far: SSH modes from a Mac, and WinRM from Windows for connectors without Kerberos Auth. For connectors with Kerberos Auth, SSH works; WinRM works for dry runs with Microsoft's `spn_prefix` value set on the admin machine ([Troubleshooting](docs/Troubleshooting.md#0x80090322-on-a-kerberos-auth-connector)); a real upgrade over WinRM to such a connector is not yet proven. Not yet proven: SSH from Windows or Linux.
- Built but not yet proven, among others: a clean install over WinRM, a real run with `-Parallel` (a dry run has run) and `-ParallelTenants`, the installer settings (proxy, ports, install folder, FIPS mode), and what 1.7.0 adds beyond the runs above: steps on a Kerberos Auth connector or over WinRM, `-ForceUninstallAndReinstall` on a Kerberos Auth connector, from the current generation or over WinRM, its restart stops, the Java uninstall of `-RemoveJava`, the state file read back, most of the `JAVA_HOME` warnings, the removal of stale machine `Path` entries on other routes, most of the words of a dry run, and the warnings checked again after a good install.
- The set-up scripts in `Prerequisites` carry versions of their own: 1.0.5 for `Install-OpenSSHServer.ps1`, 1.0.3 for `Install-PowerShell7.ps1` with its launcher `Install-PowerShell7.cmd`, 1.0.1 for `Deploy-OpenSSH-GPO.ps1`, and 2.1.2 for `install-powershell7-macos.sh`, which continues the author's earlier 2.0.1. Of these versions only `install-powershell7-macos.sh` 2.1.2 has run: it upgraded PowerShell 7 on a Mac (2026-12-10). 1.0.5 and 1.0.3 are new with 1.6.0, built and tested offline, and have not run on Windows; `Deploy-OpenSSH-GPO.ps1` 1.0.1 has not run against a domain. What follows was run with earlier versions. `Install-PowerShell7.ps1` 1.0.2 ran on a Windows admin machine that needed no change (2026-12-10). Run elevated on a server, `Install-OpenSSHServer.ps1` has set up key-only sign-in, on a first install of OpenSSH Server too (1.0.2; 1.0.3 so far only on a server already set up, where it found nothing to change); on the server of that first install, whose Windows Firewall is on, the limit that `-AllowFrom` set was seen to keep a second address out (2026-12-12). `Deploy-OpenSSH-GPO.ps1` 1.0.0 has deployed it to one OU, where two servers that already had OpenSSH Server ran payload 1.0.0 at startup. The Windows PowerShell 7 script has not installed PowerShell 7 yet, and `Install-OpenSSHServer.ps1` has not yet run through `Invoke-Command`.

Every path, proven or not, is in the [Validation Record](docs/Validation-Record.md), with what was checked. Read it before you rely on a path it marks as unproven.

The tool was built with AI assistance (Claude Code). Every real run against a connector was started and checked by the author; what is proven is in the Validation Record.

## Requirements

- **Admin machine:** PowerShell 7 or later (`pwsh`); the tool refuses to start under Windows PowerShell 5.1. `Prerequisites` has installers for Windows and macOS. SSH modes need `ssh` and `scp` on the PATH; `-Mode Discover` needs `ssh` only, and `-ImportFleet` neither. WinRM mode needs Windows. Proven so far: SSH modes from a Mac, and WinRM from Windows for connectors without Kerberos Auth; SSH from Windows or Linux is built but not yet proven, and WinRM to connectors with Kerberos Auth has passed dry runs only, with Microsoft's `spn_prefix` value on the admin machine ([Troubleshooting](docs/Troubleshooting.md#0x80090322-on-a-kerberos-auth-connector)).
- **Connectors:** Windows Server with Windows PowerShell 5.1 (run so far on Windows Server 2022 and 2019), and either OpenSSH Server with key sign-in (`Prerequisites/Install-OpenSSHServer.ps1` sets it up) or PowerShell remoting.
- **Files:** the Omnissa Access Connector installer, each tenant's `es-config.json` (made in the Access console) and its password, and for Kerberos Auth a PFX. To take an older connector forward step by step, the installers of the in-between versions as well. The path data file `FleetDeploy/upgrade-paths.psd1` comes with the tool and stays beside its two scripts.
- **Accounts:** an administrator on each connector; for Kerberos Auth connectors a domain admin account, typed at run time.

## Quick start

1. Read [docs/Getting-Started.md](docs/Getting-Started.md) (also as [Word](docs/Getting-Started.docx) and [PDF](docs/Getting-Started.pdf)), and go through its [checklist before an upgrade](docs/Getting-Started.md#17-checklist-before-an-upgrade) (section 17).
2. Download the latest release ZIP from [Releases](https://github.com/SquidlyMan/Access-Connector-Automated-Upgrade/releases/latest) and unzip it on the machine or share you will run it from; on Windows, unblock the ZIP before you unzip it (Getting Started, section 6). The ZIP holds the scripts, the path data file `FleetDeploy/upgrade-paths.psd1` that the script you run reads (from 1.7.0), the folders they expect, and the documents as Markdown (this README, the Changelog, `NOTICE.md`, `SECURITY.md` and `docs`); the Getting Started PDF is a separate download on the same page. Or clone this repository.
3. Install PowerShell 7 on the admin machine, with winget on Windows or Homebrew on a Mac (Getting Started, quick start step 1). `Prerequisites` also has scripts for it, `Install-PowerShell7.cmd` on Windows and `install-powershell7-macos.sh` on a Mac. The Mac one has upgraded PowerShell 7 on a Mac. The Windows one has run as 1.0.2, from an elevated Command Prompt and by double-click, on a machine already on the newest PowerShell 7 that has an MSI, where it changed nothing; it has not yet installed PowerShell 7. Since 1.0.3 the launcher waits only in a window of its own (a double-click, or the elevated window it opens): up to 60 seconds after a success (a key closes it), and for a key after a failure or a restart code; never in a console, a script, a scheduled task or with arguments. Started without arguments and without administrator rights, it asks for elevation, and the window or script that started it waits until the elevated window closes and gets its exit code. 1.0.3 is built and tested offline, not yet run on Windows; 1.0.2 closed a double-clicked window at once after a success. The result is also in its log, in `%ProgramData%\PS7Deploy`.
4. Open SSH on each connector, with one SSH key made on the admin machine: run `Prerequisites\Install-OpenSSHServer.ps1` elevated on the connector, at its console or over SSH, with your public key and `-AllowFrom` the network your admin machines connect from. That is proven in the lab with 1.0.2, a first install of OpenSSH Server included; 1.0.3 has run only on a server already set up, where it found nothing to change, and neither 1.0.4 nor the 1.0.5 that ships with 1.6.0 has yet run on a server. The limit holds only where Windows Firewall is on: where it is off, no rule is in force, and from 1.0.5 on the script says `NOT in force` and warns instead of saying `In force`; it does not turn the firewall on. For every connector in an OU, `Prerequisites\Deploy-OpenSSH-GPO.ps1` does it through Group Policy (payload 1.0.0 proven at startup on servers that already had OpenSSH Server; payload 1.0.3 ran at startup from its GPO on one server already set up, where it found nothing to change (2026-12-09; which GPO ran it is known by elimination: Validation Record); payloads 1.0.4 and 1.0.5 not yet seen at startup). Running the script on several connectors through `Invoke-Command` from a Windows admin machine is built but not yet run (Getting Started, section 4). Or use WinRM (section 5).
5. Add your installer to `Installers`, your `es-config.json` files to `Configs`, and (for Kerberos Auth) your PFX to `ChildCerts`. Leave `FleetDeploy/upgrade-paths.psd1` beside the scripts: from 1.7.0 the tool reads the supported upgrade paths from it, and a dry run's ROUTE section shows whether each connector can reach your installer in one run.
6. Copy `FleetDeploy/fleet.example.psd1` to `FleetDeploy/fleet.psd1` and list your tenants and connectors; make its `JavaPatchDir` line match your connector version (Getting Started, quick start step 5). Or fill in a copy of `FleetDeploy/fleet.example.xlsx`, saved under a name of your own such as `fleet.xlsx`, and let the tool write the fleet file from it; for connectors already installed, `-Mode Discover` drafts that spreadsheet for you (Getting Started, section 7).
7. From the `FleetDeploy` folder:

```powershell
# If you used a spreadsheet: check it, then write fleet.psd1 from it
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx -DryRun
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx

# Look at every connector: installs nothing and changes no connector setting
# (it makes and locks its own staging folder on each and copies its helper there)
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify -SshKey ~/.ssh/connector_ed25519

# Rehearse one tenant; nothing is installed
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun -SshKey ~/.ssh/connector_ed25519

# Once Verify shows no red line and each connector has a snapshot or backup:
# upgrade (or clean install) one connector of that tenant first, then the rest
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -Connector connector1.example.local -SshKey ~/.ssh/connector_ed25519
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -Connector connector2.example.local -SshKey ~/.ssh/connector_ed25519
```

From Windows over PowerShell remoting instead of SSH, for a tenant without Kerberos Auth (`TENANT2` in the example fleet file):

```powershell
pwsh -ExecutionPolicy Bypass -File .\Invoke-AccessConnectorUpgrade.ps1 -Mode WinRM -Tenant TENANT2 -DryRun
```

## Modes

| Mode | What it does | Transport |
|---|---|---|
| `SSH` (default) | Upgrade or clean install | SSH |
| `WinRM` | Upgrade or clean install | PowerShell remoting, from Windows |
| `Stage` | Copy everything and write `Run-Upgrade.cmd` on each connector for you to run or schedule there | SSH |
| `Verify` | Report version, services, keytab and certificate, and (1.7.0) what an upgrade to the group's installer takes; installs nothing and changes no connector setting (it makes and locks its own staging folder and copies its helper there) | SSH |
| `Discover` | Read each connector's settings into a draft spreadsheet for `-ImportFleet`; copy and change nothing | SSH |
| `RepairKeytab` | Rebuild an empty Kerberos keytab | SSH |
| `RepairCertificate` | Put the PFX certificate on the Kerberos Auth service | SSH |

## Repository layout

The repository is laid out as the staging folder the tool expects, so a clone is ready to use once you add your own files.

| Path | Contents |
|---|---|
| `FleetDeploy/Invoke-AccessConnectorUpgrade.ps1` | The script you run (PowerShell 7) |
| `FleetDeploy/Invoke-ConnectorUpgradeLocal.ps1` | Helper that runs on each connector (Windows PowerShell 5.1) |
| `FleetDeploy/upgrade-paths.psd1` | The supported upgrade paths, the versions the hotfix is for and the on-premises limit, as data (1.7.0): the only place the tool keeps connector versions. Keep it beside the two scripts and copy it with them: without it they check no upgrade path, and `-ForceUninstallAndReinstall` and `StepInstallers` stop the run |
| `FleetDeploy/fleet.example.psd1` | Example fleet file |
| `FleetDeploy/fleet.example.xlsx`, `FleetDeploy/fleet.example.csv` | Spreadsheet templates for `-ImportFleet`, with the same example rows |
| `Silent Install/Install-AccessConnector.ps1` | Wrapper around the vendor installer: pre-flight checks, silent install, a log of each run, an audit log and an error log; it carries the tool's version |
| `Prerequisites/Install-PowerShell7.ps1`, `Install-PowerShell7.cmd` | Installs or updates PowerShell 7 on a Windows admin machine (Windows PowerShell 5.1; the `.cmd` is its launcher) |
| `Prerequisites/install-powershell7-macos.sh` | Installs or updates PowerShell 7 on a macOS admin machine |
| `Prerequisites/Install-OpenSSHServer.ps1` | Sets up OpenSSH Server with key-only sign-in on one connector (Windows PowerShell 5.1), on the server or through `Invoke-Command` (not yet run that way) |
| `Prerequisites/Deploy-OpenSSH-GPO.ps1` | Runs `Install-OpenSSHServer.ps1` on every computer of one OU, as a Group Policy computer startup script |
| `Installers/`, `Configs/`, `ChildCerts/`, `TrustedCerts/` | Where your installer, tenant files and certificates go (not stored in the repository) |
| `docs/` | Documentation |
| `NOTICE.md`, `SECURITY.md`, `LICENSE` | Trademarks, affiliation and support; how to report a vulnerability; the licence |
| `.github/` | The offline checks GitHub runs, and the issue forms |
| `tools/` | Offline checks and test suites of the scripts, and the builders of the Word guide and the spreadsheet templates |
| `legacy/` | The earlier WinRM-only fleet updater, for reference |

## Documentation

| Document | Contents |
|---|---|
| [Getting Started](docs/Getting-Started.md) ([Word](docs/Getting-Started.docx), [PDF](docs/Getting-Started.pdf)) | From nothing to a first upgrade: a quick start (what to have ready, then nine steps), SSH or WinRM, SSH on Windows Server (one script per connector, or by hand), fleet file (by hand, from a spreadsheet, or discovered from installed connectors), first run, clean installs, choosing services; then 35 worked use cases for different networks, domains and kinds of deployment, what the tool does not do, and a checklist to go through before an upgrade (section 17) |
| [Implementation Guide](docs/Implementation-Guide.md) | Planning a roll-out, several domains or shares, change windows, scheduling, operations |
| [Command Reference](docs/Command-Reference.md) | Every mode, parameter, status and output |
| [Fleet File Reference](docs/Fleet-File-Reference.md) | Every fleet file setting; building the file from a spreadsheet; discovering existing connectors |
| [How It Works](docs/How-It-Works.md) | The three scripts and the path data file, what happens on a connector, the version gate and the routes for older connectors, the health checks |
| [Security](docs/Security.md) | How passwords, keys and files are handled |
| [Troubleshooting](docs/Troubleshooting.md) | Problems and fixes |
| [Engineering Notes](docs/Engineering-Notes.md) | What was learned about the vendor installer, and what not to do |
| [Validation Record](docs/Validation-Record.md) | What has been proven in testing and what has not |
| [AI Guide](docs/AI-Guide.md) | A digest of all the documents for an AI assistant: rules it must follow, task to command, every mode, parameter and fleet key, results and logs, Kerberos Auth, older connectors, a troubleshooting index, and what is proven |
| [Changelog](CHANGELOG.md) | Version history |
| [Roadmap](ROADMAP.md) | Known gaps and planned work |
| [Notice](NOTICE.md) | Trademarks, affiliation, and where to get support |
| [Security policy](SECURITY.md) | Supported version, and how to report a vulnerability privately |

## Questions and problems

- **A question, or a problem with the tool, its scripts or its documents:** open an issue on GitHub with the [bug report or question form](https://github.com/SquidlyMan/Access-Connector-Automated-Upgrade/issues/new/choose). Look in [Troubleshooting](docs/Troubleshooting.md) first, and in the [Validation Record](docs/Validation-Record.md) to see whether the path you used is proven yet.
- **Never post a secret in an issue.** Issues are public. Never paste an `es-config.json` or any of its contents, a PFX file, a password, or an `Adding AW... property` line of a vendor installer log (`AccessConnector_MSI_*.log`), which can hold encoded passwords. Replace host, tenant, domain and account names with `connector1.example.local`, `TENANT1` and `EXAMPLE\svc-access`.
- **A security vulnerability in the tool:** report it privately, as [SECURITY.md](SECURITY.md) says, never in an issue.
- **A connector that is broken**, after a run of this tool or not: the connector is Omnissa's to support. Contact Omnissa support as for any connector, with the version of the installer you ran and the logs, from `FleetDeploy/FleetLogs` (SSH modes) or from `C:\ProgramData\AccessConnectorUpdate\Logs` on the connector. The tool runs Omnissa's own installer in its silent mode and removes the passwords from the installer's log after each install; do not send a copy it has not cleaned. Do not ask Omnissa support about the tool itself ([NOTICE](NOTICE.md)).

## Licence

MIT. See [LICENSE](LICENSE). The licence and the disclaimer both say the same thing: no warranty, and no liability for the author or for Omnissa. Trademarks, affiliation and support: [NOTICE](NOTICE.md).

## Getting help with a script

```powershell
pwsh ./FleetDeploy/Invoke-AccessConnectorUpgrade.ps1 -Help
```

The helper, the install wrapper and each script in `Prerequisites` have `-Help` as well (`--help` for the macOS one).

## Checking the scripts

GitHub runs these checks on every push and pull request, on Linux and macOS (`.github/workflows/checks.yml`); the result is the badge at the top. To run them yourself:

```bash
sh tools/check_scripts.sh          # all but the slow suite
sh tools/check_scripts.sh --slow   # also the Group Policy deployer's simulation; about ten minutes in all
```

Needs `pwsh`, `python3` and `bash`. It:

- parses the three scripts and the three PowerShell scripts in `Prerequisites`, and fails on non-ASCII bytes in any of them, and on PowerShell 7-only constructs (the ternary operator, `&&`, `||`, `??`, `??=`, `?.`, `?[]`) in all of them but the orchestrator. It finds the constructs by the syntax tree, so one inside a `"...$(...)..."` string is found too. In a `Prerequisites` script it also checks the code a single-quoted here-string carries, which runs under Windows PowerShell 5.1 later (the startup wrapper of `Deploy-OpenSSH-GPO.ps1`, the login-alert task of `Install-OpenSSHServer.ps1`);
- checks that `Install-PowerShell7.cmd` is ASCII with CRLF line ends throughout, and that `install-powershell7-macos.sh` is ASCII and passes `bash -n` under `/bin/bash` (and `shellcheck` at warning level, when it is installed);
- checks the help width of the two `FleetDeploy` scripts, the install wrapper and the four `Prerequisites` scripts (at most 78 columns), that the two `FleetDeploy` scripts and the wrapper carry the same version, and that `fleet.example.psd1` parses;
- runs the offline test suites and prints any case that did not pass: `tools/test_fleet_import.ps1` (60 cases), `tools/test_fleet_discover.ps1` (53; the script counts 54, with its load check) and `tools/test_fleet_e2e.ps1` (284; it runs the tool with and without the path data file) for the tool; `tools/test_prereq_openssh.ps1` (256), `tools/test_prereq_gpo_keys.ps1` (27), `tools/test_prereq_powershell7.sh` (196), on macOS only `tools/test_prereq_macos.sh` (114), and with `--slow` only `tools/test_prereq_gpo_sim.ps1` (144 checks: an end-to-end simulation of `Deploy-OpenSSH-GPO.ps1` against fake GroupPolicy and ActiveDirectory modules) for the `Prerequisites` scripts. Without `--slow` it prints `tests: skipped (slow; use --slow)` for that suite; GitHub runs it with `--slow`. On Windows only the end-to-end suite's unit cases run, and the discovery suite's transport cases are skipped, because their stand-ins for ssh and scp are shell scripts; the end-to-end suite's staging folder cases make junctions on Windows (no elevation needed) and symbolic links elsewhere, and have run on macOS and, in the checks on GitHub, on Linux; the `Prerequisites` suites have been run on macOS and, in the checks on GitHub, on Linux, not yet on Windows;
- checks that the committed templates `fleet.example.csv` and `fleet.example.xlsx` are exactly what a fresh `python3 tools/build_fleet_template.py` makes, and dry-runs `-ImportFleet` on each.

It ends with `ALL CHECKS PASSED` or `CHECKS FAILED`, after about ten minutes with `--slow` on the author's Mac (measured on 2026-12-13, with the 1.7.0 suites). It never contacts a connector, domain controller or share, and it never runs a `Prerequisites` script for real: the suites work in temporary folders with stand-ins for ssh and scp, Windows, Group Policy, the network, sudo and the installers, and remove those folders when they finish, as `check_scripts.sh` removes its own. The Validation Record says what each suite covers.

## Rebuilding the spreadsheet templates

```bash
python3 tools/build_fleet_template.py        # standard library only
```

Writes `FleetDeploy/fleet.example.csv` and `FleetDeploy/fleet.example.xlsx` from one definition of the example rows. The output is the same, byte for byte, each time; `tools/check_scripts.sh` fails when the committed templates are not what the script makes now.

## Rebuilding the Word and PDF guide

`docs/Getting-Started.md` is the source. After editing it:

```bash
python3 tools/build_getting_started.py        # needs: pip install python-docx
soffice --headless --convert-to pdf --outdir docs docs/Getting-Started.docx
```
