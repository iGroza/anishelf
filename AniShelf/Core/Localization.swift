import Foundation
import SwiftUI

enum AppLanguage: String, Codable, CaseIterable, Identifiable {
    case system
    case ru
    case en

    var id: String { rawValue }

    var resolvedIsEnglish: Bool {
        switch self {
        case .ru:
            return false
        case .en:
            return true
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "ru"
            return !preferred.hasPrefix("ru")
        }
    }

    var locale: Locale {
        switch self {
        case .system: return .autoupdatingCurrent
        case .ru: return Locale(identifier: "ru_RU")
        case .en: return Locale(identifier: "en_US")
        }
    }

    var displayTitle: String {
        switch self {
        case .system: return L10n.t("Системный", "System")
        case .ru: return "Русский"
        case .en: return "English"
        }
    }
}

enum AppAccentTheme: String, Codable, CaseIterable, Identifiable {
    case teal
    case indigo
    case violet
    case rose
    case coral
    case amber
    case emerald
    case sky

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .teal: return Color(red: 0.176, green: 0.831, blue: 0.749)    // #2DD4BF
        case .indigo: return Color(red: 0.388, green: 0.400, blue: 0.945)  // #6366F1
        case .violet: return Color(red: 0.659, green: 0.333, blue: 0.969)  // #A855F7
        case .rose: return Color(red: 0.957, green: 0.247, blue: 0.369)    // #F43F5E
        case .coral: return Color(red: 0.984, green: 0.443, blue: 0.369)   // #FB715E
        case .amber: return Color(red: 0.961, green: 0.620, blue: 0.043)   // #F59E0B
        case .emerald: return Color(red: 0.063, green: 0.725, blue: 0.506) // #10B981
        case .sky: return Color(red: 0.220, green: 0.741, blue: 0.973)     // #38BDF8
        }
    }

    var secondaryColor: Color {
        switch self {
        case .teal: return Color(red: 0.22, green: 0.62, blue: 0.94)
        case .indigo: return Color(red: 0.54, green: 0.36, blue: 0.96)
        case .violet: return Color(red: 0.85, green: 0.35, blue: 0.85)
        case .rose: return Color(red: 0.98, green: 0.45, blue: 0.52)
        case .coral: return Color(red: 0.98, green: 0.64, blue: 0.32)
        case .amber: return Color(red: 0.96, green: 0.45, blue: 0.20)
        case .emerald: return Color(red: 0.18, green: 0.82, blue: 0.72)
        case .sky: return Color(red: 0.32, green: 0.52, blue: 0.96)
        }
    }

    var displayTitle: String {
        switch self {
        case .teal: return L10n.t("Бирюзовый", "Teal")
        case .indigo: return L10n.t("Индиго", "Indigo")
        case .violet: return L10n.t("Фиолетовый", "Violet")
        case .rose: return L10n.t("Розовый", "Rose")
        case .coral: return L10n.t("Коралловый", "Coral")
        case .amber: return L10n.t("Янтарный", "Amber")
        case .emerald: return L10n.t("Изумрудный", "Emerald")
        case .sky: return L10n.t("Небесный", "Sky")
        }
    }
}

enum L10n {
    private static let lock = NSLock()
    private static var _currentLanguage: AppLanguage = .system

    static var currentLanguage: AppLanguage {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _currentLanguage
        }
        set {
            lock.lock()
            _currentLanguage = newValue
            lock.unlock()
        }
    }

    static var isEnglish: Bool {
        currentLanguage.resolvedIsEnglish
    }

    static func t(_ ru: String, _ en: String, language: AppLanguage? = nil) -> String {
        let lang = language ?? currentLanguage
        return lang.resolvedIsEnglish ? en : ru
    }
}
