import SwiftUI
import AppKit

struct SettingsTabView: View {
    @ObservedObject var viewModel: FanViewModel
    @State private var copiedCommand: String? = nil
    
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Settings")
                    .font(.system(size: 20, weight: .semibold))
                
                if !viewModel.isAuthorized {
                    AuthorizationRequiredCard(viewModel: viewModel)
                }
                
                // MARK: - Global Controls
                settingsCard(title: "Global controls", icon: "slider.horizontal.3") {
                    Toggle("Link fans", isOn: $viewModel.linkedFans)
                        .toggleStyle(SwitchToggleStyle(tint: .teal))
                    
                    Toggle("Launch at startup", isOn: $viewModel.launchAtStartup)
                        .toggleStyle(SwitchToggleStyle(tint: .teal))
                    
                    Button(action: { viewModel.resetAll() }) {
                        Text("Reset to auto")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.vertical, 8)
                            .padding(.horizontal, 16)
                            .background(Color.white.opacity(0.1))
                            .foregroundColor(.white)
                            .cornerRadius(8)
                    }
                    .buttonStyle(PlainButtonStyle())
                }

                // MARK: - Safety & Hardware Guard (Tier 1)
                settingsCard(title: "Hardware safety guard", icon: "shield.checkered") {
                    Toggle("Emergency thermal override (boost to 100% if overheating)", isOn: $viewModel.emergencyOverrideEnabled)
                        .toggleStyle(SwitchToggleStyle(tint: .teal))

                    if viewModel.emergencyOverrideEnabled {
                        VStack(spacing: 10) {
                            HStack {
                                Text("CPU / GPU emergency limit")
                                    .font(.system(size: 12))
                                    .foregroundColor(.gray)
                                Spacer()
                                Text("\(Int(viewModel.emergencyCpuTemp))°C")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundColor(.orange)
                                    .frame(width: 40, alignment: .trailing)
                                Slider(value: $viewModel.emergencyCpuTemp, in: 85...102, step: 1)
                                    .accentColor(.orange)
                                    .frame(width: 180)
                            }

                            HStack {
                                Text("Battery emergency limit")
                                    .font(.system(size: 12))
                                    .foregroundColor(.gray)
                                Spacer()
                                Text("\(Int(viewModel.emergencyBatteryTemp))°C")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundColor(.green)
                                    .frame(width: 40, alignment: .trailing)
                                Slider(value: $viewModel.emergencyBatteryTemp, in: 40...55, step: 1)
                                    .accentColor(.green)
                                    .frame(width: 180)
                            }
                        }
                        .padding(.leading, 8)
                    }

                    Divider().opacity(0.2)

                    Toggle("Auto-reset fans to macOS Auto when quitting app", isOn: $viewModel.autoResetOnQuit)
                        .toggleStyle(SwitchToggleStyle(tint: .teal))

                    Toggle("Auto-reset fans to macOS Auto before system sleep", isOn: $viewModel.autoResetOnSleep)
                        .toggleStyle(SwitchToggleStyle(tint: .teal))
                }

                // MARK: - Power Auto-Switch (Tier 2 & 3)
                settingsCard(title: "Power-aware profile switching", icon: "bolt.fill") {
                    Text("Automatically activate a profile when switching between AC charger and battery.")
                        .font(.system(size: 11))
                        .foregroundColor(.gray)

                    HStack {
                        Text("When on AC power")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: $viewModel.acAutoProfileId) {
                            Text("Keep current").tag(UUID?.none)
                            ForEach(viewModel.profiles) { profile in
                                Text(profile.name).tag(Optional(profile.id))
                            }
                        }
                        .pickerStyle(MenuPickerStyle())
                        .frame(width: 160)
                    }

                    HStack {
                        Text("When on Battery")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: $viewModel.batteryAutoProfileId) {
                            Text("Keep current").tag(UUID?.none)
                            ForEach(viewModel.profiles) { profile in
                                Text(profile.name).tag(Optional(profile.id))
                            }
                        }
                        .pickerStyle(MenuPickerStyle())
                        .frame(width: 160)
                    }
                }

                // MARK: - Menu Bar Appearance (Tier 4)
                settingsCard(title: "Menu bar display", icon: "menubar.rectangle") {
                    Picker("Style", selection: $viewModel.menuBarDisplayMode) {
                        ForEach(MenuBarDisplayMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    Text("Tip: Icon Only minimizes background SMC sensor polling for maximum battery efficiency.")
                        .font(.system(size: 11))
                        .foregroundColor(.gray)
                }

                // MARK: - Shortcuts & Automation URLs (Tier 4)
                settingsCard(title: "Shortcuts & URL automation", icon: "link.badge.plus") {
                    Text("Trigger macFanControl from Apple Shortcuts (\"Open URLs\"), Focus automations, Raycast, or Terminal:")
                        .font(.system(size: 11))
                        .foregroundColor(.gray)

                    VStack(spacing: 8) {
                        urlSnippetRow(label: "Reset to Auto", url: "macfancontrol://auto")
                        urlSnippetRow(label: "Switch Profile", url: "macfancontrol://profile/balanced")
                        urlSnippetRow(label: "3-Min Cool Down", url: "macfancontrol://cooldown/180")
                        urlSnippetRow(label: "Cool Until 50°C", url: "macfancontrol://cooldown/temp/50")
                        urlSnippetRow(label: "Set Speed 60%", url: "macfancontrol://speed/60")
                    }
                }
                
                // Version Info
                HStack {
                    Spacer()
                    Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0") (Build \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.white.opacity(0.4))
                    Spacer()
                }
                .padding(.top, 8)
            }
            .padding(32)
        }
    }

    private func settingsCard<Content: View>(title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundColor(.teal)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.05))
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(0.06), lineWidth: 1)
        )
    }

    private func urlSnippetRow(label: String, url: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.8))
                .frame(width: 115, alignment: .leading)

            Text(url)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.teal)
                .textSelection(.enabled)

            Spacer()

            Button(action: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url, forType: .string)
                copiedCommand = url
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    if copiedCommand == url {
                        copiedCommand = nil
                    }
                }
            }) {
                Text(copiedCommand == url ? "Copied" : "Copy")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(copiedCommand == url ? .green : .white.opacity(0.8))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(5)
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 10)
        .background(Color.black.opacity(0.2))
        .cornerRadius(7)
    }
}
