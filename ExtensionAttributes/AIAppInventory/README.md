# AI App Inventory

**Lists every AI app, agentic coding CLI and local-model runtime on a Mac, with versions.**

An AI allowlist starts with a count. Before approving or blocking anything you need to know what is already installed, and on a fleet of any size that number is always higher than expected. This EA produces that count from inventory, so the first report is a smart group rather than a survey.

Looks in `/Applications`, each user's `~/Applications`, and the common CLI install paths (Homebrew, `/usr/local/bin`, `~/.local/bin`, npm and bun globals). Output is `None found` or one line per hit:

```
ChatGPT 26.1209.32027
Claude 19.9903.1
claude (CLI, /opt/homebrew/bin)
```

---

## Notes

The app and CLI names are two lists at the top of the script; add to them as new tools appear. Pair it with [VSCodeEnterpriseRestrictions](../../ConfigProfiles/VSCodeEnterpriseRestrictions) for the IDE side and [VSCodeExtensions](../VSCodeExtensions) to see which AI extensions are installed. A smart group per unapproved app gives you both the scope for a removal policy and the number to report.

## Data type

String.
