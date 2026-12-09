import SwiftUI

private enum CatalogSection: String, CaseIterable, Identifiable {
    case all = "Все"
    case ongoing = "Онгоинги"
    case schedule = "Расписание"

    var id: String { rawValue }
}

@MainActor
private final class CatalogModel: ObservableObject {
    @Published private(set) var anime: [Anime] = []
    @Published private(set) var schedule: [ScheduleEntry] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var hasMore = false

    private var page = 0
    private var search = ""
    private var ongoingOnly = false
    private var generation = UUID()

    func reload(search: String, section: CatalogSection) async {
        generation = UUID()
        self.search = search
        self.ongoingOnly = (section == .ongoing)
        error = nil

        if section == .schedule && search.isEmpty {
            loading = true
            let current = generation
            defer { if current == generation { loading = false } }
            do {
                let entries = try await AnimeAPI.shared.schedule()
                try Task.checkCancellation()
                guard current == generation else { return }
                schedule = entries
            } catch is CancellationError {
            } catch {
                guard current == generation, !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            return
        }

        page = 0
        anime = []
        hasMore = true
        loading = false
        await more()
    }

    func more() async {
        guard !loading, hasMore else { return }
        let current = generation
        loading = true
        error = nil
        defer { if current == generation { loading = false } }
        do {
            let result = try await AnimeAPI.shared.catalog(search: search, page: page + 1, ongoingOnly: ongoingOnly)
            try Task.checkCancellation()
            guard current == generation else { return }
            let existing = Set(anime.map(\.id))
            anime.append(contentsOf: result.data.filter { !existing.contains($0.id) })
            page += 1
            let safeTotalPages = max(1, min(result.meta.pagination.totalPages, 10_000))
            hasMore = page < safeTotalPages && !result.data.isEmpty
        } catch is CancellationError {
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    var groupedSchedule: [(dayOrder: Int, dayTitle: String, entries: [ScheduleEntry])] {
        let grouped = Dictionary(grouping: schedule) { entry in
            entry.release.publishDay?.value ?? 8
        }
        return grouped.keys.sorted().compactMap { key in
            guard let items = grouped[key], !items.isEmpty else { return nil }
            let title = items.first?.release.publishDay?.description ?? "Скоро"
            return (key, title, items)
        }
    }
}

struct CatalogView: View {
    @StateObject private var model = CatalogModel()
    @State private var search = ""
    @State private var section: CatalogSection = .all
    private let columns = [GridItem(.adaptive(minimum: 145, maximum: 220), spacing: 16)]

    private var queryKey: String {
        "\(section.rawValue)|\(search)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if search.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("СЛЕДУЮЩАЯ ИСТОРИЯ")
                            .font(.caption2.weight(.bold))
                            .tracking(2)
                            .foregroundStyle(ShelfStyle.accent)
                        Text("Найди своё аниме")
                            .font(.title2.weight(.bold))
                        Text("Смотри сейчас. Сохраняй на потом.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Picker("Раздел", selection: $section) {
                        ForEach(CatalogSection.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if section == .schedule && search.isEmpty {
                    scheduleContent
                } else {
                    catalogGridContent
                }
            }
            .padding(20)
        }
        .shelfBackground()
        .navigationTitle("AniShelf")
        .searchable(text: $search, prompt: "Название аниме")
        .autocorrectionDisabled()
        .task(id: queryKey) {
            do {
                if !search.isEmpty {
                    try await Task.sleep(for: .milliseconds(350))
                }
                try Task.checkCancellation()
                await model.reload(
                    search: search.trimmingCharacters(in: .whitespacesAndNewlines),
                    section: section
                )
            } catch {}
        }
        .refreshable {
            await model.reload(
                search: search.trimmingCharacters(in: .whitespacesAndNewlines),
                section: section
            )
        }
    }

    @ViewBuilder
    private var catalogGridContent: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
            ForEach(model.anime) { anime in
                NavigationLink { DetailView(animeID: anime.id) } label: {
                    AnimeCard(anime: anime)
                }
                .buttonStyle(.plain)
            }
        }
        if let error = model.error {
            ShelfErrorView(message: error) {
                Task { await model.more() }
            }
        } else if model.loading {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding()
        } else if model.hasMore {
            Button("Показать ещё") {
                Task { await model.more() }
            }
            .frame(maxWidth: .infinity)
            .buttonStyle(.bordered)
        } else if model.anime.isEmpty {
            ContentUnavailableView.search(text: search)
        }
    }

    @ViewBuilder
    private var scheduleContent: some View {
        if let error = model.error {
            ShelfErrorView(message: error) {
                Task { await model.reload(search: "", section: .schedule) }
            }
        } else if model.loading && model.schedule.isEmpty {
            ProgressView("Загружаем расписание…")
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
        } else if model.groupedSchedule.isEmpty {
            ContentUnavailableView("Расписание пусто", systemImage: "calendar")
        } else {
            ForEach(model.groupedSchedule, id: \.dayOrder) { group in
                VStack(alignment: .leading, spacing: 12) {
                    Text(group.dayTitle)
                        .font(.title3.bold())
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                        ForEach(group.entries) { entry in
                            NavigationLink { DetailView(animeID: entry.release.id) } label: {
                                AnimeCard(anime: entry.release)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}
