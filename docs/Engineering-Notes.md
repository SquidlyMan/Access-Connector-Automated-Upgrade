# Engineering Notes

What was learned about the Omnissa Access Connector installer and its Kerberos pieces while building this tool, and why the tool does what it does. Each note says how it was established. Observations come from connector 26.05 and 26.10 unless stated; other versions may differ. The notes on Excel near the end are known Excel behaviour rather than observations of the connector.

## The vendor installer

### An upgrade drops the Kerberos PFX certificate

**Observed** in the MSI verbose log of every upgrade of a connector with Kerberos Auth, and confirmed by reading the certificate served afterwards.

On a silent upgrade the installer's `AWResetCheckBoxProperty` step runs. Its condition is `(Installed OR IS_MAJOR_UPGRADE="Yes") AND (REMOVE<>"ALL" AND UILevel<>5)`. It deletes the `WS1_ADD_SSL_CERT` property (the log line is "Deleting WS1_ADD_SSL_CERT property"), so the PFX passed on the command line is ignored and the installer generates a self-signed certificate whose issuer is "Internal Root CA <timestamp>". On a fresh install the PFX is used.

Omnissa's documentation says to upload certificates again during or after an upgrade; the only documented method after installation is the installer's Add/Remove Services wizard.

**What the tool does:** after every upgrade of a Kerberos Auth connector with a `Pfx`, it reads the certificate actually served and, if it is not the PFX certificate, installs it with the vendor's own maintenance script (next note). `-Mode RepairCertificate` does the same on demand.

### The certificate can be replaced without the wizard

**Established** by reading the vendor scripts and proven by runs on six connectors.

`<install folder>\Support\installKerberosAuthService.bat -updateConfiguration -sslCert <pfx> -sslCertPass <password>` is what the wizard's maintenance mode runs. It calls `install-common.bat`, which deletes the keystore, sets a new keystore password, imports the PFX with a Java command that reads the password from the environment variable `SSL_CERT_PASS`, and deletes `eks.keypair.v1.json`.

Things to know:

- **The exit code is not a verdict.** The script's last step is `KerberosAuthService.exe install`, which fails because the service already exists, so the script ends with exit code -1 after a successful import. The real failure text is `Failed to install the Kerberos Auth Service`. The tool judges by that text, by a timeout, and by reading the served certificate afterwards.
- **`%`, `^` and `"` in the password or path are altered** by the batch files. The tool refuses such values.
- **`eks.keypair.v1.json` changing is normal.** The Kerberos Auth service registers its key pair with the tenant and registers again by itself when the file does not match.
- The script touches only the keystore, its encrypted password in `application.properties`, the trust store and the key-pair file. The keytab, `master.key`, `proxy.json`, the service definition and the service account are untouched. The tool checks this each time and puts the configuration back if anything else changed.

### The installer records passwords in its own log

**Observed.** The verbose MSI log (`AccessConnector_MSI_*.log`) has lines of the form `Adding AW... property. Its value is '...'` that carry the configuration, PFX and service account passwords base64-encoded, repeated about twenty times. Passwords also sit on the installer's command line while it runs (a documented limitation of the silent install).

**What the tool does:** immediately after every install the helper replaces those values with asterisks in the logs on the connector, keeping each file's encoding and timestamp. The main script cleans the copies it brings back as well, and discards a copy it cannot check. Logs that earlier manual installs left in the helper's own `Logs` folder are cleaned when the helper next runs; an installer log kept anywhere else is not, so find and delete it.

The values are found two ways: any value in those lines that decodes to printable text of 4 characters or more, and every password typed for the run, by its base64 forms (UTF-8 and UTF-16) and as typed. Only the second finds a password of 1 to 3 characters: its encoded form is 4 characters, too short to tell from other text (since 1.5.3; before, such a password stayed in the log). That second way uses such a short password only in the vendor installer's own logs (`AccessConnector_MSI_*`, `AccessConnector_Uninstall_*`): the helper cleans every `*.log` in its `Logs` folder, its own append-only audit and error logs among them, and there a password such as `1` would match ordinary values (`version=1.5.2`, `durationSec=1.5`). A password of only white space is looked for by its encoded forms only. In the tool's own output a password shorter than 4 characters, or of only white space, is not masked at all: masking it would hide ordinary text. The helper's result line (`RESULT_JSON:`) is masked inside its string values only, and not in a `Status` (always one of the helper's own words), so a password that is also part of a key, a number, `true` or a status such as `DryRunPassed` leaves it readable; a value that would hold a password only in escaped form (Windows PowerShell writes `&` as `\u0026`) is replaced whole.

When reading an uncleaned MSI log, never print those lines.

### Windows can keep the installer's command line after the run

**Reasoned from what the Windows policies do; not observed with this installer.** No run has looked for these records on a connector.

The silent install takes the passwords only on the command line (previous note). Where the policy *Include command line in process creation events* is on (`ProcessCreationIncludeCmdLine_Enabled` = 1 under `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit`, Microsoft's documented value for it), Windows writes the command line of every new process to the Security event log as event 4688, so the installer's command line, passwords included, would be kept there after the run. Where PowerShell module logging covers the modules the helper uses, the parameters it gives them (`ConvertTo-SecureString -AsPlainText`, `Register-ScheduledTask -Password`) would be kept in the PowerShell event log. Sysmon and endpoint security software can record the same command line. Hardening baselines (the CIS Benchmarks and DISA STIGs for Windows Server, for example) turn the first policy on, often through a domain Group Policy that puts it back at every refresh.

**What the tool does:** the helper refuses an install or upgrade where either policy is on, before any password is read (module logging since 1.2.2, the process command lines since 1.5.3), unless the run is given `-AllowPasswordsInEventLog`, which goes on with a warning per policy and records that it was used ([Security](Security.md#when-the-policy-cannot-be-lifted--allowpasswordsineventlog)). Where the work runs in the run-as task, the helper that starts the task is the one given the run-as password, and its check is the one that counts for it: the task runs under another account (module logging set for the signed-in user alone does not reach it), and a keytab repair checks no policy in its task. So that helper adds the logs it found to the task's result as it relays it. It reads the policy value only, not whether process creation auditing itself is on, and it cannot see Sysmon or endpoint software.

### A silent feature removal does not work

**Proven the hard way** on one test connector.

`msiexec /i {product code} REMOVE=KerberosAuthService /qn` returns 1603. Run this way, the installer's `AWImportSetupConfiguration` step fails ("Could not resolve source") and blanks settings saved at install time: `JAVA_HOME` and `SYSLOG_CONFIGURATIONS` in `Support\scripts\install.properties`, and `IS_NET_API_LOGON_USERNAME` and `WS1_SYSLOG_HOSTNAME` under `HKLM\SOFTWARE\Omnissa\Access Connector`. A later step then fails on the empty user name and the rollback is incomplete: the Kerberos Windows service was unregistered while Windows Installer still listed the feature as installed.

The values were restored from a copy taken beforehand, and the connector was then put right with a forced reinstall.

**What the tool does:** it never modifies features in place. To change the services on an installed connector, change `Services` and use `-ForceReinstall`, which runs `msiexec /x {product code} /qn` and then a fresh install. This path is proven.

### A same-version run is a no-op

**From the wrapper's design notes and observed.** The installer has no supported silent reconfigure. Running the same version again does nothing, and forcing `REINSTALL` deletes and recreates the services and leaves them stopped. So the wrapper skips a connector already on the installer's version unless `-ForceReinstall` is given, in which case it uninstalls and installs fresh.

### Custom actions run as SYSTEM from another folder

**From the wrapper's design notes.** MSI custom actions run as SYSTEM from `C:\Windows\Installer`, so a relative path to the configuration file or trust store silently fails. The wrapper turns every path into an absolute one first.

### A double quote cannot be passed in a property value

**From the wrapper's design; not tried on a server.** The wrapper gives the installer its properties inside one `/v"..."` argument and puts a value with a space in `\"...\"`. It does not escape a double quote inside a value, so one would end that argument early, and the properties after it (the service account, `REBOOT=ReallySuppress`, the MSI log) would be lost or mangled, after the services are stopped. So the tool refuses a password with a double quote before anything is changed: the orchestrator when it is typed there, the helper when it is typed at its own prompt on the connector (also before a `-Schedule` job is booked), and the wrapper's pre-flight on the connector. Escaping it instead (`\"` for the setup program, doubled for msiexec) would need proof on a server.

### The installer may ask for a reboot

The helper passes `REBOOT=ReallySuppress` so a silent install never restarts the server by itself. Exit codes 3010 and 1641 are reported as "restart required". Since 1.7.0, an uninstall of `-ForceUninstallAndReinstall` that ends 3010 or 1641 stops the run before the install (How It Works, the restart rule; built, not proven).

## Older connectors

Learned on 2026-12-12 and 2026-12-13, while 1.7.0 was designed and built, with the owner's word on the upgrade paths of 2026-12-14, what the first lab runs of 1.7.0 read that day, and what its lab runs of 2026-12-15 showed. Each note says how it is known. On 2026-12-14 1.7.0 ran on connectors only to read and in dry runs; on 2026-12-15 it also took one connector step by step from 22.09.1.25 to 26.10 in three real runs (Validation Record).

### Two generations of one connector, and another product

**Read from the installer packages** of 22.09.1.0, 23.09.0.0, 24.07.0.0, 24.12.0.0, 24.12.1.0, 26.05 and 26.10 (their MSI tables, service definition files and Java archive listings), without running them. **Seen on a lab server** for 24.07 (2026-12-10; Validation Record) and 26.10, and for 21.08.0.1 and 22.09.1.25 (2026-12-14, read by 1.7.0's Verify and Discover on cloned lab connectors: the product name `Workspace ONE Access Connector` and the earlier generation's services; Validation Record).

| | Earlier generation | Current generation |
|---|---|---|
| Releases, from the packages | 22.09.1.0, 23.09.0.0, 24.07.0.0 | 24.12.0.0, 24.12.1.0, 26.05, 26.10 |
| Product name registered | `Workspace ONE Access Connector` | `Access Connector` |
| Services | `DirectorySyncService`, `UserAuthService`, `KerberosAuthService`, `VirtualAppService` | `AccessDirectorySyncService`, `AccessUserAuthService`, `AccessKerberosAuthService`, `AccessVirtualAppService` |
| Product folder under the install folder | `Workspace ONE Access` | `Access Connector` |
| Registry key | `HKLM\SOFTWARE\VMware\Workspace ONE Access` | `HKLM\SOFTWARE\Omnissa\Access Connector` |

- The sub-folders of the four services (`Directory Sync Service` and the rest) and the keytab's place under the product folder are the same in both.
- One upgrade code covers both generations, and every release has a product code of its own, so every upgrade is a major upgrade: Windows Installer removes the old product first, then installs the new one. An upgrade that fails can therefore leave no connector installed.
- A release can register a longer version than its name: 22.09.1.0 registers 22.09.1.25, 23.09.0.0 registers 23.09.0.0.111. So the path data is matched by the first three numbers.
- 19.03.0.1 registers `VMware Identity Manager Connector`, with another upgrade code: another product, which no connector installer upgrades.
- No package of 21.08, 22.05 or 22.09.0.0 was read. The 24.07.0.0 package names 21.08.0.0 as the lowest version of this upgrade code it upgrades, the only package evidence that 21.08 belongs to the family. Which names those releases register is not proven from a package; `upgrade-paths.psd1` lists them under `Unproven`. On 2026-12-14 a 21.08.0.1 installation, on two lab connectors, was read registering `Workspace ONE Access Connector` (above); no 21.08 package was read, and 22.05 and 22.09.0.0 have not been seen. Since 2026-12-14 the file also lists 21.08, 22.05 and 22.09 as upgraded in place by 23.09.0.0, on the owner's word (next section); they stay under `Unproven`, which says that no installer of them was read.
- On 2026-12-14 1.7.0's read before `YES` returned no `FIPS_ENABLED` value from the two 21.08.0.1 installations (ROUTE `FIPS: not read`) and `off` from the 22.09.1.25 one (Validation Record). The read-only check of the same day, made before those runs, found no `FIPS_ENABLED` line in `Support\scripts\install.properties` of either 21.08.0.1 installation (`FIPS_ENABLED=false` on 22.09.1.25), the file that read uses. The lab's fleet entries state `EnableFips = $false`, so `-ForceUninstallAndReinstall` was not refused there; an entry that does not state it is refused where the setting is not read (`fips`): built and tested offline, not run on a connector.

Up to 1.6.0 the helper, Verify and Discover knew only `Access Connector` and its four services. Seen on 2026-12-10: an install of 24.07 that worked was reported `Unhealthy` (`only 0 of 3 services running`), and the upgrade from it said `Before: version ,`. The wrapper found such a connector, with a loose name pattern that would also have taken a `VMware Identity Manager Connector` for one.

**Seen** on 2026-12-15, in 1.7.0's real step from 24.07.0.0 to 24.12.1.0 on a lab connector (Validation Record): the installer removed the earlier generation's product, services and folder and installed the current generation's, as the packages show.

**What the tool does** (1.7.0; both generations' services stopped, started and checked in the real runs of 2026-12-15, the refusals built, not proven): the wrapper, the helper and the read of Discover carry the same table of the two generations and match products by their exact names; the generation found decides the services, the folder, the keytab and the service files. A legacy product, a connector-like product of another name, or connector services left without a product are refused, with nothing touched, where no connector product is found (How It Works, the version gate).

### The installers do not enforce the supported upgrade paths

**Read from the installer packages** (their Upgrade tables). Six of the seven accept any lower version of the family; only 24.07.0.0 states a floor, 21.08.0.0. From 23.09.0.0 on, the installer's script carries a message about a floor of 21.08.0.0 (its strings only; the test itself was not decompiled). The vendor's documentation, as an upgrade guide of December 2026 reports it, lists for each release the versions it upgrades from, and says to upgrade first to a supported starting version from any other. Nothing in a package shows whether the installer refuses a jump outside those lists, such as 22.09.1.0 to 26.10, or whether such a jump works: not proven either way. Up to 1.6.0 the tool ran it as an ordinary upgrade.

**The owner's word, 2026-12-14** (his answer, recorded as given): asked whether 21.08 (21.08.0.0 and 21.08.0.1) upgrades in place to 22.09.1.0, he answered yes, naming no source; at his request the path data takes 21.08 to 23.09 instead, and has no entry for 22.09.1.0. The shortest documented path to 26.10, in his words, is 21.08 to 23.09; then 23.09 to 24.12.1.0, quoting the Omnissa page https://docs.omnissa.com/workspaceoneaccess_connector_upgrade-V24.12/UpgradingtoWorkspaceONEAccessConnector/ (to 24.12.1.0 from 24.12.0.0, 24.07.0.0 or 23.09.0.0); then 24.12.1.0 to 26.05 or 26.10, quoting the Omnissa page https://docs.omnissa.com/access-connector-release-notes-V26.05/access-connector-release-notes/ (to 26.10 from 26.05, 24.12.1.0 and 24.12.0.0). He named no vendor page for the step from 21.08 to 23.09. He added that 26.05 is for on-premises Access appliances running 24.12.x only. The two quotes agree with the `From` lists the guide gave for 24.12.1.0 and 26.10. Of the packages, 23.09.0.0 accepts any lower version of the family (above), so nothing read contradicts the step from 21.08; but no 21.08 package was read and no run has made the step. Asked the same day whether 23.09 also upgrades from 22.05 and 22.09 (22.09.0.0 and 22.09.1.x), he answered yes, again naming no vendor page; the entry lists 21.08, 22.05 and 22.09. Then from 22.05 and 22.09.x two chains of three runs reach 26.10, through 23.09.0.0 and through 24.07; the tool takes the one through 24.07 (How It Works). He also stated that 24.12.1.0 upgrades to 26.05 or 26.10, which the `Source` of the 26.05 entry now names beside the guide.

**What the tool does** (1.7.0; built, not proven): the lists are data, in `FleetDeploy/upgrade-paths.psd1`, taken from that guide and, since 2026-12-14, from the owner's word above (an entry for 23.09.0.0 from 21.08, 22.05 and 22.09; the two pages he quoted named in the `Source` of 24.12.1.0 and 26.10, and his statement in that of 26.05), with the source and date of each entry; the tool's code holds no connector version. That file is the only guard: the wrapper refuses an older connector with no listed direct upgrade to the installer, and the run names the two ways on, step by step or uninstall and install fresh (How It Works).

### Java is a folder inside the connector, and JAVA_HOME outlives it

**Read from the installer packages** of 22.09.1.0 to 26.10: Java (BellSoft OpenJDK) is an archive unpacked into `<product folder>\OpenJDK`. It registers no program, and the package's uninstall removes the whole product folder. Every package sets `JAVA_HOME` for the machine and for the user who runs the installer, and adds `<product folder>\OpenJDK/bin` to the machine `Path`; none removes any of the three on uninstall. Every service starts Java as `%JAVA_HOME%\bin\java.exe`.

**Seen** read-only on two 26.10 lab servers: one program entry, no separate Java entry, the machine `JAVA_HOME` set to the connector's OpenJDK folder. **Seen** read-only on two lab servers from which the connector had been removed (2026-12-13; how it was removed was not recorded): the machine `JAVA_HOME` and `Path` entries still named the removed folders, and accounts that had run installs, a service account among them, kept a `JAVA_HOME` of their own that named them too. The upgrade guide reports, as a known issue, that a service account's own `JAVA_HOME` naming an old folder stops Access Virtual App Service and that a fresh install does not fix it; not seen with this tool. The owner reports that much earlier versions could have Java as a separate OpenJDK or JRE install; no package shows it, apart from 19.03.0.1, whose Oracle JRE is an installer of its own.

**Seen** on 2026-12-14 by 1.7.0, in dry runs of `-ForceUninstallAndReinstall` on cloned lab connectors of the earlier generation (Validation Record): on two 21.08.0.1 installations the read and the install wrapper found no Java program entry in the connector's folder, as the packages from 22.09.1.0 on show for their own versions (no 21.08 package was read); on those two and on a 22.09.1.25 installation the wrapper warned that the machine `JAVA_HOME` lies inside the connector's folder.

**Seen** on 2026-12-15, in 1.7.0's real steps on that 22.09.1.25 connector, whose services run as LocalService (Validation Record): the installer of 24.07.0.0 gave the account that ran it (the SSH sign-in account) a `JAVA_HOME` of its own, naming the connector's OpenJDK folder, where it had none; at the step to 24.12.1.0, which moved the connector to the other folder, the installer set the machine value and that account's own value to the new folder, while another administrator's own value, from before, still named the old folder, which no longer existed. The wrapper's warning before that step said the machine value would point into the old folder and that the installer sets it again; the services started.

**What the tool does** (1.7.0; the warning before a step across the generations seen in a real run on 2026-12-15, the rest built, not proven): it never changes `JAVA_HOME`. Before an uninstall or an upgrade, and after an install where a service does not start, it reads the machine's value and the own value of each account a connector service runs as (where its profile is loaded), and warns, with the commands to check and fix it, where one would stop a service. `-RemoveJava` uninstalls only a Java program entry installed inside the connector's own folder, by its product code; from 22.09.1.0 on, by the packages, it is expected to find none.

### The machine Path keeps entries that point nowhere

**Read from the installer packages** (above): each one adds `<product folder>\OpenJDK/bin` to the machine `Path`, and none removes it on uninstall.

**Seen** on 2026-12-15 on the lab connector that 1.7.0 stepped in place from 22.09.1.25 through 24.07.0.0 and 24.12.1.0 to 26.10.0.0 (Validation Record). The step from 24.07.0.0 to 24.12.1.0 moved the connector from `C:\Program Files\Workspace ONE Access` to `C:\Program Files\Access Connector`: the installer removed the old folder, added `C:\Program Files\Access Connector\OpenJDK/bin` to the machine `Path`, and left `C:\Program Files\Workspace ONE Access\OpenJDK/bin` there, whose folder no longer exists. The upgrade to 26.10.0.0 did not remove it either. The value, `REG_EXPAND_SZ` and read raw, also held a bare `/bin` entry. Where that came from, and when, is not known: the read-only check before the first run recorded only the entries that name Java, and nothing here shows that a connector installer added it. Read raw after the upgrade to 26.10.0.0, the value was (shown here broken after some of its semicolons; one line on the server):

```
%SystemRoot%\system32;%SystemRoot%;%SystemRoot%\System32\Wbem;
%SYSTEMROOT%\System32\WindowsPowerShell\v1.0\;%SYSTEMROOT%\System32\OpenSSH\;
/bin;C:\Program Files\PowerShell\7\;
C:\Program Files\Workspace ONE Access\OpenJDK/bin;
C:\Program Files\Access Connector\OpenJDK/bin
```

By the packages the connector's services start Java by `JAVA_HOME`, not by the `Path` (above), so these entries are not what the services use. On 2026-12-15 the owner asked for the tool to remove them.

**What the tool does** (1.7.0, the owner's request of 2026-12-15; built, not proven): after an install that ended well (exit 0, 3010 or 1641), on every route, the install wrapper removes the machine `Path` entries whose folder does not exist and that name a connector product folder (`Access Connector`, `Workspace ONE Access`) as a whole segment, written without a variable (an entry such as `%JAVA_HOME%\bin` stays: the wrapper's own copy of a variable such as `JAVA_HOME` can be older than the machine's, which the installer has just set, so it cannot tell where such an entry points), and a bare `/bin` or `\bin` when the system drive has no `\bin` folder; nothing else in the value changes, and nothing at all in a dry run (which names what a real run removes). Before it writes, it saves the value as it was, as `MachinePath_<stamp>.txt` in the run's log folder. It reads the value raw (`DoNotExpandEnvironmentNames`), writes it back with `RegistryKey.SetValue` and the kind `GetValueKind` read, and reads it back. That keeps `REG_EXPAND_SZ`: the machine `Path` names `%SystemRoot%` and the like, so a value read expanded (as `Get-ItemProperty` gives it) and written back would put fixed paths in their place, and `[Environment]::SetEnvironmentVariable` with the `Machine` target writes a plain string (`REG_SZ`; from .NET's source, not tried here), after which Windows no longer expands those entries. Programs already running keep the value they started with; no change is broadcast, as the entries removed pointed nowhere. `JAVA_HOME` stays as it is (above). Before 2026-12-15 the tool changed no environment value, and route B only reported such an entry.

### The hotfix changes four service files, for the current generation only

**Read** in full (the script and README in the hotfix folder that `JavaPatchDir` names; the folder and the zip named for its ticket hold the same files, by SHA-256): in each of the four service definition files it inserts the line `<argument>-XX:-UseBASE64Intrinsics</argument>` after `<argument>-XX:+UseParallelGC</argument>`, keeps a one-time backup beside the file, then stops and starts that service. It hard-wires the current generation's four service names, checks no version or product, and changes no certificate, trust store, registry value or `JAVA_HOME`. The service files inside 26.05 and 26.10 do not carry the argument, so every install of those versions needs the hotfix again. Given an earlier-generation folder it would change the files and then fail to restart services whose names it does not know (from its order and names; not run).

**What the tool does** (1.7.0; built, not proven): the versions the hotfix is for are data (`Patch.AppliesTo`); it is applied only to a connector of the current generation that ends the run on one of them, and never on the earlier generation (How It Works, the hotfix rule).

### What the first lab runs of 1.7.0 showed on the screen (display only)

**Seen** on 2026-12-14, in the dry runs of 1.7.0 on lab connectors of the earlier generation, and on 2026-12-15 in its dry runs and real runs (Validation Record). None changes what a run does. The first two are changed in the 1.7.0 build of 2026-12-15 (built, not proven); the rest are not fixed:

- A dry run printed the words of a real run. `Upgrade started on <host>`; in `ROUTE (DRY RUN)` `THIS RUN REACHES <step>`, `A. Step by step (this run)` and `On-premises Access: this run installs`; and after SUMMARY, for a step that ended `DryRunPassed`, `<host>: THIS RUN REACHES <step>, NOT <target>. Run the same command again for <next>.`, although the dry run installed nothing and the next run is the real run to the same step. Changed: a dry run now says what a real run of the same command does (`Dry run started on <host> (nothing is changed)...`, `A REAL RUN REACHES ...`, `<host>: A REAL RUN OF THIS COMMAND REACHES <step>, NOT <target>. Run it without -DryRun, then again for <next>.`; Command Reference).
- Found in the code on 2026-12-15, not noted from the screen: the install wrapper's dry run of a connector a real run would refuse says `DRY RUN complete - pre-flight passed, but A real run would STOP here: ...`, a capital letter in mid-sentence. Changed to `a real run`.
- On the ROUTE `files` lines, a long installer file name makes the line wrap, and the version, the file name and `(StepInstallers)` can each land on a line of their own.
- The install wrapper's header shows in `Run by` the `USERDOMAIN` of the session it runs in (`$env:USERDOMAIN\$env:USERNAME`).
- The result note of a dry run of `-ForceUninstallAndReinstall` joins its two parts with `; ` after the first part's own full stop, so the screen shows `.;` (`... fresh (-ForceUninstallAndReinstall).; JAVA_HOME of the machine is ...`). On 2026-12-15 the same `.;` came in a real run, where the `RUN AGAIN` message of a step is joined to the hotfix line.
- In SUMMARY the line of a connector that took a step (`22.09.1.25 -> 24.07.0.0  next 24.12.1.0`) wrapped, with `next` on a line of its own (2026-12-15).
- After the masked answer to the es-config password prompt, the next heading was printed on the same line, twice (in a dry run with `-Parallel`, and in a dry run of `-ForceUninstallAndReinstall` without it).

## Kerberos keytab

### A remote sign-in leaves an empty keytab

**Observed** on four connectors upgraded over SSH with a local administrator key before the scheduled-task route existed.

The installer removes the keytab and runs the vendor `Support\scripts\setupKerberos.ps1` to make a new one. That script's first step blanks `krb5.keytab` (leaving a 6-byte file), then it uses the Active Directory module and `ktpass` to create or reset a user account named after the computer and write the keytab, retrying thirty times at five-second intervals. From a network sign-in it cannot contact a domain controller ("Unable to contact the server", "Kerberos setup failed with code 1"), and the 6-byte file stays.

A check of "the file exists and is not empty" passes on that 6-byte file. A usable keytab is a few hundred bytes (334 to 346 bytes in testing).

**What the tool does:** treats a keytab under 32 bytes as missing; refuses to upgrade a Kerberos Auth connector from a sign-in that cannot query Active Directory; runs the work as a scheduled task under a domain admin account; keeps a copy of a usable keytab before an install or upgrade; offers `-Mode RepairKeytab`, which since 1.6.0 checks the keytab first, as the SSH account, and starts its task under the domain admin account only where the keytab is under 32 bytes or missing (a repair resets the connector's Active Directory account password, so a keytab that holds keys is never repaired).

### What the vendor Kerberos set-up does in Active Directory

**Observed** in Active Directory after runs.

- It creates a **user** account named after the connector (in `CN=Users`) if none exists, and resets its password.
- It registers `HTTP/<name>` and `HTTP/<fully qualified name>` service principal names on that user.
- It appends to `conf\krb5-setup.log`, one block per run ending with `RESULT: exit code <n>`. A check must look only at what the current run added (both the helper and, since 1.4.0, the wrapper note the log's length before and read from there); an old `Password set failed` stays in the file for good.
- It must run under Windows PowerShell 5.1; it fails under PowerShell 7.

Consequence: if Kerberos Auth is later removed from a connector, that user account and its service principal names remain. Disable the account.

### WinRM to a Kerberos Auth connector: 0x80090322 (wrong principal)

**Observed** on 2026-12-09, from a Windows admin machine (PowerShell 7.6), a WinRM dry run of a group of two Kerberos Auth connectors: neither session opened. Both gave `The following error with error code 0x80090322 occurred while using Negotiate authentication: An unknown security error occurred`, followed by Windows' usual advice about TrustedHosts. The same machine had just run a WinRM dry run on three connectors without Kerberos Auth with no trouble. Of the two failures only the message text was kept, not the error's type, transport error code or error id. Since 1.5.6 a run with `-ErrorLog` keeps those too, and WinRM's own transport message, for every WinRM session that could not be opened (the `[winrm]` line; Command Reference, `-ErrorLog`); a real run first wrote it on 2026-12-12 (below).

**Observed** on 2026-12-12, on the same connectors, from the same Windows admin machine:

- `setspn -Q HTTP/<fully qualified name>` named, for each of the two, only an Active Directory **user** account with the connector's name in `CN=Users`, made by the Kerberos Auth set-up, holding `HTTP/<name>` and `HTTP/<fully qualified name>`. The **computer** accounts of all five connectors checked (the two, and three without Kerberos Auth) already held `WSMAN/<name>` and `WSMAN/<fully qualified name>` (`setspn -C -L <name>`); nothing was added. The admin machine's TrustedHosts list was empty.
- The error under Negotiate was a `PSRemotingTransportException` with `ErrorCode` -2144108387 (`0x8033809D`, a WinRM code, not `0x80090322`), `HResult` -2146233087 (`0x80131501`), error id `-2144108387,PSSessionOpenFailed`, no inner exception, and `TransportMessage` `An unknown security error occurred.` followed by white space and a NUL character (U+0000). `0x80090322` was in the message text only, and that text is how the tool recognises it: no code the exception carried was `0x80090322`.
- The admin machine's System log had a Kerberos event 4, `KRB_AP_ERR_MODIFIED`, from the server `<name>$` (the connector's computer account), for the target name `HTTP/<fully qualified name>`.
- With `-Authentication Kerberos` the session failed with `0x80090322` as well, in Kerberos' words: `errorcode 0x80090322 occurred while using Kerberos authentication`, then `Possible causes are:` and a list whose first line names a user name or password that is not valid.

`0x80090322` is `SEC_E_WRONG_PRINCIPAL`: the Kerberos ticket was made for an account other than the one the service that received it runs as. WinRM asks for a ticket to `HTTP/<fully qualified name>`. On these connectors the vendor Kerberos set-up had registered that name on its own user account (the section above). The domain controller therefore made the ticket for that user, and the connector's WinRM service, which runs as the computer, could not decrypt it (event 4). The domain controller issued the ticket, so it had accepted the account. No account or password was refused; the connector did not get as far as judging the account. So the tool does not take it for a refused sign-in: a dry run goes on to the next connector, and a real run stops at that connector as at any connector that does not finish healthy (How It Works, the health gate).

**Microsoft's option 3, tried on 2026-12-12.** Microsoft's article KB 4549715 ("Error 0x80090322 when connecting PowerShell to remote server via WinRM") gives three options. Option 3 is the registry value `spn_prefix` = `WSMAN` (`REG_SZ`) under `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WSMAN\Client` on the machine that opens the session, so that WinRM asks for `WSMAN/<name>`, and then, where the computer account does not hold them yet, `WSMAN/<name>` and `WSMAN/<fully qualified name>` added to the computer account (`setspn -S`). Here the computer accounts of all five connectors checked already held both, so only the value was set. With the value set and a new PowerShell 7 window: `New-PSSession -Authentication Kerberos` opened on both Kerberos Auth connectors; tool 1.5.5's WinRM dry run passed on the Kerberos Auth group (the run-as task under a domain admin account ran the pre-flight; nothing was installed, as both were already on the installer's version) and on the group of three without Kerberos Auth, exit code 0 each. The connectors' Security logs showed every sign-in from the admin machine in those minutes (event 4624, logon type 3) made with the Kerberos authentication package, none with NTLM, and no event 4625. With the value removed and a new window, the session failed with `0x80090322` again, under Negotiate and under `-Authentication Kerberos`. So the value made the difference. It is machine-wide: every user and program that uses WinRM from that machine asks for `WSMAN/<name>`, and a server whose computer account does not hold the `WSMAN` names then cannot use Kerberos from it. Microsoft's article does not say whether a new window, a restart or nothing is needed after the value is set; a new window was enough here. A real upgrade over this route has not been run. Troubleshooting, "0x80090322 on a Kerberos Auth connector", has the steps and the undo.

**1.5.6 on the same group, 2026-12-12** (the two `FleetDeploy` scripts from a side copy, before that day's last changes; the value not set): a WinRM dry run with `-ErrorLog` printed the note for the group before the plan and before any prompt, gave each connector the named cause, stopped nothing, ended with both `Error` and exit code 1, and wrote one `[winrm]` line per connector with the values above. In those lines the transport value ended with a space and the NUL, inside its quotes: the line's values now have every control character made a space (built, not yet proven).

Consequences: SSH works for connectors with Kerberos Auth, because it does not use that name (SSH signs in with a key, and the work runs as a scheduled task under the domain admin account on the connector). WinRM has passed dry runs with Microsoft's `spn_prefix` value set on the admin machine; a real upgrade over WinRM to such a connector is not yet proven. Since 1.5.6 a WinRM run names the likely cause for a connector of a group with `KerberosAuthService`, with the check that shows it (`setspn -Q HTTP/<host>` on a domain machine names the account that holds the name) and the two ways on, and since 2026-12-11 it says before anything is asked, in a note for each such group, that this may happen. Never: Microsoft's option 1, removing `HTTP/<name>` from the set-up's account (Kerberos Auth needs it where users reach a connector by its own name, as every user sign-in did in the lab; whether a load balancer's name changes that is the last open point below). Not tried: Microsoft's option 2, `IncludePortInSPN` in the session options, which asks for `HTTP/<name>:<port>` and needs that name registered on the computer account (the tool has no setting for it); `-Authentication CredSSP`, a different sign-in, which has never been tried with this tool (it delegates the credentials to the connector; in Microsoft's words, "CredSSP caches credentials on the remote server" and "You should enable CredSSP only in the most trusted environments."); connecting by IP address with a TrustedHosts entry (NTLM, without the server identity check); and whether the vendor set-up needs the host names at all when users reach Kerberos Auth through a load balancer's name.

### Console health does not prove the keytab

**Observed.** The Access console showed Kerberos Auth as active and green on connectors whose keytab was 6 bytes. `/eks/health` and the console tell you the service is up, not that Kerberos sign-in will work.

### When the installer runs under a domain admin, it writes the keytab itself

**Observed** on connectors upgraded by a domain admin at the console, and through the scheduled-task route: the keytab was a usable size straight after the install.

## Certificates and health

### Reading the served certificate under Windows PowerShell 5.1

The usual trick of capturing the certificate in a `ServerCertificateValidationCallback` does not work on .NET Framework: the certificate object is reset once the callback returns, so its thumbprint reads as empty and a comparison silently never fires. The wrapper's served-certificate check had this weakness until 1.4.0. Both the helper and (since 1.4.0) the wrapper open a TCP connection, run a TLS 1.2 handshake with `SslStream`, and hash the raw certificate bytes.

With the check working, the wrapper sees the self-signed certificate after every upgrade of a Kerberos Auth connector (previous section). That is reported as a warning after an upgrade and an error after a fresh install, so the wrapper's exit code does not turn every upgrade into a failure.

### Health pages

Each service answers on localhost with the text `true` when healthy:

| Service | URL |
|---|---|
| Directory Sync | `https://localhost:8080/eds/health/` |
| User Auth | `https://localhost:8090/eas/health/` |
| Virtual App | `https://localhost:8008/eis/health/` |
| Kerberos Auth | `https://localhost:443/eks/health/` |

The Kerberos Auth port is read from the service's configuration rather than assumed.

### Kerberos redirects go to the connector's own name

**Observed** in a browser. During a Kerberos sign-in the browser is sent to `https://<connector name>/eks/v4/authenticate`. So the certificate must name each connector itself, not only a load-balancer name, and a load balancer in front of Kerberos Auth should pass TLS through rather than end it.

## Settings the installer saves

**Observed** on a 26.10 connector. `<install folder>\Support\scripts\install.properties` holds the settings given at install time, one `NAME=value` per line, including `INSTALL_DIR` (for example `C:\Program Files\Access Connector\`), the four `*_SVC_PORT` values, `PROXY_HOST`, `PROXY_PORT`, `PROXY_USER`, `NON_PROXY_HOSTS`, `SYSLOG_CONFIGURATIONS` and `FIPS_ENABLED` (`true` or `false`). **It also holds client secrets and the PFX password (`*_CLIENT_SECRET`, `SSL_CERT_PASS`)**: read it by line name, never print it whole. The uninstall registry entry's `InstallLocation` is the folder above, for example `C:\Program Files\`.

The helper reads `FIPS_ENABLED` to refuse a change of FIPS mode on an installed connector, and `PROXY_USER` to refuse a certificate repair.

### What a connector records, and what it does not

**Observed** on a real 26.10 connector, reading names and non-secret values only.

`ES_CONFIG_FILE` and `SSL_CERT` in `install.properties` are **empty** after an install. A connector does not record which es-config file or which PFX it was installed with. So `-Mode Discover` matches them by name instead: the PFX by the certificate the Kerberos Auth service serves (a `.pfx` in `ChildCerts` named after the certificate's subject or one of its DNS names), and the configuration file by the tenant's host name in the file name (or, when no file has the full host name, by the tenant's first name part, with a note to check it). It never opens either file. Both matches have since worked on real staging folders (next section).

Other values seen:

| Where | Name | What it held |
|---|---|---|
| `install.properties` | `TENANT_URL` | The tenant address, for example `https://TENANT1.us1.example.com`, in the case it was typed |
| `install.properties` | `TRUST_CERTS` | A comma-separated list of full paths to the certificate files given at install time, under `C:\ProgramData\AccessConnectorUpdate\TrustedCerts\` (where this tool stages them) |
| `install.properties` | `SYSLOG_CONFIGURATIONS` | `host:port` |
| `install.properties` | `INSTALL_DIR` | `C:\Program Files\Access Connector\` |
| `HKLM\SOFTWARE\Omnissa\Access Connector` | `WS1_SYSLOG_HOSTNAME` | `host:port` |
| `HKLM\SOFTWARE\Omnissa\Access Connector` | `IS_NET_API_LOGON_USERNAME` | The service account name, in the case it was typed at install time (on one connector in lower case, unlike the others) |
| `HKLM\SOFTWARE\Omnissa\Access Connector` | `InstallDir` | `C:\Program Files\`, the folder above the connector's own |
| `HKLM\SOFTWARE\Omnissa\Access Connector` | `WS1_INSTALLED_SERVICES` | Present; Discover reads it with the others |

The Kerberos Auth and Virtual App services run as the service account (`DOMAIN\name`); Directory Sync and User Auth run as `NT AUTHORITY\LocalService`.

Discover reads the registry values by name only: it never lists the key's values and never reads one whose name contains `PASS`. It reads `install.properties` line by line and checks each line's name before it keeps anything, so the client secrets and `SSL_CERT_PASS` in the same file are never kept, compared or sent back.

The values are kept as they were given at install time, typing mistakes included: on one test connector the syslog host name had been mistyped when it was installed, and the registry and `install.properties` still held the mistyped name.

### Discovery on real connectors

**Observed** on 2026-11-23, with the final 1.5.0 build (orchestrator SHA-256 beginning `e6f62f331d1b`), when `-Mode Discover` was run read-only against ten 26.10.0.0 connectors in two forests (four tenants) over SSH from a macOS admin machine, from a scratch copy of the tool.

- **The read script runs under Windows PowerShell 5.1 from standard input.** The SSH command is `powershell -NoProfile -NonInteractive -Command -` and the script is written to its standard input, so nothing is copied to the connector. On these connectors, nine of which keep the stock SSH default shell (cmd.exe) and one of which uses PowerShell 7, it ran under Windows PowerShell 5.1 and returned its one line of JSON every time. The script is one `& { ... }` block with no blank line inside it, followed by blank lines, because input on standard input runs as if typed and a blank line ends a block.
- **Every row was complete.** Both drafts ended `0 need values filled in`.
- **The es-config file is found by the tenant's name.** Configuration files were matched by the tenant's full host name in the file name and, for one tenant, by its first name part, with the `check it` note.
- **The PFX is found by the served certificate.** On the Kerberos Auth connectors, the certificate the service served named a `.pfx` in the `ChildCerts` of the staging folder used, so `Pfx` was filled without opening any PFX. Each forest's staging folder holds only its own PFX, so from one forest's staging folder the other forest's PFX was taken from the connector's fleet entry and noted.
- **The service account and the syslog target** were read from the connectors.
- **The installer and the trust folder come from the fleet entry.** The staging folders used hold more than one installer, so `Installer` and `InstallerVersion` were taken from each connector's fleet entry and noted (`taken from fleet entry`). `TrustStore` was taken from the fleet entries too: an entry's own `TrustStore` wins over the generic `TrustedCerts` match, which has run in offline tests only. For a connector that is not in a fleet file, the installer columns are left for you to fill in.
- **Imported back,** with `-ImportFleet` into scratch copies of the two hand-written fleet files, every connector had the same settings as those files: installer, installer version, configuration file, PFX, trust folder, services, service account, syslog target, ports, proxy, install folder and FIPS mode. There were two exceptions. `ExpectVersionPrefix` was blank, because discovery leaves it blank by design; the import's dry run named it for every group (`the current fleet file sets ExpectVersionPrefix, which the spreadsheet leaves blank`). And one connector's syslog host name had been mistyped on that connector at its original installation (above): a real difference, noted `differs from fleet entry ...: Syslog`. That connector was drafted as `<entry>-2`, and the other connector of the entry, installed correctly, kept the entry's name, because the row closest to its fleet entry keeps the name.
- **A partial read starts its own fleet file.** With `-Tenant` naming one group of a fleet file that has two, the warning said `Only part of <file> was read (2 of its connectors left out)`, and Discover wrote a new fleet file beside it holding the original's top-level settings (`JavaPatchDir`, `StagingRoot`) and no groups. The import the run showed went into that file without `-Yes`, because a file with no groups has nothing to lose (its copy was still made), and wrote the group with those settings kept.

## Excel and CSV files

**Known Excel behaviour**, which the spreadsheet import (`-ImportFleet`) and `-Mode Discover` were built around. It has not been tried with every Excel version or regional setting.

- **`26.10` becomes `26.1`.** A version typed into a cell formatted as General or Number is stored as a number, and the trailing zero is lost. The same happens to a CSV file each time Excel opens it, quotes or not. So the template's `Fleet` sheet is formatted as Text, the import compares `ExpectVersionPrefix` with `InstallerVersion` and warns about a lone prefix like `26.1`, and Discover leaves `ExpectVersionPrefix` blank and writes `InstallerVersion` with four parts (`26.10.0.0`, which is not a number to Excel), also when it takes the version from a fleet entry that gives it as `26.10`.
- **Semicolons.** Excel separates the fields of a CSV file with the list separator of the regional settings. Where the comma is the decimal separator, that is `;`. The import takes the delimiter from the header line (tab, else the more frequent of `;` and `,`). The other way round, Excel with `;` as its list separator does not split a comma-separated file when it opens it: each row lands in one cell. Data > From Text/CSV, with the comma chosen as the delimiter, opens Discover's draft in columns.
- **The byte-order mark.** Excel reads a CSV file as UTF-8 only when it starts with a UTF-8 byte-order mark; without one it uses the computer's code page. Its "CSV UTF-8" format writes the mark; its plain "CSV" format writes the code page (Windows-1252 in Western settings). So Discover writes its CSV file with the mark, and the import reads a file without one as UTF-8 when it is valid UTF-8, else as Windows-1252.
- **The `="..."` trick.** A field written as `="26.10"` is a formula whose result is the text `26.10`, a known way of making Excel keep a value as typed when it opens a CSV file. The import reads a cell holding it as `26.10`. In an `.xlsx` file a formula cell carries its last result, which is what the import reads.
- **The first sheet.** An `.xlsx` file is a zip archive of XML parts. The first worksheet is the first one listed in `xl/workbook.xml`, which is not necessarily the part named `sheet1.xml`, so the import follows the workbook's own order. A sheet can be hidden (`state="hidden"` or `"veryHidden"` in that list) and still be first; the import passes over hidden sheets and names them. Text is usually held in a shared string table, sometimes as formatted runs; numbers are written with a dot whatever the regional settings.
- **Error values.** A formula that fails shows an error such as `#N/A` or `#REF!`. In an `.xlsx` file that is an error cell (`t="e"`); saved as CSV it becomes the error's text. The import treats both as a problem rather than as a value.
- **Line breaks in a cell.** Alt+Enter puts a line break inside a cell, which a CSV file carries inside a quoted field. The import accepts it in `Services` (one service per line) and refuses it elsewhere.
- **Merged cells.** In a merged range only the top-left cell holds the value. The import gives the value of a cell merged down one column to each row of the merge.

What has been read so far: workbooks made by LibreOffice and by the template builder, a workbook saved by Microsoft Excel for Mac (16.115.1), and CSV files written by the tool and by hand. In that Excel the template opened with no repair prompt, and its `Fleet` sheet kept the Text format: `26.10` typed into an empty `ExpectVersionPrefix` cell stayed `26.10`. The copy Excel saved as a new workbook imported with exactly the same plan as the template. A CSV file saved by Excel, and Excel for Windows, are not yet recorded (Validation Record).

## Running things on a connector remotely

- **Long scripts cannot be sent with `-EncodedCommand`.** The Windows command line limit (8191 characters under cmd.exe) is reached quickly. Short commands use `-EncodedCommand`; anything longer is copied as a file and run with `-File`, or piped to `powershell -Command -` on standard input. Since 1.5.3 the staging folder step (the helper's `Protect-StageFolder`, several thousand characters) goes on standard input over SSH for this reason, as one `& { ... }` block without its blank and comment lines; Discover's read script has run that way on the connectors, and this step has too, in a 1.5.3 Verify of eight connectors on 2026-12-04, through cmd.exe as the SSH default shell.
- **Scripts fed on standard input run statement by statement,** as if typed. End the input with blank lines so the last block is executed.
- **A PowerShell 5.1 child started from a PowerShell 7 window inherits PowerShell 7's module path** and then fails to load built-in modules. `Run-Upgrade.cmd` clears `PSModulePath` first.
- **`pwsh -File` passes `"A,B"` as one string.** The main script splits comma lists itself.
- **Connector-side scripts are ASCII-only.** Windows PowerShell 5.1 reads a file without a byte-order mark in the system code page, so a single non-ASCII character can break parsing.
- **Remote output arrives with CLIXML progress records mixed in.** Lines beginning `#< CLIXML` or `<Objs ` are dropped.
- **ssh's exit code tells a failed sign-in from a failed script.** ssh exits with 255 when it could not connect or sign in (its manual page says so), and otherwise with the exit code of the remote command. Its own reason comes on standard error, apart from the script's output; with `-o LogLevel=ERROR` it still prints `Permission denied (publickey).`, `Host key verification failed.`, `Could not resolve hostname ...`, `Connection refused` and the like. Until 1.5.1 the first SSH step threw that text away, so a key that was not offered and a server that was down gave the same message. Since 1.5.1 it is read, shown and turned into a hint.
- **Errors of a script sent with `-EncodedCommand` come back as CLIXML on standard error**: a `#< CLIXML` line, then an `<Objs ...>` line with one `<S S="Error">` element per line of the error message and its position lines. Seen here from PowerShell 7 (line ends written `_x000A_`, colour codes `_x001B_`). Windows PowerShell 5.1 is expected to write the same records with `_x000D__x000A_` line ends, but that has not yet been seen from a connector. Since 1.5.1 the tool decodes them for its messages and leaves out the position lines (`At line:1 char:...`, `+ ...`).
- **A cmdlet error does not stop such a script.** `New-Item` failing (access denied, say) is a non-terminating error: the script goes on and its last line still runs. The folder step used to end with `'ok'` regardless, so a folder that could not be made passed unnoticed until the copy into it failed. Since 1.5.1 it answers `ok` only when its folders are there.
- **SSH gives the same `Permission denied` for an account that does not exist and for a key it does not accept.** Seen on 2026-11-24: a dry run with `-SshUser` naming an account that does not exist on the connectors got `Permission denied (publickey,...)`, exactly as a refused key does. OpenSSH Server is expected to record an `Invalid user` line in the connector's `OpenSSH/Operational` event log for the first; that has not yet been checked on a connector. Since 1.5.2 the hint names both causes.
- **User-scope data protection fails in an SSH session signed in by key.** `ConvertFrom-SecureString` (DPAPI for the signed-in user) stops with `Access is denied` there, because that logon has no password to protect the user's keys with; machine scope (`ProtectedData` with `LocalMachine`) works. Seen on 2026-11-24 with `-Schedule` over `ssh -t` as the local administrator, and tested in the same kind of session with a dummy value. It works at the console and by Remote Desktop, where the account signed in with its password. Since 1.5.2 `-Schedule` uses machine scope, as the run-as task always did.
- **Negotiate answers an account that does not exist with `0x8009030e`.** A WinRM dry run from a Windows admin machine, with an account that does not exist typed at the prompt, got `The following error with error code 0x8009030e occurred while using Negotiate authentication: A specified logon session does not exist.` from every connector (2026-11-24), not one of the logon-failure codes. Its last sentence, `This can occur if the provided credentials are not valid on the target server, or if the server identity could not be verified`, is the general ending of Negotiate errors and follows server-identity faults too, so it does not tell a refused sign-in from a connector not properly reached. On 2026-12-12 the `[winrm]` line of a 1.5.6 run recorded the error object for the same case: `ErrorCode` 1312 (`0x00000520`), error id `1312,PSSessionOpenFailed`, `HResult` -2146233087 (`0x80131501`), and `TransportMessage` `A specified logon session does not exist. It may already have been terminated.` followed by white space and a character that is not white space (the line's trim kept a space before it), most likely a NUL as for `0x80090322`, but its character code was not read. 1312 is not among the codes the tool tests, so here too it is the text that makes it a refused sign-in. PowerShell's `ErrorDetails` add an `Other Possible Cause: ...` tail that the exception's own message does not have. What a wrong password for a real account gives from the same machine has not been tried (expected: 1326, `user name or password is incorrect`).

## Setting up OpenSSH Server and PowerShell 7 on Windows

Learned in the lab while SSH and PowerShell 7 were set up on the test servers with the earlier scripts that `Prerequisites` is rewritten from:

- **An SSH session whose default shell is pwsh cannot upgrade PowerShell 7.** The upgrade stops `pwsh.exe`, which ends the session and can stop the install half-way. The tool is not affected, because it starts Windows PowerShell by name. `Install-PowerShell7.ps1` refuses to install over SSH, and `Install-OpenSSHServer.ps1` leaves the default shell alone unless it is asked to change it.
- **`Add-WindowsCapability` for OpenSSH Server can take over an hour on Windows 10 and 11.** On servers it is quick. A restart while it runs stops the install.
- **An endpoint-protection firewall can drop TCP 22 without a trace.** Ping still answers and Windows Firewall lets the port in, but ssh times out. The fix is an inbound rule in that product for `C:\Windows\System32\OpenSSH\sshd.exe`.
- **Host keys made by hand can stop sshd.** `ssh-keygen -A` in a window that is not elevated fails without a message. In an elevated window it works, but the key files can then carry an explicit entry for the admin account that `icacls /inheritance:r` does not remove. sshd refuses such keys and stops; only `sshd -T` or `sshd.exe -ddd` says why (`no hostkeys available`), and the event logs stay empty. The fix: owner SYSTEM, that entry removed, then `/inheritance:r` with full control for SYSTEM and Administrators only, and a restart of sshd (Troubleshooting has the commands). `Install-OpenSSHServer.ps1` makes this repair itself.
- **A Group Policy startup script runs only while a computer starts.** After a deployment by Group Policy nothing happens until each computer restarts, and `gpresult /r /scope computer` on it shows whether the GPO applied. The earlier deployer also met a GPO whose computer version was 0: computers show it as Not Applied (Empty) and skip it without a warning. `Deploy-OpenSSH-GPO.ps1` links its GPO only after it has checked that version.
- **Loading a module under `-WhatIf` can print `What if: ... Set Alias` lines.** Seen on 2026-11-24: `Install-OpenSSHServer.ps1 -WhatIf` under Windows PowerShell 5.1 printed twelve such lines, for the CimCmdlets aliases, before its first step. Reproduced with pwsh on macOS with a stand-in module that sets an alias: the module's own code follows the global `WhatIfPreference`. `Import-Module` has no `-WhatIf` parameter, so 1.0.1 sets `WhatIfPreference` (and `ConfirmPreference`) off around the load, in its own and the global scope, and puts them back. Proven on 2026-12-01 under Windows PowerShell 5.1: 1.0.1 with `-WhatIf` on a server printed no `Set Alias` line.
- **Under Windows PowerShell 5.1, `@()` around a generic `List[object]` of `ConvertFrom-Json` objects throws `Argument types do not match`.** PowerShell 7 does not, so the offline suite, which runs under pwsh, did not catch it. Seen on 2026-11-24 in `Install-PowerShell7.ps1`'s release lookup and reproduced there with the script's own functions and the live API: passing `$list.ToArray()` instead gave the right release. `foreach` over the list itself, without `@()`, is safe in both. 1.0.1 passes `ToArray()`, and on 2026-12-01 its `-CheckOnly` found the right release under Windows PowerShell 5.1.

Learned on 2026-12-12, while `Install-OpenSSHServer.ps1` 1.0.5 and the launcher `Install-PowerShell7.cmd` 1.0.3 were built and reviewed. Each point says how it is known:

- **A firewall rule is read back from the enforced policy also where Windows Firewall is off.** Seen on 2026-12-02: on a server with Windows Firewall off for every profile, a run of 1.0.1 with `-AllowFrom` ended SUCCESS, which it does only when it reads the limited rule back from the policy Windows enforces (`Get-NetFirewallRule -PolicyStore ActiveStore`). A read-back of the rules alone therefore cannot tell that nothing enforces them: the profiles have to be read too (`Get-NetFirewallProfile -PolicyStore ActiveStore`), which 1.0.5 does on every path. Where the firewall is on, the limit works: on 2026-12-12, on a server with all three profiles on, port 22 answered the address in the rule and not a second one (Validation Record).
- **PowerShell gives `$null`, with no error, for a property whose getter throws.** Seen under pwsh 7.6.9 on the Mac, for `ExitCode` of a process that is still running and for a script property that throws. So the launcher's elevation line takes a missing exit code for one it could not read, and ends with 1 and a warning, never with 0. Not tried under Windows PowerShell 5.1.
- **`Start-Process` with `-PassThru` or `-Wait` never returns without a process.** When Windows starts the new process and hands back no handle to it, the cmdlet stops with `This command cannot be run completely because the system cannot find all the information required.` Read in PowerShell's source (`StartProcessCommand`, at v6.0.0 and at the current master); the source of Windows PowerShell 5.1 is not public, and this was not run under it. A launcher therefore cannot tell that case from a declined prompt except by the message, and 1.0.3 treats both alike.
- **pwsh on macOS and Linux keeps only the low 8 bits of an exit code**, so `exit 3010` is seen there as 194. The PowerShell 7 suite checks codes above 255 by turning the line's `exit` statements into calls that write the code to a file.
- **1223 is not among the msiexec error codes Microsoft lists.** Its page of msiexec error codes does not name 1223 (`ERROR_CANCELLED`, what Windows reports when an elevation prompt is declined), but says any Windows error code can be returned. The launcher uses 1223 inside itself to mean that `Start-Process` stopped with an error, so an elevated run that itself ended with 1223 would be taken for that.
- **Built into the launcher 1.0.3, and not yet proven on Windows:** that `Start-Process -Verb RunAs -Wait -PassThru` under Windows PowerShell 5.1 waits for the elevated window and gives its exit code (by PowerShell's source it puts the process in a job object, or falls back to waiting for it, and reads the exit code from the handle Windows returns); that `timeout.exe` with its input redirected ends at once with an error, as the review reported; that Constrained Language mode refuses a method call on a process object, which is why the line uses `-Wait` and not `WaitForExit()`; and that Explorer is the parent process of the `cmd.exe` it starts for a double-click, and for Run as administrator from its menu.
- **PowerShell 7.7 has no MSI for Windows.** Read on 2026-12-12 in Microsoft's releases on GitHub: 7.7.0 (published 2026-11-10) and 7.7.1 (2026-12-08) carry ZIP packages and an MSIX bundle for Windows and no MSI, while 7.6.11, published the same day as 7.7.1, has MSIs for x64, x86 and Arm64. `Install-PowerShell7.ps1` installs from an MSI only, so on Windows it takes the newest stable release that has one (How It Works).

## PowerShell pitfalls met while writing the tool

- Variable names are not case-sensitive: `$l` and `$L` are the same variable. Met again while 1.7.0 was built, in the reference code of its version functions (2026-12-13): with `param([string]$A, [string]$B)`, the line `$a = ConvertTo-VersionParts $A` assigns to the parameter `$A`, and its `[string]` type turns the array of numbers back into one text (`24 12 0 0`), whose `Count` is 1 and whose `[0]` is its first character. So only the first character of each version was compared: `Test-VersionCovers '24.12.0.0' '24.12.1.0'` said true. Reproduced in pwsh 7.6.9 (a `[string]` parameter assigned `1,2` holds the text `1 2`); the locals were renamed in all three scripts.
- **`@()` around a `List[object]` made with `New-Object` throws `Argument types do not match`**, empty or not, in pwsh 7.6.9 on macOS too (2026-12-13), not only under Windows PowerShell 5.1 (below, under Setting up OpenSSH Server and PowerShell 7). A `List[object]` made with `[System.Collections.Generic.List[object]]::new()`, or a `List[string]` made with `New-Object`, does not. It stopped every run of the 1.7.0 wrapper in the offline tests until the list was returned as `@($list.ToArray())`.
- **`[Environment]::OSVersion` depends on the program it runs in.** On .NET Framework it reports the Windows version that Windows gives that program, and Microsoft's documentation of the version functions says that a program not manifested for Windows 8.1 or later is told Windows 8 (6.2, build 9200). Over WinRM the wrapper and the read of Discover run inside `wsmprovhost.exe`, whose manifest was not checked. Raised by the review of 1.7.0; not seen on a connector. Since 1.7.0 the Windows build that the path data's `Requires` is checked against is read from the registry (`CurrentBuildNumber` under `HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion`), then from `Win32_OperatingSystem`, and only then from .NET.
- **`ConvertFrom-Json` turns an ISO date text into a date in PowerShell 7, not in Windows PowerShell 5.1.** In pwsh 7.6.9 (2026-12-13) a text such as `2026-12-13T10:15:30.1234567+01:00` comes back as a `DateTime` of kind Local, in the admin machine's time zone. Windows PowerShell 5.1's `ConvertFrom-Json` converts only the `\/Date(...)\/` form and leaves an ISO text as text (from the behaviour of the serializer it uses; not run here). The wrapper's state file holds its time as ISO text with the connector's offset and prints it in the connector's own clock, so the same time read on the admin machine would print differently when the zones differ. Since 1.7.0 the read of Discover also sends that time as text made on the connector (`TimeText`), which ROUTE prints, and ROUTE's forecast of the restart refusal compares instants (`DateTimeOffset`).
- `h` is an alias (`Get-History`); a function with that name is shadowed.
- `$args` is automatic; do not use it as a parameter name.
- `Select-Object -Unique` cannot compare hashtables.
- A regular expression `\s*` can run across a line break; use `[ \t]*` when matching within a line.
- In zsh, an unquoted `$var` holding several options is passed as one word. Use arrays.

## Two staging folders, two layouts

In the test environment two unrelated domains each had their own copy of the staging folder at a different path. Running a tenant from the wrong copy produced a "files missing" error that did not say where the files were. The `StagingFolders` fleet setting and the "another copy of this folder has them" message came from that.

## Dry runs and tests

- A dry run really copies files and really runs the pre-flight checks on the connector. It is the right way to prove passwords before a change window. Until 1.4.1 it did not, on a connector already on the installer's version: the wrapper's same-version skip came before its checks, so `DryRunPassed` there proved nothing about the passwords. Since 1.4.1 the checks run first and the skip is reported as a note.
- `-Mode Verify` copies the helper script to the connector. It is not purely read-only, so do not run it against a connector while another run is using the helper there. `-Mode Discover` copies nothing: its read script goes over SSH on standard input and nothing is written on the connector. Since 1.7.0 the same read runs before `YES` in every SSH upgrade or dry run with the path data file, and over WinRM with `-ForceUninstallAndReinstall` (run over SSH in dry runs on three lab connectors on 2026-12-14; not yet in a real run or over WinRM).
- For exercising the scheduled-task plumbing without a domain account, setting the environment variable `AC_UPGRADE_RUNAS_SYSTEM` makes a **dry run** use the SYSTEM account for the task. It is a test aid and is refused for real runs.
