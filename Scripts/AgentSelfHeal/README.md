# Agent Self-Heal

**Repairs an unhealthy security agent automatically, and only opens a ticket once the automation has run out of moves.**

A security agent that is installed but stopped, unlicensed or two versions behind still looks fine in a software inventory report. This is the pattern behind compliance work like the Infoblox 82% to 98% push: measure the agent's real health with an Extension Attribute, put every failing Mac into a smart group, and let a policy repair it on check-in. A person only gets involved after the same Mac has failed repair three times.

It ships set up for CrowdStrike Falcon. The four health checks and the restart step are small functions in one block at the top, so pointing it at another agent (Defender, SentinelOne, a VPN client, an EDR) means editing that block and nothing else.

---

## How it fits together

| Piece | Job |
|---|---|
| [AgentHealth](../../ExtensionAttributes/AgentHealth) EA | Reports `Healthy (version)` or `Unhealthy: not running; outdated (6.51 < 7.0)` |
| Smart group | `AgentHealth` **like** `Unhealthy` |
| Policy | Runs this script, scoped to that smart group, recurring check-in, once per day |
| Install policy | Your existing agent install, with a custom trigger (passed as `$4`) |

A repaired Mac recons at the end of the run, drops out of the smart group and out of scope.

## The repair ladder

Every run checks four things: **installed, running, licensed, at or above the minimum version.** Then it climbs only as far as it needs to, re-checking after each rung:

1. **Restart** the agent. Fixes a stopped or wedged service and costs nothing.
2. **Reinstall** through the Jamf policy in `$4`. Covers missing, outdated and unlicensed agents, because the install policy carries the licence.
3. **Count the failure** in `/Library/Management/AgentSelfHeal/state.plist`.
4. **Escalate once** when the count reaches `$5` (default 3): one JSON POST to the webhook in `$6`, with serial, computer name, failed run count and the failing checks. After that it keeps trying to repair but does not alert again until the agent recovers, so a broken Mac cannot flood the help desk channel.

A healthy result at any point clears the counter and the escalation flag.

## Escalation payload

```json
{"agent":"CrowdStrike Falcon","serial":"C02XXXXXXXX","computer":"MBP-0142","failedRuns":3,"problems":"not running; not licensed"}
```

Any endpoint that accepts a JSON POST works: a Power Automate HTTP trigger that opens a ticket, a Teams or Slack workflow, or a ticketing system's intake URL. Leave `$6` blank to log the escalation locally only.

---

## Jamf parameters

| Parameter | Purpose |
|---|---|
| `$4` | **Required for reinstall.** Custom trigger of the policy that installs the agent |
| `$5` | Failed runs before escalating. Default `3` |
| `$6` | Escalation webhook URL. Blank = log only |
| `$7` | `dryrun` logs every repair step and the payload without running anything (and without root) |

## Notes

- **Falcon's restart rung is `falconctl load` only.** Uninstall protection blocks `unload` without a maintenance token, and `load` is harmless on a running sensor. Most other agents want `launchctl kickstart -k system/<label>` instead.
- **Check the `falconctl stats` strings against your sensor version** before trusting the result. CrowdStrike has changed that output between releases.
- The EA and this script carry the same profile block. Change one, change both.
- Rebuilt from scratch for this repo and tested against a simulated agent (healthy, stopped, outdated, never-fixes), including the one-time escalation. Pilot it on a test group first.
- Log: `/var/log/AgentSelfHeal.log`. Exit `0` = healthy or repaired, `1` = still broken.
