import AppKit
import SwiftUI

/// Measure the window independently of the split view. Its columns can
/// overflow together, so measuring a column would report the overflow too.
struct WindowSizeReader: NSViewRepresentable {
    var onChange: (CGSize) -> Void

    func makeNSView(context: Context) -> Tracker {
        let tracker = Tracker()
        tracker.onChange = onChange
        return tracker
    }

    func updateNSView(_ view: Tracker, context: Context) {
        view.onChange = onChange
    }

    final class Tracker: NSView {
        var onChange: ((CGSize) -> Void)?
        private var lastSize: CGSize?

        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Toolbar and full-screen changes can alter the usable height
            // without resizing the window. Read the latest size after layout.
            observation = window?.observe(\.contentLayoutRect, options: [.initial, .new]) {
                [weak self] _, _ in
                Task { @MainActor [weak self] in self?.report() }
            }
        }

        private func report() {
            guard let window else { return }
            let size = window.contentLayoutRect.size
            guard size.width > 0, size.height > 0, size != lastSize else { return }
            lastSize = size
            onChange?(size)
        }
    }
}
