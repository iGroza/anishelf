import Combine
import Foundation
import os

enum ICloudSyncStatus: Equatable {
    case unavailable
    case idle
    case syncing
    case synced(Date)
    case error(String)

    var title: String {
        switch self {
        case .unavailable:
            return L10n.t(
                "iCloud Drive недоступен в этой сборке или аккаунте",
                "iCloud Drive unavailable on this build / Apple ID"
            )
        case .idle:
            return L10n.t("iCloud Drive подключён", "iCloud Drive connected")
        case .syncing:
            return L10n.t("Синхронизация…", "Syncing…")
        case .synced(let date):
            return L10n.t(
                "Синхронизировано · \(date.formatted(date: .abbreviated, time: .shortened))",
                "Synced · \(date.formatted(date: .abbreviated, time: .shortened))"
            )
        case .error(let message):
            return L10n.t("Ошибка: \(message)", "Error: \(message)")
        }
    }

    var isAvailable: Bool {
        if case .unavailable = self { return false }
        return true
    }
}

@MainActor
final class ICloudProgressSync: NSObject, ObservableObject {
    static let shared = ICloudProgressSync()

    @Published private(set) var status: ICloudSyncStatus = .unavailable
    @Published private(set) var syncedTitlesCount: Int = 0
    @Published private(set) var syncedEpisodesCount: Int = 0
    @Published private(set) var syncedHistoryCount: Int = 0
    @Published private(set) var syncedBookmarksCount: Int = 0

    private let maxRemoteBytes = 10 * 1024 * 1024
    private let fileName = "AniShelfProgress.json"
    private let presenterQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.name = "personal.anishelf.icloud.presenter"
        return q
    }()

    private let fileURLStorage = OSAllocatedUnfairLock<URL?>(initialState: nil)
    private var fileURL: URL? {
        get { fileURLStorage.withLock { $0 } }
        set { fileURLStorage.withLock { $0 = newValue } }
    }
    private var isPresenterRegistered = false
    private var identityObserver: NSObjectProtocol?
    private var metadataQuery: NSMetadataQuery?
    private var metadataObserver: NSObjectProtocol?
    private var onRemoteStateUpdate: ((ICloudSyncState) -> Void)?

    private override init() {
        super.init()
        identityObserver = NotificationCenter.default.addObserver(
            forName: .NSUbiquityIdentityDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.configureContainer()
            }
        }
    }

    func start(onRemoteUpdate: @escaping (ICloudSyncState) -> Void) {
        self.onRemoteStateUpdate = onRemoteUpdate
        Task {
            await configureContainer()
        }
    }

    func configureContainer() async {
        unregisterPresenter()
        stopMetadataQuery()
        let explicitContainerID = Bundle.main.bundleIdentifier.map { "iCloud.\($0)" }
        let resolvedURL: URL? = await Task.detached(priority: .utility) { [fileName, explicitContainerID] in
            let root = FileManager.default.url(forUbiquityContainerIdentifier: nil)
                ?? explicitContainerID.flatMap { FileManager.default.url(forUbiquityContainerIdentifier: $0) }
            guard let root else {
                return nil
            }
            let docs = root.appendingPathComponent("Documents", isDirectory: true)
            try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            return docs.appendingPathComponent(fileName)
        }.value

        fileURL = resolvedURL
        guard resolvedURL != nil else {
            status = .unavailable
            return
        }

        status = .idle
        registerPresenter()
        startMetadataQuery()
    }

    func sync(localState: ICloudSyncState) async -> ICloudSyncState {
        if fileURL == nil {
            await configureContainer()
        }
        guard let targetURL = fileURL else {
            status = .unavailable
            return localState
        }

        status = .syncing
        let maxBytes = maxRemoteBytes

        do {
            let merged: ICloudSyncState = try await Task.detached(priority: .utility) {
                Self.ensureDownloadedIfNeeded(url: targetURL, timeoutSeconds: 4.0)
                return try Self.coordinatedMergeAndWrite(
                    at: targetURL,
                    localState: localState,
                    maxBytes: maxBytes
                )
            }.value
            syncedTitlesCount = merged.subscriptions.count
            syncedEpisodesCount = merged.progress.count
            syncedHistoryCount = merged.watchHistory.count
            syncedBookmarksCount = merged.bookmarks.count
            status = .synced(Date())
            return merged
        } catch {
            status = .error(error.localizedDescription)
            return localState
        }
    }

    private func registerPresenter() {
        guard fileURL != nil, !isPresenterRegistered else { return }
        NSFileCoordinator.addFilePresenter(self)
        isPresenterRegistered = true
    }

    private func unregisterPresenter() {
        guard isPresenterRegistered else { return }
        NSFileCoordinator.removeFilePresenter(self)
        isPresenterRegistered = false
    }

    private func startMetadataQuery() {
        guard !AniShelfApp.isTesting, metadataQuery == nil else { return }
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K == %@", NSMetadataItemFSNameKey, fileName)
        metadataObserver = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidUpdate,
            object: query,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.pullRemoteStateIfAvailable()
            }
        }
        query.start()
        metadataQuery = query
    }

    private func stopMetadataQuery() {
        if let observer = metadataObserver {
            NotificationCenter.default.removeObserver(observer)
            metadataObserver = nil
        }
        metadataQuery?.stop()
        metadataQuery = nil
    }

    private func pullRemoteStateIfAvailable() async {
        guard let url = fileURL else { return }
        let maxBytes = maxRemoteBytes
        let remote = await Task.detached(priority: .utility) { () -> ICloudSyncState? in
            Self.ensureDownloadedIfNeeded(url: url, timeoutSeconds: 3.0)
            var coordinatorError: NSError?
            var result: ICloudSyncState?
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readURL in
                result = Self.readState(from: readURL, maxBytes: maxBytes)
            }
            return result
        }.value
        if let remote {
            syncedTitlesCount = remote.subscriptions.count
            syncedEpisodesCount = remote.progress.count
            syncedHistoryCount = remote.watchHistory.count
            syncedBookmarksCount = remote.bookmarks.count
            onRemoteStateUpdate?(remote)
            status = .synced(Date())
        }
    }

    /// Triggers iCloud Drive download if the file is currently an evicted `.icloud` placeholder
    /// and waits briefly for it to materialize locally (critical on macOS / fresh iOS installs).
    private nonisolated static func ensureDownloadedIfNeeded(url: URL, timeoutSeconds: TimeInterval) {
        let fm = FileManager.default
        let placeholderURL = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).icloud")

        let hasPlaceholder = fm.fileExists(atPath: placeholderURL.path)
        let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        let needsDownload = hasPlaceholder
            || (!fm.fileExists(atPath: url.path) && values?.ubiquitousItemDownloadingStatus != .current)
            || (values?.ubiquitousItemDownloadingStatus == .notDownloaded)

        guard needsDownload else { return }

        try? fm.startDownloadingUbiquitousItem(at: url)
        if hasPlaceholder {
            try? fm.startDownloadingUbiquitousItem(at: placeholderURL)
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if fm.fileExists(atPath: url.path) {
                let currentStatus = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus
                if currentStatus == nil || currentStatus == .current {
                    return
                }
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    nonisolated static func coordinatedMergeAndWrite(
        at url: URL,
        localState: ICloudSyncState,
        maxBytes: Int
    ) throws -> ICloudSyncState {
        // Empty-device guard: never write an empty snapshot over iCloud or create an empty file.
        // Perform a strictly read-only pull so a fresh Mac/iPhone receives cloud data without clobbering it.
        if localState.isEmpty {
            var readCoordinatorError: NSError?
            var pulled = localState
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(readingItemAt: url, options: [], error: &readCoordinatorError) { readURL in
                if FileManager.default.fileExists(atPath: readURL.path),
                   let remote = Self.readState(from: readURL, maxBytes: maxBytes) {
                    pulled = CloudStateMerger.merge(local: pulled, remote: remote)
                }
                if let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: readURL), !conflicts.isEmpty {
                    for version in conflicts {
                        if let conflictState = Self.readState(from: version.url, maxBytes: maxBytes) {
                            pulled = CloudStateMerger.merge(local: pulled, remote: conflictState)
                        }
                    }
                }
            }
            if let readCoordinatorError { throw readCoordinatorError }
            return pulled
        }

        var coordinatorError: NSError?
        var operationError: Error?
        var mergedResult = localState

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(
            readingItemAt: url,
            options: [],
            writingItemAt: url,
            options: .forReplacing,
            error: &coordinatorError
        ) { readURL, writeURL in
            do {
                var accumulated = localState

                if FileManager.default.fileExists(atPath: readURL.path),
                   let remote = Self.readState(from: readURL, maxBytes: maxBytes) {
                    accumulated = CloudStateMerger.merge(local: accumulated, remote: remote)
                }

                // Resolve any iCloud Drive conflict versions by merging full state.
                if let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: readURL), !conflicts.isEmpty {
                    for version in conflicts {
                        if let conflictState = Self.readState(from: version.url, maxBytes: maxBytes) {
                            accumulated = CloudStateMerger.merge(local: accumulated, remote: conflictState)
                        }
                        version.isResolved = true
                    }
                    try? NSFileVersion.removeOtherVersionsOfItem(at: readURL)
                }

                // Double-check: never write an empty state to iCloud.
                if accumulated.isEmpty {
                    mergedResult = accumulated
                    return
                }

                var toWrite = accumulated
                toWrite.schemaVersion = 2
                toWrite.updatedAt = Date()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(toWrite)
                try data.write(to: writeURL, options: [.atomic])
                mergedResult = toWrite
            } catch {
                operationError = error
            }
        }

        if let coordinatorError { throw coordinatorError }
        if let operationError { throw operationError }
        return mergedResult
    }

    nonisolated static func readState(from url: URL, maxBytes: Int) -> ICloudSyncState? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              size.intValue <= maxBytes,
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return decodeState(from: data)
    }

    nonisolated static func decodeState(from data: Data) -> ICloudSyncState? {
        if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           dict["schemaVersion"] != nil,
           let state = try? JSONDecoder().decode(ICloudSyncState.self, from: data) {
            return state
        }
        if let legacyMap = try? JSONDecoder().decode([String: PlaybackProgress].self, from: data),
           !legacyMap.isEmpty {
            return ICloudSyncState(schemaVersion: 1, updatedAt: Date(), progress: legacyMap)
        }
        if let state = try? JSONDecoder().decode(ICloudSyncState.self, from: data) {
            return state
        }
        return nil
    }
}

extension ICloudProgressSync: NSFilePresenter {
    nonisolated var presentedItemURL: URL? {
        fileURLStorage.withLock { $0 }
    }

    nonisolated var presentedItemOperationQueue: OperationQueue {
        presenterQueue
    }

    nonisolated func presentedItemDidChange() {
        Task { @MainActor in
            await self.pullRemoteStateIfAvailable()
        }
    }
}
