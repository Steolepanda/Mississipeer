import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct VideoPreviewFrame: Codable, Sendable {
    var percent: Int
    var seconds: TimeInterval
    var jpeg: Data
}

enum VideoPreviewPolicy {
    static let maximumDimension = 160
    static let maximumFrameBytes = 12 * 1024
    static let maximumBundleBytes = 160 * 1024
    static let maximumCacheBytes = 64 * 1024 * 1024
    static let percentages = Array(stride(from: 10, through: 90, by: 10))

    static func sampleTimes(duration: TimeInterval) -> [TimeInterval] {
        guard duration.isFinite, duration > 0 else { return [] }
        return percentages.map { duration * Double($0) / 100 }
    }
}

protocol VideoPreviewGenerating: Sendable {
    func frames(for URL: URL) async throws -> [VideoPreviewFrame]
}

enum VideoPreviewError: Error {
    case unavailable
    case invalidCache
}

struct AVFoundationVideoPreviewGenerator: VideoPreviewGenerating {
    func frames(for URL: URL) async throws -> [VideoPreviewFrame] {
        guard URL.isFileURL else { throw VideoPreviewError.unavailable }
        let asset = AVURLAsset(url: URL)
        let duration = try await asset.load(.duration).seconds
        let times = VideoPreviewPolicy.sampleTimes(duration: duration)
        guard !times.isEmpty else { throw VideoPreviewError.unavailable }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(
            width: VideoPreviewPolicy.maximumDimension,
            height: VideoPreviewPolicy.maximumDimension
        )
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        defer { generator.cancelAllCGImageGeneration() }

        var frames: [VideoPreviewFrame] = []
        for (percent, seconds) in zip(VideoPreviewPolicy.percentages, times) {
            try Task.checkCancellation()
            let result = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
            let jpeg = try encode(result.image)
            frames.append(VideoPreviewFrame(percent: percent, seconds: seconds, jpeg: jpeg))
        }
        return frames
    }

    private func encode(_ image: CGImage) throws -> Data {
        for quality in [0.25, 0.15, 0.08] {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw VideoPreviewError.unavailable
            }
            CGImageDestinationAddImage(destination, image, [
                kCGImageDestinationLossyCompressionQuality: quality
            ] as CFDictionary)
            if CGImageDestinationFinalize(destination), data.length <= VideoPreviewPolicy.maximumFrameBytes {
                return data as Data
            }
        }
        throw VideoPreviewError.unavailable
    }
}
