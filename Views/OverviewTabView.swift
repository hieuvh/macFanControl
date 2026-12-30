import SwiftUI

struct OverviewTabView: View {
    @ObservedObject var viewModel: FanViewModel
    @ObservedObject var telemetry: TelemetryState
    @State private var selectedChart: TriggerRule.SensorType?
    
    let sensorColumns = Array(repeating: GridItem(.flexible(), spacing: 16), count: 3)
    
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if !viewModel.isAuthorized {
                    AuthorizationRequiredCard(viewModel: viewModel)
                }

                // Emergency Thermal Override Banner
                if telemetry.isEmergencyOverrideActive {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 16))
                            .foregroundColor(.red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Emergency Thermal Override Active")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.white)
                            if let reason = telemetry.emergencyReason {
                                Text("\(reason) — Fans locked to 100% until temperatures drop safely.")
                                    .font(.system(size: 11))
                                    .foregroundColor(.white.opacity(0.75))
                            }
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(Color.red.opacity(0.18))
                    .cornerRadius(12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.red.opacity(0.5), lineWidth: 1)
                    )
                }

                // Smart Context Bar (Power, Thermal Pressure, Active Mode & Quick Cool-Down)
                contextStatusBar

                // Quick Profile Switcher Strip
                if viewModel.isAuthorized {
                    quickProfileBar
                }
                
                // Hero Fans Section
                if !telemetry.snapshot.fans.isEmpty {
                    HStack(spacing: 24) {
                        ForEach(telemetry.snapshot.fans) { fan in
                            HeroFanDial(
                                fan: fan,
                                viewModel: viewModel,
                                isActive: viewModel.isAppWindowVisible
                            )
                            .frame(maxWidth: 400)
                        }
                    }
                    .padding(.vertical, 4)
                }
                
                // Sensors Section
                LazyVGrid(columns: sensorColumns, spacing: 16) {
                    Button(action: { toggleChart(for: .cpu) }) {
                        CompactSensorCard(title: "CPU", temp: telemetry.snapshot.cpuTemp, iconName: "cpu", color: .orange)
                            .equatable()
                    }
                    .buttonStyle(PlainButtonStyle())
                    
                    Button(action: { toggleChart(for: .gpu) }) {
                        CompactSensorCard(title: "GPU", temp: telemetry.snapshot.gpuTemp, iconName: "gauge.with.needle", color: .indigo)
                            .equatable()
                    }
                    .buttonStyle(PlainButtonStyle())
                    
                    Button(action: { toggleChart(for: .battery) }) {
                        CompactSensorCard(title: "Battery", temp: telemetry.snapshot.batteryTemp, iconName: "battery.100.bolt", color: .green)
                            .equatable()
                    }
                    .buttonStyle(PlainButtonStyle())
                }
                
                // Chart Section
                if let sensor = selectedChart {
                    TempHistoryChartView(
                        sensor: sensor,
                        history: telemetry.tempHistory,
                        onExportCSV: { viewModel.generateHistoryCSV() },
                        onClose: {
                            withAnimation {
                                selectedChart = nil
                            }
                        }
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(32)
            .frame(maxWidth: 800)
            .frame(maxWidth: .infinity)
            .animation(.easeInOut(duration: 0.25), value: selectedChart)
        }
    }

    // MARK: - Context Status & Cool-Down Bar
    private var contextStatusBar: some View {
        HStack(spacing: 10) {
            // Power Source Badge
            HStack(spacing: 5) {
                Image(systemName: telemetry.powerSource.iconName)
                    .font(.system(size: 10))
                    .foregroundColor(telemetry.powerSource == .ac ? .green : .yellow)
                Text(telemetry.powerSource.rawValue)
                    .font(.system(size: 11, weight: .medium))
                if telemetry.isLowPowerMode {
                    Text("· Low Power")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.yellow)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.05))
            .cornerRadius(8)

            // macOS Thermal Pressure Badge
            HStack(spacing: 5) {
                Circle()
                    .fill(thermalColor(telemetry.thermalLevel))
                    .frame(width: 6, height: 6)
                Text("Thermal: \(telemetry.thermalLevel.shortLabel)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(telemetry.thermalLevel >= .serious ? thermalColor(telemetry.thermalLevel) : .white.opacity(0.85))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(telemetry.thermalLevel >= .serious ? thermalColor(telemetry.thermalLevel).opacity(0.15) : Color.white.opacity(0.05))
            .cornerRadius(8)

            // Active App-Aware Override Badge
            if let appName = viewModel.activeAppRuleName {
                HStack(spacing: 5) {
                    Image(systemName: "app.badge.checkmark")
                        .font(.system(size: 10))
                        .foregroundColor(.teal)
                    Text("App: \(appName)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.teal)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.teal.opacity(0.12))
                .cornerRadius(8)
            }

            Spacer()

            // Quick Cool-Down Control
            if viewModel.isAuthorized {
                if telemetry.coolDown.isActive {
                    HStack(spacing: 8) {
                        Image(systemName: "snowflake")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.cyan)
                        Text(telemetry.coolDown.statusText)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(.cyan)
                        Button(action: { viewModel.stopCoolDown() }) {
                            Text("Stop")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.cyan.opacity(0.3))
                                .cornerRadius(5)
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.cyan.opacity(0.14))
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.cyan.opacity(0.4), lineWidth: 1)
                    )
                } else {
                    Menu {
                        Button("3 Minutes Turbo (100%)") {
                            viewModel.startCoolDown(durationSeconds: 180)
                        }
                        Button("5 Minutes Turbo (100%)") {
                            viewModel.startCoolDown(durationSeconds: 300)
                        }
                        Button("10 Minutes Turbo (100%)") {
                            viewModel.startCoolDown(durationSeconds: 600)
                        }
                        Divider()
                        Button("Cool until CPU ≤ 50°C") {
                            viewModel.startCoolDown(untilCpuBelow: 50)
                        }
                        Button("Cool until CPU ≤ 45°C") {
                            viewModel.startCoolDown(untilCpuBelow: 45)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "snowflake")
                                .font(.system(size: 11))
                            Text("Cool Down")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(.cyan)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.cyan.opacity(0.12))
                        .cornerRadius(8)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.cyan.opacity(0.3), lineWidth: 1)
                        )
                    }
                    .menuStyle(BorderlessButtonMenuStyle())
                    .fixedSize()
                }
            }
        }
    }

    // MARK: - Quick Profile Strip
    private var quickProfileBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                profileChip(
                    title: "Auto",
                    icon: "arrow.counterclockwise",
                    isSelected: viewModel.isPureAutoMode
                ) {
                    viewModel.resetAll()
                }

                ForEach(viewModel.profiles) { profile in
                    profileChip(
                        title: profile.name,
                        icon: profile.icon,
                        isSelected: viewModel.isProfileEffectivelySelected(profile.id)
                    ) {
                        viewModel.selectProfile(profile.id)
                    }
                }
            }
        }
    }

    private func profileChip(title: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundColor(isSelected ? .teal : .white.opacity(0.75))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isSelected ? Color.teal.opacity(0.18) : Color.white.opacity(0.04))
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.teal.opacity(0.55) : Color.white.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(PlainButtonStyle())
    }

    private func thermalColor(_ level: SystemThermalLevel) -> Color {
        switch level {
        case .nominal: return .green
        case .fair: return .yellow
        case .serious: return .orange
        case .critical: return .red
        }
    }
    
    private func toggleChart(for sensor: TriggerRule.SensorType) {
        withAnimation {
            if selectedChart == sensor {
                selectedChart = nil
            } else {
                selectedChart = sensor
            }
        }
    }
}
