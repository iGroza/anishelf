import SwiftUI

struct DubSwitcherPill: View {
    let anime: Anime
    @EnvironmentObject private var library: LibraryStore
    var onSelectDub: ((DubTrack) -> Void)?

    private var currentDub: DubTrack {
        library.resolvedDub(for: anime)
    }

    var body: some View {
        let dubs = anime.availableDubs
        Menu {
            Picker(
                L10n.t("Озвучка", "Dub"),
                selection: Binding(
                    get: { currentDub.id },
                    set: { newID in
                        guard let dub = dubs.first(where: { $0.id == newID }) else { return }
                        ShelfHaptics.impact(.light)
                        library.setPreferredDub(dub.id, for: anime.id)
                        onSelectDub?(dub)
                    }
                )
            ) {
                ForEach(dubs) { dub in
                    Text("\(dub.title) (\(dub.sortedEpisodes.count))").tag(dub.id)
                }
            }
            if dubs.count == 1 {
                Divider()
                Text("Источник: \(currentDub.source) · 1 озвучка")
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "waveform")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ShelfStyle.accent)
                Text(currentDub.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .shelfGlass(.interactive(nil), in: Capsule())
        }
        .accessibilityLabel("Озвучка: \(currentDub.title)")
    }
}

struct EpisodePickerView: View {
    let anime: Anime
    let currentEpisodeID: String?
    let isSheetMode: Bool
    var initialQuery: String = ""
    let onSelectEpisode: (Episode) -> Void
    var onSelectDub: ((DubTrack) -> Void)?
    var onDismiss: (() -> Void)?

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    @State private var query: String = ""
    @State private var selectedBucket: EpisodeRangeBucket?
    @State private var sortOrder: EpisodeSortOrder = .ascending
    @State private var didInitialize = false
    @FocusState private var isSearchFocused: Bool
    @Namespace private var rangeNamespace

    private var activeDub: DubTrack {
        library.resolvedDub(for: anime)
    }

    private var allEpisodes: [Episode] {
        activeDub.sortedEpisodes
    }

    private var buckets: [EpisodeRangeBucket] {
        EpisodePickerEngine.rangeBuckets(for: allEpisodes)
    }

    private var filteredEpisodes: [Episode] {
        EpisodePickerEngine.filter(
            episodes: allEpisodes,
            query: query,
            range: selectedBucket,
            sort: sortOrder
        )
    }

    private var jumpEpisode: Episode? {
        EpisodePickerEngine.jumpTarget(in: allEpisodes, query: query)
    }

    private var recommendedID: String? {
        EpisodePickerEngine.recommendedScrollTarget(
            in: allEpisodes,
            currentEpisodeID: currentEpisodeID,
            progress: library.progress
        )
    }

    var body: some View {
        Group {
            if isSheetMode {
                sheetBody
            } else {
                embeddedBody
            }
        }
        .onAppear {
            initializeStateIfNeeded()
        }
        .onChange(of: activeDub.id) { _, _ in
            selectedBucket = EpisodePickerEngine.bucketContaining(
                episodeID: recommendedID,
                in: allEpisodes,
                buckets: buckets
            ) ?? buckets.first
        }
    }

    private func initializeStateIfNeeded() {
        guard !didInitialize else { return }
        didInitialize = true
        if !initialQuery.isEmpty {
            query = initialQuery
        }
        if !buckets.isEmpty {
            selectedBucket = EpisodePickerEngine.bucketContaining(
                episodeID: recommendedID,
                in: allEpisodes,
                buckets: buckets
            ) ?? buckets.first
        }
    }

    private var sheetBody: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                VStack(spacing: 12) {
                    controlsHeader(scrollProxy: proxy)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)

                    if filteredEpisodes.isEmpty {
                        ContentUnavailableView.search(text: query)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 9) {
                                ForEach(filteredEpisodes) { episode in
                                    EpisodePickerRow(
                                        anime: anime,
                                        episode: episode,
                                        isCurrent: episode.id == currentEpisodeID,
                                        onPlay: {
                                            isSearchFocused = false
                                            ShelfHaptics.impact(.light)
                                            onSelectEpisode(episode)
                                        }
                                    )
                                    .id(episode.id)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 24)
                        }
                        .scrollDismissesKeyboard(.interactively)
                    }
                }
                .shelfBackground()
                .navigationTitle("Серии (\(allEpisodes.count))")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { onDismiss?() }
                    }
                    ToolbarItem(placement: .automatic) {
                        DubSwitcherPill(anime: anime, onSelectDub: onSelectDub)
                    }
                }
                .onAppear {
                    if query.isEmpty, let target = recommendedID {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                proxy.scrollTo(target, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .tint(ShelfStyle.accent)
        .preferredColorScheme(.dark)
    }

    private var embeddedBody: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("Серии")
                        .font(.title3.bold())
                    Text("\(allEpisodes.count)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    DubSwitcherPill(anime: anime, onSelectDub: onSelectDub)
                }

                if allEpisodes.isEmpty {
                    ContentUnavailableView(
                        "Серий пока нет",
                        systemImage: "clock",
                        description: Text("Добавьте тайтл на полку, чтобы отслеживать новые серии.")
                    )
                } else {
                    controlsHeader(scrollProxy: proxy)

                    if filteredEpisodes.isEmpty {
                        ContentUnavailableView(
                            "Ничего не найдено",
                            systemImage: "magnifyingglass",
                            description: Text("По запросу «\(query)» серий не найдено.")
                        )
                        .padding(.vertical, 24)
                    } else {
                        LazyVStack(spacing: 9) {
                            ForEach(filteredEpisodes) { episode in
                                EpisodePickerRow(
                                    anime: anime,
                                    episode: episode,
                                    isCurrent: episode.id == currentEpisodeID,
                                    onPlay: {
                                        isSearchFocused = false
                                        ShelfHaptics.impact(.light)
                                        onSelectEpisode(episode)
                                    }
                                )
                                .id(episode.id)
                            }
                        }
                    }
                }
            }
        }
    }

    private func controlsHeader(scrollProxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Search + Sort row
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    TextField("Номер или название серии…", text: $query)
                        .textFieldStyle(.plain)
                        .focused($isSearchFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .onSubmit {
                            isSearchFocused = false
                            if let jump = jumpEpisode {
                                ShelfHaptics.impact(.medium)
                                onSelectEpisode(jump)
                            }
                        }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            isSearchFocused = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Очистить поиск")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .shelfGlass(.regular, in: Capsule())

                if isSearchFocused {
                    Button("Готово") {
                        isSearchFocused = false
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ShelfStyle.accent)
                    .buttonStyle(.plain)
                    .padding(.horizontal, 6)
                    .transition(.opacity)
                }

                Button {
                    ShelfHaptics.impact(.light)
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        sortOrder = (sortOrder == .ascending) ? .descending : .ascending
                    }
                } label: {
                    Image(systemName: sortOrder == .ascending ? "arrow.up.arrow.down" : "arrow.down.to.line")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(.plain)
                .shelfGlass(.interactive(nil), in: Circle())
                .accessibilityLabel(sortOrder.title)
            }

            // Instant jump-to-number button when typing an episode number
            if let jump = jumpEpisode {
                Button {
                    isSearchFocused = false
                    ShelfHaptics.impact(.medium)
                    onSelectEpisode(jump)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill")
                            .font(.caption.weight(.bold))
                        Text("Перейти к: \(jump.title)")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.right")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .shelfGlass(.interactive(ShelfStyle.accent), in: Capsule())
                }
                .buttonStyle(.plain)
                .transition(.scale(scale: 0.96).combined(with: .opacity))
            }

            // Range chips for long series (hidden while searching so search spans all episodes)
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !buckets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    ShelfGlassContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(buckets) { bucket in
                                let isSelected = (selectedBucket == bucket)
                                Button {
                                    isSearchFocused = false
                                    ShelfHaptics.impact(.light)
                                    withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                                        selectedBucket = bucket
                                    }
                                } label: {
                                    Text(bucket.title)
                                        .font(.caption.weight(isSelected ? .bold : .medium).monospacedDigit())
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundStyle(isSelected ? .white : .secondary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                }
                                .buttonStyle(.plain)
                                .shelfGlass(
                                    isSelected ? .interactive(ShelfStyle.accent) : .interactive(nil),
                                    in: Capsule()
                                )
                                .shelfGlassID(bucket.id, in: rangeNamespace)
                            }

                            if let target = recommendedID {
                                Button {
                                    isSearchFocused = false
                                    ShelfHaptics.impact(.light)
                                    if let bucket = EpisodePickerEngine.bucketContaining(
                                        episodeID: target,
                                        in: allEpisodes,
                                        buckets: buckets
                                    ) {
                                        selectedBucket = bucket
                                    }
                                    withAnimation(.easeInOut(duration: 0.25)) {
                                        scrollProxy.scrollTo(target, anchor: .center)
                                    }
                                } label: {
                                    Label("К текущей", systemImage: "scope")
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundStyle(ShelfStyle.accent)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 7)
                                }
                                .buttonStyle(.plain)
                                .shelfGlass(.clear, in: Capsule())
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }
}

struct EpisodePickerRow: View {
    let anime: Anime
    let episode: Episode
    let isCurrent: Bool
    let onPlay: () -> Void

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    private var record: DownloadRecord? { downloads.records.first { $0.id == episode.id } }
    private var progress: PlaybackProgress? { library.progressFor(episode) }
    private var playable: Bool {
        downloads.localURL(episodeID: episode.id) != nil
            || episode.isStreamable
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onPlay) {
                HStack(spacing: 12) {
                    Image(systemName: leadingSymbol)
                        .font(.title2)
                        .foregroundStyle(isCurrent ? ShelfStyle.accent : (progress?.completed == true ? ShelfStyle.accent.opacity(0.75) : ShelfStyle.accent))

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(episodeNumberLabel)
                                .font(.subheadline.weight(isCurrent ? .bold : .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if isCurrent {
                                Text(L10n.t("Сейчас", "Now"))
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .shelfGlass(.tinted(ShelfStyle.accent), in: Capsule())
                            }
                        }

                        if let episodeName = trimmedEpisodeName {
                            Text(episodeName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.84))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }

                        HStack(spacing: 8) {
                            if let progress, progress.completed {
                                HStack(spacing: 5) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.green)
                                        .help(L10n.t("Просмотрено", "Watched"))
                                        .accessibilityLabel(L10n.t("Просмотрено", "Watched"))
                                    Text(WatchTimestampFormatter.shortDateTime(progress.completedAt ?? progress.updatedAt))
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            } else if let progress, progress.duration > 0, progress.seconds > 0 {
                                VStack(alignment: .leading, spacing: 3) {
                                    ProgressView(value: min(1, max(0, progress.seconds / progress.duration)))
                                        .tint(ShelfStyle.accent)
                                        .frame(maxWidth: 130)
                                    Text(WatchTimestampFormatter.label(for: progress))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            } else if !playable {
                                Text("Видео пока недоступно")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            // Only show positive/active download states inline with episode metadata;
                            // completed downloads use a compact icon instead of verbose text.
                            if let record, record.status != .failed {
                                if record.status == .completed {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(ShelfStyle.accent)
                                        .help(L10n.t("Доступно без сети", "Available offline"))
                                        .accessibilityLabel(L10n.t("Скачано", "Downloaded"))
                                } else {
                                    HStack(spacing: 4) {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .tint(.white)
                                        Text(activeDownloadLabel(for: record))
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.08), in: Capsule())
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!playable)

            // Failed download is shown strictly as a compact download-retry control,
            // clearly separated from episode playability.
            if let record, record.status == .failed {
                Button {
                    ShelfHaptics.impact(.medium)
                    downloads.retry(record)
                } label: {
                    Image(systemName: "arrow.down.circle.dotted")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                        .frame(width: 34, height: 34)
                        .background(Color.orange.opacity(0.14), in: Circle())
                        .overlay(Circle().strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .help("Загрузка не удалась — нажмите, чтобы повторить")
                .accessibilityLabel("Повторить загрузку: \(episode.title)")
            }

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
                    Button(L10n.t("Скачать", "Download"), systemImage: "arrow.down.circle") {
                        ShelfHaptics.impact(.medium)
                        downloads.enqueue(anime: anime, episode: episode)
                    }
                    .disabled(!episode.isStreamable)
                }
                if progress?.completed == true {
                    Button(L10n.t("Снять отметку просмотра", "Mark Unwatched"), systemImage: "circle") {
                        ShelfHaptics.impact(.light)
                        library.markUnwatched(episode)
                    }
                } else {
                    Button(L10n.t("Отметить просмотренным", "Mark Watched"), systemImage: "checkmark.circle") {
                        ShelfHaptics.success()
                        library.markWatched(episode, in: anime)
                        Task { await downloads.reconcile() }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.07), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Действия: \(episode.title)")
        }
        .padding(13)
        .background(
            isCurrent ? ShelfStyle.elevated : ShelfStyle.card,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isCurrent ? ShelfStyle.accent.opacity(0.45) : Color.white.opacity(0.06),
                    lineWidth: isCurrent ? 1.2 : 0.75
                )
        )
    }

    private var episodeNumberLabel: String {
        if episode.ordinal.isFinite && episode.ordinal >= 0 && episode.ordinal < 100_000 {
            return "Серия \(episode.ordinal.formatted(.number.precision(.fractionLength(0...1))))"
        }
        return "Серия ?"
    }

    private var trimmedEpisodeName: String? {
        guard let raw = episode.name?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var leadingSymbol: String {
        if isCurrent { return "waveform.circle.fill" }
        if progress?.completed == true { return "checkmark.circle.fill" }
        return "play.circle.fill"
    }

    private func activeDownloadLabel(for record: DownloadRecord) -> String {
        switch record.status {
        case .completed: return L10n.t("Скачано", "Downloaded")
        case .queued: return L10n.t("В очереди", "Queued")
        case .downloading: return "\(Int(min(1, max(0, record.progress)) * 100))%"
        case .failed: return ""
        }
    }
}
