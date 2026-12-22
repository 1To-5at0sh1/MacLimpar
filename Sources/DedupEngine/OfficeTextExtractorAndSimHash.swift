import Foundation
import Compression
import PDFKit
import MacLimparCore

public struct NearDuplicateDocCluster: Identifiable, Hashable {
    public let id: String
    public let normalizedBaseName: String
    public let files: [URL]
    public let maxHammingDistance: Int

    public init(id: String, normalizedBaseName: String, files: [URL], maxHammingDistance: Int) {
        self.id = id
        self.normalizedBaseName = normalizedBaseName
        self.files = files
        self.maxHammingDistance = maxHammingDistance
    }
}

/// Pure Swift Zero-AI Document Text Extractor & 64-bit SimHash Near-Duplicate Clustering Engine.
/// - `.docx` / `.pptx` / `.xlsx`: Native PKZIP Central Directory + Apple `Compression` raw DEFLATE XML stream reader (stops at 4,000 chars, 0 subprocess forks!).
/// - `.pdf`: Apple `PDFKit` page text extraction up to 4,000 chars.
/// - `.doc` / `.rtf` / `.odt`: `/usr/bin/textutil -convert txt -stdout` fallback.
/// - `.md` / `.txt` / `.csv`: Direct UTF-8 prefix read.
public enum OfficeTextExtractorAndSimHash {
    public static let supportedDocExtensions: Set<String> = [
        "docx", "pptx", "xlsx", "pdf", "md", "txt", "doc", "rtf", "odt"
    ]

    public static func extractLeadingPlainText(from url: URL, maxChars: Int = 4_000) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "md", "txt":
            guard let fh = try? FileHandle(forReadingFrom: url),
                  let data = try? fh.read(upToCount: maxChars * 4) else { return "" }
            try? fh.close()
            let str = String(decoding: data, as: UTF8.self)
            return String(str.prefix(maxChars))

        case "pdf":
            guard let doc = PDFDocument(url: url) else { return "" }
            var out = ""
            for i in 0..<min(doc.pageCount, 15) {
                if let pageText = doc.page(at: i)?.string {
                    out.append(pageText)
                    out.append("\n")
                    if out.count >= maxChars { break }
                }
            }
            return String(out.prefix(maxChars))

        case "docx", "pptx", "xlsx":
            return extractOpenXMLZipText(from: url, ext: ext, maxChars: maxChars)

        case "doc", "rtf", "odt":
            return extractViaTextutil(from: url, maxChars: maxChars)

        default:
            return ""
        }
    }

    // MARK: - Native PKZIP + Raw DEFLATE (`COMPRESSION_ZLIB`) OpenXML Reader
    private static func extractOpenXMLZipText(from url: URL, ext: String, maxChars: Int) -> String {
        guard let archive = try? Data(contentsOf: url, options: .mappedIfSafe), archive.count > 22 else {
            return ""
        }
        // Locate End of Central Directory (EOCD signature 0x06054b50) scanning backward from end
        let minOffset = max(0, archive.count - 65_557)
        var eocdOffset: Int?
        for i in stride(from: archive.count - 22, through: minOffset, by: -1) {
            if readUInt32LE(archive, i) == 0x06054b50 {
                eocdOffset = i
                break
            }
        }
        guard let eocd = eocdOffset else { return "" }
        let totalEntries = Int(readUInt16LE(archive, eocd + 10))
        let cdOffset = Int(readUInt32LE(archive, eocd + 16))
        guard cdOffset >= 0 && cdOffset < archive.count else { return "" }

        var collected = ""
        var cursor = cdOffset

        for _ in 0..<totalEntries {
            guard cursor + 46 <= archive.count, readUInt32LE(archive, cursor) == 0x02014b50 else { break }
            let method = readUInt16LE(archive, cursor + 10)
            let compSize = Int(readUInt32LE(archive, cursor + 20))
            let uncompSize = Int(readUInt32LE(archive, cursor + 24))
            let nameLen = Int(readUInt16LE(archive, cursor + 28))
            let extraLen = Int(readUInt16LE(archive, cursor + 30))
            let commentLen = Int(readUInt16LE(archive, cursor + 32))
            let localHeaderOffset = Int(readUInt32LE(archive, cursor + 42))

            guard cursor + 46 + nameLen <= archive.count else { break }
            let entryName = String(decoding: archive.subdata(in: (cursor + 46)..<(cursor + 46 + nameLen)), as: UTF8.self)
            cursor += 46 + nameLen + extraLen + commentLen

            let isTargetXML: Bool = {
                if ext == "docx" { return entryName == "word/document.xml" }
                if ext == "pptx" { return entryName.hasPrefix("ppt/slides/slide") && entryName.hasSuffix(".xml") }
                if ext == "xlsx" { return entryName == "xl/sharedStrings.xml" || entryName.hasPrefix("xl/worksheets/sheet") }
                return false
            }()
            guard isTargetXML else { continue }

            // Read Local File Header (0x04034b50) to find exact payload offset
            guard localHeaderOffset + 30 <= archive.count, readUInt32LE(archive, localHeaderOffset) == 0x04034b50 else { continue }
            let lNameLen = Int(readUInt16LE(archive, localHeaderOffset + 26))
            let lExtraLen = Int(readUInt16LE(archive, localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + lNameLen + lExtraLen
            guard compSize > 0, dataStart + compSize <= archive.count else { continue }

            let payload = archive.subdata(in: dataStart..<(dataStart + compSize))
            let xmlData: Data?
            if method == 0 {
                xmlData = payload
            } else if method == 8 {
                let cap = min(max(uncompSize, compSize * 4), 2 * 1024 * 1024) // Cap buffer at 2MB per XML part
                var dst = Data(count: cap)
                let decodedBytes = dst.withUnsafeMutableBytes { dstPtr -> Int in
                    payload.withUnsafeBytes { srcPtr -> Int in
                        guard let dBase = dstPtr.bindMemory(to: UInt8.self).baseAddress,
                              let sBase = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                        return compression_decode_buffer(dBase, cap, sBase, payload.count, nil, COMPRESSION_ZLIB)
                    }
                }
                xmlData = decodedBytes > 0 ? dst.prefix(decodedBytes) : nil
            } else {
                xmlData = nil
            }

            if let xml = xmlData {
                let stripped = stripXMLTagsToPlainText(xml, limit: maxChars - collected.count)
                collected.append(stripped)
                collected.append("\n")
                if collected.count >= maxChars { break }
            }
        }
        return String(collected.prefix(maxChars))
    }

    private static func stripXMLTagsToPlainText(_ xmlData: Data, limit: Int) -> String {
        let raw = String(decoding: xmlData, as: UTF8.self)
        var out = String()
        out.reserveCapacity(min(limit, 4096))
        var insideTag = false
        var tagBuf = ""

        for ch in raw {
            if ch == "<" {
                insideTag = true
                tagBuf.removeAll(keepingCapacity: true)
            } else if ch == ">" {
                insideTag = false
                if tagBuf == "/w:p" || tagBuf == "/a:p" || tagBuf == "/si" || tagBuf == "w:br/" {
                    out.append("\n")
                }
            } else if insideTag {
                if tagBuf.count < 12 { tagBuf.append(ch) }
            } else {
                out.append(ch)
                if out.count >= limit { break }
            }
        }
        return out
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
    }

    private static func extractViaTextutil(from url: URL, maxChars: Int) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        proc.arguments = ["-convert", "txt", "-stdout", url.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        guard (try? proc.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let str = String(decoding: data, as: UTF8.self)
        return String(str.prefix(maxChars))
    }

    private static func readUInt16LE(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8) | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
    }

    // MARK: - Filename Suffix Normalization + 64-bit SimHash Clustering
    public static func normalizeDocumentStem(_ url: URL) -> String {
        var stem = url.deletingPathExtension().lastPathComponent.lowercased()
        let patterns = [
            "[-_\\s]*(副本|拷贝|copy|final|最终版|定稿|修改版)[-\\s_0-9]*",
            "\\s*\\(\\d+\\)\\s*",
            "[-_\\s]+v\\d+(\\.\\d+)?",
            "[-_\\s]*20\\d{2}[-_.]?\\d{2}[-_.]?\\d{2}"
        ]
        for pat in patterns {
            if let rx = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) {
                stem = rx.stringByReplacingMatches(in: stem, range: NSRange(stem.startIndex..<stem.endIndex, in: stem), withTemplate: "")
            }
        }
        return stem.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Computes a 64-bit SimHash over character bigrams / word tokens using FNV-1a 64-bit hashing.
    public static func computeSimHash64(for text: String) -> UInt64 {
        let cleaned = text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
        guard cleaned.count >= 16 else { return 0 }

        var weights = [Int](repeating: 0, count: 64)
        let chars = Array(cleaned.prefix(4000))

        // Character 3-shingles work uniformly across Chinese, English, and mixed documents without heavy NLP models
        let step = max(1, chars.count > 2000 ? 2 : 1)
        for i in stride(from: 0, to: max(0, chars.count - 2), by: step) {
            var hash: UInt64 = 14695981039346656037 // FNV-1a offset basis
            for k in 0..<3 {
                for scalar in chars[i + k].unicodeScalars {
                    hash ^= UInt64(scalar.value & 0xFF)
                    hash &*= 1099511628211
                }
            }
            for bit in 0..<64 {
                if (hash & (1 << UInt64(bit))) != 0 {
                    weights[bit] += 1
                } else {
                    weights[bit] -= 1
                }
            }
        }

        var fingerprint: UInt64 = 0
        for bit in 0..<64 where weights[bit] > 0 {
            fingerprint |= (1 << UInt64(bit))
        }
        return fingerprint
    }

    public static func hammingDistance(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
    }

    public static func scanNearDuplicateDocuments(in roots: [URL], maxHammingDistance: Int = 8) async -> [NearDuplicateDocCluster] {
        struct DocEntry {
            let url: URL
            let stem: String
            let simhash: UInt64
        }

        let candidates: [(URL, FilePosixMetadata)] = (try? await ConcurrencyLimiter.shared.runUtility {
            var found: [(URL, FilePosixMetadata)] = []
            for root in roots {
                guard let enumerator = FileManager.default.enumerator(
                    at: root,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles],
                    errorHandler: { _, _ in true }
                ) else { continue }
                for case let url as URL in enumerator {
                    if APFSAndFileSafety.shouldSkipDirectory(url) {
                        enumerator.skipDescendants()
                        continue
                    }
                    guard supportedDocExtensions.contains(url.pathExtension.lowercased()),
                          let meta = APFSAndFileSafety.inspectRegularFile(at: url),
                          meta.byteSize <= 80 * 1024 * 1024 else { continue }
                    found.append((url, meta))
                }
            }
            return found
        }) ?? []

        var entries: [DocEntry] = []
        for (url, meta) in candidates {
            let cached = await DatabaseActor.shared.lookupFingerprint(path: url.path, mtime: meta.mtime, size: meta.byteSize)
            let sh: UInt64
            if let existing = cached?.simhash, existing != 0 {
                sh = existing
            } else {
                sh = (try? await ConcurrencyLimiter.shared.runUtility {
                    let txt = Self.extractLeadingPlainText(from: url, maxChars: 4_000)
                    return Self.computeSimHash64(for: txt)
                }) ?? 0
                if sh != 0 {
                    await DatabaseActor.shared.upsertFingerprint(CachedFingerprint(
                        path: url.path, mtime: meta.mtime, size: meta.byteSize,
                        quickHash: cached?.quickHash, sha256: cached?.sha256,
                        simhash: sh, isAPFSClone: meta.mayShareAPFSBlocks
                    ))
                }
            }
            if sh != 0 {
                entries.append(DocEntry(url: url, stem: normalizeDocumentStem(url), simhash: sh))
            }
        }

        // Greedy clustering by SimHash Hamming distance <= threshold (or matching normalized stem with distance <= 14)
        var used = Set<Int>()
        var clusters: [NearDuplicateDocCluster] = []

        for i in 0..<entries.count where !used.contains(i) {
            var group = [entries[i].url]
            var maxDist = 0
            for j in (i + 1)..<entries.count where !used.contains(j) {
                let dist = hammingDistance(entries[i].simhash, entries[j].simhash)
                let sameNormalizedStem = !entries[i].stem.isEmpty && entries[i].stem == entries[j].stem
                if dist <= maxHammingDistance || (sameNormalizedStem && dist <= 14) {
                    used.insert(j)
                    group.append(entries[j].url)
                    maxDist = max(maxDist, dist)
                }
            }
            if group.count >= 2 {
                used.insert(i)
                clusters.append(NearDuplicateDocCluster(
                    id: "\(entries[i].stem)|\(i)",
                    normalizedBaseName: entries[i].stem.isEmpty ? entries[i].url.lastPathComponent : entries[i].stem,
                    files: group,
                    maxHammingDistance: maxDist
                ))
            }
        }
        return clusters
    }
}
