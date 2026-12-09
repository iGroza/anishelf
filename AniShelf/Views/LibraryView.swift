import SwiftUI

struct LibraryView: View {
    enum ShelfSection: String, CaseIterable, Identifiable {
        case titles
        case schedule
        var id: String { rawValue }
        var title: String {
            switch self {
            case .titles: return L10n.t("Мои тайтлы", "My Shelf")
            case .schedule: return L10n.t("Расписание", "Schedule")
            }
        }
    }

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @State private var selection: PlaybackSelection?
    @State private var section: ShelfSection = .titles
    @State private var airingByMalID: [Int: NextAiringInfo] = [:]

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

    private var ongoingMalIDs: [Int] {
        library.subscriptions
            .filter { $0.anime.isOngoing == true }
            .compactMap { $0.anime.effectiveMalID }
            .sorted()
    }

    private func releaseEntry(for anime: Anime) -> ShelfReleaseEntry? {
        let airing = anime.effectiveMalID.flatMap { airingByMalID[$0] }
        return ReleaseCountdownFormatter.entry(for: anime, airing: airing)
    }

    private struct GroupedSchedule: Identifiable {
        let group: ShelfScheduleGroup
        let items: [(subscription: Subscription, entry: ShelfReleaseEntry)]
        var id: ShelfScheduleGroup { group }
    }

    private var groupedSchedule: [GroupedSchedule] {
        var buckets: [ShelfScheduleGroup: [(Subscription, ShelfReleaseEntry)]] = [:]
        for sub in library.subscriptions {
            guard let entry = releaseEntry(for: sub.anime) else { continue }
            buckets[entry.group, default: []].append((sub, entry))
        }
        return buckets.keys.sorted().map { group in
            let sortedItems = (buckets[group] ?? []).sorted { lhs, rhs in
                switch (lhs.1.airingDate, rhs.1.airingDate) {
                case let (l?, r?): return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhs.0.anime.title < rhs.0.anime.title
                }
            }
            return GroupedSchedule(group: group, items: sortedItems)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !library.subscriptions.isEmpty {
                    Picker(L10n.t("Раздел полки", "Shelf Section"), selection: $section) {
                        ForEach(ShelfSection.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.top, 4)
                }

                if section == .schedule {
                    scheduleContent
                } else {
                    titlesContent
                }

                if let lastChecked = library.lastChecked {
                    Text(L10n.t(
                        "Обновлено \(lastChecked.formatted(date: .abbreviated, time: .shortened))",
                        "Updated \(lastChecked.formatted(date: .abbreviated, time: .shortened))"
                    ))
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
        .navigationTitle(L10n.t("Моя полка", "My Shelf"))
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .topBarTrailing) { refreshButton }
            #else
            ToolbarItem(placement: .automatic) { refreshButton }
            #endif
        }
        .refreshable { await refresh() }
        .task(id: ongoingMalIDs) {
            await loadAiringSchedule(forceRefresh: false)
        }
        .playerPresentation(selection: $selection)
    }

    @ViewBuilder
    private var titlesContent: some View {
        if !continued.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.t("Продолжить просмотр", "Continue Watching"))
                    .font(.title3.bold())
                ForEach(Array(continued.prefix(8))) { item in
                    continueRow(item)
                }
            }
        }

        HStack(alignment: .center) {
            Text(L10n.t("Мои тайтлы", "My Titles")).font(.title3.bold())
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
                L10n.t("Полка ждёт тайтлов", "Your Shelf is Empty"),
                systemImage: "books.vertical",
                description: Text(L10n.t(
                    "Откройте аниме в каталоге и добавьте его на полку — следующие серии будут скачиваться автоматически.",
                    "Open an anime in the catalog and add it to your shelf — upcoming episodes will download automatically."
                ))
            )
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(library.subscriptions) { subscription in
                    let badge = releaseEntry(for: subscription.anime)?.badgeText
                    NavigationLink { DetailView(animeID: subscription.id) } label: {
                        AnimeCard(anime: subscription.anime, scheduleBadge: badge)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(L10n.t("Убрать с полки", "Remove from Shelf"), systemImage: "minus.circle", role: .destructive) {
                            ShelfHaptics.impact(.light)
                            library.unsubscribe(subscription.id)
                            downloads.cancelAutomatic(animeID: subscription.id)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var scheduleContent: some View {
        if groupedSchedule.isEmpty {
            ContentUnavailableView(
                L10n.t("Нет активных онгоингов", "No Active Ongoing Shows"),
                systemImage: "calendar.badge.clock",
                description: Text(L10n.t(
                    "Добавьте выходящие аниме на полку — здесь автоматически появится расписание и обратный отсчёт до новых серий.",
                    "Add ongoing anime to your shelf to see their airing schedule and episode countdowns here."
                ))
            )
        } else {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(groupedSchedule) { bucket in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(bucket.group.title)
                                .font(.headline)
                            Spacer()
                            Text("\(bucket.items.count)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        ForEach(bucket.items, id: \.subscription.id) { item in
                            NavigationLink { DetailView(animeID: item.subscription.id) } label: {
                                scheduleRow(anime: item.subscription.anime, entry: item.entry)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func scheduleRow(anime: Anime, entry: ShelfReleaseEntry) -> some View {
        HStack(spacing: 12) {
            PosterView(url: anime.posterURL)
                .frame(width: 48, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
                )

            VStack(alignment: .leading, spacing: 5) {
                Text(anime.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Text(entry.detailLine)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ShelfStyle.accent)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if let timeLabel = entry.timeLabel {
                Text(timeLabel)
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .shelfGlass(.tinted(ShelfStyle.accent), in: Capsule())
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(ShelfStyle.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
        )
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

    private func loadAiringSchedule(forceRefresh: Bool) async {
        let cached = await AiringScheduleService.shared.cachedEntries()
        if !cached.isEmpty {
            airingByMalID = cached
        }
        let ids = ongoingMalIDs
        guard !ids.isEmpty else { return }
        let fetched = await AiringScheduleService.shared.fetchNextAiring(malIDs: ids, forceRefresh: forceRefresh)
        if !fetched.isEmpty {
            airingByMalID = fetched
        }
    }

    private func refresh() async {
        await library.refreshSubscriptions()
        await downloads.reconcile()
        await loadAiringSchedule(forceRefresh: true)
    }
}
