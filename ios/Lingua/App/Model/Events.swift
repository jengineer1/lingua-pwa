import Foundation

/* The event log, as in the PWA.
 *
 * Vocabulary status, study time, folders and lesson overrides are all DERIVED
 * by replaying an append-only log, never mutated in place. Events are stored
 * with exactly the fields the PWA writes, so a PWA backup imports here and a
 * backup from here imports back into the PWA.
 *
 *   status  { key: "es:lemma", value: "known" }
 *   study   { lesson, value: seconds, mode: "read" | "listen" }
 *   folder  { lesson, name }            ("" removes)
 *   meta    { lesson, set: {title, series, chapter, trimIn, trimOut} }
 */

enum JSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value") }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    var string: String? { if case .string(let s) = self { return s }; return nil }
    var number: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .double(let d): return d
        default: return nil
        }
    }
    var isNull: Bool { self == .null }

    static func num(_ d: Double?) -> JSONValue {
        guard let d = d else { return .null }
        if d == d.rounded(), abs(d) < 9e15 { return .int(Int64(d)) }
        return .double(d)
    }
}

/// One logged event. Stored as its raw fields so nothing the PWA (or a later
/// version) writes is lost on a round trip through this app.
struct LessonEvent: Codable {
    var raw: [String: JSONValue]

    init(raw: [String: JSONValue]) { self.raw = raw }

    init(from decoder: Decoder) throws {
        raw = try [String: JSONValue](from: decoder)
    }
    func encode(to encoder: Encoder) throws { try raw.encode(to: encoder) }

    var device: String { raw["device"]?.string ?? "" }
    var ts: Double { raw["ts"]?.number ?? 0 }
    var kind: String { raw["kind"]?.string ?? "" }
    var key: String? { raw["key"]?.string }
    var lesson: String? { raw["lesson"]?.string }
    var name: String? { raw["name"]?.string }
    var mode: String? { raw["mode"]?.string }
    var value: JSONValue? { raw["value"] }
    var set: [String: JSONValue]? {
        if case .object(let o)? = raw["set"] { return o }
        return nil
    }

    /// Idempotency key used when merging a backup, identical to the PWA's.
    var mergeKey: String {
        let tsPart = String(Int64(ts))
        return device + "|" + tsPart + "|" + kind + "|" + (key ?? lesson ?? "undefined")
    }
}

/// Overrides from "meta" events, applied over a package's own manifest.
struct LessonMeta {
    var title: String?
    var series: String??     // .some(nil) = cleared
    var chapter: Int??
    var trimIn: Double??
    var trimOut: Double??

    mutating func apply(_ set: [String: JSONValue]) {
        if let v = set["title"], let s = v.string { title = s }
        if let v = set["series"] { series = .some(v.string.flatMap { $0.isEmpty ? nil : $0 }) }
        if let v = set["chapter"] { chapter = .some(v.number.map { Int($0) }) }
        if let v = set["trimIn"] { trimIn = .some(v.number) }
        if let v = set["trimOut"] { trimOut = .some(v.number) }
    }

    func overlay(_ m: Manifest) -> Manifest {
        var m = m
        if let t = title { m.title = t }
        if let s = series { m.series = s }
        if let c = chapter { m.chapter = c }
        if let a = trimIn { m.trimIn = a }
        if let b = trimOut { m.trimOut = b }
        return m
    }
}

/// Everything derived from the log.
struct DerivedState {
    var vocab: [String: String] = [:]          // "es:lemma" -> status
    var studied: [String: Double] = [:]        // lesson id -> seconds
    var folders: [String: String] = [:]        // lesson id -> folder
    var meta: [String: LessonMeta] = [:]
    var days: [String: (read: Double, listen: Double)] = [:]

    mutating func apply(_ ev: LessonEvent) {
        switch ev.kind {
        case "status":
            if let k = ev.key, let v = ev.value?.string { vocab[k] = v }
        case "meta":
            if let l = ev.lesson, let s = ev.set {
                var m = meta[l] ?? LessonMeta()
                m.apply(s)
                meta[l] = m
            }
        case "folder":
            if let l = ev.lesson {
                if let n = ev.name, !n.isEmpty { folders[l] = n } else { folders[l] = nil }
            }
        case "study":
            guard let l = ev.lesson, let secs = ev.value?.number else { return }
            studied[l, default: 0] += secs
            let day = dayKey(ms: ev.ts)
            var d = days[day] ?? (0, 0)
            if ev.mode == "listen" { d.listen += secs } else { d.read += secs }
            days[day] = d
        default:
            break
        }
    }
}
