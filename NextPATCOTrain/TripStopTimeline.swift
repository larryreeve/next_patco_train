import SwiftUI

struct TripStopTimeline<DestinationAction: View>: View {
    let presentation: TripDetailPresentation
    let lineStations: [Station]
    var bluetoothDetectedStations: Set<String> = []
    let onOpenStationInformation: (StationInformationDestination) -> Void
    @ViewBuilder var destinationAction: () -> DestinationAction

    @State private var initialStationID: Station.ID?
    @State private var showsEarlierStops = false

    var body: some View {
        LiveTimeline(interval: 30) { now in
            VStack(alignment: .leading, spacing: 12) {
                stopsHeading(at: now)

                Text("Scheduled times are for the train you selected.")
                    .patcoMenuDescription()
                    .fixedSize(horizontal: false, vertical: true)

                let estimate = presentation.destinationEstimate(at: now)
                let passed = presentation.displayedPassedStationIds(at: now)
                let rows = presentation.timelineStations(on: lineStations)
                VStack(alignment: .leading, spacing: 0) {
                    let start = showsEarlierStops ? 0 : rows.firstIndex { $0.station.id == initialStationID } ?? 0
                    if start > 0 {
                        Button("Show earlier stations (\(start))") { showsEarlierStops = true }
                            .foregroundStyle(Color.patcoWine)
                            .frame(minHeight: 44)
                    }
                    ForEach(rows.dropFirst(start)) { row in
                        let station = row.station
                        let isDestination = station.id == presentation.departure.destination.id
                        let wasPassed = passed.contains(station.id)
                        let detected = presentation.detectedStationIds.contains(station.id)
                        let bluetoothDetected = bluetoothDetectedStations.contains(station.name)
                        StopTimelineRow(
                            station: station,
                            isSkipped: row.scheduledStop == nil,
                            observedDepartureText: row.scheduledStop.flatMap {
                                presentation.observedDepartureText(for: $0) ?? presentation.bluetoothPassageText(for: $0)
                            },
                            timeText: row.scheduledStop.map { presentation.timeText(for: $0, isFinalStop: isDestination) },
                            estimatedArrivalText: wasPassed || presentation.bluetoothArrivalDates[station.name] != nil
                                ? nil
                                : row.scheduledStop.flatMap { presentation.estimatedArrivalText(for: $0, estimate: estimate, at: now) },
                            isLast: row.id == rows.last?.id,
                            isDestination: isDestination,
                            isDetected: detected,
                            isInferredPassed: wasPassed && !detected && !bluetoothDetected,
                            isBluetoothDetected: bluetoothDetected,
                            onOpenStationInformation: { url in
                                onOpenStationInformation(
                                    StationInformationDestination(
                                        station: station,
                                        url: url
                                    ))
                            }
                        )
                        if isDestination {
                            destinationAction()
                                .padding(.leading, 46)
                        }
                    }
                }
                .onAppear {
                    // Pin the opening row once; progress updates must not shift a scrolling list.
                    guard initialStationID == nil else { return }
                    let prior = presentation.stops.prefix { $0.id != presentation.nextStop(at: now)?.id }
                    let observed = prior.last { presentation.detectedStationIds.contains($0.station.id) }
                    let anchor = presentation.nextStop(at: now) == nil ? nil : observed ?? prior.last
                    initialStationID = anchor?.station.id ?? rows.first?.station.id
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 18)
                .background(Color.patcoRow, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
    private func stopsHeading(at now: Date) -> some View {
        Text(presentation.nextStop(at: now) == nil ? presentation.stopCountTitle(at: now) : "Stops")
            .font(.headline.bold())
            .foregroundStyle(Color.patcoSurfaceText)
    }
}

private struct StopTimelineRow: View {
    let station: Station
    let isSkipped: Bool
    let observedDepartureText: String?
    let timeText: String?
    let estimatedArrivalText: String?
    let isLast: Bool
    let isDestination: Bool
    let isDetected: Bool
    let isInferredPassed: Bool
    let isBluetoothDetected: Bool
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
        .accessibilityIdentifier("trip.stop.\(station.id)")
    }

    private var rowContent: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                Group {
                    if isSkipped {
                        Image(systemName: "xmark.circle")
                            .font(.system(size: 22))
                            .foregroundStyle(Color.patcoSurfaceText.opacity(0.65))
                    } else if isBluetoothDetected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(.teal)
                            .accessibilityIdentifier("trip.stop.bluetooth.\(station.id)")
                    } else if isDetected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(Color.patcoAccent)
                    } else if isInferredPassed {
                        Circle()
                            .fill(Color.patcoSurfaceText.opacity(0.45))
                    } else {
                        Circle()
                            .fill(Color.patcoRow)
                            .overlay(Circle().strokeBorder(Color.patcoAccent, lineWidth: 2))
                    }
                }
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(isSkipped)
                    .accessibilityLabel(
                        isDetected
                            ? "Passed, confirmed by location"
                            : isBluetoothDetected ? "Bluetooth signal detected near station; arrival not confirmed"
                            : isInferredPassed ? "Passed, inferred from trip progress" : "Station not yet detected")

            }

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(station.name)
                        .strikethrough(isSkipped)
                        .font(.title3.weight(isDestination ? .bold : .semibold))
                        .foregroundStyle(Color.patcoSurfaceText.opacity(!isSkipped && (isDetected || isInferredPassed) ? 0.65 : 1))
                        .fixedSize(horizontal: false, vertical: true)

                    if let estimatedArrivalText {
                        Text(estimatedArrivalText)
                            .patcoMenuDescription(color: .patcoWine)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if isInferredPassed && !isSkipped && observedDepartureText == nil {
                        Text("Passed (estimated)")
                            .patcoMenuDescription()
                    }
                    if let observedDepartureText {
                        Text(observedDepartureText)
                            .patcoMenuDescription().monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if isSkipped {
                        Text("Train does not stop")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Color.patcoSurfaceText.opacity(0.75))
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let timeText {
                        Text("Scheduled \(isDestination ? "arrival" : "departure") \(timeText)")
                            .patcoMenuDescription().monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if isDestination {
                        Text("Destination")
                            .font(.footnote.weight(.bold))
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(Color.patcoAccent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.patcoGold.opacity(0.28), in: Capsule())
                    }
                }

                Spacer(minLength: 8)

                if stationURL != nil {
                    PATCOMenuIndicator(symbol: "chevron.right")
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
        guard let url = URL(string: station.url),
            let scheme = url.scheme?.lowercased(),
            scheme == "https" || scheme == "http"
        else {
            return nil
        }
        return url
    }
}
