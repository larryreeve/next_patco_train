import Foundation

enum FeedbackDiagnostics {
    static func report(version: String, osVersion: String, snapshot: SharedTripState.Snapshot?, now: Date,
                       specialSchedules: SpecialScheduleSnapshot? = nil) -> String {
        var lines = ["--- Diagnostics ---", "App: \(version)", "iOS: \(osVersion)",
                     "Generated: \(ISO8601DateFormatter().string(from: now))"]
        if let snapshot {
            lines += ["Source: last shared departure snapshot",
                      "Route: \(snapshot.origin.name) to \(snapshot.destination.name)",
                      "Snapshot age: \(max(0, Int(now.timeIntervalSince(snapshot.preparedAt)))) sec",
                      "Route revision: \(snapshot.routeRevision)",
                      "Schedule version: \(snapshot.scheduleVersion ?? "Unknown")",
                      "Schedule expired: \(snapshot.isScheduleExpired(at: now) ? "Yes" : "No")",
                      "Departure count: \(snapshot.departures.count)",
                      "Special schedules cached: \(snapshot.specialSchedules.count)"]
            if let guidance = snapshot.guidance {
                lines += ["Estimate source: \(guidance.estimateSource)",
                          "Travel mode: \(guidance.mode.map { String(describing: $0) } ?? "At station")",
                          "Travel estimate: \(guidance.travelMinutes) min",
                          "Location age: \(max(0, Int(now.timeIntervalSince(guidance.location.timestamp)))) sec",
                          "Location accuracy: \(Int(guidance.location.location.horizontalAccuracy)) m",
                          "Estimate fetched: \(guidance.estimateFetchedAt.map { ISO8601DateFormatter().string(from: $0) } ?? "Unknown")",
                          "Guidance expires: \(ISO8601DateFormatter().string(from: guidance.expirationDate))",
                          "Guidance expired: \(now >= guidance.expirationDate ? "Yes" : "No")"]
            } else { lines.append("Travel guidance: unavailable") }
        } else { lines.append("Shared departure snapshot: unavailable") }
        lines.append("Widget on-screen redraw: not confirmed by diagnostics")
        if let latest = specialSchedules?.days.sorted(by: {
            ($0.value.lastAttemptAt ?? .distantPast) > ($1.value.lastAttemptAt ?? .distantPast)
        }).first {
            let day = latest.value
            lines += ["Last special schedule service date: \(latest.key)",
                      "Last check: \(day.lastAttemptAt.map { ISO8601DateFormatter().string(from: $0) } ?? "Unknown")",
                      "Check result: \(day.lastCheck?.stage ?? (day.failed ? "Failed" : "Succeeded"))",
                      "Cached schedule: \(day.schedule?.title ?? "None")"]
            if let url = day.lastCheck?.sourceURL ?? day.schedule?.sourceURL { lines.append("Special schedule source: \(url.absoluteString)") }
            if let check = day.lastCheck {
                lines.append("Check detail: \(check.detail.prefix(400))")
                if let reader = check.reader { lines.append("PDF reader: \(reader)") }
            }
            lines.append("Cached data does not confirm application to the displayed route.")
        } else { lines.append("Last special schedule check: unavailable") }
        return lines.joined(separator: "\n")
    }
}

struct FeedbackSubmission: Encodable {
    let subject = "Next PATCO Train feedback"
    let category: String
    let message: String
    let appVersion: String
    let iosVersion: String
}

struct FeedbackClient {
    var session: URLSession = .shared

    func send(_ submission: FeedbackSubmission) async throws {
        var request = URLRequest(url: URL(string: "https://formspree.io/f/xqpqndzl")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(submission)
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode),
              (try? JSONDecoder().decode(Receipt.self, from: data))?.ok == true else {
            throw SubmissionError.notAccepted
        }
    }

    private struct Receipt: Decodable { let ok: Bool }
    private enum SubmissionError: Error { case notAccepted }
}
