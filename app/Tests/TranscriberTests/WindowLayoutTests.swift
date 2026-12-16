import AppKit
import SwiftUI
import TranscriberStore
import XCTest
@testable import Transcriber

@MainActor
final class WindowLayoutTests: XCTestCase {
    func testWorkspaceStaysWithinWindowWhenOfferedExcessHeight() throws {
        _ = NSApplication.shared
        try XCTSkipIf(NSScreen.screens.isEmpty, "A window server is required")
        let suite = "Notero.LayoutTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.hasSeenWelcome = true
        let store = try StoreContainer.ephemeral()
        let state = AppState(container: store, settings: settings)
        defer {
            state.pump?.cancel()
            state.pump = nil
        }
        let meeting = try RecordingStore.create(kind: .meeting, title: "Review", in: store.mainContext)
        meeting.status = .completed
        state.route = .recording(meeting.id)

        // A taller proposal used to center the entire split view outside
        // the window. Exercise the real split view and the inspector binding.
        let root = ContentView().environment(state).modelContainer(store)
            .frame(minHeight: 1_600)
            .frame(minHeight: 0, maxHeight: .infinity)
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 720),
                              styleMask: [.titled, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.toolbar = NSToolbar(identifier: "test")
        window.contentViewController = host
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentViewController = nil
        }

        for (width, height) in [(1180, 720), (900, 540), (1180, 600)] {
            window.setContentSize(NSSize(width: width, height: height))
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                host.view.layoutSubtreeIfNeeded()
                if state.contentWidth == window.contentLayoutRect.width,
                   let split = firstSplit(in: host.view),
                   fits(split, in: window) { break }
                // Let AppKit deliver layout and size changes without suspending
                // the XCTest task while it owns the hosting controller.
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            }
            XCTAssertEqual(state.contentWidth, window.contentLayoutRect.width)
            let split = try XCTUnwrap(firstSplit(in: host.view))
            XCTAssertTrue(fits(split, in: window), "Split view exceeds \(width) × \(height)")
            XCTAssertTrue(settings.inspectorShown(for: .meeting))
        }
    }

    private func firstSplit(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        for child in view.subviews {
            if let split = firstSplit(in: child) { return split }
        }
        return nil
    }

    private func fits(_ split: NSSplitView, in window: NSWindow) -> Bool {
        let rect = split.convert(split.bounds, to: nil)
        return rect.minY >= -1 && rect.maxY <= window.frame.height + 1
            && rect.height >= window.contentLayoutRect.height - 1
    }
}
