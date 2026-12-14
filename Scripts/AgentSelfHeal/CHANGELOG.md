# A.S.H. changelog

All notable changes to A.S.H. (Agent Self-Heal). Versions follow [Semantic Versioning](https://semver.org): a patch release (1.3.**1**) only fixes things, a minor release (1.**4**.0) adds features without breaking existing profiles, and a major release (**2**.0.0) needs a profile change.

Each version is a tag (`ash-v1.3.1`) and a [GitHub release](https://github.com/IDavenportWA/jamf-toolkit/releases?q=ash-v&expanded=true) with the script, the example profile and the Extension Attributes attached.

## [Unreleased]

## [1.7.0] - 2026-12-13

### Added

- **`ash-update-jamf`** (`tools/ash-update-jamf.py`): updates the A.S.H. script in Jamf Pro to the latest release, from an admin's Mac. It downloads the release's script, checks it against the SHA-256 GitHub records for that file and the version inside it, shows what changes, and with `--apply` saves a backup and replaces the script in Jamf (a version in the script's name is updated too). Dry run by default; no downgrades without `--allow-downgrade`. Macs never pull code themselves. Python 3, no packages, with tests against a fake GitHub and Jamf Pro. Attached to each release from this one on.

### Changed

- Nothing in how the script runs. The version goes up so the script, its tag and its release agree.

## [1.6.0] - 2026-12-13

### Added

- **`ash-report`** (`tools/ash-report.py`): reads issue logs and prints, per problem, how often it happened, how often it was fixed, the fix that usually works and how often it escalated. Then each fix step's success rate, what nothing fixed, and typed problems that matched no topic (words to add to the catalog). Text, Markdown or JSON. Python 3, no packages.
- **Scenario tests** (`tests/run-tests.sh`): 73 checks against a test copy of the script and a stand-in `jamf`, covering offline and Jamf-down runs, the send queue, the icon cache, the Self Service scan and the report. They run in CI on macOS, and a release isn't published unless they pass.

### Fixed

- **Two runs at once could lose a queued message.** The daily run and a Self Service run could both rewrite `queue.tsv`. The queue is now locked, and the sending run renames it first, so a line added meanwhile is kept. A run that finds another one sending leaves it to that run straight away instead of waiting. A run that stopped halfway has its messages sent next time (at least once, so a rare duplicate is possible). Sending stops after a minute, so a slow webhook can't hold up a run.
- The queue and its lock file are created root-only. They hold serial numbers, and a lock file other users could open would let them block sending.
- Automatic escalations are logged with the `escalated` outcome (they were logged as `still_broken`), so the report counts them.
- **Back online in the middle of a Self Service scan, some apps weren't checked.** An app that passed the first look only because its `NeedsNetwork` checks were skipped is now checked, and fixed, once the Wi-Fi fix brings the Mac back online. The final message names it separately, so the "fixed x of n" count matches the list.

### Changed

- Releases attach the script with its version in the name (`AgentSelfHeal-1.6.0.sh`), so the copy uploaded to Jamf says which version it is.

## [1.5.0] - 2026-12-13

### Added

- **Offline mode.** Every run first checks the internet (`InternetCheckURL`) and Jamf Pro (`jamf checkJSSConnection`). If either is down, A.S.H. still runs the fixes that work on the Mac (restarts, the Self Service fixes, Magic reboot) and leaves the rest for the next run that's online. Turn it off with `OfflineMode`.
- `NeedsNetwork` on a check: skipped while offline, so a tunnel or sign-in check can't fail just because there's no connection.
- Escalations and issue-log posts made offline wait in `queue.tsv` (every escalation, the last 50 issue lines) and go out on the next online run.
- An app that passes offline only because its `NeedsNetwork` checks were skipped keeps its state until an online run checks it.
- The issue log gains `"offline"` and an `offline` outcome.

### Fixed

- **False escalations offline.** A run with no internet or no Jamf counted as a failed repair and could start the compliance clock, so a laptop on a long flight could be escalated or marked overdue. Runs without internet no longer count; with only Jamf down, a run counts unless the app's reinstall had to wait.
- Offline, reinstalls, Jamf updates and recon no longer run just to fail (or wait out `InstallTimeoutSeconds`).
- Offline, pop-ups and Self Service show the support phone and email instead of ticket and chat links, and **Get help** saves the request instead of opening a ticket page that can't load.
- The persona icon is kept on the Mac when `PersonaIcon` is a URL, so it shows offline too.

### Changed

- The Self Service scan checks Wi-Fi and internet first. Once the connection is fixed, the rest of the list gets the full repair.

## [1.4.0] - 2026-12-13

### Added

- **Self Service scan.** Opening A.S.H. from Self Service checks every required app and the Mac basics (Wi-Fi and internet, free space, last restart, macOS updates, stuck printers) behind a progress bar, then lists only what needs attention. **Fix them** repairs each one in place and re-checks it. Turn off with `SelfServiceScan`.
- **Fix ladders.** Picking an app and a problem now runs one fix at a time, quickest first, and asks "Is it working now?" after each. When nothing works, **Get help** sends IT the problem and every fix tried, and a ticket link can include them with `{details}`.
- **Type it yourself.** "Something else: type it" on the app and problem lists. A built-in catalog of about 1,100 everyday words, phrases and misspellings maps what users type to a fix ("my mouse stopped working" restarts Bluetooth). Add words with `Keywords` or `KeywordCatalogPath`.
- New Mac fixes: restart Bluetooth, and open Displays, Battery, Storage or Software Update settings with what to try.
- **Issue log.** One JSON line per problem with every fix tried and the outcome, in `issues.jsonl` and optionally sent to `IssueWebhookURL`. No user name, serial or computer name. A.S.H. uses it to try the fix that works most often first.
- New keys: `SelfServiceScan`, `InternetCheckURL`, `MinFreeGB`, `RestartAfterDays`, `Keywords`, `KeywordCatalogPath`, `IssueLog`, `IssueWebhookURL`.

### Changed

- The Self Service fix menu is replaced by the fix ladders. `CustomFixes` join the ladder for their app, before Update.
- "Something else" opens the type box instead of going straight to a ticket.

## [1.3.1] - 2026-12-13

### Security

- **Browse could stop other processes as root.** A browsed app's process name was used as a pattern for a root `pkill`, so a crafted app could match any process. Apps are now quit by their executable path, only the logged-in user's processes count, and the kill runs as the user.
- **Cache clearing ran as root inside the user's Library.** A symlink swapped in at the right moment could redirect the delete. It now runs as the user, so it can only remove what the user could.
- **Browse could fire other install policies.** `BrowseInstallTrigger` now only runs for a code-signed app in `/Applications`, which a standard user can't create.
- The pop-up command file moved from `/var/tmp` to the root-owned state folder, so a user can't write to it to close pop-ups.

### Fixed

- **Quitting the reinstall prompt (Cmd-Q) skipped escalation.** Quitting now uses a deferral like *Later*. The compliance clock, the overdue reminder and escalation run on every pass, deferred or not.
- **A renamed copy of an agent counted as running.** `ProcessName` now only matches a process running as root or from inside the app's `Path`. Names longer than 16 characters work too.
- "Check my security apps" in Self Service no longer counts as a failed repair run, so a few clicks can't trigger an escalation.
- Reinstall and Update only report success when the Jamf policy actually ran.
- The camera restart covers the camera services on current Macs.
- Self Service windows close after `SelfServiceTimeoutSeconds` (default 600), so the policy can't hang.
- The network refresh renews every interface that uses DHCP and leaves static setups alone.
- Clearing print jobs only cancels the logged-in user's jobs.
- Ticket links fill in `{app}` in every pop-up, not only in Self Service.
- Cache messages no longer claim settings were untouched, and say when there was nothing to clear.
- Home folders with a space in the path work.
- Custom fixes that run as the user now time out.
- The escalation message says when the user has put off the reinstall instead of "after 0 repair runs".

### Changed

- The log shows the version on every run (`A.S.H. 1.3.1: checking ...`).
- Example profile: the Zscaler tunnel check only counts root's process, and the Zscaler and Okta Verify restart commands run in the user's session.

## [1.3.0] - 2026-12-13

### Added

- Users can report an app, from Self Service or from every pop-up. Both are off by default (`AppReportsSelfService`, `AppReportsEverywhere`).
- Browse for any app that isn't on the list, with fixes that are safe for any app: privacy check, quit and reopen, cache and cookies, update or reinstall.
- Magic reboot: a normal restart with a few refreshes first, for users who don't know when to restart.
- Pre-filled tickets (`{app}` in `SupportURL`).
- Davenport Labs example profile, in `ConfigProfiles/ASH` and next to the script.

### Changed

- The pop-up title defaults to "Agent Self-Heal".
- The Extension Attributes are now ASHhealth and ASHstats.

## [1.2.0] - 2026-12-13

### Added

- Last run, monthly repairs and deferrals for the ASHstats Extension Attributes.

## [1.1.0] - 2026-12-13

### Added

- Compliance deadline with a red overdue pop-up.
- One pop-up per run, with each app's own icon.
- Support contacts, and Slack or Teams webhook formats.
- Timeouts on every check.

## [1.0.0] - 2026-12-13

### Added

- Required apps, repair rules, deferrals and the persona, all from one configuration profile. Ships with a CrowdStrike Falcon default.

[Unreleased]: https://github.com/IDavenportWA/jamf-toolkit/compare/ash-v1.7.0...HEAD
[1.7.0]: https://github.com/IDavenportWA/jamf-toolkit/compare/ash-v1.6.0...ash-v1.7.0
[1.6.0]: https://github.com/IDavenportWA/jamf-toolkit/compare/ash-v1.5.0...ash-v1.6.0
[1.5.0]: https://github.com/IDavenportWA/jamf-toolkit/compare/ash-v1.4.0...ash-v1.5.0
[1.4.0]: https://github.com/IDavenportWA/jamf-toolkit/compare/ash-v1.3.1...ash-v1.4.0
[1.3.1]: https://github.com/IDavenportWA/jamf-toolkit/releases/tag/ash-v1.3.1
[1.3.0]: https://github.com/IDavenportWA/jamf-toolkit/blob/abe1a89/Scripts/AgentSelfHeal/AgentSelfHeal.sh
[1.2.0]: https://github.com/IDavenportWA/jamf-toolkit/blob/d1a1bcf/Scripts/AgentSelfHeal/AgentSelfHeal.sh
[1.1.0]: https://github.com/IDavenportWA/jamf-toolkit/blob/91aaace/Scripts/AgentSelfHeal/AgentSelfHeal.sh
[1.0.0]: https://github.com/IDavenportWA/jamf-toolkit/blob/7c71cfe/Scripts/AgentSelfHeal/AgentSelfHeal.sh
