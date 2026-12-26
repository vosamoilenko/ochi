import AppKit
import CoreImage
import ScreenCaptureKit
import CaptureCore

enum Intent: String {
    case shot = "Screenshot"
    case text = "Copy Text"
    case record = "Record"
    case demo = "Demo"
}

/// A screen region in display-local points with a top-left origin, as ScreenCaptureKit's `sourceRect` expects.
struct Region {
    let screen: NSScreen
    let rect: CGRect
    var target: SCWindow? = nil

    static func last(on screen: NSScreen) -> Region? {
        let id = Region(screen: screen, rect: .zero).displayID
        guard let saved = UserDefaults.standard.stringArray(forKey: CaptureKey.lastRegion(id)), saved.count == 2,
            NSRectFromString(saved[0]) == screen.frame
        else { return nil }
        return Region(screen: screen, rect: NSRectFromString(saved[1]))
    }

    var displayID: CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            ?? CGMainDisplayID()
    }
}

/// Dims every screen; drag to select a region, click without dragging for the whole screen, Escape or right-click cancels.
@MainActor
final class RegionPicker {
    private var windows: [NSWindow] = []
    private var completion: ((Region?) -> Void)?
    private var keyMonitor: Any?
    private var cursorPushed = false

    var isPicking: Bool { !windows.isEmpty }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    func pick(_ intent: Intent = .shot, _ completion: @escaping (Region?) -> Void) {
        // Cancel any previous in-flight picker so overlay windows and cursor stacks never leak.
        if isPicking {
            cancel()
        }

        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            completion(nil)
            return
        }

        self.completion = completion
        windows = screens.map { screen in
            let window = KeyWindow(
                contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.ignoresMouseEvents = false
            window.sharingType = .none
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.contentView = SelectionView(screen: screen, intent: intent) { [weak self] region in
                self?.finish(region)
            }
            window.acceptsMouseMovedEvents = true
            window.makeKeyAndOrderFront(nil)
            return window
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            if event.keyCode == 53 {  // Escape
                self?.cancel()
                return nil
            }
            guard
                let view = self?.windows.first(where: { $0.frame.contains(NSEvent.mouseLocation) })?.contentView
                    as? SelectionView
            else { return event }
            return view.handle(event) ? nil : event
        }

        NSApp.activate(ignoringOtherApps: true)
        NSCursor.crosshair.push()
        cursorPushed = true
    }

    func cancel() {
        finish(nil)
    }

    private func finish(_ region: Region?) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
        if let region, region.target == nil {
            UserDefaults.standard.set(
                [NSStringFromRect(region.screen.frame), NSStringFromRect(region.rect)],
                forKey: CaptureKey.lastRegion(region.displayID))
        }
        windows.forEach { $0.orderOut(nil) }
        windows = []
        let done = completion
        completion = nil
        done?(region)
    }
}

private final class KeyWindow: NSWindow, StudioOwned {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class SelectionView: NSView {
    let screen: NSScreen
    let intent: Intent
    let done: (Region?) -> Void
    var rect: CGRect = .zero {
        didSet {
            needsDisplay = true
            updateSweep()
        }
    }
    private let shine = CAGradientLayer()
    private let border = CAShapeLayer()
    private var hasSwept = false

    private func updateSweep() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        shine.frame = rect.insetBy(dx: -2, dy: -2)
        border.frame = shine.bounds
        border.path = CGPath(rect: shine.bounds.insetBy(dx: 1, dy: 1), transform: nil)
        guard !hasSwept, rect.width > 8, rect.height > 8 else { return }
        hasSwept = true
        border.strokeColor = NSColor.white.cgColor
        border.fillColor = nil
        border.lineWidth = 2
        shine.mask = border
        shine.startPoint = CGPoint(x: 0, y: 0.35)
        shine.endPoint = CGPoint(x: 1, y: 0.65)
        shine.colors = [NSColor.clear.cgColor, NSColor.white.cgColor, NSColor.clear.cgColor]
        shine.locations = [1, 1.15, 1.35]
        layer.addSublayer(shine)
        let sweep = CABasicAnimation(keyPath: "locations")
        sweep.fromValue = [-0.4, -0.2, 0]
        sweep.toValue = shine.locations
        sweep.duration = 0.6
        sweep.timingFunction = CAMediaTimingFunction(name: .easeOut)
        shine.add(sweep, forKey: "sweep")
    }
    private var anchor: CGPoint?
    private var last = CGPoint.zero
    private var moving = false
    private var windowMode = false
    private var target: SCWindow?
    private var candidates: [SCWindow] = []
    private var soft: CGImage?
    private var live: Bool { intent == .record || intent == .demo }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(screen: NSScreen, intent: Intent, done: @escaping (Region?) -> Void) {
        self.screen = screen
        self.intent = intent
        self.done = done
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
        wantsLayer = true
        if !live { Task { [weak self] in await self?.prepare() } }
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let blurContext = CIContext()

    // Retain the pill font and attributes once for the process lifetime. On macOS 27,
    // repeated uncached `NSFont.monospacedSystemFont(ofSize:weight:)` calls across draw
    // frames race with CoreText's background typeface cleanup and transiently return nil
    // despite the nonnull ObjC header, crashing `NSString.size(withAttributes:)`.
    static let pillAttributes: [NSAttributedString.Key: Any] = [
        .font: makePillFont(),
        .foregroundColor: NSColor.white,
    ]

    private static func makePillFont() -> NSFont {
        if let descriptor = NSFont.systemFont(ofSize: 12, weight: .medium).fontDescriptor.withDesign(.monospaced) {
            for _ in 0..<8 {
                if let font = NSFont(descriptor: descriptor, size: 12) {
                    return font
                }
            }
        }
        return NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    }
    private func prepare() async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
            window?.isVisible == true
        else { return }
        let studio = Exclusion.windowIDs
        candidates = content.windows.filter {
            $0.windowLayer == 0 && !studio.contains($0.windowID) && $0.frame.width > 4
        }
        if windowMode { hover() }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            let display = content.displays.first(where: {
                $0.displayID == Region(screen: screen, rect: .zero).displayID
            })
        else { return }
        let filter = Exclusion.filter(display: display, in: content)
        let config = SCStreamConfiguration()
        config.width = Int(bounds.width / 2)
        config.height = Int(bounds.height / 2)
        config.showsCursor = false
        guard let snap = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
            window != nil
        else { return }
        let context = Self.blurContext
        soft = await Task.detached {
            let input = CIImage(cgImage: snap)
            let output = input.clampedToExtent().applyingGaussianBlur(sigma: 3)
            return context.createCGImage(output, from: input.extent)
        }.value
        needsDisplay = true
    }

    private func hover() {
        let origin = CGDisplayBounds(Region(screen: screen, rect: .zero).displayID).origin
        let p = convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        target = candidates.first { $0.frame.contains(CGPoint(x: origin.x + p.x, y: origin.y + p.y)) }
        rect = target?.frame.offsetBy(dx: -origin.x, dy: -origin.y) ?? .zero
    }

    override func mouseMoved(with event: NSEvent) { if windowMode { hover() } }
    override func rightMouseDown(with event: NSEvent) { done(nil) }
    override func mouseDown(with event: NSEvent) {
        if windowMode {
            hover()
            return
        }
        last = convert(event.locationInWindow, from: nil)
        anchor = last
        rect = CGRect(origin: last, size: .zero)
    }

    private func shift(_ dx: CGFloat, _ dy: CGFloat) {
        rect.origin = CGPoint(
            x: min(max(0, rect.minX + dx), bounds.width - rect.width),
            y: min(max(0, rect.minY + dy), bounds.height - rect.height))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let a = anchor else { return }
        let p = convert(event.locationInWindow, from: nil)
        if moving {
            let old = rect.origin
            shift(p.x - last.x, p.y - last.y)
            anchor = CGPoint(x: a.x + rect.minX - old.x, y: a.y + rect.minY - old.y)
        } else {
            rect = CGRect(x: min(a.x, p.x), y: min(a.y, p.y), width: abs(a.x - p.x), height: abs(a.y - p.y))
                .intersection(bounds)
        }
        last = p
    }

    override func mouseUp(with event: NSEvent) {
        guard !windowMode || target != nil else { return }
        if rect.width < 4 || rect.height < 4 { rect = bounds }
        done(Region(screen: screen, rect: rect, target: target))
    }

    func handle(_ event: NSEvent) -> Bool {
        if event.keyCode == 49 {
            if anchor != nil {
                moving = event.type == .keyDown
            } else if !live, event.type == .keyDown, !event.isARepeat {
                windowMode.toggle()
                if windowMode {
                    hover()
                } else {
                    target = nil
                    rect = .zero
                }
            }
            return true
        }
        guard event.type == .keyDown, !windowMode else { return false }
        if event.keyCode == 36 && !rect.isEmpty {
            mouseUp(with: event)
            return true
        }
        let step: CGFloat = (event.modifierFlags.contains(.shift) ? 10 : 1) / screen.backingScaleFactor
        if (123...126).contains(event.keyCode) {
            if rect.isEmpty {
                rect = Region.last(on: screen)?.rect ?? bounds.insetBy(dx: bounds.width / 4, dy: bounds.height / 4)
            }
            let dx: CGFloat = event.keyCode == 123 ? -step : (event.keyCode == 124 ? step : 0)
            let dy: CGFloat = event.keyCode == 126 ? -step : (event.keyCode == 125 ? step : 0)
            if event.modifierFlags.contains(.command) {
                rect.size = CGSize(
                    width: min(bounds.width - rect.minX, max(4, rect.width + dx)),
                    height: min(bounds.height - rect.minY, max(4, rect.height + dy)))
            } else {
                shift(dx, dy)
            }
            return true
        }
        return false
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        NSGraphicsContext.saveGraphicsState()
        let outside = NSBezierPath(rect: bounds)
        if !rect.isEmpty { outside.appendRect(rect) }
        outside.windingRule = .evenOdd
        outside.addClip()
        if let soft {
            NSImage(cgImage: soft, size: bounds.size).draw(
                in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        }
        NSColor.black.withAlphaComponent(live ? 0.39 : 0.29).setFill()
        bounds.fill()
        if !rect.isEmpty {
            let rim = NSBezierPath(rect: rect.insetBy(dx: -1, dy: -1))
            rim.lineWidth = 2
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.systemPurple.withAlphaComponent(0.94)
            shadow.shadowBlurRadius = 13
            shadow.shadowOffset = .zero
            shadow.set()
            NSColor.white.setStroke()
            rim.stroke()
            NSBezierPath(rect: bounds).addClip()
            let edge = NSBezierPath(rect: rect.insetBy(dx: -2, dy: -2))
            edge.addClip()
            NSGradient(colors: [.systemTeal, .white, .systemPurple, .systemPink, .systemOrange])?.draw(
                in: rect.insetBy(dx: -2, dy: -2), angle: 25)
        }
        NSGraphicsContext.restoreGraphicsState()
        if rect.width > 36 && rect.height > 36 {
            NSColor.white.setStroke()
            for x in [rect.minX - 1, rect.maxX + 1] {
                for y in [rect.minY - 1, rect.maxY + 1] {
                    let grip = NSBezierPath()
                    grip.lineCapStyle = .round
                    grip.lineJoinStyle = .round
                    grip.lineWidth = 2.5
                    grip.move(to: CGPoint(x: x + (x < rect.midX ? 9 : -9), y: y))
                    grip.line(to: CGPoint(x: x, y: y))
                    grip.line(to: CGPoint(x: x, y: y + (y < rect.midY ? 9 : -9)))
                    grip.stroke()
                }
            }
        }
        let native = CGSize(
            width: rect.width * screen.backingScaleFactor, height: rect.height * screen.backingScaleFactor)
        let px = intent == .text ? native : Preset.current.fit(native, even: true)
        let hint =
            windowMode ? "Click a window" : (live ? "Drag to record" : "Drag to select   ·   Space for window")
        let title = rect.isEmpty ? intent.rawValue + "    " + hint : "\(Int(px.width)) × \(Int(px.height)) px"
        let attrs = Self.pillAttributes
        let size = (title as NSString).size(withAttributes: attrs)
        let cx = rect.isEmpty ? bounds.midX : rect.midX
        let y =
            rect.isEmpty
            ? bounds.height - 100 : (rect.minY > 42 ? rect.minY - 38 : min(bounds.maxY - 34, rect.maxY + 10))
        let pill = NSRect(
            x: max(5, min(bounds.maxX - size.width - 25, cx - size.width / 2 - 10)), y: y, width: size.width + 20,
            height: size.height + 10)
        NSColor(white: 0.09, alpha: 0.9).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 9, yRadius: 9).fill()
        (title as NSString).draw(at: CGPoint(x: pill.minX + 10, y: pill.minY + 5), withAttributes: attrs)
    }
}
