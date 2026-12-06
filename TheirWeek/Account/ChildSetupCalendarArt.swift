import SwiftUI

/// Small folded-paper calendar from the family setup illustration.
struct ChildSetupCalendarArt: View {
    var compact = false

    var body: some View {
        Canvas { canvas, size in
            var drawing = canvas
            drawing.scaleBy(x: size.width / (compact ? 100 : 146), y: size.height / 100)
            if compact {
                // Crop to the paper and rings in the header's square artboard.
                drawing.translateBy(x: -5, y: -2)
            }
            var shadow = drawing
            if !compact {
                shadow.addFilter(.shadow(color: .black.opacity(0.20), radius: 4, x: 0, y: 5))
            }
            shadow.drawLayer { layer in
                var back = Path()
                back.move(to: CGPoint(x: 16, y: 36))
                back.addQuadCurve(to: CGPoint(x: 23, y: 29), control: CGPoint(x: 17, y: 29))
                back.addLine(to: CGPoint(x: 79, y: 24))
                back.addLine(to: CGPoint(x: 89, y: 77))
                back.addLine(to: CGPoint(x: 20, y: 87))
                back.addQuadCurve(to: CGPoint(x: 7, y: 78), control: CGPoint(x: 5, y: 88))
                back.closeSubpath()
                layer.fill(back, with: .linearGradient(Gradient(colors: [
                    Color(red: 0.47, green: 0.56, blue: 0.44), Color(red: 0.74, green: 0.78, blue: 0.65)
                ]), startPoint: CGPoint(x: 12, y: 76), endPoint: CGPoint(x: 47, y: 56)))

                layer.translateBy(x: 13, y: 29)
                layer.rotate(by: .degrees(-9))
                let page = paperOutline
                layer.fill(page, with: .linearGradient(Gradient(colors: [
                    Color(red: 0.99, green: 0.97, blue: 0.93), Color(red: 0.94, green: 0.90, blue: 0.84),
                    Color(red: 0.99, green: 0.97, blue: 0.93)
                ]), startPoint: .zero, endPoint: CGPoint(x: 85, y: 75)))
                // A little grain preserves the paper finish at every display scale.
                var grain = Path()
                for i in 0..<90 {
                    let x = 6 + (i * 31) % 69
                    let y = 6 + (i * 17) % 56
                    grain.move(to: CGPoint(x: x, y: y))
                    grain.addLine(to: CGPoint(x: Double(x) + 1.3, y: Double(y) - 0.2))
                }
                layer.stroke(grain, with: .color(.brown.opacity(0.12)), lineWidth: 0.55)
                band(in: &layer, y: 21, colors: [Color(red: 0.28, green: 0.45, blue: 0.65), Color(red: 0.41, green: 0.56, blue: 0.74)])
                band(in: &layer, y: 40, colors: [Color(red: 0.54, green: 0.64, blue: 0.49), Color(red: 0.68, green: 0.74, blue: 0.59)])

                var fold = Path()
                fold.move(to: CGPoint(x: 69, y: 68))
                fold.addQuadCurve(to: CGPoint(x: 72, y: 58), control: CGPoint(x: 73, y: 65))
                fold.addQuadCurve(to: CGPoint(x: 82, y: 51), control: CGPoint(x: 72, y: 53))
                fold.addQuadCurve(to: CGPoint(x: 80, y: 59), control: CGPoint(x: 84, y: 57))
                fold.closeSubpath()
                layer.fill(fold, with: .linearGradient(Gradient(colors: [
                    Color(white: 0.60), Color(red: 0.92, green: 0.88, blue: 0.81), Color(white: 0.98)
                ]), startPoint: CGPoint(x: 73, y: 61), endPoint: CGPoint(x: 78, y: 65)))
                for x in [17.0, 55.0] { ring(in: &layer, at: x) }
            }

            guard !compact else { return }
            let lavender = GraphicsContext.Shading.color(Color(red: 0.72, green: 0.47, blue: 0.85))
            var doodle = Path()
            doodle.move(to: CGPoint(x: 111, y: 14))
            for p in [CGPoint(x: 116, y: 29), CGPoint(x: 101, y: 20), CGPoint(x: 120, y: 20),
                      CGPoint(x: 104, y: 31), CGPoint(x: 111, y: 14)] { doodle.addLine(to: p) }
            doodle.move(to: CGPoint(x: 125, y: 11)); doodle.addLine(to: CGPoint(x: 129, y: 5))
            doodle.move(to: CGPoint(x: 132, y: 16)); doodle.addLine(to: CGPoint(x: 140, y: 12))
            drawing.stroke(doodle, with: lavender, style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }

    private var paperOutline: Path {
        var path = Path()
        path.move(to: CGPoint(x: 9, y: 0))
        path.addLine(to: CGPoint(x: 73, y: 0))
        path.addQuadCurve(to: CGPoint(x: 82, y: 10), control: CGPoint(x: 82, y: 0))
        path.addLine(to: CGPoint(x: 82, y: 53))
        path.addQuadCurve(to: CGPoint(x: 69, y: 68), control: CGPoint(x: 82, y: 62))
        path.addLine(to: CGPoint(x: 9, y: 68))
        path.addQuadCurve(to: CGPoint(x: 0, y: 60), control: CGPoint(x: 0, y: 68))
        path.addLine(to: CGPoint(x: 0, y: 9))
        path.addQuadCurve(to: CGPoint(x: 9, y: 0), control: CGPoint(x: 0, y: 0))
        path.closeSubpath()
        return path
    }

    private func band(in drawing: inout GraphicsContext, y: CGFloat, colors: [Color]) {
        let rect = CGRect(x: 12, y: y, width: 61, height: 12)
        drawing.fill(Path(roundedRect: rect, cornerRadius: 6), with: .linearGradient(
            Gradient(colors: colors), startPoint: CGPoint(x: 11, y: y + 12), endPoint: CGPoint(x: 72, y: y)))
    }

    private func ring(in drawing: inout GraphicsContext, at x: CGFloat) {
        drawing.fill(Path(ellipseIn: CGRect(x: x - 4.4, y: 5, width: 8, height: 6)), with: .color(Color(white: 0.19)))
        var loop = Path()
        loop.move(to: CGPoint(x: x - 5, y: -1))
        loop.addCurve(to: CGPoint(x: x + 3.2, y: -7), control1: CGPoint(x: x - 5, y: -10), control2: CGPoint(x: x, y: -12))
        loop.addQuadCurve(to: CGPoint(x: x, y: 7), control: CGPoint(x: x + 7, y: 4))
        let pen = StrokeStyle(lineWidth: 4.2, lineCap: .round)
        drawing.stroke(loop, with: .linearGradient(Gradient(colors: [
            Color(red: 0.90, green: 0.79, blue: 0.97), Color(red: 0.70, green: 0.54, blue: 0.82),
            Color(red: 0.48, green: 0.35, blue: 0.58)
        ]), startPoint: CGPoint(x: x - 5, y: -8), endPoint: CGPoint(x: x + 4, y: 6)), style: pen)
    }
}
