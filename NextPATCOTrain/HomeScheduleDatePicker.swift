import SwiftUI

struct HomeScheduleDatePicker: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedScheduleDate: Date
    @Binding var draftScheduleDate: Date
    let patcoCalendar: Calendar
    let lastSelectableScheduleDate: Date

    var body: some View {
        NavigationStack {
          ScrollView {
            VStack(spacing: 12) {
                DatePicker(
                    "Departure date",
                    selection: $draftScheduleDate,
                    in: patcoCalendar.startOfDay(for: Date())...lastSelectableScheduleDate,
                    displayedComponents: .date
                )
                .datePickerStyle(.graphical)
                .fixedSize(horizontal: false, vertical: true)
                .labelsHidden()
                .accessibilityLabel("Departure date")
                .environment(\.timeZone, patcoCalendar.timeZone)

                VStack(spacing: 12) {
                  HStack(spacing: 12) {
                    Button("Today") {
                        selectedScheduleDate = Date()
                        dismiss()
                    }
                    .buttonStyle(.bordered)

                    if let tomorrow = PATCOClock.nextScheduleDay(after: Date(), lastAvailableDate: lastSelectableScheduleDate) {
                        Button("Tomorrow") {
                            selectedScheduleDate = tomorrow
                            dismiss()
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("schedule.tomorrow")
                    }
                  }

                    Button("Show departures") {
                        selectedScheduleDate = draftScheduleDate
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.patcoWine)
                    .frame(maxWidth: .infinity)
                }
                .font(.subheadline.weight(.semibold))
            }
            .padding(16)
          }
            .background(Color.patcoPanel.ignoresSafeArea())
            .navigationTitle("Departure date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close date picker")
                }
            }
        }
        .tint(Color.patcoWine)
        .environment(\.colorScheme, .light)
        .presentationDetents([.height(620), .large])
    }

}
