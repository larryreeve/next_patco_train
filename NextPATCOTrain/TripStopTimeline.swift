import SwiftUI

struct TripStopTimeline<DestinationAction: View>: View {
    let presentation: TripDetailPresentation
    var bluetoothDetectedStations: Set<String> = []
    let onOpenStationInformation: (StationInformationDestination) -> Void
    @ViewBuilder var destinationAction: () -> DestinationAction

    var body: some View {
        LiveTimeline(interval: 30) { now in
            VStack(alignment: .leading, spacing: 12) {
                Text(presentation.stopCountTitle(at: now))
                    .font(.headline.weight(.bold))
                    .foregroundStyle(Color.patcoSurfaceText)

                if let status = presentation.stationListLocationStatus(at: now) {
                    Label(status, systemImage: "location.slash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("trip.stops.locationStatus")
                }

                let estimate = presentation.destinationEstimate(at: now)
                let passed = presentation.displayedPassedStationIds(at: now)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(presentation.scheduledStops.enumerated()), id: \.element.id) { index, stop in
                        StopTimelineRow(
                            stop: stop,
                            observedDepartureText: presentation.observedDepartureText(for: stop),
                            timeText: presentation.timeText(
                                for: stop, isFinalStop: index == presentation.scheduledStops.count - 1),
                            estimatedArrivalText: passed.contains(stop.station.id)
                                ? nil
                                : presentation.estimatedArrivalText(for: stop, estimate: estimate, at: now),
                            isLast: index == presentation.scheduledStops.count - 1,
                            isDestination: index == presentation.scheduledStops.count - 1,
                            isDetected: presentation.detectedStationIds.contains(stop.station.id),
                            isBluetoothDetected: bluetoothDetectedStations.contains(stop.station.name),
                            isInferred: passed.contains(stop.station.id)
                                && !presentation.detectedStationIds.contains(stop.station.id),
                            onOpenStationInformation: { url in
                                onOpenStationInformation(
                                    StationInformationDestination(
                                        stationName: stop.station.name,
                                        url: url
                                    ))
                            }
                        )
                        if index == presentation.scheduledStops.count - 1 {
                            destinationAction()
                                .padding(.leading, 46)
                        }
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 18)
                .background(Color.patcoRow, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

private struct StopTimelineRow: View {
    let stop: TripDetailStop
    let observedDepartureText: String?
    let timeText: String
    let estimatedArrivalText: String?
    let isLast: Bool
    let isDestination: Bool
    let isDetected: Bool
    let isBluetoothDetected: Bool
    let isInferred: Bool
    let onOpenStationInformation: (URL) -> Void

    var body: some View {
        Group {
            if let stationURL {
                Button {
                    onOpenStationInformation(stationURL)
                } label: {
                    rowContent
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens station information")
            } else {
                rowContent
            }
        }
        .accessibilityIdentifier(isInferred ? "trip.stop.inferred.\(stop.station.id)" : "trip.stop.\(stop.station.id)")
    }

    private var rowContent: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                Group {
                    if isBluetoothDetected && !isDetected {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 18))
                            .foregroundStyle(.teal)
                    } else if isDetected || isInferred {
                        Image(systemName: isDetected ? "checkmark.circle.fill" : "checkmark.circle")
                            .font(.system(size: 22))
                            .foregroundStyle(Color.patcoAccent)
                    } else {
                        Circle()
                            .fill(Color.patcoRow)
                            .overlay(Circle().strokeBorder(Color.patcoAccent, lineWidth: 2))
                    }
                }
                    .frame(width: 22, height: 22)
                    .accessibilityLabel(
                        isDetected
                            ? "Passed, confirmed by location"
                            : isBluetoothDetected ? "Bluetooth signal detected near station; arrival not confirmed"
                            : isInferred ? "Estimated passed" : "Station not yet detected")

            }

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(stop.station.name)
                        .font(.title3.weight(isDestination ? .bold : .semibold))
                        .foregroundStyle(Color.patcoSurfaceText.opacity((isDetected || isInferred) ? 0.65 : 1))
                        .fixedSize(horizontal: false, vertical: true)

                    if isBluetoothDetected {
                        Text("Bluetooth detected")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.teal)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("trip.stop.bluetooth.\(stop.station.id)")
                    }

                    if let estimatedArrivalText {
                        Text(estimatedArrivalText)
                            .font(.caption)
                            .foregroundStyle(Color.patcoAccent)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let observedDepartureText {
                        Text(observedDepartureText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.patcoSurfaceText)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Text("Selected train: \(isDestination ? "arrival" : "departure") \(timeText)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color.patcoSurfaceText.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)

                    if isDestination {
                        Text("Destination")
                            .font(.caption2.weight(.bold))
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(Color.patcoAccent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.patcoGold.opacity(0.28), in: Capsule())
                    }
                }

                Spacer(minLength: 8)

                if stationURL != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.patcoSurfaceText.opacity(0.5))
                        .accessibilityHidden(true)
                }
            }
            .padding(.bottom, isLast ? 0 : 22)
            .overlay(alignment: .bottom) {
                if !isLast {
                    Divider()
                        .padding(.leading, 4)
                }
            }
        }
        .background(alignment: .topLeading) {
            if !isLast {
                GeometryReader { geometry in
                    Rectangle()
                        .fill(Color.patcoAccent)
                        .frame(width: 3, height: max(0, geometry.size.height - 22))
                        .offset(x: 9.5, y: 22)
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, isDestination ? 10 : 0)
        .background(
            isDestination ? Color.patcoGold.opacity(0.12) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var stationURL: URL? {
        guard let url = URL(string: stop.station.url),
            let scheme = url.scheme?.lowercased(),
            scheme == "https" || scheme == "http"
        else {
            return nil
        }
        return url
    }
}
