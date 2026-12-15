# Jamf Toolkit

[![lint](https://github.com/IDavenportWA/jamf-toolkit/actions/workflows/lint.yml/badge.svg)](https://github.com/IDavenportWA/jamf-toolkit/actions/workflows/lint.yml)

Scripts, Extension Attributes and configuration profiles for Jamf Pro, built from patterns used on enterprise macOS fleets of 300 to 2,800+ endpoints. Safety, clear logging and dry runs first.

Each tool lives in its own folder with a README covering what it does, its Jamf parameters, and the details worth knowing before you deploy it.

---

## Featured: A.S.H. (Agent Self-Heal)

<p align="center"><a href="Scripts/AgentSelfHeal"><img src="Scripts/AgentSelfHeal/images/ash-banner.png" width="760" alt="A.S.H. Agent Self-Heal"></a></p>

<p align="center"><a href="https://github.com/IDavenportWA/jamf-toolkit/releases?q=ash-v&expanded=true"><img src="https://img.shields.io/github/v/release/IDavenportWA/jamf-toolkit?filter=A.S.H.*&display_name=release&label=latest&color=61D1CB" alt="Latest A.S.H. release"></a> <a href="Scripts/AgentSelfHeal/CHANGELOG.md"><img src="https://img.shields.io/badge/changelog-CHANGELOG.md-555" alt="Changelog"></a></p>

A.S.H. (Agent Self-Heal) uses **W.R.E.N.C.H.** to troubleshoot: Watches, Repairs, Enforces, Nudges, Checks, Heals. It keeps the apps a Mac must have (EDR, VPN, DLP, identity) installed, running and current, and only opens a ticket once the automation has run out of moves. Users can also report an app themselves from Self Service.

<table>
<tr>
<td width="50%"><img src="Scripts/AgentSelfHeal/images/fixed.png" alt="A.S.H. fixed pop-up"></td>
<td width="50%"><img src="Scripts/AgentSelfHeal/images/self-service-apps.png" alt="A.S.H. Self Service app picker"></td>
</tr>
</table>

| Piece | Folder |
|---|---|
| The script | [Scripts/AgentSelfHeal](Scripts/AgentSelfHeal) |
| ASHhealth EA (the repair queue) | [ExtensionAttributes/ASHhealth](ExtensionAttributes/ASHhealth) |
| ASHstats EAs (last run, repairs, deferrals) | [ExtensionAttributes/ASHstats](ExtensionAttributes/ASHstats) |
| Example profile (Davenport Labs) | [ConfigProfiles/ASH](ConfigProfiles/ASH) |
| Fix-rate report, and an updater that puts the latest release into Jamf Pro | [Scripts/AgentSelfHeal/tools](Scripts/AgentSelfHeal/tools) |
| Scenario tests (run in CI) | [Scripts/AgentSelfHeal/tests](Scripts/AgentSelfHeal/tests) |

---

## More tools with a user-facing flow

Most of these run silently. Two more drive the user through something, and both document the full flow screen by screen in their own README.

<p align="center">
  <img src="Scripts/ForcePlatformSSO/images/status-card.png" width="520" alt="swiftDialog card titled 'Register Platform Single Sign-on' with a four-step checklist (Touch ID ready, waiting for Register on the notification, then sign in and finish setup), a progress bar and a disabled 'Please wait…' button.">
</p>

<p align="center"><sub><a href="Scripts/ForcePlatformSSO">ForcePlatformSSO</a> - the checklist card that ticks off each step while the user signs in</sub></p>

<p align="center">
  <img src="Scripts/RestartMac/images/restart-required-defer.png" width="620" alt="swiftDialog window titled 'Restart required' reading '13 days without a reboot!' with a countdown bar and Defer and Restart now buttons.">
</p>

<p align="center"><sub><a href="Scripts/RestartMac">RestartMac</a> - the deferrable prompt shown between 7 and 13 days of uptime</sub></p>

---

## Scripts

Policy-attached and Self Service scripts.

| Script | Purpose |
|---|---|
| [A.S.H. (Agent Self-Heal)](Scripts/AgentSelfHeal) | Keeps required apps (EDR, VPN, DLP) healthy: restart, then reinstall, then escalate once, with a compliance deadline and a themeable mascot. Optional Self Service mode lets users report an app. Configured by profile, App Auto-Patch style |
| [ForcePlatformSSO](Scripts/ForcePlatformSSO) | Detects Macs that never completed Platform SSO registration and re-prompts the user via swiftDialog - closes the enrollment gap left by Apple's user-initiated flow |
| [RestartMac](Scripts/RestartMac) | Restart prompting that escalates on uptime: silent under 7 days, deferrable to 13, forced at 14+ |
| [ReconPlusPolicy](Scripts/ReconPlusPolicy) | Runs recon and policy with live output in a single swiftDialog window |
| [PromoteUserToAdmin](Scripts/PromoteUserToAdmin) | Grants local admin rights to the logged-in user and notifies them |
| [DemoteAdmin](Scripts/DemoteAdmin) | Removes local admin rights, with an optional exempt account |
| [MicrosoftTeamsRepair](Scripts/MicrosoftTeamsRepair) | Clears classic and new-Teams caches and relaunches |
| [SetTeamsWallpaper](Scripts/SetTeamsWallpaper) | Deploys a corporate Teams background image |
| [FirefoxLatest](Scripts/FirefoxLatest) | Installs the current Firefox from Mozilla, staged so a failed copy cannot leave the machine without a browser |
| [GoogleChromeLatest](Scripts/GoogleChromeLatest) | Installs the current Chrome from Google's CDN, warning and quitting before installing |
| [Office365Latest](Scripts/Office365Latest) | Installs the current Microsoft 365 suite, relaunching only what was open |
| [SetDeviceName](Scripts/SetDeviceName) | Names a Mac from its serial number and updates Jamf inventory |
| [SysDiagnose](Scripts/SysDiagnose) | Collects a sysdiagnose archive into the user's Downloads |
| [AnnouncementDialog](Scripts/AnnouncementDialog) | Branded IT announcement via jamfHelper |
| [FlushDNSCache](Scripts/FlushDNSCache) | Clears the macOS DNS cache |
| [DisableIPv6](Scripts/DisableIPv6) | Turns IPv6 off on every network service |

## Extension Attributes

Inventory collection - endpoint visibility, software inventory, and verification that controls are actually working.

| Extension Attribute | Purpose |
|---|---|
| [ASHhealth](ExtensionAttributes/ASHhealth) | Whether every required app is installed, running and current, not just present, and whether it is past the compliance deadline. The self-heal queue |
| [ASHstats](ExtensionAttributes/ASHstats) | Three EAs on top of A.S.H.: last run (catch Macs where it stopped), repairs this month (tickets avoided), and deferrals per user |
| [AIAppInventory](ExtensionAttributes/AIAppInventory) | Every AI app, agentic coding CLI and local-model runtime, with versions. The count an AI allowlist starts from |
| [SecureTokenUsers](ExtensionAttributes/SecureTokenUsers) | Which accounts can actually unlock a FileVault volume - the state FileVault depends on and inventory does not expose |
| [AppAutoPatchStatus](ExtensionAttributes/AppAutoPatchStatus) | App Auto-Patch results per title, split into successes and failures |
| [PrivilegeElevationReasons](ExtensionAttributes/PrivilegeElevationReasons) | The last five admin elevation justifications from Jamf Connect |
| [VSCodeExtensions](ExtensionAttributes/VSCodeExtensions) | Installed VS Code extensions and versions, per user |
| [HomebrewPackages](ExtensionAttributes/HomebrewPackages) | Homebrew formulas and casks - unmanaged software that standard inventory misses |
| [SuperStatus](ExtensionAttributes/SuperStatus) | Current S.U.P.E.R. workflow state, normalised into simple categories |
| [JamfConnectUsers](ExtensionAttributes/JamfConnectUsers) | Which local accounts were created by Jamf Connect |
| [GoogleChromeVersion](ExtensionAttributes/GoogleChromeVersion) | Installed Chrome version |
| [SystemUptime](ExtensionAttributes/SystemUptime) | Days since the last restart (Integer) - a practical patch-compliance signal |

## Config Profiles

| Profile | Purpose |
|---|---|
| [ASH](ConfigProfiles/ASH) | Example A.S.H. profile (Davenport Labs): Zscaler, Falcon, Okta FastPass and FileVault required, user app reports on |
| [JamfConnectPrivilegeElevation](ConfigProfiles/JamfConnectPrivilegeElevation) | 15-minute self-service admin rights with a mandatory written justification |
| [VSCodeEnterpriseRestrictions](ConfigProfiles/VSCodeEnterpriseRestrictions) | VS Code extension allowlist and telemetry controls |

## Helpful Notes

[HelpfulNotes](HelpfulNotes): how to [re-enroll a Mac in Jamf](HelpfulNotes/reenroll-jamf.md), and the [docs and tools I keep bookmarked](HelpfulNotes/bookmarks.md).

---

## Controls and their evidence

Several of these are designed as pairs - a control that enforces something, and an Extension Attribute that proves it is working. "The profile is scoped" and "the thing is actually happening on this device" are different claims, and only the second one is evidence.

| Control | Verified by |
|---|---|
| [JamfConnectPrivilegeElevation](ConfigProfiles/JamfConnectPrivilegeElevation) | [PrivilegeElevationReasons](ExtensionAttributes/PrivilegeElevationReasons) |
| [VSCodeEnterpriseRestrictions](ConfigProfiles/VSCodeEnterpriseRestrictions) | [VSCodeExtensions](ExtensionAttributes/VSCodeExtensions) |
| FileVault enforcement | [SecureTokenUsers](ExtensionAttributes/SecureTokenUsers) |
| App Auto-Patch | [AppAutoPatchStatus](ExtensionAttributes/AppAutoPatchStatus) |
| [RestartMac](Scripts/RestartMac) | [SystemUptime](ExtensionAttributes/SystemUptime) |
| [A.S.H.](Scripts/AgentSelfHeal) | [ASHhealth](ExtensionAttributes/ASHhealth), [ASHstats](ExtensionAttributes/ASHstats) |
| AI app allowlist | [AIAppInventory](ExtensionAttributes/AIAppInventory) |

---

## Usage

Scripts are uploaded to **Jamf Pro → Settings → Scripts** and attached to a policy:

1. Add the script to Jamf Pro
2. Create a policy scoped to the target smart group
3. Set the trigger - Self Service, check-in, or enrollment complete
4. Test on a pilot group before fleet-wide deployment

Extension Attributes are added under **Settings → Computer Management → Extension Attributes** with input type *Script* and data type *String*.

Scripts taking Jamf parameters document them in their own README and at the top of the file. Parameters `$1`–`$3` are reserved by Jamf (mount point, computer name, username), so custom values start at `$4`.

## Notes

These run as root via the Jamf binary. Anything touching user-owned state - home directories, per-user application data, GUI dialogs - drops to the console user with `launchctl asuser` and `sudo -u`, because a root-context script acting on user state fails silently rather than loudly.

---

**Isaac Davenport** - IT Systems Engineer specializing in macOS fleet management and IAM
[github.com/IDavenportWA](https://github.com/IDavenportWA)
