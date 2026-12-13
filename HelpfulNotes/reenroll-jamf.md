# Re-enrolling a Mac in Jamf Pro

Two methods. Use the supported route; keep the manual reset for the rare Mac where nothing else works and erasing isn't an option.

## Method 1: supported route (use this first)

Least disruptive first. None of these need SIP turned off.

1. **Renew the MDM profile from Jamf.** In the computer record, send the *Renew MDM Profile* command. Fixes most "checks in but won't take commands" cases without touching the Mac.
2. **Re-run Automated Device Enrollment.** If the Mac is assigned to your Jamf server in Apple Business Manager:
   ```bash
   sudo profiles renew -type enrollment
   ```
   The user approves the enrollment notification; the Mac re-enrolls and keeps its data.
3. **User-initiated enrollment.** For Macs not in Apple Business Manager: remove the old MDM profile if it's removable, then enroll at `https://<your-instance>.jamfcloud.com/enroll`.
4. **Erase.** *Erase All Content and Settings* (or a reinstall from Recovery); the Mac re-enrolls through Automated Device Enrollment on first boot.

## Method 2: manual profile store reset (break-glass only)

> **Warning.** This deletes **every** configuration profile on the Mac, security profiles included, and needs SIP off for a short time. The Mac is unmanaged and less protected until it re-enrolls. Use it only when Method 1 has failed, erasing isn't possible, and you have hands on the Mac.

1. Boot into Recovery: hold the power button (Apple silicon) or Command-R (Intel) at startup.
2. Utilities > Terminal:
   ```bash
   csrutil disable
   ```
3. Restart into macOS, open Terminal and remove the profile store:
   ```bash
   sudo rm -rf /var/db/ConfigurationProfiles/Store/*
   ```
4. Shut down, boot into Recovery again, and turn SIP back on:
   ```bash
   csrutil enable
   ```
5. Restart, confirm SIP is on, then re-enroll with step 2 or 3 of Method 1:
   ```bash
   csrutil status
   ```

Afterwards, check the Mac in Jamf: profiles redeployed, FileVault escrowed, and the security agents back in a healthy state.
