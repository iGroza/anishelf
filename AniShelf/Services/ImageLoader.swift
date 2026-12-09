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

    private let memoryCache = NSCache<NSString, PlatformImage>()
    private let session: URLSession
    private var inFlight: [URL: Task<PlatformImage?, Never>] = [:]

    private let maxImageBytes = 5 * 1024 * 1024
    private let maxDiskCacheBytes: Int64 = 100 * 1024 * 1024
    private let maxPixelDimension: CGFloat = 900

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

    func cachedImage(for url: URL) -> PlatformImage? {
        memoryCache.object(forKey: url.absoluteString as NSString)
    }

    func load(url: URL) async -> PlatformImage? {
        guard let allowedURL = URLPolicy.remote(url.absoluteString, kind: .poster) else {
            return nil
        }

        let cacheKey = allowedURL.absoluteString as NSString
        if let hit = memoryCache.object(forKey: cacheKey) {
            return hit
        }

        if let existing = inFlight[allowedURL] {
            return await existing.value
        }

        let task = Task<PlatformImage?, Never> {
            if let diskImage = readFromDisk(for: allowedURL) {
                cacheInMemory(diskImage, key: cacheKey)
                return diskImage
            }

            guard let data = await fetchBoundedImageData(from: allowedURL),
                  let image = decodeDownsampledImage(from: data) else {
                return nil
            }

            writeToDisk(data: data, for: allowedURL)
            cacheInMemory(image, key: cacheKey)
            return image
        }

        inFlight[allowedURL] = task
        let result = await task.value
        inFlight[allowedURL] = nil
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

    private func decodeDownsampledImage(from data: Data) -> PlatformImage? {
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
            kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension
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

    private func readFromDisk(for url: URL) -> PlatformImage? {
        let fileURL = diskFileURL(for: url)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attributes[.size] as? NSNumber,
              size.intValue <= maxImageBytes,
              let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
        return decodeDownsampledImage(from: data)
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
