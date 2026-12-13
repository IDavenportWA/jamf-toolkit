#!/bin/zsh --no-rcs

###
#
#                    Author : Isaac Davenport
#                   Created : 12-13-2026
#             Last Modified : 12-13-2026
#                   Version : 1.0
#               Tested with : macOS 26.5.2
#
#   1.0: Initial version. CrowdStrike Falcon profile.
#
###

################################################################################
# AgentHealth.sh - Extension Attribute
#
# Reports whether a security agent is actually doing its job on this Mac,
# not just whether a package was once installed:
#   installed -> running -> licensed -> at or above the minimum version
#
# Result is "Healthy (<version>)" or "Unhealthy: <every failed check>", so a
# smart group of  AgentHealth  like  Unhealthy  is the self-heal queue
# (see Scripts/AgentSelfHeal). Use "like Unhealthy", not "not like Healthy":
# Jamf's like is a case-insensitive substring match, and "Unhealthy"
# contains "healthy".
#
# The checks are the four functions in the AGENT PROFILE block. They ship
# set up for CrowdStrike Falcon; swap them to point at another agent.
# Scripts/AgentSelfHeal carries the same profile - keep the two in step.
################################################################################

set -uo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
autoload -Uz is-at-least

################################################################################
# AGENT PROFILE - CrowdStrike Falcon
# Verify the falconctl output strings against your sensor version before
# relying on them; CrowdStrike has changed the stats layout between releases.
################################################################################

AGENT_NAME="CrowdStrike Falcon"
MIN_VERSION="7.0"     # raise to your N-1 sensor policy
FALCONCTL="/Applications/Falcon.app/Contents/Resources/falconctl"

agent_stats() { "$FALCONCTL" stats agent_info 2>/dev/null; }

agent_installed() { [[ -x "$FALCONCTL" ]]; }

agent_running()   { agent_stats | grep -qiE "sensor operational:[[:space:]]*true"; }

agent_licensed()  { agent_stats | grep -qiE "agentID:[[:space:]]*[0-9a-f-]{8,}"; }

agent_version()   { agent_stats | awk -F': *' 'tolower($1) ~ /^[[:space:]]*version$/ {print $2; exit}'; }

################################################################################
# Checks
################################################################################

if ! agent_installed; then
  echo "<result>Unhealthy: not installed</result>"
  exit 0
fi

problems=()

agent_running  || problems+=("not running")
agent_licensed || problems+=("not licensed")

version="$(agent_version)"
if [[ -z "$version" ]]; then
  problems+=("version unknown")
elif ! is-at-least "$MIN_VERSION" "$version"; then
  problems+=("outdated ($version < $MIN_VERSION)")
fi

if (( ${#problems} == 0 )); then
  echo "<result>Healthy ($version)</result>"
else
  echo "<result>Unhealthy: ${(j:; :)problems}</result>"
fi

exit 0
