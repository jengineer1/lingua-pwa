import Foundation

/* Claude, for Explain, Ask and Practice. Plain HTTPS to the Messages API;
 * there is no official Swift SDK.
 *
 * Model defaults to Claude Opus 5.5 and can be changed in Settings. Server-side
 * fallbacks are on: if a request is declined by a safety classifier, the API
 * retries it on a fallback model instead of returning nothing.
 */
enum Claude {
    static let url = URL(string: "https://api.anthropic.com/v1/messages")!

    struct Turn { var role: String; var content: String }

    @MainActor
    static func call(system: String, messages: [Turn], maxTokens: Int = 4000) async throws -> String {
        let key = AppSettings.shared.claudeKey
        guard !key.isEmpty else { throw AppError("No API key set. Add one in ••• → Settings.") }
        let model = AppSettings.shared.model.isEmpty ? AppSettings.defaultModel : AppSettings.shared.model

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")

        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": system,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
            // Short answers: medium effort is plenty and keeps replies quick.
            "output_config": ["effort": "medium"],
            "fallbacks": "default",
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            if status == 401 { throw AppError("API key rejected") }
            var detail = String(decoding: data.prefix(300), as: UTF8.self)
            if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let e = j["error"] as? [String: Any], let m = e["message"] as? String {
                detail = m
            }
            throw AppError("API error \(status): " + String(detail.prefix(160)))
        }
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppError("Unreadable reply from the API")
        }
        if (j["stop_reason"] as? String) == "refusal" {
            throw AppError("Claude declined to answer that one.")
        }
        let blocks = j["content"] as? [[String: Any]] ?? []
        let text = blocks.filter { ($0["type"] as? String) == "text" }
            .compactMap { $0["text"] as? String }
            .joined(separator: "\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /* ---- prompts, word for word from the PWA ---------------------------------- */

    @MainActor
    static var regionLine: String {
        let r = AppSettings.shared.region.isEmpty ? "Mexican" : AppSettings.shared.region
        return "The learner's target variety is \(r) Spanish, but they listen "
            + "to speakers from across Latin America.\n"
            + "When producing Spanish for them, use \(r) vocabulary and register.\n"
            + "When explaining Spanish they are reading or hearing, explain it as the "
            + "speaker meant it in their own variety. Name the region when a usage is "
            + "regional, and mention the \(r) equivalent when it differs."
    }

    @MainActor
    static func explain(segment s: Segment, token t: Token) async throws -> String {
        let system = "You explain a word to an English speaker reading Spanish.\n\n\(regionLine)\n\n"
            + "Answer in three short parts: what the word means here, what it means "
            + "generally if that differs, and any grammar that makes this sentence work. "
            + "Be brief. Plain text, no markdown."
        let user = "Sentence: \(s.text)\nTranslation: \(s.translation ?? "(none)")\n"
            + "Word: \(t.surface)" + (t.lemma.map { " (lemma \($0))" } ?? "")
        return try await call(system: system, messages: [Turn(role: "user", content: user)])
    }

    @MainActor
    static var askSystem: String {
        "You help an English speaker studying Spanish through real material.\n\n"
            + "\(regionLine)\n\n"
            + "You may be shown an excerpt of what they are reading. Use it when the "
            + "question refers to it and ignore it otherwise. Answer the question asked, "
            + "briefly. Do not turn every answer into a grammar lesson. Plain text, no markdown."
    }

    @MainActor
    static var saySystem: String {
        "You turn English into natural Spanish.\n\n\(regionLine)\n\n"
            + "Return JSON only, no fences:\n"
            + "{\"spanish\":\"...\",\"back\":\"...\",\"note\":\"...\"}\n\n"
            + "spanish: what a native speaker would actually say, not a literal rendering.\n"
            + "back: an English back-translation of your Spanish, so the meaning can be checked.\n"
            + "note: one or two lines on anything worth noticing - a word choice that differs "
            + "from the obvious one, a structure with no English equivalent, a register choice. "
            + "Use an empty string when there is nothing genuinely worth saying."
    }

    @MainActor
    static var fixSystem: String {
        "You correct a learner's Spanish.\n\n\(regionLine)\n\n"
            + "Return JSON only, no fences:\n"
            + "{\"verdict\":\"...\",\"corrected\":\"...\",\"why\":\"\"}\n\n"
            + "verdict: one short line - correct, understandable but unnatural, or wrong.\n"
            + "corrected: what a native speaker would say. If the original was already fine, "
            + "repeat it unchanged rather than inventing a change.\n"
            + "why: what was off and the rule behind it, naming the error type (gender "
            + "agreement, wrong preposition, ser/estar, false friend). Empty string if correct. "
            + "Do not flag a merely different valid phrasing as an error."
    }

    /// Pull a JSON object out of a reply that may be wrapped in fences.
    static func parseJSON(_ raw: String) -> [String: String]? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("```") {
            if let nl = t.firstIndex(of: "\n") { t = String(t[t.index(after: nl)...]) }
            if t.hasSuffix("```") { t = String(t.dropLast(3)) }
        }
        if let a = t.firstIndex(of: "{"), let b = t.lastIndex(of: "}"), a < b { t = String(t[a...b]) }
        guard let d = t.data(using: .utf8),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        var out: [String: String] = [:]
        for (k, v) in j { out[k] = v as? String ?? "\(v)" }
        return out
    }
}
