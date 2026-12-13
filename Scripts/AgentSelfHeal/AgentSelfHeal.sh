#!/bin/zsh --no-rcs

###
#
#                    Author : Isaac Davenport
#                   Created : 12-13-2026
#             Last Modified : 12-13-2026
#                   Version : 1.2
#               Tested with : macOS 27.2
#
#   1.0: Initial version. Required apps, repair rules, deferrals and the agent
#        persona all come from one configuration profile, the way App
#        Auto-Patch is configured. Ships with a CrowdStrike Falcon default.
#   1.1: Compliance deadline with a red overdue pop-up, one pop-up per run
#        with each app's own icon, support contacts, Slack/Teams webhook
#        formats, timeouts on every check, hardening from code review.
#   1.2: Records last run, monthly repairs and deferrals for the
#        AgentSelfHealStats Extension Attributes.
#
#   Jamf parameters:
#     $4  (optional) "dryrun" to log every step without changing anything
#
###

################################################################################
# AgentSelfHeal.sh - A.S.H. (Agent Self-Heal); the default mascot is Agent ASH
#
# Purpose:
#   Keep the apps a Mac must have to be compliant (EDR, VPN, DLP, MDM agents)
#   installed, running and current, without a ticket. Only hand a Mac to a
#   human once the automation has genuinely run out of moves.
#
# Configuration: one managed-preferences profile, domain below. Every key is
# listed in the README and in the example plist next to this script. With no
# RequiredApps in the profile, the built-in CrowdStrike Falcon default is used.
#
# Behavior, per required app:
#   1) Check: installed, running, each configured check, minimum version
#   2) Healthy: forget it
#   3) Unhealthy: restart command, re-check; then reinstall via its Jamf
#      trigger, re-check. A reinstall can ask first, with limited deferrals
#   4) Still unhealthy: count a failed run; at MaxFailures tell the user and
#      POST one escalation to the webhook
#   5) Broken for ComplianceDays (default 14): overdue. Escalate again and
#      remind the user with a red banner and a louder sound, at most every
#      OverdueReminderHours
#   6) ONE pop-up per run, every app with its own icon: fixed (green tick),
#      broken (yellow), overdue (red X), plus how to reach the support team
#   7) Recon once at the end so the AgentHealth smart groups update
#
# Scope it to the smart group  AgentHealth  like  Unhealthy , recurring
# check-in, once per day.
################################################################################

setopt pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
autoload -Uz is-at-least

SCRIPT_NAME="AgentSelfHeal"
DOMAIN="com.github.idavenportwa.agentselfheal"
LOG_FILE="/var/log/${SCRIPT_NAME}.log"
STATE_DIR="/Library/Management/${SCRIPT_NAME}"
STATE_PLIST="${STATE_DIR}/state.plist"
NOTICE_MARKER="/var/tmp/${SCRIPT_NAME}.notice"
JAMF_BINARY="/usr/local/bin/jamf"
SW_DIALOG="/usr/local/bin/dialog"
DEFAULT_ICON="https://raw.githubusercontent.com/IDavenportWA/jamf-toolkit/main/Scripts/AgentSelfHeal/images/agent-self-heal.png"

DRY_RUN=""
[[ "${4:l}" == "dryrun" ]] && DRY_RUN=1

################################################################################
# Logging and state
################################################################################

log() {
  local line="$(date '+%Y-%m-%d %H:%M:%S') [$SCRIPT_NAME] $*"
  print -r -- "$line"
  print -r -- "$line" >> "$LOG_FILE" 2>/dev/null
}

state_get() {
  /usr/bin/defaults read "$STATE_PLIST" "$1" 2>/dev/null || print -r -- "$2"
}

# state_set <key> <-int|-bool> <value>
state_set() {
  [[ -n "$DRY_RUN" ]] && { log "dryrun: would set $1=$3"; return; }
  /bin/mkdir -p "$STATE_DIR"
  /usr/bin/defaults write "$STATE_PLIST" "$1" "$2" "$3"
}

pause() { [[ -n "$DRY_RUN" ]] || sleep "$1"; }

# >>> shared with ExtensionAttributes/AgentHealth (CI checks they match) >>>
# run_cmd <seconds> <command> - run an admin-configured command with a hard
# timeout, no stdin and no zsh startup files. Returns the command's status
# (124 on timeout).
run_cmd() {
  if [[ -x /usr/bin/timeout ]]; then
    /usr/bin/timeout "$1" /bin/zsh -f -c "$2" </dev/null
  else
    /usr/bin/perl -e 'alarm shift; exec @ARGV' "$1" /bin/zsh -f -c "$2" </dev/null
  fi
}

################################################################################
# Configuration
################################################################################

# The profile. The /Library/Preferences fallback is for testing without MDM;
# its commands run as root, so it must be owned by root and not writable by
# anyone else.
CONFIG=""
if [[ -f "/Library/Managed Preferences/${DOMAIN}.plist" ]]; then
  CONFIG="/Library/Managed Preferences/${DOMAIN}.plist"
elif [[ -f "/Library/Preferences/${DOMAIN}.plist" ]]; then
  read -r cfg_owner cfg_mode <<< "$(/usr/bin/stat -f '%u %Lp' "/Library/Preferences/${DOMAIN}.plist")"
  if [[ "$cfg_owner" == 0 ]] && (( (8#$cfg_mode & 8#022) == 0 )); then
    CONFIG="/Library/Preferences/${DOMAIN}.plist"
  fi
fi

# Used for RequiredApps only when the profile doesn't list any.
DEFAULT_APPS='<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>RequiredApps</key>
  <array>
    <dict>
      <key>Name</key><string>CrowdStrike Falcon</string>
      <key>Path</key><string>/Applications/Falcon.app/Contents/Resources/falconctl</string>
      <key>VersionCommand</key><string>/Applications/Falcon.app/Contents/Resources/falconctl stats agent_info | awk -F": *" "tolower(\$1) ~ /^[[:space:]]*version\$/ {print \$2; exit}"</string>
      <key>MinimumVersion</key><string>7.0</string>
      <key>Checks</key>
      <array>
        <dict>
          <key>Label</key><string>not running</string>
          <key>Command</key><string>/Applications/Falcon.app/Contents/Resources/falconctl stats agent_info | grep -qiE "sensor operational:[[:space:]]*true"</string>
        </dict>
        <dict>
          <key>Label</key><string>not licensed</string>
          <key>Command</key><string>/Applications/Falcon.app/Contents/Resources/falconctl stats agent_info | grep -qiE "agentID:[[:space:]]*[0-9a-f-]{8,}"</string>
        </dict>
      </array>
      <key>RestartCommand</key><string>/Applications/Falcon.app/Contents/Resources/falconctl load</string>
      <key>InstallTrigger</key><string>install-falcon</string>
    </dict>
  </array>
</dict>
</plist>'

# pref <keypath> [default]  (keypath like "MaxFailures" or "SupportURL")
pref() {
  local v=""
  [[ -n "$CONFIG" ]] && v="$(/usr/bin/plutil -extract "$1" raw -o - "$CONFIG" 2>/dev/null)"
  print -r -- "${v:-${2:-}}"
}

APPS_FROM="profile"
APP_COUNT="$(pref RequiredApps 0)"
if ! [[ "$APP_COUNT" =~ ^[0-9]+$ ]] || (( APP_COUNT == 0 )); then
  APPS_FROM="built-in"
  APP_COUNT=1
fi

# app <index> <key> [default]  - a key of one RequiredApps entry
app() {
  local v=""
  if [[ "$APPS_FROM" == "profile" ]]; then
    v="$(/usr/bin/plutil -extract "RequiredApps.$1.$2" raw -o - "$CONFIG" 2>/dev/null)"
  else
    v="$(print -r -- "$DEFAULT_APPS" | /usr/bin/plutil -extract "RequiredApps.$1.$2" raw -o - - 2>/dev/null)"
  fi
  print -r -- "${v:-${3:-}}"
}

# app_id <index> - state key prefix: the ID key, else Name minus symbols
app_id() {
  local id="$(app "$1" ID)"
  [[ -z "$id" ]] && id="$(app "$1" Name)"
  id="${id//[^A-Za-z0-9]/}"
  print -r -- "${id:-App$1}"
}

CHECK_TIMEOUT="$(pref CheckTimeoutSeconds 30)"
[[ "$CHECK_TIMEOUT" =~ ^[0-9]+$ ]] && (( CHECK_TIMEOUT > 0 )) || CHECK_TIMEOUT=30
COMPLIANCE_DAYS="$(pref ComplianceDays 14)"
[[ "$COMPLIANCE_DAYS" =~ ^[0-9]+$ ]] || COMPLIANCE_DAYS=14

# app_limit <index> - this app's compliance deadline in days (0 = none)
app_limit() {
  local limit="$(app "$1" ComplianceDays "$COMPLIANCE_DAYS")"
  [[ "$limit" =~ ^[0-9]+$ ]] || limit=$COMPLIANCE_DAYS
  print -r -- "$limit"
}

app_version() {
  local cmd app_path
  cmd="$(app "$1" VersionCommand)"
  app_path="$(app "$1" Path)"
  if [[ -n "$cmd" ]]; then
    # first line, minus terminal colour codes and control characters
    run_cmd "$CHECK_TIMEOUT" "$cmd" 2>/dev/null | head -1 \
      | /usr/bin/sed -E $'s/\e\\[[0-9;]*[A-Za-z]//g' | tr -d '[:cntrl:]'
  elif [[ "$app_path" == *.app ]]; then
    /usr/bin/defaults read "$app_path/Contents/Info" CFBundleShortVersionString 2>/dev/null
  fi
}

# app_problems <index> - prints "" when healthy, else every failed check
# separated by "; "
app_problems() {
  local i="$1" app_path process min version n c label cmd
  local problems=()

  app_path="$(app "$i" Path)"
  if [[ -n "$app_path" && ! -e "$app_path" ]]; then
    print -r -- "not installed"
    return
  fi

  process="$(app "$i" ProcessName)"
  if [[ -n "$process" ]] && ! /usr/bin/pgrep -xq "$process"; then
    problems+=("not running")
  fi

  n="$(app "$i" Checks 0)"
  [[ "$n" =~ ^[0-9]+$ ]] || n=0
  for (( c = 0; c < n; c++ )); do
    cmd="$(app "$i" "Checks.$c.Command")"
    [[ -z "$cmd" ]] && continue
    label="$(app "$i" "Checks.$c.Label" "check $((c + 1)) failed")"
    label="${label//[[:cntrl:]]/ }"
    run_cmd "$CHECK_TIMEOUT" "$cmd" >/dev/null 2>&1 || problems+=("$label")
  done

  min="$(app "$i" MinimumVersion)"
  if [[ -n "$min" ]]; then
    version="$(app_version "$i")"
    if [[ -z "$version" ]]; then
      problems+=("version unknown")
    elif ! is-at-least "$min" "$version"; then
      problems+=("outdated ($version < $min)")
    fi
  fi

  print -r -- "${(j:; :)problems}"
}
# <<< shared with ExtensionAttributes/AgentHealth <<<

PERSONA_NAME="$(pref PersonaName "A.S.H.")"
PERSONA_ICON="$(pref PersonaIcon "$DEFAULT_ICON")"
TEAM_NAME="$(pref TeamName "IT")"
SUPPORT_URL="$(pref SupportURL)"
SUPPORT_CHAT_URL="$(pref SupportChatURL)"
SUPPORT_PHONE="$(pref SupportPhone)"
SUPPORT_EMAIL="$(pref SupportEmail)"
OVERDUE_NOTE="$(pref OverdueNote "Access to company apps may be blocked until it's fixed.")"
NOTIFY="$(pref Notify true)"
MAX_FAILURES="$(pref MaxFailures 3)"
WEBHOOK_URL="$(pref WebhookURL)"
WEBHOOK_FORMAT="$(pref WebhookFormat json)"
DEFERRAL_LIMIT="$(pref DeferralLimit 3)"
PROMPT_TIMEOUT="$(pref PromptTimeoutSeconds 300)"
INSTALL_TIMEOUT="$(pref InstallTimeoutSeconds 1800)"
NOTICE_TIMEOUT="$(pref NoticeTimeoutSeconds 60)"
STICKY_ESCALATION="$(pref EscalationNeedsClick true)"
REMINDER_HOURS="$(pref OverdueReminderHours 24)"
WARNING_SOUND="$(pref WarningSound /System/Library/Sounds/Funk.aiff)"
OVERDUE_SOUND="$(pref OverdueSound /System/Library/Sounds/Sosumi.aiff)"
NOW="$(date +%s)"

[[ "$MAX_FAILURES" =~ ^[0-9]+$ ]] && (( MAX_FAILURES > 0 )) || MAX_FAILURES=3
[[ "$DEFERRAL_LIMIT" =~ ^[0-9]+$ ]] || DEFERRAL_LIMIT=3
[[ "$PROMPT_TIMEOUT" =~ ^[0-9]+$ ]] && (( PROMPT_TIMEOUT > 0 )) || PROMPT_TIMEOUT=300
[[ "$INSTALL_TIMEOUT" =~ ^[0-9]+$ ]] && (( INSTALL_TIMEOUT > 0 )) || INSTALL_TIMEOUT=1800
[[ "$NOTICE_TIMEOUT" =~ ^[0-9]+$ ]] || NOTICE_TIMEOUT=60
[[ "$REMINDER_HOURS" =~ ^[0-9]+$ ]] || REMINDER_HOURS=24
is_off() { [[ "${1:l}" == "false" || "$1" == "0" ]]; }

# app_icon <index> - the installed app's own icon first; if it isn't
# installed, the Icon key (a Self Service icon URL works well); else a
# generic "missing app" symbol
app_icon() {
  local p icon
  p="$(app "$1" Path)"
  while [[ -n "$p" && "$p" != "/" && "$p" != *.app ]]; do p="${p:h}"; done
  [[ "$p" == *.app && -d "$p" ]] && { print -r -- "$p"; return; }
  icon="$(app "$1" Icon)"
  print -r -- "${icon:-SF=questionmark.app.dashed}"
}

################################################################################
# Talking to the user
################################################################################

CONSOLE_USER="$(/usr/bin/stat -f %Su /dev/console)"
CONSOLE_UID="$(/usr/bin/id -u "$CONSOLE_USER" 2>/dev/null)"

can_show_ui() {
  is_off "$NOTIFY" && return 1
  [[ -z "$CONSOLE_UID" ]] && return 1
  case "$CONSOLE_USER" in ""|root|loginwindow|_mbsetupuser) return 1 ;; esac
  [[ -x "$SW_DIALOG" ]]
}

# run_dialog <args...>  - as the console user; returns swiftDialog's exit code
run_dialog() {
  /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -u "$CONSOLE_USER" "$SW_DIALOG" \
    --title "${DIALOG_TITLE:-$PERSONA_NAME}" --titlefont "${DIALOG_TITLEFONT:-size=17}" \
    --icon "$PERSONA_ICON" --iconsize 96 \
    --messagefont size=13 \
    --width 560 --height "${DIALOG_HEIGHT:-230}" \
    --position "${DIALOG_POSITION:-bottomright}" --moveable --ontop \
    "$@" >/dev/null 2>&1
}

# ask_reinstall <app name> <deferrals left>
#   0 = fix now (or nobody to ask), 1 = user chose Later or let it time out,
#   2 = the prompt itself failed: don't reinstall and don't use a deferral
ask_reinstall() {
  local name="$1" left="$2" times="times" rc
  (( left == 1 )) && times="time"
  if [[ -n "$DRY_RUN" ]]; then
    log "dryrun: would ask to reinstall $name ($left deferrals left)"
    return 0
  fi
  can_show_ui || return 0
  run_dialog \
    --message "**${name} needs a quick reinstall to keep this Mac protected.**<br><br>It takes a couple of minutes and you can keep working. You can put it off ${left} more ${times}." \
    --button1text "Fix it now" --button2text "Later" \
    --timer "$PROMPT_TIMEOUT" --hidedefaultkeyboardaction
  rc=$?
  case $rc in
    0) return 0 ;;
    2|4) return 1 ;;   # Later, or timed out: both count as a deferral
    *) log "Reinstall prompt for $name failed (swiftDialog exit $rc)"; return 2 ;;
  esac
}

# support_line - how to reach the support team, for the message body
support_line() {
  local parts=()
  [[ -n "$SUPPORT_URL" ]] && parts+=("[Open a ticket](${SUPPORT_URL})")
  [[ -n "$SUPPORT_CHAT_URL" ]] && parts+=("[Chat with us](${SUPPORT_CHAT_URL})")
  [[ -n "$SUPPORT_PHONE" ]] && parts+=("${SUPPORT_PHONE}")
  [[ -n "$SUPPORT_EMAIL" ]] && parts+=("[${SUPPORT_EMAIL}](mailto:${SUPPORT_EMAIL})")
  (( ${#parts} )) && print -r -- "<br><br>**Get help:** ${(j: | :)parts}"
}

# notify_user - one pop-up for the whole run, built from the report_* arrays
#   only fixed:   persona icon, closes after NoticeTimeoutSeconds
#   any broken:   yellow, stays until clicked (EscalationNeedsClick)
#   any overdue:  blurs the screen behind a centred pop-up with a red title
#                 and badge, louder sound x3 (same pattern as RestartMac's
#                 final warning), always stays until clicked
#   Return and Esc are disabled on the sticky ones, so a user typing in
#   another app can't dismiss it without seeing it. Returns 0 if it was shown.
# names <name...> - "A", "A and B", "A, B and C"
names() {
  if (( $# < 3 )); then print -r -- "${(j: and :)@}"
  else print -r -- "${(j:, :)@[1,-2]} and ${@[-1]}"; fi
}

notify_user() {
  (( ${#report_items} )) || return 1
  local level="fixed" msg button="Nice work" args=() snd="" height team
  team="${(U)TEAM_NAME[1]}${TEAM_NAME[2,-1]}"
  (( ${#report_broken} )) && level="broken"
  (( ${#report_overdue} )) && level="overdue"

  case "$level" in
    fixed)
      msg="**I found something broken on this Mac, and fixed it.**<br><br>Your Mac is protected again. Nothing for you to do."
      (( NOTICE_TIMEOUT > 0 )) && args=(--timer "$NOTICE_TIMEOUT" --hidetimerbar)
      ;;
    broken)
      msg="**I couldn't fix $(names "${report_broken[@]}") on this Mac.**<br><br>${team} has the details and will be in touch. You can keep working.$(support_line)"
      button="Got it"; snd="$WARNING_SOUND"
      if is_off "$STICKY_ESCALATION"; then
        (( NOTICE_TIMEOUT > 0 )) && args=(--timer "$NOTICE_TIMEOUT" --hidetimerbar)
      else
        args=(--hidedefaultkeyboardaction)
      fi
      ;;
    overdue)
      local verb="has"; (( ${#report_overdue} > 1 )) && verb="have"
      msg="**$(names "${report_overdue[@]}") ${verb} been broken too long, so this Mac is out of compliance.**<br><br>Contact ${TEAM_NAME} today. ${OVERDUE_NOTE}$(support_line)"
      button="I'll contact them"
      args=(--overlayicon "SF=exclamationmark.triangle.fill,colour=#DC2626" --blurscreen --hidedefaultkeyboardaction)
      ;;
  esac
  [[ -n "$SUPPORT_URL" && "$level" != "fixed" ]] && args+=(--infobuttontext "Open a ticket" --infobuttonaction "$SUPPORT_URL")
  [[ -n "$snd" && -f "$snd" ]] && args+=(--sound "$snd")

  if [[ -n "$DRY_RUN" ]]; then
    log "dryrun: would show the $level pop-up: ${${msg//<br>/ }//\*\*/} / ${(j:, :)report_names}"
    return 0
  fi
  can_show_ui || return 1

  # Close this tool's pop-up from an earlier run, so ignored ones don't pile up
  /usr/bin/pkill -U "$CONSOLE_UID" -f -- "--commandfile ${NOTICE_MARKER}" 2>/dev/null
  height=$(( 200 + 60 * ${#report_items} ))
  if [[ "$level" != "fixed" && -n "$(support_line)" ]]; then
    (( height += 70 ))
    (( height < 400 )) && height=400   # room for the message plus contacts
  fi
  local title="$PERSONA_NAME" titlefont="size=17" position="bottomright"
  if [[ "$level" == "overdue" ]]; then
    (( height += 10 ))
    title="${PERSONA_NAME}: out of compliance"
    titlefont="size=17,colour=#DC2626"
    position="center"
  fi

  # Detach fully: a background job that keeps stdout open holds the Jamf
  # policy (which reads the script output to EOF) until the dialog closes.
  DIALOG_HEIGHT=$height DIALOG_TITLE="$title" DIALOG_TITLEFONT="$titlefont" \
    DIALOG_POSITION="$position" run_dialog --message "$msg" --button1text "$button" \
    --jsonstring "{\"listitem\":[${(j:,:)report_items}]}" \
    --commandfile "$NOTICE_MARKER" "${args[@]}" </dev/null >/dev/null 2>&1 &!

  # Overdue: the louder sound three times, overlapping, as the user
  if [[ "$level" == "overdue" && -f "$OVERDUE_SOUND" ]]; then
    /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -u "$CONSOLE_USER" \
      /bin/zsh -f -c '/usr/bin/afplay "$1" & sleep 0.2; /usr/bin/afplay "$1" & sleep 0.4; /usr/bin/afplay "$1"; wait' _ "$OVERDUE_SOUND" </dev/null >/dev/null 2>&1 &!
  fi
  return 0
}

################################################################################
# Escalation
################################################################################

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"; s="${s//$'\r'/\\r}"; s="${s//$'\t'/\\t}"
  s="${s//[[:cntrl:]]/}"
  print -rn -- "$s"
}

# escalate <app name> <problems> <failed runs> <day> <overdue true|false>
#   returns 0 once delivered (or when no webhook is set)
escalate() {
  local name="$1" problems="$2" failures="$3" day="$4" overdue="$5"
  local serial host text payload
  serial="$(/usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice | awk -F'"' '/IOPlatformSerialNumber/ {print $4}')"
  host="$(/usr/sbin/scutil --get ComputerName 2>/dev/null)"
  text="${PERSONA_NAME}: ${name} is still broken on ${host} (${serial}) after ${failures} repair runs, day ${day}"
  [[ "$overdue" == "true" ]] && text+=", OVERDUE"
  text+=". Problems: ${problems}"

  if [[ -z "$WEBHOOK_URL" ]]; then
    log "ESCALATE (no webhook set): $text"
    return 0
  fi

  case "${WEBHOOK_FORMAT:l}" in
    teams)  # Teams Workflows "when a webhook request is received"
      payload=$(printf '{"type":"message","attachments":[{"contentType":"application/vnd.microsoft.card.adaptive","content":{"type":"AdaptiveCard","version":"1.4","body":[{"type":"TextBlock","text":"%s","wrap":true}]}}]}' \
        "$(json_escape "$text")") ;;
    slack)
      payload=$(printf '{"text":"%s"}' "$(json_escape "$text")") ;;
    *)      # raw fields for a ticketing intake or Power Automate, plus text
      payload=$(printf '{"text":"%s","persona":"%s","app":"%s","serial":"%s","computer":"%s","failedRuns":%d,"day":%d,"overdue":%s,"problems":"%s"}' \
        "$(json_escape "$text")" "$(json_escape "$PERSONA_NAME")" "$(json_escape "$name")" \
        "$(json_escape "$serial")" "$(json_escape "$host")" "$failures" "$day" "$overdue" \
        "$(json_escape "$problems")") ;;
  esac

  if [[ -n "$DRY_RUN" ]]; then
    log "dryrun: would POST $payload"
    return 0
  fi

  if /usr/bin/curl -fsS --proto '=https' --max-time 20 -H "Content-Type: application/json" \
      -d "$payload" --url "$WEBHOOK_URL" >/dev/null 2>&1; then
    log "Escalated $name to the webhook"
    return 0
  fi
  log "Webhook POST failed for $name; will try again next run"
  return 1
}

################################################################################
# Repair one app
################################################################################

report_items=()     # swiftDialog list items (JSON), for the pop-up
report_names=()
report_broken=()
report_overdue=()
notify_keys=()      # state to write only once the pop-up has really shown
result=0

# report <index> <name> <status> <status text>
report() {
  report_items+=("$(printf '{"title":"%s","icon":"%s","status":"%s","statustext":"%s"}' \
    "$(json_escape "$2")" "$(json_escape "$(app_icon "$1")")" "$3" "$(json_escape "$4")")")
  report_names+=("$2 ($4)")
}

# Fleet stats for the AgentSelfHealStats Extension Attributes. Underscore
# keys can't collide with app ids (letters and digits only), and all_clear
# never touches them. Kept for this month and the two before it.
MONTH="$(/bin/date -r "$NOW" +%Y-%m)"

# stat_bump <Repairs|Deferred> <app name> <app id>
stat_bump() {
  [[ -n "$DRY_RUN" ]] && return
  # Plain characters only: plutil's JSON escapes / and " (which would break
  # the EAs' parsing), so fall back to the id if nothing is left
  local app="${2//[^A-Za-z0-9 ._()+-]/}"
  app="${(j: :)${=app}}"   # squeeze and trim spaces
  [[ -n "$app" ]] || app="$3"
  local key="_${1}.${MONTH}.${app}"
  local n="$(state_get "$key" 0)"
  [[ "$n" =~ ^[0-9]+$ ]] || n=0
  state_set "$key" -int $(( n + 1 ))
}

prune_stats() {
  [[ -n "$DRY_RUN" || ! -f "$STATE_PLIST" ]] && return
  local cutoff key
  # From the 1st, so the 31st minus two months can't skip a month
  cutoff="$(/bin/date -j -v-2m -f %Y-%m-%d "${MONTH}-01" +%Y-%m)"
  /usr/bin/plutil -convert json -o - "$STATE_PLIST" 2>/dev/null \
    | /usr/bin/grep -oE '"_(Repairs|Deferred)\.[0-9]{4}-[0-9]{2}\.[^"]*"' \
    | while IFS= read -r key; do
        key="${key//\"/}"
        [[ "${${key#*.}%%.*}" < "$cutoff" ]] && /usr/bin/defaults delete "$STATE_PLIST" "$key" 2>/dev/null
      done
}

# all_clear <id> - forget a now-healthy app. Writes nothing when there was
# nothing to forget (the run itself only records _LastRun).
all_clear() {
  local k
  [[ -f "$STATE_PLIST" ]] || return 0
  /usr/bin/plutil -convert json -o - "$STATE_PLIST" 2>/dev/null | /usr/bin/grep -q "\"${1}\." || return 0
  for k in FailedRuns Deferrals Escalated Notified BrokenSince OverdueEscalated LastOverdueNotice; do
    if [[ -n "$DRY_RUN" ]]; then
      log "dryrun: would clear ${1}.${k}"
    else
      /usr/bin/defaults delete "$STATE_PLIST" "${1}.${k}" 2>/dev/null
    fi
  done
}

heal_app() {
  local i="$1" name id problems found restart trigger ask left failures rc
  local since day limit last
  name="$(app "$i" Name "App $((i + 1))")"
  id="$(app_id "$i")"

  problems="$(app_problems "$i")"
  if [[ -z "$problems" ]]; then
    log "$name healthy"
    all_clear "$id"
    return
  fi
  found="$problems"
  log "$name unhealthy: $problems"

  # Start the compliance clock the first time it's seen broken
  since="$(state_get "${id}.BrokenSince" 0)"
  [[ "$since" =~ ^[0-9]+$ ]] || since=0
  if (( since == 0 )); then
    since=$NOW
    state_set "${id}.BrokenSince" -int "$NOW"
  fi

  # Rung 1: restart. Free, and fixes a stopped or wedged agent.
  restart="$(app "$i" RestartCommand)"
  if [[ -n "$restart" && "$problems" != "not installed" ]]; then
    if [[ -n "$DRY_RUN" ]]; then
      log "dryrun: would restart $name"
    else
      run_cmd "$CHECK_TIMEOUT" "$restart" >/dev/null 2>&1
      log "Restarted $name (exit $?)"
      pause 10
      problems="$(app_problems "$i")"
    fi
  fi

  # Rung 2: reinstall through the app's own Jamf install policy.
  trigger="$(app "$i" InstallTrigger)"
  if [[ -n "$problems" && -n "$trigger" ]]; then
    ask="$(app "$i" PromptBeforeReinstall false)"
    left=$(( DEFERRAL_LIMIT - $(state_get "${id}.Deferrals" 0) ))
    rc=0
    if [[ "${ask:l}" == "true" || "$ask" == "1" ]] && (( left > 0 )); then
      ask_reinstall "$name" "$left"; rc=$?
    fi
    if (( rc == 1 )); then
      state_set "${id}.Deferrals" -int $(( DEFERRAL_LIMIT - left + 1 ))
      log "$name reinstall deferred by the user ($(( left - 1 )) left)"
      stat_bump Deferred "$name" "$id"
      result=1
      return
    elif (( rc == 2 )); then
      result=1
      return
    fi
    if [[ -n "$DRY_RUN" ]]; then
      log "dryrun: would reinstall $name via jamf policy -event $trigger"
    else
      run_cmd "$INSTALL_TIMEOUT" "${(q)JAMF_BINARY} policy -event ${(q)trigger}" >/dev/null 2>&1
      log "Reinstalled $name via jamf policy -event $trigger (exit $?)"
      pause 30
      problems="$(app_problems "$i")"
    fi
  fi

  if [[ -z "$problems" && -z "$DRY_RUN" ]]; then
    log "$name repaired ($found)"
    all_clear "$id"
    stat_bump Repairs "$name" "$id"
    report "$i" "$name" success "Fixed"
    return
  fi
  result=1

  failures=$(( $(state_get "${id}.FailedRuns" 0) + 1 ))
  state_set "${id}.FailedRuns" -int "$failures"
  day=$(( (NOW - since) / 86400 + 1 ))
  limit="$(app_limit "$i")"
  log "$name still unhealthy ($failures/$MAX_FAILURES failed runs, day $day of $limit): $problems"

  if (( limit > 0 && day > limit )); then
    # Overdue: escalate once more, and remind the user on a slower clock
    if [[ "$(state_get "${id}.OverdueEscalated" 0)" != "1" ]] && escalate "$name" "$problems" "$failures" "$day" true; then
      state_set "${id}.OverdueEscalated" -bool true
    fi
    last="$(state_get "${id}.LastOverdueNotice" 0)"
    # An hour of slack, so a daily run that drifts earlier still reminds daily
    if (( NOW - last >= REMINDER_HOURS * 3600 - 3600 )); then
      report "$i" "$name" fail "Day $day of $limit"
      report_overdue+=("$name")
      notify_keys+=("${id}.LastOverdueNotice")
    fi
  elif (( failures >= MAX_FAILURES )); then
    if [[ "$(state_get "${id}.Escalated" 0)" != "1" ]] && escalate "$name" "$problems" "$failures" "$day" false; then
      state_set "${id}.Escalated" -bool true
    fi
    if [[ "$(state_get "${id}.Notified" 0)" != "1" ]]; then
      report "$i" "$name" error "Day $day of $limit"
      report_broken+=("$name")
      notify_keys+=("${id}.Notified")
    fi
  fi
}

################################################################################
# Main
################################################################################

if [[ $EUID -ne 0 && -z "$DRY_RUN" ]]; then
  print -r -- "Run as root (Jamf policies do), or pass dryrun as \$4."
  exit 1
fi
[[ -z "$DRY_RUN" ]] && { : >> "$LOG_FILE"; /bin/chmod 600 "$LOG_FILE"; } 2>/dev/null

log "Checking $APP_COUNT required app(s) from the $APPS_FROM list as $PERSONA_NAME"
for (( i = 0; i < APP_COUNT; i++ )); do
  heal_app "$i"
done

# One pop-up per run, every app in it. Only mark the user as told once it
# has actually been shown (not at the login window, not with Notify off).
if notify_user; then
  for key in "${notify_keys[@]}"; do
    case "$key" in
      *.Notified) state_set "$key" -bool true ;;
      *) state_set "$key" -int "$NOW" ;;
    esac
  done
fi

# Heartbeat for the AgentSelfHealStats last-run EA, then tidy old stats
if [[ -z "$DRY_RUN" ]]; then
  state_set _LastRun -int "$NOW"
  prune_stats
fi

[[ -z "$DRY_RUN" && -x "$JAMF_BINARY" ]] && "$JAMF_BINARY" recon >/dev/null 2>&1
exit $result
