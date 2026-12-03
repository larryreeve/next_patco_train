import MapKit
import SwiftUI

private struct PhoneLocationMarker: View {
    var showsLabel = true
    var body: some View {
        ZStack {
            Circle()
                .fill(Color.blue.opacity(0.20))
                .frame(width: 30, height: 30)
            Circle()
                .fill(Color.blue)
                .frame(width: 18, height: 18)
                .overlay(Circle().stroke(.white, lineWidth: 3))
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
        }
            .overlay(alignment: .top) {
                if showsLabel {
                Text("Your location")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(red: 0.0, green: 0.28, blue: 0.65), in: RoundedRectangle(cornerRadius: 7))
                    .fixedSize()
                    .offset(y: -32)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Your phone location")
    }
}

struct NearbyStationsView: View {
    let stations: [Station]
    let locationProvider: LocationProvider
    let requestLocation: () -> Void
    let openDirections: (Station, StationTravelMode) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var camera: MapCameraPosition = .automatic
    @State private var renderedInlineRect: MKMapRect?
    @State private var selectedStation: String?
    @State private var selectedStationInformation: StationInformationDestination?
    @State private var showsFullScreenMap = false
    @State private var fullScreenCamera: MapCameraPosition = .automatic
    @State private var initialCameraDistance: Double?
    @State private var initialFullScreenCameraDistance: Double?
    @State private var pendingPhoneRecenter = false

    private var trackCoordinates: [CLLocationCoordinate2D] {
        guard let first = stations.first, let last = stations.last else { return [] }
        return PATCOTrackGeometry.bundled?.route(from: first.location, to: last.location) ?? []
    }

    var body: some View {
        NavigationStack {
            LiveTimeline(interval: 5) { now in
                let phone = PhoneLocationPresentation.current(locationProvider.currentLocation, now: now)
                let ordered = PhoneLocationPresentation.orderedStations(stations, location: phone, now: now)
                List {
                    Section {
                        stationMap(phone: phone, position: $camera)
                        .frame(height: 240)
                        .listRowInsets(EdgeInsets())
                        .accessibilityIdentifier("stations.map")

                        let locationLayout = dynamicTypeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                            : AnyLayout(HStackLayout())
                        locationLayout {
                            Label(phone == nil ? "Phone location unavailable" : "Your location",
                                  systemImage: phone == nil ? "location.slash" : "location.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(phone == nil ? Color.secondary : Color.patcoSurfaceText)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                            Button { recenterPhone(position: $camera) } label: {
                                Image(systemName: "location")
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(locationProvider.authorizationStatus == .denied
                                ? "Open location settings" : "Recenter on your location")
                            .accessibilityIdentifier("stations.recenter")
                            .help("Recenter on your location")
                            Button {
                                guard let renderedInlineRect else { return }
                                fullScreenCamera = .rect(renderedInlineRect)
                                initialFullScreenCameraDistance = nil
                                showsFullScreenMap = true
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("stations.expandMap")
                            .disabled(renderedInlineRect == nil)
                            .accessibilityLabel("Expand map")
                            .help("Expand map")
                            }
                            .font(.system(size: 22))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        if phone == nil, let message = locationProvider.errorMessage {
                            Text(message).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Section(phone == nil ? "All stations" : "Stations by distance") {
                        ForEach(ordered) { station in
                            VStack(alignment: .leading, spacing: 4) {
                              HStack(spacing: 8) {
                                Button {
                                    selectedStation = station.id
                                    camera = .region(MKCoordinateRegion(center: station.coordinate,
                                        span: .init(latitudeDelta: 0.008, longitudeDelta: 0.008)))
                                } label: {
                                    Text(station.name)
                                        .font(.headline)
                                        .foregroundStyle(Color.patcoSurfaceText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Show \(station.name) on map")
                                Spacer(minLength: 8)
                                if let url = URL(string: station.url),
                                   ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                                    Button {
                                        selectedStationInformation = StationInformationDestination(
                                            stationName: station.name, url: url)
                                    } label: {
                                        Image(systemName: "chevron.right")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Station information for \(station.name)")
                                    .accessibilityHint("Opens the PATCO station page")
                                    .accessibilityIdentifier("stations.information.\(station.name)")
                                }
                              }
                                if let phone {
                                    Text("\((phone.distance(from: station.location) / 1609.344).formatted(.number.precision(.fractionLength(1)))) mi straight-line distance")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                HStack(spacing: 16) {
                                    Button { openDirections(station, .walking) } label: {
                                        HStack {
                                            Label("Walk", systemImage: "figure.walk")
                                            Image(systemName: "arrow.up.right.square")
                                                .accessibilityHidden(true)
                                        }
                                            .frame(minHeight: 44)
                                    }
                                    .accessibilityLabel("Walking directions to \(station.name)")
                                    .accessibilityHint("Leaves this app and opens Apple Maps")
                                    Divider()
                                        .frame(height: 22)
                                    Button { openDirections(station, .driving) } label: {
                                        HStack {
                                            Label("Drive", systemImage: "car")
                                            Image(systemName: "arrow.up.right.square")
                                                .accessibilityHidden(true)
                                        }
                                            .frame(minHeight: 44)
                                    }
                                    .accessibilityLabel("Driving directions to \(station.name)")
                                    .accessibilityHint("Leaves this app and opens Apple Maps")
                                }
                                .font(.subheadline.weight(.medium))
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Stations & directions")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $selectedStationInformation) { destination in
                StationInformationSheet(destination: destination)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fullScreenCover(isPresented: $showsFullScreenMap) {
                NavigationStack {
                    LiveTimeline(interval: 5) { now in
                        stationMap(phone: PhoneLocationPresentation.current(locationProvider.currentLocation, now: now), position: $fullScreenCamera, fullScreen: true)
                            .accessibilityIdentifier("stations.fullScreenMap")
                    }
                    .navigationTitle("Stations")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button { showsFullScreenMap = false } label: {
                                Image(systemName: "xmark")
                            }
                            .accessibilityLabel("Close full-screen map")
                            .accessibilityIdentifier("stations.closeFullScreenMap")
                        }
                        ToolbarItemGroup(placement: .bottomBar) {
                            Button { recenterPhone(position: $fullScreenCamera) } label: {
                                Image(systemName: "location")
                            }
                            .accessibilityLabel(locationProvider.authorizationStatus == .denied
                                ? "Open location settings" : "Recenter on your location")
                            .accessibilityIdentifier("stations.fullScreenRecenter")
                            Spacer()
                            Button { fitAllStations() } label: {
                                Image(systemName: "viewfinder")
                            }
                            .accessibilityLabel("Show all stations")
                            .help("Show all stations")
                        }
                    }
                }
            }
        }
        .tint(Color.patcoWine)
        .environment(\.colorScheme, .light)
        .onChange(of: locationProvider.currentLocation?.timestamp) { _, _ in
            if pendingPhoneRecenter {
                centerOnPhone(position: showsFullScreenMap ? $fullScreenCamera : $camera)
            }
        }
    }

    private func recenterPhone(position: Binding<MapCameraPosition>) {
        pendingPhoneRecenter = true
        centerOnPhone(position: position)
        requestLocation()
    }

    private func centerOnPhone(position: Binding<MapCameraPosition>) {
        guard let phone = PhoneLocationPresentation.current(locationProvider.currentLocation, now: Date()),
              let distance = showsFullScreenMap ? initialFullScreenCameraDistance : initialCameraDistance
        else { return }
        selectedStation = nil
        pendingPhoneRecenter = false
        position.wrappedValue = .camera(MapCamera(centerCoordinate: phone.coordinate,
            distance: distance, heading: 0, pitch: 0))
    }

    private func fitAllStations() {
        guard let first = stations.first else { return }
        let latitudes = stations.map { $0.coordinate.latitude }
        let longitudes = stations.map { $0.coordinate.longitude }
        let south = latitudes.min() ?? first.coordinate.latitude
        let north = latitudes.max() ?? first.coordinate.latitude
        let west = longitudes.min() ?? first.coordinate.longitude
        let east = longitudes.max() ?? first.coordinate.longitude
        selectedStation = nil
        fullScreenCamera = .region(MKCoordinateRegion(
            center: .init(latitude: (south + north) / 2, longitude: (west + east) / 2),
            span: .init(latitudeDelta: max(0.02, (north - south) * 1.4),
                        longitudeDelta: max(0.02, (east - west) * 1.4))))
    }

    private func stationMap(phone: CLLocation?, position: Binding<MapCameraPosition>, fullScreen: Bool = false) -> some View {
        Map(position: position, selection: $selectedStation) {
            if trackCoordinates.count > 1 {
                MapPolyline(coordinates: trackCoordinates)
                    .stroke(Color.patcoAccent, lineWidth: 4)
            }
            ForEach(stations) { station in
                Marker(station.name, systemImage: "tram.fill", coordinate: station.coordinate)
                    .tint(Color.patcoWine)
                    .tag(station.id)
            }
            if let phone {
                MapCircle(center: phone.coordinate, radius: phone.horizontalAccuracy)
                    .foregroundStyle(Color.blue.opacity(0.12))
                Annotation("Your location", coordinate: phone.coordinate) {
                    PhoneLocationMarker()
                }
                .annotationTitles(.hidden)
            }
        }
        .onMapCameraChange(frequency: .continuous) { context in
            // Retain the first rendered zoom, not a later user pan or pinch.
            if fullScreen {
                if initialFullScreenCameraDistance == nil {
                    initialFullScreenCameraDistance = context.camera.distance
                }
            } else {
                renderedInlineRect = context.rect
                if initialCameraDistance == nil {
                    initialCameraDistance = context.camera.distance
                }
            }
            if pendingPhoneRecenter { centerOnPhone(position: position) }
        }
    }
}

struct TripRouteMap<Speed: View>: View {
    let presentation: TripDetailPresentation
    let location: CLLocation?
    let bluetoothDetectedStations: Set<String>
    let speed: Speed
    @State private var cameraPosition: MapCameraPosition
    private var departure: Departure { presentation.departure }
    private var stops: [TripDetailStop] { presentation.stops }

    init(presentation: TripDetailPresentation, location: CLLocation?, bluetoothDetectedStations: Set<String> = [],
         @ViewBuilder speed: () -> Speed) {
        self.presentation = presentation
        self.location = location
        self.bluetoothDetectedStations = bluetoothDetectedStations
        self.speed = speed()
        _cameraPosition = State(initialValue: .region(Self.region(for: presentation.stops.map(\.station.coordinate))))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Route map")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(Color.patcoSurfaceText)
                Spacer()
                if isTrackingMap {
                    Button {
                        recenterMap()
                    } label: {
                        Image(systemName: cameraPosition.positionedByUser ? "location" : "location.fill")
                            .frame(width: 44, height: 44)
                    }
                    .tint(Color.patcoWine)
                    .accessibilityLabel("Follow trip progress")
                    .accessibilityIdentifier("trip.follow")
                    .accessibilityValue(cameraPosition.positionedByUser ? "Paused" : "Following")
                    .help("Follow trip progress")
                }
            }

            LiveTimeline(interval: 5) { now in
                Map(position: $cameraPosition, interactionModes: [.pan, .zoom]) {
                    if let phone = PhoneLocationPresentation.current(location, now: now) {
                        MapCircle(center: phone.coordinate, radius: phone.horizontalAccuracy)
                            .foregroundStyle(Color.blue.opacity(0.12))
                        Annotation("Your location", coordinate: phone.coordinate) {
                            PhoneLocationMarker(showsLabel: false)
                        }
                        .annotationTitles(.hidden)
                    }
                    if routeCoordinates.count > 1 {
                        MapPolyline(coordinates: routeCoordinates)
                            .stroke(Color.patcoWine, lineWidth: 4)
                    }

                    ForEach(Array(stops.enumerated()), id: \.element.id) { index, stop in
                        Annotation(
                            isTrackingMap && trackingStationIndices.contains(index)
                                ? stop.station.name
                                : index == 0 ? "Start" : index == stops.count - 1 ? "Destination" : "",
                            coordinate: stop.station.coordinate,
                            anchor: index == 0 || index == stops.count - 1 ? .bottom : .center
                        ) {
                            if index == 0 {
                                Image(systemName: "circle.fill")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Color.patcoCharcoal)
                                    .frame(width: 20, height: 20)
                                    .background(bluetoothDetectedStations.contains(stop.station.name) ? Color.teal : Color.patcoGold, in: Circle())
                                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                                    .accessibilityLabel("Origin: \(stop.station.name)\(bluetoothDetectedStations.contains(stop.station.name) ? ", Bluetooth detected" : "")")
                            } else if index == stops.count - 1 {
                                Image(systemName: "flag.fill")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 20, height: 20)
                                    .background(bluetoothDetectedStations.contains(stop.station.name) ? Color.teal : Color.patcoWine, in: Circle())
                                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                                    .accessibilityLabel("Destination: \(stop.station.name)\(bluetoothDetectedStations.contains(stop.station.name) ? ", Bluetooth detected; arrival not confirmed" : "")")
                            } else {
                                Circle()
                                    .fill(
                                        bluetoothDetectedStations.contains(stop.station.name) ? Color.teal : presentation.detectedStationIds.contains(stop.station.id)
                                            ? Color.patcoWine
                                            : presentation.completedStationIds.contains(stop.station.id)
                                                ? Color.patcoWine.opacity(0.25) : Color.white
                                    )
                                    .frame(width: isTrackingMap ? 12 : 7, height: isTrackingMap ? 12 : 7)
                                    .overlay(
                                        Circle().stroke(
                                            Color.patcoWine,
                                            style: StrokeStyle(
                                                lineWidth: 1.5,
                                                dash: presentation.completedStationIds.contains(stop.station.id)
                                                    && !presentation.detectedStationIds.contains(stop.station.id)
                                                    ? [2, 2] : []))
                                    )
                                    .accessibilityLabel(
                                        "\(stop.station.name), \(bluetoothDetectedStations.contains(stop.station.name) ? "Bluetooth detected; arrival not confirmed" : presentation.detectedStationIds.contains(stop.station.id) ? "detected" : presentation.completedStationIds.contains(stop.station.id) ? "passed, inferred from route position" : "not detected")"
                                    )
                            }
                        }
                    }
                    if presentation.hasTripProgress, presentation.session?.isActive(at: now) == true,
                        let position = presentation.displayedMapPosition(at: now)
                    {
                        Annotation("Trip progress · \(position.title)", coordinate: position.coordinate, anchor: .bottom) {
                            VStack(spacing: 0) {
                                Image(systemName: "tram.fill")
                                    .font(.callout.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 34, height: 34)
                                    .background(position.isFreshGPS ? Color.patcoWine : Color.gray, in: Circle())
                                    .overlay(Circle().stroke(.white, lineWidth: 2))
                                Rectangle()
                                    .fill(position.isFreshGPS ? Color.patcoWine : Color.gray)
                                    .frame(width: 2, height: 22)
                            }
                        }
                        .annotationTitles(.hidden)
                    }
                }
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .onAppear { updateTrackingCamera() }
                .onChange(of: presentation.progress) { _, _ in updateTrackingCamera() }
                .onChange(of: presentation.session) { _, _ in updateTrackingCamera() }
                .onChange(of: location?.timestamp) { _, _ in
                    if !isTrackingMap { updateTrackingCamera() }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                LiveTimeline(interval: 5) { now in
                    if PhoneLocationPresentation.current(location, now: now) != nil {
                        Button {
                            recenterMap()
                        } label: {
                            Label("Recenter map", systemImage: "location.circle.fill")
                                .font(.caption)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.blue)
                        .accessibilityIdentifier("trip.map.yourLocation")
                        .accessibilityHint(isTrackingMap ? "Restores the trip progress view" : "Shows the route and your location")
                        .help(isTrackingMap ? "Follow trip progress" : "Show route and your location")
                    }
                }
                Spacer(minLength: 12)
                speed
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    private var isTrackingMap: Bool {
        presentation.hasTripProgress && presentation.session?.isActive() == true
    }

    private var trackingStationIndices: [Int] {
        TripMapFocus.stationIndices(
            stations: stops.map(\.station), completedIds: presentation.completedStationIds,
            position: presentation.displayedMapPosition()?.coordinate)
    }

    private func recenterMap() {
        withAnimation(.easeInOut(duration: 0.25)) {
            updateTrackingCamera(force: true)
        }
    }

    private func updateTrackingCamera(force: Bool = false) {
        guard force || !cameraPosition.positionedByUser else { return }
        guard isTrackingMap else {
            var coordinates = stops.map(\.station.coordinate)
            if let phone = PhoneLocationPresentation.current(location) { coordinates.append(phone.coordinate) }
            cameraPosition = .region(Self.region(for: coordinates))
            return
        }
        var coordinates = trackingStationIndices.map { stops[$0].station.coordinate }
        if let position = presentation.displayedMapPosition()
        {
            coordinates.append(position.coordinate)
        }
        cameraPosition = .region(Self.region(for: coordinates, tracking: true))
    }

    private var routeCoordinates: [CLLocationCoordinate2D] {
        let track =
            PATCOTrackGeometry.bundled?.route(from: departure.origin.location, to: departure.destination.location) ?? []
        return track.isEmpty ? stops.map(\.station.coordinate) : track
    }

    private static func region(for coordinates: [CLLocationCoordinate2D], tracking: Bool = false) -> MKCoordinateRegion
    {
        guard let first = coordinates.first else {
            return MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: 39.928, longitude: -75.055),
                span: MKCoordinateSpan(latitudeDelta: 0.32, longitudeDelta: 0.42)
            )
        }

        let latitudes = coordinates.map(\.latitude)
        let longitudes = coordinates.map(\.longitude)
        let minLatitude = latitudes.min() ?? first.latitude
        let maxLatitude = latitudes.max() ?? first.latitude
        let minLongitude = longitudes.min() ?? first.longitude
        let maxLongitude = longitudes.max() ?? first.longitude
        let latitudeDelta = max(tracking ? 0.006 : 0.025, (maxLatitude - minLatitude) * 1.65)
        let longitudeDelta = max(tracking ? 0.008 : 0.025, (maxLongitude - minLongitude) * 1.65)

        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(
                latitude: (minLatitude + maxLatitude) / 2,
                longitude: (minLongitude + maxLongitude) / 2
            ),
            span: MKCoordinateSpan(latitudeDelta: latitudeDelta, longitudeDelta: longitudeDelta)
        )
    }
}
