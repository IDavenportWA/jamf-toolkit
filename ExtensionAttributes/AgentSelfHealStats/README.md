# A.S.H. Stats

**Three Extension Attributes that turn [A.S.H. (Agent Self-Heal)](../../Scripts/AgentSelfHeal) runs into numbers: is it still running, how much is it fixing, and who keeps saying "Later".**

<img src="../../Scripts/AgentSelfHeal/images/agent-self-heal-stats.png" width="760">

| EA | Data type | Output | Smart group or report |
|---|---|---|---|
| [AgentSelfHealLastRun.sh](AgentSelfHealLastRun.sh) | Date | `2026-12-13 09:00:12`, blank = never ran | **Last Run more than 3 days ago**: the self-heal policy has quietly stopped on these Macs |
| [AgentSelfHealRepairs.sh](AgentSelfHealRepairs.sh) | Integer | `5` | **Fleet total** in an Advanced Computer Search = tickets the automation avoided this month. **More than 4** = an app that keeps breaking on that Mac; fix the cause |
| [AgentSelfHealDeferrals.sh](AgentSelfHealDeferrals.sh) | String | `0 this month` or `2 this month: Microsoft Teams 2` | **not like `0 this month`**: users to talk to before their deferrals run out |

[A.S.H. Health](../AgentHealth) says whether a Mac is healthy *now*. These say how well the repair loop is working over time.

---

## Notes

- Name them **A.S.H. Last Run**, **A.S.H. Repairs** and **A.S.H. Deferrals** in Jamf, so they sort next to **A.S.H. Health**.
- Needs A.S.H. 1.2 or later, which keeps the counts in `/Library/Management/AgentSelfHeal/state.plist`: a last-run time, plus repairs and deferrals per app per calendar month.
- Counts reset on the 1st (a new month key); the script keeps the current month and the two before it, so the file stays tiny.
- A repair counts when an app was broken at the start of a run and passes every check after a restart or reinstall. A deferral counts when the user picks **Later** or lets the prompt time out.
- Dry runs (`$4` = `dryrun`) record nothing.
