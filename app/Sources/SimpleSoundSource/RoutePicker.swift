import SSSCore
import SwiftUI

/// One choice of the destination picker: a place the audio of a source can go.
struct RouteEntry: Identifiable, Equatable {
    /// The route that sends the audio there and nowhere else.
    let route: Route
    let title: String

    var id: String { Self.id(for: route) }

    /// Identifies the destination of a route, whether or not the source also
    /// keeps playing on its normal output.
    static func id(for route: Route) -> String {
        switch destinationOnly(route) {
        case .normal: "normal"
        case .off: "off"
        case .recordOnly, .recordAndSpeakers: "virtual"
        case .device(let uid), .deviceAndSpeakers(let uid): "device:\(uid)"
        }
    }
}

/// The same destination without the copy on the normal output.
func destinationOnly(_ route: Route) -> Route {
    switch route {
    case .recordAndSpeakers: .recordOnly
    case .deviceAndSpeakers(let uid): .device(uid: uid)
    default: route
    }
}

/// True when the source also keeps playing on its normal output.
func alsoPlaysOnSystemOutput(_ route: Route) -> Bool {
    switch route {
    case .recordAndSpeakers, .deviceAndSpeakers: true
    default: false
    }
}

/// True when the route sends the audio to a device, so a copy on the normal
/// output is a meaningful choice.
func canAlsoPlayOnSystemOutput(_ route: Route) -> Bool {
    switch route {
    case .normal, .off: false
    default: true
    }
}

/// The route to `destination` with or without the copy on the normal output.
func route(to destination: Route, alsoOnSystemOutput: Bool) -> Route {
    switch destinationOnly(destination) {
    case .recordOnly: alsoOnSystemOutput ? .recordAndSpeakers : .recordOnly
    case .device(let uid): alsoOnSystemOutput ? .deviceAndSpeakers(uid: uid) : .device(uid: uid)
    case let other: other
    }
}

/// Every destination: the normal output, nowhere, the virtual device, then
/// every real output device. A route to a device that is not listed gets an
/// entry of its own, so the picker can still show it.
func routeEntries(devices: [(uid: String, name: String)], current: Route) -> [RouteEntry] {
    var entries = [
        RouteEntry(route: .normal, title: "System output"),
        RouteEntry(route: .off, title: "Muted"),
        RouteEntry(route: .recordOnly, title: "SimpleSoundSource"),
    ]
    entries += devices
        .filter { $0.uid != virtualDeviceUID }
        .map { RouteEntry(route: .device(uid: $0.uid), title: $0.name) }
    let destination = destinationOnly(current)
    if !entries.contains(where: { $0.route == destination }) {
        entries.append(RouteEntry(route: destination, title: "Unavailable device"))
    }
    return entries
}

struct RoutePicker: View {
    let entries: [RouteEntry]
    let route: Route
    let select: (Route) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Toggle(isOn: alsoOnSystemOutput) {
                Image(systemName: "speaker.wave.2.fill")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Also play on system output")
            .accessibilityLabel("Also play on system output")
            .opacity(canAlsoPlayOnSystemOutput(route) ? 1 : 0)
            .disabled(!canAlsoPlayOnSystemOutput(route))
            Picker("Destination", selection: selection) {
                ForEach(entries.prefix(2)) { entry in
                    Text(entry.title).tag(entry.id)
                }
                Divider()
                ForEach(entries.dropFirst(2)) { entry in
                    Text(entry.title).tag(entry.id)
                }
            }
            .labelsHidden()
        }
    }

    private var selection: Binding<String> {
        Binding(
            get: { RouteEntry.id(for: route) },
            set: { id in
                if let entry = entries.first(where: { $0.id == id }) {
                    select(SimpleSoundSource.route(
                        to: entry.route, alsoOnSystemOutput: alsoPlaysOnSystemOutput(route)))
                }
            }
        )
    }

    private var alsoOnSystemOutput: Binding<Bool> {
        Binding(
            get: { alsoPlaysOnSystemOutput(route) },
            set: { select(SimpleSoundSource.route(to: route, alsoOnSystemOutput: $0)) }
        )
    }
}
