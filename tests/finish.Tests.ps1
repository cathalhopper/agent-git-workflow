# Every row of tests/scenarios.txt, through scripts/finish.ps1 or scripts/claim.ps1.
#
#   $env:TEST_POWERSHELL   the PowerShell the script runs under. Default: the one running this
#   $env:TEST_KEEP         set it to keep the boxes, and print where they are
#
# Invoke-Pester tests/finish.Tests.ps1
#
# tests/lib/scenario.sh builds each box and judges each run, here as in tests/finish.bats.
# On Windows that is Git Bash's, and gh is tests/fakes/gh-shim.cs compiled to a gh.exe.

BeforeDiscovery {
    . "$PSScriptRoot/lib/Runner.ps1"
    $script:Scenarios = @(Get-Scenario)
}

BeforeAll {
    . "$PSScriptRoot/lib/Runner.ps1"
    Initialize-Runner
}

AfterAll {
    Remove-Item Env:TEST_CACHE
    if (-not $env:TEST_KEEP) { Remove-Item -Recurse -Force -LiteralPath $script:Suite }
}

Describe 'finish.ps1 and claim.ps1' {
    It '<Status>: <Id>' -ForEach $script:Scenarios {
        $result = Invoke-Scenario $Id
        if ($Status -eq 'live') {
            if ($result.Code -ne 0) { throw $result.Text }
        }
        elseif ($result.Code -eq 0) {
            throw 'this pending scenario passes: make its row live in tests/scenarios.txt'
        }
        elseif ($result.Code -ne 1) { throw $result.Text }
        else {
            $why = @($result.Text -split "`n")[2]
            if ($env:GITHUB_STEP_SUMMARY) {
                Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding UTF8 -Value "- pending: $Id, and fails as recorded"
            }
            Set-ItResult -Skipped -Because "it is PENDING, and fails as recorded: $why"
        }
    }
}

# What a prompt can pass and a command line cannot: a splatted table, a value on a switch, an
# array, and a number, which PowerShell parses before the script sees it.
# The first shard runs them, and TEST_ONLY, which names rows of the table, leaves them out.
$skipTyped = [bool]$env:TEST_ONLY -or ($env:TEST_SHARD -and $env:TEST_SHARD -notlike '1/*')
Describe 'a command typed at a prompt' -Skip:$skipTyped {
    It '<Typed>' -ForEach @(
        @{ Typed = '$with = @{ Cleanup = $true; Sha = ''0123abc'' }; ./scripts/finish.ps1 @with'; Code = 1; Says = 'is named 0123abc' }
        @{ Typed = './scripts/finish.ps1 -Cleanup -Sha 0123456'; Code = 1; Says = 'is named 0123456' }
        @{ Typed = './scripts/finish.ps1 -Cleanup -Sha:12e4567'; Code = 1; Says = 'is named 12e4567' }
        @{ Typed = './scripts/finish.ps1 -Merge:$false -Cleanup -Sha 0123abc'; Code = 1; Says = 'is named 0123abc' }
        @{ Typed = './scripts/finish.ps1 -Cleanup -Sha a,b'; Code = 2; Says = '-Sha takes one value' }
        @{ Typed = './scripts/finish.ps1 -Force'; Code = 2; Says = 'unknown argument: -Force' }
        @{ Typed = './scripts/finish.ps1 -Dry'; Code = 2; Says = 'unknown argument: -Dry' }
        @{ Typed = './scripts/finish.ps1 -Pr -Testing'; Code = 2; Says = '-Testing needs a value' }
        @{ Typed = './scripts/finish.ps1 stray'; Code = 2; Says = 'unknown argument: stray' }
        @{ Typed = './scripts/claim.ps1 -Claim 0123456 -Scope a -Touches b -Split no'; Code = 2; Says = '0123456' }
        @{ Typed = '$with = @{ Claim = ''bad..name'' }; ./scripts/claim.ps1 @with'; Code = 2; Says = 'not a valid branch name: bad..name' }
        @{ Typed = './scripts/claim.ps1 -DraftPr:$false -DryRun:$false'; Code = 0; Says = 'live claim(s)' }
        @{ Typed = './scripts/claim.ps1 -DraftPr:$true'; Code = 2; Says = 'only -DryRun means anything' }
        @{ Typed = './scripts/claim.ps1 -Claim feat/x -Scope -DryRun'; Code = 2; Says = '-Scope needs a value' }
        @{ Typed = '(Get-Help ./scripts/claim.ps1).Synopsis; $LASTEXITCODE = 0'; Code = 0; Says = 'Reports what is already claimed' }
        @{ Typed = '(Get-Help ./scripts/finish.ps1).Synopsis; $LASTEXITCODE = 0'; Code = 0; Says = 'Takes a finished branch' }
    ) {
        $box = (Join-Path $script:Suite "$([guid]::NewGuid().ToString('N'))/the box") -replace '\\', '/'
        New-Item -ItemType Directory -Path $box | Out-Null
        $made = Invoke-Harness @('prepare', 'cleanup-unknown-sha', '1', $box, 'ps1')
        if ($made.Code -ne 0) { throw $made.Text }
        $got = Invoke-ScriptUnderTest $box $Typed
        $said = [System.IO.File]::ReadAllText("$box/out") + [System.IO.File]::ReadAllText("$box/err")
        $said | Should -BeLike "*$Says*"
        $got | Should -Be $Code
    }
}
