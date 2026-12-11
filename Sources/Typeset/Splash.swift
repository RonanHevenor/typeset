import SwiftUI
import AppKit
import Observation

/// What opens Typeset every time after the first, in the app's own window: the window fills the screen, black, the
/// logo fades in, today's date under it, both fade out, and the app fades in. (The first time, setup has its own
/// opening.)
@MainActor
@Observable
final class Splash {
    static let shared = Splash()

    /// The black is over the app (and the window's toolbar and title are out of the way).
    var showing = false
    var cover = 1.0
    var logo = 0.0
    var date = 0.0

    /// `TYPESET_NO_SPLASH=1` opens straight into the app (a test run that doesn't want to wait).
    static var wanted: Bool {
        ProcessInfo.processInfo.environment["TYPESET_NO_SPLASH"] == nil && !Setup.shared.shouldOpenOnLaunch
    }

    /// Called as the app finishes launching, before its window is drawn.
    func begin() {
        guard Self.wanted, !showing else { return }
        showing = true
        Task { await run() }
    }

    private func run() async {
        func pause(_ d: Double) async { try? await Task.sleep(for: .seconds(d)) }
        func fade(_ d: Double, _ change: @escaping () -> Void) async {
            withAnimation(.easeInOut(duration: d)) { change() }
            await pause(d)
        }
        // the app's window, the size of the screen
        for _ in 0..<60 {
            if let w = Self.mainWindow, let screen = w.screen ?? NSScreen.main { w.setFrame(screen.visibleFrame, display: true); break }
            await pause(0.03)
        }
        await pause(0.3)
        await fade(0.7) { self.logo = 1 }
        await pause(0.15)
        await fade(0.6) { self.date = 1 }
        await pause(1.3)
        await fade(0.6) { self.logo = 0; self.date = 0 }
        await pause(0.1)
        await fade(0.6) { self.cover = 0 }
        showing = false
    }

    private static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && ($0.identifier?.rawValue.hasPrefix("main") ?? false) }
    }
}

struct SplashView: View {
    let splash: Splash
    var body: some View {
        ZStack {
            Color.black
            // the logo stays where it is when the date comes in under it
            Wordmark(size: 120)
                .opacity(splash.logo)
                .overlay(alignment: .bottom) {
                    Text(Date().formatted(date: .complete, time: .omitted))
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .fixedSize()
                        .opacity(splash.date)
                        .offset(y: 70)
                }
        }
        .opacity(splash.cover)
        .ignoresSafeArea()
    }
}
