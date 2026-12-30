//
//  CamControlApp.swift
//
//  App entry point. Owns the app-scoped collaborators: the one shared ProfileStore and
//  the window-independent ReapplyService, wired to the AppModel so a background reapply
//  refreshes the camera on screen. Also decides whether the main window opens at launch.
//

import AppKit
import SwiftUI

@main
struct CamControlApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var model: AppModel
    /// Kept alive for the app's lifetime — reapply-on-connect must run with no window
    /// open (menu-bar accessory mode). Nil only in the SwiftUI preview host.
    @State private var reapplyService: ReapplyService?

    init() {
        if ProcessInfo.isRunningForPreviews {
            _model = State(initialValue: AppModel(isPreview: true))
            _reapplyService = State(initialValue: nil)
            return
        }
        USBCameraService.shared.start()
        let store = ProfileStore()
        let model = AppModel(store: store)
        let service = ReapplyService(store: store)
        service.onReapplied = { key in model.reapplyDidApply(to: key) }
        service.start()
        model.start()
        // Keep the recorded window state, and save an edit still waiting for its settle
        // read-back, before the process exits.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                DockPresence.isTerminating = true
                model.flushPendingSave()
            }
        }
        _model = State(initialValue: model)
        _reapplyService = State(initialValue: service)
    }

    var body: some Scene {
        Window("CamControl", id: "main") {
            ContentView()
                .environment(model)
        }
        // Window size limits come from ContentView's frame bounds: fixed width, height
        // user-resizable above a floor.
        .windowResizability(.contentSize)
        // `AppDelegate` alone decides whether the window opens at launch.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        // Always visible — the app's stable home, and the only handle on it while the main
        // window is closed and the app is a Dock-less accessory.
        MenuBarExtra {
            MenuBarMenu()
        } label: {
            StatusItemLabel(appDelegate: appDelegate)
        }

        Settings {
            SettingsView()
        }
    }
}

/// Decides when the main window opens without the user picking it from the menu: on a manual
/// launch, on reopening the running app (e.g. from the Dock or Finder), and on a launch at
/// login if the window was open when the app last ran.
@MainActor @Observable
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Incremented to ask `StatusItemLabel` to open the main window.
    private(set) var openRequests = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !Self.isLoginLaunch {
            openRequests += 1
        } else if DockPresence.wasMainWindowOpen {
            DockPresence.activatesOnNextShow = false
            openRequests += 1
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openRequests += 1
        return true
    }

    /// Whether macOS launched the app as a login item. Only valid while
    /// `applicationDidFinishLaunching` runs, when the launch Apple event is current.
    private static var isLoginLaunch: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
                == keyAELaunchedAsLogInItem
    }
}

/// The status item's icon. As the one view that exists from launch on, it also carries out the
/// app delegate's requests to open the main window (`openWindow` is only available to views).
private struct StatusItemLabel: View {
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image("StatusIcon")
            .accessibilityLabel("CamControl")
            .onChange(of: appDelegate.openRequests, initial: true) { _, requests in
                if requests > 0 { openWindow(id: "main") }
            }
    }
}

/// The status-item dropdown. Open/About/Settings also activate the app: in accessory mode a
/// window opened from the menu bar would otherwise appear behind the frontmost app.
private struct MenuBarMenu: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Show Main Window") {
            openWindow(id: "main")
            NSApp.activate()
        }
        // The standard panel picks up the copyright from Info.plist and the link from Credits.rtf.
        Button("About CamControl") {
            NSApp.orderFrontStandardAboutPanel()
            NSApp.activate()
        }
        Button("Settings…") {
            openSettings()
            NSApp.activate()
        }
        Divider()
        Button("Quit CamControl") {
            NSApp.terminate(nil)
        }
    }
}

extension ProcessInfo {
    /// True only inside Xcode's SwiftUI preview host — not in a normal debug run.
    static var isRunningForPreviews: Bool {
        processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }
}
