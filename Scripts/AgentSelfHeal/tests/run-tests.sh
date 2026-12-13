#!/bin/zsh
# A.S.H. scenario tests: offline mode, the send queue, the icon cache and a
# Self Service scan that comes back online halfway.
#
#   zsh Scripts/AgentSelfHeal/tests/run-tests.sh
#
# Needs macOS (plutil, defaults) and python3. No root, no swiftDialog, no
# real Jamf: everything runs in a temp folder against a test copy of the
# script (see build-harness.py) and a stub jamf binary. The two icon
# download checks need the internet and are skipped without it.

HERE="${0:A:h}"
SRC="${ASH_SRC:-${HERE:h}/AgentSelfHeal.sh}"   # ASH_SRC: test another copy
T="$(/usr/bin/mktemp -d "${${TMPDIR:-/tmp}%/}/ash-tests.XXXXXX")" || exit 1
T="${T:A}"   # /var is a link to /private/var; the harness uses the real path
trap '[[ -d "$T" && "$T" == */ash-tests.* ]] && /bin/rm -rf -- "$T"' EXIT
S="$T/mgmt/AgentSelfHeal"
PASS=0 FAIL=0 SKIP=0

python3 -I "$HERE/build-harness.py" "$SRC" "$T" || exit 1
/bin/cp "$HERE/stubs/jamf" "$T/jamf" && /bin/chmod 755 "$T/jamf"

# --- helpers -----------------------------------------------------------------

ok()   { (( PASS++ )); print -r -- "ok - $1"; }
bad()  { (( FAIL++ )); print -r -- "not ok - $1"; print -r -- "  # $2"; }
skip() { (( SKIP++ )); print -r -- "ok - $1 # SKIP $2"; }
eq()   { [[ "$2" == "$3" ]] && ok "$1" || bad "$1" "got '$2', want '$3'"; }
has()  { /usr/bin/grep -qF -- "$3" "$2" 2>/dev/null && ok "$1" || bad "$1" "'$3' not in ${2:t}"; }
hasnt() { /usr/bin/grep -qF -- "$3" "$2" 2>/dev/null && bad "$1" "'$3' found in ${2:t}" || ok "$1"; }
gone() { [[ ! -e "$2" ]] && ok "$1" || bad "$1" "${2:t} still exists"; }

sget() { /usr/bin/defaults read "$S/state.plist" "$1" 2>/dev/null; }
sset() { /usr/bin/defaults write "$S/state.plist" "$1" -int "$2"; }
last_issue() { /usr/bin/tail -1 "$S/issues.jsonl" 2>/dev/null; }
field() { last_issue | /usr/bin/sed -nE "s/.*\"$1\":(\"[^\"]*\"|[a-z0-9]+).*/\\1/p" | /usr/bin/tr -d '"'; }

# A healthy Mac, online, Jamf reachable, nothing queued
reset() {
  local f
  for f in "$T"/*(ND); do
    case "${f:t}" in ash.sh|lib.sh|jamf) ;; *) /bin/rm -rf -- "$f" ;; esac
  done
  /usr/bin/sed "s|@T@|$T|g" "$HERE/fixtures/config.plist" > "$T/config.plist"
  /bin/mkdir -p "$S"
  : > "$T/zs_run"; : > "$T/zs_login"; : > "$T/zs_lic"; : > "$T/fa_op"
  print 4.6.1 > "$T/zs_ver"; print 7.21 > "$T/fa_ver"
}
run_ash() { ( cd "$T" && /bin/zsh ./ash.sh x x x "" "$@" > "$T/out.log" 2>&1 ); }
# lib <code>: source the script's functions, then run the code
lib() { ( cd "$T" && /bin/zsh -c "source ./lib.sh x x x ''; $1" >> "$T/out.log" 2>&1 ); }

# --- automatic runs (the daily Jamf policy) ----------------------------------

print -r -- "# A: no internet, Jamf reachable; 3 failed runs already"
reset; : > "$T/offline"; /bin/rm -f "$T/zs_lic" "$T/zs_login"; sset Zscaler.FailedRuns 3
run_ash
eq   "A: offline run doesn't count as a failure"      "$(sget Zscaler.FailedRuns)" 3
has  "A: reinstall still runs (Jamf is up)"           "$T/jamf_calls.log" "policy -event install-zscaler"
has  "A: escalation is queued, not sent"              "$S/queue.tsv" "escalation"
gone "A: nothing posted while offline"                "$T/posted.log"
eq   "A: issue outcome is offline"                    "$(field outcome)" offline
eq   "A: issue is marked offline"                     "$(field offline)" true
hasnt "A: the internet check was skipped, not failed" "$T/out.log" "not activated"

print -r -- "# B: back online and fixed: the queue is sent"
/bin/rm -f "$T/offline" "$T/jamf_calls.log"; : > "$T/zs_lic"; : > "$T/zs_login"
run_ash
has  "B: queued escalation posted"                    "$T/posted.log" "hooks.example.com/escalate"
has  "B: queued issue line posted"                    "$T/posted.log" "hooks.example.com/issues"
gone "B: queue file removed"                          "$S/queue.tsv"
eq   "B: healthy app's state cleared"                 "$(sget Zscaler.FailedRuns)" ""

print -r -- "# C: internet up, Jamf down"
reset; : > "$T/jamf_down"; /bin/rm -f "$T/zs_lic"
run_ash
eq   "C: run where the reinstall waited isn't counted" "$(sget Zscaler.FailedRuns)" ""
[[ -n "$(sget Zscaler.BrokenSince)" ]] && ok "C: compliance clock starts" || bad "C: compliance clock starts" "no BrokenSince"
hasnt "C: no reinstall without Jamf"                  "$T/jamf_calls.log" "policy"
hasnt "C: no recon without Jamf"                      "$T/jamf_calls.log" "recon"

print -r -- "# D: online, Jamf up (normal run)"
reset; /bin/rm -f "$T/zs_lic"
run_ash
eq   "D: failed run is counted"                       "$(sget Zscaler.FailedRuns)" 1
has  "D: reinstall runs"                              "$T/jamf_calls.log" "policy -event install-zscaler"
has  "D: inventory updated"                           "$T/jamf_calls.log" "recon"
eq   "D: issue outcome"                               "$(field outcome)" still_broken
eq   "D: issue not marked offline"                    "$(field offline)" false

print -r -- "# E: offline, the app only fails its internet check"
reset; : > "$T/offline"; /bin/rm -f "$T/zs_login"
sset Zscaler.FailedRuns 2; sset Zscaler.BrokenSince 1797000000
run_ash
eq   "E: failure count kept"                          "$(sget Zscaler.FailedRuns)" 2
eq   "E: compliance clock kept"                       "$(sget Zscaler.BrokenSince)" 1797000000
has  "E: logged as passing only the offline checks"   "$T/out.log" "passed the checks that work offline"

print -r -- "# F: offline, Jamf up, app still broken after the reinstall"
reset; : > "$T/offline"; /bin/rm -f "$T/zs_lic"; sset Zscaler.FailedRuns 3
run_ash
eq   "F: not counted"                                 "$(sget Zscaler.FailedRuns)" 3
has  "F: reinstall ran"                               "$T/jamf_calls.log" "policy -event install-zscaler"
has  "F: escalation queued"                           "$S/queue.tsv" "escalation"

print -r -- "# F2: online, past MaxFailures: escalation sent and logged as escalated"
reset; /bin/rm -f "$T/zs_lic"; sset Zscaler.FailedRuns 2
run_ash
eq   "F2: third failed run"                           "$(sget Zscaler.FailedRuns)" 3
has  "F2: escalation posted"                          "$T/posted.log" "hooks.example.com/escalate"
eq   "F2: issue outcome"                              "$(field outcome)" escalated

# --- the queue ---------------------------------------------------------------

Q="$S/queue.tsv"
print -r -- "# G: trimming keeps every escalation"
reset
{ print -r -- $'escalation\t{"text":"old"}'; for n in {1..60}; do print -r -- "issue"$'\t'"{\"n\":$n}"; done; } > "$Q"
lib "NO_INTERNET=1; queue_add issue '{\"n\":61}'"
eq   "G: 50 issue lines + 1 escalation"               "$(/usr/bin/wc -l < "$Q" | /usr/bin/tr -d ' ')" 51
eq   "G: escalation kept"                             "$(/usr/bin/grep -c '^escalation' "$Q")" 1
eq   "G: oldest issue lines dropped"                  "$(/usr/bin/grep '^issue' "$Q" | /usr/bin/head -1 | /usr/bin/cut -f2)" '{"n":12}'

print -r -- "# H: another run holds the queue"
reset; print -r -- $'escalation\t{"a":1}' > "$Q"
/bin/zsh -c ": >> '$Q.lock'; zmodload zsh/system; zsystem flock '$Q.lock'; sleep 5" & holder=$!
sleep 1
lib "QUEUE_WAIT=1; queue_send"
kill $holder 2>/dev/null; wait $holder 2>/dev/null
gone "H: nothing sent while locked"                   "$T/posted.log"
has  "H: queue left for the other run"                "$Q" '{"a":1}'
has  "H: logged"                                      "$T/out.log" "Queue in use by another run"

print -r -- "# H2: sending doesn't wait for a busy queue"
reset; print -r -- $'escalation\t{"a":1}' > "$Q"
/bin/zsh -c ": >> '$Q.lock'; zmodload zsh/system; zsystem flock '$Q.lock'; sleep 6" & holder=$!
sleep 1; t0=$SECONDS
lib "queue_send"   # default QUEUE_WAIT (15 s)
waited=$(( SECONDS - t0 ))
kill $holder 2>/dev/null; wait $holder 2>/dev/null
(( waited < 4 )) && ok "H2: returned at once (${waited}s)" || bad "H2: returned at once" "waited ${waited}s"

print -r -- "# H3: adding waits for the lock, then trims"
reset
{ for n in {1..60}; do print -r -- "issue"$'\t'"{\"n\":$n}"; done; } > "$Q"
/bin/zsh -c ": >> '$Q.lock'; zmodload zsh/system; zsystem flock '$Q.lock'; sleep 2" & holder=$!
sleep 0.5
lib "NO_INTERNET=1; QUEUE_WAIT=10; queue_add issue '{\"n\":61}'"
wait $holder 2>/dev/null
eq   "H3: trimmed once the other run let go"          "$(/usr/bin/wc -l < "$Q" | /usr/bin/tr -d ' ')" 50

print -r -- "# H4: queue files are root-only (they hold serial numbers)"
reset
lib "umask 022; NO_INTERNET=1; queue_add escalation '{\"serial\":\"C02TEST00001\"}'"
eq   "H4: queue.tsv is 600"                           "$(/usr/bin/stat -f %Lp "$Q")" 600
eq   "H4: the lock file is 600"                       "$(/usr/bin/stat -f %Lp "$Q.lock")" 600

print -r -- "# I: a line added while the queue is being sent isn't lost"
reset; printf 'issue\t{"n":%d}\n' 1 2 3 > "$Q"; : > "$T/trigger"
print -r -- "source ./lib.sh x x x ''; NO_INTERNET=1; QUEUE_WAIT=1; queue_add issue '{\"n\":99}'" > "$T/add99.zsh"
lib 'post_json() { print -r -- "POST $2" >> posted.log
       [[ -f trigger ]] && { /bin/rm -f trigger; /bin/zsh ./add99.zsh; }; return 0; }
     QUEUE_WAIT=1; queue_send'
eq   "I: the 3 queued lines sent"                     "$(/usr/bin/wc -l < "$T/posted.log" | /usr/bin/tr -d ' ')" 3
has  "I: the line added meanwhile is still queued"    "$Q" '{"n":99}'
gone "I: no .sending file left"                       "$Q.sending"

print -r -- "# J: a .sending file left by a stopped run is sent"
reset; print -r -- $'issue\t{"n":"left"}' > "$Q.sending"; print -r -- $'issue\t{"n":"new"}' > "$Q"
lib "queue_send"
has  "J: leftover line sent"                          "$T/posted.log" '{"n":"left"}'
has  "J: new line sent"                               "$T/posted.log" '{"n":"new"}'
gone "J: queue empty"                                 "$Q"
gone "J: .sending removed"                            "$Q.sending"

print -r -- "# K: webhook down: everything stays queued"
reset; printf 'issue\t{"n":%d}\n' 1 2 3 > "$Q"; : > "$T/hook_down"
lib "queue_send"
eq   "K: all 3 kept"                                  "$(/usr/bin/wc -l < "$Q" | /usr/bin/tr -d ' ')" 3
gone "K: no .sending file left"                       "$Q.sending"

# --- PersonaIcon cache -------------------------------------------------------

print -r -- "# L: PersonaIcon offline"
reset
lib 'NO_INTERNET=1; PERSONA_ICON=https://example.com/icon.png; persona_icon; print -r -- "ICON=$PERSONA_ICON"'
has  "L: offline with no copy: built-in symbol"       "$T/out.log" "ICON=SF=wrench.and.screwdriver.fill"
reset; /bin/cp "${HERE:h}/images/agent-self-heal.png" "$S/persona-icon"
lib 'NO_INTERNET=1; PERSONA_ICON=https://example.com/icon.png; persona_icon; print -r -- "ICON=$PERSONA_ICON"'
has  "L: offline with a copy: the copy"               "$T/out.log" "ICON=$S/persona-icon"

PNG="https://raw.githubusercontent.com/IDavenportWA/jamf-toolkit/main/Scripts/AgentSelfHeal/images/agent-self-heal.png"
if /usr/bin/curl -fsS --max-time 8 -o /dev/null "$PNG" 2>/dev/null; then
  reset
  lib "PERSONA_ICON='$PNG'; persona_icon"
  eq "L: online: image downloaded" "$(/usr/bin/file -b --mime-type "$S/persona-icon" 2>/dev/null)" image/png
  reset
  lib "PERSONA_ICON=https://captive.apple.com/hotspot-detect.html; persona_icon"
  gone "L: online: a non-image URL isn't kept" "$S/persona-icon"
else
  skip "L: online downloads" "no internet"
fi

# --- Self Service scan -------------------------------------------------------

print -r -- "# M: scan starts offline, the Network fix brings it back"
reset; : > "$T/offline"; : > "$T/net_back"; /bin/rm -f "$T/zs_login"; : > "$T/zs_fixable"
run_ash selfservice
eq   "M: only the connection listed at first"         "$(/usr/bin/sed -n 's/^card: .* | items: //p' "$T/ui.log" | /usr/bin/head -1)" "Wi-Fi and internet"
has  "M: Zscaler checked once back online"            "$T/out.log" "back online, Zscaler needs attention"
has  "M: and fixed"                                   "$T/jamf_calls.log" "policy -event install-zscaler"
has  "M: user told"                                   "$T/ui.log" "I also fixed Zscaler"
eq   "M: issue logged from the scan"                  "$(field source)" selfservice-scan
eq   "M: issue outcome"                               "$(field outcome)" fixed
# The issue log the script just wrote, through the report
ash_report() { python3 -I "${HERE:h}/tools/ash-report.py" "$@"; }
ash_report "$S/issues.jsonl" > "$T/report.txt" 2>&1
has  "M: the report reads the script's own log"       "$T/report.txt" "Zscaler: not activated"

print -r -- "# M2: back online, the late app can't be fixed"
reset; : > "$T/offline"; : > "$T/net_back"; /bin/rm -f "$T/zs_login"
run_ash selfservice
has  "M2: the list's own item counted as fixed"       "$T/ui.log" "I fixed what was on the list."
has  "M2: the late app is named"                      "$T/ui.log" "I found Zscaler broken too, and couldn't fix it."
has  "M2: Get help offered"                           "$T/ui.log" "Click **Get help**"
hasnt "M2: no miscount"                               "$T/ui.log" "of 2"

print -r -- "# N: scan offline, connection stays down: no late check"
reset; : > "$T/offline"; /bin/rm -f "$T/zs_login"; : > "$T/zs_fixable"
run_ash selfservice
hasnt "N: Zscaler not touched"                        "$T/jamf_calls.log" "install-zscaler"
has   "N: connection reported still broken"           "$T/ui.log" "I fixed 0 of 1"

# --- ash-report on the sample log ---------------------------------------------

print -r -- "# O: fix-rate report (tests/fixtures/issues-sample.jsonl, made-up data)"
ash_report "$HERE/fixtures/issues-sample.jsonl" > "$T/report.txt" 2>&1
has  "O: totals"                                      "$T/report.txt" "31 issues from 10 Macs, 2026-12-01 to 2026-12-13: 71% fixed, 16% escalated"
has  "O: usual fix per problem"                       "$T/report.txt" "ClearCache (5/8)"
eq   "O: step success rate" "$(/usr/bin/awk '$1 == "Microsoft" && $3 == "ClearCache" {print $4, $5, $6}' "$T/report.txt")" "7 5 71%"
has  "O: same typed words, any case, are one problem" "$T/report.txt" "outlook keeps asking for my password\" x2"
ash_report --json --since 2026-12-10 "$HERE/fixtures/issues-sample.jsonl" > "$T/report.json" 2>&1
eq   "O: --since and --json" "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["from"])' "$T/report.json")" 2026-12-10
print -r -- '{not json' | ash_report - > "$T/report.txt" 2>&1; rc=$?
eq   "O: no usable lines: exit 1"                     "$rc" 1
has  "O: bad lines counted"                           "$T/report.txt" "skipped 1 line"
printf '%s\n' '{"v":1,"steps":[1]}' '{"v":1,"typed":5}' | ash_report - > "$T/report.txt" 2>&1
has  "O: wrong field types skipped, not a crash"      "$T/report.txt" "skipped 2 line"

print -r -- ""
print -r -- "# ${PASS} passed, ${FAIL} failed, ${SKIP} skipped"
(( FAIL == 0 ))
