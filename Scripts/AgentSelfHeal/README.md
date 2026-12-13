<p align="center"><img src="images/ash-banner.png" alt="A.S.H. Agent Self-Heal" width="760"></p>

<p align="center"><b>A.S.H.</b> runs on <b>W.R.E.N.C.H.</b>: <b>W</b>atches, <b>R</b>epairs, <b>E</b>nforces, <b>N</b>udges, <b>C</b>hecks, <b>H</b>eals.</p>

**Keeps the apps a Mac must have (EDR, VPN, DLP, MDM agents) installed, running and current, and only opens a ticket once the automation has run out of moves.**

A security agent that is installed but stopped, unlicensed or two versions behind still looks fine in a software inventory report. ASH (Agent Self-Heal) checks what actually matters, repairs what it can on its own, tells the user in plain words, and hands the rest to the service desk with the details already filled in. It came out of compliance work that took a fleet from 82% to 98% compliant.

Everything is set in one configuration profile, the way [App Auto-Patch](https://github.com/App-Auto-Patch/App-Auto-Patch) is configured: which apps are required, how to check and repair each one, how long users can put a reinstall off, the compliance deadline, and who the user hears from.

<p align="center"><img src="images/overdue-blurscreen.png" alt="Overdue pop-up over a blurred screen" width="760"></p>

---

## Meet Agent ASH, then make him yours

<img src="images/agent-self-heal.png" alt="Agent ASH" width="120" align="right">

The app is **A.S.H.**, and so is the name on every pop-up. Its mascot is **Agent ASH**, which makes him Agent Agent Self-Heal. We know.

The mascot is the part you theme. Give him your company's name, nickname and mascot with `PersonaName` and `PersonaIcon` (a duck in a hard hat, a whale with a wrench, whatever your users will recognise), and point him at your own support channels. The pop-up layout never changes, so users always know who's talking: they just meet "Agent Patch from the Contoso Service Desk" instead of a generic IT pop-up.

| Default: A.S.H. | Themed: Agent Patch (ServiceNow) | Themed: Agent Fixit (Jira) |
|---|---|---|
| <img src="images/fixed.png" width="280"> | <img src="images/persona-agent-patch.png" width="280"> | <img src="images/persona-agent-fixit.png" width="280"> |

## What the user sees

One pop-up per run, never a stack of them. Every app is listed with its own icon and status.

| | |
|---|---|
| <img src="images/prompt.png" width="420"> | **Reinstall prompt.** Only for apps set to ask first. "Later" or letting the timer run out uses one deferral; when they are gone it reinstalls without asking. Return and Esc are disabled, so a user typing in Slack can't approve it by accident. |
| <img src="images/fixed.png" width="420"> | **Fixed.** Green tick, nothing to do, closes itself after 60 seconds. |
| <img src="images/couldnt-fix.png" width="420"> | **Couldn't fix.** Yellow, with the day count against the deadline and every support contact the profile sets. Stays until clicked. |
| <img src="images/overdue.png" width="420"> | **Overdue.** Past the compliance deadline (14 days by default) the screen blurs, the title turns red, the agent gets a warning badge and a louder sound plays three times. Same pattern as the final warning in [RestartMac](../RestartMac). At most once a day. |

## How it fits together

| Piece | Job |
|---|---|
| Configuration profile | Domain `com.github.idavenportwa.agentselfheal`. The required apps and every setting below. [Example](com.github.idavenportwa.agentselfheal.example.plist) |
| [AgentHealth](../../ExtensionAttributes/AgentHealth) EA | `Healthy (4 apps)`, `Unhealthy: Zscaler (not connected, day 3 of 14)` or `Unhealthy OVERDUE: ...` |
| Smart groups | `AgentHealth like Unhealthy` (the repair queue), `AgentHealth like OVERDUE` (out of compliance) |
| Policy | Runs this script, scoped to the Unhealthy group, recurring check-in, once per day |
| Install policies | Your existing installs for each app, each with a custom trigger |

<img src="images/agent-health-ea.png" width="760">

## How A.S.H. works: W.R.E.N.C.H.

Every run, for every required app, A.S.H. goes as far down this list as it needs to and no further. A healthy app stops at **W**.

| | Step | What happens | Settings |
|---|---|---|---|
| **W** | **Watches** | Checks each required app: installed, running, every configured check (signed in, licensed, connected...), minimum version. Healthy means done. | `RequiredApps`, `Checks`, `MinimumVersion` |
| **R** | **Repairs** | Climbs the repair ladder one rung at a time: first a restart (fixes a stopped or wedged agent, costs nothing), then a reinstall through the app's own Jamf install policy (covers missing, outdated and unlicensed agents, because the install policy carries the licence). | `RestartCommand`, `InstallTrigger` |
| **E** | **Enforces** | The first time an app is seen broken, its compliance clock starts. After `MaxFailures` runs one escalation goes to Slack, Teams or your ticket queue with the serial and the failing checks. Past `ComplianceDays` it's overdue: a second escalation, and the Mac shows as `OVERDUE` for Conditional Access or reporting. | `MaxFailures`, `ComplianceDays`, `WebhookURL` |
| **N** | **Nudges** | Talks to the user, once per run, in one pop-up: a reinstall prompt with deferrals, "fixed", "couldn't fix" with every support contact, and the red blurred-screen overdue reminder at most once a day. Return and Esc can't dismiss the ones that need reading. | `PromptBeforeReinstall`, `DeferralLimit`, `OverdueReminderHours`, persona and support keys |
| **C** | **Checks** | Re-checks after every rung, so nothing is reported as fixed until it passes. Then runs recon, so the [AgentHealth](../../ExtensionAttributes/AgentHealth) and [AgentSelfHealStats](../../ExtensionAttributes/AgentSelfHealStats) EAs and their smart groups update straight away. | `CheckTimeoutSeconds` |
| **H** | **Heals** | A passing app is forgotten: its counters, deferrals and compliance clock are cleared, the repair is counted for the stats EA (tickets avoided), and the user sees a green tick. | |

Every admin-written command runs with a hard timeout (`CheckTimeoutSeconds`, `InstallTimeoutSeconds`), no stdin and no shell startup files, so a hung agent can't hang the policy or the recon that follows it.

<img src="images/dry-run.png" width="760">

`$4 = dryrun` logs every step, the pop-up it would show and the webhook payload, without changing anything and without root.

---

## Settings

### Required apps

`RequiredApps` is an array, one dictionary per app. With no `RequiredApps` in the profile it falls back to a built-in CrowdStrike Falcon entry, and keeps the rest of your profile.

| Key | Purpose |
|---|---|
| `Name` | Shown to the user and in the escalation |
| `Path` | Must exist, or the app is "not installed". Its `.app` also supplies the icon |
| `ProcessName` | Optional. Must be running (`pgrep -x`) |
| `Checks` | Optional. Array of `{Label, Command}`; a command that exits non-zero reports its label |
| `VersionCommand` | Optional. Prints the version; otherwise it is read from the app's Info.plist |
| `MinimumVersion` | Optional |
| `RestartCommand` | Optional. Repair rung 1 |
| `InstallTrigger` | Optional. Jamf custom trigger, repair rung 2 |
| `PromptBeforeReinstall` | Optional. Ask the user before rung 2 |
| `Icon` | Optional. Used when the app isn't installed (the installed app's own icon always wins). A Self Service icon URL works well |
| `ComplianceDays` | Optional. Overrides the global deadline for this app |
| `ID` | Optional. State key, if two apps would otherwise share one |

### Persona and support contacts

| Key | Default | Purpose |
|---|---|---|
| `PersonaName` | `A.S.H.` | The mascot's name: pop-up title |
| `PersonaIcon` | the Agent ASH icon | The mascot's picture: URL, file path or `SF=symbol,colour=#hex` |
| `TeamName` | `IT` | "The Contoso Service Desk has the details" |
| `SupportURL` | | Ticket portal (ServiceNow, Jira Service Management...). Link plus an "Open a ticket" button |
| `SupportChatURL` | | Slack or Teams channel link |
| `SupportPhone` / `SupportEmail` | | Shown when set |
| `OverdueNote` | "Access to company apps may be blocked until it's fixed." | Second line of the overdue pop-up |
| `Notify` | `true` | `false` = repair silently |

### Timing, deadlines and escalation

| Key | Default | Purpose |
|---|---|---|
| `NoticeTimeoutSeconds` | `60` | "Fixed" pop-ups close themselves after this; `0` = stay until clicked |
| `EscalationNeedsClick` | `true` | "Couldn't fix" pop-ups stay until clicked |
| `DeferralLimit` | `3` | Reinstall deferrals per app |
| `PromptTimeoutSeconds` | `300` | Prompt countdown; running out counts as a deferral |
| `ComplianceDays` | `14` | Days broken before an app is overdue; `0` = no deadline |
| `OverdueReminderHours` | `24` | Least time between overdue pop-ups |
| `WarningSound` / `OverdueSound` | Funk / Sosumi | Any sound file; empty = silent |
| `MaxFailures` | `3` | Failed runs before escalating |
| `WebhookURL` | | Blank = log only. HTTPS only |
| `WebhookFormat` | `json` | `json` (raw fields plus a `text` line, also fine for Slack), `slack`, or `teams` (an Adaptive Card for a Teams Workflows webhook) |
| `CheckTimeoutSeconds` | `30` | Per check, version and restart command |
| `InstallTimeoutSeconds` | `1800` | Per reinstall policy |

### Escalation payload (`json`)

```json
{"text":"A.S.H.: Zscaler is still broken on MBP-0142 (C02XXXXXXXX) after 3 repair runs, day 4. Problems: not connected",
 "persona":"A.S.H.","app":"Zscaler","serial":"C02XXXXXXXX","computer":"MBP-0142",
 "failedRuns":3,"day":4,"overdue":false,"problems":"not connected"}
```

---

## Notes

- **Falcon's restart rung is `falconctl load` only.** Uninstall protection blocks `unload` without a maintenance token, and `load` is harmless on a running sensor. Most other agents want `launchctl kickstart -k system/<label>`.
- **Check the `falconctl stats` strings against your sensor version** before trusting the result. CrowdStrike has changed that output between releases.
- **Commands in the profile run as root.** Treat the profile like a script: scope who can edit it in Jamf. Without MDM, a `/Library/Preferences` copy is only read if it is owned by root and not writable by anyone else.
- The EA and this script share one block of code. CI fails if the two drift apart.
- State lives in `/Library/Management/AgentSelfHeal/state.plist`; a healthy Mac only stores its last-run time there. Monthly repair and deferral counts feed the [AgentSelfHealStats](../../ExtensionAttributes/AgentSelfHealStats) EAs. Log: `/var/log/AgentSelfHeal.log` (root only). Exit `0` = everything healthy or repaired, `1` = something is still broken.
- Requires [swiftDialog](https://github.com/swiftDialog/swiftDialog) for the pop-ups; without it, repairs and escalation still run.
- **How it was tested:** on a personal Mac with no CrowdStrike or Defender, so the screenshots use Zoom, Teams, Chrome and Outlook as stand-in required apps (real installed apps, real icons) with simulated health checks and install policies. Covered: healthy, restart fixes, reinstall fixes, deferral and timeout, escalate once, overdue and the daily reminder throttle, hung checks, non-Latin app names, and valid JSON for all three webhook formats. An independent code review's findings were fixed before release. Pilot it on a test group first.
