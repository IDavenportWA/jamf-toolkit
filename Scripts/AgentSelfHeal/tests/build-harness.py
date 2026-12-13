#!/usr/bin/env python3
"""Build a test copy of AgentSelfHeal.sh that touches nothing outside a
temp folder.

  build-harness.py <AgentSelfHeal.sh> <test dir>

Writes <test dir>/ash.sh (the whole script, run it like Jamf does) and
<test dir>/lib.sh (everything before Main, to source and call functions).
Every system path points into the test dir, jamf is the stub in stubs/, no
root is needed, and webhooks are written to posted.log instead of sent.
Fails if any pattern is missing, so a change to the script can't quietly
turn a test into a no-op.
"""
import pathlib
import re
import sys

src, test_dir = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]).resolve()
here = pathlib.Path(__file__).resolve().parent
T = str(test_dir)
s = src.read_text()

swaps = [
    # Paths
    ('/Library/Managed Preferences/${DOMAIN}.plist', f'{T}/config.plist'),
    ('LOG_FILE="/var/log/', f'LOG_FILE="{T}/'),
    ('STATE_DIR="/Library/Management/', f'STATE_DIR="{T}/mgmt/'),
    ('/usr/bin/mktemp /var/tmp/', f'/usr/bin/mktemp {T}/'),
    ('JAMF_BINARY="/usr/local/bin/jamf"', f'JAMF_BINARY="{T}/jamf"'),
    # No root: the main gate and the one in net_check
    ('if [[ $EUID -ne 0 && -z "$DRY_RUN" ]]; then', 'if false; then'),
    ('[[ -x "$JAMF_BINARY" && $EUID -eq 0 ]]', '[[ -x "$JAMF_BINARY" ]]'),
    # Webhooks: recorded; they fail while hook_down exists
    ('post_json() {\n',
     'post_json() {\n'
     f'  [[ -f {T}/hook_down ]] && return 1\n'
     f'  print -r -- "POST $1 $2" >> {T}/posted.log; return 0\n'),
    # No real host name
    ('host="$(/usr/sbin/scutil --get ComputerName 2>/dev/null)"', 'host="TEST-MAC"'),
]
for old, new in swaps:
    if old not in s:
        sys.exit(f'build-harness: pattern not found, update the harness: {old[:60]!r}')
    s = s.replace(old, new)

s, n = re.subn(r'serial="\$\(/usr/sbin/ioreg[^\n]*', 'serial="C02TEST00001"', s)
if n != 2:
    sys.exit(f'build-harness: expected 2 serial lookups, found {n}')

main = '################################################################################\n# Main\n'
if s.count(main) != 1:
    sys.exit('build-harness: Main header not found')
head, tail = s.split(main)
stub = f'source "{here}/stubs/ui.zsh"\n\n'

(test_dir / 'ash.sh').write_text(head + stub + main + tail)
(test_dir / 'lib.sh').write_text(head + stub)
