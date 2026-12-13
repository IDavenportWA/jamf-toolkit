#!/bin/zsh --no-rcs

###
#
#                    Author : Isaac Davenport
#                   Created : 12-13-2026
#             Last Modified : 12-13-2026
#                   Version : 1.1
#               Tested with : macOS 27.2
#
#   1.0: Initial version. Reads the same RequiredApps profile as
#        Scripts/AgentSelfHeal.
#   1.1: Reports OVERDUE past the compliance deadline; timeouts on checks.
#
###

################################################################################
# ASHhealth.sh - Extension Attribute
#
# Reports whether every required app (EDR, VPN, DLP...) is actually doing its
# job on this Mac, not just whether a package was once installed:
#   installed -> running -> each configured check -> minimum version
#
# Results:
#   Healthy (4 apps)
#   Unhealthy: Zscaler (not connected, day 3 of 14)
#   Unhealthy OVERDUE: Zscaler (not connected, day 16 of 14)
#
# Smart groups:  ASHhealth like Unhealthy  = the self-heal queue
#                ASHhealth like OVERDUE  = out of compliance
# Use "like Unhealthy", not "not like Healthy": Jamf's like is a
# case-insensitive substring match, and "Unhealthy" contains "healthy".
#
# The required apps come from the com.github.idavenportwa.agentselfheal
# profile (see Scripts/AgentSelfHeal). The block between the "shared" markers
# is copied from AgentSelfHeal.sh, and CI fails if the two drift apart.
################################################################################

setopt pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
autoload -Uz is-at-least

DOMAIN="com.github.idavenportwa.agentselfheal"
STATE_PLIST="/Library/Management/AgentSelfHeal/state.plist"
NOW="$(date +%s)"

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

################################################################################
# Report
################################################################################

broken=()
overdue=""
for (( i = 0; i < APP_COUNT; i++ )); do
  problems="$(app_problems "$i")"
  [[ -z "$problems" ]] && continue
  since="$(/usr/bin/defaults read "$STATE_PLIST" "$(app_id "$i").BrokenSince" 2>/dev/null)"
  [[ "$since" =~ ^[0-9]+$ ]] && (( since > 0 )) || since=$NOW
  day=$(( (NOW - since) / 86400 + 1 ))
  limit="$(app_limit "$i")"
  (( limit > 0 && day > limit )) && overdue=" OVERDUE"
  broken+=("$(app "$i" Name "App $((i + 1))") ($problems, day $day of $limit)")
done

if (( ${#broken} == 0 )); then
  print -r -- "<result>Healthy ($APP_COUNT apps)</result>"
else
  print -r -- "<result>Unhealthy${overdue}: ${(j:; :)broken}</result>"
fi
exit 0
