# Recon Plus Policy

**Runs inventory and policy checks with live output in a swiftDialog window.**

Runs `jamf recon`, stops any other stuck `jamf` run, then runs `jamf policy`, showing live command output and per-step status in a single movable window.

Installs or updates swiftDialog from GitHub with Team ID verification, and cleans up its temp files via an exit trap.

---

## Self Service, not check-in

Run it manually with sudo, or from Self Service. Step 2 stops any other stuck `jamf` run but spares the one running this script, so a Self Service run finishes and logs normally. Don't attach it to a check-in trigger: it would interrupt whatever other policies are running.
