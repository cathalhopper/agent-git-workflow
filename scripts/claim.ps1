#Requires -Version 5.1

<#
.SYNOPSIS
    Reports what is already claimed on origin, and claims new work.

.DESCRIPTION
    This is docs/development/starting-new-work.md sections 1 to 4, mechanised.

    WHAT THE BARE RUN GUARANTEES
    It creates no branch, no commit and no file in the repository, and changes nothing on
    the remote. It does update your remote-tracking refs, because every answer it gives
    depends on them.

    WHAT IT DELIBERATELY WILL NOT DO
    It will not judge whether two pieces of work are the same. It compares paths, prints
    what every claim says, and leaves section 2's judgement to whoever reads it.

    WHAT IT CANNOT PREVENT
    Two claims pushed at the same moment both land: git has no lock across branches. The
    comparison after the push is what catches them, so at least one of the two runs stops.

    WHO A CLAIM BELONGS TO
    The Claimant: trailer names the checkout that made the claim, so that several agents
    sharing one git identity can be told apart. It is AGW_CLAIMANT where that is set, and
    otherwise <user.email>#<8 hex digits>, kept in agw-claimant in this worktree's own git
    directory. finish.* compares it before it lands or deletes the branch.

    THE COMPLETE SET OF COMMANDS THAT CHANGE ANYTHING
    Five commands and one file. `git fetch` is not behind Invoke-Mutating: it runs even
    under -DryRun, because every answer depends on it. The file is written by Save-Claimant,
    which honours -DryRun and is listed by a stop as Invoke-Mutating is.

      git fetch --prune origin
      git switch -c <branch> origin/<base>
      git commit --allow-empty -F <file>
      git push --porcelain -u origin <branch>
      gh pr create --draft --base <base> --title <t> --body-file <f>
      the file agw-claimant, in this worktree's git directory

    Telling whether a branch has landed also runs git merge-tree, which writes objects no
    ref reaches. No command here forces, rebases, resets, stashes, merges or deletes.

    WHY THERE IS NO -Force, -SkipChecks OR -Yes, AND WHY YOU MUST NOT ADD ONE
    The help of finish.ps1 says why. -Acknowledge is not one: it names only branches this
    run flagged, and the claim commit records it.

    OPTIONS
      -Claim <type/name>         the branch to claim. Needs -Scope, -Touches and -Split
      -Scope <text>              one or two sentences saying what the work is, on one line
      -Touches <globs>           the paths or globs the work changes, comma-separated
      -Split <yes|no>            whether a slice of the work can be handed to somebody else
      -Subject <text>            the claim commit's subject. Built from the name otherwise
      -Base <branch>             an alternate base from workflow.conf, instead of the default
      -Acknowledge <branch,...>  claims this run flagged that the user has decided on. A name
                                 this run did not flag is a usage error
      -DraftPr                   open a draft pull request holding the claim
      -DryRun                    print the commands without running them
      -h                         print this and exit

    They are read from $args rather than declared: PowerShell refuses a declared parameter
    with no value before the script runs, with the exit code of a stop. For that reason
    their names are written out in full.

    EXIT CODES
      0  the report ran, or the work is claimed
      1  stop. The message says what this run already did
      2  usage error
      3  claimed, and the draft pull request is left for you to open

.EXAMPLE
    .\scripts\claim.ps1

.EXAMPLE
    .\scripts\claim.ps1 -Claim feat/api-rate-limiting -Scope "..." -Touches "src/api/*" -Split yes

.LINK
    docs/development/starting-new-work.md
#>
Set-StrictMode -Version Latest

# A cmdlet that fails stops the script, as set -e does in the bash twin. Native commands are
# judged by $LASTEXITCODE.
$ErrorActionPreference = 'Stop'

# Stops and usage errors go to stderr, as they do in the bash twin.
function Write-Err {
    param([string]$Text = '', [string]$ForegroundColor = '')
    if ($ForegroundColor -and -not [Console]::IsErrorRedirected) {
        [Console]::ForegroundColor = $ForegroundColor
        try { [Console]::Error.WriteLine($Text) } finally { [Console]::ResetColor() }
    }
    else { [Console]::Error.WriteLine($Text) }
}

function Stop-Usage {
    param([string[]]$Lines)
    foreach ($l in $Lines) { Write-Err $l }
    exit 2
}

# --------------------------------------------------------------------------- arguments

$Claim = ''; $Scope = ''; $Touches = ''; $Split = ''; $Subject = ''; $Base = ''; $Acknowledge = ''
$DraftPr = $false
$DryRun  = $false
$script:ClaimFlags = $false   # whether an option was given that only means something with -Claim

$takesValue = @('-Claim', '-Scope', '-Touches', '-Split', '-Subject', '-Base', '-Acknowledge')
$flagNames  = $takesValue + @('-DraftPr', '-DryRun', '-h', '-Help', '-?')

# $Given as the flag it may be, without the colon that -Name:value and a splatted hashtable
# leave on it.
function Get-Word {
    param([string]$Given)
    return $Given -creplace '\A(-[A-Za-z]+):\z', '$1'
}

for ($i = 0; $i -lt $args.Count; $i++) {
    $flag = Get-Word ([string]$args[$i])
    $value = ''
    $on = $true
    if ($flag -in $takesValue) {
        $i++
        # Cast from the array itself, which keeps the text of a number typed at a prompt. An
        # unquoted a,b arrives as an array.
        if ($i -lt $args.Count) {
            $value = if ($args[$i] -is [array]) { $args[$i] -join ',' } else { [string]$args[$i] }
        }
        # Another flag there is a value left out: taken as text, it would turn -Scope -DryRun
        # into a claim that is pushed.
        if (-not $value -or (Get-Word $value) -in $flagNames) { Stop-Usage "$flag needs a value" }
    }
    elseif ($i + 1 -lt $args.Count -and ($args[$i + 1] -is [bool] -or $args[$i + 1] -is [switch])) {
        # A value of the switch's own, as in -DryRun:$false.
        $i++
        $on = [bool]$args[$i]
    }
    if ($on -and $flag -notin @('-Claim', '-DryRun')) { $script:ClaimFlags = $true }
    switch ($flag) {
        '-Claim'       { $Claim = $value }
        '-Scope'       { $Scope = $value }
        '-Touches'     { $Touches = $value }
        '-Split'       { $Split = $value }
        '-Subject'     { $Subject = $value }
        '-Base'        { $Base = $value }
        '-Acknowledge' { $Acknowledge = $value }
        '-DraftPr'     { $DraftPr = $on }
        '-DryRun'      { $DryRun = $on }
        { $_ -in '-h', '-Help', '-?' } {
            # The help block at the top of this file, without its delimiters.
            $text = [System.IO.File]::ReadAllText($PSCommandPath)
            $from = $text.IndexOf('<#') + 2
            Write-Host $text.Substring($from, $text.IndexOf('#>') - $from).Trim()
            exit 0
        }
        default {
            Stop-Usage @(
                "unknown argument: $flag",
                'usage: .\scripts\claim.ps1 [-Claim <type/name> -Scope <text> -Touches <globs> -Split <yes|no>] [options]',
                "       run '.\scripts\claim.ps1 -h' for the full list")
        }
    }
}

# --------------------------------------------------------------------------- output

function Write-Head {
    param([string]$Text)
    Write-Host ''
    Write-Host $Text -ForegroundColor Cyan
    Write-Host ('-' * $Text.Length) -ForegroundColor DarkGray
}
function Write-Fine   { param([string]$Text) Write-Host ("  {0}" -f $Text) -ForegroundColor DarkGray }
function Write-Action { param([string]$Text) Write-Host ("  {0}" -f $Text) -ForegroundColor Yellow }
function Write-Good   { param([string]$Text) Write-Host ("  {0}" -f $Text) -ForegroundColor Green }
function Write-Plain  { param([string]$Text) Write-Host ("  {0}" -f $Text) }
function Write-Row    { param([string]$Label, [string]$Text) if ($Text) { Write-Host ("    {0,-10}{1}" -f "${Label}:", $Text) } }

$script:Ran        = @()   # every state-changing command this run completed
$script:CurSection = 1     # cites starting-new-work.md section 1 to 4 by number

# Every stop in this script ends here. Nothing is attempted after it, and it names what this
# run already changed.
function Stop-Now {
    param([string]$Reason, [string[]]$Detail = @())
    Write-Err ''
    Write-Err ("Stop: {0}" -f $Reason) -ForegroundColor Red
    foreach ($d in $Detail) {
        foreach ($line in ($d -split "`n")) { Write-Err ("       {0}" -f $line) }
    }
    Write-Err ''
    if ($script:Ran.Count -eq 0) {
        Write-Err 'Nothing was changed.' -ForegroundColor DarkGray
    }
    else {
        Write-Err 'Already done in this run, and not undone:' -ForegroundColor Yellow
        foreach ($r in $script:Ran) { Write-Err ("  {0}" -f $r) }
    }
    Write-Err ("See docs/development/starting-new-work.md section {0}" -f $script:CurSection) -ForegroundColor DarkGray
    Write-Err ''
    exit 1
}

# ----------------------------------------------------------------- project settings

$script:ProjectName  = 'this repository'
$script:DefaultBase  = ''
$script:AltBases     = ''
$script:BaseByPrefix = ''
$script:BranchTypes  = 'feat,fix,spike,docs,chore'

# The keys of scripts\workflow.conf that a claim depends on. finish.* reads the same file and
# is what refuses a key nobody knows.
function Import-WorkflowConfig {
    $conf = Join-Path $PSScriptRoot 'workflow.conf'
    if (Test-Path -LiteralPath $conf) {
        foreach ($raw in @(Get-Content -LiteralPath $conf)) {
            $line = "$raw".TrimEnd("`r")
            $eq = $line.IndexOf('=')
            if ($line.StartsWith('#') -or $eq -lt 1) { continue }
            $value = $line.Substring($eq + 1)
            switch -CaseSensitive ($line.Substring(0, $eq)) {
                'PROJECT_NAME'   { if ($value) { $script:ProjectName = $value } }
                'DEFAULT_BASE'   { $script:DefaultBase = $value }
                'ALT_BASES'      { $script:AltBases = $value }
                'BASE_BY_PREFIX' { $script:BaseByPrefix = $value }
                'BRANCH_TYPES'   { if ($value) { $script:BranchTypes = $value } }
            }
        }
    }

    foreach ($pair in @(Get-ConfigItems $script:BaseByPrefix)) {
        if ($pair -notmatch '^[^:]+:.+$') {
            Stop-Usage "workflow.conf: BASE_BY_PREFIX entries are prefix:base, not '$pair'"
        }
        $prefix, $mapped = $pair -split ':', 2
        if (-not (Test-SafeRef $prefix) -or -not (Test-SafeRef $mapped)) {
            Stop-Usage "workflow.conf: BASE_BY_PREFIX holds an invalid branch name: $pair"
        }
    }
    if ($script:DefaultBase -and -not (Test-SafeRef $script:DefaultBase)) {
        Stop-Usage "workflow.conf: DEFAULT_BASE is not a valid branch name: $($script:DefaultBase)"
    }
    foreach ($alt in @(Get-ConfigItems $script:AltBases)) {
        if (-not (Test-SafeRef $alt)) { Stop-Usage "workflow.conf: ALT_BASES holds an invalid branch name: $alt" }
    }
}

# A comma-separated value as trimmed, non-empty items.
function Get-ConfigItems {
    param([string]$Value)
    return @(($Value -split ',') | ForEach-Object { $_.Trim(' ') } | Where-Object { $_ -ne '' })
}

function Get-BaseMappings {
    foreach ($pair in @(Get-ConfigItems $script:BaseByPrefix)) {
        $parts = $pair -split ':', 2
        [pscustomobject]@{ Prefix = $parts[0]; Base = $parts[1] }
    }
}

# The base BASE_BY_PREFIX maps the branch name $Name to, or nothing.
function Get-MappedBase {
    param([string]$Name)
    foreach ($m in @(Get-BaseMappings)) {
        if ($Name.StartsWith("$($m.Prefix)/", [StringComparison]::Ordinal)) { return $m.Base }
    }
    return ''
}

# True when $Name is a branch work lands on, and so never a claim.
function Test-LongLived {
    param([string]$Name)
    $all = @($script:Default, 'main', 'master') + @(Get-ConfigItems $script:AltBases) +
        @(Get-BaseMappings | ForEach-Object { $_.Base })
    return ($all -ccontains $Name)
}

# --------------------------------------------------------------------------- commands

# $Value as one word PowerShell reads back unchanged.
function Format-ShellWord {
    param([string]$Value)
    if ($Value -cmatch '\A[A-Za-z0-9._/=:-]+\z') { return $Value }
    return "'" + ($Value -replace "(['\u2018\u2019\u201A\u201B])", '$1$1') + "'"
}

# THE ONLY PLACE IN THIS FILE THAT RUNS A COMMAND WHICH CHANGES STATE. Returns the exit code,
# and leaves what the command wrote to stdout in $script:RunOut and to stderr in $script:RunSaid.
$script:RunOut  = @()
$script:RunSaid = @()
function Invoke-Mutating {
    param(
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][string[]]$Arguments
    )
    $shown = ($Arguments | ForEach-Object { Format-ShellWord $_ }) -join ' '
    if ($DryRun) {
        Write-Host ("  [dry-run] {0} {1}" -f $Exe, $shown) -ForegroundColor DarkGray
        return 0
    }
    Write-Host ("  + {0} {1}" -f $Exe, $shown) -ForegroundColor DarkGray

    # 'Continue' in here: Windows PowerShell 5.1 makes every redirected stderr line an error
    # record, and git push writes its progress there. Judged by exit code only.
    $ErrorActionPreference = 'Continue'
    $lines = @(& $Exe @Arguments 2>&1)
    $rc = $LASTEXITCODE
    $script:RunOut  = @($lines | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })
    $script:RunSaid = @(Get-GitSaid $lines)
    foreach ($l in $lines) {
        if ($l -is [System.Management.Automation.ErrorRecord]) { Write-Host ("  {0}" -f (Get-StderrText $l)) }
        else { Write-Host "$l" }
    }
    if ($rc -eq 0) { $script:Ran += ("{0} {1}" -f $Exe, $shown) }
    return $rc
}

# Runs a read-only native command whose stderr the call site redirects, and reads its output
# as the UTF-8 git writes. Windows PowerShell 5.1 would end the script at the first redirected
# stderr line, and would read the output in the console's code page.
function Invoke-Quiet {
    param([Parameter(Mandatory)][scriptblock]$Command)
    $ErrorActionPreference = 'Continue'
    $was = $null
    try { $was = [Console]::OutputEncoding; [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { $was = $null }
    try { & $Command }
    finally { if ($null -ne $was) { [Console]::OutputEncoding = $was } }
}

# The first line a read-only command prints, and '' where it prints none.
function Get-FirstLine {
    param([Parameter(Mandatory)][scriptblock]$Command)
    return "$(@(Invoke-Quiet $Command) | Select-Object -First 1)"
}

function Test-Command {
    param([Parameter(Mandatory)][scriptblock]$Command)
    Invoke-Quiet $Command | Out-Null
    return ($LASTEXITCODE -eq 0)
}

# The line of stderr an error record carries. A blank one holds the exception's type name.
function Get-StderrText {
    param($Record)
    if ($null -ne $Record.TargetObject) { return "$($Record.TargetObject)".Trim() }
    $text = "$($Record.Exception.Message)".Trim()
    if ($text -ceq 'System.Management.Automation.RemoteException') { return '' }
    return $text
}

# What git wrote to stderr on that call: quoted in a stop, never matched against, because it
# is translated.
function Get-GitSaid {
    param([object[]]$Lines)
    @($Lines | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } |
        ForEach-Object { Get-StderrText $_ } | Where-Object { $_ } | Select-Object -First 10)
}

function Format-GitSaid {
    param([string[]]$Said)
    if (-not $Said -or $Said.Count -eq 0) { return @() }
    return @('git said:') + $Said
}

# Refs are validated before they reach git.
function Test-SafeRef {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    if ($Value.StartsWith('-') -or $Value.Contains('..')) { return $false }
    return ($Value -cmatch '\A[A-Za-z0-9._/-]+\z')
}

# True when $Value is one line of text.
function Test-OneLine {
    param([string]$Value)
    return (-not [string]::IsNullOrWhiteSpace($Value) -and $Value -notmatch '[\r\n]')
}

# Text somebody else wrote, without the control characters a terminal acts on.
function Format-Clean {
    param([string]$Text)
    return ($Text -replace '[\x00-\x08\x0B-\x1F\x7F]', '')
}

function Test-RemoteRef {
    param([string]$Name)
    return (Test-Command { git rev-parse --verify -q "refs/remotes/origin/$Name" *> $null })
}

$script:TempFiles = @()

function New-TextFile {
    param([string[]]$Lines)
    $path = [System.IO.Path]::GetTempFileName()
    $script:TempFiles += $path
    # UTF-8 without a BOM: git and gh both read the file as it is.
    [System.IO.File]::WriteAllText($path, (($Lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
    return $path
}

# Two worktrees of one repository share its remote-tracking refs, and git refuses the second
# of two fetches that move the same one at once. So a fetch that fails is tried once more.
# $Phrase ends the headline, and $After is what to do about a claim already pushed.
function Invoke-FetchOrigin {
    param([string]$Phrase = '', [string[]]$After = @())
    Write-Host '  + git fetch --prune origin' -ForegroundColor DarkGray
    $null = @(Invoke-Quiet { git fetch --prune origin 2>&1 })
    if ($LASTEXITCODE -eq 0) { return }
    Start-Sleep -Seconds 1
    $out = @(Invoke-Quiet { git fetch --prune origin 2>&1 })
    if ($LASTEXITCODE -eq 0) { return }

    $originOut = @(Invoke-Quiet { git ls-remote --heads origin 2>&1 })
    if ($LASTEXITCODE -ne 0) {
        Stop-Now "git fetch could not reach origin$Phrase" ((Format-GitSaid (Get-GitSaid $originOut)) + @(
            'your view of the remote is stale, and "no overlap" read from it means nothing. Fix the',
            'connection and re-run - do not proceed on this') + $After)
    }
    Stop-Now "git fetch --prune origin failed$Phrase" ((Format-GitSaid (Get-GitSaid $out)) + @(
        'origin answers, so the connection is not what failed. Act on what git said, then re-run') + $After)
}

# ------------------------------------------------------------ environment capabilities

$script:CapGh    = 0
$script:EnvTier  = 'workstation-incomplete'
$script:EnvLabel = 'workstation without a usable gh'

function Import-Capabilities {
    $probe = Join-Path $PSScriptRoot 'env-capabilities.ps1'
    if (Test-Path -LiteralPath $probe) {
        . $probe
        $script:CapGh    = $CapGh
        $script:EnvTier  = $EnvTier
        $script:EnvLabel = $EnvLabel
    }
    elseif (Get-Command gh -ErrorAction SilentlyContinue) {
        if (Test-Command { gh auth status *> $null }) { $script:CapGh = 1 }
    }
}

# --------------------------------------------------------------------------- claimant

$script:MyClaimant   = ''      # empty until this checkout has one
$script:ClaimantFile = ''
$script:ClaimantFrom = ''

function Test-SafeClaimant {
    param([string]$Value)
    return ($Value.Length -le 200 -and $Value -cmatch '\A[A-Za-z0-9._@+#:/=-]+\z')
}

function Read-Claimant {
    $script:ClaimantFile = "$(Get-FirstLine { git rev-parse --path-format=absolute --git-dir })/agw-claimant"
    if ($env:AGW_CLAIMANT) {
        if (-not (Test-SafeClaimant $env:AGW_CLAIMANT)) {
            Stop-Usage @(
                'AGW_CLAIMANT is not a usable claimant',
                'it is one word of at most 200 letters, digits and . _ @ + # : / = -')
        }
        $script:MyClaimant   = $env:AGW_CLAIMANT
        $script:ClaimantFrom = 'AGW_CLAIMANT'
    }
    elseif (Test-Path -LiteralPath $script:ClaimantFile) {
        $script:MyClaimant   = [System.IO.File]::ReadAllText($script:ClaimantFile).Replace("`r", '').TrimEnd("`n")
        $script:ClaimantFrom = $script:ClaimantFile
        if (-not (Test-SafeClaimant $script:MyClaimant)) {
            Stop-Now 'the claimant file does not hold a usable claimant' @(
                "  $($script:ClaimantFile)",
                'it is one line: one word of at most 200 letters, digits and . _ @ + # : / = -.',
                'Branches claimed from here carry the value it had: read it off one of them, or delete',
                'the file where there are none')
        }
    }
}

# Gives this checkout a claimant, once. The file is in the git directory of this worktree
# alone, so it is never committed and no other worktree reads it.
function Save-Claimant {
    if ($script:MyClaimant) { return }
    if ($DryRun) {
        Write-Host "  [dry-run] write $($script:ClaimantFile)" -ForegroundColor DarkGray
        $script:MyClaimant = '(generated by a real run)'
        return
    }
    $email = (Get-FirstLine { git config user.email }) -creplace '[^A-Za-z0-9._@+-]', '-'
    if ($email.Length -gt 150) { $email = $email.Substring(0, 150) }
    $script:MyClaimant = "$email#$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    Write-Host "  + write $($script:ClaimantFile)" -ForegroundColor DarkGray
    try { [System.IO.File]::WriteAllText($script:ClaimantFile, "$($script:MyClaimant)`n") }
    catch { Stop-Now 'the claimant file could not be written' @("  $($script:ClaimantFile)") }
    $script:Ran += "write $($script:ClaimantFile)"
}

# --------------------------------------------------------------------------- overlap

# Paths and globs are compared as text, and every doubt is read as an overlap. The paired
# script applies the same rules in the same order:
#   - case is ignored, for ASCII letters, and \ is /
#   - ? [...] {...} and ... are read as *, and * also matches /
#   - a path covers everything under it, so src/api and src/api/ are src/api/*
#   - an item with a blank in it is compared whole and word by word, and one in which no
#     word looks like a path matches everything
#   - a (note) after a blank is dropped, and "nothing" and "none" match nothing

# One pattern or path, normalised.
function Format-PathPattern {
    param([string]$Text)
    $t = $Text -replace "[``""']", ''
    $t = [regex]::Replace($t, '[A-Z]', [System.Text.RegularExpressions.MatchEvaluator] { param($m) $m.Value.ToLowerInvariant() })
    $t = $t.Replace('\', '/')
    $t = $t -creplace '\[[^\]]*\]', '*' -creplace '\[.*\z', '*'
    $t = $t.Replace('?', '*').Replace('...', '*')
    $t = $t -creplace '\A!*', '' -creplace '\A[ \t\v\f\r]*', '' -creplace '[ \t\v\f\r]*\z', ''
    $t = $t -creplace '\A(\./)*', '' -creplace '\A/*', '' -creplace '/*\z', ''
    return ($t -creplace '\*+', '*' -creplace '\A\.*\z', '*')
}

# The patterns a Touches value holds, normalised.
function Get-TouchPatterns {
    param([string]$Text)
    if (-not $Text) { return @() }
    $t = $Text -creplace '[ \t\v\f\r]\([^)]*\)', '' -creplace '\{[^}]*\}', '*'
    $out = @()
    foreach ($raw in ($t -split ',')) {
        $item = $raw.Trim(" `t".ToCharArray())
        if ($item -eq '') { continue }
        if ($item -in @('nothing', 'none')) { continue }
        if ($item -in @('everything', 'all', 'unknown', 'tbd')) { $out += '*'; continue }
        $out += $item
        $words = @($item -split '[ \t]+')
        if ($words.Count -lt 2) { continue }
        $judged = $false
        foreach ($word in $words) {
            $w = $word -creplace '\A\(+', '' -creplace '[),;:.!]+\z', ''
            if ($w -eq '') { continue }
            $out += $w
            if ($w -cmatch '[/.*\\]') { $judged = $true }
        }
        if (-not $judged) { $out += '*' }
    }
    return @($out | ForEach-Object { Format-PathPattern $_ })
}

# True when some path could match both patterns. With * the only wildcard, two patterns that
# both hold one meet exactly when their literal heads and their literal tails agree.
function Test-PatternsMeet {
    param([string]$A, [string]$B)
    $o = [StringComparison]::Ordinal
    if ($A.Contains('*') -and $B.Contains('*')) {
        $headA = $A.Substring(0, $A.IndexOf('*')); $headB = $B.Substring(0, $B.IndexOf('*'))
        $tailA = $A.Substring($A.LastIndexOf('*') + 1); $tailB = $B.Substring($B.LastIndexOf('*') + 1)
        return (($headA.StartsWith($headB, $o) -or $headB.StartsWith($headA, $o)) -and
            ($tailA.EndsWith($tailB, $o) -or $tailB.EndsWith($tailA, $o)))
    }
    if ($B.Contains('*')) { $A, $B = $B, $A }
    $re = '\A' + ((($A -split '\*') | ForEach-Object { [regex]::Escape($_) }) -join '.*') + '\z'
    return [regex]::IsMatch($B, $re, [System.Text.RegularExpressions.RegexOptions]::Singleline)
}

# The first entry in $Theirs that meets a pattern in $Ours, a directory covering what is in
# it, as an object with A and B, or nothing. -AreFiles says $Theirs holds changed files, which
# are never directories.
function Get-FirstMeeting {
    param([string[]]$Theirs, [string[]]$Ours, [switch]$AreFiles)
    foreach ($a in $Theirs) {
        foreach ($b in $Ours) {
            if ((Test-PatternsMeet $a $b) -or (Test-PatternsMeet $a "$b/*") -or
                (-not $AreFiles -and (Test-PatternsMeet "$a/*" $b))) {
                return [pscustomobject]@{ A = $a; B = $b }
            }
        }
    }
    return $null
}

$script:OurPatterns = @()

# Why the branch $Read describes overlaps the claim being made, or '' when it does not.
function Get-OverlapReason {
    param($Read)
    $met = Get-FirstMeeting @(Get-TouchPatterns $Read.Touches) $script:OurPatterns
    if ($met) { return "its Touches ($($met.A)) meets yours ($($met.B))" }
    $met = Get-FirstMeeting @($Read.Files | ForEach-Object { Format-PathPattern $_ }) $script:OurPatterns -AreFiles
    if ($met) { return "it changes $($met.A), which your Touches ($($met.B)) covers" }
    if (-not $Read.Touches -and $Read.Files.Count -eq 0) {
        return 'it declares no Touches and changes no file, so it cannot be ruled out'
    }
    return ''
}

# --------------------------------------------------------------------------- reading claims

$script:DormantDays = 14

# Every "Field: value" named $Name in $Text, joined with commas. A value runs to a blank line,
# the next field, or a trailer such as Co-Authored-By:.
function Get-ClaimField {
    param([string]$Text, [string]$Name)
    $values = @()
    $buffer = ''
    $inBlock = $false
    foreach ($line in ($Text -split "`n")) {
        if ($line.StartsWith("${Name}:", [StringComparison]::Ordinal)) {
            if ($buffer) { $values += $buffer }
            $inBlock = $true
            $buffer = $line.Substring($Name.Length + 1).TrimStart(" `t".ToCharArray())
        }
        elseif ($inBlock) {
            if ($line.Trim() -eq '' -or
                $line -cmatch '^(Scope|Touches|Split|Claimant|Acknowledged):|^[A-Za-z]+(-[A-Za-z]+)+: ') {
                if ($buffer) { $values += $buffer }
                $buffer = ''
                $inBlock = $false
            }
            else { $buffer = "$buffer $line" }
        }
    }
    if ($buffer) { $values += $buffer }
    return ($values -join ', ')
}

# The long-lived branch $Name was cut from: the one its prefix maps to, else the one it holds
# the fewest commits beyond, the default winning a tie. $Tip is its commit.
function Get-BaseOf {
    param([string]$Name, [string]$Tip)
    $mapped = Get-MappedBase $Name
    if ($mapped -and (Test-RemoteRef $mapped)) { return $mapped }
    $best = ''
    $bestN = -1
    foreach ($b in (@($script:Default) + @(Get-ConfigItems $script:AltBases))) {
        $n = Get-FirstLine { git rev-list --count "refs/remotes/origin/$b..$Tip" 2>$null }
        if ($n -eq '') { continue }
        if ($bestN -lt 0 -or [int]$n -lt $bestN) { $best = $b; $bestN = [int]$n }
    }
    return $best
}

# The tree that merging $Theirs into $Ours gives, and '' where they conflict. Every merge
# driver is replaced by one that conflicts, as finish.* does, so that a driver keeping one
# side cannot read as work that landed.
function Get-MergedTree {
    param([string]$Ours, [string]$Theirs)
    $over = @('-c', 'merge.union.driver=false')
    foreach ($driver in @(Invoke-Quiet { git config --name-only --get-regexp '^merge\..*\.driver$' 2>$null })) {
        $over += @('-c', "$driver=false")
    }
    $out = @(Invoke-Quiet { git @over merge-tree --write-tree $Ours $Theirs 2>$null })
    if ($LASTEXITCODE -ne 0) { return '' }
    return "$($out[0])"
}

# True when merging $Tip into origin/$BaseRef would change nothing: a squash gives work a new
# SHA, so the content is what is compared.
function Test-ContentOnBase {
    param([string]$BaseRef, [string]$Tip)
    $tree = Get-MergedTree "refs/remotes/origin/$BaseRef" $Tip
    if (-not $tree) { return $false }
    return ($tree -ceq (Get-FirstLine { git rev-parse "refs/remotes/origin/$BaseRef^{tree}" }))
}

# The paths a command given -z prints.
function Get-NulPaths {
    param([Parameter(Mandatory)][scriptblock]$Command)
    return @(((@(Invoke-Quiet $Command) -join "`n") -split "`0") | Where-Object { $_ })
}

# Reads the branch $Name at commit $Tip.
function Read-Branch {
    param([string]$Name, [string]$Tip)
    $r = [pscustomobject]@{
        Name = $Name; State = 'live'; Claimed = $false; Dormant = 0; Base = ''; First = $Tip
        Scope = ''; Touches = ''; Split = ''; Claimant = ''; Files = @()
        Owner = Format-Clean (Get-FirstLine { git log -1 --format='%an <%ae>' $Tip })
        Last = Get-FirstLine { git log -1 --format=%cr $Tip }
        Age = ''
    }
    $r.Age = $r.Last

    $r.Base = Get-BaseOf $Name $Tip
    $range = "refs/remotes/origin/$($r.Base)..$Tip"
    $first = Get-FirstLine { git rev-list --reverse --topo-order $range }
    if (-not $first) { $r.State = 'merged'; return $r }
    $r.First = $first

    if ((Get-FirstLine { git log -1 --format=%s $first }).StartsWith('claim:', [StringComparison]::Ordinal)) {
        $body = Format-Clean (@(Invoke-Quiet { git log -1 --format=%B $first }) -join "`n")
        $r.Claimed  = $true
        $r.Owner    = Format-Clean (Get-FirstLine { git log -1 --format='%an <%ae>' $first })
        $r.Age      = Get-FirstLine { git log -1 --format=%cr $first }
        $r.Scope    = Get-ClaimField $body 'Scope'
        $r.Split    = Get-ClaimField $body 'Split'
        $r.Claimant = Get-ClaimField $body 'Claimant'
        # A later commit may widen the claim, so Touches is read from every commit on it.
        $all = Format-Clean (@(Invoke-Quiet { git log --reverse --format='%B%n' $range }) -join "`n")
        $r.Touches  = Get-ClaimField $all 'Touches'
    }

    # Histories with nothing in common have no fork point to diff from: every file is theirs.
    $r.Files = @(Get-NulPaths { git diff --name-only -z "refs/remotes/origin/$($r.Base)...$Tip" 2>$null })
    if ($LASTEXITCODE -ne 0) { $r.Files = @(Get-NulPaths { git ls-tree -r --name-only -z $Tip }) }

    if ((Get-FirstLine { git log -1 --format=%s $Tip }).StartsWith('abandoned:', [StringComparison]::Ordinal)) {
        $r.State = 'abandoned'
        return $r
    }
    # A branch that changes no file is a claim whose work has not started, never one that landed.
    if ($r.Files.Count -gt 0 -and (Test-ContentOnBase $r.Base $Tip)) { $r.State = 'merged'; return $r }

    $now = [long][Math]::Floor(((Get-Date).ToUniversalTime() - (New-Object DateTime 1970, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc))).TotalSeconds)
    $days = [Math]::Floor(($now - [long](Get-FirstLine { git log -1 --format=%ct $Tip })) / 86400)
    if ($days -ge $script:DormantDays) { $r.Dormant = $days }
    return $r
}

# "a, b, c (+4 more)" for the paths given.
function Format-ShortList {
    param([string[]]$Paths)
    if (-not $Paths -or $Paths.Count -eq 0) { return 'none yet' }
    $shown = Format-Clean (($Paths | Select-Object -First 8) -join ', ')
    if ($Paths.Count -gt 8) { $shown = "$shown (+$($Paths.Count - 8) more)" }
    return $shown
}

# Prints what Read-Branch returned.
function Write-Branch {
    param($Read)
    Write-Host ''
    Write-Plain "origin/$($Read.Name)"
    Write-Row 'Owner' $Read.Owner
    if ($Read.Claimant) {
        $mine = if ($Read.Claimant -ceq $script:MyClaimant) { '  (this checkout)' } else { '' }
        Write-Row 'Claimant' "$($Read.Claimant)$mine"
    }
    if ($Read.Claimed) {
        Write-Row 'Claimed' "$($Read.Age)  (last commit: $($Read.Last))"
        Write-Row 'Scope'   $(if ($Read.Scope) { $Read.Scope } else { '(the claim declares none)' })
        Write-Row 'Touches' $(if ($Read.Touches) { $Read.Touches } else { '(the claim declares none)' })
        Write-Row 'Split'   $Read.Split
    }
    else { Write-Row 'Claimed' "no claim commit  (last commit: $($Read.Last))" }
    Write-Row 'Files' (Format-ShortList $Read.Files)
    if ($Read.Dormant -gt 0) {
        Write-Action "  dormant: no commits for $($Read.Dormant) days. Dormant is not free - ask the owner"
    }
}

# --------------------------------------------------------------------------- section 1

$script:Default  = ''
$script:Snapshot = @()   # every branch on origin and its commit, as objects with Name and Sha

# git merge-tree --write-tree, which tells work that landed from work that did not.
$script:GitNeeds = '2.38'

function Test-GitVersion {
    $said = ''
    if (Get-Command git -ErrorAction SilentlyContinue) { $said = Get-FirstLine { git --version 2>$null } }
    if ($said -notmatch '^[^0-9]*([0-9]+)\.([0-9]+)') {
        $why = @()
        if ($said) { $why = @("git --version said: $said") }
        Stop-Now "git's version could not be read" ($why + @(
            "this script needs git $($script:GitNeeds) or newer on PATH. docs/development/setting-up.md",
            'section 3.1 has the install commands'))
    }
    $version = "$($Matches[1]).$($Matches[2])"
    if ([version]$version -lt [version]$script:GitNeeds) {
        Stop-Now "git $version is too old: this script needs $($script:GitNeeds) or newer" @(
            "git --version said: $said",
            'docs/development/setting-up.md section 3.1 has the install commands')
    }
}

function Get-Snapshot {
    $lines = @(Invoke-Quiet { git for-each-ref --sort=-committerdate --format='%(refname) %(objectname)' refs/remotes/origin })
    foreach ($line in $lines) {
        $ref, $sha = "$line" -split ' '
        if ($ref -ceq 'refs/remotes/origin/HEAD') { continue }
        [pscustomobject]@{ Name = $ref.Substring('refs/remotes/origin/'.Length); Sha = $sha }
    }
}

function Invoke-Preflight {
    $script:CurSection = 1
    Write-Head 'Preflight'

    $rev = @(Invoke-Quiet { git rev-parse --show-toplevel 2>&1 })
    if ($LASTEXITCODE -ne 0) {
        Stop-Now 'git will not read a repository here' ((Format-GitSaid (Get-GitSaid $rev)) + @(
            'run the script from inside the repository you are claiming work in'))
    }
    # From the top: the directory this was called from may not exist on the base.
    Set-Location -LiteralPath "$($rev[0])"

    if (-not (Test-Command { git remote get-url origin *> $null })) {
        Stop-Now 'there is no remote called origin' @(
            'this script talks to origin by name, as the whole document does')
    }

    $dirty = @(Invoke-Quiet { git -c core.quotePath=false status --porcelain })
    if ($dirty.Count -gt 0) {
        Stop-Now 'the working tree is not clean' (@(
            'uncommitted work exists in exactly one place, so this script will not stash it,',
            'commit it, or switch branches over it. Ask the user what those changes are for:',
            '') + @($dirty | Select-Object -First 10 | ForEach-Object { "  $_" }))
    }

    # A single-branch clone fetches the base and nothing else, so it finds no overlap however
    # many claims there are.
    $specs = @(Invoke-Quiet { git config --get-all remote.origin.fetch } | ForEach-Object { "$_" -replace '^\+', '' })
    if ($specs -cnotcontains 'refs/heads/*:refs/remotes/origin/*') {
        Stop-Now 'this clone does not fetch every branch of origin' @(
            'the branches it leaves out are claims nobody here can see. Fetch them all, then re-run:',
            '',
            "  git remote set-branches origin '*'")
    }

    Read-Claimant
    Invoke-FetchOrigin

    $script:Default = $script:DefaultBase
    if (-not $script:Default) {
        $script:Default = (Get-FirstLine { git symbolic-ref -q --short refs/remotes/origin/HEAD 2>$null }) -creplace '^origin/', ''
        if (-not $script:Default) { $script:Default = 'main' }
    }
    if (-not (Test-RemoteRef $script:Default)) {
        Stop-Now "origin/$($script:Default) does not exist" @(
            'name the base branch with DEFAULT_BASE in scripts/workflow.conf')
    }

    # Everything below reads this one list rather than the refs. Another worktree shares the
    # refs, and a claim that arrives between two reads of them would be seen by neither.
    $script:Snapshot = @(Get-Snapshot)

    Write-Fine 'working tree  clean'
    Write-Fine "default base  origin/$($script:Default)"
    if ($script:MyClaimant) { Write-Fine "claimant      $($script:MyClaimant)  ($($script:ClaimantFrom))" }
    else { Write-Fine 'claimant      none yet - the first claim from here writes one' }
}

# --------------------------------------------------------------------------- section 2: report

function Write-Report {
    $script:CurSection = 2

    Write-Head 'Every branch, newest first (check 1)'
    foreach ($b in $script:Snapshot) {
        Write-Plain ("origin/{0} | {1}" -f $b.Name, (Format-Clean (Get-FirstLine { git log -1 --format='%cr | %an' $b.Sha })))
    }

    $claims = @(); $unclaimed = @(); $retired = @()
    foreach ($b in $script:Snapshot) {
        if (Test-LongLived $b.Name) { continue }
        $r = Read-Branch $b.Name $b.Sha
        if ($r.State -eq 'merged') {
            $retired += "origin/$($r.Name) - already on origin/$($r.Base). $($r.Owner) can delete it"
        }
        elseif ($r.State -eq 'abandoned') {
            $retired += "origin/$($r.Name) - abandoned by $($r.Owner): $(Format-Clean (Get-FirstLine { git log -1 --format=%s $b.Sha }))"
        }
        elseif ($r.Claimed) { $claims += $r }
        else { $unclaimed += $r }
    }

    Write-Head 'Claims, and the files each has changed (checks 2 and 3)'
    if ($claims.Count -eq 0) { Write-Fine 'none' }
    foreach ($r in $claims) { Write-Branch $r }
    if ($unclaimed.Count -gt 0) {
        Write-Head 'Branches with no claim commit - judge them by name, author and files'
        foreach ($r in $unclaimed) { Write-Branch $r }
    }
    if ($retired.Count -gt 0) {
        Write-Head 'Not live claims - never delete one yourself'
        foreach ($l in $retired) { Write-Plain $l }
    }

    Write-Head 'Open pull requests (check 4)'
    if ($script:CapGh -ne 1) {
        Write-Fine "skipped: no gh here - $($script:EnvLabel)"
        Write-Fine 'every open pull request from this repository has a branch listed above. What is missing'
        Write-Fine 'is its review state. docs/development/setting-up.md section 3.3 has the install'
    }
    else {
        $out = @(Invoke-Quiet { gh pr list --state open --json 'number,title,headRefName,author,isDraft' --jq '.[]|[.number,.headRefName,.author.login,(.isDraft|tostring),.title]|@tsv' 2>&1 })
        if ($LASTEXITCODE -ne 0) {
            Write-Action 'gh could not list them, so this check did not run:'
            foreach ($l in @(Get-GitSaid $out)) { Write-Fine "  $l" }
        }
        else {
            $prs = @($out | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] -and "$_" })
            if ($prs.Count -eq 0) { Write-Fine 'none' }
            foreach ($l in $prs) {
                $n, $head, $author, $isDraft, $title = "$l" -split "`t"
                $mark = if ($isDraft -ceq 'true') { ' (draft)' } else { '' }
                Write-Plain (Format-Clean "#$n$mark  $head  $author  $title")
            }
        }
    }

    Write-Head "What origin/$($script:Default) already has (check 5)"
    foreach ($l in @(Invoke-Quiet { git log "refs/remotes/origin/$($script:Default)" --oneline -30 })) { Write-Plain (Format-Clean $l) }
    Write-Fine 'search every branch for a word from your task as well:'
    Write-Fine "  git log --all --oneline -i --grep='<keyword>'"

    Write-Host ''
    Write-Plain "$($claims.Count) live claim(s). This is evidence, not a verdict: whether one of them is your"
    Write-Plain 'task under another name is for you to judge. When you are unsure, it is.'
    Write-Plain 'Check 6 is yours too: grep the code for what you are about to build.'
    Write-Host ''
    Write-Plain 'Next, when nothing overlaps:'
    Write-Host '  .\scripts\claim.ps1 -Claim <type/name> -Scope "..." -Touches "<globs>" -Split <yes|no>' -ForegroundColor White
    Write-Host ''
}

# --------------------------------------------------------------------------- section 3

$script:BaseName    = ''
$script:SubjectText = ''
$script:SplitText   = ''
$script:TouchesText = ''
$script:PrTitle     = ''
$script:AckOk       = @()

# What can be refused from the command line alone, before anything is read or fetched.
function Test-Request {
    if (-not $Claim) {
        if ($script:ClaimFlags) {
            Stop-Usage 'only -DryRun means anything without -Claim <type/name>'
        }
        return
    }

    if (-not (Test-SafeRef $Claim) -or -not (Test-Command { git check-ref-format "refs/heads/$Claim" *> $null })) {
        Stop-Usage "not a valid branch name: $Claim"
    }
    $types = @(Get-ConfigItems $script:BranchTypes) + @(Get-BaseMappings | ForEach-Object { $_.Prefix })
    $type = ''
    foreach ($t in $types) {
        if ($Claim.StartsWith("$t/", [StringComparison]::Ordinal) -and $Claim.Length -gt $t.Length + 1) { $type = $t; break }
    }
    if (-not $type) {
        Stop-Usage @(
            "the branch name $Claim does not start with a type and a slash",
            "scripts/workflow.conf allows: $($types -join ', ')")
    }

    if (-not (Test-OneLine $Scope)) { Stop-Usage '-Claim needs -Scope "<one or two sentences, on one line>"' }
    $script:TouchesText = $Touches
    if (-not (Test-OneLine $script:TouchesText)) { Stop-Usage '-Claim needs -Touches "<paths or globs, comma-separated>"' }
    foreach ($t in @(Get-ConfigItems $script:TouchesText)) {
        if ($t.Contains(' ') -and $t -cnotmatch '[/.*]') {
            Stop-Usage "-Touches holds something that is not a path or a glob: $t"
        }
    }

    if ($Split -match '\Ayes([ ,-]|\z)') { $script:SplitText = "Yes$($Split.Substring(3))" }
    elseif ($Split -match '\Ano([ ,-]|\z)') { $script:SplitText = "No$($Split.Substring(2))" }
    else { Stop-Usage '-Claim needs -Split yes or -Split no, with a reason after it if you like' }
    if (-not (Test-OneLine $script:SplitText)) { Stop-Usage '-Split must be one line' }

    $s = if ($Subject) { $Subject } else { $Claim.Substring($type.Length + 1) -replace '[_/-]', ' ' }
    $script:SubjectText = ($s -creplace '\Aclaim:', '').TrimStart(' ')
    if ($script:SubjectText.Contains('"')) { Stop-Usage '-Subject must not contain a double quote' }
    if (-not (Test-OneLine $script:SubjectText)) { Stop-Usage '-Subject must be one line' }
    $script:PrTitle = "${type}: $($script:SubjectText)"
}

# The base the branch is cut from. finish.* works the base out again from the name and the
# history, so a base it would not arrive at is refused here.
function Resolve-ClaimBase {
    $prefix = $Claim.Substring(0, $Claim.IndexOf('/'))
    $mapped = Get-MappedBase $Claim
    if ($mapped) {
        if ($Base -and $Base -cne $mapped) {
            Stop-Usage @(
                "-Base $Base contradicts BASE_BY_PREFIX in scripts/workflow.conf",
                "it maps $prefix/ branches to $mapped")
        }
        $script:BaseName = $mapped
    }
    elseif ($Base -and $Base -cne $script:Default) {
        if (@(Get-ConfigItems $script:AltBases) -cnotcontains $Base) {
            Stop-Usage @(
                "-Base $Base is not a base for $prefix/ branches",
                "they land on $($script:Default). ALT_BASES in scripts/workflow.conf names every other base")
        }
        $script:BaseName = $Base
    }
    else { $script:BaseName = $script:Default }

    if (-not (Test-RemoteRef $script:BaseName)) {
        Stop-Now "origin/$($script:BaseName) does not exist" @(
            'scripts/workflow.conf names it as a base, and origin has no such branch')
    }
}

function Test-NameFree {
    $script:CurSection = 3
    foreach ($b in $script:Snapshot) {
        if ($b.Name -cne $Claim) { continue }
        $r = Read-Branch $b.Name $b.Sha
        Write-Branch $r
        Stop-Now "origin/$Claim already exists" @(
            "it belongs to $($r.Owner), and it is shown above.",
            'Report it to the user and wait')
    }
    if (Test-Command { git show-ref --verify --quiet "refs/heads/$Claim" }) {
        Stop-Now "there is already a local branch called $Claim" @(
            'origin does not have it, so it is a claim that was never pushed, or one that is finished',
            'with. Look at what it holds before choosing another name or deleting it:',
            '',
            "  git log --oneline $(Format-ShellWord "refs/remotes/origin/$($script:BaseName)..$Claim")")
    }
}

# Compares the claim with every live one in the snapshot. A claim pushed after the bare
# report was read is on origin by now, and would otherwise be taken for one already weighed.
function Test-LiveClaims {
    $script:CurSection = 3
    Write-Head 'Comparing with every claim on origin'
    $flagged = @()
    $compared = 0
    foreach ($b in $script:Snapshot) {
        if (Test-LongLived $b.Name) { continue }
        $r = Read-Branch $b.Name $b.Sha
        if ($r.State -ne 'live') { continue }
        $compared++
        $why = Get-OverlapReason $r
        if (-not $why) { continue }
        Write-Branch $r
        Write-Row 'Why' $why
        $flagged += $b.Name
    }

    foreach ($given in @(Get-ConfigItems $Acknowledge)) {
        $item = $given -creplace '\Aorigin/', ''
        if ($flagged -ccontains $item) { $script:AckOk += $item; continue }
        Write-Err "-Acknowledge names a branch this run did not flag: $item"
        Write-Err 'it can only answer an overlap that this run found, so that it cannot be used to'
        Write-Err 'pre-authorise anything.'
        if ($flagged.Count -gt 0) {
            Write-Err 'Flagged this run:'
            foreach ($f in $flagged) { Write-Err "  $f" }
        }
        else { Write-Err 'Nothing was flagged this run.' }
        exit 2
    }

    $unacked = @($flagged | Where-Object { $script:AckOk -cnotcontains $_ })
    if ($unacked.Count -gt 0) {
        Stop-Now 'this work overlaps a claim that is already on origin' (@('these are described above:', '') +
            @($unacked | ForEach-Object { "  origin/$_" }) + @(
            '',
            'Report them to the user and wait. Where the user has seen each one and decides to go',
            'ahead anyway, name them on the same run, comma-separated:',
            '',
            '  -Acknowledge "<branch,...>"',
            '',
            'What you acknowledge is written into the claim commit, where their owners see it'))
    }

    if ($script:AckOk.Count -gt 0) { Write-Action "acknowledged: $($script:AckOk -join ', ')" }
    else { Write-Good "$compared live claim(s) compared, and none overlaps" }
}

# --------------------------------------------------------------------------- section 4

$script:OurSha   = ''
$script:Previous = ''

function Get-ClaimMessage {
    $lines = @("claim: $($script:SubjectText)", '', "Scope: $Scope", "Touches: $($script:TouchesText)", "Split: $($script:SplitText)")
    if ($script:AckOk.Count -gt 0) { $lines += "Acknowledged: $($script:AckOk -join ', ')" }
    # The fields are one paragraph and the last one, which is where git reads trailers.
    return @($lines + "Claimant: $($script:MyClaimant)")
}

# How to put this checkout back after a claim that did not stand.
function Get-UndoLocal {
    return @(
        'To drop the claim here, leave the branch and delete it. It holds one empty commit:',
        "  git switch $($script:Previous)",
        "  git branch -D $(Format-ShellWord $Claim)")
}

function New-Claim {
    $script:CurSection = 4
    Write-Head 'Claiming'
    $was = Get-FirstLine { git symbolic-ref -q --short HEAD }
    $script:Previous = if ($was) { Format-ShellWord $was } else { "--detach $(Get-FirstLine { git rev-parse HEAD })" }

    Save-Claimant
    $rc = Invoke-Mutating 'git' @('switch', '-c', $Claim, "origin/$($script:BaseName)")
    if ($rc -ne 0) {
        Stop-Now "the branch $Claim could not be created" @('the reason is in what git printed above')
    }
    $message = Get-ClaimMessage
    $file = New-TextFile $message
    foreach ($l in $message) { Write-Host "    $l" }
    $rc = Invoke-Mutating 'git' @('commit', '--allow-empty', '-F', $file)
    if ($rc -ne 0) {
        Stop-Now 'the claim commit was refused' (@(
            'the reason is in what git printed above - a hook is the usual one. Nothing was pushed, so',
            'nobody can see this claim.') + (Get-UndoLocal))
    }
    if ($DryRun) { return }

    # A hook may rewrite a message, and finish.* reads both of these back.
    $script:OurSha = Get-FirstLine { git rev-parse HEAD }
    $body = @(Invoke-Quiet { git log -1 --format=%B })
    if ((Get-FirstLine { git log -1 --format=%s }).StartsWith('claim:', [StringComparison]::Ordinal) -and
        (Get-ClaimField ($body -join "`n") 'Claimant') -ceq $script:MyClaimant) { return }
    Stop-Now 'the claim commit does not read back as it was written' (@(
        'a commit hook changed its subject or its Claimant: line. Nothing was pushed. It holds:',
        '') + @($body | ForEach-Object { "  $_" }) + @(
        '',
        'Exempt a subject that starts "claim:" from that hook.') + (Get-UndoLocal))
}

# What the branch is on origin, as an object: Ok, whether origin could be read; Tip, empty
# when origin does not have it; Said, git's words.
function Get-RemoteTip {
    $out = @(Invoke-Quiet { git ls-remote origin "refs/heads/$Claim" 2>&1 })
    $ok = ($LASTEXITCODE -eq 0)
    $tip = ''
    foreach ($l in $out) {
        $sha, $ref = "$l" -split "`t"
        if ($ref -ceq "refs/heads/$Claim") { $tip = $sha }
    }
    return [pscustomobject]@{ Ok = $ok; Tip = $tip; Said = @(Get-GitSaid $out) }
}

function Stop-NameTaken {
    param([string]$Detail)
    Stop-Now 'someone claimed this exact name a moment ago' (@(
        $Detail,
        'The first push of a name keeps it, so that claim stands and this one does not. Do not',
        'run git pull, and do not merge the two: that would commit to a branch you did not create.',
        'Report it to the user and wait. To see whose it is:  .\scripts\claim.ps1',
        '') + (Get-UndoLocal))
}

function Push-Claim {
    $push = @('push', '--porcelain', '-u', 'origin', $Claim)
    if ($DryRun) { [void](Invoke-Mutating 'git' $push); return }

    # A push fast-forwards a branch that sits on one of our own ancestors, and calls that a
    # success, so the name is looked for first and the push is asked what it did.
    $read = Get-RemoteTip
    if (-not $read.Ok) {
        Stop-Now 'origin could not be read just before the push' ((Format-GitSaid $read.Said) +
            @('nothing was pushed, so nobody can see this claim.') + (Get-UndoLocal))
    }
    if ($read.Tip) { Stop-NameTaken "origin has $Claim at $($read.Tip), and nothing was pushed." }

    $rc = Invoke-Mutating 'git' $push
    if ($rc -eq 0) {
        $want = "refs/heads/${Claim}:refs/heads/$Claim"
        foreach ($l in $script:RunOut) {
            $f = $l -split "`t"
            if ($f.Count -gt 1 -and $f[1] -ceq $want -and $f[0].StartsWith('*')) { return }
        }
        Stop-NameTaken "origin already had $Claim when the push arrived, at a commit yours contains. Tell its owner: their branch holds your claim commit."
    }

    $said = Format-GitSaid $script:RunSaid
    $read = Get-RemoteTip
    if (-not $read.Ok) {
        Stop-Now 'git push failed, and origin could not be read to say whether the claim arrived' ($said + @(
            'Read it once origin answers, and do not start work until you have:',
            "  git ls-remote origin $(Format-ShellWord "refs/heads/$Claim")"))
    }
    if ($read.Tip -ceq $script:OurSha) {
        Write-Action 'git push reported a failure, and origin holds the claim: the run goes on'
        $script:Ran += "git $($push -join ' ')"
        return
    }
    if ($read.Tip) { Stop-NameTaken "origin has $Claim at $($read.Tip), and refused this push." }
    Stop-Now 'git push failed' ($said + @(
        "origin has no branch called $Claim, so nobody else took the name and nobody can see this",
        'claim. Act on what git said. Once that is fixed, drop the local branch and claim again.') + (Get-UndoLocal))
}

# The number of the open pull request for branch $Name, or 0 where there is none or gh cannot say.
function Get-PrNumberOf {
    param([string]$Name)
    if ($script:CapGh -ne 1) { return 0 }
    $number, $state = (Get-FirstLine { gh pr view $Name --json 'number,state' --jq '[.number,.state]|@tsv' 2>$null }) -split "`t"
    if ($state -ceq 'OPEN') { return [int]$number }
    return 0
}

# Whether this run's claim outranks $Read, as an object with Ours and Why.
function Resolve-Tie {
    param($Read)
    $ourPr = Get-PrNumberOf $Claim
    $theirPr = Get-PrNumberOf $Read.Name
    if ($ourPr -and $theirPr) {
        return [pscustomobject]@{ Ours = ($ourPr -le $theirPr)
            Why = "both have pull requests, and the lower number keeps the claim: yours is #$ourPr, theirs is #$theirPr" }
    }
    $ourTime = [long](Get-FirstLine { git log -1 --format=%ct $script:OurSha })
    $theirTime = [long](Get-FirstLine { git log -1 --format=%ct $Read.First })
    if ($ourTime -ne $theirTime) {
        return [pscustomobject]@{ Ours = ($ourTime -lt $theirTime); Why = 'the earlier claim commit keeps the claim' }
    }
    return [pscustomobject]@{ Ours = ([string]::CompareOrdinal($script:OurSha, $Read.First) -lt 0)
        Why = 'both claim commits carry the same second, and the lower SHA keeps the claim' }
}

# One field of both claims.
function Write-Pair {
    param([string]$Label, [string]$Ours, [string]$Theirs)
    Write-Host ("    {0,-10}yours   {1}" -f "${Label}:", $(if ($Ours) { $Ours } else { '(none)' }))
    Write-Host ("    {0,-10}theirs  {1}" -f '', $(if ($Theirs) { $Theirs } else { '(none)' }))
}

# Fetches again and compares with everything that arrived since the snapshot. Each side
# pushes before it looks, so of two claims made at once the later look sees both.
function Test-NewClaims {
    if ($DryRun) {
        Write-Fine 'dry run: a real run fetches again here, and stops if an overlapping claim arrived'
        return
    }
    $script:CurSection = 4
    Write-Head 'Looking for a claim made at the same moment'
    Invoke-FetchOrigin ' after the push' @(
        '',
        'Your claim is pushed, and it has not been compared with what arrived beside it. Before any',
        'work, run .\scripts\claim.ps1 and read every claim newer than yours')

    $sha = Get-FirstLine { git rev-parse --verify -q "refs/remotes/origin/$Claim" }
    if (-not $sha -or -not (Test-Command { git merge-base --is-ancestor $script:OurSha $sha *> $null })) {
        Stop-Now "origin/$Claim is not the claim this run pushed" @(
            "  pushed  $($script:OurSha)",
            "  there   $(if ($sha) { $sha } else { '(no branch)' })",
            'someone deleted or replaced it since. Report it to the user and wait')
    }

    $before = @($script:Snapshot | ForEach-Object { "$($_.Name) $($_.Sha)" })
    $lost = ''; $won = @(); $new = 0
    foreach ($b in @(Get-Snapshot)) {
        if ($b.Name -ceq $Claim -or (Test-LongLived $b.Name)) { continue }
        if ($before -ccontains "$($b.Name) $($b.Sha)") { continue }
        if ($script:AckOk -ccontains $b.Name) { continue }
        $r = Read-Branch $b.Name $b.Sha
        if ($r.State -ne 'live') { continue }
        $new++
        $why = Get-OverlapReason $r
        if (-not $why) {
            Write-Fine "arrived meanwhile, no overlap: origin/$($b.Name) - $(if ($r.Scope) { $r.Scope } else { 'no claim commit' })"
            continue
        }
        $tie = Resolve-Tie $r
        Write-Host ''
        Write-Action "possible simultaneous claim: origin/$($b.Name)"
        Write-Pair 'Branch'   $Claim $b.Name
        Write-Pair 'Owner'    (Format-Clean (Get-FirstLine { git log -1 --format='%an <%ae>' $script:OurSha })) $r.Owner
        Write-Pair 'Claimant' $script:MyClaimant $r.Claimant
        Write-Pair 'Claimed'  (Get-FirstLine { git log -1 --format=%ci $script:OurSha }) (Get-FirstLine { git log -1 --format=%ci $r.First })
        Write-Pair 'Scope'    $Scope $r.Scope
        Write-Pair 'Touches'  $script:TouchesText $r.Touches
        Write-Pair 'Files'    'none yet' (Format-ShortList $r.Files)
        Write-Row  'Why'      $why
        if ($tie.Ours) { Write-Row 'Keeps' "yours - $($tie.Why)"; $won += $b.Name }
        else {
            Write-Row 'Keeps' "theirs - $($tie.Why)"
            if (-not $lost) { $lost = $b.Name }
        }
    }

    if ($lost) {
        Stop-Now 'possible simultaneous claim' @(
            "Both claims are printed above. origin/$lost keeps the work, and this claim gives way.",
            'Report it to the user and wait, and write no code on this branch. Unless the user reads',
            'the two and finds they are different work, retire this claim, with either of:',
            '',
            "  git push origin --delete $(Format-ShellWord $Claim)",
            '',
            "  git commit --allow-empty -m $(Format-ShellWord "abandoned: superseded by $lost")",
            "  git push origin $(Format-ShellWord $Claim)")
    }
    if ($won.Count -gt 0) {
        Stop-Now 'possible simultaneous claim' @(
            "Both claims are printed above. This claim keeps the work, and the other gives way: $($won -join ', ')",
            'Its owner may not know - their run can have finished before yours was visible. Report it',
            'to the user, tell the owner, and wait until their branch is deleted or its last commit',
            'starts "abandoned:". Never retire it yourself')
    }
    Write-Good "$new other claim(s) arrived meanwhile, and none overlaps"
}

# A "Label: value" block, wrapped as finish.* wraps the pull request body.
function Format-Field {
    param([string]$Label, [string]$Text, [int]$Width = 88)
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
    $lines = @()
    $current = ''
    foreach ($word in ($Text -split '\s+')) {
        if ($word -eq '') { continue }
        if ($current -eq '') { $current = $word }
        elseif (($current.Length + 1 + $word.Length) -le $Width) { $current = "$current $word" }
        else { $lines += $current; $current = $word }
    }
    $lines += $current
    $out = @()
    foreach ($line in $lines) {
        $out += ('{0,-10}{1}' -f $(if ($out.Count -eq 0) { $Label } else { '' }), $line)
    }
    return $out
}

$script:DraftLeft = $false

function Open-Draft {
    if (-not $DraftPr) { return }
    $script:CurSection = 4
    Write-Head 'Opening the draft pull request'
    $body = @(Format-Field 'Scope:' $Scope) + @(Format-Field 'Touches:' $script:TouchesText) +
        @(Format-Field 'Split:' $script:SplitText)
    if ($script:AckOk.Count -gt 0) { $body += @(Format-Field 'Notes:' "Acknowledged overlap: $($script:AckOk -join ', ')") }
    $body += "Claimant: $($script:MyClaimant)"
    Write-Plain "title  $($script:PrTitle)"
    Write-Host ''
    foreach ($l in $body) { Write-Host "    $l" }
    Write-Host ''

    if ($script:CapGh -ne 1) {
        Write-Plain "gh is not usable here - $($script:EnvLabel)."
        if ($DryRun) { Write-Plain 'A real run claims the work, and leaves the draft to you with these values:' }
        elseif ($script:EnvTier -eq 'cloud-agent') {
            Write-Plain 'The claim is pushed and it stands. Open the draft with the GitHub tools your agent has:'
        }
        else { Write-Plain 'The claim is pushed and it stands. Open the draft by hand:' }
        Write-Host ''
        Write-Plain "    base   $($script:BaseName)"
        Write-Plain "    head   $Claim"
        Write-Plain "    title  $($script:PrTitle)"
        Write-Plain '    body   the block printed above, verbatim'
        Write-Plain '    draft  true'
        if (-not $DryRun) { $script:DraftLeft = $true }
        return
    }

    $file = New-TextFile $body
    $rc = Invoke-Mutating 'gh' @('pr', 'create', '--draft', '--base', $script:BaseName, '--title', $script:PrTitle, '--body-file', $file)
    if ($rc -ne 0) {
        Stop-Now 'gh pr create failed' @(
            'the reason is in what gh printed above. The claim is pushed and it stands without a pull',
            'request: fix the cause and open the draft, or leave it for .\scripts\finish.ps1 -Pr')
    }
}

function Write-ClaimReport {
    if ($DryRun) {
        Write-Host ''
        Write-Fine 'dry run complete - nothing was created, committed, pushed or opened'
        Write-Host ''
        return
    }
    Write-Head 'Done'
    Write-Host "Claimed:  $Claim"
    Write-Host "Pushed:   origin/$Claim"
    Write-Host "Base:     origin/$($script:BaseName)"
    Write-Host "Scope:    $Scope"
    Write-Host "Claimant: $($script:MyClaimant)"
    if ($script:AckOk.Count -gt 0) { Write-Host "Overlap:  acknowledged: $($script:AckOk -join ', ')" }
    else { Write-Host 'Overlap:  no live claim on origin touches the same files' }
    Write-Host ''
}

# --------------------------------------------------------------------------- main

Push-Location
try {
    Import-WorkflowConfig
    Test-Request

    Write-Host ''
    Write-Host "$($script:ProjectName) - claiming work" -ForegroundColor White
    Write-Host 'See docs/development/starting-new-work.md for what this does and why.' -ForegroundColor DarkGray
    if ($DryRun) {
        Write-Host 'Dry run: the fetch still happens, because every answer depends on it.' -ForegroundColor Yellow
        Write-Host 'Nothing else that changes anything will be executed.' -ForegroundColor Yellow
    }

    Test-GitVersion
    Invoke-Preflight
    Import-Capabilities

    if (-not $Claim) {
        Write-Report
        exit 0
    }

    if (-not (Get-FirstLine { git config user.name }) -or -not (Get-FirstLine { git config user.email })) {
        Stop-Now 'your git identity is not set' @(
            'the claim commit names its owner, so it cannot be written without one:',
            '  git config --global user.name "Your Name"',
            '  git config --global user.email "you@example.com"')
    }
    $script:OurPatterns = @(Get-TouchPatterns $script:TouchesText)
    Resolve-ClaimBase
    Test-NameFree
    Test-LiveClaims
    New-Claim
    Push-Claim
    Test-NewClaims
    Open-Draft
    Write-ClaimReport
    if ($script:DraftLeft) { exit 3 }
    exit 0
}
finally {
    Pop-Location
    foreach ($f in $script:TempFiles) {
        if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
    }
}
