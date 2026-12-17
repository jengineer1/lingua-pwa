import SwiftUI

/* The transcript and the caption over the video. Words are laid out as
 * separate tappable pieces so each can carry its own status colour and the
 * karaoke highlight, with punctuation kept glued to its word. */

/// One wrap unit: optional text before, the word, optional text after.
struct Chunk: Hashable {
    var prefix: String
    var ti: Int?          // nil for loose text with no token
    var word: String
    var suffix: String
}

enum ScriptLayout {
    static func chunks(_ s: Segment) -> [Chunk] {
        var out: [Chunk] = []
        var pendingPrefix = ""
        var cur = 0
        let total = s.text.unicodeScalars.count

        func gap(_ g: String) {
            guard !g.isEmpty else { return }
            guard let firstWS = g.firstIndex(where: { $0.isWhitespace }) else {
                // No break inside: glue to the word before, or the next one.
                if !out.isEmpty && pendingPrefix.isEmpty { out[out.count - 1].suffix += g }
                else { pendingPrefix += g }
                return
            }
            let head = String(g[..<firstWS])
            let lastWS = g.lastIndex(where: { $0.isWhitespace })!
            let tail = String(g[g.index(after: lastWS)...])
            if !out.isEmpty && pendingPrefix.isEmpty {
                out[out.count - 1].suffix += head
            } else if !(pendingPrefix + head).isEmpty {
                out.append(Chunk(prefix: pendingPrefix + head, ti: nil, word: "", suffix: ""))
            }
            pendingPrefix = tail
        }

        for (ti, t) in s.tokens.enumerated() {
            let a = max(cur, t.start_char)
            if a > cur { gap(s.text.scalars(cur, a)) }
            out.append(Chunk(prefix: pendingPrefix, ti: ti, word: s.text.scalars(a, t.end_char), suffix: ""))
            pendingPrefix = ""
            cur = max(cur, t.end_char)
        }
        if cur < total { gap(s.text.scalars(cur, total)) }
        if !pendingPrefix.isEmpty { out.append(Chunk(prefix: pendingPrefix, ti: nil, word: "", suffix: "")) }
        return out
    }

    /// For each token, whether it sits inside a marked phrase.
    static func inPhrase(_ s: Segment) -> [Bool] {
        let ph = s.phrases ?? []
        return s.tokens.map { t in ph.contains { t.start_char >= $0.start_char && t.end_char <= $0.end_char } }
    }
}

struct WordText: View {
    let text: String
    let status: WordStatus
    let current: Bool
    let phrase: Bool
    var onCaption = false

    var body: some View {
        Text(text)
            .foregroundStyle(current ? Theme.bg : Theme.fg)
            .padding(.vertical, 1)
            .background(bg, in: RoundedRectangle(cornerRadius: 3))
            .overlay(alignment: .bottom) {
                if !current && !onCaption {
                    if status == .new { Rectangle().fill(Theme.newLine).frame(height: 2) }
                    else if status == .learning { Rectangle().fill(Theme.learnLine).frame(height: 2) }
                }
            }
            .overlay(alignment: .bottom) {
                if phrase && !onCaption {
                    Line().stroke(Theme.accent, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        .frame(height: 1).offset(y: 3)
                }
            }
    }

    private var bg: Color {
        if current { return Theme.accent }
        switch status {
        case .new: return onCaption ? Theme.newLine.opacity(0.45) : Theme.newBg
        case .learning: return onCaption ? Theme.learnLine.opacity(0.45) : Theme.learnBg
        default: return .clear
        }
    }
}

private struct Line: Shape {
    func path(in r: CGRect) -> Path { Path { p in p.move(to: CGPoint(x: 0, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY)) } }
}

/// A sentence's words, wrapped. Used in the transcript and the caption.
struct SentenceWords: View {
    let seg: Segment
    let si: Int
    let chunks: [Chunk]
    let phrase: [Bool]
    let curTi: Int?
    let status: (Token) -> WordStatus
    var onCaption = false
    let tap: (Int, Int) -> Void

    var body: some View {
        FlowLayout(spacing: 0, lineSpacing: onCaption ? 2 : 6) {
            ForEach(Array(chunks.enumerated()), id: \.offset) { _, c in
                HStack(spacing: 0) {
                    if !c.prefix.isEmpty { Text(c.prefix) }
                    if let ti = c.ti {
                        WordText(text: c.word, status: status(seg.tokens[ti]), current: curTi == ti,
                                 phrase: phrase[ti], onCaption: onCaption)
                            .contentShape(Rectangle())
                            .onTapGesture { tap(si, ti) }
                    }
                    if !c.suffix.isEmpty { Text(c.suffix) }
                    Text(" ")
                }
            }
        }
    }
}

struct TranscriptView: View {
    let model: PlayerModel
    let showWord: (Int, Int) -> Void
    @Environment(AppStore.self) private var store
    @Environment(AppSettings.self) private var settings

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(model.segments.enumerated()), id: \.offset) { si, s in
                        if model.inTrim(s) { row(si, s) }
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 12)
            }
            .onChange(of: model.curSeg) { _, si in
                guard si >= 0 else { return }
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(si, anchor: .center) }
            }
        }
    }

    private func row(_ si: Int, _ s: Segment) -> some View {
        let cur = model.curSeg == si
        let curTi = model.curTok?.si == si ? model.curTok?.ti : nil
        let lang = model.man.language
        let showTr = settings.showTranslation || (model.peek && model.peekSeg == si)
        return VStack(alignment: .leading, spacing: 4) {
            SentenceWords(seg: s, si: si, chunks: model.layout[si], phrase: model.phrases[si], curTi: curTi,
                          status: { store.status($0.lemma, lang: lang) }, tap: showWord)
                .font(.system(size: 19))
                .foregroundStyle(Theme.fg)
            if showTr, let tr = s.translation, !tr.isEmpty {
                Text(tr).font(.system(size: 14)).italic().foregroundStyle(Theme.dim)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cur ? Color(hex: 0x1e1e16) : .clear, in: RoundedRectangle(cornerRadius: 9))
        .overlay(alignment: .leading) {
            Rectangle().fill(cur ? Theme.accent : .clear).frame(width: 3)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.seek(s.start) }
        .id(si)
    }
}

/// One sentence over the video, in the chosen caption mode.
struct CaptionView: View {
    let model: PlayerModel
    var large = false
    let showWord: (Int, Int) -> Void
    @Environment(AppStore.self) private var store
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let mode = settings.captions
        let si = model.curSeg
        if mode != "off", si >= 0, si < model.segments.count {
            let s = model.segments[si]
            let curTi = model.curTok?.si == si ? model.curTok?.ti : nil
            VStack(spacing: 5) {
                if mode == "es" || mode == "both" {
                    SentenceWords(seg: s, si: si, chunks: model.layout[si], phrase: model.phrases[si], curTi: curTi,
                                  status: { store.status($0.lemma, lang: model.man.language) }, onCaption: true,
                                  tap: { a, b in model.pause(); showWord(a, b) })
                        .font(.system(size: large ? 24 : 18, weight: .medium))
                }
                if mode == "en" || mode == "both" || model.peek, let tr = s.translation {
                    Text(tr).font(.system(size: large ? 16 : 12)).italic().foregroundStyle(Color(hex: 0xcfccc0))
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black, radius: 2)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 10).padding(.bottom, 10)
        }
    }
}
