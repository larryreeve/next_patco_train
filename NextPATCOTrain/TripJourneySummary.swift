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
    var hasRoutedEstimate: ((Date) -> Bool)?
    var onEditBuffer: (() -> Void)?
    var onRetryTravel: (() -> Void)?
    var nextDeparture: Departure? = nil
    var onViewNextDeparture: () -> Void = {}
    var onChangeTrain: (() -> Void)?
    var changingTracking = false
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
                let locationStatus = presentation.stationListLocationStatus(at: now)
                let upcoming = now < departure.departureDate
                let completed = didCompleteTrip || (presentation.hasTripProgress && presentation.session?.completed == true)
                let advice = presentation.travelAdvice(at: now, catchStatus: upcoming ? catchStatusAt(now) : nil)
                let routed = upcoming && hasRoutedEstimate?(now) == true
                let journey = upcoming && !completed ? journeyStrip(advice: advice, routed: routed) : nil
                VStack(alignment: .leading, spacing: 12) {
                    if waiting && !completed {
                        Label("Waiting for departure", systemImage: "clock")
                            .font(.title2.bold())
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("trip.waitingForDeparture")
                    } else if !completed, let stop = presentation.nextStop(at: now),
                              let label = presentation.nextStopSummaryLabel(at: now) {
                        Text("\(label): \(stop.station.name)")
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("trip.nextStop")
                        Text(presentation.stopCountTitle(at: now)).font(.headline)
                        if locationStatus == nil {
                            Text(label == "Next stop" ? "Based on recent location" : "Progress estimated")
                                .patcoMenuDescription()
                                .accessibilityIdentifier("trip.progress.basis")
                        }
                    }
                    if !completed, let status = locationStatus {
                        Label(status, systemImage: "location.slash")
                            .patcoMenuDescription()
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("trip.arrival.locationStatus")
                    }
                    if mismatch && !completed {
                        mismatchWarning
                    }
                    if let day = presentation.departureDayText(at: now) {
                        Text(day)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if upcoming, journey == nil {
                        detailDepartureStatus(advice, routed: routed)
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
                                    if minutes < 0 { return "\(TrainCatchStatus.formattedDuration(minutes: -minutes)) earlier than scheduled" }
                                    if minutes >= 60 { return "About \(TrainCatchStatus.formattedDuration(minutes: minutes)) later than scheduled" }
                                    return minutes == 1 ? "About 1 minute later than scheduled" : "About \(minutes) minutes later than scheduled"
                                }
                            )
                            }

                        }
                    }
                    }
                    if upcoming, !completed, let nextDeparture,
                       nextDeparture.departureDate > departure.departureDate,
                       !nextDeparture.isRemovedBySpecialSchedule {
                        Divider()
                        nextTrainComparison(nextDeparture)
                    }
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func nextTrainComparison(_ next: Departure) -> some View {
        let start = PATCOClock.timeText(next.departureDate, relativeTo: departure.departureDate)
        let end = PATCOClock.timeText(next.arrivalDate, relativeTo: departure.departureDate)
        let difference = Int((next.arrivalDate.timeIntervalSince(departure.arrivalDate) / 60).rounded())
        let comparison = difference == 0 ? "Same arrival time" :
            "Arrives \(TrainCatchStatus.formattedDuration(minutes: abs(difference))) \(difference > 0 ? "later" : "earlier")"
        return Button(action: onViewNextDeparture) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Next train", systemImage: "tram.fill").patcoMenuTitle()
                    ViewThatFits(in: .horizontal) {
                        if !dynamicTypeSize.isAccessibilitySize {
                            Text("\(start) → \(end)").fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Departs \(start)")
                            Text("Arrives \(end)")
                        }
                    }
                    .font(.subheadline.monospacedDigit())
                    Text(comparison).patcoMenuDescription()
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                PATCOMenuIndicator(symbol: "chevron.right")
            }
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Next train, departs \(start), arrives \(end). \(comparison)")
        .accessibilityHint("Opens a preview without changing tracking")
        .accessibilityIdentifier("trip.nextTrain.comparison")
    }

    private var mismatchWarning: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text("You may be on a different train.").font(.headline)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .accessibilityIdentifier("trip.mismatch.warning")
            Text("A stop was detected earlier than expected for this train.")
                .font(.subheadline)
            Text("Stop tracking this train, then select the correct departure.")
                .font(.subheadline)
            if let onChangeTrain {
                Button("Change train", action: onChangeTrain)
                    .buttonStyle(.bordered)
                    .tint(Color.patcoWine)
                    .disabled(changingTracking)
                    .accessibilityIdentifier("trip.mismatch.changeTrain")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.patcoGold.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
    }

    private var tripDirectionSummary: some View {
        Text("\(departure.directionLabel) · \(presentation.rideTimeText) ride")
            .patcoMenuDescription()
            .fixedSize(horizontal: false, vertical: true)
    }

    private func scheduledTime(isDeparture: Bool, value: String, adjustment: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            arrivalRow(title: isDeparture ? "Scheduled departure" : "Scheduled arrival",
                       value: value, emphasized: false)
            if let adjustment {
                Text(adjustment).patcoMenuDescription()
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
                .foregroundStyle(emphasized ? Color.patcoAccent : Color.patcoWine)
                .fixedSize(horizontal: true, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func detailDepartureStatus(_ advice: TripDetailPresentation.TravelAdvice, routed: Bool) -> some View {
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
            if let onRetryTravel, PATCOClock.calendar.isDateInToday(departure.departureDate) {
                Button("Update travel time", action: onRetryTravel).foregroundStyle(Color.patcoWine).frame(minHeight: 44)
            }
        case .available(let status):
            travelDetails(catchStatus: status, routed: routed)
        }
    }

    private func journeyStrip(advice: TripDetailPresentation.TravelAdvice, routed: Bool) -> AnyView? {
        guard case let .available(status) = advice,
              let deadlines = status.departureDeadlineTimes(for: departure),
              let travel = status.stationArrivalSummary(at: departure.origin.name) else { return nil }
        let walking = travel.mode == .walking
        let allowance = SharedRouteStationTime.minutes(for: departure, driving: !walking)
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            journeyStep(routed ? "Leave by" : "Aim to leave by", time: deadlines.leaveBy,
                        icon: walking ? "figure.walk" : "car.fill",
                        detail: travelText(status, walking: walking, routed: routed), emphasized: true)
                .accessibilityIdentifier("trip.leaveBy")
            journeyStep("At \(departure.origin.name) by", time: deadlines.stationBy, icon: "circle.fill",
                        detail: allowance == 0 ? "No extra time at station" : "\(allowance) min at station",
                        editStationTime: onEditBuffer)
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
                             emphasized: Bool = false, adjustment: String? = nil,
                             editStationTime: (() -> Void)? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 22, height: 26)
                .foregroundStyle(Color.patcoAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                arrivalRow(title: title, value: time, emphasized: emphasized)
                if let adjustment { Text(adjustment).font(.footnote).foregroundStyle(Color.patcoAccent) }
                if let detail, let editStationTime {
                    Button(action: editStationTime) {
                        HStack(spacing: 8) {
                            Text(detail).patcoMenuDescription()
                            Text("Edit")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.patcoWine)
                                .fixedSize()
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit time at station")
                    .accessibilityValue(detail)
                } else if let detail {
                    Text(detail).patcoMenuDescription()
                }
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
        .accessibilityElement(children: editStationTime == nil ? .combine : .contain)
    }

    private func travelText(_ status: TrainCatchStatus, walking: Bool, routed: Bool) -> String {
        let duration = "\(status.formattedTravelTime) \(walking ? "walk" : "drive")"
        if routed { return duration }
        let basis = hasRoutedEstimate == nil ? "may use straight-line distance" : "based on distance"
        return "Approx. \(duration) · \(basis)"
    }

    @ViewBuilder
    private func travelDetails(catchStatus: TrainCatchStatus, routed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let deadlines = catchStatus.departureDeadlineTimes(for: departure) {
                arrivalRow(title: routed ? "Leave by" : "Aim to leave by", value: deadlines.leaveBy, emphasized: true)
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
                    travelText(catchStatus, walking: arrivalSummary.mode == .walking, routed: routed) + allowance,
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
