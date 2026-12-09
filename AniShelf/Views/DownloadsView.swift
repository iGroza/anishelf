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

    var body: some View {
        List {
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
                                    downloads.remove(record)
                                }
                            }
                    }
                } header: {
                    NavigationLink { DetailView(animeID: group.anime.id) } label: {
                        Text(group.anime.title)
                            .font(.subheadline.weight(.semibold))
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
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.episode.title)
                        .font(.subheadline.weight(.medium))
                    Text(status(record))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if record.status == .completed {
                    if downloads.localURL(episodeID: record.id) != nil {
                        Button {
                            selection = PlaybackSelection(anime: record.anime, episode: record.episode)
                        } label: {
                            Image(systemName: "play.fill")
                                .frame(width: 36, height: 36)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Смотреть \(record.episode.title)")
                    } else {
                        Button("Скачать снова") { downloads.retry(record) }
                            .font(.caption)
                    }
                } else if record.status == .failed {
                    Button { downloads.retry(record) } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Повторить загрузку")
                }
            }
            if record.status == .downloading {
                ProgressView(value: min(1, max(0, record.progress)))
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
