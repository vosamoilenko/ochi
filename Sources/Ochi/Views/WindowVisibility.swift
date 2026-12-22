import AppKit
import SwiftUI

/// Reports whether any of the window can be seen. SwiftUI keeps an animation timeline running in a window
/// that is covered, minimised or on another Space, and exposes no occlusion state of its own.
struct WindowVisibility: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Probe { Probe(onChange: onChange) }

    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        private let onChange: (Bool) -> Void

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(occlusionChanged),
                name: NSWindow.didChangeOcclusionStateNotification, object: window
            )
        }

        @objc private func occlusionChanged() {
            guard let window else { return }
            onChange(window.occlusionState.contains(.visible))
        }
    }
}
