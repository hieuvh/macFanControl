import Foundation
import SwiftUI

// MARK: - Scoped UI Observables (Avoid Full App Scene / Config Re-evaluations)

@MainActor
final class MenuBarIconState: ObservableObject {
    /// -1 = no fans detected, 0 = 0 RPM, 1 = >0 RPM, 2 = >=3500 RPM, 3 = >=5500 RPM
    @Published var level: Int = -1
    @Published var displayMode: MenuBarDisplayMode = .iconOnly
    @Published var tempText: String? = nil
    @Published var rpmText: String? = nil
    @Published var isEmergency: Bool = false
    @Published var isCoolDown: Bool = false
}

@MainActor
final class MainWindowState: ObservableObject {
    /// True when the main window is open and not miniaturized (keeps view hierarchy mounted to preserve scroll/tab state).
    @Published var isOpen: Bool = false
    /// True when open AND at least partially visible on screen (not completely occluded behind another window or inactive Space).
    @Published var isVisible: Bool = false
}

/// Fast-changing telemetry and transient thermal/power context, isolated from `FanViewModel`
/// so periodic 1.5s polling and 1s countdown ticks never invalidate Settings/Rules/ContentView.
@MainActor
final class TelemetryState: ObservableObject {
    @Published var snapshot: FanSnapshot = FanSnapshot(fans: [], cpuTemp: nil, gpuTemp: nil, batteryTemp: nil, timestamp: Date())
    @Published var tempHistory: [TempRecord] = []
    @Published var coolDown: CoolDownState = CoolDownState()
    @Published var isEmergencyOverrideActive: Bool = false
    @Published var emergencyReason: String? = nil
    @Published var powerSource: PowerSource = .unknown
    @Published var isLowPowerMode: Bool = false
    @Published var thermalLevel: SystemThermalLevel = .nominal
}
