# Getting Started

Access Connector Automated Upgrade installs, upgrades and repairs Omnissa Access Connectors from one command. It is not tied to one connector version: the version installed is whichever installer file you name in the fleet file. So far it has been run with connector versions 24.12.0.0, 26.05.0.0 and 26.10.0.0, on one connector also 24.07.0.0 and 24.12.1.0, in reads and dry runs 21.08.0.1, and with 1.7.0 on one connector 22.09.1.25, taken step by step to 26.10, and on two 21.08.0.1, uninstalled and installed fresh at 26.05 and 26.10 (`docs/Validation-Record.md`). Since 1.7.0 it also knows connectors of the earlier generation, named `Workspace ONE Access Connector`, and checks each upgrade against the supported upgrade paths, which it keeps as data in a file of their own, `FleetDeploy/upgrade-paths.psd1` (section 7.3). Release 1.7.0 is built and tested offline; on lab connectors it has read and made dry runs (2026-12-14 to 2026-12-16), taken one connector without Kerberos Auth step by step from 22.09.1.25 to 26.10 in three real runs (2026-12-15), and uninstalled two connectors without Kerberos Auth on 21.08.0.1 and installed them fresh, at 26.05 and 26.10 (2026-12-15 and 2026-12-16). On 2026-12-17 and 2026-12-18, as committed locally on 2026-12-16 (commit `c62a4b0`), it ran again over SSH on two connectors without Kerberos Auth: a rerun on a connector already on its target, which installed nothing and restarted no service, dry runs of both force switches, and its first real `-ForceReinstall`, at 26.10.0.0. No clean install on a server without a connector has run with it.

This guide takes you from nothing to a first upgrade. It starts with a quick start: what to have ready and the steps in order, each with the section that explains it in full. Sections 1 to 13 then cover the two ways the tool can reach a connector (SSH and WinRM), how to stand up SSH on a Windows server, the fleet file and the upgrade-path data file, the first run and what it shows before you confirm it, older connectors, clean installs on new servers, and how to choose which connector services are installed. Section 14 gives worked examples for different networks, directory layouts and kinds of deployment, older connectors among them, and section 15 lists what the tool does not do, with what to do instead. Section 17 is a checklist of everything to get ready before an upgrade, to print and tick.

<!-- disclaimer -->
> [!CAUTION]
> **LEGAL DISCLAIMER - UNSUPPORTED, USE AT YOUR OWN RISK**
>
> This script is an UNSUPPORTED utility. It is NOT an Omnissa product or offering, and it is not covered by any Omnissa support, maintenance, or service-level agreement.
>
> It is provided "AS IS" and "AS AVAILABLE", WITHOUT WARRANTY OF ANY KIND, express or implied, including but not limited to the implied warranties of merchantability, fitness for a particular purpose, title, and non-infringement.
>
> YOU USE IT ENTIRELY AT YOUR OWN RISK. You are solely responsible for validating its behaviour, for safeguarding the credentials you supply to it, and for any effect it has on your environment or data.
>
> TO THE MAXIMUM EXTENT PERMITTED BY LAW, NEITHER OMNISSA NOR THE AUTHOR SHALL BE LIABLE FOR ANY CLAIM, LOSS, OR DAMAGES WHATSOEVER - direct, indirect, incidental, special, exemplary, or consequential (including loss of data, revenue, or profits) - arising from or in connection with the use of, or inability to use, this script.
>
> Use of the Omnissa products is governed by your agreement with Omnissa; customers assume all responsibility for automated changes to them.
<!-- /disclaimer -->

Test the tool in a lab before you use it on production connectors. Each script also shows this disclaimer with `-Help`.

## Quick start

This is the whole job in nine steps. Each step says how you can tell it worked, and which section explains it in full. You can follow the steps in order without reading the rest of the guide first; go to the named section whenever a step needs more detail or does not work. The words this guide uses are explained at the end of the quick start.

### What to have ready

| You need | Where it comes from | When |
|---|---|---|
| A computer to run the tool from, called the **admin machine** | Your own Mac, Linux or Windows computer, or a management server. It needs PowerShell 7 (step 1). | Always |
| A list of your connector servers, and the tenant each one belongs to | Your own records, or the Access console | Always |
| The connector installer `.exe` for the version you want | Omnissa's download site | Always |
| Omnissa's release notes for that version | Omnissa's documentation site | Always: they list the versions it can be upgraded from, whether it needs a new configuration file, and the Windows Server and .NET Framework versions it needs. The tool checks the upgrade path against its own copy of the paths, `upgrade-paths.psd1`, which is only as current as its last edit (section 7.3). It checks none of the rest. |
| The installers of the versions in between | Omnissa's download site | Only for a connector whose installed version has no supported direct upgrade to the new one, if you take it there one version at a time (section 8.5) |
| Each tenant's configuration file (`es-config.json`) and its password | The Access console, under Integrations > Connectors (below the table) | Always |
| A snapshot or backup of each connector's virtual machine | Your virtualisation or backup team | Before every real run: the tool does not take one |
| An account that is an administrator on each connector server | Your server team | Always |
| The Kerberos certificate file (a `.pfx`) and its password | Your certificate authority | Connectors that run Kerberos Auth |
| The service account name and its password | Active Directory | Connectors that run Kerberos Auth or Virtual App |
| A domain admin account and its password | Active Directory | Connectors that run Kerberos Auth. Over WinRM, every tenant also needs a domain account that is an administrator on its connectors (the sign-in to them); for Kerberos Auth it must be a domain admin |

Section 17 is the full checklist of everything to get before an upgrade: print it and tick each item.

**The configuration file.** Make it in the Access console, as Omnissa's 24.12 upgrade guide describes: under Integrations > Connectors, click New; the Download Configuration File page sets the file's password and downloads it. Omnissa's release notes for 26.05 and for 26.10 say that an upgrade to that version needs a newly made file, used for the upgrade and from then on; earlier guidance says that an upgraded connector can usually keep the file it was installed with. So read the release notes of the version you install. If you no longer have a tenant's file, or its password, make a new one. For a silent install, as the tool's are, Omnissa's documentation asks for a password of at least 14 characters with a number, an uppercase letter and a special character. The tool's install script accepts only letters, digits and these special characters, and no other: `@ ! , # $ { } ( ) _ + . < > ? *`. A password with any other character (`-`, `%`, `&`, `=` or a double quote, for example) stops it before the installer runs. The lab's upgrades to 26.10.0.0 used the files the connectors had been installed with. That is a record of what was run, not advice: if the release notes of your version ask for a new file, make one.

You never type a password into a file. The tool asks for each one, with the typing hidden, while it runs.

### The steps

1. **Install PowerShell 7 on the admin machine.** Use Homebrew on a Mac (the first command) or winget on Windows (the second):

```
brew install --cask powershell
winget install --id Microsoft.PowerShell --source winget
```

On Linux, follow Microsoft's instructions for your distribution. Or use the scripts in the tool's `Prerequisites` folder: put the tool in its folder first (step 2), then run the script from there. The Mac one, 2.1.2 (the version that ships), has upgraded PowerShell 7 on a Mac. The Windows one has run as 1.0.2, from an elevated Command Prompt and by double-click, on a Windows admin machine already on the newest PowerShell 7 that has an MSI (on 2026-12-10 the newest release, 7.7.1, had none, so it took the newest that had one; 7.7 still has no MSI for Windows, read on 2026-12-12, and if Microsoft publishes one the script is built to take it by itself), and changed nothing: it has not yet installed PowerShell 7 anywhere, and 1.0.3, which ships with 1.6.0, has not yet run on Windows. On Windows, double-click `Prerequisites\Install-PowerShell7.cmd`. It asks for administrator rights and is built to install or update PowerShell 7. The window that does the work (a new, elevated one, when it had to ask) stays open for up to 60 seconds after a success (a key closes it sooner) and waits for a key after a failure, or when Windows must restart to finish, so that you can read the result; the run log in `%ProgramData%\PS7Deploy` holds it too. (1.0.2 closed a double-clicked window at once after a success, as seen in the lab.) The launcher waits only in such a window of its own. Started from a console or a script it never waits itself; but one that starts it without arguments and without administrator rights is held until the elevated window closes, and then gets that window's exit code. On a Mac, run the second command in Terminal; it asks for your password for the install step only:

```
Prerequisites\Install-PowerShell7.cmd
bash Prerequisites/install-powershell7-macos.sh
```

Each one installs Microsoft's own package after checking it against the SHA-256 published with the release (on Windows, when that list cannot be read, against the digest GitHub records for the file) and checking that Microsoft signed it, and changes nothing when PowerShell 7 is already current. Run the Windows one at the console or by Remote Desktop: it refuses to run over SSH (section 13). **It worked when** `pwsh --version` shows 7 or later. The connector servers need nothing extra: they already have the Windows PowerShell 5.1 that the tool uses there. (Section 2)

2. **Put the tool in a folder.** Download the latest release (recommended) from the Releases page, https://github.com/SquidlyMan/Access-Connector-Automated-Upgrade/releases, and unzip its ZIP file, `Access-Connector-Automated-Upgrade-<version>.zip`, into a folder on the admin machine or on a file share it can reach. Or clone the repository, https://github.com/SquidlyMan/Access-Connector-Automated-Upgrade, into such a folder. This folder is the **staging folder**. On Windows, unblock a downloaded ZIP before you unzip it (section 6), or PowerShell refuses to run the scripts. **It worked when** the folder holds `FleetDeploy` (with the two scripts and `upgrade-paths.psd1`), `Silent Install`, `Prerequisites`, `Installers`, `Configs`, `ChildCerts` and `TrustedCerts`. (Section 6)

3. **Add your files to it.** The installer goes in `Installers` (with the installers of any versions in between, section 8.5), each tenant's `es-config.json` in `Configs`, the Kerberos `.pfx` in `ChildCerts`, and any CA certificates the connectors must trust in `TrustedCerts`. If your connector version needs Omnissa's Java4Shell patch, unzip it into `Installers\Java4shellPatch` (section 6, step 5). **It worked when** every file is in its folder. (Section 6)

4. **Open a way in to each connector.** Choose one route (section 3 compares them). Proven so far: SSH from a Mac admin machine, and WinRM from a Windows admin machine to connectors without Kerberos Auth. **For connectors with Kerberos Auth, SSH works;** WinRM works for dry runs with Microsoft's `spn_prefix` value set on the admin machine, and a real upgrade over WinRM to such a connector is not yet proven (section 5.2). Not yet proven: SSH from a Windows or Linux admin machine (`docs/Validation-Record.md`).
- **SSH** (recommended): every part of the tool works over it. It is built for a Mac, Linux or Windows admin machine. Make one SSH key on the admin machine (section 4.3), then turn on OpenSSH Server on each connector and let that key in. `Prerequisites\Install-OpenSSHServer.ps1` does the connector's part in one step: run it elevated on each connector with your public key, or on several connectors at once from a Windows admin machine (built, not yet run that way; section 4, "The quick way"). For every connector in one organizational unit (OU), `Deploy-OpenSSH-GPO.ps1` does it through Group Policy (Implementation Guide, section 4). **It worked when** `ssh administrator@connector1.example.local hostname` prints the server's name without asking for a password (section 4.6).
- **WinRM**: from a Windows admin machine only, when SSH is not allowed. Upgrades and clean installs are built for it (WinRM upgrades are proven with tool versions before 1.4.0; a clean install over WinRM not yet); the report, discovery and repair modes do not work over it (section 5). Connectors with Kerberos Auth could not be reached this way in testing until Microsoft's `spn_prefix` value was set on the admin machine; with it, dry runs passed (section 5.2). **It worked when** `Test-WSMan connector1.example.local` answers.

5. **Tell the tool about your connectors: the fleet file.** Open a terminal, go to the `FleetDeploy` folder and type `pwsh` (on Windows, `pwsh -ExecutionPolicy Bypass` if your policy blocks scripts run from a share; for a downloaded ZIP, see section 6). Type this step's commands, and those of the later steps, at its prompt. Then, depending on your starting point:
- **Connectors already installed, SSH open:** let the tool read them into a spreadsheet. It changes nothing on them. Then open the spreadsheet it writes and fill in anything its `Notes` column says is missing (section 7.2):

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Discover `
    -Connector connector1.example.local,connector2.example.local
```

- **New servers, or no SSH:** copy `fleet.example.xlsx` to `fleet.xlsx` and fill in one row per connector (section 7.1).
- **If you prefer a text file:** copy `fleet.example.psd1` to `fleet.psd1` and edit it (section 7).

Then let the tool check the spreadsheet and write the fleet file from it. The first command only checks; the second one writes. If Discover wrote your spreadsheet, use the two commands it showed, with the name of the file you saved (section 7.2, step 4).

```
./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx
```

**It worked when** the first command lists every group and connector with no problems, and the second one says it wrote the fleet file. (Sections 7, 7.1, 7.2)

Then make the fleet file's `JavaPatchDir` line match step 3: on (no `#` in front of it) when your version needs the Java4Shell patch, commented out (a `#` in front) when it does not. A fleet file written by the import has the line commented out; `fleet.example.psd1` has it on. A run stops before it contacts anything when the line is on and the patch is not in its folder. With `upgrade-paths.psd1` beside the scripts, the patch is applied only on the versions that file lists for it (section 8.6).

6. **Look before you change anything** (SSH only; over WinRM, skip this step). This shows each connector's version and services:

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify
```

**It worked when** every connector you listed has a line and no line is red. Fix a red line before you go on: the tool checks a connector after its own upgrade, but it does not check a tenant's other connectors before it takes one down. Verify installs nothing and changes no connector setting. It does write a little on each connector: it creates `C:\ProgramData\AccessConnectorUpdate` if it is missing, locks it to Administrators and SYSTEM, copies the tool's helper script into it, and adds a line to the tool's log there. (Section 8.1)

7. **Rehearse on one tenant.** A dry run copies the files and runs every check it can, but installs nothing. Over SSH it first checks that it can sign in to each connector, before it asks for any password. Over WinRM, add `-Mode WinRM` to this command and the next one.

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun
```

**It worked when** every connector shows `DryRunPassed`. The checks: the PFX opens with its password, the domain admin account can start the work on the connector, the configuration file is valid and, for Kerberos Auth connectors, the service account password works. Some passwords can be checked only for the right form: the configuration file's always, and the service account's on connectors without Kerberos Auth. Whether they are correct shows in the real run. Over SSH the dry run first reads what is installed on each connector and shows it under `ROUTE`: the version there, the path to the installer and what a real run does. A connector marked `A real run STOPS at this connector` has no supported direct upgrade to the installer, or is refused for another reason given there; section 8.5 gives the two ways on for an older connector. (Sections 8.2 and 8.4)

8. **Do the real run on that tenant, one connector first.** Take a snapshot or backup of each connector's virtual machine before you start: the tool does not. Then upgrade one connector on its own. A wrong configuration file password shows only on the first connector of a real run (step 7), so doing that one alone keeps the rest of the tenant online. While it is down, sign in through Access to check that the tenant works on its other connectors. When it is back and healthy, do the rest of the tenant (14.16):

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 `
    -Connector connector1.example.local
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 `
    -Connector connector2.example.local
```

The tool shows its plan, checks the sign-in to each connector and shows `ROUTE` (over SSH, as in step 7), then lists under `RECOMMENDED` the Access console steps of the upgrade procedure, which it does not do itself (section 8.6). It asks you to type `YES`, then asks for the passwords. It does the connectors one at a time, about ten minutes each, so a tenant with two or more healthy connectors stays online. If a connector is not healthy afterwards, the tool stops before the next one. **It worked when** the summary shows `Success` for every connector. (Sections 8.3 and 12)

9. **Check, then do the rest.** Run step 6 again to see the new versions. On a Kerberos Auth connector, check that the certificate shows `ok`: putting your PFX certificate back at the end of an upgrade has run in one real upgrade so far (tool 1.5.5, 2026-12-09), so if it shows `SELF-SIGNED by the installer`, run `-Mode RepairCertificate` (section 9). The summary and the logs are in `FleetDeploy/FleetLogs`. Then repeat steps 7 and 8 for each other tenant, or leave out `-Tenant` to do every tenant in the fleet file, top to bottom. (Section 12)

If a step stops with a message you do not understand, see section 13. Section 14 has worked examples for other set-ups: connectors in another network, several domains, a night-time change window, new servers, and more.

### Words used in this guide

| Word | Meaning |
|---|---|
| Admin machine | The computer you run the tool on. It reaches the connectors over the network. |
| Connector | A Windows server that runs the Omnissa Access Connector. |
| Tenant | Your Omnissa Access service, in the cloud or on your own servers. Each connector belongs to one tenant. |
| Connector group | One entry in the fleet file: a set of connectors with the same settings. Usually all the connectors of one tenant (section 11). |
| Staging folder | The folder that holds the tool and the files it installs (section 6). |
| Fleet file | `fleet.psd1` in `FleetDeploy`: the list of your connector groups, their connectors, and which files and settings each group uses (section 7). |
| Configuration file | The tenant's `es-config.json`, from the Access console. It tells the connector which tenant it belongs to. |
| Service account | The Active Directory account that the Kerberos Auth and Virtual App services use. |
| PFX | A certificate file with its private key. The Kerberos Auth service uses it for its secure (HTTPS) connections. |
| Keytab | The Kerberos key store that the Kerberos Auth service needs. It is rebuilt during a Kerberos Auth upgrade (section 9). |
| Dry run | A rehearsal: everything is copied and checked, and nothing is installed (`-DryRun`). |
| Generation | Which product a connector is: `Access Connector`, or the earlier `Workspace ONE Access Connector`, with other service names and another install folder. Since 1.7.0 the tool knows both (section 7.3). |
| Upgrade path | The installed versions from which an installer can upgrade a connector in place, as Omnissa publishes them. The tool keeps them in `upgrade-paths.psd1` (section 7.3). |
| ROUTE | What a run shows before `YES`, over SSH: for each connector, what is installed and what the run will do there (section 8.4). Over WinRM it shows each group's plan, and each connector's route when its session opens; with `-ForceUninstallAndReinstall`, each connector's before `YES` (section 8.3). |

## 1. What the tool does

You run one script, `Invoke-AccessConnectorUpgrade.ps1`, on an admin machine. It reads a fleet file that lists your tenants and their connectors. For each connector it:

1. Copies the installer, the tenant configuration file, the trust certificates and (for Kerberos connectors) the PFX to a locked folder on the connector.
2. Runs a helper script there, which runs the vendor installer silently, with pre-flight checks first.
3. Checks the result: the installed version, every expected service running, a usable Kerberos keytab, and the right certificate on the Kerberos Auth service.
4. Stops if the connector is not healthy, so the next connector in that tenant is left untouched and stays online.

Connectors inside a tenant are done one at a time. A tenant with two or more connectors keeps one online throughout.

With `upgrade-paths.psd1` beside the scripts (section 7.3), an SSH run reads what is installed on each connector before it asks you to confirm, changing nothing there, and shows what it will do on each, under `ROUTE` (section 8.4). A connector whose version has no supported direct upgrade to its group's installer is refused, with nothing touched, and `ROUTE` names the two ways on (section 8.5).

| What you want | How |
|---|---|
| Upgrade existing connectors | Point the fleet file at the new installer and run the tool |
| Upgrade an older connector that has no supported direct upgrade, one version at a time | Name the installers of the versions in between under `StepInstallers` in the fleet file; each run takes one step (section 8.5, 14.34) |
| Uninstall an older connector and install the new version fresh | Add `-ForceUninstallAndReinstall`, one connector of a tenant per run (section 8.5, 14.35) |
| Clean install on a new server | Same command; a server with no connector gets a fresh install |
| Same-version clean reinstall | Add `-ForceReinstall` (uninstalls, then installs fresh) |
| Choose the services | `Services` in the fleet file, per connector or group of connectors |
| See the state, change no connector setting | `-Mode Verify` |
| Write the fleet file from a spreadsheet | `-ImportFleet <file>` (section 7.1) |
| Read installed connectors into a spreadsheet | `-Mode Discover` (section 7.2) |
| Rehearse without installing | `-DryRun` (over SSH its `ROUTE` shows what a real run does on each connector: 14.33) |
| Fix an empty Kerberos keytab | `-Mode RepairKeytab` |
| Fix the Kerberos certificate | `-Mode RepairCertificate` |

## 2. What you need

| Item | Detail |
|---|---|
| Admin machine | macOS, Linux or Windows with PowerShell 7 or later (`pwsh`). The tool will not start under Windows PowerShell 5.1. WinRM mode needs a Windows admin machine. The connector servers themselves need only the Windows PowerShell 5.1 that Windows Server includes, over WinRM or SSH. If you use a connector server as the admin machine, install PowerShell 7 on it as well. The `Prerequisites` folder has scripts that install or update PowerShell 7 on Windows and on macOS (quick start, step 1). |
| Reach to the connectors | SSH with key sign-in (port 22), or PowerShell remoting (WinRM, port 5985; the tool does not use WinRM over HTTPS). With WinRM, SSH is not needed for upgrades and clean installs. `-Mode Verify`, `-Mode Discover`, `-Mode Stage` and the two repair modes always use SSH. `Prerequisites\Install-OpenSSHServer.ps1` sets up SSH on a connector in one step (section 4). |
| Connector installer | The Omnissa Access Connector installer `.exe` for the version you want, and, for an older connector you take there one version at a time, the installers of the versions in between (section 8.5) |
| Upgrade-path data file | `FleetDeploy/upgrade-paths.psd1`, part of the tool: keep it beside the two scripts (section 7.3) |
| Tenant configuration file | The `es-config.json` from the Access console (Integrations > Connectors), and its password. Read the release notes of the version you install: some versions need a newly made file (26.05's and 26.10's say so). Where to make one: quick start, "What to have ready". |
| Service account | Needed when a connector runs Kerberos Auth or Virtual App: the account name and its password |
| Kerberos PFX | Needed for Kerberos Auth: a PFX whose certificate names every connector it is used on, and its password |
| Domain admin account | Needed for Kerberos Auth connectors: the upgrade runs under it so the keytab can be rebuilt |
| CA certificates | Optional: `.pem`, `.cer` or `.crt` files the connector should trust |

The connectors themselves need only what the Omnissa installer needs, plus Windows PowerShell 5.1, which Windows Server already has.

## 3. Choose how the tool reaches your connectors

| | SSH mode (default) | WinRM mode | Stage mode |
|---|---|---|---|
| Admin machine | macOS, Linux or Windows | Windows only | macOS, Linux or Windows |
| Sign-in | SSH key | Domain credential, asked per tenant | SSH key to copy; you run it on the connector |
| Upgrade and clean install | Yes | Yes | Yes, by hand or scheduled on the connector |
| Verify, Discover, RepairKeytab, RepairCertificate | Yes | No, these use SSH | No |
| Connectors with Kerberos Auth | Yes | Dry runs proven, with Microsoft's `spn_prefix` value on the admin machine; a real upgrade not yet (5.2) | Yes, run as a domain admin on the connector |
| What is installed read before `YES` (`ROUTE`, section 8.4) | Yes | Only with `-ForceUninstallAndReinstall`; otherwise each connector is read when its session opens | No |
| Logs copied back to one folder | Yes | No, they stay on the connector | No |
| Set-up work | Enable OpenSSH Server on each connector (one script, section 4) | Usually none on domain-joined servers | Same as SSH |

**Recommendation:** use SSH if you can. Every mode works over it, and it is the route with the most testing. Use WinRM when policy does not allow SSH on the servers; you can still upgrade and clean install, but you lose the report, discovery and repair modes. For connectors with Kerberos Auth, SSH works; WinRM works for dry runs with Microsoft's `spn_prefix` value set on the admin machine; a real upgrade over WinRM to such a connector is not yet proven (section 5.2). You can mix the two: WinRM for upgrades and SSH on a few servers for the repair modes.

## 4. Stand up SSH on a Windows server

Do this once on each connector: with one script (the quick way, below) or by hand (4.1 to 4.7). Either way, the key is made on the admin machine (4.3) and the sign-in is tested from there (4.6).

### Why SSH, and why a key

SSH is the route built for any admin machine (macOS, Linux or Windows; proven so far from macOS, 14.1) and the only one that offers every mode: upgrades, clean installs, `-Mode Verify`, `-Mode Discover`, `-Mode Stage` and both repair modes. It also brings each connector's logs back to one folder. OpenSSH Server is part of Windows Server, so nothing from outside Microsoft is installed on the connectors.

The tool signs in to the connectors with an **SSH key**, never with a password. A key pair has two halves:

- The **private key** stays on your admin machine and never leaves it.
- The **public key** is copied to each connector. It is not secret: it can only check a sign-in, not make one.

When the tool connects, the connector checks that the admin machine holds the private key that matches. Nothing that could be replayed crosses the network, and no password is typed, stored or sent for the SSH sign-in. The passwords the installer needs (configuration file, PFX, service account) are a separate matter; the tool asks for those at hidden prompts each run.

### How it is made secure

| Measure | What it protects against | Where |
|---|---|---|
| Key sign-in only, password sign-in turned off | Password guessing against the connector | 4.4, 4.5 |
| The key file on the connector readable only by Administrators and SYSTEM | Someone adding their own key | 4.4 |
| A passphrase on the private key | A copied key file being used by someone else | 4.3 |
| Port 22 open only to your admin machines or management network | Connection attempts from anywhere else | 4.2 |
| The tool never falls back to a password (`BatchMode`) | A run stopping at a prompt, or a password typed into the wrong place | Built in |
| Each connector's host key is remembered on first contact and checked on every later one | Another machine answering in the connector's place | Built in; see the note in 4.6 |

### How it is made seamless

- **One key for every connector.** Generate it once (4.3) and authorise the same public key on each connector (4.4).
- **An SSH agent holds the unlocked key.** You type the passphrase once per session (macOS can keep it in the Keychain), and every connection after that, including the dozens a run makes, signs in without a prompt.
- **An SSH configuration entry names the key** (4.7), so you do not have to add `-SshKey` to every command.
- **Many servers at once.** The server steps are the same on every connector. `Install-OpenSSHServer.ps1` does them on several connectors in one command from a Windows admin machine (the quick way, below). For every connector in one OU, `Prerequisites\Deploy-OpenSSH-GPO.ps1` makes a Group Policy object that runs that script on each one at its next restart (Implementation Guide, section 4). Your configuration tool can push it too.

### The quick way: one script per connector

`Prerequisites\Install-OpenSSHServer.ps1` does 4.1, 4.2, 4.4 and 4.5 on the connector in one step. Make the key on the admin machine first (4.3). Copy the script to the connector, then run it there in an elevated Windows PowerShell window, with your public key between the quotes and the network your admin machines connect from. If Windows refuses to run it, unblock it first (section 6).

```
.\Install-OpenSSHServer.ps1 'ssh-ed25519 AAAA...your public key...' `
    -AllowFrom 10.0.0.0/24
```

Add `-WhatIf` to see what it would change, with nothing changed. (Version 1.0.0 printed a dozen `What if: ... Set Alias` lines first, from loading a module; they changed nothing, and 1.0.1 no longer prints them.) Run it on one connector first and test the sign-in from the admin machine (4.6) before you do the others.

From a Windows admin machine it can do several connectors in one command, with no Remote Desktop: PowerShell remoting takes the script, the key and the networks to each connector, and each one sends back a result line. Run it with an account that is an administrator on the connectors:

```
$key = Get-Content $HOME\.ssh\connector_ed25519.pub
$servers = 'connector1.example.local', 'connector2.example.local'
Invoke-Command -ComputerName $servers -ArgumentList $key, '10.0.0.0/24' `
    -FilePath .\Install-OpenSSHServer.ps1 |
    Format-Table PSComputerName, Result, PasswordSignIn, HostKey
```

What it does. It changes only what is not already right, so it is safe to run again:

- Installs OpenSSH Server if it is missing, from Windows Update or WSUS, or with `-Source` from Features on Demand media (14.6). Sets sshd to start with Windows and starts it once the key, firewall and `sshd_config` steps below are done, so that it first starts with `sshd_config` already set, not with the Windows default, which has password sign-in on (since 1.0.2; 4.1), unless there is no `sshd_config_default` beside `sshd.exe` to make `sshd_config` from: sshd then makes it at its start, with password sign-in on, and the step runs right after. If that first start fails on a server that had no `sshd_config` before, sshd is left stopped rather than started with the Windows default (since 1.0.3).
- Adds each public key to `C:\ProgramData\ssh\administrators_authorized_keys`, keeping the keys already there, and limits that file to Administrators and SYSTEM (4.4).
- With `-AllowFrom`, limits the OpenSSH firewall rules to those networks, and names any other rule that still lets port 22 in from any address (4.2). On a first install it limits the install's own rule, which lets port 22 in from any address, right after the install and before sshd first starts (since 1.0.1). Without `-AllowFrom` it adds, enables or changes no firewall rule, so after a first install port 22 stays open to any address; the run warns about this. Give `-AllowFrom` on a first install. The limit is a Windows Firewall rule, so it holds only where Windows Firewall is on: where it is off for a profile, no rule is in force on networks of that type. Since 1.0.5 the script reads this and says `In force` only where the firewall is on; where it is off, its Firewall row says `NOT in force`, with a warning when you gave `-AllowFrom`, and the run still ends SUCCESS, because the rule is set and takes effect once the firewall is on (4.2).
- Turns password sign-in off only when a key that sshd can read is in the file, the file is limited as above, and nothing in `sshd_config` stops administrators from signing in with that key (4.5). Otherwise it leaves password sign-in as it is and says why. It never turns password sign-in on in an `sshd_config` that had it off. A start or restart that fails puts back only an `sshd_config` that was there before the run, as it was (below). The one exception is a server without `sshd_config_default`: a restart that fails there puts back the file sshd made at its first start, with password sign-in on.
- Checks the new `sshd_config` with `sshd -t` before using it, keeps the old one, when there was one, as `sshd_config.bak-<date>`, and puts it back if sshd does not start with the new one or does not come back after the restart. `sshd -t` needs host keys, which sshd makes at its first start, so while there are none yet (on a first install, or where OpenSSH Server is installed but has never started), the test is skipped with a warning and the start is the only check.
- Puts right host key files whose permissions stop sshd from starting (section 13).
- Checks `C:\ProgramData\ssh` first, when it is already there, and stops, with nothing written into it (no default log either), when an account other than SYSTEM, Administrators or TrustedInstaller owns it or may change it, or when it is a link to another place (since 1.0.3). Why: sshd trusts the key file and `sshd_config` in that folder, so an account that can write there could add its own key or turn password sign-in back on, and the script will not put your key or its settings into a folder it cannot trust. Such a folder can be left by an older OpenSSH install, made by hand, made by a standard user before OpenSSH Server first started, or restored from a copy. The script does not repair it, because files in it may already have been changed: `-Help` (NOTES, Folder) has the repair, step by step, and section 13 and the Troubleshooting guide have the message. When the folder is not there after the install, the script makes it then, as sshd does, so that no other account can make it first, and it checks the folder again before each write into it and before it starts or restarts sshd. A folder sshd made, or one the script makes itself, passes.
- Ends with the connector's host key fingerprint, to compare at your first connection (4.6).

What it does not do:

- Anything on the admin machine: making the key (4.3), testing the sign-in (4.6) and the SSH settings file (4.7) are yours to do.
- Remove a key. It only adds keys; to take one out, delete its line from the key file (14.31).
- Change the OpenSSH default shell, unless you ask with `-DefaultShell`. The tool does not need it changed.
- Open port 22 in another firewall, such as an endpoint-protection product's own (section 13).
- Turn Windows Firewall on. Where it is off, the limit of `-AllowFrom` is not in force; the script says so (since 1.0.5) and leaves the firewall as it is, because turning it on would bring every other rule on the server into force too (4.2).
- Run inside an SSH session that comes from an address outside `-AllowFrom`: it refuses, because the next sign-in from there would be refused.

It needs Windows Server 2019 or later (or Windows 10 1809 or later) and an elevated 64-bit Windows PowerShell 5.1. On older Windows, install Win32-OpenSSH first; the script then configures it. `-Help` lists every option, including `-KeepPasswordSignIn`, `-Banner` and `-LoginAlert`. **Tested:** version 1.0.0 on ten lab servers that already had OpenSSH Server, over SSH, `-WhatIf` first: it turned password sign-in off (or, on one, keyboard-interactive sign-in), kept the old `sshd_config`, restarted sshd, and each server then offered key sign-in only. Through `Deploy-OpenSSH-GPO.ps1` it ran at startup on two servers of one OU. Version 1.0.2 by hand on a lab server, from the console, with `-AllowFrom` one address: once installing OpenSSH Server, once where it was installed but had never started. Each time it added the key, limited the firewall rule and made `sshd_config` with password sign-in off before sshd first started, with no restart, and afterwards a password was refused and the key worked. Version 1.0.3 once, over SSH, on a server 1.0.2 had set up: it found nothing to change, and the key still worked and a password was still refused. On 2026-12-09 version 1.0.3 also ran at startup from a Group Policy startup script, on two servers already set up, one in each lab forest, and changed nothing. On 2026-12-12 the limit of `-AllowFrom` was checked from outside on the server that version 1.0.2 had set up by hand, where Windows Firewall is on: port 22 answered the allowed address, and did not answer a second address of the same admin machine, which reached two other ports of the server. On the lab's connectors Windows Firewall is off, so no limit is in force there. Not yet run: `-Source`, `Invoke-Command`, version 1.0.2 through Group Policy at startup, the rest of version 1.0.3, and versions 1.0.4 and 1.0.5 (1.0.5 ships with 1.6.0) on any server (Validation Record).

### The steps, by hand

Do this once on each connector. It takes about five minutes. Run the commands in an elevated Windows PowerShell window on the connector, except 4.3, 4.6 and 4.7, which run on the admin machine.

### 4.1 Install and start OpenSSH Server

```
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
Set-Service -Name sshd -StartupType Automatic
Start-Service sshd
```

On Windows Server 2025 the component is already present and the first line simply reports that. On Windows Server 2019 and 2022 it is downloaded from Windows Update; a server with no internet access needs the Features on Demand media or your WSUS to supply it. On a server the first line is usually quick; on Windows 10 and 11 it can take more than an hour. Do not restart the computer while it runs: a restart stops the install.

### 4.2 Check the firewall rule

The installation creates an inbound rule for port 22. Confirm one is enabled:

```
Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP*' | Format-Table Name, Enabled
```

That rule lets port 22 in from any address. Windows lets a connection in when any enabled rule allows it, so a narrower rule added beside it limits nothing. To limit SSH to your admin machine or management subnet, change the existing rule, then check it. Make sure the admin machine is inside the network you name, or the tool is shut out too:

```
Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP*' |
    Set-NetFirewallRule -RemoteAddress 10.0.0.0/24
Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP*' |
    Get-NetFirewallAddressFilter | Format-Table RemoteAddress
```

If no rule is enabled at all, create one that is limited from the start:

```
New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP-Mgmt' `
    -DisplayName 'OpenSSH Server (management)' `
    -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow `
    -RemoteAddress 10.0.0.0/24
```

Replace `10.0.0.0/24` with your own management network.

A rule limits nothing where Windows Firewall is off. Check that it is on for each profile (Domain, Private, Public) that the connector's networks use:

```
Get-NetFirewallProfile -PolicyStore ActiveStore | Format-Table Name, Enabled
```

Where a profile shows `False`, port 22 is open on networks of that type to every address that can reach the server, whatever the rule says. Turn the firewall on there (`Set-NetFirewallProfile`) only once its rules let in everything else the server needs, or limit port 22 in another firewall. `Install-OpenSSHServer.ps1` does not turn it on; since 1.0.5 it says `NOT in force` for such a profile.

Windows Firewall may not be the only firewall on the server. An endpoint-protection product with a firewall of its own can drop port 22 while these rules let it in, and while ping still answers. If ssh then times out, add an inbound rule in that product for `C:\Windows\System32\OpenSSH\sshd.exe` (section 13).

### 4.3 Create a key on the admin machine

On the admin machine (not the connector):

```
ssh-keygen -t ed25519 -f ~/.ssh/connector_ed25519 -C "access-connector-upgrade"
```

Give the key a passphrase when asked, and load it into your SSH agent so you type the passphrase once rather than on every connection:

```
# macOS: also keeps the passphrase in the Keychain
ssh-add --apple-use-keychain ~/.ssh/connector_ed25519

# Linux
ssh-add ~/.ssh/connector_ed25519

# Windows (elevated PowerShell, once): start the agent, then add the key
Set-Service ssh-agent -StartupType Automatic; Start-Service ssh-agent
ssh-add $HOME\.ssh\connector_ed25519
```

A key without a passphrase also works, but then the file itself is the only protection: anyone who can copy it can sign in to every connector. The tool never asks for an SSH password. If the key is refused, the tool says so with SSH's own reason and a hint (section 13), and an upgrade, a dry run or a repair stops before it asks for anything. Show the public half with:

```
cat ~/.ssh/connector_ed25519.pub
```

### 4.4 Authorise the key on the connector

The tool signs in with an account that is a member of the local Administrators group. For those accounts Windows reads keys from one shared file, not from the user profile. On the connector, paste your public key between the quotes:

```
$key  = 'ssh-ed25519 AAAA...your public key... access-connector-upgrade'
$file = 'C:\ProgramData\ssh\administrators_authorized_keys'
Add-Content -Force -Path $file -Value $key
icacls.exe $file /inheritance:r /grant "*S-1-5-32-544:F" /grant "*S-1-5-18:F"
```

The last line matters. OpenSSH ignores the file unless only Administrators and SYSTEM can access it.

### 4.5 Turn off password sign-in (recommended)

Open `C:\ProgramData\ssh\sshd_config` in Notepad as administrator and make sure these two lines are present and not commented out:

```
PubkeyAuthentication yes
PasswordAuthentication no
```

Then restart the service:

```
Restart-Service sshd
```

### 4.6 Test from the admin machine

```
ssh -i ~/.ssh/connector_ed25519 administrator@connector1.example.local hostname
```

You should see the server name with no password prompt. If you are asked for a password, or get `Permission denied`, the key was not accepted or the account does not exist on that server: SSH does not say which. Check the account name, then recheck step 4.4, especially the `icacls` line. On the server, an `Invalid user` event in the `OpenSSH/Operational` event log points at the account.

**The host key.** The first time you connect, SSH shows the connector's host key fingerprint and asks whether to trust it. To be sure you are talking to the real server, compare it with the fingerprint shown on the connector itself:

```
ssh-keygen -lf C:\ProgramData\ssh\ssh_host_ed25519_key.pub
```

`Install-OpenSSHServer.ps1` shows the same fingerprint at its end, and writes it as `hostKey=` in its audit log on the connector, `C:\ProgramData\ssh\logs\Install-OpenSSHServer-audit.log`: that is where to read it after a Group Policy deployment.

Answer `yes` only when they match. SSH then remembers the key and refuses the server if it ever changes. The tool accepts a host it has never seen without asking, so connecting once by hand like this before the first run is how every host key gets checked.

If a connector's host key changes later (a rebuilt server, say), SSH refuses it, and the tool's message says "Host key verification failed". Remove the old key on the admin machine, then connect once by hand as above and check the new one:

```
ssh-keygen -R connector1.example.local
```

### 4.7 Tell SSH which key to use (optional)

To save typing `-SshKey` on every command, add the key to the SSH configuration file on the admin machine (`~/.ssh/config`; on Windows `%USERPROFILE%\.ssh\config`):

```
Host *.example.local
    IdentityFile ~/.ssh/connector_ed25519
```

The commands in this guide assume you have done this. If you have not, add `-SshKey ~/.ssh/connector_ed25519` to each one.

If your SSH agent holds several keys, ssh offers them in turn, and a connector can stop it with "Too many authentication failures" before the right one. Add the line `IdentitiesOnly yes` under the same `Host` line: ssh then offers only the key named there.

> **Which account?** Any account in the connector's local Administrators group works. The built-in local `administrator` was used in testing. Name a different account per connector with `SshUser` in the fleet file, or for a whole run with `-SshUser`.

> **Default shell.** You do not need to change the OpenSSH default shell. The tool starts Windows PowerShell 5.1 by name, and the stock default, cmd.exe, works: nine of the ten lab connectors keep it, and the lab runs went through it. The tenth uses PowerShell 7. Where the default shell is PowerShell 7, do not upgrade PowerShell 7 over SSH: the upgrade ends the session and can stop half-way (section 13).

## 5. Or use WinRM (PowerShell remoting)

Use this route from a Windows admin machine when SSH is not an option. Upgrades and clean installs over WinRM need no SSH at all: no OpenSSH Server on the connectors, no SSH client or key on the admin machine. Section 4 can be skipped. Only `-Mode Verify`, `-Mode Discover`, `-Mode Stage`, `-Mode RepairKeytab` and `-Mode RepairCertificate` need SSH.

1. Install PowerShell 7 on the admin machine.
2. Be ready to type a domain account that is an administrator on the connectors. The tool never uses the account you are signed in to Windows with: it asks once per connector group, under the heading "Domain admin sign-in for tenant <name> connectors", or takes `-Credential`. For a group with Kerberos Auth this account must be a domain admin, because the upgrade runs under it (5.2).
3. Confirm remoting answers on each connector. It is on by default on Windows Server:

```
Test-WSMan connector1.example.local
```

If that fails, run `Enable-PSRemoting -Force` in an elevated PowerShell window on the connector and check that the firewall allows port 5985 from the admin machine.

Then add `-Mode WinRM` to the upgrade commands in this guide. The tool asks for the domain sign-in once per tenant.

### 5.1 What you cannot do without SSH

When the connectors have no SSH, these parts of the tool are **not available**:

| Not available without SSH | What it would have done | What you can do instead |
|---|---|---|
| `-Mode Verify` | Report every connector's version, services, patch flag, keytab and certificate from the admin machine, changing no connector setting | Read the result of each WinRM run (it ends with the same state line). On a connector, `Invoke-ConnectorUpgradeLocal.ps1 -VerifyOnly` in the staging folder prints the same facts on one line: the version, each service and its state, the Java patch flag count and the keytab size in bytes. The certificate check appears only in the `RESULT_JSON` line after it. |
| `-Mode Discover` | Read every connector's current settings into a draft spreadsheet for the fleet file (section 7.2) | Write the spreadsheet or the fleet file by hand (section 7) |
| `-Mode RepairKeytab` | Rebuild an empty Kerberos keytab, run as a domain admin through a scheduled task | Run the helper on the connector with `-RepairKeytab`, signed in there as a domain admin |
| `-Mode RepairCertificate` | Put the PFX certificate back on the Kerberos Auth service | Run the helper on the connector with `-RepairCertificate -Prompt -CertFile <pfx>` |
| `-Mode Stage` | Copy everything to the connectors and write `Run-Upgrade.cmd`, for an upgrade you start or schedule on the server later (`-Schedule`) | Run the upgrade over WinRM at the time you want, or copy the files yourself |
| Logs copied back | Each connector's logs collected in `FleetDeploy\FleetLogs` beside the summary | The logs stay on each connector in `C:\ProgramData\AccessConnectorUpdate\Logs` |

The "instead" routes need a sign-in on the connector itself, which this tool exists to avoid, and they have not been tested from a remoting session. If you need the report and repair modes, open SSH on at least the connectors that run Kerberos Auth; the two routes can be mixed.

Everything else works over WinRM: building the fleet file from a spreadsheet (`-ImportFleet` contacts no connector), upgrades, clean installs, `-ForceReinstall` (including changing the services), `-DryRun`, one connector at a time with the health gate, `-ParallelTenants` and `-Parallel`, the summary on screen and in the CSV, the keytab check and the certificate step at the end of a Kerberos Auth upgrade, and the cleaning of the installer's log on the connector. The parts added in 1.7.0 are built for WinRM too: the upgrade-path checks, `StepInstallers` (not with `-Parallel`) and `-ForceUninstallAndReinstall`, with each connector's route shown when its session opens, or before `YES` with that switch (8.3). None of them has yet run on a connector.

### 5.2 Kerberos Auth connectors over WinRM

**For connectors with Kerberos Auth, SSH works. WinRM works for dry runs with Microsoft's `spn_prefix` value set on the admin machine. A real upgrade over WinRM to such a connector is not yet proven.**

Without that value, WinRM could not sign in to them in testing: the run ends for each with error `0x80090322` (wrong principal), before anything is copied or changed. The Kerberos Auth set-up registers the connector's web service names (`HTTP/<name>`) on an Active Directory account of its own, and those are the names WinRM asks Kerberos for, so the connector's WinRM service cannot read the ticket it is given. Since 1.5.6 the run names this as the likely cause for each such connector of a group with `KerberosAuthService`, with a check (`setspn -Q HTTP/<host>`, run on a domain machine, names the account that holds the name) and the two ways on. No account or password was refused, so it is not a refused sign-in: a dry run goes on to the next connector, and a real run stops at that connector as at any connector that does not finish healthy (the connectors of its tenant not yet started are left alone and, unless `-ContinueOtherTenants`, every connector not yet started; with `-Parallel` all were started at once). And before anything is asked, a WinRM run that selects such a group says, for each one: "[note] -Mode WinRM: <group> has Kerberos Auth Service. WinRM may not be able to sign in to its connectors by name (0x80090322): the Kerberos set-up can give the name WinRM asks for to an account of its own. If so, each of its connectors the run tries fails at the sign-in, with nothing changed on it. -Mode SSH works for such a group; WinRM has passed dry runs with Microsoft's spn_prefix value set on this machine (see docs/Troubleshooting.md)." The note stops nothing.

The two ways on:

- **SSH** (sections 3 and 4): run that group with `-Mode SSH`. Proven for upgrades and repairs of Kerberos Auth connectors (Validation Record).
- **WinRM with Microsoft's `spn_prefix` value** (option 3 of Microsoft's article KB 4549715 on this error): a registry value on the admin machine that makes WinRM ask for `WSMAN/<host>` in place of `HTTP/<host>`. That name belongs on the connector's computer account: check it there first with `setspn -C -L` (in the lab the computer accounts of all five connectors held it). `docs/Troubleshooting.md`, "0x80090322 on a Kerberos Auth connector", has the check, the command, the undo and what it costs: it applies to the whole admin machine, for every user and program that uses WinRM from it. In the lab, with the value set, WinRM dry runs passed on a group of two Kerberos Auth connectors and on a group of three without, every sign-in made with Kerberos. A real upgrade over this route has not been run.

In WinRM mode the tool is built to upgrade Kerberos Auth connectors through a one-time scheduled task under the sign-in you give. With the value set, that task ran the pre-flight of a dry run in the lab; it has not yet run a real upgrade over WinRM. `-Authentication CredSSP` would run the upgrade directly instead. It is a different sign-in, which has never been tried with this tool, so the failure above says nothing about it either way. It delegates your credentials to each connector and needs CredSSP turned on at both ends (section 17.7). In Microsoft's words, "CredSSP caches credentials on the remote server" and "You should enable CredSSP only in the most trusted environments." Engineering Notes, "WinRM to a Kerberos Auth connector: 0x80090322 (wrong principal)", has what was seen and lists what has not been tried.

## 6. Build the staging folder

The staging folder holds the tool and the files it installs. It can be a local folder on the admin machine or a file share. It must be readable from the admin machine; the connectors do not need to reach it, because every file is copied to them.

The tool is at https://github.com/SquidlyMan/Access-Connector-Automated-Upgrade. Download the latest release (recommended) from its Releases page, https://github.com/SquidlyMan/Access-Connector-Automated-Upgrade/releases: the release's ZIP file, `Access-Connector-Automated-Upgrade-<version>.zip` (`<version>` is the tool's version), holds the scripts, the folder layout and the documents (`README.md`, `CHANGELOG.md` and `docs`), and this guide is beside it as a PDF. Unzip it and use that folder as the staging folder. Or clone the repository, which gives you its latest state rather than a release:

```
git clone https://github.com/SquidlyMan/Access-Connector-Automated-Upgrade.git
```

The folder already has the layout:

```
<staging folder>/
    FleetDeploy/        the two scripts, upgrade-paths.psd1, your fleet file,
                        and the FleetLogs folder
    Silent Install/     Install-AccessConnector.ps1 (runs the vendor installer)
    Prerequisites/      set-up scripts: PowerShell 7, OpenSSH Server (section 4)
    Installers/         the connector installer .exe (you add this)
    Configs/            one es-config .json per tenant (you add these)
    ChildCerts/         the Kerberos PFX (Kerberos connectors only)
    TrustedCerts/       CA certificates to trust (optional)
```

`FleetDeploy` holds the two scripts and, since 1.7.0, the upgrade-path data file `upgrade-paths.psd1`, which holds the supported upgrade paths (section 7.3). Keep the three files together. When you copy the tool to another folder or share, or update a copy of it, copy `upgrade-paths.psd1` with the two scripts, and `Silent Install` of the same release. Without the data file the tool still runs, but it says so in a `[note]`, checks no upgrade path, and stops a run with `-ForceUninstallAndReinstall` or `StepInstallers` before it contacts anything.

**A downloaded ZIP on Windows.** Windows marks a ZIP file that came from the internet or from an e-mail, and every file you unzip from it. PowerShell then refuses to run the scripts, with "... is not digitally signed. You cannot run this script on the current system". Before you unzip it, unblock the ZIP: right-click it, choose Properties, tick Unblock and click OK, or in PowerShell, in the folder you downloaded it to (with the version in its name):

```
Unblock-File .\Access-Connector-Automated-Upgrade-<version>.zip
```

If it is already unzipped, unblock the files instead, in PowerShell in the unzipped folder:

```
Get-ChildItem -Recurse -File | Unblock-File
```

Starting PowerShell as `pwsh -ExecutionPolicy Bypass` also works, for that window only. macOS and Linux do not block the scripts.

Add your own files:

1. Put the connector installer in `Installers`, and the installers of any versions in between that an older connector needs (section 8.5).
2. Put each tenant's `es-config.json` in `Configs`, each with its own file name. Where to make one, and why the version you install may need a new one: quick start, "What to have ready".
3. For Kerberos connectors, put the PFX in `ChildCerts`.
4. Put any CA certificates the connector must trust in `TrustedCerts`.
5. If your connector version needs the Java4Shell patch (Omnissa HW-283446), unzip it into `Installers\Java4shellPatch`. The versions it is for are listed in `upgrade-paths.psd1`, under `Patch` (26.05 and 26.10 in the file that ships with 1.7.0; section 7.3).

No passwords go in any file. They are asked for at hidden prompts when you run the tool.

## 7. Write the fleet file

You can write the fleet file by hand, as below, or fill in a spreadsheet and let the tool write it (7.1). For connectors that are already installed, the tool can read their settings into that spreadsheet for you (7.2).

To write it by hand: in `FleetDeploy`, copy `fleet.example.psd1` to `fleet.psd1` and edit it. Each entry describes one connector group: usually all the connectors of a tenant, but see section 11 for giving one connector or a few of them different services.

```
@{
  Name                = 'TENANT1'
  Installer           = 'Installers\Access-Connector-Installer.exe'
  InstallerVersion    = '26.10.0.0'
  ExpectVersionPrefix = '26.10'
  ConfigFile          = 'Configs\tenant1-es-config.json'
  TrustStore          = 'TrustedCerts'
  Pfx                 = 'ChildCerts\connector.example.local.pfx'
  Services            = 'DirectorySyncService,UserAuthService,KerberosAuthService'
  ServiceAccount      = 'EXAMPLE\svc-access'
  Syslog              = 'syslog.example.local:514'
  Connectors = @(
      @{ Host = 'connector1.example.local'; SshUser = 'administrator' }
      @{ Host = 'connector2.example.local'; SshUser = 'administrator' }
  )
}
```

| Setting | Meaning |
|---|---|
| `Name` | Your label for this connector group. Used with `-Tenant`. Each entry needs a `Name` of its own: letter case and spaces around it do not count, so `TENANT1` and `tenant1` are one `Name`. |
| `Installer` | The installer to run. This is what sets the version. |
| `InstallerVersion` | The installer's version, in quotes. Optional when the installer's file name carries its version. Set it otherwise: `ROUTE` needs it before `YES`, `-ForceUninstallAndReinstall` refuses a connector without it, and with `upgrade-paths.psd1` in force a connector is refused when its install script cannot read the installer's version either. |
| `ExpectVersionPrefix` | Optional. The run fails its health check unless the installed version starts with this. |
| `ConfigFile` | The tenant's `es-config.json`. |
| `Services` | The connector services to install. See section 11. |
| `Pfx` | Kerberos Auth only. Leave it out when Kerberos Auth is not installed. |
| `ServiceAccount` | Needed when Kerberos Auth or Virtual App is installed. |
| `Syslog`, `TrustStore` | Optional. |
| `InstallDir`, `EnableFips`, the four `...Port` settings, `ProxyHost`, `ProxyPort`, `ProxyUser`, `NonProxyHosts` | Optional installer settings: install folder, FIPS mode, service ports, outbound proxy. Leave them out for the installer defaults. With `ProxyUser` the proxy password is asked at run time. See `docs/Fleet-File-Reference.md`. |
| `Connectors` | The servers, in the order they are done. |

To move to a different connector version later, put the new installer in `Installers` and change `Installer` (and `InstallerVersion` and `ExpectVersionPrefix`). The tool's code holds no connector version: the supported upgrade paths, the versions the Java4Shell patch is for and the on-premises limit are data, in `upgrade-paths.psd1` (7.3). At the top of the fleet file, outside the entries, `StepInstallers` names the installers of versions in between, for older connectors (section 8.5). The full list of settings is in `docs/Fleet-File-Reference.md`.

### 7.1 Or fill in a spreadsheet

If you would rather keep the fleet in Excel, fill in a spreadsheet with one row per connector and let the tool write the fleet file from it. The tool checks the spreadsheet before it writes anything, and contacts no connector while it does this. Excel is not needed on the admin machine.

1. In `FleetDeploy`, copy `fleet.example.xlsx` to `fleet.xlsx`, or another name of your own. Fill in the copy, not the template: the templates are part of the tool's repository. (`fleet.example.csv` holds the same rows as a CSV file, if you prefer one.)
2. On the `Fleet` sheet, replace the example rows with one row per connector. The `Columns` sheet explains each column.
3. Save it. In a terminal in the `FleetDeploy` folder, check it. Nothing is written:

```
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx -DryRun
```

4. It shows the groups and connectors it found, and lists any problems. Correct them in the spreadsheet and repeat until it shows none. Then write the fleet file:

```
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx
```

The columns are the fleet file settings above, one row per connector:

| Column | Set for | Meaning |
|---|---|---|
| `Group` | Each connector | The connector group it belongs to: the `Name` above. Rows with the same `Group` make one group. |
| `Host`, `SshUser` | Each connector | As in `Connectors` above |
| `Installer`, `ConfigFile`, `Services` | The group | Required |
| `ServiceAccount`, `Pfx` | The group | As above: `ServiceAccount` with Kerberos Auth or Virtual App, `Pfx` with Kerberos Auth |
| The other settings above | The group | Optional |
| `Notes` | Each connector | Ignored by the tool; for your own notes |

Things to know:

- **Group settings once per group.** Fill them in on the group's first row. Its other rows can leave them blank or repeat them; a different value on a later row is a problem.
- **Several services in one cell.** Separate them with commas, or put one per line (Alt+Enter). A line break in any other cell is a problem.
- **The first sheet is read.** The import reads the first sheet that is not hidden, so keep `Fleet` first. The check names the sheet it read.
- **No passwords.** A column that looks as if it holds passwords is refused. Passwords are asked at run time, as always.
- **Versions in Excel.** Excel turns `26.10` typed into an ordinary cell into `26.1`. The template's `Fleet` sheet is formatted as Text, so this does not happen there. Keep working in the `.xlsx` file: a CSV file loses that format when Excel opens it. The import warns when a version looks damaged.
- **Where the fleet file goes.** It is written as `fleet.psd1` beside the script, as `fleet.<name>.psd1` with `-Fleet <name>`, or to the file `-FleetConfig <path>` names. If that file is there already and holds groups, you are asked to type `YES`. Either way, the old file is kept beside it as `fleet.psd1.bak-<date>_<time>` (a copy is never overwritten), and its top-level settings (`StagingRoot`, `StagingFolders`, `CentralLogRoot`, `InstallScript`, `JavaPatchDir` and, since 1.7.0, `StepInstallers`) are carried over. The groups all come from the spreadsheet. A note, also in the dry run, names any group of the old file that the spreadsheet does not hold, and any setting the old file sets for a group that the spreadsheet leaves blank, because the new file will not have them.
- **Java4Shell patch.** A new fleet file has the `JavaPatchDir` line commented out. If your connector version needs the patch (section 6, step 5), open `fleet.psd1` and remove the `#` in front of that line.
- The import ends by giving the next commands: `-Mode Verify`, then a dry run (section 8). They name the file written whenever a run would not pick it by itself. When that is because a `fleet.<this computer name>.psd1` or `fleet.<this computer domain>.psd1` is also there, a note says so.

The full rules (accepted spellings, how a CSV file is read, every check) are in `docs/Fleet-File-Reference.md`, under "Building the fleet file from a spreadsheet".

### 7.2 Connectors already installed: let Discover start the sheet

If your connectors are already installed, `-Mode Discover` reads their current settings and writes them as a spreadsheet in the same columns, ready for 7.1. It only reads: it changes nothing on the connectors and copies nothing to them. It uses SSH (section 4) and asks for no password.

Name the connectors with `-Connector`; no fleet file is needed for this. A backtick at the end of a line continues the command in PowerShell; in another shell, type the command on one line.

```
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -Mode Discover `
    -Connector connector1.example.local,connector2.example.local
```

Once you have a fleet file, leave out `-Connector` to read every connector in it, or add `-Tenant` to read only some groups. With `-Connector`, `-Tenant` has no effect; a host you name that is in the fleet file is still matched with its entry.

It shows a line for each connector and writes `fleet.discovered_<date>_<time>.csv` in `FleetDeploy`. `-ExportCsv <path>` names another file, or a folder to write that file in: one that exists, or a path with no file extension or ending in `/` (made when it is not there); an existing file is never overwritten. A connector it cannot reach still gets a row, with the reason in `Notes`. At the end it says how many rows still need values, and shows two commands that import the file. Then:

1. Open the CSV file in Excel. If your regional settings use `;` as the list separator, Excel puts each whole row in one cell: open the file with Data > From Text/CSV instead, and choose Comma as the delimiter. The `Notes` column says what was found on each connector, and `fill:` names the columns that still need a value.
2. Fill in the blanks. The usual ones are `Installer`, when `Installers` holds more than one installer; `ConfigFile`, when no single file in `Configs` is named after the tenant's host name; and `Pfx`, when the connector serves the installer's self-signed certificate (the note then says to run `-Mode RepairCertificate` afterwards). For a connector that is already in the fleet file, the tool fills these from its entry when it can, and the note says which. Check the `Group` names and change them as you like. A name ending in `-2` or `-3` marks a connector whose settings differ from the rest of its group; the connectors closest to the fleet entry keep its name, and the `differs from fleet entry` note says what differs.
3. Save it as an Excel workbook, for example `fleet.xlsx`. Before you type a version such as `ExpectVersionPrefix`, format that column as Text. (You can also save it as a CSV file again and import that, if you type no version: in a CSV file Excel turns `26.10` into `26.1`.)
4. Import it as in 7.1, steps 3 and 4: `-DryRun` first, then without. Use the two commands Discover showed, with the name of the file you saved in place of the draft's name. Keep the rest of each command as shown: it names the fleet file to write. For example:

```
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx `
    -FleetConfig '<the path Discover showed>' -DryRun
```

Which fleet file those commands write:

- **Discover read a whole fleet file** (every connector in it, also when you named each one with `-Connector` or every group with `-Tenant`): that file. Replacing it asks for `YES`, keeps the old file as a copy, and a note names every group, connector and setting the new file would not have (a group Discover split off as `<entry>-2` is compared with `<entry>`). If the fleet file sets `ExpectVersionPrefix`, that note names it, because Discover always leaves it blank: type it in at step 3 to keep it. A connector that could not be reached still counts as read: fill its row in by hand rather than deleting it, or the import removes it from the file.
- **Discover read only part of a fleet file** (`-Tenant` or `-Connector` left some of its connectors out): a new file, `fleet.discovered_<date>_<time>.psd1` beside it, which Discover writes itself, with the original's top-level settings (such as `StagingRoot` and `JavaPatchDir`) and no groups. A warning says how many connectors were left out and names the file. Importing part of the fleet into the original would replace the whole file and drop the groups the draft does not hold. Importing into the new file needs no `YES`, and keeps those settings. To keep one fleet file instead, add the other groups' rows to the sheet and import it with `-FleetConfig` naming the original.
- **There was no fleet file:** `fleet.psd1`.

Discover sends back only the settings it needs. It never keeps or sends back the passwords and secrets the connector holds, even where they sit in the same file as a setting it reads. What it reads, and how each column is filled, is in `docs/Fleet-File-Reference.md`, under "Discovering existing connectors".

Since 1.7.0 Discover also reads a connector of the earlier generation, and shows its product name after its version. It names in `Notes` a product of the legacy family, a connector-like product it does not know, and connector services left without a product: a run refuses such a server (section 7.3).

### 7.3 The upgrade paths: upgrade-paths.psd1

Omnissa publishes, for each connector release, the installed versions it can be upgraded from. Since 1.7.0 the tool keeps those upgrade paths as data, in `FleetDeploy/upgrade-paths.psd1`, beside the two scripts. The file is part of the tool and ships with it. The tool's code holds no connector version: the versions are in this file, and you edit it when Omnissa publishes a release.

What the file holds. The versions in the last column are examples of the data, from the file that ships with 1.7.0; they are not properties of the tool, and your copy may differ:

| Part | What it says | In the file that ships with 1.7.0 |
|---|---|---|
| `Paths` | For each installer version: the installed versions it upgrades in place (`From`), the product name it registers, what it demands of the server (`Requires`, Windows builds) and notes printed for a run that installs it | 26.10 upgrades 24.12.0.0, 24.12.1.0 and 26.05 in place; 24.07 upgrades 22.05, 22.09.0.0, 22.09.1.0 and 23.09.0.0, and registers `Workspace ONE Access Connector`; 23.09.0.0 upgrades 21.08, 22.05 and 22.09 |
| `Patch` | The versions the Java4Shell patch in `JavaPatchDir` is for | 26.05 and 26.10 |
| `OnPremises` | The last connector version that an on-premises Access release supports | 26.05, for on-premises Access 24.12.x |
| `Unproven` | Starting versions no installer of which was read: handled by the same rules, and marked "not proven" | 21.08, 22.05 and 22.09.0.0 |
| `ReinstallFrom` | The starting versions the uninstall-and-reinstall procedure names (section 8.5) | 22.05, 22.09, 23.09 and 24.12 |

Each entry says where it came from (`Source`) and when it was read (`Read`). The entries of the file as shipped were taken from an upgrade guide of December 2026 and from the owner's word of 2026-12-14, as their `Source` lines say. For 24.12.1.0 and 26.10 the owner quoted two Omnissa pages, which their `Source` lines name; the steps from 21.08, 22.05 and 22.09 to 23.09.0.0, and the step from 24.12.1.0 to 26.05 named in the `Source` of 26.05 beside the guide, are his word, with no vendor page named for them. Apart from those two pages, the vendor pages the guide names have not been opened on this project. So check the entries for your versions against Omnissa's release notes (quick start, "What to have ready"). A version with two numbers, such as `26.10`, covers every release that starts with those two numbers.

When Omnissa publishes a release, add an entry for it, with the versions its release notes say it can be upgraded from, and write in `Source` who confirmed it and in `Read` the date. Change `Patch` and `OnPremises` when Omnissa's advisories or interoperability information change. Upgrades, dry runs, `-Mode Stage` and `-Mode Verify` read the file before they contact anything: a file that cannot be read, or one with a fault, stops the run with the fault named, and nothing is contacted. The audit line names the data in force (`paths=<newest Read date>/<first 12 characters of its SHA-256>`).

With the file beside the scripts:

- **A connector whose version has no listed direct upgrade to its group's installer is refused**, with nothing touched. Before 1.7.0 the tool ran the installer across any gap. `ROUTE` says why and names the two ways on: step by step, or uninstall and install fresh (sections 8.4 and 8.5). A path to an installer the file has no entry for, or from a later update of a listed release, is not checked: the run goes on with a warning.
- **An installer whose version cannot be read is refused** on a server where a connector is installed: set `InstallerVersion` in the fleet entry (section 7).
- **The Java4Shell patch is applied only where `Patch` lists the version** the connector ends the run on, on the current generation (section 8.6).
- **A run that installs a version above the on-premises limit gets a warning** (section 8.6).

Without the file the tool still runs, as releases before 1.7.0 did: a `[note]` says so, no upgrade path is checked, the Java4Shell patch is applied after every install of the current generation (never on the earlier generation), `-Mode Verify` shows no upgrade line, and a run with `-ForceUninstallAndReinstall` or `StepInstallers` stops before it contacts anything. The audit line says `paths=none`. So copy the file with the scripts (section 6).

**Both generations.** Since 1.7.0 the tool also knows the earlier generation of the connector, `Workspace ONE Access Connector`, whose services are named without the `Access` prefix (`DirectorySyncService`, `UserAuthService`, `KerberosAuthService`, `VirtualAppService`) and whose folder is `Workspace ONE Access`. Up to 1.6.0 the tool did not see such a connector (14.18). On it the install script stops the services before the installer runs, applies the FIPS check and the keytab copy, and checks that generation's services after the install. Verify and Discover show the product name after its version. The repair modes refuse it: they repair the current generation only. A server with a product of the legacy family (`VMware Identity Manager Connector`), which no connector installer upgrades, a connector-like product of VMware or Omnissa that the tool does not know, or connector services left without a product, is refused with nothing touched (before 1.7.0 the last two got a fresh install planned over them). These hold with or without the data file. Products are matched by their exact names.

**Tested:** built and tested offline. On 2026-12-14 1.7.0 ran on three lab connectors of the earlier generation (21.08.0.1 and 22.09.1.25), under Windows PowerShell 5.1 there, in Verify, Discover and dry runs only, apart from a command without `-DryRun` that stopped before `YES` (a step with `-Parallel`). On 2026-12-15 it ran Verify and dry runs again, over WinRM too, and took the 22.09.1.25 connector step by step through 24.07 and 24.12.1.0 to 26.10, with the file as shipped. On 2026-12-15 and 2026-12-16 it uninstalled the two 21.08.0.1 connectors and installed them fresh, at 26.05 and 26.10 (14.35). On 2026-12-17 and 2026-12-18, as committed locally on 2026-12-16 (commit `c62a4b0`), it ran again over SSH on two connectors without Kerberos Auth: a rerun on a connector already on its target, which installed nothing and restarted no service, dry runs of both force switches, and its first real `-ForceReinstall`, at 26.10.0.0. No clean install on a server without a connector has run with it. The earlier generation's product, service and folder names come from reading the installer packages; on lab servers the product and service names were seen for 24.07, 21.08.0.1 and 22.09.1.25.

## 8. Your first run

Open a terminal on the admin machine, go to the `FleetDeploy` folder and start PowerShell 7 by typing `pwsh`. On Windows, start it as `pwsh -ExecutionPolicy Bypass` if your policy blocks scripts run from a share. Type the commands below at its prompt, in order. A backtick at the end of a line means the command continues on the next line.

### 8.1 Verify: look, change no setting

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify
```

Each connector gets one line: installed version, services running, and for Kerberos connectors the keytab and the certificate served. A line is red when something needs attention: a service down, the keytab empty or missing, or, for a group with a `Pfx`, the wrong certificate. Any red line makes the exit code 1 (14.26). This proves that sign-in works and the fleet file is right. Verify asks for no password. It installs nothing and changes no connector setting, but it does write a little on each connector: it creates `C:\ProgramData\AccessConnectorUpdate` if it is missing, locks it to Administrators and SYSTEM, copies the helper script into it, and adds a line to the tool's log there. So do not run it against a connector while another run is working on it. For a look that writes nothing at all, use `-Mode Discover` (section 7.2).

### 8.2 Dry run: rehearse one tenant

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun
```

This copies the files and runs every pre-flight check: the PFX opens with the password you typed, the configuration file is valid, the domain admin account can start the task and, for Kerberos Auth groups, the service account password works against the domain. Nothing is installed. Two passwords can be checked only for the right form: the configuration file's, and the service account's in a group without Kerberos Auth (Virtual App only, say). A wrong one shows only in the real run, on the first connector. Fix anything it reports and repeat until it says `DryRunPassed`.

The checks run on every connector, also one that is already on the installer's version. A real run would skip such a connector, and the dry run says so in a note: "A real run would SKIP this connector". Add `-ForceReinstall` if you want it reinstalled.

Over SSH, with `upgrade-paths.psd1` beside the scripts, the dry run first reads what is installed on each connector and shows `ROUTE (DRY RUN)`, its notes and `RECOMMENDED`, before any password is asked (8.4). A connector a real run would stop at, one with no listed direct upgrade to its group's installer for example, ends `DryRunFailed` with `A real run would STOP here: ...` and the reason; nothing is changed, and the dry run goes on to the others. Where a real run would take an in-between step, the dry run's `ROUTE` and the line after its summary say what a real run of the same command reaches; the next run is then that real run (8.5).

When a connector fails its dry run, the dry run goes on to every other connector you selected, so that each gets its own result in the summary (since 1.6.0; before, a connector that ended `DryRunFailed` left the rest of its group untried). It says so once for the group: "The dry run failed on <host>, but no account was refused there, so it goes on". The one exception is an account or password that was refused: a domain admin account that Windows refuses when the task is registered, a WinRM sign-in that a connector refuses, or a service account that the domain refuses (with an `Install-AccessConnector.ps1` older than 1.6.0 on the connector, which cannot say whether the account was refused, a failed pre-flight that checked it against the domain counts as refused). Each try of those is a sign-in against the domain, and enough failed sign-ins lock the account out, so the dry run then does not try the group's connectors not yet started ("Stopping: ..."), and the line says how many it left untried. With `-Parallel` every connector starts at once, so each of them tries the service account. A connector that SSH cannot sign in to still stops the run at the sign-in check, before any question. A real run still stops at the first connector that does not succeed.

### 8.3 The real run

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1
```

The tool shows the plan, checks that it can sign in to each connector over SSH, reads each connector and shows `ROUTE` and `RECOMMENDED` (8.4 to 8.6), asks you to type `YES`, then asks for the passwords once per tenant. Allow roughly ten minutes per connector, during which that connector's services are down. The run ends with a summary and writes a CSV and the connectors' logs to `FleetDeploy\FleetLogs`.

If you are using WinRM, add `-Mode WinRM` to the dry run and the real run:

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode WinRM -Tenant TENANT1 -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -Mode WinRM -Tenant TENANT1
```

Over WinRM nothing is read before `YES`: `ROUTE` shows each group's installer, and each connector's own route is shown when its session opens, before anything is copied there. A dry run shows them all without changing anything. With `-ForceUninstallAndReinstall` the WinRM sign-in is asked before `YES` instead, so that each connector is read first.

To start a run in one line from another shell or a scheduler, put `pwsh` in front (on Windows, `pwsh -ExecutionPolicy Bypass -File`; from a scheduler, add `-NonInteractive` so that a run stops at a prompt instead of waiting):

```
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun
```

Passwords are only ever asked at prompts. A run started with no terminal to type them in (with its input redirected, or with `pwsh -NonInteractive`) stops at the first prompt with exit code 1 and changes nothing. When you schedule a run, start it with `pwsh -NonInteractive` so that it stops instead of waiting: "A prompt needs an answer, but this run has no terminal to type it in". For a change window with nobody at the keyboard, use Stage mode: see `docs/Implementation-Guide.md`, under "Unattended".

### What you are asked for

| Prompt | When |
|---|---|
| Configuration file (es-config) password | Always |
| Kerberos PFX password | When the tenant has a `Pfx` |
| Service account password | When the tenant installs Kerberos Auth or Virtual App |
| Domain admin account and password | Kerberos Auth tenants in SSH mode; every tenant in WinRM mode |
| Proxy password | When the tenant has `ProxyUser` |

Typing is hidden. Passwords are never written to the fleet file, a command line of this tool, or its logs.

- Write accounts as `DOMAIN\name`, for example `EXAMPLE\svc-access`.
- The configuration file, PFX, service account and proxy passwords must not contain a double quote (`"`): the installer's command line cannot carry one. Such a password stops the run before anything is copied, with `... contains a double quote, which the installer's command line cannot carry. Nothing was changed.` Change that password; for the PFX, export it again with another one.
- Every question comes before anything is copied to or changed on a connector. Just before the first one, an SSH run signs in to every selected connector to check that it can. If one fails, the run stops there, before it asks anything, and names SSH's own reason, with a hint when it suggests one (section 13).
- Over SSH, a wrong domain admin password stops the run at the first Kerberos Auth connector, with nothing changed there: it is tried once, not once per connector (with `-ContinueOtherTenants`, the other groups go on, and a `-RunAsCredential` they share is tried once in each of them). Since 1.5.3 this holds with `-Parallel` and `-ParallelTenants` too, and it is the one thing they do differently: the first Kerberos Auth connector under each domain admin account starts on its own, a few seconds before the others, which start only once its task has started there. Why: the task is registered with that password, a real sign-in against the domain, and a mistyped password tried on many connectors at once would count as many failed sign-ins and could lock the account out before the tool saw the first failure. Tried once first, it costs one failed sign-in. Connectors already started that do not use that account (a group without Kerberos Auth, say) finish. Over WinRM, where that account is also the sign-in to the connectors, a sign-in that a connector refuses stops the run at that connector too, in a dry run as well, so a wrong password is not tried on every connector. Rehearse on one connector first, with `-Connector`.
- For a Kerberos Auth group, the dry run's service account check is a real sign-in attempt against the domain. A wrong password counts towards that account's lockout, so retype it with care rather than running again and again. Since 1.6.0, when the domain refuses it, the dry run does not try it on the group's connectors not yet started ("Stopping: the domain refused the service account's sign-in on <host> ..."). With `-Parallel` there are none: every connector starts at once, so each tries it.

### 8.4 ROUTE: what the run will do on each connector

Since 1.7.0, with `upgrade-paths.psd1` beside the scripts, an upgrade or dry run over SSH reads what is installed on every selected connector before `YES`, after the sign-in check: "Reading what is installed on <n> connector(s), read-only...". It is the read of `-Mode Discover`: nothing is copied to or changed on the connectors. Then a section `ROUTE` (`ROUTE (DRY RUN)` in a dry run) shows an entry for each connector, in the order of the plan. Its lines:

| Line | What it says |
|---|---|
| `has` | What is installed: version and product, or `nothing installed`, or what was found instead. With `-ForceUninstallAndReinstall` also the services, FIPS mode, folder and Windows build |
| `target` | The version of the group's installer |
| `path` | The listed upgrades from the installed version to the target, and how many runs that takes, with the date the data was read; a mark where the path passes the on-premises limit (8.6) |
| `hotfix` | Whether the Java4Shell patch is listed for the version this run installs, and whether this run applies it (8.6) |
| `files` | For a path in several steps, the installer for each step: named under `StepInstallers`, or `NOT NAMED` (8.5) |
| `server` | A step whose installer does not support the server's Windows build |
| `note` | Not proven from this version; for `-ForceUninstallAndReinstall`, whether the starting version is one the procedure names for that route; a state file that was ignored (8.5) |
| `route` | What a real run does there: `FRESH INSTALL`, `already on ...: nothing is installed`, `UPGRADE IN PLACE`, `THIS RUN REACHES <step>, NOT <target>` (in a dry run `A REAL RUN REACHES <step>, NOT <target>`), `UNINSTALL, THEN FRESH INSTALL`, or why it does not: `NOT DONE AS THE RUN STANDS`, `REFUSED: ...`, `STOPPED: ... is newer` |

For a connector that a real run stops at, the `route` lines are shown in the warning colour and end with "A real run STOPS at this connector. Connectors after it in this run are not attempted (as after any failure). Leave it out with -Connector, or settle it first." A real run does the connectors before it; then that connector is refused, with nothing touched, and the run stops there, as after any failure. Where the connector has no listed direct upgrade, the entry gives the two ways on, `A.` step by step and `B.` uninstall and install fresh (8.5). Section 14.33 shows a whole `ROUTE` of a dry run.

After the entries come notes said once per run, the on-premises warning and `RECOMMENDED` (8.6). Two stops are known only after the read: `-ForceUninstallAndReinstall` on two connectors of one Access tenant, and a step with `-Parallel` over SSH (8.5). A real run stops there, before `YES`, with nothing changed; a dry run says "[note] A real run would stop here: ..." and goes on.

- A connector that could not be read gets `<host>: not read: <reason>` and `has : NOT READ`. Its route is decided on the connector by the same rules when the run reaches it, and a refusal there changes nothing. With `-ForceUninstallAndReinstall` such a connector is not contacted at all.
- `ROUTE` is a forecast. The install script on the connector decides again with what it reads when the run reaches it.
- Over WinRM, see 8.3. `-Mode Stage` shows no `ROUTE`; the staged job checks the path on the connector when it runs.
- `-Mode Verify` adds one line to each connector with what an upgrade to its group's installer takes, such as `upgrade: 22.09.1.0 -> 26.10 needs 3 steps (24.07, 24.12.1.0, 26.10) (on-premises Access: stop at 26.05; see upgrade-paths.psd1)` with the data file as shipped (the last part marks the on-premises limit, 8.6). It does not change the line's colour.
- Without `upgrade-paths.psd1` there is no `ROUTE` (7.3).

### 8.5 Older connectors: two ways on

When a connector's version has no listed direct upgrade to its group's installer (7.3), a run refuses it, with nothing touched. `ROUTE` names two ways on. Both need `upgrade-paths.psd1` beside the scripts.

**A. Step by step.** Upgrade the connector in place, one listed version at a time. Put the installers of the versions in between in `Installers`, and name them under `StepInstallers` at the top of the fleet file, outside the entries. Paths are relative to the staging folder. An installer whose file name carries no version is given with its version:

```
StepInstallers = @(
    'Installers\Access-Connector-Installer-24.12.1.0.exe'
    @{ Installer = 'Installers\setup.exe'; InstallerVersion = '24.07.0.0' }
)
```

Then run the group's usual command. Each run takes one step on each connector that needs one: it installs the next version of the path, and that connector ends `Success` with `RUN AGAIN: this connector is on <step>. Next step: <next>. ...` in its message, and `next <version>` after its line in the summary. The exit code stays 0 when nothing else failed. Check the connector, then run the same command again, until `ROUTE` says `UPGRADE IN PLACE` to the group's installer. Section 14.34 is a worked example.

A dry run of a step installs nothing, so its words are those of the real run to come: `ROUTE (DRY RUN)` says `A REAL RUN REACHES <step>, NOT <target>` and `A. Step by step (a real run of this command)`, and after the summary the connector's line says "A REAL RUN OF THIS COMMAND REACHES <step>, NOT <target>. Run it without -DryRun, then again for <next>." With `-Parallel` over SSH it says instead that a real run of the command stops before `YES`, because no step is taken with `-Parallel`.

- An installer under `StepInstallers` is used only when `upgrade-paths.psd1` lists its version (a note says so otherwise). The check after a step expects the step's version, not `ExpectVersionPrefix`.
- No step is taken with `-Parallel` (over SSH such a run stops before `YES`), and `StepInstallers` is not used with `-Mode Stage`.
- `-ImportFleet` and Discover's draft keep `StepInstallers` from the fleet file they replace; the spreadsheet has no column for it.
- An in-place upgrade applies the settings of the fleet entry, so a custom setting that is not in it may be reset. Between runs the connector stays on the step's version; whether that version works against your Access service in the meantime was not tested by this tool.
- Kerberos Auth: on a step that ends below the group's installer, the tool may not be able to put the PFX certificate back (on the earlier generation, or when the vendor scripts lack what it needs). It then says so and goes on; the run that installs the group's installer puts it back. `RECOMMENDED` advises taking such a connector out of the Kerberos method's service hosts and the load balancer pool first.

**B. Uninstall and install fresh (`-ForceUninstallAndReinstall`).** For a connector older than its group's installer: the tool uninstalls it (`msiexec /x` with its product code), then installs the group's installer fresh, with the settings of the fleet entry and the same configuration file. It is not an upgrade.

- **What is lost.** Nothing else of the old installation is kept: edited service `.xml` files (Java memory, JVM arguments), Citrix options and any other setting made by hand that the fleet entry does not hold. `ROUTE` lists them under `LOST`. Record them first; the tool does not restore them. If the installer rejects the configuration file after the uninstall, no connector is installed until you make a new file in the Access console.
- **Refused, with nothing touched:** a Kerberos Auth connector without a `Pfx` in its fleet entry, or with `-SkipDomainCheck`; an installed service missing from the entry's `Services`; two connector products registered; an uninstall entry that is not a product code; a Windows build that the installer does not support (`Requires` in the data file); a FIPS setting that would change while the entry does not state `EnableFips`. A connector whose state could not be read before `YES`, or whose group's installer version cannot be read from the fleet entry or the file name, is refused and not contacted at all (set `InstallerVersion`).
- **One connector of an Access tenant per real run.** Fleet entries that name the same configuration file, or whose connectors report the same tenant URL, count as one tenant; a real run with two such connectors stops before `YES`, with nothing changed. Name one with `-Connector`, and add it back and verify it before the next. Not with `-Parallel`, `-ParallelTenants` or `-Mode Stage`.
- **The tool never restarts a server.** When the uninstall of the connector, or of a Java program with `-RemoveJava`, asks for a restart (exit code 3010 or 1641), Windows reports a restart pending that was not pending before the uninstall, or the connector is still registered 60 seconds later, the run stops before the install with status `RestartNeeded`. The connector then stays uninstalled until you restart the server and run the same command again with `-Connector`, which installs fresh. Until that restart, a rerun is refused when the uninstall asked for it. A restart already pending before the uninstall, and file renames already pending in the connector's folder, bring a warning only.
- **No rollback.** Take a snapshot of the server's virtual machine before the run. The only ways back are the install, or reverting that snapshot, and a snapshot does not restore services deleted in the Access console. Before `YES` a warning says how many connectors will be uninstalled.
- What the uninstall leaves (the folder, its OpenJDK folder, a stale `JAVA_HOME`, `Path` entries) is reported. None of it is deleted, apart from machine `Path` entries whose folder is still missing after the fresh install has ended well (8.6). After a good install the summary names only what is still there.
- A connector already on the installer's version is left alone: that is `-ForceReinstall`. Both switches may be given; each acts on its own case. Over WinRM the sign-in is asked before `YES`, so that each connector is read first.

**`-RemoveJava`** works only with `-ForceUninstallAndReinstall`; alone, it stops the run before anything is contacted. After the connector is uninstalled, it also uninstalls a Java, JRE or OpenJDK program installed inside the connector's own folder, by its product code. A Java installed anywhere else, such as a separate JRE that an earlier version used, is listed and left. When no such program is found, nothing is removed and the connector's OpenJDK folder is checked after the uninstall. If the Java uninstall fails, the run warns and installs anyway. `ROUTE` shows what it found on its `java` line. Section 14.35 is a worked example.

**The state file.** On each connector the install script keeps `%ProgramData%\AccessConnectorUpgradeState\last-change.json`. It records each stage of `-ForceUninstallAndReinstall`, and an upgrade that failed and left no connector installed. A later run reads it to say what the last one left, in `ROUTE` too ("no connector: the last run uninstalled <version> and stopped for a restart ..."), and to refuse an install until the server has restarted when the uninstall asked for one. It holds no secret, account name or host name. It is used only when its folder is locked to Administrators and SYSTEM; otherwise it is ignored, with a warning. The tool does not delete it.

### 8.6 Before YES: recommendations and warnings

**RECOMMENDED.** When a run upgrades, steps or uninstalls a connector, a section `RECOMMENDED - not done by this tool (Access console and server)` follows `ROUTE`. It lists the steps of the upgrade procedure that the tool does not do: move the connector out of the services it runs in the Access console (directory sync hosts, the authentication methods' service hosts, virtual app collections), or suspend its services; take a snapshot before each step; check that another connector serves each service; take a Kerberos Auth connector out of a load balancer pool; write down the order of each list to put it back afterwards. For `-ForceUninstallAndReinstall` it adds the procedure's steps for that route, among them the vendor's step that deletes the connector's services in the console before an uninstall, which the procedure says cannot be undone. These are recommendations only. The tool does no console work and cannot check whether you did them, and it marks them as needing further testing. In the lab one was done with this tool (14.35): the connector's services deleted in the console before the uninstall; after the fresh install the connector came back as one entry with both services. The rest has not been tested with this tool. Decide with your own procedure which to follow.

**On-premises Access.** When a run installs a version above the on-premises limit in `upgrade-paths.psd1` (26.05, for on-premises Access 24.12.x, in the file that ships with 1.7.0), a warning says so: "On-premises Access: this run installs <version>. ... If these connectors serve an on-premises Access appliance, stop at <limit>. This tool cannot tell whether a tenant is on-premises. Connectors of the cloud service are not concerned." In a dry run it says "a real run installs <version>". It never stops a run. For connectors of an on-premises Access appliance, point the group at an installer no higher than the limit. `ROUTE`'s `path` line and Verify's upgrade line mark the limit too.

**The hotfix.** With the data file, the Java4Shell patch in `JavaPatchDir` is applied only to a connector of the current generation that ends the run on a version `Patch` lists, and the health check asks for its flag only then. `-Mode Verify` turns a line yellow for a missing flag only on such a version. On a step, the run that installs the listed version applies it. A run that will not apply a listed patch (no `JavaPatchDir`, or `-SkipJavaPatch`) says so in `ROUTE`, before `YES` ("The path data lists a hotfix for <version>, and this run will not apply it: ...") and in the summary. It is never run on the earlier generation: the vendor script works on the current generation's folder and service names. Without the data file it is applied after every install of the current generation, as before 1.7.0.

**JAVA_HOME.** Before an uninstall or an upgrade, while the services still run, and after an install where a service does not start, the tool's scripts on the connector warn when the machine's `JAVA_HOME`, or a service account's own, may stop a service or make it use another Java: a value that points at a folder with no `bin\java.exe`, or into the connector folder that the change removes or moves, and, before an uninstall, any value a service account has of its own. A service account's own value wins over the machine's, and can be read only while that account's profile is loaded; otherwise the warning says it could not be read. Each warning prints the commands to check and fix it on the connector. These warnings only read: the tool never changes `JAVA_HOME`. They are in the connector's run log and, when still so after the install, in the connector's message in the summary (the run log then says what changed, in a line starting "After the install"). After an install that ended well the install script reads `JAVA_HOME` again: a value that now names the connector's own Java leaves the summary.

**The machine Path.** The connector's installers add `<product folder>\OpenJDK/bin` to the machine `Path` and never remove it, so a connector that moves to the other generation's folder, at a step or by uninstalling and installing fresh, leaves an entry that points at a folder that is gone (seen in the lab on 2026-12-15, beside a bare `/bin` entry of unknown origin). Since 1.7.0, after an install that ended well (exit code 0, 3010 or 1641), on every route, the install script removes from the machine `Path` the entries whose folder does not exist and that name a connector product folder (`Access Connector` or `Workspace ONE Access`), written without a variable (an entry such as `%JAVA_HOME%\bin` stays), and a bare `/bin` or `\bin` when the system drive has no `\bin` folder. Nothing else in the value changes, and its registry kind is kept. It first saves the value as it was, as `MachinePath_<stamp>.txt` in the connector's `Logs` folder (over SSH also in `FleetLogs`), and says each entry it removed: "Removed from the machine Path (its folder does not exist): ...". When the change fails, one warning says so, "Could not change the machine Path: ...", and the run's result does not change; that warning also reaches the connector's message in the summary. Never in a dry run, which only names the entries: "A real run removes from the machine Path (folder does not exist): ...". `result.json` lists them under `PathRemoved`. To put the saved value back, see Troubleshooting, "The machine Path after the install".

**Tested:** built and tested offline. On lab connectors 1.7.0 has read and made dry runs (2026-12-14: `ROUTE` for the refusals of an older connector, for a first step and for uninstalling and installing fresh, with its notes, `RECOMMENDED`, the on-premises warning, the hotfix lines with `-SkipJavaPatch` and the warning for a machine `JAVA_HOME` inside the connector's folder; and the stop before `YES` of a step with `-Parallel`), and on 2026-12-15 it took one connector without Kerberos Auth step by step from 22.09.1.25 to 26.10 in three real runs over SSH: two steps, `RUN AGAIN`, the warning for the machine `JAVA_HOME` before the step across the generations, the hotfix left out at the steps and applied at 26.10. The dry-run words above and the machine `Path` cleanup came after those runs. With them, on 2026-12-15 and 2026-12-16, it uninstalled two connectors on 21.08.0.1 and installed them fresh, at 26.05 and 26.10 (14.35): the warning for the machine `JAVA_HOME` before the uninstall, what the uninstall left, no restart needed, the hotfix after the fresh install, the state file written (`ok`), and the machine `Path` cleanup, which removed the old folder's entry after each install; the dry run of 2026-12-16 showed the start line and the on-premises warning in the dry-run words above (of the one of 2026-12-15, to 26.05, which gets no on-premises warning, only the end of the screen was kept). Not run on a connector: the restart stops, the removal of a Java program by `-RemoveJava` (it found none), the state file read by a later run, the other `JAVA_HOME` warnings, the rest of the dry-run words above (those of a step), most recommendations against the Access console, and the check of the warnings after the install (built on 2026-12-16).

## 9. Kerberos Auth connectors

Three things are different when a connector runs the Kerberos Auth service. The tool handles all three; this section explains what you will see.

**The upgrade runs under a domain admin account.** The vendor set-up step that builds the Kerberos keytab has to query Active Directory. A remote sign-in cannot do that, so the tool starts the work on the connector as a one-time scheduled task under the domain admin account you type. The task removes itself when it ends.

**The keytab is checked.** After the install the tool confirms the keytab holds keys. If `-Mode Verify` ever shows `keytab EMPTY`, run:

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode RepairKeytab -Tenant TENANT1
```

It checks each connector's keytab first and repairs only those whose keytab is empty or missing, under the domain admin account you type; a connector whose keytab holds keys is left as it is, with no task started there (since 1.6.0).

**The certificate is put back.** When an existing connector is upgraded, the vendor installer does not keep your PFX certificate; it makes a self-signed one of its own. The tool puts your PFX certificate back at the end of the upgrade and confirms it is the one being served. That step has run inside one real upgrade so far (tool 1.5.5, 2026-12-09: one Kerberos Auth connector, 26.05 to 26.10, its PFX certificate served afterwards), and `-Mode RepairCertificate`, which uses the same routine, is proven; the put-back of the copied configuration after a failed step has not yet run inside an upgrade. So after each upgrade, look at the certificate on each Kerberos Auth connector's line in `-Mode Verify`: if it shows `SELF-SIGNED by the installer` rather than `ok`, put your certificate back with the command below. It does only that step, and you can run it at any time:

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode RepairCertificate -Tenant TENANT1
```

**Older connectors** (since 1.7.0). Both repair modes refuse a connector of the earlier generation, `Workspace ONE Access Connector`, and say why: they repair the current generation only. `-ForceUninstallAndReinstall` refuses a Kerberos Auth connector whose fleet entry has no `Pfx`, and on a step below the group's installer the tool may not be able to put the PFX certificate back until the last step (section 8.5).

## 10. Clean install on a new server

A clean install uses the same command as an upgrade. When the tool finds no connector on a server it reports "No connector services are registered on this server yet" and carries on with a fresh installation. Since 1.7.0 a server where it finds connector services but no connector product, or a connector-like product it does not know, is refused instead, with nothing touched (section 7.3).

1. Build the server to Omnissa's requirements for the connector version, and join it to the domain if it will run Kerberos Auth or Virtual App.
2. Stand up SSH on it (section 4), or confirm WinRM answers (section 5).
3. Add the server to a tenant's `Connectors` list in the fleet file.
4. Run the dry run, then the real run, with `-Connector` to act on that server only:

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun `
    -Connector connector3.example.local

./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 `
    -Connector connector3.example.local
```

To wipe and reinstall a connector that is already on the version you want, add `-ForceReinstall` to the same commands. The tool uninstalls the connector, then installs it fresh with the settings in the fleet file. This is also how you remove a service from a connector (section 11). For a connector on an older version, `-ForceUninstallAndReinstall` uninstalls it and installs the group's installer fresh (section 8.5).

## 11. Choose which services are installed

Services are chosen per **connector group**. A connector group is one entry in the fleet file's `Tenants` list: a `Name`, the settings for those connectors, and the list of connectors they apply to. A group can hold one connector or many.

Set `Services` in the group's entry. Use any combination of these four names, separated by commas:

| Name | Service |
|---|---|
| `DirectorySyncService` | Directory Sync |
| `UserAuthService` | User Auth |
| `KerberosAuthService` | Kerberos Auth (needs `Pfx`, `ServiceAccount` and a domain admin at run time) |
| `VirtualAppService` | Virtual App (needs `ServiceAccount`) |

### 11.1 The same services on every connector of a tenant

One group for the tenant. This is the usual case, and the example in section 7.

### 11.2 Different services for a group of connectors

Make one group per set of services. Groups that belong to the same Access tenant share the same `ConfigFile`; each group needs its own `Name` (letter case does not count). A fleet file with two groups of one `Name` is refused before the plan (since 1.6.0).

```
@{
  Name       = 'TENANT1-KERB'
  ConfigFile = 'Configs\tenant1-es-config.json'
  Services   = 'DirectorySyncService,UserAuthService,KerberosAuthService'
  Pfx        = 'ChildCerts\connector.example.local.pfx'
  # ... Installer, ServiceAccount and the other settings ...
  Connectors = @(
    @{ Host = 'connector1.example.local' }
    @{ Host = 'connector2.example.local' }
  )
}

@{
  Name       = 'TENANT1-SYNC'
  ConfigFile = 'Configs\tenant1-es-config.json'
  Services   = 'DirectorySyncService,UserAuthService'
  # ... Installer and the other settings; no Pfx, no ServiceAccount ...
  Connectors = @(
    @{ Host = 'connector3.example.local' }
    @{ Host = 'connector4.example.local' }
  )
}
```

Run a group by its name:

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1-SYNC -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1-SYNC
```

### 11.3 Different services for a single connector

The same thing with one connector in the group:

```
@{
  Name       = 'TENANT1-CONN5'
  ConfigFile = 'Configs\tenant1-es-config.json'
  Services   = 'DirectorySyncService'
  # ... Installer and the other settings ...
  Connectors = @( @{ Host = 'connector5.example.local' } )
}
```

List each connector in one group only. A run that selects two groups listing the same connector stops before it contacts anything (since 1.5.3; `-Mode Verify` only notes it).

`-Connector` is different: it limits a run to the servers you name, but each server still gets the services of the group it is listed in.

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1-KERB `
    -Connector connector2.example.local
```

### 11.4 Things to know about groups

- Connectors are done one at a time inside a group, and groups run one after another. So a plain run never has two connectors down at once, even when two groups belong to the same Access tenant.
- `-ParallelTenants` runs groups side by side. Do not use it across two groups of the same Access tenant unless you accept one connector from each being down together.
- A run that names no group (`-Tenant` left out) does every group in the fleet file, top to bottom.
- `-Mode RepairKeytab` and `-Mode RepairCertificate` leave out groups that do not install Kerberos Auth, and say so.

### 11.5 Change the services on a connector that is already installed

Move the connector to a group with the services you want (or change that group's `Services`), then run with `-ForceReinstall`:

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1-SYNC -ForceReinstall `
    -Connector connector3.example.local
```

The tool uninstalls the connector and installs it fresh with the new set. The vendor installer cannot add or remove a service silently on an installed connector, so a clean reinstall is the supported automated route. If you removed Kerberos Auth, disable the Active Directory user account named after that connector afterwards; the vendor set-up created it.

## 12. After the run

| Where | What |
|---|---|
| Screen | A line per connector and a summary grouped by tenant |
| `FleetDeploy\FleetLogs\ConnectorUpgrade_<date>_<time>.csv` | Tenant, connector, status, version before and after, exit codes |
| `FleetDeploy\FleetLogs\<tenant>_<connector>_<date>_<time>\` | That connector's logs (SSH mode) |
| `C:\ProgramData\AccessConnectorUpdate\Logs` on the connector | The same logs at the source |
| `%ProgramData%\AccessConnectorUpgradeState\last-change.json` on the connector | Since 1.7.0: what the last `-ForceUninstallAndReinstall`, or an upgrade that left no connector installed, did there (section 8.5) |
| `MachinePath_<stamp>.txt` in the connector's logs | Since 1.7.0: the machine `Path` as it was before the install script removed entries from it (section 8.6) |
| `-AuditLog <path>` | One appended line per run: who ran what, with which accounts, and the outcome |
| `-ErrorLog <path>` | The detail of each failure |

The exit code is 0 when every selected connector succeeded and 1 otherwise, so a scheduler can tell. `-Mode Verify` ends with 1 when a connector could not be read or has a red line (14.26).

| Status | Meaning |
|---|---|
| `Success` | Installed and healthy. With `RUN AGAIN` in its message, it took an in-between step: run the same command again for the next one (section 8.5) |
| `DryRunPassed` / `DryRunFailed` | Result of the pre-flight checks; nothing installed |
| `Blocked` | Refused before anything was changed; the message says why (since 1.7.0 also a connector with no listed direct upgrade, and the other refusals of section 7.3 and 8.5) |
| `RestartNeeded` | Since 1.7.0: `-ForceUninstallAndReinstall` uninstalled the connector and the server needs a restart; nothing was installed. Restart it, then run the same command again with `-Connector` (section 8.5) |
| `Failed` | The install script ended with an error: the installer failed, or a check stopped it (read `AccessConnector_Audit_*.log` in the connector's logs). Services that were running before are started again |
| `Unhealthy` | Installed, but a check afterwards did not pass; the message says which |
| `Skipped` | Not attempted because an earlier connector failed |
| `Error` | The tool could not reach the connector, the connector refused the WinRM sign-in, the task could not be started under the account given, or no result came back |

## 13. If something goes wrong

| What you see | What to do |
|---|---|
| "... is not digitally signed. You cannot run this script on the current system" | Windows blocked the scripts of a downloaded ZIP. Unblock them (section 6), or start PowerShell as `pwsh -ExecutionPolicy Bypass`. |
| `ssh ... Permission denied` or a password prompt in your own test | The key is not accepted, or the account does not exist on that server (SSH gives the same answer). Check the account name, then recheck section 4.4 and the `icacls` line. |
| "The SSH sign-in check failed on ... connector(s)" | The run stopped before it asked anything; nothing was changed. The line above it, one per connector, says why, with a hint when SSH's reason suggests one (next rows). Fix the sign-in, or leave those connectors out: the message names the others for `-Connector`. |
| "cannot reach <host> over SSH: ... Permission denied (publickey)" | The connector refused the sign-in: the account does not exist there, or its key was not accepted, and SSH does not say which. Check the account name first (`SshUser` in the fleet file, or `-SshUser`): an `Invalid user` event in the connector's `OpenSSH/Operational` event log means it does not exist. Then the key: name it with `-SshKey`, or add it to the SSH settings file (section 4.7). The hint ends with `Test by hand:` and the command to copy, such as `ssh administrator@<host> hostname` (section 4.6). |
| "cannot reach <host> over SSH: ... Host key verification failed" | The connector's host key has changed (a rebuilt server, say). Remove the old one with `ssh-keygen -R <host>`, then connect once by hand and check the new one (section 4.6). |
| "cannot reach <host> over SSH: ... Connection timed out" (or refused, or no route to host) | Port 22 is not reachable from the admin machine: a firewall, or OpenSSH Server not running (sections 4.1, 4.2). When the connector answers ping and sshd is running, look at its endpoint-protection product: one with a firewall of its own can drop port 22 without a trace in Windows Firewall. Add an inbound rule there for `C:\Windows\System32\OpenSSH\sshd.exe`. A name that does not resolve says "Could not resolve hostname". |
| "cannot reach <host> over SSH: ... Too many authentication failures" | ssh offered several keys, from an agent say, and the connector stopped before the right one. Name the key with `-SshKey`, and add `IdentitiesOnly yes` to the SSH settings file (section 4.7). |
| "signed in to <host> over SSH, but could not prepare C:\ProgramData\AccessConnectorUpdate" (before 1.5.3 "could not create"; or, from the sign-in check, "could not run Windows PowerShell there") | SSH works, but the account is not an administrator on that connector, or Windows PowerShell did not start there; the message ends with the connector's own error. Use an account in its local Administrators group. When the message names items "owned by an account other than ..." or links, the staging folder was refused; see the next row. |
| "could not prepare C:\ProgramData\AccessConnectorUpdate ...: items in it are owned by ...", "... it holds links ..." or "... it was replaced by a link ..." (over SSH or WinRM, since 1.5.3; a refusal not yet seen on a connector) | Another account may have changed what is in the staging folder, so nothing was copied (Security). Rename the folder or delete it, keeping a copy of its `KeytabBackup` and `CertBackup` folders if you need them, and stage again: the tool makes it anew. Troubleshooting has the details. |
| "Could not sign in to <host> over WinRM as <account>" | The connector refused the account: a wrong name or password, an account that is locked out or disabled, or not an administrator there. An account that does not exist can show as error `0x8009030e`, "A specified logon session does not exist" (counted as a refusal since 1.5.2). That group stops there, and the whole run unless `-ContinueOtherTenants`, in a dry run too. Retype it as `DOMAIN\name`. |
| "[note] -Mode WinRM: <group> has Kerberos Auth Service. WinRM may not be able to sign in to its connectors by name (0x80090322) ..." | A WinRM run selects a group with Kerberos Auth. Said before anything is asked; it stops nothing. If the run then gives the message in the next row for that group's connectors, use `-Mode SSH` for that group, or Microsoft's `spn_prefix` value (section 5.2). |
| "WinRM could not sign in to <host> by its name (0x80090322, wrong principal)" | Likely cause: the connector's group has Kerberos Auth, whose set-up gives the name WinRM asks for, `HTTP/<host>`, to an Active Directory account of its own (section 5.2). To check, run `setspn -Q HTTP/<host>` on a domain machine: it names the account that holds the name. Nothing was changed there, and no account or password was refused. Upgrade that group with `-Mode SSH`, or set Microsoft's `spn_prefix` value on the admin machine and run it over WinRM again, a dry run first (section 5.2; proven for dry runs only). |
| "Files this run needs are missing" | A file named in the fleet file is not in the staging folder. The message lists each one, and names another copy of the folder if one has them. |
| "[note] No path data file beside this script (upgrade-paths.psd1): ..." | `upgrade-paths.psd1` is not in `FleetDeploy` beside the scripts, so no upgrade path is checked. Copy it there from the same release (section 6, 7.3). `-ForceUninstallAndReinstall` and `StepInstallers` need it: without it they stop the run, "... needs the path data file upgrade-paths.psd1 beside this script. Nothing was contacted." |
| "The path data file ... could not be read" or "... is not valid. Nothing was contacted" | `upgrade-paths.psd1` was changed and now has a fault, which the message names. Correct it, or take the copy of the release (7.3). |
| `NOT DONE AS THE RUN STANDS` on a `route` line of `ROUTE`, or `Blocked` with "there is no listed direct upgrade from ... to ... in the path data" | The connector's version has no listed direct upgrade to its group's installer. Upgrade it step by step, or uninstall it and install fresh (section 8.5, 14.34, 14.35). Leave it out with `-Connector` meanwhile. "no step path is known from ...": only the second way is offered. |
| `Success` with "RUN AGAIN: this connector is on ... Next step: ..." | An in-between step worked. Check the connector (Verify, the Access console), then run the same command again (section 8.5). |
| `RestartNeeded`, or "the last run uninstalled the connector and stopped for a restart ..., and the server has not restarted since" | The uninstall of `-ForceUninstallAndReinstall` needs a restart; no connector is installed on that server. Restart it, then run the same command again with `-Connector` (section 8.5). |
| "STOP  -ForceUninstallAndReinstall: <n> connectors of one Access tenant would be uninstalled in one run ..." | Only one connector of an Access tenant is uninstalled per run. Name one with `-Connector`; add it back and verify it before the next (section 8.5). |
| `Blocked` with "... is another product (the legacy family) ...", "a connector-like product this tool does not know is installed ..." or "no connector product is registered, but connector services still are ..." | The tool does not upgrade or install over that server (section 7.3). For services left over, restart the server if an uninstall asked for it; if they stay, remove them by hand. |
| "a Kerberos Auth connector is not uninstalled and installed fresh without a PFX ...", "the fleet entry's Services leave out ..." or "... does not state EnableFips ..." | `-ForceUninstallAndReinstall` refused that connector, with nothing touched, because the fresh install would differ from it. Add `Pfx`, the missing services or `EnableFips` to the fleet entry (section 8.5). |
| "On-premises Access: this run installs ..." (in a dry run "... a real run installs ...") | The run installs a version above the on-premises limit in `upgrade-paths.psd1`. If the connectors serve an on-premises Access appliance, point the group at an installer no higher than the limit. It stops nothing (section 8.6). |
| "JAVA_HOME of the service account ... is ..." or "The machine JAVA_HOME is ..." | A `JAVA_HOME` may stop a connector service. Check and fix it on the connector with the commands printed under the warning; the tool never changes it (section 8.6). |
| "Removed from the machine Path (its folder does not exist): ..." | Since 1.7.0, after an install that ended well, an entry of the machine `Path` that pointed at a connector folder that is gone, or a bare `/bin`, was removed. The value before is saved in `MachinePath_<stamp>.txt` (section 8.6). Nothing to do. |
| "Could not change the machine Path: ..." | The removal above failed; the entries are left as they are and the run's result is unchanged. The line is also in the connector's message in the summary. See Troubleshooting, "The machine Path after the install". |
| "After the install: ..." | Since 1.7.0, after an install that ended well, the install script checks again what it warned of before the install (`JAVA_HOME`, what an uninstall left). An `OK` line: put right, and left out of the summary; nothing to do. A `WARN` line: still so, and in the summary; check it with the commands printed under it (section 8.6, and Troubleshooting, "The warnings checked again after the install"). |
| "A REAL RUN OF THIS COMMAND REACHES <step>, NOT <target>. Run it without -DryRun, then again for <next>." after a dry run's summary | Since 1.7.0: the dry run of a step passed and installed nothing. Run the same command without `-DryRun` to take that step (section 8.5). |
| "Install-AccessConnector.ps1 in ... is from an earlier release ..." | The connector got the job of a newer tool with an older install script. Stage the `Silent Install` folder of the same release as the `FleetDeploy` scripts. |
| `DryRunFailed` | Read the lines above it: a wrong PFX or service account password, an invalid configuration file, an event-log policy that refuses the run (14.32), a newer version installed, or a FIPS mode that differs. Nothing was changed. Since 1.6.0 the dry run goes on to the other connectors after it, unless the domain refused the service account. |
| "The dry run failed on <host>, but no account was refused there, so it goes on: ..." | Since 1.6.0 a dry run tries every selected connector after one fails for a reason of its own; each gets its own result. Read that connector's lines. |
| "Stopping: ..." | A connector's failure stopped connectors not yet started: in any run when an account or password was refused (the WinRM sign-in, the domain admin task, the service account), and in a real run at any failure. The line names the cause and how many were left untried; they show `Skipped` in the summary. Fix what it names, then run again. |
| "Could not start the task as ..." | The domain admin account name or password was wrong, and Windows refused the task. Nothing was changed. When the message goes on with a reason of that connector's own, such as "a task named AccessConnectorUpgrade-RunAs is already running", no account was tried: since 1.6.0 a dry run goes on to the other connectors after it, while a real run stops there as before, as for a refused account (with `-Parallel` or `-ParallelTenants` too). (Since 1.5.3, when it goes on "could not lock ... to Administrators and SYSTEM", the helper refused the staging folder just before the task: see the rows on the staging folder above.) |
| "Not scheduled: ... is not a domain account" from `-Schedule` on the connector | The job has Kerberos Auth, so it must run as a domain admin. Give the account as `DOMAIN\user` at the prompt, or with `-RunAsUser` (14.8). Nothing was written. |
| "cannot query Active Directory" | A Kerberos connector was run without a domain admin account. Run it again and give the account at the prompt. |
| `keytab EMPTY` in Verify | Run `-Mode RepairKeytab`. |
| Certificate shown as `SELF-SIGNED by the installer` | Run `-Mode RepairCertificate`. |
| "writes PowerShell command parameters to its event log" | The server's module logging policy would record the passwords. Turn it off for that server while the run happens. Where it cannot be turned off, see 14.32. |
| "writes the command line of every new process to its Security event log" | The server's policy `Include command line in process creation events` would record the passwords, which the vendor installer gets on its command line. Turn it off for that server while the run happens. Where it cannot be turned off, see 14.32. |
| An SSH session ended while PowerShell 7 was being upgraded, or `Install-PowerShell7.ps1` says "This run is inside an SSH session" | Upgrading PowerShell 7 over SSH ends the session when the OpenSSH default shell is pwsh, and can stop the install half-way. So the script refuses to install over SSH; `-CheckOnly` still works there. Run it at the console, by Remote Desktop or over WinRM. The tool itself is not affected: it starts Windows PowerShell by name. |
| Installing OpenSSH Server (`Add-WindowsCapability`) seems to hang | On Windows 10 and 11 it can take more than an hour; on a server it is usually quick. Let it finish, and do not restart meanwhile: a restart stops the install. With no internet access, use `-Source` (14.6). |
| sshd does not start, or stops at once; `sshd -T` or `sshd.exe -ddd` says "no hostkeys available", and the event logs show nothing | The host key files have permissions that sshd refuses. After an `ssh-keygen -A` typed in an elevated window, they can hold an entry for that admin account which `icacls /inheritance:r` does not remove. (Not elevated, `ssh-keygen -A` fails without a message.) For each `C:\ProgramData\ssh\ssh_host_*_key` file: `icacls <file> /setowner "NT AUTHORITY\SYSTEM"`, then `icacls <file> /remove "<that account>"`, then `icacls <file> /inheritance:r /grant SYSTEM:F /grant Administrators:F`; then `Restart-Service sshd`. `Install-OpenSSHServer.ps1` makes the same repair. |
| `Install-OpenSSHServer.ps1` stops with "C:\ProgramData\ssh is not safe to use: ..." | An account other than SYSTEM, Administrators or TrustedInstaller owns that folder or may change it, or the folder is a link. sshd trusts the key file and `sshd_config` in it, so the script writes nothing there, no default log either. Follow `Install-OpenSSHServer.ps1 -Help` (NOTES, Folder), elevated, at the console or over Remote Desktop: stop sshd, rename the folder aside (`ren C:\ProgramData\ssh ssh.untrusted`), run the script again at once, which makes a new folder as sshd makes it (new host keys are made when it starts sshd: update `known_hosts`), then take from the renamed folder only settings and keys you have checked, as text, and leave its host keys there. |
| `Install-OpenSSHServer.ps1` says "NOT in force: Windows Firewall is off ..." (version 1.0.5) | Windows Firewall is off for those profiles, so no rule limits port 22 on networks of that type, whatever `-AllowFrom` says. The rule is set and takes effect once the firewall is on, so the run can still end SUCCESS, with a warning. Turn the firewall on for the profiles in use once its rules let in everything else the server needs, or limit port 22 in another firewall (section 4.2, and the Troubleshooting guide). |
| The `Install-PowerShell7.cmd` window stays open for a minute after it has finished, or a console that started it does not come back (version 1.0.3) | After a success the launcher keeps a window of its own open for up to 60 seconds, so that the result can be read: press a key to close it. A console or a script that starts it without arguments and without administrator rights waits until the elevated window closes, and then gets its exit code. In a script or a scheduled task, start `Install-PowerShell7.ps1` itself (the Troubleshooting guide). |
| A connector has no sshd after `Deploy-OpenSSH-GPO.ps1` | The startup script runs only while a computer starts: restart it (`gpupdate` alone does not run it). Then, elevated on that connector, `gpresult /r /scope computer` must list the GPO under Applied Group Policy Objects (Implementation Guide, section 4). |

More cases are in `docs/Troubleshooting.md`.

## 14. Use cases

Every site is different: the network between the admin machine and the connectors, the domains, how many tenants and connectors there are, and how changes are run. This section gives worked examples. Each one starts from a set-up (**You have**) and a goal (**You want**), gives the steps with the commands, then what to watch out for. **Tested** says what real runs have proven for that route and what is only built. Most of those runs used earlier versions of the tool; `docs/Validation-Record.md` has the full record.

Find the cases closest to yours in the tables below. Several can apply at once: connectors in a DMZ (14.4) that run Kerberos Auth behind a load balancer (14.11), for example. Commands are typed at the `pwsh` prompt in the `FleetDeploy` folder, as in section 8, unless a step says to run them on the connector.

**Reaching the connectors**

| You have | You want | See |
|---|---|---|
| A choice of computers to run the tool from | The one that needs least set-up | 14.1 |
| A policy that forbids SSH on the servers | Upgrades over WinRM, knowing what you lose | 14.2 |
| SSH on some connectors, only WinRM on others | Each server done over the route it allows | 14.3 |
| Connectors in a DMZ or another network segment | Only what the tool needs opened in the firewall | 14.4 |
| Connectors reachable only through a jump host | To run the tool from your own machine | 14.5 |
| Connectors with no internet access | To prepare and upgrade them without downloads | 14.6 |
| Connectors that reach the internet through a web proxy | The proxy set on every install and upgrade | 14.7 |
| Short access to the connectors, or a night window with nobody at the keyboard | The upgrade to run on each server by itself | 14.8 |

**Domains, accounts and certificates**

| You have | You want | See |
|---|---|---|
| Two forests with no trust, one admin machine | Both looked after without mixing files or accounts | 14.9 |
| A Windows admin machine in each forest | The right fleet file chosen without typing its name | 14.10 |
| Kerberos Auth connectors behind a load balancer | One certificate that passes the checks on every connector | 14.11 |
| Kerberos Auth on only some connectors of a tenant | The Kerberos extras only where they are needed | 14.12 |
| A rule against signing in as the built-in administrator | The tool to use another administrator account | 14.13 |
| A rule that the domain admin password is typed only on the server | The upgrade without giving the tool that account | 14.14 |
| A connector server that is not in the domain | To install and upgrade it with the same tool | 14.15 |

**Kinds of deployment**

| You have | You want | See |
|---|---|---|
| Connectors already installed, never run with this tool | A fleet file from what is installed, then the first upgrade | 14.16 |
| A new tenant and new servers, nothing installed | Every connector installed fresh | 14.17 |
| A fleet file in use, and a new connector version | The routine upgrade to that version | 14.18 |
| Many tenants and a short change window | Tenants done side by side, knowing the risk | 14.19 |
| A tenant with only one connector | The downtime known, and a way back | 14.20 |
| A new server, for more capacity or to replace an old one | It installed with its group's settings, the old one retired | 14.21 |
| A connector on the right version that is broken, or needs other services | It reinstalled fresh | 14.22 |
| Groups that must stay on different versions for a while | Each group on its own installer, with the Java4Shell patch where needed | 14.23 |
| FIPS mode, other ports or another install folder | Those settings kept, or changed safely | 14.24 |
| An upgrade that failed, or a version you want to back out of | To know the state, then fix it or go back | 14.25 |
| Connectors on older versions, perhaps of the earlier generation | To see what a run will do on each before anything changes | 14.33 |
| An older connector with no supported direct upgrade | It upgraded in place, one listed version per run | 14.34 |
| An older connector you would rather not take through each version | It uninstalled and the new version installed fresh | 14.35 |

**Running it day to day**

| You have | You want | See |
|---|---|---|
| Connectors to report on | Their state, once or every night, with nothing installed | 14.26 |
| The fleet kept in Excel | To change it and import it again | 14.27 |
| A change process that asks for a record | The evidence, from the tool's own files | 14.28 |
| A Kerberos Auth connector upgraded by hand, and Kerberos sign-in broken | It working again without a reinstall | 14.29 |
| A Kerberos certificate that is about to expire | The renewed one on every connector | 14.30 |
| Several admins and one staging folder | Nobody in another's way, and the tool updated for everyone | 14.31 |
| Connectors hardened to a security baseline that records process command lines | The upgrade, with the passwords kept out of the event logs, or knowingly in them | 14.32 |

### 14.1 Choosing the admin machine

**You have:** a Mac, a Linux machine, a Windows PC or server, or one of the connector servers, any of which could run the tool.

**You want:** the machine that needs the least set-up and has the most testing behind it.

1. Pick a machine that reaches every connector on TCP port 22 (SSH). A Windows machine can use TCP port 5985 (WinRM) instead (14.2). The tool connects only to the connectors and reads the staging folder. It downloads nothing, so the admin machine needs no internet access.
2. Install PowerShell 7 on it (quick start, step 1). On Windows, `Prerequisites\Install-PowerShell7.cmd` installs or updates it; on a Mac, `Prerequisites/install-powershell7-macos.sh`. Run either again at any time to update it: they change nothing when it is current. Without internet access, see 14.6.
3. For SSH, check that the SSH client is there. macOS has it, and on Linux it is the OpenSSH client package. On Windows it is the optional feature OpenSSH Client, which the second command adds in an elevated Windows PowerShell window:

```
Get-Command ssh, scp
Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0
```

4. Put the staging folder where this machine can read it: on its own disk, or on a file share it has mounted. The connectors never read it; every file is copied to them (section 6).
5. Set up key sign-in (section 4) and test one connector by hand (section 4.6). Once the fleet file is written (section 7), check that the tool reaches every connector in it:

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify
```

**Watch out:**

- A connector server can be the admin machine once PowerShell 7 is installed on it. Install or update it there at the console or by Remote Desktop: `Install-PowerShell7.ps1` refuses to run over SSH (section 13). If that server is also in the fleet file, the tool reaches it through its own SSH server, like any other connector. That has not been tried: do that connector last, on its own with `-Connector`, or from another machine.
- On Linux, the message that names another copy of the staging folder finds only copies listed as full paths under `StagingFolders` in the fleet file. On macOS it also looks under `/Volumes`, and on Windows on every drive.

**Tested:** every SSH mode, from a Mac. WinRM upgrades, from a Windows machine, of connectors without Kerberos Auth; for connectors with Kerberos Auth, SSH works, and WinRM has passed dry runs with Microsoft's `spn_prefix` value set on the admin machine (section 5.2). Not yet proven: the SSH modes from a Windows or Linux admin machine, and a connector server running the tool against itself. Of the PowerShell 7 scripts in `Prerequisites`, the Mac one, 2.1.2 (the version that ships), upgraded PowerShell 7 on a Mac on 2026-12-10. The Windows one has not installed PowerShell 7 yet: version 1.0.0 stopped at the release lookup that 1.0.1 fixes; 1.0.1, through `Install-PowerShell7.cmd` under Windows PowerShell 5.1, found the release with `-CheckOnly` and ended with exit code 0; and 1.0.2 ran on a Windows admin machine that already had the newest PowerShell 7 with an MSI, and changed nothing; 1.0.3, which ships with 1.6.0 and changes when the launcher waits and what it returns, has not yet run on Windows (Validation Record).

### 14.2 SSH is not allowed on the connector servers

**You have:** a Windows admin machine, connectors that are domain members with PowerShell remoting (WinRM) on, which is the Windows Server default, and a policy that forbids OpenSSH Server on them.

**You want:** to upgrade and clean install them without SSH, and to know what you give up.

1. Install PowerShell 7 on the admin machine. WinRM mode needs no SSH client, key or OpenSSH Server (section 5).
2. Check that each connector answers on TCP port 5985. If it does not, run `Enable-PSRemoting -Force` in an elevated PowerShell window on that connector.

```
Test-WSMan connector1.example.local
```

3. Write the fleet file by hand or from the spreadsheet template (section 7 or 7.1). Discover cannot read the connectors for you, because it needs SSH.
4. Rehearse, then run, one tenant at a time. After the passwords, the tool asks for the sign-in to that tenant's connectors, headed "Domain admin sign-in for tenant TENANT1 connectors". For a group without Kerberos Auth, a domain account that is an administrator on the connectors is enough. For a Kerberos Auth group it must be a domain admin, because the upgrade runs under it; but in testing WinRM signed in to Kerberos Auth connectors only with Microsoft's `spn_prefix` value set on the admin machine, and that route has passed dry runs only (section 5.2). Otherwise allow SSH on those servers (14.3).

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode WinRM -Tenant TENANT1 -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -Mode WinRM -Tenant TENANT1
```

5. Check the result in the summary and in the CSV file in `FleetDeploy\FleetLogs`. There is no `-Mode Verify` without SSH.

**Watch out:**

- Without SSH you lose Verify, Discover, Stage, both repair modes and the copy of each connector's logs (section 5.1). To keep the repair modes for Kerberos Auth, allow SSH on those servers only (14.3).
- The tool has no setting for WinRM over HTTPS (port 5986): it always uses port 5985. PowerShell remoting still encrypts what it carries, the passwords included.
- The tool changes no WinRM setting on the admin machine. A server outside the domain, or one named by its IP address, needs Windows' own remoting settings (such as TrustedHosts), which the tool neither sets nor checks.
- To type the sign-in once for every tenant instead of once per tenant, add `-Credential (Get-Credential)`.
- A sign-in that a connector refuses ("Could not sign in to <host> over WinRM as ...") stops the run at that connector, in a dry run too, so a wrong password is not tried on every connector (section 13).
- For each group with Kerberos Auth, the run says in a note, before anything is asked, that WinRM may not be able to sign in to its connectors (section 5.2). The note stops nothing.
- Microsoft's `spn_prefix` value applies to the whole admin machine: every user and program that uses WinRM from it then asks for `WSMAN/<name>` (Troubleshooting, "0x80090322 on a Kerberos Auth connector").

**Tested:** WinRM upgrades of three connectors without Kerberos Auth, one at a time, and a WinRM dry run of three connectors without Kerberos Auth with version 1.5.1 (`DryRunPassed`, the operator's report). With version 1.5.2, a WinRM dry run with an account that does not exist stopped at the first connector (`0x8009030e`) and did not try the other two; 1.5.1 had tried every connector. With version 1.5.5, a WinRM dry run of three connectors without Kerberos Auth passed (`DryRunPassed`), and one of a group of two Kerberos Auth connectors failed on both with `0x80090322` before anything was changed (section 5.2); with Microsoft's `spn_prefix` value set on the admin machine, WinRM dry runs passed on both groups, every sign-in made with Kerberos. With version 1.5.6, a WinRM dry run of the Kerberos Auth group without the value named the cause on both connectors, and one with an account that does not exist stopped at the first connector. Not yet proven: a real WinRM upgrade with version 1.4.0 of the tool or later, one of a Kerberos Auth connector with the value set, and the stop at the first connector for a wrong password for a real account.

### 14.3 Some connectors allow SSH, others only WinRM

**You have:** OpenSSH Server allowed on some connectors (for example the ones that run Kerberos Auth) but not on others, and a Windows admin machine with PowerShell 7 and the SSH client.

**You want:** one fleet file, each server upgraded over the route it allows, and the report and repair modes where SSH is open.

1. `-Mode` sets the route for a whole run; the fleet file has no route setting per connector. So put the WinRM-only connectors in a connector group of their own, with the same `ConfigFile` as the rest of their tenant and a `Name` of its own (section 11.2):

```
@{
  # no SSH on these servers: run this group with -Mode WinRM
  Name       = 'TENANT1-WINRM'
  ConfigFile = 'Configs\tenant1-es-config.json'
  Services   = 'DirectorySyncService,UserAuthService'
  # ... Installer and the other settings ...
  Connectors = @( @{ Host = 'connector3.example.local' } )
}
```

2. Rehearse and run each group by name, one after the other. Never run the two at the same time: they serve one tenant.

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1
./Invoke-AccessConnectorUpgrade.ps1 -Mode WinRM -Tenant TENANT1-WINRM -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -Mode WinRM -Tenant TENANT1-WINRM
```

3. Afterwards, Verify the SSH group (`-Mode Verify -Tenant TENANT1`). For the WinRM group, read its summary.

**Watch out:**

- Always name the group with `-Tenant`. An SSH run of every group stops at its sign-in check, before it asks anything, because the WinRM-only connectors do not answer over SSH ("cannot reach ... over SSH"). A WinRM run of every group would also take the SSH group's Kerberos Auth connectors over WinRM, which in testing worked only with Microsoft's `spn_prefix` value on the admin machine, and for dry runs only (section 5.2).
- The repair modes reach only the SSH group.
- SSH modes from a Windows admin machine are not yet proven. The proven pair is a Mac for the SSH group and a Windows machine for the WinRM group; both can work from one staging folder on a share.

**Tested:** each route on its own (14.1, 14.2). Not yet run: both routes for one fleet file.

### 14.4 Connectors in a DMZ or another network segment

**You have:** the admin machine and the staging folder on the internal network, and connectors in a DMZ (a network zone between the internal network and the internet) or in another server segment, with a firewall between them.

**You want:** to open only what the tool needs, and to know what the connectors need for themselves.

1. Allow one port from the admin machine, or your management subnet, to each connector: TCP 22 for SSH, or TCP 5985 for WinRM. Everything the tool does goes over that port: its commands, the file copies and, over SSH, the logs it brings back. It needs no file share, ping or other port to the connectors.
2. On each connector, limit SSH to that network. The rule that OpenSSH Server creates lets port 22 in from any address, and a narrower rule added beside it limits nothing, so change the existing rule (section 4.2). Make sure the admin machine is inside the network you name, or the tool is shut out too.

```
Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP*' |
    Set-NetFirewallRule -RemoteAddress 10.0.0.0/24
```

`Install-OpenSSHServer.ps1 -AllowFrom 10.0.0.0/24` does the same as part of its run (section 4, the quick way), and names any other enabled rule that still lets port 22 in from any address. Through Group Policy, `Deploy-OpenSSH-GPO.ps1` refuses to run without `-AllowFrom` (unless `-AllowFromAnyAddress` is given) and passes it on to every connector in the OU.

3. If SSH listens on another port, put that in the SSH settings file on the admin machine (section 4.7). The fleet file has no place for a port:

```
Host *.example.local
    Port 2222
    IdentityFile ~/.ssh/connector_ed25519
```

4. Connect once by hand to check each host key (section 4.6), then run Verify.
5. Make sure the connectors' own paths are open. The tool tests none of them, except that for Kerberos Auth it checks that the sign-in can query Active Directory. They are: out to the Access tenant, directly or through a web proxy (14.7); to the syslog server, if `Syslog` is set; to Active Directory and the other servers your connector services use, as Omnissa documents; and, for Kerberos Auth, in from users' browsers to each connector by its own name, on port 443 or the `KerberosAuthPort` you set.

**Watch out:**

- The health pages and the Kerberos certificate are checked on the connector itself, so they need no rule from the admin machine.
- When a connection fails, the message gives SSH's own reason, and a hint for the usual ones. "Connection timed out" or "No route to host" means that the firewall does not let the port through from the admin machine.
- The tool trusts a connector's host key the first time it sees one, so check each one by hand before the first run.
- The rule limits nothing where Windows Firewall is off: where it is off for a profile, no rule is in force on networks of that type, the limit of `-AllowFrom` included (section 4.2). `Install-OpenSSHServer.ps1` 1.0.5 says so, with a warning when `-AllowFrom` was given and `NOT in force` in its Firewall row and its audit line, and does not turn the firewall on.
- Two other firewalls can overrule the rule. When Group Policy manages a firewall profile and ignores local rules, set the limit in that policy; `Install-OpenSSHServer.ps1` says so when it sees this. An endpoint-protection product's own firewall can drop port 22 while ping still answers (section 13).
- Each SSH connection must open within 15 seconds. The tool sends a keep-alive every 30 seconds, which keeps a long upgrade open through a firewall that drops idle connections.

**Tested:** SSH and WinRM in the lab. `Deploy-OpenSSH-GPO.ps1` with three `-AllowFrom` networks against one OU, applied on two restarted servers that already had OpenSSH Server; their firewall rules were not checked. `Install-OpenSSHServer.ps1` 1.0.2 with `-AllowFrom` one address, run by hand, limited the rule on a first install before sshd first started (firewall events, and port 22 answered the allowed address). On 2026-12-12, on that server, where Windows Firewall is on for all three profiles, port 22 answered the allowed address and not a second address of the same admin machine, which reached two other ports of the server: the limit keeps another address out. On the lab's connectors Windows Firewall is off, so no limit is in force there; version 1.0.5, which says so, has not yet run on a server. No run is recorded across a DMZ firewall or with SSH on another port. The tool passes no port or settings file to `ssh`, so the port comes from OpenSSH's own settings file.

### 14.5 Connectors reachable only through a jump host

**You have:** a jump host (a server you sign in to first, which can reach the connectors when your admin machine cannot), reached with SSH.

**You want:** to run the tool from your own machine, through the jump host.

1. Make sure you can sign in to the jump host with a key and no prompt, with the key loaded in your SSH agent (section 4.3).
2. Describe the route in the SSH settings file on the admin machine. The tool names no settings file, so `ssh` and `scp` read this one, and nothing in the tool turns the route off:

```
Host jump.example.local
    User <your account on the jump host>
    IdentityFile ~/.ssh/connector_ed25519
    BatchMode yes

Host *.example.local !jump.example.local
    ProxyJump jump.example.local
    IdentityFile ~/.ssh/connector_ed25519
```

3. Connect once by hand to the jump host, then through it to each connector, and check each host key (section 4.6). The first command needs `-o BatchMode=no`, or SSH cannot ask about a host key it has not seen:

```
ssh -o BatchMode=no jump.example.local hostname
ssh administrator@connector1.example.local hostname
```

4. Use the tool as usual.

**Watch out:**

- The tool's own SSH options (no password prompts, a 15-second connect timeout, keep-alives, the key named with `-SshKey`) apply only to the connection to the connector, not to the hop. That is why the jump host's entry sets `BatchMode` and the key itself.
- `User` in the file does not change the account used on the connectors: the tool always names that account (`SshUser`, `-SshUser`, else `administrator`).
- Do not set `RemoteCommand` or `RequestTTY` for the connectors in the file. The tool sends its own command, and the passwords on the session's input.
- WinRM cannot go through an SSH jump host. Another way: make the jump host the admin machine, if it can run PowerShell 7 (14.1).

**Tested:** not yet run. The tool has no jump-host code of its own: it passes no settings file to `ssh` or `scp`, so they follow the route in yours.

### 14.6 Connector servers with no internet access

**You have:** connectors that cannot reach the internet or Windows Update.

**You want:** to prepare and upgrade them without downloading anything on them.

1. Stand up SSH as in section 4, with one change on Windows Server 2019 and 2022: install OpenSSH Server from your Features on Demand media (the Windows media for optional features) or your WSUS. In the command, `D:\` stands for the folder on that media that holds its `.cab` files. Windows Server 2025 already has the component. With WinRM there is nothing to install.

```
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 `
    -Source D:\ -LimitAccess
```

`Install-OpenSSHServer.ps1` takes the same folder (section 4, the quick way). Through Group Policy, give `Deploy-OpenSSH-GPO.ps1` a share that the computer accounts can read, as `-PayloadParameters @{ Source = '\\fileserver.example.local\FoD' }` (Implementation Guide, section 4).

```
.\Install-OpenSSHServer.ps1 'ssh-ed25519 AAAA...your public key...' `
    -Source D:\ -LimitAccess
```

2. If the admin machine has no internet access either, install PowerShell 7 on it from a package you copy there. On a computer that has access, download from Microsoft's PowerShell releases page on GitHub the MSI for the admin machine's processor and the `hashes.sha256` of the same release, into one folder. Then, in an elevated Command Prompt on the admin machine, run the command below. It checks the package's Microsoft signature and, with `hashes.sha256` beside it, its SHA-256. The macOS script needs internet access.

```
Prerequisites\Install-PowerShell7.cmd -MsiSource D:\Packages\PowerShell
```

3. Put everything in the staging folder: the installer, the configuration files, the PFX, the CA certificates and, if your version needs it, the Java4Shell patch (section 6). The tool copies it all to each connector, and its scripts download nothing there.
4. Rehearse and run as usual (section 8).
5. The connector service itself must still reach its Access tenant. With a cloud tenant, open the path Omnissa documents, or use a web proxy (14.7). The tool does not test this path.

**Watch out:**

- A dry run proves the passwords and the files, not the connector's path to its tenant.
- For Kerberos Auth, the keytab step needs the Windows features RSAT-AD-PowerShell and RSAT-ADDS-Tools. Before the change, check on each connector that both are installed: `Get-WindowsFeature RSAT-AD-PowerShell, RSAT-ADDS-Tools`.
- The `-Source` folder must hold the Features on Demand of the server's exact Windows build.

**Tested:** the tool's own steps are the proven SSH-mode steps, and none of them downloads anything. No lab connector was without internet access, so an install on such a server is not proven. The scripts' `-Source` and `-MsiSource` have not run on a real computer; the offline tests cover `-MsiSource`.

### 14.7 Connectors that reach the internet through a web proxy

**You have:** connectors whose only way out to the Access cloud tenant is an outbound web proxy, for example `proxy.example.local` on port 3128, perhaps with a proxy account.

**You want:** the proxy set the same way on every install and upgrade of a group.

1. Add the proxy to the group's fleet entry, or fill in the `ProxyHost`, `ProxyPort`, `ProxyUser` and `NonProxyHosts` columns of the spreadsheet (section 7.1). `ProxyHost` turns the proxy on. `NonProxyHosts` lists the hosts the connector reaches directly, separated by `|`.

```
  ProxyHost     = 'proxy.example.local'
  ProxyPort     = 3128
  # ProxyUser     = '<proxy account>'   # its password is asked at run time
  # NonProxyHosts = '<host>|<host>'
```

2. Rehearse. The settings are checked before any connector is contacted, and the plan shows them on its Settings line. Then run. With `ProxyUser`, the proxy password is asked with the others; it must not contain a double quote.
3. For connectors that already use a proxy, `-Mode Discover` reads their proxy settings into its draft (section 7.2).

**Watch out:**

- These settings are for the connector's own traffic. The tool's SSH or WinRM connection does not use the proxy.
- Keep the proxy in the fleet entry for as long as the connectors use it. Omnissa asks for custom settings to be given again at every upgrade, and a setting left out gets the installer's default.
- With a proxy account (`ProxyUser`), the Kerberos certificate step and `-Mode RepairCertificate` refuse the connector, because the vendor script would clear the stored proxy password. A Kerberos Auth upgrade then ends `Unhealthy`: put the certificate back with the installer's Add/Remove Services.
- A misspelt setting, such as `ProxyHots`, is only named in a note and then ignored. Read the notes above the plan.

**Tested:** built, not proven. No connector has been installed with a proxy. The checks and the plan line were exercised offline.

### 14.8 Run the upgrade later on the server: short access, or a night window

**You have:** SSH to the connectors only for short periods (a VPN that drops, a firewall opened in office hours, a slow link), or a change window at night with nobody at the keyboard.

**You want:** everything copied while you can reach the connectors, then the upgrade run on each server by itself.

The simplest route, if someone can be there for the first few minutes: start a normal run from an admin machine that stays on and awake all night. After `YES` and the passwords it needs nobody, and it keeps the health gate: it stops before the next connector when one is not healthy. A scheduler on the admin machine cannot start it, because the passwords are only ever asked at prompts (section 8.3). Otherwise:

1. While SSH works, stage the group. Everything is copied to each connector and `Run-Upgrade.cmd` is written there. No password is asked. (Staged with `-DryRun`, the job only runs the checks; stage again without it before the change.)

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Stage -Tenant TENANT1
```

2. To run it by hand: sign in to each connector, one at a time per tenant, as a domain admin for Kerberos Auth (any administrator otherwise), and start this from a Command Prompt opened with Run as administrator. It asks for the passwords there.

```
C:\ProgramData\AccessConnectorUpdate\Run-Upgrade.cmd
```

3. To run it at a set time instead: on each connector, in a Windows PowerShell window (not PowerShell 7) opened with Run as administrator, or over `ssh -t` from the admin machine (since 1.5.2), schedule it for a time on the connector's own clock. You type the passwords now. Then it asks for the account the job runs as, `DOMAIN\user`, and that account's Windows password, which Task Scheduler keeps so that it can run the job as that account. For a connector with Kerberos Auth this must be a domain admin: a local account is refused before its password is asked. Enter takes the account you are signed in as, where that is allowed; over SSH that is usually the server's local administrator, so for Kerberos Auth give the domain admin (or name it with `-RunAsUser`, second command). The job deletes itself, and with it that Windows password, when its run ends; a job that has not run 12 hours after its time is deleted by Task Scheduler. A time that has already passed on that clock is refused, and so is a new time while an earlier scheduled job on that connector is still running; nothing is written then.

```
powershell -ExecutionPolicy Bypass -File `
    C:\ProgramData\AccessConnectorUpdate\Invoke-ConnectorUpgradeLocal.ps1 `
    -Prompt -Schedule "2027-01-15 22:30"

powershell -ExecutionPolicy Bypass -File `
    C:\ProgramData\AccessConnectorUpdate\Invoke-ConnectorUpgradeLocal.ps1 `
    -Prompt -Schedule "2027-01-15 22:30" -RunAsUser EXAMPLE\admin
```

Over SSH, sign in with `ssh -t`, so that the session has a terminal for the prompts, as an administrator of the connector, and start the same command there. The backticks continue a line in PowerShell; if the connector's SSH shell is cmd.exe, type the command on one line.

```
ssh -t administrator@connector1.example.local
```

4. Afterwards, check from the admin machine. Each connector also writes its result to `C:\ProgramData\AccessConnectorUpdate\Logs\result.json`, and the job's screen output to `task-console_<date>_<time>.log` beside it.

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify -Tenant TENANT1
```

5. To cancel a scheduled job before it runs, delete it on that connector in the same kind of window, and delete `C:\ProgramData\AccessConnectorUpdate\secrets.dat`, which holds the passwords you typed, encrypted for that server and readable by Administrators and SYSTEM only:

```
Unregister-ScheduledTask -TaskName AccessConnectorUpgrade -Confirm:$false
```

**Watch out:**

- There is no health gate between scheduled jobs: each one runs on its own, even if the one before failed. Schedule one connector per group per night and Verify it before you schedule the next, or leave a wide gap: a connector took 9 to 18 minutes in testing.
- When you schedule, only an empty password, or one with a double quote, is caught. A dry run from the admin machine beforehand checks what you type there, not what you type on the connector, so type carefully. A wrong PFX password stops the job before any service is stopped; a wrong configuration file password is found only by the installer.
- After you schedule, run no upgrade, dry run or Stage against that connector until the job has run: they replace the job file it reads. Do not update the tool in between.
- The job deletes itself as soon as its run ends, whatever the result, so Task Scheduler no longer shows it afterwards: read the result in the logs (step 4).
- A job that never ran (the connector was off at that time, say) is deleted by Task Scheduler 12 hours after its time, but its `secrets.dat` stays on the connector: delete it (step 5).
- The logs stay on each connector in `C:\ProgramData\AccessConnectorUpdate\Logs`. Nothing is copied to `FleetLogs`.
- Stage needs SSH. With WinRM only, have someone start the WinRM run at the start of the window.
- Stage shows no `ROUTE`, and the staged job holds the group's installer only: `StepInstallers` is not used, so a connector with no listed direct upgrade to that installer is refused on the connector when the job runs, with nothing touched. `-ForceUninstallAndReinstall` is not offered with Stage (section 8.5). Look at the route with a dry run over SSH first (14.33).
- Until the job has run, Task Scheduler holds the Windows password of the account it runs as, for Kerberos Auth a domain admin's. Schedule close to the window, and cancel (step 5) a job you no longer need.

**Tested:** Stage, then `Run-Upgrade.cmd` run by hand as a domain admin, on one connector with all four services and a usable keytab afterwards. With version 1.5.1, on one connector without Kerberos Auth: Stage with `-DryRun`, then `-Prompt -Schedule` by Remote Desktop as a domain admin; the job ran as that account at the set time, ended `DryRunPassed`, and deleted itself, and `secrets.dat` was gone. Over SSH, 1.5.1 stopped with `Access is denied`. With version 1.5.2, over `ssh -t` signed in by key: on one connector without Kerberos Auth, after Stage with `-DryRun`, a domain account was typed at the account prompt, the job ran as that account at the set time, ended `DryRunPassed`, and deleted itself, and `secrets.dat` was gone; on a connector with Kerberos Auth, a local account typed at the prompt was refused and nothing was written. Not yet run: `-RunAsUser` with `-Schedule`, a job with Kerberos Auth, and a job that never ran (the expiry).

### 14.9 Two forests with no trust, one admin machine

**You have:** two Active Directory forests with no trust between them, `example.local` (EXAMPLE) and `example2.local` (EXAMPLE2), each with its own connectors and its own file share, and one Mac or Linux admin machine that reaches every connector on port 22.

**You want:** both forests looked after from that machine, without mixing their files or their accounts.

1. Put one copy of the staging folder on each forest's share, each holding only its own forest's configuration files and PFX files. Keep the scripts at the same version in both copies, and update both together (Implementation Guide, sections 3 and 10).
2. Mount both shares on the admin machine, each with an account of its own forest.
3. Authorise the same SSH key for the local administrator on every connector of both forests (section 4.4). A key sign-in as a local account does not use Active Directory, so it works across forests without a trust. One line in the SSH settings file covers both: `Host *.example.local *.example2.local`.
4. In each copy's `FleetDeploy`, write a fleet file named after its forest, `fleet.example.local.psd1` and `fleet.example2.local.psd1`. Each lists only that forest's groups, each with a service account of that forest.
5. Work on each forest from its own copy's `FleetDeploy` folder, with `-Fleet` on every command: a Mac or Linux machine does not choose the file by domain. At the domain admin prompt, type that forest's account.

```
./Invoke-AccessConnectorUpgrade.ps1 -Fleet example.local -Mode Verify
./Invoke-AccessConnectorUpgrade.ps1 -Fleet example.local -Tenant TENANT1 -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -Fleet example.local -Tenant TENANT1
```

Then the same from the other copy, with `-Fleet example2.local` and that forest's groups.

**Watch out:**

- Never put connectors of both forests in one group: the service account, the PFX and the domain admin are set once per group.
- Do not use `-RunAsCredential` for a run that covers both forests: it gives one account to every group. Type each forest's account at its group's prompt.
- Simpler, if no Windows admin machine will choose the file by its domain: name each copy's file `fleet.psd1`, and leave out `-Fleet`.
- Discover matches a PFX by name only against the `ChildCerts` of the copy it runs from, so read each forest's connectors from its own copy.

**Tested:** the lab has two forests with no trust, one Mac admin machine and one staging copy per forest. Proven there: Verify and Discover on all ten connectors, dry runs, and `-Fleet` choosing the fleet file. Not yet run: a Linux admin machine.

### 14.10 One Windows admin machine in each forest

**You have:** two or more forests or domains with no trust, and in each one a Windows admin machine joined to that domain that can read that domain's share.

**You want:** each forest's team to run the tool from its own machine, with the right fleet file chosen without anyone typing its name.

1. Put one copy of the staging folder on each forest's share, with only that forest's files.
2. Name the fleet file after the domain as Windows gives it: `fleet.example.local.psd1`. Every admin machine joined to `example.local` then picks it. The tool looks for `fleet.<computer name>.psd1` first, then `fleet.<domain>.psd1`, then `fleet.psd1`. These two commands show the names a machine uses:

```
[Environment]::MachineName
(Get-CimInstance Win32_ComputerSystem).Domain
```

3. If you build the file from a spreadsheet, name it in the import: without `-Fleet`, the import writes `fleet.psd1`.

```
./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx `
    -Fleet example.local -DryRun
```

4. Rehearse, and check the plan line: "Fleet file: fleet.example.local.psd1 (chosen by this computer's domain, example.local)". Over SSH every mode works; over WinRM, add `-Mode WinRM` (14.2).

**Watch out:**

- The domain file is chosen only on Windows, or where the `USERDNSDOMAIN` variable is set. A Mac or Linux machine needs `-Fleet` (14.9).
- On a Windows machine in a workgroup, Windows gives the workgroup's name as the domain, so the domain's file is never picked there. Use `-Fleet`.
- Over WinRM the tool never uses the account you are signed in with: it always asks, or takes `-Credential`.

**Tested:** built, not proven: the choice by computer name or domain has not run on Windows. WinRM upgrades from a Windows machine are proven for connectors without Kerberos Auth.

### 14.11 Kerberos Auth connectors behind a load balancer

**You have:** two or more Kerberos Auth connectors in one group, behind a load balancer.

**You want:** one certificate that works on every connector, passes the tool's checks, and is put back after each upgrade.

1. Get one certificate whose subject alternative names (the DNS names it is valid for) include the full name of every Kerberos Auth connector in the group, such as `connector1.example.local` and `connector2.example.local`. A wildcard name, `*.example.local`, also passes the check; it covers one name level. Add the load balancer's name too if your design needs it: the tool checks only each connector's own name. During a Kerberos sign-in the browser is sent to the connector's own name and sees this certificate, so have it issued by an authority the browsers trust.
2. Export it as a PFX with its private key and the issuer's certificate. Give it a password of plain keyboard characters without `%`, `^` or `"`, and a file name of letters, digits, dots, dashes and underscores. Name the file after one of its names (`connector1.example.local.pfx`) so that Discover can recognise it.
3. Put it in `ChildCerts` and name it in the group's `Pfx`. One PFX serves the whole group.
4. Set the load balancer to pass TLS through to the connectors rather than end it there (Engineering Notes, "Kerberos redirects go to the connector's own name").
5. On connectors that already run Kerberos Auth, check the PFX first. This dry run opens it, shows its names, and refuses it on any connector it does not name. Then put it on, or leave that to the next upgrade, which puts it back anyway (section 9). Verify should then show `certificate ok` on each connector.

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode RepairCertificate `
    -Tenant TENANT1 -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -Mode RepairCertificate -Tenant TENANT1
./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify -Tenant TENANT1
```

**Watch out:**

- A certificate that names only the load balancer fails: Verify shows "DOES NOT NAME THIS SERVER", the repair refuses it, and an upgrade ends `Unhealthy`. Do not force it on with `-Reapply`.
- The name checked is the connector's own full name as it looks itself up in DNS, not the `Host` in the fleet file.
- On a clean install the installer puts the PFX on the service itself, and a certificate that does not name the server gets only a warning. Run Verify after every install.
- If your authority issues one name per certificate, give each connector a group of its own, with its own `Pfx` and the same `ConfigFile` (section 11.3).
- How the Access console's Kerberos settings should name a load balancer is Omnissa's design: the tool neither checks nor changes it.

**Tested:** `-Mode RepairCertificate` on five connectors and a test connector, with Kerberos sign-in through them afterwards. Not recorded: a load balancer in front of them. The put-back inside a real upgrade ran once, with 1.5.5 on 2026-12-09, on one Kerberos Auth connector (26.05 to 26.10), and the PFX's certificate was served afterwards; its put-back after a failed step has not yet run inside an upgrade.

### 14.12 Kerberos Auth on only some connectors of a tenant

**You have:** one tenant whose connectors 1 and 2 run Kerberos Auth, while connectors 3 and 4 run only Directory Sync and User Auth.

**You want:** them all upgraded, with the certificate, the service account and the domain admin only where Kerberos Auth runs.

1. Make two groups with their own `Name` and the same `ConfigFile` (section 11.2). Only the Kerberos group gets `Pfx` and `ServiceAccount`. (A group with Virtual App needs `ServiceAccount` too.)
2. Rehearse and run both in one command. Groups run one after another, one connector at a time, so the tenant never has two connectors down. The configuration file password is asked per group; the PFX, service account and domain admin only for `TENANT1-KERB`.

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1-KERB,TENANT1-SYNC -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1-KERB,TENANT1-SYNC
```

3. The repair modes act on Kerberos groups only: they leave the other group out and say so.
4. To take Kerberos Auth off a connector later, move it to the other group and reinstall it (14.22).

**Watch out:**

- Do not use `-ParallelTenants` across the two groups unless you accept one connector from each being down at the same time.
- Only servers that run Kerberos Auth or Virtual App must be in the domain (section 10).
- Over WinRM, every group asks for a sign-in, not only the Kerberos group.

**Tested:** a Kerberos Auth group upgraded through the scheduled task (two connectors), a forced reinstall that removed Kerberos Auth (two connectors), and both repair modes. Not recorded: two groups of one tenant in one run.

### 14.13 Signing in with an account other than the built-in administrator

**You have:** a policy that renames or disables the built-in local Administrator, or wants a named account in the server logs, and an account such as `EXAMPLE\admin` in each connector's local Administrators group.

**You want:** the tool to sign in with that account.

1. Authorise your key for it exactly as in section 4.4: that one key file is read for members of the local Administrators group.
2. Test by hand. Quote the name so that the backslash is kept:

```
ssh 'EXAMPLE\admin@connector1.example.local' hostname
```

3. Tell the tool: `SshUser` on each connector in the fleet file (or the spreadsheet's `SshUser` column), or `-SshUser` for a whole run, which wins over the fleet file. Verify then proves the account's rights as well, because it creates and locks its folder on the connector.

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify -SshUser 'EXAMPLE\admin'
```

**Watch out:**

- An SSH key sign-in carries no password that the connector could pass on to a domain controller. So Kerberos Auth groups still ask for a domain admin for the scheduled task, even when you sign in as one.
- A domain account that is an administrator only through a domain group (such as Domain Admins) has not been tested with the key file.
- In the spreadsheet, a forward slash (`EXAMPLE/admin`), a space, a quote or a colon in `SshUser` is refused.

**Tested:** built, not proven. Only the built-in local administrator has signed in in real runs; the rest was checked offline.

### 14.14 The domain admin password may be typed only on the server

**You have:** Kerberos Auth connectors, and a rule that a domain admin password may not be typed into a tool on another machine, or a person running the tool who has no such account.

**You want:** the upgrade, with the keytab rebuilt, without giving the tool a domain admin account.

1. Stage the tenant. No password is asked:

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Stage -Tenant TENANT1
```

2. On the first connector, a domain admin signs in at the console or by Remote Desktop and starts `Run-Upgrade.cmd` from a Command Prompt opened with Run as administrator (14.8, step 2). The passwords are typed there. Because this is a full sign-in, the vendor's Kerberos set-up can reach Active Directory.
3. Wait for the result line holding `"Status":"Success"` before you start the next connector of the tenant. In this route, keeping one connector online is up to you.
4. Back on the admin machine, Verify the tenant.

**Watch out:**

- A local administrator sign-in is refused for a Kerberos Auth connector ("cannot query Active Directory"), with nothing changed.
- A Remote Desktop sign-in in Restricted Admin mode reaches the network as the server, not as you. The helper's check would pass, but the vendor set-up could not update the connector's account. Use an ordinary sign-in. (Not tested.)
- `-Mode RepairCertificate` needs no domain admin, so it can still run over SSH as usual.
- To rebuild an empty keytab the same way, run the helper on the connector with `-RepairKeytab`, signed in there as a domain admin (section 5.1). Not tested by hand.
- To run it at a set time instead, the domain admin schedules it on the server as in 14.8, step 3, and gives their own account at the prompt for the account the job runs as (Enter offers it when they are signed in with it). The job runs under that account, and deletes itself, with the account's password that Task Scheduler keeps, when its run ends. The password is typed only on the server, also over `ssh -t`.

**Tested:** Stage, then `Run-Upgrade.cmd` signed in as a domain admin, on one connector with four services and a usable keytab afterwards. A scheduled job (`-Schedule`) ran under a domain admin with 1.5.1, and with 1.5.2 over `ssh -t` under a domain account typed at its account prompt, each on a connector without Kerberos Auth, as a dry run (14.8). On a connector with Kerberos Auth, 1.5.2 refused a local account at that prompt. Not yet run: a scheduled job on a connector with Kerberos Auth.

### 14.15 A connector server that is not in the domain

**You have:** connector servers outside the domain, for example stand-alone servers in a separate zone, that run only Directory Sync and User Auth.

**You want:** to install and upgrade them with the same tool.

1. Keep them in a group whose `Services` hold only `DirectorySyncService` and `UserAuthService`. Such a group needs no `ServiceAccount`, no `Pfx` and no domain admin.
2. Stand up SSH on each server and authorise your key for its local administrator (section 4).
3. Rehearse, then run (section 8). The only password asked is the configuration file's.

**Watch out:**

- Kerberos Auth and Virtual App need the server in the domain (section 10).
- Use SSH. WinRM to a server outside the domain needs remoting settings on the admin machine that the tool does not make, and it has not been tested.
- Check Omnissa's requirements for running these services on a server outside the domain.

**Tested:** built, not proven. Every lab connector was a domain member.

### 14.16 Connectors already installed, first time with this tool

**You have:** connectors installed by hand or by another tool, on an older version, with SSH open to them (section 4) and no fleet file.

**You want:** a fleet file that matches what is installed, then the first upgrade, one tenant at a time, with each tenant online throughout.

1. Read Omnissa's release notes for the new version: the versions it can be upgraded from, whether a new `es-config.json` is needed, and which Access service versions it works with. Since 1.7.0 the tool checks the upgrade path against its data file, `upgrade-paths.psd1`, and refuses a connector with no listed direct upgrade (7.3); before, it ran the new installer as an upgrade whatever the gap. It checks none of the rest. Omnissa's release notes for 26.05, for example, say that it can be upgraded only from 24.12.0.0 and 24.12.1.0, and that the upgrade needs a newly made `es-config.json` (where to make one: quick start, "What to have ready"). Check that the data file says the same for your versions. When your connectors' version is not on the list, take them there one listed version per run (`StepInstallers`), or uninstall and install fresh (section 8.5, 14.34, 14.35).
2. Prepare the staging folder so that Discover can fill in more for you. Keep only the new installer in `Installers`: Discover then fills in `Installer`, and `InstallerVersion` from a version number in the file name. Name each `es-config.json` after its tenant's host name, such as `Configs\tenant1.us1.example.com-es-config.json`, and the PFX after one of its certificate's names. Discover reads only these file names; it never opens the files.
3. Read the connectors into a draft spreadsheet. Nothing is changed on them, and no password is asked:

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Discover `
    -Connector connector1.example.local,connector2.example.local
```

4. Open the draft, fill in what its `Notes` column asks for, and check the `Group` names: a name ending in `-2` marks a connector whose settings differ from the rest of its group. Save it as `fleet.xlsx`, format the version columns as Text, and type `ExpectVersionPrefix`, such as `26.10`. Then check and import it (section 7.2):

```
./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx
```

5. If a note said "Java4Shell patch flag present", open the new `fleet.psd1` and remove the `#` in front of `JavaPatchDir`.
6. Take a snapshot or backup of each connector's virtual machine. The tool copies the keytab and the Kerberos Auth configuration before it changes them, but it does not snapshot the server.
7. Verify every connector and fix anything shown in red. The tool checks a connector after its own upgrade; it does not check the tenant's other connectors before it takes one down.
8. Rehearse the first tenant, and read its `ROUTE` (14.33), then upgrade one of its connectors on its own. While that connector is down, sign in through Access to confirm that the tenant works on its other connector. When it is back, check the Access console and sign in again.

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 `
    -Connector connector1.example.local
```

9. Then the rest of that tenant, and the next tenant the same way:

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 `
    -Connector connector2.example.local
```

**Watch out:**

- The dry run cannot prove the configuration file's password: a wrong one shows on the first connector of the real run. Doing that connector on its own keeps the rest of the tenant online.
- Set `ExpectVersionPrefix`. Besides checking the version, it lets the tool carry on with the certificate step and its checks when the installer finished but a later check of the install script failed. Without it, that connector ends `Failed` and those steps are skipped.
- Running `-Tenant TENANT1` alone after step 8 goes over connector1 again: the installer step skips it, but the certificate step and the checks run on it again. Name the remaining connectors with `-Connector` to leave it alone.
- Hand edits to the connector's service files, such as Java memory settings, are not carried through an upgrade. Note them first.
- A connector that Discover could not reach gets a row with no `Group`, which the import refuses. Fix the connection and run Discover again, or fill the row in by hand.
- Up to 1.6.0 the tool does not recognise a connector whose product is named `Workspace ONE Access Connector` (24.07 in the lab): by the code Discover and Verify do not see it (not run). See 14.18, Watch out, and judge such a connector by hand. Since 1.7.0 it knows both generations (section 7.3); in the lab 1.7.0 has so far only read such connectors and made dry runs on them (21.08.0.1 and 22.09.1.25, 2026-12-14): check such a connector by hand as well.

**Tested:** Discover on ten connectors, and its drafts imported back, matching the hand-written fleet files. Upgrades one connector at a time, over SSH and over WinRM, with tool versions 1.0 to 1.2 (2026-11-21 and 22). The template saved by Microsoft Excel for Mac as a new workbook imported with the same result as the template itself (14.27). With 1.5.1 on 2026-11-24: Verify on all ten through the new SSH transport, and dry runs with and without Kerberos Auth. With 1.5.3 on 2026-12-04: Verify on eight (14.26). With 1.5.5 over SSH: on 2026-12-09 a version upgrade of a Kerberos Auth connector from 26.05 to 26.10 through the scheduled task, with the PFX certificate put back at the end of it (after a clean install of 26.05 on that server, 14.17), and a forced reinstall of a connector without Kerberos Auth (14.22); on 2026-12-10, on one connector without Kerberos Auth, upgrades from 24.07 through 24.12.1 to 26.10 (the tool did not recognise 24.07: Watch out, above). Not yet: a Discover draft saved as a workbook by Excel, an upgrade from a fleet file written by `-ImportFleet`, and Discover filling `Installer` with no fleet file (offline tests only).

### 14.17 A new tenant and new servers, nothing installed yet

**You have:** a new Access tenant and its `es-config.json`, and new Windows servers built to Omnissa's requirements, with no connector on them.

**You want:** every connector installed fresh with the same settings.

1. Join the servers to the domain if they will run Kerberos Auth or Virtual App, and install Windows updates and restart them: the tool warns when a restart is pending. Stand up SSH (section 4), or check WinRM (section 5). For SSH, `Install-OpenSSHServer.ps1` does the server's part on each new server, or on all of them in one command from a Windows admin machine (section 4, the quick way). If the new servers' computer accounts are in one OU, you can link `Deploy-OpenSSH-GPO.ps1`'s GPO to it before that restart instead: the restart then sets up SSH as well (Implementation Guide, section 4). Either way, check each host key (section 4.6).
2. Copy `fleet.example.xlsx` to `fleet.xlsx` and fill in one row per server, with the group settings on the group's first row (section 7.1). Check it, then import it.
3. Rehearse on the first server only. Verify shows it as "no connector services installed" until it is installed.

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT3 -DryRun `
    -Connector connector7.example.local
```

4. Install it. The tool reports "No connector services are registered on this server yet" and installs fresh (section 10). For Kerberos Auth, the install runs under the domain admin you type, so that the vendor set-up can create the server's Active Directory account and keytab.

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT3 `
    -Connector connector7.example.local
```

5. Check it in Verify and in the Access console. Then do the next server the same way, or the rest of the group in one run with `-Tenant TENANT3`.

**Watch out:**

- Kerberos Auth: the PFX must name every server (14.11). A Kerberos Auth group with no `Pfx` gets the installer's self-signed certificate, and the plan notes this.
- On a clean install, a certificate that does not name the server gets only a warning. Run Verify after every install.

**Tested:** clean installs over SSH on two servers. They ran Kerberos Auth and were installed from a local administrator sign-in, before the scheduled-task route existed, so their keytabs were rebuilt afterwards with `-Mode RepairKeytab`. The install through the scheduled task ran in a forced reinstall with 1.5.0 (14.22): on a server whose connector it had just uninstalled, it installed all four services fresh under a domain account. The installer left the keytab missing, and the install script's fallback rebuilt it with the vendor's Kerberos set-up script; the connector ended with a keytab that held keys and served the PFX certificate. That was not a new server, so it does not prove the vendor set-up creating a new server's Active Directory account. With 1.5.5 on 2026-12-09, a clean install of 26.05 with Kerberos Auth through the scheduled task, on a server whose connector had been uninstalled by hand, after a dry run (`Fresh install`): the keytab was empty after the install, the vendor's Kerberos set-up script then made it (340 bytes), and the PFX's certificate was served. That server had had a connector, so its Active Directory account was there already. On 2026-12-10, with 1.5.5, a clean install of 24.07 on a server whose connector had been uninstalled by hand worked, but the tool reported it `Unhealthy` (14.18, Watch out). Not yet proven: a clean install on a new server through the scheduled task, and a clean install over WinRM.

### 14.18 The next connector release, with a fleet file in use

**You have:** a fleet file the tool has used before, and a new connector installer.

**You want:** the routine upgrade to the new version.

1. Read the release notes (14.16, step 1), and check that your connectors' version is among those the new version can be upgraded from. Since 1.7.0 the tool checks this against `upgrade-paths.psd1`, so give that file an entry for the new version if it has none, with the versions the release notes list and the source and date (7.3); without an entry the path is not checked, and the run says so. If the version needs the Java4Shell patch, `Patch` in the same file must list it, or the patch is not applied. If your connectors' version is not on the list, take them through a version on it first, step by step, or uninstall and install fresh (section 8.5). Put the installer in `Installers` and, if the version needs it, the Java4Shell patch in `Installers\Java4shellPatch`, with `JavaPatchDir` set in the fleet file.
2. Point each group at the new installer: change `Installer`, `InstallerVersion` and `ExpectVersionPrefix`. If you keep the fleet in Excel, change the workbook and import it again (14.27).
3. Verify, rehearse each tenant, then upgrade it, as in section 8. The plan shows the installer each connector gets, and `ROUTE` what the run does on each: check them before you type `YES`.

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1
```

**Watch out:**

- The tool's code holds no connector version. The upgrade paths, the versions the Java4Shell patch is for and the on-premises limit are data, in `upgrade-paths.psd1` (7.3). Before it changes a Kerberos certificate, it checks that the vendor scripts take one the way it expects, and refuses otherwise.
- A version the tool has not installed before is a first for it: read the Validation Record for the versions proven so far, and rehearse on one connector first.
- Up to 1.6.0 the tool knows a connector only by its product name, `Access Connector`, and by services whose names begin `Access`. It does not recognise a connector whose product is named `Workspace ONE Access Connector`, with services named without that prefix, in another folder (24.07 in the lab; Validation Record, Known weaknesses). Since 1.7.0 it knows both generations (7.3); that has run in the lab, on 21.08.0.1, 22.09.1.25 and 24.07, not on every version. In the lab a clean install of 24.07 that worked ended `Unhealthy` (`only 0 of 3 services running`), and the upgrade from it said `Before: version ,`, with no `From` in the summary; by the code Verify and Discover do not see such a connector either (not run). Judge such a connector by hand checks: its Windows services, and the Access console (Troubleshooting).

**Tested:** upgrades from 24.12.0.0 and 26.05.0.0 to 26.10.0.0, with the patch step. With 1.5.5 on 2026-12-10, on one connector without Kerberos Auth, from a second fleet file: 24.07.0.0 to 24.12.1.0 (no patch step), then 24.12.1.0 to 26.10.0.0 with the patch step, each `Success` (the first with the faults above), and before them a dry run that refused the older installer over the newer connector.

### 14.19 Many tenants and a short change window

**You have:** several tenants, each with its own group of two or more connectors, and a change window too short to do every connector one after another.

**You want:** the tenants done side by side to save time, knowing exactly when a tenant could be left with no connector.

1. A day or more before the window, dry run every group in one command. A connector that ends `DryRunFailed` stops nothing (since 1.6.0; before, the rest of its own group), except a service account that the domain refuses, which stops the rest of its own group. A domain admin account that cannot start the work on a connector, because Windows refuses it ("Could not start the task as ..."), or over WinRM a sign-in that a connector refuses, stops the whole run, unless you add `-ContinueOtherTenants` as here; then one run shows the first such problem of each group (a `-RunAsCredential` that cannot start the task is then tried once in each group, so type it with care). A connector that SSH cannot sign in to stops the run at its sign-in check, before any question, even with `-ContinueOtherTenants`: fix it, or leave it out with `-Connector`. The installer copied now is not copied again by the real run.

```
./Invoke-AccessConnectorUpgrade.ps1 -DryRun -ContinueOtherTenants
```

2. Look for groups of the same Access tenant: they have the same `ConfigFile`. Side by side, one connector from each could be down together, so do those groups in a plain run instead.
3. In the window, do the first connector of each tenant side by side, check each tenant by hand, then do the rest. With `-ParallelTenants`, the next connector of every group starts at the same time; the tool waits for all of them before it starts the next ones. The one exception is a Kerberos Auth group's first connector under a domain admin account: it starts on its own, a few seconds before the others, so a mistyped password costs one failed sign-in, not one per group, which could lock the account out (section 8).

```
./Invoke-AccessConnectorUpgrade.ps1 -ParallelTenants `
    -Connector connector1.example.local,connector3.example.local
./Invoke-AccessConnectorUpgrade.ps1 -ParallelTenants `
    -Connector connector2.example.local,connector4.example.local
```

4. If a connector fails, nothing new starts in any group; the ones already running finish. With `-ContinueOtherTenants` only the group that failed stops: use it only when no other group of the same tenant is in the run.

**Watch out:**

- `-Parallel` starts every selected connector at once: each tenant is offline until its connectors finish, and one failure stops nothing, except over WinRM a sign-in that a connector refuses, and a domain admin account that cannot start the task on a Kerberos Auth connector: the connectors not yet started are then left alone. That account is tried on one connector first, which starts a few seconds before the others, so a mistyped password counts as one failed sign-in, not one per connector (section 8). Keep it for labs, and for tenants with one connector each.
- Two connectors of one tenant can also be down together when one was already down before the run, or when two runs are started at once (by two people, or from two staging folders): nothing links separate runs.
- Each set of connectors takes as long as its slowest one: 9 to 18 minutes per connector in testing.
- An in-between step is not taken with `-Parallel` (over SSH such a run stops before `YES`), and `-ForceUninstallAndReinstall` cannot be used with `-Parallel` or `-ParallelTenants` (section 8.5). Take older connectors through their own runs first.

**Tested:** built, not proven. Neither `-ParallelTenants` nor `-Parallel` has been through a real run.

### 14.20 A tenant with only one connector

**You have:** a tenant served by a single connector.

**You want:** the upgrade with its downtime known and planned, and a way back.

1. Know the downtime: while the connector upgrades, nothing serves the tenant. Allow about ten minutes (9 to 18 in testing), and more for `-ForceReinstall`. Agree a window and tell the users.
2. Take a snapshot or backup of the server just before the window.
3. Dry run before the window. The installer it copies is not copied again in the window.
4. Run it in the window, then check it: Verify, the Access console, and a sign-in.

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT2 -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT2
./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify -Tenant TENANT2
```

5. To avoid this downtime next time, add a second connector (14.21).

**Watch out:**

- If the installer asks for a restart, the server is not restarted for you and the run ends `Unhealthy`. Restart it in the window, then Verify, and run `-Mode RepairKeytab` if the keytab is empty.
- Kerberos Auth: a keytab repair stops Kerberos sign-in for about a minute, and a certificate repair for a few minutes. With one connector, that is an outage too.
- If the vendor installer fails, the tool starts the services that were running before; what then serves depends on the installer's own roll-back. No installer failure has happened in testing.

**Tested:** the upgrade itself is the proven one-at-a-time path. A single connector adds only the downtime, which the tool cannot avoid.

### 14.21 A new server: more capacity, or replacing an old one

**You have:** a tenant in the fleet file, and a new Windows server for one more connector: for more capacity, or to take over from an old server that will be retired.

**You want:** the connector installed fresh with its group's settings and, for a replacement, the old server retired while the tenant stays online.

1. Build the server to Omnissa's requirements, join it to the domain if it will run Kerberos Auth or Virtual App, then install Windows updates and restart it. Open SSH with `Install-OpenSSHServer.ps1` (section 4, the quick way), or through the GPO of `Deploy-OpenSSH-GPO.ps1` if the server's account is in an OU it is linked to (14.17), and check its host key (section 4.6). Or check WinRM.
2. Kerberos Auth: the group's PFX must name the new server as well (14.11). If a load balancer is in front, add the server to it.
3. Add the server to its group's `Connectors`, or to a group of its own with the same `ConfigFile` if it needs other services (section 11.3).
4. Rehearse and install on that server only (section 10). Then check it in Verify, in the Access console, and with a sign-in through it.

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun `
    -Connector connector3.example.local
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 `
    -Connector connector3.example.local
```

5. Replacing a server: only when the new one is healthy, retire the old one. The tool has no mode for this, so do it yourself:
- Take the old server out of any load balancer, and its line out of the fleet file.
- Uninstall the Access Connector on it (Windows Settings, Apps).
- Remove it from the Access console as Omnissa documents.
- For Kerberos Auth, disable the Active Directory user account named after the old server, unless a new server of the same name takes over.
- Delete `C:\ProgramData\AccessConnectorUpdate` on it, which still holds the installer, the `es-config.json`, the PFX and copies of the keytab, or wipe the server.

**Watch out:**

- A new server with the same name as the old one: retire the old one first (the tenant has one connector fewer during the swap), and leave its Active Directory account enabled, because the vendor set-up resets that account rather than making a new one. SSH refuses the new server until you remove the old host key with `ssh-keygen -R <host>` and check the new one (section 4.6).
- `-Connector` limits the run to that server. It still gets its group's settings and installer, which can be newer than what the group's other connectors have.

**Tested:** clean installs over SSH on two servers (14.17). Retiring a server is done by hand, outside the tool.

### 14.22 Reinstall at the same version: repair a connector or change its services

**You have:** a connector already on its group's installer version that is broken and not fixed by the repair modes, or one that needs a setting the installer takes only when it installs, such as a different set of services.

**You want:** that one connector uninstalled and installed fresh from its fleet entry, while the tenant's other connectors keep serving.

1. Confirm that it is on its group's installer version: `-ForceReinstall` uninstalls only then. With a newer installer, the run is an ordinary upgrade; upgrade first, then come back to this. (For a connector older than its group's installer, `-ForceUninstallAndReinstall` uninstalls it and installs the newer version fresh in one run: 14.35.)
2. To change its services, move the connector to a group with the services you want and the same `ConfigFile`, and take it out of its old group (section 11.5). Check that the plan lists it once.
3. A fresh install takes everything from the fleet entry. Run Discover on the connector: its "differs from fleet entry" note names each setting it could read on the connector that differs from the entry, and so would change. It does not compare the installer, a configuration file or PFX it could not match by file name, or the trusted certificates themselves: check those yourself. Because it reads only part of the fleet, it also starts a new fleet file with no groups beside yours, which you can delete.

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Discover `
    -Connector connector3.example.local
```

4. Take a snapshot or backup. Rehearse, then reinstall; with `-DryRun` nothing is uninstalled. Afterwards, refresh the Access console's Connectors page: the connector registers again.

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1-SYNC -DryRun `
    -ForceReinstall -Connector connector3.example.local
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1-SYNC -ForceReinstall `
    -Connector connector3.example.local
```

5. After removing Kerberos Auth, disable the Active Directory user account named after the connector. After adding it, the group needs `Pfx` and `ServiceAccount`, the server must be in the domain, and a domain admin is asked at run time.

**Watch out:**

- Always name the connector with `-Connector`: `-ForceReinstall` acts on every selected connector that is already on the version.
- The plan and the `YES` warning do not say that `-ForceReinstall` is on. Check the command before you type `YES`.
- A connector left in its old group as well is refused by a run that selects both groups, before anything is contacted (since 1.5.3; 1.5.2 did it twice, once with each group's services, and could do both at the same moment: with `-Parallel`, or with `-ParallelTenants` when it held the same place in both groups). A run with `-Tenant` naming only the new group still does it, with that group's services. The spreadsheet import refuses a connector in two rows.
- Without `-ForceReinstall`, a connector already on the version is skipped: a service you removed from `Services` stays installed, and the run still ends `Success`.
- Never remove one service with `msiexec ... REMOVE=...`: it fails and blanks saved settings (Engineering Notes).
- If the fresh install fails after the uninstall, the server has no connector left. Fix the cause and run the same command again: it is then a clean install.

**Tested:** a forced reinstall at the same version that removed Kerberos Auth, on two connectors (tool 1.3.0, 2026-11-22). A forced reinstall of one Kerberos Auth connector at the same version, keeping its four services, with tool 1.5.0 on 2026-11-23: over SSH from a Mac, through the scheduled task under a domain account, after a dry run. It ended `Success`. The keytab was backed up, the uninstall succeeded and all four services were installed fresh. The installer left the keytab missing; the install script rebuilt it with the vendor's Kerberos set-up script and restarted the service. The install script's check that the PFX certificate is the one served ran on a connector for the first time, and passed; the helper then confirmed the certificate, and the Java4Shell patch on every Java process. The cleaned copy of the installer's log kept no encoded value. With 1.5.5 on 2026-12-09, a forced reinstall at 26.10 of one connector without Kerberos Auth, over SSH, after a dry run: `Success`, the uninstall and the install exit 0, three services running, and its syslog, ports, FIPS and proxy settings as before. Not yet: a forced reinstall that adds a service (Kerberos Auth to a connector without it, say), one over WinRM, and a failure after the uninstall.

### 14.23 Groups on different versions, and the Java4Shell patch

**You have:** groups that must be on different connector versions for a while, for example a test tenant that gets each new version weeks before production, and versions that need Omnissa's Java4Shell patch (HW-283446).

**You want:** each group on its own installer, in the order you choose, with the patch where its version needs it.

1. Put each installer in `Installers`, and give each group its own `Installer`, `InstallerVersion` and `ExpectVersionPrefix`. `InstallerVersion` tells the tool the installer's version, which it compares with the installed one to decide whether to upgrade, skip or refuse.
2. Run each group on its own, test first. Groups run in fleet-file order whatever order you type after `-Tenant`, so separate commands keep the order yours.
3. `JavaPatchDir` is one setting for the whole fleet file. Since 1.7.0, with `upgrade-paths.psd1` beside the scripts, the patch is applied only on the versions its `Patch` part lists (8.6), so one fleet file with `JavaPatchDir` on can hold groups whose version needs the patch and groups whose version does not. Without the data file the patch runs after every install of the current generation: when one group's version needs the patch and another's does not, keep them in two fleet files, such as `fleet.test.psd1` and `fleet.prod.psd1`, and choose one with `-Fleet`. Or keep one file and run the group that does not need the patch with `-SkipJavaPatch`.

```
./Invoke-AccessConnectorUpgrade.ps1 -Fleet test -Tenant TENANT1 -DryRun
./Invoke-AccessConnectorUpgrade.ps1 -Fleet prod -Tenant TENANT2 -DryRun
```

4. A connector already on a version that needs the patch, but without it (Verify shows `java flag 2/4`, say): run its group's normal command again. The installer step skips it, and the patch and the checks still run.

**Watch out:**

- Omnissa's 24.12 upgrade guide says that Access does not support mixing versions of the User Auth service. Groups of the same tenant that run User Auth should not stay on different versions: upgrade every User Auth connector of a tenant in the same change window. Keep groups on different versions only where they belong to different tenants, such as a test tenant and a production one.
- `-SkipJavaPatch` on a version that needs the patch makes the tool warn that the connector may be left without it.
- The patch step is built for `Java4shellPatch.bat` and its flag. A different patch for a future version would need a change to the tool.
- Discover leaves `Installer` blank when `Installers` holds more than one installer, unless the connector is already in the fleet file.
- An on-premises Access service can be too old for a new connector. Check the release notes. Since 1.7.0 the tool warns when a run installs a version above the on-premises limit in `upgrade-paths.psd1` (8.6); it does not stop the run.

**Tested:** upgrades to 26.10.0.0 with the patch step, and `-Fleet` choosing the fleet file. Not yet: groups going to different versions, a real run with `-SkipJavaPatch` (1.7.0's lines for it showed in a dry run on 2026-12-14), and a run that only applies the patch. The patch applied only on the versions the data file lists (1.7.0) has run in the lab: applied at 26.10.0.0 and 26.05.0.0, and left out at two versions it is not listed for (2026-12-15 and 2026-12-16, Validation Record); a real run that leaves out a listed patch has not.

### 14.24 FIPS mode, other ports or another install folder

**You have:** connectors installed with settings other than the installer's defaults: FIPS mode (for FedRAMP tenants, fixed when the connector is installed), service ports other than 8080, 8090, 443 and 8008, or an install folder on another drive.

**You want:** upgrades and new installs that keep those settings, and a safe way to change one of them.

1. Put the settings in the group's fleet entry: `InstallDir`, `EnableFips` and the four port settings. They apply to every connector of the group, on a clean install and on every upgrade: a setting left out gets the installer's default, also on an upgrade.

```
  InstallDir        = 'D:\Program Files'   # D:\Program Files\Access Connector
  EnableFips        = $true
  DirectorySyncPort = 9080
```

2. For connectors already installed, let Discover read them: it fills in `InstallDir`, `EnableFips` and each port that is not the default. Connectors with different settings go in different groups.
3. Rehearse. The settings are checked before any connector is contacted, and the plan shows them on its Settings line. On each connector, a run is refused when its FIPS setting differs from the one it was installed with, and nothing is changed; a different `InstallDir` brings only a warning.
4. To change FIPS mode or move the install folder: wait until the connector is on its installer's version, change the fleet entry, and reinstall it with `-ForceReinstall` (14.22). A changed port reaches a connector only when the installer runs: at an upgrade, or with `-ForceReinstall`.

**Watch out:**

- `-ForceReinstall` skips the FIPS refusal, so change FIPS mode only on a connector that is already on its installer's version.
- Kerberos Auth in FIPS mode: the certificate step and `-Mode RepairCertificate` refuse the connector, and a Kerberos Auth upgrade ends `Unhealthy`. Put the certificate back with the installer's Add/Remove Services. A fresh install is not affected.
- After changing the Kerberos Auth port, change the firewall rules and any load balancer to match: it is the connector's only inbound port.

**Tested:** built, not proven. No connector has been installed with any of these settings. The checks and the plan line were exercised offline; the settings the tool reads back from a connector were confirmed on a real one.

### 14.25 An upgrade that failed, or a version you want to back out of

**You have:** a run that ended `Failed`, `Unhealthy`, `Blocked` or `Error` for a connector, or a new version you do not want to keep.

**You want:** to know what state things are in, then fix it or go back.

1. Read the summary. `Blocked` and `DryRunFailed` mean nothing was changed. In a real run the tool stops at that connector: the tenant's other connectors were not started and are still on the old version, and by default no other tenant was started either.
2. Look at the connector, and read its logs in `FleetDeploy/FleetLogs/<tenant>_<connector>_<date>_<time>`: first `AccessConnector_Audit_*.log` (the install script's checks and the installer's exit code), then `AccessConnector_MSI_*.log` (the vendor installer's own log).

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify `
    -Connector connector1.example.local
```

3. Fix what the message names: an empty keytab with `-Mode RepairKeytab`, the wrong certificate with `-Mode RepairCertificate`, and "the installer needs this server restarted" by restarting the server, then Verify (section 13 and `docs/Troubleshooting.md`).
4. When the connector is healthy, run the tenant again. A connector already on the new version is skipped by the installer step.
5. Going back to the previous version: the tool never installs an older version over a newer one, and neither `-ForceReinstall` nor `-ForceUninstallAndReinstall` helps (the second acts only on a connector older than its installer). Restore the snapshot or backup you took before the change. Or uninstall the connector by hand, point its group (or a group of its own) at the previous installer, and clean install that server only with `-Connector`, after checking that the tenant accepts that version.

**Watch out:**

- "the connector returned no result" means the connection dropped or the helper was stopped: the work may still be running there. Check `result.json` on the connector before you run again, and never start a second run against the same connector.
- Keep the `KeytabBackup` and `CertBackup` folders in `C:\ProgramData\AccessConnectorUpdate` while you may still need to go back. Once the vendor Kerberos set-up has run again, rebuild an empty or missing keytab with `-Mode RepairKeytab` rather than copying an old one back. `-Mode RepairKeytab` acts only on a keytab that is empty or missing: it leaves one that holds keys as it is, even keys that are out of date.
- `Failed` means the install script ended with an error: the installer failed, a pre-flight check stopped it, a downgrade was refused, an uninstall failed, or a check after the install failed. (The tool carries on past a failed check, and reports `Unhealthy` with the reason, only when `ExpectVersionPrefix` is set and the install moved the connector onto that version.) Its audit log says which.
- Since 1.7.0, when an upgrade fails after the installer has removed the old connector, the message says "the upgrade removed <version> and failed: no connector is installed", and the state file on the connector records it (section 8.5). Read the installer log first. A rerun is a fresh install from the fleet entry: nothing of the old installation is kept. `RestartNeeded` after `-ForceUninstallAndReinstall` means: restart the server, then run the same command again.

**Tested:** dry runs catching wrong passwords and missing files, a wrong domain admin password failing with nothing changed, and both repair modes. Not yet: a real run stopped at an unhealthy connector, the restart of services after a failed install, and going back by a clean install of the previous version.

### 14.26 See every connector's state, change no setting

**You have:** connectors you reach over SSH, and a fleet file or just a list of their names.

**You want:** a report of each one (version, services, keytab, certificate) for a review or an audit, or after Windows patching: once, or every night, with nothing installed.

1. Run Verify (section 8.1). Each connector gets one line. It is green when healthy; red when a service is down, the keytab is empty or missing, or (for a group with a `Pfx`) the certificate is wrong or has expired; yellow when nothing is installed or a Java process lacks the Java4Shell patch flag. A red line makes the exit code 1, and the error log (`-ErrorLog`) names what is red on each connector. Add `-Tenant` or `-Connector` to narrow it. Verify needs a fleet file, but not the installer or the configuration files. With only a list of names, use Discover (step 4).
2. To keep the report, put `pwsh` in front and send the output to a file: `>` then catches every line, as plain text.

```
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify > ./verify-report.txt
```

3. Every night: have a scheduler run this line in the `FleetDeploy` folder, through a shell (as cron does), because `>` is the shell's. Its exit code is 1 when a line is red or a connector could not be read, so the scheduler can raise an alert; the file says which. Search it for `[ERROR]` (red lines) and `[WARN ]` (yellow lines). Verify asks no questions; `-NonInteractive` makes a run stop instead of waiting if anything ever does.

```
pwsh -NonInteractive ./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify > verify.txt
```

4. For the settings rather than the health, use Discover. It writes nothing on the connectors and asks no password, and with `-Connector` it needs no fleet file. Its draft lists each connector's services, service account, syslog target, ports, proxy, install folder and FIPS mode, with the installed version and the tenant in `Notes` (section 7.2). It does not show the keytab, or whether the services are running.

**Watch out:**

- Verify is not strictly read-only. On each connector it runs the same staging folder step as Stage: it creates `C:\ProgramData\AccessConnectorUpdate` if it is missing, checks it, locks it to Administrators and SYSTEM and, since 1.5.3, gives what is in it to Administrators and resets its permissions to that lock (a folder another account may have touched is refused, and that connector gets no report). Then it copies the helper script into it and adds a line to the tool's own log there. It installs and changes nothing else. Do not run it while another run is using that connector.
- A yellow line keeps exit code 0, so a scheduler that looks only at the exit code does not see it: search the output for `[WARN ]` as well.
- Verify marks a certificate only once it has expired. Read the `to <date>` on each line to plan a renewal (14.30).
- A scheduler cannot type an SSH key passphrase. Its account needs an SSH agent that holds the key, or a key of its own with no passphrase that only it can read (section 4.3). Connect once by hand as that account, to check each host key.
- Without `upgrade-paths.psd1`, on a connector version that does not use the Java4Shell patch, every line is yellow (`java flag 0/<n>`): search for `[ERROR]` only. With it (1.7.0), a missing flag turns a line yellow only on a version its `Patch` part lists, on the current generation. Since 1.7.0, with or without the file, a service of the other generation still registered turns a line yellow too, named on a line of its own (`also registered (other generation): ...`).
- With `upgrade-paths.psd1`, each connector also gets an `upgrade:` line saying what an upgrade to its group's installer takes (8.4). It does not change the colour.

**Tested:** Verify on all ten lab connectors, many times, matching independent checks, and Discover on all ten. With 1.5.1 on 2026-11-24: Verify on all ten through the new SSH transport, exit code 0 with every line green; and a stopped service on one connector gave a red line naming it, exit code 1, the error-log entry and the audit line `red=1`. With 1.5.3 on 2026-12-04: Verify on eight connectors in four groups, five with Kerberos Auth, each through the stock cmd.exe default shell: exit code 0, every line OK, keytab and certificate `ok` on each Kerberos Auth connector. Its staging folder step ran on folders that earlier versions had staged; read afterwards on two connectors, the folder was owned by Administrators, with inheritance off and only SYSTEM and Administrators on it, with full control. Not yet: the staging folder step refusing a folder, Verify from a real scheduler, and a red line for an empty or missing keytab, a wrong certificate, or a connector that cannot be read.

### 14.27 The fleet kept in Excel: change it and import it again

**You have:** `fleet.xlsx` in `FleetDeploy`, and the `fleet.psd1` written from it.

**You want:** to add or remove a connector, change a group's settings or point a group at a new installer, with the workbook as the one place where the fleet is changed.

1. Change the workbook. Keep `Fleet` as the first sheet. A group setting has one value: if a later row of the group repeats it, change it there too, or blank it. For a new installer, change `Installer`, `InstallerVersion` and `ExpectVersionPrefix` in cells formatted as Text. To remove a connector, delete its row.
2. Check it. Nothing is written and no connector is contacted. Read every note: they name the groups and connectors the new file would not have, the settings the current file has that the workbook leaves blank, and any files not yet in the staging folder.

```
./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx -DryRun
```

3. Write it. Because `fleet.psd1` already holds groups, you type `YES`, and the old file is kept as `fleet.psd1.bak-<date>_<time>`. From a script, add `-Yes`. To undo an import, copy the backup back over `fleet.psd1`.

```
./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx
```

4. Verify and rehearse the group you changed (section 8).

**Watch out:**

- Change the workbook, not the groups in `fleet.psd1`. Every import replaces all the groups with the workbook's, so a group changed only in `fleet.psd1` is lost at the next import (it is still in the backup).
- `StagingRoot`, `StagingFolders`, `CentralLogRoot`, `InstallScript` and `JavaPatchDir` have no column. Edit them in `fleet.psd1`; each import keeps them.
- Excel turns `26.10` in an ordinary cell into `26.1`. The template's `Fleet` sheet is formatted as Text; a workbook saved from Discover's CSV file is not, so format its version columns as Text before you type in them.
- Backup copies are never deleted. Remove old ones yourself.

**Tested:** Discover's drafts imported into scratch copies of the hand-written fleet files, which hold groups, with every setting the same apart from `ExpectVersionPrefix` (blank by design, and named by the import's note on settings the workbook leaves blank) and one real difference on a connector; and a file with no groups replaced without `YES`, with a copy kept. Offline only: the note naming the groups and connectors the workbook does not hold. In Microsoft Excel for Mac (16.115.1), the template opened with no repair prompt and kept its Text format (`26.10` typed into an empty `ExpectVersionPrefix` cell stayed `26.10`), and a copy saved by Excel imported with exactly the same plan as the template. Not yet: Excel for Windows, and a fleet file written by the import used for a real run.

### 14.28 Evidence for change control

**You have:** a change process that asks who ran what, when, against which connectors and with what result, and the state before and after.

**You want:** that record, from the tool's own files.

1. Save the state before the change:

```
pwsh ./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify -AuditLog ./logs/ `
    > ./verify-before.txt
```

2. Rehearse and run the change with `-AuditLog` and `-ErrorLog` on every command. Given a folder, the tool writes `connector-fleet-audit.log` and `connector-fleet-errors.log` in it. The audit log gets one line per run: the time, the user, the admin machine, the tool version, the mode, whether it was a dry run, the outcome, the number of connectors and the duration. For an upgrade, a dry run or a repair, the line also names the groups and says how many connectors failed; for Verify, how many could not be read and how many had a red line. Since version 1.5.5 it also names the accounts used on the connectors (`accounts=`, for example `ssh:administrator,runas:EXAMPLE\admin`; names only, never a password).

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 `
    -AuditLog ./logs/ -ErrorLog ./logs/
```

3. Save the state after the change, as in step 1, to `verify-after.txt`.
4. Collect the two Verify files; the audit and error logs; `FleetLogs/ConnectorUpgrade_<date>_<time>.csv` (tenant, connector, status, version before and after, exit codes, message); and each `FleetLogs/<group>_<connector>_<date>_<time>/` folder, which is a copy of that connector's logs with the passwords masked.
5. Add the commands you typed. The audit line names the mode and the outcome, not the switches.

**Watch out:**

- `-AuditLog` and `-ErrorLog` have no default. Without them, neither file is written.
- A run cut short writes no CSV file. Since version 1.5.5 a run stopped by Ctrl+C still writes its audit line, with `outcome=FAILED` and `stage=interrupted` (its exit code is then 0, so read the line), and one stopped by an error the tool did not expect writes `stage=unexpected`. A closed window may write nothing: note it yourself.
- Logs are copied back only by SSH runs. WinRM, staged and scheduled runs leave them on each connector.
- These files hold site details such as host, tenant and account names. The audit log is only ever added to, but the tool does not protect it: if it is your formal record, limit who can write to its folder.

**Tested:** connector logs copied back with no recorded password left in them, on every upgrade since the cleaning was added. The audit and error log lines were checked offline.

### 14.29 A Kerberos Auth connector was upgraded by hand, and Kerberos sign-in broke

**You have:** a Kerberos Auth connector that someone upgraded outside the tool. Since then, browsers warn about its certificate, or Kerberos sign-in through it fails. The Access console may still show it as healthy.

**You want:** Kerberos sign-in working again without a reinstall, and the fleet file in line with what is installed.

1. Look at it. After a silent upgrade the installer serves a self-signed certificate of its own instead of your PFX certificate. The keytab is empty as well if the upgrade ran from a sign-in that could not reach Active Directory.

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify -Tenant TENANT1 `
    -Connector connector2.example.local
```

2. If it shows `keytab EMPTY`: rehearse, then run `-Mode RepairKeytab` for that connector. It asks for a domain admin (section 9), and uses it only where the keytab is empty or missing.
3. If it shows `certificate SELF-SIGNED`: rehearse, then run `-Mode RepairCertificate`. Only the PFX password is asked, and only the Kerberos Auth service stops, for a few minutes, on a connector that does not already serve the PFX certificate.

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode RepairCertificate -Tenant TENANT1 `
    -Connector connector2.example.local -DryRun
```

4. Verify again: the line should show `keytab ok` and `certificate ok`. Then sign in through that connector with Kerberos.
5. If the hand upgrade installed a newer version than the group's installer, put that installer in `Installers` and change `Installer`, `InstallerVersion` and `ExpectVersionPrefix`. Otherwise the next run of the group stops at that connector, because the tool never installs an older version over a newer one.

**Watch out:**

- Trust Verify, not the console: the Access console has shown Kerberos Auth as active on connectors whose keytab was empty.
- A keytab repair resets the password of the connector's Active Directory account, only where the keytab is empty or missing. Kerberos sign-in through it stops for about a minute.
- The certificate repair refuses connectors in FIPS mode or with a proxy account (14.7, 14.24).
- A verbose installer log kept by whoever upgraded by hand can hold the passwords. The tool cleans only the logs in its own folder: find any others and delete them.

**Tested:** `-Mode RepairKeytab` on four connectors and `-Mode RepairCertificate` on five plus a test connector, with Kerberos sign-in through them afterwards. The faults there came from silent upgrades and from clean installs run under a local administrator. A dry run refused a connector newer than its installer on 2026-12-10 (step 5); a real run not yet.

### 14.30 A Kerberos certificate is about to expire

**You have:** Kerberos Auth connectors serving your PFX certificate, its end date coming up, and a renewed PFX that names every connector it is used on.

**You want:** the new certificate on every Kerberos Auth connector, one at a time, with no reinstall.

1. See the end dates: each Kerberos Auth connector's Verify line ends with `to <date>`.
2. Put the new PFX in `ChildCerts`. With the same file name, replace the old file, and keep the old one outside the staging folder until you are done. With a new name, change the group's `Pfx` (in the workbook, then import it, if you keep the fleet in Excel). Later upgrades then use the new PFX too.
3. Rehearse. For each connector the tool shows the certificate served now, the new PFX's end date and names, and whether a real run would change it.

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode RepairCertificate -Tenant TENANT1 `
    -DryRun
```

4. Put it on, then check that every connector shows the new end date, and test a Kerberos sign-in. On each connector in turn, only the Kerberos Auth service stops, for a few minutes. If one does not end well, its configuration is put back and the run stops there.

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode RepairCertificate -Tenant TENANT1
./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify -Tenant TENANT1
```

**Watch out:**

- The rehearsal notes a PFX that expires within 30 days, and refuses one that has expired or is not valid yet.
- When other groups use the same PFX, leave out `-Tenant`: every Kerberos Auth group with a `Pfx` is then done, one connector at a time.

**Tested:** `-Mode RepairCertificate` and its dry run on six connectors, with Kerberos sign-in afterwards. The certificate replaced there was the installer's self-signed one. Replacing a valid older PFX certificate takes the same path, but no such run is recorded.

### 14.31 Several admins share one staging folder

**You have:** one staging folder on a file share, used by more than one admin from more than one admin machine (a Mac and a Windows PC, say).

**You want:** everyone on the same tool and fleet without getting in each other's way, a record of who ran what, and the tool updated once for everyone.

1. Leave `StagingRoot` out of the fleet file. The tool then uses the folder above `FleetDeploy`, so the same file works from `/Volumes/...` on a Mac and from `\\server\share\...` on Windows.
2. Give each admin machine its own SSH key, authorise every public key on every connector (section 4.4 adds one line per key), and check each host key once from each machine (section 4.6). `Install-OpenSSHServer.ps1` takes several keys in one run (`-PublicKey` with a list, or `-PublicKeyFile` with one key per line) and only adds them, so a key authorised earlier stays; `Deploy-OpenSSH-GPO.ps1` does the same for every connector in an OU.
3. Agree who runs which group, and when. Everyone adds `-AuditLog` and `-ErrorLog` naming the same folder, so one audit log shows every run, with its user and machine.
4. To update the tool, pick a time when nobody is running it. In a clone of the repository, `git pull`: fleet files, workbooks, installers, configuration files, certificates and logs are not tracked, so a pull leaves them alone. `upgrade-paths.psd1` is tracked: a pull updates it, and stops when your copy has changes that the pull would overwrite, so set your edits aside first and compare them with the new copy. Otherwise copy over the two `FleetDeploy` scripts, `FleetDeploy\upgrade-paths.psd1` (since 1.7.0; without it no upgrade path is checked, section 7.3) and `Silent Install\Install-AccessConnector.ps1`, keeping the old ones (Implementation Guide, section 10). If you have edited your `upgrade-paths.psd1`, compare it with the release's copy before you replace it. Then check that both `FleetDeploy` scripts show the same version in `-Help`, and read `CHANGELOG.md`.

**Watch out:**

- There is no lock between admin machines, and the audit line is written only when a run ends. Two admins must never run against the same connector at the same time.
- Both `FleetDeploy` scripts must be the same version. Update every copy of the staging folder at the same time, and not while a scheduled job (14.8) is still waiting on a connector.
- When an admin or an admin machine leaves, delete its key's line from `C:\ProgramData\ssh\administrators_authorized_keys` on every connector. Neither script removes a key, and a key taken out of the GPO stays trusted on the connectors that already ran it. `Deploy-OpenSSH-GPO.ps1 -Help` (UNDOING IT) has a command to run on each connector.

**Tested:** the fleet file chosen with `-Fleet` and by default, and Verify from both staging copies after an update. Not yet: SSH modes from a Windows machine, several admins at once, and updating by `git pull`.

### 14.32 Connectors hardened to a security baseline

**You have:** connector servers hardened to a baseline (the CIS Benchmarks or a DISA STIG for Windows Server, say) that turns on *Include command line in process creation events*, or PowerShell module logging, often through a domain Group Policy. Every run stops on the first connector with `Not started: this server writes the command line of every new process to its Security event log ...` and `Blocked` (`DryRunFailed` in a dry run).

**You want:** the upgrade, with the passwords kept out of the event logs where the site allows it, or knowingly in them where it does not.

Why the tool stops: the vendor installer takes the configuration file, PFX, service account and proxy passwords only on its command line. With the first policy on, Windows writes that command line to the Security event log (event 4688), which is kept and often forwarded to a central log; with module logging, the passwords the helper is given go to the PowerShell event log. Nothing removes them afterwards, so by default the tool changes nothing on such a server.

1. Find out which policy is on, and where it comes from. On one connector, elevated (1 means on; `gpresult` names the Group Policy objects that apply):

```
reg query HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit `
    /v ProcessCreationIncludeCmdLine_Enabled
gpresult /r /scope computer
```

2. Best: have the policy lifted for the connectors during the window. Ask whoever owns the baseline for an exception (a GPO that turns it off, linked to the connectors' OU, or the baseline filtered so that it does not reach them), run `gpupdate /force` on each connector, check again as in step 1, and run the upgrade as usual. Put the policy back afterwards.
3. Where it cannot be lifted (Group Policy puts it back at the next refresh, change control does not allow the change, or the security team is alerted when it changes), accept the record for this run. Rehearse first; the dry run says which connectors have a policy on:

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun `
    -AllowPasswordsInEventLog
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -AllowPasswordsInEventLog
```

The plan shows `Event logs: -AllowPasswordsInEventLog: ...` and the YES prompt repeats it. Each connector with a policy on prints a yellow `WARN` naming the policy, its result in the summary says where the passwords may be kept, and the run ends by naming those connectors and the passwords to change.
4. After the run, change the passwords it used, so that what the logs keep is of no use: the configuration file password (a new configuration file with a new password, the old one deleted), the PFX password (the PFX exported again with a new one), the service account and proxy passwords (then set on the connector as when your site rotates them) and, where module logging was on, the Windows password of the domain admin account the scheduled task ran as.

**Watch out:**

- `-Yes` does not accept the record: a run with `-Yes` and without `-AllowPasswordsInEventLog` is still refused, so an unattended job (14.8) never puts passwords in a log without saying so.
- With the switch, a dry run keeps no password in the Security event log, because it starts no installer; under module logging the helper still reads the passwords, so they are kept there.
- Sysmon or endpoint security software that records process command lines keeps the passwords whatever the switch says, and the tool cannot see it. Where the connectors run any, change the passwords after every run.
- Both audit logs record the switch (`allowPasswordsInEventLog=`), with the connectors and policies, for change control (14.28).

**Tested:** offline only: the check, the warnings and the result note with stand-ins for the policy readers, and the switch through `job.json` in a Stage run with stand-ins for SSH. On one connector without Kerberos Auth (2026-12-09), with the process creation policy turned on for the test: the helper refused the dry run before reading its passwords, and with `-AllowPasswordsInEventLog` the dry run passed (Validation Record). Not yet run with module logging on, or in a real run with the switch.

### 14.33 See what a run will do on each connector, before anything changes

**You have:** connectors on different versions, some of them older, perhaps of the earlier generation (`Workspace ONE Access Connector`), SSH open to them, and a fleet file whose groups point at a new installer.

**You want:** to know before the change window what a real run will do on each connector, which ones it cannot upgrade directly and what to do about them, with nothing changed.

1. Check that `upgrade-paths.psd1` is in `FleetDeploy` beside the scripts, that it has an entry for the group's installer version, and that its entries agree with Omnissa's release notes for your versions (7.3). Set `InstallerVersion` in each entry whose installer file name carries no version.
2. Look at every connector. Each one gets an `upgrade:` line, such as `upgrade: 22.09.1.0 -> 26.10 needs 3 steps (24.07, 24.12.1.0, 26.10) (on-premises Access: stop at 26.05; see upgrade-paths.psd1)`.

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify -Tenant TENANT1
```

3. Dry run the group. After the sign-in check it reads each connector, read-only, and shows `ROUTE (DRY RUN)` before it asks for any password.

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun
```

For a group on 26.10 with one connector on 22.09.1.0 and one on 24.12.1.0, with the data file as shipped and no `StepInstallers`, the section reads as follows (colours left out):

```
 ROUTE (DRY RUN)
------------------------------------------------------------------------------
  TENANT1        connector1.example.local
      has    : 22.09.1.0 (Workspace ONE Access Connector)
      target : 26.10 (the group's installer)
      path   : 22.09.1.0 -> 24.07 -> 24.12.1.0 -> 26.10. 3 runs.
               (upgrade-paths.psd1; read 2026-12-14)
               (on-premises Access: -> 26.05 and stop)
      files  : 24.07     NOT NAMED - add it to StepInstallers
               24.12.1.0 NOT NAMED - add it to StepInstallers
               26.10     the group's installer
      route  : NOT DONE AS THE RUN STANDS. There is no listed direct upgrade
               from 22.09.1.0 to 26.10. Two ways on:
               A. Step by step: name the installer of 24.07 under
                  StepInstallers in the fleet file, then run the same command;
                  each run takes one step (3 runs).
               B. Uninstall and install fresh: run with
                  -ForceUninstallAndReinstall -Connector
                  connector1.example.local. The old connector is uninstalled
                  and 26.10 is installed with the same configuration file.
                  Nothing else of the old installation is kept. Add
                  -RemoveJava to also uninstall a Java program installed in
                  its folder.
               A real run STOPS at this connector. Connectors after it in this
               run are not attempted (as after any failure). Leave it out with
               -Connector, or settle it first.

  TENANT1        connector2.example.local
      has    : 24.12.1.0 (Access Connector)
      target : 26.10 (the group's installer)
      path   : 24.12.1.0 -> 26.10. 1 run.
               (upgrade-paths.psd1; read 2026-12-14)
               (on-premises Access: -> 26.05 and stop)
      hotfix : listed for 26.10; applied after the install (JavaPatchDir is
               named).
      route  : UPGRADE IN PLACE to 26.10.

  Note (26.10, from upgrade-paths.psd1): Record changed Java memory values of
        the services first and set them again afterwards (upgrade guide of
        December 2026, p.4).
  Note: Access does not support mixed versions of the User Auth service. Take
        all of them through the same step in the same change window.
```

Then comes the on-premises warning, because a real run installs 26.10, above the limit in the data file ("On-premises Access: a real run installs 26.10. The path data says 26.05 is the last connector version that supports Omnissa Access on premises 24.12.x ..."), and `RECOMMENDED` (8.6). The dry run then goes on to each connector: connector1 ends `DryRunFailed` with `A real run would STOP here: there is no listed direct upgrade from 22.09.1.0 to ...`, and connector2 gets its own result.

4. Read each entry. connector2 would be upgraded in place. connector1 would not, and because it comes first, a real run would stop there and leave connector2 untried.
5. For each connector marked to stop, choose a way on: step by step (14.34), or uninstall and install fresh (14.35). Or leave it out of the real run with `-Connector` for now and upgrade the others. Read the notes too: here the User Auth connectors would end on two versions, which Access does not support, so plan both in one change window.

**Watch out:**

- `ROUTE` is a forecast from the read. The install script decides again on each connector when the run reaches it.
- Over WinRM nothing is read before `YES`; a dry run shows each connector's route when its session opens (8.3). Stage shows no `ROUTE` (14.8).
- A connector the read could not reach shows `NOT READ`; its route is decided on the connector, by the same rules.
- The data file is only as current as its last edit. A version it has no entry for is upgraded with the path not checked, and `ROUTE` says so.
- `RECOMMENDED` lists Access console steps that the tool does not do. They are recommendations only, and only one has been tried with this tool: the services deleted in the console before an uninstall (14.35).

**Tested:** the read before `YES`, `ROUTE` and Verify's upgrade line ran on lab connectors of the earlier generation, in Verify and dry runs, on 2026-12-14 and 2026-12-15 (over WinRM too), and before three real runs on 2026-12-15 (14.34) and two real runs of `-ForceUninstallAndReinstall` on 2026-12-15 and 2026-12-16 (14.35). On 2026-12-14, a connector on 22.09.1.25 in a group on 26.10 got a route of the same kind as connector1's above (Validation Record). The entries above were produced offline from the tool's own code.

### 14.34 An older connector, step by step

**You have:** a connector whose installed version has no listed direct upgrade to its group's installer, such as connector1 on 22.09.1.0 in a group on 26.10 (14.33), and the installers of the versions in between. With the data file as shipped, a connector on 21.08 takes another path to 26.10, also in three runs: 21.08 -> 23.09.0.0 -> 24.12.1.0 -> 26.10. From 22.09.1.0 the data file also lists 23.09.0.0 as a first step, in a chain as short; the run takes 24.07, and takes 23.09.0.0 only when 24.07 is not named under `StepInstallers` and 23.09.0.0 is (`ROUTE` says so).

**You want:** it upgraded in place, one listed version per run, while the tenant's other connectors keep serving.

1. Read the `path` and `files` lines of its dry run (14.33): they name each version in between, and which installer is still missing.
2. Put those installers in `Installers`, and name them under `StepInstallers` at the top of the fleet file, outside the entries (section 8.5). These carry their version in the file name:

```
StepInstallers = @(
    'Installers\Access-Connector-Installer-24.07.0.0.exe'
    'Installers\Access-Connector-Installer-24.12.1.0.exe'
)
```

3. Dry run that connector again. Its entry in `ROUTE` now reads:

```
  TENANT1        connector1.example.local
      has    : 22.09.1.0 (Workspace ONE Access Connector)
      target : 26.10 (the group's installer)
      path   : 22.09.1.0 -> 24.07 -> 24.12.1.0 -> 26.10. 3 runs.
               (upgrade-paths.psd1; read 2026-12-14)
               (on-premises Access: -> 26.05 and stop)
      hotfix : listed for 26.10; applied by the run that installs it.
      files  : 24.07     Access-Connector-Installer-24.07.0.0.exe
               (StepInstallers)
               24.12.1.0 Access-Connector-Installer-24.12.1.0.exe
               (StepInstallers)
               26.10     the group's installer
      route  : A REAL RUN REACHES 24.07, NOT 26.10. There is no listed direct
               upgrade from 22.09.1.0 to 26.10. Two ways on:
               A. Step by step (a real run of this command): installs 24.07 in
                  place. Check the connector, then run it again for 24.12.1.0,
                  and again for 26.10.
               B. Uninstall and install fresh: run with
                  -ForceUninstallAndReinstall -Connector
                  connector1.example.local. The old connector is uninstalled
                  and 26.10 is installed with the same configuration file.
                  Nothing else of the old installation is kept. Add
                  -RemoveJava to also uninstall a Java program installed in
                  its folder.
```

A dry run installs nothing, so `ROUTE` speaks of the real run of the same command. After the summary the dry run says "connector1.example.local: A REAL RUN OF THIS COMMAND REACHES 24.07, NOT 26.10. Run it without -DryRun, then again for 24.12.1.0."

4. Take a snapshot of the server, do the console steps from `RECOMMENDED` that your own procedure asks for, then run it:

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 `
    -Connector connector1.example.local
```

5. The connector ends `Success`, and the run says `RUN AGAIN: this connector is on 24.07. Next step: 24.12.1.0. ...`. The summary shows `next 24.12.1.0` after its line, and "connector1.example.local: THIS RUN REACHES 24.07, NOT 26.10. Run the same command again for 24.12.1.0." The exit code is 0.
6. Check the connector: Verify, the Access console and a sign-in through it. Then run the same command again, and again, until `ROUTE` says `UPGRADE IN PLACE to 26.10` and the run ends without `RUN AGAIN`. Then put the connector back in the console's lists as you noted them.

**Watch out:**

- Each run takes one step on each selected connector that needs one, one connector at a time. A note warns when the User Auth connectors of a group would end a run on different versions, which Access does not support: take them all through the same steps in one change window.
- Between runs the connector is on a version in between. Whether that version works against your Access service was not tested by this tool.
- A step applies the fleet entry's settings, so a custom setting that is not in it may be reset. Hand edits to the service files, such as Java memory, are not carried through (the data file's note for 26.10 says so).
- In the data file as shipped, the 23.09.0.0 and 24.07 installers register `Workspace ONE Access Connector` and the 24.12 installers `Access Connector`, so the product name, the service names and the folder change at that step. Read the `JAVA_HOME` warnings in the run log (8.6). The installer leaves the old folder's entry in the machine `Path`; the install script removes it after that step (8.6).
- The configuration file is reused at every step. For a connector of the earlier generation a note says that the upgrade procedure limits the reuse of an old file; if the installer rejects it, make a new one in the Access console and run again.
- Kerberos Auth: on a step below the group's installer the PFX certificate may not be put back until the last step (8.5). Take such a connector out of the Kerberos method's service hosts and the load balancer pool first.
- The Java4Shell patch is applied by the run that installs a version `Patch` lists: here the last one.
- No step is taken with `-Parallel`, and `StepInstallers` is not used with `-Mode Stage` (8.5).
- The `path` line marks where the path passes the on-premises limit (`-> 26.05 and stop`). For connectors of an on-premises Access appliance, point the group at an installer no higher than the limit (8.6).

**Tested:** proven on one lab connector without Kerberos Auth, over SSH, on 2026-12-15: with the data file as shipped and the 23.09.0.0, 24.07 and 24.12.1.0 installers named, three runs of the same command, each after its dry run, took it from 22.09.1.25 to 24.07.0.0 (`RUN AGAIN`, `next 24.12.1.0`), to 24.12.1.0 (the step across the generations, with the `JAVA_HOME` warning; `next 26.10`) and to 26.10.0.0 with the hotfix, with `-Mode Verify` after each and the Access console after the first and the last (Validation Record). Their dry runs printed the words a dry run had before the change of 2026-12-15 (`THIS RUN REACHES 24.07`, and after the summary "Run the same command again for 24.12.1.0."); the words shown in step 3 came after them and have not run; so did the removal of the old `Path` entry, which that connector still has, and which has run since only after the uninstall and fresh install of 14.35. Not run: a step from 21.08 (its first step's dry run passed on 2026-12-15), and a step on a Kerberos Auth connector. The dry run of the first step had passed on 2026-12-14. Earlier, with 1.5.5 on 2026-12-10, one connector without Kerberos Auth went from 24.07 through 24.12.1 to 26.10, one run per step, by pointing its group at each installer in turn (14.18). That was before `StepInstallers` existed, and 1.5.5 did not recognise 24.07.

### 14.35 An older connector, uninstalled and installed fresh

**You have:** an older connector with no listed direct upgrade to its group's installer: one you would rather not take through each version (such as connector3 below, on 21.08 in a group on 26.10, which with the data file as shipped takes three runs step by step, 14.34), or one for which the data file knows no step path at all (a version below every version the data file names, or one from which no chain of listed upgrades reaches the group's installer; `ROUTE` then offers only this route). Another connector of its tenant keeps serving.

**You want:** it uninstalled and the group's installer installed fresh, with the settings of the fleet entry and the same configuration file.

1. Make the fleet entry describe the connector: every service it runs in `Services` (one left out is refused), `EnableFips` stated, a `Pfx` for Kerberos Auth, and `InstallerVersion` when the installer's file name has no version. Discover's "differs from fleet entry" note shows what differs (14.22, step 3):

```
./Invoke-AccessConnectorUpgrade.ps1 -Mode Discover `
    -Connector connector3.example.local
```

2. Write down what the fleet entry cannot hold, because the fresh install does not keep it: edited service `.xml` files (Java memory, JVM arguments), Citrix options, any other setting made by hand.
3. Dry run it, with the switch, on that connector only. Add `-RemoveJava` if a Java program installed inside the connector's folder is to go too. Nothing is uninstalled.

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun `
    -ForceUninstallAndReinstall -RemoveJava -Connector connector3.example.local
```

Its entry in `ROUTE (DRY RUN)`, then the notes for the run (among them that the procedure this route follows restarts the server after the uninstall, which this tool does not do):

```
  TENANT1        connector3.example.local
      has    : 21.08.0.1 (Workspace ONE Access Connector)
               services: DirectorySync, UserAuth      FIPS: off
               folder  : C:\Program Files\Workspace ONE Access
               server  : Windows build 20348
      route  : UNINSTALL, THEN FRESH INSTALL of 26.10
               (-ForceUninstallAndReinstall). Not an upgrade: nothing of the
               old installation is kept but the configuration file named in
               the fleet entry.
      java   : no Java program entry was found in the connector's folder. Its
               OpenJDK folder is checked after the uninstall and reported if
               it is still there.
      config : the configuration file of the fleet entry is reused. If the
               installer rejects it after the uninstall, no connector is
               installed until a new file is generated in the console; this
               tool cannot generate it.
      hotfix : listed for 26.10; applied after the install (JavaPatchDir is
               named).
      applies: from the fleet entry - services, ports, proxy, syslog, trusted
               roots, PFX, FIPS, install folder.
      LOST   : anything set by hand and not in the fleet entry - edited
               service .xml files (Java memory, JVM arguments), Citrix
               options, any other custom setting. Record them first; this tool
               does not restore them.
      note   : this starting version is not in the list the procedure names
               for this route; not proven.
      note   : not proven from this version (upgrade-paths.psd1 lists it as
               Unproven).
```

4. Do the console steps from `RECOMMENDED` that your procedure asks for, and take a snapshot of the server's virtual machine: it is the only way back besides the install.
5. Run it: the same command without `-DryRun`. Before `YES` a warning says that 1 connector will be uninstalled and installed fresh, that its services are down from the uninstall until the install has finished, and that the tool has no rollback.

```
./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 `
    -ForceUninstallAndReinstall -RemoveJava -Connector connector3.example.local
```

6. If it ends `RestartNeeded`, the connector is uninstalled and nothing is installed yet. Restart the server, then run the same command again: `ROUTE` then says "no connector: the last run uninstalled 21.08.0.1 and stopped for a restart (...)", and the run installs fresh.
7. Afterwards: Verify, the Access console (refresh its Connectors page: the connector registers again) and a sign-in through it. Apply the edits you wrote down, put the connector back in the console's lists, then do the tenant's next connector in a run of its own.

**Watch out:**

- No rollback. The ways back are the install, or reverting the snapshot, and a snapshot does not restore services deleted in the console.
- One connector of an Access tenant per real run. Fleet entries with the same configuration file, or connectors that report the same tenant URL, count as one tenant.
- The configuration file is reused. If the installer rejects it after the uninstall, no connector is installed until you make a new file in the Access console and run again.
- `-RemoveJava` removes only a Java program installed inside the connector's folder. A separate JRE or OpenJDK installed elsewhere is listed and left.
- What the uninstall leaves (the folder, a stale `JAVA_HOME`, `Path` entries) is reported in the run log. None of it is deleted, apart from machine `Path` entries whose folder is still missing after the fresh install has ended well (8.6). After a good install the summary names only what is still there. Read the `JAVA_HOME` warnings (8.6).
- Kerberos Auth: a `Pfx` is needed, `-SkipDomainCheck` is refused, and the domain admin is asked as for any Kerberos Auth install. A note says that the procedure this route follows puts the service account in Domain Admins during the install; that was not tested with the tool's silent install.
- Over WinRM the sign-in is asked before `YES`. Not with `-Parallel`, `-ParallelTenants` or `-Mode Stage`.
- A starting version that the data file's `ReinstallFrom` does not name is allowed, with a "not proven" note.
- A connector already on the installer's version is left alone: use `-ForceReinstall` for it (14.22).

**Tested:** proven on two lab connectors without Kerberos Auth, over SSH, each after its dry run: on 2026-12-15 one on 21.08.0.1 in a group on 26.05, with `-RemoveJava`, and on 2026-12-16 one on 21.08.0.1 in a group on 26.10, after its services had been deleted in the Access console (Validation Record). Each uninstall ended 0 and removed the old product, its services and its folder; no restart was needed; the fresh install ended 0, the hotfix was applied (flag 2/2), the old folder's `Path` entry was removed with the value saved first, the state file ended `ok` in its locked folder, and Verify was `[OK]`. `-RemoveJava` found no Java program entry, so nothing was removed. The summary still repeated the warnings said before the install (the `JAVA_HOME` warning and the two `Left after the uninstall` lines), which the installer and the run had put right; the check after the install, built on 2026-12-16 for that, has had no such line to judge on a connector yet. In the Access console each connector showed as one entry with both services active at the new version; the one whose services were deleted came back, and the console then took it into an authentication method's service hosts beside connectors on 26.10. Its dry run ran first on 2026-12-14 on three lab connectors of the earlier generation, two on 21.08.0.1 and one on 22.09.1.25, toward 26.10 and 26.05, also with `-RemoveJava` and with `-SkipJavaPatch` (Validation Record): `ROUTE`, its notes and `RECOMMENDED` before any password, and on the connector the install script's plan, what it notes before the uninstall (folder, generation, version, product code) and the warning for a machine `JAVA_HOME` inside the connector's folder; each ended `DryRunPassed`, with nothing uninstalled and no service restarted. On the 21.08.0.1 connectors the entry had the lines above (toward 26.05, with 26.05 in place of 26.10; with `-SkipJavaPatch`, a `hotfix` line saying that this run will not apply it) with `FIPS: not read` in place of `FIPS: off` (their `install.properties` has no `FIPS_ENABLED` line; the lab's fleet entries state `EnableFips = $false`, so this was not refused: an entry that does not state `EnableFips` is refused there, a refusal built and tested offline but not run on a connector), and `-RemoveJava` found no Java program entry in the connector's folder. A fleet entry whose `Services` left out an installed service was refused, in `ROUTE` and on the connector (`DryRunFailed`). Its three switch-conflict stops ran the same day, contacting nothing. On 2026-12-15 its dry run also ran on a connector of the current generation (24.12.1.0, where `ROUTE` said that an in-place upgrade is listed) and over WinRM, with the sign-in asked before `ROUTE`. Not run: the restart stops, the removal of a Java program by `-RemoveJava`, a Kerberos Auth connector (the certificate step after this route), a connector of the current generation, a real run over WinRM, and the state file read by a later run. The entry above was produced offline from the tool's own code. The forced reinstall at the same version, `-ForceReinstall`, is another route, proven in the lab (14.22).

## 15. What the tool does not do

These come up when planning a roll-out. Each has a way around it.

| Situation | Why | Do this instead |
|---|---|---|
| WinRM over HTTPS (port 5986), or WinRM from a Mac or Linux machine | WinRM mode opens ordinary remoting sessions on port 5985, and runs only on Windows | Allow port 5985 (remoting encrypts what it carries), or use SSH |
| Verify, Discover, Stage, the repair modes or the copy of logs over WinRM | They are built on SSH | Open SSH on at least the Kerberos Auth connectors (14.3), or use the routes on the server in section 5.1 |
| A port, jump host or other SSH option for a connector in the fleet file | A connector entry holds only `Host` and `SshUser` | Put them in the SSH settings file on the admin machine (14.4, 14.5) |
| Choosing SSH or WinRM per connector | `-Mode` applies to the whole run | One group per route, each run with `-Tenant` (14.3) |
| Connectors that allow neither SSH nor WinRM | Every mode that contacts a connector needs one of them | Copy the files to the server yourself and run `Install-AccessConnector.ps1` there by hand (Command Reference). That route is outside the tool's testing. |
| An upgrade started by a scheduler on the admin machine, or passwords kept for later runs | Passwords are only ever asked at prompts; a run with no terminal stops at the first one, with nothing changed | Stage, then `-Schedule` on each connector, which keeps them encrypted there until the job runs; the job then deletes itself, and Task Scheduler's copy of your Windows password with it (14.8) |
| Going back to an older version | The tool never installs an older version over a newer one | Restore the snapshot, or uninstall by hand and clean install the older version (14.25) |
| A snapshot before the change, or an automatic roll-back | The tool copies the keytab and the Kerberos configuration and restarts services after a failed install, but does not snapshot the server or undo an upgrade, or an uninstall of `-ForceUninstallAndReinstall` | Snapshot or back up the server before the window |
| Retiring a connector | There is no uninstall-only mode, and the tool never changes the Access console | Do it by hand (14.21, step 5) |
| Adding or removing one service on an installed connector | The vendor installer has no working silent way | Change `Services`, then `-ForceReinstall` that connector (14.22) |
| Changing services, FIPS mode or the install folder in the same run as an upgrade | `-ForceReinstall` uninstalls only at the same version | Upgrade first, then reinstall (14.22, 14.24) |
| Changing the service account, or its password, on an installed connector | No mode changes it in place, and the installer has no silent reconfigure | `-ForceReinstall` one connector at a time, typing the new password (not yet proven for this), or the installer's own modify flow on the server |
| Checking that a version suits the tenant's Access service | The tool installs whatever installer the fleet file names. Since 1.7.0 it warns when a run installs a version above the on-premises limit in `upgrade-paths.psd1`, but it cannot tell whether a tenant is on-premises | Read Omnissa's release notes and interoperability information (8.6) |
| Knowing Omnissa's upgrade paths by itself | Since 1.7.0 the tool checks each upgrade against `upgrade-paths.psd1`, its own copy of the paths, which is only as current as its last edit. Without that file, or for a version it has no entry for, the path is not checked | Keep the file beside the scripts, check its entries against the release notes, and add an entry for each new release (7.3) |
| Upgrading an older connector across a gap in one run | A connector with no listed direct upgrade to its group's installer is refused (since 1.7.0) | Step by step with `StepInstallers`, one run per step, or `-ForceUninstallAndReinstall` (8.5, 14.34, 14.35) |
| Access console steps: moving a connector out of its services, deleting its services before an uninstall | The tool never changes the Access console | Do them yourself. `RECOMMENDED` lists them before `YES`, as recommendations only; only the delete has been tried with this tool, once (8.6) |
| Restarting a server | The tool never restarts a server. A `-ForceUninstallAndReinstall` whose uninstall needs a restart stops with `RestartNeeded` | Restart it yourself, then run the same command again (8.5) |
| Changing `JAVA_HOME`, or removing what an uninstall leaves | The `JAVA_HOME` warnings only read, and leftovers are reported, never deleted, apart from machine `Path` entries whose folder is gone, removed after an install that ended well (since 1.7.0) | Use the commands each warning prints; remove the other leftovers by hand (8.5, 8.6) |
| Upgrading a `VMware Identity Manager Connector`, or a connector-like product the tool does not know | No connector installer upgrades the legacy family, and the tool refuses a product it does not know | Follow Omnissa's documentation for that product |
| Seeing that a connector's installed services differ from its fleet entry | Neither the plan nor Verify compares them | `-Mode Discover -Connector <host>` and its "differs from fleet entry" note |
| Kerberos Auth or Virtual App on a server outside the domain | The Kerberos set-up must create the server's account in Active Directory | Join the server to the domain first, or leave those services off it |
| A different Kerberos certificate for each connector of one group | `Pfx` is a group setting | One group per connector, with the same `ConfigFile` (14.11) |
| The Kerberos certificate step on connectors in FIPS mode or with a proxy account | The vendor script would clear the stored proxy password, and FIPS mode is untested with it | The installer's Add/Remove Services on the server |
| A warning before the Kerberos certificate expires | Verify marks a certificate only once it has expired | Read the dates in Verify; the repair's dry run notes a PFX that expires within 30 days (14.30) |
| A lock between two admins' runs | Nothing links separate runs | Agree who runs which group, and when (14.31) |
| Removing an SSH key from many connectors | The tool never changes the connectors' SSH set-up, and the scripts in `Prerequisites` only add keys, also through Group Policy | Delete the key's line from `C:\ProgramData\ssh\administrators_authorized_keys` on each connector (14.31); `Deploy-OpenSSH-GPO.ps1 -Help` (UNDOING IT) has a command for it |
| Removing the staged files from a connector after a run | There is no clean-up option yet | Delete them by hand if your policy requires it; keep `KeytabBackup` and `CertBackup` while you may need to go back |
| A health report that a monitoring tool can read | Verify gives text and an exit code: 1 when a connector could not be read or has a red line, 0 otherwise, yellow lines included. There is no structured report | Use the exit code; save the output and search it for the detail (14.26) |

## 16. Where to read more

| Document | Contents |
|---|---|
| https://github.com/SquidlyMan/Access-Connector-Automated-Upgrade | The repository: the latest release on its Releases page, and Issues for questions and problems |
| `README.md` | Overview and quick reference |
| `docs/Implementation-Guide.md` | Planning a roll-out, several domains or shares, scheduling, operations |
| `docs/Command-Reference.md` | Every mode and parameter |
| `docs/Fleet-File-Reference.md` | Every fleet file setting |
| `docs/Security.md` | How passwords and files are handled |
| `docs/Troubleshooting.md` | Problems and fixes |
| `docs/Engineering-Notes.md` | What was learned about the vendor installer |
| `docs/Validation-Record.md` | What has been proven in testing, and what has not |
| `FleetDeploy/upgrade-paths.psd1` | The supported upgrade paths, the versions the Java4Shell patch is for and the on-premises limit, as data, each entry with its source and the date it was read (7.3) |
| `CHANGELOG.md`, `ROADMAP.md` | History and what is planned |
| The scripts in `Prerequisites` | PowerShell 7 for the admin machine, OpenSSH Server for the connectors: each script explains itself with `-Help` (the macOS one with `--help`) |

## 17. Checklist: before an upgrade

Print this section, or open the Word guide, where the boxes can be ticked, and tick each line before the change window. A line with a set-up in brackets after its name applies only to that set-up. "The tool checks this" means that, when the line is not met, the tool halts before that connector's services stop or anything is installed there. The tool does not check the other lines, or only warns, so they are yours.

The checklist is for an upgrade of connectors that are already installed. A clean install on a new server needs the same lines, except the ones about the version already installed (section 10).

### 17.1 Decide the plan

- [ ] **Approval to use the tool.** Get change control and security to approve running an unsupported tool, provided as is, with domain admin and tenant passwords, against production connectors. Omnissa support covers the connector, not this tool (see the disclaimer at the start of this guide).
- [ ] **Inventory.** List every connector in scope: server name, domain, Access tenant, services, installed version and service account. `-Mode Discover` reads these over SSH and changes nothing; the Access console shows each tenant's connectors. (section 7.2)
- [ ] **Connectors per tenant and per service.** Count, for each tenant and each service, the connectors that run it. A tenant, or a service such as Kerberos Auth, served by one connector is out for that connector's whole upgrade: put that in the window and the user notice. (14.20)
- [ ] **Route.** Choose SSH or WinRM for each connector. SSH works from a Mac, Linux or Windows admin machine and is needed for Verify, Discover, Stage and the repair modes; WinRM needs a Windows admin machine. Put WinRM-only connectors in groups of their own. (section 3, 14.3)
- [ ] **Proven or not.** Read the Validation Record (`docs/Validation-Record.md`) for each route, mode, switch and setting you will use, and for the connector version you will install. Rehearse anything it does not list as proven on one connector, in a lab first. (section 16)
- [ ] **Order.** In each tenant, upgrade first, on its own, the connector you can best afford to lose, and sign in through Access while it is down. A wrong configuration file password shows only there, so the rest of the tenant stays online. (14.16)
- [ ] **Change window.** Get it approved: about ten minutes of services down per connector (9 to 18 in testing), more with `-ForceReinstall` or `-ForceUninstallAndReinstall` (and a restart, if the uninstall asks for one), a run per step for a connector taken step by step, one connector at a time in each tenant, plus time to check the first connector. (14.20)
- [ ] **Older connectors** (a connector with no supported direct upgrade to the target). Find them with Verify's `upgrade:` line or the `ROUTE` of a dry run, and choose for each: step by step (`StepInstallers`, one run per step, the installers of the versions in between) or `-ForceUninstallAndReinstall` (one connector of a tenant per run, everything set by hand lost, no rollback). The tool checks this, with `upgrade-paths.psd1` beside the scripts. (section 8.5, 14.33)
- [ ] **On-premises Access** (connectors of an on-premises Access appliance). Do not go above the on-premises limit in `upgrade-paths.psd1` (26.05, for on-premises Access 24.12.x, in the file that ships with 1.7.0): point those groups at an installer no higher. The tool only warns: it cannot tell whether a tenant is on-premises. (section 8.6)
- [ ] **Parallel or not.** The default does one connector at a time and stops at the first unhealthy one. `-ParallelTenants` can take two groups of one Access tenant down together, `-Parallel` every selected connector. Add `-ContinueOtherTenants` only when no other group of that Access tenant is in the run. (14.19)
- [ ] **Every User Auth connector of a tenant in one window** (tenants with more than one). Omnissa's 24.12 upgrade guide says that Access does not support mixing versions of the User Auth service. Keep groups on different versions for a while only when they serve different tenants. (14.23)
- [ ] **Service, FIPS and folder changes kept apart.** Upgrade with the services, FIPS mode and install folder each connector has now, and change them afterwards, at the same version, with `-ForceReinstall`. With a newer installer, `-ForceReinstall` does not uninstall, but it still turns off the FIPS mismatch check. (14.22)
- [ ] **No domain admin for Kerberos Auth** (only when none can be used). A Kerberos Auth connector is then refused, with nothing changed. `-SkipDomainCheck` upgrades it with an empty keytab: it ends `Unhealthy`, which stops the run there, and needs `-Mode RepairKeytab` by a domain admin straight after. (section 9)
- [ ] **Who is at the keyboard.** Plan for someone at the admin machine during the run. `-Yes` skips only the `YES` prompt: the configuration file, PFX, service account and proxy passwords are always typed at prompts. For a window with nobody there, see the next two lines. (section 8.3)
- [ ] **Run by hand on each server** (Stage, then `Run-Upgrade.cmd`). For each Kerberos Auth connector, a domain admin who signs in at the console or by an ordinary Remote Desktop session (not Restricted Admin). There is no health gate: wait for `"Status":"Success"` before a tenant's next connector. (14.14)
- [ ] **Scheduled run** (Stage, then `-Schedule`). Plan a Stage run without `-DryRun`, an elevated session on each connector, a time on the connector's own clock, the job account (a domain admin for Kerberos Auth) and its password, wide gaps within a group, and how to cancel. (14.8)
- [ ] **Neither SSH nor WinRM** (servers that allow no remote access). No mode of the tool reaches them. Plan to copy the files to each server and run the install there by hand. (section 15)
- [ ] **Several forests** (forests or domains without trust). One staging copy, fleet file, service account, PFX and domain admin per forest; no group mixes forests; no `-RunAsCredential` across forests; `-Fleet` on every command from a Mac or Linux machine. (14.9, 14.10)

### 17.2 From Omnissa

- [ ] **Release notes and upgrade guide.** Read Omnissa's release notes and upgrade guide for the target version, and for any version in between. Write down what they say about upgrade paths, Windows Server and .NET Framework, the Access service version, the configuration file and settings to give again. (14.16)
- [ ] **Supported upgrade path.** Check that Omnissa's release notes list each connector's installed version as one the target can be upgraded from. If not, get the installer of each step in between and plan a run per step, or plan `-ForceUninstallAndReinstall`. The tool checks this against `upgrade-paths.psd1`, and refuses a connector with no listed direct upgrade; without that file it runs any newer installer. (section 8.5, 14.18)
- [ ] **The data file agrees with the release notes.** `upgrade-paths.psd1` has an entry for the target version, with the versions it can be upgraded from as the release notes list them, and `Patch` lists the versions Omnissa's Java4Shell advisory names. Edit the file where it differs, with the source and date. A version it has no entry for is upgraded with the path not checked. (section 7.3)
- [ ] **Access service version and support.** Check Omnissa's release notes and its interoperability and lifecycle information: the target must work with your Access service version (an on-premises Access service can be too old for a new connector) and still be supported. (14.23)
- [ ] **Installer.** Download the connector installer `.exe` for the target version, and for any step in between, from Omnissa's download site. Put the same file in `Installers` of every staging copy, and name the installers of the steps under `StepInstallers`. The tool checks that they are there. (section 6, 8.5)
- [ ] **Java4Shell patch** (versions that need it). Check Omnissa's advisory for whether the target version needs the Java4Shell patch (HW-283446). If it does, download it and unzip it so that `Installers\Java4shellPatch\Java4shellPatch.bat` exists. When `JavaPatchDir` is on, the tool checks that it is there. (section 6)
- [ ] **RSA SecurID** (connectors on 20.10.x or earlier with RSA SecurID). Omnissa's 24.12 upgrade guide asks for that method to come out of the access policies before the User Auth connectors are upgraded, and for RSA Authentication Manager 8.2 SP1 or later. Check Omnissa's guide for your path.

### 17.3 From the Access console

- [ ] **Console access.** An administrator sign-in to the Access console of each tenant. You need it to make a configuration file, to see each connector's services and version under Integrations > Connectors, and to check the tenant before and after. The tool never changes the console.
- [ ] **Configuration file.** Each tenant's `es-config.json` in `Configs`, and named in `ConfigFile` of every group of that tenant. It holds the tenant's secrets: never open, print or share it. The tool checks this. (section 6)
- [ ] **A new configuration file?** Read the target version's release notes: some say an upgrade needs a newly made file, used from then on (26.05's and 26.10's do). Only then, or if a file or its password is lost, make one in the Access console under Integrations > Connectors, New. (quick start)
- [ ] **Configuration file password.** Each file's password, set when it was made. Omnissa's documentation asks for 14 characters or more, with a number, an uppercase letter and a special character; the tool refuses a double quote. A dry run checks only its form, not that it is right. (section 8.2)
- [ ] **Current tenant URL** (tenants that once used a legacy address such as `*.vmwareidentity.com`). Check Omnissa's KB 6001062 and KB 6001102, which say legacy tenant URLs were turned off in 2026. The tenant must use its current URL, with a configuration file made for it.

### 17.4 Certificates

- [ ] **Kerberos PFX** (Kerberos Auth with your own certificate). A PFX with its private key and the issuer's certificate, naming each connector's own full DNS name (a one-level wildcard passes), from an authority browsers trust, with more than 30 days left. In `ChildCerts`, named in `Pfx`. (14.11)
- [ ] **PFX file name** (groups with a `Pfx`). Letters, digits, dots, dashes and underscores only, with no `%`, `^`, `!` or double quote anywhere in its path. Name it after one of the certificate's names, such as `connector1.example.local.pfx`, so that Discover can recognise it. (14.11)
- [ ] **PFX password** (groups with a `Pfx`). Plain keyboard characters without `%`, `^` or a double quote; if it has one, export the PFX again. The dry run proves that it opens the PFX, but `%` and `^` show only after the install, which then ends `Unhealthy`. (14.11)
- [ ] **PFX encryption Windows can read** (a `Pfx` used on Windows Server 2016 connectors). Have it exported with TripleDES-SHA1 (`openssl pkcs12 -export -legacy`, or the Windows export option): Windows Server 2016 cannot open an AES256-SHA256 PFX, OpenSSL 3's default. The tool checks this, but reports a wrong password.
- [ ] **No PFX** (Kerberos Auth groups without `Pfx`). The installer then serves a self-signed certificate, issued by a new "Internal Root CA" at each upgrade. Plan how browsers, and any load balancer that checks it, will trust it each time. (14.17)
- [ ] **CA certificates to trust** (connectors that trust extra authorities). Every `.pem`, `.cer` or `.crt` file the connectors must trust, in the group's `TrustStore` folder (convert `.der` or `.p7b` first). Each run replaces the copy on the connector with this folder's files, so leave none out. (section 6)

### 17.5 Accounts and passwords

- [ ] **SSH sign-in account** (SSH). An account in each connector's local Administrators group with your key authorised: the built-in `administrator`, or another named in `SshUser` or `-SshUser`. `ssh administrator@connector1.example.local hostname` prints the server's name without a password prompt. The tool checks this. (section 4.6, 14.13)
- [ ] **WinRM sign-in** (WinRM). A domain account, `DOMAIN\name`, that is an administrator on the group's connectors: a domain admin for a Kerberos Auth group. It is asked once per group, or given with `-Credential`; your Windows sign-in is never used. The tool checks this. (section 5)
- [ ] **Service account** (Kerberos Auth or Virtual App). The account the services run as now (Discover reads it), as `DOMAIN\user` such as `EXAMPLE\svc-access`: enabled, not locked out, password not expired. Have its password. The tool checks this for Kerberos Auth groups only. (section 8.2)
- [ ] **Service account password** (Kerberos Auth or Virtual App). Letters, digits and `! ( & % @ / = ? * , . #` only, never a double quote. Omnissa's Kerberos documentation says other special characters make the Kerberos Auth install fail; the tool only warns. (section 8.3)
- [ ] **Domain admin** (Kerberos Auth). A domain admin of the connectors' own domain (`DOMAIN\user`), not locked out, and its password: each Kerberos Auth upgrade runs under it as a one-time task, to rebuild the keytab. Over WinRM, the WinRM sign-in is used. The tool checks this. (section 9)
- [ ] **Batch logon** (Kerberos Auth or `-Schedule`, hardened servers). The run-as account is not in "Deny log on as a batch job", it or Administrators is in any "Log on as a batch job" policy, and credential storage is allowed. If not, the task does not start, perhaps without saying why.
- [ ] **Other logon rights** (servers hardened to a DISA STIG or similar). The WinRM sign-in is not in "Deny access to this computer from the network". A domain admin running the upgrade by hand is in neither "Deny log on locally" nor "Deny log on through Remote Desktop Services".
- [ ] **Lockout threshold** (Kerberos Auth). Know it for the domain admin and service accounts. Each dry run and task start signs in to the domain, so type passwords with care. Under `-Parallel`, a wrong service account password is tried on a whole group's Kerberos Auth connectors at once. (section 8.3)
- [ ] **Active Directory changes agreed** (Kerberos Auth). Tell the Active Directory team that each Kerberos Auth install or upgrade resets, or creates in CN=Users, a user account named after the connector, with `HTTP/connector1` and `HTTP/connector1.example.local` on it. Check that no unrelated account has that name. (14.21)
- [ ] **Who types which password.** Agree who types each one, from a password manager, and that they will be there: per group, the configuration file, PFX, service account and proxy passwords, then the WinRM sign-in or domain admin. Never in a file or on a command line. (section 8.3)

### 17.6 The admin machine

- [ ] **Admin machine.** A Mac, Linux or Windows computer (Windows for WinRM) that reaches every connector on TCP 22 or 5985. It needs no internet access. If one of the connectors is the admin machine, do that connector last, on its own, or from another machine. (14.1)
- [ ] **PowerShell 7.** `pwsh --version` shows 7 or later. On Windows use `Prerequisites\Install-PowerShell7.cmd`, at the console or by Remote Desktop, or winget; on a Mac `Prerequisites/install-powershell7-macos.sh` or Homebrew; on Linux, Microsoft's instructions. The tool checks this. (quick start, step 1)
- [ ] **The tool.** The latest release ZIP from the Releases page, or a clone of the repository, as the staging folder. On Windows, unblock a downloaded ZIP before you unzip it (or start `pwsh -ExecutionPolicy Bypass`): otherwise PowerShell refuses to run the scripts. (section 6)
- [ ] **One release everywhere.** Every staging copy holds the same release of the two `FleetDeploy` scripts and `Silent Install\Install-AccessConnector.ps1`, and `-Help` shows the same version on both `FleetDeploy` scripts and, since 1.5.5, on the wrapper. Since 1.7.0 the helper refuses a job that an install script of an earlier release cannot take. Update only when nobody is running the tool and no scheduled job is waiting on a connector. (14.31)
- [ ] **SSH client** (SSH). `ssh` and `scp` on the PATH of the `pwsh` window you will use: `Get-Command ssh, scp`. macOS has them; on Linux, install the OpenSSH client package; on Windows, add the optional feature OpenSSH Client. The tool checks this. (14.1)
- [ ] **SSH key** (SSH). One key pair per admin machine, made with `ssh-keygen -t ed25519`, protected with a passphrase and loaded in the SSH agent, also when you name it with `-SshKey`: the tool never asks for a passphrase. The tool checks this. (section 4.3)
- [ ] **SSH settings** (SSH, when needed). An entry for the connectors in `~/.ssh/config` with `IdentityFile` and `IdentitiesOnly yes`, plus `Port` or `ProxyJump` where needed (the fleet file has no place for them); or `-SshKey` on every command. No `RemoteCommand` or `RequestTTY`. (section 4.7, 14.5)
- [ ] **Host keys checked by hand** (SSH). Connect once by hand from each admin machine to each connector, and answer yes only when the fingerprint matches the server's own. The tool trusts a host key it has never seen. After a rebuild, run `ssh-keygen -R <host>` first. (section 4.6)
- [ ] **Staging folder.** A folder on the admin machine or a mounted share with `FleetDeploy`, `Silent Install`, `Installers`, `Configs`, `ChildCerts` and `TrustedCerts`, readable only by admins: it holds configuration files and PFX files. Run from the copy that holds this tenant's files. (section 6)
- [ ] **Upgrade-path data file.** `FleetDeploy\upgrade-paths.psd1` beside the two scripts in every staging copy, from the same release or edited by you. Without it no upgrade path is checked (a `[note]` says so), and `-ForceUninstallAndReinstall` and `StepInstallers` stop the run. The tool checks that it can be read and has no fault. (section 6, 7.3)
- [ ] **Log folders writable.** You can write to `FleetDeploy/FleetLogs` (or the fleet file's `CentralLogRoot`) and any `-AuditLog` or `-ErrorLog` folder: create a file there to test. If `FleetLogs` cannot be made, a real SSH run stops at its first connector, marked `Error` after its work is done. (section 12)
- [ ] **A terminal that stays open.** Start the run by hand in a terminal, not from a scheduler or with its input redirected, on a machine that will not sleep or lose its connection: a run cut short can leave work running on a connector. (14.25)
- [ ] **WinRM trust** (WinRM). Use a Windows admin machine joined to the connectors' domain or one they trust. From a workgroup machine or an untrusted forest, or to a server outside the domain or named by IP address, set TrustedHosts yourself: the tool does not. (14.2)
- [ ] **Scheduled Verify** (Verify started by a scheduler around the change). Give the scheduler's account an SSH agent that holds the key, or a key of its own without a passphrase that only it can read, and check each host key once as that account. (14.26)

### 17.7 Remote access to each connector

- [ ] **OpenSSH Server and key sign-in** (SSH). OpenSSH Server running on each connector, with your public key authorised for an administrator. `Prerequisites\Install-OpenSSHServer.ps1` does it in one run, `Deploy-OpenSSH-GPO.ps1` for every connector in an OU, or follow sections 4.1 to 4.4 by hand. The tool checks this. (section 4)
- [ ] **SSH locked down** (SSH). On each connector, password sign-in turned off, and the existing OpenSSH firewall rule limited to the admin network: a narrower rule beside it limits nothing. `Install-OpenSSHServer.ps1 -AllowFrom <network>` does both. Windows Firewall must be on for the profiles the connector's networks use, or the limit is not in force: the script does not turn it on, and since 1.0.5 says `NOT in force` there. Keep the admin machine inside that network. (sections 4.2, 4.5)
- [ ] **A safe ssh folder** (before `Install-OpenSSHServer.ps1`, where `C:\ProgramData\ssh` exists). It must be owned by SYSTEM, Administrators or TrustedInstaller, with no extra write entries, no links and no host keys made by hand, or the script stops. Rename it aside as its `-Help` (NOTES, Folder) says. (section 13)
- [ ] **Features on Demand media** (Windows Server 2019 or 2022 connectors with no internet access). OpenSSH Server from Features on Demand media for each server's exact Windows build, or from a WSUS that supplies it, given as `-Source` to `Install-OpenSSHServer.ps1`. Windows Server 2025 already has it. (14.6)
- [ ] **Group Policy route** (SSH through `Deploy-OpenSSH-GPO.ps1`). An OU holding only the connectors, a domain-joined Windows machine with GPMC and the Active Directory module, an account that may create and link GPOs, the `-AllowFrom` networks, and a restart of each connector. (Implementation Guide, section 4)
- [ ] **SFTP subsystem** (SSH). Each connector's `C:\ProgramData\ssh\sshd_config` keeps the line `Subsystem sftp sftp-server.exe`: the tool copies its files with `scp`, which needs it. The tool checks this.
- [ ] **PowerShell remoting** (WinRM). `Test-WSMan connector1.example.local` answers; if not, run `Enable-PSRemoting -Force` elevated on the connector. Test-WSMan does not sign in, so also dry run one connector with the account you will use: an endpoint restricted below `FullLanguage` fails. The tool checks this. (section 5)
- [ ] **Kerberos Auth groups over WinRM** (WinRM, a group with Kerberos Auth). Run such a group with `-Mode SSH`, or set Microsoft's `spn_prefix` value on the admin machine after checking that each of its connectors' computer accounts holds `WSMAN/<name>` and `WSMAN/<fully qualified name>` (`setspn -C -L <name>`). Without one of the two, WinRM could not sign in to such connectors in the lab (`0x80090322`). The value applies to the whole admin machine, and only dry runs have been proven that way. (section 5.2; Troubleshooting, "0x80090322 on a Kerberos Auth connector")
- [ ] **CredSSP on both ends** (WinRM with `-Authentication CredSSP`, which has never been tried with this tool). Each connector needs the server role (`Enable-WSManCredSSP -Role Server`), and the admin machine the client role, delegated to the connectors. `Get-WSManCredSSP` shows both. Without either, that connector's session does not open. CredSSP delegates your credentials to each connector. In Microsoft's words, "CredSSP caches credentials on the remote server" and "You should enable CredSSP only in the most trusted environments." Never turn on the Windows policy that allows delegating fresh credentials with NTLM-only server authentication to make it work; of that setting Microsoft says: "This setting is less secure than both Kerberos authentication and certificate thumbprints, because credentials are sent to an unauthenticated server." (section 5.2)

### 17.8 Each connector server

- [ ] **Windows Server version.** Check Omnissa's system requirements for the target version: each connector must run a Windows Server version on its list (`winver` shows the version). (quick start)
- [ ] **.NET Framework 4.8.** Omnissa's system requirements ask for .NET Framework 4.8 or later, which Windows Server 2016 and 2019 do not ship. Check that `Release` under `HKLM\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full` is 528040 or more.
- [ ] **Sizing.** Check each connector's processors, memory and disk against Omnissa's sizing for the target version, and have your virtualisation team change any that fall short.
- [ ] **Time synchronisation.** Omnissa's requirements ask for time synchronisation on every connector. Check that `w32tm /query /status` shows a time source and a recent sync.
- [ ] **Windows PowerShell 5.1.** On each connector, `$PSVersionTable.PSVersion` in Windows PowerShell shows 5.1, which Windows Server includes. The tool starts it by name, so the OpenSSH default shell can stay cmd.exe. Over SSH, the sign-in check stops the run if it does not start; its version is not checked. (section 4.7)
- [ ] **Execution policy** (servers whose PowerShell settings come from Group Policy). In Windows PowerShell on a connector, `Get-ExecutionPolicy -List` must not show `AllSigned` or `Restricted` for `MachinePolicy` or `UserPolicy`: a Group Policy setting overrides the `-ExecutionPolicy Bypass` the tool starts its scripts with.
- [ ] **Free disk space.** At least 3 GB free on C: and room on the install drive of each connector. Each version's installer stays in `C:\ProgramData\AccessConnectorUpdate`: clear old ones if space is short, but keep `KeytabBackup` and `CertBackup`. The tool only warns.
- [ ] **No restart pending.** Install Windows updates and restart each connector before the window. If the installer asks for a restart, the server is not restarted for you: its connector services stay down until someone restarts it, and the run stops there. With `-ForceUninstallAndReinstall`, an uninstall that asks for a restart stops the run before the install, with no connector on that server until you restart it and run again. (14.20, section 8.5)
- [ ] **Product recognised.** Verify or Discover shows each connector's product: `Access Connector`, or since 1.7.0 the earlier `Workspace ONE Access Connector`. A `VMware Identity Manager Connector`, a connector-like product the tool does not know, and connector services without a product are refused. The tool checks this. (section 7.3)
- [ ] **JAVA_HOME** (older connectors, or connectors where Java was set up by hand). A machine or service-account `JAVA_HOME` that points into the connector's folder, or at a folder with no `bin\java.exe`, can stop a service after the change. The install script warns and prints the commands to check it; it never changes it. Check it before the window. (section 8.6)
- [ ] **No other installs in the window.** Pause patching and other software installs on the connectors for the window. Another installation in progress makes the vendor installer fail after the connector services have stopped.
- [ ] **Domain member** (Kerberos Auth or Virtual App). Each such connector is joined to the domain: `(Get-CimInstance Win32_ComputerSystem).PartOfDomain` is True. The tool checks this for Kerberos Auth. (section 10)
- [ ] **RSAT features** (Kerberos Auth). RSAT-AD-PowerShell and RSAT-ADDS-Tools installed on each Kerberos Auth connector: check with `Get-WindowsFeature RSAT-AD-PowerShell, RSAT-ADDS-Tools`. The vendor keytab step needs them; without them the upgrade ends `Unhealthy` with an empty keytab. (14.6)
- [ ] **Active Directory reachable** (Kerberos Auth). Each Kerberos Auth connector reaches a domain controller's Active Directory Web Services (TCP 9389) when signed in as the domain admin: `Get-ADDomain` answers there. The tool checks this. (section 9)
- [ ] **Event-log policies** (hardened servers). On one connector, check "Include command line in process creation events" and PowerShell module logging. If either is on, get an exception for the connectors during the window, or agree with security to use `-AllowPasswordsInEventLog`. The tool checks this. (14.32)
- [ ] **Command-line recording** (connectors with Sysmon or endpoint security software). Ask the security team whether it records process command lines. If it does, it keeps the passwords the installer gets, whatever the tool does: plan to change them after the run. (14.32)
- [ ] **Antivirus and EDR.** Agree with the endpoint team that nothing on the connectors quarantines or locks the staged installer, scripts or certificates, or blocks `powershell -EncodedCommand`, one-time scheduled tasks or cmd.exe started from `C:\ProgramData`. Check its console after the dry run.
- [ ] **Staging folder from earlier runs** (connectors staged by tool 1.5.2 or earlier, or by hand). `C:\ProgramData\AccessConnectorUpdate` holds nothing owned by another account, no permission entry of its own for another account, and no links. Else rename it aside, keeping `KeytabBackup` and `CertBackup`. The tool checks this. (section 13)
- [ ] **Another staging folder on the connectors** (only with `-RemoteStageDir`). A full local path, with folder names of letters, digits, dots, dashes and underscores, under a parent only administrators can change. Only a folder named `AccessConnectorUpdate` is locked to Administrators and SYSTEM.
- [ ] **No unfinished certificate change** (Kerberos Auth). Verify must not report "A certificate change started ... did not finish", and `cert-change-in-progress.json` must not be in `C:\ProgramData\AccessConnectorUpdate`. If it is, run `-Mode RepairCertificate` before the upgrade. (section 9)
- [ ] **Old installer logs** (first time with this tool on connectors installed by hand). Find `AccessConnector_MSI_*.log` and `AccessConnector_Uninstall_*.log` files outside the tool's `Logs` folder and delete them: they hold the passwords, encoded. Do not print them. (14.29)
- [ ] **Hand edits** (connectors tuned by hand). Write down each change made by hand, such as a service's Java memory in its `.xml` file, to apply again after the upgrade. Omnissa's release notes say that a changed Java memory setting must be set again. `-ForceUninstallAndReinstall` keeps nothing the fleet entry does not hold, Citrix options and other settings made by hand included. (14.16, 14.35)
- [ ] **Installed version against the installer.** No connector may be newer than its group's installer, because the tool never downgrades. One already on that version is skipped by the installer, but its certificate step, Java4Shell patch (which restarts services) and checks still run. The tool checks this. (section 8.2)
- [ ] **What stays on each connector.** Agree with security that the installer, configuration file, PFX, `job.json`, `KeytabBackup`, `CertBackup` and logs stay in `C:\ProgramData\AccessConnectorUpdate`, locked to Administrators and SYSTEM, and, since 1.7.0, the state file in `%ProgramData%\AccessConnectorUpgradeState`, which holds no secret, account or host name. The tool removes none of them. (section 15, 8.5)

### 17.9 The network

- [ ] **Names resolve.** Every `Host` in the fleet file resolves in DNS from the admin machine, spelt as the fleet file has it. Test with `ssh administrator@connector1.example.local hostname`, or `Test-WSMan connector1.example.local` over WinRM. The tool checks this. (section 4.6)
- [ ] **Port to each connector.** TCP 22 (SSH) or 5985 (WinRM) open from the admin machine, or the management subnet, to each connector through every firewall between them; nothing else is needed. Each SSH connection must open within 15 seconds. The tool checks this. (14.4)
- [ ] **Other firewalls** (endpoint firewall, or a firewall profile set by Group Policy). An endpoint-protection product's own firewall, or a Group Policy profile that ignores local rules, can drop port 22 while Windows Firewall allows it. Test with ssh, not ping. (section 13, 14.4)
- [ ] **Connector to tenant.** Each connector resolves its Access tenant and reaches it on outbound HTTPS 443, directly or through the proxy, as Omnissa's system requirements describe. The Access console shows each connector active before the window. A dry run does not test this. (14.6, 14.7)
- [ ] **Connector to directory and syslog.** Each connector reaches the domain controllers and other servers its services use, on the ports in Omnissa's system requirements for the target version, and the syslog server when `Syslog` is set. (14.4)
- [ ] **Browsers to Kerberos Auth** (Kerberos Auth). Users' browsers, or the load balancer, reach each connector by its own name on 443 or the `KerberosAuthPort` you set; a load balancer passes TLS through, and new servers are in its pool. (14.11)
- [ ] **Web proxy** (connectors behind a proxy). `ProxyHost`, `ProxyPort` and `NonProxyHosts` in the fleet entry, as Discover reads them, and with a proxy account `ProxyUser` and its password. With `ProxyUser`, a Kerberos Auth group with a `Pfx` ends `Unhealthy`: the certificate step refuses after the install. (14.7)

### 17.10 The fleet file

- [ ] **Fleet file chosen.** A fleet file in `FleetDeploy`: `fleet.psd1`, or another named with `-Fleet` or `-FleetConfig`. Check that the plan's "Fleet file" line names the one you meant: `fleet.<computer>.psd1`, and on Windows `fleet.<domain>.psd1`, are picked before `fleet.psd1`. (section 7, 14.10)
- [ ] **Top-level settings.** `InstallScript` names `Silent Install\Install-AccessConnector.ps1`. Leave `StagingRoot` out unless the files are not in the folder above `FleetDeploy`; set `StagingFolders` when there are several staging copies, and `CentralLogRoot` only to move the logs. (14.31)
- [ ] **Group names.** Each fleet entry has a `Name` of its own, used with `-Tenant`. Letter case and spaces around it do not count. Since 1.6.0 a run refuses a hand-written file with two entries of one `Name`, or an entry without one, before it asks anything or contacts a connector; Verify and Discover note it. The spreadsheet import cannot write such a file. (section 11.2)
- [ ] **Installer and version.** In each group, `Installer`, `InstallerVersion` and `ExpectVersionPrefix` name the target version (`26.10.0.0` and `26.10`, say), and change together at every release. With a wrong `ExpectVersionPrefix`, the first connector ends `Unhealthy` and the run stops. Set `InstallerVersion` whenever the installer's file name carries no version: `ROUTE` needs it, and `-ForceUninstallAndReinstall` refuses a connector without it. (14.18, section 7)
- [ ] **StepInstallers** (older connectors taken step by step). At the top of the fleet file, the installers of the versions in between, each a version `upgrade-paths.psd1` lists, with `InstallerVersion` for a file whose name carries no version. Not used with `-Mode Stage` or `-Parallel`. The tool checks that the files are there. (section 8.5, 14.34)
- [ ] **Services.** `Services` in each entry lists exactly what its connectors run now. Discover's "differs from fleet entry" note shows a difference; neither the plan nor Verify compares them. Connectors with other services go in groups of their own. `-ForceUninstallAndReinstall` refuses a connector that runs a service the entry leaves out. (section 11, 8.5)
- [ ] **ServiceAccount set** (entries with Kerberos Auth or Virtual App). `ServiceAccount` is in every such entry. A hand-written entry without it is not refused: no password is asked, and the install only warns. The spreadsheet import refuses such a group. (section 7)
- [ ] **Syslog** (connectors that send to syslog). `Syslog` lists each group's targets as `host:port`, checked against what the connectors use now: Discover reads them. Omnissa's release notes ask for syslog to be given again at an upgrade. (section 7.2)
- [ ] **FIPS mode** (connectors in FIPS mode). `EnableFips` matches how each connector was installed: Omnissa's documentation says FIPS mode cannot be changed in an upgrade. Even so, a Kerberos Auth group in FIPS mode with a `Pfx` ends `Unhealthy`. The tool checks this, except with `-ForceReinstall`. For `-ForceUninstallAndReinstall`, state `EnableFips` in the entry: the fresh install takes it from there. (14.24, section 8.5)
- [ ] **Install folder** (connectors not under `C:\Program Files`). `InstallDir` names the folder that holds `Access Connector`, such as `D:\Program Files`. An upgrade does not move a connector, and a different value brings only a warning. (14.24)
- [ ] **Ports** (connectors not on 8080, 8090, 443 and 8008). The four port settings match what each connector uses (Discover reads them): a setting left out gets the installer's default at the upgrade. Firewall and load-balancer rules match `KerberosAuthPort`. (14.24)
- [ ] **Java4Shell patch line.** `JavaPatchDir` is on (no `#`) when the target needs the patch, commented out when not; a new file from the import has it commented out. It is one setting per fleet file. With `upgrade-paths.psd1` the patch is applied only on the versions its `Patch` part lists, so one file can hold mixed versions; without it, use two files or `-SkipJavaPatch`. (14.23)
- [ ] **Connectors listed once.** Each server in one group, once, under one spelling, with `Host` as ssh or WinRM reaches it and `SshUser` where not `administrator`, in the order to be done. The tool refuses one spelling twice, not a short and a full name. (section 11.3)
- [ ] **No misspelt settings.** Read the notes above the plan in the dry run: a setting the tool does not know, such as `ProxyHots`, is only named in a note and then ignored. (14.7)
- [ ] **Spreadsheet** (fleet kept in Excel or CSV). Work on a copy of `fleet.example.xlsx`, keep the version columns as Text, and check it with `-ImportFleet ./fleet.xlsx -DryRun` until it shows no problems. Change the workbook, not the groups in `fleet.psd1`. (section 7.1, 14.27)
- [ ] **Discover first** (connectors installed before this tool). Run `-Mode Discover` with only the new installer in `Installers` and each `es-config.json` named after its tenant's host name. Then fill in every `fill:` in its `Notes`, and type `ExpectVersionPrefix`. (section 7.2, 14.16)

### 17.11 Rehearse before the real run

- [ ] **Verify** (SSH). `-Mode Verify` on every connector, output saved: exit code 0, no red line. Fix red lines first: `keytab EMPTY` with `-Mode RepairKeytab`, a wrong certificate with `-Mode RepairCertificate`. Verify writes a little on each connector, so it counts as a run. (section 8.1, 14.29)
- [ ] **PFX rehearsal** (Kerberos Auth groups with a `Pfx`). `-Mode RepairCertificate -Tenant TENANT1 -DryRun` shows the PFX's names and end date on each connector, and flags one it does not name. Add `-Reapply` where a connector already serves that PFX, to check the password characters too. (14.30)
- [ ] **Certificate step on a new version** (Kerberos Auth with a `Pfx`). After the install, the step uses the new version's vendor scripts, which the PFX rehearsal cannot see. Install the target on a lab connector with Kerberos Auth and run the PFX rehearsal there, with `-Reapply`. (14.18)
- [ ] **Dry run.** A day or more ahead, `-Tenant TENANT1 -DryRun` (with `-Mode WinRM` over WinRM) ends `DryRunPassed` on every connector, notes read. It cannot prove the configuration file password, a Virtual App-only service account password, the PFX's names and end date, or the path to the tenant. (section 8.2)
- [ ] **ROUTE read** (SSH, with `upgrade-paths.psd1`). In the dry run's `ROUTE`, every connector shows the route you planned, and none is marked `A real run STOPS at this connector` unless you will leave it out. The notes, the on-premises warning, the hotfix lines and `RECOMMENDED` are read. With `-ForceUninstallAndReinstall`, its own dry run, on the one connector, shows what is `LOST` and which Java it would remove. (section 8.4, 14.33)

### 17.12 On the day

- [ ] **Change-control evidence.** `-AuditLog` and `-ErrorLog` to an agreed folder on every command, Verify saved before and after, and the summary CSV and connector logs collected from `FleetDeploy/FleetLogs`. WinRM, staged and scheduled runs leave their logs on the connectors. (14.28)
- [ ] **Users told.** Tell users and service owners about the outage, above all for a tenant, or a service, that only one connector serves. (14.20)
- [ ] **Snapshot.** A virtual machine snapshot or backup of each connector, taken just before its upgrade, as Omnissa's upgrade guide advises: the tool takes none. Before a step, take one each time; before `-ForceUninstallAndReinstall` it is the only way back besides the install. On a restored Kerberos Auth connector the keytab holds the keys of the snapshot, which may be out of date (way-back plan). (14.25)
- [ ] **Way-back plan.** Restore the snapshot, or uninstall and clean install the previous version with `-Connector`, so keep its installer and fleet values. After a restore, check the domain trust (`Test-ComputerSecureChannel`). On Kerberos Auth, `-Mode RepairKeytab` acts only on an empty or missing keytab, so it does not renew a restored keytab that holds keys, even out-of-date ones; test a Kerberos sign-in through that connector after the restore. (14.25)
- [ ] **No other run.** As its own step, right before every command, Verify included: nobody else is running the tool on these connectors, and no run that "returned no result" is still going (check `result.json` there). Every mode but Discover replaces files a pending scheduled job will use. (14.31)
- [ ] **Console steps** (the ones you chose from `RECOMMENDED`). Done in the Access console before each connector, with the order of each list written down to put it back afterwards. They are recommendations only, and only the delete of a connector's services has been tried with this tool; the tool cannot check them. (section 8.6)
- [ ] **Test users ready.** A test user and a client for every sign-in method the connectors serve (a domain-joined browser for Kerberos), to sign in while the first connector is down and after each tenant. Plan the Access console check afterwards. (14.16)
- [ ] **Password changes agreed** (with `-AllowPasswordsInEventLog`, or software that records command lines). Agree to change, after the run, every password it used: a new configuration file with a new password, the PFX exported again, the service account and proxy passwords, and under module logging the domain admin's. (14.32)

<!-- disclaimer -->
> [!CAUTION]
> **LEGAL DISCLAIMER - UNSUPPORTED, USE AT YOUR OWN RISK**
>
> This script is an UNSUPPORTED utility. It is NOT an Omnissa product or offering, and it is not covered by any Omnissa support, maintenance, or service-level agreement.
>
> It is provided "AS IS" and "AS AVAILABLE", WITHOUT WARRANTY OF ANY KIND, express or implied, including but not limited to the implied warranties of merchantability, fitness for a particular purpose, title, and non-infringement.
>
> YOU USE IT ENTIRELY AT YOUR OWN RISK. You are solely responsible for validating its behaviour, for safeguarding the credentials you supply to it, and for any effect it has on your environment or data.
>
> TO THE MAXIMUM EXTENT PERMITTED BY LAW, NEITHER OMNISSA NOR THE AUTHOR SHALL BE LIABLE FOR ANY CLAIM, LOSS, OR DAMAGES WHATSOEVER - direct, indirect, incidental, special, exemplary, or consequential (including loss of data, revenue, or profits) - arising from or in connection with the use of, or inability to use, this script.
>
> Use of the Omnissa products is governed by your agreement with Omnissa; customers assume all responsibility for automated changes to them.
<!-- /disclaimer -->
