import Foundation

@inline(__always)
func measureUs(_ name: String, iterations: Int, budgetUs: Double? = nil, block: () -> Void) -> Double {
    for _ in 0..<min(10, max(1, iterations / 10)) { block() }
    let start = DispatchTime.now().uptimeNanoseconds
    for _ in 0..<iterations {
        block()
    }
    let elapsedNs = DispatchTime.now().uptimeNanoseconds - start
    let totalMs = Double(elapsedNs) / 1_000_000.0
    let perOpUs = Double(elapsedNs) / 1_000.0 / Double(iterations)
    let budgetStr: String
    if let budget = budgetUs {
        let passed = perOpUs <= budget
        budgetStr = " [budget <= \(Int(budget)) us: \(passed ? "PASS" : "WARN")]"
    } else {
        budgetStr = ""
    }
    let paddedName = name.padding(toLength: 46, withPad: " ", startingAt: 0)
    print(String(
        format: "%@ | total: %7.2f ms | per-op: %8.3f µs (%d iters)%@",
        paddedName as NSString,
        totalMs,
        perOpUs,
        iterations,
        budgetStr as NSString
    ))
    return perOpUs
}

func verifyCorrectnessAndRunBenchmarks() {
    print("=== MacFanControl Performance & Regression Suite ===")
    let strideSize = MemoryLayout<TempRecord>.stride
    print("TempRecord MemoryLayout.stride: \(strideSize) bytes (target: 16 bytes)")
    precondition(strideSize == 16, "Expected TempRecord stride to be 16 bytes, got \(strideSize)")

    // 1. SMC Microbenchmarks
    let cache = SMCSensorCache()
    var prev = FanSnapshot(fans: [], cpuTemp: nil, gpuTemp: nil, batteryTemp: nil, timestamp: Date())
    if let first = cache.readSnapshot(includeFanDetails: true, tempScope: .all, previous: prev) {
        prev = first
    }
    print("Detected fans: \(prev.fans.count), CPU: \(String(describing: prev.cpuTemp)), GPU: \(String(describing: prev.gpuTemp)), Batt: \(String(describing: prev.batteryTemp))")

    _ = measureUs("SMC readSnapshot (UI full: details+all)", iterations: 500) {
        if let s = cache.readSnapshot(includeFanDetails: true, tempScope: .all, previous: prev) {
            prev = s
        }
    }
    _ = measureUs("SMC readSnapshot (UI fast 3/4: no-details+all)", iterations: 500) {
        if let s = cache.readSnapshot(includeFanDetails: false, tempScope: .all, previous: prev) {
            prev = s
        }
    }
    _ = measureUs("SMC readSnapshot (BG: no-details+cpuOnly)", iterations: 500) {
        if let s = cache.readSnapshot(includeFanDetails: false, tempScope: .cpuOnly, previous: prev) {
            prev = s
        }
    }
    _ = measureUs("SMC readSnapshot (BG: no-details+none)", iterations: 500) {
        if let s = cache.readSnapshot(includeFanDetails: false, tempScope: .none, previous: prev) {
            prev = s
        }
    }

    // 2. History Binary Encoding/Decoding & Legacy Migration Correctness
    let baseTime = floor(Date().addingTimeInterval(-12 * 3600).timeIntervalSince1970)
    let baseDate = Date(timeIntervalSince1970: baseTime)
    var records: [TempRecord] = []
    records.reserveCapacity(1440)
    for i in 0..<1440 {
        records.append(TempRecord(
            timestamp: baseDate.addingTimeInterval(Double(i) * 30.0),
            cpu: 45.0 + Double(i % 35) * 0.7,
            gpu: 42.0 + Double(i % 30) * 0.6,
            battery: 33.0 + Double(i % 10) * 0.3,
            fanRPM: (i % 17 == 0) ? nil : (1200 + (i % 40) * 100)
        ))
    }

    var binaryData = Data()
    let binEncodeUs = measureUs("History binary encode (1440 records)", iterations: 1000, budgetUs: 100) {
        binaryData = TempHistoryStore.encodeBinary(records, includeHeader: true)
    }
    print("History binary payload size (1440 records): \(binaryData.count) bytes")
    precondition(binaryData.count == 8 + 1440 * 16, "Unexpected binary payload size")

    var decodedRecords: [TempRecord] = []
    let binDecodeUs = measureUs("History binary decode (1440 records)", iterations: 1000, budgetUs: 100) {
        decodedRecords = TempHistoryStore.decodeBinary(binaryData, cutoff: nil) ?? []
    }
    precondition(decodedRecords == records, "Binary round-trip mismatch!")

    let batch10 = Array(records.suffix(10))
    _ = measureUs("History binary delta batch (10 records)", iterations: 5000, budgetUs: 5) {
        _ = TempHistoryStore.encodeBinary(batch10, includeHeader: false)
    }

    // Verify legacy JSON decode compatibility (with extra "id" field)
    let legacyJSON = """
    [{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","timestamp":788880000,"cpu":54.32,"gpu":61.89,"battery":33.04,"fanRPM":2450}]
    """.data(using: .utf8)!
    let legacyDecoded = try! JSONDecoder().decode([TempRecord].self, from: legacyJSON)
    precondition(legacyDecoded.count == 1 && legacyDecoded[0].cpu == 54.3 && legacyDecoded[0].gpu == 61.9 && legacyDecoded[0].fanRPM == 2450, "Legacy JSON migration mismatch")

    // 3. CSV Export Verification & Benchmark
    let iso = ISO8601DateFormatter()
    let sampleCheck = Array(records.prefix(25))
    var expectedLines = ["timestamp,cpu_c,gpu_c,battery_c,fan_rpm"]
    for rec in sampleCheck {
        let ts = iso.string(from: rec.timestamp)
        let cpu = rec.cpu.map { String(format: "%.1f", $0) } ?? ""
        let gpu = rec.gpu.map { String(format: "%.1f", $0) } ?? ""
        let batt = rec.battery.map { String(format: "%.1f", $0) } ?? ""
        let rpm = rec.fanRPM.map { "\($0)" } ?? ""
        expectedLines.append("\(ts),\(cpu),\(gpu),\(batt),\(rpm)")
    }
    let expectedCSV = expectedLines.joined(separator: "\n")
    let actualCSV = TempRecord.exportCSV(sampleCheck)
    precondition(actualCSV == expectedCSV, "CSV output mismatch!\nExpected:\n\(expectedCSV.prefix(300))\nActual:\n\(actualCSV.prefix(300))")

    let csvUs = measureUs("CSV export generation (1440 records)", iterations: 1000, budgetUs: 250) {
        _ = TempRecord.exportCSV(records)
    }

    print(String(format: "Verified correctness: binary encode=%.2f µs, decode=%.2f µs, CSV=%.2f µs — ALL CHECKS PASSED.", binEncodeUs, binDecodeUs, csvUs))
}

@main
struct PerfBenchmarkMain {
    static func main() {
        verifyCorrectnessAndRunBenchmarks()
    }
}
