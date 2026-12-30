import SwiftUI

struct FanPresetBar: View {
    let fan: FanJSON
    let activeTargetSpeed: Double
    var compact: Bool = false
    let onAuto: () -> Void
    let onSelectSpeed: (Double) -> Void

    static func speed(forPercentage pct: Double, fan: FanJSON) -> Double {
        let range = Double(fan.maxSpeed - fan.minSpeed)
        return Double(fan.minSpeed) + range * pct
    }

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            presetButton(title: "Auto", isAuto: true)
            presetButton(title: "20%", val: Self.speed(forPercentage: 0.20, fan: fan))
            presetButton(title: "50%", val: Self.speed(forPercentage: 0.50, fan: fan))
            presetButton(title: "80%", val: Self.speed(forPercentage: 0.80, fan: fan))
            presetButton(title: "Max", val: Double(fan.maxSpeed))
        }
    }

    private func presetButton(title: String, isAuto: Bool = false, val: Double = 0) -> some View {
        let isActive = isAuto ? fan.mode.isAutomatic : (fan.mode == .forced && abs(activeTargetSpeed - val) <= 2.0)

        return Button(action: {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                if isAuto {
                    onAuto()
                } else {
                    onSelectSpeed(val)
                }
            }
        }) {
            Text(title)
                .font(.system(size: compact ? 9 : 10, weight: .medium, design: compact ? .default : .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundColor(isActive ? .teal : .white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, compact ? 4 : 6)
                .background(
                    isActive
                        ? Color.teal.opacity(compact ? 0.15 : 0.1)
                        : Color.white.opacity(compact ? 0.1 : 0.02)
                )
                .cornerRadius(4)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(
                            compact
                                ? Color.clear
                                : (isActive ? Color.teal.opacity(0.5) : Color.white.opacity(0.1)),
                            lineWidth: 1
                        )
                )
        }
        .buttonStyle(PlainButtonStyle())
    }
}
