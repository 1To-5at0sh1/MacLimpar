import Foundation
import Darwin
import MacLimparCore

public struct TombstoneLockEntry: Identifiable, Codable, Hashable {
    public var id: String { targetPath }
    public let targetPath: String
    public let vendorNote: String
    public let lockedAt: Date
    public var isCurrentlyImmutable: Bool

    public init(targetPath: String, vendorNote: String, lockedAt: Date, isCurrentlyImmutable: Bool) {
        self.targetPath = targetPath
        self.vendorNote = vendorNote
        self.lockedAt = lockedAt
        self.isCurrentlyImmutable = isCurrentlyImmutable
    }
}

/// Manages the local JSON Anti-Resurrection Blacklist + `chflags uchg` Tombstone Locks.
/// - Handles BOTH user-owned `~/Library` plists AND root-owned `/Library` or `~/Library` `.pkg`-installed plists in ONE atomic step!
/// - Automatically uses `EphemeralRootSessionManager` when active so locking/unlocking privileged plists needs 0 repeated password prompts.
public final class AntiResurrectionStore: ObservableObject {
    public static let shared = AntiResurrectionStore()

    @Published public private(set) var entries: [TombstoneLockEntry] = []
    @Published public private(set) var busyPaths: Set<String> = []
    private let jsonURL: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MacLimpar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.jsonURL = dir.appendingPathComponent("anti_resurrection_blacklist.json")
        load()
    }

    public func load() {
        guard let data = try? Data(contentsOf: jsonURL),
              let decoded = try? JSONDecoder().decode([TombstoneLockEntry].self, from: data) else {
            entries = []
            return
        }
        entries = decoded.compactMap { item in
            let stillImmutable = Self.hasAnyImmutableFlag(path: item.targetPath)
            let exists = FileManager.default.fileExists(atPath: item.targetPath)
            guard exists || stillImmutable else { return nil }
            var copy = item
            copy.isCurrentlyImmutable = stillImmutable
            return copy
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: jsonURL)
        }
    }

    public func entry(forPath path: String) -> TombstoneLockEntry? {
        entries.first { $0.targetPath == path }
    }

    public func isPathLocked(_ path: String) -> Bool {
        if entries.contains(where: { $0.targetPath == path }) && Self.hasAnyImmutableFlag(path: path) {
            return true
        }
        return Self.isMacLimparTombstoneFile(path: path)
    }

    public func isPathBusy(_ path: String) -> Bool {
        busyPaths.contains(path)
    }

    public static func hasAnyImmutableFlag(path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        let mask = UInt32(UF_IMMUTABLE | SF_IMMUTABLE)
        return (st.st_flags & mask) != 0
    }

    public static func hasUserImmutableFlag(path: String) -> Bool {
        hasAnyImmutableFlag(path: path)
    }

    public static func isMacLimparTombstoneFile(path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0,
              (st.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE)) != 0,
              st.st_size < 2048,
              let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            return false
        }
        return text.contains("org.maclimpar.tombstone.")
    }

    private static func requiresRootPrivilege(forPath path: String) -> Bool {
        if path.hasPrefix("/Library/") { return true }
        let uid = getuid()
        var st = stat()
        if lstat(path, &st) == 0 {
            if st.st_uid != uid { return true }
            if (st.st_flags & UInt32(SF_IMMUTABLE | SF_APPEND)) != 0 { return true }
        }
        let parentDir = URL(fileURLWithPath: path).deletingLastPathComponent().path
        var pst = stat()
        if lstat(parentDir, &pst) == 0 && pst.st_uid != uid && !FileManager.default.isWritableFile(atPath: parentDir) {
            return true
        }
        if FileManager.default.fileExists(atPath: parentDir) && !FileManager.default.isWritableFile(atPath: parentDir) {
            return true
        }
        return false
    }

    /// Toggles the Anti-Resurrection Lock ON or OFF cleanly for `path`, returning `(isNowLocked, succeeded)`.
    @MainActor
    public func toggleLock(path: String, vendorNote: String) async -> (isNowLocked: Bool, succeeded: Bool) {
        if busyPaths.contains(path) {
            return (isPathLocked(path), false)
        }
        if let existing = entry(forPath: path), Self.hasAnyImmutableFlag(path: path) {
            let ok = await unlockAndRemoveTombstone(existing)
            return (ok ? false : true, ok)
        } else if Self.isMacLimparTombstoneFile(path: path) {
            let temp = TombstoneLockEntry(targetPath: path, vendorNote: vendorNote, lockedAt: Date(), isCurrentlyImmutable: true)
            let ok = await unlockAndRemoveTombstone(temp)
            return (ok ? false : true, ok)
        } else {
            let ok = await lockPathAgainstResurrection(path: path, vendorNote: vendorNote)
            return (ok ? true : false, ok)
        }
    }

    /// Atomically moves any existing rogue plist to Trash FIRST, writes a `0644` `Disabled = true` tombstone plist,
    /// and sets `chflags uchg` (automatically escalating to root in ONE single batch when required!).
    @MainActor
    public func lockPathAgainstResurrection(path: String, vendorNote: String) async -> Bool {
        guard !SafeTrashEngine.shared.isProtectedSystemPath(path) else { return false }
        busyPaths.insert(path)
        defer { busyPaths.remove(path) }

        let url = URL(fileURLWithPath: path)
        let parentDir = url.deletingLastPathComponent().path
        let stem = url.deletingPathExtension().lastPathComponent
        let uid = getuid()
        let gid = getgid()

        let minimalDisabledPlist = """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>org.maclimpar.tombstone.\(stem)</string>
    <key>Disabled</key>
    <true/>
</dict>
</plist>
"""

        var locked = false

        // 1. Try zero-prompt user-level lock if owned & writable by current user
        if !Self.requiresRootPrivilege(forPath: path) {
            if path.contains("/Library/LaunchAgents/") {
                _ = SafeSubprocessRunner.run(executable: "/bin/launchctl", arguments: ["bootout", "gui/\(uid)", path], timeoutSeconds: 2.0)
            }
            if FileManager.default.fileExists(atPath: path) && !Self.isMacLimparTombstoneFile(path: path) {
                var st = stat()
                let statOK = lstat(path, &st) == 0
                if statOK && (st.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND)) != 0 {
                    _ = chflags(path, 0)
                }
                var trashedURL: NSURL?
                if (try? FileManager.default.trashItem(at: url, resultingItemURL: &trashedURL)) != nil {
                    let dest = (trashedURL as URL?)?.path ?? "\(NSHomeDirectory())/.Trash/\(url.lastPathComponent)"
                    await DatabaseActor.shared.recordTrashAudit(TrashAuditRecord(
                        id: UUID().uuidString,
                        originalPath: path,
                        trashedPath: dest,
                        originalUID: statOK ? st.st_uid : uid,
                        originalGID: statOK ? st.st_gid : gid,
                        originalMode: statOK ? UInt16(st.st_mode & 0o7777) : 0o644,
                        byteSize: statOK ? Int64(st.st_size) : 4096,
                        deletedAt: Date(),
                        moduleRaw: ModuleIdentifier.deepUninstaller.rawValue
                    ))
                }
            }

            do {
                try FileManager.default.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: path) {
                    _ = chflags(path, 0)
                }
                try minimalDisabledPlist.write(toFile: path, atomically: true, encoding: .utf8)
                _ = Darwin.chmod(path, 0o644)
                if chflags(path, UInt32(UF_IMMUTABLE)) == 0 && Self.isMacLimparTombstoneFile(path: path) {
                    locked = true
                }
            } catch {
                locked = false
            }
        }

        // 2. Single-shot / Ephemeral-Root atomic privileged execution (handles /Library AND root-owned ~/Library files in ONE call!)
        if !locked {
            var st = stat()
            let existedBefore = (lstat(path, &st) == 0) && !Self.isMacLimparTombstoneFile(path: path)
            let origUID = existedBefore ? st.st_uid : 0
            let origGID = existedBefore ? st.st_gid : 0
            let origMode = existedBefore ? UInt16(st.st_mode & 0o7777) : 0o644
            let origSize = existedBefore ? Int64(st.st_size) : 4096

            let stamp = Int(Date().timeIntervalSince1970)
            let recoveryFolder = "\(NSHomeDirectory())/.Trash/MacLimpar-System-\(stamp)"
            let destTrashPath = "\(recoveryFolder)/\(url.lastPathComponent)"

            let qPath = SafeTrashEngine.shared.shellQuote(path)
            let qDir = SafeTrashEngine.shared.shellQuote(parentDir)
            let qRec = SafeTrashEngine.shared.shellQuote(recoveryFolder)
            let qDest = SafeTrashEngine.shared.shellQuote(destTrashPath)

            let atomicRootScript = """
set -e
if [ -e \(qPath) ] || [ -L \(qPath) ]; then
  launchctl bootout system \(qPath) >/dev/null 2>&1 || true
  launchctl bootout gui/\(uid) \(qPath) >/dev/null 2>&1 || true
  chflags -R nouchg,noschg,nouappnd,nosappnd \(qPath) >/dev/null 2>&1 || true
  if ! grep -q 'org.maclimpar.tombstone.' \(qPath) 2>/dev/null; then
    mkdir -p \(qRec)
    chown -h \(uid):\(gid) \(qRec)
    mv -f \(qPath) \(qDest)
    chown -hR \(uid):\(gid) \(qDest) >/dev/null 2>&1 || true
  else
    rm -f \(qPath)
  fi
fi
mkdir -p \(qDir)
cat << 'MACLIMPAR_TOMBSTONE_EOF' > \(qPath)
\(minimalDisabledPlist)
MACLIMPAR_TOMBSTONE_EOF
chmod 0644 \(qPath)
chflags uchg \(qPath)
"""
            let adminOK = await SafeTrashEngine.runAdminShellCommandOnce(atomicRootScript)
            if adminOK && Self.hasAnyImmutableFlag(path: path) {
                locked = true
                if existedBefore && FileManager.default.fileExists(atPath: destTrashPath) {
                    await DatabaseActor.shared.recordTrashAudit(TrashAuditRecord(
                        id: UUID().uuidString,
                        originalPath: path,
                        trashedPath: destTrashPath,
                        originalUID: origUID,
                        originalGID: origGID,
                        originalMode: origMode,
                        byteSize: origSize,
                        deletedAt: Date(),
                        moduleRaw: ModuleIdentifier.deepUninstaller.rawValue
                    ))
                }
            }
        }

        if locked {
            entries.removeAll { $0.targetPath == path }
            entries.insert(TombstoneLockEntry(targetPath: path, vendorNote: vendorNote, lockedAt: Date(), isCurrentlyImmutable: true), at: 0)
            save()
        }
        return locked
    }

    /// 1-click unlock (`chflags nouchg`) and remove tombstone file so official installers work normally again.
    @MainActor
    public func unlockAndRemoveTombstone(_ entry: TombstoneLockEntry) async -> Bool {
        let path = entry.targetPath
        busyPaths.insert(path)
        defer { busyPaths.remove(path) }

        var ok = false
        if !Self.requiresRootPrivilege(forPath: path) {
            if chflags(path, 0) == 0 {
                if FileManager.default.fileExists(atPath: path) {
                    var trashed: NSURL?
                    try? FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &trashed)
                }
                ok = !FileManager.default.fileExists(atPath: path)
            }
        }

        if !ok {
            let qPath = SafeTrashEngine.shared.shellQuote(path)
            let script = """
chflags -R nouchg,noschg,nouappnd,nosappnd \(qPath) >/dev/null 2>&1 || true
rm -f \(qPath)
"""
            let adminOK = await SafeTrashEngine.runAdminShellCommandOnce(script)
            if adminOK {
                ok = !FileManager.default.fileExists(atPath: path)
            }
        }

        if ok {
            entries.removeAll { $0.targetPath == path }
            save()
        }
        return ok
    }
}
