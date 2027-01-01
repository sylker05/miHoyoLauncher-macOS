import Foundation

struct FPSinfSelector: Equatable, Hashable {
    let user: UInt32
    let key: UInt32

    var identifier: String {
        String(format: "%08x:%08x", user, key)
    }
}

struct FPSinfAtom {
    let type: String
    let start: Int
    let end: Int
}

struct FPProfileMismatch: Error, LocalizedError {
    let message: String

    var errorDescription: String? { message }

    init(_ message: String) {
        self.message = message
    }
}

private let fpCurrentSINFRequiredRights = [
    "veID", "plat", "aver", "tran", "sing", "song", "tool", "medi", "mode",
]
private let fpMaximumCurrentSINFVerificationBytes = 256

func fpAscii(_ value: String) -> FPBytes {
    Array(value.utf8)
}

func fpLatin1(_ bytes: FPBytes) -> String {
    String(bytes: bytes, encoding: .isoLatin1) ?? ""
}

func fpParseSinfFields(_ blob: FPBytes) throws -> [FPSinfAtom] {
    let roots = try fpSinfAtoms(blob, 0, blob.count)
    guard roots.count == 1, roots[0].type == "sinf", roots[0].start == 8, roots[0].end == blob.count else {
        throw mhyFairPlayError("SINF must contain one complete root atom")
    }
    let children = try fpSinfAtoms(blob, roots[0].start, roots[0].end)
    let schi = try fpUniqueAtom(children, "schi")
    return try fpSinfAtoms(blob, schi.start, schi.end)
}

func fpSinfAtoms(_ blob: FPBytes, _ start: Int, _ end: Int) throws -> [FPSinfAtom] {
    var result: [FPSinfAtom] = []
    var cursor = start
    while cursor < end {
        guard end - cursor >= 8 else {
            throw mhyFairPlayError("SINF atom list has a truncated header")
        }
        let size = Int(fpBe32(blob, cursor))
        guard size >= 8, size <= end - cursor else {
            throw mhyFairPlayError("SINF atom has invalid bounds")
        }
        result.append(FPSinfAtom(type: fpLatin1(Array(blob[(cursor + 4)..<(cursor + 8)])),
                                 start: cursor + 8, end: cursor + size))
        cursor += size
    }
    return result
}

func fpUniqueAtom(_ atoms: [FPSinfAtom], _ type: String) throws -> FPSinfAtom {
    let matches = atoms.filter { $0.type == type }
    guard matches.count == 1, let found = matches.first else {
        throw mhyFairPlayError("SINF requires one \"\(type)\" atom, found \(matches.count)")
    }
    return found
}

func fpSinfSelector(_ blob: FPBytes, _ fields: [FPSinfAtom]) throws -> FPSinfSelector {
    let user = try fpUniqueAtom(fields, "user")
    let key = try fpUniqueAtom(fields, "key ")
    guard user.end - user.start == 4, key.end - key.start == 4 else {
        throw mhyFairPlayError("SINF user/key atom has invalid geometry")
    }
    return FPSinfSelector(user: fpBe32(blob, user.start), key: fpBe32(blob, key.start))
}

func fpParseSinfSelector(_ blob: FPBytes) throws -> FPSinfSelector {
    try fpSinfSelector(blob, try fpParseSinfFields(blob))
}

func fpSinfPrivatePayload(_ blob: FPBytes, _ fields: [FPSinfAtom]) throws -> FPBytes {
    let priv = try fpUniqueAtom(fields, "priv")
    guard priv.start >= 0, priv.end >= priv.start, priv.end <= blob.count else {
        throw mhyFairPlayError("SINF priv atom has invalid bounds")
    }
    return Array(blob[priv.start..<priv.end])
}

private func fpParseClearAtom(_ blob: FPBytes, _ offset: Int, _ limit: Int) throws -> FPSinfAtom {
    guard offset >= 0, limit <= blob.count, limit - offset >= 8 else {
        throw FPProfileMismatch("atom is truncated")
    }
    let size = Int(fpBe32(blob, offset))
    guard size >= 8, size <= limit - offset else {
        throw FPProfileMismatch("atom has invalid bounds")
    }
    return FPSinfAtom(type: fpLatin1(Array(blob[(offset + 4)..<(offset + 8)])),
                      start: offset, end: offset + size)
}

private func fpCurrentSINFRightsPayloadGeometry(_ rights: FPBytes) throws {
    guard rights.count >= 80, rights.count <= fpMaximumCurrentSINFVerificationBytes,
          rights.count.isMultiple(of: 8) else {
        throw FPProfileMismatch("current SINF rights have invalid geometry: \(rights.count) bytes")
    }
}

func fpCurrentSINFRightsGeometry(_ rights: FPBytes) throws -> Int {
    try fpCurrentSINFRightsPayloadGeometry(rights)
    let namedBytes = rights.count - 8
    var seen = Set<String>()
    for index in 0..<(namedBytes / 8) {
        let nameBytes = Array(rights[(index * 8)..<(index * 8 + 4)])
        guard nameBytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) else {
            throw FPProfileMismatch("current SINF right \(index) has an invalid name")
        }
        let name = fpLatin1(nameBytes)
        guard !seen.contains(name) else {
            throw FPProfileMismatch("current SINF rights contain duplicate \"\(name)\"")
        }
        seen.insert(name)
        if index < fpCurrentSINFRequiredRights.count && name != fpCurrentSINFRequiredRights[index] {
            throw FPProfileMismatch("current SINF right \(index) is \"\(name)\", want \"\(fpCurrentSINFRequiredRights[index])\"")
        }
        if index == fpCurrentSINFRequiredRights.count && name != "hi32" {
            throw FPProfileMismatch("current SINF right \(index) is \"\(name)\", want \"hi32\"")
        }
    }
    return namedBytes
}

private let fpCurrentSINFV3SourceBytes = 27 * 16
private let fpCurrentSINFModelV1Bytes = 8 + 4 + 4 + 32 + 16 + 16 + 16 * 256
private let fpCurrentSINFModelV2Bytes = 8 + 4 + 4 + 32 + 4 + 4 + 16 + 16 + 16 * 256
private let fpCurrentSINFModelV3Bytes = 8 + 4 + 4 + 32 + 4 + 4 + 4 + 4 + 4 + 16 + 16 * 256
    + fpCurrentSINFV3SourceBytes + 16 * 256

struct FPCurrentSINFModel {
    let version: Int
    let modelIdentity: FPBytes
    let selector: FPSinfSelector?
    let key: FPBytes
    let whitening: FPBytes
    let inputDecode: FPBytes
    let sourceOffset: Int
    let sourceBytes: Int
    let finalXor: UInt8
    let outputEncode: FPBytes
    let outputMask: FPBytes
    let postDecode: FPBytes
}

private func fpValidateBytePermutations(_ kind: String, _ tables: FPBytes) throws {
    guard !tables.isEmpty, tables.count % 256 == 0 else {
        throw mhyFairPlayError("current SINF \(kind) tables have invalid size")
    }
    for position in 0..<(tables.count / 256) {
        var seen = [Bool](repeating: false, count: 256)
        for value in tables[(position * 256)..<(position * 256 + 256)] {
            if seen[Int(value)] {
                throw mhyFairPlayError("current SINF \(kind) table \(position) is not a permutation")
            }
            seen[Int(value)] = true
        }
    }
}

func fpParseCurrentSINFModel(_ pack: FPBytes) throws -> FPCurrentSINFModel {
    guard pack.count >= 16, fpLe32(pack, 12) == UInt32(pack.count) else {
        throw mhyFairPlayError("invalid current SINF model envelope")
    }
    let legacyMagic = fpAscii("FPS26A4\u{0}")
    let v1Magic = fpAscii("FPSENR1\u{0}")
    let v2Magic = fpAscii("FPSENR2\u{0}")
    let v3Magic = fpAscii("FPSENR3\u{0}")
    let header = Array(pack[0..<8])
    let version: Int
    let modelIdentity: FPBytes
    var selector: FPSinfSelector?
    var payloadOffset: Int
    var sourceOffset = 0
    var sourceBytes = 0
    var finalXor: UInt8 = 0

    if pack.count == fpCurrentSINFModelV1Bytes,
       header == legacyMagic || header == v1Magic,
       fpLe32(pack, 8) == 1 {
        version = 1
        modelIdentity = Array(pack[16..<48])
        payloadOffset = 48
    } else if pack.count == fpCurrentSINFModelV2Bytes,
              header == v2Magic,
              fpLe32(pack, 8) == 2 {
        version = 2
        modelIdentity = Array(pack[16..<48])
        selector = FPSinfSelector(user: fpLe32(pack, 48), key: fpLe32(pack, 52))
        payloadOffset = 56
    } else if pack.count == fpCurrentSINFModelV3Bytes,
              header == v3Magic,
              fpLe32(pack, 8) == 3 {
        version = 3
        modelIdentity = Array(pack[16..<48])
        selector = FPSinfSelector(user: fpLe32(pack, 48), key: fpLe32(pack, 52))
        sourceOffset = Int(Int32(bitPattern: fpLe32(pack, 56)))
        sourceBytes = Int(fpLe32(pack, 60))
        finalXor = pack[64]
        guard pack[65] == 0, pack[66] == 0, pack[67] == 0,
              sourceOffset >= 0, sourceBytes == fpCurrentSINFV3SourceBytes else {
            throw mhyFairPlayError("invalid current SINF version 3 geometry")
        }
        payloadOffset = 68
    } else {
        throw mhyFairPlayError("invalid current SINF model envelope")
    }

    if version < 3 {
        let key = Array(pack[payloadOffset..<(payloadOffset + 16)])
        let whitening = Array(pack[(payloadOffset + 16)..<(payloadOffset + 32)])
        let inputDecode = Array(pack[(payloadOffset + 32)...])
        try fpValidateBytePermutations("input", inputDecode)
        return FPCurrentSINFModel(version: version, modelIdentity: modelIdentity, selector: selector,
                                  key: key, whitening: whitening, inputDecode: inputDecode,
                                  sourceOffset: 0, sourceBytes: 0, finalXor: 0,
                                  outputEncode: [], outputMask: [], postDecode: [])
    }

    let key = Array(pack[payloadOffset..<(payloadOffset + 16)])
    var cursor = payloadOffset + 16
    let outputEncode = Array(pack[cursor..<(cursor + 16 * 256)])
    cursor += 16 * 256
    let outputMask = Array(pack[cursor..<(cursor + fpCurrentSINFV3SourceBytes)])
    cursor += fpCurrentSINFV3SourceBytes
    let postDecode = Array(pack[cursor..<(cursor + 16 * 256)])
    try fpValidateBytePermutations("output", outputEncode)
    try fpValidateBytePermutations("post-codec", postDecode)
    return FPCurrentSINFModel(version: version, modelIdentity: modelIdentity, selector: selector,
                              key: key, whitening: [], inputDecode: [],
                              sourceOffset: sourceOffset, sourceBytes: sourceBytes, finalXor: finalXor,
                              outputEncode: outputEncode, outputMask: outputMask, postDecode: postDecode)
}

func fpLogicalFromInnerKey(_ innerKey: FPBytes) throws -> FPBytes {
    guard innerKey.count == 16 else { throw mhyFairPlayError("invalid inner key geometry") }
    var output = FPBytes(repeating: 0, count: 16)
    for word in 0..<4 {
        let decoded = fpBe32(innerKey, word * 4) &+ UInt32(13 + word) &* 0xA6B13D89
        output[word * 4] = UInt8(truncatingIfNeeded: decoded)
        output[word * 4 + 1] = UInt8(truncatingIfNeeded: decoded >> 8)
        output[word * 4 + 2] = UInt8(truncatingIfNeeded: decoded >> 16)
        output[word * 4 + 3] = UInt8(truncatingIfNeeded: decoded >> 24)
    }
    return output
}

private func fpValidateCurrentSINFPrivatePlaintext(_ plaintext: FPBytes) throws {
    let expected: [(String, Int)] = [("key ", 24), ("iviv", 24), ("tmpr", 24), ("righ", 0), ("name", 264)]
    var cursor = 0
    for (index, item) in expected.enumerated() {
        let atom: FPSinfAtom
        do {
            atom = try fpParseClearAtom(plaintext, cursor, plaintext.count)
        } catch {
            throw FPProfileMismatch("plaintext atom \(index): \(error.localizedDescription)")
        }
        guard atom.type == item.0 else {
            throw FPProfileMismatch("plaintext has invalid \(item.0) atom")
        }
        if item.0 == "righ" {
            do {
                try fpCurrentSINFRightsPayloadGeometry(Array(plaintext[(cursor + 8)..<atom.end]))
            } catch {
                throw FPProfileMismatch("plaintext has invalid rights: \(error.localizedDescription)")
            }
        } else if atom.end - cursor != item.1 {
            throw FPProfileMismatch("plaintext has invalid \(item.0) atom")
        }
        cursor = atom.end
    }
    guard cursor == plaintext.count else {
        throw FPProfileMismatch("plaintext has trailing data")
    }
}

private func fpCurrentSINFPrivatePlaintextLegacy(model: FPCurrentSINFModel, source: FPBytes) throws -> FPBytes {
    guard source.count >= 48 else {
        throw FPProfileMismatch("priv source is too short")
    }
    let bodyBytes = source.count - 16
    let trailerBytes = bodyBytes % 16
    let ciphertextBytes = bodyBytes - trailerBytes
    guard ciphertextBytes >= 32, trailerBytes == 0 || trailerBytes == 8 else {
        throw FPProfileMismatch("priv block geometry is invalid")
    }
    let encodedBytes = 16 + ciphertextBytes
    let trailer = Array(source[encodedBytes...])
    guard trailer.allSatisfy({ $0 == 0 }) else {
        throw FPProfileMismatch("priv trailer is not zero")
    }
    var logical = FPBytes(repeating: 0, count: encodedBytes)
    for index in 0..<encodedBytes {
        let position = index % 16
        let external = source[index] ^ model.whitening[position]
        logical[index] = model.inputDecode[position * 256 + Int(external)]
    }
    let encrypted = Array(logical[16..<encodedBytes])
    let decrypted: FPBytes
    do {
        decrypted = try fpAesCBC(encrypted, key: model.key, iv: Array(logical[0..<16]), encrypt: false)
    } catch {
        throw mhyFairPlayError("decode selected current SINF model: \(error.localizedDescription)")
    }
    let plaintext = decrypted + trailer
    try fpValidateCurrentSINFPrivatePlaintext(plaintext)
    return plaintext
}

private func fpValidateCurrentSINFV3Plaintext(_ plaintext: FPBytes) throws {
    guard plaintext.count == fpCurrentSINFV3SourceBytes else {
        throw FPProfileMismatch("version 3 plaintext has invalid size")
    }
    guard Array(plaintext[0..<4]) == fpAscii("itun"), fpBe32(plaintext, 4) == 12,
          Array(plaintext[8..<12]) == fpAscii("vers"), fpBe32(plaintext, 12) == 1 else {
        throw FPProfileMismatch("version 3 plaintext has invalid header")
    }
    let expected: [(Int, Int, String)] = [
        (16, 24, "key "), (40, 24, "iviv"), (64, 24, "tmpr"), (88, 88, "righ"), (176, 264, "name"),
    ]
    for (offset, size, type) in expected {
        guard fpBe32(plaintext, offset) == UInt32(size),
              Array(plaintext[(offset + 4)..<(offset + 8)]) == fpAscii(type) else {
            throw FPProfileMismatch("version 3 plaintext has invalid \(type) field")
        }
    }
    guard 176 + Int(fpBe32(plaintext, 176)) == plaintext.count + 8 else {
        throw FPProfileMismatch("version 3 plaintext has invalid name geometry")
    }
}

private func fpCurrentSINFPrivateKeyV3(model: FPCurrentSINFModel, sinf: FPBytes, fields: [FPSinfAtom]) throws -> FPBytes {
    let priv = try fpUniqueAtom(fields, "priv")
    let start = model.sourceOffset
    let end = start + model.sourceBytes
    guard start >= priv.start, start <= priv.end, end >= start, end <= sinf.count else {
        throw FPProfileMismatch("version 3 source has invalid bounds")
    }
    let source = Array(sinf[start..<end])
    guard source.count == fpCurrentSINFV3SourceBytes else {
        throw FPProfileMismatch("version 3 source has invalid geometry")
    }
    var internalBytes = FPBytes(repeating: 0, count: source.count)
    for offset in stride(from: 0, to: source.count, by: 16) {
        internalBytes.replaceSubrange(offset..<(offset + 16), with: try fpAesBlockDecrypt(Array(source[offset..<(offset + 16)]), key: model.key))
    }
    var plaintext = FPBytes(repeating: 0, count: source.count)
    for index in 0..<internalBytes.count {
        let position = index % 16
        let external = model.outputEncode[position * 256 + Int(internalBytes[index])] ^ model.outputMask[index]
        plaintext[index] = model.postDecode[position * 256 + Int(external)] ^ model.finalXor
    }
    try fpValidateCurrentSINFV3Plaintext(plaintext)
    return Array(plaintext[24..<40])
}

private func fpCurrentSINFPrivateKey(model: FPCurrentSINFModel, sinf: FPBytes, fields: [FPSinfAtom]) throws -> FPBytes {
    if model.version == 3 {
        return try fpCurrentSINFPrivateKeyV3(model: model, sinf: sinf, fields: fields)
    }
    let source = try fpSinfPrivatePayload(sinf, fields)
    let plaintext = try fpCurrentSINFPrivatePlaintextLegacy(model: model, source: source)
    return Array(plaintext[8..<24])
}

func fpResolveLogicalKey(sinf: FPBytes, modelPack: FPBytes) throws -> FPBytes {
    let model = try fpParseCurrentSINFModel(modelPack)
    let fields = try fpParseSinfFields(sinf)
    let selector = try fpSinfSelector(sinf, fields)
    let privatePayload = try fpSinfPrivatePayload(sinf, fields)
    let profile = "\(selector.identifier) (sinf_sha256=\(fpSha256Hex(sinf)) priv_bytes=\(privatePayload.count) priv_sha256=\(fpSha256Hex(privatePayload)))"
    if let supported = model.selector, selector != supported {
        throw mhyFairPlayError("enrollment model is bound to selector \(supported.identifier), but IPA has \(profile)")
    }
    let innerKey: FPBytes
    do {
        innerKey = try fpCurrentSINFPrivateKey(model: model, sinf: sinf, fields: fields)
    } catch let mismatch as FPProfileMismatch {
        throw mhyFairPlayError("enrollment model cannot decode SINF \(profile): \(mismatch.message)")
    }
    return try fpLogicalFromInnerKey(innerKey)
}

private let fpFixedPageAESKey: FPBytes = [
    0xF5, 0x88, 0xFF, 0xE1, 0x89, 0xF9, 0x89, 0xF8,
    0xE1, 0xF8, 0x89, 0xFE, 0x8A, 0xE1, 0xF4, 0xFE,
]
private let fpPageFoldPermutations: [[Int]] = [
    [0, 1, 2, 3, 4, 5, 6, 7],
    [2, 1, 0, 3, 4, 7, 6, 5],
    [2, 0, 4, 1, 6, 3, 7, 5],
    [1, 2, 4, 0, 7, 3, 5, 6],
]
private let fpPageFoldPairXOR: [UInt32] = [0x68547C2E, 0x7E05E1DE, 0xD495038B, 0x0AB24ADD]
private let fpPageFoldOutputXOR: [UInt32] = [0x5B7198C7, 0xEB5DE22C, 0x0F8AA8FA, 0xF6E1BB3F]

func fpAppMaskFromLogicalKey(_ logical: FPBytes) throws -> FPBytes {
    guard logical.count == 16 else { throw mhyFairPlayError("invalid logical key geometry") }
    var output = FPBytes(repeating: 0, count: 16)
    for word in 0..<4 {
        let inner = fpLe32(logical, word * 4) &- UInt32(word + 13) &* 0xA6B13D89
        let whitening = fpBe32(fpFixedPageAESKey, word * 4)
        let value = inner ^ whitening
        output[word * 4] = UInt8(truncatingIfNeeded: value >> 24)
        output[word * 4 + 1] = UInt8(truncatingIfNeeded: value >> 16)
        output[word * 4 + 2] = UInt8(truncatingIfNeeded: value >> 8)
        output[word * 4 + 3] = UInt8(truncatingIfNeeded: value)
    }
    return output
}

func fpPageFold(_ data: FPBytes) throws -> FPBytes {
    guard data.count == 16 else { throw mhyFairPlayError("invalid page fold geometry") }
    var initial = [UInt16](repeating: 0, count: 8)
    for index in 0..<8 {
        initial[index] = UInt16(data[index * 2]) << 8 | UInt16(data[index * 2 + 1])
    }
    var state = initial
    for permutation in fpPageFoldPermutations {
        var next = [UInt16](repeating: 0, count: 8)
        for pair in 0..<4 {
            let total = UInt32(state[permutation[pair * 2]]) &+ UInt32(state[permutation[pair * 2 + 1]])
            let square = (total &* total) ^ fpPageFoldPairXOR[pair] ^ (total >> 16)
            next[pair * 2] = UInt16(truncatingIfNeeded: square & 0xFFFF)
            next[pair * 2 + 1] = UInt16(truncatingIfNeeded: square >> 16)
        }
        state = next
    }
    func pack(_ high: Int, _ low: Int) -> UInt32 {
        UInt32(state[high]) << 16 | UInt32(state[low])
    }
    let combined: [UInt32] = [
        pack(3, 2) &+ pack(1, 0),
        pack(6, 4) &+ pack(2, 0),
        pack(7, 5) &+ pack(3, 0),
        pack(7, 6) &+ pack(5, 4),
    ]
    var output = FPBytes(repeating: 0, count: 16)
    for pair in 0..<4 {
        let square = UInt64(combined[pair]) * UInt64(combined[pair])
        let folded = UInt32(truncatingIfNeeded: square) ^ UInt32(truncatingIfNeeded: square >> 32) ^ fpPageFoldOutputXOR[pair]
        let first = initial[pair * 2] ^ UInt16(truncatingIfNeeded: folded & 0xFFFF)
        let second = initial[pair * 2 + 1] ^ UInt16(truncatingIfNeeded: folded >> 16)
        output[pair * 4] = UInt8(truncatingIfNeeded: first >> 8)
        output[pair * 4 + 1] = UInt8(truncatingIfNeeded: first)
        output[pair * 4 + 2] = UInt8(truncatingIfNeeded: second >> 8)
        output[pair * 4 + 3] = UInt8(truncatingIfNeeded: second)
    }
    return output
}

struct FPPageKeyDeriver {
    let key: FPBytes

    init(appMask: FPBytes) {
        key = fpXor(fpFixedPageAESKey, appMask)
    }

    func blockEncrypt(_ block: FPBytes) throws -> FPBytes {
        try fpAesBlockEncrypt(block, key: key)
    }

    func pageKeyWithPadding(wrapped: FPBytes, padding: FPBytes) throws -> FPBytes {
        guard wrapped.count == 16, padding.count == 8 else {
            throw mhyFairPlayError("invalid page key geometry")
        }
        let p0 = Array(wrapped[8..<16]) + padding
        let p1 = wrapped
        let p2 = padding + Array(wrapped[0..<8])
        let e0 = try fpAesBlockEncrypt(p0, key: key)
        let e1 = try fpAesBlockEncrypt(p1, key: key)
        let e2 = try fpAesBlockEncrypt(p2, key: key)
        var state = try fpPageFold(e0)
        state = fpXor(state, e1)
        state = try fpPageFold(state)
        state = fpXor(state, e2)
        return try fpPageFold(state)
    }

    func pageKey(wrapped: FPBytes, cryptOffset: UInt64) throws -> FPBytes {
        var padding = FPBytes(repeating: 0, count: 8)
        for index in 0..<8 {
            padding[index] = UInt8(truncatingIfNeeded: cryptOffset >> UInt64((7 - index) * 8))
        }
        return try pageKeyWithPadding(wrapped: wrapped, padding: padding)
    }
}
