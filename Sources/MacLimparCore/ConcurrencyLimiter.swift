import Foundation
import Darwin

/// Enforces MacLimpar Rule #3: All heavy disk/hash/text/Vision operations MUST run on
/// `.utility` / `.background` queues with bounded concurrency (default 3) and Darwin BG I/O policy.
public actor ConcurrencyLimiter {
    public static let shared = ConcurrencyLimiter(maxConcurrent: 3)

    private let maxConcurrent: Int
    private var activeCount: Int = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    // Darwin kernel thread background throttling constants (<sys/resource.h>)
    private static let darwinPrioThread: Int32 = 3
    private static let darwinPrioBackground: Int32 = 0x1000

    public init(maxConcurrent: Int = 3) {
        self.maxConcurrent = max(2, min(4, maxConcurrent))
    }

    private func acquire() async {
        if activeCount < maxConcurrent {
            activeCount += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            activeCount = max(0, activeCount - 1)
        }
    }

    public func runUtility<T>(_ operation: @escaping () throws -> T) async throws -> T {
        await acquire()
        defer { release() }

        return try await Task.detached(priority: .utility) {
            // Apply macOS kernel background disk/CPU throttle on this worker thread
            _ = setpriority(Self.darwinPrioThread, 0, Self.darwinPrioBackground)
            return try operation()
        }.value
    }

    public func runUtilityAsync<T>(_ operation: @escaping () async throws -> T) async throws -> T {
        await acquire()
        defer { release() }

        return try await Task.detached(priority: .utility) {
            return try await operation()
        }.value
    }
}

public enum PhysicalFileInspector {
    /// Returns true physical allocated disk size (avoids sparse files & un-downloaded iCloud placeholders).
    public static func physicalAllocatedBytes(for url: URL) -> (bytes: Int64, isICloudPlaceholder: Bool, lastAccess: Date?) {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
            .contentAccessDateKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return (0, false, nil)
        }
        if values.isSymbolicLink == true {
            return (0, false, values.contentAccessDate)
        }
        if values.isUbiquitousItem == true,
           let status = values.ubiquitousItemDownloadingStatus,
           status == .notDownloaded {
            return (0, true, values.contentAccessDate)
        }
        if values.isRegularFile == true {
            let size = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
            return (size, false, values.contentAccessDate)
        }
        return (0, false, values.contentAccessDate)
    }

    /// Recursively measures physical allocated size of a directory without crossing symlink cycles.
    public static func directoryPhysicalBytes(at root: URL, maxEntries: Int = 60_000) -> Int64 {
        let single = physicalAllocatedBytes(for: root)
        if single.bytes > 0 { return single.bytes }

        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in true }
        ) else {
            return 0
        }

        var total: Int64 = 0
        var count = 0
        for case let fileURL as URL in enumerator {
            count += 1
            if count > maxEntries { break }
            let info = physicalAllocatedBytes(for: fileURL)
            if !info.isICloudPlaceholder {
                total += info.bytes
            }
        }
        return total
    }
}


/// Non-blocking, timeout-enforced subprocess helper that NEVER waits for TTY/stdin
/// and NEVER deadlocks on 64KB Unix pipe buffers.
public enum SafeSubprocessRunner {
    public static func run(
        executable: String,
        arguments: [String],
        extraEnv: [String: String] = [:],
        timeoutSeconds: TimeInterval = 4.0,
        captureStderr: Bool = false
    ) -> String? {
        guard !Thread.isMainThread else {
            // Hard safety assertion: never block the UI main thread on an external CLI!
            return nil
        }
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardInput = FileHandle.nullDevice

        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "dumb"
        env["NO_COLOR"] = "1"
        env["CLICOLOR"] = "0"
        env["MOLE_TEST_NO_AUTH"] = "1"
        for (k, v) in extraEnv { env[k] = v }
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        do {
            try proc.run()
        } catch {
            return nil
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            proc.terminate()
        }
        _ = group.wait(timeout: .now() + 1.0)

        let chosen = captureStderr ? errData : (outData.isEmpty ? errData : outData)
        return String(data: chosen, encoding: .utf8)
    }
}
