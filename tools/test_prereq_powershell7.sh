#!/bin/bash
# Offline tests of Prerequisites/Install-PowerShell7.ps1. Five parts, written into a temporary
# folder and run there in turn:
#   1. its pure functions (hash file, release choice, pre-staged MSI, retry, wrapping), loaded
#      from its syntax tree;
#   2. the main flow, in a simulation copy of the script: the real file with stand-ins inserted
#      for the functions that reach the network, the registry, msiexec, Authenticode and the
#      process table (make_sim.py below); nothing in it contacts a host or changes the system;
#   3. the command line (stray words, a quoted folder that ends in a backslash) and how a failed
#      run ends (the installed version read again);
#   4. the refusal inside an SSH session, and what still runs there (-CheckOnly);
#   5. the launcher Install-PowerShell7.cmd: its batch code as text (CRLF, ASCII, version, how
#      its variables start), what it does once its arguments are read, run by a small
#      interpreter of the statements used there for each way to start it (it waits only in a
#      window of its own: up to 60 seconds after a success, for a key after a failure or a
#      restart code; the exit code of the elevated window passed back), the two PowerShell
#      lines it runs, against stand-ins, and the words of its header and of -Help.
# Each case starts the simulation copy in a new pwsh. TMPDIR is a folder inside the temporary
# folder, and SSH_CONNECTION and SSH_CLIENT are cleared, so a run of this suite over SSH sees
# the same results. Needs pwsh, python3 and bash; contacts no host.
#   bash tools/test_prereq_powershell7.sh
# Prints PASS <name> / FAIL <name>: <why> per case, then ALL TESTS PASSED or TESTS FAILED (exit 0/1).
set -u
REPO="${FLEET_REPO:-$(cd "$(dirname "$0")/.." && pwd)}"
SRC="$REPO/Prerequisites/Install-PowerShell7.ps1"
[ -f "$SRC" ] || { echo "FAIL load: $SRC not found"; echo "TESTS FAILED"; exit 1; }
T="$(mktemp -d)" || { echo "FAIL load: no temporary folder"; echo "TESTS FAILED"; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/tmp"; TMPDIR="$T/tmp"; export TMPDIR
unset SSH_CONNECTION SSH_CLIENT

# ---------------------------------------------------------------------- make_sim.py
cat > "$T/make_sim.py" <<'PS7_MAKE_SIM'
# Builds a simulation copy of Install-PowerShell7.ps1: the real file, with stand-ins for the
# Windows-only and network functions inserted just before the main body. Nothing in the copy
# contacts a host or changes the system; msiexec, downloads and signatures are simulated.
import sys, re
src, dst = sys.argv[1], sys.argv[2]
s = open(src).read()
marker = '# ====================================================================== main\n'
assert s.count(marker) == 1
mocks = r'''
# ---- SIMULATION STAND-INS (test copy only)
$script:SimCalls = 0
function Get-WindowsArch { 'x64' }
function Wait-ForNetwork { param([int]$TimeoutSeconds) $true }
function Get-InstalledPwsh { param([string]$Exe)
    $script:SimCalls++
    $v = $env:SIM_BEFORE; if ($script:SimCalls -gt 1) { $v = $env:SIM_AFTER }
    if ($v) { return [version]$v }; return $null }
function Resolve-Release { param([string]$Arch)
    if ($env:SIM_LOOKUP -eq 'throw') { throw (New-Object System.Net.WebException "The remote name could not be resolved: 'api.github.com'.") }
    if ($env:SIM_LOOKUP -eq 'none') { return $null }
    $h = $env:SIM_SHA; if ($env:SIM_LOOKUP -eq 'nohash') { $h = $null }
    [pscustomobject]@{ Version = [version]'7.5.4'; Tag = 'v7.5.4'; MsiName = "PowerShell-7.5.4-win-$Arch.msi"
        MsiUrl = 'https://example.invalid/PowerShell-7.5.4-win-x64.msi'; Sha256 = $h; HashSource = 'the hashes.sha256 of v7.5.4'; NewestStable = [version]'7.5.4' } }
function Save-WebFile { param([string]$Url, [string]$Path, [long]$MinBytes = 0)
    [IO.File]::WriteAllText($Path, ('FAKE-MSI-' * 1000)) }
function Test-MsiSignature { param([string]$Path) if ($env:SIM_SIG) { return $env:SIM_SIG }; return $null }
function Invoke-MsiInstall { param([string[]]$Arguments) $script:SimArgs = $Arguments; return [int]$env:SIM_RC }
function Test-PwshStarts { param([string]$Exe) if ($env:SIM_AFTER) { return $env:SIM_AFTER }; return $null }
# the process table: SIM_PROC picks the parent chain of this run
function Get-ProcessTable {
    $now = Get-Date
    function P([int]$Id, [int]$Parent, [string]$Name, [int]$AgeMin) { [pscustomobject]@{ ProcessId = [uint32]$Id; ParentProcessId = [uint32]$Parent; Name = $Name; CreationDate = $now.AddMinutes(-$AgeMin) } }
    switch ($env:SIM_PROC) {
        'fail'     { throw (New-Object System.UnauthorizedAccessException 'Access denied') }
        'sshd'     { return @((P $PID 2000 'powershell.exe' 1), (P 2000 1500 'powershell.exe' 2), (P 1500 1000 'sshd-session.exe' 3), (P 1000 700 'sshd.exe' 90), (P 700 4 'services.exe' 100)) }
        'sshd-old' { return @((P $PID 2000 'powershell.exe' 1), (P 2000 1500 'cmd.exe' 2), (P 1500 1000 'sshd.exe' 3), (P 1000 700 'sshd.exe' 90)) }
        'reused'   { return @((P $PID 2000 'powershell.exe' 1), (P 2000 1500 'cmd.exe' 5), (P 1500 1000 'sshd.exe' 2)) }
        'cycle'    { return @((P $PID 2000 'powershell.exe' 1), (P 2000 3000 'cmd.exe' 2), (P 3000 2000 'cmd.exe' 3)) }
        default    { return @((P $PID 2000 'powershell.exe' 1), (P 2000 1000 'cmd.exe' 2), (P 1000 4 'explorer.exe' 60)) }
    } }
'''
s = s.replace(marker, mocks + marker)
s = s.replace('$onWindows = ($PSVersionTable.PSEdition -ne \'Core\') -or $IsWindows', '$onWindows = $true')
old_admin = re.search(r'\$isAdmin = \$false\ntry \{ \$isAdmin = .*\n', s)
assert old_admin
s = s.replace(old_admin.group(0), "$isAdmin = ($env:SIM_ADMIN -eq '1')\n")
open(dst, 'w').write(s)
PS7_MAKE_SIM

# ---------------------------------------------------------------------- test-functions.ps1
cat > "$T/test-functions.ps1" <<'PS7_FUNCTIONS'
# Offline tests for the pure functions of Install-PowerShell7.ps1. Loads only the function
# definitions from the syntax tree, so the main body (and anything Windows-only) never runs.
# No network: nothing here calls a function that makes a web request.
param([string]$Script)
$ErrorActionPreference = 'Stop'
$t = $null; $e = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Script, [ref]$t, [ref]$e)
foreach ($fn in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
    . ([scriptblock]::Create($fn.Extent.Text))
}
$script:UiWidth = 78; $script:RunLog = $null; $env:NO_COLOR = '1'
$MaxAttempts = 3; $RetryDelaySeconds = 0
Initialize-UiStyle
$pass = 0; $fail = 0
function Check { param([string]$Name, $Got, $Want)
    if ("$Got" -ceq "$Want") { $script:pass++; "PASS $Name" } else { $script:fail++; "FAIL ${Name}: got '$Got', want '$Want'" } }

# ---- Get-PublishedHash
$h1 = 'A' * 64; $h2 = 'b' * 64; $h3 = 'C' * 64; $h4 = 'd' * 64
$text = ([char]0xFEFF) + "$h3 *PowerShell-7.5.4-win-x64.msix`r`n$h1 *PowerShell-7.5.4-win-x64.msi`r`n$h2  PowerShell-7.5.4-win-arm64.msi`r`nPowerShell-7.5.4-win-x86.msi $h4`r`n"
Check 'hash: exact .msi name, not the .msix line before it' (Get-PublishedHash -Text $text -FileName 'PowerShell-7.5.4-win-x64.msi') $h1
Check 'hash: two-space form, returned in capitals' (Get-PublishedHash -Text $text -FileName 'PowerShell-7.5.4-win-arm64.msi') $h2.ToUpper()
Check 'hash: name-first form' (Get-PublishedHash -Text $text -FileName 'PowerShell-7.5.4-win-x86.msi') $h4.ToUpper()
Check 'hash: name matched case-insensitively' (Get-PublishedHash -Text $text -FileName 'powershell-7.5.4-WIN-x64.msi') $h1
Check 'hash: file not listed' ([string](Get-PublishedHash -Text $text -FileName 'PowerShell-7.5.3-win-x64.msi')) ''
Check 'hash: BOM on the first line' (Get-PublishedHash -Text (([char]0xFEFF) + "$h1 PowerShell-7.5.4-win-x64.msi") -FileName 'PowerShell-7.5.4-win-x64.msi') $h1
Check 'hash: short hex is not a hash' ([string](Get-PublishedHash -Text 'ABCDEF PowerShell-7.5.4-win-x64.msi' -FileName 'PowerShell-7.5.4-win-x64.msi')) ''

# ---- ConvertFrom-ReleaseUrl
Check 'tag url' (ConvertFrom-ReleaseUrl 'https://github.com/PowerShell/PowerShell/releases/tag/v7.5.4') '7.5.4'
Check 'tag url, trailing slash' (ConvertFrom-ReleaseUrl 'https://github.com/PowerShell/PowerShell/releases/tag/v7.10.0/') '7.10.0'
Check 'tag url, query' (ConvertFrom-ReleaseUrl '/PowerShell/PowerShell/releases/tag/v7.4.6?x=1') '7.4.6'
Check 'preview tag is no match' ([string](ConvertFrom-ReleaseUrl 'https://github.com/PowerShell/PowerShell/releases/tag/v7.6.0-preview.5')) ''
Check 'latest url is no match' ([string](ConvertFrom-ReleaseUrl 'https://github.com/PowerShell/PowerShell/releases/latest')) ''

# ---- Select-MsiRelease (shape of the GitHub API, parsed from JSON as the script does)
$json = @'
[
 {"tag_name":"v7.7.0","draft":false,"prerelease":false,"assets":[{"name":"PowerShell-7.7.0-win-x64.msix","browser_download_url":"u770x"},{"name":"hashes.sha256","browser_download_url":"h770"}]},
 {"tag_name":"v7.8.0-preview.1","draft":false,"prerelease":true,"assets":[{"name":"PowerShell-7.8.0-preview.1-win-x64.msi","browser_download_url":"p"}]},
 {"tag_name":"v7.9.0","draft":true,"prerelease":false,"assets":[{"name":"PowerShell-7.9.0-win-x64.msi","browser_download_url":"d"}]},
 {"tag_name":"v7.4.13","draft":false,"prerelease":false,"assets":[{"name":"PowerShell-7.4.13-win-x64.msi","browser_download_url":"u7413"}]},
 {"tag_name":"v7.6.2","draft":false,"prerelease":false,"assets":[{"name":"PowerShell-7.6.2-win-x64.msi","browser_download_url":"u762","digest":"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"},{"name":"PowerShell-7.6.2-win-arm64.msi","browser_download_url":"u762a"},{"name":"hashes.sha256","browser_download_url":"h762"}]}
]
'@
$list = ConvertFrom-Json -InputObject $json
$r = Select-MsiRelease -Releases $list -Arch 'x64'
Check 'release: highest stable with an x64 MSI (skips MSIX-only, preview, draft; 7.6.2 beats a later-listed 7.4.13)' $r.Pick.Tag 'v7.6.2'
Check 'release: newest stable overall is reported' $r.NewestStable '7.7.0'
Check 'release: MSI address' $r.Pick.MsiUrl 'u762'
Check 'release: hashes.sha256 address from the same release' $r.Pick.HashUrl 'h762'
Check 'release: GitHub digest in capitals' $r.Pick.Digest ('0123456789abcdef' * 4).ToUpper()
Check 'release: arm64' (Select-MsiRelease -Releases $list -Arch 'arm64').Pick.MsiName 'PowerShell-7.6.2-win-arm64.msi'
Check 'release: x86 has none' ([string](Select-MsiRelease -Releases $list -Arch 'x86').Pick) ''
# Issue 13: Get-ReleaseFromApi collects the pages in a List[object]; under Windows PowerShell 5.1
# @() around that List threw "Argument types do not match". PowerShell 7 does not throw, so the
# List is passed here as it is, and the source is checked for the pattern below.
$gl = New-Object System.Collections.Generic.List[object]
foreach ($o in $list) { $gl.Add($o) }
$r = Select-MsiRelease -Releases $gl -Arch 'x64'
Check 'release: List[object] of ConvertFrom-Json objects, pick' $r.Pick.Tag 'v7.6.2'
Check 'release: List[object] of ConvertFrom-Json objects, newest stable' $r.NewestStable '7.7.0'
Check 'release: plain array from List.ToArray()' (Select-MsiRelease -Releases $gl.ToArray() -Arch 'x64').Pick.Tag 'v7.6.2'
$r = Select-MsiRelease -Releases (New-Object System.Collections.Generic.List[object]) -Arch 'x64'
Check 'release: empty List[object] gives no pick' ([string]$r.Pick) ''
Check 'release: empty List[object] gives no newest' ([string]$r.NewestStable) ''
$r = Select-MsiRelease -Releases $null -Arch 'x64'
Check 'release: $null gives no pick' ([string]$r.Pick) ''
Check 'release: one release object (not a list)' (Select-MsiRelease -Releases @($list)[4] -Arch 'x64').Pick.Tag 'v7.6.2'
# Get-ReleaseFromApi over three pages, with a stand-in for Get-WebText (no network): two full
# pages of MSIX-only releases and previews, then the page above. All pages are read.
$fill1 = @(1..10 | ForEach-Object { '{"tag_name":"v7.7.' + $_ + '","draft":false,"prerelease":false,"assets":[{"name":"PowerShell-7.7.' + $_ + '-win-x64.msix","browser_download_url":"m"}]}' }) -join ','
$fill2 = @(1..10 | ForEach-Object { '{"tag_name":"v7.8.0-preview.' + $_ + '","draft":false,"prerelease":true,"assets":[{"name":"PowerShell-7.8.0-preview.' + $_ + '-win-x64.msi","browser_download_url":"p"}]}' }) -join ','
$script:Pages = @{ 1 = "[$fill1]"; 2 = "[$fill2]"; 3 = $json }
$script:PagesAsked = 0
function Get-WebText { param([string]$Url, [string]$Description, [string]$Accept)
    $script:PagesAsked++
    if ($Url -notmatch '[?&]page=(\d+)') { throw "unexpected address $Url" }
    $script:Pages[[int]$Matches[1]] }
$r = Get-ReleaseFromApi -Arch 'x64'
Check 'api: three pages read' $script:PagesAsked '3'
Check 'api: pick across pages (List handed on as an array)' $r.Pick.Tag 'v7.6.2'
Check 'api: newest stable across pages' $r.NewestStable '7.7.10'
$script:Pages = @{ 1 = '[]' }; $script:PagesAsked = 0
$r = Get-ReleaseFromApi -Arch 'x64'
Check 'api: empty first page gives no pick' ([string]$r.Pick) ''
$srcText = [IO.File]::ReadAllText($Script)
Check 'source: no @() around the releases List' ([bool]($srcText -match '@\(\$Releases\)')) 'False'
Check 'source: Get-ReleaseFromApi passes $all.ToArray()' ([bool]($srcText -match 'Select-MsiRelease -Releases \$all\.ToArray\(\)')) 'True'

# ---- Find-StagedMsi (empty placeholder files in a temporary folder)
$d = Join-Path ([IO.Path]::GetTempPath()) ('ps7test-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $d
foreach ($n in 'PowerShell-7.9.0-win-x64.msi','PowerShell-7.10.0-win-x64.msi','PowerShell-7.11.0-preview.1-win-x64.msi','PowerShell-7.12.0-win-arm64.msi','other.msi','PowerShell-7.13.0-win-x64.msix') { $null = New-Item -ItemType File -Path (Join-Path $d $n) }
try {
    Check 'staged: folder, 7.10 beats 7.9, preview/msix/other arch ignored' (Find-StagedMsi -Source $d -Arch 'x64').Name 'PowerShell-7.10.0-win-x64.msi'
    Check 'staged: version parsed' (Find-StagedMsi -Source $d -Arch 'x64').Version '7.10.0'
    Check 'staged: arm64 in the same folder' (Find-StagedMsi -Source $d -Arch 'arm64').Name 'PowerShell-7.12.0-win-arm64.msi'
    Check 'staged: file given directly' (Find-StagedMsi -Source (Join-Path $d 'PowerShell-7.9.0-win-x64.msi') -Arch 'x64').Version '7.9.0'
    $x = Find-StagedMsi -Source (Join-Path $d 'other.msi') -Arch 'x64'
    Check 'staged: file with a non-standard name is refused' ([string]$x) ''
    Check 'staged: ...and the reason is kept' ([bool]($script:StagedProblem -match 'is not named PowerShell-<version>-win-x64.msi')) 'True'
    Check 'staged: file for another processor is refused' ([string](Find-StagedMsi -Source (Join-Path $d 'PowerShell-7.12.0-win-arm64.msi') -Arch 'x64')) ''
    Check 'staged: missing path' ([string](Find-StagedMsi -Source (Join-Path $d 'nope') -Arch 'x64')) ''
} finally { Remove-Item -LiteralPath $d -Recurse -Force }

# ---- Invoke-WithRetry and Get-ErrorText (no network: the actions fail on purpose)
$script:calls = 0
$v = Invoke-WithRetry -Description 'test' -Action { $script:calls++; if ($script:calls -lt 3) { throw 'transient' }; 'ok' } 6>$null
Check 'retry: succeeds on the third try' "$v/$($script:calls)" 'ok/3'
$script:calls = 0; $threw = $false
try { $null = Invoke-WithRetry -Description 'test' -Action { $script:calls++; throw 'always' } 6>$null } catch { $threw = $true }
Check 'retry: gives up after -MaxAttempts and rethrows' "$threw/$($script:calls)" 'True/3'
$we = New-Object System.Net.WebException 'The remote name could not be resolved: ''github.com''.'
$mie = New-Object System.Management.Automation.MethodInvocationException -ArgumentList 'Exception calling "DownloadString" with "1" argument(s)', $we
Check 'error text: the WebException inside, without the final period' (Get-ErrorText $mie) 'The remote name could not be resolved: ''github.com'''
Check 'http status: none without a response' (Get-HttpStatus $mie) '0'

# ---- wrapping
$lines = @(Get-HangingLines -Prefix '[12:00:00] [INFO ] ' -Text (('word ' * 40).Trim()))
Check 'say: wrapped lines fit 78 columns' ([bool](@($lines | Where-Object { $_.Length -gt 78 }).Count -eq 0)) 'True'
Check 'say: continuation lines hang under the message' ([bool]($lines[1].StartsWith(' ' * 19) -and -not $lines[1].StartsWith(' ' * 20))) 'True'

if ($fail) { exit 1 }
PS7_FUNCTIONS

# ---------------------------------------------------------------------- run_sim.sh
cat > "$T/run_sim.sh" <<'PS7_MAIN_FLOW'
#!/bin/bash
# Runs the simulation copy through the main-flow cases. Offline: the stand-ins replace every
# function that would reach the network, the registry, msiexec or Authenticode.
set -u
T="$(cd "$(dirname "$0")" && pwd)"
SRC="$1"
SIM="$T/sim/Install-PowerShell7.sim.ps1"
mkdir -p "$T/sim/logs" "$T/sim/staged-ok" "$T/sim/staged-bad" "$T/sim/staged-nohash" "$T/sim/staged-empty"
python3 -I "$T/make_sim.py" "$SRC" "$SIM" || exit 1
# a fake package: the download stand-in writes the same bytes
python3 -I -c "open('$T/sim/fake.msi','w').write('FAKE-MSI-' * 1000)"
SHA=$(python3 -I -c "import hashlib; print(hashlib.sha256(open('$T/sim/fake.msi','rb').read()).hexdigest().upper())")
for d in staged-ok staged-bad staged-nohash; do cp "$T/sim/fake.msi" "$T/sim/$d/PowerShell-7.5.4-win-x64.msi"; done
printf '%s *PowerShell-7.5.4-win-x64.msix\n%s *PowerShell-7.5.4-win-x64.msi\n' "$(printf 'E%.0s' {1..64})" "$SHA" > "$T/sim/staged-ok/hashes.sha256"
printf '%s *PowerShell-7.5.4-win-x64.msi\n' "$(printf 'F%.0s' {1..64})" > "$T/sim/staged-bad/hashes.sha256"
pass=0; fail=0
run() { # name, want-exit, want-text, then KEY=VALUE... -- args...
  local name="$1" want="$2" text="$3"; shift 3
  local envs=(ProgramFiles="$T/sim/pf" SIM_ADMIN=1 SIM_RC=0 SIM_SHA="$SHA" SIM_LOOKUP=ok SIM_BEFORE= SIM_AFTER= SIM_SIG=)
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
  [ "$#" -gt 0 ] && shift
  out=$(env "${envs[@]}" NO_COLOR=1 COMPUTERNAME=SIMHOST pwsh -NoLogo -NoProfile -File "$SIM" -LogRoot "$T/sim/logs" -RetryDelaySeconds 0 "$@" 2>&1); rc=$?
  if [ "$rc" = "$((want % 256))" ] && printf '%s' "$out" | tr '\n' ' ' | tr -s ' ' | grep -qF -- "$text"; then pass=$((pass+1)); echo "PASS $name (exit $rc)"
  else fail=$((fail+1)); echo "FAIL $name: exit $rc (want $want), text '$text'"; printf '%s\n' "$out" | sed 's/^/    /'; fi
}
run 'current version: nothing to do'           0    'is installed and current. Nothing to do.'      SIM_BEFORE=7.5.4
run 'newer installed: nothing to do'           0    'newer than the package (7.5.4)'                SIM_BEFORE=7.6.0
run 'current + -EnablePSRemoting: note'        0    '[note] -EnablePSRemoting changed nothing'      SIM_BEFORE=7.5.4 -- -EnablePSRemoting
run 'check only: update available'             0    'Update available: PowerShell 7.4.6 -> 7.5.4'   SIM_ADMIN=0 SIM_BEFORE=7.4.6 -- -CheckOnly
run 'check only: not installed'                0    '7.5.4 would be'                                SIM_ADMIN=0 -- -CheckOnly
run 'install without elevation: refused'       1    'Installing needs an elevated session'          SIM_ADMIN=0
run 'download install: verified, installed'    0    'Result: installed PowerShell 7.5.4, from PowerShell-7.5.4-win-x64.msi (downloaded from GitHub; SHA-256 and signature checked)' SIM_AFTER=7.5.4
run 'download without published hash: closed'  1    'so it is not downloaded or installed'          SIM_LOOKUP=nohash
run 'download hash mismatch: refused'          1    'SHA-256 MISMATCH'                              SIM_SHA=0000000000000000000000000000000000000000000000000000000000000000
run 'staged + hashes, 3010: restart pending'   3010 'Restart Windows to finish the installation.'   SIM_BEFORE=7.4.6 SIM_AFTER=7.4.6 SIM_RC=3010 -- -MsiSource "$T/sim/staged-ok"
run 'staged + hashes: .msix line not used'     0    'SHA-256 matches'                               SIM_BEFORE=7.4.6 SIM_AFTER=7.5.4 -- -MsiSource "$T/sim/staged-ok"
run 'staged, wrong hash: refused'              1    'SHA-256 MISMATCH'                              -- -MsiSource "$T/sim/staged-bad/"
run 'staged, no hashes file: note, installs'   0    'only its Microsoft signature is checked'       SIM_AFTER=7.5.4 -- -MsiSource "$T/sim/staged-nohash"
run 'staged folder empty: falls back'          0    'is not used: it holds no PowerShell-<version>-win-x64.msi. Downloading instead.' SIM_AFTER=7.5.4 -- -MsiSource "$T/sim/staged-empty"
run 'staged path missing: falls back'          0    'that path does not exist'                      SIM_AFTER=7.5.4 -- -MsiSource "$T/sim/nope"
run 'quoted folder with trailing quote'        0    'SHA-256 matches'                               SIM_AFTER=7.5.4 -- -MsiSource "$T/sim/staged-ok\""
run 'msiexec 1603: its code, log named'        1603 'msiexec returned 1603. Details:'               SIM_RC=1603
run 'msiexec 1618: busy message'               1618 'stayed busy with another installation (1618)'  SIM_RC=1618
run 'signature bad: refused'                   1    'Refusing to install PowerShell-7.5.4-win-x64.msi: its signature is NotSigned' SIM_SIG='its signature is NotSigned: none'
run 'lookup fails: offline hint'               1    'The release lookup failed: The remote name could not be resolved' SIM_LOOKUP=throw
run 'no release found'                         1    'No stable PowerShell 7 release with an MSI for win-x64 was found' SIM_LOOKUP=none
run 'success code but pwsh missing: error'     1    'msiexec reported success, but'                 SIM_RC=0
run 'check only + -NoPause (for the launcher)' 0   'Update available: PowerShell 7.4.6 -> 7.5.4'   SIM_ADMIN=0 SIM_BEFORE=7.4.6 -- -CheckOnly -NoPause
run 'remoting and MU switches reach msiexec'   0    'ENABLE_PSREMOTING=1 USE_MU=0 ENABLE_MU=0'      SIM_AFTER=7.5.4 -- -EnablePSRemoting -NoMicrosoftUpdate
[ "$fail" = 0 ]
PS7_MAIN_FLOW

# ---------------------------------------------------------------------- fix_cases.sh
cat > "$T/fix_cases.sh" <<'PS7_COMMAND_LINE'
#!/bin/bash
# Cases for the command line (stray words, quoted paths) and for how a failed run ends, run against the
# simulation copy that run_sim.sh builds (stand-ins for msiexec, downloads, signatures and the
# registry; nothing here contacts a host or changes the system).
set -u
T="$(cd "$(dirname "$0")" && pwd)"
SIM="$T/sim/Install-PowerShell7.sim.ps1"
[ -f "$SIM" ] || { echo "run run_sim.sh first"; exit 1; }
W="$T/cases"; mkdir -p "$W/logs" "$W/pf"
SHA=$(python3 -I -c "import hashlib; print(hashlib.sha256(('FAKE-MSI-' * 1000).encode()).hexdigest().upper())")
AUD="$W/logs/Install-PowerShell7-audit.log"
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; printf '%s\n' "$OUT" | sed 's/^/    /' | tail -25; }
# sim NAME KEY=VALUE... -- args...   -> sets OUT (all output), RC, FIRST, LAST (non-empty lines, wrapped lines joined)
sim() {
  local envs=(ProgramFiles="$W/pf" SIM_ADMIN=1 SIM_RC=0 SIM_SHA="$SHA" SIM_LOOKUP=ok SIM_BEFORE= SIM_AFTER= SIM_SIG=)
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
  [ "$#" -gt 0 ] && shift
  OUT=$(env "${envs[@]}" NO_COLOR=1 COMPUTERNAME=SIMHOST pwsh -NoLogo -NoProfile -File "$SIM" -RetryDelaySeconds 0 "$@" 2>&1); RC=$?
  FLAT=$(printf '%s\n' "$OUT" | python3 -I -c "
import sys, re
out, cur = [], None
for l in sys.stdin.read().splitlines():
    if not l.strip(): continue
    if l.startswith(' ' * 19) and cur is not None and re.match(r'^\[\d\d:\d\d:\d\d\] ', cur): cur += ' ' + l.strip(); continue
    if cur is not None: out.append(cur)
    cur = l
if cur is not None: out.append(cur)
print('\n'.join(out))")
  FIRST=$(printf '%s\n' "$FLAT" | head -1); LAST=$(printf '%s\n' "$FLAT" | tail -1)
}
has()   { printf '%s' "$FLAT" | grep -qF -- "$1"; }
entries() { [ -f "$AUD" ] && grep -c '^time=' "$AUD" || echo 0; }
lastaudit() { tail -1 "$AUD" | tr ' ' '\n' | grep -E "^$1=" | cut -d= -f2-; }
NOTICE='UNSUPPORTED - provided "AS IS", NO WARRANTY.'

for w in '/?' '/HELP'; do
  sim SIM_BEFORE=7.4.6 SIM_AFTER=7.5.4 -- "$w" -LogRoot "$W/logs"
  if [ "$RC" = 0 ] && has 'LEGAL DISCLAIMER' && has ' EXAMPLES ' && ! has 'Result:' && [[ "$FIRST" == *"$NOTICE"* ]]; then ok "'$w' alone shows the help, installs nothing"; else bad "'$w' alone"; fi
done
n0=$(entries); f0=$(ls "$W/logs" | wc -l | tr -d ' ')
for w in 'checkonly' '/CheckOnly' '-CheckOnyl' 'help'; do
  sim SIM_BEFORE=7.4.6 SIM_AFTER=7.5.4 -- "$w" -LogRoot "$W/logs"
  if [ "$RC" = 1 ] && has "Not a parameter of this script: $w." && ! has 'Result:' && ! has 'Downloading' && [[ "$FIRST" == *"$NOTICE"* ]] && [[ "$LAST" == *"Nothing was changed."* ]]; then ok "'$w': refused after the notice, exit 1"; else bad "'$w'"; fi
done
sim SIM_BEFORE=7.4.6 -- '/?' extra -LogRoot "$W/logs"
[ "$RC" = 1 ] && has 'Not a parameter of this script: /? extra.' && ok "'/? extra': refused (help only for /? alone)" || bad "'/? extra'"
sim SIM_BEFORE=7.4.6 SIM_AFTER=7.5.4 -- '' -LogRoot "$W/logs"
[ "$RC" = 1 ] && has 'Not a parameter of this script: (an empty argument).' && ! has 'Result:' && ok "one empty argument: refused (the old binding refused it as an empty -MsiSource)" || bad "empty argument"
sim SIM_BEFORE=7.4.6 -- '/?' -CheckOnly -LogRoot "$W/logs"
[ "$RC" = 0 ] && has 'LEGAL DISCLAIMER' && ! has 'Update available' && ok "'/? -CheckOnly': help, nothing else" || bad "'/? -CheckOnly'"
n1=$(entries); f1=$(ls "$W/logs" | wc -l | tr -d ' ')
[ "$n0" = "$n1" ] && [ "$f0" = "$f1" ] && ok "refusals open no log: audit entries $n0 -> $n1, files in log folder $f0 -> $f1" || bad "refusals wrote logs ($n0 -> $n1 entries, $f0 -> $f1 files)"
mkdir -p "$W/sp"
sim SIM_ADMIN=0 SIM_BEFORE=7.4.6 -- -CheckOnly -AuditLog "$W/sp/IT" 'Logs/a.log' -LogRoot "$W/logs"
[ "$RC" = 1 ] && has 'Not a parameter of this script: Logs/a.log.' && [ -z "$(ls -A "$W/sp")" ] && ok "unquoted path with a space: refused, no stray file" || bad "unquoted path with a space"
sim SIM_ADMIN=0 SIM_BEFORE=7.4.6 SIM_AFTER=7.4.6 -- -MsiSource "$T/sim/staged-ok" -CheckOnly -LogRoot "$W/logs"
[ "$RC" = 0 ] && has 'Pre-staged package:' && has 'Update available: PowerShell 7.4.6 -> 7.5.4' && ok "named -MsiSource and -CheckOnly still bind" || bad "named parameters"
sim SIM_ADMIN=0 -- -Check -LogRoot "$W/logs"
[ "$RC" = 0 ] && has 'would be. Run this again without -CheckOnly' && ok "a unique prefix (-Check) still binds" || bad "prefix"

mkdir -p "$W/f2"
sim SIM_ADMIN=0 SIM_BEFORE=7.4.6 -- -CheckOnly -LogRoot "$W/logs" -AuditLog "$W/f2/Logs\"" -ErrorLog "$W/f2/Logs\"" -NetworkWaitSeconds 99999
sim SIM_ADMIN=0 SIM_BEFORE=7.4.6 -- -CheckOnly -LogRoot "$W/logs" -AuditLog "$W/f2/Logs\"" -ErrorLog "$W/f2/Logs\""
if [ -d "$W/f2/Logs" ] && [ "$(grep -c '^time=' "$W/f2/Logs/Install-PowerShell7-audit.log")" = 2 ] && [ "$(grep -c '^# Install-PowerShell7.ps1 audit log - append only' "$W/f2/Logs/Install-PowerShell7-audit.log")" = 1 ] \
   && grep -q '^# Install-PowerShell7.ps1 error log' "$W/f2/Logs/Install-PowerShell7-errors.log" && grep -q 'NetworkWaitSeconds must be' "$W/f2/Logs/Install-PowerShell7-errors.log"; then
  ok "-AuditLog/-ErrorLog \"<new folder>\\\": a folder with both default-named logs, audit header once ($(ls "$W/f2/Logs" | tr '\n' ' '))"
else bad "trailing quote: $(ls -la "$W/f2")"; fi
sim SIM_ADMIN=0 SIM_BEFORE=7.4.6 -- -CheckOnly -LogRoot "$W/f2/root\""
[ "$RC" = 0 ] && [ -d "$W/f2/root" ] && ls "$W/f2/root" | grep -q '^Install-PowerShell7_' && ok "-LogRoot with a trailing quote: the folder, with its run log" || bad "-LogRoot"
mkdir -p "$W/f2b"; n0=$(entries)
sim SIM_BEFORE=7.4.6 SIM_AFTER=7.5.4 -- -LogRoot "$W/logs" -AuditLog "$W/f2b/IT Logs\" -CheckOnly"
if [ "$RC" = 1 ] && has '-AuditLog is not a usable path, it holds a quote:' && ! has 'Result:' && ! has 'Downloading' && [ -z "$(ls -A "$W/f2b")" ] && [ "$(entries)" = "$n0" ]; then ok "swallowed -CheckOnly: refused, nothing installed, nothing written"; else bad "swallowed switch"; fi
sim SIM_BEFORE=7.4.6 SIM_AFTER=7.5.4 -- -LogRoot "$W/logs" -MsiSource "$T/sim/staged-ok\" -CheckOnly"
[ "$RC" = 1 ] && has '-MsiSource is not a usable path, it holds a quote:' && ok "swallowed switch after -MsiSource: refused" || bad "-MsiSource"

sim SIM_BEFORE=7.4.6 SIM_AFTER=7.4.6 SIM_RC=1603 -- -LogRoot "$W/logs"
[ "$RC" = 67 ] && [[ "$LAST" == *"[INFO ] Installed now: PowerShell 7.4.6 in "*"(unchanged)." ]] && [ "$(lastaudit after)" = 7.4.6 ] && [ "$(lastaudit stage)" = install ] && ok "1603, rolled back: last line '(unchanged)', after=7.4.6" || bad "1603 rolled back (last: $LAST)"
sim SIM_BEFORE=7.4.6 SIM_AFTER= SIM_RC=1603 -- -LogRoot "$W/logs"
[ "$RC" = 67 ] && [[ "$LAST" == *"[WARN ] Installed now: no PowerShell 7 in "*"(PowerShell 7.4.6 before this run)." ]] && [ "$(lastaudit after)" = none ] && ok "1603, pwsh.exe gone: says so, after=none (was a copied 7.4.6)" || bad "1603 gone (last: $LAST; after=$(lastaudit after))"
sim SIM_BEFORE= SIM_AFTER=7.5.4 SIM_RC=1603 -- -LogRoot "$W/logs"
[[ "$LAST" == *"[WARN ] Installed now: PowerShell 7.5.4 in "*"(none before this run)." ]] && [ "$(lastaudit after)" = 7.5.4 ] && ok "1603, yet a version appeared: says so" || bad "1603 appeared (last: $LAST)"
sim SIM_BEFORE=7.4.6 SIM_AFTER=7.4.6 SIM_RC=1618 -- -LogRoot "$W/logs"
[ "$RC" = 82 ] && [[ "$LAST" == *"Installed now: PowerShell 7.4.6 in "*"(unchanged)." ]] && ok "1618: ends with the version" || bad "1618 (last: $LAST)"
sim SIM_BEFORE=7.4.6 SIM_AFTER=7.4.6 SIM_SHA=0000000000000000000000000000000000000000000000000000000000000000 -- -LogRoot "$W/logs"
[ "$RC" = 1 ] && has 'SHA-256 MISMATCH' && [[ "$LAST" == *"(unchanged)." ]] && [ "$(lastaudit stage)" = verify ] && [ "$(lastaudit after)" = 7.4.6 ] && ok "hash mismatch: ends with the version, after= measured" || bad "mismatch (last: $LAST)"
sim SIM_BEFORE= SIM_AFTER= SIM_RC=0 -- -LogRoot "$W/logs"
[ "$RC" = 1 ] && has 'msiexec reported success, but' && [[ "$LAST" == *"Installed now: no PowerShell 7 in "*"(unchanged)." ]] && ok "verify failure: ends with the version" || bad "verify (last: $LAST)"
sim SIM_ADMIN=0 SIM_BEFORE=7.4.6 SIM_AFTER=7.4.6 SIM_LOOKUP=throw -- -CheckOnly -LogRoot "$W/logs"
[ "$RC" = 1 ] && has 'The release lookup failed' && [[ "$LAST" == *"(unchanged)." ]] && ok "-CheckOnly lookup failure: ends with the version" || bad "lookup (last: $LAST)"
sim SIM_ADMIN=0 SIM_BEFORE=7.4.6 SIM_AFTER=7.4.6 -- -LogRoot "$W/logs"
[ "$RC" = 1 ] && has 'Installing needs an elevated session' && [[ "$LAST" == *"(unchanged)." ]] && ok "not elevated: ends with the version" || bad "precheck (last: $LAST)"
sim SIM_BEFORE=7.4.6 -- -LogRoot "$W/logs" -MaxAttempts 99
[ "$RC" = 1 ] && [[ "$LAST" == *"-MaxAttempts must be from 1 to 20"* ]] && [ -z "$(lastaudit after)" ] && ok "argument error before pwsh.exe is looked at: no state line, no after=" || bad "args (last: $LAST)"
sim SIM_BEFORE=7.4.6 SIM_AFTER=7.4.6 TMPDIR=/nonexistent-ps7-test/ -- -LogRoot "$W/logs"
[ "$RC" = 1 ] && has 'Unexpected error:' && [[ "$LAST" == *"Installed now: PowerShell 7.4.6 in "*"(unchanged)." ]] && [ "$(lastaudit stage)" = unexpected ] && [ "$(lastaudit after)" = 7.4.6 ] && ok "trap (work folder cannot be made): ends with the version" || bad "trap (last: $LAST)"

for a in "-Help" "/?" "checkonly" "-CheckOnly"; do sim SIM_ADMIN=0 -- "$a" -LogRoot "$W/logs"; [[ "$FIRST" == *"$NOTICE"* ]] && ok "notice first: $a" || bad "notice first: $a"; done
[ "$fail" = 0 ]
PS7_COMMAND_LINE

# ---------------------------------------------------------------------- ssh_cases.sh
cat > "$T/ssh_cases.sh" <<'PS7_SSH'
#!/bin/bash
# Cases for the SSH refusal, run against the simulation copy that run_sim.sh builds (stand-ins for
# msiexec, downloads, signatures, the registry and the process table; nothing here contacts a
# host or changes the system).
set -u
T="$(cd "$(dirname "$0")" && pwd)"
SIM="$T/sim/Install-PowerShell7.sim.ps1"
[ -f "$SIM" ] || { echo "run run_sim.sh first"; exit 1; }
W="$T/sshcases"; mkdir -p "$W/logs" "$W/pf"
SHA=$(python3 -I -c "import hashlib; print(hashlib.sha256(('FAKE-MSI-' * 1000).encode()).hexdigest().upper())")
AUD="$W/logs/Install-PowerShell7-audit.log"; ERR="$W/logs/Install-PowerShell7-errors.log"
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; printf '%s\n' "$OUT" | sed 's/^/    /' | tail -25; }
sim() {
  local envs=(ProgramFiles="$W/pf" SIM_ADMIN=1 SIM_RC=0 SIM_SHA="$SHA" SIM_LOOKUP=ok SIM_BEFORE= SIM_AFTER= SIM_SIG= SIM_PROC=)
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
  [ "$#" -gt 0 ] && shift
  OUT=$(env -u SSH_CONNECTION -u SSH_CLIENT "${envs[@]}" NO_COLOR=1 COMPUTERNAME=SIMHOST pwsh -NoLogo -NoProfile -File "$SIM" -RetryDelaySeconds 0 -LogRoot "$W/logs" "$@" 2>&1); RC=$?
  FLAT=$(printf '%s\n' "$OUT" | tr '\n' ' ' | tr -s ' ')
  LAST=$(printf '%s\n' "$OUT" | python3 -I -c "
import sys, re
out, cur = [], None
for l in sys.stdin.read().splitlines():
    if not l.strip(): continue
    if l.startswith(' ' * 19) and cur is not None and re.match(r'^\[\d\d:\d\d:\d\d\] ', cur): cur += ' ' + l.strip(); continue
    if cur is not None: out.append(cur)
    cur = l
if cur is not None: out.append(cur)
print(out[-1] if out else '')")
}
has() { printf '%s' "$FLAT" | grep -qF -- "$1"; }
lastaudit() { tail -1 "$AUD" | tr ' ' '\n' | grep -E "^$1=" | cut -d= -f2-; }
REFUSED='so PowerShell 7 is not installed or updated: replacing PowerShell 7 over SSH can end the session and stop the install half-way, especially when the OpenSSH default shell is pwsh. Run this at the console, by Remote Desktop, or through WinRM (Enter-PSSession or Invoke-Command) instead. -CheckOnly works over SSH. Nothing was changed.'
n=0
for spec in "SSH_CONNECTION=10.9.8.7 51000 10.0.0.9 22|SSH_CONNECTION is set: a session from 10.9.8.7" \
            "SSH_CLIENT=10.9.8.7 51000 22|SSH_CLIENT is set: a session from 10.9.8.7" \
            "SIM_PROC=sshd|its parent process sshd-session.exe (process 1500) is the OpenSSH server" \
            "SIM_PROC=sshd-old|its parent process sshd.exe (process 1500) is the OpenSSH server"; do
  envset="${spec%%|*}"; why="${spec#*|}"; n=$((n+1))
  e0=$( [ -f "$ERR" ] && grep -c 'inside an SSH session' "$ERR" || echo 0 )
  sim "$envset" SIM_BEFORE=7.4.6 SIM_AFTER=7.4.6 --
  e1=$(grep -c 'inside an SSH session' "$ERR")
  if [ "$RC" = 1 ] && has "This run is inside an SSH session ($why), $REFUSED" && ! has 'Downloading' && ! has 'msiexec.exe' && ! has 'Result:' && ! has 'Looking for the newest' && [ -z "$(lastaudit package)" ] \
     && [[ "$LAST" == *"Installed now: PowerShell 7.4.6 in "*"(unchanged)." ]] && [ "$(lastaudit outcome)" = FAILED ] && [ "$(lastaudit stage)" = precheck ] \
     && [ "$((e1 - e0))" = 1 ] && tail -1 "$AUD" | grep -qF "($why)"; then
    ok "SSH $n ($why): exit 1, no lookup, nothing downloaded or run, error and audit lines, installed version said"
  else bad "SSH $n ($envset)"; fi
done
sim "SSH_CONNECTION=10.9.8.7 51000 10.0.0.9 22" SIM_BEFORE= SIM_AFTER= --
[ "$RC" = 1 ] && has 'inside an SSH session' && ! has 'Downloading' && ok "SSH: a first install is refused too" || bad "SSH first install"
sim "SSH_CONNECTION=10.9.8.7 51000 10.0.0.9 22" SIM_BEFORE=7.4.6 SIM_AFTER=7.4.6 -- -MsiSource "$T/sim/staged-ok"
[ "$RC" = 1 ] && has 'inside an SSH session' && ! has 'SHA-256 matches' && ok "SSH: a pre-staged package is not copied or checked" || bad "SSH staged"
sim "SSH_CONNECTION=10.9.8.7 51000 10.0.0.9 22" SIM_ADMIN=0 SIM_BEFORE=7.4.6 --
[ "$RC" = 1 ] && has 'Installing needs an elevated session' && ok "SSH, not elevated: the elevation message comes first" || bad "SSH not elevated"
sim "SSH_CONNECTION=10.9.8.7 51000 10.0.0.9 22" SIM_ADMIN=0 SIM_BEFORE=7.4.6 -- -CheckOnly
[ "$RC" = 0 ] && has 'Update available: PowerShell 7.4.6 -> 7.5.4' && ! has 'inside an SSH session' && [ "$(lastaudit stage)" = check ] && ok "SSH + -CheckOnly: reports, exit 0" || bad "SSH -CheckOnly"
sim "SSH_CONNECTION=10.9.8.7 51000 10.0.0.9 22" SIM_ADMIN=0 SIM_BEFORE=7.5.4 -- -CheckOnly
[ "$RC" = 0 ] && has 'is installed and current. Nothing to do.' && ! has 'inside an SSH session' && [ "$(lastaudit stage)" = current ] && ok "SSH + -CheckOnly, already current: reports, exit 0" || bad "SSH -CheckOnly current"
sim "SSH_CONNECTION=10.9.8.7 51000 10.0.0.9 22" SIM_ADMIN=0 SIM_BEFORE=7.4.6 SIM_LOOKUP=throw -- -CheckOnly
[ "$RC" = 1 ] && has 'The release lookup failed' && ! has 'inside an SSH session' && [ "$(lastaudit stage)" = lookup ] && ok "SSH + -CheckOnly, lookup fails: the lookup's own message (it runs over SSH)" || bad "SSH -CheckOnly lookup"
sim "SSH_CONNECTION=10.9.8.7 51000 10.0.0.9 22" SIM_BEFORE=7.5.4 SIM_AFTER=7.5.4 --
[ "$RC" = 1 ] && has 'inside an SSH session' && ! has 'is installed and current' && ! has 'Looking for the newest' && [ "$(lastaudit outcome)" = FAILED ] && [ "$(lastaudit stage)" = precheck ] && ok "SSH, already current: refused before the lookup, exit 1 (was exit 0)" || bad "SSH current"
sim "SSH_CONNECTION=10.9.8.7 51000 10.0.0.9 22" SIM_BEFORE=7.6.0 SIM_AFTER=7.6.0 --
[ "$RC" = 1 ] && has 'inside an SSH session' && ! has 'newer than the package' && ok "SSH, newer installed: refused before the lookup" || bad "SSH newer"
sim "SSH_CONNECTION=10.9.8.7 51000 10.0.0.9 22" SIM_BEFORE=7.4.6 SIM_AFTER=7.4.6 SIM_LOOKUP=throw --
[ "$RC" = 1 ] && has 'inside an SSH session' && ! has 'The release lookup failed' && [ "$(lastaudit stage)" = precheck ] && ok "SSH, the lookup would fail: the SSH reason is given, stage=precheck (was stage=lookup)" || bad "SSH lookup throw"
sim "SSH_CONNECTION=10.9.8.7 51000 10.0.0.9 22" SIM_BEFORE=7.4.6 SIM_AFTER=7.4.6 -- -MsiSource "$W/no-such-folder"
[ "$RC" = 1 ] && has 'inside an SSH session' && ! has 'is not used' && ! has 'Pre-staged package' && ok "SSH, -MsiSource given: refused before the path is read" || bad "SSH msisource"
for p in reused cycle ''; do
  sim SIM_PROC="$p" SIM_BEFORE=7.4.6 SIM_AFTER=7.5.4 --
  [ "$RC" = 0 ] && has 'Result: updated PowerShell 7.4.6 to 7.5.4' && ! has 'inside an SSH session' && ! has '[note] The parent processes' && ok "no SSH (parent chain '${p:-plain}'): installs" || bad "no SSH ($p)"
done
sim "SSH_CONNECTION=   " SIM_BEFORE=7.4.6 SIM_AFTER=7.5.4 --
[ "$RC" = 0 ] && has 'Result: updated' && ok "SSH_CONNECTION of spaces only: not a session, installs" || bad "blank SSH_CONNECTION"
sim SIM_PROC=fail SIM_BEFORE=7.4.6 SIM_AFTER=7.5.4 --
[ "$RC" = 0 ] && has '[note] The parent processes could not be read (Access denied), so only SSH_CONNECTION and SSH_CLIENT showed whether this runs in an SSH session.' && has 'Result: updated' && ok "parents unreadable: a note, then the install" || bad "parents unreadable"
sim SIM_PROC=fail SIM_BEFORE=7.5.4 SIM_AFTER=7.5.4 --
[ "$RC" = 0 ] && has '[note] The parent processes could not be read' && has 'is installed and current. Nothing to do.' && ok "parents unreadable, already current: a note, then nothing to do" || bad "parents unreadable current"
sim SIM_PROC=sshd SIM_BEFORE=7.4.6 SIM_AFTER=7.4.6 -- -CheckOnly
[ "$RC" = 0 ] && has 'Update available' && ! has 'inside an SSH session' && ! has '[note] The parent processes' && ok "sshd among the parents + -CheckOnly: reports, the parents not even read" || bad "sshd parent checkonly"
H=$(NO_COLOR=1 pwsh -NoLogo -NoProfile -File "$SIM" -Help 2>&1)
w=$(printf '%s\n' "$H" | awk '{ if (length($0) > m) m = length($0) } END { print m + 0 }')
HF=$(printf '%s' "$H" | tr '\n' ' ' | tr -s ' ')
if [ "$w" -le 78 ] && printf '%s' "$HF" | grep -qF 'Not over SSH. Replacing PowerShell 7 over SSH can end the session and stop the install half-way, especially when the OpenSSH default shell is pwsh.' && printf '%s' "$HF" | grep -qF 'Needs no elevation, and works over SSH.' && printf '%s' "$HF" | grep -qF '1: not elevated, inside an SSH session (see STARTING IT)' && printf '%s' "$HF" | grep -qF 'it stops with exit code 1 before it looks up a release, reads -MsiSource or downloads anything, also when PowerShell 7 is already current' && ! printf '%s' "$HF" | grep -qF 'and so does a run that finds PowerShell 7 current' && ! printf '%s' "$HF" | grep -qF 'before anything is downloaded'; then ok "-Help: the SSH rule, -CheckOnly and exit code 1 say it; widest line $w"; else bad "-Help (width $w)"; fi
[ "$fail" = 0 ]
PS7_SSH

# ---------------------------------------------------------------------- launcher_ps.ps1
cat > "$T/launcher_ps.ps1" <<'PS7_LAUNCHER_PS'
# Runs one of the PowerShell lines of Install-PowerShell7.cmd against stand-ins (offline):
# Start-Process and Get-PSDrive for the line that asks for elevation, Get-CimInstance (the
# process table) for the line that tells a double-click. The stand-ins record what they are
# asked and answer as the SIM_* variables say. pwsh on macOS and Linux keeps only 8 bits of an
# exit code, so the line's exit statements are turned (by the syntax tree) into calls that write
# the whole exit code to a file and then exit; with -Exact the line runs exactly as written.
param([string]$Snippet, [string]$Rec, [string]$ExitFile, [switch]$Exact)
$text = [IO.File]::ReadAllText($Snippet)
function Write-Rec([string]$s) { Add-Content -LiteralPath $Rec -Value $s }
function __Exit($Code) { Set-Content -LiteralPath $ExitFile -Value ([string]$Code); exit 0 }
function Get-PSDrive { param($Name, $ErrorAction)
    if ($env:SIM_DRIVE_ROOT -and $Name -eq 'Z') { return [pscustomobject]@{ Name = 'Z'; DisplayRoot = $env:SIM_DRIVE_ROOT } }
    return [pscustomobject]@{ Name = $Name; DisplayRoot = $null } }
# A process object as Start-Process -PassThru returns it; its exit code, or a getter that throws
# (as Process.ExitCode does while the process runs). Every method call on it is recorded, since
# the line must call none (Constrained Language mode refuses them).
function New-SimProcess { param($Code, [switch]$CodeThrows)
    $o = New-Object psobject
    if ($CodeThrows) { $o | Add-Member -MemberType ScriptProperty -Name ExitCode -Value { throw 'Process must exit before requested information can be determined.' } }
    else { $o | Add-Member -MemberType NoteProperty -Name ExitCode -Value $Code }
    $o | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { Write-Rec 'method WaitForExit' }
    return $o }
function Start-Process { param($FilePath, $ArgumentList, $Verb, [switch]$PassThru, [switch]$Wait, $ErrorAction)
    Write-Rec ('Start-Process FilePath=' + $FilePath + ' ArgumentList=' + (@($ArgumentList) -join ',') + ' Verb=' + $Verb + ' PassThru=' + $PassThru + ' Wait=' + $Wait + ' ErrorAction=' + $ErrorAction)
    $s = [string]$env:SIM_ELEVATE
    if ($s -eq 'cancel') { throw (New-Object System.InvalidOperationException 'This command cannot be run due to the error: The operation was canceled by the user.') }
    # Windows started the new process but gave no handle to it: the real Start-Process, with
    # -PassThru or -Wait, then stops with this error (StartProcessCommand, CannotStarttheProcess,
    # in PowerShell's source); it never returns nothing (review PS7-2)
    if ($s -eq 'nohandle') { throw (New-Object System.InvalidOperationException 'This command cannot be run completely because the system cannot find all the information required.') }
    if ($s -eq 'nocode') { return (New-SimProcess $null) }
    if ($s -eq 'codethrows') { return (New-SimProcess 0 -CodeThrows) }
    if ($s -match '^ok:(-?\d+)$') { return (New-SimProcess ([int]$Matches[1])) }
    throw ('unknown SIM_ELEVATE ' + $s) }
# The process table: this pwsh, its parent cmd.exe (900002) and that one's parent (900001).
function Get-CimInstance { param($ClassName, $Filter, $ErrorAction, $Property)
    Write-Rec ('Get-CimInstance ' + $ClassName + ' ' + $Filter)
    if ($env:SIM_CIM -eq 'throw') { throw 'Access denied' }
    if ($ClassName -ne 'Win32_Process' -or [string]$Filter -notmatch '^ProcessId=(\d+)$') { throw ('Invalid query: ' + $Filter) }
    $id = [long]$Matches[1]; $now = Get-Date
    if ($id -eq $PID) { return [pscustomobject]@{ ProcessId = $PID; ParentProcessId = 900002; Name = 'powershell.exe'; CommandLine = 'powershell.exe -NoProfile -Command ...'; CreationDate = $now } }
    if ($id -eq 900002) { return [pscustomobject]@{ ProcessId = 900002; ParentProcessId = 900001; Name = $env:SIM_CMD_NAME; CommandLine = $env:SIM_CMD_LINE; CreationDate = $now.AddMinutes(-1) } }
    if ($id -eq 900001 -and $env:SIM_PARENT) { return [pscustomobject]@{ ProcessId = 900001; ParentProcessId = 4; Name = $env:SIM_PARENT; CommandLine = ''; CreationDate = $now.AddMinutes([int]$env:SIM_PARENT_AGE) } }
    return $null }
if (-not $Exact) {
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$null, [ref]$null)
    $exits = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.ExitStatementAst] }, $true) | Sort-Object { $_.Extent.StartOffset } -Descending)
    if (-not $exits.Count) { Set-Content -LiteralPath $ExitFile -Value 'no exit statement'; exit 0 }
    foreach ($x in $exits) { $v = '0'; if ($x.Pipeline) { $v = $x.Pipeline.Extent.Text }; $text = $text.Substring(0, $x.Extent.StartOffset) + '__Exit (' + $v + ')' + $text.Substring($x.Extent.EndOffset) } }
& ([scriptblock]::Create($text))
Set-Content -LiteralPath $ExitFile -Value 'ended without an exit statement'
PS7_LAUNCHER_PS

# ---------------------------------------------------------------------- cmd_flow.py
cat > "$T/cmd_flow.py" <<'PS7_CMD_FLOW'
# Runs the part of Install-PowerShell7.cmd that decides what happens once its arguments are read,
# from :checks to the end, the way cmd.exe would, for each way the launcher can be started and
# each exit code, and prints PASS or FAIL per way. There is no cmd.exe here: this interprets only
# the statements that part uses (labels, goto, set "X=...", if [not] defined, if [not] exist, if
# [not] errorlevel, if [/i] [not] "a"=="b", echo, pause, timeout, exit /b, fltmc and the lines
# that start powershell.exe), and stops on any other, so that a new kind of statement there needs
# a matching change here. What fltmc and powershell.exe return comes from the case: the script's
# exit code, the elevated window's (the elevation line passes it back), and the double-click
# test's verdict (0 = Explorer started this window for the launcher).
import re, sys

class Unsupported(Exception):
    pass

PS1 = 'C:\\Tools\\Install-PowerShell7.ps1'
PSEXE = 'C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe'

def run(lines, start, env, case):
    labels = {}
    for i, l in enumerate(lines):
        s = l.strip()
        if s.startswith(':') and not s.startswith('::'):
            labels[s.split()[0].lower()] = i
    env = dict((k.upper(), v) for k, v in env.items())
    state = {'el': 0}
    events = []

    def expand(s):
        def rep(m):
            if m.group(1).upper() == 'ERRORLEVEL':
                return str(state['el'])
            return env.get(m.group(1).upper(), '')
        s = re.sub(r'%([A-Za-z0-9_]+)%', rep, s.replace('%*', '<ARGS>'))
        if '%' in s:
            raise Unsupported('expansion in: ' + s)
        return s

    def do(st):
        m = re.match(r'if\s+(not\s+)?defined\s+(\S+)\s+(.+)$', st, re.I)
        if m:
            c = m.group(2).upper() in env
            return do(m.group(3)) if c != bool(m.group(1)) else None
        m = re.match(r'if\s+(not\s+)?exist\s+"([^"]*)"\s+(.+)$', st, re.I)
        if m:
            c = case['exists'].get(m.group(2), False)
            return do(m.group(3)) if c != bool(m.group(1)) else None
        m = re.match(r'if\s+(not\s+)?errorlevel\s+(\d+)\s+(.+)$', st, re.I)
        if m:
            c = state['el'] >= int(m.group(2))
            return do(m.group(3)) if c != bool(m.group(1)) else None
        m = re.match(r'if\s+(/i\s+)?(not\s+)?"([^"]*)"=="([^"]*)"\s+(.+)$', st, re.I)
        if m:
            c = (m.group(3).lower() == m.group(4).lower()) if m.group(1) else (m.group(3) == m.group(4))
            return do(m.group(5)) if c != bool(m.group(2)) else None
        if re.match(r'if\s', st, re.I):
            raise Unsupported(st)
        m = re.match(r'goto\s+(:\S+)$', st, re.I)
        if m:
            return ('goto', m.group(1).lower())
        m = re.match(r'exit\s+/b\s+(-?\d+)$', st, re.I)
        if m:
            return ('exit', int(m.group(1)))
        m = re.match(r'set\s+"([A-Za-z0-9_]+)=(.*)"$', st, re.I)
        if m:
            if m.group(2) == '':
                env.pop(m.group(1).upper(), None)
            else:
                env[m.group(1).upper()] = m.group(2)
            # a SET that works is reported to clear the errorlevel in a .cmd file (not in a
            # .bat); not checked here, and the launcher never reads it after a SET
            state['el'] = 0
            return None
        if st.lower() == 'echo.':
            events.append('echo:')
            return None
        if st.lower().startswith('echo '):
            events.append('echo:' + st[5:])
            return None
        if st.lower() == 'pause':
            events.append('pause')
            return None
        m = re.match(r'timeout\s+/t\s+(\d+)\s+>nul\s+2>&1$', st, re.I)
        if m:
            events.append('timeout ' + m.group(1))
            return None
        if re.match(r'fltmc\s+>nul\s+2>&1$', st, re.I):
            events.append('fltmc')
            state['el'] = 0 if case['admin'] else 1
            return None
        if env.get('PSEXE') and st.startswith('"' + env['PSEXE'] + '" '):
            if not case['exists'].get(env['PSEXE'], False):
                events.append('ran a powershell.exe that is not there')
                state['el'] = 9009
                return None
            if ' -Command "' in st and 'Start-Process' in st:
                events.append('elevation line')
                state['el'] = case['elevate']
                return None
            if ' -Command "' in st and 'Get-CimInstance' in st:
                events.append('double-click test')
                state['el'] = case['own']
                return None
            if (' -File "' + env.get('PS1', '') + '"') in st:
                events.append('script')
                state['el'] = case['script']
                return None
        raise Unsupported(st)

    pc = labels[start] + 1
    for _ in range(2000):
        if pc >= len(lines):
            raise Unsupported('ran past the end of the file')
        s = lines[pc].strip()
        pc += 1
        if not s or s.startswith(':') or re.match(r'rem(\s|$)', s, re.I):
            continue
        r = do(expand(s))
        if r is None:
            continue
        if r[0] == 'exit':
            return events, r[1]
        if r[1] not in labels:
            raise Unsupported('no label ' + r[1])
        pc = labels[r[1]] + 1
    raise Unsupported('no end after 2000 statements')

def waits(ev):
    return [e for e in ev if e == 'pause' or e.startswith('timeout')]

lines = open(sys.argv[1], 'rb').read().decode('ascii').split('\r\n')
base = {'PS1': PS1, 'PSEXE': PSEXE, 'PS7_SELF': 'C:\\Tools\\Install-PowerShell7.cmd', 'RC': '1', 'SystemRoot': 'C:\\Windows'}
both = {PS1: True, PSEXE: True}
fails = 0

def report(name, problems):
    global fails
    if problems:
        fails += 1
        print('FAIL launcher flow: ' + name + ': ' + ' | '.join(problems[:4]))
    else:
        print('PASS launcher flow: ' + name)

def case_run(env_extra, **c):
    env = dict(base)
    env.update(env_extra)
    case = {'admin': True, 'elevate': 0, 'own': 1, 'script': 0, 'exists': both}
    case.update(c)
    try:
        return run(lines, ':checks', env, case)
    except Unsupported as e:
        return None, 'cannot run: ' + str(e)

# The script runs in this window: the waits per exit code, the exit code passed back as is, the
# double-click test run only where it can decide, and what each exit code says.
starts = [
    ('double-clicked by an administrator (Explorer started it): a window of its own', {}, 0, True, True),
    ('its own elevated window (/elevated): a window of its own', {'ELEVATEDRUN': '1', 'HASARGS': '1'}, 1, True, False),
    ('typed in an elevated console, no arguments: no wait', {}, 1, False, True),
    ('from PowerShell, a script, a scheduled task or a logon script, as an administrator: no wait', {}, 1, False, True),
    ('the process table cannot be read (the test ends with 1): no wait', {}, 1, False, True),
    ('with arguments, even where Explorer started it (a file dropped on it): no wait', {'HASARGS': '1'}, 0, False, False),
    ('as SYSTEM, no arguments (a startup script): no wait', {'NOPAUSE': '1'}, 0, False, False),
    ('with -NoPause: no wait', {'HASARGS': '1', 'NOPAUSE': '1'}, 0, False, False),
]
for name, extra, own, waitshere, testruns in starts:
    problems = []
    for code in (0, 1, 1603, 3010, 1641):
        ev, rc = case_run(extra, own=own, script=code)
        if ev is None:
            problems.append(str(code) + ': ' + rc)
            continue
        want = []
        if waitshere:
            want = ['timeout 60'] if code == 0 else ['pause']
        if waits(ev) != want:
            problems.append('%d: waits %s, want %s' % (code, waits(ev), want))
        if rc != code:
            problems.append('%d: exit code %d' % (code, rc))
        if ev.count('script') != 1 or 'elevation line' in ev:
            problems.append('%d: events %s' % (code, ev))
        if (ev.count('double-click test') == 1) != testruns or ev.count('double-click test') > 1:
            problems.append('%d: double-click test run %d time(s)' % (code, ev.count('double-click test')))
        err = 'echo:[ERROR] Install-PowerShell7 did not succeed (exit code %d).' % code
        rst = 'echo:[WARN] PowerShell 7 is installed. Restart Windows to finish the'
        fin = 'echo:[INFO] Finished. This window closes in 60 seconds, or at once when you'
        if (err in ev) != (code not in (0, 3010, 1641)) or (rst in ev) != (code in (3010, 1641)) or (fin in ev) != (waitshere and code == 0):
            problems.append('%d: messages %s' % (code, [e for e in ev if e.startswith('echo:[')]))
        if ('echo:[INFO] Install-PowerShell7.ps1 returned %d' % code) not in ev:
            problems.append('%d: the script\'s exit code not said' % code)
    report(name, problems)

# A window without administrator rights, no arguments: it asks for elevation, waits for the
# elevated window (the elevation line does), passes its exit code back and does not wait itself,
# wherever it was started; the elevated window is a window of its own (above).
for name, own in (('double-clicked', 0), ('typed in a console', 1), ('started by a script', 1)):
    problems = []
    for code in (0, 1, 1603, 3010, 1641, -1073741510):
        ev, rc = case_run({}, admin=False, own=own, elevate=code)
        if ev is None:
            problems.append(str(code) + ': ' + rc)
            continue
        if waits(ev) or rc != code or 'script' in ev or 'double-click test' in ev or ev.count('elevation line') != 1:
            problems.append('%d: waits %s, exit code %d, events %s' % (code, waits(ev), rc, ev))
        if ('echo:[INFO] The elevated window has ended, with exit code %d.' % code) not in ev:
            problems.append('%d: the elevated window\'s exit code not said' % code)
    report('no administrator rights, ' + name + ': asks for elevation, waits for the elevated window, passes back its exit code (0, 1, 1603, 3010, 1641, -1073741510), no wait of its own', problems)
    # 1223 from the elevation line: Windows did not start the elevated window (or gave no handle)
    ev, rc = case_run({}, admin=False, own=own, elevate=1223)
    problems = []
    if ev is None:
        problems.append(rc)
    else:
        want = ['pause'] if own == 0 else []
        if waits(ev) != want or rc != 1 or 'script' in ev:
            problems.append('waits %s (want %s), exit code %d, events %s' % (waits(ev), want, rc, ev))
        if 'echo:[ERROR] Windows did not start the elevated window, or gave this window no' not in ev or 'echo:[ERROR] Install-PowerShell7 did not succeed (exit code 1).' not in ev:
            problems.append('messages %s' % [e for e in ev if e.startswith('echo:[')])
    report('no administrator rights, ' + name + ', no elevated window (1223): says so, exit code 1, ' + ('waits for a key (a window of its own)' if own == 0 else 'no wait'), problems)

# The script or Windows PowerShell is not there.
ev, rc = case_run({}, own=0, exists={PS1: False, PSEXE: True})
report('the script not beside it, double-clicked: says so, waits for a key, exit code 1', [] if ev is not None and waits(ev) == ['pause'] and rc == 1 and 'script' not in ev and 'echo:[ERROR] Install-PowerShell7.ps1 was not found next to this launcher:' in ev else ['%s %s' % (ev, rc)])
ev, rc = case_run({}, own=1, exists={PS1: False, PSEXE: True})
report('the script not beside it, typed in a console: says so, no wait, exit code 1', [] if ev is not None and waits(ev) == [] and rc == 1 and 'script' not in ev else ['%s %s' % (ev, rc)])
ev, rc = case_run({}, own=0, exists={PS1: True, PSEXE: False})
report('Windows PowerShell not there: says so, exit code 1, and runs no double-click test (it cannot), so no wait', [] if ev is not None and waits(ev) == [] and rc == 1 and 'double-click test' not in ev and 'ran a powershell.exe that is not there' not in ev and 'echo:[ERROR] Windows PowerShell was not found: "' + PSEXE + '"' in ev else ['%s %s' % (ev, rc)])
sys.exit(1 if fails else 0)
PS7_CMD_FLOW

# ---------------------------------------------------------------------- cmd_cases.sh
cat > "$T/cmd_cases.sh" <<'PS7_LAUNCHER'
#!/bin/bash
# Checks of the launcher, Install-PowerShell7.cmd. There is no cmd.exe here. Its batch code is
# checked as text (ASCII and CRLF throughout, its version, how its variables start, the waits it
# has), and the part that decides what happens once the arguments are read, from :checks to the
# end, is run by cmd_flow.py for each way the launcher can be started and each exit code (review
# FP-8, FP-15, PS7-1; the owner's decision of 2026-12-12): it waits only in a window of its own
# (the elevated window it opened, or an Explorer double-click), up to 60 seconds after a success
# and for a key after a failure or a restart code; a window that asks for elevation waits for the
# elevated one and passes its exit code back; it never waits anywhere else. The two PowerShell
# lines it runs are taken out of it and run against stand-ins (launcher_ps.ps1): the elevation
# with every outcome Windows can give, and the double-click test with the process tables of each
# way the launcher can be started. Its header and the script's -Help are checked for the words.
set -u
T="$(cd "$(dirname "$0")" && pwd)"
CMD="$1"; PS1="$2"
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
chk() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
[ -f "$CMD" ] || { echo "FAIL launcher: $CMD not found"; exit 1; }
TXT=$(tr -d '\r' < "$CMD")
lines=$(wc -l < "$CMD" | tr -d ' '); crlf=$(grep -c $'\r$' "$CMD")
chk 'launcher: CRLF on every line' '[ "$lines" = "$crlf" ] && [ "$lines" -gt 0 ]'
chk 'launcher: ASCII only' '! LC_ALL=C grep -q "[^[:print:][:space:]]" "$CMD"'
v=$(sed -n "s/^\$script:Version *= *'\([0-9.]*\)'.*/\1/p" "$PS1" | head -1)
chk 'launcher: version line matches the script ($script:Version)' 'printf "%s\n" "$TXT" | grep -qE "^REM  Install-PowerShell7.cmd - version $v,"'
chk 'launcher and script: version 1.0.3' '[ "$v" = "1.0.3" ]'
# The code lines only (no REM, no blank lines), so that comments cannot satisfy a check.
CODE=$(printf '%s\n' "$TXT" | grep -viE '^[[:space:]]*(rem( |$)|$)')
chk 'launcher: exactly one pause and one timeout: timeout /t 60 without /nobreak (a key ends it), both its streams to nul (with its input redirected it ends at once, silently)' '[ "$(printf "%s\n" "$CODE" | grep -ciE "^[[:space:]]*pause[[:space:]]*$")" = 1 ] && [ "$(printf "%s\n" "$CODE" | grep -ci "timeout")" = 1 ] && printf "%s\n" "$CODE" | grep -qxF "timeout /t 60 >nul 2>&1" && ! printf "%s\n" "$CODE" | grep -qi "nobreak"'
chk 'launcher: no pause tied to a double-click any more' '! printf "%s\n" "$CODE" | grep -qiE "defined INTERACTIVE|set .INTERACTIVE="'
chk 'launcher: -NoPause found among the arguments, by its first four characters (-NoPa, -NoPause:$true)' 'printf "%s\n" "$CODE" | grep -qxF "set \"ARG=%~1\"" && printf "%s\n" "$CODE" | grep -qxF "if /i \"%ARG:~0,4%\"==\"-NoP\" set \"NOPAUSE=1\"" && [ "$(grep -cE "^[[:space:]]*\[[a-z]+\]\\\$NoP" "$PS1")" = 1 ]'
chk 'launcher: argument scan keeps its own path (shift /1)' 'printf "%s\n" "$CODE" | grep -qx "shift /1" && ! printf "%s\n" "$CODE" | grep -qix "shift"'
chk 'launcher: SYSTEM never waits' 'printf "%s\n" "$CODE" | grep -qxF "if /i \"%USERNAME%\"==\"%COMPUTERNAME%\$\" set \"NOPAUSE=1\""'
chk 'launcher: no CALL to a label with the arguments (CALL answers /? itself)' '! printf "%s\n" "$CODE" | grep -qiE "^call :"'
chk 'launcher: arguments still reach the script whole' 'printf "%s\n" "$CODE" | grep -qF -- "-File \"%PS1%\" %*"'
chk 'launcher: an empty first argument counts as an argument' 'printf "%s\n" "$CODE" | grep -qxF "if not [%1]==[] set \"HASARGS=1\""'
chk 'script: accepts -NoPause' 'grep -qF "[switch]\$NoPause," "$PS1"'
# The flow below starts at :checks with these variables as the top of the file leaves them, so
# the top is checked here: NOPAUSE and ELEVATEDRUN start empty (a value left in the environment
# would make every run wait, or none) and only their own lines set them; PSEXE is set before
# :checks, so that the end can run the double-click test on every path.
chk 'launcher: NOPAUSE and ELEVATEDRUN start empty, and only their own lines set them' 'printf "%s\n" "$CODE" | grep -qxF "set \"NOPAUSE=\"" && printf "%s\n" "$CODE" | grep -qxF "set \"ELEVATEDRUN=\"" && [ "$(printf "%s\n" "$CODE" | grep -ciE "set \"?NOPAUSE=[^\"]")" = 2 ] && [ "$(printf "%s\n" "$CODE" | grep -ciE "set \"?ELEVATEDRUN=[^\"]")" = 1 ] && printf "%s\n" "$CODE" | grep -qxF "if /i \"%~1\"==\"/elevated\" set \"ELEVATEDRUN=1\""'
chk 'launcher: HASARGS and RAN start empty and RC at 1, before the arguments are read' 'printf "%s\n" "$CODE" | grep -qxF "set \"HASARGS=\"" && printf "%s\n" "$CODE" | grep -qxF "set \"RAN=\"" && printf "%s\n" "$CODE" | grep -qxF "set \"RC=1\"" && [ "$(printf "%s\n" "$CODE" | grep -n -m1 -xF "set \"RC=1\"" | cut -d: -f1)" -lt "$(printf "%s\n" "$CODE" | grep -n -m1 -x ":scanargs" | cut -d: -f1)" ]'
chk 'launcher: PSEXE set before :checks, and only there' '[ "$(printf "%s\n" "$CODE" | grep -c "set \"PSEXE=")" = 2 ] && [ "$(printf "%s\n" "$CODE" | grep -n "set \"PSEXE=" | tail -1 | cut -d: -f1)" -lt "$(printf "%s\n" "$CODE" | grep -n -m1 -x ":checks" | cut -d: -f1)" ]'
chk 'launcher: its own path in PS7_SELF, set once, before both PowerShell lines' '[ "$(printf "%s\n" "$CODE" | grep -cF "PS7_SELF=")" = 1 ] && [ "$(printf "%s\n" "$CODE" | grep -n -m1 -xF "set \"PS7_SELF=%~f0\"" | cut -d: -f1)" -lt "$(printf "%s\n" "$CODE" | grep -n -m1 -F -- "-Command \"" | cut -d: -f1)" ]'
chk 'launcher: the success wait says how long it waits, and how to end it' 'printf "%s\n" "$CODE" | sed -n "/^:linger$/,\$p" | tr "\n" " " | grep -qF "echo [INFO] Finished. This window closes in 60 seconds, or at once when you echo        press a key."'
# The elevation, line by line (review FP-15): the PowerShell line, its exit code kept, 1223 alone
# (no elevated window it could wait for) to the error, any other code passed back at once.
ELEV=$(printf '%s\n' "$CODE" | sed -n '/^fltmc /,/^goto :done$/p')
ESEQ=$(printf '%s\n' "$ELEV" | python3 -I -c "
import sys
got = [l for l in sys.stdin.read().splitlines() if not l.startswith('echo')]
want = ['fltmc >nul 2>&1', 'if not errorlevel 1 goto :run', 'PS:Start-Process', 'set \"RC=%ERRORLEVEL%\"', 'if \"%RC%\"==\"1223\" goto :noelevation',
        'exit /b %RC%', ':noelevation', 'set \"RC=1\"', 'goto :done']
pre = '\"%PSEXE%\" -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command \"'
ok = len(got) == len(want)
for g, w in zip(got, want):
    if w.startswith('PS:'): ok = ok and g.startswith(pre) and g.endswith('\"') and w[3:] in g
    else: ok = ok and g == w
print('ok' if ok else 'differs: ' + ' | '.join(got))")
chk 'launcher: elevation, line by line: the PowerShell line, its exit code kept, 1223 to the error, any other code passed back at once (no second wait)' '[ "$ESEQ" = ok ]'
# review PS7-2: 1223 comes from any error of Start-Process, a refusal or a start without a handle
# (which Start-Process -PassThru and -Wait report as an error too), so the message names both and
# does not say the rights were refused
chk 'launcher: no elevated window to wait for: says so in words that hold for a refusal and for a start without a handle, then returns 1' 'printf "%s\n" "$ELEV" | tr "\n" " " | grep -qF "echo [ERROR] Windows did not start the elevated window, or gave this window no echo         way to wait for it (the reason is above). Right-click echo         Install-PowerShell7.cmd and choose Run as administrator, or run it echo         from an elevated cmd.exe." && printf "%s\n" "$ELEV" | grep -qxF "set \"RC=1\"" && ! printf "%s\n" "$CODE" | grep -qF "No administrator rights"'
# The two PowerShell lines, as powershell.exe receives them: the text between -Command " and
# the closing quote (cmd.exe changes nothing in them: no percent sign, no quote).
python3 -I - "$CMD" "$T/ps-elevate.ps1" "$T/ps-ownwindow.ps1" <<'PYX'
import sys
lines = open(sys.argv[1], 'rb').read().decode('ascii').split('\r\n')
pre = '"%PSEXE%" -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "'
found = {}
for l in lines:
    if l.startswith(pre) and l.endswith('"'):
        s = l[len(pre):-1]
        key = 'elevate' if 'Start-Process' in s else ('ownwindow' if 'Get-CimInstance' in s else 'other')
        found.setdefault(key, []).append(s)
for key, path in (('elevate', sys.argv[2]), ('ownwindow', sys.argv[3])):
    if len(found.get(key, [])) == 1:
        open(path, 'w').write(found[key][0])
PYX
chk 'launcher: one PowerShell line asks for elevation, one tells a double-click' '[ -s "$T/ps-elevate.ps1" ] && [ -s "$T/ps-ownwindow.ps1" ]'
chk 'launcher: the PowerShell lines hold no double quote and no percent sign (cmd.exe would cut or change them)' '! grep -q "[\"%]" "$T/ps-elevate.ps1" "$T/ps-ownwindow.ps1"'
P51=$(PS_A="$T/ps-elevate.ps1" PS_B="$T/ps-ownwindow.ps1" pwsh -NoLogo -NoProfile -Command '
  $n = 0; $bad = 0
  foreach ($f in $env:PS_A, $env:PS_B) {
    $e = $null; $t = $null
    $a = [System.Management.Automation.Language.Parser]::ParseInput([IO.File]::ReadAllText($f), [ref]$t, [ref]$e)
    if ($e.Count) { $bad++ }
    $n += @($a.FindAll({ param($x) $x.GetType().Name -in "TernaryExpressionAst","PipelineChainAst" -or ($x -is [System.Management.Automation.Language.BinaryExpressionAst] -and "$($x.Operator)" -eq "QuestionQuestion") -or (($x -is [System.Management.Automation.Language.MemberExpressionAst] -or $x -is [System.Management.Automation.Language.IndexExpressionAst]) -and $x.NullConditional) }, $true)).Count }
  "parse errors $bad, PowerShell 7-only constructs $n"')
chk 'launcher: the PowerShell lines parse, and use nothing Windows PowerShell 5.1 lacks' '[ "$P51" = "parse errors 0, PowerShell 7-only constructs 0" ]'
# review PS7-2: Start-Process -PassThru and -Wait never return nothing (a start without a handle
# is an error), so the line has no branch for that, and nothing says "without a handle"
chk 'elevation: no branch for a missing process object, which Start-Process never returns (review PS7-2)' '! grep -qE "[-]not [$]e[^.A-Za-z]" "$T/ps-elevate.ps1" && ! grep -qi "without a handle" "$T/ps-elevate.ps1"'
# psrun <line> KEY=VALUE...  ->  PRC (the whole exit code), PREC (what the stand-ins were asked), POUT
psrun() {
  local sn="$1"; shift
  rm -f "$T/ps.rec" "$T/ps.exit"
  POUT=$(env "$@" pwsh -NoLogo -NoProfile -File "$T/launcher_ps.ps1" -Snippet "$sn" -Rec "$T/ps.rec" -ExitFile "$T/ps.exit" 2>&1)
  PRC=$(tr -d '\r\n' < "$T/ps.exit" 2>/dev/null)
  PREC=""; [ -f "$T/ps.rec" ] && PREC=$(cat "$T/ps.rec")
}
SELF='C:\Tools\Install-PowerShell7.cmd'
EREC='Start-Process FilePath=C:\Tools\Install-PowerShell7.cmd ArgumentList=/elevated Verb=RunAs PassThru=True Wait=True ErrorAction=Stop'
for code in 0 1 3010 1641 1603 -1073741510; do
  psrun "$T/ps-elevate.ps1" PS7_SELF="$SELF" SIM_ELEVATE="ok:$code"
  if [ "$PRC" = "$code" ] && printf '%s\n' "$PREC" | grep -qxF "$EREC" && ! printf '%s\n' "$PREC" | grep -q '^method '; then ok "elevation: the elevated window ends with $code: Start-Process waits for it (-Wait), and this window ends with $code"
  else bad "elevation, elevated exit code $code: got '$PRC'"; printf '%s\n' "$POUT" "$PREC" | sed 's/^/    /'; fi
done
chk 'elevation: the line calls no method of the process object (Constrained Language mode would refuse one)' '! grep -qE "[$]e[.][A-Za-z]+[(]" "$T/ps-elevate.ps1" && grep -qE "[$]e[.]ExitCode" "$T/ps-elevate.ps1"'
psrun "$T/ps-elevate.ps1" PS7_SELF="$SELF" SIM_ELEVATE=cancel
[ "$PRC" = 1223 ] && printf '%s' "$POUT" | grep -qF '[ERROR] This command cannot be run due to the error: The operation was canceled by the user.' && ok "elevation: the prompt declined: the reason shown, 1223 (no elevated window)" || { bad "elevation declined: got '$PRC'"; printf '%s\n' "$POUT" | sed 's/^/    /'; }
psrun "$T/ps-elevate.ps1" PS7_SELF="$SELF" SIM_ELEVATE=nohandle
[ "$PRC" = 1223 ] && printf '%s' "$POUT" | grep -qF '[ERROR] This command cannot be run completely because the system cannot find all the information required.' && ! printf '%s' "$POUT" | grep -qi 'handle' && ok "elevation: started without a handle (Start-Process stops with an error, as the real one does): its message shown, 1223, as for a refusal" || { bad "elevation without a handle: got '$PRC'"; printf '%s\n' "$POUT" | sed 's/^/    /'; }
for s in nocode codethrows; do
  psrun "$T/ps-elevate.ps1" PS7_SELF="$SELF" SIM_ELEVATE="$s"
  [ "$PRC" = 1 ] && printf '%s' "$POUT" | grep -qF '[WARN] The exit code of the elevated window could not be read.' && ok "elevation: the exit code cannot be read ($s): said so, 1 (a missing code is not taken for 0)" || { bad "elevation $s: got '$PRC'"; printf '%s\n' "$POUT" | sed 's/^/    /'; }
done
psrun "$T/ps-elevate.ps1" PS7_SELF='Z:\Tools\Install-PowerShell7.cmd' SIM_DRIVE_ROOT='\\server.example.local\share' SIM_ELEVATE=ok:0
printf '%s\n' "$PREC" | grep -qxF 'Start-Process FilePath=\\server.example.local\share\Tools\Install-PowerShell7.cmd ArgumentList=/elevated Verb=RunAs PassThru=True Wait=True ErrorAction=Stop' && [ "$PRC" = 0 ] && ok "elevation: a launcher on a mapped drive is handed over by its \\\\server\\share path" || { bad "elevation from a mapped drive"; printf '%s\n' "$PREC" | sed 's/^/    /'; }
# the same line exactly as written (no exit turned into a call): the process exit code, 8 bits here
rm -f "$T/ps.exit"; PS7_SELF="$SELF" SIM_ELEVATE=ok:3010 pwsh -NoLogo -NoProfile -File "$T/launcher_ps.ps1" -Snippet "$T/ps-elevate.ps1" -Rec "$T/ps.rec" -ExitFile "$T/ps.exit" -Exact >/dev/null 2>&1; r1=$?
rm -f "$T/ps.exit"; PS7_SELF="$SELF" SIM_ELEVATE=cancel pwsh -NoLogo -NoProfile -File "$T/launcher_ps.ps1" -Snippet "$T/ps-elevate.ps1" -Rec "$T/ps.rec" -ExitFile "$T/ps.exit" -Exact >/dev/null 2>&1; r2=$?
chk 'elevation, the line exactly as written: its own exit statements end the process (3010 and 1223, as 8 bits here)' '[ "$r1" = $((3010 % 256)) ] && [ "$r2" = $((1223 % 256)) ]'
# The double-click test: 0 only for a cmd.exe that Explorer started to run this file (/c and its
# path); 1 for every other start, and whenever the process table cannot be read.
DBL='C:\WINDOWS\system32\cmd.exe /c ""C:\Tools\Install-PowerShell7.cmd" "'
own() { # want, name, KEY=VALUE...
  local want="$1" name="$2"; shift 2
  psrun "$T/ps-ownwindow.ps1" PS7_SELF="$SELF" SIM_CMD_NAME=cmd.exe SIM_CMD_LINE="$DBL" SIM_PARENT=explorer.exe SIM_PARENT_AGE=-60 "$@"
  if [ "$PRC" = "$want" ]; then ok "double-click test: $name: $want"; else bad "double-click test: $name: got '$PRC', want $want"; printf '%s\n' "$POUT" "$PREC" | sed 's/^/    /'; fi
}
own 0 'Explorer started cmd.exe /c for this file (a double-click): a window of its own'
own 0 'the same in other letter cases' SIM_CMD_NAME=CMD.EXE SIM_CMD_LINE='C:\WINDOWS\SYSTEM32\CMD.EXE /C ""C:\TOOLS\INSTALL-POWERSHELL7.CMD" "' SIM_PARENT=Explorer.EXE
own 0 'Explorer, cmd.exe /C "<path>" (the form of Run as administrator, when Explorer is its parent)' SIM_CMD_LINE='C:\WINDOWS\System32\cmd.exe /C "C:\Tools\Install-PowerShell7.cmd"'
own 1 'typed in a console that Explorer opened (cmd.exe without /c): not its own' SIM_CMD_LINE='"C:\WINDOWS\system32\cmd.exe" '
own 1 'from Windows PowerShell (.\Install-PowerShell7.cmd): not its own' SIM_PARENT=powershell.exe
own 1 'from PowerShell 7: not its own' SIM_PARENT=pwsh.exe
own 1 'by a scheduled task (Task Scheduler service): not its own' SIM_PARENT=svchost.exe
own 1 'by a Group Policy logon script: not its own' SIM_PARENT=gpscript.exe
own 1 'from another batch file (cmd.exe as the parent): not its own' SIM_PARENT=cmd.exe
own 1 'a cmd.exe /c for another file: not its own' SIM_CMD_LINE='C:\WINDOWS\system32\cmd.exe /c ""C:\Tools\other.cmd" "'
own 1 'cmd.exe /k: not its own' SIM_CMD_LINE='C:\WINDOWS\system32\cmd.exe /k "C:\Tools\Install-PowerShell7.cmd"'
own 1 'the parent ID now belongs to a newer explorer.exe (the real parent has ended): not its own' SIM_PARENT_AGE=1
own 1 'the parent is gone: not its own' SIM_PARENT=
own 1 'the process table cannot be read: not its own' SIM_CIM=throw
own 1 'no path of its own to compare: not its own' PS7_SELF=
# What happens after the arguments are read, for each way to start it (cmd_flow.py; see there).
FLOW=$(python3 -I "$T/cmd_flow.py" "$CMD" 2>&1); frc=$?
printf '%s\n' "$FLOW"
np=$(printf '%s\n' "$FLOW" | grep -c '^PASS '); nf=$(printf '%s\n' "$FLOW" | grep -c '^FAIL ')
pass=$((pass + np)); fail=$((fail + nf))
[ "$frc" = 0 ] && [ "$np" -ge 17 ] || { [ "$nf" -gt 0 ] || bad "launcher flow: the simulation did not finish (exit $frc, $np cases)"; }
# The words (review PS7-1): a console or script that starts it without arguments and without
# administrator rights is not let go at once; it waits until the elevated window closes. And the
# waits after a failure or a restart code follow the same rule as the one after a success.
HDR=$(printf '%s\n' "$TXT" | sed -n '2,/^REM ====/p' | sed 's/^REM *//' | tr '\n' ' ' | tr -s ' ')
chk 'launcher header: a console or script without rights waits for the elevated window, which waits up to 60 seconds after a success; no "ends at once after 0"' 'printf "%s" "$HDR" | grep -qF "Without arguments, in a window without administrator rights (double- clicked, typed in a console, or started by a script), it asks Windows for them: the work runs in a new, elevated window, and the window or script that started it waits until that one closes, then passes its exit code back. So a console or a script is held up until then: up to 60 seconds after a success, or until a key is pressed in the elevated window after a failure or a restart code" && ! printf "%s" "$HDR" | grep -qiF "ends at once after 0"'
chk 'launcher header: every wait only in a window of its own, never anywhere else' 'printf "%s" "$HDR" | grep -qF "When it waits: only in a window of its own, that is the elevated window it opened, or one that Explorer opened to run this file without arguments" && printf "%s" "$HDR" | grep -qF "and waits for a key after 3010 or 1641 (installed, a restart is needed) and after a failure" && printf "%s" "$HDR" | grep -qF "It never waits anywhere else: typed in a console, from a script or PowerShell, in a scheduled task or by Group Policy, with arguments, as SYSTEM, or with -NoPause"'
HLP=$(NO_COLOR=1 pwsh -NoLogo -NoProfile -File "$PS1" -Help 2>&1)
hw=$(printf '%s\n' "$HLP" | awk '{ if (length($0) > m) m = length($0) } END { print m + 0 }')
HLP=$(printf '%s' "$HLP" | tr '\n' ' ' | tr -s ' ')
chk 'script -Help (STARTING IT): the window or script that started the launcher waits until the elevated window closes; every wait only in a window of its own' '[ "$hw" -le 78 ] && printf "%s" "$HLP" | grep -qF "the window or script that started the launcher waits until that window closes, then passes its exit code back" && printf "%s" "$HLP" | grep -qF "The launcher waits only in a window of its own: the elevated window it opened, or one that Explorer opened to run it without arguments" && printf "%s" "$HLP" | grep -qF "after 3010 or 1641 (installed, a restart is needed) it says to restart Windows and waits for a key" && printf "%s" "$HLP" | grep -qF "It never waits anywhere else: typed in a console, from a script or PowerShell, in a scheduled task or by Group Policy, with arguments, as SYSTEM, or with -NoPause" && printf "%s" "$HLP" | grep -qF "So a console or a script that starts it without arguments and without administrator rights is held up until the elevated window closes: up to 60 seconds after a success"'
chk 'script -Help: nothing says it ends at once after 0 in a console, or that a restart code waits whenever it was started without arguments' '! printf "%s" "$HLP" | grep -qiF "ends at once after 0" && ! printf "%s" "$HLP" | grep -qF "waits for a key when it was started without arguments" && ! printf "%s" "$HLP" | grep -qF "do not wait for a key after a failure or a restart code"'
echo "launcher: $pass passed, $fail failed"
[ "$fail" = 0 ]
PS7_LAUNCHER

# ------------------------------------------------------------------------ run the parts in turn
rc=0
pwsh -NoLogo -NoProfile -File "$T/test-functions.ps1" "$SRC" 2>&1 || rc=1
bash "$T/run_sim.sh" "$SRC" 2>&1 || rc=1
bash "$T/fix_cases.sh" 2>&1 || rc=1
bash "$T/ssh_cases.sh" 2>&1 || rc=1
bash "$T/cmd_cases.sh" "$REPO/Prerequisites/Install-PowerShell7.cmd" "$SRC" 2>&1 || rc=1
if [ "$rc" = 0 ]; then echo "ALL TESTS PASSED"; else echo "TESTS FAILED"; fi
exit "$rc"
