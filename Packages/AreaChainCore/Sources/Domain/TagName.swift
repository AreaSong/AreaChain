import Foundation

/// 匹配键只用于查找和区分重名，用户提供的名称仍按原字样显示。
public enum TagName {
    public static func normalizedKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
