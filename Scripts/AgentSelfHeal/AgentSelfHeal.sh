#!/bin/zsh --no-rcs

###
#
#                    Author : Isaac Davenport
#                   Created : 12-13-2026
#             Last Modified : 12-13-2026
#                   Version : 1.7.0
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
#   1.4.0: Self Service runs W.R.E.N.C.H. for the user: a scan of the
#          required apps and the Mac basics with one Fix button, and a fix
#          ladder per reported problem that checks with the user after each
#          step. Every issue goes to a JSON issue log (what was wrong, what
#          was tried, what fixed it); the step that fixed an app most often
#          is tried first. "Something else: type it" maps everyday words
#          (about 1,100, misspellings included) to a fix.
#   1.5.0: Offline mode. With no internet or no Jamf Pro, A.S.H. still fixes
#          what it can on the Mac, but skips checks marked NeedsNetwork and
#          reinstalls, doesn't count a failed run or start the compliance
#          clock, and queues escalations for the next run that's online.
#   1.6.0: The send queue is locked, so two runs at once can't lose a
#          message. A Self Service scan that gets back online halfway checks
#          the apps whose internet checks were skipped. ash-report turns the
#          issue log into fix rates; scenario tests run in CI.
#   1.7.0: ash-update-jamf puts the newest release into Jamf Pro, checksum-
#          checked and dry run by default. How the script runs is unchanged.
#
#   Jamf parameters:
#     $4  (optional) "dryrun" to log every step without changing anything
#     $5  (optional) "selfservice" for the Self Service troubleshooter: a
#         scan of the Mac, then the user picks an app and what's wrong, and
#         gets a fix ladder. Off until APP_REPORTS_SELF_SERVICE or
#         APP_REPORTS_EVERYWHERE is on.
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
ASH_VERSION="1.7.0"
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
    # Offline (AgentSelfHeal only): a check that needs the network can't pass
    [[ -n "$NO_INTERNET" && "$(app "$i" "Checks.$c.NeedsNetwork")" == (true|1) ]] && continue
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
SS_SCAN="$(pref SelfServiceScan true)"
INTERNET_URL="$(pref InternetCheckURL "https://captive.apple.com/hotspot-detect.html")"
MIN_FREE_GB="$(pref MinFreeGB 15)"
RESTART_DAYS="$(pref RestartAfterDays 7)"
ISSUE_LOG="$(pref IssueLog true)"
ISSUE_WEBHOOK="$(pref IssueWebhookURL)"
ISSUE_FILE="${STATE_DIR}/issues.jsonl"
ISSUE_MAX_LINES=2000
KEYWORD_FILE="$(pref KeywordCatalogPath)"
OFFLINE_MODE="$(pref OfflineMode true)"
QUEUE_FILE="${STATE_DIR}/queue.tsv"
QUEUE_MAX=50
QUEUE_WAIT=15      # seconds to wait for another run to finish with the queue
ICON_CACHE="${STATE_DIR}/persona-icon"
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
[[ "$MIN_FREE_GB" =~ ^[0-9]+$ ]] || MIN_FREE_GB=15
[[ "$RESTART_DAYS" =~ ^[0-9]+$ ]] || RESTART_DAYS=7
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
  [[ -n "$NO_INTERNET" && "$icon" == http* ]] && icon=""
  print -r -- "${icon:-SF=questionmark.app.dashed}"
}

################################################################################
# Offline mode
#
# No internet, or no Jamf Pro: fix what can be fixed on the Mac, and don't
# blame the Mac for the rest. Checks marked NeedsNetwork are skipped,
# reinstalls and recon wait, a failed run isn't counted and the compliance
# clock doesn't start. Escalations and issue-log posts wait in a queue that
# the next online run sends. Turn it off with OfflineMode.
################################################################################

NO_INTERNET="" NO_JAMF="" OFFLINE=""

# internet_ok - InternetCheckURL answers (no URL set: assume yes)
internet_ok() {
  [[ -n "$INTERNET_URL" ]] || return 0
  /usr/bin/curl -fsS --proto '=https' --max-time 8 -o /dev/null --url "$INTERNET_URL" 2>/dev/null
}

# net_check - sets NO_INTERNET and NO_JAMF, each tested on its own, and
# OFFLINE to the reason (or ""). The jamf binary needs root, so a dry run
# without root assumes Jamf is reachable.
net_check() {
  NO_INTERNET="" NO_JAMF="" OFFLINE=""
  is_off "$OFFLINE_MODE" && return 0
  internet_ok || NO_INTERNET=1
  if [[ -x "$JAMF_BINARY" && $EUID -eq 0 ]] \
     && ! run_cmd 20 "${(q)JAMF_BINARY} checkJSSConnection -retry 0" >/dev/null 2>&1; then
    NO_JAMF=1
  fi
  if [[ -n "$NO_INTERNET" && -n "$NO_JAMF" ]]; then OFFLINE="no internet"
  elif [[ -n "$NO_INTERNET" ]]; then OFFLINE="no internet (Jamf Pro reachable)"
  elif [[ -n "$NO_JAMF" ]]; then OFFLINE="Jamf Pro can't be reached"; fi
  [[ -n "$OFFLINE" ]] && log "Offline mode: ${OFFLINE}"
  return 0
}

# app_needs_net <index> - the app has a check that is skipped offline
app_needs_net() {
  local n c
  n="$(app "$1" Checks 0)"; [[ "$n" =~ ^[0-9]+$ ]] || return 1
  for (( c = 0; c < n; c++ )); do
    [[ "$(app "$1" "Checks.$c.NeedsNetwork")" == (true|1) ]] && return 0
  done
  return 1
}

post_json() {
  /usr/bin/curl -fsS --proto '=https' --max-time 20 -H "Content-Type: application/json" \
    -d "$2" --url "$1" </dev/null >/dev/null 2>&1
}

# queue_lock [seconds] / queue_unlock - one run at a time edits the queue
# (the daily run and a Self Service run can overlap). Waits up to QUEUE_WAIT.
# The lock is closed on exec, so curl and other children never hold it, and
# it dies with the run. The lock file is root-only, so a user can't hold it.
QUEUE_FD=""
queue_lock() {
  /bin/mkdir -p "$STATE_DIR"
  [[ -f "${QUEUE_FILE}.lock" ]] || ( umask 077; : >> "${QUEUE_FILE}.lock" ) 2>/dev/null
  /bin/chmod 600 "${QUEUE_FILE}.lock" 2>/dev/null
  zmodload -F zsh/system b:zsystem 2>/dev/null || return 1
  zsystem flock -t "${1:-$QUEUE_WAIT}" -f QUEUE_FD "${QUEUE_FILE}.lock" 2>/dev/null
}
queue_unlock() { [[ -n "$QUEUE_FD" ]] && exec {QUEUE_FD}>&-; QUEUE_FD=""; return 0; }

# queue_add <escalation|issue> <json> - send it on the next online run.
# The queue holds serial numbers, so its files are created root-only.
queue_add() {
  [[ -n "$DRY_RUN" ]] && { log "dryrun: would queue the $1 for when this Mac is online"; return 0; }
  local locked="" um="$(umask)"
  queue_lock && locked=1
  umask 077
  # One short append, safe even without the lock: queue_send renames the
  # file before it reads, so a line added meanwhile starts a new file
  print -r -- "${1}"$'\t'"${2}" >> "$QUEUE_FILE"
  # Escalations are kept (their state says they were sent); only the newest
  # QUEUE_MAX issue-log lines are. Trimmed only under the lock.
  if [[ -n "$locked" ]] && (( $(/usr/bin/grep -c '^issue' "$QUEUE_FILE") > QUEUE_MAX )); then
    /usr/bin/awk -F'\t' -v max="$QUEUE_MAX" 'NR == FNR { if ($1 == "issue") n++; next }
      $1 != "issue" || ++seen > n - max' "$QUEUE_FILE" "$QUEUE_FILE" > "${QUEUE_FILE}.new" \
      && /bin/mv "${QUEUE_FILE}.new" "$QUEUE_FILE"
  fi
  umask "$um"
  queue_unlock
}

# queue_send - online again: post what waited, keep what still fails, drop
# what has no webhook any more. After one failure, or a minute of posting,
# the rest waits for the next run, so a slow webhook can't hold up the run.
# If another run is already sending, this one leaves it to that run without
# waiting. Delivery is at least once: a run stopped halfway can resend.
queue_send() {
  local sending="${QUEUE_FILE}.sending"
  [[ -z "$NO_INTERNET" && -z "$DRY_RUN" ]] || return 0
  [[ -s "$QUEUE_FILE" || -s "$sending" || -s "${sending}.new" ]] || return 0
  queue_lock 0 || { log "Queue in use by another run, it will send it"; return 0; }
  local kind json url keep=() sent=0 down="" t0=$SECONDS um="$(umask)"
  umask 077
  # Renamed first, so a line added meanwhile starts a new queue file. A
  # .sending file left by a run that stopped halfway is sent too.
  if [[ -s "${sending}.new" ]]; then   # left by a run that stopped halfway
    /bin/cat "${sending}.new" >> "$sending" && /bin/rm -f "${sending}.new"
  fi
  if [[ -s "$QUEUE_FILE" ]] && /bin/mv "$QUEUE_FILE" "${sending}.new"; then
    /bin/cat "${sending}.new" >> "$sending" && /bin/rm -f "${sending}.new"
  fi
  while IFS=$'\t' read -r kind json; do
    case "$kind" in
      escalation) url="$WEBHOOK_URL" ;;
      issue)      url="$ISSUE_WEBHOOK" ;;
      *)          continue ;;
    esac
    [[ "$url" == https://* ]] || continue
    (( SECONDS - t0 > 60 )) && down=1
    if [[ -z "$down" ]] && post_json "$url" "$json"; then (( sent++ ))
    else down=1; keep+=("${kind}"$'\t'"${json}"); fi
  done < "$sending"
  # What didn't go out goes back in the queue; only then is .sending removed
  if (( ! ${#keep} )) || print -rl -- "${keep[@]}" >> "$QUEUE_FILE"; then
    /bin/rm -f "$sending"
  fi
  umask "$um"
  queue_unlock
  (( sent )) && log "Sent ${sent} message(s) queued while this Mac was offline"
  return 0
}

# persona_icon - keep a PersonaIcon URL on the Mac, so the icon shows
# offline too. Downloaded again weekly or when the URL changes; offline with
# no copy yet, a built-in symbol.
persona_icon() {
  [[ "$PERSONA_ICON" == https://* ]] || return 0
  if [[ -z "$NO_INTERNET" && -z "$DRY_RUN" ]] \
     && [[ ! -s "$ICON_CACHE" || "$(/bin/cat "${ICON_CACHE}.url" 2>/dev/null)" != "$PERSONA_ICON" \
           || -n "$(/usr/bin/find "$ICON_CACHE" -mtime +7 2>/dev/null)" ]]; then
    /bin/mkdir -p "$STATE_DIR" && /bin/chmod 755 "$STATE_DIR"
    if /usr/bin/curl -fsS --proto '=https' --max-time 15 --max-filesize 5000000 \
         -o "${ICON_CACHE}.new" --url "$PERSONA_ICON" 2>/dev/null \
       && [[ "$(/usr/bin/file -b --mime-type "${ICON_CACHE}.new")" == image/* ]]; then
      /bin/mv "${ICON_CACHE}.new" "$ICON_CACHE"; /bin/chmod 644 "$ICON_CACHE"
      print -r -- "$PERSONA_ICON" > "${ICON_CACHE}.url"
    else
      /bin/rm -f "${ICON_CACHE}.new"
    fi
  fi
  if [[ -s "$ICON_CACHE" ]]; then PERSONA_ICON="$ICON_CACHE"
  elif [[ -n "$NO_INTERNET" ]]; then PERSONA_ICON="SF=wrench.and.screwdriver.fill,colour=#61D1CB"; fi
  return 0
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
  if [[ -z "$NO_INTERNET" ]]; then   # offline, only the phone and email work
    [[ -n "$SUPPORT_URL" ]] && parts+=("[Open a ticket]($(support_url "${report_problem_apps[1]}"))")
    [[ -n "$SUPPORT_CHAT_URL" ]] && parts+=("[Chat with us](${SUPPORT_CHAT_URL})")
  fi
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
      [[ -n "$NO_INTERNET" ]] && msg="**I couldn't fix $(names "${report_broken[@]}") on this Mac.**<br><br>This Mac is offline. ${team} gets the details as soon as it's back online. You can keep working.$(support_line)"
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
  [[ -n "$SUPPORT_URL" && "$level" != "fixed" && -z "$NO_INTERNET" ]] && args+=(--infobuttontext "Open a ticket" --infobuttonaction "$(support_url "${report_problem_apps[1]}")")
  [[ -n "$snd" && -f "$snd" ]] && args+=(--sound "$snd")
  local report=""
  is_on "$APP_REPORTS_EVERYWHERE" && [[ -z "$NO_JAMF" && "$SS_TRIGGER" =~ ^[A-Za-z0-9._-]+$ ]] && { report=1; args+=(--button2text "Report an app"); }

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

# escalate <app name> <problems> <failed runs> <day> <overdue true|false> [user]
#   returns 0 once delivered (or when no webhook is set)
escalate() {
  local name="$1" problems="$2" failures="$3" day="$4" overdue="$5"
  local serial host text payload
  serial="$(/usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice | awk -F'"' '/IOPlatformSerialNumber/ {print $4}')"
  host="$(/usr/sbin/scutil --get ComputerName 2>/dev/null)"
  if [[ "$6" == "user" ]]; then
    # Self Service "Get help": the user asked, after A.S.H. ran out of fixes
    text="${PERSONA_NAME}: ${CONSOLE_USER} asked for help with ${name} on ${host} (${serial}). ${problems}"
  else
    text="${PERSONA_NAME}: ${name} is still broken on ${host} (${serial})"
    if (( failures > 0 )); then text+=" after ${failures} repair runs"; else text+=" (the user has put off the reinstall)"; fi
    text+=", day ${day}"
    [[ "$overdue" == "true" ]] && text+=", OVERDUE"
    text+=". Problems: ${problems}"
  fi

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

  if [[ -n "$NO_INTERNET" ]]; then
    queue_add escalation "$payload"
    log "Offline: escalation for $name queued for the next online run"
    return 0
  fi

  if [[ -n "$DRY_RUN" ]]; then
    log "dryrun: would POST $payload"
    return 0
  fi

  if post_json "$WEBHOOK_URL" "$payload"; then
    log "Escalated $name to the webhook"
    return 0
  fi
  log "Webhook POST failed for $name; will try again next run"
  return 1
}

################################################################################
# Issue log
#
# One JSON line per issue in ${STATE_DIR}/issues.jsonl: the app, the symptom
# or failed checks, every step tried and its result, what fixed it, and
# whether the user confirmed it. Nothing that names a person or a Mac: the
# device is a one-way hash, so repeat issues on one Mac can still be grouped.
# Collect the file (or set IssueWebhookURL) to see the fleet's most common
# problems and what fixes them; each line is a ready-made training example.
################################################################################

ISSUE=() ISSUE_STEPS=() ISSUE_T0=0
ISSUE_TYPED="" ISSUE_TOPIC=""   # "Something else": what the user typed, what it matched
ISSUE_SOURCE="auto"
OS_VER="" HW_MODEL="" HW_ARCH="" DEVICE_ID=""

issue_facts() {
  [[ -n "$OS_VER" ]] && return
  local serial
  OS_VER="$(/usr/bin/sw_vers -productVersion 2>/dev/null)"
  HW_MODEL="$(/usr/sbin/sysctl -n hw.model 2>/dev/null)"
  HW_ARCH="$(/usr/bin/uname -m)"
  serial="$(/usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice | awk -F'"' '/IOPlatformSerialNumber/ {print $4}')"
  DEVICE_ID="$(print -rn -- "${DOMAIN}:${serial}" | /usr/bin/shasum -a 256 | /usr/bin/cut -c1-16)"
}

# issue_start <source> <app> <bundle id> <symptom> [app version]
issue_start() { ISSUE=("$1" "$2" "$3" "$4" "$5"); ISSUE_STEPS=(); ISSUE_T0=$SECONDS; }

# issue_step <step> <fixed|no_change|failed|needs_user|deferred|offline|no_answer|dryrun>
issue_step() {
  (( ${#ISSUE} )) || return 0
  ISSUE_STEPS+=("$(printf '{"step":"%s","result":"%s"}' "$(json_escape "$1")" "$2")")
}

# issue_end <outcome> [resolved by] [user confirmed: true|false]
#   outcome: fixed, still_broken, deferred, offline, needs_user, escalated, cancelled
issue_end() {
  (( ${#ISSUE} )) || return 0
  if ! is_on "$ISSUE_LOG"; then ISSUE=(); return 0; fi
  issue_facts
  local line
  line="$(printf '{"v":1,"ts":"%s","ash":"%s","source":"%s","app":"%s","bundleId":"%s","appVersion":"%s","symptom":"%s","typed":"%s","topic":"%s","offline":%s,"steps":[%s],"outcome":"%s","resolvedBy":"%s","userConfirmed":%s,"secs":%d,"os":"%s","model":"%s","arch":"%s","device":"%s"}' \
    "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)" "$ASH_VERSION" "${ISSUE[1]}" "$(json_escape "${ISSUE[2]}")" \
    "$(json_escape "${ISSUE[3]}")" "$(json_escape "${ISSUE[5]}")" "$(json_escape "${ISSUE[4]}")" \
    "$(json_escape "$ISSUE_TYPED")" "$ISSUE_TOPIC" "$([[ -n "$OFFLINE" ]] && print true || print false)" \
    "${(j:,:)ISSUE_STEPS}" "$1" "$(json_escape "$2")" "${3:-false}" $(( SECONDS - ISSUE_T0 )) \
    "$OS_VER" "$HW_MODEL" "$HW_ARCH" "$DEVICE_ID")"
  ISSUE=() ISSUE_TYPED="" ISSUE_TOPIC=""
  if [[ -n "$DRY_RUN" ]]; then
    log "dryrun: would log issue $line"
    return 0
  fi
  /bin/mkdir -p "$STATE_DIR"
  print -r -- "$line" >> "$ISSUE_FILE"
  /bin/chmod 600 "$ISSUE_FILE"
  if (( $(/usr/bin/wc -l < "$ISSUE_FILE") > ISSUE_MAX_LINES )); then
    /usr/bin/tail -n "$ISSUE_MAX_LINES" "$ISSUE_FILE" > "${ISSUE_FILE}.new" && /bin/mv "${ISSUE_FILE}.new" "$ISSUE_FILE"
  fi
  if [[ "$ISSUE_WEBHOOK" == https://* && -n "$NO_INTERNET" ]]; then
    queue_add issue "$line"
  elif [[ "$ISSUE_WEBHOOK" == https://* ]]; then
    post_json "$ISSUE_WEBHOOK" "$line" &!
  fi
}

# best_first <app> <step>... - the steps, the ones that fixed this app most
# often on this Mac first (from the issue log); ties keep the given order
best_first() {
  local app="$1" s i=0 n hits="" rows=()
  shift
  [[ -r "$ISSUE_FILE" ]] && hits="$(/usr/bin/grep -F "\"app\":\"$(json_escape "$app")\"" "$ISSUE_FILE" 2>/dev/null \
    | /usr/bin/grep -F '"outcome":"fixed"')"
  for s in "$@"; do
    n=0
    [[ -n "$hits" ]] && n="$(print -r -- "$hits" | /usr/bin/grep -cF "\"resolvedBy\":\"${s}\"")"
    rows+=("$n $(( i++ )) $s")
  done
  (( ${#rows} )) && print -rl -- "${rows[@]}" | /usr/bin/sort -k1,1nr -k2,2n | /usr/bin/awk '{print $3}'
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
  local since day limit last held="" jamf_wait="" escalated=""
  name="$(app "$i" Name "App $((i + 1))")"
  id="$(app_id "$i")"

  problems="$(app_problems "$i")"
  if [[ -z "$problems" ]] && [[ -n "$NO_INTERNET" ]] && app_needs_net "$i"; then
    # Its network checks were skipped: not proof it's healthy, so keep its state
    log "$name passed the checks that work offline; the rest wait for the internet"
    [[ -n "$SS_ALL_APPS" ]] && report "$i" "$name" pending "Checked offline"
    return
  fi
  if [[ -z "$problems" ]]; then
    log "$name healthy"
    all_clear "$id"
    [[ -n "$SS_ALL_APPS" ]] && report "$i" "$name" success "Healthy"
    return
  fi
  found="$problems"
  log "$name unhealthy: $problems"
  issue_start "$ISSUE_SOURCE" "$name" "" "$problems" "$(app_version "$i")"
  local fixed_by=""

  # Start the compliance clock the first time it's seen broken (online:
  # offline, this run doesn't count)
  since="$(state_get "${id}.BrokenSince" 0)"
  [[ "$since" =~ ^[0-9]+$ ]] || since=0
  if (( since == 0 )); then
    since=$NOW
    [[ -z "$NO_INTERNET" ]] && state_set "${id}.BrokenSince" -int "$NOW"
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
      if [[ -z "$problems" ]]; then issue_step restart fixed; fixed_by=restart; else issue_step restart no_change; fi
    fi
  fi

  # Rung 2: reinstall through the app's own Jamf install policy.
  trigger="$(app "$i" InstallTrigger)"
  if [[ -n "$problems" && -n "$trigger" && -n "$NO_JAMF" ]]; then
    log "Offline: the reinstall of $name waits until Jamf Pro can be reached"
    issue_step reinstall offline
    held=1 jamf_wait=1
  elif [[ -n "$problems" && -n "$trigger" ]]; then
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
      issue_step reinstall deferred   # no reinstall this run; the clock and escalation still run
    elif [[ -n "$DRY_RUN" ]]; then
      log "dryrun: would reinstall $name via jamf policy -event $trigger"
      issue_step reinstall dryrun
    else
      run_cmd "$INSTALL_TIMEOUT" "${(q)JAMF_BINARY} policy -event ${(q)trigger}" >/dev/null 2>&1
      log "Reinstalled $name via jamf policy -event $trigger (exit $?)"
      pause 30
      problems="$(app_problems "$i")"
      if [[ -z "$problems" ]]; then issue_step reinstall fixed; fixed_by=reinstall; else issue_step reinstall no_change; fi
    fi
  fi

  if [[ -z "$problems" && -z "$DRY_RUN" ]] && [[ -n "$NO_INTERNET" ]] && app_needs_net "$i"; then
    log "$name: the offline checks pass after the repair; the rest wait for the internet"
    issue_end offline "$fixed_by" false
    [[ -n "$SS_ALL_APPS" ]] && report "$i" "$name" pending "Checked offline"
    return
  fi
  if [[ -z "$problems" && -z "$DRY_RUN" ]]; then
    log "$name repaired ($found)"
    issue_end fixed "$fixed_by" false
    fixed_any=1
    all_clear "$id"
    stat_bump Repairs "$name" "$id"
    report "$i" "$name" success "Fixed"
    return
  fi
  result=1

  # A held reinstall (deferred, or waiting for Jamf), a user's own Self
  # Service check or a run without internet isn't a failed repair run, so
  # none can push the app to escalation alone
  failures="$(state_get "${id}.FailedRuns" 0)"
  [[ "$failures" =~ ^[0-9]+$ ]] || failures=0
  if [[ -z "$held" && -z "$SS_ALL_APPS" && -z "$NO_INTERNET" ]]; then
    failures=$(( failures + 1 ))
    state_set "${id}.FailedRuns" -int "$failures"
  fi
  day=$(( (NOW - since) / 86400 + 1 ))
  limit="$(app_limit "$i")"
  log "$name still unhealthy ($failures/$MAX_FAILURES failed runs, day $day of $limit${OFFLINE:+, offline}): $problems"

  if (( limit > 0 && day > limit )); then
    # Overdue: escalate once more, and remind the user on a slower clock
    if [[ "$(state_get "${id}.OverdueEscalated" 0)" != "1" ]] && escalate "$name" "$problems" "$failures" "$day" true; then
      state_set "${id}.OverdueEscalated" -bool true; escalated=1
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
      state_set "${id}.Escalated" -bool true; escalated=1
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
  # Offline wins: that run didn't count, even if a queued escalation went out
  if [[ -n "$NO_INTERNET" || -n "$jamf_wait" ]]; then issue_end offline "" false
  elif [[ -n "$escalated" ]]; then issue_end escalated "" false
  elif [[ -n "$held" ]]; then issue_end deferred "" false
  else issue_end still_broken "" false; fi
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

# fix_label <fix id> - a fix step, as the user sees it
fix_label() {
  case "$1" in
    Relaunch)          print -r -- "Quit and reopen it" ;;
    ClearCache)        print -r -- "Clear its cache" ;;
    ClearCacheCookies) print -r -- "Clear its cache and cookies" ;;
    PrivacyCheck)      print -r -- "Check its camera and microphone access" ;;
    ScreenSharing)     print -r -- "Reset its screen sharing access" ;;
    Update)            print -r -- "Update or reinstall it" ;;
    AudioVideo)        print -r -- "Restart the camera and sound services" ;;
    Network)           print -r -- "Refresh the network settings" ;;
    Printing)          print -r -- "Clear stuck print jobs" ;;
    MacPrivacy)        print -r -- "Check privacy and security settings" ;;
    MagicReboot)       print -r -- "Magic reboot" ;;
    Bluetooth)         print -r -- "Restart Bluetooth" ;;
    Displays)          print -r -- "Open display settings" ;;
    Battery)           print -r -- "Open battery settings" ;;
    Storage)           print -r -- "Open storage settings" ;;
    SoftwareUpdate)    print -r -- "Open Software Update" ;;
  esac
}

# step_label <app index> <step> - fix_label, or a custom fix's own label
step_label() {
  if [[ "$2" == custom:* ]]; then
    csv_safe "$(ss "$1" "CustomFixes.${2#custom:}.Label" "Custom fix")"
  else
    fix_label "$2"
  fi
}

# symptom_label <symptom> - what the user picks from
symptom_label() {
  case "$1" in
    WontOpen)    print -r -- "It won't open or keeps quitting" ;;
    Slow)        print -r -- "It's slow or freezing" ;;
    SignIn)      print -r -- "I can't sign in" ;;
    CamMic)      print -r -- "Camera or microphone isn't working" ;;
    Screen)      print -r -- "Screen sharing is blank or blocked" ;;
    NeedsUpdate) print -r -- "It needs an update" ;;
    Sound)       print -r -- "No camera or sound in any app" ;;
    Network)     print -r -- "Websites or VPN won't connect" ;;
    Printing)    print -r -- "Printing is stuck" ;;
    MacPrivacy)  print -r -- "Check privacy and security settings" ;;
    Scan)        print -r -- "Scan my Mac" ;;
    MagicReboot) print -r -- "Everything is slow: Magic reboot" ;;
    Other)       print -r -- "Something else: type it" ;;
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

# pick_text <dialog args...> - a text box as the user; prints what was typed
pick_text() {
  local out rc
  out="$(/bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -u "$CONSOLE_USER" "$SW_DIALOG" \
    --title "$PERSONA_NAME" --titlefont size=17 --icon "${PICK_ICON:-$PERSONA_ICON}" --iconsize 96 \
    --messagefont size=13 --width 560 --height "${PICK_HEIGHT:-300}" --moveable --ontop \
    --timer "${PICK_TIMEOUT:-600}" --hidetimerbar \
    --textfield "Problem,prompt=Type it here" --button1text "Next" --button2text "Back" "$@" 2>/dev/null)"
  rc=$?
  (( rc == 0 )) || return $rc
  print -r -- "$out" | /usr/bin/sed -nE 's/^"?Problem"? *: *"?//p' | /usr/bin/sed -E 's/"$//' | /usr/bin/head -1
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
  local p
  p="$(choose_app)" || return 1
  browse_set "${p%/}"
}

# browse_set <app path> - fill the BROWSE_* globals from an app bundle
browse_set() {
  local p="$1" bid info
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
    FIX_MSG="**Dry run:** I would have run \"$(step_label "$i" "$fix")\" for ${name:-this Mac}. Nothing was changed."
    return 0
  fi
  case "$fix" in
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
    Bluetooth)
      # launchd starts it again straight away; paired devices reconnect
      /usr/bin/pkill -x bluetoothd 2>/dev/null
      sleep 5
      FIX_MSG="**Bluetooth was restarted.**<br><br>Your mouse, keyboard and headphones reconnect in a few seconds. If one doesn't, turn it off and on again."
      ;;
    Displays|Battery|Storage|SoftwareUpdate)
      case "$fix" in
        Displays)       n="com.apple.Displays-Settings.extension"
                        FIX_MSG="**Display settings are open.**<br><br>Unplug the monitor or dock and plug it back in, then check it's listed here." ;;
        Battery)        n="com.apple.Battery-Settings.extension"
                        FIX_MSG="**Battery settings are open.**<br><br>Check the charger is plugged in all the way and look at Battery Health." ;;
        Storage)        n="com.apple.settings.Storage"
                        FIX_MSG="**Storage settings are open.**<br><br>Empty the Bin and delete large files you don't need, starting at the top of the list." ;;
        SoftwareUpdate) n="com.apple.Software-Update-Settings.extension"
                        FIX_MSG="**Software Update is open.**<br><br>Click **Update Now** if an update is waiting. Your Mac may restart." ;;
      esac
      as_user /usr/bin/open "x-apple.systempreferences:${n}" >/dev/null 2>&1 || return 1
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

# card_open <message> <button 1> <button 2 or ""> <item>... - a list window
# that is updated through its command file (card_item, progress_say).
# Buttons start disabled; card_wait enables them. CARD_EXTRA adds options.
CARD_EXTRA=()
card_open() {
  local msg="$1" b1="$2" b2="$3" t items=() h
  shift 3
  for t in "$@"; do items+=(--listitem "$(csv_safe "$t"),status=pending,statustext=Waiting"); done
  h=$(( 240 + 40 * $# + ${CARD_PAD:-0} ))
  SS_CMD="$(/usr/bin/mktemp /var/tmp/${SCRIPT_NAME}.ss.XXXXXX)" || return 1
  /bin/chmod 644 "$SS_CMD"
  CARD_B2="$b2"
  /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -u "$CONSOLE_USER" "$SW_DIALOG" \
    --title "$PERSONA_NAME" --titlefont size=17 --icon "${PICK_ICON:-$PERSONA_ICON}" --iconsize 96 \
    --messagefont size=13 --width 600 --height "$h" --moveable --ontop --hidedefaultkeyboardaction \
    --message "$msg" --button1text "$b1" --button1disabled \
    ${b2:+--button2text} ${b2:+"$b2"} ${b2:+--button2disabled} \
    --commandfile "$SS_CMD" "${items[@]}" "${CARD_EXTRA[@]}" </dev/null >/dev/null 2>&1 &
  SS_PID=$!
  sleep 1
}
# card_item <index from 0> <wait|success|fail|error|pending> <status text>
card_item() { progress_say "listitem: index: $1, status: $2, statustext: $(csv_safe "$3")"; }
# card_wait [enable button 2: 1|0] - returns the window's exit code
card_wait() {
  local t=0 rc
  progress_say "button1: enable"
  [[ -n "$CARD_B2" && "${1:-1}" == 1 ]] && progress_say "button2: enable"
  while kill -0 "$SS_PID" 2>/dev/null && (( t < PICK_TIMEOUT )); do sleep 1; (( t++ )); done
  kill -0 "$SS_PID" 2>/dev/null && { progress_say "quit:"; sleep 1; }
  wait "$SS_PID" 2>/dev/null; rc=$?
  /bin/rm -f "$SS_CMD"; SS_CMD=""
  return $rc
}

# progress_close - close the progress card without waiting for a click
progress_close() {
  progress_say "quit:"
  sleep 1
  kill -0 "$SS_PID" 2>/dev/null && kill "$SS_PID" 2>/dev/null
  /bin/rm -f "$SS_CMD"; SS_CMD=""
}

# result_card <ok|fail> <message> <dialog args...> - returns the exit code
result_card() {
  local icon="SF=checkmark.circle.fill,colour=#16A34A"
  [[ "$1" == "fail" ]] && icon="SF=exclamationmark.triangle.fill,colour=#F59E0B"
  PICK_ICON="$icon" PICK_HEIGHT="${CARD_HEIGHT:-290}" pick --message "$2" "${@:3}" >/dev/null
}

# Mac basics for the scan. mac_check prints the problem, or nothing.
mac_label() {
  case "$1" in
    Internet) print -r -- "Wi-Fi and internet" ;;
    Disk)     print -r -- "Storage space" ;;
    Restart)  print -r -- "Restarted recently" ;;
    Updates)  print -r -- "macOS updates" ;;
    Printing) print -r -- "Printers" ;;
  esac
}
mac_check() {
  local kb boot days n p
  case "$1" in
    Internet)
      internet_ok || print -r -- "Can't reach the internet" ;;
    Disk)
      (( MIN_FREE_GB > 0 )) || return 0
      kb="$(/bin/df -k /System/Volumes/Data 2>/dev/null | /usr/bin/awk 'NR==2 {print $4}')"
      [[ "$kb" =~ ^[0-9]+$ ]] && (( kb / 1048576 < MIN_FREE_GB )) && print -r -- "Only $(( kb / 1048576 )) GB free" ;;
    Restart)
      (( RESTART_DAYS > 0 )) || return 0
      boot="$(/usr/sbin/sysctl -n kern.boottime | /usr/bin/awk -F 'sec = |, usec' '{print $2; exit}')"
      [[ "$boot" =~ ^[0-9]+$ ]] || return 0
      days=$(( (NOW - boot) / 86400 ))
      (( days >= RESTART_DAYS )) && print -r -- "Not restarted in ${days} days" ;;
    Updates)
      n="$(/usr/bin/defaults read /Library/Preferences/com.apple.SoftwareUpdate LastRecommendedUpdatesAvailable 2>/dev/null)"
      [[ "$n" =~ ^[0-9]+$ ]] && (( n > 0 )) && print -r -- "${n} update$( (( n > 1 )) && print s) waiting" ;;
    Printing)
      p="$(/usr/bin/lpstat -p 2>/dev/null | /usr/bin/awk '/disabled/ {print $2; exit}')"
      [[ -n "$p" ]] && print -r -- "Printer ${p} is paused" ;;
  esac
  return 0
}
# mac_fix <check> - 0 = a fix ran (re-check it), 3 = it needs the user
mac_fix() {
  case "$1" in
    Internet) run_fix -1 Network; pause 8 ;;
    Printing) run_fix -1 Printing; pause 2 ;;
    Disk)
      [[ -z "$DRY_RUN" ]] && as_user /usr/bin/open "x-apple.systempreferences:com.apple.settings.Storage" >/dev/null 2>&1
      MAC_HINT="Storage settings are open"; return 3 ;;
    Updates)
      [[ -z "$DRY_RUN" ]] && as_user /usr/bin/open "x-apple.systempreferences:com.apple.Software-Update-Settings.extension" >/dev/null 2>&1
      MAC_HINT="Software Update is open"; return 3 ;;
    Restart) MAC_HINT="Restart when you can"; return 3 ;;
  esac
  return 0
}

# has_help - somewhere to send a Get help request (offline, the ticket form
# can't open, but a webhook request can wait in the queue)
has_help() { [[ -n "$WEBHOOK_URL" ]] || [[ "$SUPPORT_URL" == https://* && -z "$NO_INTERNET" ]]; }

# get_help <app> <symptom> [step tried...] - the webhook gets the details,
# and the ticket form opens with {app} and {details} filled in
get_help() {
  local title="$1" symptom="$2" details url
  shift 2
  details="Problem: ${symptom}."
  (( $# )) && details+=" ${PERSONA_NAME} tried: ${(j:, :)@}."
  details+=" Still not working."
  escalate "$title" "$details" 0 0 false user
  if [[ -n "$NO_INTERNET" && -z "$WEBHOOK_URL" ]]; then
    CARD_HEIGHT=300 result_card fail "**This Mac is offline, so I can't send this to ${TEAM_NAME} yet.**<br><br>Click **Get help** again once you're back online, or contact them now.$(support_line)" --button1text "Done"
    return 0
  fi
  if [[ -n "$NO_INTERNET" ]]; then
    CARD_HEIGHT=300 result_card ok "**Saved for ${TEAM_NAME}.**<br><br>This Mac is offline, so I'll send it as soon as it's back online. You won't have to explain it again.$(support_line)" --button1text "Done"
    return 0
  fi
  if [[ "$SUPPORT_URL" == https://* ]]; then
    url="$(support_url "$title")"
    url="${url//\{details\}/$(urlencode "$details")}"
    [[ -z "$DRY_RUN" ]] && as_user /usr/bin/open "$url" >/dev/null 2>&1
    log "Self Service: opened $url"
  fi
}

# do_magic_reboot - confirm, then a real restart
do_magic_reboot() {
  PICK_ICON="SF=sparkles,colour=#61D1CB" PICK_HEIGHT=260
  pick --message "**Magic reboot**<br><br>I'll refresh a few things and restart your Mac. Save your work first: apps will ask before closing." \
    --button1text "Restart now" --button2text "Not now" >/dev/null || { log "Self Service: magic reboot cancelled"; return 1; }
  if [[ -n "$DRY_RUN" ]]; then log "dryrun: would refresh caches and restart"; return 0; fi
  stat_bump SelfService "Magic reboot" MagicReboot
  progress_open "Magic reboot" "Getting ready"
  magic_reboot
  sleep 60   # still here: an app asked to save, or the user cancelled
  progress_done fail "**Your Mac didn't restart.**<br><br>An app may be waiting for you to save. Save your work, then restart from the Apple menu."
}

################################################################################
# "Something else": understand what the user typed
#
# The catalog maps everyday words (and common misspellings) to the problems
# A.S.H. can act on. Add your own words with the Keywords dictionary in the
# profile (word -> topic), or a whole file with KeywordCatalogPath (one
# "word<TAB>topic" per line). Every phrase is logged with what it matched,
# so the issue log shows which words to add next.
# Topics: Bluetooth Network Printing AV Display Battery Storage Updates Slow
#         SignIn WontOpen Screen
################################################################################

KEYWORDS_BUILTIN='mouse	Bluetooth	3
mice	Bluetooth	3
mous	Bluetooth
trackpad	Bluetooth	3
track pad	Bluetooth
touchpad	Bluetooth	3
keyboard	Bluetooth	3
keybaord	Bluetooth
keybord	Bluetooth
keys	Bluetooth
bluetooth	Bluetooth	3
blue tooth	Bluetooth
bluetoth	Bluetooth
headphones	Bluetooth	3
headphone	Bluetooth	3
headset	Bluetooth	3
airpods	Bluetooth	3
air pods	Bluetooth
earbuds	Bluetooth	3
earphones	Bluetooth	3
pair	Bluetooth
pairing	Bluetooth
paired	Bluetooth
cursor	Bluetooth
pointer	Bluetooth
clicking	Bluetooth
scroll	Bluetooth
scrolling	Bluetooth
magic mouse	Bluetooth
magic keyboard	Bluetooth
typing	Bluetooth
wifi	Network	3
wi fi	Network
wireless	Network
internet	Network
network	Network
netwrok	Network
online	Network
offline	Network
connection	Network
connect	Network
connected	Network
disconnect	Network
disconnected	Network
disconnecting	Network
dropping	Network
drops	Network
vpn	Network	3
website	Network
websites	Network
web page	Network
webpage	Network
page wont load	Network
wont load	Network
not loading	Network
loading	Network
dns	Network
ethernet	Network
hotspot	Network
router	Network
no signal	Network
cant connect	Network
sharepoint	Network
intranet	Network
proxy	Network
print	Printing
printer	Printing	3
printers	Printing	3
printing	Printing
priner	Printing
printr	Printing
print job	Printing
print queue	Printing
paper	Printing
toner	Printing
ink	Printing
paper jam	Printing
scanner	Printing	3
copier	Printing	3
sound	AV
audio	AV
speaker	AV	3
speakers	AV	3
volume	AV
cant hear	AV
no sound	AV
hear	AV
echo	AV
mute	AV
muted	AV
microphone	AV	3
mic	AV	3
mike	AV
microphne	AV
camera	AV	3
cam	AV
webcam	AV	3
web cam	AV
camra	AV
video	AV
black video	AV
cant see me	AV
facetime	AV
monitor	Display	3
monitors	Display	3
display	Display	3
displays	Display	3
second screen	Display
external screen	Display
external display	Display
external monitor	Display
screen black	Display
black screen	Display
blank screen	Display
flicker	Display
flickering	Display
resolution	Display
hdmi	Display
usb c	Display
dock	Display	3
docking	Display
docking station	Display
projector	Display	3
tv	Display
brightness	Display
dim	Display
battery	Battery	3
batery	Battery
charging	Battery
charge	Battery
charger	Battery	3
not charging	Battery
power	Battery
drains	Battery
draining	Battery
dies	Battery
dead	Battery
storage	Storage
disk	Storage
disk full	Storage
hard drive	Storage
space	Storage
out of space	Storage
no space	Storage
full	Storage
memory full	Storage
startup disk	Storage
update	Updates
updates	Updates
upgrade	Updates
updating	Updates
software update	Updates
macos	Updates
mac os	Updates
osx	Updates
sequoia	Updates
tahoe	Updates
patch	Updates
patches	Updates
outdated	Updates
slow	Slow
slower	Slow
sluggish	Slow
laggy	Slow
lag	Slow
lagging	Slow
freeze	Slow
freezes	Slow
freezing	Slow
frozen	Slow
froze	Slow
hang	Slow
hangs	Slow
hanging	Slow
stuck	Slow
unresponsive	Slow
not responding	Slow
beachball	Slow
beach ball	Slow
spinning wheel	Slow
spinning	Slow
rainbow	Slow
hot	Slow
overheating	Slow
fan	Slow
loud fan	Slow
takes forever	Slow
password	SignIn	3
pasword	SignIn
passwrd	SignIn
login	SignIn
log in	SignIn
logon	SignIn
sign in	SignIn
signin	SignIn
signed out	SignIn
locked	SignIn
locked out	SignIn
lockout	SignIn
account	SignIn
mfa	SignIn
2fa	SignIn
two factor	SignIn
authenticator	SignIn
verify	SignIn
verification	SignIn
code	SignIn
expired	SignIn
keychain	SignIn
credentials	SignIn
sso	SignIn
wont open	WontOpen
doesnt open	WontOpen
not opening	WontOpen
launch	WontOpen
launching	WontOpen
crash	WontOpen
crashes	WontOpen
crashing	WontOpen
crashed	WontOpen
quits	WontOpen
quitting	WontOpen
closes	WontOpen
closing	WontOpen
bouncing	WontOpen
screen share	Screen
screen sharing	Screen
share screen	Screen
share my screen	Screen
sharing	Screen
present	Screen
presenting	Screen
presentation	Screen
cant share	Screen
mouses	Bluetooth
touch pad	Bluetooth
keyborad	Bluetooth
kayboard	Bluetooth
keyboad	Bluetooth
keybroad	Bluetooth
bluetooh	Bluetooth
bluethooth	Bluetooth
bletooth	Bluetooth
blutooth	Bluetooth
headphnes	Bluetooth
hedphones	Bluetooth
headsets	Bluetooth
airpod	Bluetooth	3
airpods pro	Bluetooth
airpods max	Bluetooth
ear buds	Bluetooth
earpiece	Bluetooth
unpaired	Bluetooth
re pair	Bluetooth
right click	Bluetooth
left click	Bluetooth
double click	Bluetooth
scroll wheel	Bluetooth
magic trackpad	Bluetooth
cant type	Bluetooth
wont type	Bluetooth
space bar	Bluetooth
spacebar	Bluetooth
enter key	Bluetooth
caps lock	Bluetooth
shift key	Bluetooth
trackball	Bluetooth
stylus	Bluetooth
wacom	Bluetooth
logitech	Bluetooth
logi	Bluetooth
mx master	Bluetooth
mx keys	Bluetooth
jabra	Bluetooth
bose	Bluetooth
beats	Bluetooth
plantronics	Bluetooth
poly headset	Bluetooth
jabra evolve	Bluetooth
dongle	Bluetooth
usb receiver	Bluetooth
unifying receiver	Bluetooth
wireless mouse	Bluetooth
wireless keyboard	Bluetooth
wireless headphones	Bluetooth
mouse lag	Bluetooth
mouse jumping	Bluetooth
cursor jumping	Bluetooth
pointer stuck	Bluetooth
mouse not moving	Bluetooth
keyboard lag	Bluetooth
sticky keys	Bluetooth
repeating keys	Bluetooth
double typing	Bluetooth
missing letters	Bluetooth
wrong letters	Bluetooth
gestures	Bluetooth
swipe	Bluetooth
force click	Bluetooth
game controller	Bluetooth
wify	Network
wiffi	Network
wfi	Network
internt	Network
interent	Network
intenet	Network
netowrk	Network
networking	Network
conection	Network
connectoin	Network
conect	Network
disconnects	Network
dropped	Network
keeps dropping	Network
signal	Network
weak signal	Network
globalprotect	Network
global protect	Network
anyconnect	Network
cisco anyconnect	Network
pulse secure	Network
forticlient	Network
fortinet	Network
zscaler	Network
tunnel	Network
web site	Network
cant load	Network
loading forever	Network
site down	Network
timeout	Network
timed out	Network
ethernet cable	Network
lan cable	Network
network cable	Network
hot spot	Network
tethering	Network
modem	Network
access point	Network
ssid	Network
guest wifi	Network
corporate wifi	Network
eduroam	Network
captive portal	Network
no internet	Network
cant get online	Network
slow internet	Network
internet slow	Network
bad connection	Network
unstable	Network
buffering	Network
latency	Network
ping	Network
ip address	Network
self assigned ip	Network
limited connectivity	Network
pac file	Network
firewall	Network
onedrive	Network
onedrive sync	Network
browser	Network
edge browser	Network
server not found	Network
cannot find server	Network
cant open page	Network
site cant be reached	Network
err connection	Network
err name not resolved	Network
certificate error	Network
ssl	Network
not secure	Network
wifi password	Network
wifi greyed out	Network
wifi off	Network
airplane mode	Network
cant reach server	Network
network drive	Network
shared drive	Network
file share	Network
smb	Network
mapped drive	Network
pritner	Printing
prnter	Printing
prinitng	Printing
printing error	Printing
print jobs	Printing
queue stuck	Printing
job stuck	Printing
jammed	Printing
jam	Printing
cartridge	Printing
low toner	Printing
low ink	Printing
out of paper	Printing
paper tray	Printing
scan	Printing
scanning	Printing
scan to email	Printing
copy machine	Printing
photocopier	Printing	3
mfp	Printing
follow me printing	Printing
papercut	Printing
paper cut	Printing
uniflow	Printing
badge release	Printing
secure print	Printing
print release	Printing
print offline	Printing
printer offline	Printing
printer paused	Printing
paused	Printing
printer not found	Printing
add printer	Printing
printer driver	Printing
airprint	Printing
hp printer	Printing
brother printer	Printing
canon printer	Printing
epson	Printing
xerox	Printing
ricoh	Printing
lexmark	Printing
kyocera	Printing
konica	Printing
sharp printer	Printing
plotter	Printing
label printer	Printing
zebra printer	Printing
dymo	Printing
double sided	Printing
duplex	Printing
color printing	Printing
black and white	Printing
blank pages	Printing
smudged	Printing
streaks	Printing
prints garbage	Printing
wrong printer	Printing
default printer	Printing
pdf wont print	Printing
wont print	Printing
cant print	Printing
nothing prints	Printing
print preview	Printing
adio	AV
auido	AV
volum	AV
no audio	AV
hearing	AV
echoing	AV
feedback	AV
static	AV
crackling	AV
crackle	AV
distorted	AV
robotic voice	AV
unmute	AV
stuck on mute	AV
micropone	AV
microfone	AV
mics	AV
cant hear me	AV
nobody can hear me	AV
they cant hear me	AV
camrea	AV
cammera	AV
kamera	AV
no video	AV
video black	AV
frozen video	AV
green light	AV
photo booth	AV
zoom camera	AV
teams camera	AV
camera in use	AV
camera not found	AV
no camera	AV
camera blocked	AV
blurry camera	AV
dark video	AV
grainy	AV
audio delay	AV
out of sync	AV
sound input	AV
sound output	AV
headphone jack	AV
aux	AV
airplay	AV
speakerphone	AV
ringtone	AV
notification sound	AV
alert sound	AV
beeping	AV
call audio	AV
meeting audio	AV
cant hear anyone	AV
they sound robotic	AV
moniter	Display
monitr	Display
dispaly	Display
extra screen	Display
2nd screen	Display
dual monitors	Display
dual screens	Display
triple monitors	Display
no display	Display
monitor no signal	Display
flickers	Display
flashing screen	Display
lines on screen	Display
dead pixels	Display
scaling	Display
text too small	Display
blurry text	Display
fuzzy	Display
displayport	Display
display port	Display
usbc	Display
type c	Display
thunderbolt	Display
adapter	Display
usb hub	Display
hub	Display
dell dock	Display
caldigit	Display
lenovo dock	Display
belkin	Display
television	Display
apple tv	Display
mirroring	Display
mirror screen	Display
extend displays	Display
arrangement	Display
windows on wrong screen	Display
too bright	Display
too dark	Display
night shift	Display
true tone	Display
colors wrong	Display
yellow screen	Display
pink screen	Display
dell monitor	Display
lg monitor	Display
samsung monitor	Display
studio display	Display
ultrawide	Display
sidecar	Display
ipad as display	Display
clamshell	Display
lid closed	Display
cracked screen	Display
screen cracked	Display
battary	Battery
baterry	Battery
batt	Battery
charing	Battery
chargng	Battery
charging cable	Battery
power adapter	Battery
magsafe	Battery	3
usb c charger	Battery
wont charge	Battery
plugged in not charging	Battery
charging slowly	Battery
charges slow	Battery
power button	Battery
wont turn on	Battery
wont power on	Battery
died	Battery
battery drain	Battery
drains fast	Battery
battery life	Battery
short battery	Battery
battery health	Battery
service battery	Battery
swollen	Battery
swollen battery	Battery
battery percentage	Battery
low battery	Battery
shuts down	Battery
shuts off	Battery
turns off randomly	Battery
wont sleep	Battery
wakes up	Battery
battery hot	Battery
charger hot	Battery
power cord	Battery
amber light	Battery
storge	Storage
disc	Storage
harddrive	Storage
ssd	Storage
low space	Storage
low disk	Storage
not enough space	Storage
not enough storage	Storage
running out of space	Storage
storage full	Storage
startup disk full	Storage
purgeable	Storage
system data	Storage
other storage	Storage
icloud storage	Storage
downloads folder	Storage
trash	Storage
bin	Storage
empty trash	Storage
large files	Storage
big files	Storage
delete files	Storage
free up space	Storage
clean up	Storage
cleanup	Storage
disk space	Storage
cant save	Storage
cant download	Storage
download failed	Storage
file too big	Storage
no room	Storage
updte	Updates
upadte	Updates
updated	Updates
upgrades	Updates
upgrading	Updates
softwareupdate	Updates
os x	Updates
sonoma	Updates
ventura	Updates
monterey	Updates
patching	Updates
out of date	Updates
old version	Updates
new version	Updates
latest version	Updates
version	Updates
security update	Updates
rapid security response	Updates
update failed	Updates
update stuck	Updates
update wont install	Updates
install update	Updates
installing updates	Updates
restart to update	Updates
pending update	Updates
update available	Updates
update required	Updates
update now	Updates
deferral	Updates
deadline	Updates
nudge	Updates
update reminder	Updates
keeps asking to update	Updates
slowly	Slow
slooow	Slow
sloow	Slow
lags	Slow
freezed	Slow
hung	Slow
spinning ball	Slow
spinner	Slow
pinwheel	Slow
rainbow wheel	Slow
loading wheel	Slow
heat	Slow
overheat	Slow
warm	Slow
fans	Slow
fan noise	Slow
noisy	Slow
takes ages	Slow
slow to start	Slow
slow boot	Slow
slow startup	Slow
slow login	Slow
crawling	Slow
choppy	Slow
stutter	Slow
stuttering	Slow
high cpu	Slow
cpu	Slow
memory	Slow
ram	Slow
out of memory	Slow
memory pressure	Slow
activity monitor	Slow
kernel task	Slow
too many tabs	Slow
everything slow	Slow
mac slow	Slow
computer slow	Slow
laptop slow	Slow
performance	Slow
running slow	Slow
passwor	SignIn
passowrd	SignIn
pw	SignIn
pwd	SignIn
forgot password	SignIn
forgotten password	SignIn
reset password	SignIn
change password	SignIn
password expired	SignIn
expired password	SignIn
expiring	SignIn
wrong password	SignIn
password not working	SignIn
loggin	SignIn
log on	SignIn
sign on	SignIn
signs me out	SignIn
logged out	SignIn
keeps logging out	SignIn
keeps asking for password	SignIn
account locked	SignIn
account disabled	SignIn
two step	SignIn
multi factor	SignIn
authentication	SignIn
okta	SignIn
okta verify	SignIn
fastpass	SignIn
duo	SignIn
microsoft authenticator	SignIn
verification code	SignIn
one time code	SignIn
otp	SignIn
push notification	SignIn
approve sign in	SignIn
session expired	SignIn
keychain password	SignIn
login keychain	SignIn
credential	SignIn
single sign on	SignIn
platform sso	SignIn
psso	SignIn
touch id	SignIn
fingerprint	SignIn
passkey	SignIn
filevault	SignIn
recovery key	SignIn
unlock	SignIn
pin	SignIn
smart card	SignIn
yubikey	SignIn
username	SignIn
user name	SignIn
email password	SignIn
wont launch	WontOpen
wont start	WontOpen
doesnt launch	WontOpen
doesnt start	WontOpen
not launching	WontOpen
opens then closes	WontOpen
closes immediately	WontOpen
crashs	WontOpen
keeps crashing	WontOpen
quit unexpectedly	WontOpen
unexpectedly	WontOpen
bounces	WontOpen
icon bounces	WontOpen
damaged	WontOpen
is damaged	WontOpen
cant be opened	WontOpen
unidentified developer	WontOpen
blocked app	WontOpen
app not responding	WontOpen
app frozen	WontOpen
app stuck	WontOpen
app missing	WontOpen
app gone	WontOpen
app disappeared	WontOpen
cant find app	WontOpen
reinstall	WontOpen
uninstall	WontOpen
install app	WontOpen
not installed	WontOpen
white screen	WontOpen
blank window	WontOpen
grey window	WontOpen
gray window	WontOpen
black window	WontOpen
error message	WontOpen
pop up	WontOpen
keeps popping up	WontOpen
sharing my screen	Screen
screenshare	Screen
screensharing	Screen
present my screen	Screen
cant present	Screen
screen recording	Screen
screen record	Screen
recording permission	Screen
black when sharing	Screen
others see black	Screen
share window	Screen
share desktop	Screen
share tab	Screen
zoom share	Screen
teams share	Screen
meet share	Screen
webex share	Screen
remote control	Screen
give control	Screen
request control	Screen
mouse not working	Bluetooth
mouse stopped working	Bluetooth
mouse wont connect	Bluetooth
mouse not connecting	Bluetooth
mouse keeps disconnecting	Bluetooth
mouse not detected	Bluetooth
mouse not showing up	Bluetooth
mouse doesnt work	Bluetooth
mouse is dead	Bluetooth
mouse broke	Bluetooth
mouse is broken	Bluetooth
mouse not responding	Bluetooth
mouse acting up	Bluetooth
mouse glitching	Bluetooth
mouse glitchy	Bluetooth
keyboard not working	Bluetooth
keyboard stopped working	Bluetooth
keyboard wont connect	Bluetooth
keyboard not connecting	Bluetooth
keyboard keeps disconnecting	Bluetooth
keyboard not detected	Bluetooth
keyboard not showing up	Bluetooth
keyboard doesnt work	Bluetooth
keyboard is dead	Bluetooth
keyboard broke	Bluetooth
keyboard is broken	Bluetooth
keyboard not responding	Bluetooth
keyboard acting up	Bluetooth
keyboard glitching	Bluetooth
keyboard glitchy	Bluetooth
trackpad not working	Bluetooth
trackpad stopped working	Bluetooth
trackpad wont connect	Bluetooth
trackpad not connecting	Bluetooth
trackpad keeps disconnecting	Bluetooth
trackpad not detected	Bluetooth
trackpad not showing up	Bluetooth
trackpad doesnt work	Bluetooth
trackpad is dead	Bluetooth
trackpad broke	Bluetooth
trackpad is broken	Bluetooth
trackpad not responding	Bluetooth
trackpad acting up	Bluetooth
trackpad glitching	Bluetooth
trackpad glitchy	Bluetooth
headphones not working	Bluetooth
headphones stopped working	Bluetooth
headphones wont connect	Bluetooth
headphones not connecting	Bluetooth
headphones keeps disconnecting	Bluetooth
headphones not detected	Bluetooth
headphones not showing up	Bluetooth
headphones doesnt work	Bluetooth
headphones is dead	Bluetooth
headphones broke	Bluetooth
headphones is broken	Bluetooth
headphones not responding	Bluetooth
headphones acting up	Bluetooth
headphones glitching	Bluetooth
headphones glitchy	Bluetooth
airpods not working	Bluetooth
airpods stopped working	Bluetooth
airpods wont connect	Bluetooth
airpods not connecting	Bluetooth
airpods keeps disconnecting	Bluetooth
airpods not detected	Bluetooth
airpods not showing up	Bluetooth
airpods doesnt work	Bluetooth
airpods is dead	Bluetooth
airpods broke	Bluetooth
airpods is broken	Bluetooth
airpods not responding	Bluetooth
airpods acting up	Bluetooth
airpods glitching	Bluetooth
airpods glitchy	Bluetooth
headset not working	Bluetooth
headset stopped working	Bluetooth
headset wont connect	Bluetooth
headset not connecting	Bluetooth
headset keeps disconnecting	Bluetooth
headset not detected	Bluetooth
headset not showing up	Bluetooth
headset doesnt work	Bluetooth
headset is dead	Bluetooth
headset broke	Bluetooth
headset is broken	Bluetooth
headset not responding	Bluetooth
headset acting up	Bluetooth
headset glitching	Bluetooth
headset glitchy	Bluetooth
wifi not working	Network
wifi stopped working	Network
wifi wont connect	Network
wifi not connecting	Network
wifi keeps disconnecting	Network
wifi not detected	Network
wifi not showing up	Network
wifi doesnt work	Network
wifi is dead	Network
wifi broke	Network
wifi is broken	Network
wifi not responding	Network
wifi acting up	Network
wifi glitching	Network
wifi glitchy	Network
internet not working	Network
internet stopped working	Network
internet wont connect	Network
internet not connecting	Network
internet keeps disconnecting	Network
internet not detected	Network
internet not showing up	Network
internet doesnt work	Network
internet is dead	Network
internet broke	Network
internet is broken	Network
internet not responding	Network
internet acting up	Network
internet glitching	Network
internet glitchy	Network
vpn not working	Network
vpn stopped working	Network
vpn wont connect	Network
vpn not connecting	Network
vpn keeps disconnecting	Network
vpn not detected	Network
vpn not showing up	Network
vpn doesnt work	Network
vpn is dead	Network
vpn broke	Network
vpn is broken	Network
vpn not responding	Network
vpn acting up	Network
vpn glitching	Network
vpn glitchy	Network
printer not working	Printing
printer stopped working	Printing
printer wont connect	Printing
printer not connecting	Printing
printer keeps disconnecting	Printing
printer not detected	Printing
printer not showing up	Printing
printer doesnt work	Printing
printer is dead	Printing
printer broke	Printing
printer is broken	Printing
printer not responding	Printing
printer acting up	Printing
printer glitching	Printing
printer glitchy	Printing
scanner not working	Printing
scanner stopped working	Printing
scanner wont connect	Printing
scanner not connecting	Printing
scanner keeps disconnecting	Printing
scanner not detected	Printing
scanner not showing up	Printing
scanner doesnt work	Printing
scanner is dead	Printing
scanner broke	Printing
scanner is broken	Printing
scanner not responding	Printing
scanner acting up	Printing
scanner glitching	Printing
scanner glitchy	Printing
camera not working	AV
camera stopped working	AV
camera wont connect	AV
camera not connecting	AV
camera keeps disconnecting	AV
camera not detected	AV
camera not showing up	AV
camera doesnt work	AV
camera is dead	AV
camera broke	AV
camera is broken	AV
camera not responding	AV
camera acting up	AV
camera glitching	AV
camera glitchy	AV
microphone not working	AV
microphone stopped working	AV
microphone wont connect	AV
microphone not connecting	AV
microphone keeps disconnecting	AV
microphone not detected	AV
microphone not showing up	AV
microphone doesnt work	AV
microphone is dead	AV
microphone broke	AV
microphone is broken	AV
microphone not responding	AV
microphone acting up	AV
microphone glitching	AV
microphone glitchy	AV
mic not working	AV
mic stopped working	AV
mic wont connect	AV
mic not connecting	AV
mic keeps disconnecting	AV
mic not detected	AV
mic not showing up	AV
mic doesnt work	AV
mic is dead	AV
mic broke	AV
mic is broken	AV
mic not responding	AV
mic acting up	AV
mic glitching	AV
mic glitchy	AV
speakers not working	AV
speakers stopped working	AV
speakers wont connect	AV
speakers not connecting	AV
speakers keeps disconnecting	AV
speakers not detected	AV
speakers not showing up	AV
speakers doesnt work	AV
speakers is dead	AV
speakers broke	AV
speakers is broken	AV
speakers not responding	AV
speakers acting up	AV
speakers glitching	AV
speakers glitchy	AV
sound not working	AV
sound stopped working	AV
sound wont connect	AV
sound not connecting	AV
sound keeps disconnecting	AV
sound not detected	AV
sound not showing up	AV
sound doesnt work	AV
sound is dead	AV
sound broke	AV
sound is broken	AV
sound not responding	AV
sound acting up	AV
sound glitching	AV
sound glitchy	AV
webcam not working	AV
webcam stopped working	AV
webcam wont connect	AV
webcam not connecting	AV
webcam keeps disconnecting	AV
webcam not detected	AV
webcam not showing up	AV
webcam doesnt work	AV
webcam is dead	AV
webcam broke	AV
webcam is broken	AV
webcam not responding	AV
webcam acting up	AV
webcam glitching	AV
webcam glitchy	AV
monitor not working	Display
monitor stopped working	Display
monitor wont connect	Display
monitor not connecting	Display
monitor keeps disconnecting	Display
monitor not detected	Display
monitor not showing up	Display
monitor doesnt work	Display
monitor is dead	Display
monitor broke	Display
monitor is broken	Display
monitor not responding	Display
monitor acting up	Display
monitor glitching	Display
monitor glitchy	Display
display not working	Display
display stopped working	Display
display wont connect	Display
display not connecting	Display
display keeps disconnecting	Display
display not detected	Display
display not showing up	Display
display doesnt work	Display
display is dead	Display
display broke	Display
display is broken	Display
display not responding	Display
display acting up	Display
display glitching	Display
display glitchy	Display
dock not working	Display
dock stopped working	Display
dock wont connect	Display
dock not connecting	Display
dock keeps disconnecting	Display
dock not detected	Display
dock not showing up	Display
dock doesnt work	Display
dock is dead	Display
dock broke	Display
dock is broken	Display
dock not responding	Display
dock acting up	Display
dock glitching	Display
dock glitchy	Display
projector not working	Display
projector stopped working	Display
projector wont connect	Display
projector not connecting	Display
projector keeps disconnecting	Display
projector not detected	Display
projector not showing up	Display
projector doesnt work	Display
projector is dead	Display
projector broke	Display
projector is broken	Display
projector not responding	Display
projector acting up	Display
projector glitching	Display
projector glitchy	Display
battery not working	Battery
battery stopped working	Battery
battery wont connect	Battery
battery not connecting	Battery
battery keeps disconnecting	Battery
battery not detected	Battery
battery not showing up	Battery
battery doesnt work	Battery
battery is dead	Battery
battery broke	Battery
battery is broken	Battery
battery not responding	Battery
battery acting up	Battery
battery glitching	Battery
battery glitchy	Battery
charger not working	Battery
charger stopped working	Battery
charger wont connect	Battery
charger not connecting	Battery
charger keeps disconnecting	Battery
charger not detected	Battery
charger not showing up	Battery
charger doesnt work	Battery
charger is dead	Battery
charger broke	Battery
charger is broken	Battery
charger not responding	Battery
charger acting up	Battery
charger glitching	Battery
charger glitchy	Battery'

# norm_text <text> - lower case, letters and digits only, single spaces
norm_text() {
  local q=$'\x27' t="${1:l}"
  t="${t//$q/}"; t="${t//’/}"
  t="${t//[^a-z0-9]/ }"
  print -r -- "${(j: :)${=t}}"
}

# mask_text <text> - for the issue log: no email addresses or long numbers
mask_text() {
  print -r -- "${1[1,200]}" | /usr/bin/sed -E 's/[^[:space:]]+@[^[:space:]]+/[email]/g; s/[0-9]{4,}/[number]/g'
}

# keyword_lines - the catalog: built in, then the profile's, then a file
keyword_lines() {
  print -r -- "$KEYWORDS_BUILTIN"
  [[ -n "$CONFIG" ]] && /usr/bin/plutil -extract Keywords json -o - "$CONFIG" 2>/dev/null \
    | /usr/bin/grep -oE '"[^"]+" *: *"[^"]+"' | /usr/bin/sed -E 's/^"([^"]+)" *: *"([^"]+)"$/\1\t\2/' \
    | while IFS=$'\t' read -r k v; do print -r -- "$(norm_text "$k")"$'\t'"$v"; done
  [[ -n "$KEYWORD_FILE" && -r "$KEYWORD_FILE" ]] && /bin/cat "$KEYWORD_FILE"
}

# match_topic <normalized text> - the best topic, or nothing. Phrases score
# 3, words 2 (or the line's own weight, 3 for device names like "mouse"),
# a word one typo away 1 less. Each word counts once per topic; ties go
# to the earlier catalog line.
match_topic() {
  keyword_lines | /usr/bin/awk -F '\t' -v text="$1" '
    function stem(x) {
      if (length(x) > 5 && x ~ /ing$/) return substr(x, 1, length(x) - 3)
      if (length(x) > 4 && x ~ /ed$/)  return substr(x, 1, length(x) - 2)
      if (length(x) > 3 && x ~ /s$/ && x !~ /ss$/) return substr(x, 1, length(x) - 1)
      return x
    }
    function lev(a, b,   la, lb, i, j, c, x, y, z) {
      la = length(a); lb = length(b)
      if (la - lb > 1 || lb - la > 1) return 9
      delete d
      for (j = 0; j <= lb; j++) d[0, j] = j
      for (i = 1; i <= la; i++) {
        d[i, 0] = i
        for (j = 1; j <= lb; j++) {
          c = (substr(a, i, 1) == substr(b, j, 1)) ? 0 : 1
          x = d[i-1, j] + 1; y = d[i, j-1] + 1; z = d[i-1, j-1] + c
          d[i, j] = (x < y) ? ((x < z) ? x : z) : ((y < z) ? y : z)
        }
      }
      return d[la, lb]
    }
    BEGIN {
      n = split(text, w, " ")
      for (i = 1; i <= n; i++) {
        have[w[i]] = 1; have[stem(w[i])] = 1
        if (i < n) have[w[i] " " w[i+1]] = 1
        if (i < n - 1) have[w[i] " " w[i+1] " " w[i+2]] = 1
      }
    }
    /^#/ || NF < 2 { next }
    {
      t = $1; p = $2; got = 0
      wt = ($3 ~ /^[0-9]+$/) ? $3 + 0 : (index(t, " ") ? 3 : 2)
      if (t in have || stem(t) in have) got = wt
      else if (length(t) >= 5 && index(t, " ") == 0)
        for (i = 1; i <= n; i++) if (length(w[i]) >= 4 && lev(w[i], t) == 1) { got = wt - 1; break }
      k = p SUBSEP stem(t)
      if (got && !(k in used)) { used[k] = 1; s[p] += got; if (!(p in first)) first[p] = NR }
    }
    END {
      for (p in s) if (s[p] > b || (s[p] == b && first[p] < f)) { b = s[p]; f = first[p]; best = p }
      if (best != "") print best
    }'
}

# match_app <normalized text> - an app named in the text: "ss:<index>" for
# one on the Self Service list, else "path:<app>" for an installed app
match_app() {
  local text=" $1 " i w name p
  local skip='(microsoft|google|apple|adobe|desktop|client|studio|player|helper|setup|update|updater|tool|tools|monitor|center|settings|system|capture|image|book|utility|assistant|info|display|screen|sound|audio|camera|printer|print|mail)'
  for (( i = 0; i < SS_COUNT; i++ )); do
    [[ -d "$(ss "$i" Path)" ]] || continue
    name="$(norm_text "$(ss "$i" Name)")"
    [[ "$text" == *" $name "* ]] && { print -r -- "ss:$i"; return; }
    for w in ${=name}; do
      (( ${#w} >= 4 )) && [[ "$w" != ${~skip} && "$text" == *" $w "* ]] && { print -r -- "ss:$i"; return; }
    done
  done
  for p in /Applications/*.app(N) /Applications/*/*.app(N) /System/Applications/*.app(N); do
    name="$(norm_text "${${p:t}%.app}")"
    [[ -n "$name" && "$text" == *" $name "* ]] && { print -r -- "path:$p"; return; }
    for w in ${=name}; do
      (( ${#w} >= 4 )) && [[ "$w" != ${~skip} && "$text" == *" $w "* ]] && { print -r -- "path:$p"; return; }
    done
  done
}

# typed_issue <app index, or -3 for none yet> <title> - the user types the
# problem; A.S.H. matches it to a topic (and an app, if one is named) and
# climbs that fix ladder. 2 = back, 20 = it needs to know which app.
typed_issue() {
  local app="$1" title="$2" text norm topic="" ref="" sym
  PICK_HEIGHT=300
  text="$(pick_text --message "**Tell me what's wrong, in your own words.**<br><br>For example: *my mouse stopped working*, *wifi keeps dropping* or *Teams won't open*.")" || return 2
  text="${text//[[:cntrl:]]/ }"; text="${text[1,300]}"
  [[ -n "${text// /}" ]] || return 2
  norm="$(norm_text "$text")"
  topic="$(match_topic "$norm")"
  if (( app == -3 )); then
    ref="$(match_app "$norm")"
    case "$ref" in
      ss:*)   app="${ref#ss:}"; title="$(ss "$app" Name)"; PICK_ICON="$(ss "$app" Path)" ;;
      path:*) browse_set "${ref#path:}" && { app=-2; title="$BROWSE_NAME"; PICK_ICON="$BROWSE_PATH"; } ;;
    esac
  fi
  log "Self Service: typed \"$(mask_text "$text")\": topic ${topic:-none}${ref:+, app ${ref#*:}}"
  ISSUE_TYPED="$(mask_text "$text")" ISSUE_TOPIC="${topic:-unmatched}"

  if (( app >= 0 || app == -2 )); then
    case "$topic" in
      AV)      sym=CamMic ;;
      Slow)    sym=Slow ;;
      SignIn)  sym=SignIn ;;
      Screen)  sym=Screen ;;
      Updates) sym=NeedsUpdate ;;
      *)       sym=WontOpen ;;
    esac
    ladder "$app" "$title" "$text" $(symptom_steps "$app" "$sym")
    return 0
  fi

  title="this Mac"; PICK_ICON="SF=desktopcomputer,colour=#61D1CB"
  case "$topic" in
    Bluetooth) ladder -1 "$title" "$text" Bluetooth ;;
    Network)   ladder -1 "$title" "$text" Network ;;
    Printing)  ladder -1 "$title" "$text" Printing ;;
    AV)        ladder -1 "$title" "$text" AudioVideo ;;
    Display)   ladder -1 "$title" "$text" Displays ;;
    Battery)   ladder -1 "$title" "$text" Battery ;;
    Storage)   ladder -1 "$title" "$text" Storage ;;
    Updates)   ladder -1 "$title" "$text" SoftwareUpdate ;;
    Slow)
      issue_start selfservice "$title" "" "$text"
      if do_magic_reboot; then issue_step MagicReboot restarted; issue_end restarted MagicReboot false
      else issue_step MagicReboot declined; issue_end cancelled "" false; fi ;;
    WontOpen|Screen)
      ISSUE_TYPED="" ISSUE_TOPIC=""
      return 20 ;;
    SignIn)
      GIVEUP_MSG="**Passwords and sign-in problems need ${TEAM_NAME}.**"
      give_up -1 "$title" "$text" ;;
    *)
      GIVEUP_MSG="**I'm not sure how to fix that one.**"
      give_up -1 "$title" "$text" ;;
  esac
  return 0
}

# scan_mac - W.R.E.N.C.H. for the whole Mac, for the user: Watch (check
# every required app and the Mac basics), Repair what's broken, Check it
# again, Heal what passes, and hand the rest to IT. Only what needs
# attention is listed. Returns 10 if the user wants to report an app.
scan_mac() {
  local all=() ids=() titles=() probs=() k t p n total rc frc fixed=0 left=() needs=() hints=() msg restart_due="" i
  local CARD_PAD=0 offline_note="" recheck="" late_fixed=() late_left=()
  # The connection first: once it's fixed, the apps can be fixed fully
  all=(mac:Internet)
  for (( i = 0; i < APP_COUNT; i++ )); do all+=("app:$i"); done
  for p in Disk Restart Updates Printing; do all+=("mac:$p"); done
  total=${#all}

  # Watch: every check behind a progress bar; keep only the problems
  PICK_ICON="SF=stethoscope,colour=#61D1CB"
  progress_open "Checking your Mac..." "Starting"
  for k in "${all[@]}"; do
    case "$k" in
      app:*) t="$(app "${k#app:}" Name "App $(( ${k#app:} + 1 ))")"; progress_say "progresstext: Checking ${t}"; p="$(app_problems "${k#app:}")" ;;
      mac:*) t="$(mac_label "${k#mac:}")"; progress_say "progresstext: Checking ${t}"; p="$(mac_check "${k#mac:}")" ;;
    esac
    [[ -n "$p" ]] && { ids+=("$k"); titles+=("$t"); probs+=("$p"); }
  done
  progress_close
  n=${#ids}
  log "Self Service scan: $n of $total need attention${OFFLINE:+ (offline: ${OFFLINE})}"
  [[ -n "$OFFLINE" ]] && { offline_note="<br><br>This Mac is offline, so I'll skip what needs the internet and fix the rest."; CARD_PAD=40; }

  if (( n == 0 )); then
    CARD_HEIGHT=$(( 290 + CARD_PAD )) result_card ok "**Everything looks good.**<br><br>All ${total} checks passed. If an app is still acting up, click **Report an app**.${offline_note}" \
      --button1text "Done" --button2text "Report an app"
    (( $? == 2 )) && return 10
    return 0
  fi

  CARD_EXTRA=()
  card_open "**I found ${n} thing$( (( n > 1 )) && print s) to fix.**<br><br>The other $(( total - n )) checks passed. Click **Fix them** and I'll take care of what I can, then check again.${offline_note}" \
    "Fix them" "Report an app" "${titles[@]}"
  for (( k = 1; k <= n; k++ )); do card_item $(( k - 1 )) fail "${probs[k]}"; done
  card_wait; rc=$?
  (( rc == 2 )) && return 10
  (( rc == 0 )) || { log "Self Service scan: closed"; return 0; }

  # Repair, re-check, heal: the same list, updated as each one is done
  ISSUE_SOURCE="selfservice-scan" SS_ALL_APPS=1
  [[ "${probs[(r)Not restarted*]}" == Not* ]] && is_on "$MAGIC_REBOOT" && restart_due=1
  [[ -n "$restart_due" ]] && CARD_EXTRA=(--infobuttontext "Magic reboot")
  CARD_PAD=0
  card_open "**Fixing...**<br><br>Keep working, I'll let you know." "Done" "Get help" "${titles[@]}"
  for (( k = 1; k <= n; k++ )); do
    card_item $(( k - 1 )) wait "Fixing"
    frc=0
    case "${ids[k]}" in
      app:*)
        heal_app "${ids[k]#app:}"      # its own ladder and issue log entry
        p="$(app_problems "${ids[k]#app:}")" ;;
      mac:*)
        issue_start "$ISSUE_SOURCE" "${titles[k]}" "" "${probs[k]}"
        MAC_HINT=""
        mac_fix "${ids[k]#mac:}"; frc=$?
        if (( frc == 3 )); then
          issue_step "${ids[k]#mac:}" needs_user; issue_end needs_user "" false
        else
          p="$(mac_check "${ids[k]#mac:}")"
          if [[ -z "$p" ]]; then issue_step "${ids[k]#mac:}" fixed; issue_end fixed "${ids[k]#mac:}" false
          else issue_step "${ids[k]#mac:}" no_change; issue_end still_broken "" false; fi
          # Back online: the rest of the list gets the full fix
          if [[ "${ids[k]}" == mac:Internet && -z "$p" ]]; then
            net_check; queue_send
            [[ -n "$NO_INTERNET" ]] || recheck=1
          fi
        fi ;;
    esac
    if (( frc == 3 )); then
      card_item $(( k - 1 )) pending "$MAC_HINT"; needs+=("${titles[k]}"); hints+=("$MAC_HINT")
    elif [[ -z "$p" ]]; then
      card_item $(( k - 1 )) success "Fixed"; (( fixed++ ))
      stat_bump SelfService "${titles[k]}" "Scan$k"
    else
      card_item $(( k - 1 )) fail "Still broken"; left+=("${titles[k]}: ${p}")
    fi
  done
  # Back online mid-scan: an app that passed only because its internet
  # checks were skipped gets those checks, and a fix, now
  if [[ -n "$recheck" ]]; then
    for (( i = 0; i < APP_COUNT; i++ )); do
      (( ${ids[(Ie)app:$i]} )) && continue
      app_needs_net "$i" || continue
      p="$(app_problems "$i")"; [[ -n "$p" ]] || continue
      t="$(app "$i" Name "App $(( i + 1 ))")"
      log "Self Service scan: back online, ${t} needs attention (${p})"
      progress_say "message: **Back online.** Checking ${t} too..."
      heal_app "$i"
      p="$(app_problems "$i")"
      if [[ -z "$p" ]]; then
        late_fixed+=("$t"); stat_bump SelfService "$t" "Late$i"
      else
        late_left+=("$t"); left+=("${t}: ${p}")
      fi
    done
  fi
  (( fixed )) && [[ -z "$DRY_RUN" && -z "$NO_JAMF" && -x "$JAMF_BINARY" ]] && "$JAMF_BINARY" recon >/dev/null 2>&1

  # The list's own items count toward "x of n"; apps checked once back
  # online aren't rows on the card, so they get their own sentence
  if (( ${#left} > ${#late_left} )); then
    msg="**I fixed ${fixed} of ${n}.**"
  elif (( ${#needs} )); then
    msg="**Almost done.** ${(j:. :)hints}."
  elif (( ${#late_left} )); then
    msg="**I fixed what was on the list.**"
  else
    msg="**All fixed.** Thanks for checking."
  fi
  (( ${#late_fixed} )) && msg+="<br><br>Once you were back online I also fixed ${(j:, :)late_fixed}."
  (( ${#late_left} )) && msg+="<br><br>Once you were back online I found ${(j:, :)late_left} broken too, and couldn't fix $( (( ${#late_left} > 1 )) && print them || print it)."
  if (( ${#left} )); then
    if has_help; then msg+=" Click **Get help** to send ${TEAM_NAME} what's still broken."; else msg+=" ${TEAM_NAME} can take it from here.$(support_line)"; fi
  fi
  [[ -n "$restart_due" ]] && msg+="<br><br>Your Mac hasn't restarted in a while: click **Magic reboot** when you're ready."
  progress_say "message: ${msg}"
  card_wait $(( ${#left} > 0 )); rc=$?
  CARD_EXTRA=()
  if (( rc == 2 )) && (( ${#left} )); then
    get_help "this Mac" "Scan found: ${(j:; :)left}" "the automatic repairs"
  elif (( rc == 3 )); then
    do_magic_reboot
  fi
  return 0
}

# step_ok <app index> <step> - can this step run for this app?
step_ok() {
  local app="$1" bid="" app_path="" trig=""
  if (( app >= 0 )); then
    bid="$(ss "$app" BundleID)"; app_path="$(ss "$app" Path)"; trig="$(ss "$app" InstallTrigger)"
  elif (( app == -2 )); then
    bid="$BROWSE_BID"; app_path="$BROWSE_PATH"
    [[ -n "$BROWSE_TRUSTED" ]] && trig="$(app_trigger "$bid")"
  fi
  case "$2" in
    Relaunch)                                 [[ -d "$app_path" ]] ;;
    ClearCache)                               (( app >= 0 )) && [[ "$(ss "$app" CachePaths 0)" != 0 ]] ;;
    ClearCacheCookies|PrivacyCheck|ScreenSharing) [[ -n "$bid" ]] ;;
    Update)                                   [[ -z "$NO_INTERNET" ]] && [[ -e "$app_path/Contents/_MASReceipt/receipt" || ( -n "$trig" && -z "$NO_JAMF" ) ]] ;;
    *)                                        return 0 ;;
  esac
}

# symptom_steps <app index> <symptom> - the fix ladder, quickest first. The
# app's own custom fixes come before the last resort, update or reinstall.
symptom_steps() {
  local app="$1" cache=ClearCacheCookies steps=() out=() s n i
  step_ok "$app" ClearCache && cache=ClearCache
  case "$2" in
    WontOpen|Slow) steps=(Relaunch "$cache") ;;
    SignIn)        steps=("$cache" Relaunch) ;;
    CamMic)        steps=(PrivacyCheck AudioVideo Relaunch) ;;
    Screen)        steps=(ScreenSharing Relaunch) ;;
  esac
  if (( app >= 0 )) && [[ "$2" != NeedsUpdate ]]; then
    n="$(ss "$app" CustomFixes 0)"; [[ "$n" =~ ^[0-9]+$ ]] || n=0
    for (( i = 0; i < n; i++ )); do steps+=("custom:$i"); done
  fi
  steps+=(Update)
  for s in "${steps[@]}"; do step_ok "$app" "$s" && out+=("$s"); done
  print -r -- "${out[@]}"
}

# ladder <app index> <title> <symptom> <step>... - W.R.E.N.C.H. for one
# reported problem: run a step, ask if it worked, and climb until it does.
# What fixed it before goes first. Out of steps: hand it to IT.
ladder() {
  local app="$1" title="$2" symptom="$3" step label rc tried=() ask bid="" app_path="" ver=""
  shift 3
  if (( app >= 0 )); then bid="$(ss "$app" BundleID)"; app_path="$(ss "$app" Path)"
  elif (( app == -2 )); then bid="$BROWSE_BID"; app_path="$BROWSE_PATH"; fi
  [[ -n "$app_path" ]] && ver="$(/usr/bin/defaults read "$app_path/Contents/Info" CFBundleShortVersionString 2>/dev/null)"
  ask="Is ${title} working now?"
  (( app == -1 )) && ask="Is it working now?"
  issue_start selfservice "$title" "$bid" "$symptom" "$ver"
  (( $# )) || [[ -z "$OFFLINE" ]] \
    || GIVEUP_MSG="**That fix needs a connection this Mac doesn't have right now.**<br><br>Try again once you're back online."

  for step in $(best_first "$title" "$@"); do
    label="$(step_label "$app" "$step")"
    progress_open "Working on ${title}..." "$label"
    if ! run_fix "$app" "$step"; then
      progress_close
      log "Self Service: ${title}: ${step} failed"
      issue_step "$step" failed
      continue
    fi
    progress_close
    tried+=("$label")
    PICK_HEIGHT=300
    pick --message "${FIX_MSG}<br><br>**${ask}**" --button1text "Yes, it works" --button2text "Still broken" >/dev/null
    rc=$?
    if (( rc == 0 )); then
      log "Self Service: ${title}: ${step} fixed it"
      issue_step "$step" fixed
      issue_end fixed "$step" true
      stat_bump SelfService "$title" "App${app}"
      result_card ok "**Glad it's working.**<br><br>I've noted that \"${label}\" fixed it, so I'll try that first next time." --button1text "Done"
      return 0
    elif (( rc == 2 )); then
      log "Self Service: ${title}: ${step} didn't help"
      issue_step "$step" no_change
    else
      log "Self Service: closed"
      issue_step "$step" no_answer
      issue_end cancelled "" false
      return 0
    fi
  done
  give_up "$app" "$title" "$symptom" "${tried[@]}"
}

# give_up <app index> <title> <symptom> [step tried...] - out of fixes:
# Get help sends everything tried, so the user doesn't explain it twice
give_up() {
  local app="$1" title="$2" symptom="$3" msg rc btn=()
  shift 3
  (( ${#ISSUE} )) || issue_start selfservice "$title" "" "$symptom"
  if (( $# )); then
    msg="**I couldn't fix ${title}.**<br><br>I tried:<br>- ${(pj:<br>- :)@}"
  else
    msg="${GIVEUP_MSG:-**I don't have an automatic fix for that.**}"
  fi
  GIVEUP_MSG=""
  if has_help; then
    if [[ -n "$NO_INTERNET" ]]; then
      msg+="<br><br>Click **Get help** and I'll send ${TEAM_NAME} all of this as soon as this Mac is back online."
    else
      msg+="<br><br>Click **Get help** and ${TEAM_NAME} gets all of this, so you won't have to explain it again."
    fi
    btn=(--button1text "Get help" --button2text "Close")
  else
    msg+="$(support_line)"
    btn=(--button1text "Close")
  fi
  is_on "$MAGIC_REBOOT" && btn+=(--infobuttontext "Magic reboot")
  CARD_HEIGHT=$(( 300 + 24 * $# )) result_card fail "$msg" "${btn[@]}"; rc=$?
  if (( rc == 0 )) && has_help; then
    get_help "$title" "$symptom" "$@"
    issue_end escalated "" false
  elif (( rc == 3 )); then
    issue_end still_broken "" false
    do_magic_reboot
  else
    issue_end still_broken "" false
  fi
}

self_service() {
  local names=() idx=() i app sel rc title info=() symptoms=() slabels=() sym s steps=()
  if ! { [[ -n "$CONSOLE_UID" ]] && [[ -x "$SW_DIALOG" ]]; } || [[ "$CONSOLE_USER" == (|root|loginwindow|_mbsetupuser) ]]; then
    log "Self Service: nobody logged in or swiftDialog missing"; return 1
  fi
  NOTIFY=true   # the user asked: show results even if automatic pop-ups are off

  # Start with a scan of the whole Mac; "Report an app" goes on to the picker
  if is_on "$SS_SCAN"; then
    scan_mac; (( $? == 10 )) || return 0
  fi

  is_on "$BROWSE_ON" && info=(--infobuttontext "Browse...")
  for (( i = 0; i < SS_COUNT; i++ )); do
    [[ -d "$(ss "$i" Path)" ]] || continue
    names+=("$(csv_safe "$(ss "$i" Name "App $((i + 1))")")"); idx+=("$i")
  done
  names+=("This Mac" "Something else: type it"); idx+=(-1 -3)

  while true; do
    PICK_ICON="" PICK_HEIGHT=$(( 230 + 28 * ${#names} ))
    sel="$(pick --message "**Which app is giving you trouble?**<br><br>Pick one and tell me what's wrong.$(is_on "$BROWSE_ON" && print -r -- " Not listed? Click **Browse** to find it.")" \
      --selecttitle "App",radio --selectvalues "${(j:,:)names}" --selectdefault "${names[1]}" \
      --button1text "Next" --button2text "Cancel" "${info[@]}")"; rc=$?
    if (( rc == 3 )) && is_on "$BROWSE_ON"; then
      browse_app || continue
      app=-2; title="$BROWSE_NAME"; PICK_ICON="$BROWSE_PATH"
    else
      (( rc == 0 )) && [[ "$sel" =~ ^[0-9]+$ ]] && (( sel < ${#names} )) || { log "Self Service: closed"; return 0; }
      app="${idx[$((sel + 1))]}"
      if (( app == -3 )); then
        PICK_ICON=""
        typed_issue -3 ""; rc=$?
        (( rc == 0 )) && return 0
        (( rc == 20 )) && log "Self Service: typed problem needs an app; back to the list"
        continue
      fi
      if (( app >= 0 )); then title="$(ss "$app" Name)"; PICK_ICON="$(ss "$app" Path)"
      else title="this Mac"; PICK_ICON="SF=desktopcomputer,colour=#61D1CB"; fi
    fi

    if (( app == -1 )); then
      symptoms=(Sound Network Printing MacPrivacy)
      is_on "$SS_SCAN" && symptoms+=(Scan)
      is_on "$MAGIC_REBOOT" && symptoms+=(MagicReboot)
    else
      symptoms=(WontOpen Slow SignIn CamMic Screen NeedsUpdate)
    fi
    symptoms+=(Other)
    slabels=()
    for s in "${symptoms[@]}"; do slabels+=("$(symptom_label "$s")"); done

    PICK_HEIGHT=$(( 260 + 28 * ${#slabels} ))
    sel="$(pick --message "**What's going on with ${title}?**<br><br>I'll try the fixes one at a time, quickest first, and check with you after each one." \
      --selecttitle "Problem",radio --selectvalues "${(j:,:)slabels}" --selectdefault "${slabels[1]}" \
      --button1text "Fix it" --button2text "Back")"; rc=$?
    (( rc == 2 )) && continue
    (( rc == 0 )) && [[ "$sel" =~ ^[0-9]+$ ]] && (( sel < ${#slabels} )) || { log "Self Service: closed"; return 0; }
    if [[ "${symptoms[$((sel + 1))]}" == Other ]]; then
      typed_issue "$app" "$title"; rc=$?
      (( rc == 2 )) && continue   # Back: the app list again
      return 0
    fi
    break
  done

  sym="${symptoms[$((sel + 1))]}"
  log "Self Service: ${CONSOLE_USER} reported ${title}: $(symptom_label "$sym")"
  case "$sym" in
    Scan)        scan_mac ;;
    MagicReboot) do_magic_reboot ;;
    MacPrivacy)
      run_fix -1 MacPrivacy
      result_card ok "$FIX_MSG" --button1text "Done" ;;
    Other)       ;;   # handled in the loop above
    Sound)       ladder -1 "$title" "$(symptom_label Sound)" AudioVideo ;;
    Network)     ladder -1 "$title" "$(symptom_label Network)" Network ;;
    Printing)    ladder -1 "$title" "$(symptom_label Printing)" Printing ;;
    *)
      steps=($(symptom_steps "$app" "$sym"))
      ladder "$app" "$title" "$(symptom_label "$sym")" "${steps[@]}" ;;
  esac
  return 0
}

################################################################################
# Main
################################################################################

if [[ $EUID -ne 0 && -z "$DRY_RUN" ]]; then
  print -r -- "Run as root (Jamf policies do), or pass dryrun as \$4."
  exit 1
fi
[[ -z "$DRY_RUN" ]] && { : >> "$LOG_FILE"; /bin/chmod 600 "$LOG_FILE"; } 2>/dev/null

# Online? Then send what an offline run queued, and keep the icon local
net_check
queue_send
persona_icon

if [[ -n "$SELF_SERVICE" ]]; then
  if ! is_on "$APP_REPORTS_SELF_SERVICE"; then
    log "Self Service troubleshooter is off: set APP_REPORTS_SELF_SERVICE (or AppReportsSelfService in the profile) to on"
    exit 0
  fi
  log "A.S.H. $ASH_VERSION: Self Service troubleshooter opened as $PERSONA_NAME"
  self_service
  exit $?
fi

log "A.S.H. $ASH_VERSION: checking $APP_COUNT required app(s) from the $APPS_FROM list as $PERSONA_NAME${OFFLINE:+ (offline: ${OFFLINE})}"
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

[[ -z "$DRY_RUN" && -z "$NO_JAMF" && -x "$JAMF_BINARY" ]] && "$JAMF_BINARY" recon >/dev/null 2>&1
exit $result
