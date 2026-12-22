import Foundation
import MacLimparCore

/// High-speed native replacement for slow `pkgutil --files` shell loops.
/// Reads `/var/db/receipts/*.plist` + streams `/usr/bin/lsbom -s /var/db/receipts/*.bom` directly into SQLite.
public final class PkgReceiptIndexer {
    public static let shared = PkgReceiptIndexer()
    private let receiptsDir = URL(fileURLWithPath: "/var/db/receipts")

    private init() {}

    public func syncReceiptsToSQLite() async {
        guard let files = try? FileManager.default.contentsOfDirectory(at: receiptsDir, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return
        }
        let plistURLs = files.filter { $0.pathExtension == "plist" && !$0.lastPathComponent.hasPrefix("com.apple.") }

        for plistURL in plistURLs {
            let pkgID = plistURL.deletingPathExtension().lastPathComponent
            if await DatabaseActor.shared.hasIndexedPkg(pkgID) { continue }

            let bomURL = plistURL.deletingPathExtension().appendingPathExtension("bom")
            guard FileManager.default.isReadableFile(atPath: bomURL.path) else { continue }

            let extracted: (paths: [String], ts: Double)? = try? await ConcurrencyLimiter.shared.runUtility {
                var prefixPath = "/"
                var installTS = Date().timeIntervalSince1970
                if let dict = NSDictionary(contentsOf: plistURL) {
                    if let p = dict["InstallPrefixPath"] as? String, !p.isEmpty {
                        prefixPath = p.hasPrefix("/") ? p : "/\(p)"
                    }
                    if let d = dict["InstallDate"] as? Date {
                        installTS = d.timeIntervalSince1970
                    }
                }

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/lsbom")
                proc.arguments = ["-s", bomURL.path]
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = Pipe()
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()

                guard let text = String(data: data, encoding: .utf8) else { return ([], installTS) }
                var topLevelPaths: [String] = []
                for rawLine in text.components(separatedBy: .newlines) {
                    var rel = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    if rel.isEmpty || rel == "." { continue }
                    if rel.hasPrefix("./") { rel.removeFirst(2) }
                    let depth = rel.split(separator: "/").count
                    if depth <= 3 {
                        let full = (prefixPath as NSString).appendingPathComponent(rel)
                        topLevelPaths.append(full)
                    }
                    if topLevelPaths.count >= 400 { break }
                }
                return (topLevelPaths, installTS)
            }

            if let info = extracted, !info.paths.isEmpty {
                await DatabaseActor.shared.insertPkgFilesBatch(pkgID: pkgID, paths: info.paths, installDate: info.ts)
            }
        }
    }
}
