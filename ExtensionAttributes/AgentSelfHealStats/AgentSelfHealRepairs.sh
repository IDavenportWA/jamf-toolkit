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
# AgentSelfHealRepairs.sh - Extension Attribute (Data Type: Integer)
#
# How many times Agent Self-Heal fixed a required app on this Mac this
# calendar month, by restart or reinstall, without a ticket.
#
# Fleet total = tickets the automation avoided this month: add the column in
# an Advanced Computer Search, or export it.
# Smart group:  AgentSelfHeal Repairs  more than  4
#               = an app that keeps breaking here; fix the cause, not the agent.
################################################################################

export PATH=/usr/bin:/bin:/usr/sbin:/sbin
STATE_PLIST="/Library/Management/AgentSelfHeal/state.plist"
month="$(/bin/date +%Y-%m)"
total=0

if [[ -f "$STATE_PLIST" ]]; then
  for n in $(/usr/bin/plutil -convert json -o - "$STATE_PLIST" 2>/dev/null \
      | /usr/bin/grep -oE "\"_Repairs\\.${month}\\.[^\"]*\":[0-9]+" \
      | /usr/bin/sed -E 's/.*://'); do
    (( total += n ))
  done
fi
print -r -- "<result>${total}</result>"
