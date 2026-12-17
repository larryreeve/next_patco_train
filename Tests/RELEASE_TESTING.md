# Release Confidence Suite

Run from the repository root:

```sh
python3 Tests/release/run.py
```

This runs every core XCTest, an unsigned Release build of the app and widget
extension, and the full user-flow UI suite on two existing iPhone simulators.
The default matrix prefers devices named `iPhone ... - PATCO Release` when two
are available; otherwise it uses the booted/newest phone and a compact phone on
the oldest installed iOS runtime. No devices are erased and nothing is uploaded.
Use dedicated test simulators: UI tests change the installed app's settings.

```sh
# Explicit matrix; repeat --device with simulator UUIDs.
python3 Tests/release/run.py --device FIRST_UUID --device SECOND_UUID

# Faster development check, not a complete release gate.
python3 Tests/release/run.py --core-only
```

## Results and Release Decision

Each run creates a new `TestResults/<UTC timestamp>/` directory with `report.md`,
`report.json`, command logs, core xUnit XML, and per-device `.xcresult` bundles.
UI bundles retain screenshots and code coverage. Open a bundle in Xcode to
inspect failures, attachments and coverage. The report identifies the source
fingerprint, commit, dirty working tree, Xcode version and tested devices.

- Exit 0 / PASS: all requested automated gates passed on at least two devices.
- Exit 1 / FAIL: a build/test failed, timed out, discovered too few tests, or did
  not produce a readable result. Do not release until explained and corrected.
- Exit 2 / REVIEW: UI tests were skipped, or only a partial matrix was requested.
  Investigate every skipped scenario. The optional live PATCO network check is
  the only automatically allowed core skip.
- RUNNING: unfinished report, never a release approval.

There are no automatic retries that turn a flaky failure green. Keep the first
failure, fix its cause, then run the entire gate again in a new output folder.
Do not change source during a final gate run. Run again after any changes.
The gate requires at least 145 core and 30 UI tests per device; deliberate suite
restructuring must update these documented discovery checks.

## Coverage Map

| Rider behavior / failure | Automated coverage |
| --- | --- |
| Launch, choose train, browse details, reopen app | Normal-launch UI tests |
| Start commute, background, terminate, reopen, cancel | Full-commute UI and persistence tests |
| Start/cancel repeatedly, return through home shortcut | Repeated-cycle UI test |
| Route selection, date browsing, last train, station map | Full UI suite; browsing preserves route assertions |
| Large accessibility text, reachable controls, map following | Existing accessibility and map UI tests |
| Weak GPS, signal loss, underground estimates, arrival confirmation | UI fixtures plus real production location/evidence tests |
| Every origin/destination pair, both directions | All-station-pair offline widget snapshot assertions |
| App/widget reversals, late refreshes, relaunches | 12 reproducible seeds x 60 interleaved operations |
| Damaged widget snapshot | Empty, truncated and incompatible payload recovery |
| Departures advance while offline | Future timeline entries exclude past trains and invented guidance |
| Widget upgrade, interrupted work, older completion | Independent Home Screen/Lock Screen recovery tests |
| Slow schedules/Maps, route changes while preparing | Deadline tests, shared-state race tests, provider-wiring assertions |
| Schedule changes, midnight, DST, expired caches | Existing schedule, November PDF, year-boundary and upgrade tests |
| Same-URL PDF corrections, withdrawn specials, overnight corrections | Atomic special-schedule snapshot and actual departure-selection tests |
| Failed checks, cancellation, interrupted refresh, late app/widget completion | Per-day attempt/success tracking, retry, request-identity and revision rejection tests |
| Failed lookup versus verified regular timetable | Verification expiry, empty-cache failure and recovery tests |
| Cancel/arrive/restart and stale updates | Journey workflow, tracking action and recovery tests |

The seeded tests use real persistence and schedule logic with isolated temporary
directories. Failure messages include seed, step and action. GPS replay tests use
explicit synthetic readings; they are not recordings of physical train travel.
Provider-wiring checks inspect source and are weaker than executing WidgetKit.
The UI suite includes both real home-screen flows and focused trip-detail fixtures.
Reminder availability and permission prompts can vary; skips require review.

## Five-Minute Owner Check Before TestFlight Promotion

Automation cannot guarantee iOS background delivery. No outside testers are
required for this short check on your own phone:

1. Upgrade over the previous build without uninstalling. Before opening the app,
   confirm the Home Screen still shows the saved route and upcoming trains.
2. With location enabled and a network connection, tap refresh on the medium
   widget three times, waiting for each result. The hourglass should clear and
   the location time should advance even if the recommended train stays the same.
   Repeat with two quick taps; the newest result must persist. If stuck, note the
   tap times and capture the screen and diagnostics. Match the request ID from
   "Widget refresh handed off" to "Home Screen manual refresh". A prepared result
   does not prove the phone redrew it.
3. Inspect small/medium Home Screen and rectangular Lock Screen widgets. Reverse
   the route, open the app from each, and confirm consistent endpoints.
4. Enable airplane mode. Refresh the widget. Valid saved schedules should remain
   usable, and estimates must not be presented as newly verified. Restore the
   connection and confirm a new tap recovers without removing the widget.
5. Start tracking, lock the phone, reopen, cancel, and reopen again. No active trip
   or Live Activity should return after cancellation.
6. Check large text, denied location, and re-enabled location. Confirm controls
   remain usable and the app does not claim an unverified destination arrival.

Physical GPS/tunnel performance, battery use over a trip, notification delivery,
real widget redraw timing and signed/TestFlight installation remain device checks.
This project supports iOS 17: an iOS 17 device/runtime is still needed to verify
the minimum supported OS when only newer simulators are installed.
Live PATCO website/parser availability is a separate opt-in online check; an
offline passing suite does not prove that today's remote website is reachable.
