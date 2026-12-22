import SSSCore
import Testing

@Test func routeMapsToTapPlan() {
    let outs: Set = [virtualDeviceUID, "usb"]
    #expect(tapPlan(for: .normal, availableOutputUIDs: outs) == (.none, false))
    #expect(tapPlan(for: .off, availableOutputUIDs: outs) == (.tap(muted: true, destinationUID: nil), false))
    #expect(tapPlan(for: .recordOnly, availableOutputUIDs: outs) == (.tap(muted: true, destinationUID: virtualDeviceUID), false))
    #expect(tapPlan(for: .recordAndSpeakers, availableOutputUIDs: outs) == (.tap(muted: false, destinationUID: virtualDeviceUID), false))
    #expect(tapPlan(for: .device(uid: "usb"), availableOutputUIDs: outs) == (.tap(muted: true, destinationUID: "usb"), false))
}

@Test func missingDestinationDegradesToNormal() {
    #expect(tapPlan(for: .recordOnly, availableOutputUIDs: ["usb"]) == (.none, true))
    #expect(tapPlan(for: .device(uid: "gone"), availableOutputUIDs: [virtualDeviceUID]) == (.none, true))
    #expect(tapPlan(for: .off, availableOutputUIDs: []) == (.tap(muted: true, destinationUID: nil), false))
}

@Test func deviceAndSpeakersTapsWithoutMuting() {
    let result = tapPlan(for: .deviceAndSpeakers(uid: "usb"), availableOutputUIDs: ["usb"])
    #expect(result.plan == .tap(muted: false, destinationUID: "usb"))
    #expect(!result.degraded)
}
