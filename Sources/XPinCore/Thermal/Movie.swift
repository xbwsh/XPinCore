import AVFoundation
import CoreText
import Foundation

private func rgb(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

/// Render the whole sensor field without cropping. The side panel shows
/// the configured regions or, for a plain recording, the whole field.
private struct MovieCanvas {
    static let width = 1152, height = 1024
    let scale: ThermalScale
    let duration: Int64
    let regions: [ThermalZone]
    let offsetUS: Int64
    let localTime: DateFormatter
    let ink: UInt32 = 0xf3f6fc, muted: UInt32 = 0x9baabb, line: UInt32 = 0x2d3541
    let peak: UInt32 = 0xff9965, center: UInt32 = 0x63dfec
    let sans = "PingFangSC-Medium", mono = "Menlo-Regular", number = "AvenirNext-DemiBold"

    init(scale: ThermalScale, archive: ThermalArchive, regions: [ThermalZone], offsetUS: Int64) {
        self.offsetUS = offsetUS
        self.regions = regions
        self.scale = scale
        duration = archive.durationUS
        localTime = DateFormatter()
        localTime.locale = Locale(identifier: "en_US_POSIX")
        localTime.dateFormat = "yyyy-MM-dd  HH:mm:ss.SSS"
    }

    func render(_ sample: C200Temperature, entry: ThermalArchive.Entry, index: Int, in c: CGContext) {
        let height = CGFloat(Self.height)
        func box(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: UInt32, _ r: CGFloat = 0) {
            c.setFillColor(rgb(color))
            let rect = CGRect(x: x, y: height - top - h, width: w, height: h)
            c.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
            c.fillPath()
        }
        @discardableResult
        func text(_ string: String, _ x: CGFloat, _ baseline: CGFloat, _ size: CGFloat, _ color: UInt32,
                  _ font: String, right: Bool = false) -> CGFloat {
            let face = CTFontCreateWithName(font as CFString, size, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): face,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): rgb(color)
            ]))
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            c.textPosition = CGPoint(x: right ? x - width : x, y: height - baseline)
            CTLineDraw(line, c)
            return width
        }
        func mark(_ x: CGFloat, _ top: CGFloat, isHot: Bool) {
            let y = height - top
            for (size, color) in [(CGFloat(5), UInt32(0x181929)), (2, isHot ? peak : center)] {
                c.setStrokeColor(rgb(color))
                c.setLineWidth(size)
                if isHot {
                    c.strokeEllipse(in: CGRect(x: x - 10, y: y - 10, width: 20, height: 20))
                } else {
                    for direction in [-1.0, 1.0] {
                        c.move(to: CGPoint(x: x + 4 * direction, y: y))
                        c.addLine(to: CGPoint(x: x + 13 * direction, y: y))
                        c.move(to: CGPoint(x: x, y: y + 4 * direction))
                        c.addLine(to: CGPoint(x: x, y: y + 13 * direction))
                    }
                    c.strokePath()
                }
            }
        }
        func value(_ n: Double, _ y: CGFloat, _ color: UInt32) {
            let w = text(String(format: "%.1f", n), 802, y, 72, ink, number)
            text("°C", 812 + w, y - 27, 28, color, number)
        }
        c.interpolationQuality = .high
        c.draw(scale.image(sample), in: CGRect(x: 0, y: 0, width: 768, height: Self.height))
        c.saveGState()
        c.clip(to: CGRect(x: 0, y: 0, width: 768, height: Self.height))
        let readings = regions.map { $0.box.stats(in: sample) }
        if regions.isEmpty {
            mark(386, 514, isHot: false)
            mark(CGFloat(sample.hotX * 4 + 2), CGFloat(sample.hotY * 4 + 2), isHot: true)
        }
        for (zone, stats) in zip(regions, readings) {
            let a = zone.box
            let x = CGFloat(a.x0 * 4), y = CGFloat(a.y0 * 4)
            let width = CGFloat(a.width * 4), h = CGFloat(a.height * 4)
            let field = CGRect(x: x, y: height - y - h, width: width, height: h)
            for (line, tint) in [(5.0, UInt32(0x151b28)), (2.5, zone.color)] {
                c.setLineWidth(line)
                c.setStrokeColor(rgb(tint))
                c.stroke(field)
            }
            let hot = stats.hottest
            let point = CGRect(x: CGFloat(hot.x * 4) - 6, y: height - CGFloat(hot.y * 4) - 10, width: 16, height: 16)
            for (line, tint) in [(5.0, UInt32(0x151b28)), (2.5, zone.color)] {
                c.setLineWidth(line)
                c.setStrokeColor(rgb(tint))
                c.strokeEllipse(in: point)
            }
            let label = String(format: "%d   %.1f °C", zone.number, stats.maxC)
            let left = min(x, 610), top = y >= 38 ? y - 36 : y
            box(left, top, 158, 36, 0x111723, 5)
            text(label, left + 9, top + 26, 20, zone.color, mono)
        }
        c.restoreGState()
        box(768, 0, 384, height, 0x10151e)
        c.saveGState()
        c.translateBy(x: 802, y: height - 31)
        let logoScale = 32 / ThermalBrand.bounds.height
        c.scaleBy(x: logoScale, y: -logoScale)
        c.translateBy(x: -ThermalBrand.bounds.minX, y: -ThermalBrand.bounds.minY)
        ThermalBrand.drawMark(in: c)
        c.restoreGState()
        text("XPin Thermal", 846, 60, 31, ink, number)
        text("InfiRay C200 Pro", 802, 101, 21, muted, number)
        text("192 × 256", 1118, 100, 18, muted, mono, right: true)
        box(802, 132, 316, 1, line)
        let elapsed = entry.elapsedUS + offsetUS
        text(durationLabel(elapsed), 802, 190, elapsed >= 3_600_000_000 ? 29 : 35, ink, mono)
        text("#\(index + 1)", 1118, 189, 18, muted, mono, right: true)
        box(802, 214, 316, 5, line, 2.5)
        box(802, 214, 316 * CGFloat(entry.elapsedUS) / CGFloat(duration), 5, peak, 2.5)
        let now = Date(timeIntervalSince1970: Double(entry.unixMS) / 1000)
        text(localTime.string(from: now), 802, 255, 19, muted, mono)

        if regions.isEmpty {
            mark(815, 318, isHot: true)
            text("全帧最高", 843, 326, 24, peak, sans)
            value(sample.maximum, 410, peak)
            text("X \(sample.hotX)    Y \(sample.hotY)", 804, 449, 18, muted, mono)
            mark(815, 509, isHot: false)
            text("中心点", 843, 517, 24, center, sans)
            value(sample.center, 600, center)
            text("X 96    Y 128", 804, 639, 18, muted, mono)
            box(802, 684, 316, 1, line)
            for (title, metric, pos) in [("全帧最低", sample.minimum, 744), ("全帧平均", sample.mean, 806)] {
                text(title, 802, CGFloat(pos), 22, muted, sans)
                text(String(format: "%.1f °C", metric), 1118, CGFloat(pos), 30, ink, number, right: true)
            }
        } else {
            let count = min(regions.count, 6)
            let step = min(210.0, CGFloat(regions.count > 6 ? 470 : 522) / CGFloat(count))
            text("测温框", 802, 307, 20, muted, sans)
            text("最高温  °C", 1118, 307, 20, muted, sans, right: true)
            for i in 0..<count {
                let zone = regions[i], reading = readings[i]
                let y = 330 + step * CGFloat(i)
                box(802, y, 316, 1, line)
                let size: CGFloat = step > 150 ? 28 : 22
                let row = y + size + 11
                let w = text(String(zone.number), 802, row, size, zone.color, number)
                // Constrain arbitrary user-provided names to their own column.
                c.saveGState()
                c.clip(to: CGRect(x: 810 + w, y: height - row - 8, width: 168 - w, height: size + 14))
                text(zone.name, 812 + w, row, size - 2, ink, sans)
                c.restoreGState()
                text(String(format: "%.1f", reading.maxC), 1118, row + 1,
                     step > 150 ? 45 : 32, zone.color, number, right: true)
                let detail = y + (step > 150 ? 94 : 65)
                text(String(format: "平均  %.1f°", reading.meanC), 802, detail, 19, muted, sans)
                text(String(format: "最低  %.1f°", reading.minC), 1118, detail, 19, muted, sans, right: true)
                if step >= 157 {
                    text("热点  X \(reading.hottest.x)   Y \(reading.hottest.y)", 802, y + 132, 18, zone.color, sans)
                }
            }
            if regions.count > count {
                text("其余 \(regions.count - count) 个框的最高温见画面", 802, 827, 17, muted, sans)
            }
        }
        box(802, 846, 316, 1, line)
        text("温度色标", 802, 899, 21, muted, sans)
        text("°C", 1118, 899, 21, muted, number, right: true)
        if let gradient = CGGradient(colorsSpace: ThermalScale.space, colors: ThermalScale.stops.map(rgb) as CFArray,
                                     locations: nil) {
            c.saveGState()
            c.addPath(CGPath(roundedRect: CGRect(x: 802, y: 82, width: 316, height: 18),
                             cornerWidth: 6, cornerHeight: 6, transform: nil))
            c.clip()
            c.drawLinearGradient(gradient, start: CGPoint(x: 802, y: 0), end: CGPoint(x: 1118, y: 0), options: [])
            c.restoreGState()
        }
        text(String(format: "%.0f", scale.low), 802, 980, 21, ink, mono)
        text(String(format: "%.0f", scale.high), 1118, 980, 21, ink, mono, right: true)
    }
}

enum ThermalMovie {
    // Offline export keeps H.264 encoding out of the live USB callback.
    static func export(from url: URL, to destination: URL, regions: [ThermalZone] = [],
                       firstFrameUS: Int64 = 0, progress: (Double) throws -> Void = { _ in }) throws {
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw Failure("文件已存在，请选择新的 MP4 文件名。")
        }
        let archive = try ThermalArchive(url: url)
        let n = archive.entries.count
        let scale = try archive.scan { i, _ in
            try progress(0.15 * Double(i + 1) / Double(n))
        }
        let canvas = MovieCanvas(scale: scale, archive: archive, regions: regions, offsetUS: firstFrameUS)
        let width = MovieCanvas.width, height = MovieCanvas.height
        let tmp = destination.deletingLastPathComponent().appendingPathComponent(".xpin-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
        writer.movieTimeScale = 1_000_000
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 4_500_000,
                AVVideoAllowFrameReorderingKey: false, AVVideoMaxKeyFrameIntervalDurationKey: 2
            ]
        ])
        input.mediaTimeScale = 1_000_000
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw Failure("此 Mac 无法创建 H.264 视频轨。") }
        writer.add(input)
        func time(_ us: Int64) -> CMTime { CMTime(value: us, timescale: 1_000_000) }
        guard writer.startWriting() else { throw writer.error ?? Failure("视频编码器无法启动。") }
        writer.startSession(atSourceTime: .zero)
        do {
            for (i, entry) in archive.entries.enumerated() {
                try progress(0.15 + 0.85 * Double(i) / Double(n))
                let waitUntil = ContinuousClock.now + .seconds(30)
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing, ContinuousClock.now < waitUntil else {
                        throw writer.error ?? Failure("视频编码超时。")
                    }
                    Thread.sleep(forTimeInterval: 0.003)
                }
                try autoreleasepool {
                    let sample = try archive.read(i)
                    var pixelBuffer: CVPixelBuffer?
                    let attrs = [kCVPixelBufferCGImageCompatibilityKey: true,
                                 kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
                    guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs, &pixelBuffer) == 0,
                          let buffer = pixelBuffer, CVPixelBufferLockBaseAddress(buffer, []) == 0 else {
                        throw Failure("无法分配热像视频缓冲区。")
                    }
                    do {
                        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                        guard let base = CVPixelBufferGetBaseAddress(buffer),
                              let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                                      space: ThermalScale.space, bitmapInfo: ThermalScale.bitmap) else {
                            throw Failure("无法绘制热像。")
                        }
                        canvas.render(sample, entry: entry, index: i, in: context)
                    }
                    var format: CMVideoFormatDescription?
                    var frame: CMSampleBuffer?
                    let next = i + 1 < n ? archive.entries[i + 1].elapsedUS : archive.durationUS
                    var timing = CMSampleTimingInfo(duration: time(next - entry.elapsedUS),
                                                    presentationTimeStamp: time(entry.elapsedUS), decodeTimeStamp: .invalid)
                    guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer,
                                                                       formatDescriptionOut: &format) == noErr,
                          let format,
                          CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer,
                                                                   formatDescription: format, sampleTiming: &timing,
                                                                   sampleBufferOut: &frame) == noErr,
                          let frame, input.append(frame) else {
                        throw writer.error ?? Failure("未能写入第 \(i + 1) 帧。")
                    }
                }
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: time(archive.durationUS))
            let done = DispatchSemaphore(value: 0)
            writer.finishWriting { done.signal() }
            guard done.wait(timeout: .now() + 120) == .success, writer.status == .completed else {
                throw writer.error ?? Failure("视频保存失败。原始热像记录仍可回放。")
            }
            try progress(1)
            try FileManager.default.moveItem(at: tmp, to: destination)
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
    }
}
