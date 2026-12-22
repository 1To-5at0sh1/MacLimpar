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
/// - System root files: Single-shot AppleScript admin prompt (`bootout` + `chflags -R nouchg,noschg` + move into `~/.Trash/MacLimpar-System-<ts>/` + `chown -h uid:gid`).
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

            // System-immutable flag (`schg`) requires root escalation
            if statOK && (st.st_flags & sysImmutableMask) != 0 {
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

            // If trashing a user LaunchAgent plist, unload it first so the live daemon/agent stops right away!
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
                // Escalate nested immutable subfiles or permission failures into the single-shot admin batch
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
            "set -e",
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

            let destPath = "\(recoveryFolder)/\(idx)_\(item.url.lastPathComponent)"
            if path.hasPrefix("/Library/LaunchDaemons/") && path.hasSuffix(".plist") {
                scriptLines.append("launchctl bootout system \(shellQuote(path)) >/dev/null 2>&1 || true")
            } else if path.hasPrefix("/Library/LaunchAgents/") && path.hasSuffix(".plist") {
                scriptLines.append("launchctl bootout gui/\(uid) \(shellQuote(path)) >/dev/null 2>&1 || true")
            }
            // Strip rogue self-protection BSD flags (`uchg`, `schg`, `uappnd`, `sappnd`) cleanly before moving to Trash
            scriptLines.append("chflags -R nouchg,noschg,nouappnd,nosappnd \(shellQuote(path)) >/dev/null 2>&1 || true")
            scriptLines.append("mv -f \(shellQuote(path)) \(shellQuote(destPath))")
            scriptLines.append("chown -hR \(uid):\(gid) \(shellQuote(destPath))")
            plannedAudits.append((item, destPath, oUID, oGID, oMode))
        }

        let joinedCommand = scriptLines.joined(separator: " && ")
        let ok = await Self.runAdminShellCommandOnce(joinedCommand)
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

    /// Put back a trashed item from the audit history (restores root ownership via single-shot prompt if needed).
    public func restoreFromTrash(_ record: TrashAuditRecord) async -> Bool {
        guard FileManager.default.fileExists(atPath: record.trashedPath) else { return false }
        let parentDir = URL(fileURLWithPath: record.originalPath).deletingLastPathComponent().path

        if record.originalUID == 0 || !FileManager.default.isWritableFile(atPath: parentDir) {
            let cmd = [
                "mkdir -p \(shellQuote(parentDir))",
                "mv -f \(shellQuote(record.trashedPath)) \(shellQuote(record.originalPath))",
                "chown -h \(record.originalUID):\(record.originalGID) \(shellQuote(record.originalPath))",
                "chmod \(String(record.originalMode, radix: 8)) \(shellQuote(record.originalPath))"
            ].joined(separator: " && ")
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

    /// Single-shot on-demand macOS administrator prompt (0 background helper daemons).
    public static func runAdminShellCommandOnce(_ shellCommand: String) async -> Bool {
        await MainActor.run {
            let escaped = shellCommand
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let appleScriptSource = "do shell script \"\(escaped)\" with administrator privileges"
            var errorDict: NSDictionary?
            let script = NSAppleScript(source: appleScriptSource)
            _ = script?.executeAndReturnError(&errorDict)
            return errorDict == nil
        }
    }

    public func shellQuote(_ s: String) -> String {
        return "'" + s.replacingOccurrences(of: "'", with: #"'\\''"#) + "'"
    }
}
