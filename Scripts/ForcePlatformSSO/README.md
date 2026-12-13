# Force Platform SSO

**Detects Macs that never completed Platform SSO registration and drives the user through it.**

Apple's Platform SSO registration is user-initiated. On an already-enrolled Mac the configuration profile installs correctly while the registration prompt can go unseen - leaving the device with the profile present, registration incomplete and device trust never established. Nothing errors, and nothing in a dashboard shows it.

This script closes that gap without Jamf triggers, API calls or scope changes, so it runs on any device where the profile and Company Portal are already present.

---

## What the user sees

A prompt, a sign-in and a tick. One card stays open the whole time and ticks the steps off as they happen, so the user always knows what's done and what's next. No ticket, no walkthrough call.

| | |
|---|---|
| <img src="images/touch-id-gate.png" width="420"> | **1. Touch ID first.** Platform SSO binds its key to a fingerprint, so if none is enrolled the Touch ID settings open and this waits. **Abort** exits cleanly instead of starting a registration that would fail. Skipped with `$4 = no` or on a Mac without Touch ID. |
| <img src="images/status-card.png" width="420"> | **2. The checklist card.** Opens bottom-right, clear of the notification and the sign-in window, and greets the user by the first name on their account. Behind it, `AppSSOAgent` is restarted to bring back the registration prompt that was missed. The button is disabled on purpose: the only thing to click is the notification. With Focus on, the card says where to find it. |
| <img src="images/registration-notification.png" width="420"> | **3. The registration prompt.** The macOS notification the restart brings back. Clicking **Register** opens the identity provider sign-in. |
| <img src="images/status-finishing.png" width="420"> | **4. Finishing.** As soon as `registrationCompleted` is true, the first steps tick off and `jamfAAD` runs, so compliance is updated before the user is told they're done. |
| <img src="images/registration-complete.png" width="420"> | **5. All set.** Every step ticked, then the card closes itself and the script exits `0`. |
| <img src="images/registration-failed.png" width="420"> | **If it times out.** The card is replaced by what to try next, and the script exits `1` so the Jamf policy reports a failure instead of claiming success. |

---

## How it works

1. Installs or updates swiftDialog from GitHub, verifying the developer Team ID before install
2. Optionally enforces Touch ID enrolment, and enables Company Portal extensions best-effort
3. Shows a status card and restarts `AppSSOAgent` to re-fire the registration prompt
4. Polls `app-sso platform -s` for `registrationCompleted`, updating the card
5. On success runs `jamfAAD` and exits 0; on timeout shows a failure modal and exits 1

## Jamf parameters

| Parameter | Purpose |
|---|---|
| `$3` | Logged-in user (passed by Jamf) |
| `$4` | Check for Touch ID enrolment - default `yes` |
| `$5` | Run `jamfAAD` on error - default `yes` |
| `$6` | Maximum wait in seconds - default `300` |
| `$7` | Status card lifetime - defaults to `$6` + 30s |

## Deployment

Production use was against Microsoft Entra ID across a 300-device fleet; the flow was also validated against Okta in a developer tenant.

## Requirements

Platform SSO configuration profile and Company Portal already deployed.

## Screenshots

Windows 1, 2, 4, 5 and 6 are captured from a run of this script with the Platform SSO and Touch ID status calls stubbed, on a Mac without a Platform SSO profile. The notification (3) is from the production rollout.
