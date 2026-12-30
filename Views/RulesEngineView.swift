import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers

// MARK: - Auto-Trigger Rules Engine, Profiles & App-Aware Automation Views
struct RulesEngineView: View {
    @ObservedObject var viewModel: FanViewModel
    @State private var isAddingProfile = false
    @State private var newProfileName = ""
    
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // MARK: - 1. Profiles & Rules Engine Card
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Image(systemName: "slider.horizontal.3")
                                .foregroundColor(.teal)
                            Text("Profiles & rules engine")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                        }
                        Text("Automate fan speeds using profiles, curves, power source, thermal pressure, and spike filtering.")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                    }
                    
                    Spacer()
                    
                    Toggle("", isOn: $viewModel.isRulesEngineEnabled)
                        .toggleStyle(SwitchToggleStyle(tint: .teal))
                }

                // Profile Selector Strip
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(viewModel.profiles) { profile in
                                    let isSelected = viewModel.activeProfileId == profile.id
                                    HStack(spacing: 6) {
                                        Button(action: {
                                            viewModel.selectProfile(profile.id)
                                        }) {
                                            HStack(spacing: 6) {
                                                Image(systemName: profile.icon)
                                                    .font(.system(size: 10))
                                                Text(profile.name)
                                                    .font(.system(size: 11, weight: .medium))
                                            }
                                            .foregroundColor(isSelected ? .teal : .white.opacity(0.8))
                                        }
                                        .buttonStyle(PlainButtonStyle())

                                        if !profile.isBuiltIn {
                                            Button(action: {
                                                viewModel.deleteProfile(profile.id)
                                            }) {
                                                Image(systemName: "xmark")
                                                    .font(.system(size: 8, weight: .bold))
                                                    .foregroundColor(.gray)
                                            }
                                            .buttonStyle(PlainButtonStyle())
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(isSelected ? Color.teal.opacity(0.18) : Color.white.opacity(0.05))
                                    .cornerRadius(8)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(isSelected ? Color.teal.opacity(0.5) : Color.white.opacity(0.08), lineWidth: 1)
                                    )
                                }

                                Button(action: { isAddingProfile.toggle() }) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "plus")
                                            .font(.system(size: 10, weight: .bold))
                                        Text("New Profile")
                                            .font(.system(size: 11, weight: .medium))
                                    }
                                    .foregroundColor(.teal)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.teal.opacity(0.1))
                                    .cornerRadius(8)
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }
                    }

                    if isAddingProfile {
                        HStack(spacing: 8) {
                            TextField("Profile name (e.g. Gaming, Night)", text: $newProfileName)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .font(.system(size: 12))
                            Button("Create") {
                                viewModel.createCustomProfile(name: newProfileName)
                                newProfileName = ""
                                isAddingProfile = false
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.teal)
                            .disabled(newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button("Cancel") {
                                newProfileName = ""
                                isAddingProfile = false
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.top, 4)
                    }
                }
                
                if viewModel.isRulesEngineEnabled {
                    VStack(spacing: 12) {
                        ForEach($viewModel.rules) { $rule in
                            RuleRowView(
                                rule: $rule,
                                telemetry: viewModel.telemetry,
                                onDelete: {
                                    if let idx = viewModel.rules.firstIndex(where: { $0.id == rule.id }) {
                                        viewModel.rules.remove(at: idx)
                                    }
                                }
                            )
                        }
                        
                        Button(action: {
                            withAnimation {
                                viewModel.rules.append(
                                    TriggerRule(
                                        isEnabled: true,
                                        sensor: .cpu,
                                        thresholdTemp: 65.0,
                                        targetSpeedPercent: 55.0,
                                        sustainSeconds: 5
                                    )
                                )
                            }
                        }) {
                            HStack {
                                Image(systemName: "plus.circle.fill")
                                Text("Add rule")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.teal)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                            .background(Color.teal.opacity(0.1))
                            .cornerRadius(8)
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(20)
            .background(Color.white.opacity(0.02))
            .cornerRadius(16)
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(viewModel.isRulesEngineEnabled ? Color.teal.opacity(0.25) : Color.white.opacity(0.05), lineWidth: 1)
            )

            // MARK: - 2. App-Aware Auto-Switch Section
            AppAwareRulesCard(viewModel: viewModel)
        }
    }
}

// MARK: - Individual Rule Row (with Spike Filter, Power Condition, Thermal Pressure & Live Curve Chart)
struct RuleRowView: View {
    @Binding var rule: TriggerRule
    let telemetry: TelemetryState
    var onDelete: () -> Void
    
    private static let sustainOptions: [Int] = [0, 3, 5, 10, 15, 30]
    
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header Row: Toggle, Sensor, Rule Type, Trash
            HStack(spacing: 8) {
                Toggle("", isOn: $rule.isEnabled)
                    .toggleStyle(SwitchToggleStyle(tint: .teal))
                    .labelsHidden()
                
                Text("if")
                    .font(.system(size: 11))
                    .foregroundColor(.gray)
                
                Picker("", selection: $rule.sensor) {
                    ForEach(TriggerRule.SensorType.allCases, id: \.self) { type in
                        Text(type.rawValue).tag(type)
                    }
                }
                .pickerStyle(MenuPickerStyle())
                .frame(width: 86)
                .background(Color.white.opacity(0.05))
                .cornerRadius(6)

                if rule.sensor.isTemperatureSensor {
                    Picker("", selection: $rule.ruleType) {
                        Text("Threshold").tag(TriggerRule.RuleType.threshold)
                        Text("Curve").tag(TriggerRule.RuleType.curve)
                    }
                    .pickerStyle(MenuPickerStyle())
                    .frame(width: 96)
                    .background(Color.white.opacity(0.05))
                    .cornerRadius(6)
                }
                
                Spacer()
                
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .foregroundColor(.red.opacity(0.75))
                        .padding(6)
                        .background(Color.red.opacity(0.1))
                        .cornerRadius(6)
                }
                .buttonStyle(PlainButtonStyle())
            }

            // Secondary Condition Row: Power-Aware & Spike Filter (Sustain Delay)
            HStack(spacing: 10) {
                Spacer().frame(width: 40)

                Image(systemName: "bolt.fill")
                    .font(.system(size: 10))
                    .foregroundColor(.gray)

                Picker("", selection: $rule.powerCondition) {
                    ForEach(TriggerRule.PowerCondition.allCases, id: \.self) { cond in
                        Text(cond.rawValue).tag(cond)
                    }
                }
                .pickerStyle(MenuPickerStyle())
                .frame(width: 112)
                .background(Color.white.opacity(0.05))
                .cornerRadius(6)

                Image(systemName: "timer")
                    .font(.system(size: 10))
                    .foregroundColor(.gray)

                Picker("", selection: $rule.sustainSeconds) {
                    ForEach(Self.sustainOptions, id: \.self) { sec in
                        Text(sec == 0 ? "Instant" : "Hold \(sec)s").tag(sec)
                    }
                }
                .pickerStyle(MenuPickerStyle())
                .frame(width: 96)
                .background(Color.white.opacity(0.05))
                .cornerRadius(6)
                .help("Spike filter: condition must hold continuously before changing fan speed")

                Spacer()
            }
            
            // Details Row
            if rule.sensor == .thermalPressure {
                VStack(spacing: 8) {
                    HStack(spacing: 12) {
                        Spacer().frame(width: 40)
                        Text("pressure ≥")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                        Picker("", selection: $rule.minThermalLevel) {
                            Text("Fair (Warm)").tag(SystemThermalLevel.fair)
                            Text("Serious (Throttling)").tag(SystemThermalLevel.serious)
                            Text("Critical").tag(SystemThermalLevel.critical)
                        }
                        .pickerStyle(MenuPickerStyle())
                        .frame(width: 155)
                        .background(Color.white.opacity(0.05))
                        .cornerRadius(6)

                        Spacer()
                        LiveThermalLabel(telemetry: telemetry)
                    }

                    HStack(spacing: 12) {
                        Spacer().frame(width: 40)
                        Text("set speed to")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                        Text("\(Int(rule.targetSpeedPercent))%")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(.white)
                            .frame(width: 38)
                        Slider(value: $rule.targetSpeedPercent, in: 0...100, step: 5)
                            .accentColor(.teal)
                    }
                }
            } else if rule.ruleType == .threshold {
                VStack(spacing: 8) {
                    HStack(spacing: 12) {
                        Spacer().frame(width: 40)
                        Text("if temp ≥")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                        
                        Text("\(Int(rule.thresholdTemp))°C")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(.white)
                            .frame(width: 38)
                        
                        Slider(value: $rule.thresholdTemp, in: 30...95, step: 1)
                            .accentColor(.teal)
                    }
                    
                    HStack(spacing: 12) {
                        Spacer().frame(width: 40)
                        Text("set speed to")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                        
                        Text("\(Int(rule.targetSpeedPercent))%")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(.white)
                            .frame(width: 38)
                        
                        Slider(value: $rule.targetSpeedPercent, in: 0...100, step: 5)
                            .accentColor(.teal)
                    }
                }
            } else {
                VStack(spacing: 10) {
                    // Visual Mini Fan Curve Chart with Live Sensor Dot (quantized to 0.5°C to avoid jitter redraws)
                    LiveRuleCurveChart(
                        telemetry: telemetry,
                        sensor: rule.sensor,
                        minTemp: rule.minTemp,
                        maxTemp: rule.maxTemp,
                        minSpeedPercent: rule.minSpeedPercent,
                        maxSpeedPercent: rule.maxSpeedPercent
                    )
                    .padding(.leading, 40)

                    HStack(spacing: 10) {
                        Spacer().frame(width: 40)
                        Text("temp:")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                            .frame(width: 48, alignment: .leading)
                        
                        Text("\(Int(rule.minTemp))°C")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.teal)
                            .frame(width: 36)
                        
                        Slider(value: $rule.minTemp, in: 30...Double(max(30, Int(rule.maxTemp) - 5)), step: 1)
                            .accentColor(.teal)
                        
                        Text("to")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                        
                        Text("\(Int(rule.maxTemp))°C")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.orange)
                            .frame(width: 36)
                        
                        Slider(value: $rule.maxTemp, in: Double(min(95, Int(rule.minTemp) + 5))...95, step: 1)
                            .accentColor(.orange)
                    }
                    
                    HStack(spacing: 10) {
                        Spacer().frame(width: 40)
                        Text("speed:")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                            .frame(width: 48, alignment: .leading)
                        
                        Text("\(Int(rule.minSpeedPercent))%")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.teal)
                            .frame(width: 36)
                        
                        Slider(value: $rule.minSpeedPercent, in: 0...Double(max(0, Int(rule.maxSpeedPercent) - 5)), step: 5)
                            .accentColor(.teal)
                        
                        Text("to")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                        
                        Text("\(Int(rule.maxSpeedPercent))%")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.orange)
                            .frame(width: 36)
                        
                        Slider(value: $rule.maxSpeedPercent, in: Double(min(100, Int(rule.minSpeedPercent) + 5))...100, step: 5)
                            .accentColor(.orange)
                    }
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.03))
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(0.05), lineWidth: 1)
        )
    }
}

// MARK: - Scoped Live Telemetry Subviews (Isolate 1.5s Polling From Rule Sliders)
private struct LiveThermalLabel: View {
    @ObservedObject var telemetry: TelemetryState

    var body: some View {
        Text("Now: \(telemetry.thermalLevel.displayName)")
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundColor(.gray)
    }
}

private struct LiveRuleCurveChart: View {
    @ObservedObject var telemetry: TelemetryState
    let sensor: TriggerRule.SensorType
    let minTemp: Double
    let maxTemp: Double
    let minSpeedPercent: Double
    let maxSpeedPercent: Double

    private var currentTemp: Double? {
        switch sensor {
        case .cpu: return telemetry.snapshot.cpuTemp
        case .gpu: return telemetry.snapshot.gpuTemp
        case .battery: return telemetry.snapshot.batteryTemp
        case .thermalPressure: return nil
        }
    }

    var body: some View {
        RuleCurveMiniChart(
            minTemp: minTemp,
            maxTemp: maxTemp,
            minSpeedPercent: minSpeedPercent,
            maxSpeedPercent: maxSpeedPercent,
            quantizedCurrentTemp: currentTemp.map { ($0 * 2).rounded() / 2 }
        )
        .equatable()
    }
}

// MARK: - Visual Fan Curve Mini Chart
struct RuleCurveMiniChart: View, Equatable {
    let minTemp: Double
    let maxTemp: Double
    let minSpeedPercent: Double
    let maxSpeedPercent: Double
    let quantizedCurrentTemp: Double?

    private struct CurvePoint: Identifiable {
        let id: Int
        let temp: Double
        let speed: Double
    }

    private var curvePoints: [CurvePoint] {
        [
            CurvePoint(id: 0, temp: 25, speed: 0),
            CurvePoint(id: 1, temp: minTemp, speed: 0),
            CurvePoint(id: 2, temp: minTemp, speed: minSpeedPercent),
            CurvePoint(id: 3, temp: maxTemp, speed: maxSpeedPercent),
            CurvePoint(id: 4, temp: 100, speed: maxSpeedPercent)
        ]
    }

    private var livePoint: (temp: Double, speed: Double)? {
        guard let temp = quantizedCurrentTemp else { return nil }
        let clampedTemp = min(max(temp, 25), 100)
        if temp < minTemp {
            return (clampedTemp, 0)
        }
        let range = maxTemp - minTemp
        let ratio = range > 0 ? min(max((temp - minTemp) / range, 0), 1) : 1
        let spd = minSpeedPercent + ratio * (maxSpeedPercent - minSpeedPercent)
        return (clampedTemp, spd)
    }

    var body: some View {
        Chart {
            ForEach(curvePoints) { pt in
                LineMark(
                    x: .value("Temp", pt.temp),
                    y: .value("Speed", pt.speed)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [.teal, .orange],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .lineStyle(StrokeStyle(lineWidth: 2))

                AreaMark(
                    x: .value("Temp", pt.temp),
                    y: .value("Speed", pt.speed)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color.teal.opacity(0.18), Color.teal.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }

            if let live = livePoint {
                RuleMark(x: .value("Current Temp", live.temp))
                    .foregroundStyle(Color.white.opacity(0.25))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3]))

                PointMark(
                    x: .value("Current Temp", live.temp),
                    y: .value("Current Speed", live.speed)
                )
                .foregroundStyle(.white)
                .symbolSize(55)
            }
        }
        .chartXScale(domain: 25...100)
        .chartYScale(domain: 0...100)
        .chartXAxis {
            AxisMarks(values: [30, 50, 70, 90]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.white.opacity(0.06))
                if let t = value.as(Int.self) {
                    AxisValueLabel {
                        Text("\(t)°C")
                            .font(.system(size: 8))
                            .foregroundColor(.gray)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: [0, 50, 100]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.white.opacity(0.06))
                if let s = value.as(Int.self) {
                    AxisValueLabel {
                        Text("\(s)%")
                            .font(.system(size: 8))
                            .foregroundColor(.gray)
                    }
                }
            }
        }
        .frame(height: 76)
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(Color.black.opacity(0.22))
        .cornerRadius(8)
    }
}

// MARK: - App-Aware Automation Card
struct AppAwareRulesCard: View {
    @ObservedObject var viewModel: FanViewModel
    @State private var cachedRunningApps: [(name: String, bundleId: String)] = []

    private func refreshRunningAppsList() {
        var seen = Set<String>()
        var list: [(name: String, bundleId: String)] = []
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  let bid = app.bundleIdentifier,
                  let name = app.localizedName,
                  seen.insert(bid).inserted else {
                continue
            }
            list.append((name: name, bundleId: bid))
        }
        list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        cachedRunningApps = list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: "app.badge.checkmark")
                            .foregroundColor(.teal)
                        Text("App-aware profile switching")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                        if let activeApp = viewModel.activeAppRuleName {
                            Text("Active: \(activeApp)")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.teal)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.teal.opacity(0.18))
                                .cornerRadius(5)
                        }
                    }
                    Text("Automatically switch to a fan profile when specific apps (e.g. Xcode, Blender, Docker) are running.")
                        .font(.system(size: 11))
                        .foregroundColor(.gray)
                }

                Spacer()

                Toggle("", isOn: $viewModel.isAppAwareEnabled)
                    .toggleStyle(SwitchToggleStyle(tint: .teal))
            }

            if viewModel.isAppAwareEnabled {
                VStack(spacing: 10) {
                    if viewModel.appRules.isEmpty {
                        Text("No app triggers configured yet. Add an app below to auto-switch profiles.")
                            .font(.system(size: 11))
                            .foregroundColor(.gray.opacity(0.8))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                    } else {
                        ForEach($viewModel.appRules) { $appRule in
                            HStack(spacing: 10) {
                                Toggle("", isOn: $appRule.isEnabled)
                                    .toggleStyle(SwitchToggleStyle(tint: .teal))
                                    .labelsHidden()

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(appRule.appName)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(.white)
                                    Text(appRule.bundleIdentifier)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundColor(.gray)
                                }

                                Spacer()

                                Text("use")
                                    .font(.system(size: 11))
                                    .foregroundColor(.gray)

                                Picker("", selection: $appRule.profileId) {
                                    ForEach(viewModel.profiles) { profile in
                                        Text(profile.name).tag(profile.id)
                                    }
                                }
                                .pickerStyle(MenuPickerStyle())
                                .frame(width: 130)
                                .background(Color.white.opacity(0.05))
                                .cornerRadius(6)

                                Button(action: {
                                    viewModel.appRules.removeAll { $0.id == appRule.id }
                                }) {
                                    Image(systemName: "trash")
                                        .foregroundColor(.red.opacity(0.75))
                                        .padding(6)
                                        .background(Color.red.opacity(0.1))
                                        .cornerRadius(6)
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                            .padding(10)
                            .background(Color.white.opacity(0.03))
                            .cornerRadius(10)
                        }
                    }

                    HStack(spacing: 10) {
                        Menu {
                            let existingIDs = Set(viewModel.appRules.map(\.bundleIdentifier))
                            let available = cachedRunningApps.filter { !existingIDs.contains($0.bundleId) }
                            if available.isEmpty {
                                Text("No new running apps")
                            } else {
                                ForEach(available, id: \.bundleId) { app in
                                    Button(app.name) {
                                        addAppRule(name: app.name, bundleId: app.bundleId)
                                    }
                                }
                            }
                            Divider()
                            Button("Refresh Running Apps") {
                                refreshRunningAppsList()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus.circle.fill")
                                Text("Add running app")
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.teal)
                            .padding(.vertical, 7)
                            .padding(.horizontal, 12)
                            .background(Color.teal.opacity(0.1))
                            .cornerRadius(8)
                        }
                        .menuStyle(BorderlessButtonMenuStyle())
                        .fixedSize()

                        Button(action: browseForApplication) {
                            HStack(spacing: 6) {
                                Image(systemName: "folder")
                                Text("Browse Applications…")
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white.opacity(0.85))
                            .padding(.vertical, 7)
                            .padding(.horizontal, 12)
                            .background(Color.white.opacity(0.07))
                            .cornerRadius(8)
                        }
                        .buttonStyle(PlainButtonStyle())

                        Spacer()
                    }
                }
            }
        }
        .padding(20)
        .background(Color.white.opacity(0.02))
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(viewModel.isAppAwareEnabled ? Color.teal.opacity(0.2) : Color.white.opacity(0.05), lineWidth: 1)
        )
        .onAppear {
            refreshRunningAppsList()
        }
    }

    private func addAppRule(name: String, bundleId: String) {
        guard !viewModel.appRules.contains(where: { $0.bundleIdentifier == bundleId }) else { return }
        let defaultPerf = viewModel.profiles.first(where: { $0.name == "Performance" })?.id ?? viewModel.profiles.first?.id
        guard let targetProfileId = defaultPerf else { return }
        withAnimation {
            viewModel.appRules.append(
                AppRule(bundleIdentifier: bundleId, appName: name, profileId: targetProfileId, isEnabled: true)
            )
        }
    }

    private func browseForApplication() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url),
           let bundleId = bundle.bundleIdentifier {
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            addAppRule(name: name, bundleId: bundleId)
        }
    }
}
