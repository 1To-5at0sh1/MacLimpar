import Foundation
import MacLimparCore

public struct MoleEngineStatus: Codable {
    public let sourceLabel: String
    public let executablePath: String?
    public let version: String
    public let canRollback: Bool

    public init(sourceLabel: String, executablePath: String?, version: String, canRollback: Bool) {
        self.sourceLabel = sourceLabel
        self.executablePath = executablePath
        self.version = version
        self.canRollback = canRollback
    }
}

/// Manages the Dual-Layer Mole Core without EVER mutating `MacLimpar.app` bundle contents
/// and without EVER running a synchronous subprocess on the UI main thread.
public final class MoleEngineManager: ObservableObject {
    public static let shared = MoleEngineManager()

    @Published public private(set) var status: MoleEngineStatus
    @Published public private(set) var isUpdating: Bool = false
    @Published public var lastUpdateMessage: String?

    private let enginesRoot: URL

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MacLimpar/Engines/mole", isDirectory: true)
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        self.enginesRoot = appSupport
        self.status = MoleEngineStatus(sourceLabel: "Checking Mole Engine...", executablePath: nil, version: "—", canRollback: false)
        refreshStatusAsync()
    }

    public func refreshStatusAsync() {
        let root = self.enginesRoot
        let bundledSeed = Bundle.main.resourceURL?.appendingPathComponent("MoleSeed/mole").path

        Task.detached(priority: .utility) {
            let computed = Self.detectEngineOffMainThread(enginesRoot: root, bundledSeedPath: bundledSeed)
            await MainActor.run {
                self.status = computed
            }
        }
    }

    private static func detectEngineOffMainThread(enginesRoot: URL, bundledSeedPath: String?) -> MoleEngineStatus {
        let overlayBin = enginesRoot.appendingPathComponent("current/mole")
        let prevLink = enginesRoot.appendingPathComponent("previous")
        let canRollback = FileManager.default.fileExists(atPath: prevLink.path)

        if FileManager.default.isExecutableFile(atPath: overlayBin.path) {
            let ver = probeVersionSafe(at: overlayBin.path) ?? "Overlay"
            return MoleEngineStatus(sourceLabel: "Official Hot-Update Overlay", executablePath: overlayBin.path, version: ver, canRollback: canRollback)
        }

        for brewPath in ["/opt/homebrew/bin/mo", "/usr/local/bin/mo", "\(NSHomeDirectory())/.local/bin/mo"] {
            if FileManager.default.isExecutableFile(atPath: brewPath) {
                let ver = probeVersionSafe(at: brewPath) ?? "Local CLI"
                return MoleEngineStatus(sourceLabel: "Homebrew / Local Mole", executablePath: brewPath, version: ver, canRollback: canRollback)
            }
        }

        if let seedPath = bundledSeedPath, FileManager.default.isExecutableFile(atPath: seedPath) {
            let ver = probeVersionSafe(at: seedPath) ?? "Bundled Seed"
            return MoleEngineStatus(sourceLabel: "Bundled MoleSeed", executablePath: seedPath, version: ver, canRollback: canRollback)
        }

        return MoleEngineStatus(sourceLabel: "Built-in Native Rules (Click Update to pull Mole)", executablePath: nil, version: "Native", canRollback: false)
    }

    private static func probeVersionSafe(at binPath: String) -> String? {
        guard let out = SafeSubprocessRunner.run(executable: binPath, arguments: ["--version"], timeoutSeconds: 2.0) else {
            return nil
        }
        let cleaned = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.components(separatedBy: .newlines).first
    }

    @MainActor
    public func pullLatestFromOfficialGitHub() async {
        guard !isUpdating else { return }
        isUpdating = true
        lastUpdateMessage = LocalizationManager.shared.tr("正在检查 tw93/Mole 官方最新版本...", "正在檢查 tw93/Mole 官方最新版本...", "Checking latest tw93/Mole release...")
        defer { isUpdating = false }

        do {
            let root = self.enginesRoot
            let tag = try await ConcurrencyLimiter.shared.runUtilityAsync { () -> String in
                let apiURL = URL(string: "https://api.github.com/repos/tw93/Mole/releases/latest")!
                var req = URLRequest(url: apiURL, timeoutInterval: 20)
                req.setValue("MacLimpar-Updater/1.0", forHTTPHeaderField: "User-Agent")
                let (data, _) = try await URLSession.shared.data(for: req)
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tagName = json["tag_name"] as? String else {
                    throw NSError(domain: "MoleUpdate", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid GitHub release payload"])
                }

                let targetDir = root.appendingPathComponent(tagName, isDirectory: true)
                if !FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("mole").path) {
                    try? FileManager.default.removeItem(at: targetDir)
                    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

                    let tarURL = URL(string: "https://github.com/tw93/Mole/archive/refs/tags/\(tagName).tar.gz")!
                    let (tarData, _) = try await URLSession.shared.data(from: tarURL)
                    let tmpTar = root.appendingPathComponent("download_\(tagName).tar.gz")
                    try tarData.write(to: tmpTar)
                    defer { try? FileManager.default.removeItem(at: tmpTar) }

                    _ = SafeSubprocessRunner.run(
                        executable: "/usr/bin/tar",
                        arguments: ["-xzf", tmpTar.path, "--strip-components=1", "-C", targetDir.path],
                        timeoutSeconds: 20.0
                    )

                    let binDir = targetDir.appendingPathComponent("bin", isDirectory: true)
                    try? FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
                    for (asset, localName) in [("analyze-darwin-arm64", "analyze-go"), ("status-darwin-arm64", "status-go")] {
                        if let assetURL = URL(string: "https://github.com/tw93/Mole/releases/download/\(tagName)/\(asset)"),
                           let (binData, resp) = try? await URLSession.shared.data(from: assetURL),
                           (resp as? HTTPURLResponse)?.statusCode == 200 {
                            let dest = binDir.appendingPathComponent(localName)
                            try? binData.write(to: dest)
                            chmod(dest.path, 0o755)
                        }
                    }
                    chmod(targetDir.appendingPathComponent("mole").path, 0o755)
                }

                let currentLink = root.appendingPathComponent("current")
                let prevLink = root.appendingPathComponent("previous")
                if let existingDest = try? FileManager.default.destinationOfSymbolicLink(atPath: currentLink.path) {
                    try? FileManager.default.removeItem(at: prevLink)
                    try? FileManager.default.createSymbolicLink(atPath: prevLink.path, withDestinationPath: existingDest)
                }
                try? FileManager.default.removeItem(at: currentLink)
                try FileManager.default.createSymbolicLink(atPath: currentLink.path, withDestinationPath: targetDir.path)
                return tagName
            }
            refreshStatusAsync()
            lastUpdateMessage = LocalizationManager.shared.tr("已同步至官方 Mole \(tag)", "已同步至官方 Mole \(tag)", "Updated to official Mole \(tag)")
        } catch {
            lastUpdateMessage = LocalizationManager.shared.tr("更新失败：\(error.localizedDescription)", "更新失敗：\(error.localizedDescription)", "Update failed: \(error.localizedDescription)")
        }
    }

    @MainActor
    public func rollbackToPreviousEngine() {
        let currentLink = enginesRoot.appendingPathComponent("current")
        let prevLink = enginesRoot.appendingPathComponent("previous")
        guard let prevDest = try? FileManager.default.destinationOfSymbolicLink(atPath: prevLink.path) else { return }
        try? FileManager.default.removeItem(at: currentLink)
        try? FileManager.default.createSymbolicLink(atPath: currentLink.path, withDestinationPath: prevDest)
        refreshStatusAsync()
        lastUpdateMessage = LocalizationManager.shared.tr("已回退至上一版稳定引擎", "已回退至上一版穩定引擎", "Rolled back to previous engine version")
    }
}
