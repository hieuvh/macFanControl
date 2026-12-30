//
//  SMC.swift
//  Fan Control
//
//  Based on Serhiy Mytrovtsiy's SMC implementation for Stats.
//  Optimized for zero-allocation UInt32 FourCharCode lookups and os_unfair_lock.
//

import Darwin
import IOKit
import os.lock

@inline(__always)
public func smcFourCC(_ s: StaticString) -> UInt32 {
    precondition(s.utf8CodeUnitCount == 4)
    let p = s.utf8Start
    return (UInt32(p[0]) << 24) | (UInt32(p[1]) << 16) | (UInt32(p[2]) << 8) | UInt32(p[3])
}

internal enum SMCDataTypeCode {
    static let UI8  = smcFourCC("ui8 ")
    static let UI16 = smcFourCC("ui16")
    static let UI32 = smcFourCC("ui32")
    static let SP1E = smcFourCC("sp1e")
    static let SP3C = smcFourCC("sp3c")
    static let SP4B = smcFourCC("sp4b")
    static let SP5A = smcFourCC("sp5a")
    static let SP69 = smcFourCC("sp69")
    static let SP78 = smcFourCC("sp78")
    static let SP87 = smcFourCC("sp87")
    static let SP96 = smcFourCC("sp96")
    static let SPA5 = smcFourCC("spa5")
    static let SPB4 = smcFourCC("spb4")
    static let SPF0 = smcFourCC("spf0")
    static let FLT  = smcFourCC("flt ")
    static let FPE2 = smcFourCC("fpe2")
}

internal enum SMCWellKnownKey {
    static let fanCount = smcFourCC("FNum")
    static let fanForceBits = smcFourCC("FS! ")
    static let fanTest = smcFourCC("Ftst")
    static let fan0ModeLower = smcFourCC("F0md")

    @inline(__always)
    static func fanKey(index: Int, suffix0: UInt8, suffix1: UInt8) -> UInt32 {
        let digit = UInt32(UInt8(ascii: "0") &+ UInt8(index))
        return (UInt32(UInt8(ascii: "F")) << 24) | (digit << 16) | (UInt32(suffix0) << 8) | UInt32(suffix1)
    }

    @inline(__always)
    static func fanActual(_ id: Int) -> UInt32 {
        fanKey(index: id, suffix0: UInt8(ascii: "A"), suffix1: UInt8(ascii: "c"))
    }

    @inline(__always)
    static func fanTarget(_ id: Int) -> UInt32 {
        fanKey(index: id, suffix0: UInt8(ascii: "T"), suffix1: UInt8(ascii: "g"))
    }

    @inline(__always)
    static func fanMin(_ id: Int) -> UInt32 {
        fanKey(index: id, suffix0: UInt8(ascii: "M"), suffix1: UInt8(ascii: "n"))
    }

    @inline(__always)
    static func fanMax(_ id: Int) -> UInt32 {
        fanKey(index: id, suffix0: UInt8(ascii: "M"), suffix1: UInt8(ascii: "x"))
    }

    @inline(__always)
    static func fanMode(_ id: Int, isLower: Bool) -> UInt32 {
        fanKey(index: id, suffix0: isLower ? UInt8(ascii: "m") : UInt8(ascii: "M"), suffix1: UInt8(ascii: "d"))
    }

    @inline(__always)
    static func allowsZeroValue(_ keyCode: UInt32) -> Bool {
        if keyCode == fanForceBits { return true }
        let low16 = keyCode & 0xFFFF
        // "Md" = 0x4D64, "md" = 0x6D64
        return low16 == 0x4D64 || low16 == 0x6D64
    }
}

internal enum SMCKeys: UInt8 {
    case kernelIndex = 2
    case readBytes = 5
    case writeBytes = 6
    case readIndex = 8
    case readKeyInfo = 9
    case readPLimit = 11
    case readVers = 12
}

public enum FanMode: Int, Codable, Sendable {
    case automatic = 0
    case forced = 1
    case auto3 = 3

    public var isAutomatic: Bool {
        self == .automatic || self == .auto3
    }
}

internal struct SMCKeyData_t {
    typealias SMCBytes_t = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8)

    static let zeroBytes: SMCBytes_t = (
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0
    )

    struct vers_t {
        var major: CUnsignedChar = 0
        var minor: CUnsignedChar = 0
        var build: CUnsignedChar = 0
        var reserved: CUnsignedChar = 0
        var release: CUnsignedShort = 0
    }

    struct LimitData_t {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    struct keyInfo_t {
        var dataSize: IOByteCount32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }

    var key: UInt32 = 0
    var vers = vers_t()
    var pLimitData = LimitData_t()
    var keyInfo = keyInfo_t()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes_t = SMCKeyData_t.zeroBytes
}

/// Stack-allocated SMC value buffer (zero heap allocations per read/write).
internal struct SMCVal_t {
    var keyCode: UInt32
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var bytes: SMCKeyData_t.SMCBytes_t = SMCKeyData_t.zeroBytes

    @inline(__always)
    init(keyCode: UInt32) {
        self.keyCode = keyCode
    }

    @inline(__always)
    var hasNonZeroByte: Bool {
        let limit = min(Int(dataSize), 32)
        guard limit > 0 else { return false }
        return withUnsafeBytes(of: bytes) { raw in
            for i in 0..<limit where raw[i] != 0 {
                return true
            }
            return false
        }
    }
}

extension FourCharCode {
    @inline(__always)
    init?(fromString str: String) {
        var iter = str.utf8.makeIterator()
        guard let b0 = iter.next(),
              let b1 = iter.next(),
              let b2 = iter.next(),
              let b3 = iter.next(),
              iter.next() == nil else {
            return nil
        }
        self = (UInt32(b0) << 24) | (UInt32(b1) << 16) | (UInt32(b2) << 8) | UInt32(b3)
    }

    func toString() -> String {
        let bytes: [UInt8] = [
            UInt8((self >> 24) & 0xff),
            UInt8((self >> 16) & 0xff),
            UInt8((self >> 8) & 0xff),
            UInt8(self & 0xff)
        ]
        return String(decoding: bytes, as: UTF8.self)
    }
}

@inline(__always)
private func uint16FromBE(_ b0: UInt8, _ b1: UInt8) -> UInt16 {
    (UInt16(b0) << 8) | UInt16(b1)
}

@inline(__always)
private func int16FromBE(_ b0: UInt8, _ b1: UInt8) -> Int16 {
    Int16(bitPattern: uint16FromBE(b0, b1))
}

@inline(__always)
private func uint32FromBE(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> UInt32 {
    (UInt32(b0) << 24) | (UInt32(b1) << 16) | (UInt32(b2) << 8) | UInt32(b3)
}

@inline(__always)
private func floatFromLE(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Float {
    let bits = UInt32(b0) | (UInt32(b1) << 8) | (UInt32(b2) << 16) | (UInt32(b3) << 24)
    return Float(bitPattern: bits)
}

@inline(__always)
private func leBytesFromFloat(_ value: Float) -> (UInt8, UInt8, UInt8, UInt8) {
    let bits = value.bitPattern
    return (
        UInt8(truncatingIfNeeded: bits),
        UInt8(truncatingIfNeeded: bits >> 8),
        UInt8(truncatingIfNeeded: bits >> 16),
        UInt8(truncatingIfNeeded: bits >> 24)
    )
}

public final class SMC {
    public static let shared = SMC()

    private struct CachedKeyInfo {
        let dataSize: IOByteCount32
        let dataType: UInt32
    }

    private let unfairLock: os_unfair_lock_t
    private var conn: io_connect_t = 0
    private var _fanModeKeyIsLower: Bool?
    private var keyInfoCache: [UInt32: CachedKeyInfo] = [:]

    public init() {
        unfairLock = .allocate(capacity: 1)
        unfairLock.initialize(to: os_unfair_lock())
        keyInfoCache.reserveCapacity(24)

        var iterator: io_iterator_t = 0
        let matchingDictionary: CFMutableDictionary = IOServiceMatching("AppleSMC")
        var result = IOServiceGetMatchingServices(kIOMainPortDefault, matchingDictionary, &iterator)
        if result != kIOReturnSuccess {
            let desc = mach_error_string(result).map { String(cString: $0) } ?? "unknown error"
            fputs("Error IOServiceGetMatchingServices(): \(desc)\n", stderr)
            return
        }

        let device = IOIteratorNext(iterator)
        IOObjectRelease(iterator)
        if device == 0 {
            fputs("Error: No AppleSMC device found.\n", stderr)
            return
        }

        result = IOServiceOpen(device, mach_task_self_, 0, &conn)
        IOObjectRelease(device)
        if result != kIOReturnSuccess {
            let desc = mach_error_string(result).map { String(cString: $0) } ?? "unknown error"
            fputs("Error IOServiceOpen(): \(desc)\n", stderr)
            return
        }
    }

    deinit {
        _ = self.close()
        unfairLock.deinitialize(count: 1)
        unfairLock.deallocate()
    }

    public func close() -> kern_return_t {
        os_unfair_lock_lock(unfairLock)
        defer { os_unfair_lock_unlock(unfairLock) }
        if conn != 0 {
            let res = IOServiceClose(conn)
            conn = 0
            keyInfoCache.removeAll(keepingCapacity: false)
            return res
        }
        return kIOReturnSuccess
    }

    @inline(__always)
    public func getValue(_ key: String) -> Double? {
        guard let code = FourCharCode(fromString: key) else { return nil }
        return getValue(keyCode: code, allowZeroBytes: SMCWellKnownKey.allowsZeroValue(code))
    }

    /// Fast-path zero-allocation sensor read using a precomputed `UInt32` FourCharCode.
    public func getValue(keyCode: UInt32, allowZeroBytes: Bool = false) -> Double? {
        var val = SMCVal_t(keyCode: keyCode)
        guard read(&val) == kIOReturnSuccess, val.dataSize > 0 else {
            return nil
        }

        if !allowZeroBytes && !val.hasNonZeroByte {
            return nil
        }

        let b0 = val.bytes.0
        let b1 = val.bytes.1

        switch val.dataType {
        case SMCDataTypeCode.FLT:
            guard val.dataSize >= 4 else { return nil }
            return Double(floatFromLE(b0, b1, val.bytes.2, val.bytes.3))
        case SMCDataTypeCode.SP78:
            return Double(int16FromBE(b0, b1)) / 256.0
        case SMCDataTypeCode.FPE2:
            return Double((Int(b0) << 6) + (Int(b1) >> 2))
        case SMCDataTypeCode.UI8:
            return Double(b0)
        case SMCDataTypeCode.UI16:
            return Double(uint16FromBE(b0, b1))
        case SMCDataTypeCode.UI32:
            return Double(uint32FromBE(b0, b1, val.bytes.2, val.bytes.3))
        case SMCDataTypeCode.SP1E:
            return Double(int16FromBE(b0, b1)) / 16384.0
        case SMCDataTypeCode.SP3C:
            return Double(int16FromBE(b0, b1)) / 4096.0
        case SMCDataTypeCode.SP4B:
            return Double(int16FromBE(b0, b1)) / 2048.0
        case SMCDataTypeCode.SP5A:
            return Double(int16FromBE(b0, b1)) / 1024.0
        case SMCDataTypeCode.SP69:
            return Double(int16FromBE(b0, b1)) / 512.0
        case SMCDataTypeCode.SP87:
            return Double(int16FromBE(b0, b1)) / 128.0
        case SMCDataTypeCode.SP96:
            return Double(int16FromBE(b0, b1)) / 64.0
        case SMCDataTypeCode.SPA5:
            return Double(int16FromBE(b0, b1)) / 32.0
        case SMCDataTypeCode.SPB4:
            return Double(int16FromBE(b0, b1)) / 16.0
        case SMCDataTypeCode.SPF0:
            return Double(int16FromBE(b0, b1))
        default:
            return nil
        }
    }

    private func isFanModeKeyLower() -> Bool {
        os_unfair_lock_lock(unfairLock)
        if let cached = _fanModeKeyIsLower {
            os_unfair_lock_unlock(unfairLock)
            return cached
        }
        os_unfair_lock_unlock(unfairLock)

        var probe = SMCVal_t(keyCode: SMCWellKnownKey.fan0ModeLower)
        let detected = (read(&probe) == kIOReturnSuccess && probe.dataSize > 0)

        os_unfair_lock_lock(unfairLock)
        _fanModeKeyIsLower = detected
        os_unfair_lock_unlock(unfairLock)
        return detected
    }

    public func fanModeKeyCode(_ id: Int) -> UInt32 {
        SMCWellKnownKey.fanMode(id, isLower: isFanModeKeyLower())
    }

    public func fanModeKey(_ id: Int) -> String {
        isFanModeKeyLower() ? "F\(id)md" : "F\(id)Md"
    }

    public func setFanMode(_ id: Int, mode: FanMode, maxAttempts: Int = 10, delayMicros: UInt32 = 50_000) -> Bool {
        let modeCode = fanModeKeyCode(id)
        if mode == .forced {
            var checkVal = SMCVal_t(keyCode: modeCode)
            if read(&checkVal) == kIOReturnSuccess && checkVal.bytes.0 == 1 {
                return true
            }
            return unlockFanControl(fanId: id)
        } else {
            let targetCode = SMCWellKnownKey.fanTarget(id)

            var modeVal = SMCVal_t(keyCode: modeCode)
            if read(&modeVal) == kIOReturnSuccess && modeVal.bytes.0 != 0 {
                modeVal.bytes.0 = 0
                if !writeWithRetry(modeVal, maxAttempts: maxAttempts, delayMicros: delayMicros) { return false }
            }

            var targetValue = SMCVal_t(keyCode: targetCode)
            let result = read(&targetValue)
            guard result == kIOReturnSuccess else {
                fputs("\(smcError("read", keyCode: targetCode, result: result))\n", stderr)
                return false
            }

            let zero = leBytesFromFloat(0)
            if targetValue.bytes.0 == zero.0 && targetValue.bytes.1 == zero.1 &&
               targetValue.bytes.2 == zero.2 && targetValue.bytes.3 == zero.3 {
                return true
            }

            targetValue.bytes.0 = zero.0
            targetValue.bytes.1 = zero.1
            targetValue.bytes.2 = zero.2
            targetValue.bytes.3 = zero.3

            return writeWithRetry(targetValue, maxAttempts: maxAttempts, delayMicros: delayMicros)
        }
    }

    public func setFanSpeed(_ id: Int, speed: Int) -> Bool {
        guard let maxSpeed = getValue(keyCode: SMCWellKnownKey.fanMax(id)) else { return false }
        let minSpeed = Int(getValue(keyCode: SMCWellKnownKey.fanMin(id)) ?? 0)
        let targetSpeed = min(max(speed, minSpeed), Int(maxSpeed))

        var modeVal = SMCVal_t(keyCode: fanModeKeyCode(id))
        let modeResult = read(&modeVal)
        guard modeResult == kIOReturnSuccess else {
            let desc = mach_error_string(modeResult).map { String(cString: $0) } ?? "unknown error"
            fputs("Error read fan mode: \(desc)\n", stderr)
            return false
        }
        if modeVal.bytes.0 != 1 {
            if !unlockFanControl(fanId: id) { return false }
        }

        let targetCode = SMCWellKnownKey.fanTarget(id)
        var value = SMCVal_t(keyCode: targetCode)
        let result = read(&value)
        if result != kIOReturnSuccess {
            let desc = mach_error_string(result).map { String(cString: $0) } ?? "unknown error"
            fputs("Error read fan value: \(desc)\n", stderr)
            return false
        }

        if value.dataType == SMCDataTypeCode.FLT {
            let b = leBytesFromFloat(Float(targetSpeed))
            if value.bytes.0 == b.0 && value.bytes.1 == b.1 &&
               value.bytes.2 == b.2 && value.bytes.3 == b.3 {
                return true
            }
            value.bytes.0 = b.0
            value.bytes.1 = b.1
            value.bytes.2 = b.2
            value.bytes.3 = b.3
        } else if value.dataType == SMCDataTypeCode.FPE2 {
            let b0 = UInt8(targetSpeed >> 6)
            let b1 = UInt8((targetSpeed << 2) ^ ((targetSpeed >> 6) << 8))
            if value.bytes.0 == b0 && value.bytes.1 == b1 {
                return true
            }
            value.bytes.0 = b0
            value.bytes.1 = b1
            value.bytes.2 = 0
            value.bytes.3 = 0
        }

        return writeWithRetry(value)
    }

    // MARK: - Apple Silicon Fan Control

    private func smcError(_ operation: String, keyCode: UInt32, result: kern_return_t) -> String {
        let errorDesc = mach_error_string(result).map { String(cString: $0) } ?? "unknown error"
        return "[\(keyCode.toString())] \(operation) failed: \(errorDesc) (0x\(String(result, radix: 16)))"
    }

    private func writeWithRetry(_ value: SMCVal_t, maxAttempts: Int = 10, delayMicros: UInt32 = 50_000) -> Bool {
        var lastResult: kern_return_t = kIOReturnSuccess
        for attempt in 0..<maxAttempts {
            lastResult = write(value)
            if lastResult == kIOReturnSuccess {
                return true
            }
            if attempt < maxAttempts - 1 {
                usleep(delayMicros)
            }
        }
        fputs("\(smcError("write", keyCode: value.keyCode, result: lastResult))\n", stderr)
        return false
    }

    private func unlockFanControl(fanId: Int) -> Bool {
        let modeCode = fanModeKeyCode(fanId)
        var modeVal = SMCVal_t(keyCode: modeCode)
        let modeRead = read(&modeVal)
        guard modeRead == kIOReturnSuccess else {
            fputs("\(smcError("read", keyCode: modeCode, result: modeRead))\n", stderr)
            return false
        }
        if modeVal.bytes.0 == 1 {
            return true
        }
        modeVal.bytes.0 = 1
        if write(modeVal) == kIOReturnSuccess {
            return true
        }

        // Direct failed; try Ftst unlock (M1-M4)
        var ftstVal = SMCVal_t(keyCode: SMCWellKnownKey.fanTest)
        let ftstResult = read(&ftstVal)
        guard ftstResult == kIOReturnSuccess, ftstVal.dataSize > 0 else {
            return false
        }

        if ftstVal.bytes.0 == 1 {
            return retryModeWrite(fanId: fanId, maxAttempts: 20)
        }

        ftstVal.bytes.0 = 1
        if !writeWithRetry(ftstVal, maxAttempts: 20, delayMicros: 50_000) {
            return false
        }

        return retryModeWrite(fanId: fanId, maxAttempts: 60)
    }

    private func retryModeWrite(fanId: Int, maxAttempts: Int) -> Bool {
        let modeCode = fanModeKeyCode(fanId)
        var modeVal = SMCVal_t(keyCode: modeCode)
        let result = read(&modeVal)
        guard result == kIOReturnSuccess else {
            fputs("\(smcError("read", keyCode: modeCode, result: result))\n", stderr)
            return false
        }
        if modeVal.bytes.0 == 1 {
            return true
        }
        modeVal.bytes.0 = 1
        return writeWithRetry(modeVal, maxAttempts: maxAttempts, delayMicros: 100_000)
    }

    public func resetFanControl() -> Bool {
        guard let count = getValue(keyCode: SMCWellKnownKey.fanCount) else { return false }
        let fanCount = Int(count)

        var ftstVal = SMCVal_t(keyCode: SMCWellKnownKey.fanTest)
        let ftstReadResult = read(&ftstVal)
        let hasFtst = (ftstReadResult == kIOReturnSuccess && ftstVal.dataSize > 0)
        let wasFtstUnlocked = hasFtst && ftstVal.bytes.0 == 1
        var ftstNeedsClear = false

        var failedFans: [Int] = []
        for i in 0..<fanCount {
            if !setFanMode(i, mode: .automatic) {
                failedFans.append(i)
            }
        }

        var success = failedFans.isEmpty

        if !failedFans.isEmpty && hasFtst && !wasFtstUnlocked {
            ftstVal.bytes.0 = 1
            if writeWithRetry(ftstVal, maxAttempts: 20, delayMicros: 50_000) {
                ftstNeedsClear = true
                success = true
                for i in failedFans {
                    if !setFanMode(i, mode: .automatic, maxAttempts: 40, delayMicros: 100_000) {
                        success = false
                    }
                }
            } else {
                fputs("Failed to unlock Ftst for reset\n", stderr)
            }
        }

        if wasFtstUnlocked || ftstNeedsClear {
            ftstVal.bytes.0 = 0
            if !writeWithRetry(ftstVal, maxAttempts: 20, delayMicros: 50_000) {
                success = false
            }
        }

        return success
    }

    // MARK: - Low-Level connection methods

    private func read(_ value: UnsafeMutablePointer<SMCVal_t>) -> kern_return_t {
        os_unfair_lock_lock(unfairLock)
        defer { os_unfair_lock_unlock(unfairLock) }

        let keyCode = value.pointee.keyCode
        var result: kern_return_t = 0
        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        input.key = keyCode

        if let cached = keyInfoCache[keyCode] {
            value.pointee.dataSize = UInt32(cached.dataSize)
            value.pointee.dataType = cached.dataType
            input.keyInfo.dataSize = cached.dataSize
        } else {
            input.data8 = SMCKeys.readKeyInfo.rawValue
            result = call(SMCKeys.kernelIndex.rawValue, input: &input, output: &output)
            if result != kIOReturnSuccess {
                return result
            }

            let dataSize = output.keyInfo.dataSize
            let dataType = output.keyInfo.dataType
            if dataSize > 0 {
                keyInfoCache[keyCode] = CachedKeyInfo(dataSize: dataSize, dataType: dataType)
            }
            value.pointee.dataSize = UInt32(dataSize)
            value.pointee.dataType = dataType
            input.keyInfo.dataSize = dataSize
        }

        input.data8 = SMCKeys.readBytes.rawValue
        result = call(SMCKeys.kernelIndex.rawValue, input: &input, output: &output)
        if result != kIOReturnSuccess {
            return result
        }

        let copySize = min(Int(value.pointee.dataSize), 32)
        if copySize > 0 {
            withUnsafeMutableBytes(of: &value.pointee.bytes) { dst in
                withUnsafeBytes(of: &output.bytes) { src in
                    if let dstBase = dst.baseAddress, let srcBase = src.baseAddress {
                        memcpy(dstBase, srcBase, copySize)
                    }
                }
            }
        }
        return kIOReturnSuccess
    }

    private func write(_ value: SMCVal_t) -> kern_return_t {
        os_unfair_lock_lock(unfairLock)
        defer { os_unfair_lock_unlock(unfairLock) }

        var input = SMCKeyData_t()
        var output = SMCKeyData_t()

        input.key = value.keyCode
        input.data8 = SMCKeys.writeBytes.rawValue
        input.keyInfo.dataSize = IOByteCount32(value.dataSize)
        input.bytes = value.bytes

        let result = call(SMCKeys.kernelIndex.rawValue, input: &input, output: &output)
        if result != kIOReturnSuccess {
            return result
        }

        return output.result == 0x00 ? kIOReturnSuccess : kIOReturnError
    }

    @inline(__always)
    private func call(_ index: UInt8, input: inout SMCKeyData_t, output: inout SMCKeyData_t) -> kern_return_t {
        if conn == 0 { return kIOReturnNotOpen }
        let inputSize = MemoryLayout<SMCKeyData_t>.stride
        var outputSize = MemoryLayout<SMCKeyData_t>.stride
        return IOConnectCallStructMethod(conn, UInt32(index), &input, inputSize, &output, &outputSize)
    }
}
