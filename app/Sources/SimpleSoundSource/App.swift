import AppKit
import SSSAudio
import SSSCore
import SwiftUI

/// Started from `main.swift`, so that the command-line tool can run instead.
struct SimpleSoundSourceApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra("SimpleSoundSource", systemImage: "speaker.wave.2") {
            SourceListView(engine: delegate.engine, outputs: delegate.outputs)
        }
        .menuBarExtraStyle(.window)

        Window("SimpleSoundSource Settings", id: settingsWindowID) {
            SettingsView(engine: delegate.engine, outputs: delegate.outputs, installer: delegate.installer)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }
}

/// Owns everything that lives as long as the app: routes apply from launch,
/// whether or not the list has ever been opened.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let outputs: OutputDevices
    let engine: RoutingEngine
    let installer: DriverInstaller

    override init() {
        outputs = OutputDevices()
        engine = RoutingEngine(
            store: RouteStore(defaults: .standard), monitor: ProcessMonitor(), outputs: outputs)
        installer = DriverInstaller(outputs: outputs)
        super.init()
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.stopAll()
    }
}
