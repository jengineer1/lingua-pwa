import Foundation
import Observation

/* Everything the app keeps on the phone, in one place.
 *
 *   Application Support/Lingua/
 *     Lessons/<id>/manifest.json, lesson.json, media.mp4|media.m4a
 *     events.jsonl      the event log, one JSON object per line
 *     cards.json        flashcards
 *     tts/<hash>.mp3    spoken audio cache
 *
 * Application Support is private to the app and not visible in Files.
 * Lesson media is excluded from iCloud device backup (it can always be
 * re-imported); the event log and cards are included, since they are the
 * part that cannot be recreated.
 */

@MainActor
@Observable
final class AppStore {
    static let shared = AppStore()

    private(set) var lessons: [LibraryItem] = []
    private(set) var state = DerivedState()
    private(set) var cards: [Card] = []
    private(set) var eventCount = 0
    var toast: String?
    /// An error that needs reading, shown as an alert until dismissed.
    var problem: String?
    var busy: String?

    let device: String
    let root: URL
    let lessonsDir: URL
    let ttsDir: URL
    private let eventsURL: URL
    private let cardsURL: URL
    private var events: [LessonEvent] = []

    private init() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = base.appendingPathComponent("Lingua", isDirectory: true)
        lessonsDir = root.appendingPathComponent("Lessons", isDirectory: true)
        ttsDir = root.appendingPathComponent("tts", isDirectory: true)
        eventsURL = root.appendingPathComponent("events.jsonl")
        cardsURL = root.appendingPathComponent("cards.json")
        for d in [root, lessonsDir, ttsDir] {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        var noBackup = URLResourceValues()
        noBackup.isExcludedFromBackup = true
        var ld = lessonsDir, td = ttsDir
        try? ld.setResourceValues(noBackup)
        try? td.setResourceValues(noBackup)

        // Same shape as the PWA's device id, so merged logs look alike.
        let d = UserDefaults.standard
        if let id = d.string(forKey: "lingua.device") {
            device = id
        } else {
            let chars = Array("0123456789abcdefghijklmnopqrstuvwxyz")
            let id = "d" + String((0..<8).map { _ in chars.randomElement()! })
            d.set(id, forKey: "lingua.device")
            device = id
        }

        loadEvents()
        loadCards()
        loadLibrary()
    }

    /* ---- event log ------------------------------------------------------ */

    private func loadEvents() {
        events = []
        if let data = try? Data(contentsOf: eventsURL) {
            let dec = JSONDecoder()
            for line in data.split(separator: UInt8(ascii: "\n")) where !line.isEmpty {
                if let ev = try? dec.decode(LessonEvent.self, from: Data(line)) { events.append(ev) }
            }
        }
        replay()
    }

    private func replay() {
        var s = DerivedState()
        // Stable sort: last write per key wins, ties keep file order.
        for ev in events.enumerated().sorted(by: { ($0.element.ts, $0.offset) < ($1.element.ts, $1.offset) }) {
            s.apply(ev.element)
        }
        state = s
        eventCount = events.count
        lessons = lessons.map { item in
            var item = item
            item.man = overlay(item.base)
            return item
        }
    }

    func emit(_ kind: String, _ payload: [String: JSONValue]) {
        var raw = payload
        raw["device"] = .string(device)
        raw["ts"] = .int(Int64(Date().timeIntervalSince1970 * 1000))
        raw["kind"] = .string(kind)
        let ev = LessonEvent(raw: raw)
        append([ev])
        events.append(ev)
        state.apply(ev)
        eventCount = events.count
        if kind == "meta", let l = ev.lesson, let i = lessons.firstIndex(where: { $0.id == l }) {
            lessons[i].man = overlay(lessons[i].base)
        }
    }

    private func append(_ evs: [LessonEvent]) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        var blob = Data()
        for ev in evs {
            if let d = try? enc.encode(ev) { blob.append(d); blob.append(UInt8(ascii: "\n")) }
        }
        if !FileManager.default.fileExists(atPath: eventsURL.path) {
            FileManager.default.createFile(atPath: eventsURL.path, contents: nil)
        }
        if let h = try? FileHandle(forWritingTo: eventsURL) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: blob)
            try? h.close()
        }
    }

    /* ---- vocabulary, study, folders, meta -------------------------------- */

    func status(_ lemma: String?, lang: String) -> WordStatus {
        guard let l = lemma else { return .new }
        return WordStatus(rawValue: state.vocab[lang + ":" + l] ?? "") ?? .new
    }

    func setStatus(_ lemma: String, lang: String, _ st: WordStatus) {
        emit("status", ["key": .string(lang + ":" + lemma), "value": .string(st.rawValue)])
    }

    func logStudy(lesson: String, seconds: Double, mode: String) {
        let secs = (seconds * 10).rounded() / 10
        guard secs > 0 else { return }
        emit("study", ["lesson": .string(lesson), "value": .num(secs), "mode": .string(mode)])
    }

    func folder(of id: String) -> String { state.folders[id] ?? "" }

    func move(_ ids: [String], to name: String) {
        let n = String(name.trimmingCharacters(in: .whitespaces).prefix(40))
        for id in ids { emit("folder", ["lesson": .string(id), "name": .string(n)]) }
    }

    func setMeta(_ id: String, _ set: [String: JSONValue]) {
        emit("meta", ["lesson": .string(id), "set": .object(set)])
    }

    struct FolderCount: Hashable { var name: String; var count: Int }

    var folderCounts: [FolderCount] {
        var m: [String: Int] = [:]
        for l in lessons { let f = folder(of: l.id); if !f.isEmpty { m[f, default: 0] += 1 } }
        return m.map { FolderCount(name: $0.key, count: $0.value) }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    var seriesList: [String] {
        Array(Set(lessons.compactMap { $0.man.series })).sorted()
    }

    /// Unique lemmas in the trimmed lesson, and how many are known or ignored.
    func known(_ item: LibraryItem) -> (known: Int, total: Int) {
        let tr = Trim(item.man)
        var set = Set<String>()
        for s in item.summary.segs {
            if tr.on, let mid = s.mid, !(mid >= tr.a && mid <= tr.b) { continue }
            set.formUnion(s.lemmas)
        }
        let lang = item.man.language
        let k = set.filter { let v = state.vocab[lang + ":" + $0]; return v == "known" || v == "ignore" }.count
        return (k, set.count)
    }

    func knownCount(lang: String) -> Int {
        state.vocab.filter { $0.key.hasPrefix(lang + ":") && $0.value == "known" }.count
    }

    /* ---- library ---------------------------------------------------------- */

    private func overlay(_ m: Manifest) -> Manifest {
        state.meta[m.id]?.overlay(m) ?? m
    }

    func dir(_ id: String) -> URL { lessonsDir.appendingPathComponent(id, isDirectory: true) }

    func mediaURL(_ man: Manifest) -> URL { dir(man.id).appendingPathComponent(man.media) }

    private func loadLibrary() {
        let fm = FileManager.default
        let ids = (try? fm.contentsOfDirectory(atPath: lessonsDir.path)) ?? []
        var out: [LibraryItem] = []
        let dec = JSONDecoder()
        for id in ids {
            let d = dir(id)
            guard let md = try? Data(contentsOf: d.appendingPathComponent("manifest.json")),
                  let man = try? dec.decode(Manifest.self, from: md),
                  let jd = try? Data(contentsOf: d.appendingPathComponent("lesson.json")),
                  let doc = try? dec.decode(LessonDoc.self, from: jd),
                  fm.fileExists(atPath: d.appendingPathComponent(man.media).path)
            else { continue }
            out.append(LibraryItem(base: man, man: overlay(man), summary: LessonSummary(doc: doc)))
        }
        lessons = out
    }

    func doc(_ id: String) -> LessonDoc? {
        guard let d = try? Data(contentsOf: dir(id).appendingPathComponent("lesson.json")) else { return nil }
        return try? JSONDecoder().decode(LessonDoc.self, from: d)
    }

    func item(_ id: String) -> LibraryItem? { lessons.first { $0.id == id } }

    func delete(_ ids: [String]) {
        for id in ids { try? FileManager.default.removeItem(at: dir(id)) }
        lessons.removeAll { ids.contains($0.id) }
    }

    /* ---- importing ----------------------------------------------------------
     * One entry point for everything that arrives from Files, AirDrop or the
     * share sheet: a lesson package or a backup.
     */
    func importFiles(_ urls: [URL]) async {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                if url.pathExtension.lowercased() == "json" {
                    let data = try Data(contentsOf: url)
                    try importBackup(data)
                } else {
                    try await importPackage(url)
                }
            } catch {
                // Stays on screen until dismissed, with the full text to copy.
                problem = "Couldn't import " + url.lastPathComponent + "\n\n" + error.localizedDescription
            }
        }
    }

    private func importPackage(_ url: URL) async throws {
        busy = "Reading " + url.lastPathComponent + "…"
        defer { busy = nil }
        let lessonsDir = self.lessonsDir
        let man: Manifest = try await Task.detached(priority: .userInitiated) {
            try AppStore.unpack(url, into: lessonsDir)
        }.value
        let doc = self.doc(man.id) ?? LessonDoc(segments: [])
        lessons.removeAll { $0.id == man.id }
        lessons.append(LibraryItem(base: man, man: overlay(man), summary: LessonSummary(doc: doc)))
        show("Imported " + overlay(man).title)
    }

    nonisolated private static func unpack(_ url: URL, into lessonsDir: URL) throws -> Manifest {
        let fm = FileManager.default
        // Copy out of a file provider first if it is not local yet.
        let zip = try ZipReader(url: url)
        guard zip.entries["manifest.json"] != nil else {
            throw AppError("Missing manifest — not a lesson package")
        }
        let manData = jsonText(try zip.data("manifest.json"))
        let man: Manifest
        do { man = try JSONDecoder().decode(Manifest.self, from: manData) }
        catch { throw AppError(describeDecodeError(error, file: "manifest.json", data: manData)) }
        guard zip.entries["lesson.json"] != nil else {
            throw AppError("This package predates lesson.json. Re-run package.py.")
        }
        guard zip.entries[man.media] != nil, !man.media.contains("/"), !man.id.contains("/") else {
            throw AppError("Missing media in package")
        }
        let lessonData = jsonText(try zip.data("lesson.json"))
        do {   // fail before writing anything
            let doc = try JSONDecoder().decode(LessonDoc.self, from: lessonData)
            if doc.segments.isEmpty { throw AppError("no readable sentences") }
        } catch {
            throw AppError(describeDecodeError(error, file: "lesson.json", data: lessonData))
        }

        // Build in a temporary folder, then swap in, so a failed import never
        // leaves half a lesson behind.
        let tmp = lessonsDir.appendingPathComponent(".import-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        do {
            try manData.write(to: tmp.appendingPathComponent("manifest.json"))
            try lessonData.write(to: tmp.appendingPathComponent("lesson.json"))
            try zip.extract(man.media, to: tmp.appendingPathComponent(man.media))
            let dest = lessonsDir.appendingPathComponent(man.id, isDirectory: true)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: tmp, to: dest)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
        return man
    }

    /* ---- backup ---------------------------------------------------------------
     * Same file as the PWA's "Export backup": format 2, events + cards.
     * Merging is idempotent, so importing the same backup twice changes nothing.
     */
    func backupData() throws -> (name: String, data: Data) {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let lessonsList: [JSONValue] = lessons.map {
            .object(["id": .string($0.id), "title": .string($0.man.title), "language": .string($0.man.language)])
        }
        let cardsJSON = try JSONDecoder().decode([JSONValue].self, from: JSONEncoder().encode(cards))
        let obj: [String: JSONValue] = [
            "format": .int(2),
            "exported": .string(iso.string(from: Date())),
            "device": .string(device),
            "lessons": .array(lessonsList),
            "events": .array(events.map { .object($0.raw) }),
            "cards": .array(cardsJSON),
        ]
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let data = try enc.encode(obj)
        let name = "lingua-backup-" + dayKeyUTC(Date()) + ".json"
        return (name, data)
    }

    func markBackedUp() {
        let d = UserDefaults.standard
        let now = Date().timeIntervalSince1970 * 1000
        d.set(now, forKey: "lingua.backup.at")
        d.set(events.count, forKey: "lingua.backup.count")
        d.set(now, forKey: "lingua.nag.at")
    }

    var unsavedCount: Int {
        max(0, events.count - UserDefaults.standard.integer(forKey: "lingua.backup.count"))
    }

    var lastBackup: Date? {
        let at = UserDefaults.standard.double(forKey: "lingua.backup.at")
        return at > 0 ? Date(timeIntervalSince1970: at / 1000) : nil
    }

    static let nagDays: [String: Double] = ["never": 0, "weekly": 7, "monthly": 30, "quarterly": 90]

    var nagEvery: String {
        get { UserDefaults.standard.string(forKey: "lingua.nag") ?? "monthly" }
        set { UserDefaults.standard.set(newValue, forKey: "lingua.nag") }
    }

    /// At launch only, and at most once per chosen interval.
    func nagIfStale() {
        let every = AppStore.nagDays[nagEvery] ?? 30
        guard every > 0 else { return }
        let d = UserDefaults.standard
        let last = d.double(forKey: "lingua.nag.at")
        let now = Date().timeIntervalSince1970 * 1000
        if last > 0, (now - last) / 864e5 < every { return }
        let n = unsavedCount
        guard n > 0 else { return }
        d.set(now, forKey: "lingua.nag.at")
        if let at = lastBackup {
            let days = Int((Date().timeIntervalSince(at) / 86400).rounded())
            show("\(n) changes since your last backup \(days) days ago", seconds: 6)
        } else {
            show("\(n) changes have never been backed up. ••• → Export backup", seconds: 6)
        }
    }

    func importBackup(_ data: Data) throws {
        guard case .object(let obj)? = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .array(let evs)? = obj["events"] else {
            throw AppError("Not a Lingua backup")
        }
        var seen = Set(events.map { $0.mergeKey })
        var added: [LessonEvent] = []
        for v in evs {
            guard case .object(var raw) = v else { continue }
            raw["seq"] = nil
            let ev = LessonEvent(raw: raw)
            if seen.insert(ev.mergeKey).inserted { added.append(ev) }
        }
        append(added)
        events.append(contentsOf: added)

        var addedCards = 0
        if case .array(let cs)? = obj["cards"] {
            var have = Set(cards.map { cardKey($0.created, $0.back) })
            var next = (cards.map { $0.id }.max() ?? 0) + 1
            for c in cs {
                guard case .object(var raw) = c else { continue }
                raw["id"] = .int(Int64(next))
                guard let d = try? JSONEncoder().encode(raw),
                      let card = try? JSONDecoder().decode(Card.self, from: d) else { continue }
                if have.insert(cardKey(card.created, card.back)).inserted {
                    cards.append(card); next += 1; addedCards += 1
                }
            }
            saveCards()
        }
        replay()
        show("Merged \(added.count) events" + (addedCards > 0 ? ", \(addedCards) cards" : ""))
    }

    private func cardKey(_ created: Double, _ back: String) -> String {
        String(Int64(created)) + "|" + back
    }

    /* ---- flashcards --------------------------------------------------------- */

    private func loadCards() {
        guard let d = try? Data(contentsOf: cardsURL) else { return }
        cards = (try? JSONDecoder().decode([Card].self, from: d)) ?? []
    }

    private func saveCards() {
        if let d = try? JSONEncoder().encode(cards) { try? d.write(to: cardsURL, options: .atomic) }
    }

    func addCard(front: String, back: String, note: String, audio: String?, lang: String, source: String?) {
        let id = (cards.map { $0.id }.max() ?? 0) + 1
        cards.append(Card(id: id, front: front, back: back, note: note, audio: audio, lang: lang,
                          source: source, created: (Date().timeIntervalSince1970 * 1000).rounded()))
        saveCards()
    }

    func deleteCard(_ id: Int) {
        cards.removeAll { $0.id == id }
        saveCards()
    }

    func clearCards() {
        cards = []
        saveCards()
    }

    /* ---- storage report --------------------------------------------------- */

    func size(of url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return Int64((try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
        }
        var total: Int64 = 0
        if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in e {
                total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return total
    }

    func clearTTSCache() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: ttsDir, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: f)
        }
    }

    /* ---- messages ---------------------------------------------------------- */

    private var toastTask: Task<Void, Never>?

    func show(_ msg: String, seconds: Double = 2.2) {
        toast = msg
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            if !Task.isCancelled { self?.toast = nil }
        }
    }
}

struct AppError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

func dayKeyUTC(_ date: Date) -> String {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: date)
}
