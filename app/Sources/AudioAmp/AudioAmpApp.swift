import AppKit
import SwiftUI

@main
enum Launcher {
    static func main() {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--self-test"), index + 1 < arguments.count {
            SelfTest.run(reportPath: arguments[index + 1])
        } else if let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count {
            MainActor.assumeIsolated { Snapshot.write(to: arguments[index + 1]) }
        } else {
            AudioAmpApp.main()
        }
    }
}

struct AudioAmpApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var mixer = Mixer()

    var body: some Scene {
        MenuBarExtra {
            MixerPanel(mixer: mixer)
        } label: {
            MenuBarIcon(mixer: mixer).onAppear { delegate.mixer = mixer }
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarIcon: View {
    @ObservedObject var mixer: Mixer

    var body: some View {
        Image(systemName: mixer.isMuted ? "speaker.slash.fill" : mixer.level > 1 ? "speaker.plus.fill" : "slider.horizontal.3")
            .accessibilityLabel("AudioAmp")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var mixer: Mixer?
    func applicationWillTerminate(_ notification: Notification) { mixer?.shutDown() }
}

@MainActor
enum Snapshot {
    static func write(to path: String) {
        _ = NSApplication.shared
        let mixer = Mixer(store: UserDefaults(suiteName: "AudioAmp.snapshot")!)
        let view = NSHostingView(rootView: MixerPanel(mixer: mixer, showsSettings: true)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.setContentSize(view.fittingSize)
        RunLoop.main.run(until: .now + 1)
        window.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
        view.cacheDisplay(in: view.bounds, to: image)
        do {
            try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        } catch {
            exit(1)
        }
        mixer.shutDown()
    }
}
