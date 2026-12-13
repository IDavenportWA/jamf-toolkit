# System Uptime

**Reports whole days since the last restart.**

Long uptime is a practical compliance signal: staged updates are not applied until a restart, so a Mac can report patched while still running the old kernel and frameworks.

Pairs with [RestartMac](../../Scripts/RestartMac), which computes uptime the same way (from `kern.boottime`) and escalates on the same day counts.

---

## Data type

Integer (days). Blank if the boot time can't be read.

## Smart groups

| Group | Criteria |
|---|---|
| Restart due | SystemUptime *more than* 6 |
| Restart overdue | SystemUptime *more than* 13 |
