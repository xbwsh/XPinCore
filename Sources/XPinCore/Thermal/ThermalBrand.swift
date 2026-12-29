import CoreGraphics

/// The three folded faces of the XPin mark, in the same 1024-point design
/// coordinates as PerfTest and ChargeTest. The caller supplies a top-left origin.
enum ThermalBrand {
    static let bounds = CGRect(x: 210.5, y: 89, width: 621.5, height: 650)

    static func color(_ hex: Int, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }

    static func drawMark(in c: CGContext) {
        func facet(_ shade: Int, _ points: [(CGFloat, CGFloat)]) {
            c.beginPath()
            c.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            c.closePath()
            c.setFillColor(color(shade))
            c.fillPath()
        }
        // Overlap hidden edges slightly to avoid light seams at small sizes.
        facet(0xffae4f, [(319.5, 153), (466, 89), (546.6, 293.3), (558, 281),
                        (622, 263), (625, 263), (629, 266), (642, 334), (564, 345),
                        (520, 408), (421, 408)])
        facet(0xff772d, [(515, 409), (564, 341), (794, 313), (832, 425.5),
                        (806, 489), (613, 493), (646, 587), (610, 667),
                        (520, 653), (485, 575)])
        facet(0xd73b20, [(269, 393), (333.5, 349), (397.6, 349), (419, 403),
                        (519, 403), (551, 494), (381, 739), (272, 693),
                        (210.5, 589), (342.5, 470), (302, 470)])
    }
}
