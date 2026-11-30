import Foundation

/// Lightweight locale helper that automatically selects Simplified Chinese or English
/// based on the user's macOS preferred system language.
enum L10n {
    static var isChinese: Bool {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
    }

    static func t(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }
}
