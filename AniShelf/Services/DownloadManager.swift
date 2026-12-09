import AVFoundation
import Combine
import Foundation

enum DownloadStatus: String, Codable {
    case queued, downloading, completed, failed
}

struct DownloadRecord: Codable, Identifiable {
    var id: String
    var anime: Anime
    var episode: Episode
    var status: DownloadStatus
    var progress: Double
    var error: String?
    var localPath: String?
    var automatic: Bool
    var attemptID: String?
    var pendingPath: String?
    var quality: VideoQuality?
}

@MainActor
final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var records: [DownloadRecord] = []
    @Published var errorMessage: String?

    private let persistenceName = "downloads.json"
    private let suppressionsName = "download-suppressions.json"
    private var manualSession: AVAssetDownloadURLSession!
    private var automaticSession: AVAssetDownloadURLSession!
    private var tasks: [String: AVAssetDownloadTask] = [:]
    private var restored = false
    private var reconciling = false
    private var suppressedEpisodeIDs: Set<String> = []
    private var backgroundCompletions: [String: () -> Void] = [:]

    private override init() {
        super.init()
        records = DiskStore.read([DownloadRecord].self, name: persistenceName) ?? []
        suppressedEpisodeIDs = Set(DiskStore.read([String].self, name: suppressionsName) ?? [])
        manualSession = makeSession(automatic: false)
        automaticSession = makeSession(automatic: true)
        Task { await reconcile() }
    }

    private func makeSession(automatic: Bool) -> AVAssetDownloadURLSession {
        let suffix = automatic ? "automatic" : "manual"
        let configuration = URLSessionConfiguration.background(withIdentifier: "personal.anishelf.downloads.\(suffix)")
        configuration.isDiscretionary = automatic
        configuration.sessionSendsLaunchEvents = true
        configuration.allowsCellularAccess = true
        return AVAssetDownloadURLSession(configuration: configuration, assetDownloadDelegate: self, delegateQueue: .main)
    }

    func enqueue(anime: Anime, episode: Episode, automatic: Bool = false) {
        if automatic && suppressedEpisodeIDs.contains(episode.id) { return }
        if !automatic { suppressedEpisodeIDs.remove(episode.id) }
        guard !records.contains(where: { $0.id == episode.id }) else { return }
        let quality = LibraryStore.shared.preferences.quality
        guard episode.streamURL(quality: quality) != nil else { return }
        var metadata = anime
        metadata.episodes = nil
        records.append(
            DownloadRecord(
                id: episode.id,
                anime: metadata,
                episode: episode,
                status: .queued,
                progress: 0,
                automatic: automatic,
                quality: quality
            )
        )
        guard persist() else { return }
        drainQueue()
    }

    func remove(_ record: DownloadRecord) {
        suppressedEpisodeIDs.insert(record.id)
        removeRecords(episodeIDs: [record.id])
    }

    private func removeRecords(episodeIDs: Set<String>) {
        guard !episodeIDs.isEmpty else { return }
        let removed = records.filter { episodeIDs.contains($0.id) }
        records.removeAll { episodeIDs.contains($0.id) }
        for current in removed {
            if let attempt = current.attemptID {
                tasks[attempt]?.cancel()
                tasks.removeValue(forKey: attempt)
            }
            deleteAsset(relativePath: current.localPath)
            deleteAsset(relativePath: current.pendingPath)
        }
        _ = persist()
        drainQueue()
    }

    func retry(_ record: DownloadRecord) {
        guard let index = records.firstIndex(where: { $0.id == record.id }),
              records[index].status == .failed else { return }
        suppressedEpisodeIDs.remove(record.id)
        if let oldAttempt = records[index].attemptID {
            tasks[oldAttempt]?.cancel()
            tasks.removeValue(forKey: oldAttempt)
        }
        deleteAsset(relativePath: records[index].pendingPath)
        records[index].attemptID = nil
        records[index].pendingPath = nil
        records[index].localPath = nil
        records[index].error = nil
        records[index].progress = 0
        records[index].status = .queued
        records[index].quality = LibraryStore.shared.preferences.quality
        guard persist() else { return }
        drainQueue()
    }

    func cancelAutomatic(animeID: Int) {
        let obsolete = records.filter {
            $0.anime.id == animeID && $0.automatic && ($0.status == .queued || $0.status == .downloading)
        }
        removeRecords(episodeIDs: Set(obsolete.map(\.id)))
    }

    func syncAutomaticWindow(animeID: Int, episodeIDs: Set<String>) {
        let obsolete = records.filter {
            $0.anime.id == animeID && $0.automatic && !episodeIDs.contains($0.id)
                && ($0.status == .queued || $0.status == .downloading)
        }
        removeRecords(episodeIDs: Set(obsolete.map(\.id)))
    }

    func runAutoCleanup(now: Date = Date()) {
        let expired = CleanupPlanner.expiredEpisodeIDs(
            records: records,
            progress: LibraryStore.shared.progress,
            now: now,
            enabled: LibraryStore.shared.preferences.autoCleanupWatched
        )
        guard !expired.isEmpty else { return }
        removeRecords(episodeIDs: expired)
    }

    func handleBackgroundEvents(identifier: String, completion: @escaping () -> Void) {
        backgroundCompletions[identifier] = completion
    }

    func localURL(episodeID: String) -> URL? {
        guard let record = records.first(where: { $0.id == episodeID && $0.status == .completed }),
              let path = record.localPath,
              let url = assetURL(relativePath: path),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return url
    }

    func reconcile() async {
        guard !reconciling else { return }
        reconciling = true
        defer { reconciling = false }

        let manual = await allTasks(in: manualSession)
        let automatic = await allTasks(in: automaticSession)
        var recovered: [String: AVAssetDownloadTask] = [:]

        for task in manual + automatic {
            guard let assetTask = task as? AVAssetDownloadTask,
                  let attempt = task.taskDescription,
                  records.contains(where: { $0.attemptID == attempt && $0.status == .downloading }) else {
                task.cancel()
                continue
            }
            recovered[attempt] = assetTask
            if task.state == .suspended { assetTask.resume() }
        }

        for (attempt, task) in tasks where task.state != .completed {
            recovered[attempt] = task
        }
        tasks = recovered

        for index in records.indices {
            if records[index].status == .completed {
                if localURL(episodeID: records[index].id) == nil {
                    records[index].status = .failed
                    records[index].localPath = nil
                    records[index].error = "Система удалила файл. Нажмите «Повторить», чтобы скачать его снова."
                }
            } else if records[index].status == .downloading,
                      records[index].attemptID.flatMap({ tasks[$0] }) == nil {
                deleteAsset(relativePath: records[index].pendingPath)
                records[index].pendingPath = nil
                records[index].status = .failed
                records[index].error = "Загрузка прервана. Нажмите «Повторить»."
            }
        }

        restored = true
        runAutoCleanup()
        guard persist() else { return }
        drainQueue()
    }

    private func allTasks(in session: URLSession) async -> [URLSessionTask] {
        await withCheckedContinuation { continuation in
            session.getAllTasks { continuation.resume(returning: $0) }
        }
    }

    private func drainQueue() {
        guard restored else { return }
        while tasks.count < 2 {
            guard let index = records.firstIndex(where: { $0.status == .queued && !$0.automatic })
                    ?? records.firstIndex(where: { $0.status == .queued }) else { return }
            let record = records[index]
            let quality = record.quality ?? LibraryStore.shared.preferences.quality
            guard let url = record.episode.streamURL(quality: quality) else {
                fail(index: index, message: "Ссылка выбранного качества недоступна.")
                continue
            }
            var assetOptions: [String: Any] = [:]
            #if os(iOS)
            assetOptions[AVURLAssetAllowsCellularAccessKey] = LibraryStore.shared.preferences.allowsCellular
            #endif
            let asset = AVURLAsset(url: url, options: assetOptions)
            let session = record.automatic ? automaticSession! : manualSession!
            let bitrate: Int
            switch quality {
            case .p480: bitrate = 1_000_000
            case .p720: bitrate = 2_500_000
            case .p1080: bitrate = 5_000_000
            }
            guard let task = session.makeAssetDownloadTask(
                asset: asset,
                assetTitle: "\(record.anime.title) — \(record.episode.title)",
                assetArtworkData: nil,
                options: [AVAssetDownloadTaskMinimumRequiredMediaBitrateKey: bitrate]
            ) else {
                fail(index: index, message: "Не удалось создать загрузку этого видео.")
                continue
            }
            let attempt = UUID().uuidString
            task.taskDescription = attempt
            records[index].attemptID = attempt
            records[index].status = .downloading
            records[index].error = nil
            tasks[attempt] = task
            guard persist() else {
                task.cancel()
                tasks.removeValue(forKey: attempt)
                records[index].status = .failed
                records[index].error = "Не удалось сохранить очередь загрузок."
                return
            }
            task.resume()
        }
    }

    private func fail(index: Int, message: String) {
        records[index].status = .failed
        records[index].error = message
        _ = persist()
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            try DiskStore.write(records, name: persistenceName)
            try DiskStore.write(suppressedEpisodeIDs.sorted(), name: suppressionsName)
            return true
        } catch {
            errorMessage = "Не удалось сохранить загрузки: \(error.localizedDescription)"
            return false
        }
    }

    // Strict canonical path containment: only system-managed HLS asset locations
    // under the user's Library directory are ever accepted or deleted.
    nonisolated private static var libraryRootPath: String {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
    }

    nonisolated static func relativeAssetPath(for url: URL, libraryRoot: String? = nil) -> String? {
        guard url.isFileURL else { return nil }
        let rootPath = libraryRoot ?? libraryRootPath
        let normalizedRoot = URL(fileURLWithPath: rootPath, isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard path.hasPrefix(normalizedRoot + "/") else { return nil }
        let relative = String(path.dropFirst(normalizedRoot.count + 1))
        let components = relative.split(separator: "/")
        guard components.count >= 2 else { return nil }
        let managed = components[0].hasPrefix("com.apple.UserManagedAssets")
        let sessionCache = ["manual", "automatic"].contains {
            relative.hasPrefix("Caches/com.apple.nsurlsessiond/Downloads/personal.anishelf.downloads.\($0)/")
                || relative.hasPrefix("Caches/com.apple.nsurlsessiond/Downloads/app.anishelf.downloads.\($0)/")
        }
        guard managed || sessionCache else { return nil }
        return relative
    }

    private func assetURL(relativePath: String) -> URL? {
        guard !relativePath.hasPrefix("/") else { return nil }
        let candidate = URL(fileURLWithPath: Self.libraryRootPath, isDirectory: true)
            .appendingPathComponent(relativePath)
        guard Self.relativeAssetPath(for: candidate) == relativePath else { return nil }
        return candidate.resolvingSymlinksInPath().standardizedFileURL
    }

    private func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    private func deleteAsset(relativePath: String?) {
        guard let relativePath, let url = assetURL(relativePath: relativePath) else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            errorMessage = "Не удалось удалить видео: \(error.localizedDescription)"
        }
    }

    private func downloadLocation(_ location: URL, task: AVAssetDownloadTask) {
        guard let attempt = task.taskDescription,
              let index = records.firstIndex(where: { $0.attemptID == attempt && $0.status == .downloading }) else {
            deleteAsset(relativePath: Self.relativeAssetPath(for: location))
            return
        }
        guard let relative = Self.relativeAssetPath(for: location) else {
            fail(index: index, message: "Система вернула неподдерживаемый путь видео.")
            task.cancel()
            return
        }
        excludeFromBackup(location)
        records[index].pendingPath = relative
        _ = persist()
    }

    private func completed(_ task: URLSessionTask, error: Error?) {
        guard let attempt = task.taskDescription else { return }
        tasks.removeValue(forKey: attempt)
        defer { drainQueue() }
        guard let index = records.firstIndex(where: { $0.attemptID == attempt && $0.status == .downloading }) else { return }
        if let error {
            deleteAsset(relativePath: records[index].pendingPath)
            records[index].pendingPath = nil
            fail(index: index, message: Self.downloadError(error))
        } else if let path = records[index].pendingPath,
                  let url = assetURL(relativePath: path),
                  FileManager.default.fileExists(atPath: url.path) {
            excludeFromBackup(url)
            records[index].localPath = path
            records[index].pendingPath = nil
            records[index].status = .completed
            records[index].progress = 1
            records[index].error = nil
            _ = persist()
        } else {
            fail(index: index, message: "Загрузка завершилась без доступного файла. Попробуйте ещё раз.")
        }
    }

    private static func downloadError(_ error: Error) -> String {
        #if targetEnvironment(simulator)
        return "Фоновая загрузка HLS недоступна в симуляторе iOS (работает на физическом устройстве)."
        #else
        let nsError = error as NSError
        if (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError)
            || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCannotWriteToFile) {
            return "Не удалось записать видео. Проверьте свободное место на устройстве."
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            let inner = underlying as NSError
            if inner.domain == NSPOSIXErrorDomain && inner.code == 28 {
                return "На устройстве закончилось свободное место."
            }
        }
        return "Загрузка не завершена: \(error.localizedDescription)"
        #endif
    }
}

extension DownloadManager: AVAssetDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        willDownloadTo location: URL
    ) {
        MainActor.assumeIsolated { downloadLocation(location, task: assetDownloadTask) }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        MainActor.assumeIsolated { downloadLocation(location, task: assetDownloadTask) }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didLoad timeRange: CMTimeRange,
        totalTimeRangesLoaded: [NSValue],
        timeRangeExpectedToLoad: CMTimeRange
    ) {
        MainActor.assumeIsolated {
            guard let attempt = assetDownloadTask.taskDescription,
                  let index = records.firstIndex(where: { $0.attemptID == attempt && $0.status == .downloading }) else { return }
            let expected = timeRangeExpectedToLoad.duration.seconds
            let loaded = totalTimeRangesLoaded.reduce(0.0) { $0 + $1.timeRangeValue.duration.seconds }
            guard expected.isFinite, expected > 0, loaded.isFinite else { return }
            records[index].progress = min(max(loaded / expected, 0), 0.99)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated { completed(task, error: error) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            let completion = session.configuration.identifier.flatMap { backgroundCompletions.removeValue(forKey: $0) }
            completion?()
        }
    }
}
