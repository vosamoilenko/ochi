import AnnotationCore
import AnnotationRender
import AnnotationTools
import AnnotationUI
import AppKit
import SwiftUI

/// What contextual controls appear in the top bar and its `More` popover for the current subject
/// (the selected item when one is gathered, otherwise the armed tool).
enum ContextualControl: Hashable {
    case effects, color, weight, fill, fontSize, plane, camera, pageCrop, pictureCrop, more
}

enum ToolbarLayout {
    struct ToolSlot: Identifiable {
        let id: String
        let members: [ToolID]
    }

    static let allSlots: [ToolSlot] = [
        .init(id: "select", members: [.select]),
        .init(id: "draw", members: [.pen, .marker]),
        .init(id: "line", members: [.arrow, .line, .connector]),
        .init(id: "shape", members: [.rectangle, .ellipse, .polygon, .star]),
        .init(id: "path", members: [.path]),
        .init(id: "text", members: [.text, .stickyNote, .badge]),
        .init(id: "redact", members: [.blur, .pixelate]),
        .init(id: "eraser", members: [.eraser]),
        .init(id: "crop", members: [.crop]),
        .init(id: "perspective", members: [.perspective])
    ]

    static func visibleSlots(for allowed: [ToolID]) -> [ToolSlot] {
        let set = Set(allowed)
        return allSlots.compactMap { slot in
            let kept = slot.members.filter(set.contains)
            return kept.isEmpty ? nil : ToolSlot(id: slot.id, members: kept)
        }
    }

    /// Ordered inline controls shown in the top bar. Never shows selection-skin clutter.
    static func controls(
        capabilities: ToolCapability, tool: ToolID, hasTarget: Bool,
        hasEffect: Bool, isThreeLinePlane: Bool, offersPlane: Bool, hasPageCrop: Bool
    ) -> [ContextualControl] {
        let has = capabilities.contains
        var result: [ContextualControl] = []
        if has(.effects), hasEffect { result.append(.effects) }
        if has(.color) { result.append(.color) }
        if has(.strokeWidth) { result.append(.weight) }
        if has(.fill) { result.append(.fill) }
        if has(.typography) || has(.fontSize) { result.append(.fontSize) }
        if isThreeLinePlane { result.append(.camera) }
        if offersPlane { result.append(.plane) }
        if tool == .crop, !hasTarget, hasPageCrop { result.append(.pageCrop) }
        if hasTarget, tool == .image { result.append(.pictureCrop) }
        let hasExtra = hasTarget || has(.opacity) || has(.cornerRadius) || has(.dash)
            || has(.endpoints) || has(.typography) || has(.gridDensity) || has(.effects)
        if hasExtra, tool != .select, tool != .eraser, tool != .crop {
            result.append(.more)
        }
        return result
    }
}

/// The hovered tool's name and key. The overlay draws it itself, because AppKit shows no tooltips
/// in a panel whose app is not the active one.
struct ToolTip {
    let name: String
    let key: String?
    let bounds: Anchor<CGRect>
}

struct ToolTipPreference: PreferenceKey {
    static let defaultValue: ToolTip? = nil
    static func reduce(value: inout ToolTip?, nextValue: () -> ToolTip?) { value = value ?? nextValue() }
}

struct ToolTipBubble: View {
    let name: String
    let key: String?

    var body: some View {
        HStack(spacing: 6) {
            Text(name).foregroundStyle(Token.Palette.boneWhite)
            if let key {
                Text(key)
                    .foregroundStyle(Token.Palette.ashMid)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Token.Palette.hairline, in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .font(Token.Typo.meta)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Token.Palette.graphiteRise, in: RoundedRectangle(cornerRadius: Token.Metric.controlRadius))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        .fixedSize()
    }
}

/// One compact 42pt docked top bar: tools on the left, contextual style controls in the middle,
/// and history, layers popover, zoom, and host-enabled actions on the right. Never covers artwork.
struct EditorToolbar: View {
    @Bindable var model: CanvasModel

    @State private var hoveredTool: ToolID?
    @State private var groupMemory: [String: ToolID] = [:]
    @State private var showsPalette = false
    @State private var showsMore = false
    @State private var showsLayers = false

    private var target: Item? { model.selectedItem }
    private var tool: ToolID { target?.tool ?? model.active }
    private var descriptor: ToolDescriptor { ToolCatalog.descriptor(for: tool)! }
    private var capabilities: ToolCapability { descriptor.capabilities }
    private var style: ToolStyle { target?.style ?? model.activeStyle }
    private var has: (ToolCapability) -> Bool { capabilities.contains }

    private var slots: [ToolbarLayout.ToolSlot] {
        ToolbarLayout.visibleSlots(for: model.tools.map(\.id))
    }

    private var firstSolvedPlane: Item.ID? {
        model.items.last { $0.tool == .perspective && model.doc.projection(onPlane: $0.id) != nil }?.id
    }

    private var offersPlane: Bool {
        if let target {
            if target.tool == .perspective { return model.selection.count == 1 }
            return model.selectedItems.contains { $0.plane != nil } || model.planeForSelection != nil
        }
        return firstSolvedPlane != nil && (model.active == .select || CanvasModel.drawsOnPlanes(model.active))
    }

    private var inlineControls: [ContextualControl] {
        ToolbarLayout.controls(
            capabilities: capabilities, tool: tool, hasTarget: target != nil,
            hasEffect: style.effect != .none,
            isThreeLinePlane: target?.perspectiveLines.map { $0.fourth == nil } ?? false,
            offersPlane: offersPlane,
            hasPageCrop: model.crop != nil
        )
    }

    var body: some View {
        HStack(spacing: 4) {
            toolStrip
            if !inlineControls.isEmpty {
                ChromeDivider()
                contextualStrip
            }
            Spacer(minLength: 4)
            rightStrip
        }
        .padding(.horizontal, 8)
        .frame(height: 42)
        .background(Token.Palette.graphiteRise)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Token.Palette.hairline).frame(height: 1)
        }
        .opacity(model.editingTextID != nil ? 0.45 : 1)
        .animation(Motion.hoverOverlay, value: model.editingTextID)
        .onAppear { remember(model.active) }
        .onChange(of: model.active) { _, active in remember(active) }
    }

    // MARK: - Left: Tools

    private var toolStrip: some View {
        HStack(spacing: 2) {
            ForEach(slots) { slot in
                if slot.id == "draw" { ChromeDivider() }
                if slot.members.count == 1, let only = slot.members.first {
                    toolButton(only)
                } else {
                    groupButton(slot)
                }
            }
        }
    }

    private func toolButton(_ id: ToolID) -> some View {
        AnnotateIconButton(
            symbol: id.symbol, help: helpText(id), isActive: model.active == id,
            size: 28, glyph: 13
        ) {
            model.arm(id)
        }
        .onHoverAlways { hovering in
            if hovering { hoveredTool = id } else if hoveredTool == id { hoveredTool = nil }
        }
        .anchorPreference(key: ToolTipPreference.self, value: .bounds) { bounds in
            hoveredTool == id
                ? ToolTip(name: id.label, key: model.profile.shortcut(for: id)?.label, bounds: bounds) : nil
        }
    }

    private func groupButton(_ slot: ToolbarLayout.ToolSlot) -> some View {
        let shown = shownMember(of: slot)
        return HStack(spacing: 0) {
            toolButton(shown)
            Menu {
                ForEach(slot.members, id: \.self) { member in
                    Button {
                        groupMemory[slot.id] = member
                        model.arm(member)
                    } label: {
                        HStack {
                            Label(member.label, systemImage: member.symbol)
                            if let key = model.profile.shortcut(for: member)?.label {
                                Text("(\(key))")
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .semibold))
                    .foregroundStyle(Token.Palette.ashMid)
                    .frame(width: 9, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.trailing, 2)
            .help("More \(shown.label.lowercased()) tools")
        }
    }

    private func shownMember(of slot: ToolbarLayout.ToolSlot) -> ToolID {
        if slot.members.contains(model.active) { return model.active }
        if let saved = groupMemory[slot.id], slot.members.contains(saved) { return saved }
        return slot.members[0]
    }

    private func remember(_ id: ToolID) {
        for slot in slots where slot.members.contains(id) {
            groupMemory[slot.id] = id
            return
        }
    }

    private func helpText(_ id: ToolID) -> String {
        guard let shortcut = model.profile.shortcut(for: id) else { return id.label }
        return "\(id.label) (\(shortcut.label))"
    }

    // MARK: - Center: Contextual Style Controls

    private var contextualStrip: some View {
        HStack(spacing: 6) {
            ForEach(inlineControls, id: \.self) { control in
                switch control {
                case .effects: effectControl
                case .color: colorControl
                case .weight: weightControl
                case .fill: fillControl
                case .fontSize: fontControl
                case .camera: cameraControl
                case .plane: planeControl
                case .pageCrop: pageCropControl
                case .pictureCrop: pictureCropControl
                case .more: moreControl
                }
            }
        }
    }

    private var quickColors: [ToolColor] {
        let palette = model.profile.palette
        guard palette.count > 6 else { return palette }
        // Pick 6 high-contrast essentials from the full ramp; the `+` dot opens all of them.
        return [
            .red,
            ToolColor(red: 0.97, green: 0.62, blue: 0.11),
            ToolColor(red: 0.13, green: 0.60, blue: 0.28),
            ToolColor(red: 0.29, green: 0.62, blue: 0.94),
            .white,
            .black
        ]
    }

    private var colorControl: some View {
        HStack(spacing: 4) {
            ForEach(Array(quickColors.enumerated()), id: \.offset) { _, color in
                let active = style.color == color
                Button {
                    model.applyStyle { $0.color = color }
                } label: {
                    Circle()
                        .fill(color.swiftUI)
                        .frame(width: 14, height: 14)
                        .overlay {
                            Circle()
                                .strokeBorder(
                                    active ? Token.Palette.boneWhite : Color.white.opacity(0.28),
                                    lineWidth: active ? 2 : 1
                                )
                                .padding(active ? -2 : 0)
                        }
                }
                .buttonStyle(.plain)
                .help("#\(color.hex)")
            }
            if model.profile.palette.count > 6 {
                Button { showsPalette.toggle() } label: {
                    Circle()
                        .strokeBorder(
                            AngularGradient(
                                colors: [.red, .yellow, .green, .blue, .purple, .red],
                                center: .center
                            ),
                            lineWidth: 2
                        )
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.plain)
                .help("All colours")
                .popover(isPresented: $showsPalette, arrowEdge: .bottom) {
                    AnnotatePalette(colors: model.profile.palette, selected: style.color) { color in
                        model.applyStyle { $0.color = color }
                        showsPalette = false
                    }
                    .padding(10)
                    .background(Token.Palette.graphiteRise)
                }
            }
        }
    }

    private var weightControl: some View {
        AnnotateNumberField(
            label: "Weight", symbol: "lineweight",
            value: style.width, range: 0...400, scrub: 0.25, decimals: 0, suffix: "px"
        ) { model.setWeight($0) }
        .frame(width: 56)
    }

    private var fillControl: some View {
        Button {
            model.applyStyle {
                $0.fill.isEnabled.toggle()
                if $0.fill.isEnabled { $0.fill.color = $0.color }
            }
        } label: {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(style.fill.isEnabled ? style.fill.color.swiftUI.opacity(max(style.fill.opacity, 0.35)) : .clear)
                .frame(width: 16, height: 16)
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(
                            style.fill.isEnabled ? style.fill.color.swiftUI : Token.Palette.ashMid,
                            lineWidth: 1.5
                        )
                }
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(style.fill.isEnabled ? "Fill on (click to turn off)" : "Fill off (click to fill)")
    }

    private var fontControl: some View {
        HStack(spacing: 4) {
            AnnotateNumberField(
                label: "Size", symbol: "textformat.size",
                value: style.fontSize, range: 6...400, scrub: 0.5
            ) { size in
                model.applyStyle { $0.fontSize = size }
            }
            .frame(width: 60)
            if has(.typography) {
                let isBold = style.text.weight == .bold || style.text.weight == .semibold
                AnnotateIconButton(
                    symbol: "bold", help: "Bold", isActive: isBold, size: 24, glyph: 11
                ) {
                    model.applyStyle { $0.text.weight = isBold ? .regular : .bold }
                }
            }
        }
    }

    private var effectControl: some View {
        HStack(spacing: 6) {
            AnnotateSegmented(
                options: [
                    .init(value: ToolEffect.blur, symbol: "drop.fill", help: "Blur"),
                    .init(value: .pixelate, symbol: "square.grid.3x3.fill", help: "Pixelate")
                ],
                selection: style.effect == .pixelate ? .pixelate : .blur
            ) { effect in
                model.applyStyle { $0.effect = effect }
            }
            AnnotateNumberField(
                label: "Strength", symbol: "slider.horizontal.3",
                value: style.effectStrength,
                range: Redaction.strengthRange.lowerBound...Redaction.strengthRange.upperBound,
                scrub: 0.05, decimals: 1, suffix: "×"
            ) { strength in
                model.applyStyle { $0.effectStrength = strength }
            }
            .frame(width: 56)
        }
    }

    private var cameraControl: some View {
        AnnotateNumberField(
            label: "FOV", symbol: "camera.aperture",
            value: style.fieldOfView, range: PerspectiveFieldOfView.degrees,
            scrub: 0.25, suffix: "°"
        ) { degrees in
            model.applyStyle { $0.fieldOfView = PerspectiveFieldOfView.clamped(degrees) }
        }
        .frame(width: 64)
    }

    @ViewBuilder
    private var planeControl: some View {
        if let target, target.tool == .perspective {
            let active = model.activePlane == target.id
            pillButton(
                title: active ? "Plane on" : "Draw on plane",
                symbol: "perspective", help: active ? "Stop drawing on this plane" : "Draw on this plane",
                isActive: active
            ) {
                model.setActivePlane(active ? nil : target.id)
            }
        } else if target != nil, model.selectedItems.contains(where: { $0.plane != nil }) {
            pillButton(
                title: "Flatten", symbol: "square.stack.3d.down.right",
                help: "Take selected marks off plane", isActive: false
            ) {
                model.takeSelectionOffPlane()
            }
        } else if target != nil, model.planeForSelection != nil {
            pillButton(
                title: "On plane", symbol: "perspective",
                help: "Put selected marks on plane", isActive: false
            ) {
                model.putSelectionOnPlane()
            }
        } else if let planeID = firstSolvedPlane {
            let active = model.activePlane == planeID
            pillButton(
                title: active ? "Plane on" : "Plane",
                symbol: "perspective", help: active ? "Draw flat (Esc)" : "Draw on perspective plane",
                isActive: active
            ) {
                model.setActivePlane(active ? nil : planeID)
            }
        }
    }

    private var pageCropControl: some View {
        HStack(spacing: 4) {
            pillButton(title: "Apply crop", symbol: "checkmark", isActive: true) {
                model.applyCrop()
            }
            pillButton(title: "Clear", symbol: "xmark", isActive: false) {
                model.setCrop(nil)
            }
            if let crop = model.crop {
                Text("\(Int(crop.standardized.width))×\(Int(crop.standardized.height))")
                    .font(Token.Typo.meta)
                    .foregroundStyle(Token.Palette.fogLow)
            }
        }
    }

    private var pictureCropControl: some View {
        HStack(spacing: 4) {
            if model.cropTarget == target?.id {
                pillButton(title: "Apply", symbol: "checkmark", isActive: true) { model.endCrop() }
                pillButton(title: "Cancel", symbol: "xmark", isActive: false) { model.cancelCrop() }
            } else if let id = target?.id {
                pillButton(title: "Crop image", symbol: "crop", isActive: false) { model.beginCrop(id) }
            }
        }
    }

    private var moreControl: some View {
        AnnotateIconButton(
            symbol: "ellipsis", help: "More properties", isActive: showsMore, size: 26, glyph: 12
        ) {
            showsMore.toggle()
        }
        .popover(isPresented: $showsMore, arrowEdge: .bottom) {
            MorePropertiesPopover(model: model)
        }
    }

    // MARK: - Right: History, Layers, Zoom, Actions

    private var rightStrip: some View {
        HStack(spacing: 2) {
            AnnotateIconButton(symbol: "arrow.uturn.backward", help: "Undo (⌘Z)", size: 26, glyph: 12) {
                model.undo()
            }
            .disabled(!model.canUndo)
            .opacity(model.canUndo ? 1 : Token.Metric.disabledOpacity)

            AnnotateIconButton(symbol: "arrow.uturn.forward", help: "Redo (⇧⌘Z)", size: 26, glyph: 12) {
                model.redo()
            }
            .disabled(!model.canRedo)
            .opacity(model.canRedo ? 1 : Token.Metric.disabledOpacity)

            ChromeDivider()

            Button { showsLayers.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.2.layers.3d")
                        .font(.system(size: 12, weight: .medium))
                    Text("\(model.items.count)")
                        .font(Token.Typo.meta)
                        .lineLimit(1)
                }
                .fixedSize()
                .foregroundStyle(showsLayers ? Token.Palette.boneWhite : Token.Palette.ashMid)
                .padding(.horizontal, 6)
                .frame(height: 26)
                .background {
                    RoundedRectangle(cornerRadius: Token.Metric.controlCorner, style: .continuous)
                        .fill(showsLayers ? Token.Palette.annotateAccent : Token.Palette.slateLift)
                }
            }
            .buttonStyle(.plain)
            .help("Layers (\(model.items.count))")
            .popover(isPresented: $showsLayers, arrowEdge: .bottom) {
                LayersPopover(model: model)
            }

            if !model.isOverlay {
                Menu {
                    Button("Zoom in (⌘+)") { model.stepZoom(1) }
                    Button("Zoom out (⌘−)") { model.stepZoom(-1) }
                    Divider()
                    Button("Zoom to fit (⇧1)") { model.zoomToFit() }
                    Button("Zoom to selection (⇧2)") { model.zoomToSelection() }
                        .disabled(model.selection.isEmpty)
                    Divider()
                    ForEach([0.5, 1.0, 2.0, 4.0], id: \.self) { scale in
                        Button("\(Int(scale * 100))%") { model.setZoom(CGFloat(scale)) }
                    }
                } label: {
                    Text(model.zoomLabel)
                        .font(Token.Typo.meta)
                        .foregroundStyle(Token.Palette.ashMid)
                        .frame(minWidth: 42, minHeight: 26)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Zoom · ⌘0 100%, ⇧1 fit")
            }

            ChromeDivider()

            AnnotateIconButton(
                symbol: "arrow.counterclockwise", help: "Revert changes since opening",
                size: 26, glyph: 12
            ) {
                model.revertToOpened()
            }
            .disabled(!model.hasChangesSinceOpen)
            .opacity(model.hasChangesSinceOpen ? 1 : Token.Metric.disabledOpacity)

            if model.profile.answers(.save) {
                AnnotateIconButton(
                    symbol: "checkmark.circle.fill", help: "Save document (⌘S)",
                    isActive: model.isDirty, size: 26, glyph: 12
                ) {
                    model.saveDocument()
                }
            }

            if model.profile.answers(.export) {
                AnnotateIconButton(
                    symbol: model.isOverlay ? "camera" : "square.and.arrow.up",
                    help: model.isOverlay ? "Screenshot (⌘E)" : "Export PNG (⌘E)", size: 26, glyph: 12
                ) {
                    model.export()
                }
            }
        }
    }

    private func pillButton(
        title: String, symbol: String, help: String? = nil, isActive: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                Text(title).font(Token.Typo.meta).lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(isActive ? Token.Palette.boneWhite : Token.Palette.ashMid)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background {
                RoundedRectangle(cornerRadius: Token.Metric.controlCorner, style: .continuous)
                    .fill(isActive ? Token.Palette.annotateAccent : Token.Palette.slateLift)
            }
        }
        .buttonStyle(.plain)
        .help(help ?? title)
    }
}

// MARK: - On-Demand More Properties Popover

private struct MorePropertiesPopover: View {
    @Bindable var model: CanvasModel

    private var target: Item? { model.selectedItem }
    private var tool: ToolID { target?.tool ?? model.active }
    private var capabilities: ToolCapability { ToolCatalog.descriptor(for: tool)!.capabilities }
    private var style: ToolStyle { target?.style ?? model.activeStyle }
    private var has: (ToolCapability) -> Bool { capabilities.contains }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if has(.opacity) {
                AnnotateSection(title: "Opacity") {
                    AnnotateNumberField(
                        label: "", symbol: "circle.lefthalf.filled",
                        value: style.opacity * 100, range: 0...100, suffix: "%"
                    ) { percent in model.applyStyle { $0.opacity = percent / 100 } }
                }
            }

            if has(.fill) {
                AnnotateSection(title: "Fill", isOn: style.fill.isEnabled) {
                    model.applyStyle { $0.fill.isEnabled.toggle() }
                } content: {
                    VStack(spacing: 6) {
                        AnnotatePalette(colors: model.profile.palette, selected: style.fill.color) { color in
                            model.applyStyle {
                                $0.fill.color = color
                                $0.fill.isEnabled = true
                            }
                        }
                        AnnotateNumberField(
                            label: "Opacity", symbol: "circle.lefthalf.filled",
                            value: style.fill.opacity * 100, range: 0...100, suffix: "%"
                        ) { percent in
                            model.applyStyle {
                                $0.fill.opacity = percent / 100
                                $0.fill.isEnabled = true
                            }
                        }
                    }
                }
            }

            if has(.cornerRadius) {
                AnnotateSection(title: "Corners") {
                    AnnotateNumberField(
                        label: "Radius", symbol: "square.on.circle",
                        value: style.corners.uniform, range: 0...5_000
                    ) { radius in model.applyStyle { $0.corners.uniform = radius } }
                }
            }

            if has(.dash) {
                AnnotateSection(title: "Dash") {
                    HStack(spacing: 4) {
                        AnnotateNumberField(
                            label: "Dash", value: style.dash.dash, range: 0...500, scrub: 0.5
                        ) { v in model.applyStyle { $0.dash.dash = v } }
                        AnnotateNumberField(
                            label: "Gap", value: style.dash.gap, range: 0...500, scrub: 0.5
                        ) { v in model.applyStyle { $0.dash.gap = v } }
                    }
                }
            }

            if has(.endpoints) {
                AnnotateSection(title: "Arrowheads") {
                    AnnotateSegmented(
                        options: [
                            .init(value: ArrowEnds.none, symbol: "line.diagonal", help: "None"),
                            .init(value: .end, symbol: "arrow.up.right", help: "One end"),
                            .init(value: .both, symbol: "arrow.up.right.and.arrow.down.left", help: "Both ends")
                        ],
                        selection: style.arrowEnds
                    ) { ends in model.applyStyle { $0.arrowEnds = ends } }
                }
            }

            if has(.pointCount) {
                AnnotateSection(title: "Points") {
                    HStack(spacing: 4) {
                        AnnotateNumberField(
                            label: "Sides", value: Double(style.pointCount),
                            range: Double(ShapePoints.range.lowerBound)...Double(ShapePoints.range.upperBound),
                            scrub: 0.2
                        ) { c in model.applyStyle { $0.pointCount = ShapePoints.clamped(Int(c.rounded())) } }
                        if has(.starRatio) {
                            AnnotateNumberField(
                                label: "Ratio", value: style.starRatio * 100,
                                range: 1...100, scrub: 0.5, suffix: "%"
                            ) { p in model.applyStyle { $0.starRatio = p / 100 } }
                        }
                    }
                }
            }

            if has(.gridDensity) {
                AnnotateSection(title: "Grid") {
                    AnnotateNumberField(
                        label: "Cells", symbol: "grid",
                        value: Double(style.gridCells),
                        range: Double(PerspectiveGrid.cells.lowerBound)...Double(PerspectiveGrid.cells.upperBound),
                        scrub: 0.2
                    ) { c in model.applyStyle { $0.gridCells = PerspectiveGrid.clamped(Int(c.rounded())) } }
                }
            }

            if has(.effects), style.effect == .none {
                AnnotateSection(title: "Effect") {
                    AnnotateMenuField(
                        symbol: "drop",
                        options: ToolEffect.allCases.map { .init(value: $0, label: $0.label) },
                        selection: style.effect
                    ) { effect in model.applyStyle { $0.effect = effect } }
                }
            }

            if target != nil, tool == .path {
                AnnotateSection(title: "Path") {
                    AnnotateSegmented(
                        options: [
                            .init(value: false, symbol: "scribble", help: "Open"),
                            .init(value: true, symbol: "pentagon", help: "Closed")
                        ],
                        selection: target?.isClosed ?? false
                    ) { closed in
                        model.applyTransform { $0.isClosed = closed }
                    }
                }
            }

            if has(.typography) {
                AnnotateSection(title: "Type") {
                    VStack(spacing: 6) {
                        AnnotateMenuField(
                            symbol: "textformat",
                            options: TextLayout.families.map { .init(value: $0, label: $0.isEmpty ? "System" : $0) },
                            selection: style.text.family
                        ) { family in model.applyStyle { $0.text.family = family } }
                        HStack(spacing: 4) {
                            AnnotateSegmented(
                                options: TextAlign.allCases.map { .init(value: $0, symbol: $0.symbol, help: $0.label) },
                                selection: style.text.alignment
                            ) { align in model.applyStyle { $0.text.alignment = align } }
                            Spacer(minLength: 0)
                            AnnotateIconButton(
                                symbol: "italic", help: "Italic", isActive: style.text.isItalic, size: 24, glyph: 11
                            ) { model.applyStyle { $0.text.isItalic.toggle() } }
                        }
                    }
                }
            }

            if let target, has(.fontSize), tool != .text {
                AnnotateSection(title: "Text") {
                    TextField("", text: Binding(
                        get: { target.text },
                        set: { new in model.mutateSelected { $0.text = new } }
                    ), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Token.Typo.body)
                    .foregroundStyle(Token.Palette.boneWhite)
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: Token.Metric.controlRadius, style: .continuous)
                            .fill(Token.Palette.slateLift)
                    )
                }
            }

            if let target, model.selection.count == 1, has(.box) {
                let frame = target.frame
                AnnotateSection(title: "Transform") {
                    VStack(spacing: 4) {
                        HStack(spacing: 4) {
                            AnnotateNumberField(label: "W", value: frame.width, range: 1...50_000) { w in
                                model.applyTransform {
                                    let r = frame.width > 0 ? frame.height / frame.width : 1
                                    let h = $0.isAspectLocked ? w * r : frame.height
                                    $0.frame = CGRect(origin: frame.origin, size: CGSize(width: w, height: h))
                                }
                            }
                            AnnotateNumberField(label: "H", value: frame.height, range: 1...50_000) { h in
                                model.applyTransform {
                                    let r = frame.height > 0 ? frame.width / frame.height : 1
                                    let w = $0.isAspectLocked ? h * r : frame.width
                                    $0.frame = CGRect(origin: frame.origin, size: CGSize(width: w, height: h))
                                }
                            }
                            AnnotateIconButton(
                                symbol: target.isAspectLocked ? "lock" : "lock.open",
                                help: "Lock aspect ratio", isActive: target.isAspectLocked, size: 24, glyph: 11
                            ) { model.applyTransform { $0.isAspectLocked.toggle() } }
                        }
                        AnnotateNumberField(
                            label: "Rotate", symbol: "rotate.right",
                            value: target.rotation, range: -180...180, scrub: 1, suffix: "°"
                        ) { deg in
                            model.applyTransform { $0.rotation = ToolGeometry.normalizedRotation(deg) }
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 224)
        .background(Token.Palette.graphiteRise)
    }
}

// MARK: - On-Demand Layers Popover

private struct LayersPopover: View {
    @Bindable var model: CanvasModel

    private static let rowHeight: CGFloat = 26
    @State private var dragging: Item.ID?
    @State private var dragOffset: CGFloat = 0
    @State private var hovered: Item.ID?

    private var rows: [Item] { model.items.reversed() }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Layers").font(Token.Typo.sectionLabel).foregroundStyle(Token.Palette.boneWhite)
                Spacer()
                Text("\(model.items.count)").font(Token.Typo.meta).foregroundStyle(Token.Palette.fogLow)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)

            Divider().overlay(Token.Palette.hairline)

            if rows.isEmpty {
                Text("Nothing drawn yet")
                    .font(Token.Typo.detail)
                    .foregroundStyle(Token.Palette.fogLow)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else {
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                            layerRow(item, at: index)
                        }
                    }
                    .padding(4)
                }
                .frame(height: min(240, max(52, CGFloat(rows.count) * (Self.rowHeight + 1) + 8)))
            }

            Divider().overlay(Token.Palette.hairline)

            HStack(spacing: 2) {
                small("square.3.layers.3d.top.filled", "Bring to front") { model.reorder(.toFront) }
                small("chevron.up", "Bring forward") { model.reorder(.forward) }
                small("chevron.down", "Send backward") { model.reorder(.backward) }
                small("square.3.layers.3d.bottom.filled", "Send to back") { model.reorder(.toBack) }
                Spacer(minLength: 0)
                small("trash", "Delete (⌫)") { model.deleteSelection() }
            }
            .padding(.horizontal, 6)
            .frame(height: 30)
            .disabled(model.selection.isEmpty)
            .opacity(model.selection.isEmpty ? Token.Metric.disabledOpacity : 1)
        }
        .frame(width: 216)
        .background(Token.Palette.graphiteRise)
    }

    private func layerRow(_ item: Item, at index: Int) -> some View {
        let isSelected = model.selection.contains(item.id)
        return HStack(spacing: 7) {
            Image(systemName: item.tool.symbol)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 14)
                .foregroundStyle(isSelected ? Token.Palette.boneWhite : Token.Palette.ashMid)
            Text(item.displayLabel)
                .font(Token.Typo.body)
                .lineLimit(1)
                .foregroundStyle(isSelected ? Token.Palette.boneWhite : Token.Palette.ashMid)
            Spacer(minLength: 4)
            if item.plane != nil {
                Image(systemName: "perspective")
                    .font(.system(size: 9))
                    .foregroundStyle(Token.Palette.fogLow)
            }
            if item.style.effect == .none, item.tool != .image {
                Circle().fill(item.style.color.swiftUI).frame(width: 8, height: 8)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: Token.Metric.controlRadius, style: .continuous)
                .fill(isSelected ? Token.Palette.boneWhite.opacity(0.16) : (hovered == item.id ? Token.Palette.slateLift : .clear))
        }
        .contentShape(Rectangle())
        .offset(y: dragging == item.id ? dragOffset : 0)
        .zIndex(dragging == item.id ? 1 : 0)
        .onHover { inside in
            if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
        }
        .onTapGesture {
            model.select(item.id, additive: NSEvent.modifierFlags.contains(.shift))
            if model.active != .select { model.arm(.select) }
        }
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { value in
                    dragging = item.id
                    dragOffset = value.translation.height
                }
                .onEnded { value in
                    let steps = Int((value.translation.height / Self.rowHeight).rounded())
                    let target = max(0, min(rows.count - 1, index + steps))
                    if target != index {
                        model.reorder(.to(rows.count - 1 - target), of: item.id)
                    }
                    dragging = nil
                    dragOffset = 0
                }
        )
    }

    private func small(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        AnnotateIconButton(symbol: symbol, help: help, size: 24, glyph: 11, action: action)
    }
}

extension Item {
    var displayLabel: String {
        if style.effect != .none { return style.effect.label }
        switch tool {
        case .text, .stickyNote:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? tool.label : trimmed
        case .badge:
            return "Badge \(number)"
        default:
            return tool.label
        }
    }
}
