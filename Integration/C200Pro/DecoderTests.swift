import Foundation

@main
struct DecoderTests {
    static func main() {
        let cols = 192, rows = 256, byteCount = 10 + 2 * rows * cols
        let center = cols * (rows / 2) + cols / 2
        var decoder = C200Decoder()
        func read(_ data: [UInt8], stride: Int = 1280) -> C200Temperature? {
            data.withUnsafeBytes { decoder.read($0, stride: stride) }
        }
        var frame = [UInt8](repeating: 0, count: byteCount)
        func put(_ i: Int, _ value: UInt16) {
            frame[10 + 2*i] = UInt8(truncatingIfNeeded: value)
            frame[11 + 2*i] = UInt8(value >> 8)
        }
        for i in 0..<5 { frame[i * 2] = 255 }
        for i in 0..<(rows * cols) { put(i, 3000) }
        put(0, 2800)
        put(center, 3100)
        put(cols * rows - 1, 3200)

        precondition(read([]) == nil && read(Array(frame.dropLast())) == nil)
        precondition(read(frame, stride: 1279) == nil && read(frame, stride: .max) == nil)
        frame[8] = 0
        precondition(read(frame) == nil)
        frame[8] = 255
        let result = read(frame)!
        precondition(result.center == 36.85 && result.minimum == 6.85 && result.maximum == 46.85)
        precondition(result.hotX == 191 && result.hotY == 255)
        precondition(abs(result.mean - (26.85 + 10.0 / 49152)) < 1e-9)

        // Identical temperature planes with changed padding or tail must not count again.
        precondition(read(frame + [42, 43, 44]) == nil)
        func padded() -> [UInt8] {
            var bytes = [UInt8](repeating: 0xaa, count: 1344 * 480)
            for i in frame.indices { bytes[(i / 1280) * 1344 + i % 1280] = frame[i] }
            return bytes
        }
        precondition(read(padded(), stride: 1344) == nil)
        put(center, 3101)
        precondition(read(padded(), stride: 1344)?.center == 36.95)
        for invalid: UInt16 in [0, 2530, 8233, .max] {
            put(640, invalid)
            precondition(read(frame) == nil)
        }
        put(640, 3000)
        precondition(read(frame) == nil)
        put(640, 2600)
        precondition(read(frame)?.minimum == -13.15)
        print("PASS C200 Pro · 帧头、长度、行填充、温度换算、热点、无效读数与重复帧")
    }
}
