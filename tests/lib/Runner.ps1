# The PowerShell half of the harness: finds bash, runs a script in a box, and hands
# everything else to scenario.sh. Dot-sourced by tests/finish.Tests.ps1.
# PowerShell 5.1.

$script:Here = $PSScriptRoot
$script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'

# Git's own bash, found beside git: a bare `bash` on Windows is WSL's.
function Get-TestBash {
    if (-not $script:OnWindows) { return (Get-Command bash -CommandType Application)[0].Source }
    $dir = Split-Path (Get-Command git.exe -CommandType Application)[0].Source
    while ($dir) {
        $bash = Join-Path $dir 'bin\bash.exe'
        if (Test-Path -LiteralPath $bash) { return $bash }
        $dir = Split-Path $dir
    }
    throw 'Git Bash is not beside git'
}

# One call of scenario.sh. Returns its exit code and everything it printed.
function Invoke-Harness {
    param([Parameter(Mandatory)][string[]]$Arguments)
    $ErrorActionPreference = 'Continue'
    $script = ($script:Here -replace '\\', '/') + '/scenario.sh'
    $out = & (Get-TestBash) $script @Arguments 2>&1 | ForEach-Object { "$_" }
    [pscustomobject]@{ Code = $LASTEXITCODE; Text = (@($out) -join "`n") }
}

# The scenarios that apply here, as Pester's -ForEach takes them.
function Get-Scenario {
    $list = Invoke-Harness @('list', 'ps1')
    if ($list.Code -ne 0) { throw $list.Text }
    foreach ($line in ($list.Text -split "`n")) {
        $id, $status = $line -split "`t"
        @{ Id = $id; Status = $status }
    }
}

# A directory for this run's boxes, and the fakes the script under test finds on PATH.
function Initialize-Runner {
    $script:Suite = Join-Path ([System.IO.Path]::GetTempPath()) ('finish-tests-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $script:Suite | Out-Null
    $env:TEST_CACHE = (Join-Path $script:Suite 'cache') -replace '\\', '/'
    $fakes = Join-Path (Split-Path $script:Here) 'fakes'
    $script:PathFirst = $fakes
    if ($script:OnWindows) {
        # The compiler that ships with Windows, because pwsh cannot build an executable.
        $csc = Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
        $script:PathFirst = Join-Path $script:Suite 'bin'
        New-Item -ItemType Directory -Path $script:PathFirst | Out-Null
        $built = & $csc /nologo "/out:$(Join-Path $script:PathFirst 'gh.exe')" (Join-Path $fakes 'gh-shim.cs')
        if ($LASTEXITCODE -ne 0) { throw ($built -join "`n") }
    }
    $script:Shell = $env:TEST_POWERSHELL
    if (-not $script:Shell) { $script:Shell = (Get-Process -Id $PID).Path }
}

# Runs one step's command as a user would, from the box's directory, keeping stdout and
# stderr apart. Returns the exit code. $Typed is the command as typed at a prompt, for what
# -File cannot say; without it the step's own arguments go through -File.
function Invoke-ScriptUnderTest {
    param([Parameter(Mandatory)][string]$Box, [string]$Typed = '')

    $saved = @{}
    Get-ChildItem Env: | ForEach-Object { $saved[$_.Name] = $_.Value }
    $ErrorActionPreference = 'Continue'
    Push-Location -LiteralPath (Get-Content -Encoding UTF8 -LiteralPath "$Box/cwd")
    try {
        # What fx_isolate does in tests/lib/fixture.sh.
        Get-ChildItem Env: | Where-Object { $_.Name -cmatch '^(CLAUDE|GIT_|GH_|AGW_)' } |
            ForEach-Object { Remove-Item -LiteralPath "Env:$($_.Name)" }
        foreach ($line in (Get-Content -Encoding UTF8 -LiteralPath "$Box/env")) {
            $name, $value = $line -split '=', 2
            Set-Item -LiteralPath "Env:$name" -Value $value
        }
        if ($script:OnWindows) {
            $env:FAKE_GH_BASH = Get-TestBash
            $env:FAKE_GH_SCRIPT = (Join-Path (Split-Path $script:Here) 'fakes/gh') -replace '\\', '/'
        }
        $env:PATH = $script:PathFirst + [System.IO.Path]::PathSeparator + $env:PATH

        $name = Get-Content -LiteralPath "$Box/script"
        if ($Typed) {
            $said = @('' | & $script:Shell -NoProfile -NonInteractive -ExecutionPolicy Bypass `
                -Command "$Typed; exit `$LASTEXITCODE" 2>&1)
        }
        elseif ($script:OnWindows) {
            $arguments = @(Get-Content -Encoding UTF8 -LiteralPath "$Box/args")
            $said = @('' | & $script:Shell -NoProfile -NonInteractive -ExecutionPolicy Bypass `
                -File "./scripts/$name.ps1" @arguments 2>&1)
        }
        else {
            # Outside Windows, PowerShell expands src/* in an argument of a native command, and
            # nothing quotes one in an array. So bash starts the shell, and reads the arguments.
            $start = 'box=$0 shell=$1 script=$2; set --; while IFS= read -r a; do set -- "$@" "$a"; done < "$box/args"; exec "$shell" -NoProfile -NonInteractive -File "$script" "$@"'
            $said = @('' | & (Get-TestBash) -c $start $Box $script:Shell "./scripts/$name.ps1" 2>&1)
        }
        $code = $LASTEXITCODE
    }
    finally {
        Pop-Location
        Get-ChildItem Env: | Where-Object { -not $saved.ContainsKey($_.Name) } |
            ForEach-Object { Remove-Item -LiteralPath "Env:$($_.Name)" }
        foreach ($name in $saved.Keys) { Set-Item -LiteralPath "Env:$name" -Value $saved[$name] }
    }

    $isError = { $_ -is [System.Management.Automation.ErrorRecord] }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $err = @($said | Where-Object $isError | ForEach-Object { "$_" })
    $out = @($said | Where-Object { -not (& $isError) } | ForEach-Object { "$_" })
    [System.IO.File]::WriteAllText("$Box/out", (($out -join "`n") + "`n"), $utf8)
    [System.IO.File]::WriteAllText("$Box/err", (($err -join "`n") + "`n"), $utf8)
    return $code
}

# Runs every step of a scenario, up to the first that is not as the table says.
function Invoke-Scenario {
    param([Parameter(Mandatory)][string]$Id)
    $box = (Join-Path $script:Suite "$Id/the box") -replace '\\', '/'
    New-Item -ItemType Directory -Path $box | Out-Null
    if ($env:TEST_KEEP) { Write-Host "${Id}: $box" }

    $steps = [int](Invoke-Harness @('steps', $Id)).Text
    for ($step = 1; $step -le $steps; $step++) {
        $result = Invoke-Harness @('prepare', $Id, "$step", $box, 'ps1')
        if ($result.Code -ne 0) { return [pscustomobject]@{ Code = 2; Text = $result.Text } }
        $code = Invoke-ScriptUnderTest $box
        $result = Invoke-Harness @('judge', $Id, "$step", $box, "$code")
        if ($result.Code -ne 0) { break }
    }
    return $result
}
