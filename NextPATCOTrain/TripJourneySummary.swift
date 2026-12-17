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
    var nextDeparture: Departure? = nil
    var onViewNextDeparture: () -> Void = {}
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
                let waiting = presentation.isWaitingForDeparture(at: now)
                let estimate = waiting ? nil : presentation.destinationEstimate(at: now)
                let mismatch = presentation.hasDepartureMismatch(at: now)
                let upcoming = now < departure.departureDate
                let completed = didCompleteTrip || (presentation.hasTripProgress && presentation.session?.completed == true)
                let advice = presentation.travelAdvice(at: now, catchStatus: upcoming ? catchStatusAt(now) : nil)
                let journey = upcoming && !completed ? journeyStrip(advice: advice) : nil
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
                    if waiting && !completed {
                        Label("Waiting for departure", systemImage: "clock")
                            .font(.subheadline.weight(.semibold))
                            .accessibilityIdentifier("trip.waitingForDeparture")
                    }
                    if upcoming, journey == nil {
                        detailDepartureStatus(advice)
                    }
                    if completed {
                        Label("Arrived at \(departure.destination.name)", systemImage: "checkmark.circle.fill")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Color.patcoAccent)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let journey {
                        journey
                    } else {
                    if upcoming {
                        Divider()
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        if upcoming || waiting {
                            scheduledTime(isDeparture: true, value: presentation.departureTimeText,
                                          adjustment: presentation.adjustedFromText)
                            scheduledTime(isDeparture: false, value: presentation.arrivalTimeText)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                            arrivalSummary(
                                title: estimate == nil ? "Scheduled arrival" : "Estimated arrival at \(departure.destination.name)",
                                value: estimate.map { PATCOClock.timeText($0.date, relativeTo: departure.departureDate) }
                                    ?? presentation.arrivalTimeText,
                                scheduledText: estimate == nil ? nil : presentation.arrivalTimeText,
                                adjustmentText: mismatch ? nil : estimate.map {
                                    let minutes = $0.delayMinutes(scheduled: departure.arrivalDate)
                                    if minutes == 0 { return "On time" }
                                    if minutes < 0 { return "\(-minutes) min earlier than scheduled" }
                                    return minutes == 1 ? "About 1 minute later than scheduled" : "About \(minutes) minutes later than scheduled"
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
                    if upcoming, !completed, let nextDeparture,
                       nextDeparture.departureDate > departure.departureDate,
                       !nextDeparture.isRemovedBySpecialSchedule {
                        Divider()
                        Button(action: onViewNextDeparture) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Label("Next train", systemImage: "tram.fill")
                                        .font(.subheadline.weight(.semibold))
                                    Text("\(PATCOClock.timeText(nextDeparture.departureDate, relativeTo: departure.departureDate)) → \(PATCOClock.timeText(nextDeparture.arrivalDate, relativeTo: departure.departureDate))")
                                        .font(.subheadline.monospacedDigit())
                                let difference = Int((nextDeparture.arrivalDate.timeIntervalSince(departure.arrivalDate) / 60).rounded())
                                Text(difference == 0 ? "Same arrival time" : "Arrives \(abs(difference)) min \(difference > 0 ? "later" : "earlier")")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("trip.nextTrain.comparison")
                    }
                }
            }
        }
        .padding(.vertical, 8)
    }

    private var tripDirectionSummary: some View {
        Text("\(departure.directionLabel) · \(presentation.rideTimeText) ride")
            .font(.subheadline)
            .foregroundStyle(Color.patcoSurfaceText.opacity(0.7))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func scheduledTime(isDeparture: Bool, value: String, adjustment: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            arrivalRow(title: isDeparture ? "Scheduled departure" : "Scheduled arrival",
                       value: value, emphasized: false)
            if let adjustment {
                Text(adjustment).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("trip.schedule.\(isDeparture ? "departure" : "arrival")")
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
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(emphasized ? Color.patcoAccent : Color.patcoSurfaceText)
                .fixedSize(horizontal: true, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func detailDepartureStatus(_ advice: TripDetailPresentation.TravelAdvice) -> some View {
        switch advice {
        case .hidden:
            EmptyView()
        case .unavailable:
            let mode = SharedReachabilityModeStore.savedMode(originId: departure.origin.id, at: Date())
            Label(mode?.stationTimeUnavailable ?? "Time to station unavailable", systemImage: "location.slash")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .available(let status):
            travelDetails(catchStatus: status)
        }
    }

    private func journeyStrip(advice: TripDetailPresentation.TravelAdvice) -> AnyView? {
        guard case let .available(status) = advice,
              let deadlines = status.departureDeadlineTimes(for: departure),
              let travel = status.stationArrivalSummary(at: departure.origin.name) else { return nil }
        let walking = travel.mode == .walking
        let allowance = SharedRouteStationTime.minutes(for: departure, driving: !walking)
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            journeyStep("Leave by", time: deadlines.leaveBy,
                        icon: walking ? "figure.walk" : "car.fill",
                        detail: "\(status.travelMinutes) min \(walking ? "walk" : "drive")", emphasized: true)
                .accessibilityIdentifier("trip.leaveBy")
            journeyStep("At \(departure.origin.name) by", time: deadlines.stationBy, icon: "circle.fill",
                        detail: allowance == 0 ? "No extra time at station" : "\(allowance) min at station")
                .accessibilityIdentifier("trip.stationArrivalDeadline")
            journeyStep("Scheduled departure", time: presentation.departureTimeText,
                        icon: "tram.fill", detail: "\(presentation.rideTimeText) ride",
                        adjustment: presentation.adjustedFromText)
                .accessibilityIdentifier("trip.schedule.departure")
            journeyStep("Scheduled arrival", time: presentation.arrivalTimeText, icon: "flag.fill")
                .accessibilityIdentifier("trip.schedule.arrival")
        })
    }

    private func journeyStep(_ title: String, time: String, icon: String, detail: String? = nil,
                             emphasized: Bool = false, adjustment: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 22, height: 26)
                .foregroundStyle(Color.patcoAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                arrivalRow(title: title, value: time, emphasized: emphasized)
                if let adjustment { Text(adjustment).font(.caption).foregroundStyle(Color.patcoAccent) }
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.bottom, detail == nil ? 0 : 12)
        }
        .background(alignment: .leading) {
            if detail != nil {
                Rectangle().fill(Color.patcoAccent.opacity(0.35))
                    .frame(width: 1)
                    .padding(.leading, 10.5)
                    .padding(.top, 25)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func travelDetails(catchStatus: TrainCatchStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let deadlines = catchStatus.departureDeadlineTimes(for: departure) {
                arrivalRow(title: "Leave by", value: deadlines.leaveBy, emphasized: true)
                arrivalRow(title: "At \(departure.origin.name) by", value: deadlines.stationBy, emphasized: false)
                    .accessibilityIdentifier("trip.stationArrivalDeadline")
            } else {
                Label(catchStatus.title, systemImage: catchStatus.systemImage)
                    .font(.headline)
                    .foregroundStyle(catchStatus.foregroundColor)
            }

            if let arrivalSummary = catchStatus.stationArrivalSummary(at: departure.origin.name) {
                let minutes = SharedRouteStationTime.minutes(for: departure, driving: arrivalSummary.mode == .driving)
                let allowance = catchStatus.departureDeadlineTimes(for: departure) == nil ? "" :
                    (minutes == 0 ? " · No extra time at station" : " · \(minutes) min at station")
                Label(
                    "\(catchStatus.travelMinutes) min \(arrivalSummary.mode == .walking ? "walk" : "drive")\(allowance)",
                    systemImage: arrivalSummary.mode == .walking ? "figure.walk" : "car.fill"
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
                .frame(maxWidth: .infinity, alignment: .leading)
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
