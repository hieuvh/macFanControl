import Foundation

/// Cache-line-friendly 16-byte temperature & fan RPM sample (4 records per 64-byte cache line).
/// Stores temperatures in `0.1°C` `Int16` fixed-point and RPM in `UInt16`, reducing struct size by 82% (16B vs 88B).
public struct TempRecord: Identifiable, Codable, Equatable, Sendable {
    internal static let nilTemp: Int16 = .min
    internal static let nilRPM: UInt16 = .max

    public let timestamp: Date
    internal let cpuTenths: Int16
    internal let gpuTenths: Int16
    internal let batteryTenths: Int16
    internal let rawFanRPM: UInt16

    @inline(__always)
    public var id: TimeInterval {
        timestamp.timeIntervalSinceReferenceDate
    }

    @inline(__always)
    public var cpu: Double? {
        cpuTenths == Self.nilTemp ? nil : Double(cpuTenths) / 10.0
    }

    @inline(__always)
    public var gpu: Double? {
        gpuTenths == Self.nilTemp ? nil : Double(gpuTenths) / 10.0
    }

    @inline(__always)
    public var battery: Double? {
        batteryTenths == Self.nilTemp ? nil : Double(batteryTenths) / 10.0
    }

    @inline(__always)
    public var fanRPM: Int? {
        rawFanRPM == Self.nilRPM ? nil : Int(rawFanRPM)
    }

    @inline(__always)
    private static func encodeTemp(_ value: Double?) -> Int16 {
        guard let v = value, v.isFinite else { return nilTemp }
        let scaled = (v * 10.0).rounded()
        let clamped = min(max(scaled, Double(Int16.min + 1)), Double(Int16.max))
        return Int16(clamped)
    }

    @inline(__always)
    private static func encodeRPM(_ value: Int?) -> UInt16 {
        guard let v = value, v >= 0 else { return nilRPM }
        return UInt16(min(v, Int(UInt16.max - 1)))
    }

    public init(
        timestamp: Date = Date(),
        cpu: Double?,
        gpu: Double?,
        battery: Double?,
        fanRPM: Int? = nil
    ) {
        self.timestamp = timestamp
        self.cpuTenths = Self.encodeTemp(cpu)
        self.gpuTenths = Self.encodeTemp(gpu)
        self.batteryTenths = Self.encodeTemp(battery)
        self.rawFanRPM = Self.encodeRPM(fanRPM)
    }

    internal init(
        timestamp: Date,
        cpuTenths: Int16,
        gpuTenths: Int16,
        batteryTenths: Int16,
        rawFanRPM: UInt16
    ) {
        self.timestamp = timestamp
        self.cpuTenths = cpuTenths
        self.gpuTenths = gpuTenths
        self.batteryTenths = batteryTenths
        self.rawFanRPM = rawFanRPM
    }

    // MARK: - Legacy JSON Backward Compatibility

    enum CodingKeys: String, CodingKey {
        case timestamp, cpu, gpu, battery, fanRPM
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = try container.decode(Date.self, forKey: .timestamp)
        cpuTenths = Self.encodeTemp(try container.decodeIfPresent(Double.self, forKey: .cpu))
        gpuTenths = Self.encodeTemp(try container.decodeIfPresent(Double.self, forKey: .gpu))
        batteryTenths = Self.encodeTemp(try container.decodeIfPresent(Double.self, forKey: .battery))
        rawFanRPM = Self.encodeRPM(try container.decodeIfPresent(Int.self, forKey: .fanRPM))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(timestamp, forKey: .timestamp)
        try container.encodeIfPresent(cpu, forKey: .cpu)
        try container.encodeIfPresent(gpu, forKey: .gpu)
        try container.encodeIfPresent(battery, forKey: .battery)
        try container.encodeIfPresent(fanRPM, forKey: .fanRPM)
    }

    // MARK: - Zero-Formatter Single-Allocation CSV Builder

    public static func exportCSV(_ records: [TempRecord]) -> String {
        let header = "timestamp,cpu_c,gpu_c,battery_c,fan_rpm"
        guard !records.isEmpty else { return header }

        var buf: [UInt8] = []
        buf.reserveCapacity(header.utf8.count + records.count * 44)
        buf.append(contentsOf: header.utf8)

        for rec in records {
            buf.append(UInt8(ascii: "\n"))
            appendISO8601UTC(rec.timestamp, to: &buf)
            buf.append(UInt8(ascii: ","))
            appendTenths(rec.cpuTenths, to: &buf)
            buf.append(UInt8(ascii: ","))
            appendTenths(rec.gpuTenths, to: &buf)
            buf.append(UInt8(ascii: ","))
            appendTenths(rec.batteryTenths, to: &buf)
            buf.append(UInt8(ascii: ","))
            if rec.rawFanRPM != nilRPM {
                appendUInt(Int(rec.rawFanRPM), to: &buf)
            }
        }

        return String(decoding: buf, as: UTF8.self)
    }

    @inline(__always)
    private static func appendTenths(_ tenths: Int16, to buf: inout [UInt8]) {
        guard tenths != nilTemp else { return }
        var val = Int(tenths)
        if val < 0 {
            buf.append(UInt8(ascii: "-"))
            val = -val
        }
        appendUInt(val / 10, to: &buf)
        buf.append(UInt8(ascii: "."))
        buf.append(UInt8(ascii: "0") &+ UInt8(val % 10))
    }

    @inline(__always)
    private static func appendUInt(_ value: Int, to buf: inout [UInt8]) {
        if value < 10 {
            buf.append(UInt8(ascii: "0") &+ UInt8(value))
            return
        }
        var digits: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0)
        var n = value
        var count = 0
        withUnsafeMutableBytes(of: &digits) { ptr in
            while n > 0 && count < 6 {
                ptr[count] = UInt8(ascii: "0") &+ UInt8(n % 10)
                n /= 10
                count += 1
            }
            while count > 0 {
                count -= 1
                buf.append(ptr[count])
            }
        }
    }

    @inline(__always)
    private static func appendTwoDigits(_ val: Int, to buf: inout [UInt8]) {
        buf.append(UInt8(ascii: "0") &+ UInt8(val / 10))
        buf.append(UInt8(ascii: "0") &+ UInt8(val % 10))
    }

    /// Howard Hinnant `civil_from_days` UTC RFC-3339 / ISO-8601 formatter (`YYYY-MM-DDTHH:MM:SSZ`).
    @inline(__always)
    private static func appendISO8601UTC(_ date: Date, to buf: inout [UInt8]) {
        let secs = Int64(floor(date.timeIntervalSince1970))
        var days = secs / 86_400
        var rem = secs % 86_400
        if rem < 0 {
            rem += 86_400
            days -= 1
        }

        let hour = Int(rem / 3600)
        rem %= 3600
        let minute = Int(rem / 60)
        let second = Int(rem % 60)

        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        var y = Int(yoe + era * 400)
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = Int(doy - (153 * mp + 2) / 5 + 1)
        let m = Int(mp + (mp < 10 ? 3 : -9))
        if m <= 2 { y += 1 }

        buf.append(UInt8(ascii: "0") &+ UInt8((y / 1000) % 10))
        buf.append(UInt8(ascii: "0") &+ UInt8((y / 100) % 10))
        buf.append(UInt8(ascii: "0") &+ UInt8((y / 10) % 10))
        buf.append(UInt8(ascii: "0") &+ UInt8(y % 10))
        buf.append(UInt8(ascii: "-"))
        appendTwoDigits(m, to: &buf)
        buf.append(UInt8(ascii: "-"))
        appendTwoDigits(d, to: &buf)
        buf.append(UInt8(ascii: "T"))
        appendTwoDigits(hour, to: &buf)
        buf.append(UInt8(ascii: ":"))
        appendTwoDigits(minute, to: &buf)
        buf.append(UInt8(ascii: ":"))
        appendTwoDigits(second, to: &buf)
        buf.append(UInt8(ascii: "Z"))
    }
}
