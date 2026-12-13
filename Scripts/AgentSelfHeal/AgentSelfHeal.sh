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
#   Jamf parameters:
#     $4  (required) custom trigger of the policy that installs the agent
#     $5  (optional) failed runs before escalating, default 3
#     $6  (optional) escalation webhook URL (Power Automate, Teams workflow,
#         Slack, or a ticketing intake). Blank = log only.
#     $7  (optional) "dryrun" to log every repair step without running it
#
###

################################################################################
# AgentSelfHeal.sh
#
# Purpose:
#   Bring a security agent back to healthy without a ticket, and only hand
#   the Mac to a human once the automation has genuinely run out of moves.
#
# Behavior:
#   1) Run the same four checks as the AgentHealth EA
#   2) Healthy: clear the failure counter, recon, exit 0
#   3) Unhealthy: climb the repair ladder, re-checking after every rung
#        a) restart the agent's services
#        b) reinstall from the Jamf policy in $4
#   4) Still unhealthy: add one to a failure counter kept on the Mac
#   5) Counter reaches $5: POST one escalation to the webhook in $6, then
#      stop escalating until the agent recovers (no alert storms)
#   6) Recon every run, so the smart group reflects the result immediately
#
# Scope it to the smart group  AgentHealth  like  Unhealthy , recurring
# check-in, once per day. A healthy Mac drops out of scope on its next recon.
################################################################################

setopt pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
autoload -Uz is-at-least

SCRIPT_NAME="AgentSelfHeal"
LOG_FILE="/var/log/${SCRIPT_NAME}.log"
STATE_DIR="/Library/Management/${SCRIPT_NAME}"
STATE_PLIST="${STATE_DIR}/state.plist"
JAMF_BINARY="/usr/local/bin/jamf"

INSTALL_TRIGGER="${4:-}"
MAX_FAILURES="${5:-3}"
WEBHOOK_URL="${6:-}"
DRY_RUN="${7:-}"

[[ "$MAX_FAILURES" =~ ^[0-9]+$ ]] || MAX_FAILURES=3

################################################################################
# AGENT PROFILE - CrowdStrike Falcon (keep in step with the AgentHealth EA)
################################################################################

AGENT_NAME="CrowdStrike Falcon"
MIN_VERSION="7.0"
FALCONCTL="/Applications/Falcon.app/Contents/Resources/falconctl"

agent_stats()     { "$FALCONCTL" stats agent_info 2>/dev/null; }
agent_installed() { [[ -x "$FALCONCTL" ]]; }
agent_running()   { agent_stats | grep -qiE "sensor operational:[[:space:]]*true"; }
agent_licensed()  { agent_stats | grep -qiE "agentID:[[:space:]]*[0-9a-f-]{8,}"; }
agent_version()   { agent_stats | awk -F': *' 'tolower($1) ~ /^[[:space:]]*version$/ {print $2; exit}'; }

# Rung a: restart. For Falcon this is "load" only: unload is blocked by
# uninstall protection without a maintenance token, and load is harmless on
# a sensor that is already running. Most other agents want
#   /bin/launchctl kickstart -k system/<daemon label>
agent_restart() {
  "$FALCONCTL" load
}

################################################################################
# Helpers
################################################################################

log() {
  local line="$(date '+%Y-%m-%d %H:%M:%S') [$SCRIPT_NAME] $*"
  echo "$line"
  echo "$line" >> "$LOG_FILE" 2>/dev/null
}

# Prints "" when healthy, otherwise every failed check separated by "; ".
health_problems() {
  if ! agent_installed; then
    echo "not installed"
    return
  fi
  local problems=() version
  agent_running  || problems+=("not running")
  agent_licensed || problems+=("not licensed")
  version="$(agent_version)"
  if [[ -z "$version" ]]; then
    problems+=("version unknown")
  elif ! is-at-least "$MIN_VERSION" "$version"; then
    problems+=("outdated ($version < $MIN_VERSION)")
  fi
  echo "${(j:; :)problems}"
}

state_get() {
  /usr/bin/defaults read "$STATE_PLIST" "$1" 2>/dev/null || echo "$2"
}

# state_set <key> <-int|-bool> <value>
state_set() {
  [[ -n "$DRY_RUN" ]] && { log "dryrun: would set $1=$3"; return; }
  /bin/mkdir -p "$STATE_DIR"
  /usr/bin/defaults write "$STATE_PLIST" "$1" "$2" "$3"
}

pause() { [[ -n "$DRY_RUN" ]] || sleep "$1"; }

run_step() {
  local label="$1"; shift
  if [[ -n "$DRY_RUN" ]]; then
    log "dryrun: would $label"
    return 0
  fi
  log "$label"
  "$@" >> "$LOG_FILE" 2>&1
}

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"
  print -rn -- "$s"
}

escalate() {
  local problems="$1" failures="$2"
  local serial host payload
  serial="$(/usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice | awk -F'"' '/IOPlatformSerialNumber/ {print $4}')"
  host="$(/usr/sbin/scutil --get ComputerName 2>/dev/null)"

  if [[ -z "$WEBHOOK_URL" ]]; then
    log "ESCALATE (no webhook set): $AGENT_NAME still unhealthy after $failures failed runs: $problems"
    return 0
  fi

  payload=$(printf '{"agent":"%s","serial":"%s","computer":"%s","failedRuns":%s,"problems":"%s"}' \
    "$(json_escape "$AGENT_NAME")" "$(json_escape "$serial")" "$(json_escape "$host")" \
    "$failures" "$(json_escape "$problems")")

  if [[ -n "$DRY_RUN" ]]; then
    log "dryrun: would POST $payload"
    return 0
  fi

  if /usr/bin/curl -fsS --max-time 20 -H "Content-Type: application/json" -d "$payload" "$WEBHOOK_URL" >/dev/null; then
    log "Escalated to webhook: $problems"
    state_set Escalated -bool true
  else
    log "Webhook POST failed; will try again next run"
  fi
}

recon() {
  [[ -n "$DRY_RUN" || ! -x "$JAMF_BINARY" ]] && return
  "$JAMF_BINARY" recon >/dev/null 2>&1
}

################################################################################
# Main
################################################################################

if [[ $EUID -ne 0 && -z "$DRY_RUN" ]]; then
  echo "Run as root (Jamf policies do), or pass dryrun as \$7."
  exit 1
fi

problems="$(health_problems)"

if [[ -z "$problems" ]]; then
  log "$AGENT_NAME healthy ($(agent_version)); clearing failure counter"
  state_set FailedRuns -int 0
  state_set Escalated -bool false
  recon
  exit 0
fi

log "$AGENT_NAME unhealthy: $problems"

# Rung a: a restart fixes a stopped or wedged agent and costs nothing.
if [[ "$problems" != "not installed" ]]; then
  run_step "restart $AGENT_NAME" agent_restart
  pause 10
  problems="$(health_problems)"
  [[ -n "$DRY_RUN" ]] && log "dryrun: re-check after restart would read: ${problems:-healthy}"
fi

# Rung b: reinstall covers missing, outdated and unlicensed (the install
# policy carries the licence/CID), and anything a restart did not fix.
if [[ -n "$problems" ]]; then
  if [[ -n "$INSTALL_TRIGGER" ]]; then
    run_step "reinstall via jamf policy -event $INSTALL_TRIGGER" "$JAMF_BINARY" policy -event "$INSTALL_TRIGGER"
    pause 30
    problems="$(health_problems)"
  else
    log "No install trigger in \$4; skipping reinstall"
  fi
fi

if [[ -z "$problems" && -z "$DRY_RUN" ]]; then
  log "$AGENT_NAME repaired"
  state_set FailedRuns -int 0
  state_set Escalated -bool false
  recon
  exit 0
fi

failures=$(( $(state_get FailedRuns 0) + 1 ))
state_set FailedRuns -int "$failures"
log "Still unhealthy after repair ($failures/$MAX_FAILURES): $problems"

if (( failures >= MAX_FAILURES )) && [[ "$(state_get Escalated 0)" != "1" ]]; then
  escalate "$problems" "$failures"
fi

recon
exit 1
