import CoreGraphics
import Foundation

struct ThermalScale: Equatable {
    static let stops: [UInt32] = [
        0x060b23, 0x241549, 0x4e1c82, 0x812286, 0xb42b69, 0xe54741,
        0xfa7721, 0xffac25, 0xffdd51, 0xfff6b0, 0xffffff
    ]
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    let low, high: Double
    private let palette: [UInt32]
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.low == rhs.low && lhs.high == rhs.high }

    init(minimum: Double, maximum: Double) {
        // Rounded, stable limits. Narrow scenes retain at least 10 degrees of range.
        let middle = (minimum + maximum) / 2
        let bottom = floor(min(minimum - 1, middle - 5) / 2) * 2
        let top = ceil(max(maximum + 1, middle + 5) / 2) * 2
        low = bottom
        high = top
        let start = max(2531, Int((bottom + 273.15) * 10))
        let end = min(8232, Int((top + 273.15) * 10) + 1)
        var table = [UInt32](repeating: 0xff000000 | Self.stops[0], count: 8233)
        if start <= end {
            for raw in start...end {
                let t = (C200Temperature.celsius(raw) - bottom) / (top - bottom)
                table[raw] = Self.color(t)
            }
        }
        if end < 8232 {
            for raw in (end + 1)...8232 { table[raw] = 0xffffffff }
        }
        palette = table
    }

    static func color(_ fraction: Double) -> UInt32 {
        let value = max(0, min(1, fraction)) * Double(stops.count - 1)
        let i = min(stops.count - 2, Int(value))
        let t = value - Double(i)
        var color: UInt32 = 0xff000000
        for shift in [0, 8, 16] {
            let a = Double((stops[i] >> shift) & 255)
            let b = Double((stops[i + 1] >> shift) & 255)
            color |= UInt32((a + (b - a) * t).rounded()) << shift
        }
        return color
    }

    func image(_ value: C200Temperature) -> CGImage {
        let width = C200Decoder.width, height = C200Decoder.height
        var colors = Data(count: width * height * 4)
        colors.withUnsafeMutableBytes { dst in
            let ptr = dst.bindMemory(to: UInt32.self)
            value.pixels.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                for i in 0..<ptr.count {
                    ptr[i] = palette[Int(src[i * 2]) | (Int(src[i * 2 + 1]) << 8)]
                }
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: Self.space, bitmapInfo: CGBitmapInfo(rawValue: Self.bitmap),
                       provider: CGDataProvider(data: colors as CFData)!, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)!
    }
}

func durationLabel(_ us: Int64) -> String {
    let ms = us / 1000, seconds = ms / 1000
    let time = String(format: "%02lld:%02lld.%03lld", (seconds / 60) % 60, seconds % 60, ms % 1000)
    return seconds >= 3600 ? String(format: "%02lld:", seconds / 3600) + time : time
}
