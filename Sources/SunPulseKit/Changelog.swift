import Foundation

/// CHANGELOG.md, as bundled with the app: `## [x.y.z] - YYYY-MM-DD`, then `### 简体中文` and
/// `### English` bullet lists. Other lines (build notes, intro) are ignored.
public struct ChangelogEntry: Sendable, Equatable, Identifiable {
    public var version: String
    public var date: String
    public var zh: [String]
    public var en: [String]
    public var id: String { version }
    public func bullets(english: Bool) -> [String] { english ? (en.isEmpty ? zh : en) : (zh.isEmpty ? en : zh) }
}

public enum Changelog {
    public static func parse(_ text: String) -> [ChangelogEntry] {
        var out: [ChangelogEntry] = []
        var lang: String?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## [") {
                guard let close = line.firstIndex(of: "]") else { continue }
                let version = String(line[line.index(line.startIndex, offsetBy: 4)..<close])
                let rest = line[line.index(after: close)...].trimmingCharacters(in: CharacterSet(charactersIn: " -–—"))
                out.append(ChangelogEntry(version: version, date: rest, zh: [], en: []))
                lang = nil
            } else if line.hasPrefix("### ") {
                let h = line.dropFirst(4).lowercased()
                lang = h.contains("english") ? "en" : (h.contains("中文") || h.contains("zh")) ? "zh" : nil
            } else if line.hasPrefix("- "), !out.isEmpty, let lang {
                let b = String(line.dropFirst(2))
                if lang == "en" { out[out.count - 1].en.append(b) } else { out[out.count - 1].zh.append(b) }
            }
        }
        return out
    }

    /// Whether `version` has an entry (used by the release script's check, too).
    public static func hasEntry(_ version: String, in text: String) -> Bool {
        parse(text).contains { $0.version == version }
    }
}
