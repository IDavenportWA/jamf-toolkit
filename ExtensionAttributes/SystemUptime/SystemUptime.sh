#!/bin/bash

###################################################################################################
# Script Name:  SystemUptime.sh
# Author:       Isaac Davenport
# Created:      07/09/2026
# Version:      1.1
#
# Purpose:
#   Jamf Pro Extension Attribute (EA) that reports whole days since the last
#   boot. Long uptime is a practical compliance signal on a Mac fleet: staged
#   updates are not applied until a restart, so a machine can report patched
#   while still running the old kernel and frameworks. Pairs with RestartMac,
#   which computes uptime the same way and acts on the same day counts.
#
#   1.1: Returns whole days as an Integer (was the raw `uptime` text, which
#        smart groups cannot compare).
###################################################################################################

boot=$(/usr/sbin/sysctl -n kern.boottime | /usr/bin/awk -F 'sec = |, usec' '{ print $2; exit }')
now=$(/bin/date +%s)

if [[ "$boot" =~ ^[0-9]+$ ]] && (( now >= boot )); then
    echo "<result>$(( (now - boot) / 86400 ))</result>"
else
    echo "<result></result>"
fi
