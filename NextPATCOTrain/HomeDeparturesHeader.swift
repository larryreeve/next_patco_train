import SwiftUI

struct HomeDeparturesHeader: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let stationName: String?
    let futureScheduleDateLabel: String?
    let scheduleFeedLastCheckedAt: Date?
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
    let useAutomaticMode: () -> Void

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
                VStack(alignment: .leading, spacing: 2) {
                    departuresHeading

                    if scheduleFeedLastCheckedAt == nil {
                        Text("Using bundled schedule")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.patcoSurfaceText.opacity(0.52))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 2)
                    }
                }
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
                .font(.caption.weight(.semibold))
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
                if let detail = reachabilityGuidance.detail {
                    Text(detail)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.patcoSurfaceText.opacity(0.74))
                }
                if let locationTimestamp, let locationFreshness,
                   Date().timeIntervalSince(locationTimestamp) > 2 * 60 {
                    Text(locationFreshness)
                        .font(.caption2)
                        .foregroundStyle(Color.patcoSurfaceText.opacity(0.52))
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    controls
                    VStack(alignment: .leading, spacing: 2) {
                        ZStack(alignment: .leading) {
                            if currentReachabilityMode == .driving, let stationName {
                                Text("At \(stationName) at 10:00 AM\nif you leave now")
                                    .hidden().accessibilityHidden(true)
                            }
                            Text(reachabilityGuidance.title.replacingOccurrences(of: " if you leave now", with: "\nif you leave now"))
                                .accessibilityLabel(reachabilityGuidance.title)
                        }
                        details
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.patcoSurfaceText.opacity(0.74))
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 2) {
                    controls
                    Text(reachabilityGuidance.title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.patcoSurfaceText.opacity(0.74))
                        .fixedSize(horizontal: false, vertical: true)
                    details
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var departuresHeading: some View {
        Text(futureScheduleDateLabel.map { "Departures for \($0)" } ?? "Scheduled Departures")
            .font(.headline.weight(.semibold))
            .foregroundStyle(Color.patcoSurfaceText)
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
                departureActionLabel(
                    image: isRefreshInProgress ? "hourglass" : "arrow.clockwise",
                    title: "Refresh"
                )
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
            .font(.system(size: 17, weight: .semibold))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(title)
            .help(title)
    }

    private func travelModePicker(selected: StationTravelMode) -> some View {
        return Group {
            HStack(spacing: 0) {
                travelModeControl(label: "Car", image: "car.fill", mode: .driving, selected: selected)
                travelModeControl(label: "Walk", image: "figure.walk", mode: .walking, selected: selected)
            }
            .background(Color.patcoSurfaceText.opacity(0.10), in: Capsule())
        }
    }

    @ViewBuilder
    private func travelModeControl(label: String, image: String, mode: StationTravelMode, selected: StationTravelMode) -> some View {
        let manual = isManualMode
        let controlLabel = Label(label, systemImage: image)
                .font(.caption.weight(.bold))
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .foregroundStyle(mode == selected ? Color.white : Color.patcoSurfaceText.opacity(0.88))
                .background(mode == selected ? Color.patcoWine : .clear, in: Capsule())
        if mode == selected {
            Menu {
                Text(manual ? "Manually selected" : "Automatically selected")
                Button("Use Automatic", systemImage: "arrow.triangle.2.circlepath") {
                    useAutomaticMode()
                }
                Button("Use \(label) manually", systemImage: image) {
                    selectMode(mode)
                }
            } label: {
                controlLabel
            }
            .accessibilityLabel("\(label) travel mode settings")
            .accessibilityValue(manual ? "Manual" : "Automatic")
            .accessibilityAddTraits(.isSelected)
        } else {
            Button {
                selectMode(mode)
            } label: {
                controlLabel
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Use \(label.lowercased()) reachability")
        }
    }



}
