import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var viewModel: FanViewModel
    @Environment(\.openWindow) private var openWindow
    
    var body: some View {
        VStack(spacing: 12) {
            // Emergency Alert Banner
            if viewModel.isEmergencyOverrideActive {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                    Text(viewModel.emergencyReason ?? "Emergency cooling active (100%)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.22))
                .cornerRadius(8)
                .padding(.horizontal)
                .padding(.top, 10)
            }

            // Top Section: Telemetry
            HStack(spacing: 10) {
                TelemetryCard(temp: viewModel.cpuTemp, label: "CPU")
                TelemetryCard(temp: viewModel.gpuTemp, label: "GPU")
                TelemetryCard(temp: viewModel.batteryTemp, label: "Battery")
            }
            .padding(.horizontal)
            .padding(.top, viewModel.isEmergencyOverrideActive ? 0 : 14)

            // Context Strip: Power + Thermal Pressure + Active Status
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: viewModel.powerSource.iconName)
                        .font(.system(size: 9))
                        .foregroundColor(viewModel.powerSource == .ac ? .green : .yellow)
                    Text(viewModel.powerSource == .ac ? "AC" : (viewModel.powerSource == .battery ? "Battery" : "Power"))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.05))
                .cornerRadius(5)

                if viewModel.thermalLevel >= .fair {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(viewModel.thermalLevel >= .critical ? Color.red : (viewModel.thermalLevel == .serious ? Color.orange : Color.yellow))
                            .frame(width: 5, height: 5)
                        Text(viewModel.thermalLevel.shortLabel)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(viewModel.thermalLevel >= .serious ? .orange : .yellow)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14))
                    .cornerRadius(5)
                }

                Spacer()

                Text(viewModel.activeStatusBadge)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(viewModel.coolDown.isActive ? .cyan : .teal)
                    .lineLimit(1)
            }
            .padding(.horizontal)
            
            // Middle Section: Fans / Authorization
            if !viewModel.isAuthorized {
                AuthorizationRequiredCard(viewModel: viewModel, compact: true)
                    .padding(.horizontal)
            } else {
                // Quick Profile & Cool-Down Row
                VStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            miniProfileChip(
                                title: "Auto",
                                isActive: viewModel.isPureAutoMode
                            ) {
                                viewModel.resetAll()
                            }
                            ForEach(viewModel.profiles) { profile in
                                miniProfileChip(title: profile.name, isActive: viewModel.isProfileEffectivelySelected(profile.id)) {
                                    viewModel.selectProfile(profile.id)
                                }
                            }
                        }
                    }

                    // Quick Cool-Down Bar
                    if viewModel.coolDown.isActive {
                        HStack {
                            Image(systemName: "snowflake")
                                .font(.system(size: 11))
                                .foregroundColor(.cyan)
                            Text(viewModel.coolDown.statusText)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(.cyan)
                            Spacer()
                            Button("Stop") {
                                viewModel.stopCoolDown()
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .buttonStyle(PlainButtonStyle())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.cyan.opacity(0.25))
                            .cornerRadius(4)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.cyan.opacity(0.12))
                        .cornerRadius(7)
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "snowflake")
                                .font(.system(size: 10))
                                .foregroundColor(.cyan)
                            Text("Cool Down:")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.secondary)
                            Spacer()
                            coolDownQuickButton("3m") { viewModel.startCoolDown(durationSeconds: 180) }
                            coolDownQuickButton("5m") { viewModel.startCoolDown(durationSeconds: 300) }
                            coolDownQuickButton("≤50°C") { viewModel.startCoolDown(untilCpuBelow: 50) }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.04))
                        .cornerRadius(7)
                    }
                }
                .padding(.horizontal)

                VStack(spacing: 10) {
                    ForEach(viewModel.fans) { fan in
                        MenuBarFanRow(fan: fan, viewModel: viewModel)
                    }
                }
                .padding(.horizontal)
            }
            
            Divider()
            
            // Bottom Section: Actions
            HStack(spacing: 20) {
                // Open App
                Button(action: { openMainWindow() }) {
                    VStack {
                        Image(systemName: "macwindow")
                            .font(.system(size: 14))
                        Text("App").font(.system(size: 8))
                    }
                }
                .buttonStyle(PlainButtonStyle())
                .help("Open fan control center")
                
                // Sync All Fans
                Button(action: { 
                    viewModel.linkedFans.toggle()
                }) {
                    VStack {
                        Image(systemName: "link")
                            .font(.system(size: 14))
                            .foregroundColor(viewModel.linkedFans ? .teal : .primary)
                        Text(viewModel.linkedFans ? "Linked" : "Link fans").font(.system(size: 8))
                            .foregroundColor(viewModel.linkedFans ? .teal : .primary)
                    }
                }
                .buttonStyle(PlainButtonStyle())
                .help(viewModel.linkedFans ? "Unlink fans" : "Link all fans")
                
                // Reset to Auto
                Button(action: { viewModel.resetAll() }) {
                    VStack {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 14))
                        Text("Auto").font(.system(size: 8))
                    }
                }
                .buttonStyle(PlainButtonStyle())
                .help("Reset to auto")
                
                // Settings
                Button(action: {
                    viewModel.selectedTab = .settings
                    openMainWindow()
                }) {
                    VStack {
                        Image(systemName: "gearshape")
                            .font(.system(size: 14))
                        Text("Settings").font(.system(size: 8))
                    }
                }
                .buttonStyle(PlainButtonStyle())
                .help("Open settings panel")
                
                // Quit
                Button(action: { NSApplication.shared.terminate(nil) }) {
                    VStack {
                        Image(systemName: "power")
                            .font(.system(size: 14))
                            .foregroundColor(.red)
                        Text("Quit").font(.system(size: 8)).foregroundColor(.red)
                    }
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.bottom, 14)
        }
        .frame(width: 320)
        .onAppear {
            viewModel.isMenuBarPopoverVisible = true
        }
        .onDisappear {
            viewModel.isMenuBarPopoverVisible = false
        }
    }

    private func miniProfileChip(title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(isActive ? .teal : .white.opacity(0.8))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(isActive ? Color.teal.opacity(0.18) : Color.white.opacity(0.06))
                .cornerRadius(5)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(isActive ? Color.teal.opacity(0.5) : Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(PlainButtonStyle())
    }

    private func coolDownQuickButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.cyan)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.cyan.opacity(0.14))
                .cornerRadius(4)
        }
        .buttonStyle(PlainButtonStyle())
    }
    
    private func openMainWindow() {
        viewModel.isAppWindowVisible = true
        openWindow(id: "main-window")
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if let window = NSApplication.shared.windows.first(where: { $0.identifier?.rawValue == "main-window" }) {
                window.makeKeyAndOrderFront(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct TelemetryCard: View {
    var temp: Double?
    var label: String
    
    var body: some View {
        VStack {
            if let t = temp {
                Text(String(format: "%.0f°C", t))
                    .font(.system(size: 18, weight: .medium))
            } else {
                Text(verbatim: "--")
                    .font(.system(size: 18, weight: .medium))
            }
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .opacity(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(10)
        .background(Color.white.opacity(0.05))
        .cornerRadius(8)
    }
}

struct MenuBarFanRow: View {
    var fan: FanJSON
    @ObservedObject var viewModel: FanViewModel
    
    @State private var sliderVal: Double = 0.0
    @State private var animatableSpeed: Double = 0.0
    
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                SpinningFanView(
                    currentSpeed: animatableSpeed,
                    maxSpeed: Double(fan.maxSpeed),
                    size: 24,
                    isActive: viewModel.isMenuBarPopoverVisible,
                    minimumInterval: 1.0 / 30.0
                )
                Text(fan.name).fontWeight(.medium)
                Spacer()
                HStack(spacing: 2) {
                    Text(verbatim: "\(Int(animatableSpeed))")
                        .contentTransition(.numericText())
                    Text("RPM")
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }
            
            HStack(spacing: 6) {
                presetButton(title: "Auto", isAuto: true)
                presetButton(title: "20%", val: getSpeedForPercentage(0.20))
                presetButton(title: "50%", val: getSpeedForPercentage(0.50))
                presetButton(title: "80%", val: getSpeedForPercentage(0.80))
                presetButton(title: "Max", val: Double(fan.maxSpeed))
            }
            .padding(.top, 4)
        }
        .padding(12)
        .background(Color.white.opacity(0.05))
        .cornerRadius(8)
        .onAppear {
            sliderVal = Double(fan.targetSpeed)
            animatableSpeed = Double(fan.currentSpeed)
        }
        .onChange(of: fan.targetSpeed) { newTarget in
            sliderVal = Double(newTarget)
        }
        .onChange(of: fan.currentSpeed) { newSpeed in
            let target = Double(newSpeed)
            if newSpeed == 0 || abs(target - animatableSpeed) < 25 {
                animatableSpeed = target
            } else {
                withAnimation(.linear(duration: 1.5)) {
                    animatableSpeed = target
                }
            }
        }
    }
    
    func getSpeedForPercentage(_ pct: Double) -> Double {
        let range = Double(fan.maxSpeed - fan.minSpeed)
        return Double(fan.minSpeed) + range * pct
    }
    
    func presetButton(title: String, isAuto: Bool = false, val: Double = 0) -> some View {
        let isActive = isAuto ? fan.mode.isAutomatic : (fan.mode == .forced && abs(sliderVal - val) <= 2.0)
        
        return Button(action: {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                if isAuto {
                    viewModel.changeFanMode(fanId: fan.id, mode: .automatic)
                } else {
                    sliderVal = val
                    viewModel.changeFanSpeed(fanId: fan.id, speed: Int(val))
                }
            }
        }) {
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(isActive ? .teal : .white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(isActive ? Color.teal.opacity(0.15) : Color.white.opacity(0.1))
                .cornerRadius(4)
        }
        .buttonStyle(PlainButtonStyle())
    }
}
