import Combine
import Foundation

typealias ThermalReceiver = @Sendable (CameraFrame) -> Void

/// One USB reader regardless of how many tests, region editors or windows
/// subscribe. Slow SwiftUI updates never queue piles of matrices on the main actor.
final class ThermalSource: @unchecked Sendable {
    typealias Input = @Sendable (DispatchSemaphore, @escaping ThermalReceiver) throws -> Void
    typealias Receiver = @Sendable (Result<CameraFrame, Failure>) -> Void
    static let shared = ThermalSource { stop, receive in
        try capture(stop: stop, onFrame: receive)
    }

    private let input: Input
    private let hardware = DispatchQueue(label: "com.xpin.thermal.reader", qos: .userInitiated)
    private let queue = DispatchQueue(label: "com.xpin.thermal.subscribers", qos: .userInitiated)
    private var current: DispatchSemaphore?
    private var listeners: [UUID: Receiver] = [:]

    init(input: @escaping Input) { self.input = input }

    func observe(_ id: UUID, receive: @escaping Receiver) {
        queue.sync {
            listeners[id] = receive
            guard current == nil else { return }
            let stop = DispatchSemaphore(value: 0)
            current = stop
            hardware.async { [self] in
                do {
                    try input(stop) { [self] frame in
                        queue.sync {
                            guard current === stop else { return }
                            for listener in listeners.values { listener(.success(frame)) }
                        }
                    }
                } catch {
                    queue.sync {
                        guard current === stop else { return }
                        current = nil
                        let callbacks = listeners.values
                        listeners.removeAll()
                        for listener in callbacks { listener(.failure(Failure(error.localizedDescription))) }
                    }
                }
            }
        }
    }

    // Drains the last callback before a track is closed, paused or removed.
    func remove(_ id: UUID) {
        queue.sync {
            listeners[id] = nil
            if listeners.isEmpty {
                current?.signal()
                current = nil
            }
        }
    }
}

struct ThermalUpdate: Sendable {
    let frame: CameraFrame
    let values: [RegionStats]
    let count: Int
    let elapsed: Int64
    let record: ThermalRecord?
}

/// Track is touched only by serial delivery, or after remove() has drained it.
private final class ThermalSink: @unchecked Sendable {
    let track: ThermalTrack?
    let zones: [ThermalZone]
    let peaks: ThermalPeakBuffer?
    private let lock = NSLock()
    private var pending: Result<ThermalUpdate, Failure>?
    private var failed = false

    init(track: ThermalTrack?, zones: [ThermalZone], peaks: ThermalPeakBuffer?) {
        self.track = track
        self.zones = zones
        self.peaks = peaks
    }

    func enqueue(_ result: Result<CameraFrame, Failure>) -> Bool {
        guard !failed else { return false }
        let event: Result<ThermalUpdate, Failure>
        do {
            let frame = try result.get()
            let values = zones.map { $0.box.stats(in: frame.reading) }
            if let track, try !track.append(frame, stats: values) { return false }
            peaks?.append(values.map(\.maxC), at: frame.received)
            event = .success(ThermalUpdate(frame: frame, values: values, count: track?.count ?? 0,
                                           elapsed: track?.lastUS ?? 0, record: track?.record))
        } catch {
            failed = true
            event = .failure(Failure(error.localizedDescription))
        }
        return lock.withLock {
            defer { pending = event }
            return pending == nil
        }
    }

    func take() -> Result<ThermalUpdate, Failure>? {
        lock.withLock {
            defer { pending = nil }
            return pending
        }
    }
}

@MainActor
public final class ThermalSession: ObservableObject {
    enum State: Equatable { case off, preview, recording, paused, unavailable }
    @Published private(set) var state = State.off
    @Published private(set) var boxes: [ThermalZone] = []
    @Published private(set) var latest: ThermalUpdate?
    @Published private(set) var problem: String?
    @Published public private(set) var record: ThermalRecord?
    public var enabled: Bool { !boxes.isEmpty }
    public var regionCount: Int { boxes.count }
    public var regionNames: [String] { boxes.map(\.name) }
    @Published private(set) var sampledPeaks: [Double]?
    private var peaks: ThermalPeakBuffer?
    var samplingPeaks: Bool { peaks != nil }
    public var issue: String? { problem }
    public var recording: Bool { state == .recording }
    public var hasCapture: Bool { record != nil }
    public var active: Bool { track != nil }
    private let source: ThermalSource
    private let token = UUID()
    let layout: ThermalLayout
    private var sink: ThermalSink?
    private var track: ThermalTrack?
    private var activeSince: Date?
    private var accumulated: Double = 0
    private var previewVisible = false

    public convenience init() { self.init(source: .shared, layout: .shared) }

    init(source: ThermalSource, layout: ThermalLayout) {
        self.source = source
        self.layout = layout
    }

    deinit { source.remove(token) }

    func configure(_ zones: [ThermalZone]) throws {
        guard !active, ThermalZone.valid(zones) else { throw Failure("当前无法更换测温框。") }
        boxes = zones
        problem = nil
    }

    func preview() {
        guard !active else { return }
        previewVisible = true
        observe(preview: true)
    }

    public func closePreview() {
        // A page may disappear after begin() has already replaced its preview
        // with a recording, or reported why that recording could not start.
        guard previewVisible else { return }
        previewVisible = false
        guard !active else { return }
        disconnect()
        state = .off
        problem = nil
    }

    public func restore(_ saved: ThermalRecord?) {
        guard !active else { return }
        record = saved
    }

    public func begin(in root: URL?, id: UUID, at start: Date, resumingAt segment: Date? = nil,
                      samplePeaks: Bool = false) {
        guard !active else { return }
        record = nil
        latest = nil
        problem = nil
        guard enabled else { closePreview(); return }
        guard let root else {
            closePreview()
            problem = "本地记录目录不可用，本次未录制热像。"
            return
        }
        previewVisible = false
        track = ThermalTrack(root: root, id: id, start: start, zones: boxes)
        peaks = samplePeaks ? ThermalPeakBuffer() : nil
        accumulated = 0
        activeSince = segment ?? start
        if let segment { track?.resume(at: segment, elapsed: 0) }
        observe(preview: false)
    }

    public func takePeaks(at sampleTime: Date) -> [Double]? {
        guard let peaks else { return nil }
        let result = peaks.take(through: sampleTime)
        sampledPeaks = result
        return result
    }

    private func observe(preview: Bool) {
        let listener = ThermalSink(track: preview ? nil : track, zones: preview ? [] : boxes,
                                   peaks: preview ? nil : peaks)
        sink = listener
        problem = nil
        latest = nil
        state = preview ? .preview : .recording
        source.observe(token) { [weak self] event in
            if listener.enqueue(event) {
                Task { @MainActor [weak self] in self?.consume(listener) }
            }
        }
    }

    private func consume(_ listener: ThermalSink) {
        guard listener === sink, let event = listener.take() else { return }
        switch event {
        case .success(let update):
            if record == nil, let file = update.record { record = file }
            latest = update
        case .failure(let failure):
            disconnect()
            problem = failure.localizedDescription
            state = .unavailable
        }
    }

    func retry() {
        if let track, let activeSince {
            guard state == .unavailable else { return }
            track.resume(at: activeSince, elapsed: accumulated)
            observe(preview: false)
        } else if previewVisible { preview() }
    }

    private func disconnect() {
        source.remove(token)
        if let listener = sink, case .failure(let failure) = listener.take() {
            problem = failure.localizedDescription
        }
        if let record = track?.record { self.record = record }
        sink = nil
        latest = nil
    }

    public func pause(elapsed: Double) {
        guard active, activeSince != nil else { return }
        disconnect()
        activeSince = nil
        accumulated = elapsed
        state = .paused
    }

    public func resume(at date: Date, elapsed: Double) {
        guard let track, activeSince == nil else { return }
        track.resume(at: date, elapsed: elapsed)
        accumulated = elapsed
        activeSince = date
        observe(preview: false)
    }

    public func stop(at end: Date = Date(), elapsed: Double? = nil) {
        previewVisible = false
        disconnect()
        let duration = elapsed ?? (accumulated + (activeSince.map { end.timeIntervalSince($0) } ?? 0))
        do { try track?.finish(elapsed: duration) }
        catch { problem = "封存热像时出错，已保留写入的帧。\(error.localizedDescription)" }
        track = nil
        peaks = nil
        sampledPeaks = nil
        activeSince = nil
        state = .off
    }
}
