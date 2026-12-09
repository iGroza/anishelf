import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    var body: some View {
        Form {
            Section {
                HStack(spacing: 15) {
                    Image(systemName: "play.rectangle.on.rectangle.fill")
                        .font(.largeTitle).foregroundStyle(ShelfStyle.accent)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("AniShelf").font(.title2.bold())
                        Text("Ваши истории. В вашем темпе.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 8)
            }
            .listRowBackground(ShelfStyle.card)
            Section("Просмотр") {
                Picker("Качество видео", selection: $library.preferences.quality) {
                    ForEach(VideoQuality.allCases) { quality in
                        Text(quality.title).tag(quality)
                    }
                }
                Toggle("Следующая серия автоматически", isOn: $library.preferences.autoPlayNext)
            }
            .listRowBackground(ShelfStyle.card)
            Section {
                Toggle("Загрузка по сотовой сети", isOn: $library.preferences.allowsCellular)
                Stepper(value: $library.preferences.lookAhead, in: 1...200) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Серий вперёд: \(library.preferences.lookAhead)")
                        Text("Для каждого тайтла на полке")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Slider(value: Binding(
                    get: { Double(library.preferences.lookAhead) },
                    set: { library.preferences.lookAhead = Int($0) }
                ), in: 1...200, step: 1)
                .accessibilityLabel("Количество серий для автозагрузки")
                .accessibilityValue("\(library.preferences.lookAhead)")
                Button("Проверить новые серии") {
                    Task {
                        await library.refreshSubscriptions()
                        await downloads.reconcile()
                    }
                }
                .disabled(library.isRefreshing)
            } header: {
                Text("Загрузки")
            } footer: {
                Text("По умолчанию сохраняем 50 следующих серий после последней просмотренной. Новые серии добавляются при обновлении полки. iOS определяет время фоновой работы. Изменение качества применяется к новым загрузкам; скачанные файлы не заменяются.")
            }
            .listRowBackground(ShelfStyle.card)
            Section {
                LabeledContent("Источник", value: "AniLiberty")
                Text("Без аккаунтов, рекламы и сторонней аналитики. История просмотра и полка хранятся на этом устройстве.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("О приложении") }
            .listRowBackground(ShelfStyle.card)
        }
        .scrollContentBackground(.hidden)
        .shelfBackground()
        .navigationTitle("Настройки")
        .onChange(of: library.preferences.lookAhead) { _, _ in
            Task { await downloads.reconcile() }
        }
        .onChange(of: library.preferences.allowsCellular) { _, _ in
            Task { await downloads.reconcile() }
        }
    }
}
