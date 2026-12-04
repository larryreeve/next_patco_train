# Version 1.4.0 Build 111 Verification

Date: December 2, 2026. Automated verification passed across the successful runs
listed below. Public release is not approved by this report.

## Candidate

- App and widget: 1.4.0 (111).
- Working tree based on `cc9593dbadcc8d8213a2c8525e3c1878c46d58b6`, with uncommitted changes.
- Tested source fingerprint: `d6a97b39bfb7c41d436845ea77aafc29862d1fcef6603a49118414b81274393d`.
- Signed archive: `/tmp/NextPATCOTrain-build111.xcarchive`.
- No app-source changes between the successful newer-device suite, clean older-device suite, and archive.

## Results

| Check | Result | Evidence |
| --- | --- | --- |
| Core regression tests | 246 passed, zero failures/skips | `/tmp/patco-build111-release-matrix/core.log` |
| Release app and widget build | Passed | `/tmp/patco-build111-release-matrix/release-build.log` |
| iPhone 18 Pro, iOS 27.0 | 52 UI tests passed, zero failures/skips | `/tmp/patco-build111-release-matrix/ui-1.xcresult` |
| iPhone 16e, iOS 18.5, clean build | 52 UI tests passed, zero failures/skips | `/tmp/patco-build111-clean-older-full.xcresult` |
| Signed archive | Passed, including strict signature verification | `/tmp/patco-build111-archive.log` |
| Bluetooth exclusion | No CoreBluetooth linkage or central-manager/peripheral API strings in archived app or widget | Archive binaries inspected using `otool` and `strings` |
| Bluetooth UI and permission flow | Diagnostics entry absent; starting trip tracking produced no Bluetooth prompt in both simulator suites | UI results above |
| Live December 2 and 3 PDFs | Each parsed and applied: 82 westbound and 80 eastbound trips | Live verification output in core log |
| Per-day schedule failure isolation | Passed | Schedule reliability tests in core log |

The live test checks that parsed terminal departure/arrival times become actual
special-schedule departures in the schedule store, not just that PDF text is readable.

## Changes During Verification

- Fixed recovery after a coarse location reading incorrectly latched departure from an
  unconfirmed intermediate station. A new stopped-reading confirmation is still required;
  confirmed stations and destination-arrival safeguards remain protected.
- Updated stale tests for the current widget refresh behavior, arrival wording, and
  Bluetooth release exclusion.
- Made UI navigation helpers wait for stable controls, use explicit route-panel state,
  and scroll in the appropriate direction.
- Fixed the test runner's device selection so a booted older simulator cannot silently
  replace the intended two-version matrix.
- Added the special-schedule PDF fix to the local App Store release-note draft.

## Failed Attempts Retained

The original matrix report at `/tmp/patco-build111-release-matrix/report.md` remains
FAIL: its older-device run failed one station-picker test and logged the earlier helper
behavior. A fresh derived-data build and reinstall of the automation runner resolved
that mismatch without changing app or test source. The targeted station-picker check
then passed, followed by all 52 older-device UI tests. The exact cache/runner mechanism
was not established. Do not represent the original matrix report as passing.

Earlier failures and interrupted runs are retained in their respective `/tmp/patco-build111-*`
folders. This report combines the verified successful runs above; it does not erase failures.

## Remaining Release Checks

- Confirm App Store Connect finishes processing build 111 without the Bluetooth purpose-string warning.
- Install the processed distribution build over 1.3 on a real phone; confirm saved routes,
  settings, and installed widgets are preserved.
- Verify repeated widget refresh, reversal, and travel-mode changes on the phone;
  simulator/provider tests do not establish actual WidgetKit redraw delivery.
- Verify real-device location permissions, trip tracking, Live Activities, and no Bluetooth prompt.
- iOS 17 minimum-version runtime testing remains unperformed; no iOS 17 simulator was available.
- Review final store metadata and screenshots, then explicitly choose App Review submission
  and release timing. No public release is authorized by an upload alone.

Upload status: succeeded December 2, 2026 at 15:28:45 Eastern. App Store Connect
reported that the uploaded package is processing. Processing completion and any
subsequent warnings remain unverified. See `/tmp/patco-build111-upload.log`.
No App Review submission or public release was performed.
