# Agent Health

**Reports whether a security agent is actually working on this Mac, not just whether it was once installed.**

Checks four things in order: installed, running, licensed, and at or above a minimum version. Returns `Healthy (7.18.19106.0)` or `Unhealthy:` followed by every check that failed, for example `Unhealthy: not licensed; outdated (6.51.1 < 7.0)`.

It is the measuring half of [AgentSelfHeal](../../Scripts/AgentSelfHeal): a smart group of `AgentHealth` **like** `Unhealthy` is the repair queue.

---

## Notes

Use **like `Unhealthy`** for the smart group, not "not like `Healthy`". Jamf's *like* is a case-insensitive substring match, and "Unhealthy" contains "healthy".

Ships set up for CrowdStrike Falcon (`falconctl stats agent_info`). The checks are four short functions in the AGENT PROFILE block; swap them to measure another agent, and keep the copy in AgentSelfHeal in step. Raise `MIN_VERSION` to match your N-1 sensor policy.

## Data type

String.
