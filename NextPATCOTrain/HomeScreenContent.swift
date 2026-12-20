import ActivityKit
import CoreImage
import CoreLocation
import Network
import PDFKit
import SwiftUI
struct HomeScreenContent: View {
    private enum HomeTab { case departures, planning, information, safety }

    @Bindable var model: HomeScreenModel
    @State private var tab: HomeTab = ProcessInfo.processInfo.arguments.contains("-showInformation") ? .information : .departures
    @State private var showsLastTrain = false
    @State private var showsRoundTrip = false
    @State private var departureListID = UUID()
    @State private var schedulePickerMode: HomeScheduleDatePicker.Mode = .departureDate
    @State private var bufferRoute: SavedRoute?
    @State private var plannedDeparture: Departure?
    @State private var isOffline = false

    var body: some View {
        TabView(selection: $tab) {
            departures
                .modifier(PATCOTabBarAppearance())
                .tabItem { Label("Departures", systemImage: "tram.fill") }
                .tag(HomeTab.departures)
            tripPlanning
                .modifier(PATCOTabBarAppearance())
                .tabItem { Label("Trip Planning", systemImage: "calendar.badge.clock") }
                .tag(HomeTab.planning)
            information
                .modifier(PATCOTabBarAppearance())
                .tabItem { Label("Information", systemImage: "info.circle") }
                .tag(HomeTab.information)
            PATCOSafetyView(model: model, isOffline: isOffline)
                .modifier(PATCOTabBarAppearance())
                .tabItem { Label("Safety", systemImage: "exclamationmark.shield") }
                .tag(HomeTab.safety)
        }
        .tint(Color.patcoWine)
        .task { await monitorNetworkPath() }
        .onChange(of: tab, initial: true) { _, selection in
            let provider = model.locationProvider
            let wasIdle = provider.idleBrowsing
            provider.isBrowsing = selection == .information || selection == .planning
            if wasIdle && !provider.isBrowsing && model.scenePhase == .active,
               LocationInteractionPolicy.isAuthorized(provider.authorizationStatus) {
                provider.requestLocation(force: false)
            }
        }
        .onChange(of: model.widgetOpenCount) { _, count in
            if count > 0 {
                tab = .departures
                model.isShowingScheduleDatePicker = false
                showsRoundTrip = false
                showsLastTrain = false
                plannedDeparture = nil
            }
        }
        .onChange(of: model.selectedDeparture?.id) { _, departureID in
            if departureID != nil { tab = .departures }
        }
        .sheet(item: $model.selectedDeparture) { departure in
            departureDetails(departure, selection: $model.selectedDeparture)
        }
        .sheet(isPresented: $model.isShowingScheduleDatePicker) {
            scheduleDatePickerSheet
                .sheet(item: $plannedDeparture) { departure in
                    departureDetails(departure, selection: $plannedDeparture, fromPlanner: true)
                }
        }
        .sheet(isPresented: $showsLastTrain, onDismiss: {
            model.schedule.lateNightPreview = nil
            model.applyCachedSpecialSchedules()
            model.refreshDepartures()
        }) {
            LastTrainHomeView(schedule: model.schedule, originID: model.route.originId,
                              destinationID: model.route.destinationId, openDeparture: openPlannedDeparture)
                .sheet(item: $plannedDeparture) { departure in
                    departureDetails(departure, selection: $plannedDeparture, fromPlanner: true)
                }
        }
        .sheet(isPresented: $showsRoundTrip, onDismiss: { model.applyCachedSpecialSchedules(); model.refreshDepartures() }) {
            RoundTripPlannerView(schedule: model.schedule, originID: model.route.originId,
                                 destinationID: model.route.destinationId, openDeparture: openPlannedDeparture)
                .sheet(item: $plannedDeparture) { departure in
                    departureDetails(departure, selection: $plannedDeparture, fromPlanner: true)
                }
        }
        .sheet(item: $model.inAppBrowserURL) { browserURL in
            SafariView(url: browserURL.url)
                .ignoresSafeArea()
                .interactiveDismissDisabled()
                .presentationDragIndicator(.hidden)
        }
    }

    private func departureDetails(_ departure: Departure, selection: Binding<Departure?>,
                                  fromPlanner: Bool = false) -> some View {
        let nextDeparture = model.schedule.store.departures(from: departure.origin, to: departure.destination,
            after: departure.departureDate.addingTimeInterval(1), limit: nil)
            .first { !$0.isRemovedBySpecialSchedule && $0.departureDate > departure.departureDate }

        func catchStatus(_ train: Departure, at date: Date) -> TrainCatchStatus? {
            guard !isOffline, !train.isRemovedBySpecialSchedule else { return nil }
            if fromPlanner {
                guard model.schedule.patcoCalendar.isDate(train.departureDate, inSameDayAs: date) else { return nil }
                return model.reachability.reachabilityStatus(for: train, enforceOneHourLimit: false, at: date)
            }
            return model.reachability.catchStatus(for: train, at: date)
        }

        return TripDetailView(departure: departure, stops: model.tripStops(for: departure),
            lineStations: model.schedule.store.stations,
            locationProvider: model.locationProvider, tripProgress: model.tripProgress,
            nextDeparture: nextDeparture, nextCatchStatusAt: { date in
                nextDeparture.flatMap { catchStatus($0, at: date) }
            }, onNextArrived: {
                if let nextDeparture { await model.route.confirmTripArrival(nextDeparture) }
            },
            hasRoutedEstimate: { now in
                guard departure.origin.id == model.route.originId else { return false }
                return model.reachability.decision(at: now, schedule: SharedSpecialScheduleCache.snapshot())?
                    .guidance?.hasFreshMapsEstimate(at: now) == true
            },
            onEditBuffer: {
                bufferRoute = model.savedRouteStore.savedRoute(originId: departure.origin.id, destinationId: departure.destination.id)
                    ?? SavedRoute(id: UUID(), name: "", originId: departure.origin.id, destinationId: departure.destination.id)
            },
            onRetryTravel: {
                if LocationInteractionPolicy.isAuthorized(model.locationProvider.authorizationStatus) {
                    Task { await model.refreshAll(forceLocationRefresh: true) }
                } else {
                    model.performReachabilityLocationAction()
                }
            },
            catchStatusAt: { catchStatus(departure, at: $0) },
            onArrived: { await model.route.confirmTripArrival(departure) },
            completionButtonTitle: fromPlanner ? "Back to planning" : "Return to departures",
            onReturnToDepartures: {
                selection.wrappedValue = nil
                model.isShowingScheduleDatePicker = false
                showsLastTrain = false
                showsRoundTrip = false
                model.schedule.selectedScheduleDate = Date()
                departureListID = UUID()
                tab = .departures
            },
            onClose: { selection.wrappedValue = nil })
            .sheet(item: $bufferRoute, onDismiss: { model.refreshDepartures() }) { route in
                SavedRouteEditor(route: route, store: model.savedRouteStore, stations: model.schedule.store.stations)
            }
            .presentationDetents([.large])
    }

    private func openPlannedDeparture(_ departure: Departure) {
        DepartureReminders.shared.select(departure)
        plannedDeparture = departure
    }

    private var departures: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    header
                    if model.tripProgress.session != nil { liveTripShortcut }
                    if model.route.currentStationName != nil {
                        currentStationPanel
                    }
                    if let arrivalAnnouncement = model.route.arrivalAnnouncement {
                        arrivalAnnouncementBanner(arrivalAnnouncement)
                            .padding(.top, 8)
                            .transition(.opacity)
                    }
                    statusBanners
                    if !routeAlerts.isEmpty {
                        alertBox.padding(.top, 8)
                    }
                    HomeDeparturesSection(model: model, isOffline: isOffline)
                        .padding(.top, 8)
                        .environment(\.colorScheme, .light)
                }
                .padding(.horizontal)
                .padding(.top, 16)
                .padding(.bottom, 36)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .id(departureListID)
            .scrollIndicators(.visible)
            .refreshable {
                await model.refreshAll(forceSpecialScheduleRefresh: true, forceLocationRefresh: true)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 4) {
                        Image(systemName: "tram.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)

                        Text("Next")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)

                        Text("PATCO Train")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.70)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Next PATCO Train")
                    .accessibilityAddTraits(.isHeader)
                    if !model.hidesPromotionalDates {
                        Button {
                            model.schedule.draftScheduleDate = model.schedule.selectedScheduleDate
                            schedulePickerMode = .departureDate
                            model.isShowingScheduleDatePicker = true
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "calendar")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)

                                ViewThatFits(in: .horizontal) {
                                    Text(model.schedule.selectedScheduleDateHeaderText)
                                        .fixedSize()
                                    if model.schedule.isViewingToday {
                                        Text("Today")
                                    } else {
                                        Text(model.schedule.selectedScheduleDate, format: Date.FormatStyle(timeZone: PATCOClock.calendar.timeZone)
                                            .month(.abbreviated).day())
                                    }
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)

                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white.opacity(0.78))
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 34)
                            .background(.white.opacity(0.15), in: Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .frame(minHeight: 44)
                        .accessibilityLabel("Choose departure date, \(model.schedule.selectedScheduleDateHeaderText)")
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.top, 6)
                .frame(maxWidth: .infinity)
                .background(Color.patcoHeader.ignoresSafeArea(edges: .top))
            }
            .modifier(PATCOBrandedTabSurface())
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var header: some View {
        HomeRouteHeader(savedRouteStore: model.savedRouteStore, stations: model.schedule.store.stations,
            originId: model.route.originId, destinationId: model.route.destinationId, isRouteExpanded: $model.route.isRouteExpanded,
            routeSummary: model.routeSummary, routeDetailSummary: model.routeDetailSummary,
            currentStationName: model.route.currentStationName,
            reverseRoute: { model.route.swapStations(saveRoute: true) },
            selectRoute: { model.route.selectRoute(originId: $0, destinationId: $1, destinationOnly: $2) }) {
                locationControl
            }
    }

    private var tripPlanning: some View {
        let origin = model.route.selectedStation(model.route.originId)
        let destination = model.route.selectedStation(model.route.destinationId)
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Group {
                        if let origin, let destination, origin.id != destination.id {
                            Text("\(origin.name) → \(destination.name)")
                                .accessibilityLabel("Starting route: \(origin.name) to \(destination.name)")
                                .accessibilityIdentifier("planning.startingRoute")
                        } else {
                            Text("Choose stations in a planning tool.")
                        }
                    }
                    .patcoSectionHeading()
                    VStack(spacing: 8) {
                        Button {
                            model.schedule.draftScheduleDate = model.schedule.selectedScheduleDate
                            schedulePickerMode = .trainsAfter
                            model.isShowingScheduleDatePicker = true
                        } label: {
                            PATCOMenuRow(title: "Depart after", icon: "clock.arrow.circlepath",
                                         subtitle: "Find trains after a time you choose.")
                        }
                        .accessibilityIdentifier("planning.trainsAfter")

                        Button {
                            model.schedule.draftScheduleDate = model.schedule.selectedScheduleDate
                            schedulePickerMode = .arriveBy
                            model.isShowingScheduleDatePicker = true
                        } label: {
                            PATCOMenuRow(title: "Arrive by", icon: "calendar.badge.clock",
                                         subtitle: "Find the latest train that arrives on time.")
                        }
                        .accessibilityIdentifier("planning.arriveBy")

                        Button {
                            showsRoundTrip = true
                        } label: {
                            PATCOMenuRow(title: "Plan a round trip", icon: "arrow.triangle.2.circlepath",
                                         subtitle: "Choose your outbound and return trains.")
                        }
                        .accessibilityIdentifier("planning.roundTrip")

                        Button {
                            showsLastTrain = true
                        } label: {
                            PATCOMenuRow(title: "Late-night trains", icon: "moon.stars",
                                         subtitle: "Check the last trains, including after midnight.")
                        }
                        .accessibilityIdentifier("home.lastTrain")
                    }
                    .buttonStyle(.plain)
                    .patcoMenuPanel()
                }
                .padding(.top, 16)
                .padding(.bottom, 28)
            }
            .navigationTitle("Trip Planning")
            .modifier(PATCOBrandedTabSurface())
        }
        .environment(\.colorScheme, .light)
    }

    private var information: some View {
        AboutView(
            savedRouteStore: model.savedRouteStore,
            stations: model.schedule.store.stations,
            locationProvider: model.locationProvider,
            openStationDirections: { model.openDirections(to: $0, mode: $1) },
            locationAuthorizationStatus: model.locationProvider.authorizationStatus,
            scheduleFeedEndDate: model.schedule.store.scheduleFeedEndDate,
            scheduleFeedVersion: model.schedule.store.scheduleFeedVersion,
            scheduleFeedLastCheckedAt: model.schedule.store.scheduleFeedLastCheckedAt,
            onRequestLocation: model.requestLocationAccess,
            onReloadSchedule: model.forceGTFSUpdate,
            onOpenURL: { model.inAppBrowserURL = BrowserURL(url: $0) },
            onSpecialSchedulesChecked: {
                model.applyCachedSpecialSchedules()
                model.refreshDepartures()
            }
        )
    }

    @ViewBuilder
    private var currentStationPanel: some View {
        // Retain temporary station departures even when a poor fix clears confirmation.
        if let station = model.route.selectedStation(model.route.isUsingTemporaryStationRoute ? model.route.originId : model.route.currentStationId),
           model.route.isUsingTemporaryStationRoute || station.id != model.route.originId {
            HomeStationPanel(station: station, isEstimated: model.route.estimatedStationAt != nil,
                isUsingTemporaryStationRoute: model.route.isUsingTemporaryStationRoute,
                originId: model.route.originId, destinationId: model.route.destinationId,
                originStation: model.route.selectedStation(model.route.originId), savedStartingStationName: model.route.savedStartingStationName,
                refresh: { Task { await model.refreshAll(forceLocationRefresh: true) } },
                restoreSavedRoute: {
                    model.routePreferences.saveManualStationSelection(stationId: station.id)
                    model.route.restoreRouteAfterLeavingStation()
                },
                showStationDepartures: {
                    model.route.useCurrentStationAsTemporaryOrigin(station.id, destinationId: $0)
                })
                .padding(.top, 8)
        }
    }

    private var locationControl: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    await model.findNearestStation()
                }
            } label: {
                Group {
                    if model.isFindingNearestStation { ProgressView().tint(Color.white) }
                    else { Image(systemName: "location.fill").font(.subheadline) }
                }
                .frame(width: 32, height: 32)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.patcoWine)
            .foregroundStyle(Color.white)
            .accessibilityLabel("Find nearest station")
            .disabled(model.isFindingNearestStation || !model.schedule.isViewingToday)

            locationSummary

            Spacer(minLength: 8)
        }
    }

    @ViewBuilder
    private var locationSummary: some View {
        if let nearestStationMessage = model.route.nearestStationMessage {
            Text(nearestStationMessage)
                .font(.footnote)
                .foregroundStyle(Color.patcoCharcoal.opacity(0.82))
        } else if let nearestRouteStationName = model.route.nearestRouteStationName {
            VStack(alignment: .leading, spacing: 2) {
                Label("Nearest route station: \(nearestRouteStationName)", systemImage: "mappin.and.ellipse")
                    .font(.footnote)
                    .foregroundStyle(Color.patcoCharcoal.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if let currentStationName = model.route.currentStationName {
            VStack(alignment: .leading, spacing: 2) {
                Label("Current station: \(currentStationName)", systemImage: "mappin.and.ellipse")
                    .font(.footnote)
                    .foregroundStyle(Color.patcoCharcoal.opacity(0.82))
                    .lineLimit(1)

                Text("Pick a route to orient departures")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.patcoCharcoal.opacity(0.70))
                    .lineLimit(1)
            }
        } else if let message = model.locationProvider.errorMessage {
            Label(message, systemImage: "location.slash")
                .font(.footnote)
                .foregroundStyle(Color.patcoCharcoal.opacity(0.82))
                .lineLimit(1)
        } else {
            Text("Use current location")
                .font(.footnote)
                .foregroundStyle(Color.patcoCharcoal.opacity(0.82))
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var statusBanners: some View {
        let date = model.departures.first?.departureDate ?? model.schedule.selectedScheduleDate
        let selectedSpecialSchedule = bannerSchedule(on: date)
        let _ = model.schedule.specialSchedules.resultRevision
        let snapshot = SharedSpecialScheduleCache.snapshot()
        let serviceDate = selectedSpecialSchedule?.serviceDate ?? model.schedule.selectedScheduleDate
        if snapshot.hasFailedPDF(for: serviceDate),
           let sourceURL = snapshot.days[SpecialScheduleSnapshot.key(serviceDate)]?.lastCheck?.sourceURL ?? selectedSpecialSchedule?.sourceURL {
            HomeSpecialScheduleFailureBanner(retained: selectedSpecialSchedule != nil) {
                model.inAppBrowserURL = BrowserURL(url: sourceURL)
            }
            .padding(.top, 8)
        } else if let selectedSpecialSchedule {
            specialScheduleBanner(selectedSpecialSchedule)
                .padding(.top, 8)
        }
    }

    private func bannerSchedule(on date: Date) -> ActiveSpecialSchedule? {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-storeScreenshots"),
           ProcessInfo.processInfo.arguments.contains("-previewScheduleBanner"),
           let url = URL(string: "https://www.ridepatco.org/") {
            return ActiveSpecialSchedule(title: "Weekend schedule", serviceDate: date, sourceURL: url, tripCount: 12)
        }
        #endif
        return model.schedule.store.specialSchedule(on: date)
    }

    private func specialScheduleBanner(_ schedule: ActiveSpecialSchedule) -> some View {
        HomeSpecialScheduleBanner(schedule: schedule, departures: model.departures) {
            model.inAppBrowserURL = BrowserURL(url: $0)
        }
    }

    private var alertBox: some View {
        HomeAlertsView(visibleAlerts: routeAlerts, isLoading: model.alertProvider.isLoading,
            lastUpdated: model.alertProvider.lastUpdated,
            showsSavedAlerts: isOffline || model.alertProvider.errorMessage != nil,
            refresh: { model.alertProvider.refresh(force: true) })
    }

    private var routeAlerts: [VisibleAlert] {
        let stations = model.schedule.store.stations
        let departure = model.departures.first
        let routeStops = departure.map { model.tripStops(for: $0).map(\.station) } ?? []
        return model.visibleAlerts.relevant(to: routeStops, among: stations,
            direction: departure?.directionLabel)
    }

    private func monitorNetworkPath() async {
        let monitor = NWPathMonitor()
        let (updates, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        monitor.pathUpdateHandler = { path in continuation.yield(path.status != .satisfied) }
        monitor.start(queue: DispatchQueue(label: "patco.network-path"))
        defer { monitor.cancel(); continuation.finish() }
        for await offline in updates {
            let wasOffline = isOffline
            isOffline = offline
            if wasOffline && !offline {
                model.alertProvider.refresh(force: true)
            }
        }
    }

    private var scheduleDatePickerSheet: some View {
        @Bindable var schedule = model.schedule
        return HomeScheduleDatePicker(selectedScheduleDate: $schedule.selectedScheduleDate,
            draftScheduleDate: $schedule.draftScheduleDate, patcoCalendar: schedule.patcoCalendar,
            lastSelectableScheduleDate: schedule.lastSelectableScheduleDate,
            mode: schedulePickerMode,
            stations: schedule.store.stations,
            initialOriginID: model.route.originId,
            initialDestinationID: model.route.destinationId,
            findTrains: { deadline, origin, destination in
                if schedulePickerMode == .trainsAfter {
                    let result = await schedule.planningDepartures(from: origin, to: destination, after: deadline)
                    return (result.trains, nil, result.warning)
                }
                guard let feed = schedule.store.baseScheduleFeed, schedule.store.loadError == nil,
                      !feed.isExpired() else {
                    return ([], nil, "Schedule or route unavailable. Refresh the schedule and try again.")
                }
                let day = schedule.patcoCalendar.startOfDay(for: deadline)
                let previous = schedule.patcoCalendar.date(byAdding: .day, value: -1, to: day)!
                let check = await SharedSpecialScheduleCache.refreshIfNeeded(from: day, calendar: schedule.patcoCalendar)
                let store = PATCOScheduleStore(feed: feed)
                store.applySpecialSchedules(SharedSpecialScheduleCache.schedules(matching: [previous, day], calendar: schedule.patcoCalendar))
                let now = Date()
                let trains = store.departures(from: origin, to: destination, after: max(now, previous), limit: nil)
                let matches = ArriveByPlanning.matching(trains, deadline: deadline, now: now)
                let laterTrain = matches.isEmpty ? trains.filter {
                    !$0.isRemovedBySpecialSchedule && $0.departureDate >= now
                        && schedule.patcoCalendar.isDate($0.departureDate, inSameDayAs: day)
                        && $0.arrivalDate > deadline && $0.arrivalDate > $0.departureDate
                }.min { $0.arrivalDate < $1.arrivalDate } : nil
                return (Array(matches.prefix(2)), laterTrain,
                        check.selectedDateFailed ? "Special schedule could not be verified. Check PATCO before traveling." : nil)
            },
            openDeparture: openPlannedDeparture)
    }

    private func arrivalAnnouncementBanner(_ announcement: ArrivalAnnouncement) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "arrow.uturn.backward")
                .font(.title3.weight(.heavy))
                .foregroundStyle(Color.patcoCharcoal)
                .frame(width: 40, height: 40)
                .background(Color.patcoGold, in: Circle())

            VStack(alignment: .leading, spacing: 3) {
                Text("\(announcement.inferredArrival ? "Estimated arrival at" : "At") \(announcement.stationName)")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                Text("Return departures to \(announcement.returnStationName) shown.")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.80))
                    .lineLimit(2)
            }

            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    model.route.arrivalAnnouncement = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.80))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss arrival confirmation")
        }
        .padding(12)
        .background(Color.patcoCharcoal.opacity(0.96), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.patcoGold.opacity(0.58), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.24), radius: 10, y: 5)
        .accessibilityElement(children: .combine)
    }

    private var liveTripShortcut: some View {
        HomeTripShortcut(model: model, tripProgress: model.tripProgress, isOffline: isOffline)
    }

}


// Own both colors so a system toolbar material can't put gold text on white.
extension ToolbarContent {
    // Branded buttons supply their own capsule, so avoid a second glass background.
    @ToolbarContentBuilder
    func patcoFlatToolbar() -> some ToolbarContent {
        if #available(iOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

struct PATCORefreshIcon: View {
    let busy: Bool

    var body: some View {
        ZStack {
            Image(systemName: "arrow.clockwise")
                .font(.callout.weight(.semibold))
                .opacity(busy ? 0 : 1)
            if busy { ProgressView().controlSize(.small) }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}

struct PATCOSectionRule: View {
    var body: some View {
        Divider().overlay(Color.patcoCharcoal.opacity(0.08))
            .accessibilityHidden(true)
    }
}

struct PATCOCloseButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "xmark") }
            .buttonStyle(PATCOToolbarButtonStyle())
            .accessibilityLabel(label)
    }
}

struct PATCOToolbarButtonStyle: ButtonStyle {
    static let done = PATCOToolbarButtonStyle()
    var labelColor: Color = .patcoWine

    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(enabled ? labelColor : Color.patcoCharcoal)
            .padding(.horizontal, 14)
            .frame(minWidth: 44, minHeight: 40)
            .background(enabled ? (configuration.isPressed ? Color.patcoCream : Color.white) : Color(white: 0.90), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

struct PATCOSecondaryButtonStyle: ButtonStyle {
    var fullWidth = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(enabled ? Color.patcoWine : Color.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
            .background(configuration.isPressed ? Color.patcoCream : Color.white, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.patcoWine.opacity(enabled ? 0.42 : 0.15)))
            .contentShape(Capsule())
    }
}

struct PATCOPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(enabled ? Color.white : Color(white: 0.23))
            .background(enabled ? Color.patcoWine : Color(white: 0.84), in: Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
    }
}

extension View {
    func patcoDialog(_ title: String, isPresented: Binding<Bool>, message: String = "",
                     confirm: String? = nil, destructive: Bool = false, cancel: String = "Cancel",
                     onCancel: @escaping () -> Void = {}, action: @escaping () -> Void) -> some View {
        modifier(PATCODialog(title: title, isPresented: isPresented, message: message,
                             confirm: confirm, destructive: destructive, cancel: cancel,
                             onCancel: onCancel, action: action))
    }
}

private struct PATCODialog: ViewModifier {
    let title: String
    @Binding var isPresented: Bool
    let message: String
    let confirm: String?
    let destructive: Bool
    let cancel: String
    let onCancel: () -> Void
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var confirmed = false

    func body(content: Content) -> some View {
        // Wait until the sheet closes before dismissing its parent or requesting permissions.
        content.sheet(isPresented: $isPresented, onDismiss: {
            let completion = confirmed ? action : onCancel
            confirmed = false
            completion()
        }) {
            ScrollView {
                VStack(spacing: 12) {
                    VStack(spacing: 6) {
                        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                        if !message.isEmpty {
                            Text(message).font(.subheadline).foregroundStyle(Color.patcoCharcoal)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 8))
                    if let confirm {
                        Button(confirm, role: destructive ? .destructive : nil) {
                            confirmed = true
                            isPresented = false
                        }
                        .buttonStyle(PATCOPrimaryButtonStyle())
                    }
                    Button(cancel, role: .cancel) { isPresented = false }
                        .buttonStyle(PATCOToolbarButtonStyle.done)
                        .keyboardShortcut(.cancelAction)
                }
                .multilineTextAlignment(.center)
                .padding(10)
                .background(Color.patcoPanel, in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 16)
                .padding(.top, 26)
                .padding(.bottom, 16)
            }
            .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(320), .large])
            .presentationBackground { PATCOHomeBackground() }
            .environment(\.colorScheme, .light)
        }
    }
}

struct PATCODisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy) { configuration.isExpanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    configuration.label.patcoMenuTitle()
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    PATCOMenuIndicator(symbol: configuration.isExpanded ? "chevron.down" : "chevron.right")
                }
                .frame(minHeight: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")

            if configuration.isExpanded {
                VStack(alignment: .leading, spacing: 8) { configuration.content }
                    .font(.callout)
                    .padding(.bottom, 12)
            }
        }
    }
}

struct PATCOMenuRow: View {
    let title: String
    let icon: String
    var subtitle: String? = nil
    var opensExternally = false

    var body: some View {
        HStack(spacing: 10) {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    if let subtitle {
                        Text(subtitle).patcoMenuDescription()
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: icon)
            }
            .patcoMenuTitle()
            Spacer(minLength: 0)
            PATCOMenuIndicator(symbol: opensExternally ? "arrow.up.right.square" : "chevron.right")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 54)
        .background(Color.patcoRow, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
}

struct PATCOMenuIndicator: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.patcoWine)
            .frame(width: 18)
            .accessibilityHidden(true)
    }
}

private struct PATCOMenuLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .callout) private var iconWidth = 24

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.icon
                .font(.callout.weight(.semibold))
                .frame(width: iconWidth)
            configuration.title
        }
    }
}

private struct PATCOMenuDescription: ViewModifier {
    let color: Color

    func body(content: Content) -> some View {
        content.font(.subheadline)
            .foregroundStyle(color)
    }
}

extension View {
    func patcoMenuDescription(color: Color = .patcoCharcoal.opacity(0.78)) -> some View {
        modifier(PATCOMenuDescription(color: color))
    }

    func patcoMenuTitle() -> some View {
        font(.callout.weight(.semibold))
            .labelStyle(PATCOMenuLabelStyle())
            .foregroundStyle(Color.patcoWine)
    }

    func patcoSectionHeading() -> some View {
        font(.headline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .accessibilityAddTraits(.isHeader)
    }

    func patcoMenuPanel() -> some View {
        padding(6)
            .background(Color.patcoPanel, in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 16)
    }

    func patcoSchedulePanel() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .background(Color.patcoPanel, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct PATCOBrandedTabSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(PATCOHomeBackground())
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.patcoHeader, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

private struct PATCOTabBarAppearance: ViewModifier {
    func body(content: Content) -> some View {
        content
            .toolbarBackground(Color.patcoCream, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            .toolbarColorScheme(.light, for: .tabBar)
    }
}

struct PATCOBrandedSection<Rows: View, Header: View, Footer: View>: View {
    let rows: Rows
    let header: Header
    let footer: Footer

    init(@ViewBuilder content: () -> Rows,
         @ViewBuilder header: () -> Header = { EmptyView() },
         @ViewBuilder footer: () -> Footer = { EmptyView() }) {
        rows = content()
        self.header = header()
        self.footer = footer()
    }

    var body: some View {
        Section {
            rows.modifier(PATCOActionRow())
        } header: {
            header.font(.headline).foregroundStyle(.white).textCase(nil)
        } footer: {
            footer.patcoMenuDescription(color: .white)
        }
    }
}

extension PATCOBrandedSection where Header == Text, Footer == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Rows) {
        self.init(content: content, header: { Text(title) })
    }
}

struct PATCOActionRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listRowSeparator(.visible)
            .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
            .listRowBackground(Color.patcoRow)
    }
}

// Draw the inset behind the content so call targets keep their full size.
private struct PATCOInsetPanel: ViewModifier {
    func body(content: Content) -> some View {
        content.background(Color.patcoRow, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct PATCOSafetyView: View {
    @ScaledMetric(relativeTo: .body) private var sectionSpacing: CGFloat = 16
    @Bindable var model: HomeScreenModel
    let isOffline: Bool
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var actionError: String?
    @State private var showsBrochure = false
    @State private var selectedPhoto: SafetyPhoto?
    @State private var showCallBar = false
    @Environment(\.scenePhase) private var safetyScenePhase

    private struct SafetyPhoto: Identifiable {
        let asset: String
        let title: String
        let description: String
        var id: String { asset }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: min(sectionSpacing, 24)) {
                    VStack(alignment: .leading, spacing: min(sectionSpacing / 2, 12)) {
                        safetyHeader("Get help now")
                        VStack(spacing: 0) {
                            Button { call("911", display: "911") } label: {
                                callLabel("Call 911", detail: "Immediate emergencies", tint: .emergencyRed)
                            }
                            .accessibilityIdentifier("safety.call911")
                            .onGeometryChange(for: Bool.self) { proxy in
                                proxy.frame(in: .named("safetyViewport")).maxY <= 0
                            } action: { hidden in
                                showCallBar = hidden
                            }
                            PATCOSectionRule()
                            Button { call("8569637995", display: "856-963-7995") } label: {
                                callLabel("Call PATCO Transit Police", detail: "Crime or safety concerns",
                                          number: "856-963-7995", tint: .patcoWine)
                            }
                            .accessibilityIdentifier("safety.callPolice")
                        }
                        .buttonStyle(.plain)
                        .modifier(PATCOInsetPanel())
                    }
                    dispatchGuidance
                    reportingLink
                    safetyInformation
                }
                .padding(16)
            }
            .coordinateSpace(name: "safetyViewport")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showCallBar { callBar }
            }
            .navigationTitle("Safety")
            .modifier(PATCOBrandedTabSurface())
            .onAppear { model.locationProvider.beginSafetyLocation(stations: model.schedule.store.stations) }
            .onChange(of: model.schedule.store.stations) { _, stations in
                model.locationProvider.beginSafetyLocation(stations: stations)
            }
            .task(id: safetyScenePhase) {
                guard safetyScenePhase == .active else { return }
                while !Task.isCancelled {
                    model.locationProvider.refreshSafetyLocationIfNeeded()
                    do { try await Task.sleep(for: .seconds(15)) }
                    catch { return }
                }
            }
            .onDisappear { model.locationProvider.endSafetyLocation() }
            .patcoDialog("Unable to place call", isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            ), message: actionError ?? "", cancel: "OK", action: {})
        }
        .environment(\.colorScheme, .light)
        .sheet(item: $selectedPhoto) { photo in
            NavigationStack {
                Image(photo.asset)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel(photo.description)
                    .navigationTitle(photo.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarBackground(Color.patcoWine, for: .navigationBar)
                    .toolbarBackground(.visible, for: .navigationBar)
                    .toolbarColorScheme(.dark, for: .navigationBar)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            PATCOCloseButton(label: "Close safety photo") { selectedPhoto = nil }
                        }.patcoFlatToolbar()
                    }
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showsBrochure) {
            PATCOSafetyPDFSheet(isOffline: isOffline)
                .presentationDetents([.large])
                .presentationDragIndicator(.hidden)
        }
    }

    private func safetyHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline.weight(.semibold))
            .padding(.horizontal, 8)
            .foregroundStyle(.white)
            .accessibilityAddTraits(.isHeader)
    }

    private var dispatchGuidance: some View {
        VStack(alignment: .leading, spacing: min(sectionSpacing / 2, 12)) {
            safetyHeader("What to tell dispatch")
            VStack(alignment: .leading, spacing: 4) {
                Text("Call first. Share what you know.").fontWeight(.semibold)
                    .padding(.bottom, 4)
                LiveTimeline(interval: 1) { now in
                    VStack(alignment: .leading, spacing: 4) {
                        if let reading = dispatchContext(at: now) {
                            if reading.historical {
                                let time = reading.observedAt.formatted(date: .omitted, time: .shortened)
                                dispatchBullet("Last known location at \(time)")
                            } else {
                                dispatchBullet("Estimated location")
                            }
                            ForEach(reading.detail.split(separator: "\n"), id: \.self) { line in
                                dispatchBullet(String(line)).fontWeight(.semibold).padding(.leading, 24)
                            }
                        } else {
                            dispatchBullet("Your station or next stop")
                        }
                        dispatchBullet("What’s happening")
                    }
                    .transaction { $0.animation = nil }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("safety.dispatchGuidance")
                }
                Button {
                    selectedPhoto = SafetyPhoto(asset: "PATCOCarNumber", title: "Car number example",
                        description: "Car number 1039 highlighted beside the EXIT sign")
                } label: {
                    HStack(spacing: 8) {
                        dispatchBullet("Car number, if known")
                        Label("Example", systemImage: "photo")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.patcoWine)
                    }
                    .frame(minHeight: 44, alignment: .topLeading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Car number, if known. Show example")
                .accessibilityIdentifier("safety.dispatchCarNumber")
            }
            .font(.body)
            .foregroundStyle(Color.patcoCharcoal)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .modifier(PATCOInsetPanel())
        }
    }

    private var reportingLink: some View {
        Link(destination: URL(string: "https://apps.apple.com/us/app/look-up-speak-up/id1467925069")!) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Look Up Speak Up", systemImage: "bubble.left.and.text.bubble.right")
                    .patcoMenuTitle()
                Text("Report suspicious activity anonymously to DRPA/PATCO Police, 24 hours a day.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .patcoMenuDescription()
                HStack(spacing: 5) {
                    Text("View in App Store")
                    Image(systemName: "arrow.up.right.square")
                        .accessibilityHidden(true)
                }
                .patcoMenuTitle()
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .foregroundStyle(Color.patcoWine)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("safety.reporting")
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
        .modifier(PATCOInsetPanel())
    }

    private var callBar: some View {
        let compact = dynamicTypeSize.isAccessibilitySize
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: compact ? 8 : 14) {
                pinnedCallButtons(compact: compact)
            }
            VStack(spacing: 4) {
                pinnedCallButtons(compact: true)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .font(compact ? .subheadline.weight(.semibold) : .body.weight(.semibold))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16).padding(.vertical, compact ? 4 : 8)
        .background(Color.patcoPanel)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.patcoWine.opacity(0.22)).frame(height: 1)
        }
    }

    @ViewBuilder
    private func pinnedCallButtons(compact: Bool) -> some View {
            Button { call("911", display: "911") } label: {
                Label(compact ? "911" : "Call 911", systemImage: "phone.fill")
                    .padding(.horizontal, 6)
                    .padding(.vertical, compact ? 4 : 8)
                    .frame(maxWidth: .infinity, minHeight: compact ? 48 : 54)
                    .background(Color.emergencyRed, in: Capsule())
                    .contentShape(Capsule())
            }
            .accessibilityLabel("Call 911")
            .accessibilityIdentifier("safety.pinned911")
            Button { call("8569637995", display: "856-963-7995") } label: {
                Label("Transit Police", systemImage: "phone.fill")
                    .padding(.horizontal, 6)
                    .padding(.vertical, compact ? 4 : 8)
                    .frame(maxWidth: .infinity, minHeight: compact ? 48 : 54)
                    .background(Color.patcoWine, in: Capsule())
                    .contentShape(Capsule())
            }
            .accessibilityLabel("Call PATCO Transit Police")
            .accessibilityIdentifier("safety.pinnedPolice")
    }

    private func safetyTopic<Content: View>(_ title: String, icon: String,
                                             @ViewBuilder content: () -> Content) -> some View {
        let details = content()
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                details
            }
            .foregroundStyle(Color.patcoCharcoal)
            .fixedSize(horizontal: false, vertical: true)
        } label: {
            Label(title, systemImage: icon)
        }
        .disclosureGroupStyle(PATCODisclosureStyle())
    }

    private var safetyInformation: some View {
        VStack(alignment: .leading, spacing: min(sectionSpacing / 2, 12)) {
            safetyHeader("Safety on PATCO")
            VStack(alignment: .leading, spacing: 0) {
                safetyTopic("On the train", icon: "tram.fill") {
                    onboardIntercomGuidance
                    Text("Where to sit")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.patcoWine)
                        .accessibilityAddTraits(.isHeader)
                    Text("When possible, ride in the first car, where the train operator is located, or choose a car occupied by other passengers.")
                        .font(.callout)
                    Text("Sit down when you can. If you stand, hold on to a pole or seatback to steady yourself.")
                        .font(.callout)
                }
                PATCOSectionRule()
                safetyTopic("At the station", icon: "phone.connection") {
                    Text("\(Text("Dial 5555").bold()) for Transit Police on a red Call for Aid phone, or use a yellow emergency call box.")
                        .font(.callout)
                    let photos = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 6))
                    photos {
                        stationHelpPhoto("PATCOStationPlatform", caption: "Platform", label: "Emergency call box on a platform")
                        stationHelpPhoto("PATCOStationParking", caption: "Parking lot", label: "Emergency call box in a parking lot")
                        stationHelpPhoto("PATCOStationFareGate", caption: "Fare gates", label: "Red Call for Aid phone at the fare gates")
                    }
                    Text("Never enter the tracks to retrieve a dropped item.")
                        .font(.callout.bold())
                    Text("The electrified third rail can be fatal. Ask a PATCO employee for help.")
                        .font(.callout)
                    Text("Stay behind the yellow line. Watch the gap when getting on or off the train.")
                        .font(.callout)
                    Text("Walk, don’t run. PATCO recommends arriving at least 10 minutes before departure.")
                        .font(.callout)
                }
                PATCOSectionRule()
                safetyTopic("Finding your car number", icon: "number.square") {
                    Text("Look above the door at either end of the train car, next to the EXIT sign. In this example, the car number is 1039.")
                        .font(.callout)
                    Text("Don’t delay calling for help to find it.").font(.callout.bold())
                    Button {
                        selectedPhoto = SafetyPhoto(asset: "PATCOCarNumber", title: "Car number example",
                                                    description: "Car number 1039 highlighted beside the EXIT sign")
                    } label: {
                        Image("PATCOCarNumber")
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(alignment: .bottomTrailing) {
                                enlargeIcon
                            }
                            .frame(maxWidth: .infinity, maxHeight: 225)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Enlarge car number example")
                    .accessibilityIdentifier("safety.carNumberPhoto")
                }
                PATCOSectionRule()
                safetyTopic("Traveling at night", icon: "moon.fill") {
                    Text("Wait near other passengers or an emergency call box. If you feel uncomfortable, move closer to others or ask a PATCO employee for help.")
                        .font(.callout)
                    Text("Travel with someone when possible. Choose the first car near the operator or a car with other riders.")
                        .font(.callout)
                }
                PATCOSectionRule()
                safetyTopic("Traveling with children", icon: "figure.and.child.holdinghands") {
                    Text("Hold your child’s hand on the platform and when getting on or off the train. Watch the gap together.")
                        .font(.callout)
                    Text("Keep strollers away from the platform edge and set the brake.")
                        .font(.callout)
                    Text("If you get separated, alert the train operator or use a red Call for Aid phone.")
                        .font(.callout)
                }
                PATCOSectionRule()
                brochureButton
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.patcoWine)
            .padding(.horizontal, 14)
            .modifier(PATCOInsetPanel())
        }
    }

    private var brochureButton: some View {
        Button { showsBrochure = true } label: {
            HStack {
                Label("PATCO safety brochure (PDF)", systemImage: "doc.text").patcoMenuTitle()
                Spacer(minLength: 4)
                PATCOMenuIndicator(symbol: "chevron.right")
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .accessibilityHint("Opens the PDF in the app")
    }

    private var enlargeIcon: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(Color.patcoWine)
            .frame(width: 24, height: 24)
            .background(.white, in: Circle())
            .padding(3)
            .accessibilityHidden(true)
    }

    private static let stationThumbnails: [String: UIImage] = {
        let context = CIContext()
        let crops = [
            "PATCOStationParking": CGRect(x: 0.24, y: 0.25, width: 0.52, height: 0.50)
        ]
        return Dictionary(uniqueKeysWithValues: crops.compactMap { name, crop -> (String, UIImage)? in
                guard let source = UIImage(named: name)?.cgImage else { return nil }
                let rect = crop.applying(.init(scaleX: CGFloat(source.width), y: CGFloat(source.height))).integral
                guard let detail = source.cropping(to: rect) else { return nil }
                let input = CIImage(cgImage: detail)
                let sharp = input.clampedToExtent().applyingFilter("CIUnsharpMask",
                    parameters: [kCIInputRadiusKey: 1.3, kCIInputIntensityKey: 0.65])
                return (name, UIImage(cgImage: context.createCGImage(sharp, from: input.extent) ?? detail))
        })
    }()

    private func stationHelpPhoto(_ asset: String, caption: String, label: String) -> some View {
        Button {
            selectedPhoto = SafetyPhoto(asset: asset, title: caption, description: label)
        } label: {
            VStack(spacing: 5) {
                Color.clear.aspectRatio(0.8, contentMode: .fit)
                    .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? 168 : nil)
                    .overlay {
                        (Self.stationThumbnails[asset].map { Image(uiImage: $0) } ?? Image(asset))
                            .resizable().interpolation(.high)
                            .aspectRatio(contentMode: asset == "PATCOStationParking" ? .fill : .fit)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(alignment: .bottomTrailing) { enlargeIcon }
                Text(caption).patcoMenuDescription()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityHint("Enlarges this photo")
        .accessibilityIdentifier("safety.\(asset)")
    }

    private var onboardIntercomGuidance: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("If it’s safe to do so, press the red intercom button to alert the train operator.")
                .font(.callout.bold())
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            layout {
                Text("The emergency intercom is behind the operator console near the flip-up seats in each car.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("safety.intercomLocation")
                Button {
                    selectedPhoto = SafetyPhoto(asset: "PATCOEmergencyIntercom", title: "Emergency intercom",
                                                description: "Train intercom with red operator call button")
                } label: {
                    VStack(spacing: 4) {
                        Image("PATCOEmergencyIntercom")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 92)
                            .overlay(alignment: .bottomTrailing) {
                                enlargeIcon
                            }
                    }
                    .foregroundStyle(Color.patcoWine)
                    .frame(minWidth: 84, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Align the visible faceplate, not the transparent top of the PNG.
                .alignmentGuide(.top) { $0[.top] + 3 }
                .accessibilityLabel("Intercom photo")
                .accessibilityHint("Enlarges this photo")
                .accessibilityIdentifier("safety.intercomPhoto")
            }
        }
        .foregroundStyle(Color.patcoCharcoal)

    }

    private func dispatchBullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•").accessibilityHidden(true)
            Text(text).multilineTextAlignment(.leading)
        }
    }

    private func dispatchContext(at now: Date) -> SafetyLocationEstimator.Presentation? {
        #if DEBUG && targetEnvironment(simulator)
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-safetyNoGPSPreview") { return nil }
        let historical = arguments.contains("-safetyHistoryPreview")
        if historical || arguments.contains("-safetyStoppedPreview") || arguments.contains("-safetyMovingPreview") {
            let moving = historical || arguments.contains("-safetyMovingPreview")
            let location = CLLocation(coordinate: moving
                ? .init(latitude: 39.947648, longitude: -75.160003)
                : .init(latitude: 39.955298, longitude: -75.151157),
                altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 1, course: moving ? 99 : -1,
                courseAccuracy: moving ? 2 : -1, speed: moving ? 12 : 0, speedAccuracy: 0.2,
                timestamp: Date(timeIntervalSince1970: floor(now.timeIntervalSince1970) - (historical ? 45 : 0)))
            var preview = SafetyLocationEstimator(stations: model.schedule.store.stations)
            preview.observe(location, at: location.timestamp)
            return preview.presentation(at: now)
        }
        #endif
        return model.locationProvider.safetyLocation?.presentation(at: now)
    }

    private func callLabel(_ title: String, detail: String, number: String? = nil, tint: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "phone.fill")
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(tint, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(tint)
                if let number { Text(number).font(.subheadline.weight(.semibold)) }
                Text(detail).patcoMenuDescription()
            }
            .foregroundStyle(Color.patcoCharcoal)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func call(_ digits: String, display: String) {
        guard let url = URL(string: "tel:\(digits)") else { return }
        openURL(url) { accepted in
            if !accepted {
                actionError = "Dial \(display) from another phone.\n\nOn the train, use the emergency intercom to alert the operator.\n\nAt a station, use a yellow emergency call box or dial 5555 on a red Call for Aid phone for Transit Police."
            }
        }
    }
}

private extension Color {
    static let emergencyRed = Color(red: 0.82, green: 0.05, blue: 0.13)
}

private struct PATCOSafetyPDFSheet: View {
    @Environment(\.dismiss) private var dismiss
    let isOffline: Bool
    @State private var document: PDFDocument?
    @State private var usesBundledCopy = false
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            Group {
                if let document {
                    VStack(spacing: 0) {
                        if usesBundledCopy {
                            Text("Offline copy")
                                .font(.footnote)
                                .foregroundStyle(.white)
                                .padding(8)
                        }
                        PATCOSafetyPDFView(document: document)
                    }
                } else if isLoading {
                    ProgressView("Opening PDF")
                } else {
                    ContentUnavailableView("Safety PDF unavailable", systemImage: "doc")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(.white)
            .modifier(PATCOBrandedTabSurface())
            .navigationTitle("PATCO Safety Tips")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    PATCOCloseButton(label: "Close safety guide") { dismiss() }
                }.patcoFlatToolbar()
            }
        }
        .presentationBackground(Color.patcoHeader)
        .task { await loadDocument() }
    }

    private func loadDocument() async {
        defer { isLoading = false }
        #if DEBUG && targetEnvironment(simulator)
        let prefersBundled = isOffline || ProcessInfo.processInfo.arguments.contains("-safetyUseBundledPDF")
        #else
        let prefersBundled = isOffline
        #endif
        if !prefersBundled {
            let url = URL(string: "https://www.ridepatco.org/pdf/PATCO_SafetyTipsBrochure.pdf")!
            let request = URLRequest(url: url, timeoutInterval: 4)
            if let (data, response) = try? await URLSession.shared.data(for: request),
               let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let remote = PDFDocument(data: data), remote.pageCount > 0 {
                document = remote
                return
            }
        }
        guard !Task.isCancelled,
              let url = Bundle.main.url(forResource: "PATCO_SafetyTipsBrochure", withExtension: "pdf"),
              let bundled = PDFDocument(url: url), bundled.pageCount > 0 else { return }
        document = bundled
        usesBundledCopy = true
    }
}

private struct PATCOSafetyPDFView: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = document
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

private struct HomeTripShortcut: View {
    @Bindable var model: HomeScreenModel
    @ObservedObject var tripProgress: TripProgressStore
    let isOffline: Bool
    @ObservedObject private var bluetooth = BluetoothStationObserver.shared

    private func progressSummary(for session: JourneyProgressSession, url: URL) -> TripDetailPresentation? {
        guard let link = DepartureDeepLink(url: url),
              let departure = model.schedule.store.departure(matching: link) else { return nil }
        let marks = BluetoothReleaseAvailability.isEnabled && bluetooth.marks?.sessionKey == session.key
            ? bluetooth.marks?.stations ?? [:] : [:]
        return TripDetailPresentation(departure: departure, stops: model.tripStops(for: departure),
            session: session, tripKey: tripProgress.tripKey, progress: tripProgress.progress,
            bluetoothDetectedStations: Set(marks.keys), bluetoothArrivalDates: marks)
    }

    var body: some View {
        // Capture published state outside the timeline so start/cancel redraws
        // immediately instead of waiting for the next periodic tick.
        let journey = tripProgress.session
        return LiveTimeline(interval: 30) { now in
            let session = journey.flatMap { $0.isActive(at: now) ? $0 : nil }
            if let session,
               let url = URL(string: session.deepLink) {
                    let summary = progressSummary(for: session, url: url)
                    Button {
                        model.handleDeepLink(url)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "tram.fill")
                                .foregroundStyle(Color.patcoGold)
                            VStack(alignment: .leading, spacing: 4) {
                                let upcoming = now < session.departure
                                if upcoming {
                                    Text("Upcoming · \(PATCOClock.accessibleTimeText(session.departure, now: now))")
                                        .font(.headline)
                                } else if let summary, let stop = summary.nextStop(at: now),
                                          let label = summary.nextStopSummaryLabel(at: now) {
                                    Text("\(label): \(stop.station.name)").font(.headline)
                                } else {
                                    Text("Active trip").font(.headline)
                                }
                                if session.originName != model.route.selectedStation(model.route.originId)?.name ||
                                    session.destinationName != model.route.selectedStation(model.route.destinationId)?.name {
                                    Text("\(session.originName) to \(session.destinationName)").font(.subheadline)
                                }
                                if upcoming, !isOffline, let train = summary?.departure,
                                   train.origin.id == model.route.originId, train.destination.id == model.route.destinationId,
                                   PATCOClock.calendar.isDate(session.departure, inSameDayAs: now),
                                   let decision = model.reachability.decision(at: now, schedule: SharedSpecialScheduleCache.snapshot()),
                                   let guidance = decision.guidance, guidance.recommendationExpiry > now,
                                   let status = decision.listCatchStatus(for: train, at: now), status.isLikelyToCatch,
                                   let leave = status.leaveByDate, leave > now {
                                    let prefix = guidance.hasFreshMapsEstimate(at: now) ? "Leave by" : "Aim to leave by"
                                    Text("\(prefix) \(PATCOClock.timeText(leave))").font(.subheadline.bold())
                                }
                                let estimate = upcoming ? nil : summary?.destinationEstimate(at: now)?.date
                                let end = estimate ?? session.arrival
                                let arrival = PATCOClock.calendar.isDate(end, inSameDayAs: upcoming ? session.departure : now)
                                    ? PATCOClock.timeText(end) : PATCOClock.accessibleTimeText(end, now: now)
                                Text(estimate == nil ? "Scheduled destination arrival: \(arrival)" : "Destination ETA: \(arrival)")
                                    .font(.subheadline)
                            }
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.trip.shortcut")
                    // A retained session can outlive its visible shortcut.
                    .padding(.top, 8)
            }
        }
        .id(model.liveTripRevision)
    }

}
