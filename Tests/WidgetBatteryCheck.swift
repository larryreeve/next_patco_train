#if SWIFT_PACKAGE
@testable import PATCOLogic
#endif
import XCTest
import Foundation

struct WidgetBatteryCheck {
    static func run() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for localeID in ["en_US", "en_GB", "fr_FR"] {
            for zoneID in ["America/New_York", "Europe/London"] {
                for format in ["h:mm a", "EEE h:mm a", "HH:mm", "h:mm"] {
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: localeID)
                    formatter.timeZone = TimeZone(identifier: zoneID)!
                    formatter.dateFormat = format
                    for date in [now, now.addingTimeInterval(86400)] {
                        XCTAssertEqual(PATCOClock.formattedTime(date, format: format,
                            timeZone: formatter.timeZone, locale: formatter.locale), formatter.string(from: date))
                    }
                }
            }
        }
        XCTAssertTrue(WidgetTimelinePolicy.shouldAttemptLocation(lastAttempt: nil, now: now, manual: false))
        for elapsed in [0.0, 1, 30, 179, 299] {
            XCTAssertTrue(!WidgetTimelinePolicy.shouldAttemptLocation(lastAttempt: now, now: now.addingTimeInterval(elapsed), manual: false))
            XCTAssertTrue(WidgetTimelinePolicy.shouldAttemptLocation(lastAttempt: now, now: now.addingTimeInterval(elapsed), manual: true))
        }
        XCTAssertTrue(WidgetTimelinePolicy.shouldAttemptLocation(lastAttempt: now, now: now.addingTimeInterval(300), manual: false))
        XCTAssertTrue(WidgetTimelinePolicy.shouldAttemptLocation(lastAttempt: now, now: now.addingTimeInterval(-1), manual: false))
        XCTAssertTrue(!WidgetTimelinePolicy.shouldAttemptLocation(lastAttempt: now,
            now: now.addingTimeInterval(179), manual: false, lastSuccessfulLocation: now))
        XCTAssertTrue(WidgetTimelinePolicy.shouldAttemptLocation(lastAttempt: now,
            now: now.addingTimeInterval(181), manual: false, lastSuccessfulLocation: now))
        XCTAssertTrue(!WidgetTimelinePolicy.shouldAttemptLocation(lastAttempt: now,
            now: now.addingTimeInterval(181), manual: false, lastSuccessfulLocation: now.addingTimeInterval(-1)),
            "An older cached fix must not shorten failed-attempt backoff")
        let refresh = WidgetTimelinePolicy.nextRefresh(now: now, hasService: true, hasGuidance: true, locationTimestamp: now)
        XCTAssertEqual(refresh.date, now.addingTimeInterval(900))
        for enabled in [false, true] {
            for service in [false, true] {
                for guidance in [false, true] {
                    for timestamp in [nil, now, now.addingTimeInterval(-3600)] as [Date?] {
                        let result = WidgetTimelinePolicy.nextRefresh(now: now, hasService: service,
                            hasGuidance: guidance, locationTimestamp: timestamp, reachabilityEnabled: enabled)
                        XCTAssertEqual(result.date.timeIntervalSince(now), enabled && service ? (guidance ? 900 : 300) : 1800)
                    }
                }
            }
        }
        XCTAssertEqual(SpecialScheduleRefreshPolicy.widgetInterval, 3600,
                       "More location opportunities must not increase scheduled network checks")
        let expiry = now.addingTimeInterval(181)
        let departure = now.addingTimeInterval(600)
        let timeline = WidgetTimelinePolicy.entryDates(now: now, departures: [departure], guidanceExpiration: expiry)
        XCTAssertTrue(timeline.contains(expiry), "Stale guidance must disappear before the next provider reload")
        XCTAssertTrue(timeline.contains(departure.addingTimeInterval(1)), "Departures must advance without a network refresh")
        XCTAssertTrue(WidgetTimelinePolicy.shouldAttemptLocation(lastAttempt: now, now: refresh.date,
            manual: false, lastSuccessfulLocation: now), "The next freshness refresh must not be blocked by GPS cooldown")
        let source = try SourceInspection.widget()
        let snapshot = source.components(separatedBy: "func snapshot(for configuration:")[1].components(separatedBy: "func timeline(for")[0]
        XCTAssertTrue(snapshot.contains("WidgetRefreshState.cachedLocation(allowed: settings.guidanceAllowed)"))
        XCTAssertFalse(snapshot.contains("WidgetLocationProvider.currentLocation"))
        XCTAssertTrue(snapshot.contains("loadedStore: store") && snapshot.contains("resolvedRoute:"),
                     "Home previews must bypass route resolution and shared-state publication")
        let lockSnapshot = source.components(separatedBy: "func getSnapshot(in context:")[1].components(separatedBy: "func getTimeline(in context:")[0]
        for forbidden in ["makeCurrentTimeline(", "selectedRoute(", "updateSharedTrip(", "reloadAllTimelines(", "WidgetLocationProvider.currentLocation"] {
            XCTAssertTrue(!lockSnapshot.contains(forbidden), "Lock Screen preview must be read-only: \(forbidden)")
        }
        XCTAssertTrue(lockSnapshot.contains("dates: [now]") && lockSnapshot.contains("completion(PATCOLockScreenEntry("))
        let interactive = source.components(separatedBy: "private enum WidgetInteractiveRefresh {")[1].components(separatedBy: "struct RefreshPATCOWidgetIntent:")[0]
        XCTAssertFalse(interactive.contains("InstalledWidgets.reload"))
        XCTAssertTrue(interactive.contains("SharedSpecialScheduleCache.schedules("))
        XCTAssertFalse(interactive.contains("specialSchedulesForDepartureWindow("),
                      "Interactive actions must not wait on optional PDF downloads")
        let refreshAction = source.components(separatedBy: "struct RefreshPATCOWidgetIntent:")[1]
            .components(separatedBy: "struct RefreshPATCOLockScreenWidgetIntent:")[0]
        let check = try XCTUnwrap(refreshAction.range(of: "WidgetRefreshState.queueScheduleCheck"))
        let location = try XCTUnwrap(refreshAction.range(of: "if WidgetRefreshState.guidanceAllowed"))
        XCTAssertLessThan(location.lowerBound, check.lowerBound)
        XCTAssertFalse(refreshAction.contains("guard WidgetReachabilitySettings.isEnabled"))
        XCTAssertFalse(refreshAction.contains("SpecialScheduleRefreshDeadline.wait"))
        XCTAssertTrue(refreshAction.contains("await WidgetScheduleTransfers.shared.submit(manual: progress.id)"))
        let manual = try XCTUnwrap(source.range(of: "return await requestSharedLocation(allowsCachedFallback: false, manual: true"))
        let automatic = try XCTUnwrap(source.range(of: "if let pending = pendingLocations[allowsFallback]"))
        XCTAssertLessThan(manual.lowerBound, automatic.lowerBound)
        XCTAssertTrue(interactive.contains("Widget refresh guidance prepared"))
        XCTAssertTrue(interactive.contains("canContinue(reserving: 8)"))
        XCTAssertEqual(interactive.components(separatedBy: "refreshTravelTimeEstimate(").count, 2,
                       "Make only one bounded travel pass in the action")
        let travel = try XCTUnwrap(interactive.range(of: "await provider.refreshTravelTimeEstimate("))
        let publish = try XCTUnwrap(interactive.range(of: "updateSharedTrip(store: store, location: location"))
        XCTAssertLessThan(travel.lowerBound, publish.lowerBound)
        XCTAssertTrue(interactive.contains("deadline: progress.startedAt.addingTimeInterval(20), ticket: progress"))
        XCTAssertTrue(source.contains("if let ticket, WidgetActionProgress.current()?.id != ticket.id { return false }"))
        for (start, end) in [("private static func performRefresh(", "let requestStartedAt = Date()"),
                             ("if case .failure(let failure) = result, failure.transient", "result = await BoundedWidgetDirections.calculate"),
                             ("let saved = await SharedStorageExecutor.run", "return SharedTravelTimeEstimateCache.save(")] {
            let block = try XCTUnwrap(source.components(separatedBy: start).dropFirst().first)
            let boundary = try XCTUnwrap(block.range(of: end))
            XCTAssertTrue(block[..<boundary.lowerBound].contains("WidgetActionProgress.current()?.id == ticket?.id"),
                          "Validate action before \(end)")
        }
        XCTAssertTrue(source.contains("timeline.lastCompletion != WidgetRefreshState.actionCompletedAt"))
        XCTAssertTrue(source.contains("WidgetPreparationPolicy.work("))
        let repair = try XCTUnwrap(source.components(separatedBy: "if !scheduleOnly, renew || work != .local, lastCompletion == WidgetRefreshState.actionCompletedAt,").dropFirst().first)
        XCTAssertTrue(repair.contains("force: renew || pendingRefresh != nil || travelRequest != nil, reloadWidgets: work == .regular"))
        for (start, end) in [("struct RefreshPATCOWidgetIntent:", "struct RefreshPATCOLockScreenWidgetIntent:"),
                             ("struct ReversePATCOWidgetRouteIntent:", "struct TogglePATCOReachabilityModeIntent:"),
                             ("struct TogglePATCOReachabilityModeIntent:", "struct NextPATCOTrainWidgetEntryView:")] {
            let action = source.components(separatedBy: start)[1].components(separatedBy: end)[0]
            let isRefresh = start == "struct RefreshPATCOWidgetIntent:"
            if isRefresh {
                XCTAssertTrue(action.contains("""
                        if originalRevision != SharedRouteCoordinator.current()?.revision {
                            InstalledWidgets.reload()
                        } else {
                            InstalledWidgets.reload(.home)
                        }
                """), "A normal refresh must not start the Lock Screen provider")
            }
            XCTAssertEqual(action.components(separatedBy: "InstalledWidgets.reload").count - 1, isRefresh ? 2 : 1,
                           "Exactly one reload per execution path: \(start)")
            let finish = try XCTUnwrap(action.range(of: "WidgetActionProgress.finish(progress)"))
            let expected = "InstalledWidgets.reload()"
            let finalReload = try XCTUnwrap(action.range(of: expected))
            XCTAssertLessThan(finish.lowerBound, finalReload.lowerBound)
        }
        let homeTimeline = source.components(separatedBy: "private func makeHomeTimeline(")[1].components(separatedBy: "func refreshTravelTimeEstimate(")[0]
        XCTAssertTrue(!homeTimeline.contains("recordHomeWidgetRoute("))
        XCTAssertTrue(homeTimeline.contains("reloadKind: \"NextPATCOLockScreenWidget\""))
        print("Widget battery checks passed: cache-only previews, bounded automatic GPS retries, manual bypass and clock rollback")
    }
}
