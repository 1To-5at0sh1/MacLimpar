import Foundation
import CryptoKit
import MacLimparCore

public struct DuplicateGroup: Identifiable, Hashable {
    public let id: String
    public let sha256: String
    public let eachFileBytes: Int64
    public let isAPFSSharedBlockGroup: Bool
    public let retainedFileURL: URL
    public var duplicateCandidates: [CleanupCandidate]

    public init(
        id: String,
        sha256: String,
        eachFileBytes: Int64,
        isAPFSSharedBlockGroup: Bool,
        retainedFileURL: URL,
        duplicateCandidates: [CleanupCandidate]
    ) {
        self.id = id
        self.sha256 = sha256
        self.eachFileBytes = eachFileBytes
        self.isAPFSSharedBlockGroup = isAPFSSharedBlockGroup
        self.retainedFileURL = retainedFileURL
        self.duplicateCandidates = duplicateCandidates
    }
}

public struct ExactDedupResult {
    /// Normal duplicate groups that genuinely free physical disk space when trashed
    public var reclaimableGroups: [DuplicateGroup]
    /// Separate tab/column: APFS Clone groups (`EF_MAY_SHARE_BLOCKS`) — unchecked by default!
    public var apfsSharedBlockGroups: [DuplicateGroup]

    public init(reclaimableGroups: [DuplicateGroup], apfsSharedBlockGroups: [DuplicateGroup]) {
        self.reclaimableGroups = reclaimableGroups
        self.apfsSharedBlockGroups = apfsSharedBlockGroups
    }
}

/// Module 3A: 3-Stage Exact Duplicate Funnel
/// Stage 1: Byte size grouping ( skips unique sizes immediately, skips hardlinks sharing `(dev, inode)` )
/// Stage 2: Head 4 KB + Tail 4 KB Quick Hash (SQLite cached)
/// Stage 3: Streaming 64 KB chunked Full SHA-256 (SQLite cached)
/// Retention Policy: Keeps shortest path / shallowest folder depth / earliest creation time.
public final class ExactDedupScanner {
    public static let shared = ExactDedupScanner()
    private init() {}

    public func scanDirectories(_ roots: [URL], minFileBytes: Int64 = 32 * 1024, reporter: JobProgressReporter? = nil) async -> ExactDedupResult {
        reporter?.report(0.08, LocalizationManager.shared.tr("第 1 级漏斗：按字节大小分组并过滤硬链接...", "第 1 級漏斗：按位元組大小分組並過濾硬連結...", "Stage 1: Grouping by byte size & filtering hardlinks..."), force: true)
        // Phase 1: Enumerate regular files safely on `.utility` queue
        let enumerated: [(URL, FilePosixMetadata)] = (try? await ConcurrencyLimiter.shared.runUtility {
            var collected: [(URL, FilePosixMetadata)] = []
            var seenInodes = Set<String>() // Hardlink safety filter: same `dev:inode` counted once!

            for root in roots {
                guard let enumerator = FileManager.default.enumerator(
                    at: root,
                    includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles],
                    errorHandler: { _, _ in true }
                ) else { continue }

                for case let url as URL in enumerator {
                    if APFSAndFileSafety.shouldSkipDirectory(url) {
                        enumerator.skipDescendants()
                        continue
                    }
                    guard let meta = APFSAndFileSafety.inspectRegularFile(at: url),
                          meta.byteSize >= minFileBytes else { continue }

                    let inodeKey = "\(meta.dev):\(meta.inode)"
                    if seenInodes.contains(inodeKey) {
                        continue // Hard link pointing to exact same inode -> skip!
                    }
                    seenInodes.insert(inodeKey)
                    collected.append((url, meta))
                }
            }
            return collected
        }) ?? []

        // Stage 1: Group by exact byte size
        let bySize = Dictionary(grouping: enumerated, by: { $0.1.byteSize }).filter { $0.value.count >= 2 }

        if reporter?.isCancelled == true { return ExactDedupResult(reclaimableGroups: [], apfsSharedBlockGroups: []) }
        reporter?.report(0.40, LocalizationManager.shared.tr("第 2 级漏斗：计算首尾 4KB 快速局部指纹 (SQLite 加速)...", "第 2 級漏斗：計算首尾 4KB 快速局部指紋 (SQLite 加速)...", "Stage 2: Computing 4KB head/tail quick hashes (SQLite cached)..."), force: true)
        // Stage 2: Quick 4KB Head + 4KB Tail Hash
        var quickBuckets: [String: [(URL, FilePosixMetadata)]] = [:]
        for (size, items) in bySize {
            for (url, meta) in items {
                let cached = await DatabaseActor.shared.lookupFingerprint(path: url.path, mtime: meta.mtime, size: size)
                let qHash: String?
                if let c = cached?.quickHash {
                    qHash = c
                } else {
                    qHash = try? await ConcurrencyLimiter.shared.runUtility {
                        try Self.computeQuickEdgeHash(url: url, fileSize: size)
                    }
                    if let q = qHash {
                        await DatabaseActor.shared.upsertFingerprint(CachedFingerprint(
                            path: url.path, mtime: meta.mtime, size: size,
                            quickHash: q, sha256: cached?.sha256, simhash: cached?.simhash,
                            isAPFSClone: meta.mayShareAPFSBlocks
                        ))
                    }
                }
                if let q = qHash {
                    quickBuckets["\(size)|\(q)", default: []].append((url, meta))
                }
            }
        }

        if reporter?.isCancelled == true { return ExactDedupResult(reclaimableGroups: [], apfsSharedBlockGroups: []) }
        reporter?.report(0.72, LocalizationManager.shared.tr("第 3 级漏斗：流式校验全文 SHA-256 并分流 APFS 共享块...", "第 3 級漏斗：串流校驗全文 SHA-256 並分流 APFS 共享區塊...", "Stage 3: Streaming full SHA-256 & isolating APFS shared clones..."), force: true)
        // Stage 3: Full Streaming SHA-256 only for Stage-2 collisions
        var fullBuckets: [String: [(URL, FilePosixMetadata)]] = [:]
        for (_, items) in quickBuckets where items.count >= 2 {
            for (url, meta) in items {
                let cached = await DatabaseActor.shared.lookupFingerprint(path: url.path, mtime: meta.mtime, size: meta.byteSize)
                let fullSHA: String?
                if let s = cached?.sha256 {
                    fullSHA = s
                } else {
                    fullSHA = try? await ConcurrencyLimiter.shared.runUtility {
                        try Self.computeStreamingSHA256(url: url)
                    }
                    if let s = fullSHA {
                        await DatabaseActor.shared.upsertFingerprint(CachedFingerprint(
                            path: url.path, mtime: meta.mtime, size: meta.byteSize,
                            quickHash: cached?.quickHash, sha256: s, simhash: cached?.simhash,
                            isAPFSClone: meta.mayShareAPFSBlocks
                        ))
                    }
                }
                if let s = fullSHA {
                    fullBuckets[s, default: []].append((url, meta))
                }
            }
        }

        let L = LocalizationManager.shared
        var normalGroups: [DuplicateGroup] = []
        var cloneGroups: [DuplicateGroup] = []

        for (sha, groupItems) in fullBuckets where groupItems.count >= 2 {
            // Default Retention Policy: shallowest directory depth -> shortest path -> earliest creation time
            let sorted = groupItems.sorted { a, b in
                let depthA = a.0.pathComponents.count
                let depthB = b.0.pathComponents.count
                if depthA != depthB { return depthA < depthB }
                if a.0.path.count != b.0.path.count { return a.0.path.count < b.0.path.count }
                return a.1.creationTime < b.1.creationTime
            }

            let keeper = sorted[0]
            let extras = Array(sorted.dropFirst())
            let allShareAPFSBlocks = groupItems.allSatisfy { $0.1.mayShareAPFSBlocks }

            let candidates: [CleanupCandidate] = extras.map { (u, m) in
                let isClone = allShareAPFSBlocks || m.mayShareAPFSBlocks
                return CleanupCandidate(
                    url: u,
                    physicalBytes: m.byteSize,
                    isAPFSClone: isClone,
                    confidence: isClone ? .apfsSharedClone : .safeExact,
                    isSelected: !isClone, // Normal duplicates selected; APFS clones UNCHECKED by default!
                    module: .dedupAndSimilar,
                    categoryKey: isClone ? "APFS Shared Block Clones" : "Exact Duplicates",
                    vendorAliases: ["duplicate", sha.prefix(12).description],
                    humanTitle: u.lastPathComponent,
                    humanDescription: isClone
                        ? L.tr("⚡ APFS 共享块副本（与保留件 \(keeper.0.lastPathComponent) 内容完全一致，不额外释放物理空间）", "⚡ APFS 共享區塊副本（與保留件 \(keeper.0.lastPathComponent) 內容完全一致，不額外釋放物理空間）", "⚡ APFS Shared-Block Clone of \(keeper.0.lastPathComponent) (does not free extra physical disk space)")
                        : L.tr("精确重复副本（已自动保留路径更浅的原件：\(keeper.0.path)）", "精確重複副本（已自動保留路徑較淺的原件：\(keeper.0.path)）", "Exact byte-for-byte duplicate (keeping original at \(keeper.0.path))"),
                    hoverImpactNote: isClone
                        ? L.tr("此副本由 Finder 复制产生，底层共享同一份 APFS 数据块。默认不勾选，仅在你想整理冗余目录结构时勾选移入废纸篓。", "此副本由 Finder 複製產生，底層共享同一份 APFS 資料區塊。預設不勾選，僅在你想整理冗餘目錄結構時勾選移入垃圾桶。", "Shares APFS extents with the kept file. Unchecked by default; check only if you want to tidy folder clutter.")
                        : L.tr("全文 SHA-256 100% 一致，移入废纸篓可真实释放物理空间，且原件会被安全保留。", "全文 SHA-256 100% 一致，移入垃圾桶可真實釋放物理空間，且原件會被安全保留。", "100% identical full-file SHA-256. Trashing frees physical space while keeping the primary copy.")
                )
            }

            let group = DuplicateGroup(
                id: sha,
                sha256: sha,
                eachFileBytes: keeper.1.byteSize,
                isAPFSSharedBlockGroup: allShareAPFSBlocks,
                retainedFileURL: keeper.0,
                duplicateCandidates: candidates
            )

            if allShareAPFSBlocks {
                cloneGroups.append(group)
            } else {
                normalGroups.append(group)
            }
        }

        normalGroups.sort { ($0.eachFileBytes * Int64($0.duplicateCandidates.count)) > ($1.eachFileBytes * Int64($1.duplicateCandidates.count)) }
        cloneGroups.sort { $0.eachFileBytes > $1.eachFileBytes }
        return ExactDedupResult(reclaimableGroups: normalGroups, apfsSharedBlockGroups: cloneGroups)
    }

    private static func computeQuickEdgeHash(url: URL, fileSize: Int64) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        var hasher = SHA256()
        let chunk = 4096
        if let head = try fh.read(upToCount: chunk) {
            hasher.update(data: head)
        }
        if fileSize > Int64(chunk * 2) {
            try fh.seek(toOffset: UInt64(fileSize - Int64(chunk)))
            if let tail = try fh.read(upToCount: chunk) {
                hasher.update(data: tail)
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func computeStreamingSHA256(url: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        var hasher = SHA256()
        while let data = try fh.read(upToCount: 64 * 1024), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
