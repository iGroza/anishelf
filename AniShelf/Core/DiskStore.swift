import Foundation

enum DiskStore {
    private static let ioQueue = DispatchQueue(label: "dev.igroza.AniShelf.diskstore", qos: .utility)

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AniShelf", isDirectory: true)
    }

    static var posterCacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AniShelfPosters", isDirectory: true)
    }

    static func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    static func read<T: Decodable>(_ type: T.Type, name: String, maxBytes: Int = 10 * 1024 * 1024) -> T? {
        let url = directory.appendingPathComponent(name)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              size.intValue <= maxBytes,
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func write<T: Encodable>(_ value: T, name: String) throws {
        try ensureDirectory(directory)
        let data = try JSONEncoder().encode(value)
        let target = directory.appendingPathComponent(name)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = [.atomic]
        #endif
        try data.write(to: target, options: options)
        var mutable = target
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    static func writeAsync<T: Encodable & Sendable>(
        _ value: T,
        name: String,
        onError: (@Sendable (Error) -> Void)? = nil
    ) {
        ioQueue.async {
            do {
                try write(value, name: name)
            } catch {
                onError?(error)
            }
        }
    }
}
