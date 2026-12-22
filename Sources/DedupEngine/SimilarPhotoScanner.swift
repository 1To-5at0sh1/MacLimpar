import Foundation
import Vision
import MacLimparCore

public struct SimilarPhotoCluster: Identifiable, Hashable {
    public let id: String
    public let photos: [URL]
    public let minDistance: Float

    public init(id: String, photos: [URL], minDistance: Float) {
        self.id = id
        self.photos = photos
        self.minDistance = minDistance
    }
}

/// Module 3C (Optional): Uses Apple Silicon hardware-accelerated `Vision` framework
/// (`VNGenerateImageFeaturePrintRequest`) on `.utility` bounded concurrency to cluster visually similar photos.
public final class SimilarPhotoScanner {
    public static let shared = SimilarPhotoScanner()
    private let imageExts: Set<String> = ["jpg", "jpeg", "png", "heic", "webp", "tiff"]

    private init() {}

    public func scanSimilarPhotos(in roots: [URL], distanceThreshold: Float = 0.35, maxImages: Int = 600) async -> [SimilarPhotoCluster] {
        let imageURLs: [URL] = (try? await ConcurrencyLimiter.shared.runUtility {
            var urls: [URL] = []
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
                    if self.imageExts.contains(url.pathExtension.lowercased()),
                       APFSAndFileSafety.inspectRegularFile(at: url) != nil {
                        urls.append(url)
                        if urls.count >= maxImages { return urls }
                    }
                }
            }
            return urls
        }) ?? []

        var prints: [(URL, VNFeaturePrintObservation)] = []
        for url in imageURLs {
            if let obs = try? await ConcurrencyLimiter.shared.runUtility({ () -> VNFeaturePrintObservation? in
                let req = VNGenerateImageFeaturePrintRequest()
                let handler = VNImageRequestHandler(url: url, options: [:])
                try handler.perform([req])
                return req.results?.first as? VNFeaturePrintObservation
            }) {
                prints.append((url, obs))
            }
        }

        var used = Set<Int>()
        var clusters: [SimilarPhotoCluster] = []

        for i in 0..<prints.count where !used.contains(i) {
            var group = [prints[i].0]
            var bestDist: Float = 999
            for j in (i + 1)..<prints.count where !used.contains(j) {
                var dist: Float = 999
                if (try? prints[i].1.computeDistance(&dist, to: prints[j].1)) != nil,
                   dist <= distanceThreshold {
                    used.insert(j)
                    group.append(prints[j].0)
                    bestDist = min(bestDist, dist)
                }
            }
            if group.count >= 2 {
                used.insert(i)
                clusters.append(SimilarPhotoCluster(id: prints[i].0.path, photos: group, minDistance: bestDist))
            }
        }
        return clusters
    }
}
