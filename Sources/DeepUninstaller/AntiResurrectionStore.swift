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
/// Prevents rogue apps from silently recreating `.plist` agents, while keeping a prominent
/// 1-click Unlock list so legitimate future re-installations never break mysteriously!
public final class AntiResurrectionStore: ObservableObject {
    public static let shared = AntiResurrectionStore()

    @Published public private(set) var entries: [TombstoneLockEntry] = []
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
        entries = decoded.map { item in
            var copy = item
            copy.isCurrentlyImmutable = Self.hasUserImmutableFlag(path: item.targetPath)
            return copy
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: jsonURL)
        }
    }

    public static func hasUserImmutableFlag(path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_flags & UInt32(UF_IMMUTABLE)) != 0
    }

    /// Moves any existing rogue plist to Trash FIRST, writes a minimal `Disabled = true` tombstone plist,
    /// and sets `chflags uchg` so non-root rogue updaters cannot overwrite it.
    @MainActor
    public func lockPathAgainstResurrection(path: String, vendorNote: String) async -> Bool {
        guard !SafeTrashEngine.shared.isProtectedSystemPath(path) else { return false }
        let url = URL(fileURLWithPath: path)
        let requiresAdmin = path.hasPrefix("/Library/")

        if FileManager.default.fileExists(atPath: path) && !Self.hasUserImmutableFlag(path: path) {
            let cand = CleanupCandidate(
                url: url, physicalBytes: 4096, requiresAdmin: requiresAdmin,
                confidence: .safeExact, isSelected: true, module: .deepUninstaller,
                categoryKey: "Anti-Resurrection", humanTitle: url.lastPathComponent,
                humanDescription: vendorNote, hoverImpactNote: "Moved to Trash before placing uchg tombstone lock"
            )
            _ = await SafeTrashEngine.shared.moveCandidatesToTrash([cand])
        }

        let minimalDisabledPlist = #"""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>org.maclimpar.tombstone.\#(url.deletingPathExtension().lastPathComponent)</string>
            <key>Disabled</key>
            <true/>
        </dict>
        </plist>
        """#

        var locked = false
        if requiresAdmin {
            let qPath = SafeTrashEngine.shared.shellQuote(path)
            let cmd = "printf '%s' \(SafeTrashEngine.shared.shellQuote(minimalDisabledPlist)) > \(qPath) && chflags uchg \(qPath)"
            locked = await SafeTrashEngine.runAdminShellCommandOnce(cmd)
        } else {
            do {
                try minimalDisabledPlist.write(toFile: path, atomically: true, encoding: .utf8)
                locked = (chflags(path, UInt32(UF_IMMUTABLE)) == 0)
            } catch {
                locked = false
            }
        }

        if locked {
            entries.removeAll { $0.targetPath == path }
            entries.insert(TombstoneLockEntry(targetPath: path, vendorNote: vendorNote, lockedAt: Date(), isCurrentlyImmutable: true), at: 0)
            save()
        }
        return locked
    }

    /// 1-click unlock (`chflags nouchg`) and move tombstone file to Trash so official installers work normally again.
    @MainActor
    public func unlockAndRemoveTombstone(_ entry: TombstoneLockEntry) async -> Bool {
        let path = entry.targetPath
        let requiresAdmin = path.hasPrefix("/Library/")
        var ok = false
        if requiresAdmin {
            let qPath = SafeTrashEngine.shared.shellQuote(path)
            ok = await SafeTrashEngine.runAdminShellCommandOnce("chflags nouchg \(qPath) && rm -f \(qPath)")
        } else {
            _ = chflags(path, 0)
            var trashed: NSURL?
            try? FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &trashed)
            ok = !FileManager.default.fileExists(atPath: path)
        }
        if ok {
            entries.removeAll { $0.targetPath == path }
            save()
        }
        return ok
    }
}
