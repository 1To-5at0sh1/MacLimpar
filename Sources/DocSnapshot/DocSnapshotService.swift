import Foundation
import CoreServices
import Compression
import MacLimparCore
import DedupEngine

public enum DiffLineKind: String, Hashable {
    case unchanged
    case removed
    case inserted
}

public struct DiffParagraphLine: Identifiable, Hashable {
    public let id: UUID
    public let kind: DiffLineKind
    public let text: String

    public init(id: UUID = UUID(), kind: DiffLineKind, text: String) {
        self.id = id
        self.kind = kind
        self.text = text
    }
}

/// Module 4: Opt-In Document Version Snapshots & `CollectionDifference` Plain-Text Red/Green Diff.
/// - Default OFF (0 background threads, app quits completely on window close when OFF).
/// - Strictly watches ONLY user-added work folders (hard-blocks `/` or `/Users` full-disk watching).
/// - Enforces anti-bloat quotas: <= 50 MB per file, <= 20 versions per file, <= 2 GB total LZFSE CAS store.
public final class DocSnapshotService: ObservableObject {
    public static let shared = DocSnapshotService()

    @Published public var isMonitoringEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isMonitoringEnabled, forKey: "maclimpar.snapshots.enabled")
            if isMonitoringEnabled { startWatching() } else { stopWatching() }
        }
    }
    @Published public private(set) var watchedFolders: [String]
    @Published public private(set) var snapshots: [DatabaseActor.SnapshotRow] = []

    public let maxSingleFileBytes: Int64 = 50 * 1024 * 1024
    public let maxVersionsPerDocument: Int = 20
    public let maxTotalQuotaBytes: Int64 = 2 * 1024 * 1024 * 1024
    public let minSnapshotIntervalSeconds: TimeInterval = 300 // 5 minutes

    private let trackedExtensions: Set<String> = ["docx", "pptx", "xlsx", "md", "txt"]
    private let blobsDir: URL
    private var eventStream: FSEventStreamRef?
    private var lastSnapshotTimestampByPath: [String: Date] = [:]

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MacLimpar/Snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.blobsDir = base

        self.watchedFolders = UserDefaults.standard.stringArray(forKey: "maclimpar.snapshots.folders") ?? []
        self.isMonitoringEnabled = UserDefaults.standard.bool(forKey: "maclimpar.snapshots.enabled")
        if isMonitoringEnabled { startWatching() }
        Task { await reloadSnapshots() }
    }

    @MainActor
    public func reloadSnapshots(forFile path: String? = nil) async {
        self.snapshots = await DatabaseActor.shared.listSnapshots(forFile: path)
    }

    @MainActor
    public func addWatchedFolder(_ url: URL) -> Bool {
        let path = (url.path as NSString).resolvingSymlinksInPath
        // Hard block full-disk or root watching!
        if path == "/" || path == "/Users" || path == NSHomeDirectory() || path.hasPrefix("/System") {
            return false
        }
        guard !watchedFolders.contains(path) else { return true }
        watchedFolders.append(path)
        UserDefaults.standard.set(watchedFolders, forKey: "maclimpar.snapshots.folders")
        if isMonitoringEnabled {
            stopWatching()
            startWatching()
            Task { await performInitialSweep(in: url) }
        }
        return true
    }

    @MainActor
    public func removeWatchedFolder(_ path: String) {
        watchedFolders.removeAll { $0 == path }
        UserDefaults.standard.set(watchedFolders, forKey: "maclimpar.snapshots.folders")
        if isMonitoringEnabled {
            stopWatching()
            startWatching()
        }
    }

    private func startWatching() {
        stopWatching()
        guard !watchedFolders.isEmpty else { return }

        let pathsCF = watchedFolders as CFArray
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { (_, clientInfo, _, eventPaths, _, _) in
            guard let info = clientInfo else { return }
            let service = Unmanaged<DocSnapshotService>.fromOpaque(info).takeUnretainedValue()
            guard let paths = (Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as NSArray) as? [String] else { return }
            for p in paths {
                service.handleFileEvent(path: p)
            }
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagNoDefer
        )

        if let stream = FSEventStreamCreate(nil, callback, &context, pathsCF, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2.0, flags) {
            eventStream = stream
            FSEventStreamSetDispatchQueue(stream, DispatchQueue.global(qos: .utility))
            FSEventStreamStart(stream)
        }
    }

    private func stopWatching() {
        if let stream = eventStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            eventStream = nil
        }
    }

    private func handleFileEvent(path: String) {
        let url = URL(fileURLWithPath: path)
        guard trackedExtensions.contains(url.pathExtension.lowercased()) else { return }
        if url.lastPathComponent.hasPrefix("~$") || url.lastPathComponent.hasPrefix(".") { return } // Skip Office lock files

        let now = Date()
        if let last = lastSnapshotTimestampByPath[path], now.timeIntervalSince(last) < minSnapshotIntervalSeconds {
            return
        }
        lastSnapshotTimestampByPath[path] = now
        Task { await captureSnapshotIfChanged(url: url) }
    }

    public func performInitialSweep(in folder: URL) async {
        let matchedURLs: [URL] = {
            guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
            return enumerator.allObjects.compactMap { $0 as? URL }.filter { trackedExtensions.contains($0.pathExtension.lowercased()) }
        }()
        for fileURL in matchedURLs {
            await captureSnapshotIfChanged(url: fileURL)
        }
    }

    public func captureSnapshotIfChanged(url: URL) async {
        guard let meta = APFSAndFileSafety.inspectRegularFile(at: url),
              meta.byteSize > 0,
              meta.byteSize <= maxSingleFileBytes else { return }

        let existing = await DatabaseActor.shared.listSnapshots(forFile: url.path)
        guard let sha = try? await ConcurrencyLimiter.shared.runUtility({
            try ExactDedupScanner.computeStreamingSHA256(url: url)
        }) else { return }

        if existing.first?.sha256 == sha { return } // Content unchanged -> skip!

        let plainText = (try? await ConcurrencyLimiter.shared.runUtility {
            OfficeTextExtractorAndSimHash.extractLeadingPlainText(from: url, maxChars: 24_000)
        }) ?? ""

        let storageKey = "\(sha).lzfse"
        let blobURL = blobsDir.appendingPathComponent(storageKey)
        if !FileManager.default.fileExists(atPath: blobURL.path) {
            _ = try? await ConcurrencyLimiter.shared.runUtility {
                let raw = try Data(contentsOf: url)
                let compressed = Self.compressLZFSE(raw) ?? raw
                try compressed.write(to: blobURL, options: .atomic)
            }
        }

        let row = DatabaseActor.SnapshotRow(
            id: UUID().uuidString,
            filePath: url.path,
            sha256: sha,
            storageKey: storageKey,
            textExcerpt: plainText,
            byteSize: meta.byteSize,
            createdAt: Date()
        )
        await DatabaseActor.shared.insertSnapshot(row)
        await enforceRetentionAndQuota(forFile: url.path)
        await reloadSnapshots()
    }

    /// Also lists macOS system `NSFileVersion.otherVersionsOfItem(at:)` versions seamlessly!
    public func readMacOSSystemVersions(for url: URL) -> [NSFileVersion] {
        NSFileVersion.otherVersionsOfItem(at: url) ?? []
    }

    /// Pure-text paragraph diff powered by Swift's standard `CollectionDifference` (`difference(from:)`).
    public static func computeParagraphDiff(olderText: String, newerText: String) -> [DiffParagraphLine] {
        let oldLines = olderText.components(separatedBy: .newlines)
        let newLines = newerText.components(separatedBy: .newlines)
        let diff = newLines.difference(from: oldLines)

        var removedOffsets = Set<Int>()
        var insertedByOffset: [Int: String] = [:]

        for change in diff {
            switch change {
            case let .remove(offset, _, _):
                removedOffsets.insert(offset)
            case let .insert(offset, element, _):
                insertedByOffset[offset] = element
            }
        }

        var output: [DiffParagraphLine] = []
        var oldIdx = 0
        var newIdx = 0

        while oldIdx < oldLines.count || newIdx < newLines.count {
            if removedOffsets.contains(oldIdx), oldIdx < oldLines.count {
                output.append(DiffParagraphLine(kind: .removed, text: oldLines[oldIdx]))
                oldIdx += 1
            } else if let ins = insertedByOffset[newIdx] {
                output.append(DiffParagraphLine(kind: .inserted, text: ins))
                newIdx += 1
            } else if oldIdx < oldLines.count && newIdx < newLines.count {
                output.append(DiffParagraphLine(kind: .unchanged, text: newLines[newIdx]))
                oldIdx += 1
                newIdx += 1
            } else if oldIdx < oldLines.count {
                output.append(DiffParagraphLine(kind: .removed, text: oldLines[oldIdx]))
                oldIdx += 1
            } else if newIdx < newLines.count {
                output.append(DiffParagraphLine(kind: .inserted, text: newLines[newIdx]))
                newIdx += 1
            }
        }
        return output
    }

    private func enforceRetentionAndQuota(forFile path: String) async {
        let perFile = await DatabaseActor.shared.listSnapshots(forFile: path)
        if perFile.count > maxVersionsPerDocument {
            for stale in perFile.dropFirst(maxVersionsPerDocument) {
                await DatabaseActor.shared.deleteSnapshotRow(id: stale.id)
            }
        }

        let all = await DatabaseActor.shared.listSnapshots()
        var runningTotal: Int64 = 0
        for row in all {
            runningTotal += row.byteSize
            if runningTotal > maxTotalQuotaBytes {
                await DatabaseActor.shared.deleteSnapshotRow(id: row.id)
                try? FileManager.default.removeItem(at: blobsDir.appendingPathComponent(row.storageKey))
            }
        }
    }

    private static func compressLZFSE(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var dst = Data(count: data.count + 4096)
        let written = dst.withUnsafeMutableBytes { dstPtr -> Int in
            data.withUnsafeBytes { srcPtr -> Int in
                guard let dBase = dstPtr.bindMemory(to: UInt8.self).baseAddress,
                      let sBase = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(dBase, data.count + 4096, sBase, data.count, nil, COMPRESSION_LZFSE)
            }
        }
        return written > 0 ? dst.prefix(written) : nil
    }
}
