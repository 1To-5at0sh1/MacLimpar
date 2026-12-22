import Foundation
import SQLite3

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct CachedFingerprint: Codable {
    public let path: String
    public let mtime: Double
    public let size: Int64
    public let quickHash: String?
    public let sha256: String?
    public let simhash: UInt64?
    public let isAPFSClone: Bool

    public init(
        path: String,
        mtime: Double,
        size: Int64,
        quickHash: String?,
        sha256: String?,
        simhash: UInt64?,
        isAPFSClone: Bool
    ) {
        self.path = path
        self.mtime = mtime
        self.size = size
        self.quickHash = quickHash
        self.sha256 = sha256
        self.simhash = simhash
        self.isAPFSClone = isAPFSClone
    }
}

/// Zero-dependency native macOS `libsqlite3` persistence actor (WAL mode).
/// - Caches file fingerprints (`quick_hash`, `sha256`, `simhash`)
/// - Indexes `.pkg` BOM receipts
/// - Stores Trash audit log for 1-click Undo
/// - Persists latest scan candidates, startup/TCC snapshots, Checkup History, and Delta diffs across app restarts!
public actor DatabaseActor {
    public static let shared = DatabaseActor()

    private var db: OpaquePointer?
    public let appSupportDirectory: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MacLimpar", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.appSupportDirectory = base

        let dbPath = base.appendingPathComponent("maclimpar_cache.sqlite").path
        var openedDB: OpaquePointer?
        if sqlite3_open_v2(dbPath, &openedDB, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK {
            Self.executeRawStatic(openedDB, "PRAGMA journal_mode = WAL;")
            Self.executeRawStatic(openedDB, "PRAGMA synchronous = NORMAL;")
            Self.createSchemaStatic(openedDB)
        }
        self.db = openedDB
    }

    deinit {
        if let db = db {
            sqlite3_close(db)
        }
    }

    private func executeRaw(_ sql: String) {
        Self.executeRawStatic(db, sql)
    }

    private static func executeRawStatic(_ handle: OpaquePointer?, _ sql: String) {
        guard let handle = handle else { return }
        sqlite3_exec(handle, sql, nil, nil, nil)
    }

    private static func createSchemaStatic(_ handle: OpaquePointer?) {
        executeRawStatic(handle, #"""
        CREATE TABLE IF NOT EXISTS file_fingerprints (
            path TEXT PRIMARY KEY,
            mtime REAL NOT NULL,
            size INTEGER NOT NULL,
            quick_hash TEXT,
            sha256 TEXT,
            simhash TEXT,
            is_apfs_clone INTEGER DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS pkg_receipt_files (
            pkg_id TEXT NOT NULL,
            file_path TEXT NOT NULL,
            install_date REAL NOT NULL,
            PRIMARY KEY (pkg_id, file_path)
        );
        CREATE INDEX IF NOT EXISTS idx_pkg_file_path ON pkg_receipt_files(file_path);
        CREATE TABLE IF NOT EXISTS trash_audit_log (
            id TEXT PRIMARY KEY,
            original_path TEXT NOT NULL,
            trashed_path TEXT NOT NULL,
            original_uid INTEGER NOT NULL,
            original_gid INTEGER NOT NULL,
            original_mode INTEGER NOT NULL,
            byte_size INTEGER NOT NULL,
            deleted_at REAL NOT NULL,
            module_raw TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS doc_snapshots (
            id TEXT PRIMARY KEY,
            file_path TEXT NOT NULL,
            sha256 TEXT NOT NULL,
            storage_key TEXT NOT NULL,
            text_excerpt TEXT NOT NULL,
            byte_size INTEGER NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_snapshot_file ON doc_snapshots(file_path, created_at DESC);
        CREATE TABLE IF NOT EXISTS persisted_scan_items (
            module_raw TEXT NOT NULL,
            file_path TEXT NOT NULL,
            byte_size INTEGER NOT NULL,
            payload_json TEXT NOT NULL,
            scanned_at REAL NOT NULL,
            PRIMARY KEY (module_raw, file_path)
        );
        CREATE TABLE IF NOT EXISTS module_scan_meta (
            module_raw TEXT PRIMARY KEY,
            last_scanned_at REAL NOT NULL,
            total_bytes INTEGER NOT NULL,
            item_count INTEGER NOT NULL,
            has_prev_baseline INTEGER NOT NULL DEFAULT 0,
            net_delta_bytes INTEGER NOT NULL DEFAULT 0,
            new_items_count INTEGER NOT NULL DEFAULT 0,
            removed_items_count INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS persisted_generic_snapshots (
            snapshot_key TEXT PRIMARY KEY,
            payload_json TEXT NOT NULL,
            scanned_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS checkup_history_runs (
            id TEXT PRIMARY KEY,
            run_at REAL NOT NULL,
            total_reclaimable_bytes INTEGER NOT NULL,
            cache_bytes INTEGER NOT NULL,
            orphan_bytes INTEGER NOT NULL,
            installer_bytes INTEGER NOT NULL,
            startup_count INTEGER NOT NULL,
            keepalive_count INTEGER NOT NULL,
            override_risk_count INTEGER NOT NULL,
            net_delta_bytes INTEGER
        );
        """#)
    }

    // MARK: - v8 Persisted Module Scan Results & Re-Scan Delta Engine

    /// Compares newly discovered candidates against the previously stored snapshot for `module`,
    /// annotates brand-new items (`🆕 新增`) and grown items (`📈 +XX MB`), saves the new snapshot to SQLite,
    /// and returns both the annotated items and module-level `ModuleScanMeta`.
    public func persistModuleScanAndComputeDelta(
        module: ModuleIdentifier,
        freshItems: [CleanupCandidate]
    ) -> (annotatedItems: [CleanupCandidate], meta: ModuleScanMeta) {
        let modRaw = module.rawValue
        let now = Date()
        let prevMeta = querySingleModuleMeta(moduleRaw: modRaw)
        let oldSizes = queryPreviousModulePathSizes(moduleRaw: modRaw)
        let hadBaseline = (prevMeta != nil)

        var newItemsCount = 0
        var annotated: [CleanupCandidate] = []
        annotated.reserveCapacity(freshItems.count)

        var seenPaths = Set<String>()
        for rawItem in freshItems {
            let p = rawItem.url.path
            seenPaths.insert(p)
            var item = rawItem
            if hadBaseline {
                if let oldBytes = oldSizes[p] {
                    let diff = item.physicalBytes - oldBytes
                    // Highlight items whose physical size grew by >= 512 KB since last scan
                    if diff >= 524_288 && !item.isAPFSClone {
                        item.deltaKind = .sizeIncreased
                        item.deltaBytes = diff
                    } else {
                        item.deltaKind = .unchanged
                        item.deltaBytes = 0
                    }
                } else {
                    item.deltaKind = .newlyAdded
                    item.deltaBytes = item.physicalBytes
                    newItemsCount += 1
                }
            } else {
                item.deltaKind = .unchanged
                item.deltaBytes = 0
            }
            annotated.append(item)
        }

        let removedCount = hadBaseline ? oldSizes.keys.filter { !seenPaths.contains($0) }.count : 0
        let newTotalBytes = annotated.filter { !$0.isAPFSClone }.reduce(Int64(0)) { $0 + $1.physicalBytes }
        let netDelta: Int64 = {
            guard let prev = prevMeta else { return 0 }
            return newTotalBytes - prev.totalBytes
        }()

        let meta = ModuleScanMeta(
            moduleRaw: modRaw,
            lastScannedAt: now,
            totalBytes: newTotalBytes,
            itemCount: annotated.count,
            hasPreviousBaseline: hadBaseline,
            netDeltaBytes: netDelta,
            newItemsCount: newItemsCount,
            removedItemsCount: removedCount
        )

        if let db = db {
            let encoder = JSONEncoder()
            executeRaw("BEGIN TRANSACTION;")

            var delStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM persisted_scan_items WHERE module_raw = ?;", -1, &delStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(delStmt, 1, modRaw, -1, SQLITE_TRANSIENT_DESTRUCTOR)
                sqlite3_step(delStmt)
                sqlite3_finalize(delStmt)
            }

            let insSQL = "INSERT OR REPLACE INTO persisted_scan_items (module_raw, file_path, byte_size, payload_json, scanned_at) VALUES (?, ?, ?, ?, ?);"
            var insStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, insSQL, -1, &insStmt, nil) == SQLITE_OK {
                let ts = now.timeIntervalSince1970
                for item in annotated {
                    guard let data = try? encoder.encode(item),
                          let jsonStr = String(data: data, encoding: .utf8) else { continue }
                    sqlite3_reset(insStmt)
                    sqlite3_bind_text(insStmt, 1, modRaw, -1, SQLITE_TRANSIENT_DESTRUCTOR)
                    sqlite3_bind_text(insStmt, 2, item.url.path, -1, SQLITE_TRANSIENT_DESTRUCTOR)
                    sqlite3_bind_int64(insStmt, 3, item.physicalBytes)
                    sqlite3_bind_text(insStmt, 4, jsonStr, -1, SQLITE_TRANSIENT_DESTRUCTOR)
                    sqlite3_bind_double(insStmt, 5, ts)
                    sqlite3_step(insStmt)
                }
                sqlite3_finalize(insStmt)
            }

            upsertModuleMetaRow(meta)
            executeRaw("COMMIT;")
        }

        return (annotated, meta)
    }

    /// Loads persisted scan candidates on app launch, automatically pruning files that no longer exist on disk!
    public func loadHydratedScanCandidates() -> (candidates: [CleanupCandidate], metas: [ModuleIdentifier: ModuleScanMeta]) {
        guard let db = db else { return ([], [:]) }
        let decoder = JSONDecoder()
        let fm = FileManager.default

        var candidates: [CleanupCandidate] = []
        var stalePaths: [(String, String)] = []

        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT module_raw, file_path, payload_json FROM persisted_scan_items;", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let mC = sqlite3_column_text(stmt, 0),
                      let pC = sqlite3_column_text(stmt, 1),
                      let jC = sqlite3_column_text(stmt, 2) else { continue }
                let modStr = String(cString: mC)
                let pathStr = String(cString: pC)
                let jsonStr = String(cString: jC)

                if fm.fileExists(atPath: pathStr),
                   let data = jsonStr.data(using: .utf8),
                   let decoded = try? decoder.decode(CleanupCandidate.self, from: data) {
                    candidates.append(decoded)
                } else {
                    stalePaths.append((modStr, pathStr))
                }
            }
            sqlite3_finalize(stmt)
        }

        if !stalePaths.isEmpty {
            executeRaw("BEGIN TRANSACTION;")
            var delStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM persisted_scan_items WHERE module_raw = ? AND file_path = ?;", -1, &delStmt, nil) == SQLITE_OK {
                for (m, p) in stalePaths {
                    sqlite3_reset(delStmt)
                    sqlite3_bind_text(delStmt, 1, m, -1, SQLITE_TRANSIENT_DESTRUCTOR)
                    sqlite3_bind_text(delStmt, 2, p, -1, SQLITE_TRANSIENT_DESTRUCTOR)
                    sqlite3_step(delStmt)
                }
                sqlite3_finalize(delStmt)
            }
            executeRaw("COMMIT;")
        }

        var metas: [ModuleIdentifier: ModuleScanMeta] = [:]
        for mod in ModuleIdentifier.allCases {
            if let existing = querySingleModuleMeta(moduleRaw: mod.rawValue) {
                // Recalculate live total bytes & count after pruning missing paths so header always matches list
                let liveItems = candidates.filter { $0.module == mod }
                let liveBytes = liveItems.filter { !$0.isAPFSClone }.reduce(Int64(0)) { $0 + $1.physicalBytes }
                let synced = ModuleScanMeta(
                    moduleRaw: existing.moduleRaw,
                    lastScannedAt: existing.lastScannedAt,
                    totalBytes: liveBytes,
                    itemCount: liveItems.count,
                    hasPreviousBaseline: existing.hasPreviousBaseline,
                    netDeltaBytes: existing.netDeltaBytes,
                    newItemsCount: existing.newItemsCount,
                    removedItemsCount: existing.removedItemsCount
                )
                metas[mod] = synced
                if liveItems.count != existing.itemCount {
                    upsertModuleMetaRow(synced)
                }
            }
        }

        return (candidates, metas)
    }

    /// Removes trashed file paths from persisted scan cache and syncs module byte totals immediately.
    public func removeTrashedPathsFromPersistence(_ trashedPaths: Set<String>) -> [ModuleIdentifier: ModuleScanMeta] {
        guard let db = db, !trashedPaths.isEmpty else { return [:] }
        executeRaw("BEGIN TRANSACTION;")
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM persisted_scan_items WHERE file_path = ?;", -1, &delStmt, nil) == SQLITE_OK {
            for p in trashedPaths {
                sqlite3_reset(delStmt)
                sqlite3_bind_text(delStmt, 1, p, -1, SQLITE_TRANSIENT_DESTRUCTOR)
                sqlite3_step(delStmt)
            }
            sqlite3_finalize(delStmt)
        }
        executeRaw("COMMIT;")
        return loadHydratedScanCandidates().metas
    }

    private func queryPreviousModulePathSizes(moduleRaw: String) -> [String: Int64] {
        guard let db = db else { return [:] }
        var map: [String: Int64] = [:]
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT file_path, byte_size FROM persisted_scan_items WHERE module_raw = ?;", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, moduleRaw, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let pC = sqlite3_column_text(stmt, 0) {
                    map[String(cString: pC)] = sqlite3_column_int64(stmt, 1)
                }
            }
            sqlite3_finalize(stmt)
        }
        return map
    }

    private func querySingleModuleMeta(moduleRaw: String) -> ModuleScanMeta? {
        guard let db = db else { return nil }
        let sql = "SELECT last_scanned_at, total_bytes, item_count, has_prev_baseline, net_delta_bytes, new_items_count, removed_items_count FROM module_scan_meta WHERE module_raw = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, moduleRaw, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return ModuleScanMeta(
            moduleRaw: moduleRaw,
            lastScannedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0)),
            totalBytes: sqlite3_column_int64(stmt, 1),
            itemCount: Int(sqlite3_column_int(stmt, 2)),
            hasPreviousBaseline: sqlite3_column_int(stmt, 3) != 0,
            netDeltaBytes: sqlite3_column_int64(stmt, 4),
            newItemsCount: Int(sqlite3_column_int(stmt, 5)),
            removedItemsCount: Int(sqlite3_column_int(stmt, 6))
        )
    }

    private func upsertModuleMetaRow(_ meta: ModuleScanMeta) {
        guard let db = db else { return }
        let sql = #"""
        INSERT OR REPLACE INTO module_scan_meta
        (module_raw, last_scanned_at, total_bytes, item_count, has_prev_baseline, net_delta_bytes, new_items_count, removed_items_count)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """#
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, meta.moduleRaw, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_double(stmt, 2, meta.lastScannedAt.timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 3, meta.totalBytes)
        sqlite3_bind_int(stmt, 4, Int32(meta.itemCount))
        sqlite3_bind_int(stmt, 5, meta.hasPreviousBaseline ? 1 : 0)
        sqlite3_bind_int64(stmt, 6, meta.netDeltaBytes)
        sqlite3_bind_int(stmt, 7, Int32(meta.newItemsCount))
        sqlite3_bind_int(stmt, 8, Int32(meta.removedItemsCount))
        sqlite3_step(stmt)
    }

    // MARK: - Generic JSON Snapshot Store (Startup Items, Protection Audit, Installed Apps)
    public func saveGenericSnapshotJSON(key: String, json: String, scannedAt: Date = Date()) {
        guard let db = db else { return }
        let sql = "INSERT OR REPLACE INTO persisted_generic_snapshots (snapshot_key, payload_json, scanned_at) VALUES (?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_text(stmt, 2, json, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_double(stmt, 3, scannedAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    public func loadGenericSnapshotJSON(key: String) -> (json: String, scannedAt: Date)? {
        guard let db = db else { return nil }
        let sql = "SELECT payload_json, scanned_at FROM persisted_generic_snapshots WHERE snapshot_key = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let jC = sqlite3_column_text(stmt, 0) else { return nil }
        return (String(cString: jC), Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)))
    }

    // MARK: - Smart Checkup History Timeline
    public func recordCheckupHistoryRun(
        totalReclaimableBytes: Int64,
        cacheBytes: Int64,
        orphanBytes: Int64,
        installerBytes: Int64,
        startupCount: Int,
        keepAliveCount: Int,
        overrideRiskCount: Int
    ) -> CheckupHistoryRecord {
        let previousLatest = loadCheckupHistory(limit: 1).first
        let deltaVsPrev: Int64? = previousLatest.map { totalReclaimableBytes - $0.totalReclaimableBytes }
        let rec = CheckupHistoryRecord(
            id: UUID().uuidString,
            runAt: Date(),
            totalReclaimableBytes: totalReclaimableBytes,
            cacheBytes: cacheBytes,
            orphanBytes: orphanBytes,
            installerBytes: installerBytes,
            startupCount: startupCount,
            keepAliveCount: keepAliveCount,
            overrideRiskCount: overrideRiskCount,
            netDeltaVsPrevBytes: deltaVsPrev
        )

        if let db = db {
            let sql = #"""
            INSERT INTO checkup_history_runs
            (id, run_at, total_reclaimable_bytes, cache_bytes, orphan_bytes, installer_bytes, startup_count, keepalive_count, override_risk_count, net_delta_bytes)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """#
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, rec.id, -1, SQLITE_TRANSIENT_DESTRUCTOR)
                sqlite3_bind_double(stmt, 2, rec.runAt.timeIntervalSince1970)
                sqlite3_bind_int64(stmt, 3, rec.totalReclaimableBytes)
                sqlite3_bind_int64(stmt, 4, rec.cacheBytes)
                sqlite3_bind_int64(stmt, 5, rec.orphanBytes)
                sqlite3_bind_int64(stmt, 6, rec.installerBytes)
                sqlite3_bind_int(stmt, 7, Int32(rec.startupCount))
                sqlite3_bind_int(stmt, 8, Int32(rec.keepAliveCount))
                sqlite3_bind_int(stmt, 9, Int32(rec.overrideRiskCount))
                if let d = rec.netDeltaVsPrevBytes {
                    sqlite3_bind_int64(stmt, 10, d)
                } else {
                    sqlite3_bind_null(stmt, 10)
                }
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
        return rec
    }

    public func loadCheckupHistory(limit: Int = 20) -> [CheckupHistoryRecord] {
        guard let db = db else { return [] }
        let sql = "SELECT id, run_at, total_reclaimable_bytes, cache_bytes, orphan_bytes, installer_bytes, startup_count, keepalive_count, override_risk_count, net_delta_bytes FROM checkup_history_runs ORDER BY run_at DESC LIMIT ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))

        var rows: [CheckupHistoryRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idC = sqlite3_column_text(stmt, 0) else { continue }
            let deltaVal: Int64? = sqlite3_column_type(stmt, 9) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, 9)
            rows.append(CheckupHistoryRecord(
                id: String(cString: idC),
                runAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                totalReclaimableBytes: sqlite3_column_int64(stmt, 2),
                cacheBytes: sqlite3_column_int64(stmt, 3),
                orphanBytes: sqlite3_column_int64(stmt, 4),
                installerBytes: sqlite3_column_int64(stmt, 5),
                startupCount: Int(sqlite3_column_int(stmt, 6)),
                keepAliveCount: Int(sqlite3_column_int(stmt, 7)),
                overrideRiskCount: Int(sqlite3_column_int(stmt, 8)),
                netDeltaVsPrevBytes: deltaVal
            ))
        }
        return rows
    }

    public func clearCheckupHistory() {
        executeRaw("DELETE FROM checkup_history_runs;")
    }

    // MARK: - File Fingerprints Cache
    public func lookupFingerprint(path: String, mtime: Double, size: Int64) -> CachedFingerprint? {
        guard let db = db else { return nil }
        let sql = "SELECT quick_hash, sha256, simhash, is_apfs_clone FROM file_fingerprints WHERE path = ? AND ABS(mtime - ?) < 0.001 AND size = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, path, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_double(stmt, 2, mtime)
        sqlite3_bind_int64(stmt, 3, size)

        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let qHash = sqlite3_column_text(stmt, 0).map { String(cString: $0) }
        let fHash = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
        let simStr = sqlite3_column_text(stmt, 2).map { String(cString: $0) }
        let simVal = simStr.flatMap { UInt64($0, radix: 16) }
        let clone = sqlite3_column_int(stmt, 3) != 0

        return CachedFingerprint(
            path: path, mtime: mtime, size: size,
            quickHash: qHash, sha256: fHash, simhash: simVal, isAPFSClone: clone
        )
    }

    public func upsertFingerprint(_ fp: CachedFingerprint) {
        guard let db = db else { return }
        let sql = #"""
        INSERT INTO file_fingerprints (path, mtime, size, quick_hash, sha256, simhash, is_apfs_clone)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(path) DO UPDATE SET
            mtime = excluded.mtime,
            size = excluded.size,
            quick_hash = COALESCE(excluded.quick_hash, file_fingerprints.quick_hash),
            sha256 = COALESCE(excluded.sha256, file_fingerprints.sha256),
            simhash = COALESCE(excluded.simhash, file_fingerprints.simhash),
            is_apfs_clone = excluded.is_apfs_clone;
        """#
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, fp.path, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_double(stmt, 2, fp.mtime)
        sqlite3_bind_int64(stmt, 3, fp.size)
        if let q = fp.quickHash { sqlite3_bind_text(stmt, 4, q, -1, SQLITE_TRANSIENT_DESTRUCTOR) } else { sqlite3_bind_null(stmt, 4) }
        if let s = fp.sha256 { sqlite3_bind_text(stmt, 5, s, -1, SQLITE_TRANSIENT_DESTRUCTOR) } else { sqlite3_bind_null(stmt, 5) }
        if let sh = fp.simhash { sqlite3_bind_text(stmt, 6, String(sh, radix: 16), -1, SQLITE_TRANSIENT_DESTRUCTOR) } else { sqlite3_bind_null(stmt, 6) }
        sqlite3_bind_int(stmt, 7, fp.isAPFSClone ? 1 : 0)
        sqlite3_step(stmt)
    }

    // MARK: - PKG Receipt BOM Index
    public func hasIndexedPkg(_ pkgID: String) -> Bool {
        guard let db = db else { return false }
        let sql = "SELECT 1 FROM pkg_receipt_files WHERE pkg_id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, pkgID, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    public func insertPkgFilesBatch(pkgID: String, paths: [String], installDate: Double) {
        guard let db = db, !paths.isEmpty else { return }
        executeRaw("BEGIN TRANSACTION;")
        let sql = "INSERT OR IGNORE INTO pkg_receipt_files (pkg_id, file_path, install_date) VALUES (?, ?, ?);"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            for p in paths {
                sqlite3_reset(stmt)
                sqlite3_bind_text(stmt, 1, pkgID, -1, SQLITE_TRANSIENT_DESTRUCTOR)
                sqlite3_bind_text(stmt, 2, p, -1, SQLITE_TRANSIENT_DESTRUCTOR)
                sqlite3_bind_double(stmt, 3, installDate)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        executeRaw("COMMIT;")
    }

    public func queryPkgFiles(matchingPkgPrefix prefix: String, limit: Int = 500) -> [String] {
        guard let db = db else { return [] }
        let sql = "SELECT DISTINCT file_path FROM pkg_receipt_files WHERE LOWER(pkg_id) LIKE ? LIMIT ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        let pattern = "%\(prefix.lowercased())%"
        sqlite3_bind_text(stmt, 1, pattern, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_int(stmt, 2, Int32(limit))

        var results: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0) {
                results.append(String(cString: cStr))
            }
        }
        return results
    }

    // MARK: - Trash Audit Log
    public func recordTrashAudit(_ record: TrashAuditRecord) {
        guard let db = db else { return }
        let sql = #"""
        INSERT OR REPLACE INTO trash_audit_log
        (id, original_path, trashed_path, original_uid, original_gid, original_mode, byte_size, deleted_at, module_raw)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
        """#
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, record.id, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_text(stmt, 2, record.originalPath, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_text(stmt, 3, record.trashedPath, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_int64(stmt, 4, Int64(record.originalUID))
        sqlite3_bind_int64(stmt, 5, Int64(record.originalGID))
        sqlite3_bind_int(stmt, 6, Int32(record.originalMode))
        sqlite3_bind_int64(stmt, 7, record.byteSize)
        sqlite3_bind_double(stmt, 8, record.deletedAt.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 9, record.moduleRaw, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_step(stmt)
    }

    public func recentTrashAudits(limit: Int = 100) -> [TrashAuditRecord] {
        guard let db = db else { return [] }
        let sql = "SELECT id, original_path, trashed_path, original_uid, original_gid, original_mode, byte_size, deleted_at, module_raw FROM trash_audit_log ORDER BY deleted_at DESC LIMIT ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))

        var list: [TrashAuditRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idC = sqlite3_column_text(stmt, 0),
                  let origC = sqlite3_column_text(stmt, 1),
                  let trashC = sqlite3_column_text(stmt, 2),
                  let modC = sqlite3_column_text(stmt, 8) else { continue }
            list.append(TrashAuditRecord(
                id: String(cString: idC),
                originalPath: String(cString: origC),
                trashedPath: String(cString: trashC),
                originalUID: UInt32(sqlite3_column_int64(stmt, 3)),
                originalGID: UInt32(sqlite3_column_int64(stmt, 4)),
                originalMode: UInt16(sqlite3_column_int(stmt, 5)),
                byteSize: sqlite3_column_int64(stmt, 6),
                deletedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7)),
                moduleRaw: String(cString: modC)
            ))
        }
        return list
    }

    public func removeTrashAudit(id: String) {
        guard let db = db else { return }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM trash_audit_log WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
    }

    // MARK: - Document Snapshots Index
    public struct SnapshotRow: Identifiable, Codable {
        public let id: String
        public let filePath: String
        public let sha256: String
        public let storageKey: String
        public let textExcerpt: String
        public let byteSize: Int64
        public let createdAt: Date

        public init(
            id: String,
            filePath: String,
            sha256: String,
            storageKey: String,
            textExcerpt: String,
            byteSize: Int64,
            createdAt: Date
        ) {
            self.id = id
            self.filePath = filePath
            self.sha256 = sha256
            self.storageKey = storageKey
            self.textExcerpt = textExcerpt
            self.byteSize = byteSize
            self.createdAt = createdAt
        }
    }

    public func insertSnapshot(_ row: SnapshotRow) {
        guard let db = db else { return }
        let sql = "INSERT OR REPLACE INTO doc_snapshots (id, file_path, sha256, storage_key, text_excerpt, byte_size, created_at) VALUES (?, ?, ?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, row.id, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_text(stmt, 2, row.filePath, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_text(stmt, 3, row.sha256, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_text(stmt, 4, row.storageKey, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_text(stmt, 5, row.textExcerpt, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        sqlite3_bind_int64(stmt, 6, row.byteSize)
        sqlite3_bind_double(stmt, 7, row.createdAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    public func listSnapshots(forFile filePath: String? = nil) -> [SnapshotRow] {
        guard let db = db else { return [] }
        let sql = filePath != nil
            ? "SELECT id, file_path, sha256, storage_key, text_excerpt, byte_size, created_at FROM doc_snapshots WHERE file_path = ? ORDER BY created_at DESC;"
            : "SELECT id, file_path, sha256, storage_key, text_excerpt, byte_size, created_at FROM doc_snapshots ORDER BY created_at DESC LIMIT 200;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        if let fp = filePath {
            sqlite3_bind_text(stmt, 1, fp, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        }
        var rows: [SnapshotRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let c0 = sqlite3_column_text(stmt, 0),
                  let c1 = sqlite3_column_text(stmt, 1),
                  let c2 = sqlite3_column_text(stmt, 2),
                  let c3 = sqlite3_column_text(stmt, 3),
                  let c4 = sqlite3_column_text(stmt, 4) else { continue }
            rows.append(SnapshotRow(
                id: String(cString: c0),
                filePath: String(cString: c1),
                sha256: String(cString: c2),
                storageKey: String(cString: c3),
                textExcerpt: String(cString: c4),
                byteSize: sqlite3_column_int64(stmt, 5),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6))
            ))
        }
        return rows
    }

    public func deleteSnapshotRow(id: String) {
        guard let db = db else { return }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM doc_snapshots WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT_DESTRUCTOR)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
    }
}
