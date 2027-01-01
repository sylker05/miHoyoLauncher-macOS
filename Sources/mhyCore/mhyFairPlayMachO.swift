import Foundation

private let fpMHMAGIC32: UInt32 = 0xFEEDFACE
private let fpMHMAGIC64: UInt32 = 0xFEEDFACF
private let fpMHCIGAM32: UInt32 = 0xCEFAEDFE
private let fpMHCIGAM64: UInt32 = 0xCFFAEDFE
private let fpFATMagic: UInt32 = 0xCAFEBABE
private let fpFATCigam: UInt32 = 0xBEBAFECA
private let fpFATMagic64: UInt32 = 0xCAFEBABF
private let fpFATCigam64: UInt32 = 0xBFBAFECA
private let fpCPUTypeARM: UInt32 = 0x0000000C
private let fpCPUTypeARM64: UInt32 = 0x0100000C
private let fpCPUTypeARM64_32: UInt32 = 0x0200000C
private let fpLCCodeSignature: UInt32 = 0x1D
private let fpLCSegment: UInt32 = 0x01
private let fpLCSegment64: UInt32 = 0x19
private let fpLCEncryptionInfo: UInt32 = 0x21
private let fpLCEncryptionInfo64: UInt32 = 0x2C
private let fpSectionAttrPureInstructions: UInt32 = 0x80000000
private let fpSectionAttrSomeInstructions: UInt32 = 0x00000400
private let fpCSMagicEmbeddedSignature: UInt32 = 0xFADE0CC0
private let fpCSMagicCodeDirectory: UInt32 = 0xFADE0C02
let fpPageBytes = 4096

private func fpReadU32(_ bytes: FPBytes, _ offset: Int, littleEndian: Bool) -> UInt32 {
    littleEndian ? fpLe32(bytes, offset) : fpBe32(bytes, offset)
}

private func fpReadU64(_ bytes: FPBytes, _ offset: Int, littleEndian: Bool) -> UInt64 {
    littleEndian ? fpLe64(bytes, offset) : fpBe64(bytes, offset)
}

private func fpMachoName(_ bytes: FPBytes) -> String {
    let end = bytes.firstIndex(of: 0) ?? bytes.count
    return fpLatin1(Array(bytes[0..<end]))
}

struct FPMachoInstructionRange: Equatable {
    let offset: Int
    let size: Int
    let section: String
    let segment: String
    let flags: UInt32
}

struct FPMachoLayout: Equatable {
    var cpuType: UInt32 = 0
    var cpuSubtype: UInt32 = 0
    var cryptOffset: Int = 0
    var cryptSize: Int = 0
    var cryptID: UInt32 = 0
    var cryptIDOffset: Int = 0
    var signatureOffset: Int = 0
    var signatureSize: Int = 0
    var instructionRanges: [FPMachoInstructionRange] = []
}

struct FPMachoSlice {
    let offset: Int
    let size: Int
    let layout: FPMachoLayout
}

private func fpParseThinMacho(_ blob: FPBytes, totalSize: Int) throws -> FPMachoLayout {
    var result = FPMachoLayout()
    guard blob.count >= 4 else { throw mhyFairPlayError("Mach-O header is truncated") }
    let magic = fpLe32(blob, 0)
    let headerSize: Int
    if magic == fpMHMAGIC32 {
        headerSize = 28
    } else if magic == fpMHMAGIC64 {
        headerSize = 32
    } else {
        throw mhyFairPlayError("expected thin little-endian Mach-O")
    }
    guard blob.count >= headerSize, totalSize >= headerSize else {
        throw mhyFairPlayError("Mach-O header is truncated")
    }
    result.cpuType = fpLe32(blob, 4)
    result.cpuSubtype = fpLe32(blob, 8)
    let ncmds = Int(fpLe32(blob, 16))
    let commandsSize = Int(fpLe32(blob, 20))
    let commandsEnd = headerSize + commandsSize
    guard commandsEnd >= headerSize, commandsEnd <= blob.count, commandsEnd <= totalSize else {
        throw mhyFairPlayError("Mach-O load commands are truncated")
    }
    guard ncmds <= commandsSize / 8 else {
        throw mhyFairPlayError("Mach-O load-command count is invalid")
    }
    var cursor = headerSize
    var encryption = false
    var signature = false
    for _ in 0..<ncmds {
        guard cursor + 8 <= commandsEnd else {
            throw mhyFairPlayError("Mach-O load command header is truncated")
        }
        let command = fpLe32(blob, cursor)
        let size = Int(fpLe32(blob, cursor + 4))
        guard size >= 8, cursor + size <= commandsEnd else {
            throw mhyFairPlayError("Mach-O load command has invalid size")
        }
        if command == fpLCSegment || command == fpLCSegment64 {
            var segmentHeaderSize = 56
            var sectionSize = 68
            var sectionCountOffset = 48
            var sectionFileOffset = 40
            var sectionByteSize = 36
            var sectionFlagsOffset = 56
            if command == fpLCSegment64 {
                segmentHeaderSize = 72
                sectionSize = 80
                sectionCountOffset = 64
                sectionFileOffset = 48
                sectionByteSize = 40
                sectionFlagsOffset = 64
            }
            guard size >= segmentHeaderSize else {
                throw mhyFairPlayError("Mach-O segment command is truncated")
            }
            let sectionCount = Int(fpLe32(blob, cursor + sectionCountOffset))
            guard sectionCount <= (size - segmentHeaderSize) / sectionSize,
                  segmentHeaderSize + sectionCount * sectionSize == size else {
                throw mhyFairPlayError("Mach-O segment section table is invalid")
            }
            for sectionIndex in 0..<sectionCount {
                let sectionStart = cursor + segmentHeaderSize + sectionIndex * sectionSize
                let section = Array(blob[sectionStart..<(sectionStart + sectionSize)])
                let flags = fpLe32(section, sectionFlagsOffset)
                guard flags & (fpSectionAttrPureInstructions | fpSectionAttrSomeInstructions) != 0 else {
                    continue
                }
                let offset = Int(fpLe32(section, sectionFileOffset))
                let sectionBytes = command == fpLCSegment64
                    ? Int(fpLe64(section, sectionByteSize))
                    : Int(fpLe32(section, sectionByteSize))
                guard sectionBytes != 0 else { continue }
                guard offset <= totalSize, sectionBytes <= totalSize - offset else {
                    throw mhyFairPlayError("Mach-O instruction section exceeds file")
                }
                let candidate = FPMachoInstructionRange(
                    offset: offset, size: sectionBytes,
                    section: fpMachoName(Array(section[0..<16])),
                    segment: fpMachoName(Array(section[16..<32])),
                    flags: flags
                )
                for previous in result.instructionRanges {
                    if candidate.offset < previous.offset + previous.size &&
                        previous.offset < candidate.offset + candidate.size {
                        throw mhyFairPlayError("Mach-O instruction sections overlap")
                    }
                }
                result.instructionRanges.append(candidate)
            }
        } else if command == fpLCEncryptionInfo || command == fpLCEncryptionInfo64 {
            let minimum = command == fpLCEncryptionInfo ? 20 : 24
            guard size >= minimum, !encryption else {
                throw mhyFairPlayError("Mach-O encryption command is invalid")
            }
            result.cryptOffset = Int(fpLe32(blob, cursor + 8))
            result.cryptSize = Int(fpLe32(blob, cursor + 12))
            result.cryptID = fpLe32(blob, cursor + 16)
            result.cryptIDOffset = cursor + 16
            encryption = true
        } else if command == fpLCCodeSignature {
            guard size >= 16, !signature else {
                throw mhyFairPlayError("Mach-O code-signature command is invalid")
            }
            result.signatureOffset = Int(fpLe32(blob, cursor + 8))
            result.signatureSize = Int(fpLe32(blob, cursor + 12))
            signature = true
        }
        cursor += size
    }
    guard cursor == commandsEnd else {
        throw mhyFairPlayError("Mach-O load commands do not fill header")
    }
    guard encryption, result.cryptID != 0 else { return result }
    guard result.cryptID == 1,
          !(magic == fpMHMAGIC32 && !(result.cpuType == fpCPUTypeARM || result.cpuType == fpCPUTypeARM64_32)),
          !(magic == fpMHMAGIC64 && result.cpuType != fpCPUTypeARM64) else {
        throw mhyFairPlayError("unsupported encrypted Mach-O architecture or cryptid")
    }
    guard signature else { throw mhyFairPlayError("Mach-O has no code-signature command") }
    guard result.cryptOffset + result.cryptSize <= totalSize,
          result.signatureOffset + result.signatureSize <= totalSize else {
        throw mhyFairPlayError("Mach-O range exceeds file")
    }
    guard result.cryptSize != 0, result.cryptSize % fpPageBytes == 0,
          result.cryptOffset % fpPageBytes == 0 else {
        throw mhyFairPlayError("Mach-O encrypted range must be nonempty and 4 KiB aligned")
    }
    guard result.cryptOffset >= commandsEnd,
          result.cryptOffset + result.cryptSize <= result.signatureOffset else {
        throw mhyFairPlayError("Mach-O encrypted range overlaps headers or signature")
    }
    return result
}

func fpIsFatMacho(_ blob: FPBytes) -> Bool {
    guard blob.count >= 4 else { return false }
    let magic = fpBe32(blob, 0)
    return magic == fpFATMagic || magic == fpFATCigam || magic == fpFATMagic64 || magic == fpFATCigam64
}

func fpIsKnownUnsupportedMacho(_ blob: FPBytes) -> Bool {
    guard blob.count >= 4 else { return false }
    let magic = fpLe32(blob, 0)
    return magic == fpMHCIGAM32 || magic == fpMHCIGAM64
}

func fpParseMachoSlices(_ blob: FPBytes, totalSize: Int) throws -> [FPMachoSlice] {
    guard blob.count >= 4 else { throw mhyFairPlayError("Mach-O header is truncated") }
    let magicLE = fpLe32(blob, 0)
    if magicLE == fpMHMAGIC32 || magicLE == fpMHMAGIC64 {
        return [FPMachoSlice(offset: 0, size: totalSize, layout: try fpParseThinMacho(blob, totalSize: totalSize))]
    }
    if magicLE == fpMHCIGAM32 || magicLE == fpMHCIGAM64 {
        throw mhyFairPlayError("big-endian thin Mach-O is unsupported")
    }
    guard fpIsFatMacho(blob) else { throw mhyFairPlayError("expected Mach-O image") }
    guard blob.count == totalSize else {
        throw mhyFairPlayError("universal Mach-O must be read completely")
    }
    let magic = fpBe32(blob, 0)
    let little = magic == fpFATCigam || magic == fpFATCigam64
    let is64 = magic == fpFATMagic64 || magic == fpFATCigam64
    let entrySize = is64 ? 32 : 20
    guard blob.count >= 8 else { throw mhyFairPlayError("universal Mach-O header is truncated") }
    let count = Int(fpReadU32(blob, 4, littleEndian: little))
    guard count != 0, count <= 32, count <= (blob.count - 8) / entrySize else {
        throw mhyFairPlayError("universal Mach-O architecture count is invalid")
    }
    let tableEnd = 8 + count * entrySize
    var slices: [FPMachoSlice] = []
    for index in 0..<count {
        let entryStart = 8 + index * entrySize
        let cpuType = fpReadU32(blob, entryStart, littleEndian: little)
        let cpuSubtype = fpReadU32(blob, entryStart + 4, littleEndian: little)
        let offset: Int
        let size: Int
        let align: UInt32
        if is64 {
            offset = Int(fpReadU64(blob, entryStart + 8, littleEndian: little))
            size = Int(fpReadU64(blob, entryStart + 16, littleEndian: little))
            align = fpReadU32(blob, entryStart + 24, littleEndian: little)
        } else {
            offset = Int(fpReadU32(blob, entryStart + 8, littleEndian: little))
            size = Int(fpReadU32(blob, entryStart + 12, littleEndian: little))
            align = fpReadU32(blob, entryStart + 16, littleEndian: little)
        }
        guard size != 0, offset >= tableEnd, offset <= totalSize, size <= totalSize - offset else {
            throw mhyFairPlayError("universal Mach-O architecture \(index) has invalid bounds")
        }
        guard align <= 63, offset % (1 << align) == 0 else {
            throw mhyFairPlayError("universal Mach-O architecture \(index) is misaligned")
        }
        for previous in slices {
            if offset < previous.offset + previous.size && previous.offset < offset + size {
                throw mhyFairPlayError("universal Mach-O architectures overlap")
            }
        }
        let layout: FPMachoLayout
        do {
            layout = try fpParseThinMacho(Array(blob[offset..<(offset + size)]), totalSize: size)
        } catch {
            throw mhyFairPlayError("universal Mach-O architecture \(index): \(error.localizedDescription)")
        }
        guard layout.cpuType == cpuType, layout.cpuSubtype == cpuSubtype else {
            throw mhyFairPlayError("universal Mach-O architecture \(index) does not match its slice")
        }
        slices.append(FPMachoSlice(offset: offset, size: size, layout: layout))
    }
    return slices
}

private func fpHashCodePage(_ hashType: UInt8, _ payload: FPBytes) throws -> FPBytes {
    switch hashType {
    case 1: return fpSha1(payload)
    case 2, 3: return fpSha256(payload)
    case 4: return fpSha384(payload)
    default: throw mhyFairPlayError("unsupported CodeDirectory hash type \(hashType)")
    }
}

struct FPAuditReport {
    let hashType: Int
    let hashSize: Int
    let pageSize: Int
    let firstSlot: Int
    let slotCount: Int
    let matchedSlots: Int
}

func fpAuditCodeDirectoriesMode(_ executable: FPBytes, _ layout: FPMachoLayout, preEncryption: Bool) throws -> [FPAuditReport] {
    let signatureEnd = layout.signatureOffset + layout.signatureSize
    let cryptEnd = layout.cryptOffset + layout.cryptSize
    guard signatureEnd <= executable.count, cryptEnd <= executable.count, layout.cryptSize != 0 else {
        throw mhyFairPlayError("invalid Mach-O audit ranges")
    }
    let sig = Array(executable[layout.signatureOffset..<signatureEnd])
    guard sig.count >= 12, fpBe32(sig, 0) == fpCSMagicEmbeddedSignature else {
        throw mhyFairPlayError("invalid embedded signature")
    }
    let total = Int(fpBe32(sig, 4))
    let count = Int(fpBe32(sig, 8))
    guard total <= sig.count, 12 + count * 8 <= total else {
        throw mhyFairPlayError("invalid embedded signature geometry")
    }
    var reports: [FPAuditReport] = []
    var directories = 0
    for index in 0..<count {
        let offset = Int(fpBe32(sig, 16 + index * 8))
        guard offset + 8 <= total else {
            throw mhyFairPlayError("signature item exceeds superblob")
        }
        let magic = fpBe32(sig, offset)
        let length = Int(fpBe32(sig, offset + 4))
        guard length >= 8, offset + length <= total else {
            throw mhyFairPlayError("signature item has invalid length")
        }
        guard magic == fpCSMagicCodeDirectory else { continue }
        directories += 1
        let directory = Array(sig[offset..<(offset + length)])
        guard directory.count >= 44 else {
            throw mhyFairPlayError("CodeDirectory is truncated")
        }
        let version = fpBe32(directory, 8)
        var headerSize = 44
        if version >= 0x20100 {
            headerSize = 48
            guard directory.count >= headerSize, fpBe32(directory, 44) == 0 else {
                throw mhyFairPlayError("truncated or unsupported scattered CodeDirectory")
            }
        }
        if version >= 0x20200 { headerSize = 52 }
        if version >= 0x20300 { headerSize = 64 }
        if version >= 0x20400 { headerSize = 88 }
        if version >= 0x20500 { headerSize = 96 }
        if version >= 0x20600 { headerSize = 108 }
        guard directory.count >= headerSize else {
            throw mhyFairPlayError("extended CodeDirectory is truncated")
        }
        var codeLimit = Int(fpBe32(directory, 32))
        if version >= 0x20300, codeLimit == 0 {
            codeLimit = Int(fpBe64(directory, 56))
        }
        let hashOffset = Int(fpBe32(directory, 16))
        let codeSlots = Int(fpBe32(directory, 28))
        let hashSize = Int(directory[36])
        let hashType = directory[37]
        let shift = directory[39]
        let expectedSize: Int
        switch hashType {
        case 1: expectedSize = 20
        case 2: expectedSize = 32
        case 3: expectedSize = 20
        case 4: expectedSize = 48
        default: expectedSize = 0
        }
        guard expectedSize != 0, hashSize == expectedSize, shift <= 30 else {
            throw mhyFairPlayError("CodeDirectory geometry is invalid")
        }
        guard codeLimit >= cryptEnd, codeLimit <= executable.count else {
            throw mhyFairPlayError("CodeDirectory does not cover encrypted range")
        }
        let pageSize = shift != 0 ? 1 << Int(shift) : codeLimit
        let firstSlot = layout.cryptOffset / pageSize
        let lastSlot = (cryptEnd + pageSize - 1) / pageSize
        let slots = lastSlot - firstSlot
        guard codeSlots == (codeLimit + pageSize - 1) / pageSize,
              lastSlot <= codeSlots,
              hashOffset >= headerSize,
              hashOffset + codeSlots * hashSize <= directory.count else {
            throw mhyFairPlayError("CodeDirectory table is truncated")
        }
        var activeHashOffset = hashOffset
        if preEncryption {
            if version < 0x20500 { continue }
            let preOffset = Int(fpBe32(directory, 92))
            if preOffset == 0 { continue }
            guard preOffset >= headerSize, preOffset <= directory.count,
                  codeSlots * hashSize <= directory.count - preOffset else {
                throw mhyFairPlayError("CodeDirectory pre-encryption table is invalid or truncated")
            }
            activeHashOffset = preOffset
        }
        var matched = 0
        if firstSlot < lastSlot {
            for slot in firstSlot..<lastSlot {
                let start = slot * pageSize
                let end = min(start + pageSize, codeLimit)
                let actual = try fpHashCodePage(hashType, Array(executable[start..<end]))
                let expectedStart = activeHashOffset + slot * hashSize
                let expected = Array(directory[expectedStart..<(expectedStart + hashSize)])
                if Array(actual.prefix(hashSize)) == expected { matched += 1 }
            }
        }
        reports.append(FPAuditReport(hashType: Int(hashType), hashSize: hashSize, pageSize: pageSize,
                                    firstSlot: firstSlot, slotCount: slots, matchedSlots: matched))
    }
    guard directories != 0 else {
        throw mhyFairPlayError("embedded signature contains no CodeDirectory")
    }
    return reports
}

func fpAuditCodeDirectories(_ executable: FPBytes, _ layout: FPMachoLayout) throws -> [FPAuditReport] {
    try fpAuditCodeDirectoriesMode(executable, layout, preEncryption: false)
}

func fpAuditPreEncryptionCodeDirectories(_ executable: FPBytes, _ layout: FPMachoLayout) throws -> [FPAuditReport] {
    try fpAuditCodeDirectoriesMode(executable, layout, preEncryption: true)
}
