import SwiftUI

struct DetailView: View {
    let animeID: Int
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var ratings: RatingsStore
    @State private var anime: Anime?
    @State private var loading = false
    @State private var loadingDubs = false
    @State private var dubsError: String?
    @State private var error: String?
    @State private var selection: PlaybackSelection?
    @State private var expandedDescription = false

    private func primaryEpisode(for anime: Anime) -> Episode? {
        let sorted = library.resolvedDub(for: anime).sortedEpisodes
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
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(anime?.title ?? "Аниме")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if let anime {
                ToolbarItem(placement: .automatic) {
                    Menu {
                        AnimeActionsMenuContent(anime: anime)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel(L10n.t("Действия с тайтлом", "Anime Actions"))
                }
            }
        }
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
                            Text(L10n.t(
                                "Серий: \(library.resolvedDub(for: anime).sortedEpisodes.count)",
                                "Episodes: \(library.resolvedDub(for: anime).sortedEpisodes.count)"
                            ))
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.78))

                        if let summary = ratings.summaries[anime.id], let avg = summary.formattedAverage {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    Image(systemName: "star.fill")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.yellow)
                                    Text(avg)
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .foregroundStyle(.white)
                                    Text("/ 10")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.6))
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .shelfGlass(.regular, in: Capsule())

                                if !summary.breakdownText.isEmpty {
                                    Text(summary.breakdownText)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.72))
                                        .lineLimit(2)
                                }
                            }
                        }
                    }
                }
                .onAppear {
                    ratings.loadIfNeeded(for: anime)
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
                                Label(
                                    isResuming ? L10n.t("Продолжить", "Continue") : L10n.t("Смотреть", "Watch"),
                                    systemImage: "play.fill"
                                )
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
                                library.isSubscribed(anime.id) ? L10n.t("На полке", "On Shelf") : L10n.t("На полку", "Add to Shelf"),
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

                Text(L10n.t(
                    "На полке следующие серии (до \(library.preferences.lookAhead)) загружаются заранее — включая новые.",
                    "On Shelf, upcoming episodes (up to \(library.preferences.lookAhead)) download ahead automatically."
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    let bookmarkCount = library.bookmarks(forAnimeID: anime.id).count
                    NavigationLink {
                        AnimeBookmarksView(anime: anime)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: bookmarkCount > 0 ? "bookmark.fill" : "bookmark")
                                .foregroundStyle(ShelfStyle.accent)
                            Text(L10n.t("Закладки", "Bookmarks"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer(minLength: 4)
                            if bookmarkCount > 0 {
                                Text("\(bookmarkCount)")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .shelfGlass(.tinted(ShelfStyle.accent), in: Capsule())
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .shelfGlass(.regular, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    let hasLocalDownloads = downloads.records.contains { $0.anime.id == anime.id }
                    if hasLocalDownloads || library.isDownloadProtected(animeID: anime.id) {
                        let isProtected = library.isDownloadProtected(animeID: anime.id)
                        Button {
                            ShelfHaptics.impact(.light)
                            library.toggleDownloadProtection(animeID: anime.id)
                        } label: {
                            Image(systemName: isProtected ? "lock.shield.fill" : "lock.shield")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(isProtected ? ShelfStyle.accent : .white.opacity(0.85))
                                .frame(width: 44, height: 44)
                                .shelfGlass(isProtected ? .tinted(ShelfStyle.accent) : .regular, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(isProtected
                              ? L10n.t("Загрузки защищены от удаления", "Downloads protected from deletion")
                              : L10n.t("Защитить загрузки от удаления", "Protect downloads from deletion"))
                        .accessibilityLabel(isProtected
                                            ? L10n.t("Снять защиту загрузок", "Disable Download Protection")
                                            : L10n.t("Защитить загрузки", "Protect Downloads"))
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 8)
        }
    }

    private var initialPickerQuery: String {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-anishelf-picker-query"), idx + 1 < args.count {
            return args[idx + 1]
        }
        return ""
    }

    private func episodes(_ anime: Anime) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if loadingDubs {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Ищем озвучки…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .shelfGlass(.clear, in: Capsule())
            } else if let dubsError, anime.availableDubs.count <= 1, anime.shikimori?.id != nil {
                Button {
                    ShelfHaptics.impact(.light)
                    Task { await loadKodikDubs(for: anime, forceRefresh: true) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text("Озвучки Kodik не загрузились · Повторить")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .shelfGlass(.clear, in: Capsule())
                }
                .buttonStyle(.plain)
                .help(dubsError)
            }

            EpisodePickerView(
                anime: anime,
                currentEpisodeID: nil,
                isSheetMode: false,
                initialQuery: initialPickerQuery
            ) { episode in
                selection = PlaybackSelection(anime: anime, episode: episode)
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
            let fetched = try await AnimeAPI.shared.detail(id: animeID)
            try Task.checkCancellation()
            let cachedExisting = anime ?? library.subscriptions.first(where: { $0.id == animeID })?.anime
            let merged = fetched.mergingDubs(from: cachedExisting)
            anime = merged
            error = nil
            library.updateAnime(merged)

            await loadKodikDubs(for: merged, forceRefresh: false)
            await enrichEpisodeMetadata()
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func enrichEpisodeMetadata() async {
        guard let current = anime, let malID = current.effectiveMalID else { return }
        let external = await EpisodeMetadataService.shared.fetchMetadata(malID: malID)
        guard !Task.isCancelled else { return }
        let latest = anime ?? current
        let enriched = MetadataMerger.enrich(anime: latest, external: external)
        anime = enriched
        library.updateAnime(enriched)
    }

    private func loadKodikDubs(for baseAnime: Anime, forceRefresh: Bool) async {
        guard let shikiID = baseAnime.shikimori?.id else { return }
        loadingDubs = true
        dubsError = nil
        defer { loadingDubs = false }

        do {
            let kodikDubs = try await KodikService.shared.fetchDubTracksThrowing(
                shikimoriID: shikiID,
                forceRefresh: forceRefresh
            )
            try Task.checkCancellation()
            if !kodikDubs.isEmpty {
                var updated = anime ?? baseAnime
                let baseTrack = DubTrack(
                    id: "aniliberty-default",
                    title: "AniLibria",
                    source: "AniLiberty",
                    episodes: updated.sortedEpisodes
                )
                updated.dubs = [baseTrack] + kodikDubs
                anime = updated
                library.updateAnime(updated)

                let args = ProcessInfo.processInfo.arguments
                if let idx = args.firstIndex(of: "-anishelf-select-dub"), idx + 1 < args.count {
                    let targetDub = args[idx + 1]
                    if let matched = updated.availableDubs.first(where: {
                        $0.title.localizedCaseInsensitiveContains(targetDub)
                    }) {
                        library.setPreferredDub(matched.id, for: updated.id)
                    }
                }
            }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled {
                dubsError = error.localizedDescription
            }
        }
    }
}
