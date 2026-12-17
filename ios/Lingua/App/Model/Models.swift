import Foundation

/* Lesson package format, unchanged from the PC pipeline (package.py).
 *
 *   manifest.json   what this lesson is
 *   lesson.json     segments, tokens, phrases
 *   media.mp4/.m4a  H.264/AAC, faststart
 *
 * Field names match the JSON exactly so existing .lpkg files import as-is.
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
}

struct LessonDoc: Codable {
    var segments: [Segment]
}

struct Segment: Codable, Identifiable {
    var id: Int?
    var start: Double?
    var end: Double?
    var text: String
    var translation: String?
    var tokens: [Token]
    var phrases: [Phrase]?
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
        surface = try c.decode(String.self, forKey: .surface)
        start_char = try c.decode(Int.self, forKey: .start_char)
        end_char = try c.decode(Int.self, forKey: .end_char)
        start = try c.decodeIfPresent(Double.self, forKey: .start)
        end = try c.decodeIfPresent(Double.self, forKey: .end)
        lemma = try c.decodeIfPresent(String.self, forKey: .lemma)
        pos = try c.decodeIfPresent(String.self, forKey: .pos)
        gloss = try c.decodeIfPresent(String.self, forKey: .gloss)
        article = try c.decodeIfPresent(String.self, forKey: .article)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        gloss_override = try c.decodeIfPresent(String.self, forKey: .gloss_override)
        override_note = try c.decodeIfPresent(String.self, forKey: .override_note)
        // The pipeline has written this as both a bool and 0/1 at times.
        if let b = try? c.decodeIfPresent(Bool.self, forKey: .interpolated) {
            interpolated = b
        } else if let i = try? c.decodeIfPresent(Int.self, forKey: .interpolated) {
            interpolated = i != 0
        } else {
            interpolated = nil
        }
    }
}

struct Phrase: Codable {
    var start_char: Int
    var end_char: Int
    var surface: String
    var gloss: String?
    var note: String?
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
