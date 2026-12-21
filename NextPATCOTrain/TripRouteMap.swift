import MapKit
import SwiftUI
import UIKit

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
    @State private var inlineDotSpacing: [Station.ID: CGFloat] = [:]
    @State private var fullScreenDotSpacing: [Station.ID: CGFloat] = [:]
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
                ScrollViewReader { scroll in
                  List {
                    PATCOBrandedSection {
                        stationMap(phone: phone, position: $camera)
                        .frame(height: 240)
                        .listRowInsets(EdgeInsets())
                        .accessibilityIdentifier("stations.map")
                        .id("stations.map")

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
                            Text(message).patcoMenuDescription()
                        }
                    }
                    PATCOBrandedSection(phone == nil ? "All stations" : "Stations by distance") {
                        ForEach(ordered) { station in
                            stationRow(station, phone: phone, scroll: scroll)
                        }
                    }
                  }
                  .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("Stations & directions")
            .modifier(PATCOBrandedTabSurface())
            .sheet(item: $selectedStationInformation) { destination in
                StationInformationSheet(destination: destination)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    PATCOCloseButton(label: "Close stations and directions") { dismiss() }
                }.patcoFlatToolbar()
            }
            .fullScreenCover(isPresented: $showsFullScreenMap) {
                NavigationStack {
                    LiveTimeline(interval: 5) { now in
                        stationMap(phone: PhoneLocationPresentation.current(locationProvider.currentLocation, now: now), position: $fullScreenCamera, fullScreen: true)
                            .accessibilityIdentifier("stations.fullScreenMap")
                    }
                    .navigationTitle("Stations")
                    .modifier(PATCOBrandedTabSurface())
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            PATCOCloseButton(label: "Close full-screen map") { showsFullScreenMap = false }
                            .accessibilityIdentifier("stations.closeFullScreenMap")
                        }.patcoFlatToolbar()
                        ToolbarItemGroup(placement: .bottomBar) {
                            Button { recenterPhone(position: $fullScreenCamera) } label: {
                                Image(systemName: "location")
                            }
                            .accessibilityLabel(locationProvider.authorizationStatus == .denied
                                ? "Open location settings" : "Recenter on your location")
                            .buttonStyle(PATCOToolbarButtonStyle())
                            .accessibilityIdentifier("stations.fullScreenRecenter")
                            Spacer()
                            Button { fitAllStations() } label: {
                                Image(systemName: "viewfinder")
                            }
                            .buttonStyle(PATCOToolbarButtonStyle())
                            .accessibilityLabel("Show all stations")
                            .help("Show all stations")
                        }.patcoFlatToolbar()
                    }
                }
            }
        }
        .tint(Color.patcoWine)
        .environment(\.colorScheme, .light)
        .presentationBackground(Color.patcoHeader)
        .onChange(of: locationProvider.currentLocation?.timestamp) { _, _ in
            if pendingPhoneRecenter {
                centerOnPhone(position: showsFullScreenMap ? $fullScreenCamera : $camera)
            }
        }
    }

    private func stationRow(_ station: Station, phone: CLLocation?, scroll: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let title = Text(station.name)
                .patcoMenuTitle()
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let url = URL(string: station.url),
               ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                Button {
                    selectedStationInformation = StationInformationDestination(station: station, url: url)
                } label: {
                    HStack(spacing: 8) {
                        title
                        PATCOMenuIndicator(symbol: "chevron.right")
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Station information for \(station.name)")
                .accessibilityHint("Opens the station guide")
                .accessibilityIdentifier("stations.information.\(station.name)")
            } else {
                title
            }
            if let phone {
                Text("\((phone.distance(from: station.location) / 1609.344).formatted(.number.precision(.fractionLength(1)))) mi straight-line distance")
                    .patcoMenuDescription()
            }
            Button {
                showStation(station, position: $camera)
                withAnimation { scroll.scrollTo("stations.map", anchor: .top) }
            } label: {
                Label("Show on map", systemImage: "mappin.and.ellipse")
                    .patcoMenuTitle()
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Show \(station.name) on map")
            ViewThatFits(in: .horizontal) {
                if !dynamicTypeSize.isAccessibilitySize {
                    HStack(spacing: 16) {
                        directionButton(station, walking: true)
                        Divider().frame(height: 22)
                        directionButton(station, walking: false)
                    }
                    .fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    directionButton(station, walking: true)
                    directionButton(station, walking: false)
                }
            }
        }
        .buttonStyle(.borderless)
    }

    private func directionButton(_ station: Station, walking: Bool) -> some View {
        Button {
            openDirections(station, walking ? .walking : .driving)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: walking ? "figure.walk" : "car")
                    .font(.system(size: 20))
                    .frame(width: 26)
                Text(walking ? "Walk" : "Drive")
                    .fixedSize(horizontal: false, vertical: true)
                PATCOMenuIndicator(symbol: "arrow.up.right.square")
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            .patcoMenuTitle()
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(walking ? "Walking directions to \(station.name)" : "Driving directions to \(station.name)")
        .accessibilityHint("Leaves this app and opens Apple Maps")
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

    private func showStation(_ station: Station, position: Binding<MapCameraPosition>) {
        pendingPhoneRecenter = false
        selectedStation = station.id
        position.wrappedValue = .region(MKCoordinateRegion(center: station.coordinate,
            span: .init(latitudeDelta: 0.008, longitudeDelta: 0.008)))
    }

    private func compactDotSpacing(in proxy: MapProxy) -> [Station.ID: CGFloat] {
        // Use screen spacing so tight stops separate naturally as either map zooms in.
        let points = stations.compactMap { station in
            proxy.convert(station.coordinate, to: .local).map { (station.id, $0) }
        }
        var result: [Station.ID: CGFloat] = [:]
        for (id, point) in points {
            var spacing: CGFloat = 44
            for (otherID, other) in points where otherID != id {
                spacing = min(spacing, hypot(point.x - other.x, point.y - other.y))
            }
            if spacing < 44 { result[id] = max(5, floor(spacing)) }
        }
        return result
    }

    private func stationMap(phone: CLLocation?, position: Binding<MapCameraPosition>, fullScreen: Bool = false) -> some View {
        MapReader { proxy in
            let dotSpacing = fullScreen ? $fullScreenDotSpacing : $inlineDotSpacing
            Map(position: position, selection: $selectedStation) {
                let track = trackCoordinates
                if track.count > 1 {
                    MapPolyline(coordinates: track)
                        .stroke(Color.white, lineWidth: 7)
                    MapPolyline(coordinates: track)
                        .stroke(Color.patcoAccent, lineWidth: 4)
                }
                ForEach(stations) { station in
                    if let spacing = dotSpacing.wrappedValue[station.id], selectedStation != station.id {
                        Annotation(station.name, coordinate: station.coordinate) {
                            Button { showStation(station, position: position) } label: {
                                let size = min(12, max(5, spacing - 1))
                                Circle()
                                    .fill(Color.patcoWine)
                                    .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                                    .frame(width: size, height: size)
                                    .frame(width: spacing, height: spacing)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(station.name)
                            .accessibilityHint("Zooms in on this station")
                        }
                        .annotationTitles(.hidden)
                        .tag(station.id)
                    } else {
                        Marker(station.name, systemImage: "tram.fill", coordinate: station.coordinate)
                            .tint(Color.patcoWine)
                            .tag(station.id)
                    }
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
                let spacing = compactDotSpacing(in: proxy)
                if dotSpacing.wrappedValue != spacing { dotSpacing.wrappedValue = spacing }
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
}

extension EnvironmentValues {
    @Entry var isExpandedTripMap = false
}

struct TripSpeedMapStyle: ViewModifier {
    @Environment(\.isExpandedTripMap) private var expanded

    func body(content: Content) -> some View {
        if expanded {
            content
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        } else {
            content
        }
    }
}

struct TripRouteMap<Speed: View>: View {
    let presentation: TripDetailPresentation
    let location: CLLocation?
    let bluetoothDetectedStations: Set<String>
    let speed: Speed
    @State private var cameraPosition: MapCameraPosition
    @State private var expandedCameraPosition: MapCameraPosition
    @State private var showsExpandedMap = false
    @State private var selectedStopID: String?
    @State private var inlineStationPoints: [String: CGPoint] = [:]
    @State private var expandedStationPoints: [String: CGPoint] = [:]
    @State private var fitsEntireRoute = false
    @ScaledMetric(relativeTo: .footnote) private var labelSize: CGFloat = 13
    @Environment(\.legibilityWeight) private var legibilityWeight

    private var stationFont: UIFont {
        .systemFont(ofSize: labelSize, weight: legibilityWeight == .bold ? .bold : .semibold)
    }
    private var departure: Departure { presentation.departure }
    private var stops: [TripDetailStop] { presentation.stops }

    init(presentation: TripDetailPresentation, location: CLLocation?, bluetoothDetectedStations: Set<String> = [],
         @ViewBuilder speed: () -> Speed) {
        self.presentation = presentation
        self.location = location
        self.bluetoothDetectedStations = bluetoothDetectedStations
        self.speed = speed()
        let routePosition = MapCameraPosition.region(Self.region(for: presentation.stops.map(\.station.coordinate)))
        _cameraPosition = State(initialValue: routePosition)
        _expandedCameraPosition = State(initialValue: routePosition)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Route map")
                    .font(.headline)
                    .foregroundStyle(Color.patcoSurfaceText)
                Spacer()
                Button(action: expandRouteMap) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.callout.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .tint(Color.patcoWine)
                .accessibilityLabel("Expand route map")
                .accessibilityIdentifier("trip.map.expand")
                if isTrackingMap {
                    Button {
                        recenterMap()
                    } label: {
                        Image(systemName: cameraPosition.positionedByUser ? "location" : "location.fill")
                            .font(.callout.weight(.semibold))
                            .frame(width: 44, height: 44)
                    }
                    .tint(Color.patcoWine)
                    .accessibilityLabel("Follow trip progress")
                    .accessibilityIdentifier("trip.follow")
                    .accessibilityValue(cameraPosition.positionedByUser ? "Paused" : "Following")
                    .help("Follow trip progress")
                }
            }

            routeMap(expandsOnTap: true)
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                LiveTimeline(interval: 5) { now in
                    if !isTrackingMap, PhoneLocationPresentation.current(location, now: now) != nil {
                        Button {
                            recenterMap()
                        } label: {
                            Label("Recenter map", systemImage: "location.circle.fill")
                                .font(.footnote.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.patcoWine)
                        .accessibilityIdentifier("trip.map.yourLocation")
                        .accessibilityHint("Shows the route and your location")
                        .help("Show route and your location")
                    }
                }
                Spacer(minLength: 12)
                speed
                    .multilineTextAlignment(.trailing)
            }
        }
        .sheet(isPresented: $showsExpandedMap) {
            NavigationStack {
                routeMap(expandsOnTap: false)
                    .overlay(alignment: .topTrailing) {
                        speed
                            .environment(\.isExpandedTripMap, true)
                            .padding(12)
                            .allowsHitTesting(false)
                    }
                    .navigationTitle("Route map")
                    .modifier(PATCOBrandedTabSurface())
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                fitsEntireRoute = true
                                selectedStopID = nil
                                let coordinates = stops.map(\.station.coordinate)
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    expandedCameraPosition = .region(Self.region(for: coordinates))
                                }
                            } label: {
                                Label("Fit route", systemImage: "viewfinder")
                            }
                            .buttonStyle(PATCOToolbarButtonStyle())
                        }.patcoFlatToolbar()
                        ToolbarItem(placement: .topBarTrailing) {
                            PATCOCloseButton(label: "Close route map") { showsExpandedMap = false }
                        }.patcoFlatToolbar()
                        if isTrackingMap {
                            ToolbarItem(placement: .topBarLeading) {
                                Button(action: recenterMap) {
                                    Label("Follow trip progress", systemImage: expandedCameraPosition.positionedByUser ? "location" : "location.fill")
                                }
                                .buttonStyle(PATCOToolbarButtonStyle())
                            }.patcoFlatToolbar()
                        }
                    }
            }
            .tint(Color.patcoWine)
            .presentationBackground(Color.patcoHeader)
            .presentationDetents([.large])
        }
    }

    private func routeMap(expandsOnTap: Bool) -> some View {
        GeometryReader { viewport in
          MapReader { proxy in
            LiveTimeline(interval: 5) { now in
                let labels = stationLabels(in: viewport.size, now: now,
                    stationPoints: expandsOnTap ? inlineStationPoints : expandedStationPoints)
                Map(position: expandsOnTap ? $cameraPosition : $expandedCameraPosition, interactionModes: [.pan, .zoom]) {
                    if let phone = PhoneLocationPresentation.current(location, now: now) {
                        MapCircle(center: phone.coordinate, radius: phone.horizontalAccuracy)
                            .foregroundStyle(Color.blue.opacity(0.12))
                        Annotation("Your location", coordinate: phone.coordinate) {
                            PhoneLocationMarker(showsLabel: false)
                        }
                        .annotationTitles(.hidden)
                    }
                    let route = routeCoordinates
                    if route.count > 1 {
                        MapPolyline(coordinates: route)
                            .stroke(Color.white, lineWidth: 7)
                        MapPolyline(coordinates: route)
                            .stroke(Color.patcoWine, lineWidth: 4)
                    }

                    ForEach(Array(stops.enumerated()), id: \.element.id) { index, stop in
                        Annotation(
                            stop.station.name,
                            coordinate: stop.station.coordinate,
                            anchor: index == 0 || index == stops.count - 1 ? .bottom : .center
                        ) {
                          Button { focusStation(stop.station) } label: {
                          Group {
                            if index == 0 {
                                Image(systemName: "circle.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color.patcoCharcoal)
                                    .frame(width: 20, height: 20)
                                    .background(bluetoothDetectedStations.contains(stop.station.name) ? Color.teal : Color.patcoGold, in: Circle())
                                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                                    .accessibilityLabel("Origin: \(stop.station.name)\(bluetoothDetectedStations.contains(stop.station.name) ? ", Bluetooth detected" : "")")
                            } else if index == stops.count - 1 {
                                Image(systemName: "flag.fill")
                                    .font(.caption.weight(.bold))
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
                                            : presentation.displayedPassedStationIds(at: now).contains(stop.station.id)
                                                ? Color.patcoWine.opacity(0.25) : Color.white
                                    )
                                    .frame(width: 13, height: 13)
                                    .overlay(
                                        Circle().stroke(
                                            Color.patcoWine,
                                            style: StrokeStyle(
                                                lineWidth: 2,
                                                dash: presentation.displayedPassedStationIds(at: now).contains(stop.station.id)
                                                    && !presentation.detectedStationIds.contains(stop.station.id)
                                                    ? [2, 2] : []))
                                    )
                                    .accessibilityLabel(
                                        "\(stop.station.name), \(bluetoothDetectedStations.contains(stop.station.name) ? "Bluetooth detected; arrival not confirmed" : presentation.detectedStationIds.contains(stop.station.id) ? "detected" : "not detected")"
                                    )
                            }
                          }
                          }
                          .buttonStyle(.plain)
                          .accessibilityIdentifier("trip.map.station.\(stop.station.id)")
                          .overlay {
                              if let label = labels[stop.station.id] {
                                  attachedStationLabel(label, endpoint: index == 0 || index == stops.count - 1)
                              }
                          }
                        }
                        .annotationTitles(.hidden)
                    }
                    if presentation.hasTripProgress, presentation.session?.isActive(at: now) == true,
                        let position = freshTrainPosition(at: now)
                    {
                        Annotation("Trip progress · \(position.title)", coordinate: position.coordinate, anchor: .bottom) {
                            VStack(spacing: 0) {
                                Image(systemName: "tram.fill")
                                    .font(.callout.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 34, height: 34)
                                    .background(Color.patcoWine, in: Circle())
                                    .overlay(Circle().stroke(.white, lineWidth: 2))
                                Rectangle()
                                    .fill(Color.patcoWine)
                                    .frame(width: 2, height: 22)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Estimated train position")
                            .accessibilityIdentifier("trip.map.trainPosition")
                        }
                        .annotationTitles(.hidden)
                    }
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .onMapCameraChange(frequency: .continuous) { _ in
                    guard expandsOnTap != showsExpandedMap else { return }
                    let points = Dictionary(uniqueKeysWithValues: stops.compactMap { stop in
                        proxy.convert(stop.station.coordinate, to: .local).map { (stop.station.id, $0) }
                    })
                    if expandsOnTap { inlineStationPoints = points }
                    else { expandedStationPoints = points }
                }
                .onTapGesture(coordinateSpace: .local) { point in
                    let nearest = stops.enumerated().compactMap { index, stop -> (String, CGFloat)? in
                        guard let projected = proxy.convert(stop.station.coordinate, to: .local) else { return nil }
                        // Only the 20-point endpoint markers are anchored at their bottom edge.
                        let centerY = projected.y - (index == 0 || index == stops.count - 1 ? 10 : 0)
                        return (stop.station.id, hypot(projected.x - point.x, centerY - point.y))
                    }.min { $0.1 < $1.1 }
                    if let nearest, nearest.1 <= 24,
                       let stop = stops.first(where: { $0.station.id == nearest.0 }) {
                        focusStation(stop.station)
                    } else if expandsOnTap {
                        expandRouteMap()
                    }
                }
                .onAppear { if expandsOnTap { updateTrackingCamera() } }
                .onChange(of: presentation.progress) { _, _ in updateTrackingCamera() }
                .onChange(of: presentation.bluetoothArrivalDates) { _, _ in updateTrackingCamera() }
                .onChange(of: presentation.session) { _, _ in updateTrackingCamera() }
                .onChange(of: location?.timestamp) { _, _ in
                    if !isTrackingMap { updateTrackingCamera() }
                }
            }
          }
        }
    }

    private struct StationLabel {
        let name: String
        let point: CGPoint
        let frame: CGRect
        let connector: CGPoint
    }

    private func attachedStationLabel(_ label: StationLabel, endpoint: Bool) -> some View {
        GeometryReader { marker in
            let anchor = CGPoint(x: marker.size.width / 2,
                                 y: endpoint ? marker.size.height : marker.size.height / 2)
            Path { path in
                path.move(to: anchor)
                path.addLine(to: CGPoint(x: anchor.x + label.connector.x - label.point.x,
                                        y: anchor.y + label.connector.y - label.point.y))
            }
            .stroke(Color.primary, lineWidth: 1)
            Text(label.name)
                .font(Font(stationFont))
                .foregroundStyle(Color(uiColor: .label))
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 4))
                .fixedSize()
                .position(x: anchor.x + label.frame.midX - label.point.x,
                          y: anchor.y + label.frame.midY - label.point.y)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func stationLabels(in size: CGSize, now: Date,
                               stationPoints: [String: CGPoint]) -> [String: StationLabel] {
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 5, dy: 5)
        let nextID = presentation.nextStop(at: now)?.station.id
        let selected = stops.first { $0.station.id == selectedStopID }
        let priorities = [selected, stops.first, stops.last, stops.first { $0.station.id == nextID }].compactMap { $0 }
        let prioritized = priorities + stops
        let priorityIDs = Set(priorities.map(\.station.id))
        let font = stationFont
        let markers = stationPoints.values.map { CGRect(x: $0.x - 10, y: $0.y - 20, width: 20, height: 28) }
        var placed: [String: StationLabel] = [:]
        var seen = Set<String>()
        for stop in prioritized {
            let id = stop.station.id
            guard seen.insert(id).inserted, let point = stationPoints[id], bounds.contains(point) else { continue }
            // As zoom separates nearby markers, restore their secondary labels.
            let important = priorityIDs.contains(id)
            if !important && stationPoints.contains(where: { otherID, other in
                otherID != id && hypot(other.x - point.x, other.y - point.y) < 44
            }) { continue }
            let name = stop.station.name
            let width = ceil((name as NSString).size(withAttributes: [.font: font]).width) + 12
            let height = ceil(font.lineHeight) + 6
            let offsets: [(CGFloat, CGFloat)] = [
                (-width / 2, 10), (13, -height / 2), (-width - 13, -height / 2), (-width / 2, -height - 22),
                (12, 10), (-width - 12, 10)
            ]
            let fallback: [(CGFloat, CGFloat)] = important
                ? [(-width / 2, -height - 46), (-width / 2, 34)] : []
            for (x, y) in offsets + fallback {
                let left = min(max(point.x + x, bounds.minX), bounds.maxX - width)
                let frame = CGRect(x: left, y: point.y + y, width: width, height: height)
                guard bounds.contains(frame),
                      !markers.contains(where: { $0.intersects(frame) }),
                      !placed.values.contains(where: { $0.frame.insetBy(dx: -3, dy: -3).intersects(frame) }) else { continue }
                let connector = CGPoint(x: min(max(point.x, frame.minX), frame.maxX),
                                        y: min(max(point.y, frame.minY), frame.maxY))
                placed[id] = StationLabel(name: name, point: point, frame: frame, connector: connector)
                break
            }
        }
        return placed
    }

    private var visibleCamera: Binding<MapCameraPosition> {
        showsExpandedMap ? $expandedCameraPosition : $cameraPosition
    }

    private func expandRouteMap() {
        expandedCameraPosition = .region(Self.region(for: stops.map(\.station.coordinate)))
        showsExpandedMap = true
    }

    private func focusStation(_ station: Station) {
        selectedStopID = station.id
        fitsEntireRoute = true
        withAnimation(.easeInOut(duration: 0.25)) {
            visibleCamera.wrappedValue = .camera(MapCamera(centerCoordinate: station.coordinate, distance: 950))
        }
    }

    private var isTrackingMap: Bool {
        presentation.hasTripProgress && presentation.session?.isActive() == true
    }

    private func freshTrainPosition(at now: Date) -> TripLocationProgress.MapPosition? {
        guard let position = presentation.displayedMapPosition(at: now), position.isFreshGPS,
              let observed = presentation.progress.positionAt,
              !presentation.bluetoothArrivalDates.values.contains(where: { $0 > observed && $0 <= now })
        else { return nil }
        return position
    }

    private var trackingStationIndices: [Int] {
        let now = Date()
        let bluetoothStops = stops.filter {
            guard let seen = presentation.bluetoothArrivalDates[$0.station.name] else { return false }
            return seen >= departure.departureDate && seen <= now
        }
        return TripMapFocus.stationIndices(
            stations: stops.map(\.station),
            completedIds: presentation.completedStationIds.union(bluetoothStops.map(\.station.id)),
            position: freshTrainPosition(at: now)?.coordinate)
    }

    private func recenterMap() {
        selectedStopID = nil
        fitsEntireRoute = false
        withAnimation(.easeInOut(duration: 0.25)) {
            updateTrackingCamera(force: true)
        }
    }

    private func updateTrackingCamera(force: Bool = false) {
        let camera = visibleCamera
        guard force || (!fitsEntireRoute && !camera.wrappedValue.positionedByUser) else { return }
        guard isTrackingMap else {
            var coordinates = stops.map(\.station.coordinate)
            if let phone = PhoneLocationPresentation.current(location) { coordinates.append(phone.coordinate) }
            camera.wrappedValue = .region(Self.region(for: coordinates))
            return
        }
        var coordinates = trackingStationIndices.map { stops[$0].station.coordinate }
        if let position = freshTrainPosition(at: Date())
        {
            coordinates.append(position.coordinate)
        }
        camera.wrappedValue = .region(Self.region(for: coordinates, tracking: true))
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
