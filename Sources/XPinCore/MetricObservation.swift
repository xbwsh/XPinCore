import Foundation

public enum ObservationQuality: String, Codable, Sendable {
    case valid, zero, missing, unsupported, denied, invalidFormat, warming, timeout, stale, gap
}

public struct MetricDescriptor: Codable, Sendable {
    public let name, source, scope, rawUnit, unit: String
    public init(_ name: String, source: String, scope: String, rawUnit: String, unit: String) {
        self.name = name
        self.source = source
        self.scope = scope
        self.rawUnit = rawUnit
        self.unit = unit
    }
}

public struct MetricObservation: Codable, Sendable {
    public let descriptor: MetricDescriptor
    public let sequence: Int
    public let value: Double?
    public let quality: ObservationQuality
    public let deviceNS: Int64?
    public let received: Date?
    public let uncertainty, validFor: Double?
    public var arrivalOnly: Bool { deviceNS == nil }
    public init(_ descriptor: MetricDescriptor, sequence: Int, value: Double?, quality: ObservationQuality,
                deviceNS: Int64? = nil, received: Date? = nil, uncertainty: Double? = nil, validFor: Double? = nil) {
        self.descriptor = descriptor
        self.sequence = sequence
        self.value = value
        self.quality = quality
        self.deviceNS = deviceNS
        self.received = received
        self.uncertainty = uncertainty
        self.validFor = validFor
    }
}
