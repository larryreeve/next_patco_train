import SwiftUI

struct HomeDeparturesSection: View {
    @Bindable var model: HomeScreenModel
    var isOffline = false
    @State private var warningCheckedDate: Date?

    private func departuresHeader(at now: Date) -> HomeDeparturesHeader {
        HomeDeparturesHeader(
            stationName: model.route.selectedStation(model.route.originId)?.name.replacingOccurrences(of: " and ", with: " & "),
            isExampleRoute: model.savedRouteStore.needsRouteSelection,
            futureScheduleDateLabel: model.schedule.isViewingToday ? nil : model.schedule.selectedScheduleDateHeaderText,
            currentReachabilityMode: model.reachability.currentReachabilityMode(at: now),
            reachabilityGuidance: model.reachability.reachabilityGuidance(at: now),
            allowsTravelGuidance: model.schedule.isViewingToday && !isOffline,
            isUsingTemporaryStationRoute: model.route.isUsingTemporaryStationRoute,
            isAtDepartureStation: model.reachability.isAtDepartureStation(at: now),
            locationTimestamp: model.reachabilityLocation?.timestamp,
            locationFreshness: model.reachabilityLocation.map { model.locationFreshnessText(for: $0.timestamp) },
            isRefreshInProgress: model.isRefreshInProgress,
            canOpenDirections: model.route.selectedStation(model.route.originId) != nil,
            isManualMode: model.route.originId.map { SharedReachabilityModeStore.isManual(originId: $0) } ?? false,
            openDirections: {
                if let origin = model.route.selectedStation(model.route.originId) {
                    model.openDirections(to: origin, mode: model.reachability.currentReachabilityMode ?? .walking)
                }
            },
            refresh: { Task { await model.refreshAll(forceSpecialScheduleRefresh: true, forceLocationRefresh: true) } },
            selectMode: model.setReachabilityMode)
    }

    var body: some View {
        let now = Date()
        let departures = model.reachability.visibleDepartures(at: now)
        let reachabilityGuidance = model.reachability.reachabilityGuidance(at: now)
        let currentReachabilityMode = model.reachability.currentReachabilityMode(at: now)
        let specialScheduleSnapshot = SharedSpecialScheduleCache.snapshot()
        let scheduleStatus = specialScheduleSnapshot.widgetStatus(for: model.schedule.selectedScheduleDate, at: now)
        let selectedDay = model.schedule.patcoCalendar.startOfDay(for: model.schedule.selectedScheduleDate)
        let canShowScheduleWarning = specialScheduleSnapshot.unappliedPDFURL(for: selectedDay) == nil
            && model.schedule.store.loadError == nil
            && model.schedule.store.feed?.isExpired() == false
        let warningCheckDate = model.scenePhase == .active && !isOffline
            && canShowScheduleWarning && scheduleStatus != nil ? selectedDay : nil
        let decision = isOffline || !model.schedule.isViewingToday ? nil : model.reachability.decision(at: now, schedule: specialScheduleSnapshot)
        let statuses = departures.map { decision?.listCatchStatus(for: $0, at: now) }
        let upcoming = departures.indices.filter {
            departures[$0].departureDate >= now && !departures[$0].isRemovedBySpecialSchedule
        }
        let recommended = SharedTripState.firstRecommended(in: upcoming, at: now,
            expiry: decision?.guidance?.recommendationExpiry) { statuses[$0]?.isLikelyToCatch == true }
        return VStack(alignment: .leading, spacing: 4) {
            departuresHeader(at: now)

            if isOffline {
                let hasSchedule = model.schedule.store.loadError == nil
                    && model.schedule.store.feed?.isExpired() == false
                Label(hasSchedule ? "Offline · Showing saved schedule" : "Offline · Schedule updates unavailable",
                      systemImage: "wifi.slash")
                    .patcoMenuDescription()
                    .foregroundStyle(Color.patcoSurfaceText)
                    .accessibilityIdentifier("departures.offline")
            }

            if let scheduleStatus, canShowScheduleWarning,
               isOffline || warningCheckedDate == selectedDay {
                Label(scheduleStatus, systemImage: "exclamationmark.triangle")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.patcoSurfaceText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.patcoGold.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("schedule.unverified")
            }

            if !model.schedule.isViewingToday,
               model.schedule.isCheckingFutureSpecialSchedule || scheduleStatus == nil {
                Text(model.schedule.isCheckingFutureSpecialSchedule
                     ? "Checking for a special schedule..."
                     : "Future times may change. Check PATCO before traveling.")
                    .patcoMenuDescription()
                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.74))
            }

            if model.schedule.isViewingToday && !isOffline {
                VStack(alignment: .leading, spacing: 0) {
                    departuresHeader(at: now).travelGuidance
                    if let reachabilityGuidance {
                        if model.route.isUsingTemporaryStationRoute {
                            Label(reachabilityGuidance.title, systemImage: reachabilityGuidance.systemImage)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(Color(red: 0.05, green: 0.38, blue: 0.20))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(red: 0.72, green: 0.92, blue: 0.78).opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
                        } else if currentReachabilityMode == nil {
                            VStack(alignment: .leading, spacing: 3) {
                                Label(reachabilityGuidance.title, systemImage: reachabilityGuidance.systemImage)
                                    .patcoMenuDescription()
                                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.74))

                                if let detail = reachabilityGuidance.detail {
                                    Text(detail)
                                        .patcoMenuDescription()
                                        .foregroundStyle(Color.patcoSurfaceText.opacity(0.74))
                                }

                                if let reachabilityLocation = model.reachabilityLocation,
                                   Date().timeIntervalSince(reachabilityLocation.timestamp) > 2 * 60 {
                                    Text(model.locationFreshnessText(for: reachabilityLocation.timestamp))
                                        .patcoMenuDescription()
                                        .foregroundStyle(Color.patcoSurfaceText.opacity(0.58))
                                }
                            }
                        }
                    } else if let reachabilityUnavailableMessage = model.reachability.locationNotice(at: now) {
                        VStack(alignment: .leading, spacing: 7) {
                            Label(reachabilityUnavailableMessage, systemImage: "location.slash")
                                .patcoMenuDescription()
                                .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                                .fixedSize(horizontal: false, vertical: true)

                            Button(model.reachability.reachabilityLocationActionTitle) {
                                model.performReachabilityLocationAction()
                            }
                            .patcoMenuTitle()
                            .buttonStyle(PATCOSecondaryButtonStyle())
                            .tint(Color.patcoAccent)
                            .disabled(model.isRefreshInProgress)
                            .opacity(model.isRefreshInProgress ? 0 : 1)
                            .accessibilityHidden(model.isRefreshInProgress)
                        }
                    }
                }
            }

            if let error = model.schedule.store.loadError {
                ContentUnavailableView {
                    Label("Schedule unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.localizedDescription)
                } actions: {
                    scheduleRefreshButton
                }
            } else if model.schedule.store.feed?.isExpired() == true {
                ContentUnavailableView {
                    Label("Schedule update needed", systemImage: "calendar.badge.exclamationmark")
                } description: {
                    Text("The current PATCO schedule has expired and an updated schedule could not be downloaded.")
                } actions: {
                    scheduleRefreshButton
                }
            } else if departures.isEmpty {
                ContentUnavailableView {
                    Label("No departures found", systemImage: "tram")
                } description: {
                    Text(model.schedule.isViewingToday
                         ? "Try the opposite direction or choose a different station pair."
                         : "No scheduled service for this date and route. Try another date or reverse the route.")
                } actions: {
                    if let nextDate = PATCOClock.nextScheduleDay(after: model.schedule.selectedScheduleDate,
                        lastAvailableDate: model.schedule.lastSelectableScheduleDate) {
                        Button(model.schedule.isViewingToday ? "Tomorrow's departures" : "Next day's departures") {
                            model.schedule.selectedScheduleDate = nextDate
                        }
                        .buttonStyle(PATCOPrimaryButtonStyle())
                        .accessibilityIdentifier("departures.nextDay")
                    }
                    Button("Choose date") {
                        model.schedule.draftScheduleDate = model.schedule.selectedScheduleDate
                        model.isShowingScheduleDatePicker = true
                    }
                    .buttonStyle(PATCOSecondaryButtonStyle())
                    Button("Reverse Route") {
                        model.route.swapStations(saveRoute: true)
                    }
                    .buttonStyle(PATCOSecondaryButtonStyle())
                    .tint(Color.patcoAccent)
                }
            } else {
                if let mode = currentReachabilityMode, canShowScheduleWarning,
                   let first = upcoming.first,
                   model.schedule.patcoCalendar.isDate(departures[first].departureDate, inSameDayAs: now),
                   upcoming.prefix(while: {
                       model.schedule.patcoCalendar.isDate(departures[$0].departureDate, inSameDayAs: now)
                   }).allSatisfy({ statuses[$0]?.isReachableForDisplay == false }) {
                    Text(mode == .walking
                         ? "You’re unlikely to catch any remaining trains today by walking."
                         : "You’re unlikely to catch any remaining trains today by driving.")
                        .patcoMenuDescription()
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                        .accessibilityIdentifier("departures.allUnlikely")
                }
                departureRows(at: now, departures: departures, statuses: statuses, upcoming: upcoming, firstLikelyIndex: recommended,
                              approximate: decision?.guidance?.hasFreshMapsEstimate(at: now) == false)
            }
        }
        .patcoSchedulePanel()
        .task(id: warningCheckDate) {
            guard !Task.isCancelled else { return }
            warningCheckedDate = nil
            guard let warningCheckDate else { return }
            await verifyScheduleBeforeWarning(for: warningCheckDate)
        }
    }

    @MainActor
    private func verifyScheduleBeforeWarning(for date: Date) async {
        let calendar = model.schedule.patcoCalendar
        let interval = SpecialScheduleRefreshPolicy.appInterval(for: date, calendar: calendar)
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                _ = await SharedSpecialScheduleCache.refreshIfNeeded(
                    from: date, calendar: calendar, refreshInterval: interval)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(SpecialScheduleSnapshot.checkWarningDelay))
            }
            await group.next()
            group.cancelAll()
            guard !Task.isCancelled else { return }
            model.applyCachedSpecialSchedules()
            warningCheckedDate = date
        }
        guard !Task.isCancelled else { return }
        model.applyCachedSpecialSchedules()
    }

    private func departureRows(at now: Date, departures: [Departure], statuses: [TrainCatchStatus?],
                               upcoming: [Int], firstLikelyIndex: Int?, approximate: Bool) -> some View {
        let nextTrains = upcoming.prefix(3)
        let followsUnlikely = firstLikelyIndex.flatMap { first in
            upcoming.last { $0 < first }
        }.map { statuses[$0]?.isReachableForDisplay == false } ?? false
        let lastUnlikely = upcoming.last { statuses[$0]?.isReachableForDisplay == false }
        let lastFeaturedIndex = max(nextTrains.last ?? -1, firstLikelyIndex ?? -1, lastUnlikely ?? -1)
        let laterStartIndex = model.schedule.isViewingToday
            ? upcoming.first { $0 > lastFeaturedIndex } : nil

        return LazyVStack(spacing: 8) {
            ForEach(Array(departures.enumerated()), id: \.element.id) { index, departure in
                if index == laterStartIndex, index > 0 {
                    laterDeparturesDivider
                }
                let showsTimingGuidance = index <= lastFeaturedIndex
                    && departure.departureDate >= now && !departure.isRemovedBySpecialSchedule
                DepartureRow(
                    approximate: approximate,
                    departure: departure,
                    lineStations: model.schedule.store.stations,
                    catchStatus: showsTimingGuidance ? statuses[index] : nil,
                    hidesDayLabel: !model.schedule.isViewingToday,
                    showsCountdown: model.schedule.isViewingToday
                        && (showsTimingGuidance || departure.departureDate < now),
                    isPrimaryLikelyDeparture: index == firstLikelyIndex,
                    followsUnlikelyDeparture: index == firstLikelyIndex && followsUnlikely,
                    now: now,
                    onSelect: {
                        model.selectedDeparture = departure
                    }
                )
            }
        }
        .padding(.vertical, 2)
    }

    private var laterDeparturesDivider: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(Color.patcoSurfaceText.opacity(0.14))
                .frame(height: 1)
            Text("Later departures")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.patcoSurfaceText.opacity(0.76))
                .layoutPriority(1)
            Rectangle()
                .fill(Color.patcoSurfaceText.opacity(0.14))
                .frame(height: 1)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Later departures")
    }

    private var scheduleRefreshButton: some View {
        VStack(spacing: 8) {
            Button {
                Task {
                    model.schedule.isScheduleRecoveryRefreshing = true
                    model.schedule.scheduleRecoveryMessage = await model.forceGTFSUpdate { _ in }
                    model.schedule.isScheduleRecoveryRefreshing = false
                }
            } label: {
                HStack(spacing: 8) {
                    PATCORefreshIcon(busy: model.schedule.isScheduleRecoveryRefreshing)
                        .tint(.white)
                    Text("Refresh schedule")
                }
            }
            .buttonStyle(PATCOPrimaryButtonStyle())
            .disabled(model.schedule.isScheduleRecoveryRefreshing)

            if let scheduleRecoveryMessage = model.schedule.scheduleRecoveryMessage {
                Text(scheduleRecoveryMessage)
                    .patcoMenuDescription()
                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.66))
                    .multilineTextAlignment(.center)
            }
        }
    }

}
