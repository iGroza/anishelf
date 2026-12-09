import SwiftUI

enum ShelfStyle {
    static let background = Color(red: 0.035, green: 0.055, blue: 0.095)
    static let card = Color(red: 0.075, green: 0.105, blue: 0.16)
    static let elevated = Color(red: 0.10, green: 0.14, blue: 0.21)
    static let accent = Color(red: 0.25, green: 0.88, blue: 0.76)
}

enum ShelfTab: String, CaseIterable, Identifiable {
    case catalog
    case library
    case downloads
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .catalog: return "Каталог"
        case .library: return "Моя полка"
        case .downloads: return "Загрузки"
        case .settings: return "Настройки"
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
    @EnvironmentObject private var downloads: DownloadManager
    @State private var selectedTab: ShelfTab? = .catalog

    private var activeDownloadsCount: Int {
        downloads.records.filter { $0.status == .queued || $0.status == .downloading }.count
    }

    var body: some View {
        #if os(macOS)
        NavigationSplitView {
            List(ShelfTab.allCases, selection: $selectedTab) { tab in
                HStack {
                    Label(tab.title, systemImage: tab.systemImage)
                    if tab == .downloads && activeDownloadsCount > 0 {
                        Spacer()
                        Text("\(activeDownloadsCount)")
                            .font(.caption2.bold())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(ShelfStyle.accent, in: Capsule())
                            .foregroundStyle(ShelfStyle.background)
                    }
                }
                .tag(tab)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 260)
            .navigationTitle("AniShelf")
        } detail: {
            NavigationStack {
                switch selectedTab ?? .catalog {
                case .catalog: CatalogView()
                case .library: LibraryView()
                case .downloads: DownloadsView()
                case .settings: SettingsView()
                }
            }
        }
        .tint(ShelfStyle.accent)
        .preferredColorScheme(.dark)
        #else
        TabView {
            NavigationStack { CatalogView() }
                .tabItem { Label("Каталог", systemImage: "square.grid.2x2") }
            NavigationStack { LibraryView() }
                .tabItem { Label("Моя полка", systemImage: "books.vertical") }
            NavigationStack { DownloadsView() }
                .tabItem { Label("Загрузки", systemImage: "arrow.down.circle") }
                .badge(activeDownloadsCount)
            NavigationStack { SettingsView() }
                .tabItem { Label("Настройки", systemImage: "slider.horizontal.3") }
        }
        .tint(ShelfStyle.accent)
        .preferredColorScheme(.dark)
        #endif
    }
}

struct PosterView: View {
    let url: URL?
    @State private var image: PlatformImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                ShelfStyle.card
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "play.rectangle.fill")
                        .font(.title)
                        .foregroundStyle(ShelfStyle.accent.opacity(0.45))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            if let cached = await ImageLoader.shared.cachedImage(for: url) {
                image = cached
                return
            }
            let loaded = await ImageLoader.shared.load(url: url)
            if !Task.isCancelled {
                image = loaded
            }
        }
        .accessibilityHidden(true)
    }
}

struct AnimeCard: View {
    let anime: Anime

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PosterView(url: anime.posterURL)
                .aspectRatio(0.69, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 15))
                .overlay(alignment: .topLeading) {
                    if anime.isOngoing == true {
                        Text("ОНГОИНГ")
                            .font(.system(size: 9, weight: .heavy, design: .rounded))
                            .tracking(0.8)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(ShelfStyle.accent, in: Capsule())
                            .foregroundStyle(ShelfStyle.background)
                            .padding(9)
                    }
                }
            Text(anime.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .frame(height: 40, alignment: .topLeading)
            if let year = anime.year {
                Text(String(year))
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.title2)
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
            Button("Попробовать снова", action: retry)
                .buttonStyle(.bordered)
        }
        .foregroundStyle(.secondary)
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(ShelfStyle.card, in: RoundedRectangle(cornerRadius: 18))
    }
}

extension View {
    func shelfBackground() -> some View {
        self.background(ShelfStyle.background.ignoresSafeArea())
    }

    @ViewBuilder
    func playerPresentation(selection: Binding<PlaybackSelection?>) -> some View {
        #if os(iOS)
        self.fullScreenCover(item: selection) { PlayerView(selection: $0) }
        #else
        self.sheet(item: selection) {
            PlayerView(selection: $0)
                .frame(minWidth: 900, idealWidth: 1080, minHeight: 560, idealHeight: 680)
        }
        #endif
    }
}
