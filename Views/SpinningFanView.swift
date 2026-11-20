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
        // 1000 RPM -> 210 deg/sec (~3.5 deg/frame at 60Hz), identical on 60Hz and 120Hz displays
        let degreesPerSecond = max(speed, 200.0) * 0.21
        angle = (angle + degreesPerSecond * dt).truncatingRemainder(dividingBy: 360.0)
        return angle
    }
}

// MARK: - Animated Custom Vector Fan View
struct SpinningFanView: View, Animatable {
    var currentSpeed: Double
    let maxSpeed: Double
    var size: CGFloat = 80 // Default size for main app
    var isActive: Bool = true
    var minimumInterval: Double? = 1.0 / 60.0
    @State private var tracker = FanRotationTracker()
    
    var animatableData: Double {
        get { currentSpeed }
        set { currentSpeed = newValue }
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
                .shadow(color: Color.teal.opacity(currentSpeed > 1000 ? 0.6 : 0), radius: currentSpeed > 3000 ? 6 : 2)
        }
    }
}
