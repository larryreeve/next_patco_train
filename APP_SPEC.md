# Next PATCO Train App Specification

## Purpose

Next PATCO Train is an unofficial iOS schedule app for PATCO riders. It helps a rider quickly see scheduled departures for a preferred route, understand whether they can likely reach the origin station in time, view special schedule information, and optionally track a selected scheduled trip on the Lock Screen.

The app is schedule-based. It does not claim to show real-time train operations.

## Required Disclaimer

Include this disclaimer in its own untitled card directly below the app identity and version in the Information sheet:

> Next PATCO Train is an unofficial PATCO schedule app and is not affiliated with or endorsed by PATCO or the Delaware River Port Authority.

The Information sheet should include links to:

- Official PATCO website
- PATCO X account, `@ridepatco`, as an external reference for alerts

Open the official PATCO website inside the app using `SFSafariViewController`. Open the PATCO X account externally to avoid X's blocking web-app promotion modal.

The Information sheet should also clarify:

- `Departures, widgets, and Lock Screen views show scheduled times only. They do not reflect real-time train movement.`
- Driving reachability estimates include an additional parking-lot-to-platform access buffer.
- Saved-route editors offer total `Time at station` separately for driving (default 3 minutes) and walking (default 2 minutes), adjustable from 0 through 30 minutes. These values replace, rather than add to, the standard allowance. Preferences are scoped to the exact origin/destination direction and shared with app, widgets, and Siri catch calculations. Leave-by deadlines and station-arrival deadlines use the same total; estimated travel duration and scheduled train times do not change. Old routes and unsaved/deleted routes retain standard defaults. Saving or deleting preferences requests widget reloads; iOS controls delivery timing.
- Before the selected train departs, Departure Details shows a compact `Next train` row with the next non-removed scheduled departure on the same origin/destination route, its scheduled arrival, and the arrival-time difference. No expandable next-train details are shown. Use the loaded schedule including special schedules, with next-day time labels when needed. The comparison is informational: it never changes the immutable selected departure or active tracking session. Only explicit user selection/change-departure actions select another train.
- The pre-trip summary uses consistent label/time rows with right-aligned, semibold title3 times: `Leave by`, `At [origin] by`, `Train departs`, `Arrives at destination`, and the next train's departure/arrival. Only the leave-by time is accented in the pre-trip summary. The station deadline is tied to the leave-by plan. Travel duration and station allowance share one secondary line; zero allowance explicitly says `No extra time at station`. There is no redundant selected-train heading. Dividers separate travel, selected train, next train, and trip tracking. Accessibility text sizes stack paired values vertically; timing and catchability calculations are unchanged.
- Departure selection is scoped to the open detail sheet; do not persist a general selected train, show a Selected label/outline, or retain past rows solely because they were opened. Remove legacy `selectedDeparture.v1` storage on initialization. Enabled reminders and active tracking independently retain their associated train data. Browsing another departure or dismissing its details does not cancel already enabled reminders or switch active tracking. An `Active trip` shortcut appears only while trip tracking is active, not for a schedule-only Live Activity.
- Departure Details includes collapsed `Reminders` with optional `Time to leave` and `Scheduled departure` toggles, both initially off. Enabled reminders expose independent one-minute steppers from zero to 15 minutes before their deadlines, defaulting to five. Zero says `At leave-by time` or `At scheduled departure`. Display the actual scheduled notification time and remember each kind's successfully saved preference without automatically enabling a new train's reminders. Enabling confirms the exact time; if the preferred advance time has passed but the deadline is still future, offer the deadline itself in that confirmation. Adjustments replace the existing notification only on success; past-time or failed adjustments retain the previous plan. Leave reminders require available catch guidance and capture the current estimate, including saved-route station allowance; lead-time adjustments preserve that estimate and do not alter station allowance. Permission is requested only on explicit reminder confirmation and only when undetermined. Denied permission shows Settings guidance. Browsing another train preserves existing reminders; enabling a reminder of the same kind for another train replaces that kind's previous notification. Cancel reminders explicitly or when their tracked trip ends. Reminder toggles reflect successfully scheduled future plans; expired reminder times cannot be enabled. These identifiers are independent of last-train-home reminders. Legacy saved plans without lead-time metadata retain five minutes.
- Users can add a Siri phrase through Shortcuts for actions like asking for the next PATCO trains.
- The active base GTFS feed's final valid service date.
- The app's privacy behavior and a link to the privacy policy.
- Third-party open-source software attribution and full license text.

## Platform

- iOS app built with SwiftUI
- WidgetKit widgets
- ActivityKit Live Activity
- MapKit for walking/driving estimates and route map
- CoreLocation for current location
- App Group storage for sharing selected route/schedule cache with widgets

Current bundle identifier target:

- App: `com.rhome.patconext`
- Widget extension bundle identifier should be prefixed with the app bundle identifier.

Shared App Group:

- `group.com.rhome.patconext`

## App Name

Visible app name:

- `Next PATCO Train`

Release status:

- Version 1.5 schedule/estimate safeguards validate PDF seconds and second-level chronology, reject zero-duration journeys, and retain the existing direction/station-layout validation and per-date cache recovery. Walking refresh failures retain existing estimates without changing their age; delayed walking responses use request-start time and must still pass current validity checks before publishing. No arbitrary minimum service count is imposed on legitimate reduced-service schedules.

- Version 1.5 centralizes station-access allowances for app and widget: provisional one-minute boarding allowance plus one minute walking access or two minutes driving/parking access (unchanged totals of two/three minutes). Five spare minutes beyond that allowance are required for comfortable catchability. These are not station-specific calibrated measurements. Regression coverage compares shared snapshot departures, leave-by times and catch thresholds across modes/directions and tests recovery after repeated refresh timeouts. Physical widget redraw and station-access calibration remain device/field checks.

- In 1.5, only directly observed stations receive stop-list/map checkmarks. A later Bluetooth or GPS detection never backfills earlier stops. Direct Bluetooth detections use teal checkmark circles without a separate Bluetooth label and remain scoped to the tracked session. With gaps or Bluetooth proximity marks, the count says `stops not detected`, not an inferred remaining count. Previously saved inferred Bluetooth departures are ignored. ETA calculations remain separate from stop marking.

- Apple approved version 1.5 as reported by the app owner. The release baseline is `1.5.0 (251)` on `version-1.5`, tagged `v1.5.0`. Build 251 was uploaded December 17, 2026. Approval does not confirm public availability. Pass `CURRENT_PROJECT_VERSION=251` when reproducing the archive; the project defaults are not the distribution build number.
- Build 247 passed 345 regression and 70 simulator UI tests. The optional raw Bluetooth survey replay was skipped. Builds 248-251 were archived and uploaded without subsequent tests. Repeat regression, UI and physical-device checks before release, including offline widgets, background tracking, false positives and Franklin Square in both directions.
- The bundled PATCO GTFS feed is version 23 (November 30, 2026 through December 31, 2027), 14 stations and 641 trips. The app and widget bundle the same generated JSON. Special schedules remain separately verified.
- Bluetooth is optional. Only explicit tracking may trigger the initial permission prompt. Restored sessions and surveys do not request it. A denied user can enable access in Settings. A Live Activity is not required. See Trip Tracking Guidance for observation, learning and promotion rules.

- Apple approved `1.2.0 (3)` on October 2, 2026, as reported by the app owner. Approval does not by itself confirm that the version is publicly available.
- The `version-1.2` release baseline was merged into `main` through GitHub PR #2. Preserve that branch at version `1.2.0`, build `3`.
- Apple approved and publicly released version `1.3`, as confirmed by the app owner. The release configuration is `1.3.0 (4)` on `version-1.3`.
- Version 1.3 was merged into `main` through PR #3 and tagged `v1.3.0`. Preserve that tag and the released assets.
- Apple approved and publicly released version 1.4, as confirmed by the app owner on December 3, 2026. The release configuration is `1.4.0 (112)` on `version-1.4`; build 112 was uploaded on December 2, 2026.
- The GitHub release is `v1.4.0`. Preserve `v1.3.0` and its assets as historical records. The release source includes the build 112 implementation plus a test-only compiler compatibility fix; that fix does not change the shipped app binary.

Current marketing version:

- Development starts at `1.7.0 (282)` on `version-1.7` for the app and widget. This is not an uploaded build. Preserve the approved 1.6 baseline on `version-1.6` and `v1.6.0`.

Version 1.6 release:

- Apple approved version 1.6 as reported by the app owner. The app and widget release baseline is `1.6.0 (281)`, uploaded December 20, 2026 and tagged `v1.6.0`. Approval does not confirm public App Store availability.
- Build 281 shows recently scheduled departures as "<1 min ago" or "3 min ago". Active trips distinguish "Scheduled destination arrival" from the next stop and retain "Destination ETA" for estimates.
- At accessibility text sizes, stack Car and Walk vertically without capping text size. Scale the departure timeline icons and spacing between Safety sections. Use the standard close control after feedback is sent, and secondary typography for version and schedule-check details.
- Build 281 was uploaded without tests. Apple acknowledged processing; internal tester availability was not confirmed. GPS accuracy and Bluetooth confidence requirements are unchanged.

Previous build 280 validation:

- Build 280: keep departure and arrival columns aligned as countdowns change, let long route titles adapt to available width, and allow wrapping at accessibility sizes. Use consistent refresh indicators, map controls and secondary actions. Confirm successful route and reminder saves with haptic feedback.
- December 19 validation: the unsigned Release app and widget built successfully. The initial run passed 503 of 505 executions, with two failures and no skips. All 346 regression tests (including live PATCO schedules and Bluetooth survey replay), 6 release-tooling tests and 5 simulated deployment tests passed. The iPhone 16e (iOS 18.5) and iPhone 18 Pro (iOS 27.0) each passed 73 of 74 UI tests.
- Both failures were the same accessibility XXXL pre-trip summary assertion. Independent reruns reproduced subpixel differences under 0.00004 points. After adding a 0.001-point tolerance to the UI test only, the affected test passed on both simulators. Screenshot review confirmed no visible overlap between departure and arrival rows. All 505 checks have passing results across the full run and targeted reruns; the entire suite was not repeated. No GPS accuracy or Bluetooth confidence changes.
- Physical-device verification and confirmation of internal TestFlight availability are separate from these results.


Earlier build 264 validation:

- Post-upload validation on December 18, 2026: **428 passed, 0 failed, 0 skipped**. This includes 346 Swift regression tests, 71 iPhone simulator UI tests, 6 release tooling tests and 5 simulated deployment tests. The unsigned Release build of the app and widget succeeded.
- Validation included live PATCO special schedules in both directions, replay of the original Bluetooth surveys and last-train reminder creation and removal. Test and simulator-only changes resolved the previous failures and skips without changing production GPS accuracy or Bluetooth confidence requirements.
- Physical-device validation remains pending because the test iPhone was offline. Automated results do not confirm live TestFlight group access.

Distribution and version display:

- Use `ruby Tools/deploy.rb VERSION BUILD` for internal TestFlight deployments without running tests. Report upload, processing and group availability separately. Verify the exact build in NextPatcoTrain Internal Testers, assign it if missing, and require active internal testing before reporting success. Never change external testing through this workflow.
- Show the marketing version from the app bundle in the Information sheet without the internal build number.

Main screen title:

- `Next PATCO Train`
- Place the schedule date selector directly below the title. Use a prominent single-line control with the selected date, calendar icon, and disclosure indicator so it is clearly discoverable as the primary schedule filter without crowding the navigation title. Align the selector to the title's visual width.
- The date sheet defaults to Departures, preserving calendar-based browsing. Arrive by shows the route and compact Date and Arrive by controls. Find trains replaces the form with results showing the target date/time, Edit, recommended train, and expandable earlier train. Leave-by guidance stays in Departure Details. Exclude passed and removed departures and support overnight trips. Check special schedules using an isolated snapshot without changing the main date or active trip. Show verification warnings and an explicit no-match state. View departure opens details without enabling tracking or reminders. The deadline is at the destination station.
- Opening a departure from Arrive by, Trains after a time, or either round-trip leg keeps the planner open underneath it. Closing details returns to the same results or selected legs without changing the main Departures route.
- The departure date picker, trip planning sheets, and Departure Details use the same warm neutral background (#FBF8F3). Preserve white content rows, existing brand colors, and the native tab bar.

Widget display name:

- `Next PATCO Train`

## Version 1.6 Rider Experience

- Use shared wine and cream styling, white content rows, consistent section headings and teal reachable-train guidance. Keep the route selector and planning controls readable at larger text sizes. These presentation changes do not relax GPS or Bluetooth confidence requirements.
- Information starts with About and station information, followed by Official resources, Help (including Siri), Feedback (review before feedback), Travel information and App information.
- All 14 stations use the same native guide from Information, route maps and departure details. Include an expandable map, address, Apple Maps directions and official station link. Bundle summaries, accessibility features, bike facilities, parking and available connections and nearby places locally. Do not imply live elevator status.
- For the seven stations with PATCO parking, prioritize rates, payment and limits over lot identifiers. Link to the official lot diagram. For Ashland N1 defer to posted signs. Otherwise state when there is no PATCO parking. Keep official station links, parking maps and PDFs in the in-app browser. Closing returns to the guide.
- Home Screen: use a cream timetable, align next-day arrival and departure times, emphasize the recommended train and distinguish the leave-by time from the estimate timestamp. Lock Screen: omit inline clock and minus symbols to leave room for three scheduled departures.

## Version 1.5 Rider Experience

- Tabs: Departures, Trip Planning, Information and Safety. Trip Planning shows a brief description under each option: Depart after, Arrive by, Plan a round trip and Late-night trains. Browsing does not change the main route.
- Keep upcoming departures visible even if unreachable. Do not collapse earlier trains. Show the station arrival estimate beside Car/Walk when it fits, otherwise use the full width below. Distinguish confirmed station presence from unavailable guidance. Preserve valid estimates during refresh without extending their confidence window.
- Separate the next stop from the destination arrival in the active trip summary. Use "On time" for matching arrival times. The expanded route map can display estimated speed; remove stale readings.
- Safety puts emergency and transit police calls first. Under "What to tell dispatch", show estimated or timestamped last-known location, with direction and next stop on separate indented bullets when available. Do not display coordinates or infer a current position from stale evidence. Fall back to asking for the station or next stop. Include Look Up Speak Up, station and onboard guidance, expandable safety photos and the offline safety brochure.
- Home Screen guidance expires after three minutes. Keep scheduled departures visible, remove reachability colors and leave-by advice, and prompt for a manual refresh. Background refresh is opportunistic. Use a centered at-station message and distinguish location failures from stale guidance. Lock Screen presentation remains separate.
- Diagnostic collection is opt-in by category and defaults off. Turning it off does not disable local station learning. Keep diagnostics, station-learning exports and user-started surveys distinct.

## Core User Flow

1. App launches to a schedule-first main screen.
2. User sees active route pair, direction, ride duration, and scheduled departures.
3. App uses current location to orient the saved route:
   - The user chooses a route pair, for example Ashland and 15/16th and Locust.
   - If the user is closer to one endpoint, that endpoint becomes the origin and the other becomes destination.
   - If no saved route exists, default to Lindenwold and 15/16th and Locust.
   - Location may orient the direction, but must not override the route pair selected by the user.
4. User can expand the route card to change stations, swap direction, and refresh location.
5. When the rider is within the at-station threshold of a PATCO station, show a separate current-station card below the saved route card:
   - The saved route remains unchanged.
   - If the current station is not the saved origin or destination, offer `Show departures from [current station]`.
   - After activation, temporarily use the current station as origin while retaining the saved destination.
   - Change the same button to `Return to [saved origin] departures` so the rider can restore the saved route.
   - Automatically restore the saved route after the rider leaves the station threshold.
6. User can tap a departure row to view scheduled departure details.
7. User can start or remove a Live Activity from the departure detail sheet.

## Main Screen Layout

Use a dark PATCO-inspired visual theme:

- Wine/maroon top gradient
- Charcoal lower background
- Gold accents
- Cream scheduled-departures card
- White departure row cards

Top toolbar:

- Center title: a compact `Next PATCO Train` wordmark with a gold tram mark, a semibold `Next`, bold `PATCO Train`, and a thin gold underline.
- Current date under the title, formatted like `Thu, Aug 20`, with clear separation from the title.
- Info button opens the Information sheet

Top route card:

- Prominent route pair, for example `Ashland to 15/16th and Locust`
- Compact direction and explicitly labeled ride duration under the route pair, for example `Westbound • 26 min ride`, so it cannot be mistaken for time until the next departure.
- Small `Change` button in the route card
- Keep the collapsed card visually compact so the navigation title and date picker remain distinct. Use tight vertical spacing and padding while preserving the one-line route pair and summary.
- Leave deliberate space between the date picker and the route card so the navigation identity and trip context read as separate groups.
- Default collapsed state should focus on the active route and not show location/nearest station text to avoid clutter
- Keep the route pair on one line. Dynamically size it between the defined minimum and maximum font sizes so long station names use the available width without wrapping.

Current-station card:

- Show only while the rider is within 150 meters of a PATCO station.
- Place it directly below the saved route card, not inside the expanded route controls.
- Match the route card's translucent background, border, and compact visual treatment.
- Show `Current station` and the station's actual name.
- Include a location refresh icon.
- Use one reversible, full-width capsule action rather than duplicate controls:
  - `Show departures from Woodcrest` when the saved route is active.
  - `Return to Ashland departures` when Woodcrest is temporarily active and Ashland is the saved origin.
- The action label must stay on one line and dynamically scale down to fit the button.

Expanded route controls:

- Location refresh button
- Location status is omitted from the expanded controls while the separate current-station card is visible.
- If location is unavailable, show `Location is off. Pick a station manually.` or similar friendly text.
- From station picker
- To station picker
- Swap direction button

Special schedule banner:

- Show only when a special schedule is active
- Text:
  - `Special schedule applied`
  - A concise event description from the schedule listing when one fits; otherwise omit the subtitle for today and show the affected date for a future selection.
  - `View PDF`
- Opens source PDF in-app

Scheduled departures card:

- Title: `Scheduled Departures`
- Use a clear two-row header: title and subdued update timestamp with compact labeled Map and Refresh actions on the first row; Car/Walk segmented control on the left and the selected station plan on the right on the second row. Preserve the controls' intrinsic widths and dynamically scale the title rather than truncating text.
- Present `Car` and `Walk` as a compact segmented control with an unambiguous wine-colored selected state.
- Use compact, vertically stacked icon-and-label Map and Refresh actions with 38-point circular icon targets and legible 9-point labels; do not repeat the map action on every departure row. While refreshing, retain the Refresh control's footprint and label, replacing only its arrow with an hourglass.
- Show a subtly indented timestamp beneath the title, such as `Departures updated 7:40 PM`.
- Contextual reachability guidance:
  - At station: `Showing departures from [station] based on your location.` Show this once in a prominent green status strip above the list rather than repeating `At station` on every departure.
- Driving and walking: place a subtle vertical divider after the left-aligned mode selector, then left-align the station plan as a concise labeled line followed by a larger, high-contrast arrival estimate, for example `Drive to Ashland` then `Arrive about 8:56 PM if leaving now`. Use `&` in this compact plan only when a station name contains `and`.
  - When location is not fresh, show a subdued secondary line such as `Location updated 3 mins ago`.
- Scrollable list of scheduled departures
- Let the card end near the final row for short schedules. Render a content-sized list when it fits; fall back to a scrollable list only when the departure rows exceed the available height.

Unavailable-state recovery actions:

- If the schedule is unavailable or expired, offer `Refresh Schedule`, show progress while refreshing, and prevent duplicate taps.
- If no upcoming departures are available for the selected direction, offer `Reverse Route`.
- If location is unavailable, explain that reachability requires location and provide the appropriate permission or Settings action.

If PATCO website alerts are available, show an alerts card. If no alerts are available, hide the card entirely.

## Departure Rows

Each row should show:

- Departure time as the dominant value, followed by a smaller muted arrival label on the same line: `Arrives 8:28 PM`
- Time until scheduled departure, right aligned as `in Xm` or `in X hr Ym`
- When an upcoming departure is on a later service day, place its `Tomorrow` or weekday marker on a compact line beneath the timing row rather than compressing the departure, arrival, and countdown values.
- Reachability badge when relevant for departures within the next hour; do not repeat an `At station` badge on every row because that state is presented once above the list. Every `Likely to make this train` or `Timing is tight` departure in that decision window includes leave-by guidance, for example `Likely to make this train · Leave by 8:45 PM`, so riders can compare their options. Later departures show schedule information only because travel conditions may change.
- When a departure cannot be caught, use a concrete timing explanation such as `You'd miss this train by about 4 mins` instead of a generic unavailable or too-late label.
- For today's route, retain the rest of the service-day schedule. Separate departures more than one hour away with a `Later departures` divider. Reachability and leave-by guidance are limited to the next hour because travel conditions may change; later rows show schedule information only. Keep missed-train badges visually quieter than reachable green and yellow guidance.
- In build 251, every departure rated likely to catch on the main Departures screen shows a green leave-by or countdown badge. Only the first such departure has a green vertical bar and larger badge. This presentation change does not affect widget behavior, GPS accuracy requirements, or confidence thresholds.
- Show no per-row special-schedule note when the departure matches the base feed; the schedule-level banner already identifies the applied special schedule.
- For departures that differ from the base feed, show a muted note distinct from reachability badges:
  - `Adjusted from 7:52 PM` for a nearby, one-to-one match with a base-feed departure
  - `Departure added by special schedule` when there is no nearby unmatched base-feed departure
- Give every special-schedule change a subtle treatment so it is scannable independently of catch guidance: a normal card surface with a slim wine edge and struck-through time for removed departures, a normal card surface with a slim plum edge for adjusted times, and a normal card surface with a slim blue edge for added departures. Keep these colors distinct from green/yellow/red reachability badges.
- In the main departure list only, retain a standard-schedule departure that a special schedule removes. Render its departure and arrival times with a strikethrough and show `Departure removed by special schedule`; do not show a countdown, reachability, leave-by time, disclosure indicator, or departure details for that canceled row. Widgets, Siri, and Lock Screen views list active departures only.
- When GTFS contains duplicate service candidates for the same canceled departure minute, render one canceled row for that schedule slot.
- When a special departure is matched as an adjustment, do not also show any canceled row at its original departure time, including duplicate regular GTFS candidates for that same physical departure.
- Disclosure indicator showing that the row opens details

Row tap behavior:

- Tapping the row opens the departure detail sheet.
- Lock Screen tracking is intentionally omitted from list rows to reduce visual weight and avoid an unclear icon-only action. Users manage it from departure details.

## Reachability Logic

Reachability is a confidence estimate for reaching the origin station before scheduled departure.

If the user is far outside the PATCO region, do not show reachability at all. Current cutoff: hide reachability when the user is more than 150 miles from the origin station. This prevents confusing multi-hour or international estimates for first-time downloads and out-of-area users.

Modes:

- At station
- Walking
- Driving/car

Mode inference:

- If user is within station threshold, show `At station`.
- App and widget use one shared sticky mode record in the App Group, keyed by origin station. Inferred modes expire after three hours; explicit user selections remain active until arrival at the station.
- When no valid mode exists for the origin, infer the initial mode:
  - For Philadelphia PATCO stations, default to walking only while the user is within the automatic walking range; an explicit car selection still remains authoritative until arrival.
  - Within 0.75 miles, use walking.
  - Beyond 1.25 miles, use driving.
  - Between those distances, choose walking only if walking time still allows the user to catch the train.
- Once driving is selected, approaching within 0.75 miles must not automatically switch the mode to walking or change which departure is considered reachable.
- Driving transitions directly to `At station` inside the 150-meter station threshold.
- A sticky walking mode may promote to driving after the rider moves beyond 1.25 miles.
- An explicit car or walk choice from either the app or widget remains authoritative until the rider enters the 150-meter at-station boundary and must not be replaced by distance-based inference while approaching.
- Entering the at-station boundary clears the explicit choice. Hide the mode control while at the station; after the rider leaves, infer a fresh mode from distance and catchability.
- Selecting another origin causes that origin to establish its own mode rather than reusing a mode associated with the previous station.
- Provide a compact car/walk toggle beside the departures map and refresh controls. Its icon reflects the active transportation mode; tapping it immediately switches to the other mode, updates the shared state, recalculates reachability, and requests a widget timeline reload.

Walking estimate:

- Prefer `MKDirections` walking route ETA.
- Do not add extra station-access buffer to walking. Walking route already accounts for walking to the station area.
- Fallback to straight-line estimate only if MapKit walking directions fail.

Driving estimate:

- Prefer `MKDirections` automobile route ETA.
- Add station-access buffer for driving to account for parking and walking from the parking lot to the station platform.
- Continue requesting the automobile ETA while sticky driving mode is active, down to the 150-meter at-station boundary.

Reachability status labels:

- Calculate spare time after travel and the station-access buffer (three minutes driving, two minutes walking). Five or more spare minutes means `Likely to make this train`; zero through four means `Timing is tight`. Apply these thresholds consistently in the app, widgets, and Siri.
- Place the `Later departures` divider after the last departure with reachability or leave-by guidance, even when rounded-minute guidance extends just beyond one hour.

- At station: `At station now`
- Positive: `Reachable • arrive by walking 7:28 AM` or `Reachable • arrive by car 7:28 AM`
- Tight: `Tight • arrive by walking 7:28 AM` or `Tight • arrive by car 7:28 AM`
- In departure details, pair a reachable train's leave-by guidance with its station-arrival deadline: `Leave by about 8:15 AM to arrive at the station by 8:37 AM`. The station-arrival deadline reserves the mode-specific access buffer for reaching the platform.
- Miss under 5 minutes late: `May miss • arrive by walking 7:28 AM` or `May miss • arrive by car 7:28 AM`
- Miss more than 5 minutes late: `Too late • arrive by walking 7:28 AM` or `Too late • arrive by car 7:28 AM`

Use concise badges:

- Teal for reachable
- Gold/yellow for tight
- Red/pink for may-miss or too-late states

List-level consistency:

- Use one inferred travel mode for the entire departure list refresh. Do not mix car and walking badges across rows from the same refresh.
- Continue evaluating future departures until at least one reachable/tight/at-station departure is included, even if that means looking beyond the initially visible list.

## Departure Detail Sheet

Title:

- `Departure Details` so it fits compact iPhone widths.
- Keep the title and circular close control pinned above the scrolling content so dismissal is always available.

Visual priority:

1. Route pair
2. Direction and ride duration
3. Scheduled departure
4. Scheduled arrival
5. Lock Screen tracking action
6. Route map and location status
7. Next stop and station timeline
8. Collapsed fares and accessibility

Include:

- Route pair above the times, kept on one line with dynamic text sizing.
- Direction and ride duration directly under the route pair rather than in a separate card.
- Labels `Scheduled Departure` and `Scheduled Arrival`; keep their time values prominent without overwhelming the rest of the card.
- Button state is derived from ActivityKit's active activities for the selected departure:
  - `Show on Lock Screen` when no matching activity exists and the app has not determined that the rider will miss the departure. Keep it available when reachability is unknown.
  - `Remove from Lock Screen` when that departure is currently active.
- Removing ends the matching activity with immediate dismissal and returns the button to its show state.
- A matching activity is identified by the departure deep-link URL stored in its attributes, not by a local UI-only flag.
- After starting or removing the Live Activity, center the confirmation message under the button.
- If Live Activities are disabled in Settings, show that status and disable starting; an existing matching activity may still be removed even after its scheduled departure time.
- Direction label using headsign:
  - `Westbound to Philadelphia`
  - `Eastbound to Lindenwold`
- Route pair as a single line:
  - `Ashland -> 15/16th and Locust`
- Fare:
  - One-way
  - Round-trip
- Keep fares, bike policy, and station information in a collapsed-by-default `Fares & accessibility` disclosure below the stops.
- When expanded, show one-way and round-trip fares together, the bike policy, and a single note that station accessibility and live elevator status are not available in the app. Do not infer either station's accessibility from a trip-level flag.
- Include separate, full-width `Departure` and `Destination` station-information rows, each naming its station. Valid station URLs open the in-app information sheet; missing URLs are noninteractive. Do not repeat the same disclaimer for each station.
- Special schedule adjustment if present:
  - `Adjusted from [original time]`
- Scheduled stops section:
  - Title format: `[n] stops` (or `1 stop`)
  - Do not include the starting station
- Each scheduled stop opens its native station guide. The guide uses the GTFS station URL for its official PATCO link.
- Route map above scheduled stops, expanded by default and not collapsible.
- Route map title: `Route map`
- Use a gold circular train marker for the origin, small white circles with wine outlines for intermediate stops, and a wine circular flag marker for the destination. Pad the map framing so endpoint markers are not crowded against its edges.
- Present the Lock Screen action as a secondary bordered control rather than the dominant primary action.
- Below the catch guidance, show shared travel context first as a car/walk icon and `Drive to [station]`. Then use two compact, left-aligned groups with matching paired-time presentation. `If you leave now` compares the current `Leave current location` time with `Arrive at station about [time]`.
- A restrained divider introduces `To make this train`, with paired `Leave current location by` and `Arrive at station by` deadlines. Qualify the station-arrival time with `about`, because it combines travel-time estimation with a fixed platform-access buffer.
- Keep metadata labels (`Direction`, `Ride time`, `Scheduled Departure`, and `Scheduled Arrival`) quieter than their values, and provide generous vertical separation between fares and the bike/accessibility row.
- After the scheduled departure time passes, slightly dim the scheduled time values and make the solid-wine `Scheduled departure time has passed` badge the primary status signal.
- The collapsed fares disclosure also provides both endpoint information links for accessibility research; do not add another standalone destination information section.
- Prevent swipe-to-dismiss on in-app schedule PDF and official PATCO web views; require the visible close control.

Released trip progress and estimates:

- Retain scheduled departure and arrival times. During the matching active trip, promote the destination estimate when available while keeping scheduled arrival visible for comparison.
- Derive arrival estimates from fresh route-projected location (up to 15 seconds old) or an accepted station observation (up to 120 seconds old), applying observed progress against scheduled progress. Do not extrapolate from instantaneous speed or describe this as an official real-time train feed.
- Apply the same progress-based time offset to remaining stations' scheduled arrivals. Keep each intermediate station's scheduled departure and the destination's scheduled arrival separately labeled. Suppress estimates for completed stops and invalid or expired estimates.
- Before a trip starts, show scheduled times without an `Est. arrival unavailable` warning. When estimates are available, include their basis and observation freshness. Compute delay from the displayed whole-minute scheduled and estimated times.
- Use one shared map status during the trip: `Live location unavailable` with last-known-position or waiting-for-location context when reliable location is absent. With fresh location, show estimated speed when available or `Location up to date` otherwise.
- Preserve accepted journey progress independently of temporary departure-route changes. The displayed train position must not fall behind the latest accepted passed station in the journey direction. Keep raw location separate from this display fallback, and distinguish estimated progress from precise confirmation.
- Show the next stop only for a matching active journey with progress evidence. Keep passed stops expanded.
- Confirmed passed stops have a solid wine circle with a checkmark. Inferred passed stops have a lightly filled wine circle and dotted outline, with `Passed - estimated` wording. Upcoming stops remain hollow. Keep the connector continuous when rows wrap.
- Make valid station rows fully tappable, with a small chevron. Keep station names prominent, estimates and scheduled times subordinate, and highlight the destination with a pale gold background and badge. Support large text without clipped names or overlapping times.

## Schedules

The app includes a bundled PATCO GTFS schedule as an offline fallback and can replace it with a validated, downloaded feed without requiring an App Store release.

GTFS feed updates:

- Discover the current ZIP download from PATCO's developer page over HTTPS.
- Download, safely extract, and parse the required GTFS text files on-device.
- Support quoted CSV fields, UTF-8 byte-order marks, and LF, CRLF, or CR line endings.
- Normalize known PATCO station-name formatting differences before validation.
- Validate the publisher, PATCO route, station coverage, calendars, trips, stop times, and schedule dates before replacing the current feed.
- Reject empty or duplicate station identifiers before caching or constructing station dictionaries. Validate cached feeds at launch and fall back to the bundled feed when the cache is invalid.
- Persist the parsed feed and metadata in App Group storage so the app and widgets share the same schedule.
- Prefer a valid cached feed at launch and fall back to the bundled feed when no cache is available.
- Check PATCO's source for a replacement once per day whenever the app is active, regardless of the feed's valid-through date. Use a fresh network request and compare the complete validated feed so corrected schedules and new feed versions with the same end date can replace the cache. After expiration or a failed update, retry no more than hourly.
- Reject empty or duplicate CSV column names after whitespace and BOM normalization. Require replacement feeds to cover today and contain service operating today. A shorter coverage end date alone does not mean a feed is older and must not reject an otherwise valid correction.
- Compare standard and special schedules for the complete service day before filtering past departures, so an adjusted departure keeps its original-time annotation after that original time passes.
- Convert GTFS times using the PATCO calendar in America/New_York, applying service-day offsets separately from wall-clock hours. Use the same conversion for Live Activity stop times, including times beyond 24:00 and daylight-saving transitions.
- Use ZIPFoundation for ZIP extraction. Pin the resolved Swift package version and provide its MIT attribution in the app.
- If the active feed is expired and no replacement can be loaded, show `Schedule update needed` rather than presenting stale departures as current.

Departure filtering:

- Show all upcoming scheduled departures for the current service day.
- Near midnight, if the current day has too few remaining departures, include the next day’s first few departures.
- If a special schedule exists for the next day, use it for next-day departures.
- When a rider selects a future departure date, show cached special schedules immediately, check PATCO for that service date, then rebuild the visible departure timeline with any newly available special schedule. Include the prior service date for trips crossing midnight.

Special schedules:

- Detect active PATCO special schedules from PATCO website/PDF source.
- Recognize schedule links whose date is followed by an event description, and preserve skipped-station markers in PDF timetable rows so early or limited-stop trips are not dropped or assigned to the wrong stations.
- Assign PDF trips using explicit direction headings and page geometry, including side-by-side direction tables, merged extracted heading lines, and page continuations. Validate station alignment, direction, and time ordering; reject ambiguous or incomplete tables rather than silently applying them. Parser version 5 invalidates older parsed caches for reprocessing. No parser guarantees compatibility with every future PATCO template.
- Load cached special schedules immediately so departure rendering does not wait for PATCO's website or PDF processing.
- Coordinate the app, widget, and Siri through an atomic App Group snapshot with per-service-date checks, retries, and retained schedules. Automatic checks use a 15-minute interval for today's app view and a one-hour interval for widgets and other dates. A failure for tomorrow must not discard a valid schedule for today.
- Permit a new check immediately when the PATCO calendar day changes, regardless of the hourly limit.
- Fetch the schedule webpage once per check and use it to resolve special schedules for today and tomorrow.
- Download a special schedule PDF only when one applies to the requested service dates.
- Explicit departure refresh actions bypass the hourly limit; location-only refreshes do not.
- Run automatic special-schedule networking independently from the main departure and reachability refresh path.
- Parse/extract the special schedule.
- Override built-in schedule for the affected service date.
- Compare special schedule against built-in schedule where possible.
- Compare special and regular departures by their actual calendar departure date, not only their GTFS service date. PATCO can encode early-morning regular trains as `24:xx` on the prior service day while the PDF uses `12:xx AM` on the special-schedule date; display the special timetable once and do not also render that regular candidate as removed.
- Mark adjusted departures and show original scheduled departure:
  - `Adjusted from 7:52 PM`

Offline/cache behavior:

- Cache parsed special schedule data.
- Retain a usable special schedule when a later check fails. In widgets, keep the `Special schedule` header without adding an age-only warning for that retained schedule.
- If a PDF is known to have failed and no usable schedule remains for the displayed service day, widgets show `Special schedule not applied` with `Check PATCO's PDF for train times`; the link opens the recorded source PDF directly.
- Evaluate widget warnings against the displayed departure's service date. Yesterday's missing or stale verification must not warn about today's service. Overnight departures can still refer to yesterday's service date.
- Without a usable special schedule or a recorded PDF failure, missing verification or verification at least three hours old can still show `A special schedule may apply` with the official schedules-page link. Do not describe this fallback as a confirmed parser failure.
- Diagnostics record download/parsing stage, source PDF, available page/direction/row/station context, parser reader/fingerprint, and whether older data was retained. Provide a force-download-and-reparse action that bypasses cached results.

Manual refresh:

- Pull-to-refresh should refresh:
  - Location
  - Departures
  - Alerts
  - Special schedule data
  - Reachability estimate
- Foregrounding the app should refresh location and departures.
- The Information sheet includes `Refresh Schedule`, which forces a fresh GTFS download even when the current feed has not expired. Place the active feed's valid-through status directly above this button and explain that schedules update automatically while manual refresh checks immediately. Disable duplicate taps and show progress while refreshing.
- In the schedule status block, identify PATCO as the schedule-data source and display the loaded base GTFS feed version when one is available. Also show the last check timestamp, the last actual schedule-update timestamp, and the prior feed version. A download that matches the existing schedule is a check, not an update; preserve the last-update fields until a changed feed replaces the persisted schedule. For the bundled schedule or migrated metadata without update history, state that the last update was included with the app and that the prior version is unavailable.
- Present the privacy policy as a native in-app page populated from the repository's raw `privacy.md` file. Show loading and retry states, preserve external links, and offer the GitHub page as a fallback when the raw policy cannot be loaded.
- On success, compare the validated downloaded schedule with the persisted base schedule, excluding source metadata. Reload departures and widget timelines only when schedule content changes. Use concise result text: `Schedule updated.` when data changes and `Current schedule is the latest.` when it does not.
- Always compare a downloaded GTFS feed with the persisted base GTFS feed, never with a temporary PDF-derived special-schedule feed that may currently be applied for display.
- Refreshing the base GTFS feed must not replace an applicable PDF-derived special schedule in the current experience. After loading an updated base feed, reapply cached special schedules before recalculating visible departures or reloading widgets.
- On failure, show `Unable to refresh the schedule. Try again.` If the current schedule cannot be loaded, explain that the refresh could not proceed for that reason.

## Alerts

Website alerts:

- Pull active PATCO website alerts.
- Hide alerts box entirely when there are no relevant alerts.
- Avoid showing unrelated informational links such as service animals.
- Preserve alert/advisory dates because the effective date is user-critical.
- Filter out stale date-specific advisories once their date has passed.
- Advisory text must wrap fully; do not truncate service-advisory content.
- When alerts exist, present a compact summary that can expand to show additional alerts. Keep the section hidden when there are none.

X/Twitter:

- PATCO posts some alerts on X at `@ridepatco`.
- Keep the Information-sheet link to the X account.

## Widgets

Widget diagnostics:

- Arrival activity includes structured Bluetooth scan IDs, permission/radio state, foreground/background lifecycle, GPS age/accuracy at handoffs, actual callbacks, fingerprint match method, and accepted/ignored decision reasons. Repeated packet logs are throttled while outcome counters retain received callbacks. Trip summaries separate directly GPS-detected, Bluetooth-detected, and undetected stations without backfilling; counters cover the current observer run, not time suspended or force-quit. Retain up to 1,700 arrival events, reserving 200 for Bluetooth samples so noise cannot evict transitions and summaries. Exports remain user-initiated.
- When Bluetooth diagnostics are enabled, active tracking samples candidate devices from the existing service-filtered scan. These raw diagnostic samples are separate from on-device learning. No extra scan or permission request is introduced. Candidate events include device ID, bounded advertised name, service UUIDs, manufacturer bytes (up to 512 bytes, base64), signal strength, first/latest observation times and counts, plus journey and scan context. Recognizable phones, tablets, audio accessories, keyboards and mice are excluded by name; unnamed devices cannot be reliably classified. Keep at most 256 candidate devices per monitoring run, log unchanged devices at most every 30 seconds (changed advertising metadata at most every 5 seconds), and share the 200-event Bluetooth sample retention budget. This is sampled discovery evidence, not a complete survey. Candidates never assign stations, infer stops, or establish arrival/departure; station association requires subsequent validation. The export notice discloses Bluetooth identifiers and advertising data.

- The same five-tap Information-header gesture reveals an arrival activity link. Keep a separate, persistent, local rolling log of the latest 500 arrival/location events, with refresh, clear, and text sharing controls. Record reading age and accuracy, nearest station and distance, confirmed detected station, route origin/destination, exact arrival-gate decision, location failures, and successful reversal. Do not log raw coordinates; station names and distances can still reveal travel patterns.

- The Information screen links to a local-only Widget Diagnostics view with Widget, App, and All filters, defaulting to Widget. Hide the diagnostics card from the normal Information screen and reveal it only after a special five-tap gesture on the app identity header. Retain the last 100 widget events and last 100 app events independently in the shared App Group, with refresh, clear, and an export icon sharing the current filtered log.
- Behind the same five-tap unlock, provide a separate Location diagnostics section linking to a live location map. Show the reported coordinates, accuracy-radius circle, latitude/longitude, accuracy in feet, reading timestamp/age, Precise Location permission status, and reading-quality categories. Quality is high at up to 75 m, moderate through 150 m, low through 300 m, and very low above 300 m; readings older than two minutes or future-dated are stale. These categories are not confidence percentages or station-arrival guarantees.
- The map uses a separate read-only location manager without publishing route decisions or writing widget caches. Request continuous updates only while this screen is visible and the app is active; stop on navigation away or backgrounding. Merely unlocking diagnostics must not start location updates. Coordinates are displayed live, not recorded in the rolling logs. Include a Follow location toggle.
- Group each timeline-provider invocation into one diagnostic record with second-precision start time, location outcome and age, total duration, departure count, and next requested reload time. Record manual widget location checks separately, since a subsequent timeline run is controlled by iOS.
- Also record app opening, foregrounding, and app-initiated widget reload requests so a widget run can be distinguished from activity while the app is open. A reload request is not proof that iOS ran the widget immediately.
- Distinguish a new fix, a cached fix, a timeout, denied access, and a Core Location error. Log shared route revision, station names, reason for route changes, and arrival-check distance/accuracy/age. Do not record raw coordinates; route diagnostics can reveal travel patterns and remain local unless the user exports them.
- Explain that iOS controls actual provider execution and that prebuilt departure entries can advance without another widget run.

Supported widget sizes:

- Small
- Medium
- Large

Widget behavior:

- Enable widget reachability by default when no preference exists, preserving an explicit opt-out. Place the toggle in Widget Diagnostics, not the normal Information screen or arrival log.
- Widgets should use the same saved route pair as the app via App Group defaults.
- Use one revisioned route record in the App Group, protected by an in-process lock, cross-process file lock, and atomic writes. App and widgets read the same committed route; reject stale-revision writes and location observations older than the route decision. Initialize from legacy saved-route defaults for upgrades. Do not create independent extension-local route authorities when shared storage is unavailable.
- Widgets may resolve a station from a fix no older than two minutes, with positive accuracy within 75 meters, position-plus-accuracy inside the 150-meter station boundary, and at least a 75-meter distance advantage over every other station. A manual route selection blocks intermediate-origin substitution but permits confirmed destination arrival. Reversal uses the saved return endpoint, persists one new revision, ends shared journey tracking, and requests updates for both widgets. The app adopts newer shared route revisions when opened.
- Both Home Screen and Lock Screen widget paths must check location authorization before using a cached fix. A denied or restricted request must not fall back to cached location; clear it and show schedule-only content.
- Widgets must not independently reorient the shared route merely because an endpoint is nearer; apply only the shared coordinator's confirmed-station rules.
- Widgets must request and validate their own current location so reachability does not depend on the app being open.
- Use nearest-ten-meters desired accuracy and prefer a valid fix no older than two minutes. Allow up to eight seconds for a request and retain a valid system or shared fallback no older than 15 minutes when authorized but iOS cannot provide a fresh fix. Label fallback location age rather than presenting it as current.
- Treat widget location as fresh for 0-3 minutes, recent for 3-15 minutes, and unavailable after 15 minutes. Fresh usable location may show confidence-colored reachability. Older snapshots must not drive station decisions or display reachability. Keep scheduled departures visible when guidance expires or location cannot be obtained.
- Recalculate reachability for each timeline entry using the retained location snapshot only while the snapshot is fresh, and stop calculating and displaying reachability once that snapshot is more than three minutes old.
- At timeline generation, use MapKit to refresh the walking or driving ETA for the shared route. Fall back to the distance-based estimate when no matching fresh MapKit estimate is available.
- Reuse an authorized shared app/widget location immediately when its age is zero through two minutes and accuracy is positive and within 150 meters. Honor explicit fresh-location requests by bypassing this shortcut, and label cached reuse in diagnostics.
- Limit widget special-schedule networking to a four-second timeout with cached fallback. Cancel directions after four seconds and preserve usable cached travel estimates on failure. Location requests retain their eight-second timeout.
- Load and apply schedules once per Home Screen timeline run, resolving one consistent route for its entries. Both Home Screen and Lock Screen widgets prepare sorted, deduplicated departure-change entries over 24 hours, with early minute updates and hourly fallback entries even when service is empty. Requested reloads remain controlled by WidgetKit; longer timelines do not guarantee immediate display or new data downloads.
- Temporary at-station routes must be published through the shared revisioned coordinator; widgets must not substitute independent route defaults for a committed app route.
- Widgets should show scheduled departures and use special schedule cache where available.
- Widgets should avoid overcrowding:
  - Small: up to 3 compact departures when space allows
  - Medium: about 3 departures
  - Large: can show more, for example up to 10
- Small and medium widgets should show the first unreachable departure followed by the next reachable departures, so users can see when the first catchable train is.
- If several immediate departures are unreachable, skip extra unreachable departures after the first one in compact widgets.
- Widget reachability should use the same saved/inferred mode and same status thresholds as the main app as much as WidgetKit allows.
- Widget reachability resolves the same App Group sticky mode as the app for the selected origin, including manual car/walk choices that remain active until station arrival.
- If the user is outside the far-away cutoff, widgets should omit reachability coloring/status and simply show scheduled departures.

Widget departure styling:

- Use reachability colors on departure times where possible.
- Widget reachability is approximate and can only update when the widget timeline/location snapshot updates.
- With a current catch estimate, small and medium Home Screen widgets show a consecutive window containing the first reachable train and its immediately preceding train when space permits. Otherwise, show the first upcoming scheduled trains. The main Home Screen widget tap opens the app's current Departures screen even during special schedules.
- Do not show widget countdown/time-until-departure labels because WidgetKit cannot keep them precisely current without battery-heavy timeline churn.
- Keep each departure on a single compact row in chronological order within the visible window. Do not add `Tomorrow` or weekday labels beneath widget departure times because the extra line can overflow compact and medium widgets.
- Show scheduled departure time and arrival details instead.
- Small widgets should show the arrival time without the `Arrives` label to avoid clipped destination text.
- Do not show route duration in widgets.

Widget limitations:

- Widgets are not scrollable.
- iOS controls widget refresh cadence; the app can request timeline reloads, but cannot force constant updates.
- Prefer battery-conscious timelines. Prebuild departure-change entries over 24 hours, minute-offset entries for the first 15 minutes, and hourly fallbacks. Expire guidance in future entries when its location or travel estimate expires. With usable guidance, request a reload at the earlier of location expiration (181 seconds) and Maps estimate expiration (300 seconds), no sooner than one minute from completion. Retry unavailable guidance after five minutes; use 15 minutes when reachability is disabled and 30 minutes without service. Automatic location attempts have a three-minute cooldown after success or five minutes after failure; manual refresh bypasses the cooldown. WidgetKit controls actual execution and redraw.
- Lock Screen widgets request reloads every ten minutes during eligible shared journey tracking or a matching active/stale Live Activity, otherwise every 30 minutes. They display scheduled departures, not reachability, and read the same committed route as the Home Screen widget.
- While the app is active and receiving meaningful location updates, request a widget timeline reload at most once every two minutes. Route changes, mode changes, and arrival-mode clearing may request immediate reloads.
- App-side widget reload requests must go through one throttled helper so foreground refresh, location updates, special schedule changes, and schedule checks do not trigger overlapping widget runs. Routine app reload requests are throttled for about one minute. Forced route/mode/arrival reloads are allowed immediately but deduped within a couple seconds. Diagnostics should record both executed and skipped app reload requests.
- App and widget may refresh independently, but both must resolve the same shared route, temporary station route, explicit/inferred transportation mode, reachability thresholds, and cached ETA rules so refreshing either surface does not produce a different logical result from the same inputs.
- Recalculate the nearest station within the selected route immediately whenever either route endpoint changes; do not wait for another Core Location callback. While route controls are expanded, update the nearest-route display without overriding the endpoints the user is editing.
- Include an interactive refresh button on supported widget systems. A manual refresh bypasses the shared cache and `CLLocationManager.location`. Receive continuous updates for up to eight seconds, finishing early only for a usable reachability fix (positive accuracy through 150 m, non-future age through two minutes). Retain new poorer readings as fallback, but never an old cached reading for a manual request. A transient location-unknown error must not end the attempt immediately. Stop updates on completion or timeout. Apply destination-arrival resolution inside the refresh intent rather than waiting for the next provider run; classify a poor fallback as unavailable for guidance, not a successful reachability refresh.
- Implement manual widget refresh as an App Intent-backed `Toggle` with a custom button-like style. Use the toggle's immediate optimistic state to replace the refresh arrow with a stable hourglass symbol while the intent runs, then reset it with the refreshed timeline. Do not rely on an indeterminate `ProgressView`, which may render as an empty circle in an optimistic widget snapshot. Do not invalidate the departure rows or freshness status because redacting and restoring the full content creates a distracting double flash. Ignore duplicate refresh requests and clear stale in-progress state automatically if WidgetKit interrupts the refresh.
- On medium and large widgets, show one concise freshness message. Show `Updated` for fresh location, `Tap refresh to check which train you can make` for expired guidance without a failed request, and `Location unavailable · Your arrival time can't be estimated` when the request failed or no location exists. Small widgets use a location icon with equivalent accessible wording.
- Rely on WidgetKit's automatic timeline reload when the refresh App Intent returns; do not also request an explicit reload from that intent because it can cause two visible widget updates.
- Include an interactive car/walk button that displays the current reachability mode. Tapping it switches the shared, origin-specific mode and reloads widget timelines so the app and widgets remain synchronized without requiring the app to open.
- Include a Home Screen reverse-route action using `arrow.left.arrow.right`, ordered before car/walk and refresh. Swap the current shared endpoints atomically with a revision check, persist manual intent, end shared journey tracking, and request updates for both widgets without opening the app or requiring location. Show the same optimistic hourglass as refresh. The Lock Screen widget has no reverse-route control.
- Automatic underground arrival reversal is best-effort. A broad uncertainty radius can prevent confirmation despite a fresh position near the station; do not loosen safeguards merely to force a reversal. Manual reversal is the widget-only fallback when destination arrival was missed.
- Implement the widget car/walk control as an optimistic App Intent-backed toggle. Replace the current mode icon with the same stable hourglass used by manual refresh while the mode change is processing, then show the new car or walking icon when the updated timeline arrives.
- Keep widget header controls in fixed 30-point footprints and give the title stack layout priority so switching between car, walking, and hourglass symbols cannot resize the `Next PATCO Train` title.
- Do not include a decorative train icon in the Home Screen widget header; reserve that space for the route and the interactive mode and refresh controls.
- Tapping the widget should open the app through `patconext://widget`; the app should refresh location, departures, alerts, special schedules, and reachability when foregrounded from the widget.

## Live Activity

Purpose:

- Track a selected scheduled trip on the Lock Screen and Dynamic Island.
- Be explicit that information is scheduled, not live train telemetry.

Start points:

- Departure detail sheet: `Show departure on Lock Screen`; distinct from the Lock Screen widget, which shows upcoming trains.

Before scheduled departure:

- Show:
  - Route title
  - Scheduled departure time
  - Scheduled arrival time
- Show route direction, for example `Westbound to Philadelphia`
- Show a special schedule badge if the departure comes from a special schedule
- Show `Adjusted from 8:22 PM` if the special schedule departure differs from the standard schedule
- Show a native countdown labeled `Scheduled departure in` in the Lock Screen and expanded Dynamic Island presentations.
- Build the active countdown from one system-managed bounded interval ending at the scheduled departure, showing minutes and seconds. When `isLuminanceReduced` is true, switch to the system-managed relative-date presentation at minute precision, such as `in 4 min`, so Always-On display never shows a partial clock value such as `4:--`. Label the reduced-luminance value `Scheduled departure`; label the active value `Scheduled departure in`. Both variants derive from the system clock; do not use a separately scheduled reduced-luminance timeline.
- Do not put the countdown in compact Dynamic Island regions because native timer text reserves excessive horizontal width there.
- Do not show `On train`, `Departed`, or `Trip in progress` before scheduled departure.

After scheduled departure:

- Use an explicit departure-time timeline transition to replace the countdown with `Scheduled departure time has passed`. The bounded timer must not count upward; exact presentation transitions remain subject to system execution limits.
- Never use an unbounded relative or timer-style date that begins counting upward after scheduled departure.
- Do not claim the train actually departed or is in progress.
- A next scheduled stop can only be shown if explicit state updates are available. Without guaranteed background execution or server push, do not depend on scheduled stop advancement being reliable.

After all scheduled stops have passed:

- After scheduled arrival plus a ten-minute grace period, show `Scheduled trip ended` in the expired presentation and `Ended` in compact Dynamic Island views. This describes the schedule, not confirmed physical arrival.

Implementation detail:

- Live Activity state includes:
  - departure date
  - arrival date
  - scheduled stops excluding origin
  - optional current scheduled stop index
  - last updated
- Existing activities should be ended before starting a new one.
- Live Activity should support deep linking into the selected departure detail using a custom URL like `patconext://departure?...`.
- Lock Screen, Dynamic Island, and Apple Watch compact views should include the selected departure time where the system layout has room.
- Set the Live Activity stale date to scheduled arrival plus ten minutes. Schedule local cleanup for that deadline and cancel pending cleanup when an activity is stopped, replaced, or completed by detected arrival.
- Reconcile expired activities and restore pending cleanup on app launch, foreground refresh, and background location updates. Expired activities are ended with immediate dismissal when the app receives execution time.
- Local cleanup cannot guarantee dismissal while the app is suspended or force-quit. Guaranteed dismissal without app execution requires a server-sent ActivityKit update, which this release does not implement.

Important Live Activity limitation:

- iOS may throttle or stop app execution. Native bounded timer text can reliably count down and freeze at zero, but arbitrary SwiftUI state calculations may not transition to different content exactly at stop boundaries unless the Live Activity receives an explicit state update.
- Since this app has no real-time feed, never use live-operation wording such as `Departed` or `On train`.
- Without a hosted backend/push service, the app cannot guarantee automatic dismissal or stop-by-stop updates if the app is not launched again.

## Location Behavior

Location permission:

- Request when-in-use location permission.
- Before the first system permission prompt, show a one-time explanation that location enables reachability and at-station detection. `Not Now` dismisses it without repeated startup prompting.
- On Departures, offer `Enable leave-by times` before requesting permission, `Open Settings` for denied or restricted access, or `Refresh location` when authorized but unable to obtain a usable fix.
- Include the same contextual location action in the Information sheet's Reachability section when permission is not available.
- Desired accuracy should be close enough for transit use, around nearest-ten-meters where practical.
- On cold launch and each return to the foreground, start authorized location updates and explicitly request a location immediately, independently of schedule downloads. Manual refresh must also request location before awaiting schedule networking. Preserve the first-use permission explanation and do not request location when access is denied or restricted.

When location is unavailable:

- Show friendly text.
- Allow manual station selection.
- Use saved/default route pair rather than failing.
- If location cannot be determined, the selected station should come from the saved route/default route, not an arbitrary nearest station guess.

Station orientation:

- The selected route pair is the user’s default.
- Location should choose eastbound vs westbound direction based on the nearest route endpoint when the user is not in an active station-to-station journey.
- Detecting the user at the active origin locks the current destination for up to four hours. While locked, crossing the route midpoint or arriving at an intermediate station must not reverse direction; intermediate stations become temporary origins toward the locked destination.
- Accepted destination arrival persists the reversed route and shows return-direction departures, including journeys temporarily showing an intermediate origin. Merely crossing the destination boundary does not bypass arrival confirmation.
- A confirmed at-station fix or an accepted repeated underground station estimate may activate a temporary origin; merely being nearest to another station is not enough. Estimated stations remain labeled as estimates.
- Foreground location updates should run while the app is open and request a fresh location at a controlled two-minute interval in addition to CoreLocation's normal updates. Refresh the `Current station: [station]` summary as location changes.
- Route and station state changes should refresh the station summary and departures together, without issuing duplicate departure refreshes from both callbacks and change handlers.
- Destination arrival uses a separate confirmation policy from current-station presence. Precise confirmation requires distinct stopped readings no older than 15 seconds, speed 0 through 0.5 m/sec, position plus accuracy inside the 150-meter boundary, and neighboring-station ambiguity checks. Use five seconds of evidence with accuracy up to 20 meters and drift up to 10 meters, or ten seconds with accuracy up to 50 meters. Gaps over 15 seconds reset stopped evidence; duplicate timestamps never count twice.
- A separate best-effort underground destination estimate accepts fresh readings with accuracy 50 through 2000 meters only after reliable journey progress, sufficient approach distance, destination proximity, and neighboring-station separation. Require distinct destination readings spanning ten seconds, with gaps no longer than 90 seconds. Log this as estimated arrival, not precise GPS confirmation. Reset evidence on destination changes and invalidated progress; log count, span, gaps, and rejection reasons.
- Explicit destination changes reset arrival detection, including changing back to the original destination. Selecting a destination while already inside its accuracy-expanded station boundary blocks arrival until a valid fix establishes departure from that boundary. Manual station overrides must not suppress a later valid destination arrival. Destination-only changes from a temporary origin preserve the original return endpoint.
- On confirmed arrival, persist the reversed route, refresh departures and widgets, end outbound Live Activities, and show a dismissible `At [station]` banner with `Return departures to [return station] shown.` for eight seconds. Do not send a system arrival notification or request notification permission.
- Future-date planning must not perform automatic location-based route changes or destination arrival. Selecting a future date ends background journey tracking.
- Enable background location updates only for an eligible current-day journey: a valid origin-station visit, a current explicitly selected Live Activity trip, or departure from a just-completed arrival station while foregrounded. Merely browsing away from a station must not start tracking. Limit each tracking session to two hours and end it on arrival or location permission revocation.
- Disable the location distance filter during active journey tracking so stationary fixes can support arrival confirmation; restore the 25-meter filter when tracking ends. iOS and underground reception still determine whether fresh fixes are delivered.
- Suppress immediate rearming at a completed destination, but allow an explicit return Live Activity to override suppression. Reopening the app permits tracking at the new return origin; a foreground departure beyond 300 meters plus accuracy also permits rearming without requiring the rider still to be at that origin.
- Clear location and travel-time caches when permission is revoked. Ignore in-flight MapKit results after revocation.
- Reachability should use a stabilized location snapshot, not every raw GPS update. Passive location movement should update reachability only after a meaningful movement threshold or short debounce interval to avoid badges flickering while the user is traveling by car or train.
- Entering or leaving a station is an immediate location boundary event: update the current-station panel, stabilized reachability location, route, and departures in one nonanimated UI transaction rather than waiting for the normal movement or debounce threshold.
- Precise current-station detection requires a fix no older than 15 seconds, positive accuracy no worse than 50 meters, position plus accuracy within the 150-meter boundary, and an unambiguous station. It does not require stopping and must not be confused with destination arrival. Invalid or stale fixes cannot confirm a station. Accepted intermediate stations can become temporary origins while retaining the destination and saved route; restoring the saved departure route must not erase journey progress.
- App catch and leave-by guidance requires an authorized location no older than two minutes with positive accuracy no worse than 150 meters. Reject future-dated fixes. Reevaluate freshness as the departure list refreshes, rather than relying on a remembered station ID. When guidance is unavailable, keep scheduled departures and show `Reachability unavailable - refresh your location` (or the permission-specific action).
- Preserve a still-valid reachability fix when a poorer update arrives, and renew its timestamp from newer stationary fixes without forcing travel-time recalculation. Request foreground location every 30 seconds. The main Refresh requests location before schedule networking. Hide the location action during refresh and avoid a redundant button when guidance is available.
- Temporary station routes are shared with the widget, expire after 12 hours, and are cleared when the rider leaves the temporary origin or manually saves another route.

## Route Defaults

Default route if none saved:

- `Lindenwold` to `15/16th and Locust`

Saved route:

- Support named local saved routes with selection, editing, and reordering. Creating or editing a saved route does not itself select it as the active journey.
- Save origin/destination station IDs to App Group defaults.
- Widgets use the same saved route.
- Keep temporary at-station origin/destination IDs separate from saved route IDs so using a nearby station never changes the user's preference.

## Siri / App Intents

- Provide App Intents for next departures and reachable departures.
- Expose these actions to Shortcuts so users can create phrases such as:
  - `What are the next PATCO trains?`
  - `When is the next reachable PATCO train?`
- Do not require the spoken phrase to include the app name, but users may need to create or run the Shortcut once before Siri recognizes the phrase.
- Without App Shortcuts adoption/learning or a user-created Shortcut phrase, Siri may treat `Next PATCO` as a contact/search term instead of invoking the app.

## CarPlay

- CarPlay support is intentionally removed.
- Do not include CarPlay scene declarations, CarPlay Swift files, or CarPlay entitlements.
- Do not include invalid entitlements such as `com.apple.developer.carplay-maps`.
- Revisit CarPlay only if Apple grants an appropriate CarPlay entitlement for the developer account and the app has a review-safe in-car use case.

## Visual Style

General:

- Use compact, transit-focused UI.
- Avoid making route controls dominate the main screen.
- Keep route controls collapsed by default.
- Use 8px-style corner radius for cards.
- Avoid large decorative content.

Important visual details:

- Main route title should be prominent but not oversized.
- Change button should be small and secondary.
- Scheduled departures should be readable and scrollable.
- Avoid excessive white space in departure rows.
- Information sheet should use this order:
  - Compact app identity and marketing version
  - Untitled unofficial-app disclaimer card
  - Official PATCO website and `@ridepatco` links
  - Schedule Information, with valid-through status, current and prior feed-version details, last check/update timestamps, and the high-contrast `Refresh Schedule` button
  - Reachability
  - Siri Shortcut
  - Privacy
  - Open Source Software as the final section
- Avoid excess space between the Information navigation title and app identity header.
- Keep the Information title and its 46-point circular close control pinned above the scrolling content, matching the Departure Details dismissal treatment.
- The Open Source Software section attributes ZIPFoundation 0.9.20 and links to a document-style screen containing the project URL and complete MIT license text.

## App Store Assets

### Screenshot Set and Order

Use `AppStoreData/Version-1.6.0` for metadata and both screenshot sizes (including `iPhone-Large`). Keep this order:

1. Know when to leave
2. Home Screen widget
3. Departure Details
4. Follow your trip
5. Lock Screen widget
6. Lock Screen departure display
7. Plan your trip
8. Arrive by
9. Plan a round trip
10. Safety

The product page header (3840 x 1646) compares three trains under "Know which train to catch". Search results (3840 x 2560) highlight leave-by guidance under "Leave on time. Catch your train." Retain the Creative-Assets photo credit and adaptation notice. Store listing updates are separate from TestFlight uploads.

Use numbered filename prefixes such as `01-`, `02-`, `03-`, `04-`, and `05-` to preserve the intended upload order. Do not display sequence numbers within the screenshot artwork itself.

### Screenshot Content

- Use actual, current app UI rather than reusing screenshots from an earlier release.
- Screenshots may include concise promotional headlines and supporting text, provided all claims accurately describe the current app.
- On main-screen screenshots, show the prominent date selector directly below the title to demonstrate future-date planning. Use a stable calendar date rather than relative labels such as `Today` or `Tomorrow`.
- Scheduled departure and arrival times, trip durations, station names, and schedule status may remain visible.
- Do not display sequence numbers inside the images.
- Do not include personal information, private data, debug controls, placeholders, Simulator chrome, or unrelated Home Screen content.
- Keep the app UI legible and unobstructed. Copy must describe scheduled service accurately and must not imply that the app provides real-time train movement.
- The first screenshot caption is: `Know which train you can catch` with `Leave with confidence for your scheduled train.` Show the current Car/Walk selector, station-arrival estimate, missed-train guidance, and a likely departure with leave-by guidance.
- The At Station screenshot should clearly show the current-station card, departures from the detected station, and the action for returning to the saved starting station.
- The second screenshot caption is: `Departures at your station` with `See the next scheduled trains from where you are.`
- The third screenshot caption is: `See the full trip before you go` with `Review scheduled times, fares, the route, and every stop.` Show current Departure Details content, including the likely-to-catch status, shared car/walk travel context, paired `If you leave now` and `To make this train` timing guidance, plus the Lock Screen action.
- The Home Screen widget and Lock Screen Live Activity images must show their UI in the context of a modern iPhone. Keep the widget or Live Activity as the sole focal content on the device screen; do not include an unrelated Home Screen app grid or dock.
- The widget and Lock Screen images should preserve their horizontal UI composition within a portrait promotional canvas. Do not upload either raw landscape image into a portrait screenshot set because App Store Connect can rotate it.
- The widget caption is: `Your next trains, at a glance` with `See your saved route and upcoming scheduled departures without opening the app.`
- The Lock Screen Live Activity caption is: `Keep your scheduled trip on the Lock Screen` with `Selected departure and arrival, right on your Lock Screen.`
- The Lock Screen widget caption is: `Your next 3 trains, on your Lock Screen` with `See upcoming scheduled departures without opening the app.` Show its rectangular widget with a compact route title and three scheduled departure times.

### Technical Requirements

- App Store Connect accepts between 1 and 10 screenshots for each device size and localization.
- Screenshots must use JPEG, JPG, or PNG format and must not contain an alpha channel or transparency.
- Use `1242 x 2688` pixels for all six portrait screenshots in this set, including the widget and Lock Screen promotional images.
- Apple also accepts `1284 x 2778` portrait and `2778 x 1284` landscape screenshots for the same display class, but a submitted set should use consistent dimensions and orientation for comparable screens.
- Export final submission assets as RGB JPEG files and verify dimensions and alpha status before upload.

Current filename convention:

- `01-Know-Which-Train-You-Can-Catch.jpg`
- `02-At-Station-Departures.jpg`
- `03-See-The-Full-Trip.jpg`
- `04-Home-Screen-Widget.jpg`
- `05-Lock-Screen.jpg`
- `06-Lock-Screen-Widget.jpg`

### 1.3 Released Baseline

- Start from the approved 1.2 code and preserve its App Group, bundle identifiers, widget kinds, and legacy-route migration behavior.
- Released features include named saved routes, earlier-departure grouping, route-map progress, location-based destination and remaining-stop arrival estimates, manual arrival recovery, revised departure details, and widget reachability improvements described above.
- Preserve previous release assets as historical records. Version 1.3 screenshots and metadata are stored in `AppStoreData/Version-1.3.0/`; local walkthrough videos remain excluded from Git.
- Investigate timely automatic widget location delivery separately from cache duration. Prebuilt entries do not run location requests, and requested provider reloads are not guaranteed timers. Do not describe a longer cache window as a fix for delayed execution.
- Automatic underground arrival remains best-effort; use manual Home Screen route reversal when location uncertainty prevents confirmation. Any future automatic inference must be validated against premature reversal and neighboring-station ambiguity.

### 1.4 Released Scope

- Start from released version 1.3, preserving App Group identifiers, bundle identifiers, widget kinds, saved routes, and migration behavior.
- Prioritize the special-schedule PDF compatibility fix affecting 1.3 and earlier, with per-day failure isolation, cache recovery, and actionable diagnostics.
- Keep 1.3 metadata and screenshots unchanged as historical assets. Release metadata and screenshots are under `AppStoreData/Version-1.4.0`.
- Include refreshed station information, feedback, last-train planning/reminders, trip presentation, and widget refresh reliability. Required-upgrade policy is channel-specific and currently disabled for both App Store and TestFlight; publishing source does not enable enforcement.
- Bluetooth station detection and survey code are retained for a later release, but are unavailable in 1.4. Do not define `PATCO_BLUETOOTH_ENABLED`: exclude CoreBluetooth API usage at compile time, hide Bluetooth UI, and never request Bluetooth permission, including when tracking starts. In 1.5, the survey capture limit is 250,000 events.
- Public release is confirmed by the app owner on December 3, 2026. Apple approval does not establish completion of every local QA checklist item.

### 1.4 Widget Interaction and Verification

- Each action provides progress feedback only on its own control and restores the control when work completes. Do not couple all three buttons' feedback to a global animation.
- Bound manual-refresh work and preserve useful cached departures and travel guidance on timeout. Publish guidance before optional PDF verification; defer that check to provider refresh rather than extending an interactive action.
- Reverse committed route and cached schedule data without waiting for fresh GPS or network work. Use short interactive timelines and a 30-minute interactive cache lifetime; this is not permission to treat location or Maps estimates as fresh for 30 minutes.
- Keep reachability freshness independent of special-schedule verification. Location unavailable must not masquerade as an invitation to refresh already-available guidance.
- Build 111 passed 246 core tests and 52 UI tests each on iOS 27.0 and iOS 18.5. Its older-simulator suite required a clean test rebuild; retain the failed attempt and subsequent passing evidence in `Tests/release/BUILD_111_RESULTS.md`.
- Build 112's warning changes passed 247 core tests, with one optional live-network test skipped, plus app/widget Release build and signed archive checks. The full UI matrix was not rerun for 112. Both archived binaries were checked for absent Bluetooth API references.
- Post-upload test-only commit `27ff224` simplifies Swift type inference for the CI compiler. All five affected tests passed locally. GitHub run `47140640180` initially could not acquire a hosted runner; its retry passed regression checks and the app/widget build, but the overall retry ended cancelled. Do not describe this as a fully green CI run.
- December 2 and 3 PDFs were downloaded, parsed, and verified as applied during build 111 checks. These observations are dated test evidence, not a guarantee about later website changes.
- Physical 1.3-to-1.4 upgrade preservation, real-device WidgetKit delivery, iOS 17 runtime coverage, and final distribution-build QA remain separate release checks.

### 1.4 Trip Tracking Experience

- During active tracking, automatically frame the train and nearby stops rather than the entire route. Include the adjacent passed and upcoming stations, display their names, and enlarge station markers. Manual pan/zoom pauses camera following; the `Follow train` icon restores it. Untracked trips retain the route overview.
- Keep pre-trip guidance compact: one leave-by/travel-duration line, with the detailed timing breakdown in a collapsed `Travel details` disclosure. During travel, show next-stop and estimate context within the time summary instead of adding another status section.
- Use a `Track trip progress` toggle and a separate `Show departure on Lock Screen` toggle. After scheduled departure, show `Waiting for departure` until there is evidence of progress beyond the origin. The timetable by itself does not switch the layout to on-board.
- Present `Estimated arrival` and `Scheduled arrival` as aligned, readable rows rather than a giant estimate and small comparison text. Keep the selected-train context explicit; when tracking a different train, do not label a mismatch with that selected timetable as evidence of actual early/late operation.
- Label speed as estimated and withhold speed, including stopped status, before evidence indicates departure from the origin. Prevent user-location and train annotations from obscuring each other.
- Provide explicit `Track this trip` and `Stop tracking` actions independent of the `Show on Lock Screen` toggle. Tracking does not require Live Activities to be enabled. Hiding the Lock Screen display retains trip progress; stopping tracking cancels the session and removes its Live Activity without reversing the route.
- Permit starting after scheduled departure until the existing journey-expiration deadline. Do not infer boarding or actual departure from the timetable. Completed trips cannot be restarted; cancelled trips can restart only through an explicit user action, not a background callback.
- Place a journey-status summary immediately after the scheduled/estimated times, before tracking controls and the map. Distinguish scheduled, tracking, stopped, and completed states. Keep location quality separate from tracking state, showing the last detected or estimated station and observation age.
- Show the next stop only with current progress evidence; use `Next expected stop` when the latest passed stop was inferred. Expired progress falls back to the last known station rather than asserting the next stop. During tracking, show the remaining-stop count and keep passed stations expanded with the existing solid/dotted distinction.
- Keep `I've arrived` secondary during travel. Require confirmation unless a fresh accurate reading places the rider within the destination boundary. Show a persistent completion state and `Return to departures` action instead of closing the sheet immediately.
- Disable tracking controls while an action is running, with visible progress wording. Confirm stopping, preserve cancellation against stale callbacks, and avoid automatically rearming the same cancelled trip before its expiry. These changes supersede the 1.3 Lock Screen-start behavior above.

### 1.4 Reliability Foundations

- `JourneyCoordinator` owns lifecycle transition rules used inside the shared route transaction. App, widget and background arrival paths must not implement separate lifecycle rules. `TripTrackingController` owns app-side tracking commands; views retain presentation and confirmation prompts.
- Persist one journey state: `tracking`, `arrived`, `cancelled`, or `expired`. Terminal states cannot be changed by late callbacks. Explicit restart creates a new session only for a cancelled trip; it must not resurrect an arrived or expired trip.
- Decode legacy `completed` / `termination` fields and continue encoding those read-only projections for older readers during an upgrade. The route remains the shared source of truth; temporary station routes retain the active journey and progress.
- `AppRefreshCoordinator` runs special schedules, base schedule updates, service alerts and travel estimates in independent, coalesced lanes. Request authorized location before launching network work, including when a previous lane is still running. Keep usable cached estimates until their replacement arrives or they expire.
- Shared route persistence distinguishes absent data from read, decode, lock, backup and write failures. A failed mutation must not report success. Preserve the previous valid snapshot in an atomic backup; recover it when possible and retain damaged primary bytes separately. Record recovery and failures in diagnostics. If neither copy is valid, do not overwrite damaged data with defaults.
- Recovery may restore the previous committed revision, so diagnostics explicitly warn that the most recent action may need repeating. Backup recovery is exceptional, not an alternate route authority.
- GitHub Actions runs all `Tests/*Check.swift` checks and an unsigned app/widget simulator build for pull requests and pushes to `main` / `version-1.4`. Publishing the workflow requires pushing it; requiring its successful status for merging requires a repository branch rule.

### 1.4 Maintainability

- Shared schedule types, location policies, station/arrival evidence, journey progress,
  route coordination, caches and diagnostics are separated by responsibility under `Core`.
- Widget registration, timeline generation, location requests, Maps estimates, actions
  and presentation are separated into focused files without changing widget behavior.
- App travel estimates and coalesced widget reloads are owned by dedicated controllers;
  station browsing and fare presentation no longer live in the trip-tracking screen.
- Controllers accept injectable clocks and service closures. Travel cache storage can
  be isolated by preferences suite and directory; tests do not need live Maps requests.
- Named location thresholds preserve separate guidance, station, stopped-arrival and
  underground-estimate confidence rules. Existing threshold values remain unchanged.
- Behavioral controller tests cover stale responses, estimate expiry, competing cache
  writes, foreground gating and snapshot-before-reload ordering.

### 1.4.0 Release Verification Checklist

Operational reference: `OPERATIONS.md` defines state ownership and the schedule-based
ETA contract. `RELEASE_CHECKLIST.md` provides a per-candidate evidence/sign-off checklist;
its unchecked device items are not satisfied by simulator tests or deployment alone.
Arrival and route decisions include typed diagnostic context with journey key, route
revision, original observation time, evidence confidence, decision and nonconfirmation
reason where applicable. Existing readable messages and legacy logs remain supported;
shared activity exports use JSON lines. Informational events omit unknown context rather
than inferring it from later state. Prepared widget timelines do not confirm screen delivery.

Priority 2 verification adds behavioral startup/foreground integration coverage,
process-interruption recovery checks, a log-derived October 22 morning ride replay,
and an Xcode UI test target for journey controls, ETA presentation, map following,
large text and persisted trips across relaunch. Tracking-related source assertions
are replaced by outcome checks; unrelated legacy source checks remain supplemental.
UI fixtures are Debug-simulator-only and use isolated storage. CI runs the UI suite
and retains its result bundle. The ride replay reconstructs missing coordinates
and is not ground-truth location validation; physical-device checks below still apply.

1. Confirm every app and widget target uses `MARKETING_VERSION = 1.4.0`.
2. Set `CURRENT_PROJECT_VERSION` to an unused App Store Connect build number. Released 1.4 build: `112`; verify availability and increment for the next upload.
3. Perform release QA on a physical device or TestFlight build. Cover special schedules, future-date planning, location permission states, current-station departures, walking and driving catch guidance, destination-arrival route reversal, Home Screen and Lock Screen widgets, and Lock Screen Live Activities.
   - Include repeated destination changes back to the original destination, return-trip tracking, permission revocation while the app is closed, uncertain underground fixes with neighboring-station ambiguity, foreground and locked-screen route reversal without notifications, delayed widget reloads across midnight, poor connectivity, and Live Activity expiration. These background/device scenarios remain release QA requirements; simulator compilation and command-line checks do not establish their behavior. Use the arrival and widget logs for physical-device validation.
4. Create the iOS `1.4.0` version in App Store Connect and update the subtitle, promotional text, description, keywords, What’s New text, screenshots, support URL, privacy policy, age rating, availability, and App Review contact information.
5. Ensure App Privacy answers accurately reflect the final app and all integrated SDKs. Location is optional and used for nearby-station detection and local reachability estimates; do not claim that location data is collected unless the final implementation or an SDK sends it off-device.
6. Archive using the `Release` configuration, validate the archive, and upload it to App Store Connect. Wait for build processing, then run the final TestFlight check before choosing the processed build for review.
7. Submit the version with manual release enabled. After approval, review the live product page and release `1.4.0` deliberately.

## Data Model Expectations

Station:

- ID
- name
- coordinate
- sequence/order

Trip:

- direction/headsign
- stop times
- bikes allowed
- wheelchair accessible

Departure:

- origin
- destination
- trip
- origin stop time
- destination stop time
- departure date
- arrival date
- service date
- travel minutes
- optional schedule adjustment

Schedule adjustment:

- adjusted departure date
- original departure date
- source special schedule

## Build/Development

- Run `zsh Tests/run-checks.sh` for the full XCTest regression suite, including saved routes, current-station and destination evidence, underground trip replays, progress/map floors, per-stop arrival estimates, widget freshness, lifecycle recovery, and schedule edge cases. Use `--filter` to run individual checks. These checks supplement, rather than replace, physical-device and App Store validation.

- Run `zsh Tests/run-checks.sh --filter DestinationArrivalCheck` to cover arrival gating, preserved widget return endpoints, return-trip tracking policy, location freshness/accuracy boundaries, and scheduled Live Activity expiration boundaries.
- Filter for `MidnightScheduleCheck` to cover service-day rollover, special-schedule comparison, and daylight-saving time conversion. These checks supplement, not replace, physical-device QA.
- Filter for `FeedValidationCheck` for invalid station identifiers and safe cache/store rejection, `SpecialScheduleParsingCheck` for direction headings and incomplete PDF tables, and `WidgetTimelineCheck` for sorted, deduplicated 24-hour timelines and empty-service fallback. Arrival checks additionally cover repeated uncertain fixes, stale/reused readings, station ambiguity, evidence resets, and destination changes.

- App and widget targets must use the same marketing version.
- Both Info.plists should resolve `CFBundleShortVersionString` from `$(MARKETING_VERSION)` and `CFBundleVersion` from `$(CURRENT_PROJECT_VERSION)`.

### Source Organization

- `ContentView.swift` owns the home-screen model lifetime and lifecycle wiring. `HomeScreenModel` composes directly observable services and navigation; `JourneyLocationWorkflow` owns active-trip reconciliation even during future-date browsing. `HomeRouteController` owns route/station transitions, `HomeScheduleController` owns schedule browsing, and `HomeReachabilityPresentation` computes guidance from explicit inputs. `HomeScreenContent` and `HomeDeparturesSection` own rendering.
- Home route controls, departure toolbar, station panel, alerts, special-schedule banner and date picker are separate `Home*` views with explicit inputs and actions. Route persistence, location acquisition and journey transitions stay outside these presentation components.
- `DepartureListView.swift` owns departure-row rendering and special-schedule visual treatment.
- `Reachability.swift` owns travel-mode selection models, travel-time estimates, and catch-status formatting and deadlines.
- `DepartureDetailView.swift` owns the Departure Details sheet lifecycle, tracking actions and confirmation prompts. `TripDetailPresentation` derives trip identity, stop progress and ETA labels from a read-only snapshot; `TripJourneySummary`, `TripRouteMap`, `TripStopTimeline` and `TripFareSummary` render focused sections. The map owns camera-follow state, not journey state.
- `InformationViews.swift` owns the Information screen, diagnostics, privacy policy, and open-source license views.
- `AlertViews.swift` owns alert presentation helpers, and `PATCOColors.swift` owns the shared app color palette.
- Add every new app source file to the `NextPATCOTrain` target in `NextPATCOTrain.xcodeproj`.

Typical build command:

```sh
xcodebuild -quiet -project NextPATCOTrain.xcodeproj -scheme NextPATCOTrain -destination 'generic/platform=iOS' -derivedDataPath DerivedData CODE_SIGNING_ALLOWED=NO build
```

The warning below has appeared during development and can be harmless if the build succeeds:

```text
IDERunDestination: Supported platforms for the buildables in the current scheme is empty.
```

## Trip Tracking Guidance (1.5)

- Eight built-in signatures cover Broadway, City Hall, Franklin Square, 8th and Market, 9/10th and Locust, 12/13th and Locust (two), and 15/16th and Locust. The baseline is retained independently of learned records.
- Bluetooth proximity marks remain distinct from confirmed arrivals. Detecting a later station, radio silence, a schedule time, or app backgrounding never marks an earlier stop or creates a departure. No Bluetooth departure signatures are validated by the supplied surveys; GPS-observed departures remain available. This supersedes earlier inferred-pass stop presentation in both the map and stop list, without changing the core location-based ETA model.
- For built-in signatures only, one matching reading can mark proximity. Match full manufacturer payloads or registered identifiers; reject conflicting identities. A scan-session association may handle a later packet missing its payload. Names, prefixes and service UUIDs alone never establish a station.
- Use the existing service-filtered Bluetooth central scan during active trips with underground stops, when GPS is unavailable or near an underground station on the route (within 300 m after departure). Recheck eligibility on callbacks. Background delivery is not guaranteed.

### Underground learning and promotion

- Discovery runs independently of diagnostics without additional scans. Keep bounded local summaries (up to 64 rides and 64 signal hashes per ride, 30-day evaluation window). Other manufacturer formats are review-only. Timetable windows and partial observations do not qualify as station evidence.
- Learn only surveyed-format signals from the same radio with valid RSSI of at least -75 dBm, at least three accepted readings spanning six seconds, and successive accepted readings two to six seconds apart. Keep existing precise GPS and original independent Bluetooth anchor checks. Direct learning can assist provisionally on the second independently anchored trip and uses two prior qualifying trips for trust.
- For a missed stop, require two original full-fingerprint marks in route order, 30-600 seconds apart, with exactly one physically adjacent underground stop between them. Require a distinct candidate radio, more than eight seconds of separation from each endpoint, and a qualifying burst midpoint between 20% and 80% of the segment. Retained timing fractions must agree within 15 percentage points.
- Require two distinct qualifying rides in the same direction on different local days at least 12 hours apart. Exclude the current trip from promotion. Older sightings lacking complete evidence do not qualify retroactively. Never chain learned signals to validate neighboring stops.
- Build 250 restricts promoted matches to the physically adjacent next station after the furthest confirmed GPS or Bluetooth stop on the active route. Do not advance from schedule alone. Reject traveling signals and quarantine conflicting associations. Two independent timing conflicts clear promotion evidence for that direction; require two fresh qualifying trips to regain trust. The existing timing consistency veto remains in effect.
- Diagnostics > Bluetooth Station Learning exports a version 4 JSON report even with zero learned records. Include built-in reliability by direction, discovery observations, qualifying counts, promotions and timing demotions. Exclude raw device IDs, trip identifiers and coordinates from this report. Verify promotion and demotion on a real trip before relying on them.

- Starting tracking does not show a "During your trip" explanation or require acknowledgment. Tracking behavior and required permission prompts remain unchanged.
- Returning to active trip details does not show a "Tracking resumed" message.

## Non-Goals

- Do not claim real-time train location.
- Do not scrape X/Twitter directly from the app without an approved API/backend.
- Do not show alerts box when empty.
- Do not show route/location controls expanded by default.
- Do not make widgets scrollable; iOS widgets do not support this for the intended layout.
