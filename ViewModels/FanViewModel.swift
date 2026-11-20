import SwiftUI
import AppKit
import ServiceManagement

// MARK: - Scoped UI Observables (Avoid Full App Scene Re-evaluations)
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
    @Published var isVisible: Bool = false
}

// MARK: - Cached SMC Hardware Sensor Discovery
private final class SMCSensorCache {
    struct FanSpec {
        let id: Int
        let name: String
        let minSpeed: Int
        let maxSpeed: Int
    }

    enum TempReadScope {
        case none
        case cpuOnly
        case all
    }

    private static let cpuKeys = [
        "Tp09", "Tp0T", "Tp01", "Tp05", "Tp0D", "Tp0C", "Tp0g", "Tp0h", "Te0S",
        "TC0P", "TC0D", "TC0F", "TC1C", "TCAD", "TCBD"
    ]
    private static let gpuKeys = [
        "Tg05", "Tg0j", "Tg0g", "Tg01", "Tg0c",
        "TG0D", "TG0H", "TG0P"
    ]
    private static let batteryKeys = [
        "TB0T", "TB1T", "TB2T", "Tw0P", "Ts0P", "Th0H"
    ]

    private var fanSpecs: [FanSpec]?
    private var cpuKey: String?
    private var gpuKey: String?
    private var batteryKey: String?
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
            let current = Int(smc.getValue("F\(spec.id)Ac") ?? 0)
            let prevFan: FanJSON?
            if spec.id < previous.fans.count && previous.fans[spec.id].id == spec.id {
                prevFan = previous.fans[spec.id]
            } else {
                prevFan = previous.fans.first(where: { $0.id == spec.id })
            }

            let target: Int
            let mode: FanMode
            if includeFanDetails || prevFan == nil {
                target = Int(smc.getValue("F\(spec.id)Tg") ?? 0)
                let modeKey = smc.fanModeKey(spec.id)
                let modeVal = Int(smc.getValue(modeKey) ?? 0)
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
            currentCpu = readCachedTemp(smc: smc, cachedKey: &cpuKey, hasProbed: &hasProbedCpu, fallbackKeys: Self.cpuKeys)
            currentGpu = readCachedTemp(smc: smc, cachedKey: &gpuKey, hasProbed: &hasProbedGpu, fallbackKeys: Self.gpuKeys)
            currentBatt = readCachedTemp(smc: smc, cachedKey: &batteryKey, hasProbed: &hasProbedBattery, fallbackKeys: Self.batteryKeys)
        case .cpuOnly:
            currentCpu = readCachedTemp(smc: smc, cachedKey: &cpuKey, hasProbed: &hasProbedCpu, fallbackKeys: Self.cpuKeys)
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
        guard let fanCountVal = smc.getValue("FNum") else { return [] }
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
            let minS = Int(smc.getValue("F\(i)Mn") ?? 0)
            let maxS = Int(smc.getValue("F\(i)Mx") ?? 0)
            specs.append(FanSpec(id: i, name: name, minSpeed: minS, maxSpeed: maxS))
        }

        // Only cache specs once valid max speeds are returned
        if specs.allSatisfy({ $0.maxSpeed > 0 }) {
            fanSpecs = specs
        }
        return specs
    }

    private func readCachedTemp(smc: SMC, cachedKey: inout String?, hasProbed: inout Bool, fallbackKeys: [String]) -> Double? {
        if let key = cachedKey {
            if let val = smc.getValue(key), val > 0 && val < 150 {
                return val
            }
            // Cached key stopped returning a valid value; re-probe once
            cachedKey = nil
            hasProbed = false
        }

        guard !hasProbed else { return nil }
        hasProbed = true

        for key in fallbackKeys {
            if let val = smc.getValue(key), val > 0 && val < 150 {
                cachedKey = key
                return val
            }
        }
        return nil
    }
}

// MARK: - Serialized Coalescing Helper Executor
private final class HelperCommandExecutor {
    enum Command {
        case setBatch([(fanId: Int, mode: FanMode, speed: Int?)])
        case reset
    }

    private let queue = DispatchQueue(label: "com.utility.macfancontrol.helper", qos: .userInitiated)
    private let stateLock = NSLock()
    private var isRunning = false
    private var pendingCommand: (path: String, command: Command)?

    func enqueue(path: String, command: Command) {
        stateLock.lock()
        pendingCommand = (path, command)
        let shouldStart = !isRunning
        if shouldStart {
            isRunning = true
        }
        stateLock.unlock()

        if shouldStart {
            queue.async { [weak self] in
                self?.drainLoop()
            }
        }
    }

    /// Executes immediately and synchronously (used for safe reset on app quit / system sleep).
    func runSync(path: String, command: Command) {
        stateLock.lock()
        pendingCommand = nil
        stateLock.unlock()
        queue.sync {
            runProcess(path: path, command: command)
        }
    }

    private func drainLoop() {
        while true {
            stateLock.lock()
            guard let next = pendingCommand else {
                isRunning = false
                stateLock.unlock()
                return
            }
            pendingCommand = nil
            stateLock.unlock()

            runProcess(path: next.path, command: next.command)
        }
    }

    private func runProcess(path: String, command: Command) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)

        switch command {
        case .reset:
            task.arguments = ["reset"]
        case .setBatch(let updates):
            if updates.count == 1, let single = updates.first {
                var args = ["set", "\(single.fanId)", "\(single.mode.rawValue)"]
                if single.mode == .forced, let spd = single.speed {
                    args.append("\(spd)")
                }
                task.arguments = args
            } else {
                var args = ["set-batch"]
                for u in updates {
                    if u.mode == .forced, let spd = u.speed {
                        args.append("\(u.fanId):\(u.mode.rawValue):\(spd)")
                    } else {
                        args.append("\(u.fanId):\(u.mode.rawValue)")
                    }
                }
                task.arguments = args
            }
        }

        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            print("smc-helper execution failed: \(error)")
        }
    }
}

// MARK: - Background Batched File-Backed Temperature History Store
private final class TempHistoryStore {
    private let ioQueue = DispatchQueue(label: "com.utility.macfancontrol.history", qos: .background)
    private let legacyDefaultsKey = "tempHistory"
    private let maxAge: TimeInterval = 12 * 3600
    private let flushInterval: TimeInterval = 5 * 60 // Flush to SSD every 5 minutes in background

    private var cachedRecords: [TempRecord]?
    private var pendingRecords: [TempRecord] = []
    private var lastFlushTime: Date = Date()

    private lazy var fileURL: URL? = {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = appSupport.appendingPathComponent("macFanControl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("temp_history.json")
    }()

    func loadAll(completion: @escaping ([TempRecord]) -> Void) {
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            let records = self.loadAndMergeOnQueue(keepCache: true)
            DispatchQueue.main.async {
                completion(records)
            }
        }
    }

    func append(_ record: TempRecord, isWindowVisible: Bool, completion: (([TempRecord]) -> Void)? = nil) {
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            self.pendingRecords.append(record)
            let shouldFlushToDisk = record.timestamp.timeIntervalSince(self.lastFlushTime) >= self.flushInterval
                || self.pendingRecords.count >= 10

            if isWindowVisible {
                let records = self.loadAndMergeOnQueue(keepCache: true)
                if shouldFlushToDisk {
                    self.persistOnQueue(records)
                    self.lastFlushTime = record.timestamp
                }
                if let completion = completion {
                    DispatchQueue.main.async {
                        completion(records)
                    }
                }
            } else if shouldFlushToDisk {
                // Flush pending batch to SSD and immediately drop full cache to keep background RAM minimal
                let records = self.loadAndMergeOnQueue(keepCache: false)
                self.persistOnQueue(records)
                self.lastFlushTime = record.timestamp
            }
        }
    }

    func flushAsync() {
        ioQueue.async { [weak self] in
            guard let self = self, !self.pendingRecords.isEmpty else { return }
            let keepCache = (self.cachedRecords != nil)
            let records = self.loadAndMergeOnQueue(keepCache: keepCache)
            self.persistOnQueue(records)
            self.lastFlushTime = Date()
        }
    }

    func flushSync() {
        ioQueue.sync {
            guard !pendingRecords.isEmpty else { return }
            let records = loadAndMergeOnQueue(keepCache: false)
            persistOnQueue(records)
            lastFlushTime = Date()
        }
    }

    func releaseMemoryCache() {
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            if !self.pendingRecords.isEmpty {
                let records = self.loadAndMergeOnQueue(keepCache: false)
                self.persistOnQueue(records)
                self.lastFlushTime = Date()
            } else {
                self.cachedRecords = nil
            }
        }
    }

    private func loadAndMergeOnQueue(keepCache: Bool) -> [TempRecord] {
        var loaded: [TempRecord]
        if let cached = cachedRecords {
            loaded = cached
        } else if let url = fileURL,
                  let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode([TempRecord].self, from: data) {
            loaded = decoded
        } else if let legacyData = UserDefaults.standard.data(forKey: legacyDefaultsKey),
                  let decoded = try? JSONDecoder().decode([TempRecord].self, from: legacyData) {
            loaded = decoded
            persistOnQueue(loaded)
            UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
        } else {
            loaded = []
        }

        if !pendingRecords.isEmpty {
            loaded.append(contentsOf: pendingRecords)
            pendingRecords.removeAll(keepingCapacity: true)
        }

        let cutoff = Date().addingTimeInterval(-maxAge)
        loaded.removeAll { $0.timestamp < cutoff }

        cachedRecords = keepCache ? loaded : nil
        return loaded
    }

    private func persistOnQueue(_ records: [TempRecord]) {
        guard let url = fileURL,
              let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - View Model
@MainActor
class FanViewModel: ObservableObject {
    @Published var snapshot: FanSnapshot = FanSnapshot(fans: [], cpuTemp: nil, gpuTemp: nil, batteryTemp: nil, timestamp: Date())
    @Published var tempHistory: [TempRecord] = []

    /// Scoped observables prevent background/popover ticks from invalidating `FanControlApp.body`
    let menuIconState = MenuBarIconState()
    let mainWindowState = MainWindowState()

    /// Always holds the latest telemetry (including background ticks when `@Published snapshot` is not emitted)
    private var latestSnapshot: FanSnapshot = FanSnapshot(fans: [], cpuTemp: nil, gpuTemp: nil, batteryTemp: nil, timestamp: Date())

    private static let csvDateFormatter = ISO8601DateFormatter()
    
    public var fans: [FanJSON] {
        get { snapshot.fans }
        set {
            latestSnapshot.fans = newValue
            if isAnyUIVisible {
                snapshot.fans = newValue
            }
            updateMenuIconState(from: latestSnapshot)
        }
    }
    public var cpuTemp: Double? { snapshot.cpuTemp }
    public var gpuTemp: Double? { snapshot.gpuTemp }
    public var batteryTemp: Double? { snapshot.batteryTemp }
    
    private var lastHistoryRecordTime: Date? = nil
    private var isLoadingSettings = false
    private var isSystemSleeping = false
    private var isSyncingProfileRules = false

    // MARK: - Debounced Persistence Flags (Zero Synchronous JSON Encoding While Dragging Sliders)
    private var pendingSaveProfiles = false
    private var pendingSaveRules = false
    private var pendingSaveAppRules = false
    private var pendingSaveEmergencyLimits = false
    private var persistWorkItem: DispatchWorkItem? = nil
    
    @Published var isAuthorized: Bool = false
    @Published var linkedFans: Bool = false {
        didSet {
            guard !isLoadingSettings else { return }
            UserDefaults.standard.set(linkedFans, forKey: "linkedFans")
        }
    }
    @Published var errorMessage: String? = nil
    
    // MARK: - Tier 1: Safety Guard & Quick Cool-Down
    @Published var emergencyOverrideEnabled: Bool = true {
        didSet {
            guard !isLoadingSettings else { return }
            UserDefaults.standard.set(emergencyOverrideEnabled, forKey: "emergencyOverrideEnabled")
            if !emergencyOverrideEnabled && isEmergencyOverrideActive {
                clearEmergencyOverride()
            }
            updateTimerFrequency()
        }
    }
    @Published var emergencyCpuTemp: Double = 95.0 {
        didSet {
            guard !isLoadingSettings else { return }
            pendingSaveEmergencyLimits = true
            scheduleDebouncedPersistence()
        }
    }
    @Published var emergencyBatteryTemp: Double = 45.0 {
        didSet {
            guard !isLoadingSettings else { return }
            pendingSaveEmergencyLimits = true
            scheduleDebouncedPersistence()
        }
    }
    @Published var isEmergencyOverrideActive: Bool = false
    @Published var emergencyReason: String? = nil

    @Published var autoResetOnQuit: Bool = true {
        didSet {
            guard !isLoadingSettings else { return }
            UserDefaults.standard.set(autoResetOnQuit, forKey: "autoResetOnQuit")
        }
    }
    @Published var autoResetOnSleep: Bool = true {
        didSet {
            guard !isLoadingSettings else { return }
            UserDefaults.standard.set(autoResetOnSleep, forKey: "autoResetOnSleep")
        }
    }
    @Published var coolDown: CoolDownState = CoolDownState()
    private var coolDownTimer: DispatchSourceTimer? = nil

    // MARK: - Tier 2: System Context (Power, Thermal Pressure, Spike Filter)
    @Published var powerSource: PowerSource = .unknown
    @Published var isLowPowerMode: Bool = false
    @Published var thermalLevel: SystemThermalLevel = .nominal
    @Published var isManualOverrideActive: Bool = false

    // MARK: - Tier 3: Profiles, Power Auto-Switch & App-Aware
    @Published var profiles: [FanProfile] = FanProfile.defaultProfiles {
        didSet {
            guard !isLoadingSettings else { return }
            pendingSaveProfiles = true
            scheduleDebouncedPersistence()
        }
    }
    @Published var activeProfileId: UUID? = nil {
        didSet {
            guard !isLoadingSettings else { return }
            if let id = activeProfileId {
                UserDefaults.standard.set(id.uuidString, forKey: "activeProfileId")
            } else {
                UserDefaults.standard.removeObject(forKey: "activeProfileId")
            }
        }
    }
    @Published var acAutoProfileId: UUID? = nil {
        didSet {
            guard !isLoadingSettings else { return }
            if let id = acAutoProfileId {
                UserDefaults.standard.set(id.uuidString, forKey: "acAutoProfileId")
            } else {
                UserDefaults.standard.removeObject(forKey: "acAutoProfileId")
            }
        }
    }
    @Published var batteryAutoProfileId: UUID? = nil {
        didSet {
            guard !isLoadingSettings else { return }
            if let id = batteryAutoProfileId {
                UserDefaults.standard.set(id.uuidString, forKey: "batteryAutoProfileId")
            } else {
                UserDefaults.standard.removeObject(forKey: "batteryAutoProfileId")
            }
        }
    }
    @Published var isAppAwareEnabled: Bool = true {
        didSet {
            guard !isLoadingSettings else { return }
            UserDefaults.standard.set(isAppAwareEnabled, forKey: "isAppAwareEnabled")
            syncAppMonitoringRegistration()
            evaluateAppAwareRules()
        }
    }
    @Published var appRules: [AppRule] = [] {
        didSet {
            guard !isLoadingSettings else { return }
            pendingSaveAppRules = true
            scheduleDebouncedPersistence()
            syncAppMonitoringRegistration()
            evaluateAppAwareRules()
        }
    }
    @Published var activeAppRuleName: String? = nil
    private var isAppOverrideActive: Bool = false
    private var profileIdBeforeAppOverride: UUID? = nil
    private var wasRulesEnabledBeforeAppOverride: Bool = false

    // MARK: - Tier 4: Menu Bar Display Mode
    @Published var menuBarDisplayMode: MenuBarDisplayMode = .iconOnly {
        didSet {
            guard !isLoadingSettings else { return }
            UserDefaults.standard.set(menuBarDisplayMode.rawValue, forKey: "menuBarDisplayMode")
            menuIconState.displayMode = menuBarDisplayMode
            updateMenuIconState(from: latestSnapshot)
            updateTimerFrequency()
        }
    }

    var activeProfile: FanProfile? {
        guard let id = activeProfileId else { return nil }
        return profiles.first(where: { $0.id == id })
    }

    var isPureAutoMode: Bool {
        !isRulesEngineEnabled && !isManualOverrideActive && !coolDown.isActive && !isEmergencyOverrideActive
    }

    func isProfileEffectivelySelected(_ profileId: UUID) -> Bool {
        isRulesEngineEnabled && activeProfileId == profileId && !isManualOverrideActive && !coolDown.isActive
    }

    var activeStatusBadge: String {
        if isEmergencyOverrideActive { return "Emergency" }
        if coolDown.isActive { return coolDown.statusText }
        if isManualOverrideActive { return "Manual" }
        if let appName = activeAppRuleName, let profile = activeProfile {
            return "\(profile.name) · \(appName)"
        }
        if isRulesEngineEnabled, let profile = activeProfile { return profile.name }
        if isRulesEngineEnabled { return "Rules Active" }
        return "Auto"
    }

    private var isFetchingStatus: Bool = false

    private var isAnyUIVisible: Bool {
        mainWindowState.isVisible || isMenuBarPopoverVisible
    }
    
    var isAppWindowVisible: Bool {
        get { mainWindowState.isVisible }
        set {
            guard mainWindowState.isVisible != newValue else { return }
            mainWindowState.isVisible = newValue
            if newValue {
                syncUIOnReveal()
                expand()
            } else {
                shrink()
            }
            reconfigureCoolDownTimerForVisibility()
            updateTimerFrequency()
        }
    }
    
    var isMenuBarPopoverVisible: Bool = false {
        didSet {
            guard isMenuBarPopoverVisible != oldValue else { return }
            if isMenuBarPopoverVisible {
                syncUIOnReveal()
            }
            reconfigureCoolDownTimerForVisibility()
            updateTimerFrequency()
        }
    }
    
    private var currentInterval: TimeInterval = 0
    
    @Published var selectedTab: DashboardTab = .overview
    
    @Published var launchAtStartup: Bool = false {
        didSet {
            guard !isLoadingSettings, launchAtStartup != oldValue else { return }
            setLaunchAtStartup(enabled: launchAtStartup)
        }
    }
    
    @Published var rules: [TriggerRule] = [] {
        didSet {
            guard !isLoadingSettings else { return }
            pendingSaveRules = true
            if !isSyncingProfileRules, let activeId = activeProfileId,
               let idx = profiles.firstIndex(where: { $0.id == activeId }),
               profiles[idx].rules != rules {
                profiles[idx].rules = rules
            } else {
                scheduleDebouncedPersistence()
            }
        }
    }
    @Published var isRulesEngineEnabled: Bool = false {
        didSet {
            guard !isLoadingSettings else { return }
            UserDefaults.standard.set(isRulesEngineEnabled, forKey: "isRulesEngineEnabled")
            if isRulesEngineEnabled {
                isManualOverrideActive = false
                if activeProfileId == nil, let first = profiles.first {
                    activeProfileId = first.id
                    syncRulesFromActiveProfile()
                }
            }
            updateTimerFrequency()
            if !isRulesEngineEnabled && wasRuleApplied {
                resetAllInternal(clearManualFlag: true)
                resetRuleEvaluationState()
            }
        }
    }
    private var wasRuleApplied = false
    private var lastSetSpeedPercent: Double? = nil
    private var ruleFirstExceededAt: [UUID: Date] = [:]
    private var activeRuleIDs: Set<UUID> = []
    private let ruleHysteresisCelsius: Double = 2.0
    private let ruleSpeedDeadbandPercent: Double = 2.0
    
    private var timerSource: DispatchSourceTimer? = nil
    private var windowStateTask: Task<Void, Never>? = nil
    private let contextMonitor = SystemContextMonitor()
    private nonisolated let sensorCache = SMCSensorCache()
    private nonisolated let helperExecutor = HelperCommandExecutor()
    private nonisolated let historyStore = TempHistoryStore()
    
    var helperPath: String {
        let bundleHelper = Bundle.main.bundlePath + "/Contents/MacOS/smc-helper"
        if FileManager.default.fileExists(atPath: bundleHelper) {
            return bundleHelper
        }
        return FileManager.default.currentDirectoryPath + "/smc-helper"
    }
    
    init() {
        checkAuthorization()
        loadSettings()
        checkLaunchAtStartupStatus()
        setupContextMonitor()
        setupNotificationObservers()
        startPolling()
    }

    private func setupContextMonitor() {
        powerSource = contextMonitor.powerSource
        isLowPowerMode = contextMonitor.isLowPowerMode
        thermalLevel = contextMonitor.thermalLevel

        contextMonitor.onPowerStateChanged = { [weak self] newSource, lowPower in
            guard let self = self else { return }
            let previousSource = self.powerSource
            self.powerSource = newSource
            self.isLowPowerMode = lowPower
            if previousSource != newSource {
                self.handlePowerSourceTransition(to: newSource)
            }
            self.evaluateRules()
        }

        contextMonitor.onThermalLevelChanged = { [weak self] newLevel in
            guard let self = self else { return }
            self.thermalLevel = newLevel
            if newLevel >= .serious {
                self.updateStatus()
            } else {
                self.evaluateRules()
            }
        }

        contextMonitor.onRunningAppsChanged = { [weak self] _ in
            self?.evaluateAppAwareRules()
        }

        syncAppMonitoringRegistration()
        evaluateAppAwareRules()
    }

    private func syncAppMonitoringRegistration() {
        let shouldMonitor = isAppAwareEnabled && appRules.contains(where: { $0.isEnabled })
        contextMonitor.setAppMonitoringEnabled(shouldMonitor)
    }

    private func handlePowerSourceTransition(to newSource: PowerSource) {
        guard !isAppOverrideActive, !coolDown.isActive, !isEmergencyOverrideActive else { return }
        switch newSource {
        case .ac:
            if let targetId = acAutoProfileId, profiles.contains(where: { $0.id == targetId }) {
                selectProfile(targetId)
            }
        case .battery:
            if let targetId = batteryAutoProfileId, profiles.contains(where: { $0.id == targetId }) {
                selectProfile(targetId)
            }
        case .unknown:
            break
        }
    }

    private func syncUIOnReveal() {
        // Immediately expose latest cached reading so UI never flashes stale/empty values
        if snapshot != latestSnapshot {
            snapshot = latestSnapshot
        }
        // Sync timed cool-down countdown immediately before displaying
        if coolDown.isActive, let endsAt = coolDown.endsAt {
            let remaining = max(0, Int(ceil(endsAt.timeIntervalSinceNow)))
            if remaining == 0 {
                stopCoolDown(notify: true)
            } else if coolDown.remainingSeconds != remaining {
                coolDown.remainingSeconds = remaining
            }
        }
        // Trigger an immediate fresh SMC read instead of waiting for the next timer tick
        updateStatus()
    }
    
    func expand() {
        historyStore.loadAll { [weak self] records in
            guard let self = self, self.isAppWindowVisible else { return }
            self.tempHistory = records
            if self.lastHistoryRecordTime == nil {
                self.lastHistoryRecordTime = records.last?.timestamp
            }
        }
    }
    
    func shrink() {
        tempHistory.removeAll(keepingCapacity: false)
        historyStore.releaseMemoryCache()
    }
    
    private func setupNotificationObservers() {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleWindowNotification), name: NSWindow.didBecomeKeyNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleWindowNotification), name: NSWindow.didResignKeyNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleWindowNotification), name: NSWindow.willCloseNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleWindowNotification), name: NSWindow.didMiniaturizeNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleWindowNotification), name: NSWindow.didDeminiaturizeNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleAppWillTerminate), name: NSApplication.willTerminateNotification, object: nil)

        let wsnc = NSWorkspace.shared.notificationCenter
        wsnc.addObserver(self, selector: #selector(handleSystemWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(handleSystemDidWake), name: NSWorkspace.didWakeNotification, object: nil)
    }
    
    @objc private func handleWindowNotification() {
        windowStateTask?.cancel()
        windowStateTask = Task { [weak self] in
            // Debounce by 100ms to avoid double-triggers from SwiftUI scene reconstruction
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            self?.updateWindowVisibility()
        }
    }

    @objc private func handleSystemWillSleep() {
        isSystemSleeping = true
        timerSource?.cancel()
        timerSource = nil
        currentInterval = 0
        if coolDown.isActive {
            stopCoolDown(notify: false)
        }
        if autoResetOnSleep && hasAnyForcedFan && isAuthorized {
            runHelperSync(.reset)
            resetRuleEvaluationState()
        }
        flushPendingPersistenceNow()
        historyStore.flushAsync()
    }

    @objc private func handleSystemDidWake() {
        isSystemSleeping = false
        contextMonitor.refreshPowerState()
        contextMonitor.refreshThermalState()
        updateTimerFrequency()
        updateStatus()
    }

    @objc private func handleAppWillTerminate() {
        timerSource?.cancel()
        timerSource = nil
        coolDownTimer?.cancel()
        coolDownTimer = nil
        if autoResetOnQuit && hasAnyForcedFan && isAuthorized {
            runHelperSync(.reset)
        }
        flushPendingPersistenceNow()
        historyStore.flushSync()
    }

    private var hasAnyForcedFan: Bool {
        latestSnapshot.fans.contains(where: { $0.mode == .forced }) || wasRuleApplied || coolDown.isActive || isEmergencyOverrideActive || isManualOverrideActive
    }
    
    private func updateWindowVisibility() {
        let isVisible = NSApplication.shared.windows.contains { window in
            guard window.identifier?.rawValue == "main-window" else { return false }
            return window.isVisible && !window.isMiniaturized
        }
        if self.isAppWindowVisible != isVisible {
            self.isAppWindowVisible = isVisible
        }
    }
    
    func checkAuthorization() {
        let path = helperPath
        guard FileManager.default.fileExists(atPath: path) else {
            self.isAuthorized = false
            return
        }
        
        if let attributes = try? FileManager.default.attributesOfItem(atPath: path) {
            let ownerId = attributes[.ownerAccountID] as? Int ?? -1
            let posixPermissions = attributes[.posixPermissions] as? Int ?? 0
            let isSetuid = (posixPermissions & 0o4000) != 0
            self.isAuthorized = (ownerId == 0 && isSetuid)
        } else {
            self.isAuthorized = false
        }
    }
    
    func authorize() {
        let path = helperPath
        guard FileManager.default.fileExists(atPath: path) else {
            self.errorMessage = "Helper tool 'smc-helper' not found. Please verify project compilation."
            return
        }
        
        // Escape single quotes for sh and backslashes/double quotes for AppleScript string literal
        let shellEscaped = path.replacingOccurrences(of: "'", with: "'\\''")
        let appleScriptEscaped = shellEscaped
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let appleScriptSource = """
        do shell script "chown root:wheel '\(appleScriptEscaped)' && chmod 4755 '\(appleScriptEscaped)'" with administrator privileges
        """
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let appleScript = NSAppleScript(source: appleScriptSource) else {
                DispatchQueue.main.async { [weak self] in
                    self?.errorMessage = "Failed to compile authorization script."
                }
                return
            }
            var error: NSDictionary? = nil
            appleScript.executeAndReturnError(&error)
            
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if let err = error {
                    let desc = err[NSAppleScript.errorMessage] as? String ?? "Authorization rejected or failed."
                    if desc.contains("Read-only file system") {
                        self.errorMessage = "Please move Fan Control to your Applications folder before authorizing. The helper tool cannot be configured on a read-only disk image."
                    } else {
                        self.errorMessage = desc
                    }
                    self.isAuthorized = false
                } else {
                    self.errorMessage = nil
                    self.isAuthorized = true
                    self.updateStatus()
                }
            }
        }
    }
    
    func startPolling() {
        updateStatus()
        updateTimerFrequency()
    }
    
    private var isTargetTempCoolDownActive: Bool {
        if coolDown.isActive, case .targetTemp = coolDown.mode {
            return true
        }
        return false
    }

    private func updateTimerFrequency() {
        guard !isSystemSleeping else { return }

        let needsSafetyMonitoring = emergencyOverrideEnabled && (isManualOverrideActive || isEmergencyOverrideActive)
        let newInterval: TimeInterval
        let leeway: DispatchTimeInterval
        if isAnyUIVisible {
            newInterval = 1.5
            leeway = .milliseconds(150)
        } else if isTargetTempCoolDownActive || isEmergencyOverrideActive {
            // Only poll at 2s in background when actively waiting for a temperature target/recovery
            newInterval = 2.0
            leeway = .milliseconds(300)
        } else if isRulesEngineEnabled || needsSafetyMonitoring || menuBarDisplayMode != .iconOnly {
            newInterval = 5.0
            leeway = .seconds(1)
        } else {
            // Coarse background polling with generous leeway for macOS timer coalescing
            newInterval = 10.0
            leeway = .seconds(2)
        }
        
        if timerSource == nil || abs(currentInterval - newInterval) > 0.01 {
            currentInterval = newInterval
            timerSource?.cancel()
            
            let source = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
            source.schedule(deadline: .now() + newInterval, repeating: newInterval, leeway: leeway)
            source.setEventHandler { [weak self] in
                self?.updateStatus()
            }
            source.resume()
            timerSource = source
        }
    }
    
    private func updateMenuIconState(from snap: FanSnapshot) {
        let fans = snap.fans
        let newState: Int
        var maxSpeed = 0
        if fans.isEmpty {
            newState = -1
        } else {
            for fan in fans where fan.currentSpeed > maxSpeed {
                maxSpeed = fan.currentSpeed
            }
            if maxSpeed >= 5500 {
                newState = 3
            } else if maxSpeed >= 3500 {
                newState = 2
            } else if maxSpeed > 0 {
                newState = 1
            } else {
                newState = 0
            }
        }
        if menuIconState.level != newState {
            menuIconState.level = newState
        }

        // Guard: only compute & publish menu bar text properties when actually displayed
        // to preserve zero SwiftUI menu-bar redraws in .iconOnly mode.
        let showTemp = (menuBarDisplayMode == .iconAndTemp || menuBarDisplayMode == .iconTempAndRPM)
        let newTempText: String? = showTemp ? snap.cpuTemp.map { "\(Int($0.rounded()))°" } : nil
        if menuIconState.tempText != newTempText {
            menuIconState.tempText = newTempText
        }

        let showRPM = (menuBarDisplayMode == .iconAndRPM || menuBarDisplayMode == .iconTempAndRPM)
        let newRpmText: String?
        if !showRPM || fans.isEmpty {
            newRpmText = nil
        } else if maxSpeed >= 1000 {
            let roundedK = (Double(maxSpeed) / 100.0).rounded() / 10.0
            newRpmText = String(format: "%.1fk", roundedK)
        } else {
            newRpmText = "\(maxSpeed)"
        }
        if menuIconState.rpmText != newRpmText {
            menuIconState.rpmText = newRpmText
        }

        if menuIconState.isEmergency != isEmergencyOverrideActive {
            menuIconState.isEmergency = isEmergencyOverrideActive
        }
        if menuIconState.isCoolDown != coolDown.isActive {
            menuIconState.isCoolDown = coolDown.isActive
        }
    }

    func updateStatus() {
        guard !isFetchingStatus, !isSystemSleeping else { return }
        isFetchingStatus = true

        let uiVisible = isAnyUIVisible
        let rulesActive = isRulesEngineEnabled
        let safetyActive = emergencyOverrideEnabled && (isManualOverrideActive || isEmergencyOverrideActive || rulesActive)
        let coolDownNeedsTemp = isTargetTempCoolDownActive
        let menuNeedsCpuTemp = menuBarDisplayMode.requiresTemperature

        let needsHistorySample: Bool
        if let lastTime = lastHistoryRecordTime {
            needsHistorySample = Date().timeIntervalSince(lastTime) >= 30.0
        } else {
            needsHistorySample = true
        }

        let includeFanDetails = uiVisible
        let tempScope: SMCSensorCache.TempReadScope
        if uiVisible || rulesActive || safetyActive || needsHistorySample {
            tempScope = .all
        } else if coolDownNeedsTemp || menuNeedsCpuTemp {
            // Avoid 2 extra IOKit SMC calls (GPU + Battery) when only CPU temp is needed
            tempScope = .cpuOnly
        } else {
            tempScope = .none
        }

        let previousSnapshot = latestSnapshot
        let qos: DispatchQoS.QoSClass = (uiVisible || rulesActive || coolDown.isActive || isEmergencyOverrideActive) ? .utility : .background
        
        DispatchQueue.global(qos: qos).async { [weak self] in
            autoreleasepool {
                guard let self = self else { return }
                let newSnapshot = self.sensorCache.readSnapshot(
                    includeFanDetails: includeFanDetails,
                    tempScope: tempScope,
                    previous: previousSnapshot
                )
                
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    if let newSnapshot = newSnapshot {
                        self.latestSnapshot = newSnapshot
                        self.updateMenuIconState(from: newSnapshot)

                        // Only publish to SwiftUI when a window or menu bar popover is actually visible
                        if self.isAnyUIVisible && self.snapshot != newSnapshot {
                            self.snapshot = newSnapshot
                        }

                        // Deterministic Priority Hierarchy:
                        // 1. Emergency Thermal Override -> 2. Quick Cool-Down -> 3. Manual/Rules
                        if tempScope != .none {
                            self.evaluateEmergencyOverride()
                        }
                        if !self.isEmergencyOverrideActive {
                            self.evaluateCoolDownProgress()
                            if !self.coolDown.isActive {
                                self.evaluateRules()
                            }
                        }

                        if tempScope == .all {
                            self.recordHistoryIfNeeded(snapshot: newSnapshot)
                        }
                    }
                    self.isFetchingStatus = false
                }
            }
        }
    }
    
    private func enqueueHelper(_ command: HelperCommandExecutor.Command) {
        let path = helperPath
        guard FileManager.default.fileExists(atPath: path) else { return }
        helperExecutor.enqueue(path: path, command: command)
    }

    private func runHelperSync(_ command: HelperCommandExecutor.Command) {
        let path = helperPath
        guard FileManager.default.fileExists(atPath: path) else { return }
        helperExecutor.runSync(path: path, command: command)
    }
    
    // MARK: - Tier 1: Emergency Thermal Override
    private func evaluateEmergencyOverride() {
        guard emergencyOverrideEnabled, isAuthorized else {
            if isEmergencyOverrideActive {
                clearEmergencyOverride()
            }
            return
        }

        let cpu = latestSnapshot.cpuTemp ?? 0
        let gpu = latestSnapshot.gpuTemp ?? 0
        let batt = latestSnapshot.batteryTemp ?? 0

        if isEmergencyOverrideActive {
            let cpuSafe = cpu < (emergencyCpuTemp - 5.0)
            let gpuSafe = gpu < (emergencyCpuTemp - 5.0)
            let battSafe = batt < (emergencyBatteryTemp - 3.0)
            if cpuSafe && gpuSafe && battSafe {
                clearEmergencyOverride()
            }
            return
        }

        var triggerReason: String? = nil
        if cpu >= emergencyCpuTemp {
            triggerReason = "CPU reached \(Int(cpu))°C (limit \(Int(emergencyCpuTemp))°C)"
        } else if gpu >= emergencyCpuTemp {
            triggerReason = "GPU reached \(Int(gpu))°C (limit \(Int(emergencyCpuTemp))°C)"
        } else if batt >= emergencyBatteryTemp {
            triggerReason = "Battery reached \(Int(batt))°C (limit \(Int(emergencyBatteryTemp))°C)"
        }

        if let reason = triggerReason {
            cancelCoolDownState()
            isEmergencyOverrideActive = true
            emergencyReason = reason
            isManualOverrideActive = false
            setAllToPercentageInternal(1.0)
            updateMenuIconState(from: latestSnapshot)
            updateTimerFrequency()
            contextMonitor.sendNotification(
                key: "emergency-thermal",
                title: "Emergency Cooling Activated",
                body: "\(reason). Fans boosted to 100% for hardware safety.",
                cooldownSeconds: 180
            )
        }
    }

    private func clearEmergencyOverride() {
        isEmergencyOverrideActive = false
        emergencyReason = nil
        updateMenuIconState(from: latestSnapshot)
        updateTimerFrequency()
        if isRulesEngineEnabled {
            resetRuleEvaluationState()
            evaluateRules()
        } else {
            resetAllInternal(clearManualFlag: true)
        }
    }

    // MARK: - Tier 1: Quick Cool-Down (Zero Background 1s Wakeups)
    func startCoolDown(durationSeconds: Int) {
        guard isAuthorized else { return }
        let clamped = max(30, min(durationSeconds, 3600))
        let now = Date()
        coolDown = CoolDownState(
            isActive: true,
            mode: .duration(seconds: clamped),
            startedAt: now,
            endsAt: now.addingTimeInterval(TimeInterval(clamped)),
            remainingSeconds: clamped
        )
        isManualOverrideActive = false
        setAllToPercentageInternal(1.0)
        updateMenuIconState(from: latestSnapshot)
        reconfigureCoolDownTimerForVisibility()
        updateTimerFrequency()
    }

    func startCoolDown(untilCpuBelow targetCelsius: Double) {
        guard isAuthorized else { return }
        coolDownTimer?.cancel()
        coolDownTimer = nil
        let target = max(35.0, min(targetCelsius, 80.0))
        coolDown = CoolDownState(
            isActive: true,
            mode: .targetTemp(celsius: target),
            startedAt: Date(),
            endsAt: nil,
            remainingSeconds: 0
        )
        isManualOverrideActive = false
        setAllToPercentageInternal(1.0)
        updateMenuIconState(from: latestSnapshot)
        updateTimerFrequency()
    }

    func stopCoolDown(notify: Bool = false) {
        let wasMode = coolDown.mode
        cancelCoolDownState()
        updateTimerFrequency()

        if !isEmergencyOverrideActive {
            if isRulesEngineEnabled {
                resetRuleEvaluationState()
                evaluateRules()
            } else {
                resetAllInternal(clearManualFlag: true)
            }
        }

        if notify {
            let detail: String
            switch wasMode {
            case .duration:
                detail = "Timed cool-down finished. Fan control restored."
            case .targetTemp(let target):
                detail = "CPU cooled to ≤\(Int(target))°C. Fan control restored."
            }
            contextMonitor.sendNotification(
                key: "cooldown-done",
                title: "Cool-Down Complete",
                body: detail,
                cooldownSeconds: 10
            )
        }
    }

    private func cancelCoolDownState() {
        coolDownTimer?.cancel()
        coolDownTimer = nil
        if coolDown.isActive {
            coolDown = CoolDownState()
        }
        if menuIconState.isCoolDown {
            menuIconState.isCoolDown = false
        }
    }

    /// Runs a 1s countdown ticker ONLY when UI is visible; in background, schedules
    /// a single one-shot deadline timer so the CPU sleeps with zero intermediate wakeups.
    private func reconfigureCoolDownTimerForVisibility() {
        coolDownTimer?.cancel()
        coolDownTimer = nil
        guard coolDown.isActive, let endsAt = coolDown.endsAt else { return }

        let remaining = endsAt.timeIntervalSinceNow
        if remaining <= 0 {
            stopCoolDown(notify: true)
            return
        }

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        if isAnyUIVisible {
            timer.schedule(deadline: .now() + 1.0, repeating: 1.0, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in
                self?.tickCoolDownCountdown()
            }
        } else {
            timer.schedule(deadline: .now() + remaining, leeway: .milliseconds(250))
            timer.setEventHandler { [weak self] in
                self?.stopCoolDown(notify: true)
            }
        }
        timer.resume()
        coolDownTimer = timer
    }

    private func tickCoolDownCountdown() {
        guard coolDown.isActive, let endsAt = coolDown.endsAt else {
            coolDownTimer?.cancel()
            coolDownTimer = nil
            return
        }
        let remaining = Int(ceil(endsAt.timeIntervalSinceNow))
        if remaining <= 0 {
            stopCoolDown(notify: true)
        } else if coolDown.remainingSeconds != remaining {
            coolDown.remainingSeconds = remaining
        }
    }

    private func evaluateCoolDownProgress() {
        guard coolDown.isActive else { return }
        switch coolDown.mode {
        case .duration:
            if let endsAt = coolDown.endsAt, Date() >= endsAt {
                stopCoolDown(notify: true)
            }
        case .targetTemp(let target):
            if let cpu = latestSnapshot.cpuTemp, cpu <= target {
                stopCoolDown(notify: true)
            }
        }
    }

    // MARK: - Manual Fan Controls
    func changeFanMode(fanId: Int, mode: FanMode) {
        cancelCoolDownState()

        var updatedFans = latestSnapshot.fans
        var batch: [(fanId: Int, mode: FanMode, speed: Int?)] = []
        
        if linkedFans {
            for i in 0..<updatedFans.count {
                updatedFans[i].mode = mode
                let targetSpeed: Int? = mode == .forced ? updatedFans[i].minSpeed : nil
                if let spd = targetSpeed { updatedFans[i].targetSpeed = spd }
                batch.append((updatedFans[i].id, mode, targetSpeed))
            }
        } else if let i = updatedFans.firstIndex(where: { $0.id == fanId }) {
            updatedFans[i].mode = mode
            let targetSpeed: Int? = mode == .forced ? updatedFans[i].minSpeed : nil
            if let spd = targetSpeed { updatedFans[i].targetSpeed = spd }
            batch.append((fanId, mode, targetSpeed))
        }
        
        guard !batch.isEmpty else { return }
        isManualOverrideActive = mode.isAutomatic ? updatedFans.contains(where: { $0.mode == .forced }) : true
        applyFansLocally(updatedFans)
        enqueueHelper(.setBatch(batch))
        updateTimerFrequency()
    }
    
    func changeFanSpeed(fanId: Int, speed: Int) {
        cancelCoolDownState()
        isManualOverrideActive = true

        var updatedFans = latestSnapshot.fans
        var batch: [(fanId: Int, mode: FanMode, speed: Int?)] = []
        
        if linkedFans {
            guard let sourceFan = updatedFans.first(where: { $0.id == fanId }) else { return }
            let range = Double(sourceFan.maxSpeed - sourceFan.minSpeed)
            let pct = range > 0 ? (Double(speed) - Double(sourceFan.minSpeed)) / range : 0.0
            
            for i in 0..<updatedFans.count {
                let fanRange = Double(updatedFans[i].maxSpeed - updatedFans[i].minSpeed)
                let targetSpeed = Double(updatedFans[i].minSpeed) + fanRange * pct
                let boundedSpeed = min(max(Int(targetSpeed), updatedFans[i].minSpeed), updatedFans[i].maxSpeed)
                updatedFans[i].mode = .forced
                updatedFans[i].targetSpeed = boundedSpeed
                batch.append((updatedFans[i].id, .forced, boundedSpeed))
            }
        } else {
            if let i = updatedFans.firstIndex(where: { $0.id == fanId }) {
                let boundedSpeed = min(max(speed, updatedFans[i].minSpeed), updatedFans[i].maxSpeed)
                updatedFans[i].mode = .forced
                updatedFans[i].targetSpeed = boundedSpeed
                batch.append((fanId, .forced, boundedSpeed))
            } else {
                batch.append((fanId, .forced, speed))
            }
        }
        
        guard !batch.isEmpty else { return }
        applyFansLocally(updatedFans)
        enqueueHelper(.setBatch(batch))
        updateTimerFrequency()
    }
    
    func resetAll() {
        cancelCoolDownState()
        isAppOverrideActive = false
        activeAppRuleName = nil
        isRulesEngineEnabled = false
        activeProfileId = nil
        resetRuleEvaluationState()
        resetAllInternal(clearManualFlag: true)
    }

    private func resetAllInternal(clearManualFlag: Bool) {
        if clearManualFlag {
            isManualOverrideActive = false
        }
        var updatedFans = latestSnapshot.fans
        for i in 0..<updatedFans.count {
            updatedFans[i].mode = .automatic
        }
        applyFansLocally(updatedFans)
        enqueueHelper(.reset)
        updateTimerFrequency()
    }
    
    func setAllToPercentage(_ pct: Double) {
        cancelCoolDownState()
        isManualOverrideActive = true
        setAllToPercentageInternal(pct)
        updateTimerFrequency()
    }

    private func setAllToPercentageInternal(_ pct: Double) {
        let clampedPct = min(max(pct, 0.0), 1.0)
        var updatedFans = latestSnapshot.fans
        var batch: [(fanId: Int, mode: FanMode, speed: Int?)] = []
        
        for i in 0..<updatedFans.count {
            let range = Double(updatedFans[i].maxSpeed - updatedFans[i].minSpeed)
            let speed = Int(Double(updatedFans[i].minSpeed) + range * clampedPct)
            updatedFans[i].mode = .forced
            updatedFans[i].targetSpeed = speed
            batch.append((updatedFans[i].id, .forced, speed))
        }
        
        guard !batch.isEmpty else { return }
        applyFansLocally(updatedFans)
        enqueueHelper(.setBatch(batch))
    }

    private func applyFansLocally(_ updatedFans: [FanJSON]) {
        latestSnapshot.fans = updatedFans
        updateMenuIconState(from: latestSnapshot)
        if isAnyUIVisible {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                snapshot.fans = updatedFans
            }
        }
    }

    private func resetRuleEvaluationState() {
        wasRuleApplied = false
        lastSetSpeedPercent = nil
        ruleFirstExceededAt.removeAll(keepingCapacity: false)
        activeRuleIDs.removeAll(keepingCapacity: false)
    }

    // MARK: - Tier 3: Profile Management & App-Aware Engine
    func selectProfile(_ id: UUID?) {
        isManualOverrideActive = false
        cancelCoolDownState()

        if let id = id, profiles.contains(where: { $0.id == id }) {
            activeProfileId = id
            syncRulesFromActiveProfile()
            if !isRulesEngineEnabled {
                isRulesEngineEnabled = true
            }
            resetRuleEvaluationState()
            evaluateRules()
        } else {
            activeProfileId = nil
            isRulesEngineEnabled = false
            resetAllInternal(clearManualFlag: true)
        }
    }

    func createCustomProfile(name: String, icon: String = "slider.horizontal.3") {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let newProfile = FanProfile(
            name: trimmed,
            icon: icon,
            isBuiltIn: false,
            rules: [
                TriggerRule(isEnabled: true, sensor: .cpu, thresholdTemp: 70, targetSpeedPercent: 65, sustainSeconds: 5)
            ]
        )
        profiles.append(newProfile)
        selectProfile(newProfile.id)
    }

    func deleteProfile(_ id: UUID) {
        guard let idx = profiles.firstIndex(where: { $0.id == id && !$0.isBuiltIn }) else { return }
        profiles.remove(at: idx)
        appRules.removeAll { $0.profileId == id }
        if acAutoProfileId == id { acAutoProfileId = nil }
        if batteryAutoProfileId == id { batteryAutoProfileId = nil }
        if activeProfileId == id {
            selectProfile(profiles.first?.id)
        }
    }

    private func syncRulesFromActiveProfile() {
        guard let active = activeProfile else { return }
        isSyncingProfileRules = true
        rules = active.rules
        isSyncingProfileRules = false
    }

    private func evaluateAppAwareRules() {
        guard isAppAwareEnabled else {
            restoreFromAppOverrideIfNeeded()
            return
        }
        guard !isManualOverrideActive, !coolDown.isActive, !isEmergencyOverrideActive else { return }

        let running = contextMonitor.runningBundleIDs
        if let matched = appRules.first(where: { $0.isEnabled && running.contains($0.bundleIdentifier) }),
           profiles.contains(where: { $0.id == matched.profileId }) {
            if !isAppOverrideActive {
                profileIdBeforeAppOverride = activeProfileId
                wasRulesEnabledBeforeAppOverride = isRulesEngineEnabled
                isAppOverrideActive = true
            }
            activeAppRuleName = matched.appName
            if activeProfileId != matched.profileId || !isRulesEngineEnabled {
                activeProfileId = matched.profileId
                syncRulesFromActiveProfile()
                isRulesEngineEnabled = true
                resetRuleEvaluationState()
                evaluateRules()
            }
        } else {
            restoreFromAppOverrideIfNeeded()
        }
    }

    private func restoreFromAppOverrideIfNeeded() {
        guard isAppOverrideActive else { return }
        isAppOverrideActive = false
        activeAppRuleName = nil
        let prevProfile = profileIdBeforeAppOverride
        let prevEnabled = wasRulesEnabledBeforeAppOverride
        profileIdBeforeAppOverride = nil

        if prevEnabled, let pid = prevProfile, profiles.contains(where: { $0.id == pid }) {
            selectProfile(pid)
        } else {
            activeProfileId = prevProfile
            if prevProfile != nil { syncRulesFromActiveProfile() }
            isRulesEngineEnabled = prevEnabled
            if !prevEnabled {
                resetAllInternal(clearManualFlag: true)
            }
        }
    }

    // MARK: - Coalesced Debounced Persistence
    private func scheduleDebouncedPersistence() {
        persistWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.flushPendingPersistenceNow()
        }
        persistWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func flushPendingPersistenceNow() {
        persistWorkItem?.cancel()
        persistWorkItem = nil
        let defaults = UserDefaults.standard

        if pendingSaveProfiles {
            pendingSaveProfiles = false
            if let encoded = try? JSONEncoder().encode(profiles) {
                defaults.set(encoded, forKey: "fanProfiles")
            }
        }
        if pendingSaveRules {
            pendingSaveRules = false
            if let encoded = try? JSONEncoder().encode(rules) {
                defaults.set(encoded, forKey: "triggerRules")
            }
        }
        if pendingSaveAppRules {
            pendingSaveAppRules = false
            if let encoded = try? JSONEncoder().encode(appRules) {
                defaults.set(encoded, forKey: "appRules")
            }
        }
        if pendingSaveEmergencyLimits {
            pendingSaveEmergencyLimits = false
            defaults.set(emergencyCpuTemp, forKey: "emergencyCpuTemp")
            defaults.set(emergencyBatteryTemp, forKey: "emergencyBatteryTemp")
        }
    }
    
    private func loadSettings() {
        isLoadingSettings = true
        defer { isLoadingSettings = false }
        
        let defaults = UserDefaults.standard
        linkedFans = defaults.bool(forKey: "linkedFans")
        isRulesEngineEnabled = defaults.bool(forKey: "isRulesEngineEnabled")

        // Tier 1 Safety defaults (true unless explicitly turned off)
        emergencyOverrideEnabled = defaults.object(forKey: "emergencyOverrideEnabled") as? Bool ?? true
        let savedEmergCpu = defaults.double(forKey: "emergencyCpuTemp")
        emergencyCpuTemp = savedEmergCpu >= 75 ? savedEmergCpu : 95.0
        let savedEmergBatt = defaults.double(forKey: "emergencyBatteryTemp")
        emergencyBatteryTemp = savedEmergBatt >= 38 ? savedEmergBatt : 45.0
        autoResetOnQuit = defaults.object(forKey: "autoResetOnQuit") as? Bool ?? true
        autoResetOnSleep = defaults.object(forKey: "autoResetOnSleep") as? Bool ?? true

        // Tier 3 Profiles & App-Aware
        if let profData = defaults.data(forKey: "fanProfiles"),
           let decodedProfiles = try? JSONDecoder().decode([FanProfile].self, from: profData),
           !decodedProfiles.isEmpty {
            profiles = decodedProfiles
        } else {
            profiles = FanProfile.defaultProfiles
        }

        if let activeIdStr = defaults.string(forKey: "activeProfileId"),
           let uuid = UUID(uuidString: activeIdStr),
           profiles.contains(where: { $0.id == uuid }) {
            activeProfileId = uuid
        } else if isRulesEngineEnabled {
            activeProfileId = profiles.first?.id
        }

        if let acIdStr = defaults.string(forKey: "acAutoProfileId"),
           let uuid = UUID(uuidString: acIdStr),
           profiles.contains(where: { $0.id == uuid }) {
            acAutoProfileId = uuid
        }
        if let battIdStr = defaults.string(forKey: "batteryAutoProfileId"),
           let uuid = UUID(uuidString: battIdStr),
           profiles.contains(where: { $0.id == uuid }) {
            batteryAutoProfileId = uuid
        }

        isAppAwareEnabled = defaults.object(forKey: "isAppAwareEnabled") as? Bool ?? true
        if let appData = defaults.data(forKey: "appRules"),
           let decodedAppRules = try? JSONDecoder().decode([AppRule].self, from: appData) {
            appRules = decodedAppRules
        }

        // Load rules: prefer active profile's rules, fallback to legacy UserDefaults triggerRules
        if let active = activeProfile {
            rules = active.rules
        } else if let data = defaults.data(forKey: "triggerRules"),
                  let decoded = try? JSONDecoder().decode([TriggerRule].self, from: data) {
            rules = decoded
        } else {
            rules = FanProfile.defaultProfiles[1].rules // Balanced
        }

        // Tier 4 Menu Bar Display Mode
        if let rawMode = defaults.string(forKey: "menuBarDisplayMode"),
           let parsedMode = MenuBarDisplayMode(rawValue: rawMode) {
            menuBarDisplayMode = parsedMode
        } else {
            menuBarDisplayMode = .iconOnly
        }
        menuIconState.displayMode = menuBarDisplayMode
    }
    
    // MARK: - Tier 2: Smart Rules Engine (Sustain Delay + Power-Aware + Thermal Pressure)
    func evaluateRules() {
        guard isRulesEngineEnabled, !isManualOverrideActive, !coolDown.isActive, !isEmergencyOverrideActive else {
            return
        }
        guard !rules.isEmpty else {
            if wasRuleApplied {
                resetAllInternal(clearManualFlag: false)
                resetRuleEvaluationState()
            }
            return
        }
        
        let now = Date()
        var maxTargetPercent: Double? = nil
        var nextActiveRuleIDs = Set<UUID>()
        
        for rule in rules where rule.isEnabled {
            // Power-Aware filter
            guard rule.powerCondition.matches(powerSource) else {
                ruleFirstExceededAt.removeValue(forKey: rule.id)
                continue
            }

            let isRuleCurrentlyActive = activeRuleIDs.contains(rule.id)
            let hysteresisOffset = isRuleCurrentlyActive ? ruleHysteresisCelsius : 0.0
            var candidatePercent: Double? = nil

            if rule.sensor == .thermalPressure {
                if thermalLevel >= rule.minThermalLevel {
                    candidatePercent = rule.targetSpeedPercent
                }
            } else if let currentTemp = getTempFor(sensor: rule.sensor) {
                if rule.ruleType == .threshold {
                    if currentTemp >= (rule.thresholdTemp - hysteresisOffset) {
                        candidatePercent = rule.targetSpeedPercent
                    }
                } else if rule.ruleType == .curve {
                    if currentTemp >= (rule.minTemp - hysteresisOffset) {
                        let range = rule.maxTemp - rule.minTemp
                        let tempDiff = currentTemp - rule.minTemp
                        let speedDiff = rule.maxSpeedPercent - rule.minSpeedPercent
                        
                        var calculatedPercent = rule.minSpeedPercent
                        if range > 0 {
                            let ratio = min(max(tempDiff / range, 0.0), 1.0)
                            calculatedPercent = rule.minSpeedPercent + ratio * speedDiff
                        }
                        candidatePercent = calculatedPercent
                    }
                }
            }

            // Per-Rule Spike Filtering (Sustain Delay)
            guard let matchedPercent = candidatePercent else {
                ruleFirstExceededAt.removeValue(forKey: rule.id)
                continue
            }

            if rule.sustainSeconds > 0 && !isRuleCurrentlyActive {
                if let firstSeen = ruleFirstExceededAt[rule.id] {
                    if now.timeIntervalSince(firstSeen) < Double(rule.sustainSeconds) {
                        continue
                    }
                } else {
                    ruleFirstExceededAt[rule.id] = now
                    continue
                }
            }

            nextActiveRuleIDs.insert(rule.id)
            if maxTargetPercent == nil || matchedPercent > maxTargetPercent! {
                maxTargetPercent = matchedPercent
            }
        }

        activeRuleIDs = nextActiveRuleIDs
        
        if let rawTarget = maxTargetPercent {
            // Quantize to 2% increments and apply deadband to avoid spamming smc-helper on minor temp jitter
            let quantizedPercent = (rawTarget / ruleSpeedDeadbandPercent).rounded() * ruleSpeedDeadbandPercent
            let needsUpdate = !wasRuleApplied || abs((lastSetSpeedPercent ?? -100) - quantizedPercent) >= ruleSpeedDeadbandPercent
            if needsUpdate {
                setAllToPercentageInternal(quantizedPercent / 100.0)
                lastSetSpeedPercent = quantizedPercent
                wasRuleApplied = true
            }
        } else if wasRuleApplied {
            resetAllInternal(clearManualFlag: false)
            resetRuleEvaluationState()
        }
    }
    
    func getTempFor(sensor: TriggerRule.SensorType) -> Double? {
        switch sensor {
        case .cpu: return latestSnapshot.cpuTemp
        case .gpu: return latestSnapshot.gpuTemp
        case .battery: return latestSnapshot.batteryTemp
        case .thermalPressure: return nil
        }
    }

    // MARK: - Tier 4: URL Scheme Automation (Shortcuts / Raycast / CLI)
    /// Handles `macfancontrol://` deep links:
    /// - `macfancontrol://auto`
    /// - `macfancontrol://speed/<0-100>`
    /// - `macfancontrol://profile/<name-or-uuid>`
    /// - `macfancontrol://cooldown/<seconds>`
    /// - `macfancontrol://cooldown/temp/<celsius>`
    /// - `macfancontrol://cooldown/stop`
    func handleURL(_ url: URL) {
        guard url.scheme?.lowercased() == "macfancontrol" else { return }
        let action = (url.host ?? "").lowercased()
        let parts = url.pathComponents.filter { $0 != "/" }

        switch action {
        case "auto", "reset":
            resetAll()
        case "speed":
            if let pctStr = parts.first, let pctVal = Double(pctStr) {
                setAllToPercentage(min(max(pctVal, 0), 100) / 100.0)
            }
        case "profile":
            if let raw = parts.first?.removingPercentEncoding {
                let lowered = raw.lowercased()
                if lowered == "auto" {
                    selectProfile(nil)
                } else if let uuid = UUID(uuidString: raw), profiles.contains(where: { $0.id == uuid }) {
                    selectProfile(uuid)
                } else if let matched = profiles.first(where: { $0.name.lowercased() == lowered }) {
                    selectProfile(matched.id)
                }
            }
        case "cooldown":
            if let first = parts.first?.lowercased() {
                if first == "stop" {
                    stopCoolDown(notify: false)
                } else if first == "temp", parts.count >= 2, let target = Double(parts[1]) {
                    startCoolDown(untilCpuBelow: target)
                } else if let seconds = Int(first) {
                    startCoolDown(durationSeconds: seconds)
                }
            } else {
                startCoolDown(durationSeconds: 180)
            }
        default:
            break
        }
    }

    // MARK: - Tier 4: CSV Export
    func generateHistoryCSV() -> String {
        var lines: [String] = ["timestamp,cpu_c,gpu_c,battery_c,fan_rpm"]
        lines.reserveCapacity(tempHistory.count + 1)
        for rec in tempHistory {
            let ts = Self.csvDateFormatter.string(from: rec.timestamp)
            let cpu = rec.cpu.map { String(format: "%.1f", $0) } ?? ""
            let gpu = rec.gpu.map { String(format: "%.1f", $0) } ?? ""
            let batt = rec.battery.map { String(format: "%.1f", $0) } ?? ""
            let rpm = rec.fanRPM.map { "\($0)" } ?? ""
            lines.append("\(ts),\(cpu),\(gpu),\(batt),\(rpm)")
        }
        return lines.joined(separator: "\n")
    }
    
    // MARK: - Temperature History Management
    private func recordHistoryIfNeeded(snapshot: FanSnapshot) {
        guard snapshot.cpuTemp != nil || snapshot.gpuTemp != nil || snapshot.batteryTemp != nil else { return }
        let now = snapshot.timestamp
        
        if let lastTime = lastHistoryRecordTime {
            // Record every 30 seconds to balance resolution and storage size
            guard now.timeIntervalSince(lastTime) >= 30.0 else { return }
        }

        let maxRPM = snapshot.fans.map(\.currentSpeed).max()
        let record = TempRecord(
            timestamp: now,
            cpu: snapshot.cpuTemp,
            gpu: snapshot.gpuTemp,
            battery: snapshot.batteryTemp,
            fanRPM: maxRPM
        )
        lastHistoryRecordTime = now
        
        if isAppWindowVisible {
            historyStore.append(record, isWindowVisible: true) { [weak self] updated in
                guard let self = self, self.isAppWindowVisible else { return }
                self.tempHistory = updated
            }
        } else {
            // Buffer in RAM and flush every 5 minutes in background with zero chart memory overhead
            historyStore.append(record, isWindowVisible: false)
        }
    }
    
    private func checkLaunchAtStartupStatus() {
        isLoadingSettings = true
        defer { isLoadingSettings = false }
        if #available(macOS 13.0, *) {
            let status = SMAppService.mainApp.status
            self.launchAtStartup = (status == .enabled)
        }
    }
    
    private func setLaunchAtStartup(enabled: Bool) {
        if #available(macOS 13.0, *) {
            let service = SMAppService.mainApp
            let currentlyEnabled = (service.status == .enabled)
            guard enabled != currentlyEnabled else { return }
            
            if enabled {
                do {
                    try service.register()
                } catch {
                    print("Failed to register SMAppService: \(error)")
                    DispatchQueue.main.async {
                        self.launchAtStartup = false
                    }
                }
            } else {
                do {
                    try service.unregister()
                } catch {
                    print("Failed to unregister SMAppService: \(error)")
                    DispatchQueue.main.async {
                        self.launchAtStartup = true
                    }
                }
            }
        }
    }
    
    deinit {
        timerSource?.cancel()
        timerSource = nil
        coolDownTimer?.cancel()
        coolDownTimer = nil
        persistWorkItem?.cancel()
        windowStateTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
}
