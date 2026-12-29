import CoreGraphics
import Foundation
import ImageIO

@main
struct ThermalIcon {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func main() {
        let out = URL(fileURLWithPath: CommandLine.arguments[1])
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
                let url = out.appendingPathComponent(name)
                let target = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
                CGImageDestinationAddImage(target, icon(pixels: size * scale), nil)
                precondition(CGImageDestinationFinalize(target))
            }
        }
    }

    /// Like the sibling apps, supply a full-bleed square. macOS applies its own mask.
    static func icon(pixels: Int) -> CGImage {
        let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let scale = CGFloat(pixels) / 1024
        c.scaleBy(x: scale, y: scale)
        c.translateBy(x: 0, y: 1024)
        c.scaleBy(x: 1, y: -1)

        let paper = [ThermalBrand.color(0xfffaf6), ThermalBrand.color(0xffeadc)]
        let tint = CGGradient(colorsSpace: space, colors: paper as CFArray, locations: nil)!
        c.drawLinearGradient(tint, start: CGPoint(x: 512, y: 0), end: CGPoint(x: 512, y: 1024), options: [])
        let light = [ThermalBrand.color(0xffffff, alpha: 0.9), ThermalBrand.color(0xfff7e9, alpha: 0)]
        let glow = CGGradient(colorsSpace: space, colors: light as CFArray, locations: nil)!
        let center = CGPoint(x: 450, y: 313)
        c.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: 700, options: [])

        c.saveGState()
        c.setShadow(offset: CGSize(width: 9 * scale, height: -50 * scale), blur: 58 * scale,
                    color: ThermalBrand.color(0xb33c16, alpha: 0.19))
        c.beginTransparencyLayer(auxiliaryInfo: nil)
        ThermalBrand.drawMark(in: c)
        c.endTransparencyLayer()
        c.restoreGState()

        // The bottom line is a trace, a charging cable, or a temperature gauge.
        let ink = ThermalBrand.color(0xb13213)
        c.setStrokeColor(ink)
        c.setFillColor(ink)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        c.setLineWidth(pixels <= 32 ? 34 : 26)
        func line(_ x: CGFloat, _ y: CGFloat, _ end: CGFloat, _ bottom: CGFloat) {
            c.move(to: CGPoint(x: x, y: y))
            c.addLine(to: CGPoint(x: end, y: bottom))
            c.strokePath()
        }
        line(189, 832, pixels <= 32 ? 565 : 582, 832)
        line(pixels <= 32 ? 765 : 744, 832, 835, 832)

        // The stem and bulb are one silhouette at 16/32 px. At larger sizes
        // leave room for the inner column and the outline around the bulb.
        let small = pixels <= 32
        let r: CGFloat = small ? 53 : 37
        let radius: CGFloat = small ? 71 : 54
        let centerX: CGFloat = 663
        let centerY: CGFloat = 878
        let angle = acos(r / radius)
        let joinY = centerY - radius * sin(angle)
        c.setLineWidth(24)
        c.move(to: CGPoint(x: centerX - r, y: joinY))
        c.addArc(center: CGPoint(x: centerX, y: 776), radius: r, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
        c.addArc(center: CGPoint(x: centerX, y: centerY), radius: radius,
                 startAngle: -angle, endAngle: .pi + angle, clockwise: false)
        c.closePath()
        if small {
            c.fillPath()
            c.setStrokeColor(paper[0])
            c.setFillColor(paper[0])
        } else {
            c.strokePath()
        }
        let bulb: CGFloat = small ? 32 : 23
        c.fillEllipse(in: CGRect(x: centerX - bulb, y: centerY - bulb, width: bulb * 2, height: bulb * 2))
        c.setLineWidth(small ? 30 : 18)
        line(centerX, 878, centerX, small ? 777 : 795)
        return c.makeImage()!
    }
}
