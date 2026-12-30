import SwiftUI

struct HeroFanDial: View {
    let fan: FanJSON
    let viewModel: FanViewModel
    let isActive: Bool

    @State private var sliderVal: Double = 0.0
    @State private var isEditingSlider: Bool = false
    @State private var sliderDebounceTask: Task<Void, Never>? = nil

    init(fan: FanJSON, viewModel: FanViewModel, isActive: Bool) {
        self.fan = fan
        self.viewModel = viewModel
        self.isActive = isActive
        _sliderVal = State(initialValue: Double(fan.targetSpeed > 0 ? fan.targetSpeed : fan.currentSpeed))
    }

    var body: some View {
        VStack(spacing: 16) {
            // Hero Circular Dial
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.1), lineWidth: 10)
                    .frame(width: 150, height: 150)

                SpinningFanView(
                    currentSpeed: Double(fan.currentSpeed),
                    maxSpeed: Double(fan.maxSpeed),
                    isActive: isActive
                )
                .equatable()
            }
            .padding(.top, 10)

            // Live Actual RPM Readout & Mode Badge
            VStack(spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: "\(fan.currentSpeed)")
                        .font(.system(size: 22, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)
                    Text("RPM")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.gray)
                }

                Text(fan.mode.isAutomatic ? "Auto" : "Manual")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(fan.mode.isAutomatic ? .white.opacity(0.6) : .teal)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(fan.mode.isAutomatic ? Color.white.opacity(0.06) : Color.teal.opacity(0.14))
                    .cornerRadius(5)
            }

            // Speed Controls
            VStack(spacing: 12) {
                HStack {
                    Text("Target")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.gray)
                    Spacer()
                    Text(verbatim: "\(Int(sliderVal)) RPM")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(.teal)
                }

                let sliderLower = Double(fan.minSpeed)
                let sliderUpper = Double(max(fan.maxSpeed, fan.minSpeed + 1))
                Slider(
                    value: $sliderVal,
                    in: sliderLower...sliderUpper,
                    onEditingChanged: { editing in
                        isEditingSlider = editing
                        if !editing {
                            sliderDebounceTask?.cancel()
                            sliderDebounceTask = nil
                            viewModel.changeFanSpeed(fanId: fan.id, speed: Int(sliderVal))
                        }
                    }
                )
                .accentColor(.teal)

                FanPresetBar(
                    fan: fan,
                    activeTargetSpeed: sliderVal,
                    compact: false,
                    onAuto: {
                        sliderDebounceTask?.cancel()
                        sliderDebounceTask = nil
                        viewModel.changeFanMode(fanId: fan.id, mode: .automatic)
                    },
                    onSelectSpeed: { val in
                        sliderDebounceTask?.cancel()
                        sliderDebounceTask = nil
                        sliderVal = val
                        viewModel.changeFanSpeed(fanId: fan.id, speed: Int(val))
                    }
                )
            }
            .padding(.horizontal, 20)

            HStack {
                Text(fan.name)
                    .font(.system(size: 15, weight: .medium))
            }
            .padding(.vertical, 16)
        }
        .padding(.top, 20)
        .background(Color.white.opacity(0.05))
        .cornerRadius(20)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.white.opacity(0.1), lineWidth: 1)
        )
        .onChange(of: fan.targetSpeed) { newTarget in
            if !isEditingSlider && newTarget > 0 {
                sliderVal = Double(newTarget)
            }
        }
        .onChange(of: sliderVal) { newValue in
            guard isEditingSlider else { return }
            let targetRPM = Int(newValue)
            let targetFanId = fan.id
            sliderDebounceTask?.cancel()
            sliderDebounceTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
                viewModel.changeFanSpeed(fanId: targetFanId, speed: targetRPM)
            }
        }
        .onAppear {
            sliderVal = Double(fan.targetSpeed > 0 ? fan.targetSpeed : fan.currentSpeed)
        }
        .onDisappear {
            sliderDebounceTask?.cancel()
            sliderDebounceTask = nil
        }
    }
}
