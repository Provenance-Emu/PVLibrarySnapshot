import Foundation

/// Shared text record for tap-to-play tags. Launch URLs and NFC sessions belong to the host.
public enum GameTagText {
    public static let language = "en"

    /// The title is the final field and may itself contain semicolons or equals signs.
    public static func body(bundleID: String, title: String) -> String {
        "app=\(bundleID);title=\(title)"
    }

    /// Preserve empty fields, whitespace and everything after the first title key.
    public static func fields(_ text: String) -> (app: String?, title: String?) {
        var app: String?
        var rest = text[...]
        while !rest.isEmpty {
            if rest.hasPrefix("title=") {
                return (app, String(rest.dropFirst("title=".count)))
            }
            let field = rest.prefix { $0 != ";" }
            if field.hasPrefix("app=") {
                app = String(field.dropFirst("app=".count))
            }
            rest = rest[field.endIndex...].drop { $0 == ";" }
        }
        return (app, nil)
    }

    /// Older field-delimited tags allow whitespace and treat every semicolon as a separator.
    public static func delimitedFields(_ text: String) -> (app: String?, title: String?) {
        var app: String?
        var title: String?
        for part in text.split(separator: ";") {
            guard let separator = part.firstIndex(of: "=") else { continue }
            let key = part[..<separator].trimmingCharacters(in: .whitespaces)
            let value = part[part.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "app": app = value
            case "title": title = value
            default: continue
            }
        }
        return (app, title)
    }

    /// Longest title prefix that fits an English UTF-8 NDEF Text record with no identifier.
    /// Pass the bytes left after reserving the URI. Nil means omit the text record entirely.
    public static func fittingBody(bundleID: String, title: String, availableBytes: Int) -> String? {
        let prefix = body(bundleID: bundleID, title: "")
        // Flags, type length, and 'T' consume three bytes. Payload length takes one
        // byte through 255 bytes and four above that. Status and language are payload.
        let shortHeader = 4
        let longHeader = 7
        guard availableBytes >= shortHeader else { return nil }
        let payloadLimit = max(min(255, availableBytes - shortHeader), availableBytes - longHeader)
        var remaining = payloadLimit - 1 - language.utf8.count - prefix.utf8.count
        guard remaining >= 0 else { return nil }
        var end = title.startIndex
        while end < title.endIndex {
            let next = title.index(after: end)
            let size = title[end..<next].utf8.count
            guard size <= remaining else { break }
            remaining -= size
            end = next
        }
        return prefix + title[..<end]
    }
}
