import CoreAudio
import Foundation

let systemObjectID = AudioObjectID(kAudioObjectSystemObject)

func propertyAddress(
    _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

/// Property reads. Every one returns nil on failure: objects can vanish at any time.
extension AudioObjectID {
    func dataSize(of selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = propertyAddress(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size) == noErr else { return nil }
        return size
    }

    /// A fixed-size plain value such as a number.
    func value<T: BitwiseCopyable>(of selector: AudioObjectPropertySelector, initial: T) -> T? {
        var address = propertyAddress(selector)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { bytes in
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, bytes.baseAddress!)
        }
        guard status == noErr, size == UInt32(MemoryLayout<T>.size) else { return nil }
        return value
    }

    func objectIDs(of selector: AudioObjectPropertySelector) -> [AudioObjectID]? {
        guard var size = dataSize(of: selector) else { return nil }
        let stride = MemoryLayout<AudioObjectID>.stride
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        if ids.isEmpty { return [] }
        var address = propertyAddress(selector)
        let status = ids.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, bytes.baseAddress!)
        }
        guard status == noErr else { return nil }
        // The list may have shrunk since its size was read.
        return Array(ids.prefix(Int(size) / stride))
    }

    /// A Core Foundation object that the caller owns, such as a string.
    func object<T: AnyObject>(of selector: AudioObjectPropertySelector, as type: T.Type) -> T? {
        var address = propertyAddress(selector)
        var value: Unmanaged<AnyObject>?
        var size = UInt32(MemoryLayout<Unmanaged<AnyObject>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, pointer)
        }
        guard status == noErr else { return nil }
        return value?.takeRetainedValue() as? T
    }

    func string(of selector: AudioObjectPropertySelector) -> String? {
        object(of: selector, as: NSString.self) as String?
    }
}

/// Called by CoreAudio on a thread of its own; the client data is a listener's token.
private let forwardNotification: AudioObjectPropertyListenerProc = { _, _, _, clientData in
    let token = Int(bitPattern: clientData)
    DispatchQueue.main.async {
        MainActor.assumeIsolated { PropertyListener.notify(token) }
    }
    return noErr
}

/// Calls `handler` on the main actor when a property changes, for as long as this object lives.
///
/// This is the C function listener API: a block passed from Swift gets a new
/// identity on every call, so `AudioObjectRemovePropertyListenerBlock` reports
/// success and leaves the listener installed.
@MainActor final class PropertyListener {
    private static var handlers: [Int: @MainActor () -> Void] = [:]
    private static var lastToken = 0

    private let objectID: AudioObjectID
    private var address: AudioObjectPropertyAddress
    /// A number rather than a pointer, so a late notification cannot reach freed memory.
    private let token: Int

    init?(
        _ objectID: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        handler: @escaping @MainActor () -> Void
    ) {
        Self.lastToken += 1
        token = Self.lastToken
        self.objectID = objectID
        address = propertyAddress(selector, scope: scope)
        let status = AudioObjectAddPropertyListener(
            objectID, &address, forwardNotification, UnsafeMutableRawPointer(bitPattern: token))
        guard status == noErr else { return nil }
        Self.handlers[token] = handler
    }

    fileprivate static func notify(_ token: Int) {
        handlers[token]?()
    }

    isolated deinit {
        Self.handlers[token] = nil
        // Fails harmlessly when the object no longer exists.
        AudioObjectRemovePropertyListener(
            objectID, &address, forwardNotification, UnsafeMutableRawPointer(bitPattern: token))
    }
}
