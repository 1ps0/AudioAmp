import AppKit
import SwiftUI

/// Stands in for the system volume popup, which only knows 0-100%.
@MainActor
final class BoostOverlay {
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func show(level: Float, maximum: Float, isMuted: Bool) {
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.contentView = NSHostingView(rootView: OverlayView(level: level, maximum: maximum, isMuted: isMuted))
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + 100))
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 56),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        return panel
    }
}

struct OverlayView: View {
    let level: Float
    let maximum: Float
    let isMuted: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.3.fill").frame(width: 24)
            LevelTrack(value: isMuted ? 0 : level, maximum: maximum).frame(height: 6)
            Text(isMuted ? "Muted" : level.percent).monospacedDigit().frame(width: 48, alignment: .trailing)
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 16)
        .frame(width: 260, height: 56)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
