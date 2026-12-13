#!/bin/bash

###
#
#                    Author : Isaac Davenport
#                   Created : 09-03-2025
#             Last Modified : 12-13-2026
#                   Version : 1.7
#               Tested with : macOS 26.5.2
#
#   1.5: swiftDialog now self-installs/updates from GitHub (Team ID verified)
#        instead of relying on the Jamf policy package. The check only runs
#        when a dialog will actually be shown (uptime >= 7 days), so machines
#        under the threshold never touch the GitHub API.
#   1.6: Dialog icon is now Jamf parameter $4 rather than a hardcoded
#        organisation-specific jamfcloud branding URL, with a generic SF
#        Symbol fallback so the script runs unmodified anywhere.
#   1.7: Review fixes. Quitting or killing a dialog can no longer skip a
#        forced restart (only Defer defers). Follow-up notices run as the
#        user and time out, so a policy can't hang on an unanswered alert.
#        Restarts ask apps to quit first, then force after 2 minutes.
#        Only this script's own dialogs are closed at start, not every
#        swiftDialog window. swiftDialog installs also require spctl
#        "accepted", not just a matching Team ID.
#
#   Jamf parameters:
#     $4  (optional) dialog icon - a branding-image URL, file path, or
#         SF Symbol spec. Defaults to a system restart glyph.
#
###

###############################################################################
# Configuration
###############################################################################

# Dialog icon. Pass a Jamf parameter ($4) to point at your own branding image,
# e.g. https://<your-instance>.jamfcloud.com/api/v1/branding-images/download/<id>
# Falls back to a generic system icon so this runs anywhere without edits.
DIALOG_ICON="${4:-SF=arrow.clockwise.circle.fill,colour=blue}"

###############################################################################
# swiftDialog install / update
###############################################################################

SW_DIALOG="/usr/local/bin/dialog"
DIALOG_RELEASES_API="https://api.github.com/repos/swiftDialog/swiftDialog/releases/latest"
EXPECTED_DIALOG_TEAM_ID="PWA5E9TQ59"

logMe () {
    echo "$(/bin/date '+%Y-%m-%d %H:%M:%S'): ${1}"
}

install_dialog () {
    # Downloads and installs the latest swiftDialog PKG from GitHub,
    # verifying the Apple Developer Team ID before install.
    # Returns 0 on success, 1 on failure.

    logMe "Installing/updating swiftDialog..."

    local dialogURL
    dialogURL=$(curl -L --silent --fail "${DIALOG_RELEASES_API}" \
        | awk -F '"' "/browser_download_url/ && /pkg\"/ { print \$4; exit }")

    if [[ -z "${dialogURL}" ]]; then
        logMe "ERROR: Could not determine swiftDialog download URL (no network or GitHub API unavailable)."
        return 1
    fi

    local workDirectory tempDirectory
    workDirectory=$( basename "$0" )
    tempDirectory=$( mktemp -d "/private/tmp/${workDirectory}.XXXXXX" )

    if ! curl --location --silent --fail "${dialogURL}" -o "${tempDirectory}/Dialog.pkg"; then
        logMe "ERROR: Failed to download swiftDialog PKG from ${dialogURL}"
        /bin/rm -rf "${tempDirectory}"
        return 1
    fi

    local spctlOut teamID
    spctlOut=$(spctl -a -vv -t install "${tempDirectory}/Dialog.pkg" 2>&1)
    teamID=$(awk '/origin=/ {print $NF }' <<< "${spctlOut}" | tr -d '()')

    if [[ "${spctlOut}" != *": accepted"* ]]; then
        logMe "ERROR: swiftDialog package was not accepted by Gatekeeper. Aborting install."
        /bin/rm -rf "${tempDirectory}"
        return 1
    fi
    if [[ "${teamID}" != "${EXPECTED_DIALOG_TEAM_ID}" ]]; then
        logMe "ERROR: swiftDialog Team ID verification FAILED (expected ${EXPECTED_DIALOG_TEAM_ID}, got '${teamID}'). Aborting install."
        /bin/rm -rf "${tempDirectory}"
        return 1
    fi

    if ! /usr/sbin/installer -pkg "${tempDirectory}/Dialog.pkg" -target / >/dev/null 2>&1; then
        logMe "ERROR: swiftDialog installer failed."
        /bin/rm -rf "${tempDirectory}"
        return 1
    fi

    /bin/rm -rf "${tempDirectory}"

    if [[ ! -x "${SW_DIALOG}" ]]; then
        logMe "ERROR: swiftDialog install completed but binary not found at ${SW_DIALOG}"
        return 1
    fi

    logMe "swiftDialog installed: version $("${SW_DIALOG}" --version 2>/dev/null)"
    return 0
}

get_latest_dialog_version () {
    # Echoes the latest release tag (e.g. "2.5.5"), empty on failure
    curl -L --silent --fail "${DIALOG_RELEASES_API}" \
        | awk -F '"' '/"tag_name"/ { print $4; exit }' \
        | sed 's/^v//'
}

check_swift_dialog () {
    # Ensures swiftDialog is present and up to date with the latest GitHub release.
    # - Missing + install fails  -> hard fail (dialogs are required)
    # - Present but outdated + update fails (e.g. offline) -> continue with existing version
    logMe "Ensuring swiftDialog is installed and current..."

    local latest_ver installed_ver
    latest_ver=$(get_latest_dialog_version)

    if [[ ! -x "${SW_DIALOG}" ]]; then
        logMe "swiftDialog not found at ${SW_DIALOG}; installing latest..."
        if ! install_dialog; then
            logMe "ERROR: swiftDialog is required but could not be installed."
            exit 1
        fi
        return 0
    fi

    installed_ver=$("${SW_DIALOG}" --version 2>/dev/null)
    if [[ -z "${installed_ver}" ]]; then
        logMe "swiftDialog present but version unreadable; reinstalling latest..."
        if ! install_dialog; then
            logMe "ERROR: swiftDialog is required but could not be (re)installed."
            exit 1
        fi
        return 0
    fi

    if [[ -z "${latest_ver}" ]]; then
        logMe "WARNING: Could not query latest swiftDialog release (offline?). Continuing with installed version ${installed_ver}."
        return 0
    fi

    # installed_ver looks like "2.5.5.4802"; latest tag looks like "2.5.5"
    if [[ "${installed_ver}" == "${latest_ver}"* ]]; then
        logMe "swiftDialog is current (version ${installed_ver})"
    else
        logMe "swiftDialog ${installed_ver} is outdated (latest: ${latest_ver}); updating..."
        if ! install_dialog; then
            logMe "WARNING: swiftDialog update failed; continuing with existing version ${installed_ver}."
        fi
    fi
}

###############################################################################
# Helpers
###############################################################################

# Every dialog this script shows carries this command file, so the next run
# can close its own leftover windows without touching other tools' dialogs.
COMMAND_FILE="/var/tmp/RestartMac.dialog"

as_user () {
    launchctl asuser "$USER_ID" sudo -u "$CURRENT_USER" "$@"
}

notice () {
    # notice <title> <message> - a plain alert as the user, gone after 60s
    as_user osascript -e "display dialog \"$2\" with title \"$1\" buttons {\"OK\"} default button \"OK\" giving up after 60" >/dev/null 2>&1
}

restart_mac () {
    # Ask every app to quit (the user can still save), then force the
    # restart if the Mac is still up 2 minutes later.
    as_user osascript -e 'tell application "loginwindow" to «event aevtrrst»' >/dev/null 2>&1
    sleep 120
    logMe "Still running after the graceful restart request; forcing restart."
    shutdown -r now
}

###############################################################################
# Main
###############################################################################

# Close this script's own dialog from an earlier run, if one is still open
pkill -f -- "--commandfile ${COMMAND_FILE}" 2>/dev/null

# Get current user
CURRENT_USER=$(stat -f %Su /dev/console)
USER_ID=$(id -u "$CURRENT_USER")

# 1. Ensure a real console user is logged into the GUI
if [ "$CURRENT_USER" = "loginwindow" ] || [ -z "$CURRENT_USER" ]; then
    echo "No logged-in user. Exiting."
    exit 0
fi

#  2. Ensure the Mac is awake (not sleeping)
# sleep_state="$(pmset -g assertions | grep -i 'PreventUserIdleSystemSleep' | awk '{print $NF}')"
# if [[ "$sleep_state" != "1" ]]; then
#     echo "Machine is likely asleep or not fully awake. Exiting."
#     exit 0
# fi

# Determine current Unix epoch time

current_unix_time="$(date '+%s')"

# This reports the unix epoch time that the kernel was booted
boot_unix_time="$(sysctl -n kern.boottime | awk -F 'sec = |, usec' '{ print $2; exit }')"

# Get uptime in seconds
uptime_seconds="$((current_unix_time - boot_unix_time))"

# Calculate uptime in days
uptime_minutes="$((uptime_seconds / 60))"

uptime_hours="$((uptime_minutes / 60))"

uptime_days="$((uptime_hours / 24))"

# Hardcoded uptime for testing on your own computer.
#uptime_days="13"

# Exit early before touching swiftDialog/GitHub if no dialog will be shown
if [ "$uptime_days" -le 6 ]; then
 echo "Uptime less than or equal to 6 days. Exit."
 exit 0
fi

# A dialog WILL be shown - make sure swiftDialog is installed and current
check_swift_dialog

if [ "$uptime_days" -ge 7 ] && [ "$uptime_days" -le 13 ]; then
 echo "Uptime between 7 and 13 days. Dialog."
 afplay "/System/Library/Sounds/Funk.aiff" & disown
 as_user "$SW_DIALOG" \
 --commandfile "$COMMAND_FILE" \
 --title "Restart required" \
 --message "**${uptime_days} days without a reboot!** \n\nYour Mac needs to restart to stay within compliance. Important security updates may also be installed during the process. Please save your work and press Restart. If you press Defer, you'll be reminded again in 24 hours.\n\nPlease note that if the timer reaches zero, your computer will be automatically restarted. Thank you for your cooperation." \
 --icon "$DIALOG_ICON" \
 --button1text "Restart now" \
 --button2text "Defer" \
 --timer 900 \
 --width 650 --height 320 \
 --messagefont size=13 \
 --position bottomright \
 --moveable \
 --ontop
 dialogResults=$?

elif [ "$uptime_days" -ge 14 ]; then
 echo "Uptime greater than 14 days. Last warning dialog."
 as_user osascript -e "set volume output volume 80"
 afplay "/System/Library/Sounds/Sosumi.aiff" & disown
 sleep 0.2
 afplay "/System/Library/Sounds/Sosumi.aiff" & disown
 sleep 0.4
 afplay "/System/Library/Sounds/Sosumi.aiff" & disown

 # Times out after 5 minutes, so an unattended Mac still gets the countdown
 as_user "$SW_DIALOG" \
 --commandfile "$COMMAND_FILE" \
 --timer 300 \
 --title "Restart required" \
 --message "**${uptime_days} days without a reboot!** \n\nYour Mac needs to restart to stay within compliance. Important security updates may also be installed during the process.\n\n**After pressing I understand, you will have 10 minutes to restart your computer.**" \
 --icon "$DIALOG_ICON" \
 --button1text "I understand" \
 --width 650 --height 265 \
 --messagefont size=13 \
 --hidetimerbar \
 --blurscreen \
 --ontop

 as_user "$SW_DIALOG" \
 --commandfile "$COMMAND_FILE" \
 --title none \
 --message "Your computer will restart when the timer reaches zero. Please save your work now." \
 --button1text "Restart now" \
 --timer 600 \
 --width 320 --height 115 \
 --messagefont size=13 \
 --position bottomright \
 --icon none \
 --ontop
 dialogResults=$?
 # No defer at this tier: quitting or killing the countdown still restarts
 if [ "$dialogResults" != "0" ] && [ "$dialogResults" != "4" ]; then
  echo "Countdown closed early (exit ${dialogResults}); restarting anyway"
  dialogResults=4
 fi
fi

if [ "$dialogResults" = "0" ]; then
 echo "Restart pressed"
 sleep 5
 restart_mac
elif [ "$dialogResults" = "2" ]; then
 echo "Defer pressed"
 afplay "/System/Library/Sounds/Funk.aiff" & disown
 notice "Restart Deferred" "You will be reminded again in 24 hours."
elif [ "$dialogResults" = "4" ]; then
 echo "Timer expired, restarting now"
 afplay "/System/Library/Sounds/Sosumi.aiff" & disown
 notice "Restart Required" "Your Mac will restart soon to stay within compliance and apply the latest patches." &
 sleep 15
 restart_mac
elif [ "$dialogResults" = "10" ]; then
 # 7-13 days: the user quit the prompt (Cmd-Q). Same as Defer, without the notice.
 echo "Prompt quit by the user; treated as Defer"
else
 echo "Dialog exited with ${dialogResults} at ${uptime_days} days: not shown, or killed. No restart."
 exit "$dialogResults"
fi
