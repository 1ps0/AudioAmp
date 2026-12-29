import SwiftUI

extension Float {
    var percent: String { "\(Int((self * 100).rounded()))%" }
}

struct LevelTrack: View {
    let value: Float
    let maximum: Float

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let scale = CGFloat(1 / max(maximum, 1))
            let normal = CGFloat(min(value, 1)) * scale * width
            let boost = CGFloat(max(value - 1, 0)) * scale * width
            ZStack(alignment: .leading) {
                Rectangle().fill(.primary.opacity(0.15))
                Rectangle().fill(Color.accentColor).frame(width: normal)
                Rectangle().fill(.orange).frame(width: boost).offset(x: scale * width)
            }
            .clipShape(Capsule())
        }
        .accessibilityHidden(true)
    }
}

/// 0% to the boost limit, with a detent at 100%.
struct LevelSlider: View {
    let title: String
    let value: Float
    let maximum: Float
    let onChange: (Float) -> Void

    private let knob: CGFloat = 16

    var body: some View {
        GeometryReader { geometry in
            let travel = max(geometry.size.width - knob, 1)
            let position = CGFloat(min(value, maximum) / maximum) * travel
            ZStack(alignment: .leading) {
                LevelTrack(value: value, maximum: maximum).frame(height: 5).padding(.horizontal, knob / 2)
                if maximum > 1 {
                    Rectangle().fill(.secondary).frame(width: 1.5, height: 11)
                        .offset(x: knob / 2 + travel / CGFloat(maximum) - 0.75)
                }
                Circle().fill(.white).frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                    .offset(x: position)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let raw = Float(min(max((drag.location.x - knob / 2) / travel, 0), 1)) * maximum
                onChange(abs(raw - 1) < 0.025 * maximum ? 1 : (raw * 100).rounded() / 100)
            })
        }
        .frame(height: 22)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(value.percent)
        .accessibilityAdjustableAction { direction in
            onChange(min(max(value + (direction == .increment ? 0.05 : -0.05), 0), maximum))
        }
    }
}
