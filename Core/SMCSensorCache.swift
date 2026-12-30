import Foundation

/// Discovers and caches valid SMC fan specifications and precomputed `UInt32` temperature sensor key codes once.
final class SMCSensorCache {
    struct FanSpec {
        let id: Int
        let name: String
        let minSpeed: Int
        let maxSpeed: Int
        let actualKeyCode: UInt32
        let targetKeyCode: UInt32
        let modeKeyCode: UInt32
    }

    enum TempReadScope {
        case none
        case cpuOnly
        case all
    }

    private static let cpuKeyCodes: [UInt32] = [
        smcFourCC("Tp09"), smcFourCC("Tp0T"), smcFourCC("Tp01"), smcFourCC("Tp05"),
        smcFourCC("Tp0D"), smcFourCC("Tp0C"), smcFourCC("Tp0g"), smcFourCC("Tp0h"),
        smcFourCC("Te0S"), smcFourCC("TC0P"), smcFourCC("TC0D"), smcFourCC("TC0F"),
        smcFourCC("TC1C"), smcFourCC("TCAD"), smcFourCC("TCBD")
    ]
    private static let gpuKeyCodes: [UInt32] = [
        smcFourCC("Tg05"), smcFourCC("Tg0j"), smcFourCC("Tg0g"), smcFourCC("Tg01"),
        smcFourCC("Tg0c"), smcFourCC("TG0D"), smcFourCC("TG0H"), smcFourCC("TG0P")
    ]
    private static let batteryKeyCodes: [UInt32] = [
        smcFourCC("TB0T"), smcFourCC("TB1T"), smcFourCC("TB2T"),
        smcFourCC("Tw0P"), smcFourCC("Ts0P"), smcFourCC("Th0H")
    ]

    private var fanSpecs: [FanSpec]?
    private var cpuKeyCode: UInt32 = 0
    private var gpuKeyCode: UInt32 = 0
    private var batteryKeyCode: UInt32 = 0
    private var hasProbedCpu = false
    private var hasProbedGpu = false
    private var hasProbedBattery = false

    func readSnapshot(includeFanDetails: Bool, tempScope: TempReadScope, previous: FanSnapshot) -> FanSnapshot? {
        let smc = SMC.shared
        let specs = resolveFanSpecs(smc: smc)
        guard !specs.isEmpty else { return nil }

        var fansList: [FanJSON] = []
        fansList.reserveCapacity(specs.count)

        for spec in specs {
            let current = Int(smc.getValue(keyCode: spec.actualKeyCode) ?? 0)
            let prevFan: FanJSON?
            if spec.id < previous.fans.count && previous.fans[spec.id].id == spec.id {
                prevFan = previous.fans[spec.id]
            } else {
                prevFan = previous.fans.first(where: { $0.id == spec.id })
            }

            let target: Int
            let mode: FanMode
            if includeFanDetails || prevFan == nil {
                target = Int(smc.getValue(keyCode: spec.targetKeyCode) ?? 0)
                let modeVal = Int(smc.getValue(keyCode: spec.modeKeyCode, allowZeroBytes: true) ?? 0)
                mode = FanMode(rawValue: modeVal) ?? .automatic
            } else {
                target = prevFan!.targetSpeed
                mode = prevFan!.mode
            }

            fansList.append(FanJSON(
                id: spec.id,
                name: spec.name,
                currentSpeed: current,
                minSpeed: spec.minSpeed,
                maxSpeed: spec.maxSpeed,
                targetSpeed: target,
                mode: mode
            ))
        }

        let currentCpu: Double?
        let currentGpu: Double?
        let currentBatt: Double?
        switch tempScope {
        case .all:
            currentCpu = readCachedTemp(smc: smc, cachedCode: &cpuKeyCode, hasProbed: &hasProbedCpu, fallbackCodes: Self.cpuKeyCodes)
            currentGpu = readCachedTemp(smc: smc, cachedCode: &gpuKeyCode, hasProbed: &hasProbedGpu, fallbackCodes: Self.gpuKeyCodes)
            currentBatt = readCachedTemp(smc: smc, cachedCode: &batteryKeyCode, hasProbed: &hasProbedBattery, fallbackCodes: Self.batteryKeyCodes)
        case .cpuOnly:
            currentCpu = readCachedTemp(smc: smc, cachedCode: &cpuKeyCode, hasProbed: &hasProbedCpu, fallbackCodes: Self.cpuKeyCodes)
            currentGpu = previous.gpuTemp
            currentBatt = previous.batteryTemp
        case .none:
            currentCpu = previous.cpuTemp
            currentGpu = previous.gpuTemp
            currentBatt = previous.batteryTemp
        }

        return FanSnapshot(
            fans: fansList,
            cpuTemp: currentCpu,
            gpuTemp: currentGpu,
            batteryTemp: currentBatt,
            timestamp: Date()
        )
    }

    private func resolveFanSpecs(smc: SMC) -> [FanSpec] {
        if let existing = fanSpecs {
            return existing
        }
        guard let fanCountVal = smc.getValue(keyCode: SMCWellKnownKey.fanCount) else { return [] }
        let fanCount = Int(fanCountVal)
        guard fanCount > 0 else { return [] }

        var specs: [FanSpec] = []
        specs.reserveCapacity(fanCount)
        for i in 0..<fanCount {
            let name: String
            if fanCount == 2 {
                name = i == 0 ? "Left" : "Right"
            } else if fanCount == 1 {
                name = "Fan"
            } else {
                name = "Fan \(i + 1)"
            }
            let minS = Int(smc.getValue(keyCode: SMCWellKnownKey.fanMin(i)) ?? 0)
            let maxS = Int(smc.getValue(keyCode: SMCWellKnownKey.fanMax(i)) ?? 0)
            specs.append(FanSpec(
                id: i,
                name: name,
                minSpeed: minS,
                maxSpeed: maxS,
                actualKeyCode: SMCWellKnownKey.fanActual(i),
                targetKeyCode: SMCWellKnownKey.fanTarget(i),
                modeKeyCode: smc.fanModeKeyCode(i)
            ))
        }

        if specs.allSatisfy({ $0.maxSpeed > 0 }) {
            fanSpecs = specs
        }
        return specs
    }

    /// Quantizes temperatures to 0.1°C precision to suppress sub-0.05°C IEEE-754 float jitter from triggering SwiftUI diffs.
    @inline(__always)
    private static func quantizeTenth(_ value: Double) -> Double {
        (value * 10.0).rounded() / 10.0
    }

    private func readCachedTemp(smc: SMC, cachedCode: inout UInt32, hasProbed: inout Bool, fallbackCodes: [UInt32]) -> Double? {
        if cachedCode != 0 {
            if let val = smc.getValue(keyCode: cachedCode), val > 0 && val < 150 {
                return Self.quantizeTenth(val)
            }
            cachedCode = 0
            hasProbed = false
        }

        guard !hasProbed else { return nil }
        hasProbed = true

        for code in fallbackCodes {
            if let val = smc.getValue(keyCode: code), val > 0 && val < 150 {
                cachedCode = code
                return Self.quantizeTenth(val)
            }
        }
        return nil
    }
}
