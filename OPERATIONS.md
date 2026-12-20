# Operational Reference

## Internal TestFlight deployment

Sign in to Xcode for signing and upload. Configure ASC_KEY_ID, ASC_ISSUER_ID
and ASC_KEY_PATH (absolute path to the private .p8 file) in the deployment
environment for an App Store Connect team key with permission to manage
internal TestFlight builds. Keep the key outside the repository.

- Upload without running tests: `ruby Tools/deploy.rb 1.6.0 265` (substitute the intended version and unused build number).
- Already uploaded: `ruby Tools/deploy.rb --resume 1.6.0 264` (use the actual uploaded version and number). This can assign the build but never uploads it again.

The command polls every 30 seconds for up to 45 minutes. It allows 90 seconds
after processing for automatic assignment before adding a missing build to
NextPatcoTrain Internal Testers only. Success requires both group membership
and active internal testing. Resolve any compliance or access issues in App
Store Connect before resuming. External distribution is unchanged.

## Year-End 1.4 Release Gate

Automated coverage in `YearBoundaryTests` verifies December 31, 2026 through
January 1, 2027 using synthetic schedules, independent of the machine clock.
Added-service holiday exceptions with matching trips contribute to feed validity;
removal exceptions and orphaned service IDs do not extend it. PDF service dates
come from explicit-year website link titles, not abbreviated PDF headings.

Before public submission, complete these device checks (not satisfied by unit tests):

- Upgrade from public 1.3 without uninstalling; verify saved routes, settings,
  cached schedules and tracking recovery. Repeat online and offline.
- Verify launch/background location refresh, reachability freshness, cancellation,
  arrival and return-route behavior on a real journey.
- Verify Home/Lock Screen widgets and Live Activity presentation across midnight
  with a controlled test schedule; timeline preparation does not prove redraw.
- Check the actual published Christmas/New Year schedules when available. The
  synthetic tests do not certify PATCO's future PDFs or holiday service choices.
- Confirm failed downloads are surfaced, valid cached data is retained, and an
  expired feed is not described as freshly verified.
- Review privacy/license disclosures and support copy; complete specification
  and release notes, then commit and tag the exact tested release source.
- Create an App Store-eligible archive. TestFlight 1.4.0 (7) was internal-only;
  it does not include the subsequent holiday feed-validity change.

## State Ownership

Schedule refreshes validate PATCO's special-schedule section before treating a
missing date as authoritative. Unrecognized pages or entries are failures, not
evidence that regular service should replace a cached special schedule. PDF fetches
complete independently per date; only successful dates replace cached records.
Partial failures remain visible to callers.

The GTFS cache publishes `Schedules/snapshot.json` with the feed and metadata in a
single atomic replacement. Readers load the pair together. Older separate files
remain a read-only upgrade fallback until a snapshot exists; a corrupt snapshot
does not resurrect that older data. Failed writes preserve the previous snapshot.
Automatic GTFS checks retry when a saved attempt timestamp is in the future.

Live app views use `LiveTimeline` to sample current time on every render. The timer
only requests redraws: its previous tick must not be used to judge a newer GPS fix
or Maps response. Tests can supply a fixed clock; production freshness limits stay
unchanged. Widget timelines intentionally evaluate their scheduled entry dates
and do not use this live-screen wrapper.

App tracking commands pass their progress store explicitly to platform effects.
`TrackingActions` owns commit-before-effect ordering, while ActivityKit stays in
the app adapter. Failed display replacement leaves the existing display intact.

The progress store and tracking commands share the same `JourneyRouteStore`.
Its production adapter preserves the existing cross-process transactions; tests
can use independent directories without touching the live route. The progress
store samples its injected clock for migration, expiration and location evidence.
Live Activity recovery is supplied by the app adapter, not performed by the store.
`HomeRouteTransition` describes effects after a committed revision is observed;
it does not commit routes or infer arrival from station proximity.

| State | Authority | Readers and boundaries |
| --- | --- | --- |
| Selected route, revision, saved endpoints, temporary station route | `SharedRouteCoordinator.Route`, committed through its locked transaction and `SharedRoutePersistence` | App and widgets reread the committed revision. Temporary browsing must not replace the active journey. A cached view is not a route authority. |
| Journey lifecycle | `JourneyCoordinator`, persisted as `Route.journey` | `TripTrackingController` handles app commands. Arrival, cancellation and expiry reconcile in the shared transaction; a late callback cannot resurrect a terminal journey. |
| Observed/inferred passed stations and position | `Route.journeyProgress`; `TripProgressStore` is the app-side projection | `TripLocationProgress` evaluates evidence. Backfilled passed stops are not new observations. The map cannot regress behind accepted progress in the journey direction. |
| Location observations | `LocationProvider` in the app; `WidgetLocationProvider` in the extension | `SharedCurrentLocationCache` transfers timestamped observations. A cached fix retains its original timestamp; reading it is not a new observation. |
| Reachability mode and travel time | `SharedReachabilityModeStore`; `SharedTravelTimeEstimateCache` | `TravelEstimateController` and `WidgetTravelTimeEstimator` request Maps results. They reject obsolete route/location responses and protect newer cache writes from older failures. Reachability is travel to the departure station, not the train's destination ETA. |
| Published departures and reachability | `SharedTripState.Snapshot`, associated with its route revision | A delivery snapshot, not a source of journey transitions. App/widget displays must reject mismatched revisions and expire old guidance. |
| Displayed destination/stop ETA | Derived by `TripLocationProgress.arrivalEstimate`; not independent persisted truth | `DepartureDetailView` requires an active tracked journey and a valid departure. Scheduled times remain distinct and are never overwritten by an estimate. |
| Widget delivery | `WidgetReloadCoordinator` publishes before requesting a reload; WidgetKit controls delivery | A reload request or prepared timeline does not prove an on-screen redraw. Live Activities are presentation, not journey ownership. |

When diagnosing disagreement, compare route revisions first, then journey ID and
the observation timestamp. Do not reconcile by whichever screen refreshed most
recently. Terminal journey state and committed route data outrank stale UI caches.

## App Boundaries

`JourneyStationEvidence` owns strict presence and underground station evidence.
`JourneyArrivalController` evaluates destination evidence and commits the return
route using an injected route reader, evidence check, commit operation and logger.
It returns a completion only after the commit succeeds. `HomeRouteController` applies that
result to presentation, location tracking and announcements; it no longer keeps
a second destination-arrival gate. The shared transaction remains authoritative.

`ContentView` retains one observable `HomeScreenModel` and wires lifecycle events.
The model composes route and schedule controllers and a reachability value snapshot;
views do not own duplicate route state. Schedule, location, alerts, saved routes,
refresh and travel estimates use property-level Observation directly. There is no
broad service-change counter or Combine forwarding subscription. Route-controller callbacks and
location callbacks capture the screen model weakly. The schedule controller does
not own or cancel the active journey when the user browses another day.

Home sections read their route, schedule and reachability owners directly instead
of forwarding every property through the screen model. The screen model accepts
its trip-progress, location, alerts, saved-route, refresh, travel-estimate and reload services at
initialization. Required route effects are supplied at construction, not attached
later with no-op defaults. The same trip-progress instance flows to route handling
and the departure sheet; the live shared instance is selected at composition boundaries.

`JourneyLocationWorkflow` owns recording and route reconciliation on location callbacks.
When browsing another date, it still resolves the active journey, ends tracking on
committed arrival, publishes the matching snapshot, and only then requests a widget
reload. A small progress-recording contract, isolated route directory, clock, and
explicit output effects allow behavioral tests without GPS, ActivityKit or user storage.
Today-only station presentation remains in the route controller.

`TripDetailPresentation` validates trip identity and derives scheduled labels,
remaining stops and estimates from one immutable snapshot. Summary and stop-list
rendering share those rules. `TripRouteMap` owns only camera state; user panning
pauses following until the follow action is selected. Tracking commands and
confirmation prompts stay in the sheet, with transitions delegated to the existing
tracking controller.

`RoutePreferences` owns legacy saved-route fallback and temporary/manual selection
preferences outside the screen. Preferences, clock and route operations can be
replaced per instance. App Intents use the same production adapter.

`PATCOGTFSUpdateService` receives network transport, archive extraction, preferences
and feed-cache operations at initialization. `PATCOGTFSAdapters.swift` is the
production wiring for URLSession, ZIPFoundation and shared cache storage. Tests
exercise the real parsing/validation pipeline without network or shared writes.
An in-flight update cannot overlap another update on the same service instance.
These boundaries do not make every app service injectable: ActivityKit command
helpers and the shared trip-progress projection remain platform-facing adapters.

## ETA Contract

The estimator is schedule-based, not a constant-current-speed extrapolation and
not a live rail-dispatch prediction. It assumes the observed schedule offset will
persist through the remaining journey. It cannot predict future holds, dwell time
changes, dispatch decisions, skipped stops or recovery of a delay.

1. Use the selected trip's service-date schedule, including applicable special
   schedules. Intermediate ETA anchors use scheduled **arrival** times; the origin
   uses departure and the destination uses arrival. The intermediate row's retained
   scheduled label is its **departure**, so it is not necessarily the same event as
   that row's estimated arrival.
2. For usable GPS, project the displayed train position onto route geometry. It
   must be within 150 m of the route. Between adjacent stations A and B, interpolate
   their scheduled times by along-track distance:
   `scheduledPosition = A.time + fraction * (B.time - A.time)`.
3. Compute `offset = observationTime - scheduledPosition`, then
   `destinationETA = scheduledDestinationArrival + offset`. This uses the fix's
   timestamp, not the callback time or the UI refresh time. GPS is fresh through
   15 seconds, inclusive; future timestamps are not fresh.
4. If GPS cannot support an estimate, a directly observed station anchor can supply
   `offset = anchorObservationTime - scheduledStationArrival`. Accepted underground
   station estimates may also supply an anchor and retain their estimated label.
   Backfilled stops never create anchors. Anchor freshness is 120 seconds inclusive.
5. Remaining-stop ETAs use the same offset against each stop's scheduled arrival.
   Do not display an ETA that is already in the past or one beyond the destination's
   scheduled position. Do not estimate before scheduled departure or after the
   destination is completed. Missing required endpoints/geometry/evidence yields no
   estimate rather than an invented position.
6. When evidence expires, keep the schedule visible and fall back to last-known
   map progress. Do not advance the observation clock on redraw or cache reuse.
   Freshness limits are named in `TripArrivalEstimatePolicy`.
7. Delay labels compare the displayed minute buckets. For example, scheduled 6:04
   and estimated 6:07 is three minutes late even when seconds differ. The underlying
   ETA retains full precision. Schedule parsing uses the PATCO service timezone and
   handles service times beyond midnight; it does not use the device's timezone as
   the timetable timezone.

`TripArrivalEstimateCheck` validates interpolation in both directions, exact GPS
and anchor expiry boundaries, future fixes, missing geometry/schedules, persisted
anchor age, completed trips, remaining-stop offsets, and minute-level delay labels.
`DSTScheduleCheck`, `TripBackfillCheck`, the ride replay and UI tests cover related
contracts. Reconstructed ride fixtures are not ground-truth accuracy measurements.

## Diagnostic Events

Shared and app logs retain their readable title/detail. New events include a typed
`context` object; old events without context still decode. Sharing diagnostics emits
one JSON object per line with millisecond-precision ISO-8601 dates. Embedded newlines in details are escaped.
The event's `date` is recording time; `observationTimestamp` is the original fix time.

Context schema version 1 contains:

| Field | Meaning |
| --- | --- |
| `component` | Source/evaluation path, such as `app.arrival`, `shared.arrival`, `shared.route`, or `widget.reload`. |
| `journeyID` | Existing journey key, when known; not a newly generated identifier on each refresh. |
| `routeRevision` | Revision evaluated, or newly committed revision for a route-change event. |
| `observationTimestamp` | Observation supporting the decision, when applicable. |
| `confidence` | `precise`, `estimated`, or `unknown`; an evidence classification, not a probability. Precise station presence does not necessarily establish that the train stopped. |
| `decision` | `accepted`, `pending`, `rejected`, `committed`, `observed`, or `informational`. |
| `rejectionReason` | Why arrival was not confirmed, including waiting for more evidence. Not present for an accepted arrival. |
| `appVersion`, `appBuild`, `osVersion` | Software producing the event. Missing on older events, not filled in from the exporting device. |
| `location` | Active-trip evidence only: coordinates, fix/evaluation times, age, accuracy, speed/course and their accuracies, three nearest trip stations with distance/bearing, and distance along/off the ordered track. Missing sensor values are omitted, never represented as zero. Course is reported travel direction; bearing points toward a station, not a compass reading. |
| `trip` | Ordered stop IDs and schedule; evaluator state before/after, candidate coordinates/count/times, sequence and passage evidence, observed departures, reading gaps, forward track displacement, and persistence outcome. `after` is the evaluated result; when persistence is `failed` it was not published. |
| `trackingSession` | Tracking-start request with journey identity, direction, departure, destination arrival, and scheduled stops. Check the event's decision before treating it as accepted. |

Arrival decision context is captured inside the route transaction from the route
actually evaluated, before reversal. Route commit logs preserve the preceding
journey key when needed for correlation. Generic informational messages explicitly
use unknown confidence and omit unavailable context; they must not fabricate IDs,
observation times or acceptance. A pending arrival is not proof of a failed sensor.
Widget timeline acceptance means preparation succeeded, not that iOS displayed it.
Arrival acceptance means the evidence gate accepted the observation; confirm a
subsequent committed-route event before concluding that persistence/reversal succeeded.
Storage failure messages take precedence over an uncommitted evidence decision.

`Trip location evidence` records raw coordinates only while a journey is actively
tracked. It retains every distinct coarse fix, including fixes less than five
seconds apart, so candidate counts and rejected movements can be reconstructed.
Unchanged precise GPS chatter is sampled at 15 seconds; identical repeated
observations with the same decision/revision are suppressed. Trip evidence has a
separate 1,000-entry budget, alongside 100 sampled events and 400 transitions.
The evaluator's decision detail remains in `trip.after.decisionDetail`; an
`observed` event means evaluated, not accepted station presence. Logging does not
request additional GPS fixes or heading updates.

Coordinates, station names, distances, trip times and travel patterns are sensitive
location history; review exports before sharing. Logs are bounded local diagnostic
history, not a durable audit trail or
telemetry service. Existing cross-process preference logs may lose competing entries;
the locked route store remains authoritative. Absence of a diagnostic is not proof
that a transition did not occur.

## Release Evidence

### Blank Widget Investigation (2026-11-18)

- Report: existing widgets appear blank, possibly after upgrading; removing and
  adding the widget restores content. Affected builds and devices are unknown.
- Configuration history: the initial release and current code use
  `NextPATCOTrainWidget` with `ConfigurationAppIntent`, unchanged bundle identity
  and supported Home Screen families. No configuration migration break was found.
- Confirmed recovery gap: the first Home Screen timeline in a new build took the
  normal optional GPS, special-schedule and Maps path before returning content.
  There was no build-specific or interrupted-preparation fallback. Foregrounding
  the app already requested a widget reload, so adding another reload alone was
  not a distinct repair.
- Mitigation: both widget kinds now prepare from local data on their first run
  per version/build or after an unfinished preparation. They request another
  refresh after 60 seconds (delivery remains under WidgetKit control). They keep
  saved routes and the usual route-revision checks. Diagnostics include the build
  and recovery choice; completion means prepared, not displayed.
- Verification: `WidgetRecoveryTests` covers persisted upgrade state, incomplete
  attempts, superseded completions, independent widget kinds and preserved
  settings. Provider source checks verify optional external work is bypassed.
- Unresolved: no affected-device crash report or reproducible blank rendering is
  available. This is a recovery hardening change, NOT a confirmed root cause or
  verified resolution of the field reports. Physical-device upgrade testing with
  an existing widget is still required; do not label policy tests as that test.

### Additional Upgrade Failure Paths (2026-11-18)

- Expired downloaded schedules previously always won over the bundle, including
  a valid schedule installed with an upgrade. The loader now uses the bundle if
  the download is expired and the bundle covers the current date. Valid downloads
  remain authoritative, bundle provenance is not mislabeled as a download, and
  missing/expired/future bundles do not erase the cache. `WidgetUpgradeFailureTests`
  exercises these cases and verifies that the selected feed yields departures.
- Cold launch previously relied on scene-phase changes or data changes for a
  reload request. SwiftUI's existing onChange handler does not deliver the initial
  value. Main-screen appearance now explicitly requests a forced, coalesced widget
  reload after local departure preparation, before asynchronous refresh work.
- These are code-level failure paths and release fixes, not proof of the cause of
  a particular user's stalled widget. If iOS never invokes the extension and the
  app remains closed, neither in-extension recovery nor app-foreground reloads
  can force execution. No widget identifiers or saved routes were reset.

Use [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md) for every candidate. Record the
commit, version/build, test artifacts, device observations and unresolved limitations.
A simulator build or installation alone must not check off physical-ride or widget
delivery verification.

## Special-Schedule Freshness

App-facing route and journey reads/writes now await the serial utility
`SharedStorageExecutor`. `MainActorSerialActions` orders UI commands across
suspension points; it does not perform file coordination itself. Startup uses
cached endpoints until the authoritative route loads. Journey initialization,
progress, cancellation, arrival, station selection/restoration, nearest-station
selection, and geofence callbacks no longer coordinate files on the main thread.
Lock Screen preparation is dispatched to storage workers; widget Maps validation
and estimate writes await background storage as well. Synchronous core APIs remain
available for background widget preparation and transaction-level tests.

Effects follow accepted commits. Arrival/station transitions verify the expected
event and endpoints, not merely a revision increment. Failed progress writes do
not publish evidence into local preferences; failed manual selections restore the
displayed endpoints. Queued location presentation retains its expected revision
so an older callback cannot undo a newer route selection.

`RouteBackgroundMigrationTests` covers main-actor responsiveness with a blocked
worker, UI command ordering, recoverable route-lock contention, and a widget route
change during an awaited arrival. `TripProgressStoreTests` also verifies failed
progress writes, asynchronous restoration, and cancellation persistence.

Migration verification (November 21, 2026): 145 core tests, zero failures,
one optional live-PATCO network check skipped; eight affected UI flows passed on
each of iOS 18.5 and iOS 27. Release app/widget build passed without warnings.
Logs are in `TestResults/route-background-migration/`; UI result bundles are
`/tmp/patco-route-migration-ui18-final.xcresult` and
`/tmp/patco-route-migration-ui27.xcresult`. This is simulator/build validation,
not physical-device widget-delivery verification or a deployment.

Cached travel guidance is range-checked before arithmetic. Special-schedule
storage rejects files larger than 4 MiB before decoding. Refresh starts prune
history to 64 days maximum, normally retaining the prior seven days and next
45 days plus explicitly requested dates. In-flight dates are protected for
30 minutes so pruning cannot discard a normal concurrent refresh. Older builds'
retry counters are capped during reads rather than overflowing or rejecting
otherwise usable schedules. Oversized/corrupt files remain preserved; automatic
recovery of such files is not implemented.

The app and widgets share `special-schedules.json` in their App Group. It is
published atomically under a cross-process lock and includes per-service-day
attempt/success timestamps, verification state, and refresh request identities.
Refresh writes await a dedicated serial utility queue, keeping synchronous file
coordination off the main thread. Contention returns a recoverable error; a
blocked worker suspends its caller without blocking the main actor. The queue
is process-local; the file lock still provides app/extension exclusion.
Legacy parser-version-5 cached schedules migrate as unverified; legacy check
timestamps are not carried forward as proof of freshness.

Successful checks normally throttle to 15 minutes for today's foreground app
and one hour for widgets/future dates. Failed or interrupted checks become due
again in one to five minutes. These are eligibility intervals, not guarantees
that iOS will run or redraw a widget at that time.

Refreshes include yesterday, today and tomorrow relative to the selected date,
including already-cached PDFs. Only successfully checked dates may replace or
withdraw a special schedule. Failures retain the last known timetable and show
an unverified warning; they never count as proof that regular service applies.
Widget timelines include verification expiry entries. Content revisions reject
departures prepared against superseded special schedules, including corrected
PDFs published at the same URL. Unknown-schema/corrupt snapshot files fail closed
as unverified and are not silently overwritten.

Run `SpecialScheduleFreshnessTests` for deterministic failure/race coverage.
The opt-in live check remains separate:

```sh
PATCO_VERIFY_LIVE_SCHEDULES=1 xcrun swift test --disable-swift-testing --filter ScheduleReliabilityTests.testLiveScheduleVerificationWhenRequested
```

## Bluetooth station survey

For release checks, set `PATCO_BLUETOOTH_SURVEY_DIR` to the local folder
containing the original bluetooth-survey-*.jsonl files for 1130, 1201,
1202 and 1207 (13 files). The release runner inherits this variable.
Without it, the optional replay is skipped and needs review. Keep the raw
surveys outside the repository. To run just the replay with the variable set:

```sh
swift test --disable-swift-testing --filter BluetoothStationEvidenceTests.testReplaySuppliedSurveys
```

Information > enable Diagnostics by tapping the title five times > Bluetooth & cellular survey.
Network monitoring begins only after Start survey; optional Bluetooth scanning also
requires Bluetooth authorization. This research
tool has no connection to trip progress, arrival decisions, or route selection.
Keep the survey visible; leaving it or locking the screen stops scanning and logs
the reason. Permission dialogs may also stop the survey; tap Start again after
granting access. Select a station and mark arrival/departure during repeated trips.

The separate JSONL export contains session/build/OS metadata, fractional UTC times,
manual station markers, Core Bluetooth peripheral identifiers, advertised names,
RSSI (127 omitted as unavailable), advertised service UUIDs, transmit power,
connectability, and base64 manufacturer/service data when supplied by iOS.
Peripheral identifiers are not MAC addresses or a cross-phone identity guarantee.
Sampling is limited to one advertisement per peripheral per two seconds. A session
stops at 1,000 unique peripherals; the local log stops at 10,000 total events rather
than silently discarding history. Stop, export, then clear for further surveys.
The file uses complete file protection and is excluded from backup. There is no
automatic upload. Exports disclose nearby-device and travel information.

This is not an all-iBeacon scanner: unknown proximity UUIDs may be invisible.
Absence of advertisements does not establish absence of station infrastructure.
Train/passenger devices and unstable identifiers must be ruled out across trips
before any signal is considered station evidence. Real-device testing is required;
the simulator cannot validate radio reception, authorization, or station coverage.

The survey also records initial states and changes from two NWPathMonitors: the
default path and a path restricted to cellular. Each `networkPath` event includes
its scope, callback time, status, interface types, expense/data-saver flags,
DNS/IPv4/IPv6 support, and an unavailable reason where supplied. These are path
availability observations, not raw coverage, internet probes, tower IDs, cellular
signal strength, or station detections. Both monitors stop with the survey and
queued callbacks from old sessions are discarded. Turn off Include Bluetooth to
collect cellular-only evidence without requesting Bluetooth permission. Bluetooth
off/denied does not stop network logging; foreground/inactive restrictions remain.

The survey screen lists recent Bluetooth devices with advertised names (or Unnamed
device), per-phone identifiers, latest RSSI, service UUIDs, and seconds since last
seen. Recent means a sampled advertisement within 15 seconds while scanning;
older observations move into a separate disclosure. Stopping makes every device
historical immediately. New surveys and Clear reset the in-memory lists.
Cellular-only and default path details show state, in-use interface types, failure
reason, Low Data Mode, iOS's expensive-path flag, and last update time. Stopped snapshots are labeled
as past observations. There is no list of individual cellular towers or antennas.
