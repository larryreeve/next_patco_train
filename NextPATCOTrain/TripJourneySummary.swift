import SwiftUI

/// Timer ticks trigger redraws; current time evaluates data arriving between ticks.
struct LiveTimeline<Content: View>: View {
    let interval: TimeInterval
    var now: () -> Date = Date.init
    @ViewBuilder var content: (Date) -> Content

    var body: some View {
        TimelineView(.periodic(from: .now, by: interval)) { _ in
            content(now())
        }
    }
}

struct TripJourneySummary: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let presentation: TripDetailPresentation
    let didCompleteTrip: Bool
    let catchStatusAt: (Date) -> TrainCatchStatus?
    var onChangeDeparture: () -> Void = {}
    private var departure: Departure { presentation.departure }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(presentation.stationPairText)
                .font(.headline.weight(.bold))
                .foregroundStyle(Color.patcoSurfaceText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            tripDirectionSummary

            Divider()

            LiveTimeline(interval: 30) { now in
                let estimate = presentation.destinationEstimate(at: now)
                let mismatch = presentation.hasDepartureMismatch(at: now)
                let upcoming = now < departure.departureDate
                let completed = didCompleteTrip || (presentation.hasTripProgress && presentation.session?.completed == true)
                VStack(alignment: .leading, spacing: 12) {
                    if mismatch {
                        Label("You may be on a different train.", systemImage: "exclamationmark.triangle")
                            .font(.subheadline.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Button(action: onChangeDeparture) {
                            Label("Change departure", systemImage: "arrow.left.arrow.right")
                        }
                        .accessibilityIdentifier("trip.changeDeparture")
                    }
                    if let day = presentation.departureDayText(at: now) {
                        Text(day)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if upcoming {
                        detailDepartureStatus(at: now)
                    }
                    let timesLayout =
                        dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                    if completed {
                        Label("Arrived at \(departure.destination.name)", systemImage: "checkmark.circle.fill")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Color.patcoAccent)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                    timesLayout {
                        if upcoming {
                            scheduledTime(title: "Departure", value: presentation.departureTimeText,
                                          adjustment: presentation.adjustedFromText)
                            if !dynamicTypeSize.isAccessibilitySize {
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 16))
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 26)
                                    .accessibilityHidden(true)
                            }
                            scheduledTime(title: "Arrival", value: presentation.arrivalTimeText)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                            arrivalSummary(
                                title: estimate == nil ? "Scheduled arrival" : "Estimated arrival",
                                value: estimate.map { PATCOClock.timeText($0.date, relativeTo: departure.departureDate) }
                                    ?? presentation.arrivalTimeText,
                                scheduledText: estimate == nil ? nil : presentation.arrivalTimeText,
                                adjustmentText: mismatch ? nil : estimate.map {
                                    let delay = $0.delayText(scheduled: departure.arrivalDate)
                                    return delay == "On time" ? "Matches scheduled arrival" : delay
                                        .replacingOccurrences(of: " min late", with: " min later than scheduled")
                                        .replacingOccurrences(of: " min early", with: " min earlier than scheduled")
                                }
                            )
                            if let status = presentation.stationListLocationStatus(at: now) {
                                Label(status, systemImage: "location.slash")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("trip.arrival.locationStatus")
                            }
                            }

                        }
                    }
                    }
                }
            }
        }
        .padding(.vertical, 8)
    }

    private var tripDirectionSummary: some View {
        Text("\(departure.directionLabel) · Selected train: \(presentation.rideTimeText)")
            .font(.subheadline)
            .foregroundStyle(Color.patcoSurfaceText.opacity(0.7))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func scheduledTime(title: String, value: String, adjustment: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Scheduled \(title)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color.patcoSurfaceText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let adjustment {
                Text(adjustment).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("trip.schedule.\(title.lowercased())")
    }

    private func arrivalSummary(
        title: String,
        value: String,
        scheduledText: String? = nil,
        adjustmentText: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            arrivalRow(title: title, value: value, emphasized: true)
                .accessibilityIdentifier(scheduledText == nil ? "trip.arrival.scheduled" : "trip.arrival.estimated")
            if let scheduledText {
                arrivalRow(title: "Scheduled arrival", value: scheduledText, emphasized: false)
                    .accessibilityLabel("Selected train scheduled arrival: \(scheduledText)")
                    .accessibilityIdentifier("trip.arrival.scheduled")
            }

            if let adjustmentText {
                Label(adjustmentText, systemImage: "clock")
                    .font(.body)
                    .foregroundStyle(Color.patcoSurfaceText)
                    .labelStyle(.titleAndIcon)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func arrivalRow(title: String, value: String, emphasized: Bool) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 16))
        return layout {
            Text(title)
                .font(.body)
                .foregroundStyle(Color.patcoSurfaceText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(value)
                .font(.title3.weight(emphasized ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(emphasized ? Color.patcoAccent : Color.patcoSurfaceText)
                .fixedSize(horizontal: true, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func detailDepartureStatus(at date: Date) -> some View {
        let status = date < departure.departureDate ? catchStatusAt(date) : nil
        switch presentation.travelAdvice(at: date, catchStatus: status) {
        case .hidden:
            EmptyView()
        case .unavailable:
            Label("Travel estimate unavailable", systemImage: "location.slash")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .available(let status):
            travelDetails(catchStatus: status)
        }
    }

    @ViewBuilder
    private func travelDetails(catchStatus: TrainCatchStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let deadlines = catchStatus.departureDeadlineTimes(for: departure) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Leave by")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(deadlines.leaveBy)
                        .font(.title.weight(.bold))
                        .foregroundStyle(Color.patcoAccent)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Label(catchStatus.title, systemImage: catchStatus.systemImage)
                    .font(.headline)
                    .foregroundStyle(catchStatus.foregroundColor)
            }

            if let arrivalSummary = catchStatus.stationArrivalSummary(at: departure.origin.name) {
                Label(
                    "\(catchStatus.travelMinutes)-minute \(arrivalSummary.mode == .walking ? "walk" : "drive") to \(departure.origin.name)",
                    systemImage: arrivalSummary.mode == .walking ? "figure.walk" : "car.fill"
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let deadlines = catchStatus.departureDeadlineTimes(for: departure) {
                (Text("At the station by ") + Text(deadlines.stationBy).bold())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(Color.patcoSurfaceText)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("trip.leaveBy")
        .padding(.bottom, 12)
    }

}
