#!/bin/zsh --no-rcs

###
#
#                    Author : Isaac Davenport
#                   Created : 12-13-2026
#             Last Modified : 12-13-2026
#                   Version : 1.3.1
#               Tested with : macOS 27.2
#
#   1.0: Initial version. Required apps, repair rules, deferrals and the agent
#        persona all come from one configuration profile, the way App
#        Auto-Patch is configured. Ships with a CrowdStrike Falcon default.
#   1.1: Compliance deadline with a red overdue pop-up, one pop-up per run
#        with each app's own icon, support contacts, Slack/Teams webhook
#        formats, timeouts on every check, hardening from code review.
#   1.2: Records last run, monthly repairs and deferrals for the
#        ASHstats Extension Attributes.
#   1.3: Users can report an app (from Self Service or every pop-up, both
#        off by default): pick an app, or Browse for any app, then a fix.
#        Privacy check, cache and cookies, Magic reboot, pre-filled tickets.
#   1.3.1: Security and loophole fixes from review. See CHANGELOG.md.
#
#   Jamf parameters:
#     $4  (optional) "dryrun" to log every step without changing anything
#     $5  (optional) "selfservice" for the Self Service troubleshooter: the
#         user picks an app and a problem, and gets the matching fix. Off
#         until APP_REPORTS_SELF_SERVICE or APP_REPORTS_EVERYWHERE is on.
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
#   7) Recon once at the end so the ASHhealth smart groups update
#
# Scope it to the smart group  ASHhealth  like  Unhealthy , recurring
# check-in, once per day.
################################################################################

setopt pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
autoload -Uz is-at-least

SCRIPT_NAME="AgentSelfHeal"
ASH_VERSION="1.3.1"
DOMAIN="com.github.idavenportwa.agentselfheal"
LOG_FILE="/var/log/${SCRIPT_NAME}.log"
STATE_DIR="/Library/Management/${SCRIPT_NAME}"
STATE_PLIST="${STATE_DIR}/state.plist"
NOTICE_MARKER="${STATE_DIR}/notice"   # root-owned: users can read it, not write it
JAMF_BINARY="/usr/local/bin/jamf"
SW_DIALOG="/usr/local/bin/dialog"
DEFAULT_ICON="https://raw.githubusercontent.com/IDavenportWA/jamf-toolkit/main/Scripts/AgentSelfHeal/images/agent-self-heal.png"

DRY_RUN=""
[[ "${4:l}" == "dryrun" ]] && DRY_RUN=1
SELF_SERVICE=""
[[ "${5:l}" == "selfservice" ]] && SELF_SERVICE=1

# Let users report an app themselves. Both start off; shift one on here, or
# set AppReportsSelfService / AppReportsEverywhere in the profile (it wins).
#   APP_REPORTS_SELF_SERVICE  on: the app picker opens when A.S.H. is run
#                             from Self Service ($5 = selfservice), and only then
#   APP_REPORTS_EVERYWHERE    on: as above, and every A.S.H. pop-up also gets a
#                             "Report an app" button (runs SelfServiceTrigger)
APP_REPORTS_SELF_SERVICE="off"
APP_REPORTS_EVERYWHERE="off"
is_on() { [[ "${1:l}" == (true|on|yes|1) ]]; }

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

# >>> shared with ExtensionAttributes/ASHhealth (CI checks they match) >>>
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

# proc_running <name> [app path] - a process with exactly this name runs as
# root, or from inside the app's own bundle. A renamed copy a user starts
# from their home folder doesn't count, and long names work (pgrep -x only
# sees the first 16 characters).
proc_running() {
  local uid comm
  /bin/ps -A -o uid=,comm= 2>/dev/null | while read -r uid comm; do
    [[ "${comm:t}" == "$1" ]] || continue
    (( uid == 0 )) && return 0
    [[ -n "$2" && "$comm" == "${2%/}"/* ]] && return 0
  done
  return 1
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
  if [[ -n "$process" ]] && ! proc_running "$process" "$app_path"; then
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
# <<< shared with ExtensionAttributes/ASHhealth <<<

PERSONA_NAME="$(pref PersonaName "Agent Self-Heal")"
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
APP_REPORTS_SELF_SERVICE="$(pref AppReportsSelfService "$APP_REPORTS_SELF_SERVICE")"
APP_REPORTS_EVERYWHERE="$(pref AppReportsEverywhere "$APP_REPORTS_EVERYWHERE")"
SS_TRIGGER="$(pref SelfServiceTrigger "ash-report")"
BROWSE_ON="$(pref AppReportsBrowse true)"
BROWSE_TRIGGER="$(pref BrowseInstallTrigger)"
MAGIC_REBOOT="$(pref MagicReboot true)"
is_on "$APP_REPORTS_EVERYWHERE" && APP_REPORTS_SELF_SERVICE="on"
REMINDER_HOURS="$(pref OverdueReminderHours 24)"
WARNING_SOUND="$(pref WarningSound /System/Library/Sounds/Funk.aiff)"
OVERDUE_SOUND="$(pref OverdueSound /System/Library/Sounds/Sosumi.aiff)"
NOW="$(date +%s)"

[[ "$MAX_FAILURES" =~ ^[0-9]+$ ]] && (( MAX_FAILURES > 0 )) || MAX_FAILURES=3
[[ "$DEFERRAL_LIMIT" =~ ^[0-9]+$ ]] || DEFERRAL_LIMIT=3
[[ "$PROMPT_TIMEOUT" =~ ^[0-9]+$ ]] && (( PROMPT_TIMEOUT > 0 )) || PROMPT_TIMEOUT=300
[[ "$INSTALL_TIMEOUT" =~ ^[0-9]+$ ]] && (( INSTALL_TIMEOUT > 0 )) || INSTALL_TIMEOUT=1800
PICK_TIMEOUT="$(pref SelfServiceTimeoutSeconds 600)"
[[ "$PICK_TIMEOUT" =~ ^[0-9]+$ ]] && (( PICK_TIMEOUT > 0 )) || PICK_TIMEOUT=600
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
#   0 = fix now (or nobody to ask), 1 = user chose Later, let it time out or
#   quit it, 2 = the prompt itself failed: don't reinstall and don't use a
#   deferral. Either way the compliance clock and escalation still run.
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
    2|4|10) return 1 ;;   # Later, timed out or quit (Cmd-Q): all use a deferral
    *) log "Reinstall prompt for $name failed (swiftDialog exit $rc)"; return 2 ;;
  esac
}

# support_url [app name] - SupportURL with {app} filled in (or removed)
support_url() {
  local a=""
  [[ -n "$1" ]] && a="$(urlencode "$1")"
  print -r -- "${SUPPORT_URL//\{app\}/$a}"
}

# support_line - how to reach the support team, for the message body
support_line() {
  local parts=()
  [[ -n "$SUPPORT_URL" ]] && parts+=("[Open a ticket]($(support_url "${report_problem_apps[1]}"))")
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
      [[ -n "$SS_ALL_APPS" && -z "$fixed_any" ]] && { msg="**All your security apps are healthy.**<br><br>Nothing to fix. Thanks for checking."; button="Great"; }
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
  [[ -n "$SUPPORT_URL" && "$level" != "fixed" ]] && args+=(--infobuttontext "Open a ticket" --infobuttonaction "$(support_url "${report_problem_apps[1]}")")
  [[ -n "$snd" && -f "$snd" ]] && args+=(--sound "$snd")
  local report=""
  is_on "$APP_REPORTS_EVERYWHERE" && [[ "$SS_TRIGGER" =~ ^[A-Za-z0-9._-]+$ ]] && { report=1; args+=(--button2text "Report an app"); }

  if [[ -n "$DRY_RUN" ]]; then
    log "dryrun: would show the $level pop-up: ${${msg//<br>/ }//\*\*/} / ${(j:, :)report_names}${report:+ [Report an app button]}"
    return 0
  fi
  can_show_ui || return 1

  # Close this tool's pop-up from an earlier run, so ignored ones don't pile up
  /usr/bin/pkill -U "$CONSOLE_UID" -f -- "--commandfile ${NOTICE_MARKER}" 2>/dev/null
  /bin/mkdir -p "$STATE_DIR" && /bin/chmod 755 "$STATE_DIR"
  /bin/rm -f "$NOTICE_MARKER"; : > "$NOTICE_MARKER"; /bin/chmod 644 "$NOTICE_MARKER"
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
  # "Report an app" (button 2) runs the Self Service policy's custom trigger
  {
    DIALOG_HEIGHT=$height DIALOG_TITLE="$title" DIALOG_TITLEFONT="$titlefont" \
      DIALOG_POSITION="$position" run_dialog --message "$msg" --button1text "$button" \
      --jsonstring "{\"listitem\":[${(j:,:)report_items}]}" \
      --commandfile "$NOTICE_MARKER" "${args[@]}"
    (( $? == 2 )) && [[ -n "$report" && -x "$JAMF_BINARY" ]] && "$JAMF_BINARY" policy -event "$SS_TRIGGER"
  } </dev/null >/dev/null 2>&1 &!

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
  text="${PERSONA_NAME}: ${name} is still broken on ${host} (${serial})"
  if (( failures > 0 )); then text+=" after ${failures} repair runs"; else text+=" (the user has put off the reinstall)"; fi
  text+=", day ${day}"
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
report_problem_apps=()   # broken or overdue, for the ticket link's {app}
notify_keys=()      # state to write only once the pop-up has really shown
result=0
fixed_any=""        # something was repaired this run
SS_ALL_APPS=""      # Self Service "check my security apps": report every app

# report <index> <name> <status> <status text>
report() {
  report_items+=("$(printf '{"title":"%s","icon":"%s","status":"%s","statustext":"%s"}' \
    "$(json_escape "$2")" "$(json_escape "$(app_icon "$1")")" "$3" "$(json_escape "$4")")")
  report_names+=("$2 ($4)")
}

# Fleet stats for the ASHstats Extension Attributes. Underscore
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
    | /usr/bin/grep -oE '"_(Repairs|Deferred|SelfService)\.[0-9]{4}-[0-9]{2}\.[^"]*"' \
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
  local since day limit last held=""
  name="$(app "$i" Name "App $((i + 1))")"
  id="$(app_id "$i")"

  problems="$(app_problems "$i")"
  if [[ -z "$problems" ]]; then
    log "$name healthy"
    all_clear "$id"
    [[ -n "$SS_ALL_APPS" ]] && report "$i" "$name" success "Healthy"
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
      held=1
    elif (( rc == 2 )); then
      held=1
    fi
    if [[ -n "$held" ]]; then
      :   # no reinstall this run, but the clock and escalation below still run
    elif [[ -n "$DRY_RUN" ]]; then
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
    fixed_any=1
    all_clear "$id"
    stat_bump Repairs "$name" "$id"
    report "$i" "$name" success "Fixed"
    return
  fi
  result=1

  # A deferred reinstall or a user's own Self Service check isn't a failed
  # repair run, so neither can push the app to escalation on its own
  failures="$(state_get "${id}.FailedRuns" 0)"
  [[ "$failures" =~ ^[0-9]+$ ]] || failures=0
  if [[ -z "$held" && -z "$SS_ALL_APPS" ]]; then
    failures=$(( failures + 1 ))
    state_set "${id}.FailedRuns" -int "$failures"
  fi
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
    if (( NOW - last >= REMINDER_HOURS * 3600 - 3600 )) || [[ -n "$SS_ALL_APPS" ]]; then
      report "$i" "$name" fail "Day $day of $limit"
      report_overdue+=("$name"); report_problem_apps+=("$name")
      notify_keys+=("${id}.LastOverdueNotice")
    fi
  elif (( failures >= MAX_FAILURES )); then
    if [[ "$(state_get "${id}.Escalated" 0)" != "1" ]] && escalate "$name" "$problems" "$failures" "$day" false; then
      state_set "${id}.Escalated" -bool true
    fi
    if [[ "$(state_get "${id}.Notified" 0)" != "1" || -n "$SS_ALL_APPS" ]]; then
      report "$i" "$name" error "Day $day of $limit"
      report_broken+=("$name"); report_problem_apps+=("$name")
      notify_keys+=("${id}.Notified")
    fi
  elif [[ -n "$SS_ALL_APPS" ]]; then
    # The user asked for a check: show what's still broken right away
    report "$i" "$name" error "Day $day of $limit"
    report_broken+=("$name")
  fi
}

################################################################################
# Self Service mode ($5 = "selfservice")
#
# The user opens the agent from Self Service, picks the app that's acting up
# and what's wrong, and gets a known-good fix: camera and microphone
# permissions reset, a cache cleared, a reinstall, or a Mac-wide fix
# (network, printing, camera/sound services, the required-apps check).
# Apps and fixes come from SelfServiceApps in the profile; the built-in list
# below covers Zoom, Microsoft Teams, Slack and Google Chrome.
################################################################################

DEFAULT_SS_APPS='<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>SelfServiceApps</key>
  <array>
    <dict>
      <key>Name</key><string>Zoom</string>
      <key>Path</key><string>/Applications/zoom.us.app</string>
      <key>BundleID</key><string>us.zoom.xos</string>
      <key>ProcessName</key><string>zoom.us</string>
      <key>InstallTrigger</key><string>install-zoom</string>
      <key>CachePaths</key><array>
        <string>Library/Caches/us.zoom.xos</string>
        <string>Library/HTTPStorages/us.zoom.xos</string>
      </array>
    </dict>
    <dict>
      <key>Name</key><string>Microsoft Teams</string>
      <key>Path</key><string>/Applications/Microsoft Teams.app</string>
      <key>BundleID</key><string>com.microsoft.teams2</string>
      <key>ProcessName</key><string>MSTeams</string>
      <key>InstallTrigger</key><string>install-teams</string>
      <key>CachePaths</key><array>
        <string>Library/Group Containers/UBF8T346G9.com.microsoft.teams</string>
        <string>Library/Containers/com.microsoft.teams2</string>
      </array>
    </dict>
    <dict>
      <key>Name</key><string>Slack</string>
      <key>Path</key><string>/Applications/Slack.app</string>
      <key>BundleID</key><string>com.tinyspeck.slackmacgap</string>
      <key>ProcessName</key><string>Slack</string>
      <key>InstallTrigger</key><string>install-slack</string>
      <key>CachePaths</key><array>
        <string>Library/Application Support/Slack/Cache</string>
        <string>Library/Application Support/Slack/Code Cache</string>
        <string>Library/Application Support/Slack/GPUCache</string>
        <string>Library/Application Support/Slack/Service Worker/CacheStorage</string>
        <string>Library/Containers/com.tinyspeck.slackmacgap/Data/Library/Application Support/Slack/Cache</string>
        <string>Library/Caches/com.tinyspeck.slackmacgap</string>
      </array>
    </dict>
    <dict>
      <key>Name</key><string>Google Chrome</string>
      <key>Path</key><string>/Applications/Google Chrome.app</string>
      <key>BundleID</key><string>com.google.Chrome</string>
      <key>ProcessName</key><string>Google Chrome</string>
      <key>InstallTrigger</key><string>install-chrome</string>
      <key>CachePaths</key><array>
        <string>Library/Caches/Google/Chrome</string>
        <string>Library/Application Support/Google/Chrome/*/Code Cache</string>
        <string>Library/Application Support/Google/Chrome/*/GPUCache</string>
        <string>Library/Application Support/Google/Chrome/*/Service Worker/CacheStorage</string>
      </array>
    </dict>
  </array>
</dict>
</plist>'

SS_FROM="profile"
SS_COUNT="$(pref SelfServiceApps 0)"
if ! [[ "$SS_COUNT" =~ ^[0-9]+$ ]] || (( SS_COUNT == 0 )); then
  SS_FROM="built-in"
  SS_COUNT="$(print -r -- "$DEFAULT_SS_APPS" | /usr/bin/plutil -extract SelfServiceApps raw -o - - 2>/dev/null)"
fi

# ss <index> <keypath> [default] - a key of one SelfServiceApps entry
ss() {
  local v=""
  if [[ "$SS_FROM" == "profile" ]]; then
    v="$(/usr/bin/plutil -extract "SelfServiceApps.$1.$2" raw -o - "$CONFIG" 2>/dev/null)"
  else
    v="$(print -r -- "$DEFAULT_SS_APPS" | /usr/bin/plutil -extract "SelfServiceApps.$1.$2" raw -o - - 2>/dev/null)"
  fi
  print -r -- "${v:-${3:-}}"
}

# as_user <command...> - run in the console user's session
as_user() {
  /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -u "$CONSOLE_USER" "$@"
}

# csv_safe <text> - swiftDialog select values are comma-separated
csv_safe() { local t="${${1//,/ }//[[:cntrl:]]/}"; print -r -- "${(j: :)${=t}}"; }

# fix_label <fix id> - what the user sees for a built-in fix
fix_label() {
  case "$1" in
    CameraMic)         print -r -- "Camera or microphone isn't working" ;;
    ScreenSharing)     print -r -- "Screen sharing is blank or blocked" ;;
    ClearCache)        print -r -- "Running slow or stuck signing in" ;;
    Reinstall)         print -r -- "Still broken: reinstall it" ;;
    AudioVideo)        print -r -- "No camera or sound in any app" ;;
    Network)           print -r -- "Websites or VPN won't connect" ;;
    Printing)          print -r -- "Printing is stuck" ;;
    CheckRequiredApps) print -r -- "Check my security apps" ;;
    PrivacyCheck)      print -r -- "Camera or mic not working" ;;
    MacPrivacy)        print -r -- "Check privacy and security settings" ;;
    Relaunch)          print -r -- "Quit and reopen it" ;;
    ClearCacheCookies) print -r -- "Clear its cache and cookies" ;;
    Update)            print -r -- "Update or reinstall it" ;;
    MagicReboot)       print -r -- "Magic reboot" ;;
    Ticket)            print -r -- "Something else: open a ticket" ;;
  esac
}

# pick <dialog args...> - show a choice dialog as the user. Prints the chosen
# index; returns swiftDialog's exit code (0 next, 2 back/cancel, other = gone)
pick() {
  local out rc idx
  out="$(/bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -u "$CONSOLE_USER" "$SW_DIALOG" \
    --title "$PERSONA_NAME" --titlefont size=17 --icon "${PICK_ICON:-$PERSONA_ICON}" --iconsize 96 \
    --messagefont size=13 --width 560 --height "${PICK_HEIGHT:-360}" --moveable --ontop \
    --timer "${PICK_TIMEOUT:-600}" --hidetimerbar \
    --hidedefaultkeyboardaction "$@" 2>/dev/null)"
  rc=$?   # 4 = nobody answered within PICK_TIMEOUT: treated as closed
  idx="$(print -r -- "$out" | /usr/bin/sed -nE 's/^"SelectedIndex" *: *"?([0-9]+)"?.*/\1/p' | /usr/bin/head -1)"
  print -r -- "$idx"
  return $rc
}

# Progress card: one dialog that shows "working", then turns into the result
SS_CMD=""
progress_open() {
  SS_CMD="$(/usr/bin/mktemp /var/tmp/${SCRIPT_NAME}.ss.XXXXXX)" || return 1
  /bin/chmod 644 "$SS_CMD"
  /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -u "$CONSOLE_USER" "$SW_DIALOG" \
    --title "$PERSONA_NAME" --titlefont size=17 --icon "${PICK_ICON:-$PERSONA_ICON}" --iconsize 96 \
    --messagefont size=13 --width 560 --height 260 --moveable --ontop \
    --message "**$1**" --progress --progresstext "$2" \
    --button1text "Please wait" --button1disabled --commandfile "$SS_CMD" \
    </dev/null >/dev/null 2>&1 &
  SS_PID=$!
  sleep 1
}
progress_say() { [[ -n "$SS_CMD" ]] && print -r -- "$1" >> "$SS_CMD"; }
# progress_done <ok|fail> <message markdown>
progress_done() {
  local icon="SF=checkmark.circle.fill,colour=#16A34A" t=0
  [[ "$1" == "fail" ]] && icon="SF=exclamationmark.triangle.fill,colour=#F59E0B"
  progress_say "progress: complete"
  progress_say "progresstext: "
  progress_say "icon: $icon"
  progress_say "message: ${2//$'\n'/ }"
  progress_say "button1text: Done"
  progress_say "button1: enable"
  # Leave it up until clicked, at most two minutes
  while kill -0 "$SS_PID" 2>/dev/null && (( t < 120 )); do sleep 1; (( t++ )); done
  kill -0 "$SS_PID" 2>/dev/null && progress_say "quit:"
  sleep 1
  /bin/rm -f "$SS_CMD"; SS_CMD=""
}

# user_pids <app path> <process name> - the console user's processes of
# this app: run from inside its bundle, else named exactly (no regex).
# Never root's, never another user's.
user_pids() {
  local pid comm
  /bin/ps -U "$CONSOLE_UID" -o pid=,comm= 2>/dev/null | while read -r pid comm; do
    if [[ -n "$1" && "$comm" == "${1%/}"/Contents/* ]] || [[ -n "$2" && "${comm:t}" == "$2" ]]; then
      print -r -- "$pid"
    fi
  done
}

# quit_app <bundle id> <process name> [app path] - ask nicely, then insist.
# Killing runs as the user, so it can't touch anything the user couldn't.
quit_app() {
  local pids
  pids=($(user_pids "$3" "$2"))
  (( ${#pids} )) || return 0   # not running
  [[ -n "$1" ]] && as_user /usr/bin/osascript -e "tell application id \"$1\" to quit" >/dev/null 2>&1
  sleep 3
  pids=($(user_pids "$3" "$2"))
  if (( ${#pids} )); then
    as_user /bin/kill -TERM "${pids[@]}" 2>/dev/null; sleep 2
  fi
}

# Camera daemons differ by Mac and macOS version; launchd restarts each one
restart_av() {
  /usr/bin/killall VDCAssistant AppleCameraAssistant appleh13camerad cameracaptured 2>/dev/null
  /usr/bin/killall coreaudiod 2>/dev/null
}

# clear_paths <index> - delete the app's CachePaths in the user's home.
# Each entry must be under Library/ and resolve inside ~/Library.
clear_paths() {
  local n i rels=()
  n="$(ss "$1" CachePaths 0)"; [[ "$n" =~ ^[0-9]+$ ]] || n=0
  for (( i = 0; i < n; i++ )); do rels+=("$(ss "$1" "CachePaths.$i")"); done
  clear_rels "${rels[@]}"
}

# clear_rels <path relative to the user's home>... - delete each match.
# Each entry must be under Library/ and resolve inside ~/Library.
clear_rels() {
  local rel m home removed=0
  home="$(user_home)"
  [[ -n "$home" && -d "$home/Library" ]] || return 1
  for rel in "$@"; do
    [[ "$rel" == Library/?* && "$rel" != *..* ]] || { log "Skipped unsafe cache path: $rel" >&2; continue; }
    for m in "$home"/${~rel}(N); do
      [[ "${m:A}" == "$home"/Library/?* ]] || continue
      # As the user: a symlink swapped in can't make root delete anything
      as_user /bin/rm -rf -- "$m" && (( removed++ ))
    done
  done
  print -r -- "$removed"
}

user_home() {
  /usr/bin/dscl -plist . -read "/Users/$CONSOLE_USER" NFSHomeDirectory 2>/dev/null \
    | /usr/bin/plutil -extract dsAttrTypeStandard:NFSHomeDirectory.0 raw -o - - 2>/dev/null
}

# urlencode <text> - for the {app} placeholder in SupportURL
urlencode() {
  local s="$1" o="" c k
  for (( k = 1; k <= ${#s}; k++ )); do
    c="${s[k]}"
    if [[ "$c" == [A-Za-z0-9._~-] ]]; then o+="$c"; else o+="$(printf '%%%02X' "'$c")"; fi
  done
  print -r -- "$o"
}

# choose_app - a Finder open panel on /Applications, as the user.
# Prints the chosen .app path; returns 1 if cancelled.
choose_app() {
  as_user /usr/bin/osascript \
    -e 'with timeout of 600 seconds' \
    -e 'tell me to activate' \
    -e 'POSIX path of (choose file with prompt "Pick the app that is giving you trouble" of type {"com.apple.application-bundle"} default location (path to applications folder))' \
    -e 'end timeout' 2>/dev/null
}

# browse_app - let the user pick any app; fills the BROWSE_* globals
BROWSE_NAME="" BROWSE_BID="" BROWSE_PROC="" BROWSE_PATH="" BROWSE_TRUSTED=""
browse_app() {
  local p bid info
  p="$(choose_app)" || return 1
  p="${p%/}"
  [[ "$p" == /*.app && -d "$p" ]] || return 1
  info="$p/Contents/Info"
  bid="$(/usr/bin/defaults read "$info" CFBundleIdentifier 2>/dev/null)"
  # A real bundle ID only: it becomes part of the cache paths cleared below
  [[ "$bid" =~ '^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)+$' ]] || { log "Self Service: ${p} has no usable bundle ID"; return 1; }
  BROWSE_PATH="$p" BROWSE_BID="$bid" BROWSE_TRUSTED=""
  # Install triggers are only fired for an app a standard user can't fake:
  # in /Applications (admin-only) with a valid code signature
  if [[ "$p" == /Applications/* ]] && /usr/bin/codesign --verify --deep --strict "$p" 2>/dev/null; then
    BROWSE_TRUSTED=1
  fi
  BROWSE_PROC="$(/usr/bin/defaults read "$info" CFBundleExecutable 2>/dev/null)"
  BROWSE_NAME="$(/usr/bin/defaults read "$info" CFBundleDisplayName 2>/dev/null)"
  [[ -n "$BROWSE_NAME" ]] || BROWSE_NAME="${${p:t}%.app}"
  BROWSE_NAME="$(csv_safe "$BROWSE_NAME")"
}

# privacy_check [bundle id] [app name] - FileVault, camera policy and the
# app's camera, microphone and screen recording access. Resets camera and
# microphone access, and screen recording only if it was turned off, so
# macOS asks again. Sets PRIVACY_LINES (markdown).
privacy_check() {
  local bid="$1" name="$2" home db sdb q rows row svc val lines=() denied=()
  if /usr/bin/fdesetup isactive >/dev/null 2>&1; then lines+=("FileVault is on"); else lines+=("**FileVault is off.** Your Mac's disk isn't encrypted"); fi
  if [[ "$(/usr/bin/defaults read "/Library/Managed Preferences/com.apple.applicationaccess" allowCamera 2>/dev/null)" == 0 ]]; then
    lines+=("**The camera is turned off by a company profile.** No app can use it")
  else
    lines+=("The camera isn't blocked by any company profile")
  fi
  if [[ -n "$bid" ]]; then
    home="$(user_home)"
    db="$home/Library/Application Support/com.apple.TCC/TCC.db"
    sdb="/Library/Application Support/com.apple.TCC/TCC.db"
    q="SELECT service, auth_value FROM access WHERE client='${bid}' AND service IN ('kTCCServiceCamera','kTCCServiceMicrophone','kTCCServiceScreenCapture');"
    rows="$( { /usr/bin/sqlite3 -readonly "$db" "$q"; /usr/bin/sqlite3 -readonly "$sdb" "$q"; } 2>/dev/null)"
    if [[ -z "$rows" ]] && ! /usr/bin/sqlite3 -readonly "$db" "SELECT 1;" >/dev/null 2>&1; then
      lines+=("I couldn't read the privacy settings (Jamf needs Full Disk Access), so I reset camera and microphone anyway")
    else
      for row in ${(f)rows}; do
        svc="${row%%|*}"; val="${row##*|}"
        (( val == 0 )) && denied+=("${svc#kTCCService}")
      done
      if (( ${#denied} )); then
        lines+=("**${name} was blocked from: ${(j:, :)denied}.** I've reset that")
      else
        lines+=("${name} isn't blocked from the camera, microphone or screen recording")
      fi
    fi
    as_user /usr/bin/tccutil reset Camera "$bid" >/dev/null 2>&1
    as_user /usr/bin/tccutil reset Microphone "$bid" >/dev/null 2>&1
    if (( ${denied[(I)ScreenCapture]} )); then
      as_user /usr/bin/tccutil reset ScreenCapture "$bid" >/dev/null 2>&1
      /usr/bin/tccutil reset ScreenCapture "$bid" >/dev/null 2>&1
    fi
  fi
  PRIVACY_LINES="- ${(pj:<br>- :)lines}"
}

# magic_reboot - tidy up, then a normal restart (apps are asked to quit,
# so the user can still save). Needs the progress card open.
REBOOT_CMD='tell application "loginwindow" to «event aevtrrst»'
magic_reboot() {
  progress_say "progresstext: Refreshing network caches"
  /usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder 2>/dev/null; sleep 2
  progress_say "progresstext: Restarting camera and sound services"
  restart_av; sleep 2
  progress_say "progresstext: Clearing stuck print jobs"
  /usr/bin/cancel -u "$CONSOLE_USER" 2>/dev/null; sleep 2
  progress_say "progresstext: Restarting your Mac to clear memory and start fresh"
  sleep 3
  as_user /usr/bin/osascript -e "$REBOOT_CMD" >/dev/null 2>&1
}

# app_trigger <bundle id> - the Jamf trigger that installs an app picked
# with Browse: a SelfServiceApps entry with that bundle ID, else
# BrowseInstallTrigger with {bundleid} filled in, else nothing
app_trigger() {
  local i
  for (( i = 0; i < SS_COUNT; i++ )); do
    [[ "$(ss "$i" BundleID)" == "$1" ]] && { ss "$i" InstallTrigger; return; }
  done
  [[ -n "$BROWSE_TRIGGER" ]] && print -r -- "${BROWSE_TRIGGER//\{bundleid\}/$1}"
}

# install_ok <trigger> <app path> - run the install policy; 0 only if jamf
# succeeded, a policy actually ran, and the app is there afterwards
install_ok() {
  local out rc
  out="$(run_cmd "$INSTALL_TIMEOUT" "${(q)JAMF_BINARY} policy -event ${(q)1}" 2>&1)"; rc=$?
  if (( rc != 0 )) || [[ "$out" == *"No policies were found"* ]]; then
    log "Self Service: install policy $1 didn't run (exit $rc)"
    return 1
  fi
  [[ -d "$2" ]]
}

# run_fix <app index, -1 for This Mac, -2 for an app picked with Browse> <fix>
#   returns 0 if it worked; sets FIX_MSG for the result card
run_fix() {
  local i="$1" fix="$2" name bid proc app_path trigger cmd asuser n
  FIX_MSG=""
  if (( i >= 0 )); then
    name="$(ss "$i" Name)"; bid="$(ss "$i" BundleID)"; proc="$(ss "$i" ProcessName)"
    app_path="$(ss "$i" Path)"; trigger="$(ss "$i" InstallTrigger)"
  elif (( i == -2 )); then
    name="$BROWSE_NAME"; bid="$BROWSE_BID"; proc="$BROWSE_PROC"; app_path="$BROWSE_PATH"
    [[ -n "$BROWSE_TRUSTED" ]] && trigger="$(app_trigger "$bid")"
  fi
  if [[ -n "$DRY_RUN" ]]; then
    log "dryrun: would run $fix for ${name:-This Mac}"
    FIX_MSG="**Dry run:** I would have run \"$(fix_label "$fix")\" for ${name:-this Mac}. Nothing was changed."
    return 0
  fi
  case "$fix" in
    CameraMic)
      quit_app "$bid" "$proc" "$app_path"
      as_user /usr/bin/tccutil reset Camera "$bid" >/dev/null 2>&1
      as_user /usr/bin/tccutil reset Microphone "$bid" >/dev/null 2>&1
      restart_av
      as_user /usr/bin/open -b "$bid" >/dev/null 2>&1
      FIX_MSG="**${name}'s camera and microphone access was reset.**<br><br>When macOS asks if ${name} can use the camera and microphone, choose **Allow**."
      ;;
    ScreenSharing)
      quit_app "$bid" "$proc" "$app_path"
      as_user /usr/bin/tccutil reset ScreenCapture "$bid" >/dev/null 2>&1
      as_user /usr/bin/open -b "$bid" >/dev/null 2>&1
      FIX_MSG="**${name}'s screen sharing access was reset.**<br><br>Share your screen again. When macOS asks, turn ${name} on in System Settings > Privacy & Security > Screen & System Audio Recording."
      ;;
    ClearCache)
      quit_app "$bid" "$proc" "$app_path"
      n="$(clear_paths "$i")" || return 1
      as_user /usr/bin/open -b "$bid" >/dev/null 2>&1
      if (( n == 0 )); then
        FIX_MSG="**${name} was restarted.**<br><br>There was no cache to clear."
      else
        FIX_MSG="**${name} was cleaned out and restarted.**<br><br>${n} cache folders cleared. Your documents weren't touched, but you may need to sign in again."
      fi
      ;;
    Reinstall)
      [[ -n "$trigger" ]] || return 1
      install_ok "$trigger" "$app_path" || return 1
      FIX_MSG="**${name} was reinstalled.**<br><br>Open it again and sign in if asked."
      ;;
    PrivacyCheck|MacPrivacy)
      [[ "$fix" == PrivacyCheck ]] && quit_app "$bid" "$proc" "$app_path"
      privacy_check "$bid" "$name"
      [[ "$fix" == PrivacyCheck ]] && as_user /usr/bin/open "$app_path" >/dev/null 2>&1
      FIX_MSG="**Here's what I checked${name:+ for ${name}}:**<br><br>${PRIVACY_LINES}"
      [[ "$fix" == PrivacyCheck ]] && FIX_MSG+="<br><br>When macOS asks if ${name} can use the camera or microphone, choose **Allow**."
      ;;
    Relaunch)
      quit_app "$bid" "$proc" "$app_path"
      as_user /usr/bin/open "$app_path" >/dev/null 2>&1 || return 1
      FIX_MSG="**${name} was quit and reopened.**<br><br>Try again."
      ;;
    ClearCacheCookies)
      quit_app "$bid" "$proc" "$app_path"
      n="$(clear_rels "Library/Caches/$bid" "Library/HTTPStorages/$bid" "Library/WebKit/$bid" \
        "Library/Cookies/$bid.binarycookies" "Library/Containers/$bid/Data/Library/Caches" \
        "Library/Containers/$bid/Data/Library/Cookies")" || return 1
      as_user /usr/bin/open "$app_path" >/dev/null 2>&1
      if (( n == 0 )); then
        FIX_MSG="**${name} was restarted.**<br><br>There was no cache or cookies to clear."
      else
        FIX_MSG="**${name}'s cache and cookies were cleared.**<br><br>${n} items removed. Your documents weren't touched, but you may need to sign in again."
      fi
      ;;
    Update)
      if [[ -e "$app_path/Contents/_MASReceipt/receipt" ]]; then
        as_user /usr/bin/open "macappstore://showUpdatesPage" >/dev/null 2>&1
        FIX_MSG="**${name} comes from the App Store.**<br><br>I've opened App Store updates. Click **Update** next to ${name} if it's there."
      elif [[ -n "$trigger" ]]; then
        quit_app "$bid" "$proc" "$app_path"
        install_ok "$trigger" "$app_path" || return 1
        FIX_MSG="**${name} was updated.**<br><br>Open it again and sign in if asked."
      else
        log "Self Service: no install policy for ${bid}"
        return 1
      fi
      ;;
    AudioVideo)
      restart_av
      FIX_MSG="**The Mac's camera and sound services were restarted.**<br><br>Quit and reopen the app you were using, then try again."
      ;;
    Network)
      /usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder 2>/dev/null
      # Renew only interfaces that already use DHCP (a static setup is left alone)
      for n in $(/usr/sbin/networksetup -listallhardwareports | /usr/bin/awk '/^Device:/{print $2}'); do
        /usr/sbin/ipconfig getpacket "$n" >/dev/null 2>&1 && /usr/sbin/ipconfig set "$n" DHCP 2>/dev/null
      done
      FIX_MSG="**Network settings were refreshed.**<br><br>Try the website or VPN again. If it still won't connect, turn Wi-Fi off and on."
      ;;
    Printing)
      /usr/bin/cancel -u "$CONSOLE_USER" 2>/dev/null
      /usr/bin/lpstat -p 2>/dev/null | /usr/bin/awk '/disabled/{print $2}' | while read -r n; do /usr/sbin/cupsenable "$n"; done
      /bin/launchctl kickstart -k system/org.cups.cupsd 2>/dev/null
      FIX_MSG="**Stuck print jobs were cleared and printing was restarted.**<br><br>Print your document again."
      ;;
    custom:*)
      n="${fix#custom:}"
      cmd="$(ss "$i" "CustomFixes.$n.Command")"; asuser="$(ss "$i" "CustomFixes.$n.RunAsUser" false)"
      [[ "$(ss "$i" "CustomFixes.$n.QuitFirst" false)" == "true" ]] && quit_app "$bid" "$proc" "$app_path"
      if [[ "$asuser" == "true" ]]; then
        run_cmd "$INSTALL_TIMEOUT" "/bin/launchctl asuser ${(q)CONSOLE_UID} /usr/bin/sudo -u ${(q)CONSOLE_USER} /bin/zsh -f -c ${(q)cmd}" >/dev/null 2>&1 || return 1
      else
        run_cmd "$INSTALL_TIMEOUT" "$cmd" >/dev/null 2>&1 || return 1
      fi
      FIX_MSG="**$(ss "$i" "CustomFixes.$n.DoneMessage" "Done. Try ${name} again.")**"
      ;;
    *) return 1 ;;
  esac
  return 0
}

self_service() {
  local names=() idx=() i n app labels actions sel rc label title info=() url
  # Browse opens a Finder panel for any app not on the list
  if is_on "$BROWSE_ON"; then
    info=(--infobuttontext "Browse...")
  elif [[ "$SUPPORT_URL" == https://* ]]; then
    info=(--infobuttontext "Open a ticket" --infobuttonaction "${SUPPORT_URL//\{app\}/}")
  fi
  NOTIFY=true   # the user asked: show results even if automatic pop-ups are off
  if ! { [[ -n "$CONSOLE_UID" ]] && [[ -x "$SW_DIALOG" ]]; } || [[ "$CONSOLE_USER" == (|root|loginwindow|_mbsetupuser) ]]; then
    log "Self Service: nobody logged in or swiftDialog missing"; return 1
  fi
  # Only apps that are installed, then the Mac itself
  for (( i = 0; i < SS_COUNT; i++ )); do
    [[ -d "$(ss "$i" Path)" ]] || continue
    names+=("$(csv_safe "$(ss "$i" Name "App $((i + 1))")")"); idx+=("$i")
  done
  names+=("This Mac"); idx+=(-1)

  while true; do
    PICK_ICON="" PICK_HEIGHT=$(( 230 + 28 * ${#names} ))
    sel="$(pick --message "**Which app is giving you trouble?**<br><br>Pick one and I'll show you what I can fix.$(is_on "$BROWSE_ON" && print -r -- " Not listed? Click **Browse** to find it.")" \
      --selecttitle "App",radio --selectvalues "${(j:,:)names}" --selectdefault "${names[1]}" \
      --button1text "Next" --button2text "Cancel" "${info[@]}")"; rc=$?
    if (( rc == 3 )) && is_on "$BROWSE_ON"; then
      browse_app || continue
      app=-2
    else
      (( rc == 0 )) && [[ "$sel" =~ ^[0-9]+$ ]] && (( sel < ${#names} )) || { log "Self Service: closed"; return 0; }
      app="${idx[$((sel + 1))]}"
    fi

    # Fixes on offer for this app
    labels=(); actions=()
    if (( app >= 0 )); then
      title="$(ss "$app" Name)"
      for label in CameraMic ScreenSharing ClearCache Reinstall; do
        [[ "$label" == ClearCache && "$(ss "$app" CachePaths 0)" == 0 ]] && continue
        [[ "$label" == Reinstall && -z "$(ss "$app" InstallTrigger)" ]] && continue
        [[ "$label" == (CameraMic|ScreenSharing|ClearCache) && -z "$(ss "$app" BundleID)" ]] && continue
        labels+=("$(fix_label "$label")"); actions+=("$label")
      done
      n="$(ss "$app" CustomFixes 0)"; [[ "$n" =~ ^[0-9]+$ ]] || n=0
      for (( i = 0; i < n; i++ )); do
        labels+=("$(csv_safe "$(ss "$app" "CustomFixes.$i.Label" "Custom fix $((i + 1))")")"); actions+=("custom:$i")
      done
      PICK_ICON="$(ss "$app" Path)"
    elif (( app == -2 )); then
      # Not on the admin's list: only fixes that are safe for any app
      title="$BROWSE_NAME"
      for label in PrivacyCheck Relaunch ClearCacheCookies Update; do
        labels+=("$(fix_label "$label")"); actions+=("$label")
      done
      PICK_ICON="$BROWSE_PATH"
    else
      title="this Mac"
      for label in AudioVideo Network Printing MacPrivacy CheckRequiredApps; do
        labels+=("$(fix_label "$label")"); actions+=("$label")
      done
      PICK_ICON="SF=desktopcomputer,colour=#61D1CB"
    fi
    is_on "$MAGIC_REBOOT" && { labels+=("$(fix_label MagicReboot)"); actions+=("MagicReboot"); }
    [[ "$SUPPORT_URL" == https://* ]] && { labels+=("$(fix_label Ticket)"); actions+=("Ticket"); }

    PICK_HEIGHT=$(( 250 + 28 * ${#labels} ))
    sel="$(pick --message "**What's going on with ${title}?**<br><br>Fixes that restart ${title} quit it first, so save anything open in it." \
      --selecttitle "Problem",radio --selectvalues "${(j:,:)labels}" --selectdefault "${labels[1]}" \
      --button1text "Fix it" --button2text "Back")"; rc=$?
    (( rc == 2 )) && continue
    (( rc == 0 )) && [[ "$sel" =~ ^[0-9]+$ ]] && (( sel < ${#labels} )) || { log "Self Service: closed"; return 0; }
    break
  done

  local fix="${actions[$((sel + 1))]}" label="${labels[$((sel + 1))]}"
  log "Self Service: ${CONSOLE_USER} chose ${title}: ${label}"

  if [[ "$fix" == "Ticket" ]]; then
    url="${SUPPORT_URL//\{app\}/$(urlencode "$title")}"
    [[ -z "$DRY_RUN" ]] && as_user /usr/bin/open "$url" >/dev/null 2>&1
    log "Self Service: opened $url"
    return 0
  fi
  if [[ "$fix" == "MagicReboot" ]]; then
    PICK_ICON="SF=sparkles,colour=#61D1CB" PICK_HEIGHT=260
    pick --message "**Magic reboot**<br><br>I'll refresh a few things and restart your Mac. Save your work first: apps will ask before closing." \
      --button1text "Restart now" --button2text "Not now" >/dev/null || { log "Self Service: magic reboot cancelled"; return 0; }
    if [[ -n "$DRY_RUN" ]]; then log "dryrun: would refresh caches and restart"; return 0; fi
    stat_bump SelfService "Magic reboot" MagicReboot
    progress_open "Magic reboot" "Getting ready"
    magic_reboot
    sleep 60   # still here: an app asked to save, or the user cancelled
    progress_done fail "**Your Mac didn't restart.**<br><br>An app may be waiting for you to save. Save your work, then restart from the Apple menu."
    return 0
  fi
  if [[ "$fix" == "CheckRequiredApps" ]]; then
    SS_ALL_APPS=1
    for (( i = 0; i < APP_COUNT; i++ )); do heal_app "$i"; done
    notify_user
    [[ -z "$DRY_RUN" && -x "$JAMF_BINARY" ]] && "$JAMF_BINARY" recon >/dev/null 2>&1
    return $result
  fi

  progress_open "Working on ${title}..." "${label}"
  if run_fix "$app" "$fix"; then
    log "Self Service: ${title}: ${fix} done"
    stat_bump SelfService "${title}" "App${app}"
    progress_done ok "$FIX_MSG"
    return 0
  fi
  log "Self Service: ${title}: ${fix} failed"
  progress_done fail "**That didn't work.**<br><br>${TEAM_NAME} can take it from here.$(support_line)"
  return 1
}

################################################################################
# Main
################################################################################

if [[ $EUID -ne 0 && -z "$DRY_RUN" ]]; then
  print -r -- "Run as root (Jamf policies do), or pass dryrun as \$4."
  exit 1
fi
[[ -z "$DRY_RUN" ]] && { : >> "$LOG_FILE"; /bin/chmod 600 "$LOG_FILE"; } 2>/dev/null

if [[ -n "$SELF_SERVICE" ]]; then
  if ! is_on "$APP_REPORTS_SELF_SERVICE"; then
    log "Self Service troubleshooter is off: set APP_REPORTS_SELF_SERVICE (or AppReportsSelfService in the profile) to on"
    exit 0
  fi
  log "A.S.H. $ASH_VERSION: Self Service troubleshooter opened as $PERSONA_NAME"
  self_service
  exit $?
fi

log "A.S.H. $ASH_VERSION: checking $APP_COUNT required app(s) from the $APPS_FROM list as $PERSONA_NAME"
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

# Heartbeat for the ASHstats last-run EA, then tidy old stats
if [[ -z "$DRY_RUN" ]]; then
  state_set _LastRun -int "$NOW"
  prune_stats
fi

[[ -z "$DRY_RUN" && -x "$JAMF_BINARY" ]] && "$JAMF_BINARY" recon >/dev/null 2>&1
exit $result
