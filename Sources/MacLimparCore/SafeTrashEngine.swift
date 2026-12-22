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
/// - User files: Unloads user LaunchAgent plists (`launchctl bootout`), clears rogue user-level `chflags uchg/uappnd` self-protection flags, then `FileManager.default.trashItem`.
/// - System root files: Executes silently via `EphemeralRootSessionManager` when active (0 prompts!), or via a single temp-script AppleScript admin prompt.
/// - Preserves MacLimpar's own `org.maclimpar.tombstone.*` Anti-Resurrection locks during cart checkouts.
/// - Hard blocks `/System`, `/usr`, `/bin`, `/sbin`, `/Library/Apple`, and `com.apple.*`.
public final class SafeTrashEngine {
    public static let shared = SafeTrashEngine()

    private let forbiddenPrefixes: [String] = [
        "/System", "/usr/bin", "/usr/sbin", "/usr/lib", "/bin", "/sbin", "/Library/Apple", "/private/var/db/receipts"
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
            if isProtectedSystemPath(path) {
                failures.append((path, "Blocked by MacLimpar system path protection"))
                continue
            }
            guard FileManager.default.fileExists(atPath: path) else { continue }

            var st = stat()
            let statOK = lstat(path, &st) == 0
            let origUID = statOK ? st.st_uid : currentUID
            let origGID = statOK ? st.st_gid : getgid()
            let origMode = statOK ? UInt16(st.st_mode & 0o7777) : 0o644

            // Never destroy MacLimpar's own active Anti-Resurrection tombstone lock during a cart checkout!
            if statOK && path.hasSuffix(".plist") && st.st_size < 2048 && (st.st_flags & (userImmutableMask | sysImmutableMask)) != 0 {
                if let content = try? String(contentsOfFile: path, encoding: .utf8),
                   content.contains("org.maclimpar.tombstone.") {
                    continue
                }
            }

            // System-immutable flag (`schg`) or non-current-user ownership requires root escalation
            if statOK && ((st.st_flags & sysImmutableMask) != 0 || st.st_uid != currentUID) {
                privilegedQueue.append(item)
                continue
            }

            // Automatically unlock rogue user-immutable (`uchg`) self-protection lock before trashing!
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
            if path.hasPrefix("/Library/LaunchDaemons/") && path.hasSuffix(".plist") {
                scriptLines.append("  launchctl bootout system \(qPath) >/dev/null 2>&1 || true")
            } else if path.contains("/Library/LaunchAgents/") && path.hasSuffix(".plist") {
                scriptLines.append("  launchctl bootout gui/\(uid) \(qPath) >/dev/null 2>&1 || true")
            }
            scriptLines.append("  chflags -R nouchg,noschg,nouappnd,nosappnd \(qPath) >/dev/null 2>&1 || true")
            scriptLines.append("  mv -f \(qPath) \(qDest)")
            scriptLines.append("  chown -hR \(uid):\(gid) \(qDest) >/dev/null 2>&1 || true")
            scriptLines.append("fi")
            plannedAudits.append((item, destPath, oUID, oGID, oMode))
        }

        let fullScript = scriptLines.joined(separator: "\n")
        let ok = await Self.runAdminShellCommandOnce(fullScript)
        if !ok {
            let errs = items.map { ($0.url.path, "Administrator authorization cancelled or failed") }
            return TrashBatchResult(movedCount: 0, freedBytes: 0, unlockedImmutableCount: 0, failures: errs)
        }

        var moved = 0
        var freed: Int64 = 0
        for (item, dest, oUID, oGID, oMode) in plannedAudits where FileManager.default.fileExists(atPath: dest) {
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
        }
        return TrashBatchResult(movedCount: moved, freedBytes: freed, unlockedImmutableCount: unlockedInBatch, failures: [])
    }

    /// Put back a trashed item from the audit history (uses Ephemeral Root Session if active, else single prompt).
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

    /// Central privileged execution gateway:
    /// 1. If the user toggled ON Ephemeral Root Session in Settings/Top-Bar, runs silently with 0 password prompts!
    /// 2. Otherwise writes a temp `/bin/bash` script file and prompts once (100% immune to multiline/quote AppleScript bugs!).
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
