import Foundation
import AppKit
import Darwin

public struct TrashBatchResult {
    public let movedCount: Int
    public let freedBytes: Int64
    public let unlockedImmutableCount: Int
    public let failures: [(path: String, reason: String)]

    public init(
        movedCount: Int,
        freedBytes: Int64,
        unlockedImmutableCount: Int = 0,
        failures: [(path: String, reason: String)]
    ) {
        self.movedCount = movedCount
        self.freedBytes = freedBytes
        self.unlockedImmutableCount = unlockedImmutableCount
        self.failures = failures
    }
}

/// THE ONLY PERMITTED DELETION SINK IN MACLIMPAR (Red Line #2).
/// - For `.app` bundles: Terminates running app/helper instances first, then invokes `NSWorkspace.shared.recycle` (Finder's native Trash API, which triggers `sysextd` to cleanly uninstall embedded System Extensions!).
/// - For user files: Unloads user LaunchAgent plists, clears rogue `chflags uchg`, then `FileManager.default.trashItem`.
/// - For privileged files: Executes via `EphemeralRootSessionManager` (0 prompts!) or temp-file single-shot admin script, verifying on disk that every path truly moved!
public final class SafeTrashEngine {
    public static let shared = SafeTrashEngine()

    private let forbiddenPrefixes: [String] = [
        "/System", "/usr/bin", "/usr/sbin", "/usr/lib", "/bin", "/sbin", "/Library/Apple", "/Library/SystemExtensions", "/private/var/db/receipts"
    ]

    private init() {}

    public func isProtectedSystemPath(_ rawPath: String) -> Bool {
        let resolved = (rawPath as NSString).resolvingSymlinksInPath
        if resolved == "/" || resolved == NSHomeDirectory() { return true }
        for prefix in forbiddenPrefixes {
            if resolved == prefix || resolved.hasPrefix(prefix + "/") {
                return true
            }
        }
        let base = URL(fileURLWithPath: resolved).lastPathComponent.lowercased()
        if base.hasPrefix("com.apple.") {
            return true
        }
        return false
    }

    private func terminateRunningAppAndHelpers(forAppBundlePath appPath: String) async {
        await MainActor.run {
            for running in NSWorkspace.shared.runningApplications {
                if let bPath = running.bundleURL?.path, (bPath == appPath || bPath.hasPrefix(appPath + "/")) {
                    _ = running.terminate()
                }
            }
        }
        try? await Task.sleep(nanoseconds: 180_000_000)
        await MainActor.run {
            for running in NSWorkspace.shared.runningApplications {
                if let bPath = running.bundleURL?.path, (bPath == appPath || bPath.hasPrefix(appPath + "/")) {
                    _ = running.forceTerminate()
                }
            }
        }
    }

    private func recycleViaFinderWorkspace(url: URL) async -> URL? {
        await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle([url]) { trashedMap, error in
                if error == nil, let dest = trashedMap[url] {
                    continuation.resume(returning: dest)
                } else if !FileManager.default.fileExists(atPath: url.path) {
                    let fallback = URL(fileURLWithPath: "\(NSHomeDirectory())/.Trash/\(url.lastPathComponent)")
                    continuation.resume(returning: fallback)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    public func moveCandidatesToTrash(_ candidates: [CleanupCandidate]) async -> TrashBatchResult {
        let selected = candidates.filter { $0.isSelected }
        if selected.isEmpty {
            return TrashBatchResult(movedCount: 0, freedBytes: 0, unlockedImmutableCount: 0, failures: [])
        }

        var moved = 0
        var freed: Int64 = 0
        var unlockedCount = 0
        var failures: [(String, String)] = []
        var privilegedQueue: [CleanupCandidate] = []

        let currentUID = getuid()
        let userImmutableMask = UInt32(UF_IMMUTABLE | UF_APPEND)
        let sysImmutableMask  = UInt32(SF_IMMUTABLE | SF_APPEND)

        for item in selected {
            let path = item.url.path
            if path.hasPrefix("/Library/SystemExtensions/") {
                failures.append((path, "SIP protected System Extension (toggle OFF in Login Items & Extensions or uninstall host .app)"))
                continue
            }
            if isProtectedSystemPath(path) {
                failures.append((path, "Protected macOS system path"))
                continue
            }
            guard FileManager.default.fileExists(atPath: path) else { continue }

            var st = stat()
            let statOK = lstat(path, &st) == 0
            let origUID = statOK ? st.st_uid : currentUID
            let origGID = statOK ? st.st_gid : getgid()
            let origMode = statOK ? UInt16(st.st_mode & 0o7777) : 0o644

            // Preserve MacLimpar's own active Anti-Resurrection tombstone locks
            if statOK && path.hasSuffix(".plist") && st.st_size < 2048 && (st.st_flags & (userImmutableMask | sysImmutableMask)) != 0 {
                if let content = try? String(contentsOfFile: path, encoding: .utf8),
                   content.contains("org.maclimpar.tombstone.") {
                    continue
                }
            }

            // For `.app` bundles: stop running app first and try Finder's native `NSWorkspace.shared.recycle`
            // (which cleanly triggers macOS `sysextd` to deactivate embedded System Extensions!)
            if path.hasSuffix(".app") {
                await terminateRunningAppAndHelpers(forAppBundlePath: path)
                if let recycledURL = await recycleViaFinderWorkspace(url: item.url),
                   !FileManager.default.fileExists(atPath: path) {
                    moved += 1
                    if !item.isAPFSClone {
                        freed += item.physicalBytes
                    }
                    await DatabaseActor.shared.recordTrashAudit(TrashAuditRecord(
                        id: UUID().uuidString,
                        originalPath: path,
                        trashedPath: recycledURL.path,
                        originalUID: origUID,
                        originalGID: origGID,
                        originalMode: origMode,
                        byteSize: item.physicalBytes,
                        deletedAt: Date(),
                        moduleRaw: item.module.rawValue
                    ))
                    continue
                } else {
                    privilegedQueue.append(item)
                    continue
                }
            }

            if statOK && ((st.st_flags & sysImmutableMask) != 0 || st.st_uid != currentUID) {
                privilegedQueue.append(item)
                continue
            }

            if statOK && (st.st_flags & userImmutableMask) != 0 {
                let clearedFlags = st.st_flags & ~userImmutableMask
                if chflags(path, clearedFlags) == 0 {
                    unlockedCount += 1
                } else {
                    privilegedQueue.append(item)
                    continue
                }
            }

            if item.requiresAdmin || !FileManager.default.isDeletableFile(atPath: path) {
                privilegedQueue.append(item)
                continue
            }

            if path.contains("/Library/LaunchAgents/") && path.hasSuffix(".plist") {
                _ = SafeSubprocessRunner.run(
                    executable: "/bin/launchctl",
                    arguments: ["bootout", "gui/\(currentUID)", path],
                    timeoutSeconds: 2.5
                )
            }

            do {
                var trashedURL: NSURL?
                try FileManager.default.trashItem(at: item.url, resultingItemURL: &trashedURL)
                if !FileManager.default.fileExists(atPath: path) {
                    let dest = (trashedURL as URL?)?.path ?? "\(NSHomeDirectory())/.Trash/\(item.url.lastPathComponent)"
                    moved += 1
                    if !item.isAPFSClone {
                        freed += item.physicalBytes
                    }
                    await DatabaseActor.shared.recordTrashAudit(TrashAuditRecord(
                        id: UUID().uuidString,
                        originalPath: path,
                        trashedPath: dest,
                        originalUID: origUID,
                        originalGID: origGID,
                        originalMode: origMode,
                        byteSize: item.physicalBytes,
                        deletedAt: Date(),
                        moduleRaw: item.module.rawValue
                    ))
                } else {
                    privilegedQueue.append(item)
                }
            } catch {
                privilegedQueue.append(item)
            }
        }

        if !privilegedQueue.isEmpty {
            let privOutcome = await movePrivilegedItemsSinglePrompt(privilegedQueue)
            moved += privOutcome.movedCount
            freed += privOutcome.freedBytes
            unlockedCount += privOutcome.unlockedImmutableCount
            failures.append(contentsOf: privOutcome.failures)
        }

        return TrashBatchResult(movedCount: moved, freedBytes: freed, unlockedImmutableCount: unlockedCount, failures: failures)
    }

    private func movePrivilegedItemsSinglePrompt(_ items: [CleanupCandidate]) async -> TrashBatchResult {
        let uid = getuid()
        let gid = getgid()
        let stamp = Int(Date().timeIntervalSince1970)
        let recoveryFolder = "\(NSHomeDirectory())/.Trash/MacLimpar-System-\(stamp)"

        var scriptLines: [String] = [
            "mkdir -p \(shellQuote(recoveryFolder))",
            "chown -h \(uid):\(gid) \(shellQuote(recoveryFolder))"
        ]

        var unlockedInBatch = 0
        let anyImmutableMask = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)
        var plannedAudits: [(CleanupCandidate, String, UInt32, UInt32, UInt16)] = []

        for (idx, item) in items.enumerated() {
            let path = item.url.path
            if isProtectedSystemPath(path) { continue }
            var st = stat()
            let statOK = lstat(path, &st) == 0
            let oUID = statOK ? st.st_uid : 0
            let oGID = statOK ? st.st_gid : 0
            let oMode = statOK ? UInt16(st.st_mode & 0o7777) : 0o644
            if statOK && (st.st_flags & anyImmutableMask) != 0 {
                unlockedInBatch += 1
            }

            let qPath = shellQuote(path)
            let destPath = "\(recoveryFolder)/\(idx)_\(item.url.lastPathComponent)"
            let qDest = shellQuote(destPath)

            scriptLines.append("if [ -e \(qPath) ] || [ -L \(qPath) ]; then")
            if path.hasSuffix(".app") {
                scriptLines.append("  pkill -TERM -f \(shellQuote(path + "/Contents/")) >/dev/null 2>&1 || true")
            }
            if path.hasPrefix("/Library/LaunchDaemons/") && path.hasSuffix(".plist") {
                scriptLines.append("  launchctl bootout system \(qPath) >/dev/null 2>&1 || true")
            } else if path.contains("/Library/LaunchAgents/") && path.hasSuffix(".plist") {
                scriptLines.append("  launchctl bootout gui/\(uid) \(qPath) >/dev/null 2>&1 || true")
            }
            scriptLines.append("  chflags -R nouchg,noschg,nouappnd,nosappnd \(qPath) >/dev/null 2>&1 || true")
            scriptLines.append("  mv -f \(qPath) \(qDest) >/dev/null 2>&1 || true")
            scriptLines.append("  chown -hR \(uid):\(gid) \(qDest) >/dev/null 2>&1 || true")
            scriptLines.append("fi")
            plannedAudits.append((item, destPath, oUID, oGID, oMode))
        }

        let fullScript = scriptLines.joined(separator: "\n")
        let ok = await Self.runAdminShellCommandOnce(fullScript)
        if !ok {
            let errs = items.map { ($0.url.path, "Administrator authorization cancelled") }
            return TrashBatchResult(movedCount: 0, freedBytes: 0, unlockedImmutableCount: 0, failures: errs)
        }

        var moved = 0
        var freed: Int64 = 0
        var actualFailures: [(String, String)] = []

        for (item, dest, oUID, oGID, oMode) in plannedAudits {
            let origStillThere = FileManager.default.fileExists(atPath: item.url.path)
            let destExists = FileManager.default.fileExists(atPath: dest)

            if destExists && !origStillThere {
                moved += 1
                if !item.isAPFSClone { freed += item.physicalBytes }
                await DatabaseActor.shared.recordTrashAudit(TrashAuditRecord(
                    id: UUID().uuidString,
                    originalPath: item.url.path,
                    trashedPath: dest,
                    originalUID: oUID,
                    originalGID: oGID,
                    originalMode: oMode,
                    byteSize: item.physicalBytes,
                    deletedAt: Date(),
                    moduleRaw: item.module.rawValue
                ))
            } else if origStillThere {
                actualFailures.append((item.url.path, "Protected by macOS SIP, App Management, or an active System Extension"))
            }
        }
        return TrashBatchResult(movedCount: moved, freedBytes: freed, unlockedImmutableCount: unlockedInBatch, failures: actualFailures)
    }

    public func restoreFromTrash(_ record: TrashAuditRecord) async -> Bool {
        guard FileManager.default.fileExists(atPath: record.trashedPath) else { return false }
        let parentDir = URL(fileURLWithPath: record.originalPath).deletingLastPathComponent().path

        if record.originalUID == 0 || !FileManager.default.isWritableFile(atPath: parentDir) {
            let cmd = [
                "mkdir -p \(shellQuote(parentDir))",
                "mv -f \(shellQuote(record.trashedPath)) \(shellQuote(record.originalPath))",
                "chown -h \(record.originalUID):\(record.originalGID) \(shellQuote(record.originalPath))",
                "chmod \(String(record.originalMode, radix: 8)) \(shellQuote(record.originalPath))"
            ].joined(separator: "\n")
            let ok = await Self.runAdminShellCommandOnce(cmd)
            if ok { await DatabaseActor.shared.removeTrashAudit(id: record.id) }
            return ok
        } else {
            do {
                try FileManager.default.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
                try FileManager.default.moveItem(atPath: record.trashedPath, toPath: record.originalPath)
                await DatabaseActor.shared.removeTrashAudit(id: record.id)
                return true
            } catch {
                return false
            }
        }
    }

    public static func runAdminShellCommandOnce(_ shellCommand: String) async -> Bool {
        if let sessionOutcome = await EphemeralRootSessionManager.shared.executePrivilegedScript(shellCommand) {
            return sessionOutcome
        }
        return await MainActor.run {
            EphemeralRootSessionManager.runSingleShotAdminScriptFile(shellCommand)
        }
    }

    public func shellQuote(_ s: String) -> String {
        return "'" + s.replacingOccurrences(of: "'", with: #"'\\''"#) + "'"
    }
}
