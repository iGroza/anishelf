import SwiftUI

struct DetailView: View {
    let animeID: Int
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @State private var anime: Anime?
    @State private var loading = false
    @State private var error: String?
    @State private var selection: PlaybackSelection?
    @State private var expandedDescription = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let anime {
                    header(anime)
                    if let error {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "wifi.slash")
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Сохранённая версия").font(.subheadline.weight(.semibold))
                                Text(error).font(.caption)
                                Button("Обновить") { Task { await load() } }
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                    if let description = anime.description, !description.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("О тайтле").font(.headline)
                            Text(description)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineSpacing(4)
                                .lineLimit(expandedDescription ? nil : 5)
                            Button(expandedDescription ? "Свернуть" : "Читать дальше") {
                                expandedDescription.toggle()
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                    episodes(anime)
                } else if let error {
                    ShelfErrorView(message: error) { Task { await load() } }
                } else {
                    ProgressView("Загружаем тайтл…")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 100)
                }
            }
            .padding(20)
        }
        .shelfBackground()
        .navigationTitle(anime?.title ?? "Аниме")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await load() }
        .refreshable { await load() }
        .playerPresentation(selection: $selection)
        .alert(
            "Не удалось сохранить",
            isPresented: Binding(
                get: { library.errorMessage != nil },
                set: { if !$0 { library.errorMessage = nil } }
            )
        ) {
            Button("Понятно", role: .cancel) { library.errorMessage = nil }
        } message: {
            Text(library.errorMessage ?? "")
        }
    }

    private func header(_ anime: Anime) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 20) {
                PosterView(url: anime.posterURL)
                    .frame(width: 120, height: 174)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                VStack(alignment: .leading, spacing: 10) {
                    Text(anime.isOngoing == true ? "ВЫХОДИТ" : "АНИМЕ")
                        .font(.caption2.weight(.bold))
                        .tracking(1.5)
                        .foregroundStyle(ShelfStyle.accent)
                    Text(anime.title)
                        .font(.title3.weight(.bold))
                    if let english = anime.name.english, !english.isEmpty {
                        Text(english)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 12) {
                        if let year = anime.year {
                            Text(String(year))
                        }
                        Text("Серий: \(anime.sortedEpisodes.count)")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if let genres = anime.genres, !genres.isEmpty {
                        Text(genres.prefix(4).map(\.name).joined(separator: " · "))
                            .font(.caption2)
                            .foregroundStyle(ShelfStyle.accent.opacity(0.85))
                    }
                }
            }
            Button {
                if library.isSubscribed(anime.id) {
                    library.unsubscribe(anime.id)
                    downloads.cancelAutomatic(animeID: anime.id)
                } else {
                    library.subscribe(anime)
                    Task { await downloads.reconcile() }
                }
            } label: {
                Label(
                    library.isSubscribed(anime.id) ? "На моей полке" : "Добавить на полку",
                    systemImage: library.isSubscribed(anime.id) ? "checkmark" : "plus"
                )
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(ShelfStyle.background)

            Text("На полке следующие серии (до \(library.preferences.lookAhead)) загружаются заранее — включая новые.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func episodes(_ anime: Anime) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Серии").font(.title3.bold())
                Spacer()
                if loading { ProgressView().controlSize(.small) }
            }
            if anime.sortedEpisodes.isEmpty {
                ContentUnavailableView(
                    "Серий пока нет",
                    systemImage: "clock",
                    description: Text("Добавьте тайтл на полку, чтобы отслеживать новые серии.")
                )
            } else {
                LazyVStack(spacing: 9) {
                    ForEach(anime.sortedEpisodes) { episode in
                        EpisodeListRow(anime: anime, episode: episode) {
                            selection = PlaybackSelection(anime: anime, episode: episode)
                        }
                    }
                }
            }
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        if anime == nil {
            anime = library.subscriptions.first(where: { $0.id == animeID })?.anime
                ?? downloads.records.first(where: { $0.anime.id == animeID })?.anime
        }
        do {
            let result = try await AnimeAPI.shared.detail(id: animeID)
            try Task.checkCancellation()
            anime = result
            error = nil
            library.updateAnime(result)
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct EpisodeListRow: View {
    let anime: Anime
    let episode: Episode
    let play: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    private var record: DownloadRecord? { downloads.records.first { $0.id == episode.id } }
    private var progress: PlaybackProgress? { library.progressFor(episode) }
    private var playable: Bool {
        downloads.localURL(episodeID: episode.id) != nil
            || episode.streamURL(quality: library.preferences.quality) != nil
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) {
                HStack(spacing: 12) {
                    Image(systemName: progress?.completed == true ? "checkmark.circle.fill" : "play.circle.fill")
                        .font(.title2)
                        .foregroundStyle(ShelfStyle.accent)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(episode.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        if progress?.completed == true {
                            Text("Просмотрено")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if let progress, progress.duration > 0, progress.seconds > 0 {
                            ProgressView(value: min(1, max(0, progress.seconds / progress.duration)))
                                .tint(ShelfStyle.accent)
                        } else if !playable {
                            Text("Видео пока недоступно")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let record {
                            Text(downloadLabel(for: record))
                                .font(.caption2)
                                .foregroundStyle(record.status == .failed ? Color.orange : .secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!playable)

            Menu {
                if let record {
                    if record.status == .failed {
                        Button("Повторить загрузку", systemImage: "arrow.clockwise") {
                            downloads.retry(record)
                        }
                    }
                    Button("Удалить загрузку", systemImage: "trash", role: .destructive) {
                        downloads.remove(record)
                    }
                } else {
                    Button("Скачать", systemImage: "arrow.down.circle") {
                        downloads.enqueue(anime: anime, episode: episode)
                    }
                    .disabled(episode.streamURL(quality: library.preferences.quality) == nil)
                }
                if progress?.completed == true {
                    Button("Снять отметку просмотра", systemImage: "circle") {
                        library.markUnwatched(episode)
                    }
                } else {
                    Button("Отметить просмотренным", systemImage: "checkmark.circle") {
                        library.markWatched(episode)
                        Task { await downloads.reconcile() }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 36, height: 44)
            }
            .accessibilityLabel("Действия: \(episode.title)")
        }
        .padding(13)
        .background(ShelfStyle.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private func downloadLabel(for record: DownloadRecord) -> String {
        switch record.status {
        case .completed: return "Скачано"
        case .failed: return "Ошибка загрузки"
        case .queued: return "В очереди"
        case .downloading: return "Загрузка \(Int(min(1, max(0, record.progress)) * 100))%"
        }
    }
}
