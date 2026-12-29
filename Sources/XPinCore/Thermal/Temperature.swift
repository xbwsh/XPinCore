import Foundation

struct C200Temperature: Sendable {
    let center, minimum, maximum, mean: Double
    let hotX, hotY: Int
    let pixels: Data

    func temperature(x: Int, y: Int) -> Double? {
        guard (0..<C200Decoder.width).contains(x), (0..<C200Decoder.height).contains(y) else { return nil }
        let i = pixels.startIndex + 2 * (y * C200Decoder.width + x)
        return Self.celsius(Int(pixels[i]) | Int(pixels[i + 1]) << 8)
    }

    static func celsius(_ value: Int) -> Double { Double(value * 10 - 27315) / 100 }
}

/// The C200 Pro presents a 640×480 packed YUY2 buffer. Only the first
/// 10 + 192×256×2 logical bytes of a marked buffer carry temperatures.
/// Neither the video data nor the unused tail is a source of readings.
struct C200Decoder {
    static let width = 192, height = 256
    static let rowBytes = 640 * 2
    private static let marker: [UInt8] = [255, 0, 255, 0, 255, 0, 255, 0, 255, 0]
    static let payloadBytes = width * height * 2
    private var previous: Data?

    mutating func read(_ bytes: UnsafeRawBufferPointer, stride: Int) -> C200Temperature? {
        let length = Self.marker.count + Self.payloadBytes
        let lastRow = (length - 1) / Self.rowBytes
        let lastBytes = length - lastRow * Self.rowBytes
        guard let base = bytes.baseAddress, stride >= Self.rowBytes,
              bytes.count >= lastBytes, stride <= (bytes.count - lastBytes) / lastRow,
              bytes.starts(with: Self.marker) else { return nil }

        // Ignore CoreVideo row padding, even when it changes between callbacks.
        var payload = Data(capacity: Self.payloadBytes)
        for row in 0...lastRow {
            let start = row == 0 ? Self.marker.count : 0
            let end = row == lastRow ? lastBytes : Self.rowBytes
            let ptr = base.advanced(by: row * stride + start).assumingMemoryBound(to: UInt8.self)
            payload.append(ptr, count: end - start)
        }
        guard payload != previous, let reading = Self.decode(payload) else { return nil }
        previous = payload
        return reading
    }

    static func decode(_ payload: Data) -> C200Temperature? {
        guard payload.count == payloadBytes else { return nil }
        return payload.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> C200Temperature? in
            func value(_ i: Int) -> Int { Int(raw[2*i]) | (Int(raw[2*i + 1]) << 8) }
            let celsius = C200Temperature.celsius
            let count = Self.width * Self.height
            var low = Int.max, high = Int.min, total = 0, hot = 0
            for i in 0..<count {
                let k = value(i)
                // Decikelvin, allowing half a step at the -20 and 550 °C limits.
                guard (2531...8232).contains(k) else { return nil }
                total += k
                low = min(low, k)
                if k > high { high = k; hot = i }
            }
            return C200Temperature(
                center: celsius(value((Self.height / 2) * Self.width + Self.width / 2)),
                minimum: celsius(low), maximum: celsius(high),
                mean: Double(total) / Double(count * 10) - 273.15,
                hotX: hot % Self.width, hotY: hot / Self.width, pixels: payload
            )
        }
    }
}
