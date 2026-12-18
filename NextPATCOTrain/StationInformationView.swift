import SwiftUI
import MapKit
import SafariServices

struct BrowserURL: Identifiable {
    let url: URL

    var id: String {
        url.absoluteString
    }
}

struct StationInformationDestination: Identifiable {
    let station: Station
    let url: URL
    var stationName: String { station.name }

    var id: String {
        "\(stationName)|\(url.absoluteString)"
    }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let viewController = SFSafariViewController(url: url)
        viewController.dismissButtonStyle = .close
        viewController.isModalInPresentation = true
        return viewController
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

// Local summaries of ridepatco.org/stations, keyed by PATCO stop code.
private struct StationGuide {
    let address: String
    let overview: String
    var parkingMap: String? = nil
    var free: String? = nil
    var preferred: String? = nil
    var meters = false
    var connections: String? = nil
    var nearby: String? = nil
    var escalator = true

    static let guides: [String: StationGuide] = [
        "1": .init(address: "901 N. Berlin Road, Lindenwold, NJ 08021",
                   overview: "PATCO’s New Jersey terminus has a Lost & Found office and connections to Atlantic City.",
                   parkingMap: "lindenwold_lg.gif", free: "1, 3, 4, 5", preferred: "2", connections: "NJ TRANSIT Atlantic City Line and buses"),
        "2": .init(address: "2 Burnt Mill Road, Voorhees, NJ",
                   overview: "Ashland serves the surrounding Voorhees neighborhoods. Solar canopies over the parking lots help power PATCO trains.",
                   parkingMap: "ashland_lg.gif", free: "N3", preferred: "S1", meters: true),
        "3": .init(address: "200 Tindale Avenue, Cherry Hill, NJ 08003",
                   overview: "This park-and-ride just off I-295 has a FREEDOM Card Service Center.",
                   parkingMap: "woodcrest_station_lg.gif", free: "1A, 1B, 2A, 2B, 7A, 7B, 8A, 8B", preferred: "3, 4, 5A, 5B, 6A, 6B"),
        "4": .init(address: "Kings Highway West & Washington Avenue, Haddonfield, NJ",
                   overview: "Walk from the station to shops and restaurants in historic downtown Haddonfield.",
                   parkingMap: "haddonfield_station_lg.gif", free: "S3", preferred: "N1, N2, N3, S1, S2", meters: true, nearby: "Haddy dinosaur statue and Indian King Tavern"),
        "5": .init(address: "100 Stoy Avenue, Haddon Township, NJ",
                   overview: "Westmont serves Haddon Township’s residential neighborhoods, shops and restaurants.",
                   parkingMap: "westmont_lg.gif", free: "N2, N3, S1, S2, S3", preferred: "N1", meters: true),
        "6": .init(address: "100 Lees Avenue, Collingswood, NJ",
                   overview: "Downtown Collingswood’s shops and restaurants are a short walk from the station.",
                   parkingMap: "collingswood_lg.gif", meters: true, nearby: "Seasonal Saturday farmers market and Second Saturday arts events"),
        "7": .init(address: "106 Ferry Avenue, Camden, NJ",
                   overview: "Ferry Avenue serves the border of Camden and Collingswood and offers park-and-ride access.",
                   parkingMap: "ferryave_lg.gif", free: "1, 3, 4", preferred: "2"),
        "8": .init(address: "100 South Broadway, Camden, NJ",
                   overview: "Transfer at the Walter Rand Transportation Center in downtown Camden.",
                   connections: "NJ TRANSIT River LINE and buses", nearby: "Cooper University Hospital, Rutgers–Camden, Walt Whitman House and Camden waterfront"),
        "9": .init(address: "Market Street & North 5th Street, Camden, NJ",
                   overview: "City Hall serves Camden’s government offices and the Hall of Justice for jury duty.",
                   nearby: "Ben Franklin Bridge, Rutgers–Camden and Camden waterfront", escalator: false),
        "10": .init(address: "7th & Race Streets, Philadelphia, PA",
                    overview: "Originally a Bridge Line station in 1936, Franklin Square reopened in 2025 near Chinatown.",
                    nearby: "Franklin Square Park, Independence Mall, National Constitution Center and Race Street Pier"),
        "11": .init(address: "8th & Market Streets, Philadelphia, PA",
                    overview: "A Center City transfer point for subway, bus and Regional Rail services.",
                    connections: "SEPTA Market–Frankford Line (L), Broad–Ridge Spur (B3), buses and Regional Rail at Jefferson Station",
                    nearby: "Reading Terminal Market, Pennsylvania Convention Center, Fashion District and Old City"),
        "12": .init(address: "9th & Locust Streets, Philadelphia, PA",
                    overview: "This Center City stop serves the surrounding hospital district.",
                    nearby: "Thomas Jefferson University Hospital, Wills Eye Hospital, Pennsylvania Hospital and Walnut Street Theatre", escalator: false),
        "13": .init(address: "12th & Locust Streets, Philadelphia, PA",
                    overview: "Walk to theaters and restaurants in Center City’s arts district.",
                    connections: "SEPTA Broad Street Line (B)", nearby: "Avenue of the Arts"),
        "14": .init(address: "15th & Locust Streets, Philadelphia, PA",
                    overview: "PATCO’s Philadelphia terminus serves the Center City business district.",
                    connections: "SEPTA Broad Street Line (B)", nearby: "Rittenhouse Square, Avenue of the Arts and shopping on Walnut and Chestnut streets")
    ]
}

private struct StationDetails: View {
    let destination: StationInformationDestination
    @State private var expanded = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private var station: Station { destination.station }
    private var guide: StationGuide? { StationGuide.guides[station.code] }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 660 && !typeSize.isAccessibilitySize
            ScrollView {
                let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                                  : AnyLayout(VStackLayout(spacing: 14))
                layout {
                    location(wide: wide)
                    if let guide {
                        information(guide)
                    }
                }
                .padding(16)
            }
        }
        .background(PATCOHomeBackground())
        .fullScreenCover(isPresented: $expanded) {
            NavigationStack {
                map(interactive: true)
                    .navigationTitle(station.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            PATCOCloseButton(label: "Close map") { expanded = false }
                        }
                    }
            }
        }
    }

    private func map(interactive: Bool) -> some View {
        let region = MKCoordinateRegion(center: station.coordinate, latitudinalMeters: 650, longitudinalMeters: 650)
        return Map(initialPosition: .region(region), interactionModes: interactive ? .all : []) {
            Marker(station.name, systemImage: "tram.fill", coordinate: station.coordinate)
                .tint(Color.patcoWine)
        }
    }

    private func location(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { expanded = true } label: {
                map(interactive: false)
                    .allowsHitTesting(false)
                    .frame(height: wide ? 315 : 176)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .foregroundStyle(Color.patcoWine)
                            .padding(10).background(.white, in: Circle()).padding(8)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Expand station map")
            if let guide {
                Text(guide.address).patcoMenuTitle().textSelection(.enabled)
            }
            Button("Get directions") {
                let item = MKMapItem(placemark: MKPlacemark(coordinate: station.coordinate))
                item.name = "\(station.name) Station"
                item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
            }
            .buttonStyle(PATCOPrimaryButtonStyle())
            Link(destination: destination.url) {
                Label("View station on RidePATCO.org", systemImage: "arrow.up.right.square")
                    .patcoMenuTitle().frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).patcoBrandedPanel()
    }

    private func information(_ guide: StationGuide) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            section("Station overview", "tram.fill") { Text(guide.overview) }
            section("Accessibility & amenities", "figure.roll") {
                Label("Elevator", systemImage: "arrow.up.arrow.down")
                if guide.escalator { Label("Escalator", systemImage: "stairs") }
                Label("Bike racks", systemImage: "bicycle")
                Text("Check PATCO for current elevator service.").font(.footnote)
            }
            if let connections = guide.connections {
                section("Transit connections", "bus.fill") { Text(connections) }
            }
            parking(guide)
            if let nearby = guide.nearby {
                section("Nearby", "mappin.and.ellipse") { Text(nearby) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).patcoBrandedPanel()
    }

    private func parking(_ guide: StationGuide) -> some View {
        section("Parking", "parkingsign.circle.fill") {
            if let map = guide.parkingMap {
                VStack(alignment: .leading, spacing: 12) {
                    if let free = guide.free {
                        parkingType("Free parking", lots: free)
                    } else {
                        parkingType("Free parking", detail: "Available in the station lots.")
                    }
                    if station.code == "2" {
                        Text("Check posted signs in lot N1 for rates.")
                    }
                    if let preferred = guide.preferred {
                        parkingType("Preferred parking", lots: preferred,
                                    detail: "$1 to enter from 5 to 10 AM. FREEDOM Card only. Free after 10 AM.")
                    }
                    if guide.meters {
                        parkingType("Metered parking", detail: "25¢ per 2 hours. Quarters only. Pay at all times.")
                    }
                    Text("Parking limit: 24 hours").fontWeight(.medium)
                }
                Divider()
                if let url = URL(string: "https://www.ridepatco.org/images/" + map) {
                    Link(destination: url) {
                        Label("View official parking map", systemImage: "arrow.up.right.square")
                            .patcoMenuTitle().frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                }
            } else {
                Text("No PATCO parking available.")
            }
        }
    }

    private func parkingType(_ title: String, lots: String? = nil, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(.semibold).foregroundStyle(Color.patcoCharcoal)
            if let detail { Text(detail) }
            if let lots {
                Text(lots.contains(",") ? "Lots \(lots)" : "Lot \(lots)")
                    .font(.footnote)
            }
        }
    }

    private func section<Content: View>(_ title: String, _ icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).patcoMenuTitle().accessibilityAddTraits(.isHeader)
            content().patcoMenuDescription()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.white, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct StationInformationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var browser: BrowserURL?

    let destination: StationInformationDestination

    var body: some View {
        NavigationStack {
            StationDetails(destination: destination)
                .navigationBarTitleDisplayMode(.inline)
                .navigationTitle("\(destination.stationName) Station")
                .modifier(PATCOBrandedTabSurface())
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            browser = BrowserURL(url: destination.url)
                        } label: {
                            Image(systemName: "safari")
                        }
                        .buttonStyle(PATCOToolbarButtonStyle())
                        .accessibilityLabel("View official station page")

                        PATCOCloseButton(label: "Close station information") { dismiss() }
                    }.patcoFlatToolbar()
                }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard ["https", "http"].contains(url.scheme?.lowercased() ?? "") else {
                return .systemAction
            }
            browser = BrowserURL(url: url)
            return .handled
        })
        .sheet(item: $browser) { page in
            SafariView(url: page.url)
                .ignoresSafeArea()
                .interactiveDismissDisabled()
                .presentationDragIndicator(.hidden)
        }
        .environment(\.colorScheme, .light)
        .presentationBackground(Color.patcoHeader)
        .interactiveDismissDisabled()
        .presentationDragIndicator(.hidden)
    }
}
