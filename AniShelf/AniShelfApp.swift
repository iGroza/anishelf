import SwiftUI
#if os(iOS)
import AVFAudio
import BackgroundTasks
#endif

@main
struct AniShelfApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #endif
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(LibraryStore.shared)
                .environmentObject(DownloadManager.shared)
                .environmentObject(ICloudProgressSync.shared)
                .environmentObject(PlaybackSession.shared)
                .environmentObject(EpisodeNotificationService.shared)
                .environmentObject(RatingsStore.shared)
                .preferredColorScheme(.dark)
                .task {
                    guard !Self.isTesting else { return }
                    EpisodeNotificationService.shared.configureDelegate()
                    await DownloadManager.shared.reconcile()
                    await LibraryStore.shared.refreshSubscriptions()
                    #if os(iOS)
                    BackgroundRefresh.schedule()
                    #elseif os(macOS)
                    MacPeriodicRefresh.shared.start()
                    #endif
                }
                .onChange(of: phase) { _, newPhase in
                    guard !Self.isTesting else { return }
                    if newPhase == .active {
                        PlaybackSession.shared.controller?.handleForegroundReturn()
                        Task {
                            await DownloadManager.shared.reconcile()
                            await LibraryStore.shared.refreshSubscriptions()
                        }
                    } else if newPhase == .background {
                        PlaybackSession.shared.controller?.handleEnterBackground()
                        Task { await ImageLoader.shared.evictMemoryCache() }
                        #if os(iOS)
                        BackgroundRefresh.schedule()
                        #endif
                    }
                }
        }
        #if os(macOS)
        .defaultSize(width: 1180, height: 780)
        #endif
    }

    static var isTesting: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}

#if os(iOS)
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        BackgroundRefresh.register()
        EpisodeNotificationService.shared.configureDelegate()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        DownloadManager.shared.handleBackgroundEvents(identifier: identifier, completion: completionHandler)
    }
}

@MainActor
enum BackgroundRefresh {
    static let identifier = "dev.igroza.AniShelf.refresh"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            Task { @MainActor in
                schedule()
                var didComplete = false
                let finish: (Bool) -> Void = { success in
                    guard !didComplete else { return }
                    didComplete = true
                    task.setTaskCompleted(success: success)
                }
                let work = Task { @MainActor in
                    await DownloadManager.shared.reconcile()
                    await LibraryStore.shared.refreshSubscriptions()
                    finish(!Task.isCancelled && LibraryStore.shared.errorMessage == nil)
                }
                task.expirationHandler = {
                    work.cancel()
                    Task { @MainActor in
                        finish(false)
                    }
                }
            }
        }
    }

    static func schedule() {
        guard !AniShelfApp.isTesting else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // iOS may disallow background refresh on Simulator or when disabled in system settings.
        }
    }
}
#endif

#if os(macOS)
@MainActor
final class MacPeriodicRefresh {
    static let shared = MacPeriodicRefresh()
    private var task: Task<Void, Never>?

    func start() {
        guard task == nil else { return }
        task = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30 * 60))
                guard !Task.isCancelled else { return }
                await DownloadManager.shared.reconcile()
                await LibraryStore.shared.refreshSubscriptions()
            }
        }
    }
}
#endif
