import Foundation

/// Soft breaks are for display only. Keep a single source ID and audio position
/// for each recognizer endpoint, including after partial-text corrections.
enum CaptionLayout {
    static let setting = "cue.sentenceBreaks.v1"
    private static let closers = Set("。！？!?；;…」』）)]】”’\"")
    private static let stops = Set("。！？!?；;…")
    private static let chineseLinks = ["但是", "不过", "然后", "所以", "而且", "接下来", "另外", "最后", "还有", "比如", "第二个", "第三个"]
    private static let abbreviations = Set(["dr","mr","ms","mrs","prof","jr","sr","vs","st","e.g","i.e","a.m","p.m","etc"])
    private static let englishLinks = Set(["however","because","but","then","finally","also","instead","next"])
    private static func isHan(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x3400...0x9fff).contains(v) || (0x20000...0x323af).contains(v)
    }
    private static func stopAtPeriod(_ a: [Character], _ i: Int) -> Bool {
        guard i > 0, i + 1 < a.count else { return false }
        let next = a[i + 1]
        if !next.isWhitespace && !isHan(next) && !closers.contains(next) { return false }
        if a[i-1] == "." { return true }
        var start = i
        while start > 0, i - start < 9, a[start-1].isASCII, a[start-1].isLetter || a[start-1] == "." { start -= 1 }
        let word = String(a[start..<i]).lowercased()
        return !(word.count == 1 || abbreviations.contains(word) || word.contains("."))
    }
    /// Never split a token, number, time, initialism or URL just to reach a
    /// target width. Let system line wrapping handle long unbroken strings.
    static func format(_ raw: String, enabled: Bool = true) -> String {
        guard enabled, !raw.isEmpty else { return raw }
        let a = Array(raw)
        var result = ""
        result.reserveCapacity(raw.utf8.count)
        var units = 0
        var boundary = false
        var space = false
        var inURL = false
        for i in a.indices {
            let c = a[i]
            if c.isNewline {
                result.append(c)
                units = 0; boundary = false; space = false; inURL = false
                continue
            }
            if c.isWhitespace {
                if !result.isEmpty { space = true }
                inURL = false
                continue
            }
            let next: Character? = i + 1 < a.count ? a[i+1] : nil
            let previous = i == 0 ? nil : a[i-1]
            let han = isHan(c)
            if c == "@" || (c == ":" && next == "/") { inURL = true }
            if han || "。！？；，".contains(c) { inURL = false }
            let continuation = closers.contains(c) || "、，,.：:".contains(c)
            var clause = false
            if units >= 30 && !continuation && !inURL {
                if han {
                    clause = chineseLinks.contains { $0.first == c && a[i...].starts(with: $0) }
                } else if space && c.isASCII && c.isLetter {
                    let word = a[i...].prefix(10).prefix { $0.isLetter }
                    clause = englishLinks.contains(String(word).lowercased())
                }
            }
            if (boundary && !continuation) || clause {
                if units > 0 { result.append("\n") }
                units = 0
                boundary = false
            } else if space && units > 0 && !continuation {
                let redundant = han && result.last.map { isHan($0) || "，。！？；、：".contains($0) } == true
                if !redundant { result.append(" "); units += 1 }
            }
            space = false
            result.append(c)
            units += c.isASCII ? 1 : 2
            if !inURL {
                let numeric = previous?.isNumber == true && next?.isNumber == true
                if stops.contains(c) || (c == "." && stopAtPeriod(a, i)) {
                    boundary = true
                } else if (c == "，" || c == ",") && !numeric &&
                          (units >= 28 || (units >= 20 && c == "，" && a.count - i > 4)) {
                    boundary = true
                }
            }
        }
        return result
    }
}

enum QuickReplies {
    static let listKey = "cue.replies.v1"
    static let instantKey = "cue.instantReply.v1"
    static let defaults = ["可以", "稍等一下", "请再说一遍"]
    static let limit = 24
    static let maxLength = 80
    static let initial = encoded(defaults)
    static func encoded(_ strings: [String]) -> Data {
        (try? JSONEncoder().encode(strings)) ?? Data()
    }
    static func decode(_ data: Data) -> [String] {
        (try? JSONDecoder().decode([String].self, from: data)) ?? defaults
    }
    static func clean(_ raw: String) -> String {
        raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .precomposedStringWithCanonicalMapping
    }
}
