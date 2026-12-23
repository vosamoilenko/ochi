import AppKit
import CoreGraphics
import Observation
import SwiftUI

/// Pure CoreGraphics host for the notch eye band.
///
/// Using an `NSView` + `CGContext` instead of SwiftUI `Canvas` inside `NSHostingView` keeps the
/// idle notch face off Apple's Metal `RenderBox` pipeline (~116 MB unmapped graphics footprint at
/// launch) and skips SwiftUI's AttributeGraph diff on every blink/saccade frame while keeping the
/// geometry and paths identical to `EyeBand`.
@MainActor
final class EyeBandNSView: NSView {
    private let model: EyesModel
    private var settings: EyesSettings
    private var cutoutWidth: CGFloat
    private var metrics: NotchMetrics
    private var isObserving = false

    init(
        model: EyesModel,
        settings: EyesSettings,
        cutoutWidth: CGFloat,
        metrics: NotchMetrics = NotchMetrics()
    ) {
        self.model = model
        self.settings = settings
        self.cutoutWidth = cutoutWidth
        self.metrics = metrics
        super.init(frame: .zero)
        wantsLayer = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    func update(settings: EyesSettings, cutoutWidth: CGFloat, metrics: NotchMetrics) {
        self.settings = settings
        self.cutoutWidth = cutoutWidth
        self.metrics = metrics
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            startObserving()
            needsDisplay = true
        } else {
            isObserving = false
        }
    }

    private func startObserving() {
        guard !isObserving else { return }
        isObserving = true
        observeRender()
    }

    private func observeRender() {
        guard isObserving, window != nil else {
            isObserving = false
            return
        }
        withObservationTracking {
            _ = model.render
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isObserving, self.window != nil else { return }
                self.needsDisplay = true
                self.observeRender()
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        guard rect.width > 0, rect.height > 0 else { return }

        let render = model.render
        let gap = max(0, min(cutoutWidth, rect.width))
        let slack = rect.width - gap
        let leadingWidth: CGFloat
        let trailingWidth: CGFloat
        switch settings.wingSide {
        case .right:
            leadingWidth = 0
            trailingWidth = slack
        case .left:
            leadingWidth = slack
            trailingWidth = 0
        case .both:
            leadingWidth = (slack / 2).rounded()
            trailingWidth = slack - leadingWidth
        }

        let leading = CGRect(x: rect.minX, y: rect.minY, width: leadingWidth, height: rect.height)
        let cover = CGRect(x: leading.maxX, y: rect.minY, width: gap, height: rect.height)
        let trailing = CGRect(x: cover.maxX, y: rect.minY, width: trailingWidth, height: rect.height)

        let coverPath = Path(
            roundedRect: cover,
            cornerRadii: RectangleCornerRadii(
                bottomLeading: leadingWidth > 0 ? 0 : metrics.radius,
                bottomTrailing: trailingWidth > 0 ? 0 : metrics.radius
            )
        )
        ctx.setFillColor(Self.cgColor(hex: render.bandHex, alpha: 1))
        ctx.addPath(coverPath.cgPath)
        ctx.fillPath()

        let bandAlpha = EyesSettings.bandOpacityRange.clamp(settings.bandOpacity)
        let bandColor = Self.cgColor(hex: render.bandHex, alpha: bandAlpha)
        if leading.width > 0 {
            let wingPath = EyeWingShape(
                side: .leading,
                flare: metrics.flare,
                bottomRadius: metrics.faceRadius
            ).path(in: leading)
            ctx.setFillColor(bandColor)
            ctx.addPath(wingPath.cgPath)
            ctx.fillPath()
        }
        if trailing.width > 0 {
            let wingPath = EyeWingShape(
                side: .trailing,
                flare: metrics.flare,
                bottomRadius: metrics.faceRadius
            ).path(in: trailing)
            ctx.setFillColor(bandColor)
            ctx.addPath(wingPath.cgPath)
            ctx.fillPath()
        }

        drawEyes(render: render, leading: leading, trailing: trailing, in: ctx)
    }

    private func eyeArea(in wing: CGRect, side: EyeWingShape.Side) -> CGRect {
        let padY = wing.height * 0.10
        let flare = min(metrics.flare, wing.width)
        return CGRect(
            x: side == .leading ? wing.minX + flare : wing.minX,
            y: wing.minY + padY,
            width: max(0, wing.width - flare),
            height: max(0, wing.height - padY * 2)
        )
    }

    private func drawEyes(
        render: EyesRender,
        leading: CGRect,
        trailing: CGRect,
        in ctx: CGContext
    ) {
        let split = settings.wingSide.isSplit
        let hostSide: EyeWingShape.Side = settings.wingSide == .left ? .leading : .trailing
        let host = hostSide == .leading ? leading : trailing
        let leftArea = split ? eyeArea(in: leading, side: .leading) : eyeArea(in: host, side: hostSide)
        let rightArea = split ? eyeArea(in: trailing, side: .trailing) : eyeArea(in: host, side: hostSide)
        guard leftArea.width > 0, leftArea.height > 0, rightArea.width > 0, rightArea.height > 0 else { return }

        let height = min(leftArea.height, rightArea.height) * CGFloat(settings.eyeSize)
        let width = height * 1.05
        let gap = width * 0.42

        let radius = CGFloat(
            HeadPose.radius(halfSeparation: Double(gap + width) / 2, tuning: render.head)
        )
        let leftProj = HeadPose.project(yaw: render.yaw, pitch: render.pitch, side: .left, tuning: render.head)
        let rightProj = HeadPose.project(yaw: render.yaw, pitch: render.pitch, side: .right, tuning: render.head)

        func offset(_ eye: HeadPose.Projection) -> CGPoint {
            CGPoint(x: radius * CGFloat(eye.x), y: -radius * CGFloat(eye.y))
        }

        let leftRest: CGPoint
        let rightRest: CGPoint
        if split {
            let l0 = offset(HeadPose.project(yaw: 0, pitch: 0, side: .left, tuning: render.head))
            let l1 = offset(leftProj)
            leftRest = CGPoint(x: l1.x - l0.x, y: l1.y - l0.y)
            let r0 = offset(HeadPose.project(yaw: 0, pitch: 0, side: .right, tuning: render.head))
            let r1 = offset(rightProj)
            rightRest = CGPoint(x: r1.x - r0.x, y: r1.y - r0.y)
        } else {
            leftRest = offset(leftProj)
            rightRest = offset(rightProj)
        }

        let leftHalf = CGSize(width: width * CGFloat(leftProj.scaleX) / 2, height: height * CGFloat(leftProj.scaleY) / 2)
        let rightHalf = CGSize(width: width * CGFloat(rightProj.scaleX) / 2, height: height * CGFloat(rightProj.scaleY) / 2)
        let leftAnchor = CGPoint(x: leftArea.midX, y: leftArea.midY)
        let rightAnchor = CGPoint(x: rightArea.midX, y: rightArea.midY)

        var travelX = width * 0.45
        var travelY = height * 0.55

        let lCenter0 = CGPoint(x: leftAnchor.x + leftRest.x, y: leftAnchor.y + leftRest.y)
        travelX = min(travelX, lCenter0.x - leftHalf.width - leftArea.minX, leftArea.maxX - (lCenter0.x + leftHalf.width))
        travelY = min(travelY, lCenter0.y - leftHalf.height - leftArea.minY, leftArea.maxY - (lCenter0.y + leftHalf.height))

        let rCenter0 = CGPoint(x: rightAnchor.x + rightRest.x, y: rightAnchor.y + rightRest.y)
        travelX = min(travelX, rCenter0.x - rightHalf.width - rightArea.minX, rightArea.maxX - (rCenter0.x + rightHalf.width))
        travelY = min(travelY, rCenter0.y - rightHalf.height - rightArea.minY, rightArea.maxY - (rCenter0.y + rightHalf.height))

        travelX = max(0, travelX)
        travelY = max(0, travelY)

        let shake = CGFloat(render.shake) * travelX
        let box = CGSize(width: width, height: height)
        let travel = CGSize(width: travelX, height: travelY)
        let leftCentre = CGPoint(x: lCenter0.x + shake, y: lCenter0.y)
        let rightCentre = CGPoint(x: rCenter0.x + shake, y: rCenter0.y)
        let sharedPivot = CGPoint(x: leftAnchor.x + shake, y: leftAnchor.y)

        drawOne(
            render.left, render: render, at: leftCentre,
            pivot: split ? leftCentre : sharedPivot,
            box: box, travel: travel, inner: .trailing, in: ctx
        )
        drawOne(
            render.right, render: render, at: rightCentre,
            pivot: split ? rightCentre : sharedPivot,
            box: box, travel: travel, inner: .leading, in: ctx
        )
    }

    private func drawOne(
        _ eye: EyesRender.Eye,
        render: EyesRender,
        at rest: CGPoint,
        pivot: CGPoint,
        box: CGSize,
        travel: CGSize,
        inner: EyeWingShape.Side,
        in ctx: CGContext
    ) {
        guard eye.opacity > 0.001 else { return }
        let width = box.width * CGFloat(eye.scaleX)
        let height = max(1, box.height * CGFloat(eye.scaleY) * CGFloat(eye.openness))
        let centre = CGPoint(
            x: rest.x + CGFloat(eye.offset.x) * travel.width,
            y: rest.y - CGFloat(eye.offset.y) * travel.height
        )
        let frame = CGRect(
            x: centre.x - width / 2,
            y: centre.y - height / 2,
            width: width,
            height: height
        )
        var shape = Path(
            roundedRect: frame,
            cornerRadius: min(width, height) * CGFloat(eye.radius)
        )
        if eye.smile > 0.01 {
            let rise = height * 0.9 - CGFloat(eye.smile) * height * 0.55
            shape = shape.subtracting(Path(ellipseIn: CGRect(
                x: centre.x - width * 0.72,
                y: centre.y + rise - height * 0.6,
                width: width * 1.44,
                height: height * 1.2
            )))
        }
        if eye.wedge > 0.01 {
            shape = shape.subtracting(Self.wedge(eye.wedge, in: frame, inner: inner))
        }
        if eye.droop > 0.01 {
            shape = shape.subtracting(Path(CGRect(
                x: frame.minX - 1,
                y: frame.minY - 1,
                width: frame.width + 2,
                height: 1 + CGFloat(eye.droop) * height * 0.42
            )))
        }

        let fillColor = Self.cgColor(
            hex: render.eyeHex,
            alpha: 0.95 * min(1, max(0, render.dim * eye.opacity))
        )

        ctx.saveGState()
        if abs(render.roll) > 0.001 {
            ctx.translateBy(x: pivot.x, y: pivot.y)
            ctx.rotate(by: CGFloat(render.roll))
            ctx.translateBy(x: -pivot.x, y: -pivot.y)
        }
        if render.glow > 0.01 {
            let shadowColor = Self.cgColor(
                hex: render.eyeHex,
                alpha: 0.95 * 0.5 * render.glow * render.dim
            )
            ctx.setShadow(
                offset: .zero,
                blur: min(box.width, box.height) * 0.45,
                color: shadowColor
            )
        }
        ctx.setFillColor(fillColor)
        ctx.addPath(shape.cgPath)
        ctx.fillPath()
        ctx.restoreGState()
    }

    private static func wedge(_ amount: Double, in frame: CGRect, inner: EyeWingShape.Side) -> Path {
        let depth = CGFloat(amount) * frame.height * 0.65
        let innerX = inner == .leading ? frame.minX - 1 : frame.maxX + 1
        let outerX = inner == .leading ? frame.maxX + 1 : frame.minX - 1
        var path = Path()
        path.move(to: CGPoint(x: innerX, y: frame.minY - 1))
        path.addLine(to: CGPoint(x: outerX, y: frame.minY - 1))
        path.addLine(to: CGPoint(x: outerX, y: frame.minY + depth * 0.12))
        path.addLine(to: CGPoint(x: innerX, y: frame.minY + depth))
        path.closeSubpath()
        return path
    }

    private static func cgColor(hex: UInt32, alpha: Double) -> CGColor {
        CGColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: CGFloat(min(1, max(0, alpha)))
        )
    }
}
