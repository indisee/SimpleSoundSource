import AppKit
import Darwin
import SSSCore

/// The command line of a process, or nil when it cannot be read.
func processArguments(pid: Int32) -> [String]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0 else { return nil }
    return parseProcessArguments(Array(buffer.prefix(size)))
}

/// Parses a `KERN_PROCARGS2` buffer: argc, the executable path, NUL padding,
/// then argc NUL-terminated arguments followed by the environment.
func parseProcessArguments(_ buffer: [UInt8]) -> [String]? {
    let header = MemoryLayout<Int32>.size
    guard buffer.count >= header else { return nil }
    let count = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
    guard count >= 0 else { return nil }

    var index = header
    while index < buffer.count, buffer[index] != 0 { index += 1 }
    while index < buffer.count, buffer[index] == 0 { index += 1 }

    var arguments: [String] = []
    while arguments.count < count {
        guard index < buffer.count, let end = buffer[index...].firstIndex(of: 0) else { return nil }
        arguments.append(String(decoding: buffer[index..<end], as: UTF8.self))
        index = end + 1
    }
    return arguments
}

/// The path up to and including its first `.app` component.
func outermostApplicationPath(in path: String) -> String? {
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    guard let index = components.firstIndex(where: { $0.count > 4 && $0.lowercased().hasSuffix(".app") })
    else { return nil }
    return components[...index].joined(separator: "/")
}

/// What tells a source apart from others of the same application: a labeling
/// rule's value, else the bundle id of a helper process, else the executable
/// name of a process that has no bundle id and is not the application itself,
/// such as a command-line tool started from a terminal.
func instanceIdentity(
    processBundleID: String?,
    ownerBundleID: String,
    processName: String?,
    executableName: String?,
    isOwnerProcess: Bool,
    arguments: [String],
    rules: [InstanceLabelRule]
) -> (detail: String?, label: String?, namesInstance: Bool) {
    let bundleID = processBundleID ?? ownerBundleID
    if let rule = instanceDetail(bundleID: bundleID, arguments: arguments, rules: rules) {
        return (rule.value, rule.label, true)
    }
    if let processBundleID {
        return processBundleID == ownerBundleID ? (nil, nil, false) : (processBundleID, processName, false)
    }
    return isOwnerProcess ? (nil, nil, false) : (executableName, executableName, false)
}

func executablePath(pid: Int32) -> String? {
    var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
    let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    guard length > 0 else { return nil }
    return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
}

private typealias ResponsiblePIDFunction = @convention(c) (pid_t) -> pid_t

/// A private libSystem function, so it is looked up at run time and may be absent.
private let responsiblePIDFunction: ResponsiblePIDFunction? = {
    // RTLD_DEFAULT is not imported into Swift.
    let defaultHandle = UnsafeMutableRawPointer(bitPattern: -2)
    guard let symbol = dlsym(defaultHandle, "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(symbol, to: ResponsiblePIDFunction.self)
}()

/// The application bundle that contains the executable of a process.
private func enclosingApplication(pid: Int32) -> (bundleID: String, name: String, url: URL)? {
    guard let path = executablePath(pid: pid), let appPath = outermostApplicationPath(in: path) else { return nil }
    let url = URL(fileURLWithPath: appPath, isDirectory: true)
    guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier else { return nil }
    // The running application has the localized name, if it is this bundle.
    let running = NSRunningApplication(processIdentifier: pid)
    let runningName = running?.bundleURL?.standardizedFileURL.path == url.standardizedFileURL.path
        ? running?.localizedName : nil
    let name = runningName
        ?? bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
        ?? url.deletingPathExtension().lastPathComponent
    return (bundleID, name, url)
}

/// The application the system holds responsible for a process, if it is another one.
private func responsibleApplication(pid: Int32) -> (bundleID: String, name: String, url: URL)? {
    guard let responsible = responsiblePIDFunction?(pid), responsible > 0, responsible != pid else { return nil }
    return enclosingApplication(pid: responsible)
}

/// The application a process plays sound for.
func owningApplication(pid: Int32) -> (bundleID: String, name: String, url: URL)? {
    owningApplication(pid: pid, processBundleID: nil)
}

/// Which application a process belongs to. Its own application bundle wins:
/// a program started from another one (a terminal, a launcher, an editor) is
/// still itself. Only a process outside any application bundle, such as a
/// system helper or a command-line tool, belongs to the application
/// responsible for it.
func preferredOwner<Application>(own: Application?, responsible: @autoclosure () -> Application?) -> Application? {
    own ?? responsible()
}

/// `processBundleID` names a process that has no application bundle.
func owningApplication(pid: Int32, processBundleID: String?) -> (bundleID: String, name: String, url: URL)? {
    let application = preferredOwner(
        own: enclosingApplication(pid: pid),
        responsible: responsibleApplication(pid: pid))
    if let application {
        return application
    }
    let running = NSRunningApplication(processIdentifier: pid)
    if let running, let url = running.bundleURL, let bundleID = running.bundleIdentifier {
        return (bundleID, running.localizedName ?? url.deletingPathExtension().lastPathComponent, url)
    }
    guard let path = executablePath(pid: pid) else { return nil }
    let url = URL(fileURLWithPath: path)
    let name = url.lastPathComponent
    return (processBundleID ?? running?.bundleIdentifier ?? name, name, url)
}
