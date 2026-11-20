import Foundation

public struct TempRecord: Identifiable, Codable, Equatable {
    public var id: UUID
    public let timestamp: Date
    public let cpu: Double?
    public let gpu: Double?
    public let battery: Double?
    public let fanRPM: Int?
    
    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        cpu: Double?,
        gpu: Double?,
        battery: Double?,
        fanRPM: Int? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.cpu = cpu
        self.gpu = gpu
        self.battery = battery
        self.fanRPM = fanRPM
    }
    
    enum CodingKeys: String, CodingKey {
        case id, timestamp, cpu, gpu, battery, fanRPM
    }
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        timestamp = try container.decode(Date.self, forKey: .timestamp)
        cpu = try container.decodeIfPresent(Double.self, forKey: .cpu)
        gpu = try container.decodeIfPresent(Double.self, forKey: .gpu)
        battery = try container.decodeIfPresent(Double.self, forKey: .battery)
        fanRPM = try container.decodeIfPresent(Int.self, forKey: .fanRPM)
    }
}
