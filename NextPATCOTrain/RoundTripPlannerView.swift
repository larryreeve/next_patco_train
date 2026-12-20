import SwiftUI

struct RoundTripPlannerView: View {
    @Environment(\.dismiss) private var dismiss
    let schedule: HomeScheduleController
    @State var originID: Station.ID?
    @State var destinationID: Station.ID?
    var openDeparture: (Departure) -> Void = { _ in }
    @State private var outboundAfter = Date()
    @State private var returnAfter = Date()
    @State private var outbound: Departure?
    @State private var inbound: Departure?
    @State private var outboundWarning: String?
    @State private var returnWarning: String?
    @State private var options: [Departure] = []
    @State private var searchWarning: String?
    @State private var searched = false
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var calendar: Calendar { schedule.patcoCalendar }
    private var lastDay: Date { calendar.startOfDay(for: schedule.lastSelectableScheduleDate) }
    private var latestSearchTime: Date {
        (calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay).addingTimeInterval(-60)
    }
    @State private var replacingOutbound = false
    @State private var needsNewReturn = false
    private struct SavedTrip: Codable {
        let outbound: Departure
        let inbound: Departure?
        let returnAfter: Date

        var expires: Date {
            inbound?.arrivalDate ?? outbound.arrivalDate.addingTimeInterval(86400)
        }
    }

    @AppStorage("planner.roundTrip.v1") private var savedData: Data?
    @State private var resumeMessage: String?
    @State private var checkingTrip = false
    private var savedTrip: SavedTrip? {
        guard let savedData else { return nil }
        return try? JSONDecoder().decode(SavedTrip.self, from: savedData)
    }
    private var isReturn: Bool { outbound != nil && !replacingOutbound }
    private var previousLeg: Departure? { isReturn ? outbound : nil }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let resumeMessage {
                        PlanningPanel { Text(resumeMessage).foregroundStyle(Color.patcoWine) }
                    }
                    if outbound == nil, let saved = savedTrip, saved.expires > Date() {
                        PlanningPanel("Saved round trip") {
                            let leg = saved.outbound.departureDate <= Date() ? saved.inbound ?? saved.outbound : saved.outbound
                            routeLine(from: leg.origin, to: leg.destination)
                            Text("\(leg == saved.inbound ? "Return" : "Outbound") · \(PATCOClock.timeText(leg.departureDate))")
                            Text(leg.departureDate, format: Date.FormatStyle(timeZone: calendar.timeZone).weekday().month().day())
                            if checkingTrip {
                                ProgressView("Checking schedules…").font(.subheadline).frame(minHeight: 44)
                            } else {
                                Button("Resume round trip") { resume(saved) }
                                    .buttonStyle(PATCOPrimaryButtonStyle())
                            }
                            Button("Start over", action: startOver).frame(minHeight: 44)
                        }
                    } else {
                        planner
                    }
                }
                .padding(.vertical, 16)
            }
            .patcoSheetSurface()
            .onChange(of: searched) {
                guard searched else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    scroll.scrollTo("roundTrip.results", anchor: .top)
                }
            }
            }
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone)
            .navigationTitle(replacingOutbound ? "Change outbound" : inbound == nil ? "Plan a round trip" : "Your round trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if replacingOutbound {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") { replacingOutbound = false; resetSearch() }
                            .buttonStyle(PATCOToolbarButtonStyle())
                    }.patcoFlatToolbar()
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        PATCOCloseButton(label: "Close round trip") { dismiss() }
                    }.patcoFlatToolbar()
                }
            }
        }
        .tint(Color.patcoWine)
        .environment(\.colorScheme, .light)
        .presentationBackground(Color.patcoHeader)
        .presentationDetents([.large])
        .onChange(of: originID) { resetSearch() }
        .onChange(of: destinationID) { resetSearch() }
        .onChange(of: outboundAfter) { resetSearch() }
        .onChange(of: returnAfter) {
            resetSearch()
            if inbound == nil { saveTrip() }
        }
        .task(id: savedTrip?.expires) {
            guard let expiry = savedTrip?.expires else { savedData = nil; return }
            if expiry > Date() {
                do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) }
                catch { return }
            }
            guard !Task.isCancelled, savedTrip?.expires == expiry else { return }
            if outbound != nil || checkingTrip { startOver() } else { savedData = nil }
        }
        .onDisappear { searchTask?.cancel(); checkingTrip = false }
    }

    private var sharedLegNotice: Bool {
        guard !replacingOutbound, let outbound, let inbound else { return false }
        return outbound.isSpecialSchedule && inbound.isSpecialSchedule
            && calendar.isDate(outbound.departureDate, inSameDayAs: inbound.departureDate)
    }

    @ViewBuilder private var planner: some View {
        let returnFirst = (outbound?.departureDate ?? .distantFuture) <= Date()
        if sharedLegNotice {
            PlanningPanel { Text("Special schedule applied").patcoMenuDescription() }
        }
        if let inbound, returnFirst, !replacingOutbound {
            returnPanel(inbound)
        }
        if let outbound {
            selectedLeg("Outbound", train: outbound, warning: outboundWarning,
                        changeTitle: "Change outbound") {
                replacingOutbound = true
                resetSearch()
            }
        } else {
            PlanningPanel("Route") {
                stationPicker("From", selection: $originID, excluding: destinationID)
                PATCOSectionRule()
                stationPicker("To", selection: $destinationID, excluding: originID)
            }
        }

        if let inbound, !replacingOutbound {
            if !returnFirst {
                returnPanel(inbound)
            }
        } else {
            searchControls
            searchResults
        }
        if outbound != nil && !replacingOutbound {
            Button("Start over", action: startOver)
                .buttonStyle(PATCOSecondaryButtonStyle())
                .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private func returnPanel(_ train: Departure) -> some View {
        selectedLeg("Return", train: train, warning: returnWarning, changeTitle: "Change return") {
            inbound = nil
            returnWarning = nil
            resetSearch()
            saveTrip()
        }
    }

    @ViewBuilder private var searchControls: some View {
        let outbound = previousLeg
        let earliestDay = calendar.startOfDay(for: max(Date(), outbound?.arrivalDate ?? .distantPast))
        let date = isReturn ? $returnAfter : $outboundAfter
        PlanningPanel(isReturn ? "Step 2 of 2: Return train" : "Step 1 of 2: Outbound train") {
            if needsNewReturn && isReturn {
                Text("Your previous return leaves too early. Choose a new return train.")
                    .font(.subheadline)
            }
            if let outbound { routeLine(from: outbound.destination, to: outbound.origin) }
            if earliestDay <= lastDay, (outbound?.arrivalDate ?? .distantPast) < latestSearchTime {
                DatePicker("Date", selection: date, in: earliestDay...latestSearchTime, displayedComponents: .date)
                PATCOSectionRule()
                DatePicker("Trains after", selection: date, displayedComponents: .hourAndMinute)
                if let outbound, returnAfter <= outbound.arrivalDate {
                    Text("Choose a return time after your \(PATCOClock.timeText(outbound.arrivalDate)) arrival.")
                        .font(.footnote)
                        .foregroundStyle(Color.patcoCharcoal.opacity(0.8))
                }
                Button(isReturn ? "Find return trains" : "Find outbound trains", action: search)
                    .buttonStyle(PATCOPrimaryButtonStyle())
                    .disabled(searching || originID == nil || destinationID == nil || originID == destinationID
                              || date.wrappedValue > latestSearchTime
                              || (isReturn && returnAfter <= (outbound?.arrivalDate ?? .distantPast)))
                    .accessibilityIdentifier(isReturn ? "roundTrip.findReturn" : "roundTrip.findOutbound")
            } else {
                PlanningEmptyMessage("No return timetable is available after the outbound arrival.")
            }
        }
    }

    @ViewBuilder private var searchResults: some View {
        if searching {
            PlanningPanel { ProgressView("Checking schedules…").font(.subheadline).frame(minHeight: 44) }
        }
        if searched {
            PlanningPanel(isReturn ? "Choose a return train" : "Choose an outbound train") {
                if let searchWarning {
                    Text(searchWarning).font(.footnote).foregroundStyle(Color.patcoWine)
                }
                if options.isEmpty {
                    PlanningEmptyMessage("No scheduled trains found. Try another date or departure time.")
                } else {
                    let days = Dictionary(grouping: options) { calendar.startOfDay(for: $0.departureDate) }
                    ForEach(days.keys.sorted(), id: \.self) { day in
                        Text(day, format: Date.FormatStyle(timeZone: calendar.timeZone).weekday(.wide).month(.abbreviated).day())
                            .font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    let trains = days[day] ?? []
                    let sharedNotice = trains.allSatisfy(\.isSpecialSchedule)
                    if sharedNotice {
                        Text("Special schedule applied").patcoMenuDescription()
                    }
                    ForEach(trains) { option in
                        Button {
                            select(option)
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(PATCOClock.timeText(option.departureDate)) → \(arrivalTime(option))")
                                        .planningTime()
                                    if option.isSpecialSchedule && !sharedNotice {
                                        Text("Special schedule").patcoMenuDescription()
                                    }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .overlay(alignment: .bottom) { Divider() }
                        .accessibilityIdentifier(isReturn ? "roundTrip.returnOption" : "roundTrip.outboundOption")
                    }
                    }
                }
            }
            .id("roundTrip.results")
        }
    }

    private func stationPicker(_ label: String, selection: Binding<Station.ID?>,
                               excluding other: Station.ID?) -> some View {
        PlanningStationPicker(title: label, selection: selection,
                              stations: schedule.store.stations, excluding: other)
    }

    private func selectedLeg(_ title: String, train: Departure, warning: String?,
                             changeTitle: String, change: @escaping () -> Void) -> some View {
        PlanningPanel(title, symbol: title == "Outbound" ? "arrow.right" : "arrow.left") {
            VStack(alignment: .leading, spacing: 8) {
                routeLine(from: train.origin, to: train.destination)
                trainTimes(train)
                if let warning { Text(warning).font(.footnote).foregroundStyle(Color.patcoWine) }
            }
            PATCOSectionRule()
            if inbound != nil && train.departureDate > Date() {
                Button("View departure") { openDeparture(train) }
                    .buttonStyle(PATCOPrimaryButtonStyle())
                    .accessibilityLabel("View \(title.lowercased()) departure")
                    .accessibilityIdentifier("roundTrip.view\(title)")
            }
            if !replacingOutbound {
                Button(changeTitle, action: change)
                    .buttonStyle(PATCOSecondaryButtonStyle(fullWidth: true))
            }
        }
    }

    private func arrivalTime(_ train: Departure) -> String {
        let time = PATCOClock.timeText(train.arrivalDate, relativeTo: train.departureDate)
        return calendar.isDate(train.departureDate, inSameDayAs: train.arrivalDate) ? time : "\(time) (next day)"
    }

    private func trainTimes(_ train: Departure) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(train.departureDate, format: Date.FormatStyle(timeZone: calendar.timeZone)
                .weekday(.abbreviated).month(.abbreviated).day())
                .patcoMenuDescription()
            LabeledContent("Scheduled departure") {
                Text(PATCOClock.timeText(train.departureDate))
                    .planningTime()
            }
            LabeledContent("Scheduled arrival") {
                Text(arrivalTime(train))
                    .planningTime()
            }
            if train.isSpecialSchedule && !sharedLegNotice {
                Text("Special schedule").patcoMenuDescription()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func routeLine(from origin: Station, to destination: Station) -> some View {
        Text("\(origin.name) → \(destination.name)")
            .font(.callout.weight(.semibold))
            .accessibilityLabel("\(origin.name) to \(destination.name)")
    }

    private func resetSearch() {
        searchTask?.cancel()
        searchTask = nil
        options = []
        searchWarning = nil
        searched = false
        searching = false
    }

    private func search() {
        guard let originID, let destinationID, originID != destinationID,
              let origin = schedule.store.station(for: originID),
              let destination = schedule.store.station(for: destinationID) else { return }
        let previousLeg = self.previousLeg
        let after = previousLeg == nil ? outboundAfter : returnAfter
        resetSearch()
        searching = true
        searchTask = Task {
            let result = await schedule.planningDepartures(
                from: previousLeg?.destination ?? origin, to: previousLeg?.origin ?? destination,
                after: after, returningFrom: previousLeg, includeFollowingDay: true, limit: 5)
            guard !Task.isCancelled else { return }
            options = result.trains
            searchWarning = result.warning
            searching = false
            searched = true
        }
    }

    private func select(_ train: Departure) {
        resumeMessage = nil
        if !isReturn {
            if let inbound, inbound.departureDate <= train.arrivalDate {
                self.inbound = nil
                returnWarning = nil
                needsNewReturn = true
            }
            outbound = train
            replacingOutbound = false
            outboundWarning = searchWarning
            returnAfter = min(train.arrivalDate.addingTimeInterval(3600), latestSearchTime)
        } else {
            inbound = train
            needsNewReturn = false
            returnWarning = searchWarning
        }
        resetSearch()
        saveTrip()
    }

    private func saveTrip() {
        guard let outbound else { return }
        savedData = try? JSONEncoder().encode(SavedTrip(outbound: outbound, inbound: inbound, returnAfter: returnAfter))
    }

    private func startOver() {
        resetSearch()
        savedData = nil
        checkingTrip = false
        resumeMessage = nil
        outbound = nil
        inbound = nil
        outboundWarning = nil
        returnWarning = nil
        needsNewReturn = false
        replacingOutbound = false
        outboundAfter = Date()
        returnAfter = Date()
    }

    private func checkedLeg(_ leg: Departure) async -> (train: Departure?, warning: String?) {
        guard let from = schedule.store.station(for: leg.origin.id),
              let to = schedule.store.station(for: leg.destination.id) else { return (nil, nil) }
        let result = await schedule.planningDepartures(from: from, to: to, after: leg.departureDate)
        let match = result.trains.first {
            $0.departureDate == leg.departureDate && $0.arrivalDate == leg.arrivalDate
        }
        return (match, result.warning)
    }

    private func resume(_ saved: SavedTrip) {
        guard saved.expires > Date() else { startOver(); return }
        checkingTrip = true
        resumeMessage = nil
        searchTask = Task {
            defer { if !Task.isCancelled { checkingTrip = false } }
            var first = saved.outbound
            var second: Departure?
            if first.departureDate > Date() {
                let check = await checkedLeg(first)
                guard !Task.isCancelled else { return }
                guard let train = check.train else {
                    resumeMessage = check.warning ?? "The outbound times have changed or are unavailable. Start over to choose new trains."
                    return
                }
                first = train
                outboundWarning = check.warning
            } else {
                outboundWarning = "Scheduled departure has passed."
            }
            if let leg = saved.inbound {
                if leg.departureDate > Date() {
                    let check = await checkedLeg(leg)
                    guard !Task.isCancelled else { return }
                    if check.train == nil, let warning = check.warning {
                        resumeMessage = warning
                        return
                    }
                    second = check.train
                    returnWarning = check.warning
                    if second == nil {
                        resumeMessage = "The saved return times are no longer listed. Choose another return train."
                    }
                } else {
                    second = leg
                    returnWarning = "Scheduled departure has passed."
                }
            }
            guard saved.expires > Date() else { startOver(); return }
            originID = first.origin.id
            destinationID = first.destination.id
            outbound = first
            inbound = second
            outboundAfter = max(Date(), first.departureDate)
            returnAfter = max(Date(), second?.departureDate ?? saved.inbound?.departureDate ?? saved.returnAfter)
            saveTrip()
        }
    }
}
