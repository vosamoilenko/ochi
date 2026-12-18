import AppKit
import ApplicationServices
import Carbon.HIToolbox

actor MenuBarScanner {
    struct Match: Sendable, Equatable {
        let appName: String
    }

    private static let scanBudget = Duration.milliseconds(1500)

    private static let appBudget = Duration.milliseconds(200)

    private static let maxDepth = 8

    func appHolding(_ binding: HotkeyBinding) -> Match? {
        guard AXIsProcessTrusted() else { return nil }

        let clock = ContinuousClock()
        let scanDeadline = clock.now.advanced(by: Self.scanBudget)

        for app in Self.scannableApps() {
            guard clock.now < scanDeadline else { break }
            if let match = Self.scan(app, for: binding, clock: clock, scanDeadline: scanDeadline) {
                return match
            }
        }
        return nil
    }

    // MARK: - The walk

    private nonisolated static func scannableApps() -> [(pid: pid_t, name: String)] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated,
                  let name = app.localizedName, !name.isEmpty
            else { return nil }
            return (app.processIdentifier, name)
        }
    }

    private nonisolated static func scan(
        _ app: (pid: pid_t, name: String),
        for binding: HotkeyBinding,
        clock: ContinuousClock,
        scanDeadline: ContinuousClock.Instant
    ) -> Match? {
        let element = AXUIElementCreateApplication(app.pid)
        // AX reads are synchronous IPC that block up to 6s on a wedged app; this timeout applies to every element derived from the app element.
        AXUIElementSetMessagingTimeout(element, Float(Self.appBudget.seconds))

        let deadline = min(clock.now.advanced(by: Self.appBudget), scanDeadline)
        guard let menuBar = copyElement(element, kAXMenuBarAttribute) else { return nil }
        guard find(binding, under: menuBar, path: [], depth: 0,
                   clock: clock, deadline: deadline) != nil
        else { return nil }
        return Match(appName: app.name)
    }

    private nonisolated static func find(
        _ binding: HotkeyBinding,
        under element: AXUIElement,
        path: [String],
        depth: Int,
        clock: ContinuousClock,
        deadline: ContinuousClock.Instant
    ) -> [String]? {
        guard depth < maxDepth, clock.now < deadline else { return nil }
        guard let children = copy(element, kAXChildrenAttribute) as? [AXUIElement] else {
            return nil
        }

        for child in children {
            guard clock.now < deadline else { return nil }
            guard let role = copy(child, kAXRoleAttribute) as? String,
                  walkableRoles.contains(role)
            else {
                continue
            }

            let title = copy(child, kAXTitleAttribute) as? String ?? ""
            let childPath = title.isEmpty ? path : path + [title]

            if role == kAXMenuItemRole as String, matches(binding, item: child) {
                return childPath.isEmpty ? [title] : childPath
            }
            if let hit = find(binding, under: child, path: childPath, depth: depth + 1,
                              clock: clock, deadline: deadline) {
                return hit
            }
        }
        return nil
    }

    private nonisolated static let walkableRoles: Set<String> = [
        kAXMenuBarRole as String,
        kAXMenuBarItemRole as String,
        kAXMenuRole as String,
        kAXMenuItemRole as String
    ]

    // MARK: - Matching

    private nonisolated static func matches(_ binding: HotkeyBinding, item: AXUIElement) -> Bool {
        guard let rawModifiers = (copy(item, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?
            .intValue,
              let modifiers = carbonModifiers(fromAXMask: rawModifiers),
              modifiers == binding.modifiers
        else { return false }
        return sameKey(as: binding, item: item)
    }

    /// `kAXMenuItemCmdModifiers` is neither an AppKit nor a Carbon mask: bit 0 shift, 1 option, 2 control, 4 fn,
    /// and command is signalled by the absence of bit 3.
    private nonisolated static func carbonModifiers(fromAXMask mask: Int) -> UInt32? {
        guard mask & (1 << 4) == 0 else { return nil }
        var carbon: UInt32 = 0
        if mask & (1 << 0) != 0 { carbon |= UInt32(shiftKey) }
        if mask & (1 << 1) != 0 { carbon |= UInt32(optionKey) }
        if mask & (1 << 2) != 0 { carbon |= UInt32(controlKey) }
        if mask & (1 << 3) == 0 { carbon |= UInt32(cmdKey) }
        return carbon
    }

    private nonisolated static func sameKey(as binding: HotkeyBinding, item: AXUIElement) -> Bool {
        if let keyCode = (copy(item, kAXMenuItemCmdVirtualKeyAttribute) as? NSNumber)?.intValue,
           keyCode >= 0, keyCode < 0xFFFF {
            return UInt32(keyCode) == binding.keyCode
        }
        guard let char = copy(item, kAXMenuItemCmdCharAttribute) as? String, !char.isEmpty else {
            return false
        }
        return char.caseInsensitiveCompare(binding.keyLabel) == .orderedSame
    }

    // MARK: - AX plumbing

    private nonisolated static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value
    }

    private nonisolated static func copyElement(
        _ element: AXUIElement, _ attribute: String
    ) -> AXUIElement? {
        guard let value = copy(element, attribute),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        // `as!` is safe after the type check above; the compiler rejects `as?` to a CoreFoundation type.
        return (value as! AXUIElement)
    }
}

private extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
