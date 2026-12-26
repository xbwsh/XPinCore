import Foundation
import Testing
@testable import XPinCore

private let identity = String(repeating: "c", count: 64)
private let base = Date(timeIntervalSince1970: 1_700_000_000)
private let clockLine = "XPIN_CLOCK=1700000000000 +0800\r\n"

private func response(_ second: Int, id: String = identity) -> String {
    "\(id)\r\nBatteryService\nCurrent time: 2023-11-15 06:13:\(20 + second).100\ncapacity: 75 \n" +
        "XPIN_END=\(1_700_000_000_130 + 1000 * second)\r\n"
}

@Test func delayedBatteryBurstsKeepDeviceTimingAndActualGaps() throws {
    var stream = HarmonyBatteryStream(expected: identity, started: base.addingTimeInterval(-0.1))
    var rows = [Date]()
    let data = Data((clockLine + response(0) + response(1) + response(2)).utf8)
    // A late first packet followed by several coalesced rows, with arbitrary
    // byte boundaries. An RTT midpoint would put the third row in the future.
    for part in [data.prefix(71), data.dropFirst(71)] {
        try stream.receive(part, at: base.addingTimeInterval(2.22)) { rows.append($0.sampledAt) }
    }
    try stream.receive(Data(response(4).utf8), at: base.addingTimeInterval(4.21)) { rows.append($0.sampledAt) }
    #expect(rows.count == 4)
    #expect(rows.map { Int(($0.timeIntervalSince(base) * 1000).rounded()) } == [100,1100,2100,4100])
}

@Test func phoneClockOffsetDoesNotShiftIntervals() throws {
    for skew in [-7200.0, 7200.0] {
        let started = base.addingTimeInterval(skew)
        var stream = HarmonyBatteryStream(expected: identity, started: started)
        var rows = [Date]()
        try stream.receive(Data((clockLine + response(0) + response(1)).utf8),
                           at: started.addingTimeInterval(1.5)) { rows.append($0.sampledAt) }
        #expect(rows.map { Int(($0.timeIntervalSince(started) * 1000).rounded()) } == [100, 1100])
    }
}

@Test func pollingAfterStreamingUsesOnlyVerifiedDeviceTimesInsideTheRead() throws {
    let start = base.addingTimeInterval(-0.85)
    var stream = HarmonyBatteryStream(expected: identity, started: start)
    var last: HarmonyBatteryObservation?
    try stream.receive(Data((clockLine + response(0)).utf8), at: start.addingTimeInterval(0.55)) { last = $0 }
    let first = try #require(last)
    let request = first.sampledAt.addingTimeInterval(1.02)
    let delivery = first.sampledAt.addingTimeInterval(1.757)
    let reply = response(1).replacingOccurrences(of: "21.100", with: "21.403")
    let mapped = try #require(first.clock.time(in: reply, requestedAt: request, receivedAt: delivery))
    #expect(Int((mapped.timeIntervalSince(first.sampledAt) * 1000).rounded()) == 1303)
    for invalid in [response(0), response(2), "capacity: 57", "Current time: bad"] {
        #expect(first.clock.time(in: invalid, requestedAt: request, receivedAt: delivery) == nil)
    }
}

@Test func boundedClockCorrectionPreservesTheActualSamplesAndGaps() throws {
    var stream = HarmonyBatteryStream(expected: identity, started: base.addingTimeInterval(-0.1))
    var rows = [Date]()
    let input = [(clockLine + response(0), 0.2), (response(1), 1.3),
                 (response(2), 1.76), (response(3) + response(4), 4.8), (response(7), 7.1)]
    for (packet, arrival) in input {
        try stream.receive(Data(packet.utf8), at: base.addingTimeInterval(arrival)) { rows.append($0.sampledAt) }
    }
    // 370 ms clock lead measured at the end marker, then two batched
    // observations and two genuinely missing seconds. Never stretch a batch.
    #expect(rows.map { Int(($0.timeIntervalSince(base) * 1000).rounded()) } == [100, 1100, 1730, 2730, 3730, 6730])
}

@Test func correctionCannotReorderSamplesOrAdmitLargeFutureJumps() throws {
    let reordered = response(0).replacingOccurrences(of: "20.100", with: "20.700")
        .replacingOccurrences(of: "1700000000130", with: "1700000000830")
    for (packet, arrival) in [(reordered, 0.15), (response(3), 0.98)] {
        var stream = HarmonyBatteryStream(expected: identity, started: base)
        try stream.receive(Data((clockLine + response(0)).utf8), at: base.addingTimeInterval(0.14)) { _ in }
        #expect(throws: CommandError.self) {
            try stream.receive(Data(packet.utf8), at: base.addingTimeInterval(arrival)) {
                _ in Issue.record("invalid sample")
            }
        }
    }
}

@Test func batteryStreamRejectsWrongIdentityStaleOrInvalidClocks() throws {
    for invalid in [response(0), response(1, id: String(repeating: "d", count: 64)),
                    identity + "\n" + response(1), identity + "\nCurrent time: 2023-11-15 06:13:20.800\n" + response(1, id: ""),
                    response(1, id: ""), response(1).replacingOccurrences(of: "Current time:", with: "Unknown time:"),
                    response(1).replacingOccurrences(of: "1700000001130", with: "1700000001000"),
                    response(8), clockLine + response(1)] {
        var stream = HarmonyBatteryStream(expected: identity, started: base)
        var count = 0
        try stream.receive(Data((clockLine + response(0)).utf8), at: base.addingTimeInterval(0.3)) { _ in count += 1 }
        #expect(throws: CommandError.self) {
            try stream.receive(Data(invalid.utf8), at: base.addingTimeInterval(2)) { _ in count += 1 }
        }
        #expect(count == 1)
    }
    var expired = HarmonyBatteryStream(expected: identity, started: base)
    try expired.receive(Data(clockLine.utf8), at: base) { _ in Issue.record("unexpected sample") }
    #expect(throws: CommandError.self) {
        try expired.receive(Data(response(0).utf8), at: base.addingTimeInterval(12)) { _ in Issue.record("stale sample") }
    }
}
