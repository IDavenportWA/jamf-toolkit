# A.S.H. (Agent Self-Heal) profile

**A ready-to-upload example profile for [A.S.H.](../../Scripts/AgentSelfHeal), for a sample company, Davenport Labs.**

[ASH-DavenportLabs.example.mobileconfig](ASH-DavenportLabs.example.mobileconfig) sets the preference domain `com.github.idavenportwa.agentselfheal`:

| Area | Setting |
|---|---|
| Required apps | Zscaler, CrowdStrike Falcon, Okta Verify (FastPass), FileVault |
| Repair and escalation | 3 failed runs, then a Slack webhook; 14-day compliance deadline |
| Support | Jira Service Management portal (ticket pre-filled with the app name), Slack channel, phone, email |
| Users reporting an app | On from Self Service, with Browse and Magic reboot |

Upload it in Jamf Pro under **Computers > Configuration Profiles > Upload**, scope it with the A.S.H. policy, and replace the URLs, webhook and triggers with your own.

---

## What it looks like

A dry run of A.S.H. reading this profile on a test Mac that has none of the three agents installed. FileVault is on, so it passes:

<img src="images/profile-dry-run.png" width="760">

The pop-ups users get with this profile's settings (support contacts, Self Service app list, Davenport Labs wording). The agents' broken states were simulated on a test Mac:

| | | |
|---|---|---|
| <img src="../../Scripts/AgentSelfHeal/images/prompt.png" width="290"> | <img src="../../Scripts/AgentSelfHeal/images/couldnt-fix.png" width="290"> | <img src="../../Scripts/AgentSelfHeal/images/self-service-apps.png" width="290"> |
| Zscaler asks before it reinstalls (`PromptBeforeReinstall`) | Couldn't fix: every support contact from the profile | Self Service: the apps users can report |

---

## Notes

- The same file is kept next to the script in [Scripts/AgentSelfHeal](../../Scripts/AgentSelfHeal/ASH-DavenportLabs.example.mobileconfig). CI fails if the two copies differ.
- Run each check command by hand on a test Mac (exit 0 = healthy) before you scope it: agent output changes between versions.
- The Zscaler and Okta checks are basic: the tunnel process is running, and Okta Verify is running. Add a sign-in or device-registration check for your tenant if you have one.
- Every key is documented, with comments, in the [example plist](../../Scripts/AgentSelfHeal/com.github.idavenportwa.agentselfheal.example.plist).
