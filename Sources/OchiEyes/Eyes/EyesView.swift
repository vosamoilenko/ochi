import SwiftUI

/// The face, drawn. Reads the model so SwiftUI re-renders whenever the clock advances it, and
/// hands the frame down to `EyeBand`, which is a pure function of one `EyesRender` and knows
/// nothing about clocks, preferences or windows.
struct EyesView: View {
    let model: EyesModel
    let settings: EyesSettings
    /// The hardware cutout's width, measured. The band is this plus a wing on each side.
    let cutoutWidth: CGFloat
    /// The corners and the flare. Passed down rather than read from
    /// `Preferences` here so the band draws exactly the shape the window was framed for.
    var metrics = NotchMetrics()

    var body: some View {
        EyeBand(
            render: model.render,
            settings: settings,
            cutoutWidth: cutoutWidth,
            metrics: metrics
        )
    }
}

/// The band across the bezel and the two eyes in it.
///
/// A `Canvas` rather than a stack of shapes: while the face is awake this redraws every frame,
/// and every part of it is a rounded rect with up to three masks cut out of it. As a view tree
/// that is a dozen `Shape`s being diffed sixty times a second to draw something SwiftUI cannot
/// help with anyway.
struct EyeBand: View {
    var render: EyesRender
    var settings: EyesSettings
    var cutoutWidth: CGFloat
    var metrics = NotchMetrics()

    var body: some View {
        Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { context, size in
            let rect = CGRect(origin: .zero, size: size)
            // The wings are whatever width the band has that the cutout does not — not the
            // preference read a second time. The window was already sized from that preference,
            // and deriving a join from the preference here instead of from the cutout let the
            // two shapes land a fraction of a device pixel apart: one column of 25%-transparent
            // pixels down the whole height of the join, lit by whatever was behind it. The
            // cutout's own width is a whole number of points measured off the display, so a join
            // placed there falls on a pixel boundary.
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
                // Halved on a whole point, with the remainder handed to the trailing wing
                // rather than split between them: an odd number of points of slack divided
                // evenly puts *both* joins a half point off the pixel grid, which is the exact
                // artefact this derivation exists to avoid. One wing a point wider than the
                // other is invisible at this size; a lit seam beside the camera is not.
                leadingWidth = (slack / 2).rounded()
                trailingWidth = slack - leadingWidth
            }
            let leading = CGRect(
                x: rect.minX, y: rect.minY, width: leadingWidth, height: rect.height
            )
            let cover = CGRect(x: leading.maxX, y: rect.minY, width: gap, height: rect.height)
            let trailing = CGRect(
                x: cover.maxX, y: rect.minY, width: trailingWidth, height: rect.height
            )

            // The cutout itself is covered and nothing else is ever drawn there. It is the
            // camera: the band exists to hide that the hardware ends, not to put anything over
            // the lens. Opaque whatever the band's opacity is — see `EyesSettings.bandOpacity`.
            // The cover turns the hardware's own bottom corners: the band runs a point or two
            // below the physical cutout (see `NotchGeometry.resolve`), so a flat rect here would
            // hang square corners under the real rounded ones. A corner meeting a wing stays
            // square instead — the wing's inner edge is square too, and the two must meet
            // without a gap.
            context.fill(
                Path(
                    roundedRect: cover,
                    cornerRadii: RectangleCornerRadii(
                        bottomLeading: leadingWidth > 0 ? 0 : metrics.radius,
                        bottomTrailing: trailingWidth > 0 ? 0 : metrics.radius
                    )
                ),
                // The colour the renderer arrived at, not the stored one: a tint that the
                // wing honoured and the cutout strip did not would be a seam down the join.
                with: .color(settings.cutoutColor(render.bandHex))
            )
            for (wing, side) in [
                (leading, EyeWingShape.Side.leading), (trailing, EyeWingShape.Side.trailing)
            ] where wing.width > 0 {
                context.fill(
                    EyeWingShape(
                        side: side,
                        flare: metrics.flare,
                        bottomRadius: metrics.faceRadius
                    ).path(in: wing),
                    with: .color(settings.bandColor(render.bandHex))
                )
            }

            drawEyes(leading: leading, trailing: trailing, context: &context)
        }
        .allowsHitTesting(false)
    }

    // MARK: Layout

    /// Where an eye may live inside a wing. Inset from the outer edge by the flare, so an eye
    /// never sits in the part of the wing that curves away, and by a tenth of the band's height
    /// top and bottom so nothing touches the bezel or the wing's lower edge.
    ///
    /// `side` is which side of the cutout this wing hangs off, and it decides which end the
    /// flare is trimmed from — the outer one, which is the left end of a leading wing and the
    /// right end of a trailing one.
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

    /// Both eyes, wherever the arrangement puts them: together in one wing, or one to a wing
    /// with the camera between them.
    private func drawEyes(leading: CGRect, trailing: CGRect, context: inout GraphicsContext) {
        let split = settings.wingSide.isSplit
        // Which wing the pair shares when it is not split: the trailing one, unless that is
        // the side with no wing on it.
        let hostSide: EyeWingShape.Side = settings.wingSide == .left ? .leading : .trailing
        let host = hostSide == .leading ? leading : trailing
        // One socket per eye, left first — the same order as `render.left`/`render.right` and
        // as `HeadPose.Side`. Unsplit, both eyes get the same socket, which is what makes the
        // rest of this function one code path rather than two.
        let areas = split
            ? [eyeArea(in: leading, side: .leading), eyeArea(in: trailing, side: .trailing)]
            : [eyeArea(in: host, side: hostSide), eyeArea(in: host, side: hostSide)]
        guard areas.allSatisfy({ $0.width > 0 && $0.height > 0 }) else { return }

        // Measured off the shorter socket so a lopsided split — one wing a point narrower than
        // the other — still draws two eyes of one size. Height only: the eye is `eyeSize` of the
        // band's height and nothing else, so narrowing the wing moves the pair's surroundings,
        // never the pair. A wing too narrow to hold it lets it overhang rather than shrinking
        // it — a wing that resizes the face as it is dragged reads as two settings on one
        // slider.
        let height = areas.map(\.height).min()! * CGFloat(settings.eyeSize)
        // Very slightly wider than tall, from the prototype: a square eye reads as a pixel and
        // a tall one reads as a slot.
        let width = height * 1.05
        let gap = width * 0.42

        // The head. The two eyes are points on a sphere, and where they land on screen is the
        // projection of that sphere at the pose the reducer arrived at — see `HeadPose`. The
        // radius is not picked: it falls out of the layout, so at yaw 0 and pitch 0 the eyes
        // sit exactly where they sat when the pair was two boxes and a gap between them.
        let radius = CGFloat(
            HeadPose.radius(halfSeparation: Double(gap + width) / 2, tuning: render.head)
        )
        let sides: [HeadPose.Side] = [.left, .right]
        let projections = sides.map {
            HeadPose.project(yaw: render.yaw, pitch: render.pitch, side: $0, tuning: render.head)
        }
        // Minus on y for the same reason every other minus in this file is there: a sphere's
        // `+y` is up, and a `Canvas` counts y downward.
        func offset(_ eye: HeadPose.Projection) -> CGPoint {
            CGPoint(x: radius * CGFloat(eye.x), y: -radius * CGFloat(eye.y))
        }
        // Split, the pair is not one pair on one sphere any more: it is one eye each in two
        // wings a whole camera apart, and the sphere's own separation is not what holds them
        // apart. What still carries over is the *change* from rest — the narrowing and the
        // sideways swing of a turn — so the projection is taken relative to the resting one.
        // Unsplit, the resting offset is exactly the flat layout's half-pair (see
        // `HeadPose.radius`), so subtracting nothing is the same formula.
        let rests: [CGPoint] = split
            ? zip(projections, sides).map { projection, side in
                let atRest = offset(
                    HeadPose.project(yaw: 0, pitch: 0, side: side, tuning: render.head)
                )
                let now = offset(projection)
                return CGPoint(x: now.x - atRest.x, y: now.y - atRest.y)
            }
            : projections.map(offset)
        let halves = projections.map {
            CGSize(width: width * CGFloat($0.scaleX) / 2, height: height * CGFloat($0.scaleY) / 2)
        }
        let anchors = areas.map { CGPoint(x: $0.midX, y: $0.midY) }

        // How far one gaze unit moves an eye. Bounded by the slack left in each socket so a
        // gaze of ±1 lands the eye inside it rather than under the wing's rounded corner, and
        // by the eye's own size so a wide wing does not turn a glance into a slide.
        //
        // Measured against the *projected* pair, not the resting one. A turned head is a
        // narrower pair shifted toward the side it is facing, and a bound computed off the
        // resting layout would either refuse the eyes travel they have room for or let them
        // slide out under the wing's corner — both at the exact moment the head has moved.
        // One bound for both eyes: two eyes with different travel is a pair that no longer
        // moves as a pair.
        var travelX = width * 0.45
        // Vertical travel is deliberately larger than it looks like it should be. The face only
        // ever looks *down* (`Saccade.grounded`), so half the socket is dead space and a glance
        // that used a third of the remaining half was a face that barely moved its eyes.
        var travelY = height * 0.55
        for index in areas.indices {
            let area = areas[index]
            let centre = CGPoint(
                x: anchors[index].x + rests[index].x, y: anchors[index].y + rests[index].y
            )
            travelX = min(
                travelX,
                centre.x - halves[index].width - area.minX,
                area.maxX - (centre.x + halves[index].width)
            )
            travelY = min(
                travelY,
                centre.y - halves[index].height - area.minY,
                area.maxY - (centre.y + halves[index].height)
            )
        }
        travelX = max(0, travelX)
        travelY = max(0, travelY)

        let shake = CGFloat(render.shake) * travelX
        let box = CGSize(width: width, height: height)
        let travel = CGSize(width: travelX, height: travelY)
        let centres = areas.indices.map {
            CGPoint(x: anchors[$0].x + rests[$0].x + shake, y: anchors[$0].y + rests[$0].y)
        }
        // The third axis. Sharing a wing, the whole pair rotates around its own centre: one eye
        // rises as the other falls, and every lid — the blink included — closes along the
        // tilted axis rather than screen-vertically, which was the one place the old per-eye
        // fakes were visible. Split, that pivot is a camera's width away and the same rotation
        // would swing the eyes through an arc no wing can hold, so each one turns about itself:
        // the lids still tilt, the pair just stops see-sawing.
        let pivots = split
            ? centres
            : centres.map { _ in CGPoint(x: anchors[0].x + shake, y: anchors[0].y) }

        // A copy of the context per eye rather than a save/restore, because `GraphicsContext`
        // is a value and a copy is the cheaper spelling of the same thing.
        let eyes = [render.left, render.right]
        // The side of each eye that faces the other one — the wedge cuts in from there.
        let inners: [EyeWingShape.Side] = [.trailing, .leading]
        for index in eyes.indices {
            var rolled = context
            if abs(render.roll) > 0.001 {
                rolled.translateBy(x: pivots[index].x, y: pivots[index].y)
                rolled.rotate(by: .radians(render.roll))
                rolled.translateBy(x: -pivots[index].x, y: -pivots[index].y)
            }
            draw(
                eyes[index], at: centres[index], box: box, travel: travel,
                inner: inners[index], context: &rolled
            )
        }
    }

    // MARK: One eye

    /// `inner` is the side of this eye that faces the other one — the wedge cuts in from there,
    /// which is the whole difference between a frown and two eyes tilted the same way.
    private func draw(
        _ eye: EyesRender.Eye,
        at rest: CGPoint,
        box: CGSize,
        travel: CGSize,
        inner: EyeWingShape.Side,
        context: inout GraphicsContext
    ) {
        // An eye that has gone round the side of the head. Skipped rather than filled at zero
        // alpha so a fully turned face is not paying for a path nobody can see.
        guard eye.opacity > 0.001 else { return }
        let width = box.width * CGFloat(eye.scaleX)
        // A closed lid is still a line: an eye that scales to nothing pops out of existence
        // mid-blink instead of shutting.
        let height = max(1, box.height * CGFloat(eye.scaleY) * CGFloat(eye.openness))
        // Minus on y, and it is not a fudge: a gaze point's `+y` is **up** — that is what the
        // contract says and what the pointer channel measures in, both working in the
        // origin-bottom-left space `NSEvent.mouseLocation` reports. A `Canvas` counts y downward.
        // Adding here drew every glance upside down: the pointer went to the dock and the eyes
        // rolled to the ceiling.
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

        // The lids are cut out of the eye rather than painted over it in the band's own colour.
        // Same picture while the wing is opaque, and the only one that survives the wing being
        // translucent or tinted — which it now can be.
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
            shape = shape.subtracting(wedge(eye.wedge, in: frame, inner: inner))
        }
        if eye.droop > 0.01 {
            shape = shape.subtracting(Path(CGRect(
                x: frame.minX - 1,
                y: frame.minY - 1,
                width: frame.width + 2,
                height: 1 + CGFloat(eye.droop) * height * 0.42
            )))
        }

        // `dim` is the sleep, and it multiplies into the eye's own alpha rather than into the
        // wing's: the wing is bezel, and bezel that fades reads as a rendering bug rather than
        // as a face that has gone to sleep.
        // `opacity` is the occlusion fade — the eye rolling off the silhouette — and it
        // multiplies into the same alpha `dim` does, because both are answers to "how much of
        // this eye is there", not to "what colour is it".
        let fill = GraphicsContext.Shading.color(
            settings.eyeColor(render.eyeHex, dim: render.dim * eye.opacity)
        )
        // The layer exists only to carry the glow's shadow filter; without a glow it is an
        // offscreen buffer per eye per frame that draws exactly what a plain fill does.
        guard render.glow > 0.01 else {
            context.fill(shape, with: fill)
            return
        }
        context.drawLayer { layer in
            layer.addFilter(.shadow(
                color: settings.eyeColor(render.eyeHex).opacity(0.5 * render.glow * render.dim),
                radius: min(box.width, box.height) * 0.45
            ))
            layer.fill(shape, with: fill)
        }
    }

    /// The angry lid: a bar across the top of the eye, deep on the inner corner and barely
    /// there on the outer one. Overshoots the frame on every side because it is a subtraction —
    /// stopping it exactly on the edge leaves a hairline of eye above it.
    private func wedge(_ amount: Double, in frame: CGRect, inner: EyeWingShape.Side) -> Path {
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
}
