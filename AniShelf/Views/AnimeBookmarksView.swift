import SwiftUI

struct AnimeBookmarksView: View {
    let anime: Anime
    @EnvironmentObject private var library: LibraryStore
    @State private var selection: PlaybackSelection?
    @State private var editingBookmark: EpisodeBookmark?
    @State private var draftNote: String = ""

    private var bookmarks: [EpisodeBookmark] {
        library.bookmarks(forAnimeID: anime.id)
    }

    var body: some View {
        Group {
            if bookmarks.isEmpty {
                ContentUnavailableView(
                    L10n.t("Закладок пока нет", "No Bookmarks Yet"),
                    systemImage: "bookmark",
                    description: Text(L10n.t(
                        "Нажмите на иконку закладки в плеере, чтобы сохранить любимый момент с точным таймкодом.",
                        "Tap the bookmark icon in the player to save any moment with its exact timestamp."
                    ))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(bookmarks) { bookmark in
                            bookmarkRow(bookmark)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .shelfBackground()
        .navigationTitle(L10n.t("Закладки", "Bookmarks"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .alert(
            L10n.t("Заметка к закладке", "Bookmark Note"),
            isPresented: Binding(
                get: { editingBookmark != nil },
                set: { if !$0 { editingBookmark = nil } }
            )
        ) {
            TextField(L10n.t("Например: крутой момент", "e.g. Epic fight scene"), text: $draftNote)
            Button(L10n.t("Сохранить", "Save")) {
                if let target = editingBookmark {
                    library.updateBookmarkNote(id: target.id, note: draftNote)
                }
                editingBookmark = nil
            }
            Button(L10n.t("Отмена", "Cancel"), role: .cancel) {
                editingBookmark = nil
            }
        }
        .playerPresentation(selection: $selection)
    }

    private func bookmarkRow(_ bookmark: EpisodeBookmark) -> some View {
        Button {
            ShelfHaptics.impact(.light)
            openBookmark(bookmark)
        } label: {
            HStack(spacing: 12) {
                BookmarkThumbnailView(
                    bookmarkID: bookmark.id,
                    thumbnailData: bookmark.thumbnailData,
                    posterURL: bookmark.posterURL.flatMap(URL.init(string:)) ?? anime.posterURL,
                    timestamp: formatTimestamp(bookmark.positionSeconds)
                )

                VStack(alignment: .leading, spacing: 5) {
                    let epTitle: String = {
                        if let title = bookmark.episodeTitle, !title.isEmpty {
                            return "\(L10n.t("Серия", "Ep.")) \(bookmark.episodeNumber) · \(title)"
                        }
                        return "\(L10n.t("Серия", "Episode")) \(bookmark.episodeNumber)"
                    }()
                    Text(epTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let note = bookmark.note, !note.isEmpty {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.86))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    HStack(spacing: 8) {
                        if let dubName = bookmark.dubName, !dubName.isEmpty {
                            Text(dubName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(ShelfStyle.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(ShelfStyle.accent.opacity(0.14), in: Capsule())
                                .overlay(Capsule().strokeBorder(ShelfStyle.accent.opacity(0.28), lineWidth: 0.5))
                        }
                        Text(WatchTimestampFormatter.shortDateTime(bookmark.createdAt))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                VStack(spacing: 6) {
                    Button {
                        ShelfHaptics.impact(.light)
                        draftNote = bookmark.note ?? ""
                        editingBookmark = bookmark
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 30, height: 30)
                            .background(Color.white.opacity(0.08), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("Изменить заметку", "Edit Note"))

                    Button(role: .destructive) {
                        ShelfHaptics.impact(.light)
                        library.deleteBookmark(id: bookmark.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                            .frame(width: 30, height: 30)
                            .background(Color.orange.opacity(0.14), in: Circle())
                            .overlay(Circle().strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("Удалить закладку", "Delete Bookmark"))
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                draftNote = bookmark.note ?? ""
                editingBookmark = bookmark
            } label: {
                Label(L10n.t("Изменить заметку", "Edit Note"), systemImage: "pencil")
            }
            Button(role: .destructive) {
                library.deleteBookmark(id: bookmark.id)
            } label: {
                Label(L10n.t("Удалить закладку", "Delete Bookmark"), systemImage: "trash")
            }
        }
    }

    private func openBookmark(_ bookmark: EpisodeBookmark) {
        let episodes = library.resolvedDub(for: anime).sortedEpisodes
        let target = episodes.first(where: { $0.id == bookmark.episodeID })
            ?? episodes.first(where: { Int($0.ordinal.rounded()) == bookmark.episodeNumber })
            ?? anime.sortedEpisodes.first(where: { $0.id == bookmark.episodeID || Int($0.ordinal.rounded()) == bookmark.episodeNumber })
        guard let target else { return }
        selection = PlaybackSelection(
            anime: anime,
            episode: target,
            startAtSeconds: bookmark.positionSeconds
        )
    }

    private func formatTimestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

private enum BookmarkThumbnailCache {
    static let shared: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.countLimit = 80
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()
}

private struct BookmarkThumbnailView: View {
    let bookmarkID: String
    let thumbnailData: Data?
    let posterURL: URL?
    let timestamp: String
    @State private var image: PlatformImage?

    init(bookmarkID: String, thumbnailData: Data?, posterURL: URL?, timestamp: String) {
        self.bookmarkID = bookmarkID
        self.thumbnailData = thumbnailData
        self.posterURL = posterURL
        self.timestamp = timestamp
        if thumbnailData != nil {
            _image = State(initialValue: BookmarkThumbnailCache.shared.object(forKey: bookmarkID as NSString))
        } else {
            _image = State(initialValue: nil)
        }
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 112, height: 63)
                    .clipped()
            } else if thumbnailData != nil {
                Rectangle()
                    .fill(ShelfStyle.card)
                    .frame(width: 112, height: 63)
            } else {
                PosterView(url: posterURL, maxPixelSize: 180)
                    .frame(width: 112, height: 63)
            }

            LinearGradient(
                colors: [.clear, Color.black.opacity(0.6)],
                startPoint: .center,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            Text(timestamp)
                .font(.caption2.monospacedDigit().weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.72), in: Capsule())
                .padding(5)
        }
        .frame(width: 112, height: 63)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
        )
        .task(id: thumbnailData?.count ?? 0) {
            guard let data = thumbnailData, image == nil else { return }
            if let cached = BookmarkThumbnailCache.shared.object(forKey: bookmarkID as NSString) {
                image = cached
                return
            }
            let decoded = await Task.detached(priority: .userInitiated) {
                ImageLoader.decodeDownsampledImage(from: data, maxPixelSize: 320)
            }.value
            if let decoded, !Task.isCancelled {
                BookmarkThumbnailCache.shared.setObject(decoded, forKey: bookmarkID as NSString)
                image = decoded
            }
        }
    }
}
