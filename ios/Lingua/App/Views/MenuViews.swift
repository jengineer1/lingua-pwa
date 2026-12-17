import SwiftUI
import UniformTypeIdentifiers

/* The ••• menu and what hangs off it: study log, practice, flashcards,
 * settings, import, backup, storage. */

struct MenuView: View {
    let openLesson: String?
    let trim: () -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var page: Page?
    @State private var importing = false
    @State private var share: SharedFile?

    enum Page: String, Identifiable { case log, practice, cards, settings, storage; var id: String { rawValue } }

    var body: some View {
        let lang = openLesson.flatMap { store.item($0)?.man.language } ?? "es"
        let stats = StudyStats(store.state)
        let n = store.unsavedCount
        let when = store.lastBackup.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "never"
        let today = stats.dayTotal(dayKey(Date()))
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Lingua").font(.system(size: 24, weight: .semibold))
                Dim("\(store.knownCount(lang: lang)) words known · \(TimeFmt.hm(stats.totals.all)) studied · \(stats.streak)-day streak")
                if n > 0 {
                    Text("\(n) change\(n == 1 ? "" : "s") not backed up · last backup \(when)")
                        .font(.system(size: 14)).foregroundStyle(Theme.accent)
                } else {
                    Dim("All changes backed up · \(when)")
                }
                VStack(alignment: .leading, spacing: 8) {
                    item("Study log" + (today >= 30 ? " · " + TimeFmt.hm(today) : "")) { page = .log }
                    if openLesson != nil { item("Trim this lesson") { dismiss(); trim() } }
                    item("Practice / translate") { page = .practice }
                    item("Flashcards" + (store.cards.isEmpty ? "" : " (\(store.cards.count))")) { page = .cards }
                    item("Settings") { page = .settings }
                    item("Import lesson or backup") { importing = true }
                    item("Export backup") { exportBackup() }
                    item("Storage used") { page = .storage }
                }
                .padding(.top, 6)
                Dim("Version " + appVersion).padding(.top, 8)
            }
            .foregroundStyle(Theme.fg)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(item: $page) { p in
            Group {
                switch p {
                case .log: StudyLogView()
                case .practice: PracticeView(lessonTitle: openLesson.flatMap { store.item($0)?.man.title }, lang: lang)
                case .cards: CardsView()
                case .settings: SettingsView()
                case .storage: StorageView()
                }
            }
            .presentationBackground(Theme.panel)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.lpkg, .zip, .json], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { Task { await store.importFiles(urls) } }
        }
        .shareSheet($share)
    }

    private func item(_ label: String, _ fn: @escaping () -> Void) -> some View {
        Button(action: fn) { Text(label).frame(maxWidth: .infinity, alignment: .leading) }.buttonStyle(Pill())
    }

    private var appVersion: String {
        let i = Bundle.main.infoDictionary
        return (i?["CFBundleShortVersionString"] as? String ?? "?") + " (" + (i?["CFBundleVersion"] as? String ?? "?") + ")"
    }

    private func exportBackup() {
        do {
            let b = try store.backupData()
            guard let url = tempFile(b.name, b.data) else { return }
            // Only counted as backed up if the share sheet was completed.
            share = SharedFile(url: url) { ok in if ok { store.markBackedUp() } }
        } catch {
            store.show(error.localizedDescription)
        }
    }
}

/* ---- study log ---- */

struct StudyStats {
    static let streakMin = 60.0
    let days: [String: (read: Double, listen: Double)]

    init(_ s: DerivedState) { days = s.days }

    func dayTotal(_ k: String) -> Double { days[k].map { $0.read + $0.listen } ?? 0 }

    struct Day: Identifiable { var key: String; var date: Date; var read: Double; var listen: Double; var id: String { key } }

    func recent(_ n: Int) -> [Day] {
        (0..<n).reversed().map { i in
            let d = Calendar.current.date(byAdding: .day, value: -i, to: Date())!
            let k = dayKey(d)
            let v = days[k]
            return Day(key: k, date: d, read: v?.read ?? 0, listen: v?.listen ?? 0)
        }
    }

    /// Counts back from today; an empty today does not break it until tomorrow.
    var streak: Int {
        var n = 0
        for i in 0..<400 {
            let d = Calendar.current.date(byAdding: .day, value: -i, to: Date())!
            if dayTotal(dayKey(d)) >= StudyStats.streakMin { n += 1 } else if i > 0 { break }
        }
        return n
    }

    var totals: (read: Double, listen: Double, all: Double, days: Int) {
        var r = 0.0, l = 0.0, n = 0
        for (k, v) in days {
            r += v.read; l += v.listen
            if dayTotal(k) >= StudyStats.streakMin { n += 1 }
        }
        return (r, l, r + l, n)
    }

    var csv: String {
        var rows = ["date,minutes,read_minutes,listen_minutes"]
        for k in days.keys.sorted() {
            let d = days[k]!
            rows.append("\(k),\(Int(((d.read + d.listen) / 60).rounded())),\(Int((d.read / 60).rounded())),\(Int((d.listen / 60).rounded()))")
        }
        return rows.joined(separator: "\n") + "\n"
    }
}

struct StudyLogView: View {
    @Environment(AppStore.self) private var store
    @State private var share: SharedFile?

    var body: some View {
        let st = StudyStats(store.state)
        let t = st.totals
        let week = st.recent(7).reduce(0) { $0 + $1.read + $1.listen }
        let byLesson = store.lessons.map { ($0.man.title, store.state.studied[$0.id] ?? 0) }
            .filter { $0.1 > 30 }.sorted { $0.1 > $1.1 }
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Study log").font(.system(size: 24, weight: .semibold))
                HStack(alignment: .top) {
                    cell(TimeFmt.hm(st.dayTotal(dayKey(Date()))), "today")
                    cell(TimeFmt.hm(week), "last 7 days")
                    cell(TimeFmt.hm(t.all), "all time")
                    cell("\(st.streak) day\(st.streak == 1 ? "" : "s")", "streak")
                }
                BarChart(days: st.recent(14))
                Dim("\(t.days) day\(t.days == 1 ? "" : "s") studied · \(TimeFmt.hm(t.read)) reading · \(TimeFmt.hm(t.listen)) listening")
                if !byLesson.isEmpty {
                    Dim("By lesson").padding(.top, 8)
                    ForEach(Array(byLesson.prefix(15).enumerated()), id: \.offset) { _, l in
                        HStack { Text(l.0).foregroundStyle(Theme.dim); Spacer(); Text(TimeFmt.hm(l.1)) }
                            .font(.system(size: 14))
                    }
                }
                Button("Export CSV") {
                    if let u = tempFile("lingua-log-" + dayKey(Date()) + ".csv", Data(st.csv.utf8)) { share = SharedFile(url: u) }
                }
                .buttonStyle(Pill()).padding(.top, 8)
            }
            .foregroundStyle(Theme.fg)
            .padding(20)
        }
        .shareSheet($share)
    }

    private func cell(_ big: String, _ small: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(big).font(.system(size: 22))
            Text(small).font(.system(size: 11)).foregroundStyle(Theme.dim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BarChart: View {
    let days: [StudyStats.Day]

    var body: some View {
        let peak = max(60, days.map { $0.read + $0.listen }.max() ?? 0)
        let H: CGFloat = 64
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(days) { d in
                    let total = d.read + d.listen
                    let h = total > 0 ? max(3, CGFloat(total / peak) * H) : 0
                    let lh = total > 0 ? CGFloat(d.listen / peak) * H : 0
                    VStack(spacing: 4) {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            if lh > 0 { Rectangle().fill(Theme.learnLine).frame(height: lh) }
                            if h - lh > 0 { Rectangle().fill(Theme.accent).frame(height: h - lh) }
                        }
                        .frame(maxWidth: 18).frame(height: H)
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2))
                        Text(d.date.formatted(.dateTime.weekday(.narrow))).font(.system(size: 10)).foregroundStyle(Theme.dim)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            HStack(spacing: 12) {
                legend(Theme.accent, "read along")
                legend(Theme.learnLine, "listening")
                Spacer()
                Text("peak " + TimeFmt.hm(peak))
            }
            .font(.system(size: 11)).foregroundStyle(Theme.dim)
        }
        .padding(.vertical, 8)
    }

    private func legend(_ c: Color, _ s: String) -> some View {
        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 8, height: 8); Text(s) }
    }
}

/* ---- flashcards ---- */

struct CardsView: View {
    @Environment(AppStore.self) private var store
    @State private var share: SharedFile?

    var body: some View {
        let cards = Array(store.cards.reversed())
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(cards.isEmpty ? "Flashcards" : "\(cards.count) flashcard\(cards.count == 1 ? "" : "s")")
                    .font(.system(size: 24, weight: .semibold))
                if cards.isEmpty {
                    Dim("None saved yet. Use \u{201C}Add to card batch\u{201D} after a practice answer.")
                } else {
                    Dim("Exported to Anki; not reviewed here")
                    ForEach(cards.prefix(40)) { c in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading) {
                                Text(c.back + (c.audio != nil ? " ♪" : ""))
                                Text(c.front).foregroundStyle(Theme.dim)
                            }
                            Spacer()
                            Button { store.deleteCard(c.id) } label: { Image(systemName: "xmark") }.foregroundStyle(Theme.dim)
                        }
                        .font(.system(size: 14))
                    }
                    if cards.count > 40 { Dim("…and \(cards.count - 40) more") }
                    Button("Export for Anki") {
                        guard let r = CardExport.build() else { store.show("No cards saved yet"); return }
                        share = SharedFile(url: r.url) { ok in
                            if ok { store.show("\(cards.count) cards, \(r.withAudio) with audio") }
                        }
                    }
                    .buttonStyle(Pill(on: true)).padding(.top, 6)
                }
            }
            .foregroundStyle(Theme.fg)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .shareSheet($share)
    }
}

/* ---- settings ---- */

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @State private var voices: [Speech.Voice] = []
    @State private var loadingVoices = false

    var body: some View {
        @Bindable var s = settings
        Form {
            Section {
                SecureField("sk-ant-…", text: $s.claudeKey).autocorrectionDisabled().textInputAutocapitalization(.never)
                TextField("Model", text: $s.model).autocorrectionDisabled().textInputAutocapitalization(.never)
                Button("Use the default (\(AppSettings.defaultModel))") { settings.model = AppSettings.defaultModel }
                    .disabled(settings.model == AppSettings.defaultModel)
            } header: { Text("Claude API") } footer: {
                Text("Used for Explain, Ask and Practice. Kept in the iPhone Keychain. If Claude declines a request, it is retried on a fallback model.")
            }

            Section {
                TextField("Mexican", text: $s.region)
            } header: { Text("Your Spanish") } footer: {
                Text("The variety you want to speak. Explanations still describe each speaker's own usage.")
            }

            Section {
                SecureField("ElevenLabs key", text: $s.ttsKey).autocorrectionDisabled().textInputAutocapitalization(.never)
                LabeledContent("Voice", value: settings.voiceName)
                Button(loadingVoices ? "Loading…" : "Choose voice") { loadVoices() }.disabled(loadingVoices)
                ForEach(voices) { v in
                    Button {
                        settings.voice = v.id; settings.voiceName = v.name
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(v.name)
                                if !v.accent.isEmpty { Text(v.accent).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if !v.free { Text("paid plan").font(.caption).foregroundStyle(.secondary) }
                            if v.id == settings.voice { Image(systemName: "checkmark") }
                        }
                    }
                }
            } header: { Text("Speech") } footer: {
                Text("Spoken audio for practice answers and Anki cards. Audio is cached, so each phrase is generated once.")
            }

            Section {
                Picker("Backup reminder", selection: Binding(get: { store.nagEvery }, set: { store.nagEvery = $0 })) {
                    Text("Weekly").tag("weekly"); Text("Monthly").tag("monthly")
                    Text("Quarterly").tag("quarterly"); Text("Never").tag("never")
                }
            } footer: {
                Text("Your word progress and study time exist only on this phone until you export a backup.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.panel)
    }

    private func loadVoices() {
        loadingVoices = true
        Task {
            do { voices = try await Speech.shared.voices() }
            catch { store.show(error.localizedDescription, seconds: 4) }
            loadingVoices = false
        }
    }
}

/* ---- storage ---- */

struct StorageView: View {
    @Environment(AppStore.self) private var store
    @State private var rows: [(String, Int64)] = []
    @State private var free: Int64?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Storage").font(.system(size: 24, weight: .semibold))
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    HStack { Text(r.0).foregroundStyle(Theme.dim); Spacer(); Text(fmt(r.1)) }
                }
                if let free { Dim("Free on this iPhone: " + fmt(free)) }
                Button("Clear spoken audio cache") { store.clearTTSCache(); refresh() }.buttonStyle(Pill()).padding(.top, 6)
                Dim("Cards keep their text; audio for them is generated again next time.")
            }
            .foregroundStyle(Theme.fg)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        var out: [(String, Int64)] = store.lessons
            .map { ($0.man.title, store.size(of: store.dir($0.id))) }
            .sorted { $0.1 > $1.1 }
        out.insert(("Lessons in all", out.reduce(0) { $0 + $1.1 }), at: 0)
        out.append(("Spoken audio cache", store.size(of: store.ttsDir)))
        out.append(("Word progress and cards", store.size(of: store.root.appendingPathComponent("events.jsonl"))
                    + store.size(of: store.root.appendingPathComponent("cards.json"))))
        rows = out
        if let v = try? store.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let c = v.volumeAvailableCapacityForImportantUsage { free = c }
    }

    private func fmt(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
}
