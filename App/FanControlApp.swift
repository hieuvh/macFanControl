import SwiftUI
import AppKit

class AppDelegate: NSObject, NSApplicationDelegate {
    private var pendingURLs: [URL] = []
    var onOpenURLs: (([URL]) -> Void)? {
        didSet {
            guard let handler = onOpenURLs, !pendingURLs.isEmpty else { return }
            let queued = pendingURLs
            pendingURLs.removeAll()
            handler(queued)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Close only the default blank window created by SwiftUI at launch, preserving MenuBarExtra windows
        for window in NSApplication.shared.windows {
            if window.styleMask.contains(.titled) {
                window.close()
            }
        }
    }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let handler = onOpenURLs {
            handler(urls)
        } else {
            pendingURLs.append(contentsOf: urls)
        }
    }
}

/// Non-publishing owner so `FanControlApp.body` never re-evaluates on telemetry ticks.
@MainActor
private final class AppContainer: ObservableObject {
    let viewModel = FanViewModel()
}

private struct MainWindowHostView: View {
    @ObservedObject var windowState: MainWindowState
    let viewModel: FanViewModel

    var body: some View {
        if windowState.isVisible {
            ContentView(viewModel: viewModel)
                .preferredColorScheme(.dark)
        }
    }
}

private struct MenuBarLabelView: View {
    @ObservedObject var iconState: MenuBarIconState

    private enum MenuIconCache {
        @MainActor static var cache: [String: Image] = [:]
    }

    var body: some View {
        HStack(spacing: 4) {
            if iconState.level >= 0 {
                createMenuIcon(
                    state: iconState.level,
                    isEmergency: iconState.isEmergency,
                    isCoolDown: iconState.isCoolDown
                )
            } else {
                Image(systemName: "fan.fill")
            }

            if let labelText = compactStatusText {
                Text(labelText)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            }
        }
    }

    private var compactStatusText: String? {
        switch iconState.displayMode {
        case .iconOnly:
            return nil
        case .iconAndTemp:
            return iconState.tempText
        case .iconAndRPM:
            return iconState.rpmText
        case .iconTempAndRPM:
            switch (iconState.tempText, iconState.rpmText) {
            case let (t?, r?): return "\(t) \(r)"
            case let (t?, nil): return t
            case let (nil, r?): return r
            case (nil, nil): return nil
            }
        }
    }

    @MainActor
    private func createMenuIcon(state: Int, isEmergency: Bool, isCoolDown: Bool) -> Image {
        let cacheKey = "\(state)-\(isEmergency)-\(isCoolDown)"
        if let cached = MenuIconCache.cache[cacheKey] {
            return cached
        }

        let fanColor: Color = isEmergency ? .red : (isCoolDown ? .cyan : .white)

        let view = HStack(spacing: 2) {
            Image(systemName: isEmergency ? "exclamationmark.triangle.fill" : "fan.fill")
                .font(.system(size: 14))
                .foregroundColor(fanColor)

            VStack(spacing: 2) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(state >= 3 || isEmergency ? Color.red : Color.gray.opacity(0.2))
                    .frame(width: 4, height: 4)

                RoundedRectangle(cornerRadius: 4)
                    .fill(state >= 2 ? Color.yellow : Color.gray.opacity(0.2))
                    .frame(width: 4, height: 4)

                RoundedRectangle(cornerRadius: 4)
                    .fill(state >= 1 ? (isCoolDown ? Color.cyan : Color.green) : Color.gray.opacity(0.2))
                    .frame(width: 4, height: 4)
            }
            .shadow(color: .black.opacity(0.2), radius: 1, x: 0, y: 1)
        }

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0

        if let nsImage = renderer.nsImage {
            let img = Image(nsImage: nsImage)
            MenuIconCache.cache[cacheKey] = img
            return img
        }

        return Image(systemName: "fan.fill")
    }
}

@main
struct FanControlApp: App {
    @StateObject private var container = AppContainer()
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    init() {
        // Keep the app menu-bar-only (no dock icon, no app switcher)
        NSApplication.shared.setActivationPolicy(.accessory)
    }
    
    var body: some Scene {
        WindowGroup(id: "main-window") {
            MainWindowHostView(
                windowState: container.viewModel.mainWindowState,
                viewModel: container.viewModel
            )
            .onOpenURL { url in
                container.viewModel.handleURL(url)
            }
            .onAppear {
                wireURLDelegate()
            }
        }
        .windowStyle(HiddenTitleBarWindowStyle())
        
        MenuBarExtra {
            MenuBarPopoverView(viewModel: container.viewModel)
                .onAppear {
                    wireURLDelegate()
                }
        } label: {
            MenuBarLabelView(iconState: container.viewModel.menuIconState)
                .onAppear {
                    wireURLDelegate()
                }
        }
        .menuBarExtraStyle(.window)
    }

    private func wireURLDelegate() {
        guard appDelegate.onOpenURLs == nil else { return }
        appDelegate.onOpenURLs = { [weak vm = container.viewModel] urls in
            Task { @MainActor in
                for url in urls {
                    vm?.handleURL(url)
                }
            }
        }
    }
}
