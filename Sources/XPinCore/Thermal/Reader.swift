import AVFoundation
import Foundation
import IOKit
import C200USB

private func findCamera() throws -> (io_service_t, AVCaptureDevice) {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS
    else { throw Failure("无法读取 USB 设备列表。") }
    defer { IOObjectRelease(iterator) }
    var matches = [io_service_t]()
    defer { for device in matches { IOObjectRelease(device) } }
    while case let entry = IOIteratorNext(iterator), entry != 0 {
        func property(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        guard property("idVendor") as? Int == 0x12d1, property("idProduct") as? Int == 0x4323,
              property("USB Vendor Name") as? String == "Iray", property("USB Product Name") as? String == "MCamera"
        else { IOObjectRelease(entry); continue }
        matches.append(entry)
    }
    guard !matches.isEmpty else {
        throw Failure("未发现 Iray MCamera (12d1:4323)。请在 C200 Pro 的「系统设置 → USB 模式」选择「USB 相机」并重新接线。")
    }
    guard matches.count == 1 else { throw Failure("检测到多台同型号热像仪。目前仅支持连接一台热像仪。") }
    let type: AVCaptureDevice.DeviceType
    if #available(macOS 14, *) { type = .external } else { type = .externalUnknown }
    let cameras = AVCaptureDevice.DiscoverySession(deviceTypes: [type], mediaType: .video, position: .unspecified)
        .devices.filter { $0.manufacturer == "Iray" && $0.modelID.hasSuffix("VendorID_4817 ProductID_17187") }
    guard cameras.count == 1, let camera = cameras.first else {
        throw Failure("USB 已连接，macOS 未找到唯一匹配的 Iray 视频接口。不会打开其他相机。")
    }
    return (matches.removeFirst(), camera)
}

private func authorize() throws {
    if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
        let done = DispatchSemaphore(value: 0)
        AVCaptureDevice.requestAccess(for: .video) { _ in done.signal() }
        guard done.wait(timeout: .now() + 120) == .success else { throw Failure("等待相机授权超时。") }
    }
    guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
        throw Failure("请在 macOS「隐私与安全性 → 相机」允许当前应用读取相机。")
    }
}

private final class Reader: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private var decoder = C200Decoder()
    private var lastPTS = CMTime.invalid
    private let clock = ContinuousClock()
    private let onFrame: (CameraFrame) throws -> Void
    private(set) var error: Error?
    private(set) var lastReading: ContinuousClock.Instant?
    private(set) var firstReading: ContinuousClock.Instant?
    private(set) var count = 0
    private(set) var delivered = 0

    init(onFrame: @escaping (CameraFrame) throws -> Void) { self.onFrame = onFrame }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = clock.now, received = Date()
        delivered += 1
        let pts = sample.presentationTimeStamp
        guard error == nil, sample.isValid, sample.dataReadiness == .ready, pts.isNumeric,
              !lastPTS.isValid || pts > lastPTS, let image = sample.imageBuffer,
              CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_422YpCbCr8_yuvs,
              CVPixelBufferGetWidth(image) == 640, CVPixelBufferGetHeight(image) == 480,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return }
        let bytes = UnsafeRawBufferPointer(start: base, count: CVPixelBufferGetDataSize(image))
        guard let row = decoder.read(bytes, stride: CVPixelBufferGetBytesPerRow(image)) else { return }
        lastPTS = pts
        if firstReading == nil { firstReading = now }
        lastReading = now
        count += 1
        do { try onFrame(CameraFrame(time: now, received: received, reading: row)) }
        catch { self.error = error }
    }
}

@discardableResult
func capture(stop: DispatchSemaphore, seconds: Int? = nil,
             onFrame: @escaping (CameraFrame) throws -> Void) throws -> (delivered: Int, count: Int) {
    guard ThermalRelay.participating, seconds == nil else {
        return try directCapture(stop: stop, seconds: seconds, onFrame: onFrame)
    }
    // Require each app to have explicit camera permission, even if another
    // local instance already owns AVFoundation.
    let (device, _) = try findCamera()
    IOObjectRelease(device)
    try authorize()
    return try ThermalRelay().run(stop: stop, onFrame: onFrame) { send in
        try directCapture(stop: stop, seconds: nil, onFrame: send)
    }
}

private func directCapture(stop: DispatchSemaphore, seconds: Int?,
                           onFrame: @escaping (CameraFrame) throws -> Void) throws -> (delivered: Int, count: Int) {
    let (service, camera) = try findCamera()
    defer { IOObjectRelease(service) }
    guard let format = camera.formats.first(where: {
        let dims = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
        return dims.width == 640 && dims.height == 480 &&
            CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_422YpCbCr8_yuvs
    }) else { throw Failure("此机型未提供原生 640 × 480 YUY2 传输。") }
    guard !camera.isInUseByAnotherApplication else { throw Failure("热像仪正在被其他应用使用。") }
    try authorize()
    // Keep the transport format unchanged for the entire capture. Another
    // process may take the camera between discovery and opening the input.
    let input: AVCaptureDeviceInput
    do {
        input = try AVCaptureDeviceInput(device: camera)
        try camera.lockForConfiguration()
    } catch {
        throw Failure("无法打开热像仪，请检查连接并关闭其他占用它的程序。\(error.localizedDescription)")
    }
    defer { camera.unlockForConfiguration() }
    let rc = C200QueryStream(service)
    guard rc == kIOReturnSuccess else { throw Failure(String(format: "读取 USB 视频参数失败 (0x%08x)。", rc)) }

    let session = AVCaptureSession(), output = AVCaptureVideoDataOutput()
    let queue = DispatchQueue(label: "com.xpin.c200.temperature")
    let reader = Reader(onFrame: onFrame)
    session.beginConfiguration()
    guard session.canAddInput(input) else { throw Failure("无法使用热像仪输入。") }
    session.addInput(input)
    guard session.canSetSessionPreset(.vga640x480) else { throw Failure("当前系统不支持此传输格式。") }
    session.sessionPreset = .vga640x480
    camera.activeFormat = format
    guard session.canAddOutput(output) else { throw Failure("无法使用原始温度帧。") }
    session.addOutput(output)
    output.videoSettings = [:] // Native bytes only. Color conversion would destroy the payload.
    output.alwaysDiscardsLateVideoFrames = true
    output.setSampleBufferDelegate(reader, queue: queue)
    session.commitConfiguration()

    session.startRunning()
    let clock = ContinuousClock(), start = clock.now
    var issue: Error?
    while stop.wait(timeout: .now() + 0.05) == .timedOut {
        let (first, last, error) = queue.sync { (reader.firstReading, reader.lastReading, reader.error) }
        if error != nil { break }
        if !camera.isConnected || !session.isRunning {
            issue = Failure("热像仪已断开或采集停止。")
            break
        }
        if let last {
            if clock.now - last >= .seconds(4) {
                issue = Failure("4 秒没有新的温度数据，已停止输出。")
                break
            }
        } else if clock.now - start >= .seconds(10) {
            issue = Failure("未收到有效温度帧。请确认处于 USB 相机模式，重插热像仪后重试。")
            break
        }
        if let first, let seconds, clock.now - first >= .seconds(seconds) { break }
    }
    session.stopRunning()
    output.setSampleBufferDelegate(nil, queue: nil)
    return try queue.sync {
        if let error = reader.error ?? issue { throw error }
        return (reader.delivered, reader.count)
    }
}
