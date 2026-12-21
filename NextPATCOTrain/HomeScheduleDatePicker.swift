import SwiftUI
struct PlanningPanel<Content: View>: View {
    let heading: String?
    let symbol: String?
    let content: Content

    init(_ heading: String? = nil, symbol: String? = nil, @ViewBuilder content: () -> Content) {
        self.heading = heading
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let heading {
                HStack(spacing: 6) {
                    if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                    Text(heading)
                }
                .patcoSectionHeading()
            }
            VStack(alignment: .leading, spacing: 8) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .patcoBrandedPanel()
        }
    }
}

struct PlanningStationPicker: View {
    let title: String
    @Binding var selection: Station.ID?
    let stations: [Station]
    let excluding: Station.ID?
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Text(title).fixedSize()
            if !size.isAccessibilitySize { Spacer(minLength: 0) }
            Picker(title, selection: $selection) {
                Text("Choose station").tag(nil as Station.ID?)
                ForEach(stations.filter { $0.id != excluding }) { station in
                    Text(station.name).tag(Optional(station.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        .frame(minHeight: 44)
    }
}

extension View {
    func planningTime() -> some View {
        font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(Color.patcoWine)
    }
}


extension View {
    func patcoBrandedPanel() -> some View {
        padding(4)
            .background(Color.patcoRow, in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 16)
    }

    func patcoSheetSurface() -> some View {
        scrollContentBackground(.hidden)
            .modifier(PATCOBrandedTabSurface())
    }
}

struct PlanningEmptyMessage: View {
    let message: String

    init(_ message: String) { self.message = message }

    var body: some View {
        Label {
            Text(message).font(.callout).foregroundStyle(Color.patcoCharcoal)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "calendar.badge.exclamationmark")
                .foregroundStyle(Color.patcoWine).accessibilityHidden(true)
        }
        .padding(.vertical, 8)
    }
}

struct HomeScheduleDatePicker: View {
    enum Mode { case departureDate, arriveBy, trainsAfter }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedScheduleDate: Date
    @Binding var draftScheduleDate: Date
    let patcoCalendar: Calendar
    let lastSelectableScheduleDate: Date
    var mode: Mode = .departureDate
    var stations: [Station] = []
    var initialOriginID: Station.ID?
    var initialDestinationID: Station.ID?
    var findTrains: (Date, Station, Station) async -> ([Departure], Departure?, String?) = { _, _, _ in ([], nil, nil) }
    var openDeparture: (Departure) -> Void = { _ in }
    @State private var targetTime: Date?
    @State private var draftTargetTime = Date()
    @State private var showsTimePicker = false
    @State private var hasInitializedRoute = false
    @State private var originID: Station.ID?
    @State private var destinationID: Station.ID?
    @State private var departuresDetent: PresentationDetent = .height(620)
    @State private var results: [Departure] = []
    @State private var laterTrain: Departure?
    @State private var warning: String?
    @State private var searched = false
    @State private var searching = false
    @State private var request = UUID()
    @State private var searchedTime: Date?
    @State private var calendarRevision = 0

    private var isPlanning: Bool { mode != .departureDate }
    private var isSearchingAfter: Bool { mode == .trainsAfter }
    private var validRoute: Bool {
        originID != destinationID && stations.contains { $0.id == originID }
            && stations.contains { $0.id == destinationID }
    }
    private var title: String {
        switch mode {
        case .departureDate: return "Select departure date"
        case .arriveBy: return "Arrive by"
        case .trainsAfter: return "Depart after"
        }
    }

    private func departureDateText(_ format: Date.FormatStyle) -> String {
        var format = format
        format.timeZone = patcoCalendar.timeZone
        return draftScheduleDate.formatted(format)
    }

    private func selectShortcutDate(_ date: Date) {
        draftScheduleDate = patcoCalendar.startOfDay(for: date)
        calendarRevision += 1
        selectedScheduleDate = draftScheduleDate
        dismiss()
    }

    var body: some View {
        NavigationStack {
          Group {
          if isPlanning {
              planningForm
          } else {
              ScrollView {
                  VStack(spacing: 12) {
                      let shortcuts = dynamicTypeSize.isAccessibilitySize
                          ? AnyLayout(VStackLayout(spacing: 8))
                          : AnyLayout(HStackLayout(spacing: 12))
                      shortcuts {
                          Button("Today") { selectShortcutDate(Date()) }
                              .buttonStyle(PATCOSecondaryButtonStyle())
                          if let tomorrow = PATCOClock.nextScheduleDay(after: Date(), lastAvailableDate: lastSelectableScheduleDate) {
                              Button("Tomorrow") { selectShortcutDate(tomorrow) }
                                  .buttonStyle(PATCOSecondaryButtonStyle())
                                  .accessibilityIdentifier("schedule.tomorrow")
                          }
                      }
                      DatePicker("Departure date", selection: $draftScheduleDate,
                                 in: patcoCalendar.startOfDay(for: Date())...lastSelectableScheduleDate,
                                 displayedComponents: .date)
                          .datePickerStyle(.graphical)
                          .fixedSize(horizontal: false, vertical: true)
                          .labelsHidden()
                          .accessibilityLabel("Departure date")
                          .environment(\.timeZone, patcoCalendar.timeZone)
                          .id(calendarRevision)

                      Button("Show departures for \(departureDateText(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))") {
                          selectedScheduleDate = draftScheduleDate
                          dismiss()
                      }
                      .buttonStyle(PATCOPrimaryButtonStyle())
                      .accessibilityLabel("Show departures for \(departureDateText(.dateTime.weekday(.wide).month(.wide).day().year()))")
                      .accessibilityIdentifier("schedule.showDepartures")
                  }
                  .padding(16)
                  .patcoBrandedPanel()
                  .padding(.vertical, 12)
              }
          }
          }
            .patcoSheetSurface()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    PATCOCloseButton(label: isPlanning ? "Close trip planner" : "Close date picker") { dismiss() }
                }.patcoFlatToolbar()
            }
        }
        .tint(Color.patcoWine)
        .environment(\.colorScheme, .light)
        .presentationBackground(Color.patcoHeader)
        .presentationDetents(isPlanning ? [.large] : [.height(620), .large],
                             selection: isPlanning ? .constant(.large) : $departuresDetent)
        .onAppear {
            guard isPlanning, !hasInitializedRoute else { return }
            hasInitializedRoute = true
            originID = initialOriginID
            destinationID = initialDestinationID
        }
        .sheet(isPresented: $showsTimePicker) { timePicker }
        .onChange(of: draftScheduleDate) { _, _ in clearResults() }
        .onDisappear { request = UUID() }
    }

    private func clearResults() {
        request = UUID(); results = []; laterTrain = nil; searchedTime = nil
        warning = nil; searched = false; searching = false
    }

    private var planningForm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !searched {
                    PlanningPanel {
                        arrivalStationPicker("From", selection: $originID, excluding: destinationID,
                                             identifier: "schedule.arrivalFrom")
                        PATCOSectionRule()
                        arrivalStationPicker("To", selection: $destinationID, excluding: originID,
                                             identifier: "schedule.arrivalTo")
                        PATCOSectionRule()
                        Button {
                            let previousOrigin = originID
                            originID = destinationID
                            destinationID = previousOrigin
                            clearResults()
                        } label: {
                            Label("Reverse this trip", systemImage: "arrow.left.arrow.right")
                                .frame(minHeight: 44)
                                .fontWeight(.semibold)
                        }
                        .disabled(originID == nil || destinationID == nil)
                    }
                    PlanningPanel {
                        DatePicker("Date", selection: $draftScheduleDate,
                                   in: patcoCalendar.startOfDay(for: Date())...lastSelectableScheduleDate,
                                   displayedComponents: .date)
                            .accessibilityIdentifier("schedule.arrivalDate")
                        PATCOSectionRule()
                        Button {
                            draftTargetTime = targetTime ?? suggestedTime()
                            showsTimePicker = true
                        } label: {
                            HStack {
                                Text(title)
                                    .foregroundStyle(Color.patcoCharcoal)
                                Spacer()
                                Text(targetTime.map { PATCOClock.timeText($0) } ?? "Choose time")
                                    .fontWeight(.semibold)
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier(isSearchingAfter ? "schedule.departureTime" : "schedule.arrivalTime")
                        .disabled(searching)
                        if isSearchingAfter && patcoCalendar.isDateInToday(draftScheduleDate) {
                            Button("Now") { chooseTime(Date()) }
                                .frame(minHeight: 44)
                                .disabled(searching)
                        }
                        stationTravelNote
                    }
                    .environment(\.timeZone, patcoCalendar.timeZone)
                    Button("Find trains", action: search)
                        .buttonStyle(PATCOPrimaryButtonStyle())
                        .accessibilityIdentifier("schedule.findTrains")
                        .disabled(searching || targetTime == nil || !validRoute)
                        .padding(.horizontal, 16)
                }
                if searched, let time = searchedTime {
                    PlanningPanel {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                if let origin = stations.first(where: { $0.id == originID }),
                                   let destination = stations.first(where: { $0.id == destinationID }) {
                                    Text("\(origin.name) → \(destination.name)").font(.headline)
                                }
                                Text("\(departureDateText(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) · \(title) \(PATCOClock.timeText(time))")
                                    .patcoMenuDescription()
                            }
                            Spacer()
                            Button("Edit") { clearResults() }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Edit search")
                        }
                        stationTravelNote
                    }
                }
                if searching { PlanningPanel { ProgressView("Checking schedules…").font(.subheadline).frame(minHeight: 44) } }
                if let warning { PlanningPanel { Text(warning).foregroundStyle(Color.patcoWine) } }
                if searched && isSearchingAfter {
                    departuresAfterResults
                } else if searched {
                    PlanningPanel {
                        if let train = results.first {
                            planningResult(train, title: "Latest scheduled option")
                                .padding(.leading, 10)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(Color.patcoSuccess).frame(width: 3)
                                }
                            if sharedArrivalNotice {
                                Text("Special schedule applies to both trains").patcoMenuDescription()
                            }
                        } else if let laterTrain {
                            PlanningEmptyMessage("No upcoming train is scheduled to arrive by this time.")
                            planningResult(laterTrain, title: "Closest later arrival")
                        } else {
                            PlanningEmptyMessage("No upcoming train is scheduled to arrive by this time.")
                        }
                    }
                    if results.count > 1 {
                        PlanningPanel {
                            planningResult(results[1], title: "Earlier train")
                                .padding(.leading, 10)
                        }
                    }
                }
            }
            .padding(.vertical, 16)
        }
    }

    @ViewBuilder private var stationTravelNote: some View {
        if isSearchingAfter {
            Text("Travel time to the station is not included.").patcoMenuDescription()
        }
    }

    @ViewBuilder private var departuresAfterResults: some View {
        let allResultsUseSpecialSchedule = !results.isEmpty && results.allSatisfy(\.isSpecialSchedule)
        if !results.isEmpty {
            Text("Scheduled departures and arrivals")
                .patcoSectionHeading()
                .padding(.horizontal, 16)
        }
        if allResultsUseSpecialSchedule {
            Label("Special schedule applied", systemImage: "calendar")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Color.patcoGold)
                .padding(.horizontal, 16)
        }
        LazyVStack(spacing: 8) {
            if results.isEmpty {
                PlanningEmptyMessage("No upcoming departures found after this time on the selected date.")
                    .padding(12)
            } else {
                ForEach(results) { train in
                    Button {
                        openDeparture(train)
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                departuresAfterTimes(train)
                                if train.isSpecialSchedule && !allResultsUseSpecialSchedule {
                                    Text("Special schedule").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                    .background(Color.patcoRow, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("schedule.departuresAfterResult")
                }
            }
        }
        .padding(10)
        .background(Color.patcoPanel, in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 16)
    }

    private func departuresAfterTimes(_ train: Departure) -> some View {
        let departure = Text(PATCOClock.timeText(train.departureDate)).planningTime()
        let arrival = Text("Arrives \(PATCOClock.timeText(train.arrivalDate, relativeTo: train.departureDate))")
            .patcoMenuDescription()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                departure
                arrival
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) {
                departure
                arrival
            }
        }
    }

    private var timePicker: some View {
        let pickerTitle = isSearchingAfter ? "Departure time" : "Arrival time"
        return NavigationStack {
            DatePicker(pickerTitle, selection: $draftTargetTime, displayedComponents: .hourAndMinute)
                .labelsHidden()
                .datePickerStyle(.wheel)
                .frame(maxWidth: .infinity)
                .environment(\.timeZone, patcoCalendar.timeZone)
                .patcoBrandedPanel()
                .frame(maxHeight: .infinity)
                .patcoSheetSurface()
                .navigationTitle(pickerTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") { showsTimePicker = false }
                            .buttonStyle(PATCOToolbarButtonStyle())
                    }.patcoFlatToolbar()
                    ToolbarItem(placement: .confirmationAction) {
                        Button(validRoute ? "Find trains" : "Set time") {
                            showsTimePicker = false
                            chooseTime(draftTargetTime)
                        }
                        .buttonStyle(PATCOToolbarButtonStyle())
                        .accessibilityIdentifier("schedule.setArrivalTime")
                    }.patcoFlatToolbar()
                }
        }
        .presentationBackground(Color.patcoHeader)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(340), .large])
        .preferredColorScheme(.light)
    }

    private func suggestedTime(at now: Date = Date()) -> Date {
        if isSearchingAfter { return now }
        let interval: TimeInterval = 15 * 60
        let rounded = Date(timeIntervalSince1970:
            ceil(now.addingTimeInterval(3600).timeIntervalSince1970 / interval) * interval)
        if patcoCalendar.isDate(draftScheduleDate, inSameDayAs: now),
           !patcoCalendar.isDate(rounded, inSameDayAs: now) {
            return patcoCalendar.date(bySettingHour: 23, minute: 59, second: 0, of: now) ?? now
        }
        return rounded
    }

    private func arrivalStationPicker(_ title: String, selection: Binding<Station.ID?>,
                                      excluding: Station.ID?, identifier: String) -> some View {
        PlanningStationPicker(title: title, selection: selection, stations: stations, excluding: excluding)
            .accessibilityIdentifier(identifier)
            .onChange(of: selection.wrappedValue) { _, _ in clearResults() }
    }


    private func chooseTime(_ time: Date) {
        targetTime = time
        if validRoute { search() } else { clearResults() }
    }

    private func search() {
        guard !searching else { return }
        clearResults()
        guard let origin = stations.first(where: { $0.id == originID }),
              let destination = stations.first(where: { $0.id == destinationID }),
              origin.id != destination.id else { return }
        guard let targetTime else { return }
        let parts = patcoCalendar.dateComponents([.hour, .minute], from: targetTime)
        guard let deadline = patcoCalendar.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0,
            second: 0, of: draftScheduleDate, matchingPolicy: .strict),
              patcoCalendar.isDate(deadline, inSameDayAs: draftScheduleDate),
              isSearchingAfter || deadline > Date() else {
            warning = isSearchingAfter ? "Choose a valid departure date and time." : "Choose a future arrival date and time."
            return
        }
        searching = true
        let token = request
        Task { @MainActor in
            let response = await findTrains(deadline, origin, destination)
            guard request == token else { return }
            results = response.0; laterTrain = response.1; warning = response.2; searchedTime = deadline
            searched = true; searching = false
        }
    }

    private var sharedArrivalNotice: Bool {
        guard results.count >= 2 else { return false }
        return results[0].isSpecialSchedule && results[1].isSpecialSchedule
            && patcoCalendar.isDate(results[0].departureDate, inSameDayAs: results[1].departureDate)
    }

    private func planningResult(_ train: Departure, title: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            if let deadline = searchedTime {
                let difference = train.arrivalDate.timeIntervalSince(deadline)
                let minutes = Int(ceil(abs(difference) / 60))
                let duration = TrainCatchStatus.formattedDuration(minutes: minutes)
                let margin = minutes == 0 ? "At your target time" : "\(duration) \(difference > 0 ? "after" : "before") your target"
                let arrival = PATCOClock.timeText(train.arrivalDate, relativeTo: deadline)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Scheduled arrival").font(.subheadline)
                    ViewThatFits(in: .horizontal) {
                        Text("\(arrival) · \(margin)").planningTime()
                            .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(arrival).planningTime()
                            Text(margin).font(.subheadline)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel("Scheduled arrival \(arrival), \(margin)")
            }
            timeRow("Scheduled departure", train.departureDate)
            if train.isSpecialSchedule && !sharedArrivalNotice {
                Text("Special schedule").font(.caption).foregroundStyle(Color.patcoCharcoal.opacity(0.8))
            }
            Button("View departure") { openDeparture(train) }
                .buttonStyle(PATCOPrimaryButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func timeRow(_ label: String, _ date: Date) -> some View {
        valueRow(label, PATCOClock.timeText(date, relativeTo: searchedTime ?? draftScheduleDate))
    }

    private func valueRow(_ label: String, _ value: String) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return layout {
            Text(label)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(value)
                .planningTime()
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

}
