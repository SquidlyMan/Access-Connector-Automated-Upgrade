@echo off
REM ============================================================================
REM  Install-PowerShell7.cmd - version 1.0.3, released with its .ps1
REM  Starts Install-PowerShell7.ps1 (beside this file) in 64-bit Windows
REM  PowerShell 5.1, with the execution policy bypassed for that one process
REM  only. For a computer that has no PowerShell 7 yet.
REM
REM  Double-click it: it asks Windows for administrator rights when needed and
REM  installs or updates PowerShell 7. (If Windows warns about a downloaded
REM  copy, open the file's Properties and tick Unblock first.)
REM
REM  Or run it from cmd.exe. Arguments go to the script unchanged, and then it
REM  does not ask for elevation:
REM      Install-PowerShell7.cmd -CheckOnly
REM      Install-PowerShell7.cmd -MsiSource D:\Packages\PowerShell
REM      Install-PowerShell7.cmd -Help
REM
REM  Without arguments, in a window without administrator rights (double-
REM  clicked, typed in a console, or started by a script), it asks Windows for
REM  them: the work runs in a new, elevated window, and the window or script
REM  that started it waits until that one closes, then passes its exit code
REM  back. So a console or a script is held up until then: up to 60 seconds
REM  after a success, or until a key is pressed in the elevated window after a
REM  failure or a restart code (see below). Closing the elevated window with
REM  its close button instead returns -1073741510, not the script's exit code.
REM  When Windows does not start the elevated window (its prompt declined, for
REM  example), or starts it without a handle to wait on, it says so and
REM  returns 1.
REM
REM  When it waits: only in a window of its own, that is the elevated window it
REM  opened, or one that Explorer opened to run this file without arguments (a
REM  double-click, read from the process table; when that cannot be read, or
REM  Windows PowerShell is missing, the window is not taken for its own).
REM  There it keeps the window open for up to 60 seconds after a success (0;
REM  any key closes it, and with its input redirected it ends at once,
REM  silently), and waits for a key after 3010 or 1641 (installed, a restart
REM  is needed) and after a failure (any other exit code, or the script was
REM  not found), so that the messages can be read. It never waits anywhere
REM  else: typed in a console, from a script or PowerShell, in a scheduled task
REM  or by Group Policy, with arguments, as SYSTEM, or with -NoPause among the
REM  arguments (passed on to the script, which accepts it and does nothing
REM  with it; -NoPause:$true and -NoPa count too). The exit code is passed
REM  back either way.
REM
REM  Do not end a quoted folder with a backslash ("D:\Packages\" -CheckOnly):
REM  Windows then reads \" as a quote that belongs to the folder name, the
REM  rest of the line joins it, and the script refuses the run. Write
REM  "D:\Packages", or "D:\IT Logs\\" for a log folder not yet created.
REM  The exit code is the script's (see -Help): 0, 3010 and 1641 mean success.
REM
REM  In a scheduled task, startup script or deployment tool, run the script
REM  itself, so that nothing can ask for elevation or wait (one line):
REM      powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass
REM          -File "C:\Tools\Install-PowerShell7.ps1"
REM  (or give this launcher an argument such as -NoPause: with arguments it
REM  neither asks for elevation nor waits).
REM  An execution policy set by Group Policy still applies: it wins over
REM  -ExecutionPolicy Bypass.
REM ============================================================================

setlocal EnableExtensions DisableDelayedExpansion

set "PS1=%~dp0Install-PowerShell7.ps1"
REM This file's own path, for the two PowerShell lines below.
set "PS7_SELF=%~f0"
REM 64-bit Windows PowerShell, also when this file runs in a 32-bit cmd.exe. Set
REM first, so that the end (:ownwindow) has it on every path.
set "PSEXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if defined PROCESSOR_ARCHITEW6432 set "PSEXE=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"

REM --- Optional pre-staged package, used only when this file is started
REM     without arguments (a double-click, or a startup script): an MSI file,
REM     or a folder holding PowerShell-<version>-win-<arch>.msi.
REM     Blank = download from GitHub.
set "MSISOURCE="
REM set "MSISOURCE=\\server.example.local\packages\PowerShell"

REM --- NOPAUSE = never wait: -NoPause among the arguments, or SYSTEM (a startup
REM     script or a task, where no person could press a key).
set "NOPAUSE="
set "ELEVATEDRUN="
set "RAN="
set "RC=1"
REM An empty first argument ("") counts as an argument too: the script then
REM refuses it, instead of this file taking it for a double-click.
set "HASARGS="
if not [%1]==[] set "HASARGS=1"
if /i "%~1"=="/elevated" set "ELEVATEDRUN=1"
if /i "%USERNAME%"=="%COMPUTERNAME%$" set "NOPAUSE=1"
REM Look at every argument for -NoPause. SHIFT /1 moves only the numbered
REM arguments (this file's own name and path stay); the full argument list
REM handed to the script stays whole, and nothing below reads the first
REM argument again. (No CALL to a label: CALL shows its own help for /?.)
:scanargs
if [%1]==[] goto :checks
REM -NoPause as PowerShell binds it: also -NoPa, -NoPause:$true (the first
REM four characters; the script has no other parameter that starts -NoP).
set "ARG=%~1"
if /i "%ARG:~0,4%"=="-NoP" set "NOPAUSE=1"
shift /1
goto :scanargs

:checks
if exist "%PS1%" goto :ps1ok
REM The script cannot run, so it cannot print its notice: the launcher does.
echo.
echo   UNSUPPORTED - provided "AS IS", NO WARRANTY. Use at your own risk. Neither
echo   Omnissa nor the author is liable for any damages. Full text: -Help
echo.
echo [ERROR] Install-PowerShell7.ps1 was not found next to this launcher:
echo         "%PS1%"
goto :done
:ps1ok
if exist "%PSEXE%" goto :psok
REM The script cannot run, so it cannot print its notice: the launcher does.
echo.
echo   UNSUPPORTED - provided "AS IS", NO WARRANTY. Use at your own risk. Neither
echo   Omnissa nor the author is liable for any damages. Full text: -Help
echo.
echo [ERROR] Windows PowerShell was not found: "%PSEXE%"
goto :done
:psok

REM --- A run without arguments installs, which needs administrator rights. If
REM     this window has none, ask Windows for them once: an elevated window then
REM     does the work (and waits as the header says: it is a window of its
REM     own), and this one waits until it ends, then passes its exit code back
REM     without waiting again. An elevated window does not see this user's
REM     mapped drives, so a path on one is handed over as its \\server\share
REM     path.
if defined ELEVATEDRUN goto :run
if defined HASARGS goto :run
fltmc >nul 2>&1
if not errorlevel 1 goto :run
REM The script prints the UNSUPPORTED notice first in its own window; this one
REM shows it before asking for elevation, and before the error if that is refused.
echo.
echo   UNSUPPORTED - provided "AS IS", NO WARRANTY. Use at your own risk. Neither
echo   Omnissa nor the author is liable for any damages. Full text: -Help
echo.
echo Asking Windows for administrator rights ... The work runs in a new window,
echo and this one waits until it ends.
REM The PowerShell line ends with the elevated window's exit code. When
REM Start-Process stops with an error instead, the line shows it and ends with
REM 1223 (ERROR_CANCELLED, what Windows reports when its prompt is declined).
REM That is so when Windows does not start the elevated window (the prompt
REM declined, or another error), and also when it starts it without a handle
REM to it: Start-Process -PassThru and -Wait report that as an error too
REM ("This command cannot be run completely ..."), so this window cannot wait
REM for it, and both are told apart only by that message. An elevated run that
REM itself ends with 1223 is taken for such an error as well; the script's
REM codes are 0, 1, 3010, 1641 and msiexec's, and Microsoft's list of msiexec
REM error codes does not name 1223 (though it allows any Windows error code).
REM When the exit code of the elevated window cannot be read, the line says so
REM and ends with 1. (Start-Process does the waiting itself, so the line calls
REM no method of a process object, which PowerShell's Constrained Language
REM mode does not allow.)
"%PSEXE%" -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "try { $p = $env:PS7_SELF; if ($p -match '^([A-Za-z]):\\') { $r = (Get-PSDrive -Name $Matches[1] -ErrorAction SilentlyContinue).DisplayRoot; if ($r -like '\\*') { $p = $r.TrimEnd('\') + $p.Substring(2) } }; $e = Start-Process -FilePath $p -ArgumentList '/elevated' -Verb RunAs -Wait -PassThru -ErrorAction Stop } catch { Write-Host ('[ERROR] ' + $_.Exception.Message); exit 1223 }; $c = $null; try { $c = $e.ExitCode } catch { }; if ($null -eq $c) { Write-Host '[WARN] The exit code of the elevated window could not be read. Its result is in that window and in the audit log.'; exit 1 }; exit $c"
set "RC=%ERRORLEVEL%"
if "%RC%"=="1223" goto :noelevation
echo [INFO] The elevated window has ended, with exit code %RC%.
exit /b %RC%
:noelevation
set "RC=1"
echo [ERROR] Windows did not start the elevated window, or gave this window no
echo         way to wait for it (the reason is above). Right-click
echo         Install-PowerShell7.cmd and choose Run as administrator, or run it
echo         from an elevated cmd.exe.
goto :done

:run
if not defined ELEVATEDRUN if defined HASARGS goto :withargs
if defined MSISOURCE goto :withsource
"%PSEXE%" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%PS1%"
set "RC=%ERRORLEVEL%"
set "RAN=1"
goto :done

:withsource
REM A trailing backslash would escape the closing quote; "D:\Packages\." is the
REM same folder.
if "%MSISOURCE:~-1%"=="\" set "MSISOURCE=%MSISOURCE%."
"%PSEXE%" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%PS1%" -MsiSource "%MSISOURCE%"
set "RC=%ERRORLEVEL%"
set "RAN=1"
goto :done

:withargs
"%PSEXE%" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%PS1%" %*
set "RC=%ERRORLEVEL%"
set "RAN=1"
goto :done

:done
echo.
if defined RAN echo [INFO] Install-PowerShell7.ps1 returned %RC%
REM --- 0 needs no word here. 3010 and 1641 (installed; a restart is needed) and
REM     any other code (a failure) say so, wherever it was started. Then it
REM     waits, but only in a window of its own (:ownwindow). The exit code goes
REM     back as is.
if "%RC%"=="0" goto :ownwindow
if "%RC%"=="3010" goto :restart
if "%RC%"=="1641" goto :restart
echo [ERROR] Install-PowerShell7 did not succeed (exit code %RC%).
goto :ownwindow
:restart
echo [WARN] PowerShell 7 is installed. Restart Windows to finish the
echo        installation.

:ownwindow
REM --- A window of its own: the elevated window this file opened (/elevated),
REM     or a double-click, that is a cmd.exe that Explorer started to run this
REM     file (cmd.exe /c and its path) without arguments. The PowerShell line
REM     reads that from the process table and ends with 0 only then; when the
REM     table cannot be read, or Windows PowerShell is missing, the window is
REM     not taken for one of its own. Started any other way (typed in a
REM     console, from a script, by a scheduled task or by Group Policy, with
REM     arguments, as SYSTEM or with -NoPause) it ends here without waiting.
REM     (A window that asked for elevation and got it has waited for the
REM     elevated window already, and ended with its exit code before here.)
if defined NOPAUSE exit /b %RC%
if defined ELEVATEDRUN goto :wait
if defined HASARGS exit /b %RC%
if not exist "%PSEXE%" exit /b %RC%
"%PSEXE%" -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "try { function P($i) { Get-CimInstance -ClassName Win32_Process -Filter ('ProcessId=' + $i) -ErrorAction Stop }; $c = P (P $PID).ParentProcessId; $x = P $c.ParentProcessId; $l = ([string]$c.CommandLine).ToLowerInvariant(); if ([string]$c.Name -eq 'cmd.exe' -and [string]$x.Name -eq 'explorer.exe' -and $x.CreationDate -and $c.CreationDate -and $x.CreationDate -lt $c.CreationDate -and $l -match '\s/c\s' -and $env:PS7_SELF -and $l.Contains(([string]$env:PS7_SELF).ToLowerInvariant())) { exit 0 } } catch { }; exit 1"
if not "%ERRORLEVEL%"=="0" exit /b %RC%
:wait
REM --- After 0 the window closes by itself after 60 seconds, or at a key;
REM     after any other code it waits for a key.
if "%RC%"=="0" goto :linger
echo Read the messages above before this window closes.
pause
exit /b %RC%
:linger
echo [INFO] Finished. This window closes in 60 seconds, or at once when you
echo        press a key.
REM timeout ends at once, with an error, when its input is redirected: that
REM error is not shown, and nothing waits.
timeout /t 60 >nul 2>&1
exit /b %RC%
