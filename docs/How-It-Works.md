# How It Works

## The three scripts

| Script | Runs on | Runs under | Job |
|---|---|---|---|
| `FleetDeploy/Invoke-AccessConnectorUpgrade.ps1` | Your admin machine | PowerShell 7 | Reads the fleet file, asks for passwords, copies files to each connector, starts the helper, enforces the one-at-a-time order and the health gate, writes the summary. Also writes the fleet file from a spreadsheet (`-ImportFleet`) and reads installed connectors into one (`-Mode Discover`). |
| `FleetDeploy/Invoke-ConnectorUpgradeLocal.ps1` | Each connector | Windows PowerShell 5.1, elevated | Records the state before, runs the wrapper, restores the Kerberos certificate, runs the optional patch, checks health, cleans the vendor log, returns a result |
| `Silent Install/Install-AccessConnector.ps1` | Each connector | Windows PowerShell 5.1 | Pre-flight checks, stops the services, runs the vendor installer silently, starts the services, checks the Kerberos keytab, cleans the vendor's logs (since 1.5.5), writes a log of each run, an audit log and an error log |

The three carry the same version (the wrapper since 1.5.5) and are released together.

The split exists because the connector side must work with what Windows Server already has (PowerShell 5.1), while the admin side can run anywhere PowerShell 7 does.

## What happens in a run

### On the admin machine

1. The fleet file is chosen and read. Each entry needs a `Name` of its own: since 1.5.7 a fleet file in which two entries have the same `Name` (compared without regard to letter case and to spaces before or after it), or an entry has none, stops the run here, before the plan, any prompt or any connection, in every mode that acts on the groups; `-Mode Verify` and `-Mode Discover`, which read each connector with its own entry, note it instead. Spaces around a `Name` are then taken off, as `-Tenant` takes them off what it is given. Tenants and connectors are filtered by `-Tenant` and `-Connector`. A `-Tenant` name that is not in the fleet file, or a `-Connector` host that is not in it or is in a group `-Tenant` leaves out, stops the run here. A connector listed more than once among the selected entries stops the run here, before any connector is contacted (since 1.5.3; `-Mode Verify` notes it instead: it changes no connector setting, though it makes its staging folder if it is missing, locks it and copies the helper there).
2. Every file the run needs is checked under the staging folder. A missing file stops the run before any connector is contacted.
3. The plan is printed: fleet file, order, installer, and each connector. With `-AllowPasswordsInEventLog` (1.5.3) the plan says that a connector whose event log would keep the passwords is not refused. Just before the plan, in `-Mode WinRM`, a note for each selected group with Kerberos Auth says that WinRM may not be able to sign in to its connectors by name (since 1.5.6; it stops nothing).
4. Over SSH (an upgrade or dry run, and the two repair modes), the tool signs in to every selected connector with a trivial Windows PowerShell command. If one fails, the run stops here with exit code 1, naming SSH's own reason for each, with a hint when the reason suggests one, before anything is asked or changed.
5. Unless `-DryRun` or `-Yes`, you type `YES` to continue. With `-AllowPasswordsInEventLog` the prompt repeats that warning.
6. Passwords are asked once per tenant at hidden prompts.
7. For each connector in turn: copy the payload, start the helper, relay its output, collect its result.
8. After each connector the health gate decides whether the run goes on.
9. A summary, a CSV and (SSH modes) the connector's logs are written to the central log folder. When `-AllowPasswordsInEventLog` let a connector go on where its event log keeps the passwords (its result says so), the run ends by naming those connectors and the passwords to change, and the audit line names them.

Before step 1, after the notice, the script checks `-Mode` and `-Authentication` itself (since 1.5.5), so a wrong value is refused with an entry in the error and audit logs. With `-AuditLog`, every run ends with one audit line, whichever way it ends: a refusal before step 1, a stop at any step, the end of step 9, an error the script did not expect (`stage=unexpected`) or Ctrl+C (`stage=interrupted`), the last two since 1.5.5. The line names the accounts used on the connectors (`accounts=`), never a password.

### The payload

Copied to `C:\ProgramData\AccessConnectorUpdate` on the connector (changeable with `-RemoteStageDir`):

| Item | Notes |
|---|---|
| `Invoke-ConnectorUpgradeLocal.ps1`, `Install-AccessConnector.ps1` | The two connector-side scripts |
| The installer `.exe` | Skipped when a copy with the same SHA-256 hash is already there; verified by hash after copying |
| The tenant's `es-config.json` | |
| The Kerberos PFX | Only when the tenant has a `Pfx` |
| `TrustedCerts\` | Only when the group has `TrustStore`: its `.pem`, `.cer` and `.crt` files only. The folder on the connector is emptied first, in every mode that copies these files (a run, a dry run and `-Mode Stage`), because the installer loads every file in it: it holds the group's current certificates and nothing left from an earlier run or another group. When a file there cannot be removed, nothing is copied and that connector stops. A group without `TrustStore` leaves the folder as it is |
| `Java4shellPatch\` | Only when `JavaPatchDir` is set and `-SkipJavaPatch` is not |
| `job.json` | What to install: file names, services, service account name, syslog, install folder, FIPS mode, ports, proxy host, port, user and direct hosts, flags (`-SkipDomainCheck` and, since 1.5.3, `-AllowPasswordsInEventLog` among them). No passwords. |
| `Run-Upgrade.cmd` | Lets you run the same job by hand on the connector |

Before anything is copied, the folder is made and locked so that only Administrators and SYSTEM can read or change it, because the scripts in it run with high privilege and the vendor's install log in `Logs` holds the passwords until the helper cleans it. Since 1.5.3 this is one step over SSH (including Stage and Verify) and over WinRM alike: the helper's `Protect-StageFolder`, which the orchestrator reads from the helper and sends to the connector (over SSH on standard input, since it is too long for a command line). It fails closed, each step only when the one before it worked, and nothing is copied to that connector unless all of them did: the folder is made when it is missing; it is refused when it is a link (junction or symbolic link) or holds one, whatever its name, and every later walk refuses it when the folder itself has become a link since; then, for a folder named `AccessConnectorUpdate` only, it is refused, before anything is changed, when anything in it is owned by an account other than Administrators, SYSTEM, the account the run signed in with or the group's run-as account, or has an entry of its own for any account but Administrators and SYSTEM (such an account could undo the lock afterwards, and may have changed the files; the tool gives entries of their own to those two only); entries an item only inherits are no reason. Then the folder is locked and every other entry on it removed; it is walked again at once, refusing the folder become a link, a link in it, an item that was not there at the first walk, or one that now fails that check; the missing subfolders are made; the folder and everything in it is given to Administrators and the folder checked; everything below it is reset to take only the folder's lock; and it is walked a last time, refusing the folder become a link, a link in it, an item that was not there before and that the step did not make, an item not owned by Administrators, or one with entries of its own. Over SSH, what scp copied is reset to the folder's lock once more after the copies. Up to 1.5.2 WinRM mode did not lock the folder, and the SSH step locked the folder itself only, without checking the result (Security). Only a folder named `AccessConnectorUpdate` is locked: a `-RemoteStageDir` with another last name keeps the permissions it inherits, and the run says so in a `[note]` before it starts. The step does not look at the folder's parent: it relies on a parent that only administrators can change, as `C:\ProgramData` is. `-RemoteStageDir` must be a full path on the connector's own drive with folder names of letters, digits, dot, dash and underscore only, because the SSH command that starts the helper names it without quotes.

### On the connector

1. **Refuse if unsafe.** If the server's PowerShell module-logging policy would write command parameters (and so the passwords) to the event log, nothing is started. For an install or upgrade the same holds when the policy *Include command line in process creation events* is on (1.5.3), because the vendor installer is given the passwords on its command line, which Windows would then keep in the Security event log (event 4688). Both are checked before any password is read, and the result is `Blocked` (`DryRunFailed` in a dry run). With `-AllowPasswordsInEventLog` (in `job.json`, or given to the helper) the run goes on instead: a yellow `WARN` names each policy that is on and says that the passwords will be kept in that event log, the audit line records the policies, and the result message and its `PasswordsInEventLog` say where the passwords may be kept. When the work then runs in the run-as task ([below](#why-kerberos-auth-connectors-run-under-a-scheduled-task), and the keytab repair), the helper that started it adds the logs it found to the task's result before passing it on, once: the task runs under another account, which module logging set for one user does not reach, and a keytab repair checks no policy in its task. Where neither policy is on, the switch changes nothing. Why, and where this stops a run: [Security](Security.md#why-the-default-refuses).
2. **State before.** Installed version, each connector service and its state, the Java processes, keytab size, free disk space, pending reboot.
3. **Kerberos sign-in check.** For a tenant with Kerberos Auth, the helper tests whether the sign-in it is running under can query Active Directory. If it cannot, it refuses (`Blocked`) rather than leave the connector with an empty keytab. This is why the main script starts the helper as a scheduled task under a domain admin account for these connectors.
4. **Settings that cannot change.** On an installed connector, a job asking for a different FIPS mode than the one installed is refused, because FIPS mode cannot be changed after install. A different install folder only gives a warning.
5. **Keytab copy.** A usable keytab is copied to a private folder first, because the installer removes it.
6. **Install.** The wrapper runs its pre-flight checks. On a dry run it stops there. Otherwise it stops the connector services, runs the vendor installer silently (with `REBOOT=ReallySuppress`, so the server is never restarted by surprise) and starts the services. It writes its own logs in the helper's `Logs` folder: a log of the run, and since 1.5.5 an audit line and, after an error, the error log.
7. **Vendor log cleaned.** The vendor installer records the passwords it was given in its own MSI log, base64-encoded. Since 1.5.5 the wrapper replaces every such value with asterisks itself as soon as the installer has finished, in the MSI and uninstall logs; the helper then cleans every log in its `Logs` folder again, as before, which finds those values gone.
8. **Kerberos certificate.** For Kerberos Auth with a `Pfx`: the helper looks at the certificate the service is actually serving. If it is not the PFX certificate (after an upgrade it never is; see Engineering Notes), it installs the PFX certificate with the vendor's own maintenance script and checks again.
9. **Optional patch.** When the job asks for it, the vendor `Java4shellPatch.bat` is run.
10. **Health check.** Up to four minutes are allowed for the services to come up. Then every item in the table below is checked.
11. **Result.** A result is written to `Logs\result.json` and returned to the main script.

### The health check

| Check | Fails the run when |
|---|---|
| Services | Any service named in `Services` is not running |
| Version | `ExpectVersionPrefix` is set and the installed version does not start with it |
| Java patch flag | The patch was applied and any connector Java process lacks the flag |
| Keytab | Kerberos Auth is installed and the keytab is missing or under 32 bytes (an empty keytab is 6 bytes; a usable one is a few hundred) |
| Certificate | Kerberos Auth with a `Pfx`: the service does not answer, or serves a certificate other than the PFX one |
| Reboot | The installer reports that a restart is required |

Any failure gives the status `Unhealthy` and a message naming each problem.

### The health gate

After each connector:

- `Success`: the run continues.
- Anything else on a real run: that tenant's remaining connectors are not started. By default nothing else is started either; `-ContinueOtherTenants` lets other tenants go on.
- A failed dry run: the same passwords would fail on the tenant's other connectors, so they are not tried.
- A domain admin account that could not start the task: the other connectors are not tried, so a wrong password is not repeated against Active Directory. Since 1.5.3 with `-Parallel` and `-ParallelTenants` too (next section). With `-ContinueOtherTenants`, run one connector at a time or with `-ParallelTenants`, only that tenant stops, so a `-RunAsCredential` shared by the tenants is tried once in each.
- A sign-in that a connector refuses over WinRM (a wrong user name or password, an account that is locked out, disabled or has an expired password, or, since 1.5.2, Negotiate's `0x8009030E`, `A specified logon session does not exist`, which it gives for an account that does not exist): that tenant's other connectors are not tried and, unless `-ContinueOtherTenants`, nothing else is started, in a dry run too. It is known before the next connector is started, so with `-Parallel` too the connectors not yet started are left alone. A connector WinRM cannot reach does not stop a dry run. Since 1.5.7 the refusal is taken from the failure itself, marked on the error when it is judged, and the stop after a task that could not be started from the helper's result field `TaskNotStarted`; before, both were read from the run's message, which is masked, so a password that is one of its words (`sign`, `task`) could keep the run from stopping.
- WinRM error `0x80090322` (wrong principal) on a connector of a group with Kerberos Auth (1.5.6): not a refused sign-in, so it does not stop the connectors not yet started the way a refusal does. It is handled as any connector that does not finish healthy: a dry run goes on to the next connector, and a real run stops at it (the second item above): the connectors of its tenant not yet started are left alone and, unless `-ContinueOtherTenants`, every connector not yet started; with `-Parallel` all were started at once, and with `-ParallelTenants` the other tenants' connectors started with it. The connector's row gives the likely cause, that the Kerberos Auth set-up gives the name WinRM asks for (`HTTP/<host>`) to an account of its own, the check (`setspn -Q HTTP/<host>` on a domain machine names the account that holds the name) and two ways on: `-Mode SSH`, or Microsoft's `spn_prefix` value on the admin machine, so that WinRM asks for `WSMAN/<host>` (since 2026-12-12; Troubleshooting, "0x80090322 on a Kerberos Auth connector"; Engineering Notes). Since 2026-12-11 a WinRM run also says, before the plan and anything is asked, for each selected group with Kerberos Auth: `[note] -Mode WinRM: <group> has Kerberos Auth Service. WinRM may not be able to sign in to its connectors by name (0x80090322): ... If so, each of its connectors the run tries fails at the sign-in, with nothing changed on it. ...` The note stops nothing.

### Several connectors at once: one domain admin sign-in first

Since 1.5.3, `-Parallel` and `-ParallelTenants` start one connector differently from the rest, and this is why.

On a Kerberos Auth connector the helper registers its one-time scheduled task with the domain admin password (`Register-ScheduledTask -User ... -Password ...`). That is a real sign-in against the domain. Run one connector at a time, a wrong password fails on the first Kerberos Auth connector and the health gate stops there: one failed sign-in. With several connectors starting together, every one of them would try the mistyped password at about the same moment, and a dozen connectors are more failed sign-ins than a typical lockout threshold, so the domain admin account could be locked out before the health gate saw the first failure.

So when several connectors start together, the start loop waits on the first connector under each domain admin account, and starts the next connector only once that wait has ended:

| The helper there | Then |
|---|---|
| Writes the line `RUNAS_TASK_STARTED`, only after `Start-ScheduledTask`, so the password was accepted (since 1.5.7; the orchestrator does not show it, and the helper's own message `The work is running on this server as a scheduled task under ...` follows it; before 1.5.7 that message was what was waited for, and a password that is one of its words, masked in it, hid it) | The account is proven for this run. The other connectors that use it start without waiting, side by side as before. |
| Gives a result that says the task could not be started: its field `TaskNotStarted` (since 1.5.7; its message is `Could not start the task as ...`, which a helper before 1.5.7 is still judged by) | The connectors not yet started are left alone, as for a refused WinRM sign-in (`-Parallel` ignores `-ContinueOtherTenants`); the ones already started finish. The health gate says so once. The wrong password has cost one failed sign-in. |
| Gives another result, or ends, before it gets to its task (another check failed first) | Nothing is proven about the password, so the next connector under the same account is waited on too, until one has started its task. |

What this costs: the first Kerberos Auth connector under each account starts a few seconds before the others, the time its helper takes to get to its task. Run one connector at a time nothing changes, as each connector already finishes before the next starts.

The details:

- An account is one domain admin account as typed: one per tenant typed at the SSH prompt, or one for every tenant with `-RunAsCredential`. The same account typed for two tenants counts as two, so each is tried on its own first connector, one after the other; a mistyped password stops the run at the first (unless `-ContinueOtherTenants` with `-ParallelTenants`).
- Over WinRM without `-RunAsCredential` nothing is waited on: the account is the WinRM sign-in itself, which is made one connector at a time and stops the run at the first refusal (the health gate, above).
- The wait has no time limit. A helper that stalls before it starts its task (a slow permission change on a large staging folder, say) holds back the connectors after it in the plan; the run would wait for it at the end anyway.
- Any task that could not be started (`Could not start the task as ...`) stops the connectors not yet started, not only a wrong password: also an earlier run's task still running on that connector, or a staging folder whose permissions could not be set. This is the conservative choice, and the same rule as one connector at a time.
- Over SSH, the lines read while waiting are kept and shown first when the connector's output is collected, so its output stays whole and in order. Over WinRM the job is read with `Receive-Job -Keep`, which leaves all output for the final read.

Proven in part on 2026-12-08 with 1.5.5, over SSH: a `-Parallel` dry run of one Kerberos Auth group of two, with an account typed for it. With a wrong password typed on purpose the second connector was not started and the first recorded one failed sign-in; with the right one both passed. How far ahead the first connector started was not measured, and `-ParallelTenants` and WinRM with `-RunAsCredential` have not run this way. The rest is tested offline (Validation Record).

## Why Kerberos Auth connectors run under a scheduled task

The vendor's Kerberos set-up script (`setupKerberos.ps1`) creates or resets an Active Directory account and writes the keytab. It needs a full domain sign-in. An SSH key sign-in or a normal remoting session is a network sign-in: on the connector it has no credentials to present to a domain controller, so the script fails and leaves an empty keytab.

A scheduled task with a stored password is a full sign-in. So for Kerberos Auth tenants the helper:

1. checks and locks the staging folder again with the same step as staging (`Protect-StageFolder`; since 1.5.3, before which it gave the folder to Administrators and locked the folder itself only), and stops if it is refused;
2. writes the passwords for the task into a file protected with Windows machine-scope data protection, readable by Administrators and SYSTEM only;
3. registers a one-time task named `AccessConnectorUpgrade-RunAs` under the domain admin account;
4. starts it and relays its console output as it is written;
5. the task deletes the secrets file as soon as it has read it, and deletes itself (and with it the stored account password) when the work ends, even if your connection drops.

If the account name or password is wrong, the task fails to start and nothing is changed.

### A job scheduled on the connector (`-Schedule`)

After `-Mode Stage`, the helper's `-Prompt -Schedule "<time>"` registers a one-time task, `AccessConnectorUpgrade`, for a later time instead (Getting Started 14.8). Since 1.5.2 it works the same way at the console and in an SSH session signed in by key (`ssh -t`):

1. after the passwords for the job are typed, it checks the time (not passed on the server's clock) and that no task of that name is running, before it asks for the account and before anything is written;
2. it asks for the account the job runs as (or takes `-RunAsUser`) and refuses one the job cannot use: a built-in service account always, and for a job with Kerberos Auth any local account, since the keytab step needs a domain admin. The signed-in account is offered at Enter only when it would pass;
3. since 1.5.3, it checks and locks the staging folder (`AccessConnectorUpdate` only) with the same step as staging, accepting what that account owns, and stops with `Could not lock the staging folder ...` and no task registered when it is refused;
4. it asks that account's Windows password (unless `-RunAsPassword` is given), then checks the time and the running task again;
5. it encrypts the passwords for the job with machine-scope data protection, as the run-as task does, moves aside a `secrets.dat` left by an earlier `-Schedule` (whose task may still be pending), creates `secrets.dat` empty, limits it to Administrators and SYSTEM, and only then writes it;
6. it registers the task under that account with highest privileges, replacing an earlier `AccessConnectorUpgrade` task that has not run yet, with a trigger that expires 12 hours after the start time and is then deleted by Task Scheduler. Only then is the earlier `secrets.dat` deleted.

At the set time the job reads `secrets.dat`, deletes it, then decrypts the passwords, runs the upgrade with no standard input, and deletes the task (and with it the stored Windows password) when the run ends. A step that fails removes the `secrets.dat` it wrote, puts back the earlier one it moved aside (so an earlier task still pending runs as booked), and names the step. In 1.5.1 the task always ran as the signed-in account and the passwords were encrypted for that user, which a session signed in by key cannot do; a `secrets.dat` in that form is still read.

## How a certificate repair works

`-Mode RepairCertificate`, and the certificate step at the end of an upgrade, both do this on the connector:

1. Open the PFX with the password given. Refuse if it cannot be opened, is expired, or does not name this server (unless `-Reapply`).
2. Look at what the Kerberos Auth service serves now, by a TLS handshake to its own port. If it is already the PFX certificate, stop: nothing to do.
3. Copy the service's `conf` folder and service definition to `C:\ProgramData\AccessConnectorUpdate\CertBackup\change_<stamp>` and write a marker file, so an interrupted change can be detected later.
4. Stop the Kerberos Auth service only. The other services keep running.
5. Run the vendor's `Support\installKerberosAuthService.bat -updateConfiguration -sslCert <pfx> -sslCertPass <password>`. This is what the installer's own maintenance mode runs. The command is typed to a command prompt on standard input, so the password is on no command line.
6. Compare the configuration before and after. Any change outside the expected ones (the keystore, its encrypted password, the trust store, the key-pair file) is treated as a problem.
7. Start the service, wait for it to answer, and confirm by a second TLS handshake that the certificate now served is the one in the PFX, and that the health page answers.
8. If any step is not right, put the copied configuration back and start the service again.

## How a keytab repair works

`-Mode RepairKeytab` starts the helper as the scheduled task described above. It then:

1. leaves the connector alone if its keytab already holds keys;
2. copies any existing keytab to a private folder;
3. runs the unmodified vendor `setupKerberos.ps1` (this resets the password of the connector's Active Directory account and writes a new keytab);
4. judges the result by the vendor script's exit code and log, not by file size alone;
5. restarts the Kerberos Auth service.

## Building a fleet file from a spreadsheet

`-ImportFleet` runs entirely on the admin machine, under PowerShell 7. It reads the spreadsheet and the staging folder and writes the fleet file. It contacts no connector and asks for no password.

1. **Read.** An `.xlsx` workbook is opened as the zip archive it is and its first visible worksheet read from the XML inside, so Excel is not needed; hidden sheets in front of it are passed over and named. A CSV file is read with its encoding and delimiter worked out from the file itself.
2. **Convert.** Headers are matched to the known columns, and rows are grouped by `Group`. Each group's settings are taken from its rows (the first value counts; a different later value is a problem), and values are put in fleet-file form: services in their full names and fixed order, yes/no values as `$true`/`$false`, ports as numbers, paths with backslashes.
3. **Check.** The spreadsheet's own rules first (required columns and values, unknown or password-like columns, Excel error values, line breaks outside `Services`, duplicate hosts, versions), then the checks a run makes on a fleet file (known settings, ports, `EnableFips`, `InstallDir`, proxy settings). Files missing from the staging folder are warnings here, not problems, because they can be added before the first run; they are shown together as one note.
4. **Show.** The spreadsheet and how it was read (for a workbook, the sheet), the fleet file to be written as a full path and what chose it, then each group: its services, a line with its files and accounts, a line with its installer settings, and its connectors. Then the warnings and problems. When an existing file would be replaced, the warnings name its groups that the spreadsheet does not hold, and the settings of kept groups that the spreadsheet leaves blank. Any problem stops here with nothing written; so does `-DryRun`.
5. **Write.** An existing fleet file that holds groups is replaced only after `YES` (or `-Yes`); one that holds none, such as the file a partial Discover starts, is replaced without asking. Either way it is first copied to `<file>.bak-<yyyyMMdd_HHmmss>` (with `-1`, `-2` added when that name is taken, so no copy is overwritten). The new file carries over the old file's top-level settings. It is written under a temporary name beside the target and then moved into place.
6. **Read back.** The new file is read as a run would read it and compared with what the spreadsheet said. A difference is an error; when a file was replaced, the previous one is put back from its copy.
7. **Next.** The next commands are shown, naming the file written when a run would not pick it by itself.

## Discovering existing connectors

`-Mode Discover` reads connectors that are already installed and turns what it finds into rows for `-ImportFleet`.

| Step | Runs on | What happens |
|---|---|---|
| 1 | Admin machine | The connectors are taken from `-Connector` (then `-Tenant` has no effect, and each host that is in the fleet file is still matched with its entry), or from the fleet file in use, limited by `-Tenant`. The output file is checked before any connector is read: the file must not exist, and its folder is made when it does not. A folder named with `-ExportCsv` gets the dated file name in it. |
| 2 | Each connector, in turn | One short read-only script is sent over SSH on standard input to `powershell -NoProfile -NonInteractive -Command -`, so it runs under Windows PowerShell 5.1. Unlike `-Mode Verify`, which copies the helper script to the connector first, Discover copies nothing and creates nothing there: no staging folder, no file, no task. The script sends back only the settings on its allow-list (Security, and the Fleet File Reference); in `install.properties`, which also holds secrets, it checks each line's name before it keeps anything. Each item has its own error handler, so a missing item gives an empty value and a short reason rather than a failure. It returns a single line of JSON. |
| 3 | Admin machine | Each answer is turned into a row. The installer, configuration file, PFX and trusted certificates are matched against the file names in the staging folder (`Installers`, `Configs`, `ChildCerts`, `TrustedCerts`); no file there is opened. For a connector listed in the fleet file, what could not be matched is taken from its entry, and the entry is compared with what was found. Connectors of one group whose settings differ (other than in upper and lower case) are split into groups of their own: the rows closest to the fleet entry keep its name, and the others get `-2`, `-3` and so on. The rows stay in their order. |
| 4 | Admin machine | The rows are written to a new CSV file, with notes on what was found and what is left to fill in. When every connector of the fleet file was read, the next commands shown import the draft into that fleet file, named as `-Fleet <name>` when `-Fleet` was used, else by its full path. A connector that could not be reached still counts as read. When `-Tenant` or `-Connector` left some of its connectors out, importing into the original would drop their groups, so Discover writes a new `fleet.discovered_<date>_<time>.psd1` beside it, holding the original's top-level settings and no groups, and the next commands import into that file instead. A warning says how many connectors were left out and names the new file. |

The connector does not record which es-config file or PFX it was installed with (see Engineering Notes), so those two are matched by name: the configuration file by the tenant's host name (or, failing that, its first name part, with a note to check it), the PFX by the certificate the Kerberos Auth service serves.

A connector that cannot be reached is listed on screen and still gets a row, with an empty `Group` and the reason in `Notes`.

## Files left on a connector

| Path | Contents |
|---|---|
| `C:\ProgramData\AccessConnectorUpdate\` | The staged payload, `job.json`, `Run-Upgrade.cmd` |
| `...\Logs\` | The helper's audit and error logs; the wrapper's log of each run (`AccessConnector_Audit_<stamp>.log`) and, since 1.5.5, its audit and error logs (`Install-AccessConnector-audit.log`, `Install-AccessConnector-errors.log`); vendor MSI log (cleaned); `result.json`; task console logs |
| `...\KeytabBackup\` | Copies of keytabs taken before an install or repair |
| `...\CertBackup\change_<stamp>\` | Copy of the Kerberos Auth configuration taken before each certificate change |

The folder is readable by Administrators and SYSTEM only, checked by every run that stages into it (since 1.5.3; up to 1.5.2 over SSH only when its lock worked, which that step did not check, and over WinRM not at all). Nothing in it is removed automatically.

`-Mode Discover` writes nothing on a connector. (Windows still records the SSH sign-in, as it does any other.)

## The set-up scripts in Prerequisites

`Install-OpenSSHServer.ps1` works in this order (since 1.0.2): install, host keys, keys, firewall, `sshd_config`, start sshd, default shell, login alert, restart, host key fingerprint. sshd is started only once its key file, firewall rule and `sshd_config` are in place: when there is no `sshd_config` yet (OpenSSH Server installed now, or installed but never started), the `sshd_config` step first makes it from `sshd_config_default` beside `sshd.exe`, as sshd does on its first start, so sshd first starts with the file as the step set it, not with the Windows default, which has password sign-in on. `sshd -t` needs host keys, which sshd makes at its first start, so while there are none yet it cannot test the new file: the step warns, and that first start is the only check. That copy of the default is not kept as a backup (since 1.0.3): there was no file before the run, so if sshd does not start with the new one, nothing is put back, sshd is left stopped and the run ends FAILED (1.0.2 put the Windows default back and started sshd with it). When there was an `sshd_config` before the run, a failed start puts it back and starts sshd with it, as at a restart. Without `sshd_config_default` it falls back to the 1.0.1 order for that step: sshd makes the file at its start, with password sign-in on, and the step runs again right after. When that start is not made (`-WhatIf`, or declined at `-Confirm`), the step again says what it would set, or warns that nothing was set, and the run does not fail for it (since 1.0.3). 1.0.1 started sshd before the keys, firewall and `sshd_config` steps. Before the first step it loads the modules it uses with `-WhatIf` and `-Confirm` off for the load only (since 1.0.1), so that loading them prints nothing under `-WhatIf`. Since 1.0.1, on a first install with `-AllowFrom`, the install step itself limits the install's firewall rule `OpenSSH-Server-In-TCP` (or disables it, or stops the run) before sshd first starts; the firewall step later checks every OpenSSH rule as before. Since 1.0.3, with `-AllowFrom` and sshd not running yet (installed but never started, for example), the firewall step disables an enabled rule it cannot limit, or stops the run when it cannot disable it either, so that sshd is not started with that rule still open to any address; with sshd running, such a rule is left as it is and reported. Since 1.0.3 it checks `C:\ProgramData\ssh`, when it is there, before anything is changed and again right after the install step: a folder that an account other than SYSTEM, Administrators or TrustedInstaller owns or may change, or a link to another place, stops the run before anything is written into it, no default log included (the folder is checked before each default log entry, also on a stop before the precheck). Why: sshd trusts the key file and `sshd_config` in that folder, so an account that can write there could add its own key or turn password sign-in back on. Such a folder can be left by an older OpenSSH install, made by hand, made by a standard user before OpenSSH Server first started, or restored from a copy. The script does not repair it, because whether the files in it can be trusted is for an administrator to judge; `-Help` (NOTES, Folder) gives the repair. When the folder is not there after the install step, the script makes it then (asked under `-Confirm`, not under `-WhatIf`), so that no other account can make it after that check, as one could on a first install before; from then on it checks the folder again right before each write into it and before sshd is started or restarted, and reads it once more before sshd is set to start automatically. A folder the script makes itself is given sshd's permissions and Administrators as its owner, then checked like one that was there.

Each set-up script keeps an append-only audit log and an error log. Since `Install-OpenSSHServer.ps1` 1.0.4 and `Deploy-OpenSSH-GPO.ps1` 1.0.1 each log path is checked on its own, so one that cannot be used is still recorded in the other, and since 1.0.4 an error nothing in `Install-OpenSSHServer.ps1` handles ends as any other stop does: an error-log line with the line it stopped at, an audit line, the result object under `Invoke-Command`, exit code 1. Neither of those versions has run on a server yet.

`Install-PowerShell7.ps1` takes the newest stable release from GitHub. When that release has no MSI for the processor, it asks the GitHub releases API for up to three pages of ten releases and picks the newest stable one that has an MSI. Since 1.0.1 it hands that choice a plain array: under Windows PowerShell 5.1, `@()` around the generic list of `ConvertFrom-Json` objects it collects throws `Argument types do not match`.
