import Foundation

enum TitleNormalizer {
    /// Lowercase, no diacritics or punctuation, single spaces; drops "(Deluxe...)"-style
    /// suffixes and a leading "the".
    static func normalize(_ s: String) -> String {
        var t = s
        let marks = ["deluxe", "remaster", "expanded", "anniversary", "edition"]
        while let r = t.range(of: #"\s*[\(\[][^\)\]]*[\)\]]\s*$"#, options: .regularExpression),
              marks.contains(where: { t[r].lowercased().contains($0) }) {
            t.removeSubrange(r)
        }
        // Also drop an unbracketed " - Remastered 2011" style tail.
        if let r = t.range(of: #"\s+-\s+[^-]*(remaster|deluxe|expanded|anniversary|edition)[^-]*$"#,
                           options: [.regularExpression, .caseInsensitive]) {
            t.removeSubrange(r)
        }
        t = t.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en_US"))
        t = String(t.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
        var words = t.split(separator: " ").map(String.init)
        if words.first == "the", words.count > 1 { words.removeFirst() }
        return words.joined(separator: " ")
    }
}
