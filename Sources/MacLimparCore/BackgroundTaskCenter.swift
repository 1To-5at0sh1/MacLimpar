import Foundation
import Combine

public enum BackgroundJobStatus: String, Codable {
    case queued
    case running
    case completed
    case cancelled
}

public struct BackgroundJob: Identifiable, Equatable {
    public let id: UUID
    public let key: String
    public let module: ModuleIdentifier
    public let title: String
    public var stepDetail: String
    public var progress: Double
    public var status: BackgroundJobStatus
    public let createdAt: Date
    public var finishedAt: Date?
    public var resultSummary: String?

    public init(
        id: UUID = UUID(),
        key: String,
        module: ModuleIdentifier,
        title: String,
        stepDetail: String,
        progress: Double = 0.0,
        status: BackgroundJobStatus = .queued,
        createdAt: Date = Date(),
        finishedAt: Date? = nil,
        resultSummary: String? = nil
    ) {
        self.id = id
        self.key = key
        self.module = module
        self.title = title
        self.stepDetail = stepDetail
        self.progress = progress
        self.status = status
        self.createdAt = createdAt
        self.finishedAt = finishedAt
        self.resultSummary = resultSummary
    }
}

/// Thread-safe progress reporter passed into background scan workers.
/// Throttles UI updates to ~12 Hz so SwiftUI progress bars animate smoothly with zero MainActor flooding.
public final class JobProgressReporter {
    public let jobID: UUID
    private let lock = NSLock()
    private var _isCancelled: Bool = false
    private var lastReportTime: TimeInterval = 0
    private let onUpdate: (Double, String) -> Void

    public init(jobID: UUID, onUpdate: @escaping (Double, String) -> Void) {
        self.jobID = jobID
        self.onUpdate = onUpdate
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isCancelled
    }

    public func markCancelled() {
        lock.lock()
        _isCancelled = true
        lock.unlock()
    }

    public func report(_ fraction: Double, _ detail: String, force: Bool = false) {
        let now = Date().timeIntervalSince1970
        lock.lock()
        if _isCancelled {
            lock.unlock()
            return
        }
        let shouldEmit = force || fraction >= 0.99 || (now - lastReportTime) >= 0.08
        if shouldEmit {
            lastReportTime = now
        }
        lock.unlock()

        if shouldEmit {
            let clamped = min(1.0, max(0.02, fraction))
            onUpdate(clamped, detail)
        }
    }
}

/// Global multithreaded background task scheduler & queue manager.
/// - Runs up to `maxConcurrentJobs = 2` background tasks in parallel on `.utility` QoS.
/// - Additional jobs enter `.queued` state automatically and execute in FIFO order.
/// - Completely decoupled from SwiftUI view lifecycles: switching tabs NEVER interrupts a scan!
@MainActor
public final class BackgroundTaskCenter: ObservableObject {
    public static let shared = BackgroundTaskCenter()

    @Published public private(set) var jobs: [BackgroundJob] = []
    public let maxConcurrentJobs: Int = 2

    private var pendingClosures: [UUID: (JobProgressReporter) async -> String] = [:]
    private var activeReporters: [UUID: JobProgressReporter] = [:]
    private var activeHandles: [UUID: Task<Void, Never>] = [:]

    private init() {}

    public var activeOrQueuedJobs: [BackgroundJob] {
        jobs.filter { $0.status == .running || $0.status == .queued }
    }

    public var recentCompletedJobs: [BackgroundJob] {
        Array(jobs.filter { $0.status == .completed || $0.status == .cancelled }.prefix(6))
    }

    public func runningOrQueuedJob(for module: ModuleIdentifier) -> BackgroundJob? {
        jobs.first { $0.module == module && ($0.status == .running || $0.status == .queued) }
    }

    public func isKeyActive(_ key: String) -> Bool {
        jobs.contains { $0.key == key && ($0.status == .running || $0.status == .queued) }
    }

    @discardableResult
    public func enqueue(
        key: String,
        module: ModuleIdentifier,
        title: String,
        initialStep: String,
        work: @escaping (JobProgressReporter) async -> String
    ) -> UUID? {
        // Prevent duplicate concurrent clicks on the exact same job key
        if isKeyActive(key) { return nil }

        let id = UUID()
        let job = BackgroundJob(
            id: id,
            key: key,
            module: module,
            title: title,
            stepDetail: initialStep,
            progress: 0.02,
            status: .queued
        )
        jobs.insert(job, at: 0)
        pendingClosures[id] = work
        pumpQueue()
        return id
    }

    public func cancelJob(_ id: UUID) {
        activeReporters[id]?.markCancelled()
        activeHandles[id]?.cancel()
        activeReporters.removeValue(forKey: id)
        activeHandles.removeValue(forKey: id)
        pendingClosures.removeValue(forKey: id)

        if let idx = jobs.firstIndex(where: { $0.id == id }) {
            jobs[idx].status = .cancelled
            jobs[idx].finishedAt = Date()
            jobs[idx].stepDetail = LocalizationManager.shared.tr("已手动取消", "已手動取消", "Cancelled")
        }
        pumpQueue()
    }

    public func clearFinishedJobs() {
        jobs.removeAll { $0.status == .completed || $0.status == .cancelled }
    }

    private func pumpQueue() {
        let runningCount = jobs.filter { $0.status == .running }.count
        guard runningCount < maxConcurrentJobs else { return }

        let slots = maxConcurrentJobs - runningCount
        // Pick oldest `.queued` jobs first (FIFO scheduling)
        let queuedIndices = jobs.indices.reversed().filter { jobs[$0].status == .queued }

        for idx in queuedIndices.prefix(slots) {
            let jobID = jobs[idx].id
            guard let workClosure = pendingClosures.removeValue(forKey: jobID) else { continue }
            jobs[idx].status = .running

            let reporter = JobProgressReporter(jobID: jobID) { [weak self] frac, step in
                Task { @MainActor [weak self] in
                    guard let self = self,
                          let jIdx = self.jobs.firstIndex(where: { $0.id == jobID }),
                          self.jobs[jIdx].status == .running else { return }
                    self.jobs[jIdx].progress = frac
                    self.jobs[jIdx].stepDetail = step
                }
            }
            activeReporters[jobID] = reporter

            let handle = Task.detached(priority: .utility) {
                let summary = await workClosure(reporter)
                await MainActor.run {
                    let center = BackgroundTaskCenter.shared
                    center.activeReporters.removeValue(forKey: jobID)
                    center.activeHandles.removeValue(forKey: jobID)
                    if let jIdx = center.jobs.firstIndex(where: { $0.id == jobID }),
                       center.jobs[jIdx].status == .running {
                        center.jobs[jIdx].progress = 1.0
                        center.jobs[jIdx].status = reporter.isCancelled ? .cancelled : .completed
                        center.jobs[jIdx].finishedAt = Date()
                        center.jobs[jIdx].resultSummary = summary
                        center.jobs[jIdx].stepDetail = summary
                    }
                    center.pumpQueue()
                }
            }
            activeHandles[jobID] = handle
        }
    }
}
