import Foundation
import Darwin

/// The device supplies the observation time. The receiver must not reinterpret
/// the delivery time of a batch as the observation time of each of its rows.
public struct HarmonyBatteryObservation: Sendable {
    public let text: String
    public let sampledAt: Date
    public let clock: Clock

    /// Reuse the same device clock after moving to a single verified HDC read.
    /// Only accept a time inside that read's request/response window.
    public struct Clock: Sendable {
        fileprivate let zone: String
        fileprivate let offset: TimeInterval

        public func time(in response: String, requestedAt: Date, receivedAt: Date) -> Date? {
            guard let stamp = HarmonyBatteryObservation.deviceTime(in: response, zone: zone) else { return nil }
            let time = stamp.addingTimeInterval(offset)
            return (time >= requestedAt && time <= receivedAt) ? time : nil
        }
    }

    public static func deviceTime(in text: String, zone: String) -> Date? {
        guard zone.range(of: #"^[+-][0-9]{4}$"#, options: .regularExpression) != nil,
              let line = text.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("Current time:") }) else { return nil }
        let stamp = line.dropFirst("Current time:".count).trimmingCharacters(in: .whitespaces)
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.calendar = Calendar(identifier: .gregorian)
        parser.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"
        parser.isLenient = false
        return parser.date(from: stamp + " " + zone)
    }
}

/// A single, foreground HDC shell. No files, background services, reconnects,
/// or changes to the phone. Run hidumper directly. Some builds omit fields
/// when its output is captured in a shell variable. The clock advances independently
/// of when Wi-Fi delivers stdout. Recheck identity inside every response.
struct HarmonyBatteryStream {
    static let command = """
        sleep 0.001 2>/dev/null || exit
        zone=$(date +%z) || exit
        start=$(date +%s%3N) || exit
        [ "${#start}" = 13 ] || exit
        echo "XPIN_CLOCK=$start $zone" || exit
        next=$start
        while :; do
            bm get -u || exit
            hidumper -s BatteryService -a -i || exit
            end=$(date +%s%3N) || exit
            echo
            echo "XPIN_END=$end" || exit
            next=$((next+1000))
            waitms=$((next-end))
            if [ "$waitms" -le 0 ]; then
                next=$end
            elif [ "$waitms" -le 1000 ]; then
                sleep "$(printf '%d.%03d' $((waitms/1000)) $((waitms%1000)))" || exit
            else
                exit
            fi
        done
        """

    private let expected: String
    private let started: Date
    private var zone: String?
    private var previousEnd: Date?
    private var previousObservation: Date?
    private var verified = false
    private var deviceStart: Date?
    private var offset: TimeInterval = 0
    private var buffer = Data()
    private var text = ""

    init(expected: String, started: Date) {
        self.expected = expected
        self.started = started
    }

    private func deviceDate(_ stamp: Substring) throws -> Date {
        guard stamp.count == 13, let ms = Int64(stamp), ms > 0 else { throw CommandError.failed("鸿蒙时间戳不可用") }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    // Preserve partial UTF-8 and handle multiple delayed responses in one read.
    mutating func receive(_ data: Data, at now: Date,
                          emit: (HarmonyBatteryObservation) throws -> Void) throws {
        buffer.append(data)
        let invalid = CommandError.failed("鸿蒙电池采样缺少有效时间或身份")
        guard buffer.count <= 65536 else { throw invalid }
        while let end = buffer.firstIndex(of: 10) {
            guard let line = String(data: buffer[..<end], encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) else { throw invalid }
            buffer.removeSubrange(...end)
            if line.hasPrefix("XPIN_CLOCK=") {
                let fields = line.dropFirst("XPIN_CLOCK=".count).split(separator: " ")
                guard fields.count == 2, deviceStart == nil else { throw invalid }
                let origin = try deviceDate(fields[0])
                deviceStart = origin
                // Prefer the device's own UTC clock if the start stamp lies
                // inside the launch/arrival window. Otherwise anchor its elapsed
                // time at launch. A delayed packet must never move later samples.
                if origin < started || origin > now { offset = started.timeIntervalSince(origin) }
                zone = String(fields[1])
                text = ""
            } else if line.hasPrefix("XPIN_END=") {
                let sent = try deviceDate(line.dropFirst("XPIN_END=".count))
                guard let deviceStart, let zone, verified,
                      let stamp = HarmonyBatteryObservation.deviceTime(in: text, zone: zone),
                      stamp >= deviceStart, stamp <= sent, sent.timeIntervalSince(stamp) < 3.5,
                      stamp > (previousEnd ?? .distantPast) else { throw invalid }
                // A small wall-clock adjustment can put even a verified
                // reading ahead of the receiver. The end marker must have
                // been sent before it arrived. Use that bound only when the
                // current offset is impossible, never to smooth a delay.
                let ahead = sent.addingTimeInterval(offset).timeIntervalSince(now)
                if ahead > 0 {
                    guard ahead <= 1 else { throw invalid }
                    offset = now.timeIntervalSince(sent)
                }
                let time = stamp.addingTimeInterval(offset)
                guard time >= started, now.timeIntervalSince(time) <= 10,
                      time <= now, time > (previousObservation ?? .distantPast) else { throw invalid }
                previousEnd = sent
                previousObservation = time
                verified = false
                try emit(HarmonyBatteryObservation(text: text, sampledAt: time, clock: .init(zone: zone, offset: offset)))
                text = ""
            } else if deviceStart != nil {
                if line.count == 64, line.allSatisfy(\.isHexDigit) {
                    guard !verified, line.lowercased() == expected else { throw invalid }
                    verified = true
                    continue
                }
                // A missing delimiter must not combine two samples or expose
                // identity text to a consumer of battery measurements.
                if line.hasPrefix("Current time:") && text.contains("Current time:") { throw invalid }
                text += line + "\n"
                guard text.utf8.count <= 16384 else { throw invalid }
            }
        }
    }

    static func open(_ executable: URL, arguments: [String], expected: String, timeout: Double)
        throws -> AsyncThrowingStream<HarmonyBatteryObservation, Error> {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let start = Date()
        try process.run()
        let input = pipe.fileHandleForReading
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(12)) { sink in
            sink.onTermination = { _ in
                if process.isRunning { process.terminate() }
            }
            DispatchQueue(label: "XPinCore.hdc.battery", qos: .userInitiated).async {
                defer {
                    if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
                    try? input.close()
                }
                var reader = Self(expected: expected, started: start)
                var bytes = [UInt8](repeating: 0, count: 8192)
                var fd = pollfd(fd: input.fileDescriptor, events: Int16(POLLIN), revents: 0)
                var deadline = ProcessInfo.processInfo.systemUptime + timeout
                do {
                    while true {
                        let remaining = deadline - ProcessInfo.processInfo.systemUptime
                        guard remaining > 0 else { throw CommandError.timeout }
                        let ready = poll(&fd, 1, Int32(ceil(remaining * 1000)))
                        if ready < 0 && errno == EINTR { continue }
                        guard ready > 0 else { throw CommandError.timeout }
                        let n = Darwin.read(fd.fd, &bytes, bytes.count)
                        if n < 0 && errno == EINTR { continue }
                        guard n > 0 else { sink.finish(); return }
                        try reader.receive(Data(bytes.prefix(n)), at: Date()) { sample in
                            deadline = ProcessInfo.processInfo.systemUptime + timeout
                            if case .terminated = sink.yield(sample) { throw CancellationError() }
                        }
                    }
                } catch { sink.finish(throwing: error) }
            }
        }
    }
}
