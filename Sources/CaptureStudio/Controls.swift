import AppKit
import CaptureCore
import Carbon

private final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, chord: Int? = nil, family: Int = 0, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: chord.map(String.init) ?? "")
        target = self
        if chord != nil {
            keyEquivalentModifierMask = family == 1 ? [.command, .option, .shift] : [.control, .option, .shift]
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() { handler() }
}

extension CaptureStudio: NSMenuDelegate {
    public func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Screen Capture")
        menu.delegate = self
        menuNeedsUpdate(menu)
        return menu
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items = menuItems()
    }

    private func menuItems() -> [NSMenuItem] {
        let family = self.family
        var items: [NSMenuItem] = [ActionItem("Screenshot", chord: registeredChord(4), family: family) { [weak self] in self?.capture(.shot) }]
        if recorder.isRecording {
            items += [
                ActionItem(recorder.phase == .paused ? "Resume" : "Pause") { [weak self] in
                    self?.recorder.pauseOrResume()
                },
                ActionItem("Stop Recording", chord: registeredChord(5), family: family) { [weak self] in self?.stop() },
            ]
        } else {
            items += [
                ActionItem("Record Region", chord: registeredChord(5), family: family) { [weak self] in self?.capture(.record) },
                ActionItem("Recording Options…") { [weak self] in self?.recordingSetup() },
                ActionItem("Window, App or Display", chord: registeredChord(6), family: family) { [weak self] in self?.systemPicker() },
            ]
        }
        items += [
            ActionItem("Copy Text", chord: registeredChord(7), family: family) { [weak self] in self?.capture(.text) },
            ActionItem("Repeat Region", chord: registeredChord(8), family: family) { [weak self] in
                self?.capture(.shot, repeatLast: true)
            },
            ActionItem(draw == nil ? "Draw on Screen" : "Stop Drawing") { [weak self] in self?.toggleDraw() },
            .separator(),
            ActionItem("Director…") { [weak self] in self?.presentDirector() },
            ActionItem("Shrink Files…") { [weak self] in self?.pickFiles() },
            ActionItem(library.jobs > 0 ? "Recent (\(library.jobs) active)" : "Recent") { [weak self] in
                self?.history()
            },
            ActionItem("Activity") { [weak self] in self?.history(activity: true) },
        ]
        if !pins.isEmpty { items.append(ActionItem("Show or Hide Pins") { [weak self] in self?.togglePins() }) }
        let sizes = NSMenu(title: "Output Size")
        for preset in Preset.all {
            let item = ActionItem("\(preset.id.capitalized) · \(preset.maxLongSide) px · \(preset.fps) fps") {
                Preset.current = preset
            }
            item.state = preset == .current ? .on : .off
            sizes.addItem(item)
        }
        let size = NSMenuItem(title: "Output Size", action: nil, keyEquivalent: "")
        size.submenu = sizes
        items += [.separator(), size]
        return items
    }
}
