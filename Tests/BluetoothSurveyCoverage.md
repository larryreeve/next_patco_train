# Bluetooth Survey Coverage

Analyzed 13 JSONL survey files (120,375 entries) from November 30 and December 1,
2, and 7 in the user's local Documents/agents directory. Raw surveys remain
local and are not checked into the repository. December 1's second Camden stop
is City Hall, as previously confirmed by the user, despite its Broadway marker.

| Station | Registered signature | Evidence / limitation |
| --- | --- | --- |
| Broadway | 1498591B-1A10-08A1-2288-F6F6F726E399 | Registered after the December 8 Camden survey. Shared or traveling devices remain excluded. Locked-phone confirmation is pending. |
| City Hall | 526CF4F9-2692-EA94-7EAD-0C0CC140CC9A | Present on earlier dates; sustained evidence on both December 7 trips. |
| Franklin Square | B483FC1D-1D5D-8B1C-099C-DF02333EE3D6 | Sustained on multiple morning trips; absent December 7 evening. |
| 8th and Market | 72627BC4-AB81-5C7C-298A-FBE1569EE9B0 | Sustained on multiple mornings; only one reading December 7 evening. |
| 9/10th and Locust | 02A5FB64-3327-2CCB-5108-61A152AD2C1F | Sustained December 1, 2, and both December 7 trips. |
| 12/13th and Locust | 12DB7BB0-2F72-DB1A-7C89-2973A5F20AE9; AA049138-A5FC-6531-E4D5-97199F225F76 | Sparse but repeatable proximity evidence; now eligible under the user's single-reading rule. |
| 15/16th and Locust | 19D89091-48D2-ACC0-5B9B-B663F94817A5 | Repeated across morning surveys; December 7 evening began immediately before departure. |

Shared advertised names and service UUIDs are not station identities. Recurring
devices such as 4A9F0F62, 7D4606B5, D91C3933, and DA948448 occurred at multiple
stations and are excluded. No audio/input accessory is added as a candidate.

## Advertisement Evidence

The audit includes all 119,513 advertisement events: peripheral IDs, advertised
names, service UUIDs, manufacturer payloads, service-data payloads, RSSI, and
timestamps around manual arrival/departure markers. Missing departure markers
use at most a 20-second post-arrival comparison window, not the rest of a log.
Repeated full payloads provide additional identity evidence for the five existing
candidates. Rechecking sparse sightings under the single-reading rule also
established experimental 12/13th signatures, described below. Broadway's later
registration uses an exact fingerprint, not a shared name or service UUID.

| Station | Exact manufacturer payload (Base64) | Surveys carrying payload |
| --- | --- | --- |
| Broadway | `LgEVSdO2ALYqRkwwTjdKMExIUw==` | Registered after the December 8 Camden survey; see verification below. |
| City Hall | `LgEVSc62ALYqRkwwUTJDMDA2NQ==` | 3 |
| Franklin Square | `LgEVSdO2ALYqRkwwTjdPMDNMWg==` | 3 |
| 8th and Market | `LgEVSc62ALYqRkwwUTJDMDExUQ==` | 5 |
| 9/10th and Locust | `LgEVSc62ALYqRkwwUTJDMDJKOA==` | 5 |
| 15/16th and Locust | `LgEVSc62ALYqRkwwUTJDMDFDRQ==` | 4 |
| 12/13th and Locust (12DB7BB0) | `LgEVSc62ALYqRkwwUTJDMDNGQg==` | 1 |
| 12/13th and Locust (AA049138) | `LgEVSc62ALYqRkwwUTJCMEg5WQ==` | 2 |

12DB7BB0 appears 12-14 seconds before the December 1/2 arrival markers, once
just after December 7 morning arrival, and repeatedly during the evening stop.
AA049138 appears around westbound departure on November 30, December 1/2/7,
and around eastbound arrival on December 7. Neither occurs in another station's
marked dwell window. These are station-proximity signatures, not direction-
independent departure signals. The 12DB7BB0 full payload was captured only on
December 7 evening, so fingerprint portability remains an experimental mapping.

These complete payloads match only their respective surveyed device in this
corpus. Shared prefixes are not sufficient. Payloads sometimes appear late or
are omitted; matching them cannot guarantee reception on another phone.

Departure evidence is insufficient. Relative to manual departure markers,
Franklin Square's November 30 signal stopped 41.5 seconds early; 9/10th's
December 7 signals stopped 26.8 seconds early in the morning and 27.5 seconds
early in the evening. The evening Franklin Square dwell had no registered signal,
and 8th and Market had only one brief reading before its arrival marker.
Thus a silence timeout would create false departures. The logs do not contain a
validated station-specific departure advertisement or consistent exit pattern.

## Runtime Interpretation

- Scan during an active trip with unavailable/stale/inaccurate location or when
  a usable GPS fix is within 300 meters of an underground stop on the active
  route, in the foreground or background. The app declares `bluetooth-central` and scans for
  the registered service UUID, so a Live Activity is not required. iOS may delay
  discoveries; physical locked-screen testing remains required.
- One registered peripheral ID or exact manufacturer match establishes nearby-
  station evidence immediately. No three-reading or four-second requirement
  remains. Valid weak RSSI readings are accepted; invalid RSSI (including 127)
  is rejected. Counts and spacing are diagnostics only.
- Different registered stations can each be marked from one reading; a recent
  adjacent-station signal does not impose a repeat-reading requirement.
- Enforce journey order in either direction; reject backward observations.
- Display direct Bluetooth evidence as a teal station mark and "Near station at
  [time]". It can advance the next-stop display, but it does not supply a
  departure time or fabricate Bluetooth detections at intervening stops.
  Recorded GPS progress can mark earlier stops as passed without implying direct
  station detection.
- Exact manufacturer matches can identify a station under another peripheral ID.
  Later payload-less packets from that same radio may continue the sighting only
  within the same scan session. Different radios never combine sighting counts.
- Radio silence, app backgrounding, permission loss, and elapsed scheduled time
  do not create Bluetooth departure events. The logs contain signal gaps during
  station dwell, so a silence timeout would report false departures.
- Bluetooth proximity is never counted as a departure. GPS-observed departure
  times can still be shown; there is no Bluetooth-only departure confirmation.
- The app may complete the trip and reverse the route from a Bluetooth match at
  the selected destination. The mark must be for the active journey, be at or
  after its scheduled departure, and be no more than 30 seconds old. The
  selected train must still resolve and must not be removed by a special schedule.
  The observer itself only records evidence; the app handles completion.
- Full manufacturer matching removes dependence on the surveyed phone's ID when
  that payload is received, but general cross-device reliability is unverified.

## Verification

December 11, 2026: 29 focused tests passed, including diagnostics, trip detail
presentation, and replay of all 13 original surveys. Broadway matched by known
peripheral ID on November 30 and December 1 and 7, but not by fingerprint alone
in those older surveys. The December 8 Camden survey contains two instances
of the registered Broadway payload; the targeted fingerprint test passed.
Franklin Square matched in the aggregate on November 30 and December 1 and 7,
but not December 2. A day-level replay match is not a pass on every ride.

Run `PATCO_BLUETOOTH_SURVEY_DIR=/path/to/surveys swift test --filter BluetoothStationEvidenceTests`.
The optional replay covers all four dates using both original IDs and simulated
different-phone IDs. Single-packet matching includes sparse sightings previously
blocked by the repeat-reading requirement. Unit tests cover no backfill in both
directions, exact versus partial or conflicting fingerprints, separate radios,
single/weak signals, unavailable location in background, expired/completed trips,
background capability, and discarding legacy inferred departures.

Location updates and failures feed the observer through direct callbacks, not
only SwiftUI redraws. Freshness is rechecked when the app receives execution time.
If iOS suspends execution while GPS was still fresh, switching to Bluetooth may
wait for a location/error callback or another wakeup. This is background support,
not guaranteed continuous execution or support for user force-quitting. Raw
diagnostic surveying retains its separate controls and does not start itself.

All seven underground stations now have registered candidates. Replay verifies
matching of recorded advertisements; it does not verify detection during a
specific dwell or delivery while iOS has suspended the app.

### Locked-phone release checks (pending)

December 10 westbound Franklin Square survey (build 135, foreground): the
registered peripheral appeared 2.3 seconds after the manual arrival marker
(8:49:42 AM ET). The log contains 18 readings from that peripheral, including
five exact manufacturer payloads; the first exact payload appeared 15.3 seconds
after the arrival marker. The last match was 3.6 seconds after the manual
departure marker. This corroborates the existing signature, not locked-phone
tracking or Bluetooth departure detection.

- Broadway: verify it marks Broadway, not adjacent City Hall, while locked.
- Franklin Square: verify it advances the next-stop display when detected;
  check eastbound and westbound when possible.
- Trip completion: choose an underground destination, lock the phone before
  arrival, and verify tracking ends and the route reverses once, only at the
  selected destination. Note the build, direction, and observed result.
