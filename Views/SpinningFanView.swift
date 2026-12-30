import SwiftUI

/// Tracks continuous frame-rate-independent rotation angle without mutating SwiftUI `@State` on every frame.
private final class FanRotationTracker {
    private var lastDate: Date?
    private var angle: Double = 0.0

    func angle(at date: Date, speed: Double) -> Double {
        defer { lastDate = date }
        guard let prev = lastDate, speed > 0 else { return angle }
        // Clamp dt so resuming after pause/sleep never produces a sudden jump
        let dt = min(max(date.timeIntervalSince(prev), 0.0), 0.1)
        // 1000 RPM -> 210 deg/sec, identical on 60Hz and 120Hz displays
        let degreesPerSecond = max(speed, 200.0) * 0.21
        angle = (angle + degreesPerSecond * dt).truncatingRemainder(dividingBy: 360.0)
        return angle
    }
}

// MARK: - Animated Custom Vector Fan View
/// Uses `TimelineView` directly without `Animatable` conformance so frame updates stay capped
/// at `minimumInterval` (30 FPS) rather than triggering 120Hz `Animatable` body reconstructions.
struct SpinningFanView: View, Equatable {
    let currentSpeed: Double
    let maxSpeed: Double
    var size: CGFloat = 80
    var isActive: Bool = true
    var minimumInterval: Double? = 1.0 / 30.0
    @State private var tracker = FanRotationTracker()

    static func == (lhs: SpinningFanView, rhs: SpinningFanView) -> Bool {
        Int(lhs.currentSpeed) == Int(rhs.currentSpeed) &&
        lhs.size == rhs.size &&
        lhs.isActive == rhs.isActive &&
        lhs.minimumInterval == rhs.minimumInterval
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: minimumInterval, paused: currentSpeed <= 0 || !isActive)) { timeline in
            let currentAngle = tracker.angle(at: timeline.date, speed: currentSpeed)
            Image(systemName: "fan.fill")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.white.opacity(currentSpeed > 0 ? 0.8 : 0.3))
                .frame(width: size, height: size)
                .rotationEffect(.degrees(currentAngle))
        }
        .background {
            // Static lightweight halo avoids per-frame Core Animation shadow blur passes without shifting layout bounds
            if currentSpeed > 1000 {
                Circle()
                    .fill(Color.teal.opacity(currentSpeed > 3000 ? 0.14 : 0.08))
                    .frame(width: size * 1.18, height: size * 1.18)
            }
        }
    }
}
