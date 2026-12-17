import SwiftUI

struct VisibleAlert: Identifiable {
    let id: String
    let title: String
    let url: URL?

    init?(_ alert: PATCOAlertItem) {
        guard let title = alert.displayTitle,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        self.title = title
        self.url = alert.url ?? URL(string: "https://www.ridepatco.org/schedules/alerts_more.asp")
        self.id = "\(title.lowercased())|\(alert.url?.absoluteString ?? "")"
    }
}

extension Array where Element == VisibleAlert {
    func relevant(to route: [Station], among stations: [Station], direction: String?) -> [VisibleAlert] {
        guard !route.isEmpty else { return self }

        func words(_ text: String) -> String {
            " " + text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map { $0 == "st" ? "street" : String($0) }
                .joined(separator: " ") + " "
        }
        let routeIDs = Set(route.map(\.id))
        let stationWords = stations.map { ($0.id, words($0.name)) }
        return filter { alert in
            let title = words(alert.title)
            let namedStations = stationWords.filter { title.contains($0.1) }
            let isSystemwide = [" all stations ", " systemwide ", " system wide ", " all trains "]
                .contains { title.contains($0) }
            if isSystemwide { return true }
            let east = title.contains(" eastbound ")
            let west = title.contains(" westbound ")
            if east != west, let direction, direction != (east ? "Eastbound" : "Westbound") {
                return false
            }
            // Multiple named stations can describe a segment, not just its endpoints.
            return namedStations.count != 1 || namedStations.contains { routeIDs.contains($0.0) }
        }
    }
}

struct AlertRow: View {
    let alert: VisibleAlert
    var lineLimit: Int? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "circle.fill")
                .font(.system(size: 6))
                .foregroundStyle(Color.patcoGold)
                .padding(.top, 7)

            if let url = alert.url {
                Link(destination: url) {
                    alertTitle
                }
            } else {
                alertTitle
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var alertTitle: some View {
        Text(alert.title)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.white)
            .lineLimit(lineLimit)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}
