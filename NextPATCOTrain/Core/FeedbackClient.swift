import Foundation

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
