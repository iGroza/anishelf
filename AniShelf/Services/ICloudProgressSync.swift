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

private struct ICloudProgressEnvelope: Codable {
    var schemaVersion: Int = 1
    var updatedAt: Date = Date()
    var progress: [String: PlaybackProgress]
}

@MainActor
final class ICloudProgressSync: NSObject, ObservableObject {
    static let shared = ICloudProgressSync()

    @Published private(set) var status: ICloudSyncStatus = .unavailable

    private let maxRemoteBytes = 5 * 1024 * 1024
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
    private var onRemoteUpdate: (([String: PlaybackProgress]) -> Void)?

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

    func start(onRemoteUpdate: @escaping ([String: PlaybackProgress]) -> Void) {
        self.onRemoteUpdate = onRemoteUpdate
        Task {
            await configureContainer()
        }
    }

    func configureContainer() async {
        unregisterPresenter()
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
    }

    func sync(localProgress: [String: PlaybackProgress]) async -> [String: PlaybackProgress] {
        if fileURL == nil {
            await configureContainer()
        }
        guard let targetURL = fileURL else {
            status = .unavailable
            return localProgress
        }

        status = .syncing
        let maxBytes = maxRemoteBytes

        do {
            let merged: [String: PlaybackProgress] = try await Task.detached(priority: .utility) {
                try Self.coordinatedMergeAndWrite(
                    at: targetURL,
                    localProgress: localProgress,
                    maxBytes: maxBytes
                )
            }.value
            status = .synced(Date())
            return merged
        } catch {
            status = .error(error.localizedDescription)
            return localProgress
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

    private nonisolated static func coordinatedMergeAndWrite(
        at url: URL,
        localProgress: [String: PlaybackProgress],
        maxBytes: Int
    ) throws -> [String: PlaybackProgress] {
        var coordinatorError: NSError?
        var operationError: Error?
        var mergedResult = localProgress

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(
            readingItemAt: url,
            options: [],
            writingItemAt: url,
            options: .forReplacing,
            error: &coordinatorError
        ) { readURL, writeURL in
            do {
                var accumulated = localProgress

                if FileManager.default.fileExists(atPath: readURL.path),
                   let remote = Self.readProgress(from: readURL, maxBytes: maxBytes) {
                    accumulated = ProgressSyncMerger.merge(local: accumulated, remote: remote)
                }

                // Resolve any iCloud Drive conflict versions by merging per-episode latest updatedAt.
                if let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: readURL), !conflicts.isEmpty {
                    for version in conflicts {
                        if let conflictProgress = Self.readProgress(from: version.url, maxBytes: maxBytes) {
                            accumulated = ProgressSyncMerger.merge(local: accumulated, remote: conflictProgress)
                        }
                        version.isResolved = true
                    }
                    try? NSFileVersion.removeOtherVersionsOfItem(at: readURL)
                }

                let envelope = ICloudProgressEnvelope(updatedAt: Date(), progress: accumulated)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(envelope)
                try data.write(to: writeURL, options: [.atomic])
                mergedResult = accumulated
            } catch {
                operationError = error
            }
        }

        if let coordinatorError { throw coordinatorError }
        if let operationError { throw operationError }
        return mergedResult
    }

    private nonisolated static func readProgress(from url: URL, maxBytes: Int) -> [String: PlaybackProgress]? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              size.intValue <= maxBytes,
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        if let envelope = try? JSONDecoder().decode(ICloudProgressEnvelope.self, from: data) {
            return envelope.progress
        }
        return try? JSONDecoder().decode([String: PlaybackProgress].self, from: data)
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
            guard let url = self.fileURL else { return }
            let maxBytes = self.maxRemoteBytes
            let remote = await Task.detached(priority: .utility) { () -> [String: PlaybackProgress]? in
                var coordinatorError: NSError?
                var result: [String: PlaybackProgress]?
                let coordinator = NSFileCoordinator(filePresenter: nil)
                coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readURL in
                    result = Self.readProgress(from: readURL, maxBytes: maxBytes)
                }
                return result
            }.value
            if let remote {
                self.onRemoteUpdate?(remote)
                self.status = .synced(Date())
            }
        }
    }
}
