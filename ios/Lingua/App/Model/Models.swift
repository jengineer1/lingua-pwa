import Foundation

/* Lesson package format, unchanged from the PC pipeline (package.py).
 *
 *   manifest.json   what this lesson is
 *   lesson.json     segments, tokens, phrases
 *   media.mp4/.m4a  H.264/AAC, faststart
 *
 * Field names match the JSON exactly so existing .lpkg files import as-is.
 */

/* The PWA reads these files with JSON.parse and never checks types, so a
 * package it accepts can hold a number where a string is expected, a string
 * where a number is, null in place of a list, and so on. Decoding here is
 * just as forgiving: each field takes whatever type it can sensibly read,
 * and a token or sentence that can't be read at all is skipped rather than
 * failing the whole lesson.
 */

struct Manifest: Codable, Equatable {
    var format: Int?
    var id: String
    var title: String
    var language: String
    var kind: String              // "video" or "audio"
    var duration: Double
    var media: String
    var segments: Int?
    var series: String?
    var chapter: Int?
    var source_filename: String?

    // Overrides layered on top from "meta" events (rename, series, trim).
    // Not part of the package; never written back into it.
    var trimIn: Double?
    var trimOut: Double?

    var isAudio: Bool { kind == "audio" }

    enum CodingKeys: String, CodingKey {
        case format, id, title, language, kind, duration, media, segments,
             series, chapter, source_filename, trimIn, trimOut
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.str(.id), !id.isEmpty else {
            throw AppError("manifest.json has no lesson id")
        }
        guard let media = c.str(.media), !media.isEmpty else {
            throw AppError("manifest.json doesn't name the media file")
        }
        self.id = id
        self.media = media
        format = c.int(.format)
        title = c.str(.title) ?? id
        language = c.str(.language) ?? "es"
        kind = c.str(.kind) ?? (media.lowercased().hasSuffix(".m4a") ? "audio" : "video")
        duration = c.num(.duration) ?? 0
        segments = c.int(.segments)
        series = c.str(.series)
        chapter = c.int(.chapter)
        source_filename = c.str(.source_filename)
        trimIn = c.num(.trimIn)
        trimOut = c.num(.trimOut)
    }
}

struct LessonDoc: Codable {
    var segments: [Segment]

    init(segments: [Segment]) { self.segments = segments }

    enum CodingKeys: String, CodingKey { case segments }

    init(from decoder: Decoder) throws {
        // Normally {"segments": [...]}; a bare list of sentences also works.
        if let c = try? decoder.container(keyedBy: CodingKeys.self) {
            segments = c.list(Segment.self, .segments)
        } else {
            segments = (try decoder.singleValueContainer().decode([Lossy<Segment>].self)).compactMap(\.value)
        }
    }
}

struct Segment: Codable, Identifiable {
    var id: Int?
    var start: Double?
    var end: Double?
    var text: String
    var translation: String?
    var tokens: [Token]
    var phrases: [Phrase]?

    enum CodingKeys: String, CodingKey {
        case id, start, end, text, translation, tokens, phrases
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.int(.id)
        start = c.num(.start)
        end = c.num(.end)
        text = c.str(.text) ?? ""
        translation = c.str(.translation)
        let n = text.unicodeScalars.count
        // A word whose span falls outside its sentence would crash the
        // transcript later, so it is dropped here.
        tokens = c.list(Token.self, .tokens).filter {
            $0.start_char >= 0 && $0.start_char <= $0.end_char && $0.end_char <= n
        }
        let ph = c.list(Phrase.self, .phrases).filter {
            $0.start_char >= 0 && $0.start_char <= $0.end_char && $0.end_char <= n
        }
        phrases = ph.isEmpty ? nil : ph
    }
}

struct Token: Codable {
    var surface: String
    var start_char: Int
    var end_char: Int
    var start: Double?
    var end: Double?
    var lemma: String?
    var pos: String?
    var gloss: String?
    var article: String?
    var note: String?
    var gloss_override: String?
    var override_note: String?
    var interpolated: Bool?

    enum CodingKeys: String, CodingKey {
        case surface, start_char, end_char, start, end, lemma, pos, gloss,
             article, note, gloss_override, override_note, interpolated
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let a = c.int(.start_char), let b = c.int(.end_char) else {
            throw AppError("word without a position")
        }
        start_char = a
        end_char = b
        surface = c.str(.surface) ?? ""
        start = c.num(.start)
        end = c.num(.end)
        lemma = c.str(.lemma)
        pos = c.str(.pos)
        gloss = c.str(.gloss)
        article = c.str(.article)
        note = c.str(.note)
        gloss_override = c.str(.gloss_override)
        override_note = c.str(.override_note)
        // The pipeline has written this as both a bool and 0/1 at times.
        interpolated = c.flag(.interpolated)
    }
}

struct Phrase: Codable {
    var start_char: Int
    var end_char: Int
    var surface: String
    var gloss: String?
    var note: String?

    enum CodingKeys: String, CodingKey { case start_char, end_char, surface, gloss, note }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let a = c.int(.start_char), let b = c.int(.end_char) else {
            throw AppError("phrase without a position")
        }
        start_char = a
        end_char = b
        surface = c.str(.surface) ?? ""
        gloss = c.str(.gloss)
        note = c.str(.note)
    }
}

/* ---- forgiving JSON reads --------------------------------------------------- */

/// One element of a list that is skipped, not fatal, when it can't be read.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension KeyedDecodingContainer {
    /// A number, from a JSON number, a numeric string or a bool.
    func num(_ k: Key) -> Double? {
        if let d = try? decodeIfPresent(Double.self, forKey: k) { return d.isFinite ? d : nil }
        if let s = try? decodeIfPresent(String.self, forKey: k) {
            let v = Double(s.trimmingCharacters(in: .whitespaces))
            return (v?.isFinite ?? false) ? v : nil
        }
        if let b = try? decodeIfPresent(Bool.self, forKey: k) { return b ? 1 : 0 }
        return nil
    }

    func int(_ k: Key) -> Int? {
        guard let d = num(k), abs(d) < 1e15 else { return nil }
        return Int(d.rounded())
    }

    /// Text, from a string, or a number or bool written as text.
    func str(_ k: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: k) { return s }
        if let d = try? decodeIfPresent(Double.self, forKey: k), d.isFinite {
            return d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(d)
        }
        if let b = try? decodeIfPresent(Bool.self, forKey: k) { return b ? "true" : "false" }
        return nil
    }

    /// True or false, from a bool, 0/1, or "true"/"false".
    func flag(_ k: Key) -> Bool? {
        if let b = try? decodeIfPresent(Bool.self, forKey: k) { return b }
        if let d = try? decodeIfPresent(Double.self, forKey: k) { return d != 0 }
        if let s = try? decodeIfPresent(String.self, forKey: k) {
            return ["true", "1", "yes"].contains(s.lowercased())
        }
        return nil
    }

    /// A list, skipping anything in it that can't be read. Missing or null is empty.
    func list<T: Decodable>(_ t: T.Type, _ k: Key) -> [T] {
        guard let l = try? decodeIfPresent([Lossy<T>].self, forKey: k) else { return [] }
        return l.compactMap(\.value)
    }
}

/// The bytes of a package's JSON file as the PWA reads them: its
/// Blob.text() decodes UTF-8, swaps any bad byte for U+FFFD and drops a
/// leading byte-order mark, and JSON.parse then sees clean text.
func jsonText(_ d: Data) -> Data {
    var scalars = String(decoding: d, as: UTF8.self).unicodeScalars[...]
    if scalars.first == "\u{FEFF}" { scalars = scalars.dropFirst() }
    var s = String(String.UnicodeScalarView(scalars))
    while let last = s.unicodeScalars.last, last == "\u{0}" { s.unicodeScalars.removeLast() }
    return Data(s.utf8)
}

/// A decoding failure in words: which file, which field, what was wrong.
/// With the file's bytes, an unreadable file also says how big it is and
/// how it starts and ends, which is usually enough to see what went wrong.
func describeDecodeError(_ error: Error, file: String, data: Data? = nil) -> String {
    func path(_ p: [CodingKey]) -> String {
        var out = ""
        for key in p {
            if let i = key.intValue { out += "[\(i)]" } else { out += (out.isEmpty ? "" : ".") + key.stringValue }
        }
        return out
    }
    switch error {
    case DecodingError.dataCorrupted(let c):
        let under = (c.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
        var out = "\(file) isn't valid JSON"
        let why = [c.debugDescription, under ?? ""].filter { !$0.isEmpty }.joined(separator: " / ")
        if !why.isEmpty { out += ": " + why }
        if !c.codingPath.isEmpty { out += " at " + path(c.codingPath) }
        if let d = data {
            func show(_ b: Data) -> String {
                String(decoding: b, as: UTF8.self)
                    .replacingOccurrences(of: "\n", with: " ")
                    .unicodeScalars.map { $0.value < 32 ? "·" : String($0) }.joined()
            }
            func hex(_ b: Data) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }
            out += "\n\n\(d.count) bytes"
            out += "\nStarts: " + show(d.prefix(60)) + "\n(" + hex(d.prefix(12)) + ")"
            out += "\nEnds: " + show(d.suffix(40)) + "\n(" + hex(d.suffix(8)) + ")"
        }
        return out
    case DecodingError.typeMismatch(_, let c), DecodingError.valueNotFound(_, let c):
        return "\(file): unexpected value at \(path(c.codingPath))"
    case DecodingError.keyNotFound(let k, let c):
        return "\(file): missing \(path(c.codingPath + [k]))"
    case let e as AppError:
        return "\(file): \(e.localizedDescription)"
    default:
        return "\(file): \(error.localizedDescription)"
    }
}

enum WordStatus: String, CaseIterable {
    case new, learning, known, ignore
}

/// The part of a lesson the library needs, without holding every transcript
/// in memory: sentence midpoints and the lemmas in each.
struct LessonSummary {
    struct Seg { var mid: Double?; var lemmas: [String] }
    var segs: [Seg]

    init(doc: LessonDoc) {
        segs = doc.segments.map { s in
            let mid: Double? = (s.start != nil && s.end != nil) ? (s.start! + s.end!) / 2 : nil
            return Seg(mid: mid, lemmas: s.tokens.compactMap { $0.lemma })
        }
    }
}

struct LibraryItem: Identifiable {
    var base: Manifest            // as packaged
    var man: Manifest             // with renames, series and trim applied
    var summary: LessonSummary
    var id: String { man.id }
}

/* ---- trim: keep only part of a lesson ------------------------------------
 * Non-destructive, as in the PWA: an in and out time stored as a lesson
 * override. A sentence counts as inside when its midpoint is.
 */
struct Trim {
    var a: Double
    var b: Double
    var on: Bool

    init(_ man: Manifest) {
        a = man.trimIn ?? 0
        b = man.trimOut ?? (man.duration > 0 ? man.duration : 1e9)
        on = man.trimIn != nil || man.trimOut != nil
    }

    func contains(start: Double?, end: Double?) -> Bool {
        guard on, let s = start, let e = end else { return true }
        let mid = (s + e) / 2
        return mid >= a && mid <= b
    }
}

/* ---- flashcards ---------------------------------------------------------- */

struct Card: Codable, Identifiable {
    var id: Int
    var front: String
    var back: String
    var note: String
    var audio: String?
    var lang: String
    var source: String?
    var created: Double

    init(id: Int, front: String, back: String, note: String, audio: String?,
         lang: String, source: String?, created: Double) {
        self.id = id; self.front = front; self.back = back; self.note = note
        self.audio = audio; self.lang = lang; self.source = source; self.created = created
    }

    // Lenient, because older PWA cards may lack some fields.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(Int.self, forKey: .id)) ?? 0
        front = (try? c.decode(String.self, forKey: .front)) ?? ""
        back = (try? c.decode(String.self, forKey: .back)) ?? ""
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        audio = try? c.decode(String.self, forKey: .audio)
        lang = (try? c.decode(String.self, forKey: .lang)) ?? "es"
        source = try? c.decode(String.self, forKey: .source)
        created = (try? c.decode(Double.self, forKey: .created)) ?? Date().timeIntervalSince1970 * 1000
    }
}

/* ---- time helpers --------------------------------------------------------- */

enum TimeFmt {
    /// "1:30", "1:02:30" or seconds. nil for empty, NaN for unparseable.
    static func parse(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        let parts = t.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count > 3 { return .nan }
        var acc = 0.0
        for p in parts {
            guard let v = Double(p), v >= 0 else { return .nan }
            acc = acc * 60 + v
        }
        return acc
    }

    static func format(_ t: Double?) -> String {
        guard let t = t, t.isFinite else { return "" }
        let h = Int(t) / 3600, m = Int(t) % 3600 / 60, s = Int(t) % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "12m" or "1h 05m", as the PWA shows study time.
    static func hm(_ secs: Double) -> String {
        let m = Int((secs / 60).rounded())
        if m < 60 { return "\(m)m" }
        return "\(m / 60)h " + String(format: "%02dm", m % 60)
    }
}

/// Local-day key. Local rather than UTC: a session at 11pm belongs to that
/// evening, not the next day.
func dayKey(_ date: Date) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

func dayKey(ms: Double) -> String { dayKey(Date(timeIntervalSince1970: ms / 1000)) }
