import SwiftUI
#if os(iOS)
import UIKit
#endif

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var icloud: ICloudProgressSync
    @EnvironmentObject private var notifications: EpisodeNotificationService
    @State private var cacheClearedNotice = false
    @State private var confirmDeleteAllDownloads = false
    @State private var testNotificationSent = false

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
                        Text(L10n.t("Личная библиотека аниме для iOS и macOS", "Personal anime library for iOS & macOS"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(ShelfStyle.card)

            Section {
                Picker(L10n.t("Язык", "Language"), selection: $library.preferences.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayTitle).tag(lang)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L10n.t("Основной цвет", "Accent Color"))
                        Spacer()
                        Text(library.preferences.accentTheme.displayTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(library.accentColor)
                    }

                    ScrollView(.horizontal, showsIndicators: true) {
                        HStack(spacing: 12) {
                            ForEach(AppAccentTheme.allCases) { theme in
                                let isSelected = library.preferences.accentTheme == theme
                                Button {
                                    ShelfHaptics.impact(.light)
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                        library.preferences.accentTheme = theme
                                    }
                                } label: {
                                    VStack(spacing: 5) {
                                        ZStack {
                                            Circle()
                                                .fill(theme.color)
                                                .frame(width: 36, height: 36)
                                                .overlay(
                                                    Circle()
                                                        .strokeBorder(
                                                            Color.white.opacity(isSelected ? 0.95 : 0.22),
                                                            lineWidth: isSelected ? 2.5 : 1
                                                        )
                                                )
                                                .shadow(color: theme.color.opacity(isSelected ? 0.55 : 0.2), radius: isSelected ? 6 : 2)
                                            if isSelected {
                                                Image(systemName: "checkmark")
                                                    .font(.caption.weight(.bold))
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                        Text(theme.displayTitle)
                                            .font(.caption2.weight(isSelected ? .semibold : .regular))
                                            .foregroundStyle(isSelected ? .white : .secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(minWidth: 54)
                                    .padding(.vertical, 4)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(theme.displayTitle)
                            }
                        }
                        .padding(.horizontal, 2)
                        .padding(.bottom, 8)
                    }
                    .scrollIndicators(.visible)
                }
                .padding(.vertical, 4)
            } header: {
                Text(L10n.t("Оформление", "Appearance"))
            }
            .listRowBackground(ShelfStyle.card)

            Section {
                HStack(spacing: 12) {
                    Image(systemName: icloud.status.isAvailable ? "icloud.fill" : "icloud.slash")
                        .foregroundStyle(icloud.status.isAvailable ? ShelfStyle.accent : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.t("Синхронизация прогресса", "Progress Sync"))
                        Text(icloud.status.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(icloud.status.isAvailable ? L10n.t("Активно", "Active") : L10n.t("Локально", "Local"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .shelfGlass(
                            icloud.status.isAvailable ? .tinted(ShelfStyle.accent) : .clear,
                            in: Capsule()
                        )
                }
                if icloud.status.isAvailable {
                    LabeledContent(
                        L10n.t("В облаке", "In iCloud"),
                        value: L10n.t(
                            "Полка: \(icloud.syncedTitlesCount) · История: \(icloud.syncedHistoryCount) · Закладки: \(icloud.syncedBookmarksCount)",
                            "Shelf: \(icloud.syncedTitlesCount) · History: \(icloud.syncedHistoryCount) · Bookmarks: \(icloud.syncedBookmarksCount)"
                        )
                    )
                }
                Button(L10n.t("Синхронизировать сейчас", "Sync Now")) {
                    ShelfHaptics.impact(.light)
                    Task { await library.syncProgressWithICloud() }
                }
                .disabled(!icloud.status.isAvailable || icloud.status == .syncing)
            } header: {
                Text("iCloud Drive")
            } footer: {
                Text(L10n.t(
                    "Через iCloud Drive синхронизируется только прогресс просмотра (JSON). Скачанные видео хранятся исключительно на устройстве и исключены из резервных копий iCloud.",
                    "Only watch progress (JSON) syncs via iCloud Drive. Downloaded videos stay strictly on-device and are excluded from iCloud backups."
                ))
            }
            .listRowBackground(ShelfStyle.card)

            Section {
                HStack(spacing: 12) {
                    Image(systemName: notificationStatusIcon)
                        .foregroundStyle(notificationStatusActive ? ShelfStyle.accent : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.t("Статус уведомлений", "Notification Status"))
                        Text(notificationStatusSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(notificationStatusPill)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .shelfGlass(
                            notificationStatusActive ? .tinted(ShelfStyle.accent) : .clear,
                            in: Capsule()
                        )
                }

                Toggle(L10n.t("Новые серии", "New Episodes"), isOn: $library.preferences.notifyNewEpisodes)

                Toggle(L10n.t("Напоминать по расписанию", "Airing Schedule Alerts"), isOn: $library.preferences.notifyAiringSchedule)
                    .disabled(!library.preferences.notifyNewEpisodes)

                if notifications.authorizationStatus == .denied {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("Доступ к уведомлениям отключён в системных настройках.", "Notification permission is disabled in system settings."))
                            .font(.caption)
                            .foregroundStyle(.orange)
                        #if os(iOS)
                        Button(L10n.t("Открыть настройки", "Open Settings")) {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        #endif
                    }
                }

                if notifications.scheduledAiringCount > 0 {
                    LabeledContent(L10n.t("Запланировано серий", "Scheduled Alerts"), value: "\(notifications.scheduledAiringCount)")
                }

                Button(L10n.t("Проверить уведомление", "Send Test Notification")) {
                    ShelfHaptics.impact(.light)
                    Task {
                        let sent = await notifications.sendTestNotification()
                        if sent {
                            testNotificationSent = true
                        }
                    }
                }

                if testNotificationSent {
                    Text(L10n.t("Тестовое уведомление придёт через 3 секунды", "Test notification will arrive in 3 seconds"))
                        .font(.caption)
                        .foregroundStyle(ShelfStyle.accent)
                }
            } header: {
                Text(L10n.t("Уведомления", "Notifications"))
            } footer: {
                Text(L10n.t(
                    "Мгновенные уведомления при появлении новой серии в выбранной озвучке при обновлении полки и напоминания по расписанию выхода онгоингов.",
                    "Instant alerts when a new episode appears in your dub during refresh, plus scheduled reminders from the ongoing airing calendar."
                ))
            }
            .listRowBackground(ShelfStyle.card)

            Section(L10n.t("Просмотр и плеер", "Playback & Player")) {
                Picker(L10n.t("Качество видео", "Video Quality"), selection: $library.preferences.quality) {
                    ForEach(VideoQuality.allCases) { quality in
                        Text(quality.title).tag(quality)
                    }
                }
                Toggle(L10n.t("Следующая серия автоматически", "Auto-Play Next Episode"), isOn: $library.preferences.autoPlayNext)
                Toggle(L10n.t("Автопропуск опенинга", "Auto-Skip Opening"), isOn: $library.preferences.autoSkipIntro)
                Toggle(L10n.t("Автопропуск эндинга", "Auto-Skip Ending"), isOn: $library.preferences.autoSkipOutro)
            }
            .listRowBackground(ShelfStyle.card)

            Section {
                #if os(iOS)
                Toggle(L10n.t("Загрузка по сотовой сети", "Cellular Downloads"), isOn: $library.preferences.allowsCellular)
                #endif
                Stepper(value: $library.preferences.lookAhead, in: 1...200) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.t("Серий вперёд: \(library.preferences.lookAhead)", "Look-Ahead Episodes: \(library.preferences.lookAhead)"))
                        Text(L10n.t("Для каждого тайтла на полке", "Per subscribed title"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Slider(
                    value: Binding(
                        get: { Double(library.preferences.lookAhead) },
                        set: { library.preferences.lookAhead = min(max(Int($0.rounded()), 1), 200) }
                    ),
                    in: 1...200
                )
                .labelsHidden()
                .accessibilityLabel(L10n.t("Количество серий для автозагрузки", "Look-ahead download count"))
                .accessibilityValue("\(library.preferences.lookAhead)")

                Toggle(isOn: $library.preferences.autoCleanupWatched) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.t("Автоочистка просмотренных", "Auto-Clean Watched"))
                        Text(L10n.t("Удалять скачанную серию через 1 день после просмотра", "Remove downloaded episodes 1 day after watching"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Button(L10n.t("Проверить новые серии", "Check for New Episodes")) {
                    ShelfHaptics.impact(.light)
                    Task {
                        await library.refreshSubscriptions()
                        await downloads.reconcile()
                    }
                }
                .disabled(library.isRefreshing)
            } header: {
                Text(L10n.t("Загрузки", "Downloads"))
            } footer: {
                Text(L10n.t(
                    "По умолчанию сохраняем до 50 следующих серий после последней просмотренной. Новые серии добавляются при обновлении полки.",
                    "By default, up to 50 upcoming episodes after your last watched episode are queued automatically."
                ))
            }
            .listRowBackground(ShelfStyle.card)

            Section(L10n.t("Хранилище", "Storage")) {
                LabeledContent(L10n.t("Загрузки на диске", "Downloaded"), value: DownloadStorageCalculator.formatted(downloads.totalDownloadedBytes))
                LabeledContent(L10n.t("Свободно на устройстве", "Free Space"), value: DownloadStorageCalculator.formatted(downloads.deviceFreeBytes))

                Button(L10n.t("Удалить все загрузки", "Delete All Downloads"), role: .destructive) {
                    confirmDeleteAllDownloads = true
                }
                .disabled(downloads.records.isEmpty)

                Button(L10n.t("Очистить кэш постеров", "Clear Poster Cache")) {
                    ShelfHaptics.impact(.light)
                    Task {
                        await ImageLoader.shared.clearCache()
                        cacheClearedNotice = true
                    }
                }
                if cacheClearedNotice {
                    Text(L10n.t("Кэш постеров очищен.", "Poster cache cleared."))
                        .font(.caption)
                        .foregroundStyle(ShelfStyle.accent)
                }
            }
            .listRowBackground(ShelfStyle.card)

            Section {
                LabeledContent(L10n.t("Источник", "Sources"), value: "AniLiberty · Kodik")
                LabeledContent(L10n.t("Платформа", "Platform"), value: platformLabel)
                Text(L10n.t(
                    "Без аккаунтов, рекламы и сторонней аналитики. Личное приложение для iOS и macOS.",
                    "No accounts, ads, or third-party analytics. Personal native app for iOS & macOS."
                ))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text(L10n.t("О приложении", "About"))
            }
            .listRowBackground(ShelfStyle.card)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .shelfBackground()
        .navigationTitle(L10n.t("Настройки", "Settings"))
        .onAppear {
            downloads.refreshStorageStats()
            Task { await notifications.refreshStatus() }
        }
        .onChange(of: library.preferences.notifyNewEpisodes) { _, isEnabled in
            Task {
                if isEnabled && notifications.authorizationStatus == .notDetermined {
                    _ = await notifications.requestAuthorizationIfNeeded()
                }
                await library.rescheduleAiringNotifications(forceRefreshSchedule: false)
            }
        }
        .onChange(of: library.preferences.notifyAiringSchedule) { _, _ in
            Task {
                await library.rescheduleAiringNotifications(forceRefreshSchedule: false)
            }
        }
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

    private var notificationStatusActive: Bool {
        library.preferences.notifyNewEpisodes && notifications.isAuthorized
    }

    private var notificationStatusIcon: String {
        notificationStatusActive ? "bell.badge.fill" : "bell.slash"
    }

    private var notificationStatusPill: String {
        if notifications.authorizationStatus == .denied {
            return L10n.t("Нет доступа", "Denied")
        }
        if !library.preferences.notifyNewEpisodes {
            return L10n.t("Выключено", "Off")
        }
        return notifications.isAuthorized ? L10n.t("Активно", "Active") : L10n.t("Не запрошено", "Not Asked")
    }

    private var notificationStatusSubtitle: String {
        if notifications.authorizationStatus == .denied {
            return L10n.t("Разрешите уведомления в настройках системы", "Enable notifications in system settings")
        }
        if !library.preferences.notifyNewEpisodes {
            return L10n.t("Уведомления о новых сериях отключены", "New episode notifications are off")
        }
        return notifications.isAuthorized
            ? L10n.t("Уведомления разрешены системой", "Notifications allowed by system")
            : L10n.t("Запросим разрешение при включении или проверке", "Permission requested when enabled or tested")
    }

    private var platformLabel: String {
        #if os(macOS)
        return "macOS"
        #else
        return "iOS / iPadOS"
        #endif
    }
}
