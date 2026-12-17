import Foundation
import AVFoundation
import CryptoKit

/* Spoken Spanish via ElevenLabs, cached on disk by voice + text, so a phrase
 * heard once replays instantly, free and offline. Same cache key as the PWA. */
@MainActor
final class Speech {
    static let shared = Speech()
    static let url = "https://api.elevenlabs.io/v1/text-to-speech/"
    static let model = "eleven_multilingual_v2"

    private var audio: AVAudioPlayer?

    static func hashKey(_ text: String, voice: String) -> String {
        let d = SHA256.hash(data: Data((voice + "|" + text).utf8))
        return d.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    func cacheURL(_ key: String) -> URL {
        AppStore.shared.ttsDir.appendingPathComponent(key + ".mp3")
    }

    func cached(_ text: String) -> URL? {
        let v = AppSettings.shared.voice
        guard !v.isEmpty else { return nil }
        let u = cacheURL(Speech.hashKey(text, voice: v))
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// Generates if needed and returns the file. Throws with a readable reason.
    func audioFile(_ text: String) async throws -> URL {
        let s = AppSettings.shared
        let key = s.ttsKey, voice = s.voice
        guard !key.isEmpty, !voice.isEmpty else {
            throw AppError("Set an ElevenLabs key and voice in Settings")
        }
        let file = cacheURL(Speech.hashKey(text, voice: voice))
        if FileManager.default.fileExists(atPath: file.path) { return file }

        var req = URLRequest(url: URL(string: Speech.url + voice)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "xi-api-key")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "text": text,
            "model_id": Speech.model,
            "voice_settings": ["stability": 0.5, "similarity_boost": 0.75],
        ] as [String: Any])
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AppError(Speech.errorMessage(status, data)) }
        try data.write(to: file, options: .atomic)
        return file
    }

    static func errorMessage(_ status: Int, _ data: Data) -> String {
        let body = String(decoding: data, as: UTF8.self)
        var detail = body
        if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let d = j["detail"] as? String { detail = d }
            else if let d = j["detail"] as? [String: Any] {
                detail = (d["message"] as? String) ?? (d["status"] as? String) ?? body
            }
        }
        switch status {
        case 401:
            return "ElevenLabs key rejected" + (detail.isEmpty ? "" : ": " + String(detail.prefix(160)))
        case 402:
            return body.range(of: "library voices", options: .caseInsensitive) != nil
                ? "Free plan cannot use Voice Library voices via API. Pick a premade voice, or upgrade."
                : "ElevenLabs quota exhausted for this month."
        default:
            return "TTS error \(status)" + (detail.isEmpty ? "" : ": " + String(detail.prefix(160)))
        }
    }

    func speak(_ text: String) async {
        do {
            let f = try await audioFile(text)
            audio = try AVAudioPlayer(contentsOf: f)
            audio?.play()
        } catch {
            AppStore.shared.show(error.localizedDescription, seconds: 4)
        }
    }

    /* ---- voice picker ---- */

    struct Voice: Identifiable { var id: String; var name: String; var free: Bool; var accent: String }

    func voices() async throws -> [Voice] {
        let key = AppSettings.shared.ttsKey
        guard !key.isEmpty else { throw AppError("Enter your ElevenLabs key first") }
        var req = URLRequest(url: URL(string: "https://api.elevenlabs.io/v2/voices?page_size=100")!)
        req.setValue(key, forHTTPHeaderField: "xi-api-key")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AppError(status == 401 ? "Key rejected" : "Error \(status)") }
        let j = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let list = (j["voices"] as? [[String: Any]] ?? []).map { v -> Voice in
            let cat = v["category"] as? String ?? ""
            let labels = v["labels"] as? [String: Any] ?? [:]
            let accent = [labels["accent"], labels["gender"]].compactMap { $0 as? String }.joined(separator: " · ")
            return Voice(id: v["voice_id"] as? String ?? "", name: v["name"] as? String ?? "?",
                         free: ["premade", "generated", "cloned"].contains(cat), accent: accent)
        }
        // Usable voices first, so a free account sees what it can actually play.
        return list.sorted { $0.free != $1.free ? $0.free : $0.name < $1.name }
    }
}

/* ---- flashcard export for Anki, same zip as the PWA ---- */
enum CardExport {
    @MainActor
    static func build() -> (url: URL, withAudio: Int)? {
        let cards = AppStore.shared.cards
        guard !cards.isEmpty else { return nil }
        var files: [(name: String, data: Data)] = []
        var rows: [String] = []
        var n = 0
        let clean: (String?) -> String = { v in
            (v ?? "").replacingOccurrences(of: "[\\t\\r\\n]+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        for c in cards {
            var media = ""
            if let a = c.audio, let d = try? Data(contentsOf: Speech.shared.cacheURL(a)) {
                let name = "lingua_\(c.id).mp3"
                files.append(("media/" + name, d))
                media = "[sound:\(name)]"
                n += 1
            }
            rows.append([clean(c.front), clean(c.back) + (media.isEmpty ? "" : " " + media),
                         clean(c.note), clean(c.source)].joined(separator: "\t"))
        }
        let readme = "Lingua flashcard export\n\n"
            + "Fields: Front(English)  Back(Spanish)  Note  Source\n"
            + "Audio files are in media/ and referenced as [sound:...].\n\n"
            + "To build an Anki deck, run on the PC:\n"
            + "    python anki.py path/to/this.zip\n"
        files.insert(("cards.tsv", Data((rows.joined(separator: "\n") + "\n").utf8)), at: 0)
        files.insert(("README.txt", Data(readme.utf8)), at: 0)
        let zip = ZipWriter.store(files)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingua-cards-" + dayKeyUTC(Date()) + ".zip")
        do { try zip.write(to: url, options: .atomic) } catch { return nil }
        return (url, n)
    }

    /// File name from the phrase itself, recognisable in Anki's file picker.
    static func audioName(_ text: String) -> String {
        let folded = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        var base = folded.replacingOccurrences(of: "[^a-z0-9]+", with: "_", options: .regularExpression)
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        base = String(base.prefix(40))
        return (base.isEmpty ? "frase" : base) + ".mp3"
    }
}
