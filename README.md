# macFanControl

A sleek, native SwiftUI macOS application designed for real-time monitoring and manual/automated control of MacBook fan speeds. Compatible exclusively with Apple Silicon (M1/M2/M3/M4/M5+) architectures (Intel processors are not supported).

![Main Dashboard & Menu Bar Popover](screenshots/screenshot_1.png)

| Profiles & Rules Engine | Settings & Hardware Safety Guard |
| :---: | :---: |
| ![Profiles & Rules Engine](screenshots/screenshot_2.png) | ![Settings & Hardware Safety Guard](screenshots/screenshot_3.png) |

It features a dual-component design: a native SwiftUI GUI front-end (unprivileged for read-only telemetry) that invokes a privileged command-line helper (`smc-helper`) to safely write System Management Controller (SMC) fan registers.

---

## 🚀 Key Features

*   **Real-Time Telemetry Grid & Analytics**:
    *   Monitor actual fan speeds with a custom rotating vector fan blade animation that responds to changes in RPM.
    *   Dynamic sensor temperature monitoring for **CPU** (Orange), **GPU** (Indigo), and **Battery** (Green), plus live **Power Source (AC/Battery/Low Power)** and **macOS Thermal Pressure** status indicators.
    *   Interactive **Swift Charts** temperature history with an optional **Fan RPM overlay** and one-click **CSV export**.
*   **Hardware Safety Guard & Quick Cool-Down**:
    *   **Emergency Thermal Override**: Automatically boosts fans to 100% and sends a native macOS notification if CPU/GPU or Battery temperatures exceed safety limits (even during low-speed manual override).
    *   **Auto-Reset on Quit / Sleep**: Synchronously returns fans to macOS automatic control before app exit or system sleep.
    *   **Quick Cool-Down**: One-click turbo cooling for 3/5/10 minutes or until CPU cools below a target temperature (e.g. ≤50°C), then automatically restores control.
*   **Smart Profiles, Rules Engine & App-Aware Automation**:
    *   Built-in (**Silent**, **Balanced**, **Performance**, **Battery Care**) and custom user profiles with quick switching from both the dashboard and menu bar popover.
    *   Supports **Threshold** and **Linear Curve** rules (with an interactive live mini-curve chart), **macOS Thermal Pressure** triggers, **Power-Aware conditions** (AC Only / Battery Only), and **Spike Filtering (Sustain Delay)** with per-rule hysteresis.
    *   **Power Auto-Switch**: Automatically change profiles when plugging in AC power or switching to battery.
    *   **App-Aware Profile Switching**: Event-driven switching to a dedicated profile while heavy apps (e.g. Xcode, Docker, Blender) are running, automatically restoring your prior profile when closed.
*   **Manual Override Presets**:
    *   Precise slider adjustments for custom target RPMs.
    *   One-click presets: **Auto**, **20%**, **50%**, **80%**, and **Max** buttons.
    *   Optimized single-write execution block to prevent race conditions during mode adjustments.
*   **Linked Fan Tuning**:
    *   Synchronize targets across all system fans simultaneously on dual-fan MacBook Pro models.
*   **Customizable Menu Bar & Shortcuts URL Automation**:
    *   Choose between **Icon Only**, **Icon + CPU °C**, **Icon + RPM**, or **Icon + °C & RPM** in the status bar.
    *   Control profiles, speeds, and cool-down via `macfancontrol://` URLs from Apple Shortcuts, Focus automations, Raycast, or Terminal.
*   **Launch at Startup**:
    *   Built-in configuration toggle utilizing macOS native `SMAppService` API for login registrations.
*   **Ultra Performance, Memory & Battery Saving**:
    *   **Lazy Main Window**: Prevents initial `ContentView` instantiation at startup. Automatically deallocates the entire SwiftUI view tree, charts, and layout hierarchies when the main window is closed.
    *   **File-Backed History Store (`TempHistoryStore`)**: Buffers 12-hour temperature and RPM history in memory and flushes batches to `~/Library/Application Support/macFanControl/temp_history.json` every 5 minutes in the background, releasing the chart array from RAM whenever the main window closes.
    *   **Scoped Observables**: Isolates fast-changing telemetry into `TelemetryState`, `MenuBarIconState`, and `MainWindowState` so 1.5s polling and 1s countdown ticks never trigger SwiftUI redraws on `FanControlApp`, `ContentView`, `SettingsTabView`, or `RulesEngineView` sliders.
    *   **Autoreleasepool Tick Boxing**: Wraps the background SMC reading ticks inside `autoreleasepool {}` to instantly release temporary allocation buffers without waiting for the system run loop.
    *   **Single Atomic Snapshot**: Consolidated multi-property telemetry updates into `FanSnapshot` (ignoring timestamp diffs) to trigger minimal SwiftUI diff passes per tick.
    *   **OS-level Agent (Dock Isolation)**: Set `LSUIElement` to `true` at the Info.plist level with a single-instance `Window` scene and `applicationShouldTerminateAfterLastWindowClosed` returning `false` to start purely in the menu bar.
    *   **Dynamic Polling Loop**: Automatic interval adjustments (1.5s active UI, 2.0s active cool-down target/emergency, 5.0s active rules/safety/text menu bar, 10.0s idle background with coalescing leeway).
    *   **Draw Caching & 30 FPS Throttling**: Pre-renders menu bar status icons, caps rotating fan `TimelineView` animations to 30 FPS without per-frame shadow blur passes, and pauses timelines completely when windows or popovers are collapsed.
    *   **O(N) Traversal & Binary Search Hover**: Computes statistical summaries in a single pass and uses O(log N) lookup on chart hover.
    *   **SMC Caching**: Detects and caches active SMC sensor keys and key metadata once on startup.

---

## 📂 Project Architecture & Code Structure

The codebase is organized into clean, single-responsibility files conforming to MVVM patterns:

-   📂 **`Core/`**:
    *   `SMC.swift`: Low-level AppleSMC register reader/writer, key metadata cache, Apple Silicon unlock sequence, and hardware `minSpeed...maxSpeed` clamping.
    *   `SMCSensorCache.swift`: One-time fan spec and temperature sensor key discovery.
    *   `HelperCommandExecutor.swift`: Serialized coalescing runner for `smc-helper` with bounded synchronous timeout on quit/sleep.
    *   `TempHistoryStore.swift`: Background batched, 12-hour JSON history store under `Application Support/macFanControl`.
    *   `SystemContextMonitor.swift`: Event-driven power source, thermal pressure, running app, and throttled notification monitoring.
-   📂 **`Models/`**:
    *   `FanModels.swift`: Telemetry (`FanJSON`, `FanSnapshot`), power/thermal enums, menu bar display mode, and cool-down state.
    *   `RuleModels.swift`: `TriggerRule`, `FanProfile`, and `AppRule`.
    *   `TempRecord.swift`: Time-series temperature and RPM history record.
-   📂 **`ViewModels/`**:
    *   `ScopedUIState.swift`: `MenuBarIconState`, `MainWindowState`, and `TelemetryState`.
    *   `FanViewModel.swift`: Rules evaluation, profile/app-aware switching, safety guard, URL automation, and persistence orchestration.
-   📂 **`Views/`**: Reusable SwiftUI layout views.
    *   `AuthorizationRequiredCard.swift`: Reusable privilege authorization card with error display.
    *   `CompactSensorCard.swift`: Glassmorphic sensor temperature display cards.
    *   `ContentView.swift`: Main window structure and tab navigation sidebar.
    *   `FanPresetBar.swift`: Shared Auto/20%/50%/80%/Max preset button strip.
    *   `HeroFanDial.swift`: Interactive fan dial showing live RPM, mode badge, slider, and presets.
    *   `MenuBarPopoverView.swift`: Status bar dropdown layout and controls.
    *   `OverviewTabView.swift`: Dashboard grids and context/cool-down bar.
    *   `RulesEngineView.swift`: Profiles, curve editor with scoped live dot subview, and app-aware rules.
    *   `SettingsTabView.swift`: Startup, safety limits, power auto-switch, menu bar style, and URL snippets.
    *   `SpinningFanView.swift`: 30 FPS timeline-animatable vector fan blade widget.
    *   `TempHistoryChartView.swift`: Single-pass O(N) temperature/RPM history chart with CSV export.
-   📂 **`App/`**: Application Entry Scene (`FanControlApp.swift`) coordinating menu-bar-only lifecycle, single-instance main `Window`, and URL scheme routing.
-   📂 **`Helper/`**: Privilege operations wrapper (`main.swift`) serving as a setuid execution client (`set`, `set-batch`, `reset`).

---

## 🛠️ Build and Compilation

Clone the repository and run the automated packaging script inside the project directory:

```bash
# Make the build script executable
chmod +x build.sh

# Compile and package the application bundle
./build.sh
```

This compiles `smc-helper` and `macFanControl`, generates `Info.plist` and `AppIcon.icns`, auto-detects an available codesigning identity (or falls back to ad-hoc signing), verifies the bundle with `codesign --verify --deep --strict`, and packages **`macFanControl.app`** into **`macFanControl.zip`** using `ditto`.

You can override the signing identity via `SIGNING_IDENTITY="..."`. By default, the build script pins the app and helper binaries to macOS 13.0 and compiles for Apple Silicon (`arm64`) architectures:

```bash
MACOS_DEPLOYMENT_TARGET=14.0 ARCHS="arm64" ./build.sh
```

---

## 🚀 Installation & Security Setup

1.  **Launch the Application**:
    Open the application bundle in Finder or launch it from your terminal:

    ```bash
    open "macFanControl.app"
    ```

2.  **Configure Privilege Setup (Required Once)**:
    Writing custom values to the SMC requires administrative permission. On the first launch, follow these steps to configure access:
    *   Click the **"Authorize"** button in the main window or status bar popover card.
    *   Enter your macOS administrator password when prompted.

    *Alternatively, you can manually set the privileged helper permissions using the command line:*

    ```bash
    sudo chown root:wheel "macFanControl.app/Contents/MacOS/smc-helper"
    sudo chmod +s "macFanControl.app/Contents/MacOS/smc-helper"
    ```

---

## 📄 License

This project is open-source software licensed under the [MIT License](LICENSE).
