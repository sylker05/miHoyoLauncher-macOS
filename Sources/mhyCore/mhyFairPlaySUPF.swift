import Foundation

private let fpOIDCN = "2.5.4.3"
private let fpOIDO = "2.5.4.10"
private let fpOIDOU = "2.5.4.11"
private let fpOIDBasicConstraints = "2.5.29.19"
private let fpOIDRSAEncryption = "1.2.840.113549.1.1.1"
private let fpOIDSHA1WithRSA = "1.2.840.113549.1.1.5"

private let fpFairPlayCAModulusHex =
    "b2673c5d2ae78ff277cfef31bcd104fdea9fd08629900aa3ff644aef69f40ab9" +
    "efc4c463ca3a2d213d528c238929aadb17dccb28c469cd7224c210c1f4781d31" +
    "16c5e6ea191d2a33be80abdc1148062a1f0e6181cd799a5d12f48490c87cf678" +
    "9b52f8faf1886e1072f85dcb88ecb6551497a44d0bc14f276799a6a4b3d7daad"

struct FPDERItem {
    let tag: UInt8
    let contentStart: Int
    let contentEnd: Int
    let next: Int
}

private func fpDERError(_ message: String) -> mhyFairPlayError {
    mhyFairPlayError("DER: \(message)")
}

private func fpDerRead(_ data: FPBytes, _ startOffset: Int) throws -> FPDERItem {
    guard startOffset < data.count else { throw fpDERError("DER is truncated") }
    var offset = startOffset
    let tag = data[offset]
    offset += 1
    guard offset < data.count else { throw fpDERError("DER length is truncated") }
    let first = data[offset]
    offset += 1
    let length: Int
    if first & 0x80 != 0 {
        let count = Int(first & 0x7F)
        guard count != 0, count <= 8, offset + count <= data.count else {
            throw fpDERError("unsupported DER length")
        }
        var value = 0
        for index in 0..<count {
            value = value << 8 | Int(data[offset + index])
        }
        length = value
        offset += count
    } else {
        length = Int(first)
    }
    let end = offset + length
    guard end <= data.count else { throw fpDERError("DER content exceeds input") }
    return FPDERItem(tag: tag, contentStart: offset, contentEnd: end, next: end)
}

private func fpDerChildren(_ data: FPBytes, _ start: Int, _ end: Int) throws -> [FPDERItem] {
    var children: [FPDERItem] = []
    var cursor = start
    while cursor < end {
        let item = try fpDerRead(data, cursor)
        guard item.next <= end else { throw fpDERError("DER child exceeds parent") }
        children.append(item)
        cursor = item.next
    }
    guard cursor == end else { throw fpDERError("DER children do not fill parent") }
    return children
}

private func fpDerOID(_ data: FPBytes, _ start: Int, _ end: Int) throws -> String {
    guard start < end else { throw fpDERError("empty OID") }
    let first = Int(data[start])
    var values = [first / 40, first % 40]
    var value = 0
    if start + 1 < end {
        for index in (start + 1)..<end {
            let byte = data[index]
            value = value << 7 | Int(byte & 0x7F)
            if byte & 0x80 == 0 {
                values.append(value)
                value = 0
            }
        }
    }
    if data[end - 1] & 0x80 != 0 { throw fpDERError("truncated OID") }
    return values.map(String.init).joined(separator: ".")
}

private func fpDerInt(_ data: FPBytes, _ start: Int, _ end: Int) throws -> FPBigUInt {
    guard start < end else { throw fpDERError("empty INTEGER") }
    return FPBigUInt(bytes: Array(data[start..<end]))
}

private func fpParseX509Name(_ data: FPBytes, _ start: Int, _ end: Int) throws -> [String: [String]] {
    var attributes: [String: [String]] = [:]
    for rdn in try fpDerChildren(data, start, end) {
        guard rdn.tag == 0x31 else { throw fpDERError("expected SET in Name") }
        for atv in try fpDerChildren(data, rdn.contentStart, rdn.contentEnd) {
            guard atv.tag == 0x30 else { throw fpDERError("expected SEQUENCE in RDN") }
            let parts = try fpDerChildren(data, atv.contentStart, atv.contentEnd)
            guard parts.count == 2, parts[0].tag == 0x06 else {
                throw fpDERError("invalid AttributeTypeAndValue")
            }
            let oid = try fpDerOID(data, parts[0].contentStart, parts[0].contentEnd)
            let raw = Array(data[parts[1].contentStart..<parts[1].contentEnd])
            let value: String
            if [0x0C, 0x13, 0x16, 0x14, 0x1A].contains(parts[1].tag) {
                value = String(decoding: raw, as: UTF8.self)
            } else if parts[1].tag == 0x1E {
                value = String(bytes: raw, encoding: .utf16BigEndian) ?? String(decoding: raw, as: UTF8.self)
            } else {
                value = String(decoding: raw, as: UTF8.self)
            }
            attributes[oid, default: []].append(value)
        }
    }
    return attributes
}

struct FPX509Certificate {
    let tbsRaw: FPBytes
    let signatureAlgorithmOID: String
    let signature: FPBytes
    let issuer: [String: [String]]
    let subject: [String: [String]]
    let publicModulus: FPBigUInt
    let publicExponent: FPBigUInt
    let isCA: Bool
}

private func fpParseX509Certificate(_ certificate: FPBytes) throws -> FPX509Certificate {
    let outer = try fpDerRead(certificate, 0)
    guard outer.tag == 0x30 else { throw fpDERError("certificate is not a SEQUENCE") }
    let top = try fpDerChildren(certificate, outer.contentStart, outer.contentEnd)
    guard top.count == 3, top[0].tag == 0x30, top[1].tag == 0x30, top[2].tag == 0x03 else {
        throw fpDERError("certificate structure is invalid")
    }
    let tbsItem = top[0]
    let tbsRaw = Array(certificate[outer.contentStart..<tbsItem.next])
    let sigAlgChildren = try fpDerChildren(certificate, top[1].contentStart, top[1].contentEnd)
    guard let firstSigAlg = sigAlgChildren.first, firstSigAlg.tag == 0x06 else {
        throw fpDERError("signature algorithm is invalid")
    }
    let signatureAlgOID = try fpDerOID(certificate, firstSigAlg.contentStart, firstSigAlg.contentEnd)
    guard top[2].contentStart < top[2].contentEnd, certificate[top[2].contentStart] == 0 else {
        throw fpDERError("signature BIT STRING has unused bits")
    }
    let signature = Array(certificate[(top[2].contentStart + 1)..<top[2].contentEnd])
    let tbsChildren = try fpDerChildren(certificate, tbsItem.contentStart, tbsItem.contentEnd)
    var index = 0
    if let first = tbsChildren.first, first.tag == 0xA0 { index = 1 }
    guard tbsChildren.count >= index + 6 else {
        throw fpDERError("TBSCertificate is truncated")
    }
    let serial = tbsChildren[index]
    _ = serial
    let issuer = tbsChildren[index + 2]
    let subject = tbsChildren[index + 4]
    let spki = tbsChildren[index + 5]
    let issuerName = try fpParseX509Name(certificate, issuer.contentStart, issuer.contentEnd)
    let subjectName = try fpParseX509Name(certificate, subject.contentStart, subject.contentEnd)
    let spkiChildren = try fpDerChildren(certificate, spki.contentStart, spki.contentEnd)
    guard spkiChildren.count == 2, spkiChildren[0].tag == 0x30, spkiChildren[1].tag == 0x03 else {
        throw fpDERError("SubjectPublicKeyInfo is invalid")
    }
    let algChildren = try fpDerChildren(certificate, spkiChildren[0].contentStart, spkiChildren[0].contentEnd)
    guard let alg = algChildren.first, alg.tag == 0x06 else {
        throw fpDERError("SubjectPublicKeyInfo algorithm is invalid")
    }
    let publicAlg = try fpDerOID(certificate, alg.contentStart, alg.contentEnd)
    guard publicAlg == fpOIDRSAEncryption else {
        throw fpDERError("FairPlay certificate public key is not RSA")
    }
    let bitContent = Array(certificate[spkiChildren[1].contentStart..<spkiChildren[1].contentEnd])
    guard !bitContent.isEmpty, bitContent[0] == 0 else {
        throw fpDERError("SubjectPublicKey BIT STRING is invalid")
    }
    let keyItem = try fpDerRead(bitContent, 1)
    guard keyItem.tag == 0x30, keyItem.next == bitContent.count else {
        throw fpDERError("RSAPublicKey is invalid")
    }
    let keyParts = try fpDerChildren(bitContent, keyItem.contentStart, keyItem.contentEnd)
    guard keyParts.count >= 2, keyParts[0].tag == 0x02, keyParts[1].tag == 0x02 else {
        throw fpDERError("RSAPublicKey fields are invalid")
    }
    let modulus = try fpDerInt(bitContent, keyParts[0].contentStart, keyParts[0].contentEnd)
    let exponent = try fpDerInt(bitContent, keyParts[1].contentStart, keyParts[1].contentEnd)

    var isCA = false
    if tbsChildren.count > index + 6 {
        for child in tbsChildren[(index + 6)...] where child.tag == 0xA3 {
            let extSeq = try fpDerRead(certificate, child.contentStart)
            guard extSeq.tag == 0x30 else { throw fpDERError("extensions are invalid") }
            for ext in try fpDerChildren(certificate, extSeq.contentStart, extSeq.contentEnd) {
                guard ext.tag == 0x30 else { throw fpDERError("extension is invalid") }
                let fields = try fpDerChildren(certificate, ext.contentStart, ext.contentEnd)
                guard fields.count >= 2, fields[0].tag == 0x06 else {
                    throw fpDERError("extension structure is invalid")
                }
                let oid = try fpDerOID(certificate, fields[0].contentStart, fields[0].contentEnd)
                let valueField = fields[fields.count - 1]
                guard valueField.tag == 0x04 else {
                    throw fpDERError("extension value is invalid")
                }
                if oid == fpOIDBasicConstraints {
                    let inner = Array(certificate[valueField.contentStart..<valueField.contentEnd])
                    let seq = try fpDerRead(inner, 0)
                    guard seq.tag == 0x30 else { throw fpDERError("basicConstraints is invalid") }
                    let bc = try fpDerChildren(inner, seq.contentStart, seq.contentEnd)
                    if let first = bc.first, first.tag == 0x01 {
                        let value = Array(inner[first.contentStart..<first.contentEnd])
                        isCA = !(value.count == 1 && value[0] == 0)
                    }
                }
            }
        }
    }
    return FPX509Certificate(tbsRaw: tbsRaw, signatureAlgorithmOID: signatureAlgOID,
                             signature: signature, issuer: issuerName, subject: subjectName,
                             publicModulus: modulus, publicExponent: exponent, isCA: isCA)
}

private func fpRSAPKCS1v15Verify(modulus: FPBigUInt, exponent: FPBigUInt,
                                 digest: FPBytes, signature: FPBytes, hashName: String) throws {
    guard !modulus.isZero, !(exponent < FPBigUInt(2)) else {
        throw mhyFairPlayError("invalid RSA public key")
    }
    let k = (modulus.bitLength + 7) / 8
    guard signature.count == k else {
        throw mhyFairPlayError("RSA signature has invalid length")
    }
    let s = FPBigUInt(bytes: signature)
    guard s < modulus else {
        throw mhyFairPlayError("RSA signature out of range")
    }
    let em = FPBigUInt.powMod(s, exponent, modulus).toBytes(count: k)
    let prefix: FPBytes
    switch hashName {
    case "sha1": prefix = fpHexBytes("3021300906052b0e03021a05000414")!
    case "sha256": prefix = fpHexBytes("3031300d060960864801650304020105000420")!
    default: throw mhyFairPlayError("unsupported RSA hash")
    }
    let t = prefix + digest
    guard k >= t.count + 11 else { throw mhyFairPlayError("RSA key too small") }
    let expected = [UInt8(0), UInt8(1)] + FPBytes(repeating: 0xFF, count: k - t.count - 3) + [0] + t
    guard em.count == expected.count, zip(em, expected).allSatisfy({ $0 == $1 }) else {
        throw mhyFairPlayError("RSA signature verification failed")
    }
}

private func fpVerifyFairPlayLeafCertificate(_ cert: FPX509Certificate, authorityN: FPBigUInt, authorityE: UInt32 = 65537) throws {
    guard cert.signatureAlgorithmOID == fpOIDSHA1WithRSA, cert.signature.count == 128 else {
        throw mhyFairPlayError("FairPlay certificate has unsupported authority signature")
    }
    guard (cert.issuer[fpOIDCN] ?? []) == ["Apple FairPlay Certification Authority"],
          (cert.issuer[fpOIDO] ?? []) == ["Apple Inc."],
          (cert.issuer[fpOIDOU] ?? []) == ["Apple Certification Authority"] else {
        throw mhyFairPlayError("FairPlay certificate has an unexpected authority")
    }
    let commonNames = cert.subject[fpOIDCN] ?? []
    guard (cert.subject[fpOIDO] ?? []) == ["Apple Inc."],
          (cert.subject[fpOIDOU] ?? []) == ["Apple FairPlay"],
          commonNames.count == 1,
          commonNames[0].hasPrefix("SINF.") || commonNames[0].hasPrefix("AP."),
          !cert.isCA else {
        throw mhyFairPlayError("FairPlay certificate has an unexpected subject")
    }
    try fpRSAPKCS1v15Verify(modulus: authorityN, exponent: FPBigUInt(authorityE),
                            digest: fpSha1(cert.tbsRaw), signature: cert.signature, hashName: "sha1")
}

private func fpVerifyEnvelope(variant: Int, signedPrefix: FPBytes, certificateBytes: FPBytes,
                              signature: FPBytes, authorityN: FPBigUInt? = nil) throws {
    let authority = authorityN ?? FPBigUInt(bytes: fpHexBytes(fpFairPlayCAModulusHex)!)
    guard !authority.isZero else { throw mhyFairPlayError("invalid FairPlay authority key") }
    let cert: FPX509Certificate
    do {
        cert = try fpParseX509Certificate(certificateBytes)
    } catch {
        throw mhyFairPlayError("parse FairPlay certificate: \(error.localizedDescription)")
    }
    try fpVerifyFairPlayLeafCertificate(cert, authorityN: authority)
    guard cert.publicModulus.bitLength == 1024,
          cert.publicExponent == FPBigUInt(65537),
          signature.count == 128 else {
        throw mhyFairPlayError("FairPlay certificate has unsupported RSA key geometry")
    }
    let digest: FPBytes
    let hashName: String
    if variant == 1 || variant == 3 {
        digest = fpSha1(signedPrefix)
        hashName = "sha1"
    } else if variant == 4 || variant == 5 {
        digest = fpSha256(signedPrefix)
        hashName = "sha256"
    } else {
        throw mhyFairPlayError("FairPlay envelope variant \(variant) is unsupported")
    }
    try fpRSAPKCS1v15Verify(modulus: cert.publicModulus, exponent: cert.publicExponent,
                            digest: digest, signature: signature, hashName: hashName)
}

struct FPSUPFArchitecture {
    let cpuType: UInt32
    let cpuSubtype: UInt32
    let records: [FPBytes]
    var signatureSHA1: FPBytes?
}

struct FPSUPF {
    let variant: Int
    var architectures: [FPSUPFArchitecture]
    var universalSignatureSHA1: FPBytes?

    func recordsFor(cpuType: UInt32, cpuSubtype: UInt32) throws -> [FPBytes] {
        for architecture in architectures
        where architecture.cpuType == cpuType && architecture.cpuSubtype == cpuSubtype {
            return architecture.records
        }
        throw mhyFairPlayError(String(format: "SUPF has no matching architecture %#x/%#x", cpuType, cpuSubtype))
    }

    func validateSignatureBinding(executable: FPBytes, layout: FPMachoLayout) throws {
        for architecture in architectures
        where architecture.cpuType == layout.cpuType && architecture.cpuSubtype == layout.cpuSubtype {
            if let expected = architecture.signatureSHA1 {
                try fpValidateSupfSignatureBinding(executable, layout, expected)
            }
            return
        }
        throw mhyFairPlayError("SUPF signature binding has no matching architecture")
    }

    func validateUniversalSignatureBinding(executable: FPBytes, slices: [FPMachoSlice]) throws {
        guard let expected = universalSignatureSHA1 else { return }
        var combined: FPBytes = []
        var count = 0
        for slice in slices {
            let start = slice.offset + slice.layout.signatureOffset
            let size = slice.layout.signatureSize
            let sliceEnd = slice.offset + slice.size
            guard size != 0, start >= slice.offset, sliceEnd >= slice.offset,
                  start <= executable.count, size <= executable.count - start,
                  start + size <= sliceEnd else {
                throw mhyFairPlayError("SUPP universal signature binding has invalid slice extent")
            }
            combined.append(contentsOf: executable[start..<(start + size)])
            count += 1
        }
        guard count != 0, fpSha1(combined) == expected else {
            throw mhyFairPlayError("SUPP universal signature binding mismatch")
        }
    }
}

private func fpValidateSupfSignatureBinding(_ executable: FPBytes, _ layout: FPMachoLayout, _ expected: FPBytes) throws {
    let start = layout.signatureOffset
    let size = layout.signatureSize
    guard size != 0, start <= executable.count, size <= executable.count - start else {
        throw mhyFairPlayError("SUPF signature binding has invalid signature extent")
    }
    guard fpSha1(Array(executable[start..<(start + size)])) == expected else {
        throw mhyFairPlayError("SUPF signature binding mismatch")
    }
}

func fpParseSUPF(_ blob: FPBytes) throws -> FPSUPF {
    guard blob.count >= 12 else { throw mhyFairPlayError("SUPF is truncated") }
    let variant = Int(blob[0])
    guard variant == 3 || variant == 5 else {
        throw mhyFairPlayError("unsupported SUPF variant \(variant)")
    }
    let outerEnd = 8 + Int(fpBe32(blob, 4))
    guard outerEnd <= blob.count else { throw mhyFairPlayError("SUPF outer payload exceeds file") }
    let count = Int(fpBe32(blob, 8))
    guard count != 0, count <= 32 else { throw mhyFairPlayError("SUPF architecture count is invalid") }
    var seen = Set<UInt64>()
    var cursor = 12
    var architectures: [FPSUPFArchitecture] = []
    for _ in 0..<count {
        guard cursor + 4 <= outerEnd else {
            throw mhyFairPlayError("SUPF architecture length is truncated")
        }
        let length = Int(fpBe32(blob, cursor))
        let start = cursor + 4
        let end = start + length
        guard start + 8 <= end, end <= outerEnd else {
            throw mhyFairPlayError("SUPF architecture has invalid geometry")
        }
        let cpuType = fpBe32(blob, start)
        let cpuSubtype = fpBe32(blob, start + 4)
        let identifier = UInt64(cpuType) << 32 | UInt64(cpuSubtype)
        guard !seen.contains(identifier) else {
            throw mhyFairPlayError(String(format: "duplicate SUPF architecture %#x/%#x", cpuType, cpuSubtype))
        }
        seen.insert(identifier)
        var payload = start + 8
        var signatureSHA1: FPBytes?
        if variant == 3 {
            guard end - payload >= 20 else { throw mhyFairPlayError("SUPF signature hash is truncated") }
            signatureSHA1 = Array(blob[payload..<(payload + 20)])
            payload += 20
        }
        guard payload + 4 <= end else {
            throw mhyFairPlayError("SUPF page count is truncated")
        }
        let pages = Int(fpBe32(blob, payload))
        let keys = payload + 4
        guard pages >= 0, keys + pages * 32 == end else {
            throw mhyFairPlayError("SUPF page-key table has inconsistent length")
        }
        var records: [FPBytes] = []
        if pages > 0 {
            for page in 0..<pages {
                records.append(Array(blob[(keys + page * 32)..<(keys + (page + 1) * 32)]))
            }
        }
        architectures.append(FPSUPFArchitecture(cpuType: cpuType, cpuSubtype: cpuSubtype,
                                                records: records, signatureSHA1: signatureSHA1))
        cursor = end
    }
    guard cursor == outerEnd else { throw mhyFairPlayError("SUPF records do not fill outer payload") }
    return FPSUPF(variant: variant, architectures: architectures)
}

func fpParseSUPPWithCA(_ blob: FPBytes, authorityN: FPBigUInt? = nil) throws -> (Int, [FPBytes], FPBytes?) {
    guard blob.count >= 8 else { throw mhyFairPlayError("SUPP is truncated") }
    let variant = Int(blob[0])
    guard variant == 1 || variant == 4 else {
        throw mhyFairPlayError("unsupported SUPP variant \(variant)")
    }
    var cursor = 4
    var signatureSHA1: FPBytes?
    if variant == 1 {
        guard blob.count - cursor >= 24 else { throw mhyFairPlayError("SUPP signature hash is truncated") }
        signatureSHA1 = Array(blob[cursor..<(cursor + 20)])
        cursor += 20
    }
    guard blob.count - cursor >= 4 else { throw mhyFairPlayError("SUPP page count is truncated") }
    let pages = Int(fpBe32(blob, cursor))
    cursor += 4
    guard pages != 0, blob.count - cursor >= 4 + 128,
          pages <= (blob.count - cursor - 4 - 128) / 32 else {
        throw mhyFairPlayError("SUPP page records have invalid geometry")
    }
    let end = cursor + pages * 32
    let signedPrefix = Array(blob[0..<end])
    let certificateBytes = Int(fpBe32(blob, end))
    let certificateStart = end + 4
    guard certificateBytes != 0, certificateBytes == blob.count - certificateStart - 128 else {
        throw mhyFairPlayError("SUPP certificate and signature have invalid geometry")
    }
    let certificateEnd = certificateStart + certificateBytes
    do {
        try fpVerifyEnvelope(variant: variant, signedPrefix: signedPrefix,
                             certificateBytes: Array(blob[certificateStart..<certificateEnd]),
                             signature: Array(blob[certificateEnd...]), authorityN: authorityN)
    } catch {
        throw mhyFairPlayError("SUPP envelope: \(error.localizedDescription)")
    }
    var records: [FPBytes] = []
    for index in 0..<pages {
        records.append(Array(blob[(cursor + index * 32)..<(cursor + (index + 1) * 32)]))
    }
    return (variant, records, signatureSHA1)
}

func fpSUPPArchitecturesForSlices(records: [FPBytes], signatureSHA1: FPBytes?, slices: [FPMachoSlice]) throws -> [FPSUPFArchitecture] {
    guard !slices.isEmpty else { throw mhyFairPlayError("SUPP has no Mach-O slices") }
    let page = fpPageBytes
    if slices.count == 1, slices[0].offset == 0 {
        let layout = slices[0].layout
        let start = layout.cryptOffset
        let size = layout.cryptSize
        guard size != 0, start % page == 0, size % page == 0 else {
            throw mhyFairPlayError("SUPP encrypted range is not page aligned")
        }
        let end = start + size
        guard records.count == end / page else {
            throw mhyFairPlayError("SUPP record count does not match encrypted range")
        }
        return [FPSUPFArchitecture(cpuType: layout.cpuType, cpuSubtype: layout.cpuSubtype,
                                   records: Array(records[(start / page)...]), signatureSHA1: signatureSHA1)]
    }
    var encrypted: [FPMachoSlice] = []
    var lastEnd = 0
    var seen = Set<UInt64>()
    for slice in slices {
        let layout = slice.layout
        if layout.cryptID == 0 { continue }
        let start = slice.offset + layout.cryptOffset
        let end = start + layout.cryptSize
        let sliceEnd = slice.offset + slice.size
        guard start >= slice.offset, end >= start, start % page == 0, end % page == 0,
              sliceEnd >= slice.offset, end <= sliceEnd else {
            throw mhyFairPlayError("SUPP universal encrypted range has invalid geometry")
        }
        let identifier = UInt64(layout.cpuType) << 32 | UInt64(layout.cpuSubtype)
        guard !seen.contains(identifier) else {
            throw mhyFairPlayError(String(format: "SUPP universal image has duplicate architecture %#x/%#x", layout.cpuType, layout.cpuSubtype))
        }
        seen.insert(identifier)
        encrypted.append(slice)
        lastEnd = max(lastEnd, end)
    }
    guard !encrypted.isEmpty, records.count == lastEnd / page else {
        throw mhyFairPlayError("SUPP record count does not match universal encrypted ranges")
    }
    var architectures: [FPSUPFArchitecture] = []
    for slice in encrypted {
        let layout = slice.layout
        let start = (slice.offset + layout.cryptOffset) / page
        let end = start + layout.cryptSize / page
        architectures.append(FPSUPFArchitecture(cpuType: layout.cpuType, cpuSubtype: layout.cpuSubtype,
                                                records: Array(records[start..<end]), signatureSHA1: nil))
    }
    return architectures
}
