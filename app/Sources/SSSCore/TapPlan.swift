/// What has to be done with a process to give it its route.
public enum TapPlan: Equatable, Sendable {
    /// Do not touch the process.
    case none
    /// Tap the process. A nil destination discards the audio.
    case tap(muted: Bool, destinationUID: String?)
}

/// Turns a route into a tap plan. When the destination is not available the
/// source is left alone and `degraded` is true.
public func tapPlan(for route: Route, availableOutputUIDs: Set<String>)
    -> (plan: TapPlan, degraded: Bool)
{
    let muted: Bool
    let destinationUID: String
    switch route {
    case .normal:
        return (.none, false)
    case .off:
        return (.tap(muted: true, destinationUID: nil), false)
    case .recordOnly:
        (muted, destinationUID) = (true, virtualDeviceUID)
    case .recordAndSpeakers:
        (muted, destinationUID) = (false, virtualDeviceUID)
    case .device(let uid):
        (muted, destinationUID) = (true, uid)
    case .deviceAndSpeakers(let uid):
        (muted, destinationUID) = (false, uid)
    }
    guard availableOutputUIDs.contains(destinationUID) else {
        return (.none, true)
    }
    return (.tap(muted: muted, destinationUID: destinationUID), false)
}
