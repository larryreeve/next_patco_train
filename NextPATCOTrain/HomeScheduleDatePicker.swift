import SwiftUI

extension View {
    func patcoBrandedPanel() -> some View {
        background(.white, in: RoundedRectangle(cornerRadius: 8))
            .padding(9)
            .background(Color.patcoPanel, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16)
    }

    func patcoSheetSurface() -> some View {
        scrollContentBackground(.hidden)
            .modifier(PATCOBrandedTabSurface())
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
    @State private var earlierTrainExpanded = true
    @State private var searching = false
    @State private var request = UUID()
    @State private var searchedTime: Date?
    @State private var calendarRevision = 0

    private var isPlanning: Bool { mode != .departureDate }
    private var isSearchingAfter: Bool { mode == .trainsAfter }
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
        .presentationBackground(Color.patcoWine)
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
        .onChange(of: targetTime) { _, _ in clearResults() }
        .onDisappear { request = UUID() }
    }

    private func clearResults() {
        request = UUID(); results = []; laterTrain = nil; searchedTime = nil
        warning = nil; searched = false; searching = false
    }

    private var planningForm: some View {
        Form {
            if !searched {
                PATCOBrandedSection {
                    arrivalStationPicker("From", selection: $originID, excluding: destinationID,
                                         identifier: "schedule.arrivalFrom")
                    arrivalStationPicker("To", selection: $destinationID, excluding: originID,
                                         identifier: "schedule.arrivalTo")
                    Button {
                        let previousOrigin = originID
                        originID = destinationID
                        destinationID = previousOrigin
                        clearResults()
                    } label: {
                        Label("Reverse this trip", systemImage: "arrow.left.arrow.right")
                            .fontWeight(.semibold)
                    }
                    .disabled(originID == nil || destinationID == nil)
                }
                PATCOBrandedSection {
                    DatePicker("Date", selection: $draftScheduleDate,
                               in: patcoCalendar.startOfDay(for: Date())...lastSelectableScheduleDate,
                               displayedComponents: .date)
                        .accessibilityIdentifier("schedule.arrivalDate")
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
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier(isSearchingAfter ? "schedule.departureTime" : "schedule.arrivalTime")
                }
                .environment(\.timeZone, patcoCalendar.timeZone)
                PATCOBrandedSection {
                    Button("Find trains", action: search)
                        .buttonStyle(PATCOPrimaryButtonStyle())
                        .disabled(searching || targetTime == nil || originID == nil || destinationID == nil || originID == destinationID)
                }
            }
            if searched, let time = searchedTime {
                PATCOBrandedSection {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            if let origin = stations.first(where: { $0.id == originID }),
                               let destination = stations.first(where: { $0.id == destinationID }) {
                                Text("\(origin.name) → \(destination.name)").font(.headline)
                            }
                            Text("\(departureDateText(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) · \(title) \(PATCOClock.timeText(time))")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Edit") { clearResults() }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Edit search")
                    }
                }
            }
            if searching { PATCOBrandedSection { ProgressView("Checking schedules...") } }
            if let warning { PATCOBrandedSection { Text(warning).foregroundStyle(Color.patcoWine) } }
            if searched && isSearchingAfter {
                departuresAfterResults
            } else if searched {
                PATCOBrandedSection {
                    if let train = results.first {
                        planningResult(train, title: "Latest train that arrives in time")
                    } else if let laterTrain {
                        Text("No upcoming train arrives by your target.")
                        planningResult(laterTrain, title: "Closest later arrival")
                    } else {
                        Text("No upcoming train is scheduled to arrive by this time.")
                    }
                }
                if results.count > 1 {
                    PATCOBrandedSection {
                        DisclosureGroup("Earlier train", isExpanded: $earlierTrainExpanded) {
                            planningResult(results[1], title: nil)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var departuresAfterResults: some View {
        let allResultsUseSpecialSchedule = !results.isEmpty && results.allSatisfy(\.isSpecialSchedule)
        PATCOBrandedSection {
            if results.isEmpty {
                Text("No upcoming departures found after this time on the selected date.")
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
                    .accessibilityIdentifier("schedule.departuresAfterResult")
                }
            }
        } header: {
            if allResultsUseSpecialSchedule { Text("Special schedule applied") }
        }
    }

    private func departuresAfterTimes(_ train: Departure) -> some View {
        let departure = Text(PATCOClock.timeText(train.departureDate)).font(.headline.monospacedDigit())
        let arrival = Text("Arrives \(PATCOClock.timeText(train.arrivalDate, relativeTo: train.departureDate))")
            .font(.subheadline)
            .foregroundStyle(.secondary)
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
                        Button("Set time") {
                            targetTime = draftTargetTime
                            showsTimePicker = false
                        }
                        .buttonStyle(PATCOToolbarButtonStyle())
                        .accessibilityIdentifier("schedule.setArrivalTime")
                    }.patcoFlatToolbar()
                }
        }
        .presentationBackground(Color.patcoWine)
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
        Picker(title, selection: selection) {
            Text("Choose station").tag(nil as Station.ID?)
            ForEach(stations.filter { $0.id != excluding }) { station in
                Text(station.name).tag(Optional(station.id))
            }
        }
        .accessibilityIdentifier(identifier)
        .onChange(of: selection.wrappedValue) { _, _ in clearResults() }
    }


    private func search() {
        clearResults()
        earlierTrainExpanded = true
        guard let targetTime,
              let origin = stations.first(where: { $0.id == originID }),
              let destination = stations.first(where: { $0.id == destinationID }),
              origin.id != destination.id else { return }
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

    private func planningResult(_ train: Departure, title: String?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
            Text("\(train.origin.name) → \(train.destination.name)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            timeRow("Scheduled departure", train.departureDate)
            timeRow("Scheduled arrival", train.arrivalDate)
            if let deadline = searchedTime {
                let difference = train.arrivalDate.timeIntervalSince(deadline)
                let minutes = Int(ceil(abs(difference) / 60))
                Text(minutes == 0 ? "At your target time" : "\(minutes) min \(difference > 0 ? "after" : "before") your target")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if train.isSpecialSchedule {
                Text("Special schedule").font(.caption).foregroundStyle(.secondary)
            }
            Button("View departure") {
                openDeparture(train)
            }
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
                .font(.title3.weight(.semibold)).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

}
