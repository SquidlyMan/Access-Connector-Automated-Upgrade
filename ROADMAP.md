# Roadmap

Known gaps and planned work, most useful first. Item 3 under Next is tracked as issue 3 on the repository.

## Next

### 1. Service selection for a connector or group of connectors (done)

Services are chosen per connector group (one fleet entry), and a group can hold a single connector. This is documented in Getting Started section 11 and in the Fleet File Reference. Issue 1 is closed.

Small follow-ups, not scheduled: have Verify and the plan show installed services against wanted services and say when a forced reinstall is needed; print a reminder to disable the connector's Active Directory account when Kerberos Auth is removed.

### 2. Carry the remaining installer settings through the fleet file (done in 1.4.0)

Install folder, FIPS mode, service ports and outbound proxy are fleet-file settings; the proxy password is asked at run time. Issue 2. Not yet proven by a real run (Validation Record).

### 3. Prove the unproven paths

From the Validation Record, which says what each real run has proven. Still to run (the main paths; the record lists every one, with what of it is proven):

**First:** an upgrade, install or real repair with 1.5.0, 1.5.1, 1.5.2 or 1.5.3 (so far only Verify, Discover, dry runs, `-Mode Stage -DryRun` and runs stopped at a refused sign-in have run with them), and a WinRM run that is not a dry run.

**The tool:** the certificate step inside a real upgrade (needs the next connector release: a forced reinstall is a fresh install, where the installer keeps the PFX), WinRM with Kerberos Auth connectors, `-Parallel`, `-ParallelTenants`, SSH modes from Windows and Linux admin machines, cmd.exe as the SSH default shell, the fleet file picked by computer or domain name, the restore after a failed vendor install, connector versions other than those run so far, the 1.4.0 installer settings and the 1.4.0 wrapper checks, the orchestrator's refusal of Windows PowerShell 5.1 (1.4.0), the 1.4.1 refusal of a connector whose installed version is newer than the installer, and the 1.5.3 staging folder step (over SSH on standard input and over WinRM, its refusals, and the helper's repeat of it before a run-as task or `-Schedule`).

**The rest of the 1.5.0 spreadsheet import and discovery** (`-Mode Discover` has read all ten lab connectors read-only with the final build, its drafts imported back gave the hand-written fleet files' settings, a partial read started a new fleet file that the import then filled, and the template saved by Microsoft Excel for Mac imported unchanged): a workbook saved by Excel for Windows and a CSV file saved by Excel, the import and discovery on a Windows admin machine, discovery of a connector with a proxy, custom ports, a non-default install folder or FIPS mode, discovery of a connector that cannot be reached, with a read error, or with a self-signed or unreadable Kerberos certificate, case-only grouping on real connectors, the stop at a prompt with no terminal on a real scheduler, and a fleet file written by the import used for a real run.

**The rest of what 1.5.1 and 1.5.2 add.** Proven in the lab between 2026-11-24 and 2026-12-01: Verify through the new SSH transport, and its exit code 1 on a stopped service; the SSH sign-in check before the prompts; a refused SSH sign-in with SSH's reason and the `Permission denied` hint; the stop on a WinRM sign-in refused for an account that does not exist; and the `-Schedule` task that runs as its domain account and deletes itself, at the console (1.5.1) and over SSH with key sign-in under the account typed at the prompt (1.5.2). Still to run: `Run-Upgrade.cmd` written by Stage through the new SSH transport; the other SSH hints, and the `Invalid user` line in the connector's OpenSSH event log that the `Permission denied` hint names; the WinRM stop for a wrong password of a real account, with `-Parallel`, and with `-ContinueOtherTenants` and a second tenant; Verify's exit code 1 on an empty or missing keytab, a certificate that is not a proper one and a connector that cannot be read; and for `-Schedule`, a job with Kerberos Auth run by the task, its refusals of a time that has passed, of a task already running, of `-RunAsTask` and of a built-in account, `-RunAsUser`, the switches its run is given, a failure at the step that protects the passwords, writes `secrets.dat` or registers the task, an earlier `secrets.dat` moved aside and put back, one written by 1.5.1 (user scope) read by 1.5.2, and a task that never runs.

**The set-up scripts in `Prerequisites`.** Proven: `Install-OpenSSHServer.ps1` on ten servers that already ran OpenSSH Server (1.0.0) and, with 1.0.2, a first install with `-AllowFrom` and a server where OpenSSH Server was installed but had never started; `Deploy-OpenSSH-GPO.ps1` deploying to one OU, and updating its GPO; `Install-PowerShell7.cmd -CheckOnly` on a Windows admin machine; `install-powershell7-macos.sh --dry-run` on a Mac. Still to run, each on one machine first: PowerShell 7 installed and updated on a Windows and on a macOS admin machine, and `Install-PowerShell7.cmd`'s pause on a failure or a restart code and its exception for SYSTEM; `Install-OpenSSHServer.ps1` through `Invoke-Command`, with `-Source`, `-Banner`, `-DefaultShell` or `-LoginAlert`, on a server without `sshd_config_default`, with a start that fails and puts the previous `sshd_config` back, or (1.0.3) leaves sshd stopped where there was no `sshd_config` before the run, and its hint for an install that fails with `0x80072F8F`; and for the Group Policy deployment, a computer running the updated payload at startup, `-PayloadParameters`, the refusals against a real domain, and the deployer's `YES` prompt in a Windows console.

### 4. Fleet file from a spreadsheet, and discovery of existing connectors (done in 1.5.0)

`-ImportFleet` writes the fleet file from an Excel workbook or a CSV file with one row per connector, after checking it. `-Mode Discover` reads installed connectors over SSH, read-only, into a draft spreadsheet in the same columns. Templates in `FleetDeploy`. Offline tests in three suites. With the final build, Discover read the ten lab connectors with every draft row complete, and its drafts imported back gave the same settings as the hand-written fleet files, apart from `ExpectVersionPrefix` (left blank by design; the import named it for every group) and one syslog host name mistyped on a connector at its installation (that connector was drafted as `<entry>-2`, and the other connector of its entry kept the entry's name). A partial read started a new fleet file with the original's top-level settings, and importing into it needed no `-Yes`. What is still unproven is in item 3 and the Validation Record.

## Later

- **WinRM parity:** Verify, RepairKeytab and RepairCertificate over WinRM; logs copied back in WinRM mode.
- **Discovery over WinRM:** `-Mode Discover` from a Windows admin machine where the connectors have no SSH.
- **Generic post-install step:** the patch step is tied to the Java4Shell patch and its flag. Make it a named script and an optional check, so a future vendor patch needs no code change.
- **Compatibility pre-check:** warn when the installer version is not listed as a supported upgrade from the installed version.
- **Clean-up option:** remove the staged installer, configuration file and PFX from the connector after a successful run.
- **Certificate expiry warning** in Verify, a set number of days ahead.
- **Tests:** eight offline suites in `tools/`. Three cover the tool: the spreadsheet import and discovery (1.5.0) and, since 1.5.1, the SSH sign-in check and messages, the WinRM sign-in stop, Verify's exit code and the helper's `-Schedule`. Five cover the `Prerequisites` scripts, among them the 144-check Group Policy simulation of `Deploy-OpenSSH-GPO.ps1` (`tools/test_prereq_gpo_sim.ps1`, since 2026-12-01). `tools/check_scripts.sh` runs all eight, but the simulation (about 80 seconds more) only with `--slow` and the macOS installer's suite only on macOS. GitHub runs `sh tools/check_scripts.sh --slow` on every push and pull request, on Linux and macOS (`.github/workflows/checks.yml`). Extend the suites to the rest of what needs no connector: fleet-file parsing, the plan, missing-file messages, log cleaning. Give the end-to-end suite and the discovery suite's transport cases stand-ins for ssh and scp that also work on Windows; today only the end-to-end suite's unit cases run there.
