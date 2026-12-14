import UIKit

protocol IntakeDownloading: AnyObject {
    func start(_ request: URLRequest, jobID: UUID)
    func cancel(jobID: UUID)
}

/// 下载交给系统进程，回调在主线程串行交付。
final class IntakeBackgroundDownloads: NSObject, URLSessionDownloadDelegate {
    static let identifier = "com.stockmanager.intake.results"
    @MainActor static let shared = IntakeBackgroundDownloads()

    @MainActor var onResult: ((UUID, Data, URLResponse) -> Void)?
    @MainActor private var completion: (() -> Void)?
    @MainActor private var eventsFinished = false
    @MainActor private var pendingOperations = 0
    @MainActor private var finished: [UUID: UUID] = [:]
    @MainActor private var requested: [UUID: UUID] = [:]
    @MainActor private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.timeoutIntervalForResource = 15 * 60
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()

    private struct Transfer {
        let jobID: UUID
        let generation: UUID

        var description: String { "\(jobID.uuidString)/\(generation.uuidString)" }

        init(jobID: UUID, generation: UUID = UUID()) {
            self.jobID = jobID
            self.generation = generation
        }

        init?(_ task: URLSessionTask) {
            let parts = task.taskDescription?.split(separator: "/") ?? []
            guard parts.count == 2, let jobID = UUID(uuidString: String(parts[0])),
                  let generation = UUID(uuidString: String(parts[1])) else { return nil }
            self.init(jobID: jobID, generation: generation)
        }
    }

    @MainActor func reconnect(completion: @escaping () -> Void) {
        self.completion = completion
        eventsFinished = false
        _ = session
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // URLSession 只保证文件在这个回调返回前存在。
        guard let transfer = Transfer(downloadTask), let response = downloadTask.response,
              let data = try? Data(contentsOf: location) else { return }
        MainActor.assumeIsolated {
            finished[transfer.jobID] = transfer.generation
            release(transfer)
            onResult?(transfer.jobID, data, response)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let transfer = Transfer(task) {
            MainActor.assumeIsolated { release(transfer) }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            eventsFinished = true
            completeEventsIfReady()
        }
    }

    @MainActor private func release(_ transfer: Transfer) {
        if requested[transfer.jobID] == transfer.generation { requested[transfer.jobID] = nil }
    }

    @MainActor private func completeEventsIfReady() {
        guard eventsFinished, pendingOperations == 0, let done = completion else { return }
        completion = nil
        done()
    }

    @MainActor private func withTasks(_ process: @escaping @MainActor ([URLSessionTask]) -> Void) {
        pendingOperations += 1
        let app = UIApplication.shared
        var handoff = UIBackgroundTaskIdentifier.invalid
        let endHandoff: @MainActor @Sendable () -> Void = {
            guard handoff != .invalid else { return }
            app.endBackgroundTask(handoff)
            handoff = .invalid
        }
        // 等系统返回已有任务时，保留这次交接所需的短暂执行时间。
        if app.applicationState == .background {
            handoff = app.beginBackgroundTask(withName: "ai-intake-download", expirationHandler: endHandoff)
        }
        session.getAllTasks { [weak self] tasks in
            Task { @MainActor in
                defer { endHandoff() }
                guard let self else { return }
                process(tasks)
                self.pendingOperations -= 1
                self.completeEventsIfReady()
            }
        }
    }
}

extension IntakeBackgroundDownloads: IntakeDownloading {
    func start(_ request: URLRequest, jobID: UUID) {
        MainActor.assumeIsolated {
            guard requested[jobID] == nil else { return }
            let transfer = Transfer(jobID: jobID)
            requested[jobID] = transfer.generation
            withTasks { [weak self] tasks in
                guard let self, self.requested[jobID] == transfer.generation else { return }
                if let existing = tasks.lazy.filter({ $0.state == .running }).compactMap(Transfer.init)
                    .first(where: { $0.jobID == jobID && $0.generation != self.finished[jobID] }) {
                    self.requested[jobID] = existing.generation
                    return
                }
                let task = self.session.downloadTask(with: request)
                task.taskDescription = transfer.description
                task.resume()
            }
        }
    }

    func cancel(jobID: UUID) {
        MainActor.assumeIsolated {
            requested[jobID] = nil
            withTasks { [weak self] tasks in
                guard let self, self.requested[jobID] == nil else { return }
                for task in tasks where Transfer(task)?.jobID == jobID { task.cancel() }
            }
        }
    }
}

final class IntakeApplicationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == IntakeBackgroundDownloads.identifier else {
            completionHandler()
            return
        }
        IntakeBackgroundDownloads.shared.reconnect(completion: completionHandler)
    }
}
