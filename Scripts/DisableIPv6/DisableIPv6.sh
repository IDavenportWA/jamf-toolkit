#!/bin/bash

###
#
#                    Author : Isaac Davenport
#                   Created : 08-25-2026
#             Last Modified : 08-25-2026
#                   Version : 1.0
#               Tested with : macOS 26.5.2
#
#   1.0: Initial versioned header. Disables IPv6 on every network service
#        on the Mac.
#
###

# Disable IPv6 on all network services on macOS

# Disabled services are listed with a leading "*"; strip it
services=$(networksetup -listallnetworkservices | tail -n +2 | sed 's/^\*//')
failed=0

echo "Disabling IPv6 on:"
echo "$services"
echo

while IFS= read -r service; do
    if [ -n "$service" ]; then
        echo "→ Disabling IPv6 for: $service"
        if ! networksetup -setv6off "$service" 2>/dev/null; then
            echo "   failed: $service"
            failed=1
        fi
    fi
done <<< "$services"

echo
if [ "$failed" -eq 0 ]; then
    echo "IPv6 has been disabled on all network services."
else
    echo "IPv6 could not be disabled on every service (see above)."
    exit 1
fi
