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
# AgentSelfHealLastRun.sh - Extension Attribute (Data Type: Date)
#
# When Agent Self-Heal last finished a run on this Mac. Blank = never.
#
# Smart group:  AgentSelfHeal Last Run  more than x days ago  3
#               = the self-heal policy has quietly stopped running here
#               (scope fell off, Jamf check-in broken, script failing early).
################################################################################

export PATH=/usr/bin:/bin:/usr/sbin:/sbin
STATE_PLIST="/Library/Management/AgentSelfHeal/state.plist"

last="$(/usr/bin/defaults read "$STATE_PLIST" _LastRun 2>/dev/null)"
if [[ "$last" =~ ^[0-9]+$ ]] && (( last > 0 )); then
  print -r -- "<result>$(/bin/date -r "$last" '+%Y-%m-%d %H:%M:%S')</result>"
else
  print -r -- "<result></result>"
fi
