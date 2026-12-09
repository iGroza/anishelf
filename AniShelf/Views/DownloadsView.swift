import SwiftUI

struct DownloadsView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @State private var selection: PlaybackSelection?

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
                    ForEach(group.records) { record in
                        row(record)
                            .listRowBackground(ShelfStyle.card)
                            .swipeActions(edge: .trailing) {
                                Button("Удалить", systemImage: "trash", role: .destructive) {
                                    ShelfHaptics.impact(.light)
                                    downloads.remove(record)
                                }
                            }
                    }
                } header: {
                    NavigationLink { DetailView(animeID: group.anime.id) } label: {
                        Text(group.anime.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ShelfStyle.accent)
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
        .navigationTitle("Загрузки")
        .playerPresentation(selection: $selection)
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

    private var summaryPills: some View {
        let counts = summaryCounts
        return ShelfGlassContainer(spacing: 8) {
            HStack(spacing: 8) {
                if counts.active > 0 {
                    Label("В работе: \(counts.active)", systemImage: "arrow.down.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .shelfGlass(.tinted(ShelfStyle.accentSecondary), in: Capsule())
                }
                if counts.completed > 0 {
                    Label("Готово: \(counts.completed)", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .shelfGlass(.tinted(ShelfStyle.accent), in: Capsule())
                }
                if counts.failed > 0 {
                    Label("Ошибок: \(counts.failed)", systemImage: "exclamationmark.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .shelfGlass(.tinted(.orange), in: Capsule())
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var footerNote: String {
        let base = "Одновременно загружается до 2 серий. Загруженные видео хранятся локально и не выгружаются в iCloud."
        if library.preferences.autoCleanupWatched {
            return base + " Автоочистка включена: просмотренные серии удаляются через 1 день."
        }
        return base + " Автоочистка выключена: скачанные серии хранятся, пока вы не удалите их вручную."
    }

    private func row(_ record: DownloadRecord) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Image(systemName: symbol(record.status))
                    .foregroundStyle(record.status == .failed ? Color.orange : ShelfStyle.accent)
                    .font(.title3)

                VStack(alignment: .leading, spacing: 5) {
                    Text(record.episode.title)
                        .font(.subheadline.weight(.medium))

                    Text(status(record))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .shelfGlass(pillVariant(for: record.status), in: Capsule())
                }

                Spacer()

                if record.status == .completed {
                    if downloads.localURL(episodeID: record.id) != nil {
                        Button {
                            ShelfHaptics.impact(.light)
                            selection = PlaybackSelection(anime: record.anime, episode: record.episode)
                        } label: {
                            Image(systemName: "play.fill")
                                .frame(width: 34, height: 34)
                        }
                        .shelfGlassButton(prominent: true)
                        .tint(ShelfStyle.accent)
                        .foregroundStyle(ShelfStyle.background)
                        .accessibilityLabel("Смотреть \(record.episode.title)")
                    } else {
                        Button("Скачать снова") {
                            ShelfHaptics.impact(.medium)
                            downloads.retry(record)
                        }
                        .font(.caption)
                        .shelfGlassButton()
                    }
                } else if record.status == .failed {
                    Button {
                        ShelfHaptics.impact(.medium)
                        downloads.retry(record)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 34, height: 34)
                    }
                    .shelfGlassButton()
                    .accessibilityLabel("Повторить загрузку")
                }
            }

            if record.status == .downloading {
                ProgressView(value: min(1, max(0, record.progress)))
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
                Button("Повторить загрузку", systemImage: "arrow.clockwise") {
                    downloads.retry(record)
                }
            }
            Button("Удалить загрузку", systemImage: "trash", role: .destructive) {
                downloads.remove(record)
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
        let prefix = record.automatic ? "Автозагрузка · " : ""
        switch record.status {
        case .queued: return prefix + "В очереди"
        case .downloading: return prefix + "\(Int(min(1, max(0, record.progress)) * 100))%"
        case .completed:
            return downloads.localURL(episodeID: record.id) == nil ? "Файл удалён системой" : "Доступно без сети"
        case .failed: return "Не удалось скачать"
        }
    }
}
