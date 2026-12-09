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
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(formatTimestamp(bookmark.positionSeconds))
                            .font(.caption.monospacedDigit().weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .shelfGlass(.tinted(ShelfStyle.accent), in: Capsule())

                        let epTitle: String = {
                            if let title = bookmark.episodeTitle, !title.isEmpty {
                                return "\(L10n.t("Серия", "Ep.")) \(bookmark.episodeNumber) · \(title)"
                            }
                            return "\(L10n.t("Серия", "Episode")) \(bookmark.episodeNumber)"
                        }()
                        Text(epTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }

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
                                .shelfGlass(.clear, in: Capsule())
                        }
                        Text(bookmark.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    ShelfHaptics.impact(.light)
                    draftNote = bookmark.note ?? ""
                    editingBookmark = bookmark
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 32, height: 32)
                        .shelfGlass(.clear, in: Circle())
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
                        .frame(width: 32, height: 32)
                        .shelfGlass(.clear, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("Удалить закладку", "Delete Bookmark"))
            }
            .padding(14)
            .background(ShelfStyle.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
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
