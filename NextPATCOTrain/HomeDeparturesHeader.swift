import SwiftUI

struct HomeDeparturesHeader: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let stationName: String?
    let isExampleRoute: Bool
    let futureScheduleDateLabel: String?
    let currentReachabilityMode: StationTravelMode?
    let reachabilityGuidance: (title: String, detail: String?, systemImage: String)?
    let allowsTravelGuidance: Bool
    let isUsingTemporaryStationRoute: Bool
    let isAtDepartureStation: Bool
    let locationTimestamp: Date?
    let locationFreshness: String?
    let isRefreshInProgress: Bool
    let canOpenDirections: Bool
    let isManualMode: Bool
    let openDirections: () -> Void
    let refresh: () -> Void
    let selectMode: (StationTravelMode) -> Void

    private var showsTravelGuidance: Bool {
        allowsTravelGuidance && currentReachabilityMode != nil && reachabilityGuidance != nil
            && !isUsingTemporaryStationRoute && !isAtDepartureStation
    }

    var body: some View {
        return VStack(alignment: .leading, spacing: 6) {
            let headerLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
            headerLayout {
                departuresHeading
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 2) }
                departureActions
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    @ViewBuilder
    var travelGuidance: some View {
        if allowsTravelGuidance, isAtDepartureStation, let stationName {
            Label("You’re at \(stationName) station", systemImage: "checkmark.circle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color(red: 0.05, green: 0.38, blue: 0.20))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("departures.atStation")
        } else if showsTravelGuidance, let currentReachabilityMode, let reachabilityGuidance {
            let controls = HStack(spacing: 4) {
                travelModePicker(selected: currentReachabilityMode)
                directionsButton
            }
            let details = Group {
                if reachabilityGuidance.title == "Drive time unavailable" {
                    Button("Retry", action: refresh)
                        .font(.callout.bold()).foregroundStyle(Color.patcoWine)
                        .disabled(isRefreshInProgress)
                }
                if let detail = reachabilityGuidance.detail {
                    Text(detail)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.patcoSurfaceText.opacity(0.86))
                }
                if let locationTimestamp, let locationFreshness,
                   Date().timeIntervalSince(locationTimestamp) > 2 * 60 {
                    Text(locationFreshness)
                        .patcoMenuDescription()
                        .foregroundStyle(Color.patcoSurfaceText.opacity(0.72))
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    controls
                    VStack(alignment: .leading, spacing: 2) {
                        ZStack(alignment: .leading) {
                            if let stationName {
                                Text("Leave now · Arrive at\n\(stationName.replacingOccurrences(of: " and ", with: " & ")) at 10:00 AM")
                                    .hidden().accessibilityHidden(true)
                            }
                            Text(reachabilityGuidance.title.replacingOccurrences(of: "Leave now · Arrive at ", with: "Leave now · Arrive at\n"))
                                .accessibilityLabel(reachabilityGuidance.title)
                        }
                        details
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.86))
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 2) {
                    controls
                    Text(reachabilityGuidance.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.patcoSurfaceText.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                    details
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var departuresHeading: some View {
        let heading = futureScheduleDateLabel.map { "Departures for \($0)" } ?? "Scheduled Departures"
        return Text(isExampleRoute ? "\(heading) · Example route" : heading)
            .font(.headline.weight(.semibold))
            .foregroundStyle(Color.patcoCharcoal)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("departures.heading")
    }

    private var departureActions: some View {
        HStack(spacing: 2) {
            if !showsTravelGuidance { directionsButton }
            Button {
                refresh()
            } label: {
                PATCORefreshIcon(busy: isRefreshInProgress)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .help("Refresh departures")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.patcoSurfaceText.opacity(0.58))
            .disabled(isRefreshInProgress)
            .accessibilityLabel("Refresh departures")
            .accessibilityIdentifier("departures.refresh")
        }
    }

    private var directionsButton: some View {
        Button(action: openDirections) {
            departureActionLabel(image: "map.fill", title: "Directions to station")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.patcoSurfaceText.opacity(0.58))
        .disabled(!canOpenDirections)
        .accessibilityLabel("Open directions to the departure station")
        .accessibilityIdentifier("departures.stationDirections")
    }

    private func departureActionLabel(image: String, title: String) -> some View {
        Image(systemName: image)
            .font(.callout.weight(.semibold))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(title)
            .help(title)
    }

    private func travelModePicker(selected: StationTravelMode) -> some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            modeButton("Car", active: selected == .driving, symbol: "car.fill") { selectMode(.driving) }
            modeButton("Walk", active: selected == .walking, symbol: "figure.walk") { selectMode(.walking) }
        }
        .background(Color.patcoSurfaceText.opacity(stacked ? 0 : 0.10), in: Capsule())
    }

    private func modeButton(_ title: String, active: Bool, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(title)
            }
                .font(.footnote.weight(active ? .semibold : .medium))
                .padding(.horizontal, 12)
                .frame(minWidth: 78, minHeight: 44)
                .foregroundStyle(active ? Color.white : Color.patcoCharcoal)
                .background(active ? Color.patcoWine : Color.patcoSurfaceText.opacity(dynamicTypeSize.isAccessibilitySize ? 0.10 : 0), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityValue(active ? (isManualMode ? "Manual" : "Automatic") : "")
    }
}
