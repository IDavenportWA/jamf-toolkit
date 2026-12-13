# Sourced by the test copy of A.S.H. just before Main (see build-harness.py).
# Replaces what can't run in CI: swiftDialog windows, the real network check
# and network repair, opening apps, and the Mac-wide checks. Everything else,
# the repair logic, state, queue and issue log, is the real code.
#
# In the test dir:
#   offline   present = no internet (internet_ok fails)
#   net_back  present = the Network fix brings the internet back
#   answers   one line per dialog: "<exit code> [selected index]", default 0
#   ui.log    every dialog, card message and list update, for the asserts

ASH_T="${JAMF_BINARY:h}"
CONSOLE_USER="$(/usr/bin/id -un)"
CONSOLE_UID="$(/usr/bin/id -u)"
SW_DIALOG=/usr/bin/true

_ui() { print -r -- "$*" >> "$ASH_T/ui.log"; }
_answer() {
  local a=""
  [[ -s "$ASH_T/answers" ]] && { a="$(/usr/bin/head -1 "$ASH_T/answers")"; /usr/bin/sed -i '' 1d "$ASH_T/answers"; }
  print -r -- "${a:-0}"
}
_flush() { [[ -n "$SS_CMD" && -f "$SS_CMD" ]] && /bin/cat "$SS_CMD" >> "$ASH_T/ui.log"; /bin/rm -f "$SS_CMD"; SS_CMD=""; }

internet_ok() { [[ ! -e "$ASH_T/offline" ]]; }
pause() { :; }

pick() { local a=($(_answer)); _ui "pick icon=${PICK_ICON:-$PERSONA_ICON}: $*"; print -r -- "${a[2]}"; return ${a[1]}; }
run_dialog() { _ui "dialog: $*"; return 0; }
progress_open() { SS_CMD="$ASH_T/cmd.$RANDOM"; : > "$SS_CMD"; _ui "progress: $1"; }
progress_close() { _flush; }
progress_done() { _ui "done: $*"; _flush; }
card_open() { local m="$1"; shift 3; SS_CMD="$ASH_T/cmd.$RANDOM"; : > "$SS_CMD"; _ui "card: $m | items: ${(j:; :)@}"; }
card_wait() { local a=($(_answer)); _flush; return ${a[1]}; }

as_user() { _ui "as_user: $*"; return 0; }
quit_app() { _ui "quit_app: $*"; return 0; }
restart_av() { _ui "restart_av: $*"; return 0; }
magic_reboot() { _ui "magic_reboot"; return 0; }

functions -c mac_check _real_mac_check
mac_check() { [[ "$1" == Internet ]] && _real_mac_check Internet; return 0; }
mac_fix() {
  _ui "mac_fix: $1"
  [[ "$1" == Internet && -e "$ASH_T/net_back" ]] && /bin/rm -f "$ASH_T/offline"
  return 0
}
