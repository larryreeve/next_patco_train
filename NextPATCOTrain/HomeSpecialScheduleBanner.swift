import SwiftUI

struct HomeSpecialScheduleFailureBanner: View {
    let retained: Bool
    let openPATCO: () -> Void

    var body: some View {
        Button(action: openPATCO) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.patcoGold)
                VStack(alignment: .leading, spacing: 4) {
                    Text(retained ? "Showing saved special schedule" : "Special schedule not applied")
                        .font(.caption.weight(.semibold))
                    Text(retained ? "View latest special schedule PDF" : "Regular times shown · View PDF")
                        .font(.caption)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.bold))
            }
            .foregroundStyle(.white.opacity(0.88))
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Color.patcoGold.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.patcoGold.opacity(0.45)))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the source PDF in the app")
    }
}

#if DEBUG && targetEnvironment(simulator)
struct ScheduleWarningPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Special schedule notices").font(.title2.bold()).foregroundStyle(.white)
            HomeSpecialScheduleFailureBanner(retained: false, openPATCO: {})
            HomeSpecialScheduleFailureBanner(retained: true, openPATCO: {})
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.23, green: 0.02, blue: 0.06))
    }
}
#endif

struct HomeSpecialScheduleBanner: View {
    let schedule: ActiveSpecialSchedule
    let openSource: (URL) -> Void

    var body: some View {
        Button {
            openSource(schedule.sourceURL)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: schedule.hasUnconfirmedTimes ? "exclamationmark.triangle.fill" : "calendar.badge.checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.patcoGold)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text(schedule.hasUnconfirmedTimes ? "Clock-change schedule" : "Special schedule applied")
                        .font(.caption.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)

                    if schedule.hasUnconfirmedTimes {
                        Text("Some overnight departures aren't shown. Check PATCO's PDF for times.")
                            .font(.caption.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 3) {
                    Text("View PDF")
                        .font(.caption.weight(.bold))

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .accessibilityHidden(true)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(.white.opacity(0.88))
            .padding(.horizontal, 10)
            .padding(.vertical, schedule.hasUnconfirmedTimes ? 8 : 0)
            .frame(minHeight: 44)
            .background(Color.patcoGold.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.patcoGold.opacity(0.45), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the source PDF in the app")
    }

}
