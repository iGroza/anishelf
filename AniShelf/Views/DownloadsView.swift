import SwiftUI

struct DownloadsView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @State private var selection: PlaybackSelection?
    @State private var confirmDeleteAll = false
    @State private var animePendingDelete: Anime?
    @State private var protectedKeptNotice: String?

    private var grouped: [(anime: Anime, records: [DownloadRecord])] {
        Dictionary(grouping: downloads.records, by: { $0.anime.id })
            .values
            .compactMap { records in
                guard let anime = records.first?.anime else { return nil }
                return (anime, records.sorted { $0.episode.ordinal < $1.episode.ordinal })
            }
            .sorted { $0.anime.title.localizedStandardCompare($1.anime.title) == .orderedAscending }
    }

    private var summaryCounts: (active: Int, completed: Int, failed: Int) {
        var active = 0
        var completed = 0
        var failed = 0
        for record in downloads.records {
            switch record.status {
            case .queued, .downloading: active += 1
            case .completed: completed += 1
            case .failed: failed += 1
            }
        }
        return (active, completed, failed)
    }

    var body: some View {
        List {
            Section {
                storageOverviewCard
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
            }

            if !downloads.records.isEmpty {
                Section {
                    summaryPills
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                }
            }

            if downloads.records.isEmpty {
                ContentUnavailableView(
                    "Смотрите без сети",
                    systemImage: "arrow.down.circle",
                    description: Text("Скачайте серию из карточки аниме или добавьте тайтл на полку для автоматической загрузки.")
                )
                .listRowBackground(Color.clear)
            }

            ForEach(grouped, id: \.anime.id) { group in
                Section {
                    let isProtected = library.isDownloadProtected(animeID: group.anime.id)
                    ForEach(group.records) { record in
                        row(record, isProtected: isProtected)
                            .listRowBackground(ShelfStyle.card)
                            .swipeActions(edge: .trailing) {
                                if !isProtected {
                                    Button(L10n.t("Удалить", "Delete"), systemImage: "trash", role: .destructive) {
                                        ShelfHaptics.impact(.light)
                                        downloads.remove(record)
                                    }
                                }
                            }
                    }
                    if isProtected {
                        Label(
                            L10n.t("Снимите защиту для удаления", "Disable protection to delete"),
                            systemImage: "lock.shield.fill"
                        )
                        .font(.caption2)
                        .foregroundStyle(ShelfStyle.accent)
                        .listRowBackground(ShelfStyle.card.opacity(0.6))
                    }
                } header: {
                    let isProtected = library.isDownloadProtected(animeID: group.anime.id)
                    HStack(spacing: 10) {
                        NavigationLink { DetailView(animeID: group.anime.id) } label: {
                            Text(group.anime.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ShelfStyle.accent)
                        }
                        Spacer()
                        let animeBytes = downloads.sizeBytes(forAnimeID: group.anime.id)
                        if animeBytes > 0 {
                            Text(DownloadStorageCalculator.formatted(animeBytes))
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            ShelfHaptics.impact(.light)
                            library.toggleDownloadProtection(animeID: group.anime.id)
                        } label: {
                            Image(systemName: isProtected ? "lock.shield.fill" : "lock.shield")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(isProtected ? ShelfStyle.accent : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help(isProtected
                              ? L10n.t("Защищено от удаления (нажмите, чтобы снять)", "Protected from deletion (tap to disable)")
                              : L10n.t("Защитить загрузки от удаления", "Protect downloads from deletion"))
                        .accessibilityLabel(isProtected
                                            ? L10n.t("Снять защиту: \(group.anime.title)", "Disable protection: \(group.anime.title)")
                                            : L10n.t("Защитить: \(group.anime.title)", "Protect: \(group.anime.title)"))

                        Button(role: .destructive) {
                            animePendingDelete = group.anime
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(isProtected ? Color.secondary.opacity(0.4) : Color.orange)
                        }
                        .buttonStyle(.plain)
                        .disabled(isProtected)
                        .accessibilityLabel(L10n.t("Удалить все загрузки: \(group.anime.title)", "Delete all downloads: \(group.anime.title)"))
                    }
                    .textCase(nil)
                }
            }

            if !downloads.records.isEmpty {
                Section {
                    Text(footerNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .shelfBackground()
        .navigationTitle(L10n.t("Загрузки", "Downloads"))
        .onAppear { downloads.refreshStorageStats() }
        .playerPresentation(selection: $selection)
        .confirmationDialog(
            L10n.t("Удалить все загрузки?", "Delete All Downloads?"),
            isPresented: $confirmDeleteAll,
            titleVisibility: .visible
        ) {
            Button(L10n.t("Удалить все загрузки", "Delete All Downloads"), role: .destructive) {
                ShelfHaptics.impact(.medium)
                let kept = downloads.removeAllDownloads()
                if kept > 0 {
                    protectedKeptNotice = L10n.t(
                        "Защищённые тайтлы сохранены (\(kept)).",
                        "Protected titles were kept (\(kept))."
                    )
                } else {
                    protectedKeptNotice = nil
                }
            }
            Button(L10n.t("Отмена", "Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.t(
                "Незащищённые загрузки будут удалены с устройства. Защищённые тайтлы останутся нетронутыми.",
                "Unprotected downloads will be removed from this device. Protected titles will be kept."
            ))
        }
        .confirmationDialog(
            "Удалить загрузки тайтла?",
            isPresented: Binding(
                get: { animePendingDelete != nil },
                set: { if !$0 { animePendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let anime = animePendingDelete {
                Button("Удалить все серии «\(anime.title)»", role: .destructive) {
                    ShelfHaptics.impact(.medium)
                    downloads.removeAll(forAnimeID: anime.id)
                    animePendingDelete = nil
                }
            }
            Button("Отмена", role: .cancel) { animePendingDelete = nil }
        }
        .alert(
            "Загрузка",
            isPresented: Binding(
                get: { downloads.errorMessage != nil },
                set: { if !$0 { downloads.errorMessage = nil } }
            )
        ) {
            Button("Понятно", role: .cancel) { downloads.errorMessage = nil }
        } message: {
            Text(downloads.errorMessage ?? "")
        }
    }

    private var storageOverviewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("Загрузки на диске", "Downloaded"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(DownloadStorageCalculator.formatted(downloads.totalDownloadedBytes))
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(L10n.t("Свободно", "Free Space"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(DownloadStorageCalculator.formatted(downloads.deviceFreeBytes))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(ShelfStyle.accent)
                }
            }

            if downloads.hasIncompleteDownloads {
                Button {
                    ShelfHaptics.impact(.medium)
                    downloads.restartAllIncomplete()
                } label: {
                    Label(L10n.t("Перезапустить незавершённые", "Restart Incomplete"), systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .shelfSurfaceButton(prominent: true)
                .tint(ShelfStyle.accent)
                .foregroundStyle(ShelfStyle.background)
            }

            if !downloads.records.isEmpty {
                Button(role: .destructive) {
                    confirmDeleteAll = true
                } label: {
                    Label(L10n.t("Удалить все загрузки", "Delete All Downloads"), systemImage: "trash")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .shelfSurfaceButton()
                .tint(.orange)
            }
            if let notice = protectedKeptNotice {
                Label(notice, systemImage: "lock.shield.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ShelfStyle.accent)
            }
        }
        .padding(16)
        .shelfCardSurface(cornerRadius: 20)
    }

    private var summaryPills: some View {
        let counts = summaryCounts
        return HStack(spacing: 8) {
            if counts.active > 0 {
                Label(L10n.t("В работе: \(counts.active)", "Active: \(counts.active)"), systemImage: "arrow.down.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .shelfPillSurface(tint: ShelfStyle.accentSecondary)
            }
            if counts.completed > 0 {
                Label(L10n.t("Готово: \(counts.completed)", "Ready: \(counts.completed)"), systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .shelfPillSurface(tint: ShelfStyle.accent)
            }
            if counts.failed > 0 {
                Label(L10n.t("Ошибок: \(counts.failed)", "Failed: \(counts.failed)"), systemImage: "exclamationmark.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .shelfPillSurface(tint: .orange)
            }
            Spacer(minLength: 0)
        }
    }

    private var footerNote: String {
        let base = L10n.t(
            "Одновременно загружается до 2 серий. Загруженные видео хранятся локально и не выгружаются в iCloud.",
            "Up to 2 episodes download concurrently. Downloaded videos stay on-device and are excluded from iCloud backups."
        )
        if library.preferences.autoCleanupWatched {
            return base + L10n.t(
                " Автоочистка включена: просмотренные серии удаляются через 1 день.",
                " Auto-cleanup is on: watched episodes are removed after 1 day."
            )
        }
        return base + L10n.t(
            " Автоочистка выключена: скачанные серии хранятся, пока вы не удалите их вручную.",
            " Auto-cleanup is off: downloaded episodes stay until you delete them."
        )
    }

    private func row(_ record: DownloadRecord, isProtected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Image(systemName: symbol(record.status))
                    .foregroundStyle(record.status == .failed ? Color.orange : ShelfStyle.accent)
                    .font(.title3)

                VStack(alignment: .leading, spacing: 5) {
                    Text(record.episode.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)

                    HStack(spacing: 8) {
                        if downloads.isDownloadedLocally(episodeID: record.id) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ShelfStyle.accent)
                                .help(L10n.t("Доступно без сети", "Available offline"))
                                .accessibilityLabel(L10n.t("Скачано", "Downloaded"))
                        } else {
                            Text(status(record))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .background(
                                    (record.status == .failed ? Color.orange.opacity(0.22) : Color.white.opacity(0.08)),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().strokeBorder(
                                        record.status == .failed ? Color.orange.opacity(0.4) : Color.white.opacity(0.14),
                                        lineWidth: 0.5
                                    )
                                )
                        }

                        let epBytes = downloads.sizeBytes(forEpisodeID: record.id)
                        if epBytes > 0 {
                            Text(DownloadStorageCalculator.formatted(epBytes))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                if record.status == .completed {
                    if downloads.isDownloadedLocally(episodeID: record.id) {
                        Button {
                            ShelfHaptics.impact(.light)
                            selection = PlaybackSelection(anime: record.anime, episode: record.episode)
                        } label: {
                            Image(systemName: "play.fill")
                                .frame(width: 34, height: 34)
                        }
                        .shelfSurfaceButton(prominent: true)
                        .tint(ShelfStyle.accent)
                        .foregroundStyle(ShelfStyle.background)
                        .accessibilityLabel("Смотреть \(record.episode.title)")
                    } else {
                        Button("Скачать снова") {
                            ShelfHaptics.impact(.medium)
                            downloads.retry(record)
                        }
                        .font(.caption)
                        .shelfSurfaceButton()
                    }
                } else if record.status == .failed {
                    Button {
                        ShelfHaptics.impact(.medium)
                        downloads.retry(record)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 34, height: 34)
                    }
                    .shelfSurfaceButton()
                    .accessibilityLabel("Повторить загрузку")
                }
            }

            if record.status == .downloading {
                ProgressView(value: min(1, max(0, record.progress)))
                    .tint(ShelfStyle.accent)
            } else if record.status == .queued && downloads.resolvingEpisodeIDs.contains(record.id) {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(ShelfStyle.accent)
            }
            if let error = record.error, record.status == .failed {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 6)
        .contextMenu {
            if record.status == .failed {
                Button(L10n.t("Повторить загрузку", "Retry Download"), systemImage: "arrow.clockwise") {
                    downloads.retry(record)
                }
            }
            if isProtected {
                Label(L10n.t("Снимите защиту для удаления", "Disable protection to delete"), systemImage: "lock.shield.fill")
            } else {
                Button(L10n.t("Удалить загрузку", "Delete Download"), systemImage: "trash", role: .destructive) {
                    downloads.remove(record)
                }
            }
        }
    }

    private func pillVariant(for status: DownloadStatus) -> ShelfGlassVariant {
        switch status {
        case .queued: return .clear
        case .downloading: return .tinted(ShelfStyle.accentSecondary)
        case .completed: return .tinted(ShelfStyle.accent)
        case .failed: return .tinted(.orange)
        }
    }

    private func symbol(_ status: DownloadStatus) -> String {
        switch status {
        case .queued: return "clock"
        case .downloading: return "arrow.down.circle"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle"
        }
    }

    private func status(_ record: DownloadRecord) -> String {
        let prefix = record.automatic ? L10n.t("Автозагрузка · ", "Auto · ") : ""
        switch record.status {
        case .queued:
            if downloads.resolvingEpisodeIDs.contains(record.id) {
                return prefix + L10n.t("Подготовка…", "Preparing…")
            }
            return prefix + L10n.t("В очереди", "Queued")
        case .downloading: return prefix + "\(Int(min(1, max(0, record.progress)) * 100))%"
        case .completed:
            return downloads.localURL(episodeID: record.id) == nil
                ? L10n.t("Файл удалён системой", "Removed by system")
                : L10n.t("Доступно без сети", "Available offline")
        case .failed: return L10n.t("Не удалось скачать", "Download failed")
        }
    }
}
