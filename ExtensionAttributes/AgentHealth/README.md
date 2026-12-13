# A.S.H. Health

**Reports whether every required app (EDR, VPN, DLP...) is actually working on this Mac, not just whether it was once installed.**

For each app in the [A.S.H.](../../Scripts/AgentSelfHeal) profile it checks: installed, running, every configured check, minimum version. Results:

| Result | Meaning |
|---|---|
| `Healthy (4 apps)` | Everything passes |
| `Unhealthy: Zscaler (not connected, day 3 of 14)` | Broken, inside the compliance deadline |
| `Unhealthy OVERDUE: Zscaler (not connected, day 16 of 14)` | Broken past the deadline |

<img src="../../Scripts/AgentSelfHeal/images/agent-health-ea.png" width="760">

It is the measuring half of A.S.H. Name it **A.S.H. Health** in Jamf:

- `A.S.H. Health` **like** `Unhealthy` is the repair queue (scope the self-heal policy to it)
- `A.S.H. Health` **like** `OVERDUE` is the out-of-compliance list (reporting, Conditional Access, a nudge from a human)

---

## Notes

- Use **like `Unhealthy`**, not "not like `Healthy`". Jamf's *like* is a case-insensitive substring match, and "Unhealthy" contains "healthy".
- Reads the same configuration profile as A.S.H., and the day count from its state file. With no profile it measures the built-in CrowdStrike Falcon default.
- Every check runs with a hard timeout (`CheckTimeoutSeconds`, default 30), so a hung agent can't stall recon.
- The config and check code is one block shared with AgentSelfHeal.sh; CI fails if the two drift apart.

## Data type

String.
