import SwiftUI

/* Edit, trim, folder and series sheets. Every change is a "meta" or
 * "folder" event, so it rides along in backups and survives re-import. */

private struct SheetBox<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 22, weight: .semibold))
                content
            }
            .foregroundStyle(Theme.fg)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct Field: View {
    let placeholder: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default
    var body: some View {
        TextField(placeholder, text: $text)
            .keyboardType(keyboard)
            .autocorrectionDisabled()
            .padding(10)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 9))
    }
}

struct EditSheet: View {
    let id: String
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var series = ""
    @State private var chapter = ""
    @State private var showMove = false
    @State private var showTrim = false

    var body: some View {
        SheetBox(title: "Edit lesson") {
            Dim("Title")
            Field(placeholder: "Title", text: $title)
            Dim("Book or series (optional)").padding(.top, 6)
            Field(placeholder: "Book title", text: $series)
            let matches = store.seriesList.filter { !series.isEmpty && $0.localizedCaseInsensitiveContains(series) && $0 != series }
            if !matches.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack { ForEach(matches, id: \.self) { m in Button(m) { series = m }.buttonStyle(Pill()) } }
                }
            }
            Dim("Chapter number (orders it within the series)").padding(.top, 6)
            Field(placeholder: "", text: $chapter, keyboard: .numberPad).frame(width: 110)
            HStack(spacing: 6) {
                Button("Save") { save() }.buttonStyle(Pill(on: true))
                Button("Folder…") { showMove = true }.buttonStyle(Pill())
                Button("Trim…") { showTrim = true }.buttonStyle(Pill())
                Button("Cancel") { dismiss() }.buttonStyle(Pill())
            }
            .padding(.top, 8)
        }
        .onAppear {
            guard let m = store.item(id)?.man else { return }
            title = m.title; series = m.series ?? ""; chapter = m.chapter.map(String.init) ?? ""
        }
        .sheet(isPresented: $showMove) { MoveSheet(ids: [id]) {}.presentationBackground(Theme.panel) }
        .sheet(isPresented: $showTrim) { TrimSheet(id: id, currentTime: nil).presentationBackground(Theme.panel) }
    }

    private func save() {
        guard let m = store.item(id)?.man else { return }
        let t = title.trimmingCharacters(in: .whitespaces)
        let c = chapter.trimmingCharacters(in: .whitespaces)
        store.setMeta(id, [
            "title": .string(t.isEmpty ? m.title : String(t.prefix(120))),
            "series": .string(String(series.trimmingCharacters(in: .whitespaces).prefix(80))),
            "chapter": Int(c).map { .int(Int64($0)) } ?? .null,
        ])
        dismiss()
    }
}

struct TrimSheet: View {
    let id: String
    let currentTime: Double?
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var tin = ""
    @State private var tout = ""

    var body: some View {
        let m = store.item(id)?.man
        let dur = m?.duration ?? 0
        SheetBox(title: "Trim: " + (m?.title ?? "")) {
            Dim("Keep only the part between these times. Nothing is deleted, so you can widen it again any time. Total length \(TimeFmt.format(dur)).")
            Dim("In (start)").padding(.top, 6)
            HStack {
                Field(placeholder: "0:00", text: $tin, keyboard: .numbersAndPunctuation).frame(width: 110)
                if let t = currentTime { Button("Use current time") { tin = TimeFmt.format(t) }.buttonStyle(Pill()) }
            }
            Dim("Out (end), blank for the end").padding(.top, 6)
            HStack {
                Field(placeholder: TimeFmt.format(dur), text: $tout, keyboard: .numbersAndPunctuation).frame(width: 110)
                if let t = currentTime { Button("Use current time") { tout = TimeFmt.format(t) }.buttonStyle(Pill()) }
            }
            HStack(spacing: 6) {
                Button("Save") { save(dur) }.buttonStyle(Pill(on: true))
                Button("Remove trim") { apply(nil, nil, dur) }.buttonStyle(Pill())
                Button("Cancel") { dismiss() }.buttonStyle(Pill())
            }
            .padding(.top, 8)
        }
        .onAppear {
            tin = m?.trimIn.map { TimeFmt.format($0) } ?? ""
            tout = m?.trimOut.map { TimeFmt.format($0) } ?? ""
        }
    }

    private func save(_ dur: Double) {
        let a1 = TimeFmt.parse(tin), b1 = TimeFmt.parse(tout)
        if a1?.isNaN == true || b1?.isNaN == true {
            store.show("Use a time like 1:30 or 1:02:30", seconds: 3.5); return
        }
        let a: Double? = (a1 ?? 0) > 0 ? a1 : nil
        var b: Double? = nil
        if let b1, dur == 0 || b1 < dur - 0.5 { b = b1 }
        if let b, b <= (a ?? 0) + 1 {
            store.show("The out time must be after the in time", seconds: 3.5); return
        }
        apply(a, b, dur)
    }

    private func apply(_ a: Double?, _ b: Double?, _ dur: Double) {
        store.setMeta(id, ["trimIn": .num(a), "trimOut": .num(b)])
        store.show(a == nil && b == nil ? "Trim removed"
                   : "Keeping \(TimeFmt.format(a ?? 0)) to \(TimeFmt.format(b ?? dur))")
        dismiss()
    }
}

struct MoveSheet: View {
    let ids: [String]
    let done: () -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""

    var body: some View {
        let rows = ids.compactMap { store.item($0) }
        let cur = rows.count == 1 ? store.folder(of: rows[0].id) : ""
        SheetBox(title: rows.count == 1 ? rows[0].man.title : "\(rows.count) lessons") {
            Dim(rows.count > 1 ? "Move all to…" : cur.isEmpty ? "Not in a folder" : "In folder: " + cur)
            let names = store.folderCounts
            if !names.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(names, id: \.name) { n in
                        Button(n.name) { go(n.name) }.buttonStyle(Pill(on: n.name == cur))
                    }
                    if !cur.isEmpty || rows.count > 1 {
                        Button("Remove from folder") { go("") }.buttonStyle(Pill())
                    }
                }
            }
            Dim("New folder").padding(.top, 8)
            HStack {
                Field(placeholder: "Topic, source or teacher", text: $newName).onSubmit(create)
                Button("Create", action: create).buttonStyle(Pill())
            }
            Button("Cancel") { dismiss() }.buttonStyle(Pill())
        }
    }

    private func create() {
        let v = newName.trimmingCharacters(in: .whitespaces)
        if !v.isEmpty { go(v) }
    }

    private func go(_ name: String) {
        store.move(ids, to: name)
        done()
        dismiss()
    }
}

struct SeriesSetSheet: View {
    let ids: [String]
    let done: () -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        SheetBox(title: "\(ids.count) lesson\(ids.count == 1 ? "" : "s")") {
            Dim("Put in book or series")
            HStack {
                Field(placeholder: "Book title", text: $name)
                Button("Set") {
                    let v = name.trimmingCharacters(in: .whitespaces)
                    if !v.isEmpty { go(v) }
                }.buttonStyle(Pill())
            }
            let list = store.seriesList
            if !list.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(list, id: \.self) { s in Button(s) { name = s }.buttonStyle(Pill()) }
                }
            }
            HStack {
                Button("Remove from series") { go("") }.buttonStyle(Pill())
                Button("Cancel") { dismiss() }.buttonStyle(Pill())
            }
        }
    }

    private func go(_ v: String) {
        for id in ids { store.setMeta(id, ["series": .string(String(v.prefix(80)))]) }
        done()
        dismiss()
    }
}

struct SeriesRenameSheet: View {
    let name: String
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var to = ""

    var body: some View {
        let rows = store.lessons.filter { $0.man.series == name }
        SheetBox(title: name) {
            Dim("\(rows.count) lesson\(rows.count == 1 ? "" : "s") in this series")
            HStack {
                Field(placeholder: name, text: $to)
                Button("Rename") {
                    let v = to.trimmingCharacters(in: .whitespaces)
                    if !v.isEmpty && v != name {
                        for r in rows { store.setMeta(r.id, ["series": .string(String(v.prefix(80)))]) }
                    }
                    dismiss()
                }.buttonStyle(Pill())
            }
            Button("Cancel") { dismiss() }.buttonStyle(Pill())
        }
        .onAppear { to = name }
    }
}

struct FolderManageSheet: View {
    let name: String
    @Environment(AppStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var to = ""

    var body: some View {
        let ids = store.lessons.filter { store.folder(of: $0.id) == name }.map { $0.id }
        SheetBox(title: name) {
            Dim("\(ids.count) lesson\(ids.count == 1 ? "" : "s")")
            HStack {
                Field(placeholder: name, text: $to)
                Button("Rename") {
                    let v = String(to.trimmingCharacters(in: .whitespaces).prefix(40))
                    if !v.isEmpty && v != name {
                        store.move(ids, to: v)
                        settings.folderFilter = v
                    }
                    dismiss()
                }.buttonStyle(Pill())
            }
            Button("Delete folder (lessons are kept)") {
                store.move(ids, to: "")
                settings.folderFilter = "@all"
                dismiss()
            }.buttonStyle(Pill())
            Button("Cancel") { dismiss() }.buttonStyle(Pill())
        }
        .onAppear { to = name }
    }
}
