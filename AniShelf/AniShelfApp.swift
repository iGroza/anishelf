import SwiftUI
import BackgroundTasks
import AVFAudio

@main
struct AniShelfApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(LibraryStore.shared)
                .environmentObject(DownloadManager.shared)
                .preferredColorScheme(.dark)
                .task {
                    guard !Self.isTesting else { return }
                    await DownloadManager.shared.reconcile()
                    await LibraryStore.shared.refreshSubscriptions()
                    BackgroundRefresh.schedule()
                }
                .onChange(of: phase) { _, phase in
                    guard !Self.isTesting else { return }
                    if phase == .active {
                        Task {
                            await DownloadManager.shared.reconcile()
                            await LibraryStore.shared.refreshSubscriptions()
                        }
                    } else if phase == .background { BackgroundRefresh.schedule() }
                }
        }
    }
    static var isTesting: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BackgroundRefresh.register()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        return true
    }
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        DownloadManager.shared.handleBackgroundEvents(identifier: identifier, completion: completionHandler)
    }
}

@MainActor
enum BackgroundRefresh {
    static let identifier = "personal.anishelf.refresh"
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            Task { @MainActor in
                schedule()
                let work = Task { @MainActor in
                    await DownloadManager.shared.reconcile()
                    await LibraryStore.shared.refreshSubscriptions()
                    task.setTaskCompleted(success: !Task.isCancelled && LibraryStore.shared.errorMessage == nil)
                }
                task.expirationHandler = { work.cancel() }
            }
        }
    }
    static func schedule() {
        guard !AniShelfApp.isTesting else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        do { try BGTaskScheduler.shared.submit(request) }
        catch { /* iOS may disable background refresh; foreground refresh remains available. */ }
    }
}
