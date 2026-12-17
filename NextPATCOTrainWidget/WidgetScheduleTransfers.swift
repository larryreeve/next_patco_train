import Foundation
import WidgetKit

// The serial delegate queue owns the session, including launch-time reconnection.
// Task descriptions survive extension termination; the store rejects superseded IDs.
final class WidgetScheduleTransfers: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = WidgetScheduleTransfers()
    static let identifier = "com.rhome.patconext.widget.schedules"
    private typealias Request = SpecialScheduleSnapshotStore.Request
    private struct Job: Codable {
        let request: Request
        let manual: UUID?
        let serviceDate: Date
        var pdf: SpecialScheduleLink?
        var parallelDays: [String]?
        var validator: String?
        var dates: [Date] { pdf.map { [$0.date] } ?? request.dates }
    }
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    private let store = SpecialScheduleSnapshotStore.shared
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.sharedContainerIdentifier = WidgetReachabilitySettings.suiteName
        config.sessionSendsLaunchEvents = true
        config.timeoutIntervalForResource = 45
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }()

    private final class Completion: @unchecked Sendable {
        let call: () -> Void
        init(_ call: @escaping () -> Void) { self.call = call }
    }
    private var completions: [Completion] = []
    private var reloadPending = false

    // The listing and each service-day PDF may all finish in the same wake.
    private func requestScheduleReload() {
        guard !reloadPending else { return }
        reloadPending = true
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.35) {
            self.queue.addOperation { self.flushScheduleReload() }
        }
    }

    private func flushScheduleReload() {
        guard reloadPending else { return }
        reloadPending = false
        guard !InstalledWidgets.current.isEmpty else { return }
        WidgetTimelinePolicy.markReload(scheduleOnly: true)
        WidgetRefreshHealth.recordReload(WidgetTimelinePolicy.scheduleReloadReason)
        InstalledWidgets.reload()
    }
    func reconnect(completion: @escaping () -> Void) {
        let callback = Completion(completion)
        Task {
            let installed = await InstalledWidgets.refresh()
            self.queue.addOperation {
                self.completions.append(callback)
                _ = self.session
                if installed.isEmpty {
                    self.session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
                }
            }
        }
    }

    func submit(manual: UUID? = nil, force: Bool = false) async {
        // A previous download may still be parsing on the delegate queue.
        // Bound the handoff, leaving the queued job alive if the caller stops waiting.
        _ = await RefreshDeadline<Bool>.wait(nanoseconds: 250_000_000) {
            await withCheckedContinuation { continuation in
                self.queue.addOperation {
                    self.submitNow(manual: manual, force: force)
                    continuation.resume(returning: true)
                }
            }
        }
    }

    private func submitNow(manual: UUID?, force: Bool) {
        guard !InstalledWidgets.current.isEmpty else { return }
        // Reattach to downloads from an earlier extension process even when
        // all service days are throttled and no new task will be created.
        _ = session
        if let manual, WidgetRefreshState.pendingScheduleCheck() != manual { return }
        let now = Date()
        do {
            let forced = force || manual != nil
            guard let request = try store.begin(dates: SpecialScheduleSnapshot.window(now),
                now: now, interval: SpecialScheduleRefreshPolicy.widgetInterval,
                force: forced, background: true) else { return }
            WidgetRefreshHealth.recordActivity(.scheduleStart, reason: forced ? "Manual" : "Automatic",
                                               transfer: request.id, dates: request.dates)
            if let manual { WidgetRefreshState.submittedScheduleCheck(manual) }
            var job = Job(request: request, manual: manual, serviceDate: now)
            // Queue known PDFs in the same wake as the listing. New, replaced
            // and forced checks still use the full listing-first path.
            var links: [(SpecialScheduleLink, String?)] = []
            if !forced, let snapshot = try? store.read() {
                links = request.dates.compactMap { date in
                    let key = SpecialScheduleSnapshot.key(date)
                    guard let day = snapshot.days[key], day.requestID == request.id,
                          let link = day.knownPDF, SpecialScheduleSnapshot.key(link.date) == key else { return nil }
                    return (link, SpecialScheduleCheck.strongETag(day.lastCheck?.pdfETag))
                }
                job.parallelDays = links.map { SpecialScheduleSnapshot.key($0.0.date) }
            }
            do { try start(job) } catch { fail(job, error: error); return }
            for (link, validator) in links {
                var pdf = job
                pdf.pdf = link
                pdf.validator = validator
                do { try start(pdf) } catch { fail(pdf, error: error) }
            }
            SharedWidgetDiagnostics.record("Schedule transfer submitted",
                detail: "\(request.id); \(request.dates.count) service days; manual: \(forced)")
        } catch {
            SharedWidgetDiagnostics.record("Schedule submission failed", detail: error.localizedDescription)
        }
    }

    private func start(_ job: Job) throws {
        guard !InstalledWidgets.current.isEmpty else { return }
        let url = job.pdf?.url ?? PATCOSpecialScheduleLoader.schedulesURL
        guard url.scheme?.lowercased() == "https",
              ["www.ridepatco.org", "ridepatco.org", "www.drpa.org", "drpa.org"].contains(url.host?.lowercased() ?? "")
        else { throw URLError(.unsupportedURL) }
        let description = try JSONEncoder().encode(job).base64EncodedString()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: job.pdf == nil ? 12 : 18)
        if let validator = job.validator { request.setValue(validator, forHTTPHeaderField: "If-None-Match") }
        let task = session.downloadTask(with: request)
        task.taskDescription = description
        task.resume()
        if job.pdf != nil {
            progress(job, job.parallelDays == nil ? "PDF queued" : "PDF queued alongside listing")
        }
    }

    private func progress(_ job: Job, _ message: String) {
        WidgetRefreshHealth.recordActivity(.scheduleProgress, reason: message,
                                           transfer: job.request.id, dates: job.dates)
    }

    private func pair(_ job: Job, link: SpecialScheduleLink, step: SpecialScheduleSnapshot.PDFStep) {
        do {
            if let batch = try store.pairPDF(step, link: link, requestID: job.request.id) {
                finish(job, batch: batch, failure: batch.failedDates.isEmpty ? nil : batch.checks.values.first?.stage)
            }
        } catch {
            var fallback = job
            fallback.parallelDays = nil
            fail(fallback, error: error)
        }
    }

    private func job(for task: URLSessionTask) -> Job? {
        guard let text = task.taskDescription, let data = Data(base64Encoded: text) else { return nil }
        return try? JSONDecoder().decode(Job.self, from: data)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard !InstalledWidgets.current.isEmpty else { return }
        guard let job = job(for: downloadTask) else {
            SharedWidgetDiagnostics.record("Schedule download missing job", detail: "Task \(downloadTask.taskIdentifier)")
            return
        }
        do {
            guard let response = downloadTask.response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            // Bodyless responses are handled once, in didCompleteWithError.
            if response.statusCode == 304 { return }
            guard (200..<300).contains(response.statusCode) else { throw URLError(.badServerResponse) }
            let data = try Data(contentsOf: location, options: .mappedIfSafe)
            if let link = job.pdf {
                let key = SpecialScheduleSnapshot.key(link.date)
                let tag = SpecialScheduleCheck.strongETag(response.value(forHTTPHeaderField: "ETag"))
                guard let day = try store.read().days[key], day.requestID == job.request.id else { return }
                if job.parallelDays != nil, day.knownPDF == link, let expected = day.lastCheck?.fingerprint,
                   PATCOSpecialScheduleLoader.pdfFingerprint(data) == expected {
                    progress(job, "PDF received; fingerprint matched")
                    pair(job, link: link, step: .validated(expected, tag))
                    return
                }
                progress(job, "PDF received; parsing")
                var (schedule, check) = try autoreleasepool {
                    try PATCOSpecialScheduleLoader.parseCheckedPDF(data: data, link: link)
                }
                check.pdfETag = tag
                if job.parallelDays != nil {
                    pair(job, link: link, step: .parsed(schedule, check))
                    return
                }
                finish(job, batch: .init(schedules: [schedule], completedDates: job.dates,
                                         checks: [key: check]))
                return
            }
            let calendar = PATCOClock.calendar
            let url = PATCOSpecialScheduleLoader.schedulesURL
            let links = try PATCOSpecialScheduleLoader.validatedScheduleLinks(
                from: String(decoding: data, as: UTF8.self), baseURL: url, calendar: calendar)
            progress(job, "Listing validated")
            let snapshot = try store.read()
            var batch = SpecialScheduleBatch()
            for date in job.dates {
                let key = SpecialScheduleSnapshot.key(date)
                guard snapshot.days[key]?.requestID == job.request.id else { continue }
                if let link = links.first(where: { calendar.isDate($0.date, inSameDayAs: date) }) {
                    var pdf = job
                    pdf.pdf = link
                    if job.parallelDays?.contains(key) == true, snapshot.days[key]?.knownPDF == link {
                        pair(pdf, link: link, step: .listed)
                        continue
                    }
                    pdf.parallelDays = nil
                    do { try start(pdf) } catch { fail(pdf, error: error) }
                } else {
                    batch.completedDates.append(date)
                    batch.checks[key] = .init(stage: "No special schedule listed",
                        detail: "The validated listing has no PDF for this date.", sourceURL: url)
                }
            }
            if !batch.completedDates.isEmpty { finish(job, batch: batch) }
        } catch { fail(job, error: error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !InstalledWidgets.current.isEmpty else { return }
        if error == nil, let response = task.response as? HTTPURLResponse, response.statusCode == 304,
           let job = job(for: task) {
            guard let link = job.pdf, job.parallelDays != nil, let validator = job.validator else {
                fail(job, error: URLError(.badServerResponse))
                return
            }
            guard
                  let day = try? store.read().days[SpecialScheduleSnapshot.key(link.date)],
                  day.requestID == job.request.id else { return }
            guard response.value(forHTTPHeaderField: "ETag") == validator,
                  day.knownPDF == link, day.lastCheck?.pdfETag == validator,
                  let hash = day.lastCheck?.fingerprint else {
                var retry = job
                retry.validator = nil
                do { try start(retry) } catch { fail(retry, error: error) }
                return
            }
            progress(job, "PDF unchanged (304); download avoided")
            pair(job, link: link, step: .unchanged(hash))
            return
        }
        guard let error else { return }
        guard let job = job(for: task) else {
            SharedWidgetDiagnostics.record("Schedule error missing job", detail: "Task \(task.taskIdentifier): \(error.localizedDescription)")
            return
        }
        fail(job, error: error)
    }

    private func fail(_ job: Job, error: Error) {
        let check = (error as? SpecialScheduleCheckFailure)?.check ?? SpecialScheduleCheck(
            stage: job.pdf == nil ? "Listing check failed" : "PDF download failed",
            detail: error.localizedDescription, sourceURL: job.pdf?.url ?? PATCOSpecialScheduleLoader.schedulesURL)
        if let link = job.pdf, job.parallelDays != nil {
            progress(job, "\(check.stage) (\((error as NSError).code))")
            pair(job, link: link, step: .failed(check))
            return
        }
        let checks = Dictionary(uniqueKeysWithValues: job.dates.map { (SpecialScheduleSnapshot.key($0), check) })
        let cause = error as NSError
        finish(job, batch: .init(failedDates: job.dates, checks: checks),
               failure: "\(check.stage) (\(cause.domain) \(cause.code))")
    }

    private func finish(_ job: Job, batch: SpecialScheduleBatch, failure: String? = nil) {
        let dates = batch.completedDates + batch.failedDates
        let stage = job.pdf == nil ? "Listing" : "PDF"
        do {
            let request = Request(id: job.request.id, dates: dates)
            let result = try store.completeReporting(request, batch: batch, now: Date(), changesOnly: true)
            // Replaced days were recorded at handoff. A late callback cannot
            // claim the newer request's verification or manual feedback.
            guard !result.accepted.isEmpty else { return }
            var reload = result.reload
            let failed = result.accepted.filter { batch.failedDates.contains($0) }
            let outcome = "\(stage): \(result.accepted.count - failed.count) verified, \(failed.count) failed"
                + (failure.map { "; " + $0 } ?? "")
            WidgetRefreshHealth.recordActivity(.scheduleResult, reason: outcome,
                transfer: request.id, dates: result.accepted, failed: failed)
            if let id = job.manual, WidgetRefreshState.isLatestRefresh(id),
               let today = result.accepted.first(where: { PATCOClock.calendar.isDate($0, inSameDayAs: job.serviceDate) }) {
                WidgetRefreshState.recordScheduleRefresh(succeeded: !failed.contains(today), id: id)
                reload = true
            }
            SharedWidgetDiagnostics.record("Schedule transfer completed",
                detail: "\(request.id); \(outcome)")
            if reload { requestScheduleReload() }
        } catch {
            WidgetRefreshHealth.recordActivity(.scheduleResult, reason: "\(stage) cache write failed: \((error as NSError).code)",
                                               transfer: job.request.id, dates: dates, failed: dates)
            SharedWidgetDiagnostics.record("Schedule commit failed", detail: error.localizedDescription)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        flushScheduleReload()
        let callbacks = completions
        completions.removeAll()
        SharedStorageExecutor.enqueue {
            DispatchQueue.main.async { callbacks.forEach { $0.call() } }
        }
    }
}
