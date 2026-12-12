@echo off
REM ============================================================================
REM  Install-PowerShell7.cmd - version 1.0.3, released with its .ps1
REM  Starts Install-PowerShell7.ps1 (beside this file) in 64-bit Windows
REM  PowerShell 5.1, with the execution policy bypassed for that one process
REM  only. For a computer that has no PowerShell 7 yet.
REM
REM  Double-click it: it asks Windows for administrator rights when needed and
REM  installs or updates PowerShell 7. (If Windows warns about a downloaded
REM  copy, open the file's Properties and tick Unblock first.) When it has to
REM  ask, the work runs in a new, elevated window, and this window waits until
REM  that one ends, then passes its exit code back.
REM
REM  Or run it from cmd.exe. Arguments go to the script unchanged, and then it
REM  does not ask for elevation:
REM      Install-PowerShell7.cmd -CheckOnly
REM      Install-PowerShell7.cmd -MsiSource D:\Packages\PowerShell
REM      Install-PowerShell7.cmd -Help
REM
REM  When it waits. On failure it waits for a key, so that a double-clicked
REM  window stays open until the error is read: when the script's exit code is
REM  not 0, 3010 or 1641, or the script could not be started. After a success
REM  (0) it keeps the window open for up to 60 seconds (any key closes it),
REM  but only in a window of its own: one that Explorer opened to run this
REM  file without arguments (a double-click), or the elevated window it opened
REM  itself (with its input redirected, that wait ends at once, silently).
REM  Started any other way (typed in a console, from a script, by a scheduled
REM  task or by Group Policy) it ends at once after 0. Closing the elevated
REM  window with its close button instead of a key ends it without the
REM  script's exit code. After 3010 or 1641 (installed, a restart is needed)
REM  it says to restart Windows, and waits for a key when it was started
REM  without arguments. It never waits when it runs as SYSTEM, or with
REM  -NoPause among the arguments (passed on to the script, which accepts it
REM  and does nothing with it; -NoPause:$true and -NoPa count too). The exit
REM  code is passed back either way.
REM
REM  Do not end a quoted folder with a backslash ("D:\Packages\" -CheckOnly):
REM  Windows then reads \" as a quote that belongs to the folder name, the
REM  rest of the line joins it, and the script refuses the run. Write
REM  "D:\Packages", or "D:\IT Logs\\" for a log folder not yet created.
REM  The exit code is the script's (see -Help): 0, 3010 and 1641 mean success.
REM
REM  In a scheduled task, startup script or deployment tool, run the script
REM  itself, so that nothing can wait for a key (one line):
REM      powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass
REM          -File "C:\Tools\Install-PowerShell7.ps1"
REM  (or give this launcher -NoPause).
REM  An execution policy set by Group Policy still applies: it wins over
REM  -ExecutionPolicy Bypass.
REM ============================================================================

setlocal EnableExtensions DisableDelayedExpansion

set "PS1=%~dp0Install-PowerShell7.ps1"
REM This file's own path, for the two PowerShell lines below.
set "PS7_SELF=%~f0"

REM --- Optional pre-staged package, used only when this file is started
REM     without arguments (a double-click, or a startup script): an MSI file,
REM     or a folder holding PowerShell-<version>-win-<arch>.msi.
REM     Blank = download from GitHub.
set "MSISOURCE="
REM set "MSISOURCE=\\server.example.local\packages\PowerShell"

REM --- NOPAUSE = never wait for a key: -NoPause among the arguments, or SYSTEM
REM     (a startup script or a task, where no person could press one).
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

REM --- 64-bit Windows PowerShell, also when this file runs in a 32-bit cmd.exe.
set "PSEXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if defined PROCESSOR_ARCHITEW6432 set "PSEXE=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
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
REM     does the work (and waits as the header says), and this one waits until
REM     it ends, then passes its exit code back without waiting again. An
REM     elevated window does not see this user's mapped drives, so a path on
REM     one is handed over as its \\server\share path.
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
REM The PowerShell line ends with the elevated window's exit code, or with 1223
REM (ERROR_CANCELLED, what Windows reports when its prompt is declined) when no
REM elevated window was started. An elevated run that itself ends with 1223 is
REM taken for a refusal too; the script's codes are 0, 1, 3010, 1641 and
REM msiexec's, and Microsoft's list of msiexec error codes does not name 1223
REM (though it allows any Windows error code). When Windows gives no handle to
REM the new window, or its exit code cannot be read, the line says so and ends
REM with 1. (Start-Process does the waiting itself, so the line calls no
REM method of a process object, which PowerShell's Constrained Language mode
REM does not allow.)
"%PSEXE%" -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "try { $p = $env:PS7_SELF; if ($p -match '^([A-Za-z]):\\') { $r = (Get-PSDrive -Name $Matches[1] -ErrorAction SilentlyContinue).DisplayRoot; if ($r -like '\\*') { $p = $r.TrimEnd('\') + $p.Substring(2) } }; $e = Start-Process -FilePath $p -ArgumentList '/elevated' -Verb RunAs -Wait -PassThru -ErrorAction Stop } catch { Write-Host ('[ERROR] ' + $_.Exception.Message); exit 1223 }; if (-not $e) { Write-Host '[WARN] Windows started the elevated window without a handle to it, so this window cannot wait for it. Its result is in that window and in the audit log.'; exit 1 }; $c = $null; try { $c = $e.ExitCode } catch { }; if ($null -eq $c) { Write-Host '[WARN] The exit code of the elevated window could not be read. Its result is in that window and in the audit log.'; exit 1 }; exit $c"
set "RC=%ERRORLEVEL%"
if "%RC%"=="1223" goto :noelevation
echo [INFO] The elevated window has ended, with exit code %RC%.
exit /b %RC%
:noelevation
set "RC=1"
echo [ERROR] No administrator rights. Right-click Install-PowerShell7.cmd and
echo         choose Run as administrator, or run it from an elevated cmd.exe.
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
REM --- Success (0) keeps a window of its own open for up to 60 seconds (see
REM     :success) and ends at once otherwise. 3010 and 1641 (installed; a
REM     restart is needed) say so, and wait for a key in a window started
REM     without arguments (a double-click, or its elevated window), unless
REM     NOPAUSE. Anything else waits for a key, unless NOPAUSE. The exit code
REM     goes back as is.
if "%RC%"=="0" goto :success
if "%RC%"=="3010" goto :restart
if "%RC%"=="1641" goto :restart
if defined NOPAUSE exit /b %RC%
echo [ERROR] Install-PowerShell7 did not succeed (exit code %RC%). Read the
echo         messages above before this window closes.
goto :wait
:restart
echo [WARN] PowerShell 7 is installed. Restart Windows to finish the
echo        installation.
if defined NOPAUSE exit /b %RC%
if defined HASARGS if not defined ELEVATEDRUN exit /b %RC%
:wait
pause
exit /b %RC%

:success
REM --- A window of its own: the elevated window this file opened (/elevated),
REM     or a double-click, that is a cmd.exe that Explorer started to run this
REM     file (cmd.exe /c and its path) without arguments. The PowerShell line
REM     reads that from the process table and ends with 0 only then; when the
REM     table cannot be read, the window is not taken for one of its own.
REM     Started any other way (typed in a console, from a script, by a
REM     scheduled task or by Group Policy) it ends at once.
if defined NOPAUSE exit /b %RC%
if defined ELEVATEDRUN goto :linger
if defined HASARGS exit /b %RC%
"%PSEXE%" -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "try { function P($i) { Get-CimInstance -ClassName Win32_Process -Filter ('ProcessId=' + $i) -ErrorAction Stop }; $c = P (P $PID).ParentProcessId; $x = P $c.ParentProcessId; $l = ([string]$c.CommandLine).ToLowerInvariant(); if ([string]$c.Name -eq 'cmd.exe' -and [string]$x.Name -eq 'explorer.exe' -and $x.CreationDate -and $c.CreationDate -and $x.CreationDate -lt $c.CreationDate -and $l -match '\s/c\s' -and $env:PS7_SELF -and $l.Contains(([string]$env:PS7_SELF).ToLowerInvariant())) { exit 0 } } catch { }; exit 1"
if not "%ERRORLEVEL%"=="0" exit /b %RC%
:linger
echo [INFO] Finished. This window closes in 60 seconds, or at once when you
echo        press a key.
REM timeout ends at once, with an error, when its input is redirected: that
REM error is not shown, and nothing waits.
timeout /t 60 >nul 2>&1
exit /b %RC%
