import SwiftUI
import UIKit

/* The PWA's dark, warm palette. */
enum Theme {
    static let bg = Color(hex: 0x14140f)
    static let panel = Color(hex: 0x1c1c16)
    static let field = Color(hex: 0x2c2c23)
    static let line = Color(hex: 0x2e2e26)
    static let fg = Color(hex: 0xe8e6dd)
    static let dim = Color(hex: 0x8d8b80)
    static let accent = Color(hex: 0xd9a441)
    static let newBg = Color(hex: 0x3a3320)
    static let newLine = Color(hex: 0x7a6528)
    static let learnBg = Color(hex: 0x2a3320)
    static let learnLine = Color(hex: 0x55702a)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255,
                  green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255)
    }
}

/// The PWA's pill buttons.
struct Pill: ButtonStyle {
    var on = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15))
            .padding(.horizontal, 13).padding(.vertical, 8)
            .foregroundStyle(on ? Theme.bg : Theme.fg)
            .background(on ? Theme.accent : Theme.field, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.line))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Lays out words left to right and wraps, like inline text in the PWA.
struct FlowLayout: Layout {
    var spacing: CGFloat = 0
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > width { y += row + lineSpacing; x = 0; row = 0 }
            x += s.width + spacing
            row = max(row, s.height)
            maxX = max(maxX, x)
        }
        return CGSize(width: proposal.width ?? maxX, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { y += row + lineSpacing; x = bounds.minX; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            row = max(row, s.height)
        }
    }
}

/// Share sheet with a completion that says whether the user went through
/// with it, so a cancelled backup is not counted as saved.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var done: (Bool) -> Void = { _ in }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, completed, _, _ in done(completed) }
        return vc
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// A file to hand to the share sheet.
struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
    var onDone: (Bool) -> Void = { _ in }
}

extension View {
    func shareSheet(_ file: Binding<SharedFile?>) -> some View {
        sheet(item: file) { f in
            ShareSheet(items: [f.url]) { ok in f.onDone(ok) }
                .presentationDetents([.medium, .large])
        }
    }
}

/// Temporary copy with a readable name, for sharing.
func tempFile(_ name: String, _ data: Data) -> URL? {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    do { try data.write(to: url, options: .atomic); return url } catch { return nil }
}

struct ToastView: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundStyle(Theme.fg)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Theme.panel, in: Capsule())
            .overlay(Capsule().stroke(Theme.line))
            .shadow(radius: 8)
            .padding(.horizontal, 20)
            .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// Small headings and notes used across the sheets.
struct Dim: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View { Text(text).font(.system(size: 13)).foregroundStyle(Theme.dim) }
}

extension String {
    /// Python-compatible slicing: the pipeline counts characters as Unicode
    /// code points, which is not what Swift's String.Index counts.
    func scalars(_ a: Int, _ b: Int) -> String {
        let u = Array(unicodeScalars)
        let lo = max(0, min(a, u.count)), hi = max(lo, min(b, u.count))
        var s = String.UnicodeScalarView()
        s.append(contentsOf: u[lo..<hi])
        return String(s)
    }
}
