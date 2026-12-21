import ActivityKit
import CoreLocation
import MapKit
import SwiftUI
import WidgetKit
import AppIntents

private enum HomeWidgetPalette {
    static let panel = Color(red: 227/255, green: 219/255, blue: 205/255, opacity: 0.97)
    static let control = Color(red: 242/255, green: 237/255, blue: 229/255)
}

struct NextPATCOTrainWidgetEntryView: View {
    @Environment(\.widgetFamily) private var widgetFamily

    let entry: PATCOTrainEntry
    private let reachabilityEnabled: Bool
    private let pendingOriginId: Station.ID?

    init(entry: PATCOTrainEntry) {
        self.entry = entry
        reachabilityEnabled = WidgetReachabilitySettings.isEnabled
        pendingOriginId = SharedWidgetReachabilityState.pending()?.originId
    }

    @ViewBuilder private var refreshIndicator: some View {
        if let outcome = entry.refreshOutcome {
            Circle()
                .fill(outcome == .fresh ? Color.green : outcome == .cached ? Color.yellow : Color.red)
                .frame(width: 7, height: 7)
                .layoutPriority(1)
                .accessibilityLabel(Text(outcome.rawValue))
            let time = entry.refreshedAt.formatted(Date.FormatStyle(date: .omitted, time: .standard,
                calendar: PATCOClock.calendar, timeZone: entry.timeZone))
            ViewThatFits(in: .horizontal) {
                Text(time)
                    .font(.system(size: widgetFamily == .systemSmall ? 10 : 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .fixedSize()
                Color.clear.frame(width: 0, height: 0)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Refreshed at \(time)"))
        }
    }

    private var routeLabel: some View {
        ViewThatFits(in: .horizontal) {
            if let full = entry.fullRouteTitle, full != entry.routeTitle {
                Text(full).lineLimit(1).fixedSize()
            }
            Text(entry.routeTitle)
        }
        .accessibilityLabel(Text(entry.fullRouteTitle ?? entry.routeTitle))
    }

    private var controlSize: CGFloat { widgetFamily == .systemSmall ? 28 : 30 }

    var body: some View {
        let small = widgetFamily == .systemSmall
        VStack(alignment: .leading, spacing: small ? 2 : 4) {
            HStack(alignment: .top, spacing: 5) {
                VStack(alignment: .leading, spacing: 1) {
                    routeLabel
                        .font(.system(size: small ? 13 : 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(small ? 2 : 1)
                        .minimumScaleFactor(0.8)
                    if !small { scheduleBanner }
                    if entry.refreshOutcome != nil {
                        HStack(spacing: 3) { refreshIndicator }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: controlSize, alignment: .leading)
                WidgetRouteControls(originId: entry.originId,
                                    refreshing: entry.workingAction == .refresh,
                                    mode: entry.isAtStation ? nil : entry.reachabilityMode,
                                    routeRevision: small ? nil : entry.routeRevision,
                                    refreshDate: entry.refreshedAt, size: controlSize)
                    .layoutPriority(2)
            }
            if small { scheduleBanner }

            Group {
                if entry.departures.isEmpty {
                    Spacer()
                    Text(emptyTitle)
                        .font(.headline)
                        .foregroundStyle(.white)
                    emptyScheduleMessage
                        .font(footerFont)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                } else {
                    ViewThatFits(in: .vertical) {
                        departurePanel(compact: false)
                        departurePanel(compact: true)
                    }
                    .frame(maxHeight: .infinity)
                }
            }

            if !entry.departures.isEmpty {
                widgetStatusLine
                    .contentTransition(.identity)
                    .animation(nil, value: entry.refreshedAt)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .tint(.white)
            }
        }
        .coordinateSpace(name: "trainWidgetContent")
        .padding(.horizontal, small ? 10 : 16)
        .padding(.vertical, small ? 8 : 10)
        .containerBackground(for: .widget) {
            PATCOHomeBackground()
        }
        .widgetURL(URL(string: "patconext://widget"))
    }

    private func departurePanel(compact: Bool) -> some View {
        let departures = displayedDepartures
        let times = departures.map { departureTimeText(for: $0) }
        let doubleDigitHours = times.contains { $0.prefix(2).allSatisfy(\.isNumber) }
        let wideColumn = departures.contains { PATCOClock.needsTimeZone($0.departureDate, relativeTo: $0.arrivalDate) }
        let compactSpacing: CGFloat = widgetFamily == .systemLarge ? 4 : 0
        return VStack(spacing: compact ? compactSpacing : departureRowSpacing) {
            ForEach(Array(departures.enumerated()), id: \.element.id) { index, departure in
                departureRow(departure, departureText: times[index], doubleDigitHours: doubleDigitHours,
                             previousDeparture: index > 0 ? departures[index - 1].departureDate : nil, wideColumn: wideColumn, compact: compact)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 6)
        .padding(.vertical, compact ? 3 : 6)
        .background(HomeWidgetPalette.panel, in: RoundedRectangle(cornerRadius: 8))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var displayedDepartures: [WidgetDepartureRow] {
        guard hasCurrentCatchability,
              let anchor = WidgetDepartureSelection.displayAnchor(entry.departures, statuses: entry.catchStatuses,
                                                                  comfortable: .reachable, tight: .tight) else {
            return WidgetDepartureSelection.select(entry.departures, limit: displayLimit)
        }
        return WidgetDepartureSelection.prioritized(entry.departures, limit: displayLimit) {
            $0.id == anchor
        }
    }

    private var hasCurrentCatchability: Bool {
        entry.hasCurrentCatchability(enabled: reachabilityEnabled, pendingOriginId: pendingOriginId)
    }

    private var scheduleNotice: String? {
        if entry.schedulePDFURL != nil { return widgetFamily == .systemSmall ? "Check schedule" : "Check PATCO’s special schedule" }
        if entry.hasUnconfirmedTimes { return "Confirm overnight departures" }
        if let status = entry.scheduleStatus {
            if widgetFamily == .systemSmall { return "Check schedule" }
            if status.hasPrefix("Schedule last checked at ") { return status }
            if let time = status.components(separatedBy: "Last verified at ").dropFirst().first {
                return "Schedule last checked at " + time
            }
            return "Schedule may have changed"
        }
        if entry.savedTimetableOnly || entry.scheduleRefreshSucceeded == false { return "Saved train times" }
        if entry.specialScheduleTitle != nil {
            return widgetFamily == .systemSmall ? "Special schedule" : "Special schedule applied"
        }
        if entry.serviceEndedToday {
            return widgetFamily == .systemSmall ? "No more trains today" : "No more trains scheduled today."
        }
        return nil
    }

    @ViewBuilder private var scheduleBanner: some View {
        if let notice = scheduleNotice, !entry.departures.isEmpty {
            Group {
                if entry.scheduleStatus != nil || entry.hasUnconfirmedTimes {
                    Link(destination: entry.schedulePDFURL ?? URL(string: "https://www.ridepatco.org/schedules/schedules.asp")!) {
                        Label(notice, systemImage: "arrow.up.right.square")
                    }
                    .accessibilityLabel(Text(notice))
                    .accessibilityHint("Opens PATCO's schedule")
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar").accessibilityHidden(true)
                        Text(notice)
                    }
                }
            }
            .font(.system(size: widgetFamily == .systemSmall ? 11 : 12, weight: .regular))
            .foregroundStyle(Color.patcoGold)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        }
    }

    private var recommendedID: UUID? {
        guard hasCurrentCatchability else { return nil }
        return entry.firstComfortableID
    }

    private var leaveByMessage: String? {
        guard let id = recommendedID, let deadline = entry.leaveByDates[id],
              let stamp = entry.guidanceTimestamp else { return nil }
        return WidgetTimelinePolicy.leaveByMessage(deadline: deadline, guidanceTimestamp: stamp, at: entry.date)
    }

    private var tightDepartureTime: String? {
        guard recommendedID == nil, let expiry = entry.recommendationExpiry, entry.date < expiry,
              let train = displayedDepartures.first(where: {
                  $0.departureDate > entry.date && entry.catchStatuses[$0.id] == .tight
              }) else { return nil }
        let time = departureTimeText(for: train)
        guard displayedDepartures.filter({ departureTimeText(for: $0) == time }).count == 1 else { return nil }
        return time
    }

    private var modeName: String? {
        entry.reachabilityMode.map { $0 == .driving ? "Drive" : "Walk" }
    }

    private var stationTime: String {
        modeName.map { "\($0) time" } ?? "Time to station"
    }

    private var emptyTitle: String {
        if entry.routeUpdating { return "Updating route…" }
        if entry.hasUnconfirmedTimes { return "Confirm overnight departures" }
        if entry.refreshRequired || entry.scheduleExpired { return "Train times are currently unavailable." }
        return "No upcoming departures."
    }

    @ViewBuilder private var emptyScheduleMessage: some View {
        if entry.routeUpdating {
            Text("Tap to open the app.")
        } else if entry.hasUnconfirmedTimes {
            Text("Open the app to check the schedule.")
        } else if entry.refreshRequired || entry.scheduleExpired || entry.routeUpdating {
            refreshFooter("Retry loading departures") { Text("Tap \(icon) to retry.") }
        } else {
            Text("Open the app for more times.")
        }
    }

    private var icon: Text {
        Text(Image(systemName: "arrow.clockwise")).foregroundColor(.white)
    }

    private var footerFont: Font {
        .system(size: widgetFamily == .systemSmall ? 12 : 13, weight: .regular)
    }

    private func refreshFooter(_ message: String, @ViewBuilder label: () -> some View) -> some View {
        Toggle(isOn: false, intent: RefreshPATCOWidgetIntent()) {
            label()
            .font(footerFont)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .toggleStyle(WidgetActionStyle(workingLabel: "Updating train times", progressFont: footerFont, refreshSize: controlSize))
        .buttonStyle(.plain)
        .accessibilityLabel(Text(message))
        .accessibilityHint("Refreshes train times and available travel estimates")
        .id(entry.refreshedAt)
    }

    private var widgetStatusLine: some View {
        footer
            .font(footerFont)
            .lineLimit(2)
            .foregroundStyle(.white)
            .minimumScaleFactor(0.88)
    }

    @ViewBuilder private var footer: some View {
        if reachabilityEnabled {
            if entry.permissionRequired {
                Link(destination: URL(string: "patconext://widget")!) {
                    ViewThatFits {
                        Text("Open the app to enable location access.").fixedSize()
                        Text("Enable location in the app.")
                    }
                }
            } else if entry.isAtStation, let name = entry.originName {
                let station = name.replacingOccurrences(of: " and ", with: " & ")
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(WidgetCatchStatus.reachable.color)
                        .accessibilityHidden(true)
                    ViewThatFits(in: .horizontal) {
                        Text("You’re at \(station) station").fixedSize()
                        Text("You’re at \(station)").fixedSize()
                        Text("You’re at your station")
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("You’re at \(name) station")
            } else if let stamp = entry.lastAtOrigin {
                let time = PATCOClock.timeText(stamp)
                let name = entry.originName.map { "\($0) station" } ?? "your station"
                refreshFooter("Last location: \(name) at \(time). Refresh location.") {
                    ViewThatFits(in: .horizontal) {
                        Text("Last location: \(name) at \(time) \(icon)").fixedSize()
                        Text("Last location: \(name) at \(time) \(icon)")
                    }
                }
            } else if entry.stationConfirmationExpired {
                refreshFooter("Refresh to update your location") {
                    Text("Tap \(icon) to update your location")
                }
            } else if entry.schedulePDFURL != nil || entry.hasUnconfirmedTimes || entry.scheduleExpired {
                Link("Check train times", destination: entry.schedulePDFURL ?? URL(string: "https://www.ridepatco.org/schedules/schedules.asp")!)
            } else if entry.savedTimetableOnly {
                refreshFooter("Update saved train times") {
                    Text("Train times may be outdated. Tap \(icon) to update.")
                }
            } else if locationUnavailable {
                refreshFooter("Your location is currently unavailable. Try refreshing later.") {
                    ViewThatFits(in: .horizontal) {
                        Text("Your location is currently unavailable. Try refreshing later.").fixedSize()
                        Text("Location unavailable. Try refreshing later.")
                    }
                }
            } else if entry.guidanceExpired {
                refreshFooter("Refresh for leave-by times") {
                    Text("Tap \(icon) for leave-by times")
                }
            } else if let leave = leaveByMessage {
                HStack(spacing: 4) {
                    Text(leave).fontWeight(.semibold).fixedSize()
                    if widgetFamily != .systemSmall, leave != "Leave now", let stamp = entry.estimateUpdatedAt {
                        let time = PATCOClock.timeText(stamp)
                        ViewThatFits(in: .horizontal) {
                            Text("· \(modeName ?? "Travel") estimate as of \(time)").fixedSize()
                            Text("· Estimate as of \(time)").fixedSize()
                            Color.clear.frame(width: 0, height: 0)
                        }
                        .foregroundStyle(.white.opacity(0.8))
                    }
                }
            } else if hasCurrentCatchability && !entry.catchStatuses.isEmpty {
                if let time = tightDepartureTime {
                    ViewThatFits(in: .horizontal) {
                        Text("\(time) is tight · Leave now").fixedSize()
                        Text("\(time) is tight\nLeave now")
                    }
                    .fontWeight(.semibold)
                    .layoutPriority(1)
                } else if entry.catchStatuses.values.contains(.tight) {
                    Text("Check travel time to the station.")
                } else if entry.catchStatuses.values.allSatisfy({ $0 == .likelyMiss }) {
                    Text("You may not reach the station in time.")
                }
            } else {
                refreshFooter("\(stationTime) unavailable. Retry.") {
                    Text("\(stationTime) unavailable. Tap \(icon) to retry.")
                }
            }
        }
    }

    private var locationUnavailable: Bool {
        entry.locationTimestamp == nil || (entry.locationRequestFailed && entry.catchStatuses.isEmpty)
    }

    private var displayLimit: Int {
        switch widgetFamily {
        case .systemSmall:
            (scheduleNotice != nil || (reachabilityEnabled && locationUnavailable && !entry.permissionRequired)) ? 2 : 3
        case .systemLarge:
            10
        default:
            3
        }
    }

    private var departureRowSpacing: CGFloat {
        switch widgetFamily {
        case .systemLarge:
            5
        case .systemMedium:
            4
        default:
            2
        }
    }

    private func departureRow(_ departure: WidgetDepartureRow, departureText: String, doubleDigitHours: Bool,
                              previousDeparture: Date?, wideColumn: Bool, compact: Bool) -> some View {
        let needsRefresh = entry.originId != nil
            && pendingOriginId == entry.originId
        let catchStatus = entry.guidanceExpired || needsRefresh || !reachabilityEnabled ? nil : entry.catchStatuses[departure.id]
        // A figure space reserves one digit without changing the spoken time.
        let alignedTime = doubleDigitHours && departureText.prefix(2).last == ":" ? "\u{2007}" + departureText : departureText
        let arrivalText = arrivalTimeText(for: departure)
        let isRecommended = departure.id == recommendedID
        let timeWeight: Font.Weight = isRecommended ? .bold : .medium
        let recommendation = isRecommended ? ", Recommended train" : ""
        let deadline = isRecommended
            ? leaveByMessage.map { ", \($0)" } ?? "" : ""
        let statusDescription = catchStatus.map {
            ", " + $0.accessibilityDescription
        } ?? ""
        let departureColor = catchStatus?.panelColor ?? Color.patcoWine
        let day = WidgetDepartureDay.label(for: departure.departureDate, relativeTo: entry.date, timeZone: entry.timeZone)
        let visibleDay = WidgetDepartureDay.groupLabel(for: departure.departureDate,
            previousDeparture: previousDeparture, relativeTo: entry.date, timeZone: entry.timeZone)
        let spokenDescription = "Scheduled departure \(day.map { $0 + " " } ?? "")\(departureText), arrives \(arrivalText)"
            + recommendation + deadline + statusDescription
        return Group {
            if widgetFamily == .systemSmall {
                HStack(spacing: 3) {
                Text(alignedTime)
                    .font(.system(size: compact ? 15 : 17, weight: timeWeight).monospacedDigit())
                    .foregroundStyle(departureColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let day = visibleDay {
                    Text(day)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.patcoCharcoal)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                }
                    .frame(maxWidth: .infinity, minHeight: compact ? 18 : 21, alignment: .leading)
                    .padding(.horizontal, 8)
            } else {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
            if let day = visibleDay {
                Text(day).font(.system(size: 11, weight: .bold)).foregroundStyle(Color.patcoCharcoal)
            }
            Text(alignedTime)
                .font(.system(size: compact ? 16 : 19, weight: timeWeight).monospacedDigit())
                .foregroundStyle(departureColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: wideColumn ? 135 : 100, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }

            Text("Arrives \(arrivalText)")
                .font(.system(size: compact ? 13 : 14, weight: .regular).monospacedDigit())
                .foregroundStyle(Color.patcoCharcoal.opacity(0.78))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 8)
            }
            .padding(.leading, 8)
            .fixedSize(horizontal: false, vertical: true)
            }
        }
        .overlay(alignment: .leading) {
            if isRecommended {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.patcoWine)
                    .frame(width: 3)
                    .padding(.vertical, 3)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenDescription)
    }

    private func departureTimeText(for departure: WidgetDepartureRow) -> String {
        PATCOClock.timeText(departure.departureDate, relativeTo: departure.arrivalDate)
    }

    private func arrivalTimeText(for departure: WidgetDepartureRow) -> String {
        let time = PATCOClock.timeText(departure.arrivalDate, relativeTo: departure.departureDate)
        let calendar = PATCOClock.calendar
        guard !calendar.isDate(departure.arrivalDate, inSameDayAs: departure.departureDate) else { return time }
        let weekday = PATCOClock.formattedTime(departure.arrivalDate, format: "EEE", timeZone: calendar.timeZone)
        return "\(weekday) \(time)"
    }

}

private extension WidgetCatchStatus {
    var panelColor: Color {
        switch self {
        case .reachable: Color.patcoWine
        case .tight: Color(red: 0.49, green: 0.29, blue: 0.03)
        case .likelyMiss: Color.patcoCharcoal.opacity(0.74)
        }
    }
}

private struct WidgetRouteControls: View {
    let originId: Station.ID?
    let refreshing: Bool
    let mode: SharedReachabilityModeStore.Mode?
    let routeRevision: Int?
    let refreshDate: Date
    var size: CGFloat = 30

    private var displayedMode: SharedReachabilityModeStore.Mode? {
        mode
    }

    var body: some View {
        HStack(spacing: size < 30 ? 4 : 6) {
            if originId != nil, let routeRevision {
                Toggle(isOn: false, intent: ReversePATCOWidgetRouteIntent(expectedRevision: routeRevision)) {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .toggleStyle(WidgetActionStyle(workingLabel: "Reversing route"))
                .accessibilityLabel("Reverse route")
            }
            if WidgetReachabilitySettings.isEnabled, let originId, let mode = displayedMode {
                Toggle(isOn: false, intent: TogglePATCOReachabilityModeIntent(originId: originId, currentMode: mode)) {
                    Image(systemName: mode == .driving ? "car.fill" : "figure.walk")
                }
                .toggleStyle(WidgetActionStyle(workingLabel: "Switching travel mode"))
                .disabled(!WidgetReachabilitySettings.isEnabled)
                .accessibilityLabel(!WidgetReachabilitySettings.isEnabled
                    ? "Travel mode. Widget reachability is off"
                    : mode == .driving ? "Driving estimate. Switch to walking" : "Walking estimate. Switch to driving")
            }
            Toggle(isOn: false, intent: RefreshPATCOWidgetIntent()) {
                Image(systemName: refreshing ? "hourglass" : "arrow.clockwise")
            }
            .toggleStyle(WidgetActionStyle(workingLabel: "Refreshing"))
            .accessibilityLabel(WidgetReachabilitySettings.isEnabled ? mode.map { "Refresh departures and \($0 == .driving ? "drive" : "walk") time to station" } ?? "Refresh departures and time to station" : "Refresh departures")
        }
        // Reset the tapped control's immediate feedback on the next timeline.
        .id(refreshDate)
        .buttonStyle(WidgetControlStyle(size: size))
        .animation(nil, value: mode)
        .animation(nil, value: routeRevision)
        .fixedSize(horizontal: true, vertical: false)
    }

}

private struct WidgetActionStyle: ToggleStyle {
    let workingLabel: String
    var progressFont: Font? = nil
    var refreshSize: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Group {
                if configuration.isOn {
                    if let progressFont {
                        Text("Updating train times…")
                            .font(progressFont)
                            .fontWeight(.regular)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .overlay(alignment: .topTrailing) {
                                // WidgetKit updates only the tapped toggle. Paint the
                                // header indicator from that same optimistic state.
                                if let refreshSize {
                                    GeometryReader { proxy in
                                        Image(systemName: "hourglass")
                                            .font(.caption.bold())
                                            .foregroundStyle(Color.patcoWine)
                                            .frame(width: refreshSize, height: refreshSize)
                                            .background(HomeWidgetPalette.control, in: Circle().inset(by: 1.5))
                                            .frame(maxWidth: .infinity, alignment: .trailing)
                                            .offset(y: -proxy.frame(in: .named("trainWidgetContent")).minY)
                                    }
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                                }
                            }
                    } else {
                        Image(systemName: "hourglass")
                            .font(.caption.weight(.bold))
                    }
                } else {
                    configuration.label
                }
            }
            .font(progressFont ?? .caption.weight(.bold))
            .foregroundStyle(progressFont == nil ? Color.patcoWine : Color.white)
            .contentTransition(.identity)
        }
        .accessibilityRemoveTraits(.isToggle)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(configuration.isOn ? workingLabel : "")
    }
}
private struct WidgetControlStyle: ButtonStyle {
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: size, height: size)
            .background(HomeWidgetPalette.control.opacity(configuration.isPressed ? 0.8 : 1), in: Circle().inset(by: 1.5))
            .contentShape(Circle())
    }
}

struct NextPATCOTrainHomeWidget: Widget {
    let kind = "NextPATCOTrainWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: ConfigurationAppIntent.self, provider: NextPATCOTrainWidgetProvider()) { entry in
            NextPATCOTrainWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Next PATCO Train")
        .description("See upcoming departures and refresh for leave-by times.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
        .onBackgroundURLSessionEvents(matching: WidgetScheduleTransfers.identifier) { _, completion in
            WidgetScheduleTransfers.shared.reconnect(completion: completion)
        }
    }
}
