# What .github/check.sh runs Invoke-ScriptAnalyzer with. A rule is excluded only with the
# reason it does not apply here, on the line above it.
@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # The scripts talk to a person at a console, in colour, and return nothing to a pipeline.
        'PSAvoidUsingWriteHost'

        # The scripts have -DryRun, carried by Invoke-Mutating. -WhatIf beside it would be a second, partial one.
        'PSUseShouldProcessForStateChangingFunctions'

        # It does not see a parameter used inside a nested function or script block, which is how these are used.
        'PSReviewUnusedParameter'

        # The functions are private, and are named for the bash function each one mirrors.
        'PSUseSingularNouns'
    )
}
