import AppKit
import SSSAudio
import SSSCore
import SwiftUI
import Testing

@testable import SimpleSoundSource

/// The width of the list inside its padding.
private let listWidth: CGFloat = 416

@MainActor private func size(of view: some View) -> CGSize {
    let host = NSHostingView(rootView: view.frame(width: listWidth))
    host.layoutSubtreeIfNeeded()
    return host.fittingSize
}

private func row(named name: String) -> Row {
    let source = AudioSource(
        id: 1, pid: 1, key: SourceKey(ownerBundleID: "com.example.app", detail: nil),
        ownerName: name, ownerBundleURL: nil, detailLabel: nil, isPlaying: true)
    return visibleRows(sources: [source], saved: [:], savedNames: [:], availableOutputUIDs: [])[0]
}

@MainActor private func sourceRow(named name: String, error: TapError?) -> SourceRow {
    SourceRow(
        row: row(named: name), error: error,
        entries: routeEntries(devices: [], current: .normal), select: { _ in })
}

@MainActor private func list(of count: Int) -> some View {
    HeightCap(maximum: 400) {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { _ in Color.clear.frame(height: 30) }
            }
        }
    }
}

@Test @MainActor func permissionNoticeGoesOnASecondLine() {
    let normal = size(of: sourceRow(named: "Google Chrome — Profile 1", error: nil))
    let denied = size(of: sourceRow(named: "Google Chrome — Profile 1", error: .permissionDenied))
    let long = size(of: sourceRow(named: String(repeating: "Long name ", count: 20), error: nil))
    #expect(denied.height >= normal.height * 1.5)
    #expect(long.height == normal.height)
}

@Test @MainActor func driverLineFitsTheListInEveryState() {
    let cases: [(DriverState, DriverAction?)] = [
        (.installed, .remove), (.notInstalled, .install), (.outdated, .update),
        (.installed, nil), (.notInstalled, nil),
    ]
    for (state, action) in cases {
        let line = DriverLine(state: state, action: action, error: nil, isBusy: false, perform: { _ in })
        // At its ideal width, so that a line too long to fit is not hidden by truncation.
        let ideal = NSHostingView(rootView: line.fixedSize()).fittingSize
        #expect(ideal.width > 0 && ideal.width <= listWidth, "\(state) \(String(describing: action))")
        #expect(size(of: line).height == ideal.height)
    }
}

@Test @MainActor func listIsAsTallAsItsRowsUpToTheMaximum() {
    let short = size(of: list(of: 2))
    let long = size(of: list(of: 40))
    #expect(short.height == 60)
    #expect(long.height == 400)
}
