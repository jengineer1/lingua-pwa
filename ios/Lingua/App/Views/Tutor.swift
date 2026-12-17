import SwiftUI
import UIKit

/* Ask about what is playing, and Practice (say / fix). Same prompts as the PWA. */

/// Remembered across opens of the Ask sheet within a lesson, as in the PWA.
@MainActor
final class ChatLog {
    static let shared = ChatLog()
    var turns: [Claude.Turn] = []
    var lesson: String?
}

struct AskView: View {
    let model: PlayerModel
    @State private var question = ""
    @State private var answer = ""
    @State private var working = false
    @FocusState private var focused: Bool

    var body: some View {
        let ctx = contextWindow()
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Ask").font(.system(size: 24, weight: .semibold))
                Dim(model.curSeg >= 0 ? "About sentence \(model.curSeg)" : "No sentence playing")
                if !ctx.isEmpty {
                    Text(ctx).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.dim)
                }
                TextField("What does she mean here?", text: $question, axis: .vertical)
                    .lineLimit(3...6)
                    .focused($focused)
                    .padding(10)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 9))
                HStack(spacing: 6) {
                    Button("Ask") { run(full: false) }.buttonStyle(Pill(on: true))
                    Button("Ask about the whole lesson") { run(full: true) }.buttonStyle(Pill())
                }
                .disabled(working)
                if working { Dim("Thinking…") }
                if !answer.isEmpty { Text(answer).font(.system(size: 16)).textSelection(.enabled) }
            }
            .foregroundStyle(Theme.fg)
            .padding(20)
        }
        .onAppear {
            if ChatLog.shared.lesson != model.man.id {
                ChatLog.shared.turns = []
                ChatLog.shared.lesson = model.man.id
            }
            focused = true
        }
    }

    /// A few sentences around the current one, the current marked with >>.
    private func contextWindow(back: Int = 3, fwd: Int = 2) -> String {
        let cur = model.curSeg
        guard cur >= 0 else { return "" }
        let segs = model.segments
        let lo = max(0, cur - back), hi = min(segs.count, cur + fwd + 1)
        return (lo..<hi).map { (i: Int) -> String in (i == cur ? ">> " : "   ") + segs[i].text }.joined(separator: "\n")
    }

    private func run(full: Bool) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        working = true
        answer = ""
        let ctx = full
            ? model.segments.enumerated().map { "(\($0.offset)) \($0.element.text)" }.joined(separator: "\n")
            : contextWindow()
        let msg = ctx.isEmpty ? q : "Currently reading:\n\(ctx)\n\nQuestion: \(q)"
        Task {
            do {
                let text = try await Claude.call(system: Claude.askSystem,
                                                 messages: ChatLog.shared.turns + [Claude.Turn(role: "user", content: msg)])
                // Keep the last few turns so cost stays flat.
                ChatLog.shared.turns = Array((ChatLog.shared.turns + [
                    Claude.Turn(role: "user", content: q), Claude.Turn(role: "assistant", content: text),
                ]).suffix(8))
                answer = text
                question = ""
            } catch {
                answer = error.localizedDescription
            }
            working = false
        }
    }
}

struct PracticeView: View {
    var lessonTitle: String?
    var lang = "es"
    @Environment(AppStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @State private var input = ""
    @State private var working = false
    @State private var result: Result?
    @State private var raw: String?
    @State private var saved = false
    @State private var share: SharedFile?
    @State private var copied: String?
    @FocusState private var focused: Bool

    struct Result { var mode: String; var spanish: String; var back: String; var verdict: String; var note: String; var front: String }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Practice").font(.system(size: 24, weight: .semibold))
                Dim("Type English to translate, or Spanish to be corrected")
                TextField("Could I get the check?", text: $input, axis: .vertical)
                    .lineLimit(3...6)
                    .focused($focused)
                    .padding(10)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 9))
                HStack(spacing: 6) {
                    Button("→ Spanish") { run("say") }.buttonStyle(Pill(on: true))
                    Button("Check my Spanish") { run("fix") }.buttonStyle(Pill())
                }
                .disabled(working)
                if working { Dim("Thinking…") }
                if let raw { Text(raw).textSelection(.enabled) }
                if let r = result { resultView(r) }
            }
            .foregroundStyle(Theme.fg)
            .padding(20)
        }
        .onAppear { focused = true }
        .shareSheet($share)
    }

    @ViewBuilder
    private func resultView(_ r: Result) -> some View {
        if r.mode == "fix", !r.verdict.isEmpty { Dim(r.verdict) }
        HStack(alignment: .center, spacing: 8) {
            Text(r.spanish).font(.system(size: 19)).textSelection(.enabled)
            if !r.spanish.isEmpty { SpeakButton(text: r.spanish) }
        }
        if r.mode == "say", !r.back.isEmpty { Dim(r.back) }
        if !r.note.isEmpty { Text(r.note).font(.system(size: 14)).foregroundStyle(Theme.dim) }
        if !r.spanish.isEmpty {
            HStack(spacing: 6) {
                Button(copied == "es" ? "Copied ✓" : "Copy ES") { copy(r.spanish, "es") }.buttonStyle(Pill())
                Button(copied == "en" ? "Copied ✓" : "Copy EN") { copy(r.front, "en") }.buttonStyle(Pill())
                SaveAudioButton(text: r.spanish, share: $share)
            }
            Button(saved ? "Added ✓" : "Add to card batch") { addCard(r) }
                .buttonStyle(Pill()).disabled(saved)
        }
    }

    private func copy(_ text: String, _ which: String) {
        UIPasteboard.general.string = text
        copied = which
        Task { try? await Task.sleep(nanoseconds: 1_400_000_000); copied = nil }
    }

    private func run(_ mode: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        working = true; result = nil; raw = nil; saved = false
        Task {
            defer { working = false }
            do {
                let out = try await Claude.call(system: mode == "say" ? Claude.saySystem : Claude.fixSystem,
                                                messages: [Claude.Turn(role: "user", content: text)])
                guard let d = Claude.parseJSON(out) else { raw = out; return }
                let spanish = (mode == "say" ? d["spanish"] : d["corrected"]) ?? ""
                result = Result(mode: mode, spanish: spanish, back: d["back"] ?? "", verdict: d["verdict"] ?? "",
                                note: (mode == "say" ? d["note"] : d["why"]) ?? "",
                                front: mode == "say" ? text : ((d["back"]?.isEmpty == false) ? d["back"]! : text))
            } catch {
                raw = error.localizedDescription
            }
        }
    }

    private func addCard(_ r: Result) {
        Task {
            // Generate the audio now if needed, so the card leaves complete.
            var audio: String?
            if !settings.ttsKey.isEmpty, !settings.voice.isEmpty {
                if (try? await Speech.shared.audioFile(r.spanish)) != nil {
                    audio = Speech.hashKey(r.spanish, voice: settings.voice)
                }
            }
            store.addCard(front: r.front, back: r.spanish, note: r.note, audio: audio, lang: lang, source: lessonTitle)
            saved = true
            store.show("Card saved")
        }
    }
}
