#if os(iOS)
import CryptoKit
import Foundation
import OSLog

/// Prepares and LRU-caches 1440×1920 3:4 H.264 videos for the iOS 26+ edge-to-edge
/// full-screen Lock Screen artwork slot. Static covers only: a two-frame 1-second
/// still video is encoded lazily from the cover bytes (optionally face/subject-framed).
@available(iOS 26.0, *)
actor LockScreenArtworkStore {
    static let shared = LockScreenArtworkStore()
    private static let maximumBytes = 100 * 1_024 * 1_024
    private static let maximumVideoBytes = 50 * 1_024 * 1_024
    private static let logger = Logger(subsystem: "wow.caicai.coda", category: "LockScreenArtwork")

    private let encoder = LockScreenArtworkVideoEncoder()
    private var onScreenFileURL: URL?
    private var previewCache: [String: Data] = [:]
    private var previewCacheOrder: [String] = []

    private nonisolated static var cacheDirectory: URL {
        CodaDirectories.caches("LockScreenArtworks")
    }

    nonisolated static func identifier(data: Data, useFaceFraming: Bool) -> String {
        var identity = Data((useFaceFraming ? "3x4-1440x1920-h264-v1-face" : "3x4-1440x1920-h264-v1-center").utf8)
        identity.append(data)
        return SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
    }

    func previewData(from data: Data, useFaceFraming: Bool) async throws -> Data {
        let key = Self.identifier(data: data, useFaceFraming: useFaceFraming)
        if let cached = previewCache[key] { return cached }
        let preview = try await encoder.previewData(from: data, useFaceFraming: useFaceFraming)
        previewCache[key] = preview
        previewCacheOrder.removeAll { $0 == key }
        previewCacheOrder.append(key)
        while previewCacheOrder.count > 3 {
            previewCache.removeValue(forKey: previewCacheOrder.removeFirst())
        }
        return preview
    }

    func noteArtworkPublished(data: Data, useFaceFraming: Bool) {
        onScreenFileURL = Self.cacheDirectory
            .appendingPathComponent(Self.identifier(data: data, useFaceFraming: useFaceFraming))
            .appendingPathExtension("mp4")
    }

    func noteArtworkRemoved() {
        onScreenFileURL = nil
    }

    /// Prepares the 1440×1920 3:4 H.264 video for the given cover data (disk-cached).
    func prepare(
        data: Data,
        useFaceFraming: Bool,
        requestID: UUID
    ) async throws -> URL {
        try Task.checkCancellation()
        let directory = Self.cacheDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let key = Self.identifier(data: data, useFaceFraming: useFaceFraming)
        let output = directory.appendingPathComponent(key).appendingPathExtension("mp4")
        if FileManager.default.fileExists(atPath: output.path) {
            try? touch(output)
            try? trim(directory: directory)
            return output
        }
        let preview = try await previewData(from: data, useFaceFraming: useFaceFraming)
        try Task.checkCancellation()
        let partial = directory.appendingPathComponent("\(UUID().uuidString).partial.mp4")
        defer { removeIfPresent(partial) }
        try await encoder.encode(previewData: preview, to: partial)
        try Task.checkCancellation()
        let size = try partial.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= Self.maximumVideoBytes else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        if !FileManager.default.fileExists(atPath: output.path) {
            try FileManager.default.moveItem(at: partial, to: output)
        }
        try? touch(output)
        try? trim(directory: directory)
        return output
    }

    func clearCache() -> Int64 {
        let directory = Self.cacheDirectory
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        )) ?? []
        var deleted: Int64 = 0
        for url in files where url.pathExtension == "mp4"
            || url.lastPathComponent.hasSuffix(".partial.mp4") {
            guard url != onScreenFileURL else { continue }
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey])
            let size = Int64(max(0, values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? values?.fileSize ?? 0))
            if removeIfPresent(url) { deleted += size }
        }
        return deleted
    }

    private func touch(_ url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: Date()], forItemAtPath: url.path)
    }

    private func trim(directory: URL) throws {
        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ).filter { $0.pathExtension == "mp4" }
        struct CacheEntry { let url: URL; let size: Int; let date: Date }
        let entries = try files.map { url -> CacheEntry in
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return CacheEntry(url: url, size: values.fileSize ?? 0, date: values.contentModificationDate ?? .distantPast)
        }.sorted { $0.date < $1.date }
        var total = entries.reduce(0) { $0 + $1.size }
        for entry in entries where total > Self.maximumBytes && entry.url != onScreenFileURL {
            try FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    @discardableResult
    private func removeIfPresent(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            Self.logger.error("Failed to remove lock screen artwork file: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
#endif
