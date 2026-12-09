import SwiftUI

enum ShelfTab: String, CaseIterable, Identifiable {
    case catalog
    case library
    case downloads
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .catalog: return L10n.t("Каталог", "Catalog")
        case .library: return L10n.t("Моя полка", "Shelf")
        case .downloads: return L10n.t("Загрузки", "Downloads")
        case .settings: return L10n.t("Настройки", "Settings")
        }
    }

    var systemImage: String {
        switch self {
        case .catalog: return "square.grid.2x2"
        case .library: return "books.vertical"
        case .downloads: return "arrow.down.circle"
        case .settings: return "slider.horizontal.3"
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var playbackSession: PlaybackSession
    @EnvironmentObject private var notifications: EpisodeNotificationService
    @State private var selectedTab: ShelfTab? = .catalog
    @State private var iOSTab: ShelfTab = .catalog
    @State private var catalogPath = NavigationPath()
    @State private var appliedLaunchRoute = false

    private var activeDownloadsCount: Int {
        downloads.records.filter { $0.status == .queued || $0.status == .downloading }.count
    }

    private var latestContinueWatching: (selection: PlaybackSelection, progress: PlaybackProgress)? {
        var animeByID: [Int: Anime] = [:]
        for record in downloads.records { animeByID[record.anime.id] = record.anime }
        for subscription in library.subscriptions { animeByID[subscription.id] = subscription.anime }
        return animeByID.values.flatMap { anime in
            library.resolvedDub(for: anime).sortedEpisodes.compactMap { episode -> (PlaybackSelection, PlaybackProgress)? in
                guard let prog = library.progressFor(episode),
                      !prog.completed,
                      prog.seconds > 0 else { return nil }
                return (PlaybackSelection(anime: anime, episode: episode), prog)
            }
        }
        .sorted { $0.1.updatedAt > $1.1.updatedAt }
        .first
    }

    var body: some View {
        ZStack {
            Group {
                #if os(macOS)
                macOSRoot
                #else
                iOSRoot
                #endif
            }
            .background(ShelfStyle.background.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                if shouldShowFallbackMiniPlayer, let active = playbackSession.controller {
                    ActiveMiniPlayerBar(
                        playback: active,
                        onExpand: { playbackSession.expand() },
                        onClose: { playbackSession.close() }
                    )
                    .shelfGlass(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            // Keep ONE persistent PlayerView (and its AVPlayerLayer-backed UIView) mounted for the
            // entire playback session so minimizing, PiP, and backgrounding never detach the layer
            // or cause a black screen on restore.
            if playbackSession.presentation != .hidden, let active = playbackSession.controller {
                let isExpanded = playbackSession.presentation == .expanded
                PlayerView(
                    playback: active,
                    isExpanded: isExpanded,
                    onMinimize: { playbackSession.minimize() },
                    onClose: { playbackSession.close() }
                )
                .id(ObjectIdentifier(active))
                .zIndex(isExpanded ? 100 : -1)
                .allowsHitTesting(isExpanded)
                .accessibilityHidden(!isExpanded)
            }
        }
        .tint(library.accentColor)
        .environment(\.locale, library.preferences.language.locale)
        .preferredColorScheme(.dark)
        .task {
            await applyLaunchRouteIfPresent()
        }
        .onChange(of: notifications.pendingOpenAnimeID) { _, animeID in
            guard let animeID else { return }
            if playbackSession.presentation == .expanded {
                playbackSession.minimize()
            }
            selectedTab = .catalog
            iOSTab = .catalog
            catalogPath = NavigationPath([animeID])
            notifications.pendingOpenAnimeID = nil
        }
        #if os(iOS)
        .accessibilityAction(.magicTap) {
            handleMagicTap()
        }
        #endif
    }

    private func handleMagicTap() {
        ShelfHaptics.impact(.medium)
        if let active = playbackSession.controller {
            active.togglePlayPause()
        } else if let current = latestContinueWatching {
            playbackSession.play(current.selection)
        }
    }

    private var shouldShowFallbackMiniPlayer: Bool {
        guard playbackSession.presentation == .minimized, playbackSession.controller != nil else { return false }
        #if os(iOS)
        if #available(iOS 26.1, *) {
            return false // Shown natively inside tabViewBottomAccessory on iOS 26.1+
        }
        return true
        #else
        return true
        #endif
    }

    #if os(macOS)
    private var macOSRoot: some View {
        NavigationSplitView {
            List(ShelfTab.allCases, selection: $selectedTab) { tab in
                HStack {
                    Label(tab.title, systemImage: tab.systemImage)
                    if tab == .downloads && activeDownloadsCount > 0 {
                        Spacer()
                        Text("\(activeDownloadsCount)")
                            .font(.caption2.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .shelfGlass(.tinted(ShelfStyle.accent), in: Capsule())
                    }
                }
                .tag(tab)
            }
            .navigationSplitViewColumnWidth(min: 195, ideal: 225, max: 260)
            .navigationTitle("AniShelf")
        } detail: {
            NavigationStack(path: $catalogPath) {
                switch selectedTab ?? .catalog {
                case .catalog: CatalogView()
                case .library: LibraryView()
                case .downloads: DownloadsView()
                case .settings: SettingsView()
                }
            }
            .navigationDestination(for: Int.self) { animeID in
                DetailView(animeID: animeID)
            }
        }
    }
    #endif

    #if os(iOS)
    @ViewBuilder
    private var iOSRoot: some View {
        let baseTabView = TabView(selection: $iOSTab) {
            NavigationStack(path: $catalogPath) {
                CatalogView()
                    .navigationDestination(for: Int.self) { animeID in
                        DetailView(animeID: animeID)
                    }
            }
            .tabItem { Label(ShelfTab.catalog.title, systemImage: "square.grid.2x2") }
            .tag(ShelfTab.catalog)

            NavigationStack { LibraryView() }
                .tabItem { Label(ShelfTab.library.title, systemImage: "books.vertical") }
                .tag(ShelfTab.library)

            NavigationStack { DownloadsView() }
                .tabItem { Label(ShelfTab.downloads.title, systemImage: "arrow.down.circle") }
                .badge(activeDownloadsCount)
                .tag(ShelfTab.downloads)

            NavigationStack { SettingsView() }
                .tabItem { Label(ShelfTab.settings.title, systemImage: "slider.horizontal.3") }
                .tag(ShelfTab.settings)
        }

        if #available(iOS 26.1, *) {
            let hasMinimized = playbackSession.presentation == .minimized && playbackSession.controller != nil
            baseTabView
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory(isEnabled: hasMinimized || latestContinueWatching != nil) {
                    if hasMinimized, let active = playbackSession.controller {
                        ActiveMiniPlayerBar(
                            playback: active,
                            onExpand: { playbackSession.expand() },
                            onClose: { playbackSession.close() }
                        )
                    } else if let current = latestContinueWatching {
                        ContinueWatchingAccessory(
                            selection: current.selection,
                            progress: current.progress
                        ) {
                            ShelfHaptics.impact(.light)
                            playbackSession.play(current.selection)
                        }
                    }
                }
        } else if #available(iOS 26.0, *) {
            baseTabView
                .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            baseTabView
        }
    }
    #endif

    private func applyLaunchRouteIfPresent() async {
        guard !appliedLaunchRoute else { return }
        appliedLaunchRoute = true
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-anishelf-screen"), idx + 1 < args.count else { return }
        let screen = args[idx + 1]
        let animeID: Int = {
            if let idIdx = args.firstIndex(of: "-anishelf-anime-id"),
               idIdx + 1 < args.count,
               let parsed = Int(args[idIdx + 1]) {
                return parsed
            }
            return 10337
        }()

        switch screen {
        case "catalog":
            selectedTab = .catalog
            iOSTab = .catalog
        case "library":
            if let anime = try? await AnimeAPI.shared.detail(id: animeID) {
                if !library.isSubscribed(anime.id) {
                    library.subscribe(anime)
                }
                if let first = anime.sortedEpisodes.first {
                    let duration = Double(first.safeDuration ?? 1420)
                    library.record(episodeID: first.id, seconds: duration * 0.42, duration: duration, completed: false)
                }
            }
            selectedTab = .library
            iOSTab = .library
        case "settings":
            selectedTab = .settings
            iOSTab = .settings
        case "detail":
            selectedTab = .catalog
            iOSTab = .catalog
            catalogPath = NavigationPath([animeID])
        case "downloads":
            if let anime = try? await AnimeAPI.shared.detail(id: animeID) {
                #if DEBUG
                if args.contains("-anishelf-demo-completed") {
                    downloads.seedDemoCompletedRecords(anime: anime, episodes: Array(anime.sortedEpisodes.prefix(3)))
                } else {
                    for ep in anime.sortedEpisodes.prefix(3) {
                        downloads.enqueue(anime: anime, episode: ep, automatic: false)
                    }
                }
                #else
                for ep in anime.sortedEpisodes.prefix(3) {
                    downloads.enqueue(anime: anime, episode: ep, automatic: false)
                }
                #endif
            }
            selectedTab = .downloads
            iOSTab = .downloads
        case "player":
            if var anime = try? await AnimeAPI.shared.detail(id: animeID) {
                if let shikiID = anime.shikimori?.id {
                    let kodikDubs = await KodikService.shared.fetchDubTracks(shikimoriID: shikiID)
                    if !kodikDubs.isEmpty {
                        let baseTrack = DubTrack(id: "aniliberty-default", title: "AniLibria", source: "AniLiberty", episodes: anime.sortedEpisodes)
                        anime.dubs = [baseTrack] + kodikDubs
                    }
                }
                if let dubIdx = args.firstIndex(of: "-anishelf-select-dub"), dubIdx + 1 < args.count {
                    let targetDub = args[dubIdx + 1]
                    if let matched = anime.availableDubs.first(where: { $0.title.localizedCaseInsensitiveContains(targetDub) }) {
                        library.setPreferredDub(matched.id, for: anime.id)
                    }
                }
                if let first = library.resolvedDub(for: anime).sortedEpisodes.first {
                    playbackSession.play(PlaybackSelection(anime: anime, episode: first))
                }
            }
        case "demo-tour":
            selectedTab = .catalog
            iOSTab = .catalog
            try? await Task.sleep(for: .seconds(3.0))
            catalogPath = NavigationPath([animeID])
            try? await Task.sleep(for: .seconds(3.5))
            if let anime = try? await AnimeAPI.shared.detail(id: animeID),
               let first = anime.sortedEpisodes.first {
                playbackSession.play(PlaybackSelection(anime: anime, episode: first))
                try? await Task.sleep(for: .seconds(4.5))
                NotificationCenter.default.post(name: .aniShelfDemoGestures, object: nil)
            }
        default:
            break
        }
    }
}

extension Notification.Name {
    static let aniShelfDemoGestures = Notification.Name("AniShelfDemoGestures")
}

private struct ActiveMiniPlayerBar: View {
    @ObservedObject var playback: PlaybackController
    let onExpand: () -> Void
    let onClose: () -> Void

    private var fraction: Double {
        guard playback.duration > 0 else { return 0 }
        return min(1, max(0, playback.time / playback.duration))
    }

    var body: some View {
        HStack(spacing: 10) {
            // Poster thumbnail with live status indicator; video layer stays mounted in persistent PlayerView.
            ZStack(alignment: .bottomTrailing) {
                PosterView(url: playback.anime.posterURL)
                if playback.isPiPActive || playback.isPlaying {
                    Image(systemName: playback.isPiPActive ? "pip.fill" : "waveform")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(3)
                        .background(Color.black.opacity(0.65), in: Circle())
                        .padding(2)
                }
            }
            .frame(width: 56, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(playback.anime.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(playback.episode.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                ProgressView(value: fraction)
                    .tint(ShelfStyle.accent)
            }

            Spacer(minLength: 4)

            Button {
                ShelfHaptics.impact(.light)
                playback.togglePlayPause()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.isPlaying ? "Пауза" : "Воспроизвести")

            if playback.isPiPSupported {
                Button {
                    ShelfHaptics.impact(.light)
                    playback.togglePictureInPicture()
                } label: {
                    Image(systemName: playback.isPiPActive ? "pip.exit" : "pip.enter")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(playback.isPiPActive ? ShelfStyle.accent : .white)
                        .frame(width: 28, height: 30)
                }
                .buttonStyle(.plain)
                .disabled(!playback.isPiPPossible && !playback.isPiPActive)
                .accessibilityLabel("Картинка в картинке")
            }

            Button {
                ShelfHaptics.impact(.light)
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Закрыть плеер")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture {
            ShelfHaptics.impact(.light)
            onExpand()
        }
    }
}

private struct ContinueWatchingAccessory: View {
    let selection: PlaybackSelection
    let progress: PlaybackProgress
    let onTap: () -> Void

    private var fraction: Double {
        guard progress.duration > 0 else { return 0 }
        return min(1, max(0, progress.seconds / progress.duration))
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                PosterView(url: selection.anime.posterURL)
                    .frame(width: 28, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(selection.anime.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(selection.episode.title)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("· \(Int(fraction * 100))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(ShelfStyle.accent)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ShelfStyle.accent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Продолжить просмотр: \(selection.anime.title), \(selection.episode.title)")
    }
}

struct PosterView: View {
    let url: URL?
    var maxPixelSize: CGFloat = 480
    @State private var image: PlatformImage?

    init(url: URL?, maxPixelSize: CGFloat = 480) {
        self.url = url
        self.maxPixelSize = maxPixelSize
        if let url {
            _image = State(initialValue: ImageLoader.shared.cachedImageSync(for: url, maxPixelSize: maxPixelSize))
        } else {
            _image = State(initialValue: nil)
        }
    }

    var body: some View {
        Rectangle()
            .fill(ShelfStyle.card)
            .overlay {
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "play.rectangle.fill")
                        .font(.title3)
                        .foregroundStyle(ShelfStyle.accent.opacity(0.45))
                }
            }
            .clipped()
            .task(id: url) {
                guard let url else {
                    image = nil
                    return
                }
                if let cached = ImageLoader.shared.cachedImageSync(for: url, maxPixelSize: maxPixelSize) {
                    if image == nil {
                        image = cached
                    }
                    return
                }
                let loaded = await ImageLoader.shared.load(url: url, maxPixelSize: maxPixelSize)
                if !Task.isCancelled {
                    image = loaded
                }
            }
            .accessibilityHidden(true)
    }
}

private struct AnimeCardRatingBadge: View {
    let anime: Anime
    @EnvironmentObject private var ratings: RatingsStore

    var body: some View {
        Group {
            if let avg = ratings.summaries[anime.id]?.formattedAverage {
                HStack(spacing: 3) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.yellow)
                    Text(avg)
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.62), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                .padding(8)
            }
        }
        .onAppear {
            ratings.loadIfNeeded(for: anime)
        }
    }
}

struct AnimeCard: View {
    let anime: Anime
    var scheduleBadge: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PosterView(url: anime.posterURL, maxPixelSize: 420)
                .aspectRatio(0.69, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.45)],
                        startPoint: .center,
                        endPoint: .bottom
                    )
                    .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                )
                .overlay(alignment: .topLeading) {
                    if anime.isOngoing == true {
                        Text(L10n.t("ОНГОИНГ", "ONGOING"))
                            .font(.system(size: 9, weight: .heavy, design: .rounded))
                            .tracking(0.8)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(ShelfStyle.accent.opacity(0.85), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5))
                            .padding(9)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    AnimeCardRatingBadge(anime: anime)
                }
                .overlay(alignment: .bottomTrailing) {
                    if let year = anime.year {
                        Text(String(year))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                            .padding(8)
                    }
                }
            Text(anime.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .frame(height: 38, alignment: .topLeading)

            if let scheduleBadge, !scheduleBadge.isEmpty {
                Label(scheduleBadge, systemImage: "calendar.badge.clock")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(ShelfStyle.accent)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(ShelfStyle.accent.opacity(0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(ShelfStyle.accent.opacity(0.3), lineWidth: 0.5))
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct ShelfErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.title2)
                .foregroundStyle(ShelfStyle.accent)
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button(L10n.t("Попробовать снова", "Try Again"), action: retry)
                .shelfGlassButton()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .shelfGlass(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

extension View {
    @ViewBuilder
    func playerPresentation(selection: Binding<PlaybackSelection?>) -> some View {
        self.onChange(of: selection.wrappedValue?.id) { _, _ in
            if let chosen = selection.wrappedValue {
                PlaybackSession.shared.play(chosen)
                selection.wrappedValue = nil
            }
        }
    }

    func animeCardContextMenu(for anime: Anime) -> some View {
        modifier(AnimeCardContextMenuModifier(anime: anime))
    }
}

private struct AnimeCardContextMenuModifier: ViewModifier {
    let anime: Anime

    func body(content: Content) -> some View {
        content.contextMenu {
            AnimeActionsMenuContent(anime: anime)
        }
    }
}

struct AnimeActionsMenuContent: View {
    let anime: Anime
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    private var resolvedAnime: Anime {
        library.subscriptions.first(where: { $0.id == anime.id })?.anime ?? anime
    }

    private var hasDownloads: Bool {
        downloads.records.contains(where: { $0.anime.id == anime.id })
    }

    private var isSubscribed: Bool {
        library.isSubscribed(anime.id)
    }

    private var isMuted: Bool {
        library.isNotificationsMuted(for: anime.id)
    }

    private var nextEpisodePreview: Episode? {
        let remaining = DownloadPlanner.remainingEpisodesInOrder(
            anime: resolvedAnime,
            progress: library.progress,
            preferredDubID: library.preferredDubByAnime[anime.id]
        )
        return remaining.first ?? library.resolvedDub(for: resolvedAnime).sortedEpisodes.first
    }

    var body: some View {
        Button {
            ShelfHaptics.impact(.light)
            Task { await playNextEpisode() }
        } label: {
            if let next = nextEpisodePreview {
                let ord = Episode.formatOrdinal(next.ordinal)
                Label(
                    L10n.t("Смотреть: Серия \(ord)", "Play: Episode \(ord)"),
                    systemImage: "play.fill"
                )
            } else {
                Label(L10n.t("Продолжить просмотр", "Continue Watching"), systemImage: "play.fill")
            }
        }

        Divider()

        Button {
            ShelfHaptics.impact(.medium)
            Task { await downloadRemaining(all: true) }
        } label: {
            Label(
                L10n.t("Скачать все оставшиеся серии", "Download All Remaining Episodes"),
                systemImage: "arrow.down.circle.fill"
            )
        }

        Button {
            ShelfHaptics.impact(.light)
            Task { await downloadRemaining(all: false) }
        } label: {
            Label(
                L10n.t("Скачать следующую серию", "Download Next Episode"),
                systemImage: "arrow.down.circle"
            )
        }

        Divider()

        if isSubscribed {
            Button {
                ShelfHaptics.impact(.light)
                library.toggleNotificationsMuted(for: anime.id)
            } label: {
                Label(
                    isMuted
                        ? L10n.t("Включить уведомления", "Enable Notifications")
                        : L10n.t("Отключить уведомления", "Mute Notifications"),
                    systemImage: isMuted ? "bell.fill" : "bell.slash"
                )
            }

            Button(role: .destructive) {
                ShelfHaptics.impact(.light)
                library.unsubscribe(anime.id)
                downloads.cancelAutomatic(animeID: anime.id)
            } label: {
                Label(L10n.t("Убрать с полки", "Remove from Shelf"), systemImage: "minus.circle")
            }
        } else {
            Button {
                ShelfHaptics.success()
                Task { await addToShelf() }
            } label: {
                Label(L10n.t("Добавить на полку", "Add to Shelf"), systemImage: "plus.circle")
            }
        }

        if hasDownloads || library.isDownloadProtected(animeID: anime.id) {
            let isProtected = library.isDownloadProtected(animeID: anime.id)
            Divider()
            Button {
                ShelfHaptics.impact(.light)
                library.toggleDownloadProtection(animeID: anime.id)
            } label: {
                Label(
                    isProtected
                        ? L10n.t("Снять защиту загрузок", "Disable Download Protection")
                        : L10n.t("Защитить загрузки", "Protect Downloads"),
                    systemImage: isProtected ? "lock.shield.fill" : "lock.shield"
                )
            }
            if hasDownloads && !isProtected {
                Button(role: .destructive) {
                    ShelfHaptics.impact(.medium)
                    downloads.removeAll(forAnimeID: anime.id)
                } label: {
                    Label(L10n.t("Удалить загрузки", "Remove Offline Downloads"), systemImage: "trash")
                }
            }
        }
    }

    @MainActor
    private func loadFullAnimeIfNeeded() async -> Anime {
        let local = resolvedAnime
        if !library.resolvedDub(for: local).sortedEpisodes.isEmpty {
            return local
        }
        if let fetched = try? await AnimeAPI.shared.detail(id: anime.id) {
            return fetched
        }
        return local
    }

    @MainActor
    private func playNextEpisode() async {
        let full = await loadFullAnimeIfNeeded()
        let remaining = DownloadPlanner.remainingEpisodesInOrder(
            anime: full,
            progress: library.progress,
            preferredDubID: library.preferredDubByAnime[full.id]
        )
        let target = remaining.first ?? library.resolvedDub(for: full).sortedEpisodes.first
        guard let target else { return }
        PlaybackSession.shared.play(PlaybackSelection(anime: full, episode: target))
    }

    @MainActor
    private func downloadRemaining(all: Bool) async {
        let full = await loadFullAnimeIfNeeded()
        let alreadyDownloaded = Set(
            downloads.records
                .filter { $0.anime.id == full.id && ($0.status == .completed || $0.status == .downloading || $0.status == .queued) }
                .map(\.id)
        )
        let remaining = DownloadPlanner.remainingEpisodesInOrder(
            anime: full,
            progress: library.progress,
            preferredDubID: library.preferredDubByAnime[full.id],
            alreadyDownloadedIDs: alreadyDownloaded
        )
        guard !remaining.isEmpty else { return }
        let batch = all ? remaining : [remaining[0]]
        downloads.enqueueBatch(anime: full, episodes: batch, automatic: false)
    }

    @MainActor
    private func addToShelf() async {
        let full = await loadFullAnimeIfNeeded()
        library.subscribe(full)
    }
}
