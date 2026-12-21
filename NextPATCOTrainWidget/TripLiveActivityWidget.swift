import ActivityKit
import CoreLocation
import MapKit
import SwiftUI
import WidgetKit
import AppIntents

private func scheduledTime(_ date: Date, relativeTo other: Date, since update: Date) -> String {
    let calendar = PATCOClock.calendar
    let time = PATCOClock.timeText(date, relativeTo: other)
    guard !calendar.isDate(date, inSameDayAs: update) else { return time }
    let day = PATCOClock.formattedTime(date, format: "EEE", timeZone: calendar.timeZone)
    return "\(day) \(time)"
}

struct PATCOTripLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PATCOTripActivityAttributes.self) { context in
            PATCOTripLiveActivityView(context: context)
                .activityBackgroundTint(Color.patcoLiveActivityBackground)
                .activitySystemActionForegroundColor(Color.patcoGold)
                .widgetURL(context.attributes.deepLinkURL)
        } dynamicIsland: { context in
            let event = ScheduledEvent(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.attributes.originName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                        Text("Dep. \(scheduledTime(context.state.departureDate, relativeTo: context.state.arrivalDate, since: context.state.lastUpdated))")
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .font(.headline.monospacedDigit().weight(.bold))
                            .foregroundStyle(.white)
                    }
                }

                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(context.attributes.destinationName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                        Text("Arr. \(scheduledTime(context.state.arrivalDate, relativeTo: context.state.departureDate, since: context.state.lastUpdated))")
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .font(.headline.monospacedDigit().weight(.bold))
                            .foregroundStyle(.white)
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    if context.isStale && ScheduledTripExpiration.hasExpired(arrivalDate: context.state.arrivalDate) {
                        Text("Scheduled trip ended")
                            .font(.caption)
                    } else {
                        ScheduledDepartureCountdownView(
                            startDate: context.state.lastUpdated,
                            departureDate: context.state.departureDate,
                            isStale: context.isStale,
                            compact: true
                        )
                    }
                }
            } compactLeading: {
                if event.ended {
                    Text("Ended")
                } else {
                    Text(event.arrival ? "Arrives" : "Departs")
                        .font(.caption2.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .foregroundStyle(Color.patcoGold)
                        .accessibilityLabel(event.label)
                }
            } compactTrailing: {
                if !event.ended {
                    Text(event.time)
                        .font(.caption2.monospacedDigit().bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            } minimal: {
                if event.ended {
                    Text("Ended").font(.caption2).minimumScaleFactor(0.7)
                } else {
                    VStack(spacing: 0) {
                        Text(event.arrival ? "Arrives" : "Departs")
                        Text(event.shortTime).monospacedDigit()
                    }
                    .font(.system(size: 9, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(Color.patcoGold)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(event.label), \(event.time)")
                }
            }
            .widgetURL(context.attributes.deepLinkURL)
        }
    }

    private struct ScheduledEvent {
        let ended: Bool
        let arrival: Bool
        let time: String
        let shortTime: String
        var label: String { arrival ? "Scheduled arrival" : "Scheduled departure" }

        init(_ context: ActivityViewContext<PATCOTripActivityAttributes>) {
            let state = context.state
            ended = context.isStale && ScheduledTripExpiration.hasExpired(arrivalDate: state.arrivalDate)
            // Evaluate only when ActivityKit renders. This selects a timetable event, not trip progress.
            arrival = ScheduledDeparturePresentation.hasDeparted(
                departureDate: state.departureDate, isStale: context.isStale)
            let date = arrival ? state.arrivalDate : state.departureDate
            let other = arrival ? state.departureDate : state.arrivalDate
            time = scheduledTime(date, relativeTo: other, since: state.lastUpdated)
            let format = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "h a"
            let zone = PATCOClock.calendar.timeZone
            let period = format.contains("a") ? PATCOClock.formattedTime(date, format: "a", timeZone: zone).prefix(1).lowercased() : ""
            shortTime = PATCOClock.formattedTime(date, format: format.contains("a") ? "h:mm" : "HH:mm",
                                                timeZone: zone) + period + PATCOClock.timeZoneSuffix(date)
        }
    }
}

struct PATCOTripLiveActivityView: View {
    let context: ActivityViewContext<PATCOTripActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Next PATCO Train")
                        .font(.caption.bold())
                        .foregroundStyle(Color.patcoGold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                    Text(context.attributes.routeTitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Spacer()

                Image(systemName: "tram.fill")
                    .font(.title3)
                    .foregroundStyle(Color.patcoGold)
            }

            HStack(alignment: .firstTextBaseline) {
                primaryScheduleBlock

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text("Scheduled Arrival")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.58))
                    Text(scheduledTime(context.state.arrivalDate, relativeTo: context.state.departureDate, since: context.state.lastUpdated))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .font(.title3.monospacedDigit().weight(.bold))
                        .foregroundStyle(.white)
                }
            }

            if context.isStale && ScheduledTripExpiration.hasExpired(arrivalDate: context.state.arrivalDate) {
                Text("Scheduled trip ended")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.72))
            } else {
                ScheduledDepartureCountdownView(
                    startDate: context.state.lastUpdated,
                    departureDate: context.state.departureDate,
                    isStale: context.isStale
                )
            }
        }
        .padding()
    }

    private var primaryScheduleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Scheduled Departure")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.58))
            Text(scheduledTime(context.state.departureDate, relativeTo: context.state.arrivalDate, since: context.state.lastUpdated))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .font(.title3.monospacedDigit().weight(.bold))
                .foregroundStyle(.white)
        }
    }

}
