# Verification

Run `zsh Tests/run-checks.sh` for deterministic behavior checks and
`zsh Tests/run-ui-checks.sh [simulator-UDID]` for the actual departure-details UI.
The regression suite is a standard Swift package with a shared production target
(`PATCOLogic`) and an XCTest target. Existing check groups are registered in
`RegressionTests`; new focused tests use XCTest directly. Assertions report through
XCTest rather than terminating the test process. Four process-boundary checks retain
executable preconditions: a shared helper is built once, and XCTest checks its exit
status. Real child processes preserve the locking, race and killed-writer coverage.

The runner uses a reusable temporary build folder to avoid signing metadata inherited
from macOS Documents folders. Set `PATCO_CHECK_BUILD` to choose another location.
Pass standard Swift test options, for example:
`zsh Tests/run-checks.sh --filter JourneyWorkflowTests`.
Tests run serially because some legacy checks exercise process-wide caches.
Optional special-schedule fixtures use `PATCO_TEST_SCHEDULE_PDF` and
`PATCO_TEST_SCHEDULE_PAGE`, not XCTest command-line arguments.

The UI script chooses an installed iPhone simulator when no ID is supplied.
Xcode must have an iOS simulator runtime installed. The GitHub workflow runs both.

## Coverage

| Risk | Executable coverage |
| --- | --- |
| Home-screen launch redraw loop | JourneyUITests launches the real ContentView, opens/closes a departure and repeats after relaunch; SavedRoutesCheck verifies preference reads and unchanged writes do not publish updates |
| Extracted home-screen controls | JourneyUITests reverses/restores the route, expands/collapses the route editor, dismisses the date picker and selects Today through the normal app entry point |
| Home reachability presentation | HomeReachabilityCheck executes the production snapshot model with fixed observation times, future-date browsing, denied permission, stale guidance, station presence, one-hour list limits and temporary station routes |
| Journey handling while browsing | JourneyWorkflowTests executes the real workflow, arrival gate and isolated route persistence; verifies completion, duplicate suppression, signal loss and publish-before-reload effects |
| Targeted screen observation | ServiceObservationTests verifies location changes do not invalidate permission readers and shortcut settings do not invalidate saved-route readers |
| Trip-detail snapshot | TripDetailPresentationCheck executes both directions, pre-trip hiding, retained scheduled times, next-stop progress, three-minute delay, expired evidence, mismatched trip keys and destination completion |
| Route selection and secondary details | JourneyUITests changes both route endpoints through the real station menus and expands fares to verify separate departure/destination information |
| Startup and foreground GPS blocked by networking | StartupJourneyIntegrationCheck uses the real location provider and refresh coordinator with an OS-manager double and a suspended network lane |
| Tracking without a Live Activity, restart, cancel, manual arrival | JourneyUITests taps the real screen/controller and relaunches the app with the same persisted journey |
| Tracking effects and display replacement failures | TrackingActionsTests executes isolated route commits and injected effects: cancellation ordering, arrival synchronization, rejected commits, failed requests, rejected replacements and successful replacement ordering. These replace the tracking source-string checks. |
| Progress-store isolation and restoration | TripProgressStoreTests exercises the actual observable store: separate route directories and preferences, controlled-clock expiration, legacy migration, rejected starts, cancellation, explicit restart, recording and relaunch. No ActivityKit runtime is needed. |
| Home route presentation transitions | HomeRouteTransitionTests covers arrival, recovery, manual selection, temporary routes, initial synchronization and duplicate revisions. |
| Signal loss and scheduled versus estimated times | MorningRideReplayCheck, TripArrivalEstimateCheck, and JourneyUITests |
| Competing app/widget updates | LocationRaceCheck launches 96 process actions, including stale revisions; RouteProcessRecoveryCheck kills a lock-holding writer before and after commit |
| Corrupt state and failed writes | RoutePersistenceCheck verifies backup recovery, preserved damaged bytes and rejected writes |
| Map follow/pan and large text | JourneyUITests tests the real map control and largest accessibility text category; TripMapFocusCheck tests station framing in both directions |
| Presentation services | PresentationControllersCheck injects Maps results, a clock, an isolated cache, a suspended timer and a reload spy; verifies stale-response rejection, cache expiry, failure ordering and coalesced reloads |
| Diagnostic context | StructuredDiagnosticsCheck verifies legacy decoding, correlation fields, original observation time, confidence and JSON-lines sharing; EstimatedArrivalCheck verifies inferred-arrival confidence |
| ETA assumptions | TripArrivalEstimateCheck checks both directions, exact 15-second GPS and 120-second anchor expiry, future timestamps, missing geometry/schedules, persisted evidence and displayed-minute delay labels |

JourneyLifecycleCheck, AppLocationIntegrationCheck, TripProgressCheck,
TripMapFocusCheck, TripSpeedCheck, TripArrivalEstimateCheck and EstimatedArrivalCheck no longer inspect
Swift source text. Their journey behavior is covered by model, integration and
UI assertions. Other legacy source checks remain supplemental lint; they are not
evidence that an interaction works.

PresentationControllersCheck also verifies property-level Observation: publishing
a driving estimate notifies its readers without invalidating walking-only readers.

## Ride Fixtures

`Fixtures/morning-2026-10-22.json` is reconstructed from the user-provided morning
ride logs, not a raw GPS recording. It preserves relative timing, named stops,
reported distance, accuracy and speed. Because coordinates were absent, each
point is placed north of the named station at its reported distance. Expected
progress follows the observed accepted stops. No home/work coordinates or device
identifiers are stored. It is not evidence of physical arrival accuracy.

The replay runs with and without decoding persisted progress after every reading.
It verifies duplicate rejection, delayed destination detection, station-position
floors and a separately labeled synthetic five-minute blackout. Existing
`location-trip-replays.json` scenarios cover additional route and relaunch cases.
Add recordings as separate fixtures with provenance and expected outcomes; do not
rewrite expectations merely to make a regression pass.

## UI Isolation and Limits

UI fixtures are compiled only in Debug simulator builds. Each test has its own
route directory and preferences suite; relaunch within one test reuses that
directory. A denied-permission location-manager double prevents GPS variability.
The screen, controller, persistence and map are production code.
No fixture switches ship in the device Release build.

The suite does not verify WidgetKit's on-screen refresh delivery, real ActivityKit
presentation, physical GPS quality or all VoiceOver gestures. Those still require
device checks. Large-text tests verify control reachability, not every possible
layout. The UI report includes screenshots and is retained as a CI artifact.

## Controller and Dependency Regression Checks

- `ScheduleReliabilityTests`: rejects unrecognized/truncated special-schedule
  listings, distinguishes a validated empty listing, isolates failures per date,
  preserves failed-date caches, propagates cancellation, and verifies atomic GTFS
  snapshot writes plus legacy-cache migration. `GTFSUpdateServiceCheck` also
  verifies retry after a backward clock adjustment.

- `YearBoundaryTests`: December 31 service continuing into January 1, prior-day
  24:xx departures, January 1 special-schedule precedence, explicit-year PDF link
  dates, widget midnight entries and spoken labels, persisted tracking recovery,
  and holiday exception dates contributing to feed validity. Undated links are
  deliberately not assigned a guessed year.

- `NovemberSchedulePDFTests`: imports the actual Nov. 1, 2026 PDF fixture,
  retaining all 60 trips per direction. The explicit EST marker resolves earlier
  repeated-hour rows to EDT and later rows to EST independently per direction.
  Tests cover persistence, second-hour upcoming departures, midnight rollover,
  unmarked ambiguity, and nonexistent spring clock times. Printed times remain
  literal: the first eastbound 1:34 AM to 2:02 AM spans 88 elapsed minutes.
  Backward-clock rows without per-stop DST evidence reject the PDF rather than
  invent next-day arrivals; PM-to-AM midnight crossings remain supported.
  Parser cache version 5 discards old-format records on migration, including
  untouched dates, and fresh previous-day fetches replace retained copies.
  Cache tests use isolated UserDefaults suites.

- `JourneyLocationControllerCheck`: real arrival evidence with isolated route
  persistence; future-date planning, station quality, committed completion,
  duplicate callbacks and obsolete route revisions.
- `GTFSUpdateServiceCheck`: injected transport/archive/cache/preferences with real
  parsing and validation; successful and unchanged updates, throttling, network,
  extraction and save failures, and retry recovery.
- `RoutePreferencesCheck`: isolated preference storage, route-selection delegation,
  transient-state expiry and cleanup without losing the saved route.

- Full release gate: `python3 Tests/release/run.py`. See
  [RELEASE_TESTING.md](RELEASE_TESTING.md) for the app/widget behavior matrix,
  report interpretation, dedicated simulators, and remaining physical-device checks.
- `ReleaseJourneyScenarioTests`: every station pair offline, 720 seeded app/widget
  actions, damaged snapshot recovery, and time-advancing widget departure selection.
- `ReliabilityReleaseTests`: November 19 Westmont/Haddonfield sequence and boundary
  distances (synthetic coordinates, not a raw GPS replay); duplicate and delayed
  readings, bounded temporary-selection retention, route identity in both
  directions, obsolete widget actions, and cancellation persistence. Arrival
  thresholds are unchanged. Diagnostic retention reserves 400 transition events
  and 100 routine samples; equivalent routine messages are sampled every 15 seconds.
- `WidgetRecoveryTests` also checks independent Home Screen/Lock Screen recovery
  after repeated interruptions and late completions. These tests exercise timeline
  preparation, not an acknowledgment that iOS rendered a widget.
- `TripProgressStoreTests` also combines offline reconstruction, retained accepted
  progress, widget-side cancellation, delayed app updates, asynchronous startup,
  and rejection of uncommitted progress after a failed write.
- `RouteBackgroundMigrationTests`: blocked storage with a responsive main actor,
  ordered UI commands across suspension, recoverable route-lock contention, and
  rejection of a stale arrival when a widget changes the route during an await.
  `LockScreenRouteSyncCheck` verifies snapshot/timeline preparation is dispatched
  off the main actor while retaining cached-route priority.
- `WidgetPreparationTests`: cumulative optional-work budget, the existing 24-hour
  fallback timeline ending in an explicit refresh state, captured revision wiring
  for both widget providers, and cached schedule fallback. The policy adds no GPS
  polls or timeline reloads. Final rendering still depends on WidgetKit delivery.
