#!/bin/zsh --no-rcs

###
#
#                    Author : Isaac Davenport
#                   Created : 12-13-2026
#             Last Modified : 12-13-2026
#                   Version : 1.0
#               Tested with : macOS 26.5.2
#
#   1.0: Initial version.
#
###

################################################################################
# AIAppInventory.sh - Extension Attribute
#
# Lists AI apps and local-model runtimes on this Mac, with versions, from
# /Applications, every user's ~/Applications, and the usual CLI install paths.
#
# This is the inventory that has to exist before an AI allowlist can: you
# cannot approve or block what you have not counted. Pair it with an
# allowlist (see ConfigProfiles/VSCodeEnterpriseRestrictions for the IDE
# side) and a smart group per unapproved app.
#
# Output: "None found" or one "Name version" per line.
################################################################################

set -uo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

# App bundle names to look for. Extend this list as new tools show up.
AI_APPS=(
  "ChatGPT" "Claude" "Microsoft Copilot" "Copilot" "Perplexity"
  "Cursor" "Windsurf" "Ollama" "LM Studio" "GPT4All" "Jan" "Msty"
  "DiffusionBee" "Draw Things"
)

# Command-line tools (agentic coding CLIs and local runtimes).
AI_CLIS=( "claude" "codex" "gemini" "ollama" "aider" )
CLI_DIRS=( "/usr/local/bin" "/opt/homebrew/bin" )

found=()

app_version() {
  /usr/bin/defaults read "$1/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo "?"
}

# Applications folders: system plus each real user's.
app_dirs=( "/Applications" )
for home in /Users/*(N/); do
  [[ "${home:t}" == "Shared" ]] && continue
  [[ -d "$home/Applications" ]] && app_dirs+=( "$home/Applications" )
  CLI_DIRS+=( "$home/.local/bin" "$home/.npm-global/bin" "$home/.bun/bin" )
done

for dir in $app_dirs; do
  for name in $AI_APPS; do
    app="$dir/$name.app"
    [[ -d "$app" ]] && found+=( "$name $(app_version "$app")" )
  done
done

for dir in $CLI_DIRS; do
  for cli in $AI_CLIS; do
    [[ -x "$dir/$cli" ]] && found+=( "$cli (CLI, $dir)" )
  done
done

# De-duplicate, keep order.
found=( ${(u)found} )

if (( ${#found} == 0 )); then
  echo "<result>None found</result>"
else
  echo "<result>${(F)found}</result>"
fi

exit 0
