import Foundation
import AppKit
import IOKit.ps
@preconcurrency import UserNotifications

/// Event-driven system context monitor with near-zero background overhead:
/// tracks Power Source (AC/Battery), Low Power Mode, macOS Thermal Pressure,
/// on-demand running applications (for App-Aware rules), and throttled native notifications.
@MainActor
final class SystemContextMonitor {
    var onPowerStateChanged: ((PowerSource, Bool) -> Void)?
    var onThermalLevelChanged: ((SystemThermalLevel) -> Void)?
    var onRunningAppsChanged: ((Set<String>) -> Void)?
    
    private(set) var powerSource: PowerSource = .unknown
    private(set) var isLowPowerMode: Bool = false
    private(set) var thermalLevel: SystemThermalLevel = .nominal
    private(set) var runningBundleIDs: Set<String> = []
    
    private var powerRunLoopSource: CFRunLoopSource?
    private var isMonitoringApps = false
    private var lastNotificationTimes: [String: Date] = [:]
    private var hasRequestedNotificationPermission = false
    
    init() {
        refreshPowerState()
        refreshThermalState()
        startCoreObservers()
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let source = powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            CFRunLoopSourceInvalidate(source)
        }
    }
    
    // MARK: - On-Demand App Monitoring (Zero Overhead When Unused)
    
    func setAppMonitoringEnabled(_ enabled: Bool) {
        guard enabled != isMonitoringApps else { return }
        isMonitoringApps = enabled
        let wsnc = NSWorkspace.shared.notificationCenter
        if enabled {
            refreshRunningAppsSnapshot()
            wsnc.addObserver(
                self,
                selector: #selector(handleAppDidLaunch(_:)),
                name: NSWorkspace.didLaunchApplicationNotification,
                object: nil
            )
            wsnc.addObserver(
                self,
                selector: #selector(handleAppDidTerminate(_:)),
                name: NSWorkspace.didTerminateApplicationNotification,
                object: nil
            )
        } else {
            wsnc.removeObserver(self, name: NSWorkspace.didLaunchApplicationNotification, object: nil)
            wsnc.removeObserver(self, name: NSWorkspace.didTerminateApplicationNotification, object: nil)
            runningBundleIDs.removeAll(keepingCapacity: false)
        }
    }
    
    // MARK: - Snapshot Queries
    
    func refreshPowerState() {
        let newSource = Self.readPowerSource()
        let newLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let changed = (newSource != powerSource || newLowPower != isLowPowerMode)
        powerSource = newSource
        isLowPowerMode = newLowPower
        if changed {
            onPowerStateChanged?(powerSource, isLowPowerMode)
        }
    }
    
    func refreshThermalState() {
        let newLevel = SystemThermalLevel(processThermalState: ProcessInfo.processInfo.thermalState)
        if newLevel != thermalLevel {
            thermalLevel = newLevel
            onThermalLevelChanged?(thermalLevel)
        }
    }
    
    private func refreshRunningAppsSnapshot() {
        var ids = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            if let bid = app.bundleIdentifier {
                ids.insert(bid)
            }
        }
        runningBundleIDs = ids
    }
    
    static func readPowerSource() -> PowerSource {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return .unknown
        }
        guard let type = IOPSGetProvidingPowerSourceType(info)?.takeRetainedValue() as String? else {
            return .unknown
        }
        if type == kIOPSACPowerValue {
            return .ac
        } else if type == kIOPSBatteryPowerValue {
            return .battery
        }
        return .unknown
    }
    
    // MARK: - Event-Driven Observation
    
    private func startCoreObservers() {
        let nc = NotificationCenter.default
        nc.addObserver(
            self,
            selector: #selector(handleThermalStateChange),
            name: ProcessInfo.thermalStateDidChangeNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleLowPowerModeChange),
            name: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil
        )
        
        // Event-driven IOKit power source callback on main RunLoop
        let context = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx = ctx else { return }
            let monitor = Unmanaged<SystemContextMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated {
                monitor.refreshPowerState()
            }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerRunLoopSource = source
        }
    }
    
    @objc private func handleThermalStateChange() {
        refreshThermalState()
    }
    
    @objc private func handleLowPowerModeChange() {
        refreshPowerState()
    }
    
    /// O(1) incremental update on app launch instead of rescanning all running processes.
    @objc private func handleAppDidLaunch(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bid = app.bundleIdentifier else {
            return
        }
        if runningBundleIDs.insert(bid).inserted {
            onRunningAppsChanged?(runningBundleIDs)
        }
    }
    
    /// Incremental removal on app termination (verifies no sibling instance with same bundle ID remains).
    @objc private func handleAppDidTerminate(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bid = app.bundleIdentifier else {
            return
        }
        let stillRunning = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
            .contains { !$0.isTerminated && $0.processIdentifier != app.processIdentifier }
        if !stillRunning, runningBundleIDs.remove(bid) != nil {
            onRunningAppsChanged?(runningBundleIDs)
        }
    }
    
    // MARK: - Native macOS Notifications (Throttled & Safe)
    
    func sendNotification(key: String, title: String, body: String, cooldownSeconds: TimeInterval = 120) {
        // Guard against running outside a proper .app bundle (UNUserNotificationCenter throws if unbundled)
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        
        let now = Date()
        if let last = lastNotificationTimes[key], now.timeIntervalSince(last) < cooldownSeconds {
            return
        }
        lastNotificationTimes[key] = now
        
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        
        let request = UNNotificationRequest(
            identifier: "com.utility.macfancontrol.\(key).\(Int(now.timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        
        let center = UNUserNotificationCenter.current()
        if !hasRequestedNotificationPermission {
            hasRequestedNotificationPermission = true
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                if granted {
                    center.add(request, withCompletionHandler: nil)
                }
            }
        } else {
            center.add(request, withCompletionHandler: nil)
        }
    }
}
