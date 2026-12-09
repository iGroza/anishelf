import CryptoKit
import Foundation
import ImageIO
import SwiftUI

#if os(iOS)
import UIKit
typealias PlatformImage = UIImage
#elseif os(macOS)
import AppKit
typealias PlatformImage = NSImage
#endif

extension Image {
    init(platformImage: PlatformImage) {
        #if os(iOS)
        self.init(uiImage: platformImage)
        #elseif os(macOS)
        self.init(nsImage: platformImage)
        #endif
    }
}

actor ImageLoader {
    static let shared = ImageLoader()

    nonisolated private let memoryCache = NSCache<NSString, PlatformImage>()
    private let session: URLSession
    private var inFlight: [String: Task<PlatformImage?, Never>] = [:]

    private let maxImageBytes = 5 * 1024 * 1024
    private let maxDiskCacheBytes: Int64 = 100 * 1024 * 1024
    private let defaultMaxPixelDimension: CGFloat = 480

    init() {
        memoryCache.countLimit = 120
        memoryCache.totalCostLimit = 40 * 1024 * 1024

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        config.httpAdditionalHeaders = ["User-Agent": "AniShelf/1.0 (personal Apple client)"]
        session = URLSession(configuration: config)

        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak memoryCache] _ in
            memoryCache?.removeAllObjects()
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { [weak memoryCache] _ in
            memoryCache?.removeAllObjects()
        }
        #endif
    }

    func evictMemoryCache() {
        memoryCache.removeAllObjects()
    }

    nonisolated private func cacheKeyString(for url: URL, maxPixelSize: CGFloat) -> String {
        let bucket = max(64, Int(maxPixelSize.rounded()))
        return "\(url.absoluteString)#\(bucket)"
    }

    nonisolated func cachedImageSync(for url: URL, maxPixelSize: CGFloat = 480) -> PlatformImage? {
        guard let allowedURL = URLPolicy.remote(url.absoluteString, kind: .poster) else {
            return nil
        }
        return memoryCache.object(forKey: cacheKeyString(for: allowedURL, maxPixelSize: maxPixelSize) as NSString)
    }

    func cachedImage(for url: URL, maxPixelSize: CGFloat = 480) -> PlatformImage? {
        cachedImageSync(for: url, maxPixelSize: maxPixelSize)
    }

    func load(url: URL, maxPixelSize: CGFloat = 480) async -> PlatformImage? {
        guard let allowedURL = URLPolicy.remote(url.absoluteString, kind: .poster) else {
            return nil
        }

        let resolvedPixelSize = max(64, min(maxPixelSize, 900))
        let keyString = cacheKeyString(for: allowedURL, maxPixelSize: resolvedPixelSize)
        let cacheKey = keyString as NSString
        if let hit = memoryCache.object(forKey: cacheKey) {
            return hit
        }

        if let existing = inFlight[keyString] {
            return await existing.value
        }

        let task = Task<PlatformImage?, Never> {
            let diskURL = self.diskFileURL(for: allowedURL)
            let maxBytes = self.maxImageBytes
            if let diskImage = await Task.detached(priority: .userInitiated, operation: {
                Self.readAndDecodeFromDisk(fileURL: diskURL, maxBytes: maxBytes, maxPixelSize: resolvedPixelSize)
            }).value {
                self.cacheInMemory(diskImage, key: cacheKey)
                return diskImage
            }

            guard let data = await self.fetchBoundedImageData(from: allowedURL) else {
                return nil
            }
            let image = await Task.detached(priority: .userInitiated, operation: {
                Self.decodeDownsampledImage(from: data, maxPixelSize: resolvedPixelSize)
            }).value
            guard let image else { return nil }

            self.writeToDisk(data: data, for: allowedURL)
            self.cacheInMemory(image, key: cacheKey)
            return image
        }

        inFlight[keyString] = task
        let result = await task.value
        inFlight[keyString] = nil
        return result
    }

    func clearCache() {
        memoryCache.removeAllObjects()
        let dir = DiskStore.posterCacheDirectory
        try? FileManager.default.removeItem(at: dir)
    }

    private func fetchBoundedImageData(from url: URL) async -> Data? {
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                return nil
            }
            if let mime = http.mimeType?.lowercased(), !mime.hasPrefix("image/") {
                return nil
            }
            if response.expectedContentLength > Int64(maxImageBytes) {
                return nil
            }
            var data = Data()
            for try await byte in bytes {
                if data.count % 8192 == 0 {
                    if Task.isCancelled { return nil }
                }
                guard data.count < maxImageBytes else { return nil }
                data.append(byte)
            }
            return data.isEmpty ? nil : data
        } catch {
            return nil
        }
    }

    nonisolated static func decodeDownsampledImage(from data: Data, maxPixelSize: CGFloat) -> PlatformImage? {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        #if os(iOS)
        return UIImage(cgImage: cgImage)
        #elseif os(macOS)
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #endif
    }

    nonisolated private static func readAndDecodeFromDisk(
        fileURL: URL,
        maxBytes: Int,
        maxPixelSize: CGFloat
    ) -> PlatformImage? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attributes[.size] as? NSNumber,
              size.intValue <= maxBytes,
              let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
        return decodeDownsampledImage(from: data, maxPixelSize: maxPixelSize)
    }

    private func cacheInMemory(_ image: PlatformImage, key: NSString) {
        #if os(iOS)
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        #elseif os(macOS)
        let cost = Int(image.size.width * image.size.height * 4)
        #endif
        memoryCache.setObject(image, forKey: key, cost: max(1, cost))
    }

    private func diskFileURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return DiskStore.posterCacheDirectory.appendingPathComponent(name)
    }

    private func writeToDisk(data: Data, for url: URL) {
        let dir = DiskStore.posterCacheDirectory
        do {
            try DiskStore.ensureDirectory(dir)
            let fileURL = diskFileURL(for: url)
            try data.write(to: fileURL, options: [.atomic])
            var mutable = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutable.setResourceValues(values)
            evictDiskCacheIfNeeded()
        } catch {
            // Disk cache is best-effort.
        }
    }

    private func evictDiskCacheIfNeeded() {
        let dir = DiskStore.posterCacheDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, size: Int64, date: Date)] = []
        var totalSize: Int64 = 0
        for file in files {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize else { continue }
            let size64 = Int64(size)
            totalSize += size64
            entries.append((file, size64, values.contentModificationDate ?? .distantPast))
        }

        guard totalSize > maxDiskCacheBytes else { return }
        entries.sort { $0.date < $1.date }
        let target = Int64(Double(maxDiskCacheBytes) * 0.8)
        for entry in entries where totalSize > target {
            try? FileManager.default.removeItem(at: entry.url)
            totalSize -= entry.size
        }
    }
}
