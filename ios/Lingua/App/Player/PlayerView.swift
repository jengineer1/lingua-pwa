import SwiftUI
import AVFoundation
import UIKit

/// AVPlayerLayer in a view. Detached while the app is in the background,
/// because iOS pauses a player that is still drawing video to the screen;
/// detaching lets a video lesson keep playing as audio with the phone locked.
struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        weak var player: AVPlayer?
        private var obs: [NSObjectProtocol] = []

        func start() {
            let nc = NotificationCenter.default
            obs.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                self?.playerLayer.player = nil
            })
            obs.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                self?.playerLayer.player = self?.player
            })
        }
        deinit { obs.forEach { NotificationCenter.default.removeObserver($0) } }
    }

    func makeUIView(context: Context) -> Surface {
        let v = Surface()
        v.backgroundColor = .black
        v.player = player
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.start()
        return v
    }

    func updateUIView(_ v: Surface, context: Context) {}
}

struct PlayerView: View {
    let item: LibraryItem
    let close: () -> Void

    @Environment(AppStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(\.scenePhase) private var phase
    @State private var model: PlayerModel?
    @State private var word: WordRef?
    @State private var immersive = false
    @State private var showMenu = false
    @State private var showAsk = false
    @State private var showTrim = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if let m = model {
                GeometryReader { geo in
                    let landscape = geo.size.width > geo.size.height
                    if landscape {
                        HStack(spacing: 0) {
                            stage(m, height: geo.size.height).frame(width: m.size == .cinema ? geo.size.width : geo.size.width * 0.58)
                            if m.size != .cinema { TranscriptView(model: m, showWord: openWord) }
                        }
                    } else {
                        VStack(spacing: 0) {
                            stage(m, height: stageHeight(m, geo.size))
                            if m.size != .cinema {
                                TranscriptView(model: m, showWord: openWord)
                            }
                        }
                    }
                }
                Controls(model: m, immersive: $immersive, ask: { showAsk = true })
            } else {
                Spacer()
                ProgressView().tint(Theme.accent)
                Spacer()
            }
        }
        .background(Theme.bg)
        .onAppear(perform: open)
        .onDisappear { model?.close() }
        .onChange(of: phase) { _, p in if p != .active { model?.willResignActive() } }
        .onChange(of: store.item(item.id)?.man.trimIn) { _, _ in retrim() }
        .onChange(of: store.item(item.id)?.man.trimOut) { _, _ in retrim() }
        .sheet(item: $word) { w in
            if let m = model {
                WordSheet(model: m, si: w.si, ti: w.ti)
                    .presentationDetents([.medium, .large])
                    .presentationBackground(Theme.panel)
            }
        }
        .sheet(isPresented: $showMenu) {
            MenuView(openLesson: item.id, trim: { showMenu = false; showTrim = true })
                .presentationBackground(Theme.panel)
        }
        .sheet(isPresented: $showAsk) {
            if let m = model {
                AskView(model: m).presentationBackground(Theme.panel)
            }
        }
        .sheet(isPresented: $showTrim) {
            TrimSheet(id: item.id, currentTime: model?.time)
                .presentationDetents([.medium])
                .presentationBackground(Theme.panel)
        }
        .fullScreenCover(isPresented: $immersive) {
            if let m = model { ImmersiveView(model: m, showWord: openWord, done: { immersive = false }) }
        }
    }

    private func open() {
        guard model == nil else { return }
        guard let doc = store.doc(item.id), let cur = store.item(item.id) else {
            store.show("Lesson data missing"); close(); return
        }
        model = PlayerModel(item: cur, doc: doc)
    }

    private func retrim() {
        if let cur = store.item(item.id) { model?.applyTrim(cur.man) }
    }

    private func openWord(_ si: Int, _ ti: Int) { word = WordRef(si: si, ti: ti) }

    private func stageHeight(_ m: PlayerModel, _ size: CGSize) -> CGFloat {
        if m.man.isAudio { return 0 }
        switch m.size {
        case .normal: return min(size.width * 9 / 16, size.height * 0.4)
        case .big: return size.height * 0.62
        case .cinema: return size.height
        case .off: return 0
        }
    }

    @ViewBuilder
    private func stage(_ m: PlayerModel, height: CGFloat) -> some View {
        if !m.man.isAudio && m.size != .off {
            ZStack(alignment: .bottom) {
                VideoSurface(player: m.player)
                CaptionView(model: m, showWord: openWord)
            }
            .frame(height: height)
            .clipped()
            .onTapGesture { m.toggle() }
        }
    }

    private var topBar: some View {
        let man = store.item(item.id)?.man ?? item.man
        let k = store.item(item.id).map { store.known($0) }
        return HStack(spacing: 10) {
            Button { close() } label: { Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)) }
            Text(man.title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
            Spacer()
            if let k, k.total > 0 {
                Text("\(Int((Double(k.known) / Double(k.total) * 100).rounded()))%")
                    .font(.system(size: 13)).foregroundStyle(Theme.dim)
            }
            if let m = model, !m.man.isAudio {
                Button {
                    let order: [PlayerModel.Size] = [.big, .cinema, .off, .normal]
                    withAnimation(.easeInOut(duration: 0.2)) { m.size = order[m.size.rawValue] }
                } label: { Image(systemName: sizeIcon(m.size)) }
            }
            Button { showMenu = true } label: { Image(systemName: "ellipsis") }
        }
        .foregroundStyle(Theme.fg)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Theme.panel)
    }

    private func sizeIcon(_ s: PlayerModel.Size) -> String {
        switch s {
        case .normal: return "rectangle"
        case .big: return "rectangle.expand.vertical"
        case .cinema: return "rectangle.inset.filled"
        case .off: return "eye.slash"
        }
    }
}

struct WordRef: Identifiable {
    let si: Int, ti: Int
    var id: String { "\(si).\(ti)" }
}

/* ---- control bar ---- */

struct Controls: View {
    let model: PlayerModel
    @Binding var immersive: Bool
    let ask: () -> Void
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 6) {
            Scrubber(model: model)
            HStack(spacing: 6) {
                ctl("chevron.left") { model.goSeg(-1) }
                ctl(model.loopSentence ? "repeat.1" : "arrow.counterclockwise", on: model.loopSentence) { model.replay() }
                    .simultaneousGesture(LongPressGesture().onEnded { _ in
                        model.loopSentence.toggle()
                        AppStore.shared.show(model.loopSentence ? "Looping this sentence" : "Loop off", seconds: 1.4)
                    })
                Button { model.toggle() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 22)).frame(width: 56, height: 44)
                }
                .buttonStyle(Pill(on: true))
                ctl("chevron.right") { model.goSeg(1) }
                Button("EN·1") { model.peek.toggle() }.buttonStyle(Pill(on: model.peek))
                Button("EN") { settings.showTranslation.toggle() }.buttonStyle(Pill(on: settings.showTranslation))
            }
            HStack(spacing: 6) {
                if !model.man.isAudio {
                    Button(capLabel) { cycleCaptions() }.buttonStyle(Pill(on: settings.captions != "off"))
                    Button { immersive = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                        .buttonStyle(Pill())
                }
                Menu {
                    ForEach([0.6, 0.75, 0.9, 1.0, 1.25], id: \.self) { r in
                        Button(String(format: "%g×", r)) { model.rate = Float(r) }
                    }
                } label: {
                    Text(String(format: "%g×", model.rate))
                        .font(.system(size: 15))
                        .padding(.horizontal, 13).padding(.vertical, 8)
                        .foregroundStyle(model.rate != 1 ? Theme.bg : Theme.fg)
                        .background(model.rate != 1 ? Theme.accent : Theme.field, in: RoundedRectangle(cornerRadius: 9))
                }
                Button("Ask") { ask() }.buttonStyle(Pill())
            }
        }
        .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
        .background(Theme.panel)
    }

    private func ctl(_ icon: String, on: Bool = false, _ fn: @escaping () -> Void) -> some View {
        Button(action: fn) { Image(systemName: icon).frame(width: 22, height: 22) }.buttonStyle(Pill(on: on))
    }

    static let capModes: [(id: String, label: String, say: String)] = [
        ("off", "CC", "Captions off"), ("es", "ES", "Spanish captions"),
        ("en", "EN", "English captions"), ("both", "ES·EN", "Spanish and English captions"),
    ]

    private var capLabel: String { Controls.capModes.first { $0.id == settings.captions }?.label ?? "ES" }

    private func cycleCaptions() {
        let i = Controls.capModes.firstIndex { $0.id == settings.captions } ?? 1
        let m = Controls.capModes[(i + 1) % Controls.capModes.count]
        settings.captions = m.id
        AppStore.shared.show(m.say, seconds: 1.4)
    }
}

/// Position bar. Its own view, so the 60 Hz time updates redraw only this.
struct Scrubber: View {
    let model: PlayerModel
    @State private var dragging: Double?

    var body: some View {
        let lo = model.trim.on ? model.trim.a : 0
        let hi = model.trim.on ? min(model.trim.b, model.man.duration) : model.man.duration
        HStack(spacing: 8) {
            Text(TimeFmt.format(max(0, (dragging ?? model.time) - lo))).monospacedDigit()
            Slider(value: Binding(get: { min(max(dragging ?? model.time, lo), max(hi, lo + 1)) },
                                  set: { dragging = $0 }),
                   in: lo...max(hi, lo + 1),
                   onEditingChanged: { editing in
                       if !editing, let d = dragging { model.seek(d); dragging = nil }
                   })
                .tint(Theme.accent)
            Text(TimeFmt.format(max(0, hi - lo))).monospacedDigit()
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.dim)
    }
}

/* ---- immersive: our own full screen, keeping the tappable captions ---- */

struct ImmersiveView: View {
    let model: PlayerModel
    let showWord: (Int, Int) -> Void
    let done: () -> Void
    @Environment(AppSettings.self) private var settings
    @State private var word: WordRef?

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            VideoSurface(player: model.player).ignoresSafeArea()
                .onTapGesture { model.toggle() }
            CaptionView(model: model, large: true, showWord: { word = WordRef(si: $0, ti: $1) })
                .padding(.bottom, 24)
        }
        .overlay(alignment: .topTrailing) {
            HStack {
                Button { model.goSeg(-1) } label: { Image(systemName: "backward.fill") }
                Button { model.toggle() } label: { Image(systemName: model.isPlaying ? "pause.fill" : "play.fill") }
                Button { model.goSeg(1) } label: { Image(systemName: "forward.fill") }
                Button { done() } label: { Image(systemName: "xmark") }
            }
            .buttonStyle(Pill())
            .padding()
        }
        .onAppear { if settings.captions == "off" { settings.captions = "es" } }
        .sheet(item: $word) { w in
            WordSheet(model: model, si: w.si, ti: w.ti)
                .presentationDetents([.medium, .large])
                .presentationBackground(Theme.panel)
        }
        .statusBarHidden()
    }
}
