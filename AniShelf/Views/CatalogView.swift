import SwiftUI

@MainActor
private final class CatalogModel: ObservableObject {
    @Published private(set) var anime: [Anime] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var hasMore = false
    private var page = 0
    private var search = ""
    private var generation = UUID()

    func reload(search: String) async {
        generation = UUID()
        self.search = search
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
            let result = try await AnimeAPI.shared.catalog(search: search, page: page + 1)
            try Task.checkCancellation()
            guard current == generation else { return }
            let existing = Set(anime.map(\.id))
            anime.append(contentsOf: result.data.filter { !existing.contains($0.id) })
            page += 1
            hasMore = page < result.meta.pagination.totalPages && !result.data.isEmpty
        } catch is CancellationError {
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

struct CatalogView: View {
    @StateObject private var model = CatalogModel()
    @State private var search = ""
    private let columns = [GridItem(.adaptive(minimum: 145, maximum: 230), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if search.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("СЛЕДУЮЩАЯ ИСТОРИЯ")
                            .font(.caption2.weight(.bold)).tracking(2)
                            .foregroundStyle(ShelfStyle.accent)
                        Text("Найди своё аниме")
                            .font(.title2.weight(.bold))
                        Text("Смотри сейчас. Сохраняй на потом.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 23) {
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
                    ProgressView().frame(maxWidth: .infinity).padding()
                } else if model.hasMore {
                    Button("Показать ещё") { Task { await model.more() } }
                        .frame(maxWidth: .infinity)
                        .buttonStyle(.bordered)
                } else if model.anime.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .padding(20)
        }
        .shelfBackground()
        .navigationTitle("AniShelf")
        .searchable(text: $search, prompt: "Название аниме")
        .autocorrectionDisabled()
        .task(id: search) {
            do {
                if !search.isEmpty { try await Task.sleep(for: .milliseconds(350)) }
                try Task.checkCancellation()
                await model.reload(search: search.trimmingCharacters(in: .whitespacesAndNewlines))
            } catch { }
        }
        .refreshable { await model.reload(search: search) }
    }
}
