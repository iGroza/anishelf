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
            anime.sortedEpisodes.compactMap { episode -> PlaybackSelection? in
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
            VStack(alignment: .leading, spacing: 25) {
                if !continued.isEmpty {
                    VStack(alignment: .leading, spacing: 13) {
                        Text("Продолжить просмотр").font(.title3.bold())
                        ForEach(Array(continued.prefix(8))) { item in
                            Button { selection = item } label: {
                                HStack(spacing: 13) {
                                    PosterView(url: item.anime.posterURL)
                                        .frame(width: 52, height: 74)
                                        .clipShape(RoundedRectangle(cornerRadius: 9))
                                    VStack(alignment: .leading, spacing: 7) {
                                        Text(item.anime.title)
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(1)
                                        Text(item.episode.title)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if let progress = library.progressFor(item.episode), progress.duration > 0 {
                                            ProgressView(value: min(1, max(0, progress.seconds / progress.duration)))
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "play.fill")
                                        .foregroundStyle(ShelfStyle.accent)
                                }
                                .padding(12)
                                .background(ShelfStyle.card, in: RoundedRectangle(cornerRadius: 14))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack {
                    Text("Мои тайтлы").font(.title3.bold())
                    Spacer()
                    Text("\(library.subscriptions.count)")
                        .foregroundStyle(.secondary)
                }

                if library.subscriptions.isEmpty {
                    ContentUnavailableView(
                        "Полка ждёт историй",
                        systemImage: "books.vertical",
                        description: Text("Откройте тайтл в каталоге и добавьте его на полку. Следующие серии будут скачиваться автоматически.")
                    )
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145, maximum: 220), spacing: 16)], spacing: 22) {
                        ForEach(library.subscriptions) { subscription in
                            NavigationLink { DetailView(animeID: subscription.id) } label: {
                                AnimeCard(anime: subscription.anime)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Убрать с полки", systemImage: "minus.circle", role: .destructive) {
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

    private var refreshButton: some View {
        Button { Task { await refresh() } } label: {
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
