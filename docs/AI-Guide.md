# AI Guide

## How to use this file

This file is for an AI assistant (a chat model or a coding agent) that an administrator points at this repository. It gives the assistant what it needs to explain the tool, pick the right mode and switches, read results and logs, and troubleshoot. It is a dense summary, not a replacement for the documents.

- **Tool version described: 1.7.0.** 1.7.0 is built and tested offline. It is not yet released. On 2026-12-14 it ran on three lab connectors of the earlier generation (21.08.0.1 and 22.09.1.25), under Windows PowerShell 5.1 there, in `-Mode Verify`, `-Mode Discover` and dry runs only, apart from a command without `-DryRun` that stopped before `YES` (a step with `-Parallel`). On 2026-12-15 it ran Verify and dry runs again (over WinRM too) and three real runs over SSH that took one of them step by step from 22.09.1.25 to 26.10. Two changes of 2026-12-15 came after those runs: the words of a dry run, and the removal of machine `Path` entries whose folder does not exist after a good install. With them, on 2026-12-15 and 2026-12-16, route B (`-ForceUninstallAndReinstall`) uninstalled the other two (21.08.0.1) and installed them fresh, at 26.05 and 26.10, over SSH, each after its dry run: the `Path` cleanup ran after each install, and the dry run of 2026-12-16 showed the new start line (of the dry run of 2026-12-15 only the end of the screen was kept). On 2026-12-17 and 2026-12-18, as committed locally on 2026-12-16 (commit `c62a4b0`), it ran again over SSH on two connectors without Kerberos Auth: a rerun on a connector already on its target, which installed nothing and restarted no service, dry runs of both force switches, and its first real `-ForceReinstall`, at 26.10.0.0; the check of 2026-12-16 of the warnings after a good install had no earlier warning to judge in that install, so it stays built, not proven. No clean install on a server without a connector has run with it. It contains 1.6.0 (also never released). The last released version is 1.5.6. Check the version the administrator has with `-Help` (the three scripts must show the same version).
- **The linked documents are authoritative.** Where a document says more, or says something else, the document is right and this file is wrong. Each script's `-Help` shows the same reference on screen.
- **Read order:** this file once, whole. Then, for each question, the document the table below names. Before calling any path "tested", read the [Validation Record](Validation-Record.md).
- **Placeholders** in this file: `TENANT1`, `TENANT2`, `connector1.example.local`, `EXAMPLE\svc-access`, `EXAMPLE\admin`, `~/.ssh/connector_ed25519`. Real names never go in the repository.
- **Commands** assume a PowerShell 7 (`pwsh`) window in the `FleetDeploy` folder. From another shell, put `pwsh` in front (`pwsh ./Invoke-AccessConnectorUpgrade.ps1 ...`). On Windows, `.\` works as well as `./`.

| Question | Document |
|---|---|
| From nothing to a first upgrade; SSH on Windows Server; worked use cases; the checklist before an upgrade | [Getting Started](Getting-Started.md) |
| Planning a roll-out, change windows, routine operations, rolling back | [Implementation Guide](Implementation-Guide.md) |
| Every mode, switch, status and output line | [Command Reference](Command-Reference.md) |
| Every fleet file setting, spreadsheet column, `upgrade-paths.psd1`, Discover | [Fleet File Reference](Fleet-File-Reference.md) |
| What happens inside a run, the version gate, the routes for older connectors | [How It Works](How-It-Works.md) |
| Passwords, logs, staging folders, what never to attach to a report | [Security](Security.md) |
| A message: its cause and what to do | [Troubleshooting](Troubleshooting.md) |
| What was learned about the vendor installer | [Engineering Notes](Engineering-Notes.md) |
| What is proven by a real run, and what is only built | [Validation Record](Validation-Record.md) |
| What changed in each version | [CHANGELOG](../CHANGELOG.md) |

## Rules for an assistant

These are not optional. They come from the project's rules and from how the tool protects secrets and servers.

1. **Never ask for, accept, print, store or log a password, key, passphrase or token.** The tool asks for every password itself, at hidden prompts, at run time. Never put a password in a command line, a fleet file, a spreadsheet, `job.json`, a script, an environment variable or chat. If an administrator pastes one, do not repeat it; tell them to change it. `-Credential (Get-Credential)` and `-RunAsCredential (Get-Credential)` are fine: they prompt.
2. **Never print secret files or lines.** Never print, quote or ask for the content of an `es-config.json` (any tenant configuration file), a PFX, a private key or a keytab. Never print the `Adding AW... property` lines of an `AccessConnector_MSI_*.log`: they carry base64-encoded passwords in a log not yet cleaned. Count them instead. `install.properties` on a connector holds client secrets and `SSL_CERT_PASS`: read it only by line name, never whole.
3. **Real runs are the administrator's to start.** That covers `-Mode SSH` and `-Mode WinRM` without `-DryRun`, `-Mode Stage`, `-Mode RepairKeytab`, `-Mode RepairCertificate`, `Run-Upgrade.cmd`, the helper's `-Schedule`, and every `Prerequisites` script. Suggest the command; the administrator runs it and types the passwords. A coding agent may itself run only `-Help` (`--help` for `install-powershell7-macos.sh`) and the offline checks (`sh tools/check_scripts.sh`), unless the administrator tells it in the same conversation to run something else. `-Mode Verify` and `-Mode Discover` also contact connectors (Verify copies a script and locks a folder there).
4. **Dry run first.** Before every real run, suggest the same command with `-DryRun`, and read its ROUTE and each connector's result. The same for `-ImportFleet` and the repair modes. A dry run asks no `YES`.
5. **Check that no run is active before suggesting another.** The tool has no lock between admin machines or windows. Ask whether another admin, another window or a scheduled job is working on the same connectors, as its own step, before every command, `-Mode Verify` included. Every mode but Discover replaces files that a pending `-Schedule` job on that connector will use, so also ask whether a job is booked there. A run that ended with `the connector returned no result` may still be working on that connector.
6. **One connector at a time is the default for a reason.** Inside a group, connectors run one after another, so a group of two or more keeps one online; a real run stops at the first connector that does not succeed; a wrong domain admin password is tried once, not on every connector. Suggest `-Parallel` or `-ParallelTenants` only when the administrator accepts the downtime, and say that neither has made a real run.
7. **Say what is proven and what is only built.** Check the [Validation Record](Validation-Record.md) before calling a path safe or tested. Everything new in 1.6.0 and 1.7.0 is built and tested offline only, apart from what 1.7.0's Verify, Discover and dry runs of 2026-12-14, and its stop before `YES` of a step with `-Parallel`, proved (below).
8. **Version-neutral.** The tool is not tied to one connector version. The version installed is whichever installer the fleet file names. Connector versions in this file are examples, or the data `upgrade-paths.psd1` shipped with. Do not tell an administrator that a version or an upgrade path is supported: send them to Omnissa's release notes and to their copy of `upgrade-paths.psd1`.
9. **Do not invent.** If a switch, mode, fleet key, status or message is not in the [Command Reference](Command-Reference.md), the [Fleet File Reference](Fleet-File-Reference.md), [Troubleshooting](Troubleshooting.md), [Getting Started](Getting-Started.md) or the script's `-Help`, treat it as not existing. Quote messages as the documents give them. When unsure, say so and point to `-Help` or the document.
10. **No site details** in anything written to the repository or a public issue: use the placeholders. Before a log or message goes into an issue, replace host, tenant, domain and account names.
11. **Snapshots are the administrator's.** The tool takes none and has no roll-back. Before `-ForceUninstallAndReinstall` a snapshot is the only way back.
12. **Know what the tool never does:** restart a server, change `JAVA_HOME`, delete what an uninstall leaves (one exception since 1.7.0: after an install that ended well, machine `Path` entries whose folder does not exist are removed, a copy of the value saved first), do any Access console step, downgrade a connector. Do not tell an administrator it will.
13. **Never suggest** `msiexec ... REMOVE=<feature>` to remove a service (it fails and blanks saved settings; [Engineering Notes](Engineering-Notes.md#a-silent-feature-removal-does-not-work)). Change `Services` and use `-ForceReinstall` instead.

## What the tool is

Access Connector Automated Upgrade installs, upgrades and repairs Omnissa Access Connectors (the Directory Sync, User Auth, Kerberos Auth and Virtual App services on Windows Server) from one admin machine, one connector at a time per group, with checks before and after every change. Omnissa Access was formerly VMware Workspace ONE Access, and before that VMware Identity Manager.

It is an unsupported community tool: not an Omnissa product, not covered by Omnissa support, provided "as is" with no warranty (MIT licence). Every run prints a yellow `UNSUPPORTED` notice first; `-Help` shows the full disclaimer.

### The scripts and the data files

| File | Runs on | PowerShell | Role |
|---|---|---|---|
| `FleetDeploy/Invoke-AccessConnectorUpgrade.ps1` (orchestrator) | The admin machine: macOS, Linux or Windows | 7 or later (`pwsh`); refuses Windows PowerShell 5.1 | Reads the path data and the fleet file, prints the plan, checks SSH sign-in, reads each connector and shows ROUTE (1.7.0), asks `YES` and the passwords, copies the payload, starts the helper, applies the health gate, writes the summary. Also `-ImportFleet` and `-Mode Discover`. |
| `FleetDeploy/Invoke-ConnectorUpgradeLocal.ps1` (helper) | Each connector, elevated | Windows PowerShell 5.1 | Records the state before, runs the wrapper, puts the Kerberos certificate back, runs the hotfix, checks health, cleans the vendor log, returns a result. Runs by hand only after `-Mode Stage`. |
| `Silent Install/Install-AccessConnector.ps1` (wrapper) | Each connector | Windows PowerShell 5.1 | Pre-flight checks, the version gate, (1.7.0) the uninstall of `-ForceUninstallAndReinstall`, stops the services, runs the vendor installer silently, starts the services, checks the keytab, cleans the vendor logs, writes its logs and (1.7.0) the state file. Can be run alone on one server. |
| `FleetDeploy/upgrade-paths.psd1` (path data, 1.7.0) | Read on the admin machine only; sent to connectors inside `job.json` | Data | The supported upgrade paths, the versions the hotfix is for, the on-premises limit. The only place connector versions live. |
| `FleetDeploy/fleet.psd1` or `fleet.<name>.psd1` (fleet file) | The admin machine | Data | Connector groups, their connectors, files and settings. No passwords. |
| `Prerequisites/` | Admin machine or connectors | Own versions | Set-up scripts for OpenSSH Server and PowerShell 7 ([Command Reference](Command-Reference.md#the-set-up-scripts-in-prerequisites)). |

The orchestrator, the helper and the wrapper carry the same version and are released together. Keep `upgrade-paths.psd1` beside the two `FleetDeploy` scripts and copy it with them.

### SSH and WinRM

| | SSH (default) | WinRM |
|---|---|---|
| Admin machine | Any with `ssh` and `scp` on the PATH (Discover needs `ssh` only) | Windows only |
| Sign-in | Key only; `ssh` runs in batch mode and never asks a password. Account: a member of the connector's local Administrators (default `administrator`) | A domain account, asked once per group (or `-Credential`); administrator on the connectors, domain admin for Kerberos Auth groups |
| Modes | SSH, Stage, Verify, Discover, RepairKeytab, RepairCertificate | WinRM only |
| Logs copied back | Yes | No (they stay on the connector) |
| Port | 22 | 5985 (HTTP; no WinRM over HTTPS) |

### What is proven where

- SSH modes from a macOS admin machine: proven. From Windows or Linux: built, not proven.
- WinRM to connectors without Kerberos Auth: a real upgrade with tool 1.0.x only (2026-11-21); dry runs with 1.5.1 and 1.5.5.
- WinRM to Kerberos Auth connectors: dry runs only, with Microsoft's `spn_prefix` value set on the admin machine. Without it the sign-in fails with `0x80090322`. A real upgrade this way is not proven. `-Authentication CredSSP` has never been tried.
- Connector versions run so far: 24.12.0.0, 26.05.0.0 and 26.10.0.0, and on one connector (2026-12-10, tool 1.5.5) 24.07.0.0 and 24.12.1.0. 1.5.5 does not recognise the earlier generation: it reported the 24.07 install `Unhealthy` (`only 0 of 3 services running`), and the next upgrade showed no starting version. 1.7.0 recognised that generation on 2026-12-14, in Verify, Discover and dry runs on three cloned lab connectors on 21.08.0.1 and 22.09.1.25 (each read as `Workspace ONE Access Connector`), and on 2026-12-15 took the 22.09.1.25 one to 24.07.0.0, 24.12.1.0 and 26.10.0.0 in three real runs, and on 2026-12-15 and 2026-12-16 uninstalled the two 21.08.0.1 ones and installed 26.05.0.0 and 26.10.0.0 fresh. Connector servers run so far: Windows Server 2022 and 2019.
- Last tool version that ran on connectors: 1.7.0, not released (Verify, Discover and dry runs on three lab connectors of the earlier generation, 2026-12-14 and 2026-12-15, over WinRM too; and on one of them three real runs over SSH, two steps and an upgrade in place, 2026-12-15; and on the other two route B, an uninstall and fresh install each, 2026-12-15 and 2026-12-16). Last released version that ran: 1.5.6 (Verify on all ten lab connectors, and an SSH dry run through the scheduled task, 2026-12-12). Two WinRM dry runs of a pre-release 1.5.6 build (2026-12-11) on a Kerberos Auth group opened no session (`0x80090322`, then a refused sign-in), so no 1.5.6 helper or wrapper has run over WinRM. Last real upgrades: 1.7.0 (2026-12-15, one connector, over SSH); last uninstalls and fresh installs: 1.7.0 (route B, 2026-12-15 and 2026-12-16, two connectors, over SSH); last real installs on a server without a connector: 1.5.5. Last repairs that changed a connector: 1.3.0 (certificate) and 1.2.x (keytab).

### Requirements in short

- **Admin machine:** PowerShell 7 or later. SSH modes need `ssh` and `scp`; WinRM needs Windows. No internet access needed: the tool downloads nothing. The staging folder must be readable from it.
- **Connectors:** Windows Server with Windows PowerShell 5.1; OpenSSH Server with key sign-in, or PowerShell remoting. At least 3 GB free on C: (the tool only warns). Neither PowerShell module logging nor *Include command line in process creation events* (event 4688) may be on, or the connector is refused (`Blocked`; `DryRunFailed` in a dry run) unless `-AllowPasswordsInEventLog` is given. Kerberos Auth connectors also need the Windows features RSAT-AD-PowerShell and RSAT-ADDS-Tools, a domain membership, and Active Directory Web Services (TCP 9389) reachable.
- **Files:** the installer `.exe`, each tenant's `es-config.json`, a PFX for Kerberos Auth, optional CA certificates, optional Java4Shell hotfix folder, optional in-between installers (1.7.0). Details: [Getting Started, quick start](Getting-Started.md#quick-start).

## Task to command

Add `-SshKey ~/.ssh/connector_ed25519` to SSH-mode commands unless the administrator's SSH settings file already names the key for these hosts ([Getting Started 4.7](Getting-Started.md#47-tell-ssh-which-key-to-use-optional)). Add `-AuditLog ./logs/ -ErrorLog ./logs/` to every command that should leave a record. Every real run here is for the administrator to start.

| Task | Mode and switches | Example command | Notes |
|---|---|---|---|
| See every connector's state | `-Mode Verify` | `./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify` | SSH only. Asks no password. Changes no connector setting, but makes and locks the staging folder and copies the helper there. Exit 1 on a red line or an unread connector. Proven. |
| Draft a fleet spreadsheet from installed connectors | `-Mode Discover` | `./Invoke-AccessConnectorUpgrade.ps1 -Mode Discover -Connector connector1.example.local,connector2.example.local` | SSH only. Read-only, copies nothing, asks no password; needs no fleet file with `-Connector`. Writes `fleet.discovered_<stamp>.csv` (`-ExportCsv` for another path). After a partial read (`-Tenant` or `-Connector` leaving out some of the fleet file's connectors) it also writes `fleet.discovered_<stamp>.psd1`, with the top-level settings and no groups: import the draft into that file, as the printed commands do. Imported into the original, the groups the draft does not hold are dropped. Proven with 1.5.0; with 1.7.0 it ran on three lab connectors of the earlier generation (2026-12-14). |
| Check a spreadsheet | `-ImportFleet <file> -DryRun` | `./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx -DryRun` | Contacts nothing, writes nothing. Repeat until it shows no problems. |
| Write the fleet file from it | `-ImportFleet <file>` | `./Invoke-AccessConnectorUpgrade.ps1 -ImportFleet ./fleet.xlsx` | Writes `fleet.psd1`, or the `-Fleet`/`-FleetConfig` target. Replacing a file that holds groups needs `YES` (or `-Yes`). The old file is kept as `<file>.bak-<yyyyMMdd_HHmmss>`. |
| Dry run of a group | `-Tenant <name> -DryRun` | `./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun` | Copies the payload and runs every pre-flight check; installs nothing. Passwords are asked. Read ROUTE and each status. Proven (many versions). |
| Real upgrade of a group | `-Tenant <name>` | `./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -AuditLog ./logs/ -ErrorLog ./logs/` | Plan, sign-in check, ROUTE, `YES`, passwords, then one connector at a time. Stops at the first connector that does not succeed. Snapshot first. About ten minutes per connector (9 to 18 in testing). |
| One connector only | `-Tenant <name> -Connector <host>` | `./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -Connector connector1.example.local` | The usual first real run of a tenant: a wrong configuration file password shows only on the first connector. The host keeps its group's settings. |
| The same over WinRM | `-Mode WinRM` | `.\Invoke-AccessConnectorUpgrade.ps1 -Mode WinRM -Tenant TENANT2 -DryRun` | Windows admin machine. Domain sign-in asked per group, or `-Credential`. Kerberos Auth groups: see [Kerberos Auth](#kerberos-auth). |
| Clean install on a new server | As an upgrade | `./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -Connector connector3.example.local` | Add the host to the group's `Connectors` first. The run says `No connector services are registered on this server yet`. Proven over SSH (with Kerberos Auth through the scheduled task, 1.5.5); not over WinRM. |
| Reinstall at the same version | `-ForceReinstall` | `./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -Connector connector1.example.local -ForceReinstall` | Acts only on a connector already on the installer's version: uninstall, then fresh install. The fresh install takes every setting from the fleet entry, so anything set by hand on the connector is lost: run `-Mode Discover -Connector <host>` first, and its notes name settings that differ. If the install fails after the uninstall, no connector is left; the same command then installs fresh. Always name the connector: the plan and the `YES` warning do not say the switch is on. Proven over SSH (1.3.0, 1.5.0, 1.5.5); not over WinRM. |
| Change which services are installed | `Services` in the fleet file, then `-ForceReinstall` | Move the host to an entry with the wanted `Services`, then the command above | The tool's only route: the vendor installer cannot add or remove a service silently on an installed connector, so a clean reinstall is the supported automated route. After removing Kerberos Auth, disable the AD user account named after the connector ([Getting Started 11.5](Getting-Started.md#115-change-the-services-on-a-connector-that-is-already-installed)). |
| Stage files for a run on the connector later | `-Mode Stage` | `./Invoke-AccessConnectorUpgrade.ps1 -Mode Stage -Tenant TENANT1` | SSH. No password. Writes `Run-Upgrade.cmd` on each connector. To run it now, sign in to the connector (a domain admin for Kerberos Auth) and run `C:\ProgramData\AccessConnectorUpdate\Run-Upgrade.cmd` from an elevated Command Prompt, one connector at a time per tenant; or schedule it (next row). With `-DryRun` Stage writes a dry-run job, and `Run-Upgrade.cmd` then only pre-flights. No ROUTE, no `StepInstallers`, no `-ForceUninstallAndReinstall`, no health gate between connectors. Proven (1.1.0). |
| Schedule the staged job on the connector | Helper `-Prompt -Schedule` (on the connector) | `powershell -ExecutionPolicy Bypass -File C:\ProgramData\AccessConnectorUpdate\Invoke-ConnectorUpgradeLocal.ps1 -Prompt -Schedule "2027-01-15 22:30"` | After `-Mode Stage`. Elevated Windows PowerShell 5.1 on the connector, or over `ssh -t`. Asks the job's passwords and the account it runs as (a domain account for Kerberos Auth). One-time task `AccessConnectorUpgrade`, deleted 12 hours after the time if it has not run. Proven with dry-run jobs only, on connectors without Kerberos Auth (1.5.1, 1.5.2). |
| Put the PFX back on Kerberos Auth | `-Mode RepairCertificate` | `./Invoke-AccessConnectorUpgrade.ps1 -Mode RepairCertificate -Tenant TENANT1 -DryRun`, then without `-DryRun` | Kerberos Auth groups with a `Pfx`. Asks the PFX password only. Also the way to renew the certificate: put the new PFX in `ChildCerts` (same or new file name in `Pfx`), then dry run and run this command. A connector already serving it is left alone unless `-Reapply`. Proven (1.3.0 changed connectors; 1.5.5 found nothing to change). |
| Rebuild an empty keytab | `-Mode RepairKeytab` | `./Invoke-AccessConnectorUpgrade.ps1 -Mode RepairKeytab -Tenant TENANT1 -DryRun`, then without `-DryRun` | Kerberos Auth only. Domain admin asked once per group. Repairs only where the keytab is empty or missing (check-first since 1.6.0: built, not proven). The repair itself is proven (1.2.x, four connectors, 2026-11-22; 1.5.5 ran on two that needed none). Resets the connector's AD account password. |
| An older connector, step by step | `StepInstallers` in the fleet file; same command once per step | `./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -DryRun`, then without; again after each `RUN AGAIN` | 1.7.0. Proven on one connector without Kerberos Auth over SSH, 22.09.1.25 -> 24.07 -> 24.12.1.0 -> 26.10 (2026-12-15); the rest built, not proven. Needs `upgrade-paths.psd1`. Not with `-Parallel` or `-Mode Stage`. See [Older connectors](#older-connectors-170). |
| An older connector, uninstall and install fresh | `-ForceUninstallAndReinstall` (optional `-RemoveJava`) | `./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT1 -Connector connector1.example.local -ForceUninstallAndReinstall -DryRun` | 1.7.0. Proven on two connectors of the earlier generation without Kerberos Auth over SSH, 21.08.0.1 -> 26.05 (with `-RemoveJava`, which found nothing to remove) and 21.08.0.1 -> 26.10 (2026-12-15 and 2026-12-16); dry runs on both generations, over WinRM too; the rest built, not proven. One connector per Access tenant per real run. No roll-back: snapshot first. May stop with `RestartNeeded`. |
| Groups side by side | `-ParallelTenants` | `./Invoke-AccessConnectorUpgrade.ps1 -ParallelTenants` | One connector at a time inside each group. Two groups of one Access tenant (same `ConfigFile`) can then each have a connector down at the same time: run those groups in a plain run. No run of any kind yet (offline tests only). |
| Every connector at once | `-Parallel` | `./Invoke-AccessConnectorUpgrade.ps1 -Tenant TENANT2 -Parallel` | Each group is fully offline while it runs. Only one SSH dry run proven; no real run. |
| Keep going in other groups after a failure | `-ContinueOtherTenants` | add to a run command | Use only when no other group of the same Access tenant is in the run. Ignored with `-Parallel` (not in the repair modes). |
| Audit and error logs | `-AuditLog <path> -ErrorLog <path>` | `./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify -AuditLog ./logs/ -ErrorLog ./logs/` | No default: without them neither is written. A folder gets `connector-fleet-audit.log` and `connector-fleet-errors.log`. WinRM needs `-ErrorLog` for the `[winrm]` line. |
| Unattended health report | `-Mode Verify` under a scheduler | `pwsh -NoProfile -NonInteractive -File ./Invoke-AccessConnectorUpgrade.ps1 -Mode Verify -AuditLog ./logs/ -ErrorLog ./logs/` | Asks nothing. An upgrade cannot be started from a scheduler on the admin machine (passwords are prompted); use Stage, then `-Schedule`. |
| A hardened server keeps process command lines | `-AllowPasswordsInEventLog` | add to the run command | Only where the policy cannot be lifted. The passwords then stay in that event log: change them all afterwards. Proven in one dry run. |
| Pick a named fleet file | `-Fleet <name>` or `-FleetConfig <path>` | `./Invoke-AccessConnectorUpgrade.ps1 -Fleet lab -Mode Verify` | `-Fleet lab` means `fleet.lab.psd1` beside the script. |
| Confirm the script versions | `-Help` | `./Invoke-AccessConnectorUpgrade.ps1 -Help` | Writes no log, contacts nothing. Run it on the helper and the wrapper too. |
| Install or update the tool in a staging folder | Copy the files, then `-Help` | Copy `FleetDeploy/Invoke-AccessConnectorUpgrade.ps1`, `Invoke-ConnectorUpgradeLocal.ps1`, `upgrade-paths.psd1` and the whole `Silent Install` folder of the same release; keep the old files as dated backups | Never while a run is in progress. If you added entries to your `upgrade-paths.psd1`, compare it with the new one before replacing it. Since 1.7.0 the helper refuses a job that a wrapper of an earlier release cannot take. On Windows, `Unblock-File` a downloaded ZIP before unzipping it. Then `-Help` (the three versions must match) and `-Mode Verify` ([Implementation Guide 10](Implementation-Guide.md#10-keeping-the-tool-itself-up-to-date)). |

The connectors of the latest run that did not succeed, from its summary CSV (run in the `FleetDeploy` folder; `./FleetLogs` is right when `CentralLogRoot` is left out or is `FleetDeploy\FleetLogs`, otherwise use that folder):

```powershell
Get-ChildItem ./FleetLogs/ConnectorUpgrade_*.csv |
    Sort-Object LastWriteTime | Select-Object -Last 1 | Import-Csv |
    Where-Object Status -notin 'Success','DryRunPassed' |
    Format-Table Tenant, Connector, Status, Message -Wrap
```

## Modes

`-Mode` takes one value for the whole run. There is no per-connector transport. Any other value stops the run before anything is read: `-Mode <value> is not a mode. Use one of: SSH, WinRM, Stage, Verify, RepairKeytab, RepairCertificate, Discover. Nothing was contacted.` ([Command Reference, Modes](Command-Reference.md#modes)).

| Mode | Transport | Changes connectors | Passwords asked | What it does | Needs |
|---|---|---|---|---|---|
| `SSH` (default) | SSH | Yes | Configuration file always; PFX when the group has `Pfx`; service account with Kerberos Auth or Virtual App; domain admin for Kerberos Auth groups; proxy with `ProxyUser` | Upgrade, clean install or same-version reinstall. Kerberos Auth connectors run as a one-time scheduled task under the domain admin. 1.7.0, with the path data: reads each connector before `YES` and shows ROUTE. | `ssh`, `scp`, key sign-in, an administrator account on each connector |
| `WinRM` | PowerShell remoting | Yes | As SSH, plus a domain sign-in per group (reused as the run-as account for Kerberos Auth) | The same over WinRM. No logs copied back. 1.7.0: nothing read before `YES` unless `-ForceUninstallAndReinstall`. | A Windows admin machine; remoting on the connectors |
| `Stage` | SSH | Copies files only (plus the staging folder step) | None | Copies the payload and writes `Run-Upgrade.cmd`. Since 1.7.0 the staged `job.json` carries the path data. | As SSH |
| `Verify` | SSH | No connector setting; but makes and locks the staging folder and copies the helper there | None | One line per connector: version, services, Java patch flag, keytab, served certificate; 1.7.0 adds the `upgrade:` line. | A fleet file; not the installer or configuration files |
| `Discover` | SSH | Nothing, copies nothing | None | Reads each connector with one read-only script on standard input and writes a draft spreadsheet for `-ImportFleet`. Only allow-listed settings leave the connector. | `ssh` only |
| `RepairKeytab` | SSH | Only where the keytab is empty or missing | Domain admin, once per group | Runs the vendor `setupKerberos.ps1` as a one-time task under the domain admin (resets the connector's AD account password), then restarts Kerberos Auth. Refuses the earlier generation (1.7.0). | Kerberos Auth groups |
| `RepairCertificate` | SSH | Only where the PFX is not served (or with `-Reapply`) | PFX password only | Puts the PFX on Kerberos Auth with the vendor `installKerberosAuthService.bat -updateConfiguration`, restarts that service, confirms the certificate is served; puts the old configuration back if a check fails. Refuses the earlier generation (1.7.0). | Kerberos Auth groups with a `Pfx` |

- `-ImportFleet` is not a mode. It runs on the admin machine only, contacts no connector and asks no password.
- The two repair modes always run one connector at a time: they ignore `-Parallel` and `-ParallelTenants`.
- `-Mode WinRM` has no Verify, Discover, Stage or repair modes. On the connector itself the helper offers `-VerifyOnly`, `-RepairKeytab` and `-RepairCertificate` (these by-hand routes are untested from a remoting session).

## Parameters

The full list, with every message, is in the [Command Reference](Command-Reference.md#invoke-accessconnectorupgradeps1). `-Tenant` and `-Connector` take comma-separated lists (`-Tenant TENANT1,TENANT2`); names are compared without regard to letter case.

### Selection

| Parameter | Meaning |
|---|---|
| `-FleetConfig <path>` | The fleet file by path (relative to the current folder). Overrides the automatic choice. A file that does not exist stops a run: `Fleet file not found: <path>`. With `-ImportFleet`: the file written. |
| `-Fleet <name>` | Use `fleet.<name>.psd1` beside the script. With `-ImportFleet`: the file written. Ignored (and named) when `-FleetConfig` is given. |
| `-Tenant <names>` | Only these groups, by `Name`, in fleet order. A name not in the fleet file stops the run (`Unknown tenant(s): ...`). |
| `-Connector <hosts>` | Only these hosts; each keeps its group's settings. A host not in the fleet file, or in a group `-Tenant` leaves out, stops the run (`Unknown connector(s): ...`, since 1.5.3). In Discover any host may be named. |
| `-ImportFleet <file>` | Build the fleet file from a spreadsheet (`.xlsx`, `.csv`, `.txt`, `.tsv`). Does nothing else. |
| `-ExportCsv <path>` | `-Mode Discover` only: file or folder for the draft spreadsheet. An existing file is never overwritten (the run stops first). |

### Transport and accounts

| Parameter | Meaning |
|---|---|
| `-Mode <mode>` | `SSH` (default), `WinRM`, `Stage`, `Verify`, `RepairKeytab`, `RepairCertificate`, `Discover`. |
| `-SshUser <name>` | SSH account for every connector in the run. Default: `SshUser` per connector in the fleet file, else `administrator`. |
| `-SshKey <path>` | SSH private key file. Default: the SSH settings file or agent. |
| `-RemoteStageDir <path>` | Staging folder on each connector. Default `C:\ProgramData\AccessConnectorUpdate`. A full path on the connector's own drive; folder names of letters, digits, dot, dash and underscore only. Only a folder named `AccessConnectorUpdate` is locked and checked (others get a `[note]`). |
| `-Credential <cred>` | WinRM only: one credential for every group. Default: asked per group. |
| `-RunAsCredential <cred>` | Kerberos Auth connectors (and RepairKeytab): the domain admin account for every group. Default: asked per group in SSH mode; WinRM reuses its sign-in. In an SSH or WinRM upgrade run it is ignored (and named) with `-SkipDomainCheck` and with `-Mode WinRM -Authentication CredSSP`. RepairKeytab always uses it and ignores `-SkipDomainCheck` instead. Verify, Stage, Discover and RepairCertificate name it as having no effect. |
| `-Authentication <type>` | WinRM only: `Negotiate` (default), `Kerberos`, `CredSSP`, `Default`. Any other value stops the run. CredSSP has never been tried with this tool and delegates your credentials to each connector. |

### Run control

| Parameter | Meaning |
|---|---|
| `-DryRun` | Copy the payload and run the pre-flight checks; install nothing. No `YES`. Checks also a connector a real run would skip or refuse, and says so. Since 1.6.0 a dry run goes on to every selected connector after one fails for a reason of its own; where an account or password itself was refused, it stops as described under [Health check and health gate](#health-check-and-health-gate), so the password is not tried on each. RepairKeytab: check the keytab, test the account only where a real run would use it. RepairCertificate: test the PFX and its password. `-ImportFleet`: check and show, write nothing. |
| `-Yes` | Skip the `YES` confirmation (needed when not interactive). Passwords are still asked. With `-ImportFleet`: replace a fleet file that holds groups. Named as ignored with `-DryRun`, and in Verify, Stage and Discover. Does not accept the event-log refusal. |
| `-Parallel` | Every selected connector at once. Each group is offline meanwhile. The first Kerberos Auth connector under each domain admin account starts alone, the others once its task has started. Ignored (and named) by the repair modes, Verify, Stage, Discover and `-ImportFleet`. |
| `-ParallelTenants` | Groups side by side, one connector at a time inside each. Same first-account rule. Ignored (and named) by the same modes, and with `-Parallel`. |
| `-ContinueOtherTenants` | After a failure that stops a group, carry on with the other groups (default: stop everything). Ignored with `-Parallel` (except in the repair modes), and by Verify, Stage, Discover and `-ImportFleet`. |

### Install behaviour and safety

| Parameter | Meaning |
|---|---|
| `-ForceReinstall` | A connector already on the installer's version: uninstall, then install fresh. Without it such a connector is skipped. |
| `-ForceUninstallAndReinstall` | (1.7.0) A connector older than its group's installer: uninstall it (`msiexec /x` with its product code), then install the group's installer fresh. SSH and WinRM only. Nothing of the old installation is kept. No roll-back. |
| `-RemoveJava` | (1.7.0) Only with `-ForceUninstallAndReinstall`: after the uninstall, also uninstall a Java, JRE or OpenJDK program installed inside the connector's own folder, by product code. |
| `-Reapply` | RepairCertificate only: install the PFX even when it is already served, or when it does not name the connector. |
| `-SkipJavaPatch` | Do not run the Java4Shell hotfix even when the fleet file names `JavaPatchDir`. |
| `-SkipDomainCheck` | Kerberos Auth only: upgrade even when the sign-in on the connector cannot query Active Directory. The keytab is then left empty (Kerberos sign-in broken) until repaired. With `-ForceUninstallAndReinstall` the connector is refused instead. |
| `-AllowPasswordsInEventLog` | Do not refuse a connector whose event log would keep the passwords (PowerShell module logging, or process command lines in event 4688). Off by default. The run then names those connectors and the passwords to change. Ignored with Verify, Discover and `-ImportFleet`. |

### Logging and help

| Parameter | Meaning |
|---|---|
| `-AuditLog <path>` | Append-only audit log, one `key=value` line per run, however it ends. File or folder (`connector-fleet-audit.log`). No default. |
| `-ErrorLog <path>` | Error log: the detail of each failure, with line, statement and `[TRACE]` call stack, masked. File or folder (`connector-fleet-errors.log`). No default. |
| `-Help` | Coloured help with examples. Writes no log. |

### Installer settings

These are fleet file keys, not switches of the orchestrator. The fleet tool passes them to the wrapper, which has parameters of the same purpose (`-InstallDir`, `-EnableFips`, the four port parameters, `-ProxyHost`, `-ProxyPort`, `-ProxyUser`, `-NonProxyHosts`). See [Fleet file](#fleet-file). None has been used by a real install yet.

### Conflicts and refusals

- A switch that has no effect in the chosen mode is named before the run starts (`[ignored] ...`); `[note]` lines flag things that will not happen the way they look. A clean command line prints neither. Full tables: [Command Reference, Switches that do not apply](Command-Reference.md#switches-that-do-not-apply).
- These stop the run before anything is contacted, with exit code 1 and `stage=args`:
  - a wrong `-Mode` or `-Authentication` value;
  - `-RemoveJava` without `-ForceUninstallAndReinstall` (in every mode, `-ImportFleet` included);
  - `-ForceUninstallAndReinstall` with `-Parallel` or `-ParallelTenants`, with `-Mode Stage`, or without `upgrade-paths.psd1` beside the script.
- An unknown switch gets PowerShell's own error before the notice (known weakness).
- `-ExportCsv` applies only to Discover. `-Credential` and `-Authentication` apply only to WinRM. `-Reapply` applies only to RepairCertificate.
- Verify, RepairKeytab and RepairCertificate name `-ForceUninstallAndReinstall` and `-RemoveJava` as having no effect (1.7.0).

### The helper, by hand on a connector

Used after `-Mode Stage`, normally through `Run-Upgrade.cmd` ([Command Reference](Command-Reference.md#invoke-connectorupgradelocalps1)). Parameters for hand use: `-Prompt` (passwords at hidden prompts), `-Schedule "yyyy-MM-dd HH:mm"` (with `-Prompt`), `-RunAsUser <account>` and `-RunAsPassword`, `-VerifyOnly`, `-RepairKeytab` (with `-CheckOnly`), `-RepairCertificate -CertFile <pfx>` (with `-CheckOnly` or `-Reapply`), `-JobFile`, `-SkipDomainCheck`, `-AllowPasswordsInEventLog`, `-AuditLog`, `-ErrorLog`, `-Help`. Not for hand use: `-SecretsFromStdin`, `-SecretsFile`, `-RunAsTask` and the four `-...Password` parameters. Exit code 0 success, 1 failure.

The wrapper alone, on one server ([Command Reference](Command-Reference.md#install-accessconnectorps1)): `-InstallerPath`, `-ConfigFilePath` and `-Services` are required; passwords left out are asked at hidden prompts; exit codes 0 (success, skip or passed dry run), 1 (refused or failed), 2 (a log path cannot be used), 3010 (success, restart needed) and 1641 (success, restart started), any other number (the installer's or msiexec's own).

## Fleet file

A PowerShell data file (`.psd1`) in `FleetDeploy`. It lists the connector groups, their connectors and the files to install. It never holds a password. Write it by hand from `fleet.example.psd1`, or build it from a spreadsheet with `-ImportFleet` (start from `fleet.example.xlsx`, or from the draft `-Mode Discover` writes). Full reference: [Fleet File Reference](Fleet-File-Reference.md).

### Which file is used

First match wins ([Fleet File Reference](Fleet-File-Reference.md#which-file-is-used)):

1. `-FleetConfig <path>`
2. `-Fleet <name>`: `fleet.<name>.psd1` beside the script
3. `fleet.<this computer name>.psd1`
4. `fleet.<this computer domain>.psd1` (on Windows, or where `USERDNSDOMAIN` is set; a Mac or Linux machine needs `-Fleet`)
5. `fleet.psd1`

The plan names the file and why (`(chosen by -Fleet lab)`). `-ImportFleet` does not make this choice: without `-FleetConfig` or `-Fleet` it writes `fleet.psd1`, and says so when a run would pick another file. Proven: `-Fleet` and the default `fleet.psd1`; the pick by computer or domain name has not been exercised.

### Top-level keys

| Key | Required | Meaning |
|---|---|---|
| `StagingRoot` | No | Folder that holds `Installers`, `Configs`, `ChildCerts`, `TrustedCerts` and `Silent Install`. Default: the parent of `FleetDeploy` (leave it out so one file works from macOS and Windows). |
| `StagingFolders` | No | Other copies of the staging folder; used only to name the right copy when files are missing. |
| `CentralLogRoot` | No | Where the summary CSV and copied logs go; relative to the staging root. Default: `FleetLogs` beside the script. |
| `InstallScript` | For installs | Path to the wrapper, normally `Silent Install\Install-AccessConnector.ps1`. |
| `JavaPatchDir` | No | Folder holding the vendor `Java4shellPatch.bat` (HW-283446). A run stops before contacting anything when it is set and the patch is missing (not with `-SkipJavaPatch`). Since 1.7.0, with `upgrade-paths.psd1`, the hotfix is applied only to a connector of the current generation that ends the run on a version listed under `Patch.AppliesTo`. Without that file it is applied after every current-generation install, and never on the earlier generation. A run that will not apply a listed hotfix says so before `YES` and in the summary. |
| `StepInstallers` | No | (1.7.0) Installers of in-between versions, shared by every group. A path (version read from the file name) or `@{ Installer = '...'; InstallerVersion = '...' }`. |
| `Tenants` | Yes | The list of connector groups. |

All relative paths use the staging root; backslashes work on every platform. A group (entry) setting the tool does not know (a misspelling such as `ProxyHots`) is named in a note before the plan, and ignored. A misspelt top-level key (`JavaPatchDirr`, `StepInstaller`) or connector key is ignored without a note: check those by eye.

### Group (entry) keys

| Key | Required | Meaning |
|---|---|---|
| `Name` | Yes | Label used by `-Tenant`, on screen and in log names. Unique without regard to letter case or surrounding spaces; a duplicate or missing `Name` stops a run (1.6.0; Verify and Discover only note it). |
| `Installer` | Yes | The installer to run; it sets the version installed. |
| `InstallerVersion` | No | That installer's version, in quotes (`'26.10.0.0'`). Set it when the file name carries no version. With the path data, a connector is refused when the version cannot be read. |
| `ExpectVersionPrefix` | No | Health check: `Unhealthy` unless the installed version starts with it. Not checked on an in-between step. |
| `ConfigFile` | Yes | The tenant's `es-config.json`. Entries of one Access tenant use the same file. |
| `Services` | Yes | Comma-separated: `DirectorySyncService`, `UserAuthService`, `KerberosAuthService`, `VirtualAppService`. |
| `ServiceAccount` | With Kerberos Auth or Virtual App | `DOMAIN\name`. Its password is asked at run time. |
| `Pfx` | With Kerberos Auth | One PFX for the group; its certificate must name every connector. Without it the installer makes a self-signed certificate. |
| `TrustStore` | No | Folder of CA certificates (`.pem`, `.cer`, `.crt` only). `TrustedCerts` in the connector's staging folder is emptied first; the installer loads every file there. |
| `Syslog` | No | `host:port`. |
| `ForceReinstall` | No | `$true` makes every run of the entry reinstall a same-version connector. Usually left `$false`; use the switch. |
| `Connectors` | Yes | The servers, in the order done: `@{ Host = '...'; SshUser = '...' }`. |
| `InstallDir`, `EnableFips` | No | Install folder (full Windows path; default `C:\Program Files`); FIPS mode (FedRAMP tenants only; cannot change after install). |
| `DirectorySyncPort`, `UserAuthPort`, `KerberosAuthPort`, `VirtualAppPort` | No | Defaults 8080, 8090, 443 (the only inbound one), 8008. 1 to 65535, no two alike. |
| `ProxyHost`, `ProxyPort`, `ProxyUser`, `NonProxyHosts` | No | Outbound proxy. The others need `ProxyHost`. `ProxyUser`'s password is asked at run time. `NonProxyHosts` separated by a pipe character. |

Connector keys: `Host` (required, the DNS name as you would type it for SSH or remoting) and `SshUser` (optional, default `administrator`).

Rules: list each connector in one entry only (a run refuses a host listed twice among the selected entries). Connectors with different services go in separate entries with the same `ConfigFile`. Entries run top to bottom; put the connector you can best afford to lose first.

### Minimal example

```powershell
@{
    # No passwords belong in this file. They are asked for at run time.
    CentralLogRoot = 'FleetDeploy\FleetLogs'
    InstallScript  = 'Silent Install\Install-AccessConnector.ps1'
    JavaPatchDir   = 'Installers\Java4shellPatch'
    Tenants = @(
        @{
            Name                = 'TENANT1'
            Installer           = 'Installers\Access-Connector-Installer.exe'
            InstallerVersion    = '26.10.0.0'
            ExpectVersionPrefix = '26.10'
            ConfigFile          = 'Configs\tenant1-es-config.json'
            Pfx                 = 'ChildCerts\connector.example.local.pfx'
            Services = 'DirectorySyncService,UserAuthService,KerberosAuthService,VirtualAppService'
            ServiceAccount      = 'EXAMPLE\svc-access'
            Connectors = @(
                @{ Host = 'connector1.example.local'; SshUser = 'administrator' }
                @{ Host = 'connector2.example.local' }
            )
        }
    )
}
```

The versions are examples. Change `Installer`, `InstallerVersion` and `ExpectVersionPrefix` together at every release, and check that `upgrade-paths.psd1` has an entry for the new version. If it has none, add one from the vendor's release notes, with `Source` and `Read`; without it a run upgrades with a warning that the path is not checked. Then dry run and read ROUTE.

### Staging folder layout

```text
<staging folder>/
  FleetDeploy/        the two scripts, upgrade-paths.psd1, your fleet file, FleetLogs/
  Silent Install/     Install-AccessConnector.ps1
  Prerequisites/      set-up scripts
  Installers/         the installer .exe; in-between installers; Java4shellPatch/
  Configs/            one es-config .json per tenant
  ChildCerts/         Kerberos Auth PFX files
  TrustedCerts/       CA certificates (.pem, .cer, .crt)
```

It may be local or on a share; connectors never read it (every file is copied to them). Limit who can read it: it holds tenant configuration files and PFX files. On each connector the tool stages to `C:\ProgramData\AccessConnectorUpdate`, locked to Administrators and SYSTEM.

### Spreadsheet columns (`-ImportFleet`)

`Group`, `Host`, `SshUser`, `Installer`, `InstallerVersion`, `ExpectVersionPrefix`, `ConfigFile`, `Services`, `ServiceAccount`, `Pfx`, `TrustStore`, `Syslog`, `ForceReinstall`, `InstallDir`, `EnableFips`, the four port columns, `ProxyHost`, `ProxyPort`, `ProxyUser`, `NonProxyHosts`, `Notes`. One row per connector; group settings once per group. A column whose header contains `pass`, `pwd`, `secret`, `token` or `credential` is refused. There is no column for `StepInstallers` (the import carries it over from the file it replaces). Excel turns `26.10` into `26.1` in a General cell: keep version columns as Text ([Fleet File Reference](Fleet-File-Reference.md#building-the-fleet-file-from-a-spreadsheet)).

### Checks before anything is contacted

Every `-Tenant` name exists; at least one connector is selected; in SSH, WinRM and Stage runs, `Installer`, `ConfigFile` and `Services` are present and the installer settings are valid; every file named exists under the staging root (not checked by Verify or RepairKeytab; RepairCertificate checks only the `Pfx` and the helper; `Java4shellPatch.bat` not with `-SkipJavaPatch`); in SSH and WinRM runs, `StepInstallers` is usable. Before the fleet file is read, SSH, WinRM, Stage and Verify read and check `upgrade-paths.psd1`.

## What a run does

Details: [How It Works](How-It-Works.md#what-happens-in-a-run).

### On the admin machine

0. Yellow notice. `-Mode` and `-Authentication` checked. (1.7.0) `upgrade-paths.psd1` read and checked; a faulty file stops the run (`stage=paths`).
1. The fleet file is chosen and read; duplicate `Name`, unknown `-Tenant` or `-Connector` hosts and doubly listed hosts stop the run (`-Mode Verify` and `-Mode Discover` only note a duplicate `Name`; Verify reads a doubly listed host once per listing; Discover reads any `-Connector` host).
2. Every file the run needs is checked under the staging folder. A missing file stops the run before any connector is contacted.
3. The plan is printed (fleet file and why, order, installer, each connector). In WinRM, a `[note]` for each Kerberos Auth group comes before it.
4. Over SSH (upgrade, dry run, both repair modes): a trivial sign-in on every selected connector (at most 120 seconds each). One failure stops the run, before any question (`stage=signin`).
5. (1.7.0, with the path data) Each connector is read, read-only, and ROUTE is shown; then notes, the on-premises warning when it applies, and RECOMMENDED. Over WinRM nothing is read before `YES` unless `-ForceUninstallAndReinstall`.
6. Unless `-DryRun` or `-Yes`: type `YES`. Since 1.7.0, where the connectors were read, the prompt says on how many of them services stop, or that none are expected to (ROUTE shows nothing to install).
7. Passwords are asked once per group, at hidden prompts.
8. For each connector in turn: the staging folder step (made, checked and locked), copy the payload, start the helper, relay its output, collect its result.
9. After each connector the health gate decides whether the run goes on.
10. Summary on screen, summary CSV, and (SSH modes) the connector's logs copied to the central log folder. With `-AuditLog`, exactly one audit line, however the run ends.

The payload: the helper and the wrapper, the installer (skipped when the same SHA-256 is already there; checked by hash after copying), the tenant's `es-config.json`, the PFX (when the group names a `Pfx`), `TrustedCerts\` (with `TrustStore`), `Java4shellPatch\` (when `JavaPatchDir` is set and `-SkipJavaPatch` is not; the connector runs it only where the hotfix rule allows), `job.json` (what to install; no passwords) and `Run-Upgrade.cmd`.

### On the connector

1. **Refuse if unsafe:** PowerShell module logging, or (installs and upgrades) *Include command line in process creation events*, gives `Blocked` before any password is read, unless `-AllowPasswordsInEventLog`.
2. **State before:** version, services, Java processes, keytab size, free disk, pending restart; (1.7.0) generation, product name and code, legacy or unknown products.
3. **Kerberos sign-in check:** a Kerberos Auth job under a sign-in that cannot query Active Directory is refused (`Blocked`) rather than leave an empty keytab.
4. **Settings that cannot change:** a different FIPS mode is refused; a different install folder only warns.
5. **Keytab copy** to `KeytabBackup` (the installer removes it). (1.7.0) A staged wrapper from an earlier release is refused here.
6. **Install:** the wrapper's pre-flight and version gate; a refusal touches nothing. A dry run stops after the pre-flight. Otherwise: stop services, run the vendor installer silently with `REBOOT=ReallySuppress`, start services. (1.7.0) After an install that ended well, the machine `Path` entries whose folder does not exist are removed ([below](#state-file-java_home-hotfix-on-premises)).
7. **Vendor log cleaned:** recorded passwords replaced with asterisks.
8. **Kerberos certificate:** with a `Pfx`, the served certificate is checked and the PFX put back when it is not served (after an upgrade it never is).
9. **Hotfix** when the job asks for it ((1.7.0) only where the hotfix rule allows).
10. **Health check** (up to four minutes for services to come up).
11. **Result:** `Logs\result.json` and a final `RESULT_JSON:` line.

### Pre-flight checks (wrapper, dry run and real)

The PFX opens with its password; the configuration file is valid JSON with a tenant and a password hash of the right shape (the password itself is not checked against the hash: only the installer can confirm it); the service account is `DOMAIN\name` with allowed characters, and with `-ValidateServiceAccount` (the helper asks for it under a domain sign-in) a live sign-in to the domain, which counts towards lockout; the trust store folder exists; the proxy settings agree; no password the installer gets holds a double quote. A dry run cannot prove the configuration file password, nor a service account password in a group without Kerberos Auth.

### Version gate

Installed version against the installer's version ([How It Works](How-It-Works.md#the-version-gate-since-170)). "Path data" means `upgrade-paths.psd1` beside the scripts.

| Installed | Result |
|---|---|
| Nothing | Fresh install. Refused (1.7.0, with or without path data): a product of the legacy family (`VMware Identity Manager Connector`), an unknown VMware or Omnissa connector-like product, connector services left without a product; and a rerun before the restart an uninstall asked for. |
| Same version | Skipped (wrapper exit 0). With `-ForceReinstall`: uninstall, then fresh install. Proven. |
| Older, listed direct upgrade | Upgrade in place. |
| Older, path data has no entry for the installer's version, or the installed version is a later update of a listed release | Upgrade in place, with a warning that the path is not checked. |
| Older, no listed direct upgrade | Refused, untouched (`Blocked`), naming the two ways on, unless a step from `StepInstallers` can be taken. With `-ForceUninstallAndReinstall`: uninstall, then fresh install. |
| Older, below every version the path data names, or no chain of listed upgrades reaches the installer (shipped file: for example a made-up 23.05.0.0, from which no listed upgrade starts) | Refused; ROUTE offers only uninstall and fresh install, marked not proven. In the second case the connector's refusal is the ordinary one, naming both ways. |
| Newer | Stopped; no downgrade (`BLOCKED - installed (...) is newer than installer (...)`). Proven in a dry run only (1.5.5, `DryRunFailed`). |
| Installer version not readable | With path data: refused while a connector is installed (set `InstallerVersion`). Without: installed without the gate. |

Without the path data, an older connector is upgraded whatever the gap (as up to 1.6.0). Of the path-data rules, an upgrade in place by the data and two listed steps ran for real on 2026-12-15, and the warning for an installer the data has no entry for in a dry run; and on 2026-12-15 and 2026-12-16 the uninstall and fresh install of `-ForceUninstallAndReinstall` ran for real from 21.08.0.1, which has no listed direct upgrade, to 26.05 and 26.10, with the hotfix the data lists for both; the rest are built, not proven.

### Health check and health gate

| Check | Fails when |
|---|---|
| Services | A service named in `Services` is not running (by the names of the generation installed) |
| Version | `ExpectVersionPrefix` is set and the version does not start with it; on a step, the version is not the step's |
| Java patch flag | The hotfix was applied in this run and a connector Java process lacks `-XX:-UseBASE64Intrinsics` |
| Keytab | Kerberos Auth is installed and the keytab is missing or under 32 bytes (an empty one is 6 bytes; usable ones were 334 to 346 bytes in testing) |
| Certificate | Kerberos Auth with a `Pfx`: the service does not answer, or serves another certificate |
| Restart | The installer reports a restart is required |

Any failure gives `Unhealthy`. The health gate: on a real run, anything but `Success` stops the group's connectors not yet started and, unless `-ContinueOtherTenants`, the rest of the run (with `-Parallel` every connector has already started, so one failure cannot stop the others; the exceptions are a WinRM sign-in a connector refuses, and a run-as task that could not be started (in a dry run only where Windows refused the account), which leave the connectors not yet started alone). Since 1.6.0 a dry run goes on to every connector, unless an account or password was refused: a WinRM sign-in a connector refuses, or a domain admin account Windows refuses when the task is registered, stops that group's connectors not yet started and, unless `-ContinueOtherTenants`, every other connector not yet started; a service account the domain refuses in the live check (or a pre-flight that does not say whether it did) stops only that group's connectors not yet started. This avoids locking the account. A failed SSH sign-in check still stops the whole run before any connector is tried ([How It Works](How-It-Works.md#the-health-gate)).

## Results, exit codes and logs

### Statuses

| Status | Meaning | Usually next |
|---|---|---|
| `Success` | Installed or repaired, every check passed. (1.7.0) With `RUN AGAIN` in the message: an in-between step was taken | Verify; for `RUN AGAIN`, run the same command again |
| `DryRunPassed` | Pre-flight passed; nothing installed. A message says when a real run would skip the connector, or (1.7.0) take a step or uninstall. For a step, after SUMMARY: `A REAL RUN OF THIS COMMAND REACHES <step>, NOT <target>. Run it without -DryRun, then again for <next>.` | The real run (for a step, the same command without `-DryRun`) |
| `DryRunFailed` | A pre-flight check failed, or a real run would refuse the connector (`A real run would STOP here: <reason>`) | Read the lines above and `AccessConnector_Audit_*.log` |
| `Blocked` | Refused before any change: event-log policy, Kerberos sign-in that cannot query AD, FIPS change, a keytab repair the server cannot take (`Keytab repair not started: ...`); (1.7.0) version gate or `-ForceUninstallAndReinstall` refusals, a repair on the earlier generation, a staged wrapper from an earlier release | Fix the reason named |
| `RestartNeeded` | (1.7.0) `-ForceUninstallAndReinstall` uninstalled the connector and stopped before the install; no connector installed | Restart the server, then the same command with `-Connector <host>` |
| `Failed` | The install script ended with an error (installer, a check, an uninstall). Services running before are started again | `AccessConnector_Audit_*.log`, `AccessConnector_MSI_*.log`, then Verify |
| `Unhealthy` | Installed, but a check afterwards did not pass | The message names each problem; often RepairKeytab, RepairCertificate or a restart |
| `Skipped` | Not attempted because an earlier connector failed (`not attempted - an earlier connector failed`) | Fix the first failure, run again |
| `Error` | Could not reach the connector, WinRM sign-in refused, task could not be started, staging folder step failed, or no result came back | The message; Troubleshooting, Connecting |

### Exit codes (orchestrator)

| Run | 0 | 1 |
|---|---|---|
| SSH, WinRM, repair modes | Every selected connector `Success` or `DryRunPassed` (a step taken counts as `Success`) | Anything else, including `RestartNeeded`; a wrong `-Mode`, a failed sign-in check, a prompt with no terminal, an unexpected error |
| `-Mode Stage` | Every selected connector staged | Any connector not staged (each is named on screen and in the error log); a stop before the copy |
| `-Mode Verify` | Every connector read, no red line (yellow keeps 0) | A connector not read, or a red line |
| `-Mode Discover` | Every connector read | Any not reached (the CSV is still written) |
| `-ImportFleet` | File written, or dry run found no problem | A problem |

After Ctrl+C, `pwsh -File` still reports exit code 0; the audit line says `outcome=FAILED stage=interrupted`. Read the audit line, not only the exit code.

### Logs

| Log | Where | What |
|---|---|---|
| Screen | The window | One line per connector and a summary by group; helper lines relayed as they happen. Wrapped at 78 columns; logs keep whole lines. |
| Summary CSV | `<central log folder>\ConnectorUpgrade_<yyyyMMdd_HHmmss>.csv` (default `FleetDeploy\FleetLogs`) | Tenant, Connector, Status, From, To, InstallerExit, PatchExit, Message (masked) |
| Copied connector logs | `<central log folder>\<tenant>_<connector>_<stamp>\` | SSH modes only |
| Audit log | `-AuditLog` (`connector-fleet-audit.log`) | One line per run: time, user, machine, version, mode, dry run, `outcome=`, `stage=`, connectors, duration, `accounts=` (names only), detail; (1.7.0) `paths=` and `route=` |
| Error log | `-ErrorLog` (`connector-fleet-errors.log`) | Each failure with line, statement, `[TRACE]` stack; per-connector Verify reds; WinRM `[winrm]` lines (they name hosts and may name accounts: redact before sharing) |
| Helper logs | `C:\ProgramData\AccessConnectorUpdate\Logs\connector-upgrade-audit.log`, `connector-upgrade-errors.log` | The helper's record (1.7.0 stages `gate`, `restart`; `action=`, `next=`) |
| Wrapper run log | `...\Logs\AccessConnector_Audit_<stamp>.log` | Settings, each pre-flight check, steps, result, the `DRY RUN note:` line |
| Wrapper audit and error | `...\Logs\Install-AccessConnector-audit.log`, `Install-AccessConnector-errors.log` | One line per run; errors with stack |
| Vendor installer | `...\Logs\AccessConnector_MSI_<stamp>.log`, `AccessConnector_Uninstall_<stamp>.log`, (1.7.0) `AccessConnector_UninstallJava_<stamp>_<n>.log` | Cleaned of recorded passwords. Search `Return value 3`. Never print `Adding AW... property` lines. |
| Task output | `...\Logs\task-console_<stamp>.log` | The Kerberos Auth run-as task, or a `-Schedule` job |
| Result | `...\Logs\result.json` | The last result: `Status`, `InstallerExit`, `PatchExit`, `Message`; (1.7.0) `Action`, `Refusal`, `Generation`, `NextStep`, `RestartNeeded`, `PatchDue`, `PatchApplied`, `JavaRemoved`, `JavaLeft`, `PathRemoved`, `Warnings` (what is still so after the run) |
| Machine `Path` copy | `...\Logs\MachinePath_<stamp>.txt` | (1.7.0) The machine `Path` as it was before the wrapper removed entries from it. How to put it back: [Troubleshooting](Troubleshooting.md#the-machine-path-after-the-install) |
| State file | `%ProgramData%\AccessConnectorUpgradeState\last-change.json` | (1.7.0) What the last uninstall or failed upgrade left. No secret, account or host name. |

Audit `stage=` values: where a run ends normally, `upgrade`, `dryrun`, `repairkeytab`, `repaircertificate`, `stage` (-Mode Stage), `verify`, `discover`, `import` or `import-dryrun` (`discover` and `import` also when those stop early); where it stops early, `args`, `precheck`, `paths`, `fleet`, `signin`, `read`, `route`, `confirm` (not interactive, or YES not typed), `secrets` (a prompt with no terminal, an empty user name or password, or a password with a double quote), `unexpected` or `interrupted`.

**What to read first:** (1) the connector's line and its message in the summary; (2) the screen lines just above it; (3) its `-ErrorLog` entry; (4) the copied logs, or the connector's `Logs` folder: `connector-upgrade-errors.log`, then `AccessConnector_Audit_*.log` (each pre-flight check), then `task-console_*.log` for Kerberos Auth, then the MSI log; (5) `-Mode Verify` to see the state now. A list of each log is in [Troubleshooting](Troubleshooting.md). Passwords are masked everywhere, except one shorter than 4 characters or of only white space, which is masked only in the vendor installer's logs ([Security](Security.md#the-path-a-password-takes)).

## Kerberos Auth

- **Why a scheduled task.** The vendor `setupKerberos.ps1` creates or resets an AD user account named after the connector and writes the keytab. That needs a full domain sign-in. An SSH key sign-in or a remoting session is a network sign-in and leaves an empty (6-byte) keytab. So for a Kerberos Auth group the helper registers a one-time task `AccessConnectorUpgrade-RunAs` under the domain admin you type, hands it the passwords in a machine-protected file deleted on read, and the task deletes itself ([How It Works](How-It-Works.md#why-kerberos-auth-connectors-run-under-a-scheduled-task)). Proven over SSH.
- **Accounts.** A domain admin account is asked once per group in SSH mode (or `-RunAsCredential` for all). WinRM reuses its sign-in. A Kerberos Auth job whose work runs under a sign-in that cannot query Active Directory (`Run-Upgrade.cmd` started as a local administrator, say) is refused (`this sign-in (...) cannot query Active Directory`); over SSH the local administrator sign-in is normal, because the work runs in the task. A wrong domain admin password fails when the task is started, with nothing changed (proven); the group's other connectors are then not tried and, unless `-ContinueOtherTenants`, nor is any other connector not yet started, in a dry run too.
- **Service account.** `ServiceAccount` is required. In a Kerberos Auth group the dry run's check is a real sign-in to the domain and counts towards lockout.
- **PFX.** Expected for every Kerberos Auth group: without one a run only gives a note, and the installer serves a self-signed certificate that browsers do not trust; `-ForceUninstallAndReinstall` refuses a Kerberos Auth connector without one. One PFX per group; its certificate must name each connector's own DNS name (browsers are sent to `https://<connector>/eks/...`). Exported with private key and issuer. No `%`, `^` or `"` in its password or path. A silent upgrade drops the PFX and the installer makes a self-signed certificate; the tool puts the PFX back at the end and checks it is served (proven inside one real upgrade, 1.5.5).
- **Keytab.** Under 32 bytes counts as missing. The Access console can show Kerberos Auth green with an empty keytab: trust `-Mode Verify`. `keytab EMPTY` in Verify -> `-Mode RepairKeytab`. A keytab repair resets the connector's AD account password and stops Kerberos sign-in through that connector for about a minute.
- **Certificate.** `certificate SELF-SIGNED by the installer` in Verify -> `-Mode RepairCertificate`. It stops only the Kerberos Auth service, for a few minutes. `DOES NOT NAME THIS SERVER` -> a certificate naming every connector. `EXPIRED` -> a new PFX, then RepairCertificate.
- **Limits.** RepairCertificate and the certificate step at the end of an upgrade refuse connectors in FIPS mode or with `ProxyUser`; such a Kerberos upgrade ends `Unhealthy` (put the certificate back with the installer's Add/Remove Services). Both repair modes refuse the earlier generation (1.7.0).
- **`-SkipDomainCheck`** upgrades without a domain sign-in and leaves an empty keytab: the connector ends `Unhealthy` and needs RepairKeytab by a domain admin straight away.
- **WinRM and `0x80090322`.** The Kerberos Auth set-up registers `HTTP/<host>` on its own AD account, the name WinRM asks Kerberos for, so WinRM cannot sign in by name: `WinRM could not sign in to <host> by its name (0x80090322, wrong principal)`. Nothing is changed; it is not a refused sign-in (a dry run goes on; a real run stops there). Check with `setspn -Q HTTP/<host>` on a domain machine. Two ways on: `-Mode SSH` for that group (proven), or Microsoft's `spn_prefix` value on the admin machine (dry runs only). Never remove `HTTP/<name>` from the set-up's account ([Troubleshooting](Troubleshooting.md#0x80090322-on-a-kerberos-auth-connector)).
- **Stage and Schedule.** `Run-Upgrade.cmd` must be run signed in as a domain admin. A `-Schedule` job with Kerberos Auth must run as a domain account (`Not scheduled: <account> is not a domain account`).
- **Active Directory.** Each Kerberos Auth install or keytab repair creates (in `CN=Users`) or resets a user account named after the connector, with `HTTP/<name>` and `HTTP/<fqdn>` on it. If Kerberos Auth is later removed, disable that account.
- **Requirements.** RSAT-AD-PowerShell and RSAT-ADDS-Tools on the connector; AD Web Services (TCP 9389) reachable; the server in the domain.
- **Load balancer.** Pass TLS through; the certificate must still name each connector.

## Older connectors (1.7.0)

Everything here is built and tested offline, apart from what ran on 2026-12-15 (Verify and dry runs again, over WinRM too, and three real runs over SSH that took one connector without Kerberos Auth step by step from 22.09.1.25 through 24.07 and 24.12.1.0 to 26.10, the hotfix applied at 26.10) and what ran on 2026-12-14 on three lab connectors of the earlier generation, in Verify, Discover, dry runs and a command without `-DryRun` that stopped before `YES`: the read before `YES`; ROUTE and RECOMMENDED for the refusals, a step and `-ForceUninstallAndReinstall` (also with `-RemoveJava` and `-SkipJavaPatch`, and refused for a service left out of `Services`); the stop before `YES` of a step with `-Parallel`; the on-premises warning; the wrapper's refusals, its step plan and its uninstall-and-reinstall plan; the helper's refusal of an earlier release's install wrapper. On 2026-12-15 and 2026-12-16, with the two changes of 2026-12-15 (the words of a dry run, the machine `Path` cleanup), route B ran for real on the two 21.08.0.1 connectors (to 26.05 and 26.10, each after its dry run): the uninstall, the fresh install, the hotfix, the `Path` cleanup and the state file; of the words of a dry run, only the start line and the on-premises warning, in the dry run of 2026-12-16. The check of 2026-12-16 has had no earlier warning to judge on a connector, so it is not proven. Read [Getting Started 8.4 to 8.6](Getting-Started.md#84-route-what-the-run-will-do-on-each-connector) and [How It Works](How-It-Works.md#the-version-gate-since-170).

### Two generations

| Generation | Product name | Services | Folder |
|---|---|---|---|
| Current | `Access Connector` | `AccessDirectorySyncService`, `AccessUserAuthService`, `AccessKerberosAuthService`, `AccessVirtualAppService` | `Access Connector` |
| Earlier | `Workspace ONE Access Connector` | `DirectorySyncService`, `UserAuthService`, `KerberosAuthService`, `VirtualAppService` | `Workspace ONE Access` |

Products are matched by exact name. Up to 1.6.0 the tool did not recognise the earlier generation (a 24.07 install that worked was reported `Unhealthy`, `only 0 of 3 services running`). The legacy family (`VMware Identity Manager Connector`) is another product that no connector installer upgrades: refused.

### `upgrade-paths.psd1`

Read on the admin machine by SSH, WinRM, Stage and Verify (not Discover, the repair modes or `-ImportFleet`), checked before anything is contacted, and sent to each connector in `job.json`, where the helper and wrapper decide again. Keys ([Fleet File Reference](Fleet-File-Reference.md#the-upgrade-path-data-upgrade-pathspsd1)):

| Key | Meaning |
|---|---|
| `FormatVersion` | The number 1 |
| `Paths` | One entry per installer `Version`: `From` (installed versions it upgrades in place), `Product`, `Source`, `Read`; optional `Requires.WindowsBuilds`, `Notes` |
| `Patch` | `AppliesTo`: the versions the hotfix in `JavaPatchDir` is for |
| `OnPremises` | `LastVersion`: the last connector version an on-premises Access release supports (warning only) |
| `Unproven` | Starting versions no installer of which was read; same rules, marked `not proven from this version` |
| `ReinstallFrom` | Starting versions the upgrade procedure names for uninstall and fresh install |

Versions are compared by their first three numbers; a two-number version (`26.10`) covers every release starting with it. Write every version in quotes. The file as shipped was taken from an upgrade guide of December 2026 and from the owner's word of 2026-12-14, as each `Source` says: the steps from 21.08, 22.05 and 22.09 to 23.09.0.0, and from 24.12.1.0 to 26.05 in the `Source` of 26.05, are his word, with no vendor page named; for 24.12.1.0 and 26.10 he quoted two Omnissa pages, which their `Source` lines name; apart from those two, the vendor pages the guide names have not been opened on the project. As shipped, a 21.08 connector goes 21.08 -> 23.09.0.0 -> 24.12.1.0 -> 26.10 (or 26.05) and a 22.09.1.x one 22.09.1 -> 24.07 -> 24.12.1.0 -> 26.10 (or 26.05), three runs each; 21.08 stays under `Unproven` (ROUTE marks it; Verify's `upgrade:` line names the steps without the mark). The path from 22.09.1.25 ran for real on one connector (2026-12-15); no step from 21.08 has been made. From 22.05 or 22.09.x a chain through 23.09.0.0 is as short as the one through 24.07; the tool takes 24.07 (the higher version at the first place the chains differ), and 23.09.0.0 only when 24.07 is not under `StepInstallers` and 23.09.0.0 is. A group on the 23.09.0.0 installer upgrades 21.08, 22.05 and 22.09.x connectors in place. Edit it when Omnissa publishes a release, writing who confirmed it in `Source` and the date in `Read`, then run `-Mode Verify`, which checks the file first.

Without the file: a `[note]`, no path checked, no ROUTE, hotfix after every current-generation install, audit `paths=none`; `-ForceUninstallAndReinstall` and `StepInstallers` stop the run. A faulty file stops the run (`The path data file <path> is not valid. Nothing was contacted:`, `stage=paths`).

### ROUTE, RECOMMENDED and the read before YES

Over SSH, after the sign-in check and before any password, each selected connector is read read-only (`Reading what is installed on <n> connector(s), read-only...`). ROUTE then shows per connector: `has`, `target`, `path`, `hotfix`, `files`, `server`, `note`, `route`. Route values: `FRESH INSTALL`, `already on <target>: nothing is installed.`, `UPGRADE IN PLACE`, `THIS RUN REACHES <step>, NOT <target>.` (in a dry run `A REAL RUN REACHES <step>, NOT <target>.`), `UNINSTALL, THEN FRESH INSTALL`, `NOT DONE AS THE RUN STANDS.`, `REFUSED: <reason>`, `STOPPED: <installed> is newer ...`. A connector a real run would stop at is marked `A real run STOPS at this connector.` ROUTE is a forecast; the connector decides again. RECOMMENDED lists the Access console steps the tool does not do (not tested with this tool, apart from the vendor's step of deleting a connector's services before an uninstall, tried once in the lab before route B on 2026-12-16). Over WinRM without `-ForceUninstallAndReinstall`, ROUTE shows each group's plan and each connector is read when its session opens. `-Mode Stage` shows no ROUTE.

### Route A: step by step (`StepInstallers`)

Name the in-between installers at the top of the fleet file. Each run takes one listed step per connector (the shortest chain of listed in-place upgrades). The connector ends `Success` with `RUN AGAIN: this connector is on <step>. Next step: <next>. ...`; exit code 0 when nothing else failed. Check it, then run the same command again (typing `YES` each time) until the group's installer is installed: the last run shows `UPGRADE IN PLACE to <target>.` and makes that upgrade, after which `-Mode Verify` shows `upgrade: none needed`. Not with `-Parallel` (over SSH the run stops before `YES`) or `-Mode Stage`. `ExpectVersionPrefix` is not checked on a step. On Kerberos Auth a step below the target may not get the PFX back until the last step: take the connector out of the Kerberos service hosts first.

### Route B: `-ForceUninstallAndReinstall`

Uninstall by product code, then install the group's installer fresh with the fleet entry's settings and the same configuration file. Nothing else is kept (ROUTE lists what is `LOST`: hand-edited service `.xml` files, Java memory, other hand settings). What the uninstall leaves is reported, never deleted, apart from a machine `Path` entry whose folder is still missing after a good install (below). Proven on two lab connectors without Kerberos Auth, over SSH, 21.08.0.1 to 26.05 and to 26.10 (2026-12-15, 2026-12-16): the uninstall removed the earlier generation's product, services and folder with no restart needed, and the connector showed again as one entry in the Access console, also after its services had been deleted there first.

- One connector of an Access tenant per real run (same `ConfigFile`, or same tenant URL, counts as one tenant): `STOP  -ForceUninstallAndReinstall: <n> connectors of one Access tenant would be uninstalled in one run ...` (`stage=route`).
- Refused, nothing touched: Kerberos Auth without `Pfx`, or with `-SkipDomainCheck`; an installed service missing from `Services`; two connector products registered; an uninstall entry that is not a product code; a Windows build the installer does not list (`Requires`); a FIPS setting that would change while `EnableFips` is not stated. Not contacted at all: a connector not read before `YES`, or whose installer version cannot be read (set `InstallerVersion`).
- **Restart stop.** The tool never restarts a server. When the uninstall ends 3010 or 1641, Windows reports a new pending restart, or the connector is still registered 60 seconds later, the run stops with `RestartNeeded`: `To go on with <host>: restart that server, then run the same command again with -Connector <host>.` A rerun is refused until the restart when the uninstall asked for it.
- **No roll-back.** A VM snapshot is the only way back, and it does not restore services deleted in the Access console.
- `-RemoveJava`: after the uninstall, uninstall Java programs inside the connector's folder that have a product code; others are listed and left; a failure is a warning. In the installer packages read (22.09.1.0 to 26.10; [Engineering Notes](Engineering-Notes.md#java-is-a-folder-inside-the-connector-and-java_home-outlives-it)) Java is a folder, not a program, so on those versions it is expected to find nothing; on 21.08.0.1 it found nothing too (a real run, 2026-12-15).

### State file, JAVA_HOME, hotfix, on-premises

- **State file** `%ProgramData%\AccessConnectorUpgradeState\last-change.json`, written by the wrapper at each stage of `-ForceUninstallAndReinstall` and after an upgrade that failed and left no connector. Words: `uninstalling`, `uninstall-failed`, `restart-needed`, `install-failed`, `upgrade-removed`, `ok`. Trusted only in a folder locked to Administrators and SYSTEM. Never delete it on a server waiting for a restart. Written (`ok`, folder locked) by the two route B runs of 2026-12-15 and 2026-12-16; read back by a later run: not proven.
- **JAVA_HOME:** read only. Warnings, with the commands to check and fix it, when the machine's or a service account's own value would stop a service. The tool never changes it.
- **Checked again after a good install** (1.7.0, the owner's request of 2026-12-16; built, not proven): after the vendor installer returned 0, 3010 or 1641, the install wrapper reads `JAVA_HOME` again and what route B's uninstall left, and the summary, its CSV and `result.json` keep only what is still so. The wrapper's run log keeps the earlier warnings as said and adds `After the install: ...` lines (`OK` put right, `WARN` still so). Route B says the machine `JAVA_HOME` once. A failed machine `Path` change is in the result (`PathProblem`) and in the summary. A dry run, a stop or a failed install keeps the warnings as said.
- **Machine `Path`** (1.7.0, the owner's request of 2026-12-15; run after route B's fresh install on two lab connectors, 2026-12-15 and 2026-12-16; the rest built, not proven): after the vendor installer returned 0, 3010 or 1641, on every route, the install wrapper removes the machine `Path` entries whose folder does not exist and that name a connector product folder (`Access Connector`, `Workspace ONE Access`), written without a variable (an entry with `%` always stays), and a bare `/bin` or `\bin` when the system drive has no `\bin` folder. Nothing else changes. The value before is saved as `MachinePath_<stamp>.txt` in the run's `Logs` folder, written back with its own kind (`REG_EXPAND_SZ`) and read back. `OK` line per entry; an error is one `WARN` and changes no exit code. A dry run only names them. `result.json` `PathRemoved`. Seen in the lab: a step that moves the connector to the other generation's folder leaves the old folder's `OpenJDK/bin` entry, and so does route B's uninstall ([Engineering Notes](Engineering-Notes.md#the-machine-path-keeps-entries-that-point-nowhere)).
- **Hotfix rule:** with the path data, applied only on a current-generation connector that ends the run on a version `Patch.AppliesTo` lists; never on the earlier generation. A run that will not apply a listed hotfix (no `JavaPatchDir`, or `-SkipJavaPatch`) says so before `YES` and in the summary.
- **On-premises warning:** a run that installs above `OnPremises.LastVersion` warns for connectors of an on-premises Access appliance. It never stops a run: the tool cannot tell whether a tenant is on-premises.
- A staged wrapper from an earlier release is refused: `Install-AccessConnector.ps1 in <folder> is from an earlier release ...`. Stage the `Silent Install` folder of the same release.

## Troubleshooting index

Messages are shortened; the linked heading has the full text, the cause and the fix. Abbreviation: TS = [Troubleshooting](Troubleshooting.md).

| Symptom or message | Cause | What to do | Read |
|---|---|---|---|
| `This script needs PowerShell 7 or later (pwsh)` | Started under Windows PowerShell 5.1 | Install PowerShell 7, start with `pwsh` | [TS](Troubleshooting.md#before-anything-is-changed) |
| `No fleet file found in ...` | No fleet file name looked for exists | Copy `fleet.example.psd1`, use `-ImportFleet`, or `-Fleet`/`-FleetConfig` | [TS](Troubleshooting.md#before-anything-is-changed) |
| `Unknown tenant(s): ...` | `-Tenant` matches no `Name` in the file in use | Check the plan's fleet file line | [TS](Troubleshooting.md#before-anything-is-changed) |
| `Unknown connector(s): ...` | Host not in the file, or in a group `-Tenant` leaves out | Use the exact `Host`, or add its group | [TS](Troubleshooting.md#before-anything-is-changed) |
| `Each fleet entry needs a Name of its own ...` | Two entries share a `Name`, or one has none | Give each entry its own `Name` | [TS](Troubleshooting.md#before-anything-is-changed) |
| `Files this run needs are missing under ...` | A named file is not in this staging copy | Add it, or run from the copy the message names | [TS](Troubleshooting.md#before-anything-is-changed) |
| `-Mode <value> is not a mode ...` | Misspelt value | Use a listed value | [TS](Troubleshooting.md#before-anything-is-changed) |
| `... contain(s) a double quote ... Nothing was changed.` | A password the installer gets holds `"` | Change that password | [TS](Troubleshooting.md#before-anything-is-changed) |
| `A prompt needs an answer, but this run has no terminal ...` | Input redirected or `-NonInteractive` | Run interactively; for unattended windows use Stage, then `-Schedule` | [TS](Troubleshooting.md#before-anything-is-changed) |
| `Stopped by an unexpected error: <message>` | An error the script did not expect | Read the error log; Verify before running again | [TS](Troubleshooting.md#before-anything-is-changed) |
| `The SSH sign-in check failed on <n> of <m> connector(s)` | SSH sign-in failed on those hosts | Follow each host's hint (Connecting); or leave them out with `-Connector` | [TS](Troubleshooting.md#before-anything-is-changed) |
| `Permission denied (publickey)` | Account does not exist, or key not accepted (SSH does not say which) | Check `SshUser`; then the key (`-SshKey`, `administrators_authorized_keys`) | [TS](Troubleshooting.md#connecting) |
| `Host key verification failed` | Server rebuilt, or something else answers | Confirm, `ssh-keygen -R <host>`, connect once by hand | [TS](Troubleshooting.md#connecting) |
| `Connection timed out` / `refused` / `No route to host` | Port 22 blocked, or sshd not running (endpoint firewall too) | Start sshd, open port 22 from the admin machine | [TS](Troubleshooting.md#connecting) |
| `Too many authentication failures` | Too many keys offered | `-SshKey` and `IdentitiesOnly yes` | [TS](Troubleshooting.md#connecting) |
| `... could not prepare C:\ProgramData\AccessConnectorUpdate ...` | Not an administrator, or the staging folder was refused (other owner, entry or link) | Use an admin account; rename the folder and stage again | [TS](Troubleshooting.md#connecting) |
| `Could not sign in to <host> over WinRM as <user>` | Wrong account or password, not admin, locked out, or `0x8009030e` (account does not exist) | Retype as `DOMAIN\name`; stops the group and, by default, the run | [TS](Troubleshooting.md#connecting) |
| `WinRM could not sign in to <host> by its name (0x80090322 ...)` | Kerberos Auth set-up holds `HTTP/<host>` | `-Mode SSH`, or `spn_prefix` (dry runs only proven) | [TS](Troubleshooting.md#0x80090322-on-a-kerberos-auth-connector) |
| `DryRunFailed`, `pre-flight exit ...` | A pre-flight check failed, or a real run would refuse | Read the lines above and `AccessConnector_Audit_*.log` | [TS](Troubleshooting.md#pre-flight-and-dry-run) |
| `Stopping: the domain refused the service account's sign-in ...` | Wrong service account name or password (lockout risk) | Check `ServiceAccount` and password; ask domain admins if locked | [TS](Troubleshooting.md#pre-flight-and-dry-run) |
| `Could not start the task as <account>` | Wrong domain admin name or password, or a connector-side reason named after it | Retype as `DOMAIN\name`; nothing was changed | [TS](Troubleshooting.md#pre-flight-and-dry-run) |
| `this sign-in (...) cannot query Active Directory` | Kerberos Auth run without a domain admin | Give a domain admin; with Stage, run as one | [TS](Troubleshooting.md#pre-flight-and-dry-run) |
| `Not started: this server writes ... (module logging)` or `... command line of every new process ...` | An event-log policy would keep passwords | Lift the policy for the run, or `-AllowPasswordsInEventLog` and change passwords | [TS](Troubleshooting.md#pre-flight-and-dry-run) |
| `this connector is installed in FIPS mode; set EnableFips = $true` | FIPS mismatch (cannot change after install) | Set `EnableFips` to match | [TS](Troubleshooting.md#pre-flight-and-dry-run) |
| `Not scheduled: ...` | `-Schedule` refusal: past time, task running, not a domain account | Follow the message | [TS](Troubleshooting.md#pre-flight-and-dry-run) |
| `Failed`, `installer exit <code>` | Vendor installer failed | MSI log (`Return value 3`), then Verify | [TS](Troubleshooting.md#during-and-after-the-install) |
| `Unhealthy: only n of m services running` | A service did not start in four minutes (up to 1.6.0 also a false report on the earlier generation) | Check that service's log, start it, Verify | [TS](Troubleshooting.md#during-and-after-the-install) |
| `Unhealthy: Kerberos keytab missing or empty` | The vendor Kerberos set-up could not reach Active Directory or failed: no domain sign-in (`-SkipDomainCheck`), RSAT-AD-PowerShell or RSAT-ADDS-Tools missing, or AD Web Services (TCP 9389) not reachable | `-Mode RepairKeytab` | [TS](Troubleshooting.md#during-and-after-the-install) |
| `Unhealthy: the Kerberos service serves '...' not the PFX certificate` | Certificate step did not put the PFX back | `-Mode RepairCertificate` | [TS](Troubleshooting.md#during-and-after-the-install) |
| `Unhealthy: the installer needs this server restarted` | Exit 3010 or 1641 | Restart in your own time, then Verify | [TS](Troubleshooting.md#during-and-after-the-install) |
| `the connector returned no result` | Connection dropped or helper stopped; work may still run | Check `result.json` and `task-console_*.log`; do not start a second run | [TS](Troubleshooting.md#during-and-after-the-install) |
| `Stopping: <host> did not succeed (<status>) ...` | A real run stops at the first failure | Fix that connector, run again | [TS](Troubleshooting.md#during-and-after-the-install) |
| Verify `keytab EMPTY (6 bytes)` | Keytab not written | `-Mode RepairKeytab` | [TS](Troubleshooting.md#verify-shows-something-wrong) |
| Verify `certificate SELF-SIGNED by the installer` | PFX not on the service | `-Mode RepairCertificate` | [TS](Troubleshooting.md#verify-shows-something-wrong) |
| Verify `java flag 2/4` | Hotfix flag missing on some Java processes | Rerun upgrade or hotfix; restart services | [TS](Troubleshooting.md#verify-shows-something-wrong) |
| `STOP  -RemoveJava is only valid together with -ForceUninstallAndReinstall.` | Switch alone | Add the other switch or drop it | [TS](Troubleshooting.md#before-anything-is-contacted) |
| `STOP  -ForceUninstallAndReinstall needs the path data file upgrade-paths.psd1 ...` | File not beside the scripts | Copy the release's `upgrade-paths.psd1` | [TS](Troubleshooting.md#before-anything-is-contacted) |
| `The path data file <path> is not valid ...` | A format fault (often an unquoted version) | Correct it, then Verify | [TS](Troubleshooting.md#before-anything-is-contacted) |
| `StepInstallers in the fleet file cannot be used ...` | A bad item, version or duplicate | Fix each listed line | [TS](Troubleshooting.md#before-anything-is-contacted) |
| ROUTE `NOT DONE AS THE RUN STANDS. There is no listed direct upgrade ...` | No direct path to the group's installer | Way A (`StepInstallers`) or Way B (`-ForceUninstallAndReinstall -Connector`) | [TS](Troubleshooting.md#route-the-read-before-yes-and-the-stops-after-it) |
| `<host>: not read: <reason>` | Read before `YES` failed | Fix the reason; with Route B the host is not contacted | [TS](Troubleshooting.md#route-the-read-before-yes-and-the-stops-after-it) |
| `... connectors of one Access tenant would be uninstalled in one run` | Route B on two connectors of one tenant | Name one with `-Connector` | [TS](Troubleshooting.md#route-the-read-before-yes-and-the-stops-after-it) |
| `A real run would STOP here: <reason>` / `REFUSED: ...` | Version gate or Route B refusal on the connector | Read the reason | [TS](Troubleshooting.md#refused-on-the-connector) |
| `RestartNeeded` | Uninstall asked for a restart, or connector still registered | Restart, then the same command with `-Connector` | [TS](Troubleshooting.md#-forceuninstallandreinstall-restart-failures-and-what-is-left) |
| `... the connector was uninstalled and the install failed: no connector is installed.` | Fresh install after the uninstall failed | Read the MSI log; if the config file was rejected, generate a new one in the console | [TS](Troubleshooting.md#-forceuninstallandreinstall-restart-failures-and-what-is-left) |
| WARN `JAVA_HOME of the service account <account> is <path>` | A `JAVA_HOME` that would stop a service | The printed commands; the tool never changes it | [TS](Troubleshooting.md#java_home-and-the-path-warnings) |
| OK `Removed from the machine Path (its folder does not exist): <entry>`, or WARN `Could not change the machine Path: <reason>. ...` | (1.7.0) The cleanup after a good install; a failure changes no exit code | Nothing; to undo, put back the saved `MachinePath_<stamp>.txt` | [TS](Troubleshooting.md#the-machine-path-after-the-install) |
| OK or WARN `After the install: ...`, or WARN `The warnings above could not be checked again after the install: <reason>. ...` | (1.7.0) The wrapper's check, after a good install, of what it warned of before; `OK` lines leave the summary | `OK`: nothing. `WARN`: the printed commands, then `-Mode Verify` | [TS](Troubleshooting.md#the-warnings-checked-again-after-the-install) |
| Dry run, after SUMMARY: `<host>: A REAL RUN OF THIS COMMAND REACHES <step>, NOT <target>. ...` | (1.7.0) A step's dry run passed; it installed nothing | The same command without `-DryRun`, then again for the next step | [TS](Troubleshooting.md#route-the-read-before-yes-and-the-stops-after-it) |
| `-ImportFleet`: `The spreadsheet has <n> problem(s). Nothing was written:` | Spreadsheet rules broken | Fix each, rerun `-DryRun` | [TS](Troubleshooting.md#building-the-fleet-file-from-a-spreadsheet--importfleet) |
| Discover `<host>: not reached: <reason>` | SSH sign-in or read failed | As in Connecting; then run Discover again for it, or fill the row in by hand. The import refuses a row with no `Group`, and deleting the row drops that connector from the fleet file | [TS](Troubleshooting.md#discovering-existing-connectors--mode-discover) |
| You want the previous version back | The tool never downgrades (`STOPPED: <installed> is newer ...`); neither `-ForceReinstall` nor `-ForceUninstallAndReinstall` helps | Restore the snapshot taken before the change; or uninstall the connector by hand, point its group (or a group of its own) at the previous installer, and clean install that server with `-Connector`, after checking the tenant accepts that version (not yet tested) | [Getting Started 14.25](Getting-Started.md#1425-an-upgrade-that-failed-or-a-version-you-want-to-back-out-of) |
| `Fleet file not found: <path>` | `-FleetConfig` names a file that does not exist | Correct the path (relative to the current folder) | [TS](Troubleshooting.md#before-anything-is-changed) |
| `No connectors selected` | The mode left every group out (repair modes skip groups without Kerberos Auth), or the groups list no connectors | Check `-Tenant` and the mode | [TS](Troubleshooting.md#before-anything-is-changed) |
| `ssh was not found on the PATH` | No OpenSSH client on the admin machine | Install the OpenSSH client | [TS](Troubleshooting.md#before-anything-is-changed) |
| `-Mode WinRM needs Windows` | WinRM started from macOS or Linux | Use SSH mode | [TS](Troubleshooting.md#before-anything-is-changed) |
| `Not interactive: add -Yes` | Input redirected at the `YES` prompt | Add `-Yes`; passwords are still asked at prompts, so for an unattended run use Stage, then `-Schedule` | [TS](Troubleshooting.md#before-anything-is-changed) |
| `Fleet file settings are not valid. Nothing was contacted` | A port, `EnableFips`, `InstallDir` or proxy setting is wrong | Correct the entry named | [TS](Troubleshooting.md#before-anything-is-changed) |
| `scp to <host>:... failed` / `installer hash mismatch on <host> after copy` | Disk full, SFTP subsystem disabled, or the copy cut short | Free space; keep `Subsystem sftp sftp-server.exe`; check antivirus; run again | [TS](Troubleshooting.md#connecting) |
| `a task named AccessConnectorUpgrade-RunAs is already running` | An earlier run is still working on that connector | Wait; read `task-console_*.log` there | [TS](Troubleshooting.md#pre-flight-and-dry-run) |
| `Unhealthy: installed version is X, expected Y*` | `ExpectVersionPrefix` not changed with the installer, or the install did not take | Correct the fleet file, or read the MSI log | [TS](Troubleshooting.md#during-and-after-the-install) |
| `the task is still running after 120 minutes` | The scheduled task has not finished; it was left running | Read `task-console_*.log`; do not start a second run | [TS](Troubleshooting.md#during-and-after-the-install) |
| Dry run `note - A real run would SKIP this connector` | Already on the installer's version; passwords still checked | Nothing; add `-ForceReinstall` only to reinstall | [TS](Troubleshooting.md#during-and-after-the-install) |
| Verify `certificate DOES NOT NAME THIS SERVER`, `EXPIRED` or `not checked` | PFX lacks this name; past its end date; service down or old helper | A certificate naming every connector; a new PFX then RepairCertificate; start the service and Verify again | [TS](Troubleshooting.md#verify-shows-something-wrong) |
| Browser privacy warning at `https://<connector>/eks/...` | Kerberos Auth serves the installer's self-signed certificate (usually after an upgrade) | `-Mode RepairCertificate` | [TS](Troubleshooting.md#kerberos-specifics) |

Also read [Things not to do](Troubleshooting.md#things-not-to-do) and, for the set-up scripts, [Prerequisites](Troubleshooting.md#setting-up-powershell-7-and-openssh-server-prerequisites).

## Proven and not yet proven

The [Validation Record](Validation-Record.md) is the authority: "proven" there means a real run against a connector with the result checked independently afterwards. A proven row proves the path with the version that made it.

**Proven by real runs (with the tool version named in the record):**

- Upgrades over SSH through the scheduled task (Kerberos Auth), with the PFX put back at the end (1.5.5); upgrades without Kerberos Auth over SSH; a three-connector upgrade over WinRM (1.0.x).
- Clean installs over SSH, with Kerberos Auth through the scheduled task (1.5.5); forced reinstalls at the same version (1.3.0, 1.5.0, 1.5.5); one connector taken 24.07 -> 24.12.1 -> 26.10 (1.5.5, with a second fleet file, not `StepInstallers`).
- Stage then `Run-Upgrade.cmd` as a domain admin (1.1.0); the helper's `-Schedule` running a dry-run job (`DryRunPassed`) at the console (1.5.1) and over `ssh -t` (1.5.2), on connectors without Kerberos Auth; no real install has run from a `-Schedule` job yet.
- RepairCertificate (1.3.0) and RepairKeytab (1.2.x) that changed connectors; both skipping connectors that needed nothing (1.5.5).
- Verify on all ten lab connectors (latest 1.5.6) and its exit code 1 on a red line; Discover on all ten (1.5.0) and its drafts imported back; the Excel for Mac template import.
- Dry runs catching wrong passwords and missing files; the SSH sign-in check (1.5.1); a refused WinRM sign-in stopping the run (1.5.2, 1.5.6); a newer installed version refused in a dry run (1.5.5); the helper's event-log refusal in a dry run and `-AllowPasswordsInEventLog` in one dry run (1.5.5); vendor log cleaning (since 1.2.2).
- WinRM dry runs to Kerberos Auth connectors with `spn_prefix` set (1.5.5).
- 1.7.0 on three lab connectors of the earlier generation, 21.08.0.1 and 22.09.1.25 (2026-12-14, over SSH from macOS, under Windows PowerShell 5.1 on the connectors): Verify and Discover; dry runs with no new switch refused as ROUTE foretold (below every version the file then named; no listed direct upgrade), the services of the 21.08.0.1 connectors not restarted (same process ids); a dry run of a first step with `StepInstallers` (`DryRunPassed`); the three switch-conflict stops (`stage=args`, nothing contacted); dry runs of `-ForceUninstallAndReinstall` on all three, toward 26.10 and 26.05, also with `-RemoveJava` on 21.08.0.1 (no Java program entry found in the connector's folder) and with `-SkipJavaPatch`, each `DryRunPassed`, and its refusal of a fleet entry whose `Services` left out an installed service (`DryRunFailed`); a step with `-Parallel` stopped before `YES` (`stage=route`); the helper refused a staged install wrapper of 1.5.6; afterwards no service had restarted and there was no state folder. Not a real upgrade.
- 1.7.0 on 2026-12-15 (over SSH from macOS unless named): Verify with the path data as shipped; dry runs of the first step from 21.08.0.1 into 23.09.0.0 (toward 26.10 and 26.05), of an installer the path data has no entry for (path not checked), and over WinRM from a Windows admin machine of `-ForceUninstallAndReinstall` (the read before `YES` over WinRM) and of a step; then route A for real on one connector without Kerberos Auth, three runs of the same command, each after its dry run, with Verify and a check by hand after each: 22.09.1.25 -> 24.07.0.0 (a step in the earlier generation), -> 24.12.1.0 (a step across the generations: product, services and folder changed, the machine `JAVA_HOME` warning before it), -> 26.10.0.0 (an upgrade in place by the path data, the hotfix applied, flag 2/2); `RUN AGAIN` and `next` after the steps; the Access console accepted the connector at 26.10. Also a dry run of `-ForceUninstallAndReinstall` on that connector at 24.12.1.0. Those runs used the build before the two changes of that day.
- 1.7.0 as committed later on 2026-12-15 (commit `c24ed55`, with the two changes of that day), over SSH from macOS: route B for real on the two 21.08.0.1 lab connectors without Kerberos Auth, each after its dry run: on 2026-12-15 to 26.05.0.0 with `-RemoveJava` (no Java program entry found, nothing removed), on 2026-12-16 to 26.10.0.0 after the connector's services were deleted in the Access console. Each: the services stopped, the uninstall by product code (exit 0; the old product, services and folder gone), no restart needed, the fresh install (exit 0) with the fleet entry's settings and configuration file, the hotfix (flag 2/2), the old folder's `OpenJDK/bin` machine `Path` entry removed with the value saved first (`PathRemoved`), the state file `ok` in a folder locked to SYSTEM and Administrators, Verify `[OK]`, no recorded password value unmasked in the vendor logs. The Access console showed one entry each; the deleted one came back and was then accepted in an authentication method's service hosts and a directory's sync hosts at 26.10. Their summaries still repeated the warnings said before the install, which the change of 2026-12-16 (not yet run) is for. The dry run of 2026-12-16 showed the new start line, the on-premises warning in the new words and no text of a real run; of the dry run of 2026-12-15 (to 26.05, where no on-premises warning is due) only the end of the screen and the wrapper's `Path` line were kept.

**Set-up scripts in `Prerequisites`** (own versions): `Install-OpenSSHServer.ps1` 1.0.0 ran on ten servers that already had OpenSSH Server, 1.0.2 made one first install on a lab domain controller, and 1.0.3 ran on servers it had already set up (by hand and from Group Policy) and changed nothing; 1.0.4 and 1.0.5, the version that ships, have not run on Windows. `Deploy-OpenSSH-GPO.ps1` 1.0.0 ran against one domain; 1.0.1 has not. `Install-PowerShell7.ps1` 1.0.2 ran on one Windows admin machine that needed no change (no download or install exercised); 1.0.3 and its `.cmd` have not run on Windows. `install-powershell7-macos.sh` 2.1.2 upgraded PowerShell 7 on one Mac.

**Built, not yet proven (selected):**

- Everything new in 1.7.0 and 1.6.0 beyond what ran above (the paths not yet run, the steps into 23.09.0.0 of 2026-12-14 among them, `StepInstallers` on Kerberos Auth or over WinRM, `-ForceUninstallAndReinstall` beyond the two runs above (Kerberos Auth, the current generation, WinRM, its refusals), the Java uninstall of `-RemoveJava`, restart stops, the state file read back, the hotfix left out, most JAVA_HOME warnings, the dry run that goes on, keytab check-first, the words of a dry run of a step, the machine `Path` cleanup on other routes, and the change of 2026-12-16: the warnings checked again after a good install).
- SSH from a Windows or Linux admin machine; `-ImportFleet` and Discover on Windows; a fleet file written by the import used in a run.
- Any real run with `-Parallel` or `-ParallelTenants` (`-ParallelTenants` has no run at all).
- A real WinRM upgrade with 1.4.0 or later; a clean install over WinRM; a real WinRM upgrade of a Kerberos Auth connector; CredSSP.
- Installer settings (proxy, ports, install folder, FIPS) in a real install; the restore after a failed vendor install.
- Connector versions other than those listed under [What the tool is](#what-is-proven-where).

**What 1.7.0 changes in runs that use no new switch** (eight; built, not proven, apart from what ran: the refusal, the match by exact product name and the refusal of a staged wrapper from an earlier release in dry runs on 2026-12-14; on 2026-12-15 in real runs the hotfix rule, and on the earlier generation the services stopped and health judged by its own names; the eighth only after route B's fresh install, 2026-12-15 and 2026-12-16): with `upgrade-paths.psd1`, an older connector with no listed direct upgrade is refused (up to 1.6.0 it was upgraded across the gap), and an installer whose version cannot be read is refused while a connector is installed; the hotfix runs only on versions `Patch.AppliesTo` lists, never on the earlier generation; the legacy family, an unknown connector-like product and services left without a product are refused; products are matched by exact name; on the earlier generation the services are stopped, the FIPS check and keytab copy applied, and health judged by that generation's service names; a staged wrapper from an earlier release is refused; and (2026-12-15) after every install that ended well, the machine `Path` entries whose folder does not exist are removed. Of the paths earlier versions proved (an upgrade, a clean install, a forced reinstall, a dry run through the task, the repairs), only an upgrade (24.12.1.0 -> 26.10, without Kerberos Auth, over SSH) has run with 1.7.0; Verify has, with the path data, on both generations (2026-12-14 and 2026-12-15).

The runs still to make for 1.7.0 are listed in [Runs still to make for 1.7.0](Validation-Record.md#runs-still-to-make-for-170).

Known weaknesses ([Validation Record](Validation-Record.md#known-weaknesses)) include: the tool cannot see Sysmon or endpoint security software that records process command lines, so the installer's passwords are kept there whatever `-AllowPasswordsInEventLog` says; with `-Parallel` a wrong service account password costs one failed domain sign-in per connector; the Active Directory check proves read access only, not the right to create or reset the connector's account; any local user on a connector can make the staging folder step refuse (it fails closed).

## Questions to ask the administrator first

Ask before suggesting a command. Never ask for a password.

1. **Is anything running now** on these connectors: another admin, another window, a scheduled job, a run that "returned no result"?
2. **Admin machine:** macOS, Linux or Windows? Does `pwsh --version` show 7 or later?
3. **Transport:** SSH or WinRM? For SSH: does `ssh <user>@<host> hostname` work with the key; is the key named in the SSH settings file or by `-SshKey`?
4. **Tool version:** what does `-Help` show for the orchestrator, the helper and the wrapper? Is `upgrade-paths.psd1` beside the two `FleetDeploy` scripts, from the same release?
5. **Fleet file:** which file (the plan's `Fleet file` line), which group (`-Tenant`) and which connectors?
6. **Kerberos Auth:** does the group install `KerberosAuthService`? Is there a `Pfx`? Is a domain admin account available to type at the prompt?
7. **Versions:** what does `-Mode Verify` show as installed, and what version is the group's installer? Any connector of the earlier generation, or with no listed direct upgrade (the `upgrade:` line)?
8. **Tenant type:** cloud, or an on-premises Access appliance (the on-premises limit)?
9. **Change window:** how long; are VM snapshots taken; how many connectors per tenant and per service (a single connector is offline during its upgrade)?
10. **Security baseline:** is module logging or "Include command line in process creation events" on? Is Sysmon or endpoint software recording command lines?
11. **What happened so far:** has a dry run passed; what status and message (with host, tenant and account names replaced); are `-AuditLog` and `-ErrorLog` in use?

## Glossary

| Term | Meaning |
|---|---|
| Admin machine | The computer the orchestrator runs on (PowerShell 7). |
| Connector | A Windows server running the Omnissa Access Connector. |
| Tenant | An Omnissa Access service, cloud or on-premises. Each connector belongs to one. |
| Connector group | One entry in the fleet file's `Tenants`: connectors with the same installer, configuration file, services and certificate. Selected with `-Tenant`. |
| Fleet file | `fleet.psd1` (or `fleet.<name>.psd1`) in `FleetDeploy`: groups, connectors, files and settings. No passwords. |
| Staging folder | On the admin side: the folder holding the tool and the files to install. On a connector: `C:\ProgramData\AccessConnectorUpdate`, locked to Administrators and SYSTEM. |
| Staging folder step | The check and lock of the connector's staging folder before anything is copied (`Protect-StageFolder`). |
| Payload | What is copied to a connector: scripts, installer, configuration file, PFX, certificates, hotfix, `job.json`, `Run-Upgrade.cmd`. |
| `job.json` | The job for the helper: files, services, settings, flags; (1.7.0) path data, target and step. No passwords. |
| Orchestrator, helper, wrapper | `Invoke-AccessConnectorUpgrade.ps1`, `Invoke-ConnectorUpgradeLocal.ps1`, `Install-AccessConnector.ps1`. |
| Configuration file | The tenant's `es-config.json` from the Access console. Never printed. |
| Service account | The AD account the Kerberos Auth and Virtual App services run as. |
| Domain admin (run-as account) | The account the Kerberos Auth install or keytab repair runs under, in a one-time scheduled task. |
| PFX | Certificate with private key for the Kerberos Auth service. |
| Keytab | The Kerberos key file of the Kerberos Auth service. Empty = 6 bytes. |
| Dry run | `-DryRun`: payload copied and pre-flight run; nothing installed. |
| Pre-flight | The wrapper's checks before anything is changed. |
| Version gate | The wrapper's decision from installed and installer versions. |
| Health check | The checks after an install (services, version, patch flag, keytab, certificate, restart). |
| Health gate | The rule after each connector: on a real run, anything but `Success` stops what is not yet started. |
| Hotfix, Java4Shell patch | The vendor `Java4shellPatch.bat` (HW-283446) in `JavaPatchDir`; adds `-XX:-UseBASE64Intrinsics` to four service files. |
| Generation | `Access Connector` (current) or `Workspace ONE Access Connector` (earlier). |
| Legacy family | `VMware Identity Manager Connector`: another product; refused. |
| Path data | `upgrade-paths.psd1`: supported upgrade paths as data (1.7.0). |
| ROUTE | The section before `YES` saying what a run will do on each connector (1.7.0). |
| RECOMMENDED | The Access console and server steps the tool does not do, printed after ROUTE (1.7.0). |
| Step, in-between step | One listed in-place upgrade toward the group's installer, using `StepInstallers` (1.7.0). |
| Route A, Route B | Step by step; uninstall and install fresh (`-ForceUninstallAndReinstall`). |
| Restart stop | `RestartNeeded`: Route B stopped after the uninstall because a restart is needed. |
| State file | `last-change.json` under `%ProgramData%\AccessConnectorUpgradeState` (1.7.0). |
| On-premises limit | `OnPremises.LastVersion`: a warning, never a stop. |
| Discover draft | The CSV `-Mode Discover` writes, in the `-ImportFleet` columns. |
| Partial read | A Discover run that left out some of the fleet file's connectors; it starts a new fleet file. |
| Central log folder | `CentralLogRoot`, default `FleetDeploy\FleetLogs`. |
| `spn_prefix` | Microsoft's registry value on the admin machine that makes WinRM ask for `WSMAN/<host>`; set by the administrator, never by the tool. |
| `0x80090322` | WinRM wrong-principal error on Kerberos Auth connectors. |
| Event 4688 | Windows process-creation event; with command-line logging on it would keep the installer's passwords. |
| Masking | Replacing passwords with asterisks in output and logs. |
| `[ignored]`, `[note]` | Lines naming a switch with no effect, or something that will not happen the way it looks. |
