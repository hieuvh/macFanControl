import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var viewModel: FanViewModel
    @ObservedObject var telemetry: TelemetryState
    @Environment(\.openWindow) private var openWindow
    @State private var isPopoverVisible = false
    
    var body: some View {
        VStack(spacing: 12) {
            // Emergency Alert Banner
            if telemetry.isEmergencyOverrideActive {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                    Text(telemetry.emergencyReason ?? "Emergency cooling active (100%)")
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
                TelemetryCard(displayTemp: telemetry.snapshot.cpuTemp.map { Int($0.rounded()) }, label: "CPU")
                    .equatable()
                TelemetryCard(displayTemp: telemetry.snapshot.gpuTemp.map { Int($0.rounded()) }, label: "GPU")
                    .equatable()
                TelemetryCard(displayTemp: telemetry.snapshot.batteryTemp.map { Int($0.rounded()) }, label: "Battery")
                    .equatable()
            }
            .padding(.horizontal)
            .padding(.top, telemetry.isEmergencyOverrideActive ? 0 : 14)

            // Context Strip: Power + Thermal Pressure + Active Status
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: telemetry.powerSource.iconName)
                        .font(.system(size: 9))
                        .foregroundColor(telemetry.powerSource == .ac ? .green : .yellow)
                    Text(telemetry.powerSource == .ac ? "AC" : (telemetry.powerSource == .battery ? "Battery" : "Power"))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.05))
                .cornerRadius(5)

                if telemetry.thermalLevel >= .fair {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(telemetry.thermalLevel >= .critical ? Color.red : (telemetry.thermalLevel == .serious ? Color.orange : Color.yellow))
                            .frame(width: 5, height: 5)
                        Text(telemetry.thermalLevel.shortLabel)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(telemetry.thermalLevel >= .serious ? .orange : .yellow)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14))
                    .cornerRadius(5)
                }

                Spacer()

                Text(viewModel.activeStatusBadge)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(telemetry.coolDown.isActive ? .cyan : .teal)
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
                    if telemetry.coolDown.isActive {
                        HStack {
                            Image(systemName: "snowflake")
                                .font(.system(size: 11))
                                .foregroundColor(.cyan)
                            Text(telemetry.coolDown.statusText)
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
                    ForEach(telemetry.snapshot.fans) { fan in
                        MenuBarFanRow(
                            fan: fan,
                            viewModel: viewModel,
                            isActive: isPopoverVisible
                        )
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
            isPopoverVisible = true
            viewModel.isMenuBarPopoverVisible = true
        }
        .onDisappear {
            isPopoverVisible = false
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
        viewModel.setMainWindowOpen(true, visible: true)
        openWindow(id: "main-window")
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if let window = NSApplication.shared.windows.first(where: { $0.identifier?.rawValue == "main-window" }) {
                window.makeKeyAndOrderFront(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct TelemetryCard: View, Equatable {
    let displayTemp: Int?
    let label: String
    
    var body: some View {
        VStack {
            if let t = displayTemp {
                Text(verbatim: "\(t)°C")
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
    let fan: FanJSON
    let viewModel: FanViewModel
    let isActive: Bool
    
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                SpinningFanView(
                    currentSpeed: Double(fan.currentSpeed),
                    maxSpeed: Double(fan.maxSpeed),
                    size: 24,
                    isActive: isActive,
                    minimumInterval: 1.0 / 24.0
                )
                .equatable()
                Text(fan.name).fontWeight(.medium)
                Spacer()
                HStack(spacing: 2) {
                    Text(verbatim: "\(fan.currentSpeed)")
                    Text("RPM")
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.secondary)
            }
            
            FanPresetBar(
                fan: fan,
                activeTargetSpeed: Double(fan.targetSpeed),
                compact: true,
                onAuto: {
                    viewModel.changeFanMode(fanId: fan.id, mode: .automatic)
                },
                onSelectSpeed: { val in
                    viewModel.changeFanSpeed(fanId: fan.id, speed: Int(val))
                }
            )
            .padding(.top, 4)
        }
        .padding(12)
        .background(Color.white.opacity(0.05))
        .cornerRadius(8)
    }
}
