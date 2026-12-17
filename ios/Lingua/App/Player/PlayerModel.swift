import Foundation
import AVFoundation
import MediaPlayer
import QuartzCore
import UIKit
import Observation

/* One open lesson: the AVPlayer, the playhead, and the logic the PWA ran in
 * its requestAnimationFrame loop.
 *
 * Highlighting runs off a CADisplayLink, which follows the screen refresh
 * (120 Hz on the 16 Pro Max) and stops by itself when the app is in the
 * background. Trim and sentence looping must keep working with the screen
 * off, so they also run from a periodic time observer, which AVPlayer keeps
 * delivering while audio plays in the background.
 */

@MainActor
@Observable
final class PlayerModel {
    let man: Manifest
    let doc: LessonDoc
    let player: AVPlayer
    @ObservationIgnored private let store = AppStore.shared

    private(set) var time: Double = 0
    private(set) var isPlaying = false
    private(set) var curSeg = -1
    private(set) var curTok: (si: Int, ti: Int)? = nil
    var loopSentence = false
    var rate: Float = 1.0 { didSet { if isPlaying { player.rate = rate } } }
    var trim: Trim

    /// Video pane: normal → big → cinema → hidden → normal
    enum Size: Int { case normal, big, cinema, off }
    var size: Size = .normal

    /// Word layout per sentence, worked out once.
    @ObservationIgnored let layout: [[Chunk]]
    @ObservationIgnored let phrases: [[Bool]]

    private struct Flat { var si: Int; var ti: Int; var start: Double }
    @ObservationIgnored private var flat: [Flat] = []

    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var linkTarget: LinkTarget?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var rateObserver: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var slice: (end: Double, restore: Double, resume: Bool)?

    init(item: LibraryItem, doc: LessonDoc) {
        man = item.man
        self.doc = doc
        trim = Trim(item.man)
        layout = doc.segments.map(ScriptLayout.chunks)
        phrases = doc.segments.map(ScriptLayout.inPhrase)
        let asset = AVURLAsset(url: AppStore.shared.mediaURL(item.man))
        let pi = AVPlayerItem(asset: asset)
        // Keeps the pitch natural at reduced speed.
        pi.audioTimePitchAlgorithm = .timeDomain
        player = AVPlayer(playerItem: pi)
        player.actionAtItemEnd = .pause

        for (si, s) in doc.segments.enumerated() {
            for (ti, t) in s.tokens.enumerated() {
                if let st = t.start { flat.append(Flat(si: si, ti: ti, start: st)) }
            }
        }
        flat.sort { $0.start < $1.start }

        if trim.on && trim.a > 0 {
            player.seek(to: CMTime(seconds: trim.a, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
            time = trim.a
        }

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 20), queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.guardRails() }
        }
        rateObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.playStateChanged() }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: pi, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.playStateChanged() }
        }

        let target = LinkTarget { [weak self] in self?.frame() }
        let dl = CADisplayLink(target: target, selector: #selector(LinkTarget.tick))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
        dl.add(to: .main, forMode: .common)
        link = dl
        linkTarget = target

        setupRemote()
        updateNowPlaying()
    }

    /// Call when leaving the lesson. Not in deinit, because the display link
    /// and observers hold references that must be cut first.
    func close() {
        player.pause()
        stopClock()
        link?.invalidate(); link = nil
        if let o = timeObserver { player.removeTimeObserver(o) }
        timeObserver = nil
        rateObserver?.invalidate()
        if let e = endObserver { NotificationCenter.default.removeObserver(e) }
        teardownRemote()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    var segments: [Segment] { doc.segments }

    func inTrim(_ s: Segment) -> Bool { trim.contains(start: s.start, end: s.end) }

    /* ---- per frame -------------------------------------------------------- */

    private func frame() {
        let t = player.currentTime().seconds
        guard t.isFinite else { return }
        time = t
        guardRails()

        let si = segAt(t)
        if si != curSeg { curSeg = si; peek = false }

        // Sticky: hold the last word that started until the next one does.
        var tok: (Int, Int)? = nil
        if si >= 0 {
            var lo = 0, hi = flat.count - 1, idx = -1
            while lo <= hi {
                let mid = (lo + hi) >> 1
                if flat[mid].start <= t { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
            }
            if idx >= 0 && flat[idx].si == si { tok = (flat[idx].si, flat[idx].ti) }
        }
        if tok?.0 != curTok?.si || tok?.1 != curTok?.ti {
            curTok = tok.map { (si: $0.0, ti: $0.1) }
        }
    }

    /// Trim limits, sentence loop and word playback stop. Runs from both the
    /// display link and the time observer, so it also works with the screen off.
    private func guardRails() {
        let t = player.currentTime().seconds
        guard t.isFinite else { return }
        if UIApplication.shared.applicationState != .active { time = t }

        if let sl = slice {
            if t >= sl.end { finishSlice() }
            return
        }
        if trim.on {
            if t >= trim.b - 0.02 {
                if isPlaying { player.pause() }
                if t > trim.b + 0.1 { seekRaw(trim.b) }
            } else if t < trim.a - 0.25 {
                seekRaw(trim.a)
                return
            }
        }
        if loopSentence {
            let i = segNear(t)
            if i >= 0, let s = segments[i].start, let e = segments[i].end, t > e { seekRaw(s) }
        }
    }

    private func playStateChanged() {
        let now = player.timeControlStatus != .paused
        if now != isPlaying {
            isPlaying = now
            if now { startClock() } else { stopClock() }
            updateNowPlaying()
        }
    }

    /* ---- navigation, as in the PWA ----------------------------------------- */

    /// The sentence containing t, or -1.
    func segAt(_ t: Double) -> Int {
        for (i, s) in segments.enumerated() where inTrim(s) {
            if let a = s.start, let b = s.end, t >= a - 0.05, t <= b + 0.05 { return i }
        }
        return -1
    }

    /// The sentence containing t, or failing that the last one that started.
    func segNear(_ t: Double) -> Int {
        var best = -1
        for (i, s) in segments.enumerated() {
            guard let a = s.start, inTrim(s) else { continue }
            if a <= t + 0.05 { best = i } else { break }
        }
        return best
    }

    func goSeg(_ d: Int) {
        guard !segments.isEmpty else { return }
        let t = time
        if d > 0 {
            let live = segments.filter { $0.start != nil && inTrim($0) }
            let nxt = live.first { $0.start! > t + 0.15 }
            seek(nxt?.start ?? live.last?.start ?? t)
            return
        }
        let inside = segAt(t)
        var target = inside >= 0 ? inside - 1 : segNear(t)
        while target >= 0 && !inTrim(segments[target]) { target -= 1 }
        if target < 0 {
            seek(segments.first { $0.start != nil && inTrim($0) }?.start ?? 0)
            return
        }
        seek(segments[target].start)
    }

    func replay() {
        let i = segNear(time)
        if i >= 0 { seek(segments[i].start) }
    }

    func seek(_ t: Double?) {
        guard var t = t else { return }
        if trim.on { t = max(trim.a, min(t, trim.b - 0.05)) }
        seekRaw(t)
        play()
    }

    private func seekRaw(_ t: Double) {
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        time = t
    }

    func play() {
        // Pressing play at the end of a trimmed range starts it over.
        if trim.on && slice == nil && time >= trim.b - 0.1 { seekRaw(trim.a) }
        else if !trim.on, let d = player.currentItem?.duration.seconds, d.isFinite, time >= d - 0.1 { seekRaw(0) }
        player.playImmediately(atRate: rate)
    }

    func pause() { player.pause() }

    func toggle() { isPlaying ? pause() : play() }

    /* ---- peek: show one sentence's English ----------------------------------- */

    var peek = false

    var peekSeg: Int { curSeg >= 0 ? curSeg : segNear(time) }

    /* ---- hear a word or sentence from the lesson audio ----------------------
     * Plays a span and puts the playhead back, so a lookup never loses your place.
     */
    private(set) var slicing = false

    func playSlice(_ start: Double?, _ end: Double?) {
        guard let start = start, let end = end else { store.show("No timing for that word"); return }
        if slice != nil { finishSlice() }
        let pad = 0.08
        let a = max(0, start - pad)
        var b = end + pad * 1.6
        if b - a < 0.28 { b = a + 0.28 }
        slice = (b, time, isPlaying)
        slicing = true
        seekRaw(a)
        player.playImmediately(atRate: 1.0)
    }

    private func finishSlice() {
        guard let sl = slice else { return }
        slice = nil
        slicing = false
        player.pause()
        seekRaw(sl.restore)
        if sl.resume { player.playImmediately(atRate: rate) }
    }

    /* ---- trim ----------------------------------------------------------------- */

    func applyTrim(_ m: Manifest) {
        trim = Trim(m)
        if trim.on && (time < trim.a || time > trim.b) { seekRaw(trim.a) }
        curSeg = -2
    }

    /* ---- study clock ------------------------------------------------------------
     * Credited from the wall clock in short bursts, capped, and flushed on pause,
     * exactly as the PWA does. A timer runs in the background while audio plays.
     */
    @ObservationIgnored private var clock: Timer?
    @ObservationIgnored private var lastCredit: Date?

    var studyMode: String {
        if man.isAudio { return "listen" }
        if size == .off { return "listen" }
        // Audio playing with the screen off or the app in the background is
        // listening practice too.
        if UIApplication.shared.applicationState != .active { return "listen" }
        return "read"
    }

    private func credit() {
        let now = Date()
        guard let last = lastCredit else { lastCredit = now; return }
        let secs = now.timeIntervalSince(last).rounded()
        lastCredit = now
        guard secs > 0 else { return }
        store.logStudy(lesson: man.id, seconds: min(secs, 90), mode: studyMode)
    }

    private func startClock() {
        guard clock == nil else { return }
        lastCredit = Date()
        let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isPlaying { self.credit() } else { self.stopClock() }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        clock = t
    }

    private func stopClock() {
        if clock != nil {
            clock?.invalidate()
            clock = nil
            credit()
        }
        lastCredit = nil
    }

    /// When the app goes to the background, flush the partial interval under
    /// the mode it was in, then keep counting as listening.
    func willResignActive() {
        if isPlaying { credit() }
    }

    /* ---- lock screen and Control Center ----------------------------------- */

    @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any)] = []

    private func setupRemote() {
        let c = MPRemoteCommandCenter.shared()
        func add(_ cmd: MPRemoteCommand, _ fn: @escaping @MainActor () -> Void) {
            cmd.isEnabled = true
            let token = cmd.addTarget { _ in
                MainActor.assumeIsolated { fn() }
                return .success
            }
            remoteTargets.append((cmd, token))
        }
        add(c.playCommand) { [weak self] in self?.play() }
        add(c.pauseCommand) { [weak self] in self?.pause() }
        add(c.togglePlayPauseCommand) { [weak self] in self?.toggle() }
        // The "track" buttons move by sentence, which is what you want with
        // headphones in and the phone in a pocket.
        add(c.nextTrackCommand) { [weak self] in self?.goSeg(1) }
        add(c.previousTrackCommand) { [weak self] in self?.goSeg(-1) }
        c.changePlaybackPositionCommand.isEnabled = true
        let token = c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(e.positionTime) }
            return .success
        }
        remoteTargets.append((c.changePlaybackPositionCommand, token))
        c.skipForwardCommand.isEnabled = false
        c.skipBackwardCommand.isEnabled = false
    }

    private func teardownRemote() {
        for (cmd, token) in remoteTargets { cmd.removeTarget(token) }
        remoteTargets = []
    }

    private func updateNowPlaying() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: man.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyMediaType: man.isAudio
                ? MPNowPlayingInfoMediaType.audio.rawValue : MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if let s = man.series { info[MPMediaItemPropertyAlbumTitle] = s }
        info[MPMediaItemPropertyArtist] = "Lingua"
        let d = player.currentItem?.duration.seconds ?? man.duration
        info[MPMediaItemPropertyPlaybackDuration] = d.isFinite ? d : man.duration
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

/// CADisplayLink retains its target, so it gets this small box rather than
/// the model itself.
private final class LinkTarget: NSObject {
    let fn: @MainActor () -> Void
    init(_ fn: @escaping @MainActor () -> Void) { self.fn = fn }
    @objc func tick() { MainActor.assumeIsolated { fn() } }
}
