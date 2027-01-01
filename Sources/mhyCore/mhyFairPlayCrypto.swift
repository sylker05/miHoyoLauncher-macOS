import CommonCrypto
import Foundation

struct mhyFairPlayError: Error, LocalizedError {
    let message: String

    var errorDescription: String? { message }

    init(_ message: String) {
        self.message = message
    }
}

typealias FPBytes = [UInt8]

func fpBe32(_ bytes: FPBytes, _ offset: Int) -> UInt32 {
    UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 |
        UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
}

func fpLe32(_ bytes: FPBytes, _ offset: Int) -> UInt32 {
    UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 |
        UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}

func fpLe64(_ bytes: FPBytes, _ offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 {
        value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
    }
    return value
}

func fpBe64(_ bytes: FPBytes, _ offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 {
        value = value << 8 | UInt64(bytes[offset + index])
    }
    return value
}

func fpXor(_ left: FPBytes, _ right: FPBytes) -> FPBytes {
    zip(left, right).map { $0 ^ $1 }
}

func fpSha1(_ bytes: FPBytes) -> FPBytes {
    var digest = FPBytes(repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
    bytes.withUnsafeBufferPointer { buffer in
        _ = CC_SHA1(buffer.baseAddress, CC_LONG(bytes.count), &digest)
    }
    return digest
}

func fpSha256(_ bytes: FPBytes) -> FPBytes {
    var digest = FPBytes(repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    bytes.withUnsafeBufferPointer { buffer in
        _ = CC_SHA256(buffer.baseAddress, CC_LONG(bytes.count), &digest)
    }
    return digest
}

func fpSha384(_ bytes: FPBytes) -> FPBytes {
    var digest = FPBytes(repeating: 0, count: Int(CC_SHA384_DIGEST_LENGTH))
    bytes.withUnsafeBufferPointer { buffer in
        _ = CC_SHA384(buffer.baseAddress, CC_LONG(bytes.count), &digest)
    }
    return digest
}

func fpSha256Hex(_ bytes: FPBytes) -> String {
    fpHex(fpSha256(bytes))
}

func fpHex(_ bytes: FPBytes) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

func fpHexBytes(_ hex: String) -> FPBytes? {
    let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    guard clean.count.isMultiple(of: 2) else { return nil }
    var result: FPBytes = []
    result.reserveCapacity(clean.count / 2)
    var index = clean.startIndex
    while index < clean.endIndex {
        let next = clean.index(index, offsetBy: 2)
        guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
        result.append(byte)
        index = next
    }
    return result
}

func fpAesCBC(_ data: FPBytes, key: FPBytes, iv: FPBytes, encrypt: Bool) throws -> FPBytes {
    guard data.count % 16 == 0, key.count == 16, iv.count == 16 else {
        throw mhyFairPlayError("invalid AES-CBC geometry")
    }
    if data.isEmpty { return [] }
    var output = FPBytes(repeating: 0, count: data.count)
    var moved = 0
    let status = output.withUnsafeMutableBufferPointer { outBuffer in
        data.withUnsafeBufferPointer { dataBuffer in
            key.withUnsafeBufferPointer { keyBuffer in
                iv.withUnsafeBufferPointer { ivBuffer in
                    CCCrypt(
                        CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(0),
                        keyBuffer.baseAddress, key.count,
                        ivBuffer.baseAddress,
                        dataBuffer.baseAddress, data.count,
                        outBuffer.baseAddress, outBuffer.count,
                        &moved
                    )
                }
            }
        }
    }
    guard status == kCCSuccess, moved == data.count else {
        throw mhyFairPlayError("CommonCrypto AES-CBC failed: \(status)")
    }
    return output
}

func fpAesBlockEncrypt(_ block: FPBytes, key: FPBytes) throws -> FPBytes {
    guard block.count == 16, key.count == 16 else { throw mhyFairPlayError("AES block geometry") }
    return try fpAesCBC(block, key: key, iv: FPBytes(repeating: 0, count: 16), encrypt: true)
}

func fpAesBlockDecrypt(_ block: FPBytes, key: FPBytes) throws -> FPBytes {
    guard block.count == 16, key.count == 16 else { throw mhyFairPlayError("AES block geometry") }
    return try fpAesCBC(block, key: key, iv: FPBytes(repeating: 0, count: 16), encrypt: false)
}

/// Minimal unsigned big integer used for the RSA PKCS#1 v1.5 checks on FairPlay envelopes.
/// All FairPlay keys are 1024 or 2048 bits, so simple schoolbook arithmetic is sufficient.
struct FPBigUInt: Comparable {
    private(set) var limbs: [UInt32]

    init() {
        limbs = []
    }

    init(_ value: UInt32) {
        limbs = value == 0 ? [] : [value]
    }

    init(limbs: [UInt32]) {
        self.limbs = limbs
        normalize()
    }

    init(bytes: FPBytes) {
        var start = 0
        while start < bytes.count, bytes[start] == 0 { start += 1 }
        var result: [UInt32] = []
        var cursor = bytes.count
        while cursor > start {
            let lower = max(start, cursor - 4)
            var value: UInt32 = 0
            for index in lower..<cursor {
                value = value << 8 | UInt32(bytes[index])
            }
            result.append(value)
            cursor = lower
        }
        limbs = result
        normalize()
    }

    private mutating func normalize() {
        while limbs.last == 0 { limbs.removeLast() }
    }

    var isZero: Bool { limbs.isEmpty }

    var bitLength: Int {
        guard let last = limbs.last else { return 0 }
        return (limbs.count - 1) * 32 + (32 - last.leadingZeroBitCount)
    }

    func bit(_ index: Int) -> Bool {
        let limb = index / 32
        guard limb < limbs.count else { return false }
        return limbs[limb] & (1 << UInt32(index % 32)) != 0
    }

    private func limb(_ index: Int) -> UInt32 {
        index < limbs.count ? limbs[index] : 0
    }

    static func < (lhs: FPBigUInt, rhs: FPBigUInt) -> Bool {
        if lhs.limbs.count != rhs.limbs.count {
            return lhs.limbs.count < rhs.limbs.count
        }
        guard !lhs.limbs.isEmpty else { return false }
        for index in stride(from: lhs.limbs.count - 1, through: 0, by: -1)
        where lhs.limbs[index] != rhs.limbs[index] {
            return lhs.limbs[index] < rhs.limbs[index]
        }
        return false
    }

    static func + (lhs: FPBigUInt, rhs: FPBigUInt) -> FPBigUInt {
        let count = max(lhs.limbs.count, rhs.limbs.count)
        guard count > 0 else { return FPBigUInt() }
        var output = [UInt32](repeating: 0, count: count + 1)
        var carry: UInt64 = 0
        for index in 0..<count {
            let total = UInt64(lhs.limb(index)) + UInt64(rhs.limb(index)) + carry
            output[index] = UInt32(truncatingIfNeeded: total)
            carry = total >> 32
        }
        output[count] = UInt32(truncatingIfNeeded: carry)
        return FPBigUInt(limbs: output)
    }

    static func - (lhs: FPBigUInt, rhs: FPBigUInt) -> FPBigUInt {
        var output = [UInt32](repeating: 0, count: lhs.limbs.count)
        var borrow: Int64 = 0
        for index in 0..<lhs.limbs.count {
            let difference = Int64(lhs.limb(index)) - Int64(rhs.limb(index)) - borrow
            if difference < 0 {
                output[index] = UInt32(truncatingIfNeeded: difference + (Int64(1) << 32))
                borrow = 1
            } else {
                output[index] = UInt32(difference)
                borrow = 0
            }
        }
        return FPBigUInt(limbs: output)
    }

    static func * (lhs: FPBigUInt, rhs: FPBigUInt) -> FPBigUInt {
        if lhs.isZero || rhs.isZero { return FPBigUInt() }
        var output = [UInt32](repeating: 0, count: lhs.limbs.count + rhs.limbs.count)
        for index in 0..<lhs.limbs.count {
            var carry: UInt64 = 0
            let left = UInt64(lhs.limbs[index])
            for other in 0..<rhs.limbs.count {
                let position = index + other
                let product = left * UInt64(rhs.limbs[other]) + UInt64(output[position]) + carry
                output[position] = UInt32(truncatingIfNeeded: product)
                carry = product >> 32
            }
            var position = index + rhs.limbs.count
            while carry > 0, position < output.count {
                let total = UInt64(output[position]) + carry
                output[position] = UInt32(truncatingIfNeeded: total)
                carry = total >> 32
                position += 1
            }
        }
        return FPBigUInt(limbs: output)
    }

    private func shiftedLeftOne() -> FPBigUInt {
        guard !limbs.isEmpty else { return FPBigUInt() }
        var output = [UInt32](repeating: 0, count: limbs.count + 1)
        var carry: UInt32 = 0
        for index in 0..<limbs.count {
            output[index] = limbs[index] << 1 | carry
            carry = limbs[index] >> 31
        }
        output[limbs.count] = carry
        return FPBigUInt(limbs: output)
    }

    private func addingOne() -> FPBigUInt {
        if limbs.isEmpty { return FPBigUInt(1) }
        var output = limbs
        var index = 0
        while index < output.count {
            let total = UInt64(output[index]) + 1
            output[index] = UInt32(truncatingIfNeeded: total)
            if total >> 32 == 0 { return FPBigUInt(limbs: output) }
            index += 1
        }
        output.append(1)
        return FPBigUInt(limbs: output)
    }

    static func mod(_ value: FPBigUInt, _ modulus: FPBigUInt) -> FPBigUInt {
        precondition(!modulus.isZero, "modulus must be non-zero")
        if value < modulus { return value }
        var remainder = FPBigUInt()
        if value.bitLength > 0 {
            for index in stride(from: value.bitLength - 1, through: 0, by: -1) {
                remainder = remainder.shiftedLeftOne()
                if value.bit(index) { remainder = remainder.addingOne() }
                if !(remainder < modulus) { remainder = remainder - modulus }
            }
        }
        return remainder
    }

    static func powMod(_ base: FPBigUInt, _ exponent: FPBigUInt, _ modulus: FPBigUInt) -> FPBigUInt {
        var result = FPBigUInt(1)
        var current = mod(base, modulus)
        let bits = exponent.bitLength
        for index in 0..<bits {
            if exponent.bit(index) {
                result = mod(result * current, modulus)
            }
            if index + 1 < bits {
                current = mod(current * current, modulus)
            }
        }
        return result
    }

    func toBytes(count: Int) -> FPBytes {
        var output = FPBytes(repeating: 0, count: count)
        var position = count
        for limb in limbs {
            for shift in stride(from: 24, through: 0, by: -8) {
                position -= 1
                if position >= 0 {
                    output[position] = UInt8(truncatingIfNeeded: limb >> UInt32(shift))
                }
            }
        }
        return output
    }
}
