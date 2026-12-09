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
    case mint
    case emerald
    case lime
    case cyan
    case sky
    case cobalt
    case indigo
    case violet
    case purple
    case magenta
    case pink
    case rose
    case coral
    case orange
    case amber

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .teal: return Color(red: 0.176, green: 0.831, blue: 0.749)    // #2DD4BF
        case .mint: return Color(red: 0.204, green: 0.902, blue: 0.710)    // #34E6B5
        case .emerald: return Color(red: 0.063, green: 0.725, blue: 0.506) // #10B981
        case .lime: return Color(red: 0.518, green: 0.800, blue: 0.086)    // #84CC16
        case .cyan: return Color(red: 0.024, green: 0.714, blue: 0.831)    // #06B6D4
        case .sky: return Color(red: 0.220, green: 0.741, blue: 0.973)     // #38BDF8
        case .cobalt: return Color(red: 0.145, green: 0.388, blue: 0.922)  // #2563EB
        case .indigo: return Color(red: 0.388, green: 0.400, blue: 0.945)  // #6366F1
        case .violet: return Color(red: 0.545, green: 0.361, blue: 0.965)  // #8B5CF6
        case .purple: return Color(red: 0.659, green: 0.333, blue: 0.969)  // #A855F7
        case .magenta: return Color(red: 0.851, green: 0.275, blue: 0.937) // #D946EF
        case .pink: return Color(red: 0.925, green: 0.282, blue: 0.600)    // #EC4899
        case .rose: return Color(red: 0.957, green: 0.247, blue: 0.369)    // #F43F5E
        case .coral: return Color(red: 0.984, green: 0.443, blue: 0.369)   // #FB715E
        case .orange: return Color(red: 0.976, green: 0.451, blue: 0.086)  // #F97316
        case .amber: return Color(red: 0.961, green: 0.620, blue: 0.043)   // #F59E0B
        }
    }

    var secondaryColor: Color {
        switch self {
        case .teal: return Color(red: 0.22, green: 0.62, blue: 0.94)
        case .mint: return Color(red: 0.16, green: 0.78, blue: 0.85)
        case .emerald: return Color(red: 0.18, green: 0.82, blue: 0.72)
        case .lime: return Color(red: 0.24, green: 0.76, blue: 0.44)
        case .cyan: return Color(red: 0.22, green: 0.54, blue: 0.96)
        case .sky: return Color(red: 0.32, green: 0.52, blue: 0.96)
        case .cobalt: return Color(red: 0.36, green: 0.58, blue: 0.98)
        case .indigo: return Color(red: 0.54, green: 0.36, blue: 0.96)
        case .violet: return Color(red: 0.74, green: 0.36, blue: 0.94)
        case .purple: return Color(red: 0.85, green: 0.35, blue: 0.85)
        case .magenta: return Color(red: 0.95, green: 0.32, blue: 0.66)
        case .pink: return Color(red: 0.96, green: 0.38, blue: 0.54)
        case .rose: return Color(red: 0.98, green: 0.45, blue: 0.52)
        case .coral: return Color(red: 0.98, green: 0.64, blue: 0.32)
        case .orange: return Color(red: 0.98, green: 0.66, blue: 0.22)
        case .amber: return Color(red: 0.96, green: 0.45, blue: 0.20)
        }
    }

    var displayTitle: String {
        switch self {
        case .teal: return L10n.t("Бирюзовый", "Teal")
        case .mint: return L10n.t("Мятный", "Mint")
        case .emerald: return L10n.t("Изумрудный", "Emerald")
        case .lime: return L10n.t("Лаймовый", "Lime")
        case .cyan: return L10n.t("Циан", "Cyan")
        case .sky: return L10n.t("Небесный", "Sky")
        case .cobalt: return L10n.t("Кобальт", "Cobalt")
        case .indigo: return L10n.t("Индиго", "Indigo")
        case .violet: return L10n.t("Фиолетовый", "Violet")
        case .purple: return L10n.t("Пурпурный", "Purple")
        case .magenta: return L10n.t("Маджента", "Magenta")
        case .pink: return L10n.t("Фуксия", "Pink")
        case .rose: return L10n.t("Розовый", "Rose")
        case .coral: return L10n.t("Коралловый", "Coral")
        case .orange: return L10n.t("Оранжевый", "Orange")
        case .amber: return L10n.t("Янтарный", "Amber")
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
