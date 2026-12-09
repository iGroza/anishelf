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

    private func primaryEpisode(for anime: Anime) -> Episode? {
        let sorted = anime.sortedEpisodes
        if let inProgress = sorted.first(where: {
            if let prog = library.progressFor($0), !prog.completed, prog.seconds > 0 { return true }
            return false
        }) {
            return inProgress
        }
        if let nextUnwatched = sorted.first(where: { library.progressFor($0)?.completed != true }) {
            return nextUnwatched
        }
        return sorted.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let anime {
                    heroHeader(anime)

                    VStack(alignment: .leading, spacing: 22) {
                        if let error {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "wifi.slash")
                                    .foregroundStyle(ShelfStyle.accent)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("Сохранённая версия").font(.subheadline.weight(.semibold))
                                    Text(error).font(.caption).foregroundStyle(.secondary)
                                    Button("Обновить") { Task { await load() } }
                                        .shelfGlassButton()
                                }
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .shelfGlass(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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
                                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                        expandedDescription.toggle()
                                    }
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ShelfStyle.accent)
                            }
                        }

                        episodes(anime)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 28)
                } else if let error {
                    ShelfErrorView(message: error) { Task { await load() } }
                        .padding(20)
                } else {
                    ProgressView("Загружаем тайтл…")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 120)
                }
            }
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

    private func heroHeader(_ anime: Anime) -> some View {
        ZStack(alignment: .bottomLeading) {
            // Full-bleed blurred poster backdrop with Liquid Glass background extension.
            PosterView(url: anime.posterURL)
                .frame(maxWidth: .infinity)
                .frame(height: 360)
                .blur(radius: 26)
                .saturation(1.2)
                .overlay {
                    LinearGradient(
                        colors: [
                            ShelfStyle.background.opacity(0.28),
                            ShelfStyle.background.opacity(0.68),
                            ShelfStyle.background
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .clipped()
                .shelfBackgroundExtension()

            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .bottom, spacing: 18) {
                    PosterView(url: anime.posterURL)
                        .frame(width: 122, height: 176)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.45), radius: 18, y: 10)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(anime.isOngoing == true ? "ОНГОИНГ" : "РЕЛИЗ")
                            .font(.caption2.weight(.heavy))
                            .tracking(1.3)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .shelfGlass(.tinted(ShelfStyle.accent), in: Capsule())

                        Text(anime.title)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)

                        if let english = anime.name.english, !english.isEmpty {
                            Text(english)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.72))
                                .lineLimit(2)
                        }

                        HStack(spacing: 8) {
                            if let year = anime.year {
                                Text(String(year))
                            }
                            Text("·")
                            Text("Серий: \(anime.sortedEpisodes.count)")
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.78))
                    }
                }

                if let genres = anime.genres, !genres.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        ShelfGlassContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                ForEach(genres.prefix(6)) { genre in
                                    Text(genre.name)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.white.opacity(0.9))
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .shelfGlass(.clear, in: Capsule())
                                }
                            }
                        }
                    }
                }

                ShelfGlassContainer(spacing: 12) {
                    HStack(spacing: 12) {
                        if let episode = primaryEpisode(for: anime) {
                            let isResuming = (library.progressFor(episode)?.seconds ?? 0) > 0
                                && library.progressFor(episode)?.completed != true
                            Button {
                                ShelfHaptics.impact(.medium)
                                selection = PlaybackSelection(anime: anime, episode: episode)
                            } label: {
                                Label(isResuming ? "Продолжить" : "Смотреть", systemImage: "play.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .shelfGlassButton(prominent: true)
                            .tint(ShelfStyle.accent)
                            .foregroundStyle(ShelfStyle.background)
                        }

                        Button {
                            ShelfHaptics.success()
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                                if library.isSubscribed(anime.id) {
                                    library.unsubscribe(anime.id)
                                    downloads.cancelAutomatic(animeID: anime.id)
                                } else {
                                    library.subscribe(anime)
                                    Task { await downloads.reconcile() }
                                }
                            }
                        } label: {
                            Label(
                                library.isSubscribed(anime.id) ? "На полке" : "На полку",
                                systemImage: library.isSubscribed(anime.id) ? "checkmark" : "plus"
                            )
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                        .shelfGlassButton()
                        .tint(library.isSubscribed(anime.id) ? ShelfStyle.accent : .white)
                    }
                }

                Text("На полке следующие серии (до \(library.preferences.lookAhead)) загружаются заранее — включая новые.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 8)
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
                LazyVStack(spacing: 10) {
                    ForEach(anime.sortedEpisodes) { episode in
                        EpisodeListRow(anime: anime, episode: episode) {
                            ShelfHaptics.impact(.light)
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

                        HStack(spacing: 8) {
                            if progress?.completed == true {
                                Text("Просмотрено")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                            } else if let progress, progress.duration > 0, progress.seconds > 0 {
                                ProgressView(value: min(1, max(0, progress.seconds / progress.duration)))
                                    .tint(ShelfStyle.accent)
                                    .frame(maxWidth: 140)
                            } else if !playable {
                                Text("Видео пока недоступно")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            if let record {
                                Text(downloadLabel(for: record))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(record.status == .failed ? Color.orange : .white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .shelfGlass(
                                        record.status == .completed
                                            ? .tinted(ShelfStyle.accent)
                                            : (record.status == .failed ? .tinted(.orange) : .clear),
                                        in: Capsule()
                                    )
                            }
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
                            ShelfHaptics.impact(.light)
                            downloads.retry(record)
                        }
                    }
                    Button("Удалить загрузку", systemImage: "trash", role: .destructive) {
                        ShelfHaptics.impact(.light)
                        downloads.remove(record)
                    }
                } else {
                    Button("Скачать", systemImage: "arrow.down.circle") {
                        ShelfHaptics.impact(.medium)
                        downloads.enqueue(anime: anime, episode: episode)
                    }
                    .disabled(episode.streamURL(quality: library.preferences.quality) == nil)
                }
                if progress?.completed == true {
                    Button("Снять отметку просмотра", systemImage: "circle") {
                        ShelfHaptics.impact(.light)
                        library.markUnwatched(episode)
                    }
                } else {
                    Button("Отметить просмотренным", systemImage: "checkmark.circle") {
                        ShelfHaptics.success()
                        library.markWatched(episode)
                        Task { await downloads.reconcile() }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .shelfGlass(.interactive(nil), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Действия: \(episode.title)")
        }
        .padding(13)
        .background(ShelfStyle.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.75)
        )
    }

    private func downloadLabel(for record: DownloadRecord) -> String {
        switch record.status {
        case .completed: return "Скачано"
        case .failed: return "Ошибка"
        case .queued: return "В очереди"
        case .downloading: return "\(Int(min(1, max(0, record.progress)) * 100))%"
        }
    }
}
