// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum AppLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case en
    case es

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system:
            return L10n.t(en: "System (automatic)", es: "Sistema (automático)")
        case .en:
            return "English"
        case .es:
            return "Español"
        }
    }
}

public enum ResolvedLanguage: String, Codable, Equatable, Sendable {
    case en
    case es
}

public enum L10n {
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var _preference: AppLanguage = .system

        var preference: AppLanguage {
            get { lock.withLock { _preference } }
            set { lock.withLock { _preference = newValue } }
        }
    }

    private static let state = State()

    public static var preference: AppLanguage {
        state.preference
    }

    public static func setPreference(_ preference: AppLanguage) {
        state.preference = preference
    }

    public static func resolve(
        _ preference: AppLanguage,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> ResolvedLanguage {
        switch preference {
        case .en:
            return .en
        case .es:
            return .es
        case .system:
            if let first = preferredLanguages.first?.lowercased(), first.hasPrefix("es") {
                return .es
            }
            return .en
        }
    }

    public static var current: ResolvedLanguage {
        resolve(preference)
    }

    public static func t(
        en: String,
        es: String,
        language: ResolvedLanguage? = nil
    ) -> String {
        switch language ?? current {
        case .en: return en
        case .es: return es
        }
    }
}
