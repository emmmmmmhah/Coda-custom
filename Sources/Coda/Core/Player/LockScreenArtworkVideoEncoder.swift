#if os(iOS)
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import ImageIO

/// Encodes static album artwork into a 1440×1920 3:4 BT.709 two-frame H.264 loop
/// for the iOS 26+ edge-to-edge full-screen Lock Screen artwork slot.
@available(iOS 26.0, *)
actor LockScreenArtworkVideoEncoder {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let size = CGSize(width: 1_440, height: 1_920)

    /// Produces the 3:4 face/subject-framed PNG preview from cover bytes.
    func previewData(from data: Data, useFaceFraming: Bool) throws -> Data {
        try Task.checkCancellation()
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw URLError(.cannotDecodeContentData)
        }
        let detection = useFaceFraming ? framedDetection(data: data) : .center
        guard let preview = context.pngRepresentation(
            of: cropped(image, detection: detection),
            format: .RGBA8,
            colorSpace: colorSpace,
            options: [:]
        ) else {
            throw URLError(.cannotDecodeContentData)
        }
        return preview
    }

    /// Writes the two-frame 1-second MP4 with the classic pixel-buffer adaptor API.
    func encode(previewData: Data, to url: URL) async throws {
        try Task.checkCancellation()
        guard let image = CIImage(data: previewData) else {
            throw URLError(.cannotDecodeContentData)
        }
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        defer {
            if writer.status != .completed { writer.cancelWriting() }
        }
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 4_000_000,
                    AVVideoExpectedSourceFrameRateKey: 2,
                    AVVideoMaxKeyFrameIntervalKey: 2,
                ],
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
            ]
        )
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
            ]
        )
        guard writer.canAdd(input) else { throw URLError(.cannotCreateFile) }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? URLError(.cannotWriteToFile)
        }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<2 {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            let buffer = try pixelBuffer(for: image)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 2)) else {
                throw writer.error ?? URLError(.cannotWriteToFile)
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 2, timescale: 2))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        try Task.checkCancellation()
        guard writer.status == .completed else {
            throw writer.error ?? URLError(.cannotWriteToFile)
        }
    }

    private func cropped(_ image: CIImage, detection: ArtworkFraming.Detection) -> CIImage {
        let bounds = image.extent
        let rect = ArtworkFraming.cropRect(
            imageSize: bounds.size,
            targetAspect: size.width / size.height,
            detection: detection
        )
        let ciRect = CGRect(
            x: bounds.minX + rect.minX,
            y: bounds.minY + (bounds.height - rect.maxY),
            width: rect.width,
            height: rect.height
        )
        let scale = size.width / rect.width
        return image
            .cropped(to: ciRect)
            .transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    private func framedDetection(data: Data) -> ArtworkFraming.Detection {
        let key = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let cached = ArtworkFraming.detection(forKey: key) {
            return cached
        }
        guard let cgImage = visionImage(from: data) else { return .center }
        if let cached = ArtworkFramingDedup.detection(matching: cgImage) {
            return cached
        }
        let detection = ArtworkFraming.detect(in: cgImage, cacheKey: key)
        ArtworkFramingDedup.store(detection, for: cgImage)
        return detection
    }

    private func visionImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_024,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func pixelBuffer(for image: CIImage) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            Int(size.width),
            Int(size.height),
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let buffer else {
            throw URLError(.cannotCreateFile)
        }
        context.render(image, to: buffer)
        return buffer
    }
}
#endif
