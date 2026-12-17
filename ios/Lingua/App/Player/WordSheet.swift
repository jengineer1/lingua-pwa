import SwiftUI
import UIKit

/// Tap a word: gloss, status, hear it, explain it, capture the sentence.
struct WordSheet: View {
    let model: PlayerModel
    let si: Int
    let ti: Int
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var explanation: String?
    @State private var explaining = false
    @State private var share: SharedFile?
    @State private var copied: String?

    var body: some View {
        let s = model.segments[si]
        let t = s.tokens[ti]
        let lang = model.man.language
        let st = store.status(t.lemma, lang: lang)
        let phrase = (s.phrases ?? []).first { t.start_char >= $0.start_char && t.end_char <= $0.end_char }

        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text((t.article.map { $0 + " " } ?? "") + t.surface)
                    .font(.system(size: 26, weight: .semibold))
                if let l = t.lemma, l != t.surface.lowercased() {
                    Dim(l + (t.pos.map { " · " + $0.lowercased() } ?? ""))
                }
                if let o = t.gloss_override, !o.isEmpty {
                    Text("here: " + o).foregroundStyle(Theme.accent)
                    if let n = t.override_note, !n.isEmpty { note(n) }
                }
                Text(t.gloss ?? "(no definition)").font(.system(size: 17))
                if let n = t.note, !n.isEmpty { note(n) }
                if let p = phrase {
                    Text(p.surface + " — " + (p.gloss ?? "")).foregroundStyle(Theme.accent)
                    if let n = p.note, !n.isEmpty { note(n) }
                }

                if let lemma = t.lemma {
                    HStack(spacing: 6) {
                        ForEach(WordStatus.allCases, id: \.self) { k in
                            Button(k.rawValue) {
                                store.setStatus(lemma, lang: lang, k)
                                dismiss()
                            }
                            .buttonStyle(Pill(on: st == k))
                        }
                    }
                }

                HStack(spacing: 6) {
                    if t.start != nil {
                        Button("▶ word") { model.playSlice(t.start, t.end) }.buttonStyle(Pill())
                    }
                    if s.start != nil {
                        Button("▶ sentence") { model.playSlice(s.start, s.end) }.buttonStyle(Pill())
                    }
                }
                if t.interpolated == true { Dim("timing for this word is estimated") }

                Button(explaining ? "Thinking…" : "Explain in context") { explain(s, t) }
                    .buttonStyle(Pill()).disabled(explaining)
                if let e = explanation {
                    Text(e).font(.system(size: 16)).textSelection(.enabled)
                }

                Dim("Capture this sentence").padding(.top, 6)
                HStack(spacing: 6) {
                    Button(copied == "es" ? "Copied ✓" : "Copy ES") { copy(s.text, "es") }.buttonStyle(Pill())
                    if let tr = s.translation, !tr.isEmpty {
                        Button(copied == "en" ? "Copied ✓" : "Copy EN") { copy(tr, "en") }.buttonStyle(Pill())
                    }
                    SaveAudioButton(text: s.text, share: $share)
                }
            }
            .foregroundStyle(Theme.fg)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .shareSheet($share)
    }

    private func note(_ n: String) -> some View {
        Text(n).font(.system(size: 14)).foregroundStyle(Theme.dim)
    }

    private func copy(_ text: String, _ which: String) {
        UIPasteboard.general.string = text
        copied = which
        Task { try? await Task.sleep(nanoseconds: 1_400_000_000); copied = nil }
    }

    private func explain(_ s: Segment, _ t: Token) {
        explaining = true
        Task {
            do { explanation = try await Claude.explain(segment: s, token: t) }
            catch { explanation = error.localizedDescription }
            explaining = false
        }
    }
}

/// Spoken audio of a phrase, handed to the share sheet as a named mp3 for Anki.
struct SaveAudioButton: View {
    let text: String
    @Binding var share: SharedFile?
    @State private var working = false

    var body: some View {
        Button(working ? "…" : "Save audio") {
            working = true
            Task {
                defer { working = false }
                do {
                    let f = try await Speech.shared.audioFile(text)
                    let named = FileManager.default.temporaryDirectory.appendingPathComponent(CardExport.audioName(text))
                    try? FileManager.default.removeItem(at: named)
                    try FileManager.default.copyItem(at: f, to: named)
                    share = SharedFile(url: named)
                } catch {
                    AppStore.shared.show(error.localizedDescription, seconds: 4)
                }
            }
        }
        .buttonStyle(Pill())
        .disabled(working)
    }
}

/// ▶ for spoken Spanish from ElevenLabs.
struct SpeakButton: View {
    let text: String
    @State private var working = false
    var body: some View {
        Button(working ? "…" : "▶") {
            working = true
            Task { await Speech.shared.speak(text); working = false }
        }
        .buttonStyle(Pill())
    }
}
