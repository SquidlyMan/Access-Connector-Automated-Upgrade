# Offline end-to-end simulation of Prerequisites/Deploy-OpenSSH-GPO.ps1 against a fake domain:
# the plan and -WhatIf, the YES prompt and -Yes, making, rerunning and linking a GPO, the files it
# writes to SYSVOL, refusals (a GPO not made by the script, two GPOs of one name, an unknown OU,
# domain controllers under the OU, a GPO linked to another OU), failures part way with the undo,
# the startup wrapper it writes (the types it hands the payload, and its fail-closed exit codes),
# the key and -AllowFrom checks taken from the payload, the payload checks that refuse a payload,
# and the audit and error logs.
# Offline: fake GroupPolicy and ActiveDirectory modules, written into a temporary folder by this
# file, keep the domain's state in a JSON file, and a temporary folder stands for SYSVOL. A copy
# of the deployer has its Windows check and its SYSVOL path replaced, and nothing else. The
# payload given to the deployer is a stand-in: the key and network check functions of
# Prerequisites/Install-OpenSSHServer.ps1, taken from its syntax tree, and a body that records the
# parameters the startup wrapper hands it and what those checks make of them, then exits 7; it
# changes nothing. A few altered copies of it are payloads the deployer must refuse. The public
# keys, and the private key text the deployer must refuse, are made up from a seeded random number
# generator. Each run of the deployer starts a new pwsh, so the suite takes a minute or two. No
# domain controller, share or server is contacted. This proves nothing on a real domain.
#   pwsh -NoLogo -NoProfile -File tools/test_prereq_gpo_sim.ps1
# Prints PASS <name> / FAIL <name>: <why> per check, then ALL TESTS PASSED or TESTS FAILED (exit 0/1).
$ErrorActionPreference = 'Stop'
$env:NO_COLOR = '1'
$repo = if ($env:FLEET_REPO) { $env:FLEET_REPO } else { Split-Path -Parent $PSScriptRoot }
$Script = Join-Path $repo 'Prerequisites/Deploy-OpenSSH-GPO.ps1'
$Payload = Join-Path $repo 'Prerequisites/Install-OpenSSHServer.ps1'
foreach ($f in $Script, $Payload) { if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { "FAIL load: $f not found"; 'TESTS FAILED'; exit 1 } }
$work = Join-Path ([IO.Path]::GetTempPath()) ('acu-test-gpo-sim-' + $PID)
$sim = Join-Path $work 'sim'
$null = New-Item -ItemType Directory -Force -Path $sim
$pass = 0; $fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Got = '') { if ($Ok) { $script:pass++; "PASS $Name" } else { $script:fail++; "FAIL ${Name}: $Got" } }

# ---- the fake modules: stand-ins for GroupPolicy and ActiveDirectory that keep state in a file
$fakeState = @'
# Shared by the fake GroupPolicy and ActiveDirectory modules (offline simulation only).
function Get-FakeState { Get-Content -LiteralPath $env:FAKE_STATE -Raw | ConvertFrom-Json }
function Save-FakeState($s) { $s | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $env:FAKE_STATE }
function Test-FakeFlag([string]$Name) { return (@($env:FAKE_FAIL -split ',') -contains $Name) }
function Test-FakeFail([string]$Name) { if (Test-FakeFlag $Name) { throw "simulated failure in $Name" } }
function Get-FakeGpoFolder([string]$Id) { Join-Path (Join-Path $env:FAKE_SYSVOL 'Policies') ('{' + $Id.ToUpper() + '}') }
function Write-FakeLog([string]$m) { Add-Content -LiteralPath $env:FAKE_CALLS -Value $m }
'@
$fakeGroupPolicy = @'
. (Join-Path $PSScriptRoot '../fakestate.ps1')
function ConvertTo-FakeGpo($g) { [pscustomobject]@{ Id = [guid]$g.Id; DisplayName = $g.DisplayName; Description = $g.Description; GpoStatus = $g.GpoStatus } }
function Get-GPO { [CmdletBinding(DefaultParameterSetName = 'Guid')] param([Parameter(ParameterSetName = 'Guid', Position = 0)][guid]$Guid,
        [Parameter(ParameterSetName = 'Name')][string]$Name, [Parameter(ParameterSetName = 'All')][switch]$All, [string]$Domain, [string]$Server)
    Write-FakeLog "Get-GPO all=$All server=$Server"
    $s = Get-FakeState
    if ($All) { return @($s.Gpos | Where-Object { $_ } | ForEach-Object { ConvertTo-FakeGpo $_ }) }
    if ($Name) { $g = @($s.Gpos | Where-Object { $_.DisplayName -eq $Name }); if (-not $g.Count) { throw "A GPO with the name $Name could not be found" }; return (ConvertTo-FakeGpo $g[0]) }
    $g = @($s.Gpos | Where-Object { [guid]$_.Id -eq $Guid })[0]; if (-not $g) { throw "GPO $Guid was not found" }; return (ConvertTo-FakeGpo $g) }
function New-GPO { [CmdletBinding()] param([Parameter(Mandatory, Position = 0)][string]$Name, [string]$Comment, [string]$Domain, [string]$Server)
    Write-FakeLog "New-GPO server=$Server"; Test-FakeFail 'New-GPO'
    $s = Get-FakeState
    $id = [guid]::NewGuid().ToString()
    $g = [pscustomobject]@{ Id = $id; DisplayName = $Name; Description = $Comment; versionNumber = 0; gPCMachineExtensionNames = ''; GpoStatus = 'AllSettingsEnabled'; Registry = @() }
    $s.Gpos = @(@($s.Gpos | Where-Object { $_ }) + $g)
    Save-FakeState $s
    $root = Get-FakeGpoFolder $id
    $null = New-Item -ItemType Directory -Force -Path (Join-Path $root 'Machine'), (Join-Path $root 'User')
    [IO.File]::WriteAllText((Join-Path $root 'GPT.ini'), "[General]`r`nVersion=0`r`ndisplayName=New Group Policy Object`r`n")
    if (Test-FakeFlag 'New-GPO-race') { throw 'The GPO already exists (simulated race)' }
    return (ConvertTo-FakeGpo $g) }
function New-GPLink { [CmdletBinding()] param([guid]$Guid, [Parameter(Mandatory, Position = 0)][string]$Target, [string]$LinkEnabled, [string]$Domain, [string]$Server)
    Write-FakeLog "New-GPLink server=$Server"; Test-FakeFail 'New-GPLink'
    $s = Get-FakeState
    $s.Links = @(@($s.Links | Where-Object { $_ }) + [pscustomobject]@{ GpoId = $Guid.ToString(); Target = $Target; Enabled = ($LinkEnabled -ne 'No') })
    Save-FakeState $s }
function Get-GPInheritance { [CmdletBinding()] param([Parameter(Mandatory, Position = 0)][string]$Target, [string]$Domain, [string]$Server)
    Write-FakeLog "Get-GPInheritance server=$Server"
    $s = Get-FakeState
    $links = @($s.Links | Where-Object { $_ -and $_.Target -eq $Target } | ForEach-Object {
        [pscustomobject]@{ GpoId = [guid]$_.GpoId; Enabled = [bool]$_.Enabled; Target = $_.Target } })
    return [pscustomobject]@{ Path = $Target; GpoLinks = $links } }
function Set-GPRegistryValue { [CmdletBinding()] param([guid]$Guid, [string]$Key, [string[]]$ValueName, [object]$Value, [string]$Type, [string]$Domain, [string]$Server)
    Write-FakeLog "Set-GPRegistryValue $Key $ValueName=$Value ($Type) server=$Server"; Test-FakeFail 'Set-GPRegistryValue'
    $s = Get-FakeState
    $g = @($s.Gpos | Where-Object { [guid]$_.Id -eq $Guid })[0]
    $g.Registry = @(@($g.Registry) + "$Key\$ValueName=$Value")
    $reg = '[{35378EAC-683F-11D2-A89A-00C04FBBCFA2}{D02B1F72-3407-48AE-BA88-E8213C6761F1}]'
    if (-not ([string]$g.gPCMachineExtensionNames).Contains($reg)) {
        $g.gPCMachineExtensionNames = (@(@([regex]::Matches([string]$g.gPCMachineExtensionNames, '\[[^\]]*\]') | ForEach-Object { $_.Value }) + $reg) | Sort-Object) -join '' }
    if (-not (Test-FakeFlag 'version0')) { $g.versionNumber = [int]$g.versionNumber + 1 }
    Save-FakeState $s
    $gpt = Join-Path (Get-FakeGpoFolder $g.Id) 'GPT.ini'
    [IO.File]::WriteAllText($gpt, ([IO.File]::ReadAllText($gpt) -replace 'Version=-?\d+', "Version=$($g.versionNumber)")) }
function Get-GPOReport { [CmdletBinding()] param([Parameter(Position = 0)][guid]$Guid, [Parameter(Position = 1)][string]$ReportType, [string]$Domain, [string]$Server)
    Write-FakeLog "Get-GPOReport server=$Server"; Test-FakeFail 'Get-GPOReport'
    $s = Get-FakeState
    $g = @($s.Gpos | Where-Object { [guid]$_.Id -eq $Guid })[0]
    $ini = Join-Path (Join-Path (Join-Path (Get-FakeGpoFolder $g.Id) 'Machine') 'Scripts') 'psscripts.ini'
    $cmd = ''
    if (Test-Path $ini) { $m = [regex]::Match([IO.File]::ReadAllText($ini), '(?m)^0CmdLine=(.*)$'); if ($m.Success) { $cmd = $m.Groups[1].Value.Trim() } }
    $links = (@($s.Links | Where-Object { $_ -and [guid]$_.GpoId -eq $Guid } | ForEach-Object { "<LinksTo><SOMName>x</SOMName><SOMPath>$($s.Domain.DNSRoot)/$($_.Target)</SOMPath><Enabled>$(([string]$_.Enabled).ToLower())</Enabled></LinksTo>" }) -join '')
    $scr = ''
    if ($cmd) { $scr = "<ExtensionData><Extension xmlns:q1=""http://www.microsoft.com/GroupPolicy/Settings/Scripts"" xmlns:xsi=""http://www.w3.org/2001/XMLSchema-instance"" xsi:type=""q1:Scripts""><q1:Script><q1:Command>$cmd</q1:Command><q1:Type>Startup</q1:Type><q1:Order>0</q1:Order><q1:RunOrder>PSFirst</q1:RunOrder></q1:Script></Extension><Name>Scripts</Name></ExtensionData>" }
    return "<?xml version=""1.0"" encoding=""utf-16""?><GPO xmlns=""http://www.microsoft.com/GroupPolicy/Settings""><Name>$($g.DisplayName)</Name><Computer>$scr</Computer>$links</GPO>" }
function Remove-GPO { [CmdletBinding()] param([guid]$Guid, [string]$Domain, [string]$Server)
    Write-FakeLog "Remove-GPO server=$Server"; Test-FakeFail 'Remove-GPO'
    $s = Get-FakeState
    $s.Gpos = @($s.Gpos | Where-Object { $_ -and [guid]$_.Id -ne $Guid })
    $s.Links = @($s.Links | Where-Object { $_ -and [guid]$_.GpoId -ne $Guid })
    Save-FakeState $s
    Remove-Item -LiteralPath (Get-FakeGpoFolder $Guid.ToString()) -Recurse -Force -ErrorAction SilentlyContinue }
function Remove-GPLink { [CmdletBinding()] param([guid]$Guid, [Parameter(Mandatory, Position = 0)][string]$Target, [string]$Domain, [string]$Server)
    Write-FakeLog "Remove-GPLink server=$Server"; Test-FakeFail 'Remove-GPLink'
    $s = Get-FakeState
    $s.Links = @($s.Links | Where-Object { $_ -and -not ([guid]$_.GpoId -eq $Guid -and $_.Target -eq $Target) })
    Save-FakeState $s }
Export-ModuleMember -Function Get-GPO, New-GPO, New-GPLink, Get-GPInheritance, Set-GPRegistryValue, Get-GPOReport, Remove-GPO, Remove-GPLink
'@
$fakeActiveDirectory = @'
. (Join-Path $PSScriptRoot '../fakestate.ps1')
function Get-ADDomain { [CmdletBinding()] param([string]$Identity, [string]$Server)
    Write-FakeLog "Get-ADDomain server=$Server"; Test-FakeFail 'Get-ADDomain'
    return (Get-FakeState).Domain }
function Get-ADObject { [CmdletBinding(DefaultParameterSetName = 'Identity')] param(
        [Parameter(Mandatory, ParameterSetName = 'Identity')][string]$Identity,
        [Parameter(Mandatory, ParameterSetName = 'Ldap')][string]$LDAPFilter,
        [Parameter(ParameterSetName = 'Ldap')][string]$SearchBase,
        [Parameter(ParameterSetName = 'Ldap')][string]$SearchScope,
        [string]$Server, [string[]]$Properties)
    if ($PSCmdlet.ParameterSetName -eq 'Ldap') {
        # Only the gPLink search the deployer makes: the OUs and the domain that link a GPO.
        Write-FakeLog "Get-ADObject ldap=$LDAPFilter base=$SearchBase server=$Server"; Test-FakeFail 'Get-ADObject-ldap'
        $s = Get-FakeState
        $id = [regex]::Match($LDAPFilter, 'gPLink=\*([^*)]+)\*').Groups[1].Value
        if (-not $id) { throw "fake: unexpected filter $LDAPFilter" }
        $by = [ordered]@{}
        foreach ($l in @($s.Links | Where-Object { $_ })) {
            $flag = 0; if (-not $l.Enabled) { $flag = 1 }
            if (-not $by.Contains($l.Target)) { $by[$l.Target] = '' }
            $by[$l.Target] += "[LDAP://cn={$(([string]$l.GpoId).ToUpper())},cn=policies,cn=system,$($s.Domain.DistinguishedName);$flag]" }
        return @($by.Keys | Where-Object { $by[$_].ToUpper().Contains($id.ToUpper()) } | ForEach-Object { [pscustomobject]@{ DistinguishedName = $_; gPLink = $by[$_] } }) }
    Write-FakeLog "Get-ADObject $Identity server=$Server"
    $s = Get-FakeState
    if ($Identity -match '^CN=\{([0-9A-Fa-f-]+)\},CN=Policies,CN=System,') {
        $id = $Matches[1]
        $g = @($s.Gpos | Where-Object { $_.Id -eq $id })[0]
        if (-not $g) { throw "Cannot find an object with identity: '$Identity'" }
        return [pscustomobject]@{ DistinguishedName = $Identity; ObjectClass = 'groupPolicyContainer'; versionNumber = [int]$g.versionNumber; gPCMachineExtensionNames = $g.gPCMachineExtensionNames } }
    $o = @($s.Objects | Where-Object { $_.DN -eq $Identity })[0]
    if (-not $o) { throw "Cannot find an object with identity: '$Identity'" }
    return [pscustomobject]@{ DistinguishedName = $o.DN; ObjectClass = $o.Class } }
function Set-ADObject { [CmdletBinding()] param([Parameter(Mandatory)][string]$Identity, [string]$Server, [hashtable]$Replace)
    Write-FakeLog "Set-ADObject $($Replace.Keys -join ',') server=$Server"; Test-FakeFail 'Set-ADObject'
    $s = Get-FakeState
    $id = ([regex]::Match($Identity, '\{([0-9A-Fa-f-]+)\}')).Groups[1].Value
    $g = @($s.Gpos | Where-Object { $_.Id -eq $id })[0]
    foreach ($k in $Replace.Keys) {
        if ($k -eq 'versionNumber' -and (Test-FakeFlag 'version0')) { continue }
        if ($k -eq 'gPCMachineExtensionNames' -and (Test-FakeFlag 'nocse')) { continue }
        $g.$k = $Replace[$k] }
    Save-FakeState $s }
function Get-ADComputer { [CmdletBinding()] param([string]$Filter, [string]$SearchBase, [string]$SearchScope, [string]$Server, [string[]]$Properties)
    Write-FakeLog "Get-ADComputer base=$SearchBase server=$Server"
    $s = Get-FakeState
    @($s.Computers | Where-Object { $_.DN.EndsWith(',' + $SearchBase) } | ForEach-Object {
        [pscustomobject]@{ Name = $_.Name; OperatingSystem = $_.OperatingSystem; OperatingSystemVersion = $_.OperatingSystemVersion; primaryGroupID = $_.primaryGroupID } }) }
Export-ModuleMember -Function Get-ADDomain, Get-ADObject, Set-ADObject, Get-ADComputer
'@
$fake = Join-Path $work 'fakemods'
$null = New-Item -ItemType Directory -Force -Path (Join-Path $fake 'GroupPolicy'), (Join-Path $fake 'ActiveDirectory')
[IO.File]::WriteAllText((Join-Path $fake 'fakestate.ps1'), $fakeState + "`n")
[IO.File]::WriteAllText((Join-Path (Join-Path $fake 'GroupPolicy') 'GroupPolicy.psm1'), $fakeGroupPolicy + "`n")
[IO.File]::WriteAllText((Join-Path (Join-Path $fake 'ActiveDirectory') 'ActiveDirectory.psm1'), $fakeActiveDirectory + "`n")

# ---- the stand-in payload: the payload's own check functions and the two constants they read,
# taken from Prerequisites/Install-OpenSSHServer.ps1, with a body that records and exits 7
$t = $null; $e = $null
$past = [System.Management.Automation.Language.Parser]::ParseFile($Payload, [ref]$t, [ref]$e)
$checkNames = 'Read-SshField', 'Get-OptionsEnd', 'Test-KeyOptions', 'ConvertTo-KeyRecord', 'Split-JoinedKeys', 'Get-KeyLineProblem', 'Split-Lines', 'Read-TextFile', 'Get-InputKeys', 'Get-MaskedBytes', 'ConvertTo-NetSpec', 'Test-ShowableValue', 'Get-InputNetworks'
$pfn = @{}
foreach ($f in @($past.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $checkNames -contains $_.Name })) { $pfn[$f.Name] = $f.Extent.Text }
$pconst = @{}
foreach ($a in @($past.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and $_.Left.VariablePath.UserPath -in 'script:KeyTypes', 'script:PrivateKeyText' })) { $pconst[$a.Left.VariablePath.UserPath] = $a.Extent.Text }
$missing = @($checkNames | Where-Object { -not $pfn.ContainsKey($_) }) + @('script:KeyTypes', 'script:PrivateKeyText' | Where-Object { -not $pconst.ContainsKey($_) })
if ($missing.Count) { "FAIL load: not found in ${Payload}: $($missing -join ', ')"; 'TESTS FAILED'; exit 1 }
$standInHead = @'
# Stand-in for Install-OpenSSHServer.ps1: records what it was given, changes nothing.
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string[]]$PublicKey,
    [Parameter(Position = 1)][string[]]$AllowFrom,
    [string]$PublicKeyFile,
    [string]$Source,
    [switch]$KeepPasswordSignIn,
    [string]$DefaultShell,
    [switch]$Banner,
    [switch]$LoginAlert
)
'@
$standInBody = @'
$out = [ordered]@{}
foreach ($k in $PSBoundParameters.Keys) { $v = $PSBoundParameters[$k]; $out[$k] = [ordered]@{ Type = $v.GetType().FullName; Value = $v } }
# what this payload's own input checks make of it, as on a computer
$script:StandInWarnings = @()
function Add-Warning { param([string]$Message) $script:StandInWarnings += $Message }
$ki = Get-InputKeys; $ni = Get-InputNetworks
$out['__KeyErrors'] = @($ki.Errors); $out['__KeyLines'] = @($ki.Keys | ForEach-Object { $_.Line })
$out['__Fingerprints'] = @($ki.Keys | ForEach-Object { $_.Fingerprint }); $out['__NetErrors'] = @($ni.Errors)
$out['__Specs'] = @($ni.Specs | ForEach-Object { $_.Text })
$dest = $env:STANDIN_OUT
if ($dest) { $out | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $dest }
exit 7
'@
function StandIn([string[]]$Functions) {
    (@($standInHead, $pconst['script:KeyTypes'], $pconst['script:PrivateKeyText']) + @($Functions | ForEach-Object { $pfn[$_] }) + $standInBody) -join "`n" }
function Edit-Once([string]$Text, [string]$Old, [string]$New) {
    # one change to the stand-in; the suite stops when the payload's text no longer holds $Old once
    $n = ([regex]::Matches($Text, [regex]::Escape($Old))).Count
    if ($n -ne 1) { throw "the payload's text holds '$Old' $n times, not once: update this suite" }
    return $Text.Replace($Old, $New) }
$pdir = Join-Path $work 'payloads'
$null = New-Item -ItemType Directory -Force -Path $pdir
$cleanText = StandIn $checkNames
try { $variants = [ordered]@{
    'payload-clean.ps1'     = $cleanText
    'payload-broken.ps1'    = "param([string[]]`$PublicKey`n  if ( {`n"
    'payload-nochecks.ps1'  = ($standInHead.Replace('# Stand-in for Install-OpenSSHServer.ps1: records what it was given, changes nothing.', "# Stand-in without the payload's check functions.") + "`nexit 7")
    'payload-nofn.ps1'      = (StandIn @($checkNames | Where-Object { $_ -ne 'Get-InputNetworks' }))
    'payload-badcall.ps1'   = (Edit-Once $cleanText "    if (-not `$Text) { return `$false }`n    `$flags" "    if (-not `$Text) { return `$false }; Invoke-Expression 'Set-Content -LiteralPath `$env:SIM_MARKER -Value ran'`n    `$flags")
    'payload-dyncall.ps1'   = (Edit-Once $cleanText '    $t = ([string]$Text).Trim()' "    `$t = ([string]`$Text).Trim(); `$c = 'Set-Content'; & `$c -LiteralPath `$env:SIM_MARKER -Value ran")
    'payload-computed.ps1'  = (Edit-Once $cleanText $pconst['script:KeyTypes'] '$script:KeyTypes = @(Get-Content -LiteralPath $env:SIM_TYPES)')
    'payload-settwice.ps1'  = (Edit-Once $cleanText "`n`$out = [ordered]@{}" "`nfunction Set-MoreTypes { `$script:KeyTypes += 'ssh-dss' }`n`$out = [ordered]@{}")
    'payload-narrow.ps1'    = (Edit-Once $cleanText ", 'ssh-rsa')" ')')
    'payload-strict.ps1'    = (Edit-Once $cleanText 'x11-forwarding|pty|user-rc' 'x11-forwarding|user-rc')
} } catch { "FAIL load: $($_.Exception.Message)"; 'TESTS FAILED'; exit 1 }
foreach ($n in $variants.Keys) { [IO.File]::WriteAllText((Join-Path $pdir $n), $variants[$n] + "`n") }
$clean = Join-Path $pdir 'payload-clean.ps1'

# ---- made-up keys: public keys of the types and sizes the payload checks (ed25519, ECDSA P-256,
# RSA of 3072 and 1024 bits) and the text of a private key, from a seeded generator
$script:Rng = New-Object System.Random 20261201
function New-TestKey { param([string]$Type, [string]$Comment, [int]$Bits = 0)
    $fields = @(, [System.Text.Encoding]::ASCII.GetBytes($Type))
    if ($Type -eq 'ssh-ed25519') { $pk = New-Object byte[] 32; $script:Rng.NextBytes($pk); $fields += , $pk }
    elseif ($Type -eq 'ecdsa-sha2-nistp256') {
        $q = New-Object byte[] 65; $script:Rng.NextBytes($q); $q[0] = 4
        $fields += , [System.Text.Encoding]::ASCII.GetBytes('nistp256'); $fields += , $q }
    else {
        # an mpint: a zero byte, then the modulus with its top bit set (and odd)
        $n = New-Object byte[] ($Bits / 8 + 1); $script:Rng.NextBytes($n)
        $n[0] = 0; $n[1] = $n[1] -bor 0x80; $n[$n.Length - 1] = $n[$n.Length - 1] -bor 1
        $fields += , [byte[]](1, 0, 1); $fields += , $n }
    $ms = New-Object System.IO.MemoryStream
    foreach ($f in $fields) { $len = [BitConverter]::GetBytes([int]$f.Length); [Array]::Reverse($len); $ms.Write($len, 0, 4); $ms.Write($f, 0, $f.Length) }
    return ($Type + ' ' + [Convert]::ToBase64String($ms.ToArray()) + ' ' + $Comment) }
$ed = New-TestKey 'ssh-ed25519' 'test-ed25519@example'
$ecdsa = New-TestKey 'ecdsa-sha2-nistp256' 'test-ecdsa@example'
$rsa = New-TestKey 'ssh-rsa' 'test-rsa@example' 3072
$r1024 = New-TestKey 'ssh-rsa' 'test-rsa1024@example' 1024
$pb = New-Object byte[] 300; $script:Rng.NextBytes($pb); $pt = [Convert]::ToBase64String($pb)
$priv = '-----BEGIN OPENSSH ' + 'PRIVATE KEY-----' + "`n" + ((0..[Math]::Floor(($pt.Length - 1) / 70) | ForEach-Object { $pt.Substring($_ * 70, [Math]::Min(70, $pt.Length - $_ * 70)) }) -join "`n") + "`n" + '-----END OPENSSH ' + 'PRIVATE KEY-----' + "`n"

# ---- a copy of the deployer with its Windows check and its SYSVOL path replaced
$t = $null; $e = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Script, [ref]$t, [ref]$e)
$src = [IO.File]::ReadAllText($Script)
$fns = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'Get-PlatformProblem', 'Get-SysvolRoot' }, $false)) | Sort-Object { $_.Extent.StartOffset } -Descending
Check 'two functions found to patch' ($fns.Count -eq 2) $fns.Count
foreach ($f in $fns) {
    $stub = if ($f.Name -eq 'Get-PlatformProblem') { "function Get-PlatformProblem { return '' }" } else { 'function Get-SysvolRoot { param([string]$Server, [string]$Fqdn) return $env:FAKE_SYSVOL }' }
    $src = $src.Substring(0, $f.Extent.StartOffset) + $stub + $src.Substring($f.Extent.EndOffset)
}
$deployerVersion = [regex]::Match($src, "(?m)^\`$script:Version\s*=\s*'([^']+)'").Groups[1].Value
$patched = Join-Path $sim 'Deploy-OpenSSH-GPO.ps1'; [IO.File]::WriteAllText($patched, $src)
$a1 = [System.Management.Automation.Language.Parser]::ParseFile($Script, [ref]$t, [ref]$e)
$a2 = [System.Management.Automation.Language.Parser]::ParseFile($patched, [ref]$t, [ref]$e)
$diff = @(Compare-Object @($a1.EndBlock.Statements | ForEach-Object { $_.Extent.Text }) @($a2.EndBlock.Statements | ForEach-Object { $_.Extent.Text }) | Where-Object { $_.SideIndicator -eq '=>' })
Check 'the patched copy differs in those two functions only' ($diff.Count -eq 2 -and @($diff | Where-Object { $_.InputObject -match '^function (Get-PlatformProblem|Get-SysvolRoot) ' }).Count -eq 2) ($diff.InputObject -join ' | ')

# ---- the fake domain
$env:PSModulePath = $fake + [IO.Path]::PathSeparator + $env:PSModulePath
$env:FAKE_STATE = Join-Path $sim 'state.json'; $env:FAKE_SYSVOL = Join-Path $sim 'sysvol'; $env:FAKE_CALLS = Join-Path $sim 'calls.log'; $env:FAKE_FAIL = ''
$null = New-Item -ItemType Directory -Path (Join-Path $env:FAKE_SYSVOL 'Policies')
$ou = 'OU=Access Connectors,DC=example,DC=local'
$state0 = [ordered]@{
    Domain    = [ordered]@{ DNSRoot = 'example.local'; DistinguishedName = 'DC=example,DC=local'; PDCEmulator = 'dc1.example.local'; NetBIOSName = 'EXAMPLE' }
    Objects   = @([ordered]@{ DN = $ou; Class = 'organizationalUnit' }, [ordered]@{ DN = 'OU=Empty,DC=example,DC=local'; Class = 'organizationalUnit' },
                  [ordered]@{ DN = 'CN=Computers,DC=example,DC=local'; Class = 'container' }, [ordered]@{ DN = 'DC=example,DC=local'; Class = 'domainDNS' }, [ordered]@{ DN = 'OU=Domain Controllers,DC=example,DC=local'; Class = 'organizationalUnit' })
    Computers = @([ordered]@{ Name = 'CONNECTOR1'; DN = "CN=CONNECTOR1,$ou"; OperatingSystem = 'Windows Server 2022 Standard'; OperatingSystemVersion = '10.0 (20348)'; primaryGroupID = 515 },
                  [ordered]@{ Name = 'CONNECTOR2'; DN = "CN=CONNECTOR2,OU=Site B,$ou"; OperatingSystem = 'Windows Server 2016 Standard'; OperatingSystemVersion = '10.0 (14393)'; primaryGroupID = 515 },
                  [ordered]@{ Name = 'DC1'; DN = 'CN=DC1,OU=Domain Controllers,DC=example,DC=local'; OperatingSystem = 'Windows Server 2022 Standard'; OperatingSystemVersion = '10.0 (20348)'; primaryGroupID = 516 })
    Gpos      = @()
    Links     = @()
}
$state0 | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $env:FAKE_STATE
function State { Get-Content -LiteralPath $env:FAKE_STATE -Raw | ConvertFrom-Json }
function Gpos([string]$Name) { @((State).Gpos | Where-Object { $_ -and $_.DisplayName -eq $Name }) }

$logs = Join-Path $sim 'logs'
$runner = Join-Path $sim 'runner.ps1'
Set-Content -LiteralPath $runner -Value 'param([string]$S, [string]$C) $p = Import-Clixml -LiteralPath $C; & $S @p; exit $LASTEXITCODE'
$script:runCount = 0
function Run([hashtable]$P, [string]$FailAt = '') {
    $script:runCount++
    $env:FAKE_FAIL = $FailAt
    if (Test-Path $env:FAKE_CALLS) { Remove-Item $env:FAKE_CALLS }
    $P['AuditLog'] = "$logs/"; $P['ErrorLog'] = "$logs/"
    $c = Join-Path $sim ('case-' + [guid]::NewGuid() + '.xml'); $P | Export-Clixml -LiteralPath $c
    $out = (& pwsh -NoLogo -NoProfile -NonInteractive -File $runner $patched $c 2>&1 | Out-String); $script:rc = $LASTEXITCODE
    $script:calls = @(); if (Test-Path $env:FAKE_CALLS) { $script:calls = @(Get-Content $env:FAKE_CALLS) }
    $env:FAKE_FAIL = ''
    return ($out -replace '\s+', ' ')
}
function Merge([hashtable]$A, [hashtable]$B) { $h = $A.Clone(); foreach ($k in $B.Keys) { $h[$k] = $B[$k] }; return $h }
$base = @{ TargetOU = $ou; PublicKey = @($ed); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean }
$go = Merge $base @{ Yes = $true }
$name = 'Deploy OpenSSH Server (Access Connectors)'

# S1 -WhatIf on a new GPO: plan only, nothing made
$o = Run (Merge $base @{ WhatIf = $true })
Check 'S1 whatif: exit 0' ($rc -eq 0) "rc=$rc"
Check 'S1 whatif: no GPO, no link, no folder' ((Gpos $name).Count -eq 0 -and @((State).Links | Where-Object { $_ }).Count -eq 0 -and @(Get-ChildItem (Join-Path $env:FAKE_SYSVOL 'Policies')).Count -eq 0) 'something was made'
Check 'S1 whatif: no change call made' (-not ($calls -match '^(New-GPO|New-GPLink|Set-AD|Set-GP|Remove-)')) ($calls -join '; ')
Check 'S1 whatif: plan shows reach, old OS and new GPO' ($o.Contains('2 under the OU') -and $o.Contains('CONNECTOR2 (Windows Server 2016 Standard)') -and $o.Contains("'$name': new") -and $o.Contains('WhatIf: nothing was changed')) $o

# S2 real run, new GPO
$o = Run $go
$g = @(Gpos $name)
Check 'S2 deploy: exit 0 and PASS' ($rc -eq 0 -and $o.Contains('PASS -')) $o
Check 'S2 deploy: one GPO, tagged' ($g.Count -eq 1 -and $g[0].Description -like '*Made by Deploy-OpenSSH-GPO.ps1*') ($g | ConvertTo-Json -Depth 5)
$gid = $g[0].Id
$root = Join-Path (Join-Path $env:FAKE_SYSVOL 'Policies') ('{' + $gid.ToUpper() + '}')
$startup = Join-Path (Join-Path (Join-Path $root 'Machine') 'Scripts') 'Startup'
Check 'S2 deploy: computer version above 0' (([long]$g[0].versionNumber -band 0xFFFF) -gt 0) $g[0].versionNumber
Check 'S2 deploy: Scripts and Registry extensions registered' ($g[0].gPCMachineExtensionNames -ceq '[{35378EAC-683F-11D2-A89A-00C04FBBCFA2}{D02B1F72-3407-48AE-BA88-E8213C6761F1}][{42B5FAAE-6536-11D2-AE5A-0000F87571E3}{40B6664F-4972-11D1-A7CA-0000F87571E3}]') $g[0].gPCMachineExtensionNames
Check 'S2 deploy: RunComputerPSScriptsFirst set' (@($g[0].Registry) -contains 'HKLM\Software\Policies\Microsoft\Windows\System\RunComputerPSScriptsFirst=1') ($g[0].Registry -join ';')
$links = @((State).Links | Where-Object { $_ })
Check 'S2 deploy: linked once, enabled, to the OU' ($links.Count -eq 1 -and $links[0].Target -eq $ou -and $links[0].Enabled) ($links | ConvertTo-Json)
$gptV = [regex]::Match([IO.File]::ReadAllText((Join-Path $root 'GPT.ini')), 'Version=(-?\d+)').Groups[1].Value
Check 'S2 deploy: GPT.ini version = directory version' ([long]$gptV -eq [long]$g[0].versionNumber) "gpt=$gptV ad=$($g[0].versionNumber)"
Check 'S2 deploy: GPT.ini displayName line kept' ([IO.File]::ReadAllText((Join-Path $root 'GPT.ini')).Contains('displayName=')) 'lost'
$ini = Join-Path (Split-Path $startup) 'psscripts.ini'; $ib = [IO.File]::ReadAllBytes($ini)
Check 'S2 deploy: psscripts.ini UTF-16 LE BOM and content' ($ib[0] -eq 0xFF -and $ib[1] -eq 0xFE -and [IO.File]::ReadAllText($ini) -ceq "[ScriptsConfig]`r`nStartExecutePSFirst=true`r`n[Startup]`r`n0CmdLine=OpenSSHServer-Startup.ps1`r`n0Parameters=`r`n") ([IO.File]::ReadAllText($ini))
Check 'S2 deploy: Shutdown folder made too' (Test-Path (Join-Path (Split-Path $startup) 'Shutdown')) 'missing'
Check 'S2 deploy: payload bytes identical' ([Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $startup 'Install-OpenSSHServer.ps1'))) -ceq [Convert]::ToBase64String([IO.File]::ReadAllBytes($clean))) 'differs'
$set = Get-Content (Join-Path $startup 'OpenSSHServer-Settings.json') -Raw | ConvertFrom-Json
Check 'S2 deploy: settings hold the key and the address' ($set.Parameters.PublicKey[0] -ceq $ed -and $set.Parameters.AllowFrom[0] -eq '10.0.0.0/24') ($set | ConvertTo-Json -Depth 5)
$allFiles = @(Get-ChildItem -LiteralPath $startup -File | ForEach-Object { $_.FullName }) + $ini
Check 'S2 deploy: every file it wrote is plain ASCII (psscripts.ini: UTF-16 of ASCII)' (-not @($allFiles | Where-Object { $_ -notlike '*psscripts.ini' -and ([IO.File]::ReadAllBytes($_) | Where-Object { $_ -gt 127 }) })) 'non-ascii'
$servers = @($calls | Select-Object -Skip 1 | ForEach-Object { if ($_ -match 'server=(\S*)') { $Matches[1] } } | Sort-Object -Unique)
Check 'S2 deploy: first call finds the domain (no -Server); every later call goes to the PDC emulator' ($calls[0] -eq 'Get-ADDomain server=') $calls[0]
Check 'S2 deploy: every later call went to one DC, the PDC emulator' ($servers.Count -eq 1 -and $servers[0] -eq 'dc1.example.local') ($servers -join ',')
$iLink = [array]::FindIndex([string[]]$calls, [Predicate[string]]{ param($x) $x -like 'New-GPLink*' })
$iLastSet = -1; for ($i = 0; $i -lt $calls.Count; $i++) { if ($calls[$i] -like 'Set-AD*' -or $calls[$i] -like 'Set-GP*' -or $calls[$i] -like 'Get-GPOReport*') { $iLastSet = $i } }
Check 'S2 deploy: linked only after every change and the check' ($iLink -gt $iLastSet -and $iLink -ge 0) ($calls -join "`n")

$lb = [IO.File]::ReadAllBytes((Join-Path $startup 'OpenSSHServer-Startup.ps1')); $lt = [Text.Encoding]::ASCII.GetString($lb)
Check 'S2 deploy: wrapper has Windows line ends only, and its version line' (($lt -split "`r`n").Count -gt 20 -and -not ($lt -replace "`r`n", '').Contains("`n") -and $lt.StartsWith('# OpenSSHServer-Startup.ps1 - written by Deploy-OpenSSH-GPO.ps1 ' + $deployerVersion + '.')) ($lt.Substring(0, 80))
$sj = [IO.File]::ReadAllText((Join-Path $startup 'OpenSSHServer-Settings.json'))
Check 'S2 deploy: settings file has Windows line ends only' (-not ($sj -replace "`r`n", '').Contains("`n")) 'LF'
# S3 the startup wrapper, run as Group Policy would run it, hands real types to the payload
$env:STANDIN_OUT = Join-Path $sim 'standin.json'
& pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $startup 'OpenSSHServer-Startup.ps1') | Out-Null; $lrc = $LASTEXITCODE
$got = Get-Content $env:STANDIN_OUT -Raw | ConvertFrom-Json
Check 'S3 wrapper: payload exit code passed on (7)' ($lrc -eq 7) "rc=$lrc"
Check 'S3 wrapper: -PublicKey arrives as String[] holding the key' ($got.PublicKey.Type -eq 'System.String[]' -and $got.PublicKey.Value[0] -ceq $ed) ($got | ConvertTo-Json -Depth 5)
Check 'S3 wrapper: -AllowFrom arrives as String[]' ($got.AllowFrom.Type -eq 'System.String[]') ($got.AllowFrom | ConvertTo-Json)
Remove-Item $env:STANDIN_OUT
Rename-Item (Join-Path $startup 'Install-OpenSSHServer.ps1') 'held.ps1'
& pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $startup 'OpenSSHServer-Startup.ps1') | Out-Null; $lrc = $LASTEXITCODE
Check 'S3 wrapper: payload not replicated yet -> exit 2, nothing run' ($lrc -eq 2 -and -not (Test-Path $env:STANDIN_OUT)) "rc=$lrc"
Rename-Item (Join-Path $startup 'held.ps1') 'Install-OpenSSHServer.ps1'

# S4 rerun -WhatIf with other settings: the plan lists what changes, nothing is changed
$v0 = (Gpos $name)[0].versionNumber
$o = Run @{ TargetOU = $ou; PublicKey = @($ed, $rsa); PayloadPath = $clean; PayloadParameters = @{ Source = '\\fs.example.local\FoD'; KeepPasswordSignIn = $true }; AllowFromAnyAddress = $true; WhatIf = $true }
Check 'S4 rerun whatif: exit 0, version unchanged' ($rc -eq 0 -and (Gpos $name)[0].versionNumber -eq $v0) "rc=$rc"
Check 'S4 rerun whatif: lists the changes' ($o.Contains('keys: 1 before, 2 after (1 added, 0 removed)') -and $o.Contains('-AllowFrom is no longer given') -and $o.Contains('-Source is new') -and $o.Contains('-KeepPasswordSignIn is now on: where an earlier run turned password sign-in off, it stays off') -and $o.Contains('linked already') -and $o.Contains('Linked now OU=Access Connectors,DC=example,DC=local (enabled)') -and $o.Contains('Allowed from ANY address')) $o

# S5 rerun for real with those settings; a read-only psscripts.ini is overwritten
Set-ItemProperty -LiteralPath $ini -Name IsReadOnly -Value $true
$o = Run @{ TargetOU = $ou; PublicKey = @($ed, $rsa); PayloadPath = $clean; PayloadParameters = @{ Source = '\\fs.example.local\FoD'; KeepPasswordSignIn = $true }; AllowFromAnyAddress = $true; Yes = $true }
$g = @(Gpos $name)
Check 'S5 rerun: exit 0, same GPO, version raised' ($rc -eq 0 -and $g.Count -eq 1 -and $g[0].Id -eq $gid -and ([long]$g[0].versionNumber -band 0xFFFF) -gt ([long]$v0 -band 0xFFFF)) "rc=$rc v0=$v0 v1=$($g[0].versionNumber)"
Check 'S5 rerun: still one link' (@((State).Links | Where-Object { $_ }).Count -eq 1) ((State).Links | ConvertTo-Json)
Check 'S5 rerun: no New-GPO, no New-GPLink' (-not ($calls -match '^(New-GPO|New-GPLink)')) ($calls -join '; ')
$set = Get-Content (Join-Path $startup 'OpenSSHServer-Settings.json') -Raw | ConvertFrom-Json
Check 'S5 rerun: settings replaced' (@($set.Parameters.PublicKey).Count -eq 2 -and -not $set.Parameters.AllowFrom -and $set.Parameters.Source -eq '\\fs.example.local\FoD' -and $set.Parameters.KeepPasswordSignIn -eq $true) ($set | ConvertTo-Json -Depth 5)
$env:STANDIN_OUT = Join-Path $sim 'standin.json'
& pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $startup 'OpenSSHServer-Startup.ps1') | Out-Null
$got = Get-Content $env:STANDIN_OUT -Raw | ConvertFrom-Json
Check 'S5 wrapper: switch arrives as SwitchParameter, share path as String' ($got.KeepPasswordSignIn.Type -eq 'System.Management.Automation.SwitchParameter' -and $got.Source.Type -eq 'System.String' -and $got.Source.Value -eq '\\fs.example.local\FoD' -and -not $got.AllowFrom) ($got | ConvertTo-Json -Depth 5)
Remove-Item $env:STANDIN_OUT; Remove-Item Env:STANDIN_OUT

# S6..S9 a failure in a new GPO: the GPO made by the run is deleted, nothing is linked
foreach ($case in @(@('Set-GPRegistryValue', 'S6'), @('Set-ADObject', 'S7'), @('version0', 'S8'), @('nocse', 'S8b'), @('New-GPLink', 'S9'))) {
    $n2 = 'Test GPO ' + $case[1]
    $o = Run (Merge $go @{ GpoName = $n2 }) $case[0]
    Check "$($case[1]) fail at $($case[0]): exit 1" ($rc -eq 1) "rc=$rc"
    Check "$($case[1]) fail at $($case[0]): GPO deleted again, no link, no folder" ((Gpos $n2).Count -eq 0 -and @((State).Links | Where-Object { $_ }).Count -eq 1 -and @(Get-ChildItem (Join-Path $env:FAKE_SYSVOL 'Policies')).Count -eq 1) $o
    Check "$($case[1]) fail at $($case[0]): says so" ($o.Contains('was deleted again') -and $o.Contains('Stopped while trying to')) $o
    if ($case[0] -ne 'New-GPLink') { Check "$($case[1]) fail at $($case[0]): New-GPLink never called" (-not ($calls -match '^New-GPLink')) ($calls -join '; ') }
}
$o = Run (Merge $go @{ GpoName = 'Test GPO S8 detail' }) 'version0'
Check 'S8 version 0 is named as the reason' ($o.Contains('computer version is 0')) $o

# S10 a failure on the existing GPO: it is left in place, its earlier link stays
$o = Run $go 'Set-ADObject'
Check 'S10 existing GPO, failure: exit 1, GPO and link kept' ($rc -eq 1 -and (Gpos $name).Count -eq 1 -and @((State).Links | Where-Object { $_ }).Count -eq 1) $o
Check 'S10 existing GPO, failure: says it existed before' ($o.Contains('existed before this run')) $o

# S11 an existing GPO not made by this script is refused
$s = State; $s.Gpos = @(@($s.Gpos) + [pscustomobject]@{ Id = [guid]::NewGuid().ToString(); DisplayName = 'Someone Else'; Description = 'hand made'; versionNumber = 5; gPCMachineExtensionNames = ''; GpoStatus = 'AllSettingsEnabled'; Registry = @() }); $s | ConvertTo-Json -Depth 10 | Set-Content $env:FAKE_STATE
$o = Run (Merge $go @{ GpoName = 'Someone Else' })
Check 'S11 GPO not made by this script: refused, no change call' ($rc -eq 1 -and $o.Contains('was not made by this script') -and -not ($calls -match '^(New-|Set-|Remove-)')) $o
# S12 two GPOs with one name are refused
$s = State; $s.Gpos = @(@($s.Gpos) + [pscustomobject]@{ Id = [guid]::NewGuid().ToString(); DisplayName = 'Someone Else'; Description = 'twin'; versionNumber = 1; gPCMachineExtensionNames = ''; GpoStatus = 'AllSettingsEnabled'; Registry = @() }); $s | ConvertTo-Json -Depth 10 | Set-Content $env:FAKE_STATE
$o = Run (Merge $go @{ GpoName = 'Someone Else' })
Check 'S12 two GPOs of one name: refused' ($rc -eq 1 -and $o.Contains("2 GPOs are named 'Someone Else'")) $o
# S13 OU not in the directory, and an OU-looking DN that is a container
$o = Run (Merge $go @{ TargetOU = 'OU=Nowhere,DC=example,DC=local' })
Check 'S13 unknown OU: refused at precheck' ($rc -eq 1 -and $o.Contains('was not found in example.local') -and -not ($calls -match '^(New-|Set-)')) $o
# S14 an empty OU: plan says so, deploy works
$o = Run (Merge $base @{ TargetOU = 'OU=Empty,DC=example,DC=local'; GpoName = 'Test GPO S14'; WhatIf = $true })
Check 'S14 empty OU: plan says none yet' ($rc -eq 0 -and $o.Contains('none under the OU yet')) $o
# S15 New-GPO reports "already exists" after making it (the race): the run carries on with it
$o = Run (Merge $go @{ GpoName = 'Test GPO S15' }) 'New-GPO-race'
Check 'S15 New-GPO race: exit 0, one GPO, linked' ($rc -eq 0 -and (Gpos 'Test GPO S15').Count -eq 1 -and @((State).Links | Where-Object { $_ -and $_.GpoId -eq (Gpos 'Test GPO S15')[0].Id }).Count -eq 1) $o
# S16 a link that exists but is disabled is reported, and left disabled
$s = State; foreach ($l in $s.Links) { if ($l.GpoId -eq $gid) { $l.Enabled = $false } }; $s | ConvertTo-Json -Depth 10 | Set-Content $env:FAKE_STATE
$o = Run $go
Check 'S16 disabled link: PASS with a warning, still disabled' ($rc -eq 0 -and $o.Contains('the link is DISABLED') -and $o.Contains('Set-GPLink -Guid') -and -not @((State).Links | Where-Object { $_.GpoId -eq $gid })[0].Enabled) $o
# S17 Get-GPOReport failing is a note, not a failure
$o = Run $go 'Get-GPOReport'
Check 'S17 report unreadable: still PASS, with a note' ($rc -eq 0 -and $o.Contains('The GPO report could not be read')) $o
# S18 removing the GPO made by a failed run fails too: says what is left and how to remove it
$o = Run (Merge $go @{ GpoName = 'Test GPO S18' }) 'Set-GPRegistryValue,Remove-GPO'
Check 'S18 undo fails: names the GPO left behind, unlinked, and the command' ($rc -eq 1 -and $o.Contains('could not be deleted') -and $o.Contains('It is not linked anywhere') -and $o.Contains('Remove-GPO -Guid')) $o

# ---- the review findings, F1 to F9
$empty = 'OU=Empty,DC=example,DC=local'
$dcou  = 'OU=Domain Controllers,DC=example,DC=local'
function Fp([string]$Line) { $b = [Convert]::FromBase64String(($Line -split ' ')[1]); $h = [Security.Cryptography.SHA256]::Create(); try { 'SHA256:' + [Convert]::ToBase64String($h.ComputeHash($b)).TrimEnd('=') } finally { $h.Dispose() } }

# F2: -AllowFrom is required, or -AllowFromAnyAddress
$o = Run @{ TargetOU = $ou; PublicKey = @($ed); PayloadPath = $clean; GpoName = 'Test GPO F2'; Yes = $true }
Check 'F2 no -AllowFrom: refused at args, TCP 22 from ANY address, nothing read' ($rc -eq 1 -and $o.Contains('-AllowFrom is required') -and $o.Contains('accepts TCP 22 from ANY address') -and -not $o.Contains('password sign-in from ANY') -and $calls.Count -eq 0) $o
$o = Run @{ TargetOU = $ou; PublicKey = @($ed); PayloadPath = $clean; GpoName = 'Test GPO F2'; Yes = $true; PayloadParameters = @{ KeepPasswordSignIn = $true } }
Check 'F2 no -AllowFrom with KeepPasswordSignIn: password sign-in from ANY address' ($rc -eq 1 -and $o.Contains('password sign-in from ANY address')) $o
$o = Run @{ TargetOU = $ou; PublicKey = @($ed); PayloadPath = $clean; GpoName = 'Test GPO F2'; AllowFromAnyAddress = $true; WhatIf = $true; PayloadParameters = @{ KeepPasswordSignIn = $true } }
Check 'F2 -AllowFromAnyAddress: the plan says ANY address, and password sign-in too' ($rc -eq 0 -and $o.Contains('Allowed from ANY address (-AllowFromAnyAddress)') -and $o.Contains('password sign-in from ANY address too')) $o
$o = Run @{ TargetOU = $ou; PublicKey = @($ed); PayloadPath = $clean; GpoName = 'Test GPO F2'; AllowFrom = @('10.0.0.0/24'); AllowFromAnyAddress = $true; WhatIf = $true }
Check 'F2 both: [ignored] -AllowFromAnyAddress, limited to -AllowFrom' ($rc -eq 0 -and $o.Contains('[ignored] -AllowFromAnyAddress has no effect') -and $o.Contains('Allowed from 10.0.0.0/24')) $o
$o = Run @{ TargetOU = $ou; PublicKey = @($ed); PayloadPath = $clean; GpoName = 'Test GPO F2'; AllowFrom = @('10.0.0.0/24'); WhatIf = $true }
Check 'F2 a clean command line: no [note] or [ignored] line' ($rc -eq 0 -and -not $o.Contains('[note]') -and -not $o.Contains('[ignored]')) $o

# F5: a YES before any change; -Yes for a run with no terminal
$o = Run @{ TargetOU = $ou; PublicKey = @($ed); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F5' }
Check 'F5 no -Yes and no terminal: refused after the plan, nothing changed' ($rc -eq 1 -and $o.Contains('PLAN - nothing has been changed yet') -and $o.Contains('no terminal to type YES in') -and (Gpos 'Test GPO F5').Count -eq 0 -and -not ($calls -match '^(New-|Set-|Remove-)')) $o
$o = Run @{ TargetOU = $ou; PublicKey = @($ed); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F5'; Yes = $true; WhatIf = $true }
Check 'F5 -Yes with -WhatIf: [ignored]' ($rc -eq 0 -and $o.Contains('[ignored] -Yes has no effect with -WhatIf')) $o

# F7: domain controllers under -TargetOU
$o = Run @{ TargetOU = $dcou; PublicKey = @($ed); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F7'; Yes = $true }
Check 'F7 an OU with a DC: refused after the plan, named, nothing changed' ($rc -eq 1 -and $o.Contains('PLAN - nothing has been changed yet') -and $o.Contains('1 domain controller(s) are under -TargetOU: DC1') -and (Gpos 'Test GPO F7').Count -eq 0 -and -not ($calls -match '^(New-|Set-|Remove-)')) $o
$o = Run @{ TargetOU = 'DC=example,DC=local'; AllowDomainRoot = $true; PublicKey = @($ed); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F7'; WhatIf = $true }
Check 'F7 domain root with -AllowDomainRoot only: refused, the DCs are under it' ($rc -eq 1 -and $o.Contains('domain controller(s) are under -TargetOU: DC1')) $o
$o = Run @{ TargetOU = 'DC=example,DC=local'; AllowDomainRoot = $true; AllowDomainControllers = $true; PublicKey = @($ed); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F7'; WhatIf = $true }
Check 'F7 domain root with both switches: plan, exit 0, DCs shown' ($rc -eq 0 -and $o.Contains('of them are domain controllers: DC1')) $o
$o = Run @{ TargetOU = $dcou; AllowDomainControllers = $true; PublicKey = @($ed); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F7'; Yes = $true }
Check 'F7 -AllowDomainControllers: made and linked' ($rc -eq 0 -and (Gpos 'Test GPO F7').Count -eq 1 -and $o.Contains('PASS -')) $o
$o = Run @{ TargetOU = $empty; AllowDomainControllers = $true; PublicKey = @($ed); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F7b'; WhatIf = $true }
Check 'F7 -AllowDomainControllers with no DC: [ignored]' ($rc -eq 0 -and $o.Contains('[ignored] -AllowDomainControllers has no effect')) $o

# F6: a GPO linked to another OU as well
$o = Run (Merge $go @{ TargetOU = $empty })
Check 'F6 same GPO, second OU: refused after the plan, names the other OU' ($rc -eq 1 -and $o.Contains('is linked to another OU as well: OU=Access Connectors,DC=example,DC=local') -and $o.Contains('ANOTHER OU') -and -not ($calls -match '^(New-|Set-|Remove-)')) $o
$o = Run (Merge $go @{ TargetOU = $empty; AllowOtherLinks = $true })
$ml = @((State).Links | Where-Object { $_ -and $_.GpoId -eq $gid })
Check 'F6 -AllowOtherLinks: linked to both OUs' ($rc -eq 0 -and $ml.Count -eq 2) $o
$o = Run $go
Check 'F6 rerun for the first OU: refused too, it is linked to the second' ($rc -eq 1 -and $o.Contains("is linked to another OU as well: $empty")) $o
$o = Run (Merge $base @{ GpoName = 'Test GPO S15'; AllowOtherLinks = $true; WhatIf = $true })
Check 'F6 -AllowOtherLinks on a GPO linked once: [ignored]' ($rc -eq 0 -and $o.Contains('[ignored] -AllowOtherLinks has no effect')) $o
$o = Run (Merge $go @{ TargetOU = $empty }) 'Get-ADObject-ldap'
Check 'F6 links unreadable: refused at precheck, nothing changed' ($rc -eq 1 -and $o.Contains('could not be read') -and -not ($calls -match '^(New-|Set-|Remove-)')) $o

# F4: two keys in one -PublicKey string, as powershell -File passes 'k1','k2'
$o = Run @{ TargetOU = $ou; PublicKey = @("$ed,$ecdsa"); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F4'; WhatIf = $true }
Check 'F4 comma-joined keys: two keys in the plan' ($rc -eq 0 -and $o.Contains('Key 1 ssh-ed25519 ' + (Fp $ed)) -and $o.Contains('Key 2 ecdsa-sha2-nistp256 ' + (Fp $ecdsa))) $o
$ep = $ecdsa -split ' '; $cutKey = $ep[0] + ' ' + $ep[1].Substring(0, 60) + ' cut@example'
$o = Run @{ TargetOU = $ou; PublicKey = @("$ed, $cutKey"); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F4'; WhatIf = $true }
Check 'F4 comma-joined keys, the second damaged: refused at args' ($rc -eq 1 -and $o.Contains('-PublicKey value 1, line 2: the ecdsa-sha2-nistp256 key data does not decode: the line is damaged or cut off.')) $o
$kf = Join-Path $sim 'two-on-one-line.pub'; Set-Content -LiteralPath $kf -Value "$ed,$ecdsa"
$o = Run @{ TargetOU = $ou; PublicKeyFile = $kf; AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F4'; Yes = $true }
$g4 = @(Gpos 'Test GPO F4')
$s4 = Get-Content (Join-Path (Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $env:FAKE_SYSVOL 'Policies') ('{' + $g4[0].Id.ToUpper() + '}')) 'Machine') 'Scripts') 'Startup') 'OpenSSHServer-Settings.json') -Raw | ConvertFrom-Json
Check 'F4 a key file line with two keys: two keys in the settings' ($rc -eq 0 -and @($s4.Parameters.PublicKey).Count -eq 2 -and $s4.Parameters.PublicKey[1] -ceq $ecdsa) ($s4 | ConvertTo-Json -Depth 5)

# F8: -DefaultShell is checked against the payload's three names
$o = Run @{ TargetOU = $ou; PublicKey = @($ed); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F8'; WhatIf = $true; PayloadParameters = @{ DefaultShell = 'PowerShel7' } }
Check 'F8 -DefaultShell typo: refused at args' ($rc -eq 1 -and $o.Contains("-DefaultShell 'PowerShel7': the payload takes None, WindowsPowerShell or PowerShell7 only")) $o
$o = Run @{ TargetOU = $ou; PublicKey = @($ed); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F8'; WhatIf = $true; PayloadParameters = @{ DefaultShell = '' } }
Check 'F8 -DefaultShell empty: refused at args' ($rc -eq 1 -and $o.Contains("-DefaultShell '': the payload takes")) $o
$o = Run @{ TargetOU = $ou; PublicKey = @($ed); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F8'; WhatIf = $true; PayloadParameters = @{ DefaultShell = ' powershell7 ' } }
Check 'F8 -DefaultShell powershell7 (any case, spaces): accepted, with a note' ($rc -eq 0 -and $o.Contains('[note] -DefaultShell PowerShell7')) $o
$o = Run @{ TargetOU = $ou; PublicKey = @($ed); AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO F8'; WhatIf = $true; PayloadParameters = @{ DefaultShell = 'WindowsPowerShell' } }
Check 'F8 -DefaultShell WindowsPowerShell: accepted, no note' ($rc -eq 0 -and -not $o.Contains('[note]')) $o

# F1: a rerun that takes a key out, or changes its options, says what happens
$f1 = @{ TargetOU = $empty; GpoName = 'Test GPO F1'; AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean }
$o = Run (Merge $f1 @{ PublicKey = @($ed, $rsa); Yes = $true })
Check 'F1 setup: made with two keys' ($rc -eq 0) $o
$o = Run (Merge $f1 @{ PublicKey = @($ed); WhatIf = $true })
Check 'F1 a key taken out: counted, and named as still trusted where the GPO ran' ($rc -eq 0 -and $o.Contains('keys: 2 before, 1 after (0 added, 1 removed)') -and $o.Contains('1 key(s) taken out of the GPO only: the computers that already ran it keep trusting them') -and $o.Contains('ssh-rsa ' + (Fp $rsa))) $o
$o = Run (Merge $f1 @{ PublicKey = @(('from="10.0.0.0/24" ' + $ed), $rsa); WhatIf = $true })
Check 'F1 options changed: computers that trust the key keep the old line' ($rc -eq 0 -and $o.Contains('1 key(s) now have other authorized_keys options') -and -not $o.Contains('taken out')) $o
$o = Run (Merge $f1 @{ PublicKey = @($rsa, $ed); WhatIf = $true })
Check 'F1 order only: the same keys' ($rc -eq 0 -and $o.Contains('keys: the same 2; only their order or comments change')) $o
$o = Run (Merge $f1 @{ PublicKey = @($ed, $rsa); WhatIf = $true; PayloadParameters = @{ KeepPasswordSignIn = $true; Banner = $true } })
Check 'F1 KeepPasswordSignIn turned on: not turned back on where it is off' ($rc -eq 0 -and $o.Contains('-KeepPasswordSignIn is now on: where an earlier run turned password sign-in off, it stays off') -and $o.Contains('-Banner is new: true')) $o
$o = Run (Merge $f1 @{ PublicKey = @($ed, $rsa); Yes = $true; PayloadParameters = @{ KeepPasswordSignIn = $true; Banner = $true } })
$o = Run (Merge $f1 @{ PublicKey = @($ed, $rsa); WhatIf = $true; PayloadParameters = @{ Banner = $false } })
Check 'F1 switches turned off: password sign-in goes off; the banner is not taken back' ($rc -eq 0 -and $o.Contains('-KeepPasswordSignIn is no longer on: at their next restart the computers turn password sign-in off') -and $o.Contains('-Banner is no longer given (was true)') -and $o.Contains('is not taken back')) $o
$o = Run (Merge $f1 @{ PublicKey = @($ed, $rsa); AllowFrom = $null; AllowFromAnyAddress = $true; WhatIf = $true; PayloadParameters = @{ KeepPasswordSignIn = $true; Banner = $true } })
Check 'F1 -AllowFrom dropped: the old limit stays, new installs get ANY address' ($rc -eq 0 -and $o.Contains('-AllowFrom is no longer given (was ["10.0.0.0/24"]): the computers that ran it before keep that limit, and a computer that installs OpenSSH Server from now on accepts TCP 22 from ANY address')) $o

# F9: the error log has the line where it stopped
$el = @(Get-Content (Join-Path $logs 'deploy-openssh-gpo-errors.log'))
$iDep = [array]::FindIndex([string[]]$el, [Predicate[string]]{ param($x) $x -match '\[deploy\] Stopped while trying to' })
Check 'F9 a deploy failure: the next error-log line is the script line and statement' ($iDep -ge 0 -and $el[$iDep + 1] -match '^\S+ \[ERROR\]   at line \d+( of [^:]+)?: \S') ($el[$iDep..($iDep + 1)] -join ' || ')
$iChk = [array]::FindIndex([string[]]$el, [Predicate[string]]{ param($x) $x -match '\[deploy\] Stopped while trying to check the GPO: the finished GPO failed its check' })
Check 'F9 a failure thrown by this script: its own line and statement, no file name' ($iChk -ge 0 -and $el[$iChk + 1] -match '^\S+ \[ERROR\]   at line \d+: if \(\$check\.Problems\.Count\) \{ throw') ($el[$iChk..($iChk + 1)] -join ' || ')
$iPre = [array]::FindIndex([string[]]$el, [Predicate[string]]{ param($x) $x -match '\[precheck\] -TargetOU .OU=Nowhere' })
Check 'F9 a precheck failure (thrown in the fake AD module): that file named' ($iPre -ge 0 -and $el[$iPre + 1] -match 'at line \d+ of ActiveDirectory\.psm1: ') ($el[$iPre..($iPre + 1)] -join ' || ')

# F3: no temporary file is left in SYSVOL, and the wrapper fails closed on bad settings
$tmps = @(Get-ChildItem -LiteralPath $env:FAKE_SYSVOL -Recurse -File -Filter '*.tmp')
Check 'F3 no .tmp file left in any GPO folder' ($tmps.Count -eq 0) ($tmps.FullName -join ', ')
$env:STANDIN_OUT = Join-Path $sim 'standin.json'; if (Test-Path $env:STANDIN_OUT) { Remove-Item $env:STANDIN_OUT }
$sf = Join-Path $startup 'OpenSSHServer-Settings.json'; $keep = [IO.File]::ReadAllBytes($sf)
[IO.File]::WriteAllBytes($sf, $keep[0..59])
& pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $startup 'OpenSSHServer-Startup.ps1') 2>&1 | Out-Null; $lrc = $LASTEXITCODE
Check 'F3 wrapper: cut-short settings -> exit 3, payload not run' ($lrc -eq 3 -and -not (Test-Path $env:STANDIN_OUT)) "rc=$lrc"
[IO.File]::WriteAllText($sf, '{ "Parameters": { "AllowFrom": ["10.0.0.0/24"] } }')
& pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $startup 'OpenSSHServer-Startup.ps1') 2>&1 | Out-Null; $lrc = $LASTEXITCODE
Check 'F3 wrapper: settings with no key -> exit 3, payload not run' ($lrc -eq 3 -and -not (Test-Path $env:STANDIN_OUT)) "rc=$lrc"
[IO.File]::WriteAllText($sf, ('{ "Parameters": { "PublicKey": ["' + $ed + '"], "NoSuchParameter": 1 } }'))
& pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $startup 'OpenSSHServer-Startup.ps1') 2>&1 | Out-Null; $lrc = $LASTEXITCODE
Check 'F3 wrapper: payload cannot start (unknown parameter) -> exit 1' ($lrc -eq 1 -and -not (Test-Path $env:STANDIN_OUT)) "rc=$lrc"
[IO.File]::WriteAllBytes($sf, $keep)
& pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $startup 'OpenSSHServer-Startup.ps1') 2>&1 | Out-Null; $lrc = $LASTEXITCODE
Check 'F3 wrapper: good settings again -> the payload runs, its exit code (7)' ($lrc -eq 7 -and (Test-Path $env:STANDIN_OUT)) "rc=$lrc"
Remove-Item $env:STANDIN_OUT -ErrorAction SilentlyContinue; Remove-Item Env:STANDIN_OUT

# ---- G1: the keys are checked by the payload's own functions, as on every computer
$privLines = @($priv -split "`r?`n" | Where-Object { $_ -and $_ -notmatch '^-----' })
$blobs = @($ed, $rsa, $ecdsa, $r1024 | ForEach-Object { ($_ -split ' ')[1] })
function KeyData([string]$Text) {
    # any piece of key data, public or private, in $Text
    foreach ($b in $blobs) { if ($Text.Contains($b.Substring(20, 24))) { return $true } }
    foreach ($l in $privLines) { if ($l.Length -ge 24 -and $Text.Contains($l.Substring(0, 24))) { return $true } }
    return $false }
$g = @{ TargetOU = $ou; AllowFrom = @('10.0.0.0/24'); PayloadPath = $clean; GpoName = 'Test GPO G1'; WhatIf = $true }
$o = Run (Merge $g @{ PublicKey = @("foo bar $ed") })
Check 'G1 text in front that sshd does not read as options: refused at args, nothing read' ($rc -eq 1 -and $o.Contains('-PublicKey value 1: there is text in front of the ssh-ed25519 key that sshd does not read as options') -and $calls.Count -eq 0 -and -not (KeyData $o)) $o
$o = Run (Merge $g @{ PublicKey = @("foo=bar $ed") })
Check 'G1 an option sshd does not know: refused' ($rc -eq 1 -and $o.Contains('there is text in front of the ssh-ed25519 key') -and -not (KeyData $o)) $o
$o = Run (Merge $g @{ PublicKey = @('from="10.0.0.0/24 ' + $ed) })
Check 'G1 an option with its quote left open: refused' ($rc -eq 1 -and $o.Contains('-PublicKey value 1:') -and -not (KeyData $o)) $o
$opt = 'from="10.0.0.0/24",no-pty,no-port-forwarding ' + $ed
$o = Run (Merge $g @{ PublicKey = @($opt) })
Check 'G1 options sshd reads: accepted, shown as options' ($rc -eq 0 -and $o.Contains('Key 1 ssh-ed25519 ' + (Fp $ed) + ' test-ed25519@example, with authorized_keys options')) $o
$o = Run (Merge $g @{ PublicKey = @("$ed $ecdsa") })
Check 'G1 two keys joined by a space: two keys, neither shown in full' ($rc -eq 0 -and $o.Contains('Key 1 ssh-ed25519 ' + (Fp $ed) + ' test-ed25519@example') -and $o.Contains('Key 2 ecdsa-sha2-nistp256 ' + (Fp $ecdsa)) -and -not (KeyData $o)) $o
$o = Run (Merge $g @{ PublicKey = @($ed + ' from="10.0.0.0/24" ' + $ecdsa) })
Check 'G1 joined keys with options between them: refused as unclear' ($rc -eq 1 -and $o.Contains('several keys run together') -and -not (KeyData $o)) $o
$o = Run (Merge $g @{ PublicKey = @(($ed -replace ' ', [string][char]0xA0)) })
Check 'G1 no-break spaces between the fields: accepted, as the payload reads them' ($rc -eq 0 -and $o.Contains('Key 1 ssh-ed25519 ' + (Fp $ed))) $o
$o = Run (Merge $g @{ PublicKey = @($r1024) })
Check 'G1 RSA of 1024 bits: the payload''s own warning as a note' ($rc -eq 0 -and $o.Contains('[note] -PublicKey value 1: ssh-rsa key of only 1024 bits; consider an ssh-ed25519 key.')) $o
$o = Run (Merge $g @{ PublicKey = @("# $ed") })
Check 'G1 a -PublicKey value that is only a # comment: named, and no key is given' ($rc -eq 1 -and $o.Contains('[note] -PublicKey value 1 holds no key: a line that starts with # is a comment, which the payload skips.') -and $o.Contains('No public key given.')) $o
$o = Run (Merge $g @{ PublicKey = @($priv) })
Check 'G1 a private key as -PublicKey: refused, nothing of it shown' ($rc -eq 1 -and $o.Contains('-PublicKey value 1 is a PRIVATE key') -and -not (KeyData $o)) $o
$kf = Join-Path $sim 'g1-keys.pub'
[IO.File]::WriteAllText($kf, "# admins`n$ed`nssh-rsa AAAAB3NzaC1yc2E short@example`n`n")
$o = Run (Merge $g @{ PublicKeyFile = $kf })
Check 'G1 a key file with a cut-off line 3: refused, named by its line' ($rc -eq 1 -and $o.Contains('-PublicKeyFile line 3: the ssh-rsa key data does not decode') -and -not (KeyData $o)) $o
[IO.File]::WriteAllText($kf, "$ed,$ecdsa, $($rsa.Substring(0, 60))`n")
$o = Run (Merge $g @{ PublicKeyFile = $kf })
Check 'G1 a key file line with comma-joined keys, the third cut off: named as key 3 of line 1' ($rc -eq 1 -and $o.Contains('-PublicKeyFile line 1, key 3: ') -and -not (KeyData $o)) $o
[IO.File]::WriteAllBytes($kf, [Text.Encoding]::Unicode.GetBytes("$ed`r`n"))
$o = Run (Merge $g @{ PublicKeyFile = $kf })
Check 'G1 a key file saved as UTF-16 without a byte-order mark: read as the payload reads one' ($rc -eq 0 -and $o.Contains('Key 1 ssh-ed25519 ' + (Fp $ed))) $o

# a real deploy with keys the old check refused or misread; then the startup wrapper hands the
# settings to the stand-in, whose own copy of the payload's checks reads them as a computer would
$tricky = @($opt, ($ecdsa -replace ' ', [string][char]0xA0), ("$rsa" + ' jos' + [char]0xE9 + '@example'), $r1024)
$o = Run @{ TargetOU = $empty; GpoName = 'Test GPO G1 deploy'; PublicKey = $tricky; AllowFrom = @('10.0.0.0/24, fd00::/64'); PayloadPath = $clean; Yes = $true }
$gg = @(Gpos 'Test GPO G1 deploy')
Check 'G1 deploy with options, no-break spaces, a non-ASCII comment and a small RSA key: PASS' ($rc -eq 0 -and $gg.Count -eq 1 -and $o.Contains('Key 3 ssh-rsa ' + (Fp $rsa) + ' (') -and $o.Contains(' bits) test-rsa@example jos?@example')) $o
$gst = [IO.Path]::Combine($env:FAKE_SYSVOL, 'Policies', ('{' + $gg[0].Id.ToUpper() + '}'), 'Machine', 'Scripts', 'Startup')
$sb = [IO.File]::ReadAllBytes((Join-Path $gst 'OpenSSHServer-Settings.json'))
Check 'G1 deploy: the settings file is plain ASCII (the comment escaped)' (-not @($sb | Where-Object { $_ -gt 127 }).Count -and [Text.Encoding]::ASCII.GetString($sb).Contains('jos' + [char]92 + 'u00e9@example')) 'non-ascii'
$env:STANDIN_OUT = Join-Path $sim 'standin-g1.json'
& pwsh -NoLogo -NoProfile -NonInteractive -File (Join-Path $gst 'OpenSSHServer-Startup.ps1') | Out-Null; $lrc = $LASTEXITCODE
$got = Get-Content $env:STANDIN_OUT -Raw | ConvertFrom-Json
Remove-Item $env:STANDIN_OUT; Remove-Item Env:STANDIN_OUT
$wantFp = @($tricky | ForEach-Object { Fp ((($_ -replace [string][char]0xA0, ' ') -replace '^from="10\.0\.0\.0/24",no-pty,no-port-forwarding ', '')) })
Check 'G1 deploy, on the computer: the payload''s own checks accept every key, the same four, with the options' ($lrc -eq 7 -and @($got.__KeyErrors).Count -eq 0 -and (@($got.__Fingerprints) -join ' ') -ceq ($wantFp -join ' ') -and @($got.__KeyLines)[0] -ceq $opt) ($got | ConvertTo-Json -Depth 5)
Check 'G1 deploy, on the computer: the non-ASCII comment arrives as given' (@($got.__KeyLines)[2] -ceq ("$rsa" + ' jos' + [char]0xE9 + '@example')) (@($got.__KeyLines)[2])
Check 'G1 deploy, on the computer: -AllowFrom accepted, the same networks' (@($got.__NetErrors).Count -eq 0 -and (@($got.__Specs) -join ',') -eq '10.0.0.0/24,fd00::/64') ($got | ConvertTo-Json -Depth 5)

# ---- G2: -AllowFrom by the payload's rule: nothing of a key is shown, short bad values are
$g2 = @{ TargetOU = $ou; PublicKey = @($ed); PayloadPath = $clean; GpoName = 'Test GPO G2'; WhatIf = $true }
$o = Run (Merge $g2 @{ AllowFrom = @('10.0.0.0/24', 'bogus-host.example.local', $priv) })
Check 'G2 private key text in one -AllowFrom value: all of -AllowFrom refused, nothing of it shown' ($rc -eq 1 -and $o.Contains('-AllowFrom holds a PRIVATE key. Nothing of it was shown or logged.') -and -not $o.Contains('bogus-host') -and -not (KeyData $o) -and $calls.Count -eq 0) $o
Check 'G2 ...and the hint is this script''s, not the payload''s -ArgumentList one' ($o.Contains('public keys go in -PublicKey or -PublicKeyFile') -and -not $o.Contains('-ArgumentList')) $o
$o = Run (Merge $g2 @{ AllowFrom = @('10.0.0.0/24', $ed) })
Check 'G2 a public key as -AllowFrom: refused by its place, its data not shown' ($rc -eq 1 -and $o.Contains('-AllowFrom value 2 is a public key, not a network.') -and -not (KeyData $o) -and -not $o.Contains('-ArgumentList')) $o
$o = Run (Merge $g2 @{ AllowFrom = @('10.0.0.0/24,' + $blobs[0]) })
Check 'G2 key data without its type in -AllowFrom: by place and length only' ($rc -eq 1 -and $o.Contains('-AllowFrom value 1, item 2 (' + $blobs[0].Length + ' characters, not shown): not an IPv4 or IPv6 address') -and -not (KeyData $o)) $o
$o = Run (Merge $g2 @{ AllowFrom = @('connector1.example.local') })
Check 'G2 a host name: shown, it is short and looks like one' ($rc -eq 1 -and $o.Contains('-AllowFrom connector1.example.local: not an IPv4 or IPv6 address, or a network in CIDR form')) $o
$o = Run (Merge $g2 @{ AllowFrom = @('10.0.0.5/24') })
Check 'G2 host bits: the network and the address offered' ($rc -eq 1 -and $o.Contains('-AllowFrom 10.0.0.5/24: the address has bits set past /24. Give the network (10.0.0.0/24) or the one address (10.0.0.5).')) $o
$o = Run (Merge $g2 @{ AllowFrom = @('10.0.0.0/24', '10.0.0.0/24;FD00::/64 0.0.0.0/0') })
Check 'G2 the same network twice, IPv6 in capitals, 0.0.0.0/0: each once, as the payload writes them, with a note' ($rc -eq 0 -and $o.Contains('Allowed from 10.0.0.0/24, fd00::/64, 0.0.0.0/0') -and $o.Contains('[note] -AllowFrom 0.0.0.0/0 allows every address of its kind')) $o
$logText = (Get-Content (Join-Path $logs 'deploy-openssh-gpo-errors.log') -Raw) + (Get-Content (Join-Path $logs 'deploy-openssh-gpo-audit.log') -Raw)
Check 'G1/G2 no key data in the error log or the audit log' (-not (KeyData $logText)) 'key data logged'

# ---- G3: the payload's checks are taken from it, or the run is refused before anything is read
$g3 = @{ TargetOU = $ou; PublicKey = @($ed); AllowFrom = @('10.0.0.0/24'); GpoName = 'Test GPO G3'; WhatIf = $true }
$o = Run (Merge $g3 @{ PayloadPath = (Join-Path $pdir 'payload-nochecks.ps1') })
Check 'G3 a payload without the check functions: refused, nothing read' ($rc -eq 1 -and $o.Contains('The payload lacks the function(s) Read-SshField, Get-OptionsEnd') -and $o.Contains('$script:KeyTypes and $script:PrivateKeyText set once, at its top level, to a plain value') -and $calls.Count -eq 0) $o
$o = Run (Merge $g3 @{ PayloadPath = (Join-Path $pdir 'payload-nofn.ps1') })
Check 'G3 a payload without Get-InputNetworks: refused, named' ($rc -eq 1 -and $o.Contains('The payload lacks the function(s) Get-InputNetworks.')) $o
$env:SIM_MARKER = Join-Path $sim 'marker.txt'; if (Test-Path $env:SIM_MARKER) { Remove-Item $env:SIM_MARKER }
$o = Run (Merge $g3 @{ PayloadPath = (Join-Path $pdir 'payload-badcall.ps1') })
Check 'G3 a check function that calls Invoke-Expression: refused, and it never ran' ($rc -eq 1 -and $o.Contains('Test-KeyOptions calls Invoke-Expression') -and -not (Test-Path $env:SIM_MARKER)) $o
$o = Run (Merge $g3 @{ PayloadPath = (Join-Path $pdir 'payload-dyncall.ps1') })
Check 'G3 a check function that runs a command named in a variable: refused, and it never ran' ($rc -eq 1 -and $o.Contains('ConvertTo-NetSpec calls a command named only as it runs') -and -not (Test-Path $env:SIM_MARKER)) $o
Remove-Item Env:SIM_MARKER
$o = Run (Merge $g3 @{ PayloadPath = (Join-Path $pdir 'payload-computed.ps1') })
Check 'G3 $script:KeyTypes computed, not a plain value: refused' ($rc -eq 1 -and $o.Contains('The payload lacks $script:KeyTypes set once, at its top level, to a plain value.')) $o
$o = Run (Merge $g3 @{ PayloadPath = (Join-Path $pdir 'payload-settwice.ps1') })
Check 'G3 $script:KeyTypes changed again in a function: refused' ($rc -eq 1 -and $o.Contains('The payload lacks $script:KeyTypes set once')) $o
$o = Run (Merge $g3 @{ PayloadPath = (Join-Path $pdir 'payload-broken.ps1') })
Check 'G3 a payload that does not parse: that alone is reported' ($rc -eq 1 -and $o.Contains('The payload does not parse') -and -not $o.Contains('The payload lacks') -and -not $o.Contains('No public key given')) $o
# the deployer follows the payload it is given: no copy of its rules here to drift
$o = Run (Merge $g3 @{ PublicKey = @($rsa); PayloadPath = (Join-Path $pdir 'payload-narrow.ps1') }); $rc1 = $rc
$o2 = Run (Merge $g3 @{ PublicKey = @($rsa); PayloadPath = $clean })
Check 'G3 drift: a payload that takes no ssh-rsa makes an ssh-rsa key refused here; the usual one takes it' ($rc1 -eq 1 -and $o.Contains('-PublicKey value 1: not an ssh-ed25519') -and $rc -eq 0 -and $o2.Contains('Key 1 ssh-rsa ' + (Fp $rsa))) ($o + ' ||| ' + $o2)
$o = Run (Merge $g3 @{ PublicKey = @("no-pty $ed"); PayloadPath = (Join-Path $pdir 'payload-strict.ps1') }); $rc1 = $rc
$o2 = Run (Merge $g3 @{ PublicKey = @("no-pty $ed"); PayloadPath = $clean })
Check 'G3 drift: a payload whose option check refuses no-pty makes that key refused here; the usual one takes it' ($rc1 -eq 1 -and $o.Contains('there is text in front of the ssh-ed25519 key') -and $rc -eq 0 -and $o2.Contains('with authorized_keys options')) ($o + ' ||| ' + $o2)

# the audit log: one line per run, every run, success and failure
$al = Get-Content (Join-Path $logs 'deploy-openssh-gpo-audit.log')
$runs = @($al | Where-Object { $_ -like 'time=*' })
Check 'audit: header once' (@($al | Where-Object { $_ -like '#*' }).Count -eq 1) ($al[0])
Check "audit: one line per run ($($script:runCount) runs)" ($runs.Count -eq $script:runCount) "lines=$($runs.Count)"
Check 'audit: the run with no terminal is logged at stage confirm' (@($runs | Where-Object { $_ -match 'outcome=FAILED stage=confirm' }).Count -ge 1) 'missing'
Check 'audit: -AllowFromAnyAddress is logged as allowFrom=ANY' (@($runs | Where-Object { $_ -match 'allowFrom=ANY' }).Count -ge 1) 'missing'
Check 'audit: failures carry the step and the undo' (@($runs | Where-Object { $_ -match 'outcome=FAILED stage=deploy' -and $_ -match "step='" -and $_ -match 'undo=' }).Count -ge 6) 'missing'

try { Remove-Item -LiteralPath $work -Recurse -Force } catch { "note: could not remove $work" }
if ($fail) { 'TESTS FAILED'; exit 1 }
'ALL TESTS PASSED'
