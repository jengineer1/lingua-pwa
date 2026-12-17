import SwiftUI

/* The library: folder chips, folder sections, series groups ordered by
 * chapter, select mode for batch moves, as in the PWA. */

struct LibraryView: View {
    let open: (String) -> Void
    @Environment(AppStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @State private var selected: Set<String>?
    @State private var edit: IDBox?
    @State private var move: IDList?
    @State private var seriesSet: IDList?
    @State private var seriesRename: NameBox?
    @State private var folderManage: NameBox?
    @State private var confirmDelete: IDList?
    @State private var showMenu = false
    @State private var importing = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Lingua").font(.system(size: 20, weight: .semibold))
                Spacer()
                Button { showMenu = true } label: { Image(systemName: "ellipsis").font(.system(size: 18)) }
            }
            .foregroundStyle(Theme.fg)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Theme.panel)

            if store.lessons.isEmpty {
                empty
            } else {
                list
            }
            if let sel = selected { selBar(sel) }
        }
        .background(Theme.bg)
        .sheet(isPresented: $showMenu) { MenuView(openLesson: nil, trim: {}).presentationBackground(Theme.panel) }
        .sheet(item: $edit) { b in EditSheet(id: b.id).presentationBackground(Theme.panel) }
        .sheet(item: $move) { l in MoveSheet(ids: l.ids) { selected = nil }.presentationBackground(Theme.panel) }
        .sheet(item: $seriesSet) { l in SeriesSetSheet(ids: l.ids) { selected = nil }.presentationBackground(Theme.panel) }
        .sheet(item: $seriesRename) { n in SeriesRenameSheet(name: n.name).presentationBackground(Theme.panel) }
        .sheet(item: $folderManage) { n in FolderManageSheet(name: n.name).presentationBackground(Theme.panel) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.lpkg, .zip, .json], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { Task { await store.importFiles(urls) } }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let ids = confirmDelete?.ids { store.delete(ids) }
                confirmDelete = nil; selected = nil
            }
        } message: { Text("Your word progress is kept.") }
    }

    private var deleteTitle: String {
        guard let ids = confirmDelete?.ids else { return "" }
        if ids.count == 1, let it = store.item(ids[0]) { return "Delete \u{201C}\(it.man.title)\u{201D}?" }
        return "Delete \(ids.count) lessons?"
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Spacer()
            Text("No lessons yet").font(.system(size: 18, weight: .semibold))
            Dim("Import a .lpkg from Files, or AirDrop one to this phone.")
                .multilineTextAlignment(.center)
            Button("Import lesson") { importing = true }.buttonStyle(Pill(on: true))
            Spacer()
        }
        .foregroundStyle(Theme.fg)
        .padding(30)
        .frame(maxWidth: .infinity)
    }

    /* ---- the list ---- */

    private var filter: String {
        let f = settings.folderFilter
        if f == "@all" || f == "@none" { return f }
        return store.folderCounts.contains { $0.name == f } ? f : "@all"
    }

    private var unsorted: [LibraryItem] { store.lessons.filter { store.folder(of: $0.id).isEmpty } }

    private var viewRows: [LibraryItem] {
        switch filter {
        case "@all": return store.lessons
        case "@none": return unsorted
        default: return store.lessons.filter { store.folder(of: $0.id) == filter }
        }
    }

    private var list: some View {
        let folders = store.folderCounts
        let f = filter
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if !folders.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            chip("@all", "All", store.lessons.count, f)
                            ForEach(folders, id: \.name) { chip($0.name, $0.name, $0.count, f) }
                            if !unsorted.isEmpty { chip("@none", "Unsorted", unsorted.count, f) }
                        }
                    }
                    if f != "@all" && f != "@none" {
                        HStack {
                            Text(f).font(.system(size: 15, weight: .semibold))
                            Spacer()
                            Button("Rename / delete") { folderManage = NameBox(name: f) }.buttonStyle(Pill())
                        }
                    }
                }
                HStack {
                    if let sel = selected {
                        Text("\(sel.count) selected").foregroundStyle(Theme.dim)
                        Spacer()
                        Button("All") {
                            let ids = viewRows.map { $0.id }
                            let all = ids.allSatisfy { sel.contains($0) }
                            selected = all ? sel.subtracting(ids) : sel.union(ids)
                        }.buttonStyle(Pill())
                        Button("Done") { selected = nil }.buttonStyle(Pill())
                    } else {
                        Spacer()
                        Button("Import") { importing = true }.buttonStyle(Pill())
                        Button("Select") { selected = [] }.buttonStyle(Pill())
                    }
                }
                if f == "@all" {
                    ForEach(folders, id: \.name) { fo in
                        section(fo.name)
                        groups(store.lessons.filter { store.folder(of: $0.id) == fo.name })
                    }
                    if !unsorted.isEmpty {
                        if !folders.isEmpty { section("Unsorted") }
                        groups(unsorted)
                    }
                } else {
                    groups(viewRows)
                }
            }
            .padding(12)
        }
    }

    private func chip(_ id: String, _ label: String, _ n: Int, _ cur: String) -> some View {
        Button { settings.folderFilter = id } label: {
            HStack(spacing: 4) { Text(label); Text("\(n)").opacity(0.6) }
        }
        .buttonStyle(Pill(on: cur == id))
    }

    private func section(_ name: String) -> some View {
        Text(name.uppercased()).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
            .padding(.top, 10)
    }

    @ViewBuilder
    private func groups(_ rows: [LibraryItem]) -> some View {
        let keys = Array(Set(rows.map { $0.man.series ?? "" })).sorted { a, b in
            a.isEmpty ? true : b.isEmpty ? false : a.localizedCompare(b) == .orderedAscending
        }
        ForEach(keys, id: \.self) { k in
            let items = rows.filter { ($0.man.series ?? "") == k }.sorted {
                ($0.man.chapter ?? 0, $0.man.title) < ($1.man.chapter ?? 0, $1.man.title)
            }
            if !k.isEmpty {
                HStack {
                    Text(k).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.accent)
                    Spacer()
                    if selected == nil {
                        Button("Rename") { seriesRename = NameBox(name: k) }.font(.system(size: 13)).foregroundStyle(Theme.dim)
                    }
                }
                .padding(.top, 6)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard var sel = selected else { return }
                    let ids = items.map { $0.id }
                    if ids.allSatisfy({ sel.contains($0) }) { sel.subtract(ids) } else { sel.formUnion(ids) }
                    selected = sel
                }
            }
            ForEach(items) { card($0) }
        }
    }

    private func card(_ r: LibraryItem) -> some View {
        let k = store.known(r)
        let pct = k.total > 0 ? Int((Double(k.known) / Double(k.total) * 100).rounded()) : 0
        let tr = Trim(r.man)
        let len = min(tr.b, r.man.duration) - tr.a
        let lenStr = len >= 90 ? "\(Int((len / 60).rounded())) min" : "\(Int(len.rounded())) s"
        let sentences = tr.on ? r.summary.segs.filter { s in s.mid.map { $0 >= tr.a && $0 <= tr.b } ?? true }.count
                              : (r.man.segments ?? r.summary.segs.count)
        let secs = store.state.studied[r.id] ?? 0
        let done = secs > 30 ? " · studied \(Int((secs / 60).rounded()))m" : ""
        let picked = selected?.contains(r.id) ?? false

        return HStack(alignment: .top, spacing: 10) {
            if selected != nil {
                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(picked ? Theme.accent : Theme.dim).font(.system(size: 20))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(r.man.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.fg)
                Text("\(r.man.kind) · \(lenStr)\(tr.on ? " ✂" : "") · \(sentences) sentences\(done)")
                    .font(.system(size: 13)).foregroundStyle(Theme.dim)
                Text("\(pct)% known words (\(k.known)/\(k.total))").font(.system(size: 13)).foregroundStyle(Theme.accent)
            }
            Spacer(minLength: 0)
            if selected == nil {
                Button { edit = IDBox(id: r.id) } label: { Image(systemName: "ellipsis").padding(8) }
                    .foregroundStyle(Theme.dim)
                Button { confirmDelete = IDList(ids: [r.id]) } label: { Image(systemName: "xmark").padding(8) }
                    .foregroundStyle(Theme.dim)
            }
        }
        .padding(12)
        .background(picked ? Theme.newBg : Theme.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
        .contentShape(Rectangle())
        .onTapGesture {
            if var sel = selected {
                if sel.contains(r.id) { sel.remove(r.id) } else { sel.insert(r.id) }
                selected = sel
            } else {
                open(r.id)
            }
        }
    }

    private func selBar(_ sel: Set<String>) -> some View {
        HStack(spacing: 8) {
            Button("Folder") { move = IDList(ids: Array(sel)) }.buttonStyle(Pill())
            Button("Book / series") { seriesSet = IDList(ids: Array(sel)) }.buttonStyle(Pill())
            Button("Delete") { confirmDelete = IDList(ids: Array(sel)) }.buttonStyle(Pill())
        }
        .disabled(sel.isEmpty)
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(Theme.panel)
    }
}

struct IDBox: Identifiable { let id: String }
struct IDList: Identifiable { let id = UUID(); let ids: [String] }
struct NameBox: Identifiable { var id: String { name }; let name: String }
