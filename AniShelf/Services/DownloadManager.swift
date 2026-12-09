import AVFoundation
import Combine
import Foundation
import Network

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

enum DownloadStorageCalculator {
    static func sizeBytes(at url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey])
            return Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? values?.fileSize ?? 0)
        }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey],
            options: []
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
            ), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    static func deviceFreeSpaceBytes() -> Int64 {
        let home = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        return Int64(values?.volumeAvailableCapacity ?? 0)
    }

    static func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

@MainActor
final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var records: [DownloadRecord] = [] {
        didSet {
            rebuildInMemoryIndexes()
        }
    }
    @Published private(set) var resolvingEpisodeIDs: Set<String> = []
    @Published private(set) var episodeSizes: [String: Int64] = [:]
    @Published private(set) var totalDownloadedBytes: Int64 = 0
    @Published private(set) var deviceFreeBytes: Int64 = 0
    @Published var errorMessage: String?

    private(set) var recordsByID: [String: DownloadRecord] = [:]
    private(set) var completedLocalIDs: Set<String> = []

    private let persistenceName = "downloads.json"
    private let suppressionsName = "download-suppressions.json"
    private let maxAutoRetriesPerSession = 3
    private var manualSession: AVAssetDownloadURLSession!
    private var automaticSession: AVAssetDownloadURLSession!
    private var tasks: [String: AVAssetDownloadTask] = [:]
    private var resolveTasks: [String: Task<Void, Never>] = [:]
    private var restored = false
    private var reconciling = false
    private var suppressedEpisodeIDs: Set<String> = []
    private var backgroundCompletions: [String: () -> Void] = [:]
    private var autoRetryCounts: [String: Int] = [:]
    private var pathMonitor: NWPathMonitor?
    private var isNetworkSatisfied = true
    private var isOnExpensiveNetwork = false

    private override init() {
        super.init()
        records = DiskStore.read([DownloadRecord].self, name: persistenceName) ?? []
        if Self.sanitizeRecords(&records) {
            _ = try? DiskStore.write(records, name: persistenceName)
        }
        rebuildInMemoryIndexes()
        suppressedEpisodeIDs = Set(DiskStore.read([String].self, name: suppressionsName) ?? [])
        manualSession = makeSession(automatic: false)
        automaticSession = makeSession(automatic: true)
        startNetworkMonitoringIfNeeded()
        Task { await reconcile(autoRetryFailed: true) }
    }

    var hasIncompleteDownloads: Bool {
        records.contains { $0.status == .failed || $0.status == .queued || $0.status == .downloading }
    }

    /// O(1) in-memory lookup (zero disk syscalls during scroll).
    func record(forEpisodeID id: String) -> DownloadRecord? {
        recordsByID[id]
    }

    /// O(1) in-memory offline-availability check (zero `FileManager.fileExists` syscalls during scroll).
    func isDownloadedLocally(episodeID: String) -> Bool {
        completedLocalIDs.contains(episodeID)
    }

    private func rebuildInMemoryIndexes() {
        var byID: [String: DownloadRecord] = Dictionary(minimumCapacity: records.count)
        var completed: Set<String> = []
        for rec in records {
            byID[rec.id] = rec
            if rec.status == .completed, rec.localPath != nil {
                completed.insert(rec.id)
            }
        }
        recordsByID = byID
        completedLocalIDs = completed
    }

    private func startNetworkMonitoringIfNeeded() {
        guard !AniShelfApp.isTesting, pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = (path.status == .satisfied)
            let expensive = path.isExpensive
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasSatisfied = self.isNetworkSatisfied
                let wasExpensive = self.isOnExpensiveNetwork
                self.isNetworkSatisfied = satisfied
                self.isOnExpensiveNetwork = expensive
                if satisfied && (!wasSatisfied || (wasExpensive && !expensive)) && self.hasIncompleteDownloads {
                    await self.reconcile(autoRetryFailed: true)
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "personal.anishelf.downloads.network"))
        pathMonitor = monitor
    }

    nonisolated static func sanitizedMetadata(_ anime: Anime) -> Anime {
        var metadata = anime
        metadata.episodes = nil
        metadata.dubs = nil
        metadata.description = nil
        return metadata
    }

    @discardableResult
    nonisolated static func sanitizeRecords(_ records: inout [DownloadRecord]) -> Bool {
        var changed = false
        for index in records.indices {
            if records[index].anime.episodes != nil
                || records[index].anime.dubs != nil
                || records[index].anime.description != nil {
                records[index].anime = sanitizedMetadata(records[index].anime)
                changed = true
            }
        }
        return changed
    }

    nonisolated static func sessionConfiguration(
        automatic: Bool,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> URLSessionConfiguration {
        let suffix = automatic ? "automatic" : "manual"
        let prefix = bundleIdentifier ?? "dev.igroza.AniShelf"
        let configuration = URLSessionConfiguration.background(withIdentifier: "\(prefix).downloads.\(suffix)")
        // Keep non-discretionary so look-ahead downloads start immediately instead of waiting overnight.
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.allowsCellularAccess = true
        return configuration
    }

    private func makeSession(automatic: Bool) -> AVAssetDownloadURLSession {
        let configuration = Self.sessionConfiguration(automatic: automatic)
        return AVAssetDownloadURLSession(configuration: configuration, assetDownloadDelegate: self, delegateQueue: .main)
    }

    func enqueue(anime: Anime, episode: Episode, automatic: Bool = false) {
        enqueueBatch(anime: anime, episodes: [episode], automatic: automatic)
    }

    #if DEBUG
    func seedDemoCompletedRecords(anime: Anime, episodes: [Episode]) {
        let fm = FileManager.default
        let demoDir = URL(fileURLWithPath: Self.libraryRootPath, isDirectory: true)
            .appendingPathComponent("com.apple.UserManagedAssets.Demo", isDirectory: true)
        try? fm.createDirectory(at: demoDir, withIntermediateDirectories: true)
        let metadata = Self.sanitizedMetadata(anime)
        records.removeAll()
        let sampleSizes: [Int] = [312_480_000, 298_120_000, 324_900_000]
        for (idx, ep) in episodes.enumerated() {
            let fileURL = demoDir.appendingPathComponent("demo_\(idx + 1).movpkg")
            if !fm.fileExists(atPath: fileURL.path) {
                let smallPayload = Data(repeating: 0x41, count: 4096)
                try? smallPayload.write(to: fileURL)
            }
            let rel = "Library/com.apple.UserManagedAssets.Demo/demo_\(idx + 1).movpkg"
            records.append(
                DownloadRecord(
                    id: ep.id,
                    anime: metadata,
                    episode: ep,
                    status: .completed,
                    progress: 1,
                    error: nil,
                    localPath: rel,
                    automatic: false,
                    quality: .p1080
                )
            )
            episodeSizes[ep.id] = Int64(sampleSizes[idx % sampleSizes.count])
        }
        totalDownloadedBytes = episodeSizes.values.reduce(0, +)
        deviceFreeBytes = DownloadStorageCalculator.deviceFreeSpaceBytes()
    }
    #endif

    func enqueueBatch(anime: Anime, episodes: [Episode], automatic: Bool = false) {
        guard !episodes.isEmpty else { return }
        let quality = LibraryStore.shared.preferences.quality
        let metadata = Self.sanitizedMetadata(anime)
        var existingIDs = Set(records.map(\.id))
        var addedAny = false

        for episode in episodes {
            if automatic && suppressedEpisodeIDs.contains(episode.id) { continue }
            if !automatic { suppressedEpisodeIDs.remove(episode.id) }
            guard !existingIDs.contains(episode.id) else { continue }
            guard episode.isStreamable else { continue }
            existingIDs.insert(episode.id)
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
            addedAny = true
        }

        guard addedAny else { return }
        guard persist() else { return }
        drainQueue()
    }

    func remove(_ record: DownloadRecord) {
        guard !LibraryStore.shared.isDownloadProtected(animeID: record.anime.id) else { return }
        suppressedEpisodeIDs.insert(record.id)
        removeRecords(episodeIDs: [record.id])
    }

    func removeAll(forAnimeID animeID: Int) {
        guard !LibraryStore.shared.isDownloadProtected(animeID: animeID) else { return }
        let ids = Set(records.filter { $0.anime.id == animeID }.map(\.id))
        guard !ids.isEmpty else { return }
        for id in ids { suppressedEpisodeIDs.insert(id) }
        removeRecords(episodeIDs: ids)
    }

    @discardableResult
    func removeAllDownloads(protectedAnimeIDs: Set<String>? = nil) -> Int {
        let protected = protectedAnimeIDs ?? LibraryStore.shared.protectedDownloadAnimeIDs
        let unprotectedRecords = records.filter { !protected.contains(String($0.anime.id)) }
        let protectedAnimeCount = Set(records.filter { protected.contains(String($0.anime.id)) }.map(\.anime.id)).count

        let unprotectedIDs = Set(unprotectedRecords.map(\.id))
        for current in unprotectedRecords {
            if let resolveTask = resolveTasks.removeValue(forKey: current.id) {
                resolveTask.cancel()
            }
            resolvingEpisodeIDs.remove(current.id)
            if let attempt = current.attemptID {
                tasks[attempt]?.cancel()
                tasks.removeValue(forKey: attempt)
            }
            deleteAsset(relativePath: current.localPath)
            deleteAsset(relativePath: current.pendingPath)
        }
        records.removeAll { unprotectedIDs.contains($0.id) }
        suppressedEpisodeIDs.formUnion(unprotectedIDs)
        if protectedAnimeCount == 0 {
            cleanupOrphanDownloadFiles()
        }
        _ = persist()
        refreshStorageStats()
        return protectedAnimeCount
    }

    func sizeBytes(forEpisodeID episodeID: String) -> Int64 {
        episodeSizes[episodeID] ?? 0
    }

    func sizeBytes(forAnimeID animeID: Int) -> Int64 {
        records
            .filter { $0.anime.id == animeID }
            .reduce(Int64(0)) { $0 + (episodeSizes[$1.id] ?? 0) }
    }

    func refreshStorageStats() {
        var sizes: [String: Int64] = [:]
        var total: Int64 = 0
        for record in records {
            var bytes: Int64 = 0
            if let path = record.localPath, let url = assetURL(relativePath: path) {
                bytes += DownloadStorageCalculator.sizeBytes(at: url)
            }
            if let pending = record.pendingPath,
               pending != record.localPath,
               let url = assetURL(relativePath: pending) {
                bytes += DownloadStorageCalculator.sizeBytes(at: url)
            }
            if bytes > 0 {
                sizes[record.id] = bytes
                total += bytes
            }
        }
        episodeSizes = sizes
        totalDownloadedBytes = total
        deviceFreeBytes = DownloadStorageCalculator.deviceFreeSpaceBytes()
    }

    private func cleanupOrphanDownloadFiles() {
        let fm = FileManager.default
        let libraryURL = URL(fileURLWithPath: Self.libraryRootPath, isDirectory: true)
        if let items = try? fm.contentsOfDirectory(at: libraryURL, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent.hasPrefix("com.apple.UserManagedAssets") {
                if let children = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil) {
                    for child in children {
                        deleteAsset(relativePath: Self.relativeAssetPath(for: child))
                    }
                }
            }
        }
    }

    private func removeRecords(episodeIDs: Set<String>) {
        guard !episodeIDs.isEmpty else { return }
        let removed = records.filter { episodeIDs.contains($0.id) }
        records.removeAll { episodeIDs.contains($0.id) }
        for current in removed {
            if let resolveTask = resolveTasks.removeValue(forKey: current.id) {
                resolveTask.cancel()
            }
            resolvingEpisodeIDs.remove(current.id)
            if let attempt = current.attemptID {
                tasks[attempt]?.cancel()
                tasks.removeValue(forKey: attempt)
            }
            deleteAsset(relativePath: current.localPath)
            deleteAsset(relativePath: current.pendingPath)
        }
        _ = persist()
        refreshStorageStats()
        drainQueue()
    }

    func retry(_ record: DownloadRecord) {
        guard let index = records.firstIndex(where: { $0.id == record.id }),
              records[index].status == .failed else { return }
        suppressedEpisodeIDs.remove(record.id)
        autoRetryCounts.removeValue(forKey: record.id)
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

    /// Manually restarts all incomplete (.failed or interrupted .downloading) downloads in ascending episode order.
    func restartAllIncomplete() {
        let activeAttempts = Set(tasks.keys)
        let plan = Self.prepareIncompleteForRestart(
            records: records,
            activeAttemptIDs: activeAttempts,
            sessionRetryCounts: [:],
            maxAutoRetries: Int.max,
            includeFailed: true
        )
        for pending in plan.pendingPathsToDelete {
            deleteAsset(relativePath: pending)
        }
        for id in plan.restartedIDs {
            suppressedEpisodeIDs.remove(id)
            autoRetryCounts.removeValue(forKey: id)
        }
        records = plan.updatedRecords
        guard persist() else { return }
        drainQueue()
    }

    nonisolated static func prepareIncompleteForRestart(
        records: [DownloadRecord],
        activeAttemptIDs: Set<String>,
        sessionRetryCounts: [String: Int],
        maxAutoRetries: Int = 3,
        includeFailed: Bool = true
    ) -> (updatedRecords: [DownloadRecord], pendingPathsToDelete: [String], restartedIDs: [String]) {
        var updated = records
        var pendingToDelete: [String] = []
        var restartedIDs: [String] = []

        for index in updated.indices {
            switch updated[index].status {
            case .completed:
                continue
            case .queued:
                continue
            case .downloading:
                let hasLiveTask = updated[index].attemptID.map { activeAttemptIDs.contains($0) } ?? false
                if !hasLiveTask {
                    if let pending = updated[index].pendingPath {
                        pendingToDelete.append(pending)
                    }
                    updated[index].attemptID = nil
                    updated[index].pendingPath = nil
                    updated[index].error = nil
                    updated[index].progress = 0
                    updated[index].status = .queued
                    restartedIDs.append(updated[index].id)
                }
            case .failed:
                let isLegacyPathError = updated[index].error?.contains("неподдерживаемый путь видео") == true
                let retriesSoFar = sessionRetryCounts[updated[index].id] ?? 0
                if isLegacyPathError || (includeFailed && retriesSoFar < maxAutoRetries) {
                    if let pending = updated[index].pendingPath {
                        pendingToDelete.append(pending)
                    }
                    updated[index].attemptID = nil
                    updated[index].pendingPath = nil
                    updated[index].localPath = nil
                    updated[index].error = nil
                    updated[index].progress = 0
                    updated[index].status = .queued
                    restartedIDs.append(updated[index].id)
                }
            }
        }

        let sortedRestarted = restartedIDs.sorted { lhs, rhs in
            let lOrd = updated.first(where: { $0.id == lhs })?.episode.ordinal ?? 0
            let rOrd = updated.first(where: { $0.id == rhs })?.episode.ordinal ?? 0
            return lOrd < rOrd
        }
        return (updated, pendingToDelete, sortedRestarted)
    }

    func cancelAutomatic(animeID: Int) {
        let obsolete = records.filter {
            $0.anime.id == animeID && $0.automatic && ($0.status == .queued || $0.status == .downloading)
        }
        removeRecords(episodeIDs: Set(obsolete.map(\.id)))
    }

    func cancelObsoleteDownloads(animeID: Int, maxOrdinal: Double) {
        let obsolete = records.filter {
            $0.anime.id == animeID
                && $0.episode.ordinal <= maxOrdinal
                && ($0.status == .queued || $0.status == .downloading)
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

    func runAutoCleanup(
        now: Date = Date(),
        progress: [String: PlaybackProgress]? = nil,
        enabled: Bool? = nil,
        protectedAnimeIDs: Set<String>? = nil
    ) {
        let resolvedProgress = progress ?? LibraryStore.shared.progress
        let resolvedEnabled = enabled ?? LibraryStore.shared.preferences.autoCleanupWatched
        let resolvedProtected = protectedAnimeIDs ?? LibraryStore.shared.protectedDownloadAnimeIDs
        let expired = CleanupPlanner.expiredEpisodeIDs(
            records: records,
            progress: resolvedProgress,
            now: now,
            enabled: resolvedEnabled,
            protectedAnimeIDs: resolvedProtected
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

    func reconcile(autoRetryFailed: Bool = true) async {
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

        for index in records.indices where records[index].status == .completed {
            if localURL(episodeID: records[index].id) == nil {
                records[index].status = .failed
                records[index].localPath = nil
                records[index].error = "Система удалила файл. Нажмите «Повторить», чтобы скачать его снова."
            }
        }

        let plan = Self.prepareIncompleteForRestart(
            records: records,
            activeAttemptIDs: Set(tasks.keys),
            sessionRetryCounts: autoRetryCounts,
            maxAutoRetries: maxAutoRetriesPerSession,
            includeFailed: autoRetryFailed
        )
        for pending in plan.pendingPathsToDelete {
            deleteAsset(relativePath: pending)
        }
        for id in plan.restartedIDs {
            if recordsByID[id]?.status == .failed {
                autoRetryCounts[id, default: 0] += 1
            }
        }
        records = plan.updatedRecords

        restored = true
        runAutoCleanup()
        refreshStorageStats()
        guard persist() else { return }
        drainQueue()
    }

    private func allTasks(in session: URLSession) async -> [URLSessionTask] {
        await withCheckedContinuation { continuation in
            session.getAllTasks { continuation.resume(returning: $0) }
        }
    }

    private func nextQueuedIndex() -> Int? {
        let manualCandidates = records.indices.filter {
            records[$0].status == .queued && !records[$0].automatic && !resolvingEpisodeIDs.contains(records[$0].id)
        }
        if let bestManual = manualCandidates.min(by: { records[$0].episode.ordinal < records[$1].episode.ordinal }) {
            return bestManual
        }
        let autoCandidates = records.indices.filter {
            records[$0].status == .queued && !resolvingEpisodeIDs.contains(records[$0].id)
        }
        return autoCandidates.min(by: { records[$0].episode.ordinal < records[$1].episode.ordinal })
    }

    private func drainQueue() {
        guard restored else { return }
        #if os(iOS)
        guard isNetworkSatisfied else { return }
        if isOnExpensiveNetwork && !LibraryStore.shared.preferences.allowsCellular {
            return
        }
        #endif
        while tasks.count + resolvingEpisodeIDs.count < 2 {
            guard let index = nextQueuedIndex() else { return }
            let record = records[index]
            let quality = record.quality ?? LibraryStore.shared.preferences.quality
            // Prefer fresh Kodik stream resolution so expired CDN links recover automatically on restart.
            if let kodikRef = record.episode.kodik {
                let episodeID = record.id
                resolvingEpisodeIDs.insert(episodeID)
                resolveTasks[episodeID] = Task { [weak self] in
                    defer {
                        Task { @MainActor [weak self] in
                            self?.resolvingEpisodeIDs.remove(episodeID)
                            self?.resolveTasks.removeValue(forKey: episodeID)
                            self?.drainQueue()
                        }
                    }
                    do {
                        let resolved = try await KodikService.shared.resolveStream(for: kodikRef, preferredQuality: quality)
                        guard !Task.isCancelled else { return }
                        await MainActor.run { [weak self] in
                            guard let self,
                                  let currentIndex = self.records.firstIndex(where: { $0.id == episodeID && $0.status == .queued }) else {
                                return
                            }
                            self.startAssetDownload(at: currentIndex, url: resolved.url, quality: quality)
                        }
                    } catch {
                        guard !Task.isCancelled else { return }
                        await MainActor.run { [weak self] in
                            guard let self,
                                  let currentIndex = self.records.firstIndex(where: { $0.id == episodeID && $0.status == .queued }) else {
                                return
                            }
                            self.fail(index: currentIndex, message: error.localizedDescription)
                        }
                    }
                }
            } else if let url = record.episode.streamURL(quality: quality) {
                startAssetDownload(at: index, url: url, quality: quality)
            } else {
                fail(index: index, message: "Ссылка выбранного качества недоступна.")
            }
        }
    }

    private func startAssetDownload(at index: Int, url: URL, quality: VideoQuality) {
        let record = records[index]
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
            return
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

    private func fail(index: Int, message: String) {
        records[index].status = .failed
        records[index].error = message
        _ = persist()
    }

    @discardableResult
    private func persist() -> Bool {
        let recordsSnapshot = records
        let suppressedSnapshot = suppressedEpisodeIDs.sorted()
        if AniShelfApp.isTesting {
            do {
                try DiskStore.write(recordsSnapshot, name: persistenceName)
                try DiskStore.write(suppressedSnapshot, name: suppressionsName)
                return true
            } catch {
                errorMessage = "Не удалось сохранить загрузки: \(error.localizedDescription)"
                return false
            }
        } else {
            let pName = persistenceName
            let sName = suppressionsName
            DiskStore.writeAsync(recordsSnapshot, name: pName) { [weak self] error in
                Task { @MainActor in
                    self?.errorMessage = L10n.t(
                        "Не удалось сохранить загрузки: \(error.localizedDescription)",
                        "Failed to save downloads: \(error.localizedDescription)"
                    )
                }
            }
            DiskStore.writeAsync(suppressedSnapshot, name: sName)
            return true
        }
    }

    // Strict canonical sandbox-container containment: accepts any file URL strictly inside
    // the app's sandbox container (Library/, Documents/, tmp/, etc.) handed back by
    // AVAssetDownloadURLSession while rejecting traversal or paths outside the sandbox.
    nonisolated private static var sandboxRootPath: String {
        canonicalPath(for: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
    }

    nonisolated private static var libraryRootPath: String {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
    }

    /// Canonicalizes a file URL even if the leaf `.movpkg` does not exist yet
    /// (which is common during `willDownloadTo` on iOS where `/var` -> `/private/var`
    /// symlink resolution only applies to existing paths).
    nonisolated static func canonicalPath(for url: URL) -> String {
        let standardized = url.standardizedFileURL
        let fm = FileManager.default
        var existing = standardized
        var trailing: [String] = []
        while !fm.fileExists(atPath: existing.path) {
            let parent = existing.deletingLastPathComponent()
            if parent.path == existing.path { break }
            trailing.append(existing.lastPathComponent)
            existing = parent
        }
        var resolved = existing.resolvingSymlinksInPath().standardizedFileURL
        for component in trailing.reversed() {
            resolved.appendPathComponent(component)
        }
        var finalPath = resolved.standardizedFileURL.path
        if finalPath.hasPrefix("/var/") {
            finalPath = "/private" + finalPath
        } else if finalPath.hasPrefix("/tmp/") {
            finalPath = "/private" + finalPath
        }
        return finalPath
    }

    nonisolated static func relativeAssetPath(
        for url: URL,
        sandboxRoot: String? = nil
    ) -> String? {
        if let scheme = url.scheme, scheme != "file" {
            return nil
        }
        guard !url.pathComponents.contains("..") else { return nil }

        let rootURL = URL(fileURLWithPath: sandboxRoot ?? sandboxRootPath, isDirectory: true)
        let normalizedRoot = canonicalPath(for: rootURL)

        let resolvedURL: URL
        if url.isFileURL && url.path.hasPrefix("/") {
            resolvedURL = url
        } else {
            // Apple's AVAssetDownloadDelegate passes a relative URL (scheme == nil, isFileURL == false)
            // whose `relativePath` is relative to NSHomeDirectory() (per Apple's HLSCatalog sample).
            var rel = url.relativePath
            while rel.hasPrefix("/") { rel.removeFirst() }
            guard !rel.isEmpty else { return nil }
            if rel.hasPrefix("com.apple.UserManagedAssets") || rel.hasPrefix("Caches/") {
                rel = "Library/" + rel
            }
            resolvedURL = rootURL.appendingPathComponent(rel)
        }

        let path = canonicalPath(for: resolvedURL)
        if path.hasPrefix(normalizedRoot + "/") {
            let relative = String(path.dropFirst(normalizedRoot.count + 1))
            return relative.isEmpty ? nil : relative
        }

        // Fallback for iOS mount/container-prefix mismatches between NSHomeDirectory() and
        // AVAssetDownloadURLSession's location URL: extract known system-managed HLS asset suffixes.
        let markers = [
            "/Library/com.apple.UserManagedAssets",
            "/Library/Caches/com.apple.nsurlsessiond/Downloads/"
        ]
        for marker in markers {
            if let range = path.range(of: marker) {
                let relative = String(path[path.index(after: range.lowerBound)...]) // starts at "Library/..."
                let parts = relative.split(separator: "/")
                guard !relative.isEmpty, !parts.contains("..") else { return nil }
                return relative
            }
        }

        return nil
    }

    nonisolated static func resolveAssetURL(
        relativePath: String,
        sandboxRoot: String? = nil
    ) -> URL? {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/") else { return nil }
        let rawComponents = relativePath.split(separator: "/")
        guard !rawComponents.contains("..") else { return nil }

        let rootURL = URL(fileURLWithPath: sandboxRoot ?? sandboxRootPath, isDirectory: true)

        // Backwards compatibility for legacy Library-relative paths saved before sandbox-relative storage
        // (e.g. "com.apple.UserManagedAssets.../ep.movpkg" or "Caches/com.apple.nsurlsessiond/...").
        let isLegacyLibraryRelative =
            relativePath.hasPrefix("com.apple.UserManagedAssets")
            || relativePath.hasPrefix("Caches/")

        let candidate: URL
        if isLegacyLibraryRelative {
            candidate = rootURL.appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent(relativePath)
        } else {
            candidate = rootURL.appendingPathComponent(relativePath)
        }

        return candidate.resolvingSymlinksInPath().standardizedFileURL
    }

    private func assetURL(relativePath: String) -> URL? {
        Self.resolveAssetURL(relativePath: relativePath)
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
            fail(index: index, message: "Система вернула неподдерживаемый путь видео (path=\(location.path) root=\(Self.sandboxRootPath)).")
            task.cancel()
            return
        }
        if let resolved = assetURL(relativePath: relative) {
            excludeFromBackup(resolved)
        }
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
            refreshStorageStats()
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
