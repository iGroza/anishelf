import SwiftUI

enum ShelfStyle {
    static let background = Color(red: 0.035, green: 0.055, blue: 0.095)
    static let card = Color(red: 0.075, green: 0.105, blue: 0.16)
    static let accent = Color(red: 0.25, green: 0.88, blue: 0.76)
}

struct RootView: View {
    var body: some View {
        TabView {
            NavigationStack { CatalogView() }
                .tabItem { Label("Каталог", systemImage: "square.grid.2x2") }
            NavigationStack { LibraryView() }
                .tabItem { Label("Моя полка", systemImage: "books.vertical") }
            NavigationStack { DownloadsView() }
                .tabItem { Label("Загрузки", systemImage: "arrow.down.circle") }
            NavigationStack { SettingsView() }
                .tabItem { Label("Настройки", systemImage: "slider.horizontal.3") }
        }
        .tint(ShelfStyle.accent)
        .preferredColorScheme(.dark)
    }
}

struct PosterView: View {
    let url: URL?

    var body: some View {
        GeometryReader { geometry in
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    ZStack {
                        ShelfStyle.card
                        Image(systemName: "play.rectangle.fill")
                            .font(.title)
                            .foregroundStyle(ShelfStyle.accent.opacity(0.5))
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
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
                            .padding(.horizontal, 8).padding(.vertical, 5)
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
                Text(String(year)).font(.caption).foregroundStyle(.secondary)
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
            Image(systemName: "wifi.exclamationmark").font(.title2)
            Text(message).font(.subheadline).multilineTextAlignment(.center)
            Button("Попробовать снова", action: retry).buttonStyle(.bordered)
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
}
