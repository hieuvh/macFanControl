import Foundation

// MARK: - Models for Telemetry
struct FanJSON: Codable, Identifiable, Equatable {
    let id: Int
    let name: String
    var currentSpeed: Int
    let minSpeed: Int
    let maxSpeed: Int
    var targetSpeed: Int
    var mode: FanMode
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
    
    var label: String {
        switch self {
        case .duration(let seconds):
            let mins = max(1, seconds / 60)
            return "\(mins)m Boost"
        case .targetTemp(let celsius):
            return "Until ≤\(Int(celsius))°C"
        }
    }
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

// MARK: - Auto-Trigger Rules Model
struct TriggerRule: Identifiable, Codable, Hashable {
    var id = UUID()
    var isEnabled: Bool = true
    var sensor: SensorType = .cpu
    var thresholdTemp: Double = 45.0
    var targetSpeedPercent: Double = 50.0
    var ruleType: RuleType = .threshold
    var minTemp: Double = 40.0
    var maxTemp: Double = 80.0
    var minSpeedPercent: Double = 20.0
    var maxSpeedPercent: Double = 100.0
    var powerCondition: PowerCondition = .any
    var sustainSeconds: Int = 0
    /// Used when `sensor == .thermalPressure` (1 = Fair, 2 = Serious, 3 = Critical)
    var minThermalLevel: SystemThermalLevel = .serious
    
    enum SensorType: String, Codable, CaseIterable {
        case cpu = "CPU"
        case gpu = "GPU"
        case battery = "Battery"
        case thermalPressure = "Thermal"
        
        static var temperatureSensors: [SensorType] {
            [.cpu, .gpu, .battery]
        }
        
        var isTemperatureSensor: Bool {
            self != .thermalPressure
        }
    }

    enum RuleType: String, Codable, CaseIterable {
        case threshold = "Threshold"
        case curve = "Min/Max Curve"
    }
    
    enum PowerCondition: String, Codable, CaseIterable {
        case any = "Any Power"
        case acOnly = "AC Only"
        case batteryOnly = "Battery Only"
        
        func matches(_ current: PowerSource) -> Bool {
            switch self {
            case .any: return true
            case .acOnly: return current == .ac
            case .batteryOnly: return current == .battery
            }
        }
    }

    init(
        id: UUID = UUID(),
        isEnabled: Bool = true,
        sensor: SensorType = .cpu,
        thresholdTemp: Double = 45.0,
        targetSpeedPercent: Double = 50.0,
        ruleType: RuleType = .threshold,
        minTemp: Double = 40.0,
        maxTemp: Double = 80.0,
        minSpeedPercent: Double = 20.0,
        maxSpeedPercent: Double = 100.0,
        powerCondition: PowerCondition = .any,
        sustainSeconds: Int = 0,
        minThermalLevel: SystemThermalLevel = .serious
    ) {
        self.id = id
        self.isEnabled = isEnabled
        self.sensor = sensor
        self.thresholdTemp = thresholdTemp
        self.targetSpeedPercent = targetSpeedPercent
        self.ruleType = ruleType
        self.minTemp = minTemp
        self.maxTemp = maxTemp
        self.minSpeedPercent = minSpeedPercent
        self.maxSpeedPercent = maxSpeedPercent
        self.powerCondition = powerCondition
        self.sustainSeconds = sustainSeconds
        self.minThermalLevel = minThermalLevel
    }

    enum CodingKeys: String, CodingKey {
        case id, isEnabled, sensor, thresholdTemp, targetSpeedPercent, ruleType
        case minTemp, maxTemp, minSpeedPercent, maxSpeedPercent
        case powerCondition, sustainSeconds, minThermalLevel
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        sensor = try container.decodeIfPresent(SensorType.self, forKey: .sensor) ?? .cpu
        thresholdTemp = try container.decodeIfPresent(Double.self, forKey: .thresholdTemp) ?? 45.0
        targetSpeedPercent = try container.decodeIfPresent(Double.self, forKey: .targetSpeedPercent) ?? 50.0
        ruleType = try container.decodeIfPresent(RuleType.self, forKey: .ruleType) ?? .threshold
        minTemp = try container.decodeIfPresent(Double.self, forKey: .minTemp) ?? 40.0
        maxTemp = try container.decodeIfPresent(Double.self, forKey: .maxTemp) ?? 80.0
        minSpeedPercent = try container.decodeIfPresent(Double.self, forKey: .minSpeedPercent) ?? 20.0
        maxSpeedPercent = try container.decodeIfPresent(Double.self, forKey: .maxSpeedPercent) ?? 100.0
        powerCondition = try container.decodeIfPresent(PowerCondition.self, forKey: .powerCondition) ?? .any
        sustainSeconds = try container.decodeIfPresent(Int.self, forKey: .sustainSeconds) ?? 0
        minThermalLevel = try container.decodeIfPresent(SystemThermalLevel.self, forKey: .minThermalLevel) ?? .serious
    }
}

// MARK: - Multi-Profile Model
struct FanProfile: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var icon: String
    var isBuiltIn: Bool
    var rules: [TriggerRule]
    
    init(
        id: UUID = UUID(),
        name: String,
        icon: String = "slider.horizontal.3",
        isBuiltIn: Bool = false,
        rules: [TriggerRule]
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.isBuiltIn = isBuiltIn
        self.rules = rules
    }
    
    static let defaultProfiles: [FanProfile] = [
        FanProfile(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            name: "Silent",
            icon: "moon.fill",
            isBuiltIn: true,
            rules: [
                TriggerRule(
                    isEnabled: true,
                    sensor: .cpu,
                    ruleType: .curve,
                    minTemp: 75,
                    maxTemp: 94,
                    minSpeedPercent: 20,
                    maxSpeedPercent: 75,
                    powerCondition: .any,
                    sustainSeconds: 10
                ),
                TriggerRule(
                    isEnabled: true,
                    sensor: .thermalPressure,
                    targetSpeedPercent: 70,
                    ruleType: .threshold,
                    powerCondition: .any,
                    sustainSeconds: 5,
                    minThermalLevel: .serious
                )
            ]
        ),
        FanProfile(
            id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            name: "Balanced",
            icon: "gauge.medium",
            isBuiltIn: true,
            rules: [
                TriggerRule(
                    isEnabled: true,
                    sensor: .cpu,
                    ruleType: .curve,
                    minTemp: 62,
                    maxTemp: 88,
                    minSpeedPercent: 25,
                    maxSpeedPercent: 85,
                    powerCondition: .any,
                    sustainSeconds: 5
                ),
                TriggerRule(
                    isEnabled: true,
                    sensor: .battery,
                    thresholdTemp: 40,
                    targetSpeedPercent: 55,
                    ruleType: .threshold,
                    powerCondition: .acOnly,
                    sustainSeconds: 10
                ),
                TriggerRule(
                    isEnabled: true,
                    sensor: .thermalPressure,
                    targetSpeedPercent: 85,
                    ruleType: .threshold,
                    powerCondition: .any,
                    sustainSeconds: 3,
                    minThermalLevel: .serious
                )
            ]
        ),
        FanProfile(
            id: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
            name: "Performance",
            icon: "flame.fill",
            isBuiltIn: true,
            rules: [
                TriggerRule(
                    isEnabled: true,
                    sensor: .cpu,
                    ruleType: .curve,
                    minTemp: 52,
                    maxTemp: 80,
                    minSpeedPercent: 40,
                    maxSpeedPercent: 100,
                    powerCondition: .any,
                    sustainSeconds: 3
                ),
                TriggerRule(
                    isEnabled: true,
                    sensor: .gpu,
                    ruleType: .curve,
                    minTemp: 55,
                    maxTemp: 80,
                    minSpeedPercent: 40,
                    maxSpeedPercent: 100,
                    powerCondition: .any,
                    sustainSeconds: 3
                )
            ]
        ),
        FanProfile(
            id: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!,
            name: "Battery Care",
            icon: "battery.100.bolt",
            isBuiltIn: true,
            rules: [
                TriggerRule(
                    isEnabled: true,
                    sensor: .battery,
                    ruleType: .curve,
                    minTemp: 36,
                    maxTemp: 44,
                    minSpeedPercent: 35,
                    maxSpeedPercent: 90,
                    powerCondition: .acOnly,
                    sustainSeconds: 5
                ),
                TriggerRule(
                    isEnabled: true,
                    sensor: .cpu,
                    thresholdTemp: 75,
                    targetSpeedPercent: 70,
                    ruleType: .threshold,
                    powerCondition: .any,
                    sustainSeconds: 5
                )
            ]
        )
    ]
}

// MARK: - App-Aware Rule Model
struct AppRule: Identifiable, Codable, Equatable {
    var id: UUID
    var bundleIdentifier: String
    var appName: String
    var profileId: UUID
    var isEnabled: Bool
    
    init(
        id: UUID = UUID(),
        bundleIdentifier: String,
        appName: String,
        profileId: UUID,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.profileId = profileId
        self.isEnabled = isEnabled
    }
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
