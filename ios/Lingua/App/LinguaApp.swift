import SwiftUI
import UIKit
import AVFoundation
import UniformTypeIdentifiers

extension UTType {
    /// Lesson package from the PC pipeline. Declared in Info.plist.
    static let lpkg = UTType(importedAs: "com.mechatronicmedia.lingua.lpkg", conformingTo: .zip)
}

@main
struct LinguaApp: App {
    @State private var store = AppStore.shared
    @State private var settings = AppSettings.shared

    init() {
        // Playback category: keeps playing with the screen locked or the
        // silent switch on, and shows on the lock screen.
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .spokenAudio)
        try? s.setActive(true)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(settings)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                // Files, AirDrop and "Open in Lingua" all arrive here.
                .onOpenURL { url in Task { await store.importFiles([url]) } }
        }
    }
}

struct RootView: View {
    @Environment(AppStore.self) private var store
    @State private var openID: String?
    @State private var nagged = false

    var body: some View {
        ZStack(alignment: .top) {
            if let id = openID, let item = store.item(id) {
                PlayerView(item: item, close: { openID = nil })
                    .id(id)
                    .transition(.move(edge: .trailing))
            } else {
                LibraryView(open: { id in withAnimation(.easeOut(duration: 0.2)) { openID = id } })
            }
            if let t = store.toast { ToastView(text: t).padding(.top, 54).zIndex(2) }
            if let b = store.busy {
                HStack(spacing: 10) { ProgressView().tint(Theme.accent); Text(b) }
                    .padding(14)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.top, 120)
                    .zIndex(3)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.toast)
        .alert("Import failed", isPresented: Binding(
            get: { store.problem != nil },
            set: { if !$0 { store.problem = nil } }
        )) {
            Button("Copy") {
                UIPasteboard.general.string = store.problem
                store.problem = nil
            }
            Button("OK", role: .cancel) { store.problem = nil }
        } message: {
            Text(store.problem ?? "")
        }
        .foregroundStyle(Theme.fg)
        .task {
            guard !nagged else { return }
            nagged = true
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            store.nagIfStale()
        }
    }
}
