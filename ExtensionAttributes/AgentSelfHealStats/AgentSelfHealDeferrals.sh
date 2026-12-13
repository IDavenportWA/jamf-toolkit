#!/bin/zsh --no-rcs

###
#
#                    Author : Isaac Davenport
#                   Created : 12-13-2026
#             Last Modified : 12-13-2026
#                   Version : 1.0
#               Tested with : macOS 27.2
#
#   1.0: Initial version. Reads the stats Scripts/AgentSelfHeal (1.2+)
#        keeps in its state file.
#
###

################################################################################
# AgentSelfHealDeferrals.sh - Extension Attribute (Data Type: String)
#
# How often the user pressed "Later" on a reinstall prompt this month, and
# for which apps, most-deferred first.
#
# Results:
#   0 this month
#   4 this month: Microsoft Teams 3, Zoom 1
#
# Smart group:  AgentSelfHeal Deferrals  not like  0 this month
#               = users to talk to before their deferrals run out.
################################################################################

export PATH=/usr/bin:/bin:/usr/sbin:/sbin
STATE_PLIST="/Library/Management/AgentSelfHeal/state.plist"
month="$(/bin/date +%Y-%m)"
total=0
parts=()

if [[ -f "$STATE_PLIST" ]]; then
  while IFS=$'\t' read -r n app; do
    [[ "$n" =~ ^[0-9]+$ ]] || continue
    (( total += n ))
    parts+=("${app} ${n}")
  done < <(/usr/bin/plutil -convert json -o - "$STATE_PLIST" 2>/dev/null \
      | /usr/bin/grep -oE "\"_Deferred\\.${month}\\.[^\"]*\":[0-9]+" \
      | /usr/bin/sed -E "s/^\"_Deferred\\.${month}\\.(.*)\":([0-9]+)\$/\\2	\\1/" \
      | /usr/bin/sort -t $'\t' -k1,1nr -k2)
fi

if (( total == 0 )); then
  print -r -- "<result>0 this month</result>"
else
  print -r -- "<result>${total} this month: ${(j:, :)parts}</result>"
fi
