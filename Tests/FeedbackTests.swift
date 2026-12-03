import XCTest
@testable import PATCOLogic

final class FeedbackTests: XCTestCase {
    func testFeatureRequestCategoryIsPreservedInPayload() throws {
        let value = FeedbackSubmission(category: "Suggestion", message: "Add favorite stations", appVersion: "1.4.0 (72)", iosVersion: "27")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: String])
        XCTAssertEqual(json["category"], "Suggestion")
        XCTAssertEqual(json["message"], "Add favorite stations")
    }

    func testPayloadContainsOnlyFeedbackAndVersions() throws {
        let value = FeedbackSubmission(category: "Suggestion", message: "Test", appVersion: "1.4.0 (67)", iosVersion: "27")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: String])
        XCTAssertEqual(Set(json.keys), ["subject", "category", "message", "appVersion", "iosVersion"])
        XCTAssertEqual(json["subject"], "Next PATCO Train feedback")
    }

    func testOnlyConfirmedSuccessIsAccepted() async throws {
        for status in [200, 400, 429, 500] {
            for receipt in ["{\"ok\":true}", "{\"ok\":false}", "<html>CAPTCHA</html>"] {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [FeedbackStub.self]
                configuration.httpAdditionalHeaders = ["X-Test-Status": String(status), "X-Test-Receipt": receipt]
                let session = URLSession(configuration: configuration)
                defer { session.invalidateAndCancel() }
                do {
                    try await FeedbackClient(session: session).send(.init(category: "Suggestion", message: "Test", appVersion: "1", iosVersion: "27"))
                    XCTAssertEqual(status, 200)
                    XCTAssertEqual(receipt, "{\"ok\":true}")
                } catch {
                    XCTAssertFalse(status == 200 && receipt == "{\"ok\":true}")
                }
            }
        }
    }
}

private final class FeedbackStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTAssertEqual(request.url?.absoluteString, "https://formspree.io/f/xqpqndzl")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        let status = Int(request.value(forHTTPHeaderField: "X-Test-Status") ?? "500")!
        let receipt = request.value(forHTTPHeaderField: "X-Test-Receipt") ?? ""
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(receipt.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
