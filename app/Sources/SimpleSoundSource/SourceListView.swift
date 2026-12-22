import AppKit
import ServiceManagement
import SSSAudio
import SSSCore
import SwiftUI
import UniformTypeIdentifiers

/// The content of the menu bar window: the programs that are running now.
struct SourceListView: View {
    @ObservedObject var engine: RoutingEngine
    @ObservedObject var outputs: OutputDevices
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SourceRows(
                rows: engine.rows.filter(\.isRunning), empty: "Nothing is playing",
                engine: engine, outputs: outputs)
            Divider()
            HStack {
                Spacer()
                Menu {
                    Button("Settings…") {
                        openWindow(id: settingsWindowID)
                        NSApplication.shared.activate()
                    }
                    .keyboardShortcut(",", modifiers: .command)
                    Divider()
                    Button("Quit SimpleSoundSource") {
                        engine.stopAll()
                        NSApplication.shared.terminate(nil)
                    }
                    .keyboardShortcut("q", modifiers: .command)
                } label: {
                    Image(systemName: "gearshape")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Settings and quit")
                .accessibilityLabel("Settings and quit")
            }
        }
        .padding(12)
        .frame(width: 440)
    }
}

let settingsWindowID = "settings"

/// The settings window: saved routes of programs that are not running, the
/// permission, the driver and launch at login.
struct SettingsView: View {
    @ObservedObject var engine: RoutingEngine
    @ObservedObject var outputs: OutputDevices
    let installer: DriverInstaller

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Saved routes")
                .font(.headline)
            SourceRows(
                rows: engine.rows.filter { !$0.isRunning }, empty: "No saved routes for programs that are not running",
                engine: engine, outputs: outputs)
            Divider()
            GeneralSettings(installer: installer)
        }
        .padding(16)
        .frame(width: 472)
    }
}

/// A list of sources with their destination pickers, or a note when it is empty.
struct SourceRows: View {
    let rows: [Row]
    let empty: String
    @ObservedObject var engine: RoutingEngine
    @ObservedObject var outputs: OutputDevices

    var body: some View {
        if rows.isEmpty {
            Text(empty)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        } else {
            HeightCap(maximum: 400) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(rows) { row in
                            SourceRow(
                                row: row, error: engine.errors[row.key],
                                entries: routeEntries(
                                    devices: outputs.devices.map { ($0.uid, $0.name) }, current: row.route),
                                select: { engine.setRoute($0, for: row) })
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }
}

/// Gives a scroll view the height of its content, up to a maximum.
struct HeightCap: Layout {
    let maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: ideal.width, height: min(ideal.height, maximum))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct SourceRow: View {
    let row: Row
    let error: TapError?
    let entries: [RouteEntry]
    let select: (Route) -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 8) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 18, height: 18)
                // Takes all the width the others leave.
                Text(row.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(row.name)
                status
                RoutePicker(entries: entries, route: row.route, select: select)
                    .frame(width: 200)
            }
            // On a line of its own: beside the name it would squeeze it.
            if error == .permissionDenied {
                HStack(spacing: 8) {
                    Text("Permission needed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Open Settings", action: openAudioCaptureSettings)
                        .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        if error != nil, error != .permissionDenied {
            warning("Could not route this source")
        } else if error == nil, row.degraded {
            warning("Destination unavailable — playing as usual")
        }
    }

    private func warning(_ text: String) -> some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.yellow)
            .help(text)
            .accessibilityLabel(text)
    }

    /// The owning application's icon. A saved route has no live source to take it from.
    private var icon: NSImage {
        let url = row.source?.ownerBundleURL
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: row.key.ownerBundleID)
        guard let url else { return NSWorkspace.shared.icon(for: .applicationBundle) }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

private struct GeneralSettings: View {
    @ObservedObject var installer: DriverInstaller

    @State private var launchesAtLogin = false
    @State private var loginError: String?
    @State private var loginNeedsApproval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("Audio capture permission…", action: openAudioCaptureSettings)
                .buttonStyle(.link)
            DriverLine(
                state: installer.state, action: installer.action, error: installer.errorMessage,
                isBusy: installer.isBusy, perform: confirmAndPerform)
            Toggle("Launch at login", isOn: Binding(get: { launchesAtLogin }, set: setLaunchAtLogin))
                .toggleStyle(.checkbox)
                .help(loginError ?? (loginNeedsApproval ? "Approve in System Settings → Login Items" : ""))
        }
        // The login item can also be changed in System Settings.
        .onAppear(perform: readLoginStatus)
    }

    /// Asks from the button's own action, not from a task: a modal alert inside a main actor
    /// job would hold up everything else queued for the main thread.
    private func confirmAndPerform(_ action: DriverAction) {
        guard confirmInterruption(for: action) else { return }
        Task {
            // A failure is kept in `installer.errorMessage`, which the driver line shows.
            switch action {
            case .install, .update: try? await installer.install()
            case .remove: try? await installer.uninstall()
            }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        readLoginStatus()
    }

    private func readLoginStatus() {
        let status = SMAppService.mainApp.status
        launchesAtLogin = status == .enabled
        loginNeedsApproval = status == .requiresApproval
    }
}

/// The driver's status and the one thing that can be done about it.
struct DriverLine: View {
    let state: DriverState
    let action: DriverAction?
    let error: String?
    let isBusy: Bool
    let perform: (DriverAction) -> Void

    var body: some View {
        HStack {
            Text(status)
                .lineLimit(1)
                .help(error ?? "")
            Spacer()
            if let action {
                Button(action.title) { perform(action) }
                    .disabled(isBusy)
            }
        }
    }

    private var status: String {
        switch state {
        case .installed: "Driver: installed"
        case .notInstalled: "Driver: not installed"
        case .outdated: "Driver: update available"
        }
    }
}

@MainActor private func confirmInterruption(for action: DriverAction) -> Bool {
    let alert = NSAlert()
    alert.messageText = "\(action.title) the audio driver?"
    alert.informativeText = "Audio in all apps will be interrupted for a moment."
    alert.addButton(withTitle: action.title)
    alert.addButton(withTitle: "Cancel")
    // A menu bar app is not active by itself, and the alert would open behind other windows.
    NSApplication.shared.activate()
    return alert.runModal() == .alertFirstButtonReturn
}

/// System Settings → Privacy & Security → Screen & System Audio Recording.
@MainActor private func openAudioCaptureSettings() {
    let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    if let url = URL(string: pane) {
        NSWorkspace.shared.open(url)
    }
}
