import Foundation
import SSSAudio
import SSSCore

/// Debug entry points run from a terminal.
@MainActor enum CommandLineTool {
    private static let usage = """
        Usage: SimpleSoundSource --list
               SimpleSoundSource --route <pid> <off|record|both|normal|device:UID> [--seconds N]
               SimpleSoundSource --driver-state
          --list   print the audio processes and output devices, then exit
          --route  route one process, without saving it, until Ctrl-C or for N seconds
          --driver-state  print whether the driver is installed, then exit
        """

    /// Returns the exit status.
    static func run(_ arguments: [String]) -> Int32 {
        switch arguments {
        case ["--list"]:
            list()
            return 0
        case ["--driver-state"]:
            print(DriverInstaller.currentState())
            return 0
        default:
            if let request = parseRoute(arguments) {
                return route(pid: request.pid, to: request.route, seconds: request.seconds)
            }
            print(usage)
            return 2
        }
    }

    private static func list() {
        print("Sources (id, pid, playing, owner, detail):")
        for source in ProcessMonitor().sources {
            let playing = source.isPlaying ? "playing" : "silent"
            print("\(source.id)\t\(source.pid)\t\(playing)\t\(source.ownerName)\t\(source.detailLabel ?? "-")")
        }
        print("Outputs (uid, name):")
        for device in OutputDevices().devices {
            print("\(device.uid)\t\(device.name)")
        }
    }

    private static func parseRoute(_ arguments: [String]) -> (pid: Int32, route: Route, seconds: Int?)? {
        guard arguments.count == 3 || arguments.count == 5, arguments[0] == "--route",
            let pid = Int32(arguments[1]), let route = parseRouteName(arguments[2])
        else { return nil }
        guard arguments.count == 5 else { return (pid, route, nil) }
        guard arguments[3] == "--seconds", let seconds = Int(arguments[4]), seconds > 0 else { return nil }
        return (pid, route, seconds)
    }

    private static func parseRouteName(_ name: String) -> Route? {
        let devicePrefix = "device:"
        switch name {
        case "normal": return .normal
        case "off": return .off
        case "record": return .recordOnly
        case "both": return .recordAndSpeakers
        case _ where name.hasPrefix(devicePrefix) && name.count > devicePrefix.count:
            return .device(uid: String(name.dropFirst(devicePrefix.count)))
        default: return nil
        }
    }

    private static func route(pid: Int32, to route: Route, seconds: Int?) -> Int32 {
        let monitor = ProcessMonitor()
        let outputs = OutputDevices()
        guard let source = monitor.sources.first(where: { $0.pid == pid }) else {
            print("PID \(pid) is not an audio process, see --list")
            return 1
        }

        // Ctrl-C ends the run loop below instead of the process.
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler { CFRunLoopStop(CFRunLoopGetMain()) }
        interrupt.resume()

        let processRoute = ProcessRoute(pid: pid, route: route, monitor: monitor, outputs: outputs)
        if let error = processRoute.error {
            print("Cannot route \(source.ownerName) (\(pid)): \(error)")
            return 1
        }
        if tapPlan(for: route, availableOutputUIDs: outputs.uids).degraded {
            print("The destination is not available: \(source.ownerName) (\(pid)) plays as usual until it is")
        } else {
            print("Routing \(source.ownerName) (\(pid)): \(route)")
        }
        fflush(nil)

        if let seconds {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) {
                CFRunLoopStop(CFRunLoopGetMain())
            }
        }
        CFRunLoopRun()
        processRoute.stop()
        print("Stopped")
        return 0
    }
}
