import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var icloud: ICloudProgressSync
    @State private var cacheClearedNotice = false
    @State private var confirmDeleteAllDownloads = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 15) {
                    Image(systemName: "play.rectangle.on.rectangle.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                        .shelfGlass(.tinted(ShelfStyle.accent), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("AniShelf").font(.title2.bold())
                        Text("Личная библиотека аниме для iOS и macOS")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(ShelfStyle.card)

            Section {
                HStack(spacing: 12) {
                    Image(systemName: icloud.status.isAvailable ? "icloud.fill" : "icloud.slash")
                        .foregroundStyle(icloud.status.isAvailable ? ShelfStyle.accent : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Синхронизация прогресса")
                        Text(icloud.status.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(icloud.status.isAvailable ? "Активно" : "Локально")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .shelfGlass(
                            icloud.status.isAvailable ? .tinted(ShelfStyle.accent) : .clear,
                            in: Capsule()
                        )
                }
                Button("Синхронизировать сейчас") {
                    ShelfHaptics.impact(.light)
                    Task { await library.syncProgressWithICloud() }
                }
                .disabled(!icloud.status.isAvailable || icloud.status == .syncing)
            } header: {
                Text("iCloud Drive")
            } footer: {
                Text("Через iCloud Drive синхронизируется только прогресс просмотра (JSON). Скачанные видео хранятся исключительно на устройстве и исключены из резервных копий iCloud.")
            }
            .listRowBackground(ShelfStyle.card)

            Section("Просмотр и плеер") {
                Picker("Качество видео", selection: $library.preferences.quality) {
                    ForEach(VideoQuality.allCases) { quality in
                        Text(quality.title).tag(quality)
                    }
                }
                Toggle("Следующая серия автоматически", isOn: $library.preferences.autoPlayNext)
                Toggle("Автопропуск опенинга", isOn: $library.preferences.autoSkipIntro)
                Toggle("Автопропуск эндинга", isOn: $library.preferences.autoSkipOutro)
            }
            .listRowBackground(ShelfStyle.card)

            Section {
                Toggle("Загрузка по сотовой сети", isOn: $library.preferences.allowsCellular)
                Stepper(value: $library.preferences.lookAhead, in: 1...200) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Серий вперёд: \(library.preferences.lookAhead)")
                        Text("Для каждого тайтла на полке")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Slider(
                    value: Binding(
                        get: { Double(library.preferences.lookAhead) },
                        set: { library.preferences.lookAhead = Int($0) }
                    ),
                    in: 1...200,
                    step: 1
                )
                .accessibilityLabel("Количество серий для автозагрузки")
                .accessibilityValue("\(library.preferences.lookAhead)")

                Toggle(isOn: $library.preferences.autoCleanupWatched) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Автоочистка просмотренных")
                        Text("Удалять скачанную серию через 1 день после просмотра")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Button("Проверить новые серии") {
                    ShelfHaptics.impact(.light)
                    Task {
                        await library.refreshSubscriptions()
                        await downloads.reconcile()
                    }
                }
                .disabled(library.isRefreshing)
            } header: {
                Text("Загрузки")
            } footer: {
                Text("По умолчанию сохраняем до 50 следующих серий после последней просмотренной. Новые серии добавляются при обновлении полки. iOS сама выбирает время фонового обновления. Изменение качества применяется к новым загрузкам.")
            }
            .listRowBackground(ShelfStyle.card)

            Section("Хранилище") {
                LabeledContent("Загрузки на диске", value: DownloadStorageCalculator.formatted(downloads.totalDownloadedBytes))
                LabeledContent("Свободно на устройстве", value: DownloadStorageCalculator.formatted(downloads.deviceFreeBytes))

                Button("Удалить все загрузки", role: .destructive) {
                    confirmDeleteAllDownloads = true
                }
                .disabled(downloads.records.isEmpty)

                Button("Очистить кэш постеров") {
                    ShelfHaptics.impact(.light)
                    Task {
                        await ImageLoader.shared.clearCache()
                        cacheClearedNotice = true
                    }
                }
                if cacheClearedNotice {
                    Text("Кэш постеров очищен.")
                        .font(.caption)
                        .foregroundStyle(ShelfStyle.accent)
                }
            }
            .listRowBackground(ShelfStyle.card)

            Section {
                LabeledContent("Источник", value: "AniLiberty")
                LabeledContent("Платформа", value: platformLabel)
                Text("Без аккаунтов, рекламы и сторонней аналитики. Личное приложение для iOS и macOS.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("О приложении")
            }
            .listRowBackground(ShelfStyle.card)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .shelfBackground()
        .navigationTitle("Настройки")
        .onAppear { downloads.refreshStorageStats() }
        .confirmationDialog(
            "Удалить все загрузки?",
            isPresented: $confirmDeleteAllDownloads,
            titleVisibility: .visible
        ) {
            Button("Удалить все загрузки", role: .destructive) {
                ShelfHaptics.impact(.medium)
                downloads.removeAllDownloads()
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Активные загрузки будут отменены, а все скачанные серии (\(DownloadStorageCalculator.formatted(downloads.totalDownloadedBytes))) удалены с устройства.")
        }
        .onChange(of: library.preferences.lookAhead) { _, _ in
            Task { await downloads.reconcile() }
        }
        .onChange(of: library.preferences.allowsCellular) { _, _ in
            Task { await downloads.reconcile() }
        }
    }

    private var platformLabel: String {
        #if os(macOS)
        return "macOS"
        #else
        return "iOS / iPadOS"
        #endif
    }
}
