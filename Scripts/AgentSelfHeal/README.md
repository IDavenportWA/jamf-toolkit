<p align="center"><img src="images/ash-banner.png" alt="A.S.H. Agent Self-Heal" width="760"></p>

<p align="center"><b>A.S.H.</b> (Agent Self-Heal) uses <b>W.R.E.N.C.H.</b> to troubleshoot: <b>W</b>atches, <b>R</b>epairs, <b>E</b>nforces, <b>N</b>udges, <b>C</b>hecks, <b>H</b>eals.</p>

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

### 1. It checks the whole Mac first

Opening A.S.H. from Self Service starts with a scan behind a progress bar: every required app, plus the Mac basics (Wi-Fi and internet, free disk space, last restart, macOS updates, stuck printers). **Only what needs attention is listed**, with a count of the checks that passed. **Fix them** repairs each one in place and re-checks it; anything still broken goes to IT with one click. All clear? It says so and offers **Report an app**.

| | |
|---|---|
| <img src="images/scan-results.png" width="420"> | <img src="images/scan-fixed.png" width="420"> |
| 4 of 9 checks need attention; the 5 that passed aren't listed | After **Fix them**: fixed, still broken, and what's left for the user. **Magic reboot** shows when the Mac hasn't restarted in `RestartAfterDays` |

### 2. Or the user says what's wrong

Pick the app and the problem, or type it. A.S.H. then climbs a **fix ladder**: one fix at a time, quickest first, asking "Is it working now?" after each. "Yes" ends it and teaches A.S.H. which fix worked (it tries that one first next time). "Still broken" moves to the next rung. When the ladder runs out, **Get help** sends IT the app, the problem and every fix that was tried, so the user doesn't have to explain it again.

| | | |
|---|---|---|
| <img src="images/self-service-apps.png" width="290"> | <img src="images/self-service-fixes.png" width="290"> | <img src="images/teams-ask.png" width="290"> |
| Pick the app (only installed ones, plus **This Mac**, **Browse** and **Something else**) | Pick the problem | One fix at a time, then "Is it working now?" |
| <img src="images/type-box.png" width="290"> | <img src="images/mouse-ask.png" width="290"> | <img src="images/teams-help.png" width="290"> |
| **Something else: type it** in the user's own words | "my mouse stopped working" restarts Bluetooth | Out of fixes: everything tried goes to IT |

The ladders:

| Problem | Rungs, in order (the one that fixed it most often moves to the top) |
|---|---|
| Won't open, keeps quitting, slow or freezing | Quit and reopen it, clear its cache, your `CustomFixes`, update or reinstall it |
| Can't sign in | Clear its cache, quit and reopen it, your `CustomFixes`, update or reinstall it |
| Camera or microphone | Privacy check (FileVault, profile blocks, the app's camera, mic and screen recording access), restart the camera and sound services, quit and reopen it |
| Screen sharing blank or blocked | Reset its screen sharing access, quit and reopen it |
| Needs an update | Update or reinstall it (App Store apps open App Store updates; others run the app's Jamf policy) |
| This Mac | No camera or sound, websites or VPN won't connect (DNS flush and DHCP renew), printing stuck, privacy and security check, Magic reboot |

### 3. Typing it: everyday words, mapped to fixes

The type box understands how people describe problems. A built-in catalog of about 1,100 everyday words, phrases and common misspellings ("mouse", "keybaord", "wifi keeps dropping", "cant hear anyone", "printer jammed", "beachball") maps each one to a problem A.S.H. can act on. Words one typo away still match. If the user names an app ("Teams won't open"), that app's ladder runs.

| They type about... | A.S.H. does |
|---|---|
| Mouse, keyboard, trackpad, AirPods, headset | Restarts Bluetooth |
| Wi-Fi, internet, VPN, websites | DNS flush and DHCP renew |
| Printer, scanner, paper jam | Clears the user's stuck print jobs |
| Sound, mic, camera | Restarts the camera and sound services |
| Monitor, dock, HDMI, projector | Opens Displays settings with what to try |
| Battery, charger | Opens Battery settings |
| Disk full, out of space | Opens Storage settings |
| macOS update | Opens Software Update |
| Slow, freezing, beachball | Offers a Magic reboot |
| Password, locked out, MFA | Straight to IT: A.S.H. never touches credentials |
| Anything else | "I'm not sure how to fix that one" and **Get help** |

Device names ("mouse", "printer") outweigh symptom words ("disconnecting"), so "my AirPods keep disconnecting" lands on Bluetooth, not Wi-Fi. Every phrase is written to the [issue log](#issue-log) with the topic it matched, so the ones marked `unmatched` show which words to add next. Add your own in the profile:

- `Keywords`: a dictionary of word or phrase to topic, e.g. `"sharepoint": "Network"`
- `KeywordCatalogPath`: a file with one `word<TAB>topic[<TAB>weight]` per line, for a long list

Topics: `Bluetooth`, `Network`, `Printing`, `AV`, `Display`, `Battery`, `Storage`, `Updates`, `Slow`, `SignIn`, `WontOpen`, `Screen`.

### Also on the lists

- **Browse:** a Finder window opens on Applications for an app that isn't listed. Only fixes that are safe for any app are offered, cache clearing only touches folders named after the app's own bundle ID, and `BrowseInstallTrigger` only fires for a code-signed app in `/Applications`.
- **Magic reboot:** refreshes network caches, restarts the camera and sound services, clears stuck print jobs, then restarts the Mac the normal way, so apps ask to save. A one-click restart for users who don't restart often.

| | |
|---|---|
| <img src="images/browse-finder.png" width="420"> | <img src="images/magic-reboot.png" width="420"> |
| Browse: pick any app in Finder | Magic reboot asks before it restarts |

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

## When the Mac is offline

A Mac on a plane or behind a hotel sign-in page can't pass a connection check or reach Jamf, and that isn't something to escalate. Every run starts by checking `InternetCheckURL` and `jamf checkJSSConnection`. If either fails, A.S.H. fixes what it can on the Mac and leaves the rest for the next run that's online:

| | Online | Offline |
|---|---|---|
| Checks marked `NeedsNetwork` | Run | Skipped. An app that passes only because of that isn't called healthy: its state is kept until an online run checks it |
| Restarts, Magic reboot, the Self Service fixes | Run | Run |
| Reinstalls, updates through Jamf, recon | Run | Wait for Jamf |
| Failed run counted, compliance clock started | Yes | No. With only Jamf down, the clock runs and a run counts unless the app's reinstall had to wait |
| Escalations and issue-log posts | Sent | Queued (every escalation, the last 50 issue lines), sent by the next online run |
| Ticket and chat links | Shown | Phone and email only. **Get help** saves the request |
| `PersonaIcon` URL | Saved on the Mac, refreshed weekly | The saved copy |

The two are tested separately. With the internet up but Jamf unreachable, escalations still go out straight away and only the Jamf steps wait; with Jamf reachable through a network that blocks `InternetCheckURL`, reinstalls and recon still run. The Self Service scan checks Wi-Fi first, so once that's fixed the rest of the list gets the full repair, and an app that passed only because its internet checks were skipped is checked again. An app that was already past `MaxFailures` or overdue still escalates offline, through the queue. `OfflineMode` = `false` turns all of this off.

| | | |
|---|---|---|
| <img src="images/offline-scan.png" width="280"> | <img src="images/offline-fixed.png" width="280"> | <img src="images/offline-help.png" width="280"> |
| The scan says it's offline and lists Wi-Fi first | The connection stays down and the Zscaler reinstall didn't help, so both go to IT. Restart and updates are left to the user | **Get help** saves the request and shows the phone and email |

*Captured from a test run with the Wi-Fi repair turned off, so the Mac stayed offline. Zscaler is a stand-in with simulated checks; the restart and update rows are the real Mac.*

---

## Settings

### Required apps

`RequiredApps` is an array, one dictionary per app. With no `RequiredApps` in the profile it falls back to a built-in CrowdStrike Falcon entry, and keeps the rest of your profile.

| Key | Purpose |
|---|---|
| `Name` | Shown to the user and in the escalation |
| `Path` | Must exist, or the app is "not installed". Its `.app` also supplies the icon |
| `ProcessName` | Optional. Must be running, as root or from inside `Path` (a renamed copy a user starts doesn't count) |
| `Checks` | Optional. Array of `{Label, Command}`; a command that exits non-zero reports its label. Add `NeedsNetwork` = `true` to a check that can't pass offline (a tunnel or sign-in check): it's [skipped while offline](#when-the-mac-is-offline) |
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
| `SupportURL` | | Ticket portal (ServiceNow, Jira Service Management...). Link plus an "Open a ticket" button. `{app}` is replaced with the app's name, `{details}` with the problem and every fix tried (Self Service **Get help**) |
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
| `OfflineMode` | `true` | [Offline handling](#when-the-mac-is-offline). `false` = treat an offline run like any other |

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
| `CustomFixes` | | Per app, an array of `Label`, `Command`, `RunAsUser`, `QuitFirst`, `DoneMessage`. They join that app's fix ladders, before Update |
| `SelfServiceScan` | `true` | Scan the whole Mac first and list only what needs attention |
| `InternetCheckURL` | `https://captive.apple.com/hotspot-detect.html` | The internet check, for the scan and [offline mode](#when-the-mac-is-offline) |
| `MinFreeGB` | `15` | Less free space than this is flagged |
| `RestartAfterDays` | `7` | Longer without a restart is flagged, and Magic reboot is offered |
| `Keywords` | | Dictionary, word or phrase to topic, added to the built-in catalog for the type box |
| `KeywordCatalogPath` | | File of `word<TAB>topic[<TAB>weight]` lines, added to the catalog |

### Issue log

Every repair, scan fix and Self Service ladder writes one line to `/Library/Management/AgentSelfHeal/issues.jsonl` (root only, last 2,000 lines kept): what was wrong, each fix tried and its result, and how it ended. A.S.H. reads it to put the fix that works most often first. Sent to a webhook, it becomes a fleet-wide record of what breaks and what fixes it: a dashboard, a list of keywords to add, or training data for an AI helpdesk.

| Key | Default | Purpose |
|---|---|---|
| `IssueLog` | `true` | Write the log |
| `IssueWebhookURL` | | HTTPS endpoint that gets each line as it's written (Splunk HEC, an Azure Function, a Google Sheet script...) |

```json
{"v":1,"ts":"2026-12-13T13:47:49Z","ash":"1.7.0","source":"selfservice","app":"Microsoft Teams",
 "bundleId":"com.microsoft.teams2","appVersion":"26334.2006.5488.1498","symptom":"Teams won't open",
 "typed":"Teams won't open","topic":"WontOpen","offline":false,
 "steps":[{"step":"Relaunch","result":"no_change"},{"step":"ClearCache","result":"no_change"},{"step":"Update","result":"no_change"}],
 "outcome":"still_broken","resolvedBy":"","userConfirmed":false,"secs":6,
 "os":"27.2.1","model":"MacBookPro18,4","arch":"arm64","device":"b9039df0a3c45a1f"}
```

Privacy: no user name, serial or computer name. `device` is a one-way hash of the serial, so repeat problems on one Mac can be grouped without saying which Mac. Typed text is kept (it's what the catalog learns from), but email addresses and long numbers are masked first. `source` is `auto` (automatic repair), `selfservice` or `selfservice-scan`; `outcome` is `fixed`, `still_broken`, `escalated` (IT was sent a message: **Get help** or an automatic escalation), `deferred`, `offline` (still broken, but the run was offline so it didn't count), `needs_user`, `restarted` or `cancelled`. `offline` is `true` when the run couldn't reach the internet or Jamf.

### Fix-rate report

`tools/ash-report.py` reads issue logs, from `IssueWebhookURL` or copied off Macs, and answers what an IT team wants to know: what breaks, what fixes it, and what still needs a person. Python 3, no packages.

```bash
python3 tools/ash-report.py issues.jsonl                     # text
python3 tools/ash-report.py issues.jsonl --markdown          # for a wiki page or ticket
python3 tools/ash-report.py *.jsonl --since 2026-12-01 --json
```

From the made-up sample log in [`tests/fixtures`](tests/fixtures/issues-sample.jsonl) (not real fleet data), shortened:

```text
31 issues from 10 Macs, 2026-12-01 to 2026-12-13: 71% fixed, 16% escalated

Problem                                         Seen  Macs  Fixed  Escalated  Offline           Usual fix  Median secs
Microsoft Teams: won't open                        9     5    89%        11%        0    ClearCache (5/8)           40
Zoom: camera or mic                                6     5    67%         0%        0  PrivacyCheck (4/4)           20
Zscaler: not running                               4     3   100%         0%        0       restart (4/4)           12

App                         Step  Tried  Fixed  Rate
Microsoft Teams       ClearCache      7      5   71%
Microsoft Teams           Update      2      1   50%
Microsoft Teams         Relaunch      9      2   22%

Typed problems that matched no topic (add to the catalog)
- "outlook keeps asking for my password" x2
```

Each line is one run or one user report, so an app that stays broken for several daily runs counts once per run. Reading it: for Teams, quitting and reopening is tried first but fixes 22%, and clearing the cache fixes 71%. A.S.H. already moves the best fix up on each Mac; the report shows it across the fleet, so the ladder can be reordered for every Mac. The typed list is the next set of keywords to add.

### Escalation payload (`json`)

```json
{"text":"Agent Self-Heal: Zscaler is still broken on MBP-0142 (C02XXXXXXXX) after 3 repair runs, day 4. Problems: not connected",
 "persona":"Agent Self-Heal","app":"Zscaler","serial":"C02XXXXXXXX","computer":"MBP-0142",
 "failedRuns":3,"day":4,"overdue":false,"problems":"not connected"}
```

---

## Keeping A.S.H. up to date

Jamf is how a new version reaches the Macs: the script lives in Jamf Pro and every policy runs that copy. `tools/ash-update-jamf.py` updates it from an admin's Mac in one step:

```bash
python3 tools/ash-update-jamf.py            # dry run: the newest release vs the copy in Jamf
python3 tools/ash-update-jamf.py --diff     # ...with every changed line
python3 tools/ash-update-jamf.py --apply    # back up the copy in Jamf, then replace it
```

| | |
|---|---|
| **Checked before it's used** | The release's script must match the SHA-256 GitHub records for that file, start with `#!/bin/zsh` and say the same version as its tag |
| **Dry run by default** | Nothing in Jamf changes without `--apply` |
| **Backup first** | The current script is saved as `ash-backup-<version>-<time>.sh` (owner-only) before it's replaced |
| **No accidental downgrade** | An older release than the one in Jamf needs `--allow-downgrade` |
| **Version in the name** | A script named `AgentSelfHeal 1.6.0` becomes `AgentSelfHeal 1.7.0` |

It needs an API Role and Client with **Read Scripts** and **Update Scripts**, in `JAMF_URL`, `JAMF_CLIENT_ID` and `JAMF_CLIENT_SECRET` (the environment or a `.env` file). `--download-only DIR` fetches and checks the script without touching Jamf. The Macs never download code themselves: a root script that pulls from GitHub on every Mac would run whatever lands in the repo, unreviewed.

## Notes

- **Reading app privacy settings needs Full Disk Access** for the Jamf binary (a PPPC profile). Without it the privacy check says so and resets camera and mic access anyway.
- **Falcon's restart rung is `falconctl load` only.** Uninstall protection blocks `unload` without a maintenance token, and `load` is harmless on a running sensor. Most other agents want `launchctl kickstart -k system/<label>`.
- **Check the `falconctl stats` strings against your sensor version** before trusting the result. CrowdStrike has changed that output between releases.
- **Commands in the profile run as root.** Treat the profile like a script: scope who can edit it in Jamf. Without MDM, a `/Library/Preferences` copy is only read if it is owned by root and not writable by anyone else.
- The EA and this script share one block of code. CI fails if the two drift apart.
- Messages waiting for the Mac to come back online are in `/Library/Management/AgentSelfHeal/queue.tsv` (root only). It is locked while a run edits it, so the daily run and a Self Service run can overlap safely, and delivered at least once (a run stopped halfway can resend a message).
- State lives in `/Library/Management/AgentSelfHeal/state.plist`; a healthy Mac only stores its last-run time there. Monthly repair and deferral counts feed the [ASHstats](../../ExtensionAttributes/ASHstats) EAs. Log: `/var/log/AgentSelfHeal.log` (root only). Exit `0` = everything healthy or repaired, `1` = something is still broken.
- Requires [swiftDialog](https://github.com/swiftDialog/swiftDialog) for the pop-ups; without it, repairs and escalation still run.
- **How it was tested:** on a personal Mac with no CrowdStrike or Defender, so the screenshots use Zoom, Teams, Chrome and Outlook as stand-in required apps (real installed apps, real icons) with simulated health checks and install policies. Covered: healthy, restart fixes, reinstall fixes, deferral and timeout, escalate once, overdue and the daily reminder throttle, hung checks, non-Latin app names, and valid JSON for all three webhook formats. Offline mode was tested with an unreachable `InternetCheckURL` and a stand-in `jamf` that fails `checkJSSConnection`: nothing counted or reinstalled while offline, the queue sent on the next online run, and normal runs unchanged. An independent code review's findings were fixed before release. Pilot it on a test group first.
- **Tests:** `zsh tests/run-tests.sh` on macOS, no root needed. 73 checks run a test copy of the script (every path in a temp folder, a stand-in `jamf`, dialogs answered by the test): offline and Jamf-down runs, the send queue (trimming, locking, a run stopped halfway), the icon cache, a Self Service scan that gets back online halfway, and the report. They run in CI on every push, and a release isn't published unless they pass.
