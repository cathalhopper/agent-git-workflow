#Requires -Version 5.1

<#
.SYNOPSIS
    Answers one question: what can this session actually do?

.DESCRIPTION
    The repository's scripts were written for a workstation - a shell, a clone, and an
    authenticated gh. A coding agent running in a Claude Code cloud session has the first
    two and often not the third, and the failure mode is expensive: the agent reads
    "gh is not installed - see setting-up.md section 3.3" and tries to follow an install
    instruction that does not apply there, when it has GitHub tools of its own.

    This file is the thing that knows better. Dot-source it and read $EnvTier, or run it
    for the human-readable version.

    WHAT THIS IS NOT
    It is not a permission check and it grants nothing. Every rule in
    docs/development/finishing-work.md section 9 applies identically in every tier: the
    cloud route opens and merges the same pull request, with the same evidence, under the
    same stops. What changes is which tool performs the step - never whether the step is
    allowed to be skipped.

    WHY IT PROBES RATHER THAN TRUSTS
    The CLAUDE_CODE_* variables are the host's internals and can be renamed without notice,
    so they are never the decisive test. The decisive test is always "does the tool work".
    The environment variables only choose the message shown when it does not, and if they
    ever stop being set the answer degrades to WorkstationIncomplete - exactly the behaviour
    these scripts had before this file existed. A detection miss costs the old message,
    never a wrong action.

    The bash twin is scripts/env-capabilities.sh and the two must agree.

    FLAGS
      -Export
          Emit KEY=value lines instead of the report, for another script to consume.

.EXAMPLE
    .\scripts\env-capabilities.ps1

.LINK
    docs/development/finishing-work.md
#>

# No param block: PowerShell exits 1 on an argument one does not name, and takes -Exp for
# -Export. The argument is read where the report is printed.
Set-StrictMode -Version Latest

# True when this is running inside a Claude Code cloud session (the web and mobile clients
# both land here). Each signal is checked independently: any one is enough, none is
# required, so a rename upstream costs one signal rather than the answer.
function Test-CloudSession {
    if ($env:CLAUDE_CODE_REMOTE -eq 'true')             { return $true }
    if ($env:CLAUDE_CODE_CONTAINER_ID)                  { return $true }
    if ($env:CLAUDE_CODE_REMOTE_SESSION_ID)             { return $true }
    if ($env:CLAUDE_CODE_REMOTE_ENVIRONMENT_TYPE)       { return $true }
    if ($env:CLAUDE_CODE_ENTRYPOINT -and
        $env:CLAUDE_CODE_ENTRYPOINT -match '^(remote|cloud)') { return $true }
    return $false
}

function Get-EnvPlatform {
    # $IsWindows exists on PowerShell 6+; on 5.1 the host is Windows by definition.
    if ($PSVersionTable.PSVersion.Major -lt 6) { return 'windows' }
    if ($IsWindows) { return 'windows' }
    if ($IsMacOS)   { return 'macos'   }
    if ($IsLinux)   { return 'linux'   }
    return 'unknown'
}

$EnvPlatform = Get-EnvPlatform

# The host part of a remote URL, in lower case: https://host/..., ssh://user@host:port/...,
# [user@]host:path. Empty for a local path, a drive letter included, which no gh can open a
# pull request against, and for a host starting with a dash, which a command it is handed to
# reads as an option.
function Get-HostOf {
    param([string]$Url)
    $found = ''
    if ($Url -match '^[^:]*://(?:[^/]*@)?([^/:@]+)') { $found = $Matches[1] }
    elseif ($Url -match '^[^:]*://' -or $Url -match '::') { $found = '' }
    elseif ($Url -match '^([^:/\\]{2,}):') { $found = $Matches[1] -replace '^.*@', '' }
    if ($found.StartsWith('-')) { return '' }
    return $found.ToLowerInvariant()
}

# True when git reaches the remote URL over SSH, where the host may be an alias.
function Test-SshUrl {
    param([string]$Url)
    if ($Url -match '^(ssh|git\+ssh|ssh\+git)://') { return $true }
    if ($Url -match '://') { return $false }
    return [bool](Get-HostOf $Url)
}

# The host name SSH connects to for $Alias, which may be an alias from the user's SSH
# config, as in git@github-work:owner/repo. gh knows hosts, not aliases. $Alias itself when
# there is no ssh to ask. GitHub's SSH-over-443 host is the same site as github.com.
function Get-SshHostname {
    param([string]$Alias)
    $name = ''
    if ($Alias -and (Get-Command ssh -CommandType Application -ErrorAction SilentlyContinue)) {
        $said = @(& { $ErrorActionPreference = 'Continue'; $null | ssh -G $Alias 2>$null })
        if ($LASTEXITCODE -eq 0) {
            foreach ($line in $said) {
                if (-not $name -and "$line" -cmatch '^hostname\s+(\S+)') { $name = $Matches[1].ToLowerInvariant() }
            }
        }
    }
    if (-not $name -or $name.StartsWith('-')) { $name = $Alias }
    if ($name -eq 'ssh.github.com') { $name = 'github.com' }
    return $name
}

# Scoped to 'Continue': finish.ps1 dot-sources this under 'Stop', where Windows
# PowerShell 5.1 ends the script on the redirected stderr of a failing native command.
$EnvOriginUrl = & { $ErrorActionPreference = 'Continue'; git remote get-url origin 2>$null }
if ($LASTEXITCODE -ne 0 -or -not $EnvOriginUrl) { $EnvOriginUrl = '' }
$EnvOriginUrl  = [string]($EnvOriginUrl | Select-Object -First 1)
$EnvOriginHost = Get-HostOf $EnvOriginUrl
if (Test-SshUrl $EnvOriginUrl) { $EnvOriginHost = Get-SshHostname $EnvOriginHost }

# The only capability established by trying the tool rather than by inference.
#
# gh that works is not enough: it has to work against origin. A gh logged in to github.com
# cannot open a pull request on a remote hosted anywhere else, and saying "no pull request
# for this branch" there would name the wrong cause. Outside a repository there is no
# origin to ask about, and gh working is the whole answer.
$CapGh = 0
if (Get-Command gh -ErrorAction SilentlyContinue) {
    if (-not $EnvOriginUrl) {
        & { $ErrorActionPreference = 'Continue'; gh auth status *> $null }
        if ($LASTEXITCODE -eq 0) { $CapGh = 1 }
    }
    elseif ($EnvOriginHost) {
        & { $ErrorActionPreference = 'Continue'; gh auth status --hostname $EnvOriginHost *> $null }
        if ($LASTEXITCODE -eq 0) { $CapGh = 1 }
    }
}

# True when origin, read from its URL alone, is not on GitHub: a local path, or a host that
# is neither github.com nor a GitHub Enterprise Cloud one. A GitHub Enterprise Server host
# reads the same until gh is logged in to it, and the route names that login. A loopback
# host in a cloud session is a relay to a host the URL does not name, so it says nothing.
function Test-OriginNotGithub {
    if (-not $EnvOriginUrl) { return $false }
    if ($EnvOriginHost -eq 'github.com' -or $EnvOriginHost -like '*.ghe.com') { return $false }
    if ($EnvOriginHost -eq 'localhost' -or $EnvOriginHost -like '127.*') { return (-not (Test-CloudSession)) }
    return $true
}

# Origin is settled before the session is: a cloud session has no more of a route to a pull
# request on a remote that is not GitHub than a workstation does.
if ($CapGh -eq 1)                { $EnvTier = 'workstation' }
elseif (Test-OriginNotGithub)    { $EnvTier = 'no-github-remote' }
elseif (Test-CloudSession)       { $EnvTier = 'cloud-agent' }
else                             { $EnvTier = 'workstation-incomplete' }

# What the tier means for the operations these scripts perform. $CapGithubRoute is how pull
# requests get opened and merged: gh | agent-tools | none.
switch ($EnvTier) {
    'workstation' {
        $CapGithubRoute = 'gh'
        $EnvLabel = 'workstation with an authenticated gh'
        $EnvRoute = ''
    }
    'cloud-agent' {
        $CapGithubRoute = 'agent-tools'
        $EnvLabel = 'Claude Code cloud session'
        $EnvRoute = @'
gh is not usable against origin in this session. Everything this script does with
git still works. What needs a different tool is the pull request itself: open,
inspect and merge it with the GitHub tools your agent has, using the squash method
to merge.

Every rule in finishing-work.md section 9 still binds. In particular: read the
bare report above before opening anything, never merge with checks failing, and
never merge a pull request you did not open.

Once it is merged, retire the branch with:

  .\scripts\finish.ps1 -Cleanup -Branch <branch>

If this session is refused the delete, that run says so, and says whether origin
still lists the branch.
'@
    }
    'no-github-remote' {
        $CapGithubRoute = 'none'
        $EnvLabel = 'repository whose origin gh cannot reach'
        $EnvRoute = @"
origin is not on a GitHub host that gh is logged in to here:

  origin      $EnvOriginUrl

so this script has no pull request to open or merge from here. Everything this script
does with git still works. If origin is on a GitHub Enterprise host, install gh per
docs/development/setting-up.md section 3.3 and log in to that host:

  gh auth login --hostname <host>

Otherwise land the branch through whatever review this remote's host provides,
never by pushing to the base branch, then retire it with:

  .\scripts\finish.ps1 -Cleanup -Branch <branch>
"@
    }
    default {
        $CapGithubRoute = 'none'
        $EnvLabel = 'workstation without a usable gh'
        $EnvRoute = @'
gh is not installed, or is installed but not authenticated.

  install     see docs/development/setting-up.md section 3.3
  then        gh auth login
'@
    }
}

function Write-EnvCapabilitiesReport {
    $prs = switch ($CapGithubRoute) {
        'gh'  { 'gh' }
        'agent-tools' { 'the GitHub tools your agent has - gh is not usable here' }
        default {
            if ($EnvTier -eq 'no-github-remote') { 'no route - origin is not a GitHub host gh is logged in to' }
            else { 'no route - gh is missing or unauthenticated' }
        }
    }
    $variant = if ($EnvPlatform -eq 'windows') { 'scripts/*.ps1' } else { 'scripts/*.sh' }

    Write-Host "environment   $EnvLabel"
    Write-Host "tier          $EnvTier"
    Write-Host "platform      $EnvPlatform"
    Write-Host "scripts       $variant"
    Write-Host "git           available (fetch, merge, push to your own branch)"
    Write-Host "pull requests $prs"
    if ($EnvRoute) {
        Write-Host ''
        Write-Host $EnvRoute
    }
}

function Write-EnvCapabilitiesExport {
    Write-Output "ENV_TIER=$EnvTier"
    Write-Output "ENV_PLATFORM=$EnvPlatform"
    Write-Output "ENV_LABEL=$EnvLabel"
    Write-Output "CAP_GH=$CapGh"
    Write-Output "CAP_GITHUB_ROUTE=$CapGithubRoute"
    Write-Output "ENV_ORIGIN_HOST=$EnvOriginHost"
}

# Dot-sourced or invoked? $MyInvocation.InvocationName is '.' when dot-sourced. Only the
# invoked case prints; the dot-sourced case just leaves the variables and functions behind.
if ($MyInvocation.InvocationName -ne '.') {
    $word = if ($args.Count -gt 0) { "$($args[0])" } else { '' }
    if ($word -eq '') { Write-EnvCapabilitiesReport }
    elseif ($word -eq '-Export') { Write-EnvCapabilitiesExport }
    elseif ($word -in '-h', '-Help', '-?') {
        Write-Host 'usage: .\scripts\env-capabilities.ps1 [-Export]'
        Write-Host '       reports what this session can do. Changes nothing.'
    }
    else {
        [Console]::Error.WriteLine("unknown argument: $word")
        [Console]::Error.WriteLine('usage: .\scripts\env-capabilities.ps1 [-Export]')
        exit 2
    }
}
