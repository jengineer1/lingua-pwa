import Foundation
import Observation

/* Preferences. The UserDefaults keys are the PWA's localStorage keys, so
 * the two read the same way in code. Keys are in the Keychain. */
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    var claudeKey: String { didSet { Keychain.set("claude", claudeKey) } }
    var ttsKey: String { didSet { Keychain.set("elevenlabs", ttsKey) } }

    var model: String { didSet { d.set(model, forKey: "lingua.model") } }
    var region: String { didSet { d.set(region, forKey: "lingua.region") } }
    var voice: String { didSet { d.set(voice, forKey: "lingua.tts.voice") } }
    var voiceName: String { didSet { d.set(voiceName, forKey: "lingua.tts.name") } }
    /// off, es, en, both
    var captions: String { didSet { d.set(captions, forKey: "lingua.cap") } }
    var showTranslation: Bool { didSet { d.set(showTranslation, forKey: "lingua.showtr") } }
    var folderFilter: String { didSet { d.set(folderFilter, forKey: "lingua.folder") } }

    static let defaultModel = "claude-opus-5-5"

    @ObservationIgnored private let d = UserDefaults.standard

    private init() {
        let d = UserDefaults.standard
        claudeKey = Keychain.get("claude")
        ttsKey = Keychain.get("elevenlabs")
        model = d.string(forKey: "lingua.model") ?? AppSettings.defaultModel
        region = d.string(forKey: "lingua.region") ?? "Mexican"
        voice = d.string(forKey: "lingua.tts.voice") ?? ""
        voiceName = d.string(forKey: "lingua.tts.name") ?? "none selected"
        let cap = d.string(forKey: "lingua.cap") ?? "es"
        captions = ["off", "es", "en", "both"].contains(cap) ? cap : "es"
        showTranslation = d.object(forKey: "lingua.showtr") as? Bool ?? true
        folderFilter = d.string(forKey: "lingua.folder") ?? "@all"
    }
}
