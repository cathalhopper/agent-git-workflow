# The recording in the README: a second agent claims work that overlaps the first one's
# claim, and scripts/claim.sh stops it. Regenerate it from the root of the repository with
# vhs (https://github.com/charmbracelet/vhs), which needs ttyd and ffmpeg:
#
#   vhs docs/demo/stop.tape
#
# What it types is run for real, in the throwaway repository setup.sh builds.

Output docs/demo/stop.gif

Require git

Set Shell bash
Set FontSize 16
Set Width 1000
Set Height 800
Set Padding 20
Set Framerate 12
Set TypingSpeed 25ms
Set Theme "GitHub Dark"

Hide
Type ". docs/demo/setup.sh && clear"
Enter
Sleep 3s
Show

Type `./scripts/claim.sh --claim fix/api-429-retries --split no \`
Enter
Type `  --scope "Back off when the API answers 429." --touches "src/api/client.ts"`
Sleep 500ms
Enter
Sleep 9s

# Leaving the shell deletes the throwaway repository.
Hide
Type "exit"
Enter
Sleep 1s
