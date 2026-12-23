import AppKit
import SwiftUI

/// Native three-dots (`⋯`) action button on a clip tile.
/// Handles mouse-down directly in AppKit without forwarding to `super` so clicking it
/// never propagates to `ClipTile`'s `DragGesture(minimumDistance: 0)` paste action.
struct ClipMoreButton: NSViewRepresentable {
    let clip: Clip
    let model: AppModel
    var onHoverChange: (Bool) -> Void = { _ in }
    var onMenuOpenChange: (Bool) -> Void = { _ in }
    var presentMenu: ((NSMenu, NSView) -> Void)?

    func makeNSView(context: Context) -> ClipMoreButtonView {
        let view = ClipMoreButtonView()
        view.clip = clip
        view.model = model
        view.onHoverChange = onHoverChange
        view.onMenuOpenChange = onMenuOpenChange
        return view
    }

    func updateNSView(_ nsView: ClipMoreButtonView, context: Context) {
        nsView.clip = clip
        nsView.model = model
        nsView.onHoverChange = onHoverChange
        nsView.onMenuOpenChange = onMenuOpenChange
    }
}

@MainActor
final class ClipMoreButtonView: NSView {
    var clip: Clip?
    weak var model: AppModel?
    var onHoverChange: (Bool) -> Void = { _ in }
    var onMenuOpenChange: (Bool) -> Void = { _ in }
    var presentMenu: ((NSMenu, NSView) -> Void)?

    private let glyphView = NSImageView()
    private var tracking: NSTrackingArea?
    private var isHovered = false { didSet { updateChrome() } }
    private var isMenuOpen = false { didSet { updateChrome() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Token.Metric.overlayChipSize / 2
        layer?.borderWidth = 1
        toolTip = "More actions"
        setAccessibilityRole(.menuButton)
        setAccessibilityLabel("Clip actions")

        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        glyphView.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "More actions")?
            .withSymbolConfiguration(config)
        glyphView.contentTintColor = .white
        glyphView.imageScaling = .scaleNone
        glyphView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glyphView)
        NSLayoutConstraint.activate([
            glyphView.centerXAnchor.constraint(equalTo: centerXAnchor),
            glyphView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateChrome()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Token.Metric.overlayChipSize, height: Token.Metric.overlayChipSize)
    }

    /// Works on the first click even when the non-activating shelf panel is not key.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        onHoverChange(true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        onHoverChange(false)
    }

    override func mouseDown(with event: NSEvent) {
        openMenu()
    }

    override func mouseUp(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {}

    override func accessibilityPerformPress() -> Bool {
        openMenu()
        return true
    }

    func openMenu() {
        guard let clip, let model else { return }
        let menu = ClipActionMenu.build(for: clip, model: model, anchorView: self)
        isMenuOpen = true
        model.isClipMenuOpen = true
        onMenuOpenChange(true)
        defer {
            model.isClipMenuOpen = false
            isMenuOpen = false
            onMenuOpenChange(false)
        }
        if let presentMenu {
            presentMenu(menu, self)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: self)
        }
    }

    private func updateChrome() {
        let active = isHovered || isMenuOpen
        layer?.backgroundColor = NSColor.black.withAlphaComponent(active ? 0.78 : 0.56).cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(active ? 0.34 : 0.18).cgColor
        glyphView.alphaValue = active ? 1 : 0.92
    }
}

@MainActor
enum ClipActionMenu {
    static func build(for clip: Clip, model: AppModel, anchorView: NSView?) -> NSMenu {
        let menu = NSMenu(title: "Clip Actions")
        menu.autoenablesItems = false

        menu.addItem(item("Copy", symbol: "doc.on.doc") {
            model.copyOnly(clip)
        })

        if clip.isVideoFile, !clip.isMissing {
            menu.addItem(item("Trim…", symbol: "scissors") {
                model.beginEditing(clip)
            })
        } else if AppModel.isAnnotatable(clip) {
            menu.addItem(item("Annotate", symbol: "pencil.tip.crop.circle") {
                model.beginEditing(clip)
            })
        } else if AppModel.isEditable(clip) {
            menu.addItem(item("Edit", symbol: "pencil") {
                model.beginEditing(clip)
            })
            menu.addItem(item("Open in Editor", symbol: "arrow.up.forward.app") {
                model.openInExternalEditor(clip)
            })
        }

        if clip.kind == .image, clip.imageText?.isEmpty == false || Preferences.shared.imageTextEnabled {
            menu.addItem(item("Copy Text", symbol: "text.viewfinder") {
                model.copyPlainOnly(clip)
            })
        } else if clip.kind == .file, !clip.isMissing {
            menu.addItem(item("Copy Path", symbol: "doc.plaintext") {
                model.copyPlainOnly(clip)
            })
        }

        if clip.kind == .file, !clip.isMissing {
            menu.addItem(.separator())
            menu.addItem(item("Reveal in Finder", symbol: "folder") {
                model.revealInFinder(clip)
            })
            if clip.isVideoFile {
                menu.addItem(item("Save As…", symbol: "square.and.arrow.down") {
                    model.saveClipAs(clip)
                })
                menu.addItem(item("Fit Under…", symbol: "arrow.down.right.and.arrow.up.left") {
                    model.fitVideo(clip)
                })
                menu.addItem(item("Share…", symbol: "square.and.arrow.up") {
                    model.shareClip(clip, from: anchorView)
                })
            }
        } else if clip.kind == .image, clip.blobFilename != nil {
            menu.addItem(.separator())
            menu.addItem(item("Save As…", symbol: "square.and.arrow.down") {
                model.saveClipAs(clip)
            })
            menu.addItem(item("Pin Above Windows", symbol: "pin.square") {
                model.pinImage(clip)
            })
            menu.addItem(item("Share…", symbol: "square.and.arrow.up") {
                model.shareClip(clip, from: anchorView)
            })
        } else if clip.isVaulted {
            menu.addItem(.separator())
            let isRevealed = model.reveals.isRevealed(clip.id)
            menu.addItem(item(isRevealed ? "Hide Secret" : "Reveal Secret", symbol: isRevealed ? "eye.slash" : "eye") {
                if isRevealed {
                    model.reveals.hide(clip: clip)
                } else {
                    model.revealFromCard(clip)
                }
            })
            if Preferences.shared.bitwardenEnabled {
                menu.addItem(item("Send to Bitwarden", symbol: "lock.rectangle.stack") {
                    model.sendToBitwarden(clip)
                })
            }
        }

        menu.addItem(.separator())
        menu.addItem(item(
            clip.isFavorite ? "Remove from Favorites" : "Favorite",
            symbol: clip.isFavorite ? "star.slash" : "star"
        ) {
            model.favoriteFromCard(clip)
        })

        let deleteItem = item("Delete", symbol: "trash") {
            withAnimation(Motion.contentFade) {
                _ = model.deleteFromCard(clip)
            }
        }
        deleteItem.isEnabled = model.isDeletable(clip)
        menu.addItem(deleteItem)

        return menu
    }

    private static func item(_ title: String, symbol: String, action: @escaping @MainActor () -> Void) -> NSMenuItem {
        let menuItem = ClosureMenuItem(title: title, action: action)
        menuItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return menuItem
    }
}

@MainActor
private final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, action: @escaping @MainActor () -> Void) {
        self.handler = action
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func invoke() {
        handler()
    }
}
