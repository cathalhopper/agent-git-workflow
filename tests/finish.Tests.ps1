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
