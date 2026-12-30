import Foundation

// MARK: - Telemetry Models
struct FanJSON: Codable, Identifiable, Equatable {
    let id: Int
    let name: String
    var currentSpeed: Int
    let minSpeed: Int
    let maxSpeed: Int
    var targetSpeed: Int
    var mode: FanMode
}

struct FanSnapshot: Codable, Equatable {
    var fans: [FanJSON]
    let cpuTemp: Double?
    let gpuTemp: Double?
    let batteryTemp: Double?
    let timestamp: Date

    init(
        fans: [FanJSON],
        cpuTemp: Double?,
        gpuTemp: Double?,
        batteryTemp: Double?,
        timestamp: Date = Date()
    ) {
        self.fans = fans
        self.cpuTemp = cpuTemp
        self.gpuTemp = gpuTemp
        self.batteryTemp = batteryTemp
        self.timestamp = timestamp
    }

    /// Compare hardware readings only, ignoring `timestamp` so unchanged polls don't trigger SwiftUI diffs.
    static func == (lhs: FanSnapshot, rhs: FanSnapshot) -> Bool {
        lhs.fans == rhs.fans &&
        lhs.cpuTemp == rhs.cpuTemp &&
        lhs.gpuTemp == rhs.gpuTemp &&
        lhs.batteryTemp == rhs.batteryTemp
    }
}

// MARK: - System Context Models
enum PowerSource: String, Codable, Equatable {
    case ac = "AC Power"
    case battery = "Battery"
    case unknown = "Unknown"
    
    var iconName: String {
        switch self {
        case .ac: return "bolt.fill"
        case .battery: return "battery.75"
        case .unknown: return "powerplug"
        }
    }
}

enum SystemThermalLevel: Int, Codable, Comparable, CaseIterable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3
    
    static func < (lhs: SystemThermalLevel, rhs: SystemThermalLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
    
    init(processThermalState: ProcessInfo.ThermalState) {
        switch processThermalState {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }
    
    var displayName: String {
        switch self {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        }
    }
    
    var shortLabel: String {
        switch self {
        case .nominal: return "Normal"
        case .fair: return "Warm"
        case .serious: return "Throttling"
        case .critical: return "Critical"
        }
    }
}

enum MenuBarDisplayMode: String, Codable, CaseIterable, Identifiable {
    case iconOnly = "Icon Only"
    case iconAndTemp = "Icon + CPU °C"
    case iconAndRPM = "Icon + RPM"
    case iconTempAndRPM = "Icon + °C & RPM"
    
    var id: String { rawValue }
    
    var requiresTemperature: Bool {
        self == .iconAndTemp || self == .iconTempAndRPM
    }
}

// MARK: - Quick Cool-Down Model
enum CoolDownMode: Equatable {
    case duration(seconds: Int)
    case targetTemp(celsius: Double)
}

struct CoolDownState: Equatable {
    var isActive: Bool = false
    var mode: CoolDownMode = .duration(seconds: 180)
    var startedAt: Date? = nil
    var endsAt: Date? = nil
    var remainingSeconds: Int = 0
    
    var statusText: String {
        guard isActive else { return "" }
        switch mode {
        case .duration:
            let mins = remainingSeconds / 60
            let secs = remainingSeconds % 60
            return String(format: "%d:%02d left", mins, secs)
        case .targetTemp(let target):
            return "Cooling to ≤\(Int(target))°C"
        }
    }
}
