import Foundation

/// Produces unique, Windows-safe zip entry names.
public struct EntryNamer {
    private var used = Set<String>()
    private let maxLength: Int

    public init(maxLength: Int = 180) {
        self.maxLength = maxLength
    }

    private static let illegal: Set<Character> = ["<", ">", ":", "\"", "/", "\\", "|", "?", "*"]
    private static let reserved: Set<String> = {
        var s: Set<String> = ["CON", "PRN", "AUX", "NUL"]
        for i in 1...9 { s.insert("COM\(i)"); s.insert("LPT\(i)") }
        return s
    }()

    /// Marks a name as taken (used when resuming, for entries already in finalized parts).
    public mutating func reserve(_ name: String) {
        used.insert(name.lowercased())
    }

    /// Returns a sanitized name, unique (case-insensitively) among all names returned so far.
    public mutating func uniqueName(for original: String) -> String {
        let (base, ext) = Self.split(Self.sanitize(original))
        var stem = base
        let extPart = ext.isEmpty ? "" : "." + ext
        if stem.count + extPart.count > maxLength {
            stem = String(stem.prefix(max(1, maxLength - extPart.count)))
        }
        var candidate = stem + extPart
        var n = 2
        while used.contains(candidate.lowercased()) {
            candidate = "\(stem)_\(n)\(extPart)"
            n += 1
        }
        used.insert(candidate.lowercased())
        return candidate
    }

    static func sanitize(_ name: String) -> String {
        var cleaned = String(name.map { ch -> Character in
            if illegal.contains(ch) { return "_" }
            if ch.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return "_" }
            return ch
        })
        while let last = cleaned.last, last == "." || last == " " { cleaned.removeLast() }
        while let first = cleaned.first, first == " " { cleaned.removeFirst() }
        if cleaned.isEmpty { cleaned = "file" }
        let (stem, _) = split(cleaned)
        if reserved.contains(stem.uppercased()) { cleaned = "_" + cleaned }
        return cleaned
    }

    private static func split(_ name: String) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[name.index(after: dot)...]))
    }
}
