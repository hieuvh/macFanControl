import Foundation
import os

/// Background batched, compact binary 12-hour temperature and RPM history store.
/// Uses a 16-byte fixed-stride binary format (`temp_history.bin`) with O(1) append flushes
/// and seamless one-time migration from legacy `temp_history.json` / `UserDefaults`.
final class TempHistoryStore {
    private static let magic: (UInt8, UInt8, UInt8, UInt8) = (0x4D, 0x46, 0x43, 0x48) // "MFCH"
    private static let formatVersion: UInt8 = 1
    private static let headerSize = 8
    private static let recordStride = 16
    /// Compact the append-log once on-disk record count exceeds 18h (~2,160 samples = 34.5 KB)
    private static let compactionThresholdRecords = 2160

    private let ioQueue = DispatchQueue(label: "com.utility.macfancontrol.history", qos: .background)
    private let legacyDefaultsKey = "tempHistory"
    private let maxAge: TimeInterval = 12 * 3600
    private let flushInterval: TimeInterval = 5 * 60

    private var cachedRecords: [TempRecord]?
    private var pendingRecords: [TempRecord] = []
    private var lastFlushTime: Date = Date()

    private lazy var storageDirectory: URL? = {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = appSupport.appendingPathComponent("macFanControl", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private lazy var binaryFileURL: URL? = storageDirectory?.appendingPathComponent("temp_history.bin")
    private lazy var legacyJSONFileURL: URL? = storageDirectory?.appendingPathComponent("temp_history.json")

    func loadAll(completion: @escaping ([TempRecord]) -> Void) {
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            let state = PerfLog.signposter.beginInterval("History.LoadAll")
            let records = self.loadAndMergeOnQueue(keepCache: true)
            PerfLog.signposter.endInterval("History.LoadAll", state)
            DispatchQueue.main.async {
                completion(records)
            }
        }
    }

    func append(_ record: TempRecord, isWindowVisible: Bool, completion: (([TempRecord]) -> Void)? = nil) {
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            self.pendingRecords.append(record)
            let shouldFlushToDisk = record.timestamp.timeIntervalSince(self.lastFlushTime) >= self.flushInterval
                || self.pendingRecords.count >= 10

            if isWindowVisible {
                let records = self.loadAndMergeOnQueue(keepCache: true)
                if shouldFlushToDisk {
                    self.flushPendingOrRewriteOnQueue(fullRecords: records, pendingBatch: nil)
                    self.lastFlushTime = record.timestamp
                }
                if let completion = completion {
                    DispatchQueue.main.async {
                        completion(records)
                    }
                }
            } else if shouldFlushToDisk {
                let batch = self.pendingRecords
                self.pendingRecords.removeAll(keepingCapacity: true)
                self.cachedRecords = nil
                self.flushPendingOrRewriteOnQueue(fullRecords: nil, pendingBatch: batch)
                self.lastFlushTime = record.timestamp
            }
        }
    }

    func flushAsync() {
        ioQueue.async { [weak self] in
            guard let self = self, !self.pendingRecords.isEmpty else { return }
            if self.cachedRecords != nil {
                let records = self.loadAndMergeOnQueue(keepCache: true)
                self.flushPendingOrRewriteOnQueue(fullRecords: records, pendingBatch: nil)
            } else {
                let batch = self.pendingRecords
                self.pendingRecords.removeAll(keepingCapacity: true)
                self.flushPendingOrRewriteOnQueue(fullRecords: nil, pendingBatch: batch)
            }
            self.lastFlushTime = Date()
        }
    }

    func flushSync() {
        ioQueue.sync {
            guard !pendingRecords.isEmpty else { return }
            let batch = pendingRecords
            pendingRecords.removeAll(keepingCapacity: false)
            cachedRecords = nil
            flushPendingOrRewriteOnQueue(fullRecords: nil, pendingBatch: batch)
            lastFlushTime = Date()
        }
    }

    func releaseMemoryCache() {
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            if !self.pendingRecords.isEmpty {
                let batch = self.pendingRecords
                self.pendingRecords.removeAll(keepingCapacity: false)
                self.cachedRecords = nil
                self.flushPendingOrRewriteOnQueue(fullRecords: nil, pendingBatch: batch)
                self.lastFlushTime = Date()
            } else {
                self.cachedRecords = nil
            }
        }
    }

    // MARK: - Binary Encoding & Decoding

    internal static func encodeBinary(_ records: [TempRecord], includeHeader: Bool) -> Data {
        let prefix = includeHeader ? headerSize : 0
        var data = Data(count: prefix + records.count * recordStride)
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            if includeHeader {
                base[0] = magic.0
                base[1] = magic.1
                base[2] = magic.2
                base[3] = magic.3
                base[4] = formatVersion
                base[5] = 0
                base[6] = 0
                base[7] = 0
            }
            var offset = prefix
            for rec in records {
                var tsBits = rec.timestamp.timeIntervalSinceReferenceDate.bitPattern.littleEndian
                var cpu = rec.cpuTenths.littleEndian
                var gpu = rec.gpuTenths.littleEndian
                var batt = rec.batteryTenths.littleEndian
                var rpm = rec.rawFanRPM.littleEndian

                memcpy(base.advanced(by: offset), &tsBits, 8)
                memcpy(base.advanced(by: offset + 8), &cpu, 2)
                memcpy(base.advanced(by: offset + 10), &gpu, 2)
                memcpy(base.advanced(by: offset + 12), &batt, 2)
                memcpy(base.advanced(by: offset + 14), &rpm, 2)
                offset += recordStride
            }
        }
        return data
    }

    internal static func decodeBinary(_ data: Data, cutoff: Date?) -> [TempRecord]? {
        guard data.count >= headerSize else { return nil }
        return data.withUnsafeBytes { raw -> [TempRecord]? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            guard base[0] == magic.0,
                  base[1] == magic.1,
                  base[2] == magic.2,
                  base[3] == magic.3,
                  base[4] == formatVersion else {
                return nil
            }

            let payloadBytes = data.count - headerSize
            let totalCount = payloadBytes / recordStride
            guard totalCount > 0 else { return [] }

            let cutoffRef = cutoff?.timeIntervalSinceReferenceDate ?? -.greatestFiniteMagnitude
            var records: [TempRecord] = []
            records.reserveCapacity(min(totalCount, 1500))

            var offset = headerSize
            for _ in 0..<totalCount {
                var tsBitsLE: UInt64 = 0
                memcpy(&tsBitsLE, base.advanced(by: offset), 8)
                let tsRef = Double(bitPattern: UInt64(littleEndian: tsBitsLE))

                if tsRef >= cutoffRef {
                    var cpuLE: Int16 = 0
                    var gpuLE: Int16 = 0
                    var battLE: Int16 = 0
                    var rpmLE: UInt16 = 0
                    memcpy(&cpuLE, base.advanced(by: offset + 8), 2)
                    memcpy(&gpuLE, base.advanced(by: offset + 10), 2)
                    memcpy(&battLE, base.advanced(by: offset + 12), 2)
                    memcpy(&rpmLE, base.advanced(by: offset + 14), 2)

                    records.append(TempRecord(
                        timestamp: Date(timeIntervalSinceReferenceDate: tsRef),
                        cpuTenths: Int16(littleEndian: cpuLE),
                        gpuTenths: Int16(littleEndian: gpuLE),
                        batteryTenths: Int16(littleEndian: battLE),
                        rawFanRPM: UInt16(littleEndian: rpmLE)
                    ))
                }
                offset += recordStride
            }
            return records
        }
    }

    // MARK: - Queue-Isolated Persistence Logic

    private func loadAndMergeOnQueue(keepCache: Bool) -> [TempRecord] {
        let cutoff = Date().addingTimeInterval(-maxAge)
        var loaded: [TempRecord]

        if var cached = cachedRecords {
            if !pendingRecords.isEmpty {
                cached.append(contentsOf: pendingRecords)
                pendingRecords.removeAll(keepingCapacity: true)
            }
            pruneExpired(&cached, cutoff: cutoff)
            cachedRecords = keepCache ? cached : nil
            return cached
        }

        var migratedFromLegacy = false
        var needsCompactionOnLoad = false

        if let binURL = binaryFileURL,
           let data = try? Data(contentsOf: binURL, options: .mappedIfSafe),
           let decoded = Self.decodeBinary(data, cutoff: cutoff) {
            loaded = decoded
            let rawRecordCount = max(0, (data.count - Self.headerSize) / Self.recordStride)
            needsCompactionOnLoad = rawRecordCount > Self.compactionThresholdRecords
        } else if let jsonURL = legacyJSONFileURL,
                  let data = try? Data(contentsOf: jsonURL),
                  let decoded = try? JSONDecoder().decode([TempRecord].self, from: data) {
            loaded = decoded
            pruneExpired(&loaded, cutoff: cutoff)
            migratedFromLegacy = true
        } else if let legacyData = UserDefaults.standard.data(forKey: legacyDefaultsKey),
                  let decoded = try? JSONDecoder().decode([TempRecord].self, from: legacyData) {
            loaded = decoded
            pruneExpired(&loaded, cutoff: cutoff)
            migratedFromLegacy = true
            UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
        } else {
            loaded = []
        }

        if !pendingRecords.isEmpty {
            loaded.append(contentsOf: pendingRecords)
            pendingRecords.removeAll(keepingCapacity: true)
            pruneExpired(&loaded, cutoff: cutoff)
        }

        if migratedFromLegacy || needsCompactionOnLoad {
            writeFullBinaryOnQueue(loaded)
            if migratedFromLegacy, let jsonURL = legacyJSONFileURL {
                try? FileManager.default.removeItem(at: jsonURL)
            }
        }

        cachedRecords = keepCache ? loaded : nil
        return loaded
    }

    /// Fast O(k) prefix pruning for chronologically ordered samples (falls back to filter if unsorted).
    private func pruneExpired(_ records: inout [TempRecord], cutoff: Date) {
        guard let first = records.first, first.timestamp < cutoff else { return }
        if let firstValidIdx = records.firstIndex(where: { $0.timestamp >= cutoff }) {
            records.removeFirst(firstValidIdx)
        } else {
            records.removeAll(keepingCapacity: true)
        }
    }

    /// Appends only the delta bytes (16B/record) when the binary log is healthy and under compaction threshold;
    /// otherwise performs an atomic full compaction write.
    private func flushPendingOrRewriteOnQueue(fullRecords: [TempRecord]?, pendingBatch: [TempRecord]?) {
        let state = PerfLog.signposter.beginInterval("History.Flush")
        defer { PerfLog.signposter.endInterval("History.Flush", state) }

        guard let binURL = binaryFileURL else { return }

        if let batch = pendingBatch, !batch.isEmpty {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: binURL.path),
               let fileSize = attrs[.size] as? Int,
               fileSize >= Self.headerSize,
               (fileSize - Self.headerSize) % Self.recordStride == 0,
               ((fileSize - Self.headerSize) / Self.recordStride) + batch.count <= Self.compactionThresholdRecords,
               let handle = try? FileHandle(forUpdating: binURL) {
                do {
                    try handle.seekToEnd()
                    try handle.write(contentsOf: Self.encodeBinary(batch, includeHeader: false))
                    try handle.close()
                    return
                } catch {
                    try? handle.close()
                }
            }

            // Binary file missing, oversized, or corrupted: load/migrate, merge batch, and write compacted file
            let cutoff = Date().addingTimeInterval(-maxAge)
            var merged: [TempRecord] = []
            if let data = try? Data(contentsOf: binURL, options: .mappedIfSafe),
               let existing = Self.decodeBinary(data, cutoff: cutoff) {
                merged = existing
            } else if let jsonURL = legacyJSONFileURL,
                      let data = try? Data(contentsOf: jsonURL),
                      let existing = try? JSONDecoder().decode([TempRecord].self, from: data) {
                merged = existing
                try? FileManager.default.removeItem(at: jsonURL)
            }
            merged.append(contentsOf: batch)
            pruneExpired(&merged, cutoff: cutoff)
            writeFullBinaryOnQueue(merged)
            return
        }

        if let full = fullRecords {
            writeFullBinaryOnQueue(full)
        }
    }

    private func writeFullBinaryOnQueue(_ records: [TempRecord]) {
        guard let binURL = binaryFileURL else { return }
        let encoded = Self.encodeBinary(records, includeHeader: true)
        try? encoded.write(to: binURL, options: .atomic)
    }
}
