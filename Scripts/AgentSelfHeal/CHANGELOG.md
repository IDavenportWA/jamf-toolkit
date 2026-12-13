# A.S.H. changelog

All notable changes to A.S.H. (Agent Self-Heal). Versions follow [Semantic Versioning](https://semver.org): a patch release (1.3.**1**) only fixes things, a minor release (1.**4**.0) adds features without breaking existing profiles, and a major release (**2**.0.0) needs a profile change.

Each version is a tag (`ash-v1.3.1`) and a [GitHub release](https://github.com/IDavenportWA/jamf-toolkit/releases?q=ash-v&expanded=true) with the script, the example profile and the Extension Attributes attached.

## [Unreleased]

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

[Unreleased]: https://github.com/IDavenportWA/jamf-toolkit/compare/ash-v1.3.1...HEAD
[1.3.1]: https://github.com/IDavenportWA/jamf-toolkit/releases/tag/ash-v1.3.1
[1.3.0]: https://github.com/IDavenportWA/jamf-toolkit/blob/abe1a89/Scripts/AgentSelfHeal/AgentSelfHeal.sh
[1.2.0]: https://github.com/IDavenportWA/jamf-toolkit/blob/d1a1bcf/Scripts/AgentSelfHeal/AgentSelfHeal.sh
[1.1.0]: https://github.com/IDavenportWA/jamf-toolkit/blob/91aaace/Scripts/AgentSelfHeal/AgentSelfHeal.sh
[1.0.0]: https://github.com/IDavenportWA/jamf-toolkit/blob/7c71cfe/Scripts/AgentSelfHeal/AgentSelfHeal.sh
