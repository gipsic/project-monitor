import Foundation

enum Lang {
    /// "auto" follows the macOS language list.
    static var isThai: Bool {
        switch UserDefaults.standard.string(forKey: "lang") ?? "auto" {
        case "th": return true
        case "en": return false
        default: return Locale.preferredLanguages.first?.hasPrefix("th") ?? false
        }
    }
}

func L(_ th: String, _ en: String) -> String { Lang.isThai ? th : en }
