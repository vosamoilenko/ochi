import SwiftUI

struct NotchShape: Shape {
    var flare: CGFloat = Token.Metric.panelFlare
    var bottomRadius: CGFloat = Token.Metric.panelRadius
    var isClosed = true

    func path(in rect: CGRect) -> Path {
        let flare = min(self.flare, rect.width / 2, rect.height / 2)
        let bottom = min(self.bottomRadius, rect.width / 2, rect.height / 2)

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))

        path.addQuadCurve(
            to: CGPoint(x: rect.minX + flare, y: rect.minY + flare),
            control: CGPoint(x: rect.minX + flare, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.minX + flare, y: rect.maxY - bottom))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + flare + bottom, y: rect.maxY),
            control: CGPoint(x: rect.minX + flare, y: rect.maxY)
        )

        path.addLine(to: CGPoint(x: rect.maxX - flare - bottom, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - flare, y: rect.maxY - bottom),
            control: CGPoint(x: rect.maxX - flare, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - flare, y: rect.minY + flare))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - flare, y: rect.minY)
        )

        if isClosed { path.closeSubpath() }
        return path
    }
}
