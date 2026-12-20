import ActivityKit
import CoreLocation
import Observation
import SwiftUI

/// Owns displayed route and station-selection transitions. SharedRouteCoordinator
/// remains authoritative for durable journey state and revision-checked commits.
@MainActor @Observable
final class HomeRouteController {
    private let actions = MainActorSerialActions()
    private var publishPending = false
    private var persistedRoute: SharedRouteCoordinator.Route?

    func applyNearestStation(_ location: CLLocation?, expectedRevision: Int? = nil) {
        let revision = expectedRevision ?? sharedRouteRevision
        actions.submit { await self.applyNearestStationNow(location, expectedRevision: revision) }
    }
    func completeDestinationArrivalIfNeeded(station: Station? = nil, location: CLLocation? = nil,
                                           expectedDestinationId: Station.ID? = nil) {
        actions.submit { _ = await self.completeDestinationArrivalIfNeededNow(station: station,
            location: location, expectedDestinationId: expectedDestinationId) }
    }
    func confirmTripArrival(_ departure: Departure, bluetoothJourneyKey: String? = nil) async {
        await actions.submit { await self.confirmTripArrivalNow(departure, bluetoothJourneyKey: bluetoothJourneyKey) }.value
    }
    func publishAppRoute() {
        guard !publishPending else { return }
        publishPending = true
        actions.submit {
            await self.publishAppRouteNow()
            self.publishPending = false
        }
    }
    func selectRoute(originId: Station.ID?, destinationId: Station.ID?, destinationOnly: Bool = false) {
        actions.submit { await self.selectRouteNow(originId: originId, destinationId: destinationId,
            destinationOnly: destinationOnly) }
    }
    func useCurrentStationAsTemporaryOrigin(_ stationId: Station.ID,
        destinationId: Station.ID? = nil, automatic: Bool = false) {
        actions.submit { await self.useCurrentStationAsTemporaryOriginNow(stationId,
            destinationId: destinationId, automatic: automatic) }
    }
    func restoreRouteAfterLeavingStation(departureLocation: CLLocation? = nil) {
        actions.submit { await self.restoreRouteAfterLeavingStationNow(departureLocation: departureLocation) }
    }
    func clearExpiredStationSelection() {
        actions.submit { await self.clearExpiredStationSelectionNow() }
    }
    func swapStations(saveRoute: Bool = false) {
        actions.submit { await self.swapStationsNow(saveRoute: saveRoute) }
    }
    private(set) var originId: Station.ID?
    private(set) var destinationId: Station.ID?
    private(set) var sharedRouteRevision: Int?
    var nearestRouteStationName: String?
    var nearestStationMessage: String?
    private(set) var currentStation: Station?
    var currentStationId: Station.ID? { currentStation?.id }
    var currentStationName: String? { currentStation?.name }
    var arrivalAnnouncement: ArrivalAnnouncement?
    private(set) var estimatedStationAt: Date?
    private(set) var completedArrivalLocation: CLLocation?
    private var temporaryRoute: SharedRouteCoordinator.TemporaryRoute?
    var isRouteExpanded: Bool = false
    private var stationEvidence = JourneyStationEvidence()
    private var lastPreciseStationAt: Date?
    private var lastPreciseStationId: Station.ID?
    private var automaticSelectionStationId: Station.ID?
    let schedule: HomeScheduleController
    let locationProvider: LocationProvider
    let savedRouteStore: SavedRouteStore
    let tripProgress: TripProgressStore
    let routePreferences: RoutePreferences
    private let refreshDepartures: () -> Void
    private let reloadWidgets: (String, Bool) -> Void
    private let displayedDepartures: () -> [Departure]
    private let isActive: () -> Bool

    init(schedule: HomeScheduleController, locationProvider: LocationProvider,
         savedRouteStore: SavedRouteStore, routePreferences: RoutePreferences,
         tripProgress: TripProgressStore,
         refreshDepartures: @escaping () -> Void,
         reloadWidgets: @escaping (String, Bool) -> Void,
         displayedDepartures: @escaping () -> [Departure],
         isActive: @escaping () -> Bool) {
        self.tripProgress = tripProgress
        self.refreshDepartures = refreshDepartures
        self.reloadWidgets = reloadWidgets
        self.displayedDepartures = displayedDepartures
        self.isActive = isActive
        self.schedule = schedule
        self.locationProvider = locationProvider
        self.savedRouteStore = savedRouteStore
        self.routePreferences = routePreferences
    }

    private var scheduleStore: PATCOScheduleStore { schedule.store }
    private var isViewingToday: Bool { schedule.isViewingToday }
    private var selectedScheduleDate: Date { schedule.selectedScheduleDate }
    private var departures: [Departure] { displayedDepartures() }
    private func requestWidgetReload(reason: String, force: Bool = false) { reloadWidgets(reason, force) }

    func selectedStation(_ id: Station.ID?) -> Station? {
        scheduleStore.stations.first { $0.id == id }
    }

    func applyDefaultsIfNeeded() {
        if savedRouteStore.needsRouteSelection && originId == nil {
            isRouteExpanded = true
        }
        if originId == nil {
            originId = savedOriginId()
                ?? station(named: "Lindenwold")?.id
                ?? scheduleStore.stations.first?.id
        }
        if destinationId == nil {
            destinationId = savedDestinationId()
                ?? scheduleStore.locust?.id
                ?? scheduleStore.stations.last?.id
        }
    }

    private func applyNearestStationNow(_ location: CLLocation?, expectedRevision: Int? = nil) async {
        let stations = scheduleStore.stations
        // Planning a future day must not mutate the route based on today's location.
        guard isViewingToday else { return }
        await publishAppRouteNow()
        guard isViewingToday else { return }
        guard expectedRevision == nil || expectedRevision == sharedRouteRevision else { return }
        guard let location else {
            stationEvidence.underground = UndergroundDepartureEvidence()
            await clearExpiredStationSelectionNow()
            if let revision = sharedRouteRevision {
                await SharedStorageExecutor.run {
                    _ = SharedRouteCoordinator.checkArrival(expectedRevision: revision, location: nil, stations: stations)
                    _ = SharedRouteCoordinator.recoverReturnDirection(expectedRevision: revision, location: nil, stations: stations)
                }
            }
            currentStation = nil
            return
        }

        let nearbyStation = stationAtCurrentLocation(location)
        let station = stationEvidence.station(for: location, stations: scheduleStore.stations)
        if let nearbyStation, station == nil {
            ArrivalDiagnostics.record("Current station pending",
                detail: "\(nearbyStation.name): \(stationEvidence.precise.diagnosticDescription(for: location))")
        }
        await SharedStorageExecutor.run { SharedRouteCoordinator.observeDeparture(location: location, stations: stations) }
        // Arrival confirmation has its own uncertainty policy, independent of travel guidance.
        if await completeDestinationArrivalIfNeededNow(station: station, location: location) {
            return
        }
        if let revision = sharedRouteRevision,
           let recovered = await SharedStorageExecutor.run({ SharedRouteCoordinator.recoverReturnDirection(expectedRevision: revision,
                location: location, stations: stations) }),
           recovered.revision == revision + 1, recovered.event == .recovery {
            await publishAppRouteNow()
            routePreferences.clearTemporary()
            routePreferences.clearManualStationSelection()
            routePreferences.saveJourneyDirection(destinationId: recovered.destinationId)
            locationProvider.endJourneyTracking()
            refreshDepartures()
            ArrivalDiagnostics.record("Return direction recovered", detail: "Reliable endpoint-side travel evidence; station arrival not confirmed or announced")
            requestWidgetReload(reason: "Return direction recovered", force: true)
            return
        }
        // Keep inferred departures separate from the strict destination-arrival path above.
        let journeyOrigin = temporaryRoute?.originId ?? originId
        let inferred = stationEvidence.inferredStation(for: location, stations: scheduleStore.stations,
            origin: journeyOrigin, destination: destinationId, reliableStation: station,
            journeyActive: locationProvider.journeyTrackingDeadline.map { $0 > Date() } == true)
        if let inferred, let inferredStation = selectedStation(inferred),
               routePreferences.manuallySelectedAtStationId() == nil {
                if inferred != originId {
                    await useCurrentStationAsTemporaryOriginNow(inferred, destinationId: destinationId, automatic: true)
                    if originId == inferred {
                        ArrivalDiagnostics.record("Temporary station estimated", detail: "\(inferredStation.name): repeated underground readings; destination arrival not confirmed",
                            context: .init(component: "app.station", journeyID: tripProgress.session?.key,
                                routeRevision: sharedRouteRevision, observationTimestamp: location.timestamp,
                                confidence: .estimated, decision: .accepted))
                    }
                }
                if originId == inferred {
                    estimatedStationAt = location.timestamp
                    currentStation = inferredStation
                    nearestRouteStationName = inferredStation.name
                    return
                }
        }
        // Duplicate callbacks must not dismiss a still-fresh inferred station.
        if station == nil, let estimatedStationAt,
           (0...15).contains(Date().timeIntervalSince(estimatedStationAt)),
           location.timestamp <= estimatedStationAt,
           let origin = selectedStation(originId),
           location.distance(from: origin.location) <= LocationGuidancePolicy.stationRadiusMeters {
            return
        }
        if let station {
            lastPreciseStationAt = location.timestamp
            lastPreciseStationId = station.id
        }
        if station == nil {
            let retainSelection = isUsingTemporaryStationRoute && automaticSelectionStationId == originId
                && lastPreciseStationId == originId
                && selectedStation(originId).map {
                    TemporaryStationSelectionPolicy.shouldRetain(location: location,
                        station: $0.location, lastConfirmedAt: lastPreciseStationAt)
                } == true
            if !retainSelection { await clearExpiredStationSelectionNow() }
        }
        estimatedStationAt = nil
        guard LocationGuidancePolicy.isUsable(location, maxAge: 30) else {
            let age = Date().timeIntervalSince(location.timestamp)
            let accuracy = String(format: "%.0f", location.horizontalAccuracy)
            ArrivalDiagnostics.record("GPS station guidance rejected", detail: "Age \(Int(age)) sec; accuracy \(accuracy) m; guidance requires age 0...30 sec and valid accuracy <=150 m. Strict station presence requires age <=15 sec and accuracy <=50 m. Underground station and destination estimates are evaluated separately.",
                context: .init(component: "app.station", journeyID: tripProgress.session?.key,
                    routeRevision: sharedRouteRevision, observationTimestamp: location.timestamp,
                    decision: .rejected, rejectionReason: "Reading outside station guidance age/accuracy limits"))
            currentStation = nil
            nearestRouteStationName = nil
            return
        }
        var departedArrivalStation = false
        if let completed = completedArrivalLocation,
           location.horizontalAccuracy > 0, location.horizontalAccuracy <= 150,
           location.distance(from: completed) - location.horizontalAccuracy > LocationGuidancePolicy.stationRadiusMeters {
            completedArrivalLocation = nil
            departedArrivalStation = true
        }
        let explicitTrip = selectedStation(destinationId).map {
            PATCOLiveActivityStarter.hasCurrentTrip(to: $0.name, tripProgress: tripProgress)
        } == true
        if isViewingToday, isActive(),
           tripProgress.session?.suppressesAutomaticTracking(originId: originId, destinationId: destinationId) != true,
           originId != destinationId, originId != nil, destinationId != nil,
           JourneyTrackingPolicy.shouldBegin(atOrigin: nearbyStation?.id == originId,
               arrivalSuppressed: completedArrivalLocation != nil,
               departedArrivalStation: departedArrivalStation, explicitTrip: explicitTrip),
           (0...30).contains(Date().timeIntervalSince(location.timestamp)),
           location.horizontalAccuracy > 0, location.horizontalAccuracy <= 150 {
            locationProvider.beginJourneyTracking(stations: scheduleStore.stations)
        }
        if let station, currentStationId != station.id {
            ArrivalDiagnostics.record("Current station confirmed", detail: "\(station.name); inside station boundary, no stop required. Destination arrival is evaluated separately.",
                context: .init(component: "app.station", journeyID: tripProgress.session?.key,
                    routeRevision: sharedRouteRevision, observationTimestamp: location.timestamp,
                    confidence: .precise, decision: .accepted))
        }
        currentStation = station
        if let manuallySelectedAtStationId = routePreferences.manuallySelectedAtStationId() {
            if let selectedStation = selectedStation(manuallySelectedAtStationId),
               location.distance(from: selectedStation.location)
                <= StationTravelMode.atStationMeters + max(150, location.horizontalAccuracy) {
                currentStation = station
                nearestRouteStationName = selectedStation.name
                return
            }
            routePreferences.clearManualStationSelection()
        }

        if isUsingTemporaryStationRoute {
            if let temporaryOrigin = selectedStation(originId),
               LocationGuidancePolicy.hasLeftStation(location, station: temporaryOrigin.location) {
                await restoreRouteAfterLeavingStationNow(departureLocation: location)
            } else {
                nearestRouteStationName = selectedStation(originId)?.name
                return
            }
        }

        if let station {
            nearestRouteStationName = station.name

            if station.id == originId, let destinationId {
                routePreferences.saveJourneyDirection(destinationId: destinationId)
            } else if station.id != destinationId {
                await useCurrentStationAsTemporaryOriginNow(
                    station.id,
                    destinationId: destinationId ?? routePreferences.journeyDestinationId(),
                    automatic: true
                )
            }
            return
        }

        // Nearest-station presentation must not change direction, including after automatic arrival.
        guard let routeEndpoints = savedRouteEndpoints(),
              routeEndpoints.origin != routeEndpoints.destination else {
            nearestRouteStationName = nil
            return
        }

        let routeStations = stationsBetween(routeEndpoints.origin, routeEndpoints.destination)
        let nearest = routeStations.min {
            $0.location.distance(from: location) < $1.location.distance(from: location)
        } ?? routeEndpoints.origin
        nearestRouteStationName = nearest.name
    }

    @discardableResult
    private func completeDestinationArrivalIfNeededNow(
        station: Station? = nil,
        location: CLLocation? = nil,
        expectedDestinationId: Station.ID? = nil
    ) async -> Bool {
        guard isViewingToday,
              let location = location ?? locationProvider.currentLocation else {
            return false
        }
        let destinationId = expectedDestinationId
            ?? self.destinationId
            ?? routePreferences.journeyDestinationId()
        let session = tripProgress.session
        let expectedArrival = session?.isActive() == true
            && session?.destinationName == selectedStation(destinationId)?.name ? session?.arrival : nil
        let stations = scheduleStore.stations
        let revision = sharedRouteRevision
        guard self.destinationId == destinationId,
              let completion = await SharedStorageExecutor.run({
                JourneyArrivalController().evaluate(location: location, stations: stations,
                    station: station, destinationId: destinationId, revision: revision,
                    expectedArrival: expectedArrival, isViewingToday: true)
              }) else { return false }
        presentDestinationArrival(completion)
        return true
    }

    private func presentDestinationArrival(_ completion: JourneyArrivalController.Completion) {
        let arrivalStation = completion.station
        let returnStation = completion.returnStation
        sharedRouteRevision = completion.route.revision

        if isUsingTemporaryStationRoute {
            temporaryRoute = nil
            routePreferences.clearTemporary()
        }
        routePreferences.clearManualStationSelection()
        originId = arrivalStation.id
        locationProvider.endJourneyTracking(reloadWidgets: false)
        completedArrivalLocation = arrivalStation.location
        self.destinationId = returnStation.id
        ArrivalDiagnostics.record("Arrival completed", detail: "\(arrivalStation.name); return route to \(returnStation.name)")
        routePreferences.saveJourneyDirection(destinationId: returnStation.id)
        nearestRouteStationName = arrivalStation.name
        refreshDepartures()
        requestWidgetReload(reason: "Journey arrived; return route ready", force: true)
        Task { await PATCOLiveActivityStarter.endActivities(arrivingAt: arrivalStation.name, tripProgress: tripProgress) }
        showArrivalAnnouncement(at: arrivalStation, returningTo: returnStation, inferredArrival: completion.inferred)
    }

    private func confirmTripArrivalNow(_ departure: Departure, bluetoothJourneyKey: String? = nil) async {
        guard await TripTrackingController.confirmArrival(departure: departure, locationProvider: locationProvider,
            tripProgress: tripProgress, expectedJourneyKey: bluetoothJourneyKey) != nil else { return }
        routePreferences.clearTemporary()
        routePreferences.clearManualStationSelection()
        routePreferences.saveJourneyDirection(destinationId: departure.origin.id)
        completedArrivalLocation = departure.destination.location
        await publishAppRouteNow()
        refreshDepartures()
        requestWidgetReload(reason: bluetoothJourneyKey == nil ? "User confirmed trip arrival" : "Bluetooth destination detected", force: true)
        showArrivalAnnouncement(at: departure.destination, returningTo: departure.origin)
    }

    func showArrivalAnnouncement(at arrivalStation: Station, returningTo returnStation: Station, inferredArrival: Bool = false) {
        let announcement = ArrivalAnnouncement(
            stationName: arrivalStation.name,
            returnStationName: returnStation.name,
            inferredArrival: inferredArrival
        )
        withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
            arrivalAnnouncement = announcement
        }

        Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, arrivalAnnouncement?.id == announcement.id else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                arrivalAnnouncement = nil
            }
        }
    }

    private func savedRouteEndpoints() -> (origin: Station, destination: Station)? {
        if let savedRoute = persistedRoute.map({ (originId: $0.savedOriginId, destinationId: $0.savedDestinationId) }) ?? routePreferences.cachedRoute(),
           let savedOrigin = selectedStation(savedRoute.originId),
           let savedDestination = selectedStation(savedRoute.destinationId),
           savedOrigin != savedDestination {
            return (savedOrigin, savedDestination)
        }

        guard let currentOrigin = selectedStation(originId),
              let currentDestination = selectedStation(destinationId),
              currentOrigin != currentDestination else {
            return nil
        }

        return (currentOrigin, currentDestination)
    }

    private func stationsBetween(_ origin: Station, _ destination: Station) -> [Station] {
        guard let originIndex = scheduleStore.stations.firstIndex(of: origin),
              let destinationIndex = scheduleStore.stations.firstIndex(of: destination) else {
            return [origin, destination]
        }

        let bounds = min(originIndex, destinationIndex)...max(originIndex, destinationIndex)
        return Array(scheduleStore.stations[bounds])
    }

    private func publishAppRouteNow() async {
        await tripProgress.synchronize()
        guard isViewingToday, let originId, let destinationId else { return }
        guard let route = await SharedStorageExecutor.run({ SharedRouteCoordinator.routeForApp(defaultOriginId: originId,
                                                             defaultDestinationId: destinationId) }) else { return }
        guard isViewingToday else { return }
        persistedRoute = route
        locationProvider.reconcileSharedRoute(route, previousRevision: sharedRouteRevision)
        temporaryRoute = route.temporaryRoute
        if route.originId != originId || route.destinationId != destinationId {
            self.originId = route.originId
            self.destinationId = route.destinationId
        }
        let transition = HomeRouteTransition(previousRevision: sharedRouteRevision, route: route)
        if transition.changed {
            lastPreciseStationAt = nil
            lastPreciseStationId = nil
            automaticSelectionStationId = nil
            if let stationId = transition.completedStationId {
                completedArrivalLocation = selectedStation(stationId)?.location
                if let station = selectedStation(stationId) {
                    await tripProgress.complete(arrivingAt: station.name)
                    Task { await PATCOLiveActivityStarter.endActivities(arrivingAt: station.name, tripProgress: tripProgress) }
                }
            }
            if transition.clearsUndergroundEvidence {
                stationEvidence.underground = UndergroundDepartureEvidence()
            }
            estimatedStationAt = nil
            stationEvidence.precise = CurrentStationEvidence()
            currentStation = nil
        }
        sharedRouteRevision = route.revision
        let diagnosticSpecialSchedule = scheduleStore.specialSchedule(on: departures.first?.serviceDate ?? selectedScheduleDate)
        SharedDiagnosticState.record(.app, origin: selectedStation(route.originId),
                                     destination: selectedStation(route.destinationId), revision: route.revision,
                                     location: locationProvider.currentLocation,
                                     appliedSpecialSchedules: diagnosticSpecialSchedule.map {
                                         ["\($0.title) (\($0.serviceDate.formatted(date: .abbreviated, time: .omitted)))"]
                                     } ?? [])
        if transition.changed {
            SharedWidgetDiagnostics.record("App shared route", detail: "Revision \(route.revision): \(route.originId) to \(route.destinationId); \(route.reason)")
            requestWidgetReload(reason: "App route synchronized", force: true)
            refreshDepartures()
        }
    }

    private func selectRouteNow(originId: Station.ID?, destinationId: Station.ID?, destinationOnly: Bool = false) async {
        let previous = (self.originId, self.destinationId, temporaryRoute)
        self.originId = originId
        self.destinationId = destinationId
        if !(await routeSelectionChangedNow(saveRoute: true, destinationOnly: destinationOnly)) {
            self.originId = previous.0
            self.destinationId = previous.1
            temporaryRoute = previous.2
            refreshDepartures()
        }
    }

    func resetArrivalSuppression() { completedArrivalLocation = nil }

    private func routeSelectionChangedNow(saveRoute: Bool = false, destinationOnly: Bool = false) async -> Bool {
        if saveRoute {
            nearestStationMessage = nil
            if destinationOnly, let originalOrigin = temporaryRoute?.originId {
                originId = originalOrigin
            }
            guard await saveSelectedRouteNow() else { return false }
            savedRouteStore.finishRouteSelection()
            clearTemporaryStationRoute()
            if let destinationId, originId != destinationId {
                routePreferences.saveJourneyDirection(destinationId: destinationId)
                if let location = locationProvider.currentLocation ?? SharedCurrentLocationCache.location(),
                   let station = stationAtCurrentLocation(location) {
                    routePreferences.saveManualStationSelection(stationId: station.id)
                } else {
                    routePreferences.clearManualStationSelection()
                }
            }
        }
        await applyNearestStationNow(
            locationProvider.currentLocation ?? SharedCurrentLocationCache.location()
        )
        refreshDepartures()
        return true
    }

    var isUsingTemporaryStationRoute: Bool {
        temporaryRoute != nil
    }

    var savedStartingStationName: String {
        selectedStation(temporaryRoute?.originId)?.name ?? "saved starting location"
    }

    private func useCurrentStationAsTemporaryOriginNow(
        _ stationId: Station.ID,
        destinationId preferredDestinationId: Station.ID? = nil,
        automatic: Bool = false
    ) async {
        await publishAppRouteNow()
        guard let originId,
              let destinationId else {
            return
        }
        let temporaryDestinationId = preferredDestinationId ?? destinationId
        guard stationId != temporaryDestinationId else { return }

        if isViewingToday {
            let stations = scheduleStore.stations
            let selectionLocation = locationProvider.currentLocation
            guard let revision = sharedRouteRevision,
                  let route = await SharedStorageExecutor.run({ SharedRouteCoordinator.selectStationDepartures(
                    expectedRevision: revision, originId: stationId, destinationId: temporaryDestinationId,
                    stations: stations, selectionLocation: selectionLocation,
                    automatic: automatic) }),
                  route.revision == revision + 1, route.event == .stationSelection,
                  route.originId == stationId, route.destinationId == temporaryDestinationId else {
                refreshDepartures()
                return
            }
            sharedRouteRevision = route.revision
        }

        temporaryRoute = .init(originId: originId, destinationId: destinationId, manual: !automatic)
        automaticSelectionStationId = automatic ? stationId : nil
        self.originId = stationId
        self.destinationId = temporaryDestinationId
        routePreferences.saveTemporary(originId: stationId, destinationId: temporaryDestinationId)
        refreshDepartures()
        requestWidgetReload(reason: "Temporary station route changed", force: true)
        isRouteExpanded = false
    }

    private func restoreRouteAfterLeavingStationNow(departureLocation: CLLocation? = nil) async {
        guard let originalOriginId = temporaryRoute?.originId,
              let originalDestinationId = temporaryRoute?.destinationId else {
            return
        }

        if isViewingToday {
            let stations = scheduleStore.stations
            guard let revision = sharedRouteRevision,
                  let route = await SharedStorageExecutor.run({ SharedRouteCoordinator.restoreStationRoute(expectedRevision: revision,
                    departureLocation: departureLocation, requireDeparture: departureLocation != nil,
                    stations: stations) }),
                  route.revision == revision + 1, route.event == .stationRestored,
                  route.originId == originalOriginId, route.destinationId == originalDestinationId else {
                await publishAppRouteNow()
                return
            }
            sharedRouteRevision = route.revision
        }

        clearTemporaryStationRoute()
        originId = originalOriginId
        destinationId = originalDestinationId
        refreshDepartures()
    }

    private func clearExpiredStationSelectionNow() async {
        lastPreciseStationAt = nil
        lastPreciseStationId = nil
        estimatedStationAt = nil
        currentStation = nil
        nearestRouteStationName = nil
        stationEvidence.precise = CurrentStationEvidence()
        // Expiring a temporary selection is not evidence of physical departure or arrival.
        // Use the revision-checked restoration path to preserve saved endpoints and newer choices.
        if isViewingToday, isUsingTemporaryStationRoute {
            await restoreRouteAfterLeavingStationNow()
        }
    }

    func clearTemporaryStationRoute() {
        lastPreciseStationAt = nil
        lastPreciseStationId = nil
        automaticSelectionStationId = nil
        let hadTemporaryRoute = isUsingTemporaryStationRoute || routePreferences.temporaryRoute() != nil
        temporaryRoute = nil
        routePreferences.clearTemporary()
        if hadTemporaryRoute {
            requestWidgetReload(reason: "Temporary station route cleared", force: true)
        }
    }

    func stationAtCurrentLocation(_ location: CLLocation) -> Station? {
        LocationGuidancePolicy.detectedStation(location, stations: scheduleStore.stations)
    }

    private func saveSelectedRouteNow() async -> Bool {
        guard let originId, let destinationId, originId != destinationId else {
            return false
        }

        let previousRevision = sharedRouteRevision
        let selectionLocation = locationProvider.currentLocation ?? SharedCurrentLocationCache.location()
        let destinationLocation = selectedStation(destinationId)?.location
        guard let route = await SharedStorageExecutor.run({
            SharedRouteCoordinator.commit(originId: originId, destinationId: destinationId, manual: true,
                selectionLocation: selectionLocation, destinationLocation: destinationLocation)
        }), route.originId == originId, route.destinationId == destinationId else {
            nearestStationMessage = "Unable to save this route. Please try again."
            return false
        }
        routePreferences.clearJourneyDirection()
        routePreferences.cache(originId: originId, destinationId: destinationId)
        persistedRoute = route
        locationProvider.reconcileSharedRoute(route, previousRevision: previousRevision)
        sharedRouteRevision = route.revision
        await tripProgress.synchronize()
        Task { await PATCOLiveActivityStarter.endExpiredActivities(tripProgress: tripProgress) }
        requestWidgetReload(reason: "Saved route changed", force: true)
        return true
    }

    private func savedOriginId() -> Station.ID? {
        guard let originId = routePreferences.cachedRoute()?.originId,
              selectedStation(originId) != nil else {
            return nil
        }

        return originId
    }

    private func savedDestinationId() -> Station.ID? {
        guard let destinationId = routePreferences.cachedRoute()?.destinationId,
              selectedStation(destinationId) != nil else {
            return nil
        }

        return destinationId
    }

    private func station(named name: String) -> Station? {
        scheduleStore.stations.first { $0.name == name }
    }

    private func swapStationsNow(saveRoute: Bool = false) async {
        let oldOrigin = originId
        let previousTemporary = temporaryRoute
        originId = destinationId
        destinationId = oldOrigin
        if !(await routeSelectionChangedNow(saveRoute: saveRoute)) {
            destinationId = originId
            originId = oldOrigin
            temporaryRoute = previousTemporary
            refreshDepartures()
        }
    }
}
