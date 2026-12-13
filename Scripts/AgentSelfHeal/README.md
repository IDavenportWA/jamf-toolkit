<p align="center"><img src="images/ash-banner.png" alt="A.S.H. Agent Self-Heal" width="760"></p>

<p align="center"><b>A.S.H.</b> uses <b>W.R.E.N.C.H.</b> to troubleshoot: <b>W</b>atches, <b>R</b>epairs, <b>E</b>nforces, <b>N</b>udges, <b>C</b>hecks, <b>H</b>eals.</p>

<p align="center"><a href="https://github.com/IDavenportWA/jamf-toolkit/releases?q=ash-v&expanded=true"><img src="https://img.shields.io/github/v/release/IDavenportWA/jamf-toolkit?filter=A.S.H.*&display_name=release&label=latest&color=61D1CB" alt="Latest A.S.H. release"></a> <a href="CHANGELOG.md"><img src="https://img.shields.io/badge/changelog-CHANGELOG.md-555" alt="Changelog"></a></p>

**Keeps the apps a Mac must have (EDR, VPN, DLP, MDM agents) installed, running and current, and only opens a ticket once the automation has run out of moves.**

A security agent that is installed but stopped, unlicensed or two versions behind still looks fine in a software inventory report. A.S.H. (Agent Self-Heal) checks what actually matters, repairs what it can on its own, tells the user in plain words, and hands the rest to the service desk with the details already filled in. It came out of compliance work that took a fleet from 82% to 98% compliant.

Everything is set in one configuration profile, the way [App Auto-Patch](https://github.com/App-Auto-Patch/App-Auto-Patch) is configured: which apps are required, how to check and repair each one, how long users can put a reinstall off, the compliance deadline, and who the user hears from.

**Download:** the [latest release](https://github.com/IDavenportWA/jamf-toolkit/releases?q=ash-v&expanded=true) has the script, the example profile and the Extension Attributes. What changed in each version is in the [changelog](CHANGELOG.md).

<p align="center"><img src="images/overdue-blurscreen.png" alt="Overdue pop-up over a blurred screen" width="760"></p>

---

## Meet Agent ASH, then make him yours

<img src="images/agent-self-heal.png" alt="Agent ASH" width="120" align="right">

The app is **A.S.H.** Its pop-ups are signed **Agent Self-Heal** by default, and its mascot is **Agent ASH**.

The mascot is the part you theme. Give him your company's name, nickname and mascot with `PersonaName` and `PersonaIcon` (a duck in a hard hat, a whale with a wrench, whatever your users will recognise), and point him at your own support channels. The pop-up layout never changes, so users always know who's talking: they just meet "Agent Patch from the Contoso Service Desk" instead of a generic IT pop-up.

| Default: Agent Self-Heal | Themed: Agent Patch (ServiceNow) | Themed: Agent Fixit (Jira) |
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

## Users can report an app too (optional)

A.S.H. finds most problems on its own, but users notice things it can't check, like a camera that went black in Zoom. Switch this on and users can pick the app that's acting up and what's wrong, and A.S.H. runs a known-good fix for it.

It's **off until you switch it on**, with one of two on/off flags at the top of the script (or the matching profile key, which wins):

| Flag | Profile key | When on |
|---|---|---|
| `APP_REPORTS_SELF_SERVICE` | `AppReportsSelfService` | Only when A.S.H. is opened from **Self Service** (a policy with `$5 = selfservice`) |
| `APP_REPORTS_EVERYWHERE` | `AppReportsEverywhere` | Self Service as above, **and** every A.S.H. pop-up gets a **Report an app** button, which runs the Self Service policy through its custom trigger (`SelfServiceTrigger`, default `ash-report`) |

| | | | |
|---|---|---|---|
| <img src="images/self-service-apps.png" width="220"> | <img src="images/self-service-fixes.png" width="220"> | <img src="images/self-service-result.png" width="220"> | <img src="images/report-an-app.png" width="220"> |
| Pick the app (only installed ones are listed, plus **This Mac**) | Pick the problem | A.S.H. fixes it and says what to do next | With `APP_REPORTS_EVERYWHERE` on, the button on every pop-up |

What it can fix:

- **Apps on your list** (`SelfServiceApps`): camera or microphone not working (resets that app's camera and mic permissions, restarts the camera and sound services), screen sharing blank or blocked, running slow or stuck signing in (clears the caches you list), still broken (reinstalls it through its Jamf policy), plus any `CustomFixes` you add.
- **Any other app, with Browse:** a Finder window opens on Applications and the user picks the app. Only fixes that are safe for any app are offered:
  - **Camera or mic not working:** checks FileVault is on, the camera isn't blocked by a profile, and the app isn't blocked from the camera, microphone or screen recording, then resets its camera and mic access so macOS asks again
  - **Quit and reopen it**
  - **Clear its cache and cookies:** only the folders named after the app's own bundle ID
  - **Update or reinstall it:** App Store apps open App Store updates; others run `BrowseInstallTrigger` if a Jamf policy has it
- **This Mac:** no camera or sound in any app, websites or VPN won't connect (DNS flush and DHCP renew), printing stuck, a privacy and security check, and "check my security apps", which runs the whole W.R.E.N.C.H. pass on demand and reports back.
- **Magic reboot,** on every list: refreshes network caches, restarts the camera and sound services, clears stuck print jobs, then restarts the Mac. A one-click restart for users who don't restart often. Apps are asked to quit first, so nothing unsaved is lost.
- **Something else:** opens a ticket at `SupportURL`, with the app's name filled in if the URL has `{app}` in it.

| | | |
|---|---|---|
| <img src="images/browse-finder.png" width="290"> | <img src="images/browse-fixes.png" width="290"> | <img src="images/magic-reboot.png" width="290"> |
| Browse: pick any app in Finder | The fixes for an app that isn't on the list | Magic reboot asks before it restarts |

Zoom, Microsoft Teams, Slack and Google Chrome are built in. Fixes that restart an app ask it to quit first (the picker warns the user to save), and every choice is logged and counted in the state file.

## How it fits together

| Piece | Job |
|---|---|
| Configuration profile | Domain `com.github.idavenportwa.agentselfheal`. The required apps and every setting below. [Every key, commented](com.github.idavenportwa.agentselfheal.example.plist), or a ready-to-upload [Davenport Labs profile](ASH-DavenportLabs.example.mobileconfig) (Zscaler, Falcon, Okta FastPass, FileVault, Self Service reports on) |
| [ASHhealth](../../ExtensionAttributes/ASHhealth) EA | `Healthy (4 apps)`, `Unhealthy: Zscaler (not connected, day 3 of 14)` or `Unhealthy OVERDUE: ...` |
| Smart groups | `ASHhealth like Unhealthy` (the repair queue), `ASHhealth like OVERDUE` (out of compliance) |
| Policy | Runs this script, scoped to the Unhealthy group, recurring check-in, once per day |
| Install policies | Your existing installs for each app, each with a custom trigger |
| Self Service policy (optional) | Same script with `$5 = selfservice`, in Self Service, plus the custom trigger `ash-report` for the Report an app button. Needs one of the [report flags](#users-can-report-an-app-too-optional) on |

<img src="images/ash-health-ea.png" width="760">

## How A.S.H. troubleshoots: W.R.E.N.C.H.

Every run, for every required app, A.S.H. goes as far down this list as it needs to and no further. A healthy app stops at **W**.

| | Step | What happens | Settings |
|---|---|---|---|
| **W** | **Watches** | Checks each required app: installed, running, every configured check (signed in, licensed, connected...), minimum version. Healthy means done. | `RequiredApps`, `Checks`, `MinimumVersion` |
| **R** | **Repairs** | Climbs the repair ladder one rung at a time: first a restart (fixes a stopped or wedged agent, costs nothing), then a reinstall through the app's own Jamf install policy (covers missing, outdated and unlicensed agents, because the install policy carries the licence). | `RestartCommand`, `InstallTrigger` |
| **E** | **Enforces** | The first time an app is seen broken, its compliance clock starts. After `MaxFailures` runs one escalation goes to Slack, Teams or your ticket queue with the serial and the failing checks. Past `ComplianceDays` it's overdue: a second escalation, and the Mac shows as `OVERDUE` for Conditional Access or reporting. | `MaxFailures`, `ComplianceDays`, `WebhookURL` |
| **N** | **Nudges** | Talks to the user, once per run, in one pop-up: a reinstall prompt with deferrals, "fixed", "couldn't fix" with every support contact, and the red blurred-screen overdue reminder at most once a day. Return and Esc can't dismiss the ones that need reading. With the flags on, users can also report an app themselves. | `PromptBeforeReinstall`, `DeferralLimit`, `OverdueReminderHours`, persona and support keys |
| **C** | **Checks** | Re-checks after every rung, so nothing is reported as fixed until it passes. Then runs recon, so the [ASHhealth](../../ExtensionAttributes/ASHhealth) and [ASHstats](../../ExtensionAttributes/ASHstats) EAs and their smart groups update straight away. | `CheckTimeoutSeconds` |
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
| `ProcessName` | Optional. Must be running, as root or from inside `Path` (a renamed copy a user starts doesn't count) |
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
| `PersonaName` | `Agent Self-Heal` | The mascot's name: pop-up title |
| `PersonaIcon` | the Agent ASH icon | The mascot's picture: URL, file path or `SF=symbol,colour=#hex` |
| `TeamName` | `IT` | "The Contoso Service Desk has the details" |
| `SupportURL` | | Ticket portal (ServiceNow, Jira Service Management...). Link plus an "Open a ticket" button. `{app}` is replaced with the app's name |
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

### Users reporting an app

Off by default. See [Users can report an app too](#users-can-report-an-app-too-optional) for the two flags.

| Key | Default | Purpose |
|---|---|---|
| `AppReportsSelfService` | `false` | The app picker opens when run from Self Service (`$5 = selfservice`) |
| `AppReportsEverywhere` | `false` | Also a **Report an app** button on every pop-up; turns on the one above |
| `SelfServiceTrigger` | `ash-report` | Custom trigger of the Self Service policy, for the Report an app button |
| `SelfServiceTimeoutSeconds` | `600` | A Self Service window nobody answers closes after this, so the policy never hangs |
| `AppReportsBrowse` | `true` | A **Browse** button for apps that aren't on the list |
| `BrowseInstallTrigger` | | Jamf trigger for updating a browsed app; `{bundleid}` is filled in. Blank = Update tells the user to contact IT (App Store apps always open App Store updates) |
| `MagicReboot` | `true` | Magic reboot on every list |
| `SelfServiceApps` | Zoom, Teams, Slack, Chrome | Array, one dictionary per app: `Name`, `Path`, `BundleID`, `ProcessName`, `InstallTrigger`, `CachePaths` (relative to the user's home, inside `~/Library` only), `CustomFixes` |
| `CustomFixes` | | Per app, an array of `Label`, `Command`, `RunAsUser`, `QuitFirst`, `DoneMessage` |

### Escalation payload (`json`)

```json
{"text":"Agent Self-Heal: Zscaler is still broken on MBP-0142 (C02XXXXXXXX) after 3 repair runs, day 4. Problems: not connected",
 "persona":"Agent Self-Heal","app":"Zscaler","serial":"C02XXXXXXXX","computer":"MBP-0142",
 "failedRuns":3,"day":4,"overdue":false,"problems":"not connected"}
```

---

## Notes

- **Reading app privacy settings needs Full Disk Access** for the Jamf binary (a PPPC profile). Without it the privacy check says so and resets camera and mic access anyway.
- **Falcon's restart rung is `falconctl load` only.** Uninstall protection blocks `unload` without a maintenance token, and `load` is harmless on a running sensor. Most other agents want `launchctl kickstart -k system/<label>`.
- **Check the `falconctl stats` strings against your sensor version** before trusting the result. CrowdStrike has changed that output between releases.
- **Commands in the profile run as root.** Treat the profile like a script: scope who can edit it in Jamf. Without MDM, a `/Library/Preferences` copy is only read if it is owned by root and not writable by anyone else.
- The EA and this script share one block of code. CI fails if the two drift apart.
- State lives in `/Library/Management/AgentSelfHeal/state.plist`; a healthy Mac only stores its last-run time there. Monthly repair and deferral counts feed the [ASHstats](../../ExtensionAttributes/ASHstats) EAs. Log: `/var/log/AgentSelfHeal.log` (root only). Exit `0` = everything healthy or repaired, `1` = something is still broken.
- Requires [swiftDialog](https://github.com/swiftDialog/swiftDialog) for the pop-ups; without it, repairs and escalation still run.
- **How it was tested:** on a personal Mac with no CrowdStrike or Defender, so the screenshots use Zoom, Teams, Chrome and Outlook as stand-in required apps (real installed apps, real icons) with simulated health checks and install policies. Covered: healthy, restart fixes, reinstall fixes, deferral and timeout, escalate once, overdue and the daily reminder throttle, hung checks, non-Latin app names, and valid JSON for all three webhook formats. An independent code review's findings were fixed before release. Pilot it on a test group first.
