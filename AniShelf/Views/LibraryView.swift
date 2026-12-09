import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @State private var selection: PlaybackSelection?

    private var continued: [PlaybackSelection] {
        var animeByID: [Int: Anime] = [:]
        for record in downloads.records { animeByID[record.anime.id] = record.anime }
        for subscription in library.subscriptions { animeByID[subscription.id] = subscription.anime }
        return animeByID.values.flatMap { anime in
            library.resolvedDub(for: anime).sortedEpisodes.compactMap { episode -> PlaybackSelection? in
                guard let progress = library.progressFor(episode),
                      !progress.completed,
                      progress.seconds > 0 else { return nil }
                return PlaybackSelection(anime: anime, episode: episode)
            }
        }.sorted {
            (library.progress[$0.episode.id]?.updatedAt ?? .distantPast)
                > (library.progress[$1.episode.id]?.updatedAt ?? .distantPast)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if !continued.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Продолжить просмотр")
                            .font(.title3.bold())
                        ForEach(Array(continued.prefix(8))) { item in
                            continueRow(item)
                        }
                    }
                }

                HStack(alignment: .center) {
                    Text("Мои тайтлы").font(.title3.bold())
                    Spacer()
                    Text("\(library.subscriptions.count)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .shelfGlass(.clear, in: Capsule())
                }

                if library.subscriptions.isEmpty {
                    ContentUnavailableView(
                        "Полка ждёт тайтлов",
                        systemImage: "books.vertical",
                        description: Text("Откройте аниме в каталоге и добавьте его на полку — следующие серии будут скачиваться автоматически.")
                    )
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16)], spacing: 20) {
                        ForEach(library.subscriptions) { subscription in
                            NavigationLink { DetailView(animeID: subscription.id) } label: {
                                AnimeCard(anime: subscription.anime)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Убрать с полки", systemImage: "minus.circle", role: .destructive) {
                                    ShelfHaptics.impact(.light)
                                    library.unsubscribe(subscription.id)
                                    downloads.cancelAutomatic(animeID: subscription.id)
                                }
                            }
                        }
                    }
                }

                if let lastChecked = library.lastChecked {
                    Text("Обновлено \(lastChecked.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let error = library.errorMessage {
                    ShelfErrorView(message: error) { Task { await refresh() } }
                }
            }
            .padding(20)
        }
        .shelfBackground()
        .navigationTitle("Моя полка")
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .topBarTrailing) { refreshButton }
            #else
            ToolbarItem(placement: .automatic) { refreshButton }
            #endif
        }
        .refreshable { await refresh() }
        .playerPresentation(selection: $selection)
    }

    private func continueRow(_ item: PlaybackSelection) -> some View {
        let progress = library.progressFor(item.episode)
        let fraction: Double = {
            guard let progress, progress.duration > 0 else { return 0 }
            return min(1, max(0, progress.seconds / progress.duration))
        }()

        return Button {
            ShelfHaptics.impact(.light)
            selection = item
        } label: {
            ZStack(alignment: .leading) {
                PosterView(url: item.anime.posterURL)
                    .frame(maxWidth: .infinity)
                    .frame(height: 100)
                    .blur(radius: 22)
                    .overlay(ShelfStyle.card.opacity(0.74))
                    .clipped()

                HStack(spacing: 14) {
                    PosterView(url: item.anime.posterURL)
                        .frame(width: 56, height: 80)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                        )

                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.anime.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        HStack(spacing: 8) {
                            Text(item.episode.title)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                                .lineLimit(2)
                            Text("\(Int(fraction * 100))%")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .shelfGlass(.tinted(ShelfStyle.accent), in: Capsule())
                        }
                        ProgressView(value: fraction)
                            .tint(ShelfStyle.accent)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "play.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .shelfGlass(.interactive(ShelfStyle.accent), in: Circle())
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Продолжить: \(item.anime.title), \(item.episode.title), \(Int(fraction * 100)) процентов")
    }

    private var refreshButton: some View {
        Button {
            ShelfHaptics.impact(.light)
            Task { await refresh() }
        } label: {
            if library.isRefreshing {
                ProgressView()
            } else {
                Image(systemName: "arrow.clockwise")
            }
        }
        .disabled(library.isRefreshing)
        .accessibilityLabel("Проверить новые серии")
    }

    private func refresh() async {
        await library.refreshSubscriptions()
        await downloads.reconcile()
    }
}
