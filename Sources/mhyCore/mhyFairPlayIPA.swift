import CommonCrypto
import Foundation
import mhyStorage

struct mhyFairPlayDecryptResult {
    let outputURL: URL
    let outputSHA256: String
    let encryptedImages: Int
    let decryptedPages: Int
}

private struct FPFileEntry {
    let url: URL
    let size: Int
}

private struct FPEncryptedImage {
    let member: String
    let supfMember: String
    let sinfMember: String
    let sliceOffset: Int
    let sliceSize: Int
    let layout: FPMachoLayout
    let supfTable: FPSUPF
}

private struct FPLicense {
    let mask: FPBytes
    let deriver: FPPageKeyDeriver
}

private struct FPInventory {
    let root: URL
    let files: [String: FPFileEntry]
    let images: [FPEncryptedImage]
    let supfTables: [String: FPSUPF]
}

private struct FPProcessResult {
    let status: Int32
    let stdout: Data
    let stderr: Data
}

private final class FPLockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Data()

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Data) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

private func fpRunTool(_ executable: String, _ arguments: [String]) throws -> FPProcessResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let outputPipe = Pipe()
    let errorPipe = Pipe()
    process.standardOutput = outputPipe
    process.standardError = errorPipe
    try process.run()
    let group = DispatchGroup()
    let outputBox = FPLockedData()
    let errorBox = FPLockedData()
    group.enter()
    DispatchQueue.global(qos: .utility).async {
        outputBox.set(outputPipe.fileHandleForReading.readDataToEndOfFile())
        group.leave()
    }
    group.enter()
    DispatchQueue.global(qos: .utility).async {
        errorBox.set(errorPipe.fileHandleForReading.readDataToEndOfFile())
        group.leave()
    }
    group.wait()
    process.waitUntilExit()
    return FPProcessResult(status: process.terminationStatus, stdout: outputBox.get(), stderr: errorBox.get())
}

private func fpValidateArchiveListing(_ ipa: URL) throws {
    let result = try fpRunTool("/usr/bin/unzip", ["-Z1", ipa.path])
    guard result.status == 0 else {
        let message = String(decoding: result.stderr, as: UTF8.self)
        throw mhyFairPlayError("open IPA zip: \(message.suffix(300))")
    }
    let listing = String(decoding: result.stdout, as: UTF8.self)
    for line in listing.split(separator: "\n", omittingEmptySubsequences: false) {
        let name = String(line)
        if name.isEmpty { continue }
        guard !name.hasPrefix("/"), !name.contains("\\"),
              !name.split(separator: "/").contains("..") else {
            throw mhyFairPlayError("IPA contains an invalid member path: \(name)")
        }
    }
}

private func fpReadFile(_ url: URL) throws -> FPBytes {
    FPBytes(try Data(contentsOf: url))
}

private func fpDirname(_ path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "" }
    if slash == path.startIndex { return "/" }
    return String(path[..<slash])
}

private func fpBasename(_ path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return path }
    let next = path.index(after: slash)
    return String(path[next...])
}

private func fpJoin(_ parts: String...) -> String {
    parts.filter { !$0.isEmpty }.joined(separator: "/")
}

private func fpAdjacentSinf(_ member: String) -> String {
    fpJoin(fpDirname(member), "SC_Info", fpBasename(member) + ".sinf")
}

private func fpMacosSinfMember(root: String, relative: String) throws -> String {
    guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains("\\"),
          !relative.contains("\0") else {
        throw mhyFairPlayError("unsafe SINF replication path \(relative)")
    }
    let components = relative.split(separator: "/", omittingEmptySubsequences: false)
    guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
          relative.lowercased().hasSuffix(".sinf"),
          ("/" + relative).contains("/SC_Info/") else {
        throw mhyFairPlayError("unsafe SINF replication path \(relative)")
    }
    let member = fpJoin(root, relative)
    guard member.hasPrefix(root + "/") else {
        throw mhyFairPlayError("SINF replication path escapes its app bundle: \(relative)")
    }
    return member
}

private struct FPSinfSource {
    let member: String
    let data: FPBytes
}

private func fpBuildSinfAssociations(_ files: [String: FPFileEntry]) throws -> [String: String] {
    let suffix = "/SC_Info/Manifest.plist"
    let names = files.keys.filter { $0.hasSuffix(suffix) }.sorted()
    var result: [String: String] = [:]
    for name in names {
        let root = String(name.dropLast(suffix.count))
        guard !root.isEmpty, root != "..", !root.hasPrefix("../"), !root.hasPrefix("/"),
              !root.contains("\\"), !root.contains("\0") else {
            throw mhyFairPlayError("invalid manifest member path \(name)")
        }
        let rootComponents = root.split(separator: "/", omittingEmptySubsequences: false)
        guard rootComponents.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw mhyFairPlayError("invalid manifest member path \(name)")
        }
        let manifestData = try fpReadFile(files[name]!.url)
        let manifest: [String: Any]
        do {
            let plist = try PropertyListSerialization.propertyList(from: Data(manifestData), options: [], format: nil)
            guard let dictionary = plist as? [String: Any] else {
                throw mhyFairPlayError("expected dictionary")
            }
            manifest = dictionary
        } catch {
            throw mhyFairPlayError("parse manifest \"\(name)\": \(error.localizedDescription)")
        }
        let sinfPaths = manifest["SinfPaths"] as? [Any] ?? []
        let replicationPaths = manifest["SinfReplicationPaths"] as? [Any] ?? []
        guard !sinfPaths.isEmpty else {
            throw mhyFairPlayError("manifest \"\(name)\" has no source SINF")
        }
        var sources: [FPSinfSource] = []
        var seenSources = Set<String>()
        for value in sinfPaths {
            guard let relative = value as? String else {
                throw mhyFairPlayError("manifest \(name) has an invalid SINF path")
            }
            let member = try fpMacosSinfMember(root: root, relative: relative)
            guard !seenSources.contains(member) else {
                throw mhyFairPlayError("manifest \"\(name)\" has duplicate source SINF \"\(member)\"")
            }
            seenSources.insert(member)
            guard let entry = files[member] else {
                throw mhyFairPlayError("manifest \"\(name)\" source SINF \"\(member)\" is missing")
            }
            sources.append(FPSinfSource(member: member, data: try fpReadFile(entry.url)))
        }
        sources.sort { $0.member < $1.member }
        for value in replicationPaths {
            guard let relative = value as? String, !relative.contains("\0") else {
                throw mhyFairPlayError("SINF path contains NUL")
            }
            let target = try fpMacosSinfMember(root: root, relative: relative)
            guard result[target] == nil else {
                throw mhyFairPlayError("multiple manifest mappings for SINF \(target)")
            }
            let targetEntry = files[target]
            let targetPresent = targetEntry != nil
            let targetData = targetPresent ? try fpReadFile(targetEntry!.url) : []
            var selected: String?
            if let source = sources.first(where: { $0.member == target }) {
                selected = source.member
            } else if targetPresent {
                if let source = sources.first(where: { $0.data == targetData }) {
                    selected = source.member
                }
                guard selected != nil else {
                    throw mhyFairPlayError("manifest \"\(name)\": target SINF \"\(target)\" differs from every declared source")
                }
            } else {
                guard sources.dropFirst().allSatisfy({ $0.data == sources[0].data }) else {
                    throw mhyFairPlayError("manifest \"\(name)\": missing target SINF \"\(target)\" has multiple distinct declared sources")
                }
                selected = sources[0].member
            }
            result[target] = selected
        }
    }
    return result
}

private func fpSelectSupf(files: [String: FPFileEntry], member: String) throws -> (String, FPSUPF) {
    let base = fpJoin(fpDirname(member), "SC_Info", fpBasename(member))
    let names = [base + ".supf", base + ".v5.supf"]
    var parsed: [FPSUPF?] = [nil, nil]
    var present = [false, false]
    var emptyLegacy = false
    for index in 0..<2 {
        guard let entry = files[names[index]] else { continue }
        let data = try fpReadFile(entry.url)
        if data.isEmpty && index == 0 {
            emptyLegacy = true
            continue
        }
        let supf: FPSUPF
        do {
            supf = try fpParseSUPF(data)
        } catch {
            throw mhyFairPlayError("invalid SUPF \(names[index]): \(error.localizedDescription)")
        }
        let expected = index == 0 ? 3 : 5
        guard supf.variant == expected else {
            throw mhyFairPlayError("SUPF \(names[index]) has variant \(supf.variant), expected \(expected)")
        }
        parsed[index] = supf
        present[index] = true
    }
    if emptyLegacy && !present[1] {
        throw mhyFairPlayError("empty legacy SUPF requires valid v5 SUPF")
    }
    guard present[0] || present[1] else {
        throw mhyFairPlayError("encrypted Mach-O \(member) has no adjacent SUPF")
    }
    if present[0] && present[1] {
        let old = parsed[0]!
        var new = parsed[1]!
        guard old.architectures.count == new.architectures.count else {
            throw mhyFairPlayError("SUPF variants have different architecture sets")
        }
        for index in 0..<new.architectures.count {
            let architecture = new.architectures[index]
            guard let previous = old.architectures.first(where: {
                $0.cpuType == architecture.cpuType && $0.cpuSubtype == architecture.cpuSubtype
            }) else {
                throw mhyFairPlayError("SUPF variants have different architecture sets or page counts")
            }
            guard architecture.records.count == previous.records.count else {
                throw mhyFairPlayError("SUPF variants have different architecture sets or page counts")
            }
            guard architecture.records == previous.records else {
                throw mhyFairPlayError("SUPF variants have different page records")
            }
            new.architectures[index].signatureSHA1 = previous.signatureSHA1
        }
        parsed[1] = new
    }
    let chosen = present[1] ? 1 : 0
    return (names[chosen], parsed[chosen]!)
}

private func fpSelectImageKeyTable(files: [String: FPFileEntry], member: String, slices: [FPMachoSlice]) throws -> (String, FPSUPF) {
    let base = fpJoin(fpDirname(member), "SC_Info", fpBasename(member))
    if files[base + ".supf"] != nil || files[base + ".v5.supf"] != nil {
        return try fpSelectSupf(files: files, member: member)
    }
    let names = [base + ".supp", base + ".v4.supp"]
    var tables: [(Int, [FPBytes], FPBytes?)?] = [nil, nil]
    var present = [false, false]
    for index in 0..<2 {
        guard let entry = files[names[index]] else { continue }
        let data = try fpReadFile(entry.url)
        let parsed: (Int, [FPBytes], FPBytes?)
        do {
            parsed = try fpParseSUPPWithCA(data, authorityN: nil)
        } catch {
            throw mhyFairPlayError("\(names[index]): \(error.localizedDescription)")
        }
        let expected = index == 0 ? 1 : 4
        guard parsed.0 == expected else {
            throw mhyFairPlayError("SUPP \(names[index]) has unexpected variant")
        }
        tables[index] = parsed
        present[index] = true
    }
    guard present[0] || present[1] else {
        throw mhyFairPlayError("encrypted Mach-O \(member) has no adjacent SUPF or SUPP")
    }
    if present[0] && present[1] {
        guard tables[0]!.1.count == tables[1]!.1.count else {
            throw mhyFairPlayError("SUPP variants have different page counts")
        }
        guard tables[0]!.1 == tables[1]!.1 else {
            throw mhyFairPlayError("SUPP variants have different page records")
        }
        tables[1] = (tables[1]!.0, tables[1]!.1, tables[0]!.2)
    }
    let chosen = present[1] ? 1 : 0
    let table = tables[chosen]!
    let architectures = try fpSUPPArchitecturesForSlices(records: table.1, signatureSHA1: table.2, slices: slices)
    var selected = FPSUPF(variant: table.0, architectures: architectures)
    if (slices.count != 1 || slices[0].offset != 0), let signature = table.2 {
        selected.universalSignatureSHA1 = signature
    }
    return (names[chosen], selected)
}

private func fpReadMachoProbe(_ url: URL, size: Int) throws -> FPBytes {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let headerData = try handle.read(upToCount: 32) ?? Data()
    let header = FPBytes(headerData)
    guard header.count >= 4 else { return header }
    let magic = fpLe32(header, 0)
    if magic == 0xFEEDFACE || magic == 0xFEEDFACF {
        let headerSize = magic == 0xFEEDFACF ? 32 : 28
        guard header.count >= headerSize else { return header }
        let commandsBytes = Int(fpLe32(header, 20))
        let required = headerSize + commandsBytes
        guard required >= headerSize, required <= 1024 * 1024, required <= size else {
            throw mhyFairPlayError("Mach-O load-command extent is invalid")
        }
        var probe = header
        if required > probe.count {
            let restData = try handle.read(upToCount: required - probe.count) ?? Data()
            guard restData.count == required - probe.count else {
                throw mhyFairPlayError("unexpected EOF reading Mach-O probe")
            }
            probe.append(contentsOf: restData)
        }
        return probe
    }
    if fpIsFatMacho(header) {
        try handle.seek(toOffset: 0)
        return FPBytes(try handle.readToEnd() ?? Data())
    }
    return header
}

private func fpEnumerateFiles(root: URL) throws -> [String: FPFileEntry] {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
    guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else {
        throw mhyFairPlayError("cannot enumerate extracted IPA")
    }
    let rootPath = root.standardizedFileURL.path
    var files: [String: FPFileEntry] = [:]
    for case let url as URL in enumerator {
        let values = try url.resourceValues(forKeys: keys)
        if values.isSymbolicLink == true { continue }
        guard values.isRegularFile == true else { continue }
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(rootPath + "/") else { continue }
        let member = String(path.dropFirst(rootPath.count + 1))
        files[member] = FPFileEntry(url: url, size: values.fileSize ?? 0)
    }
    return files
}

private func fpOpenInventory(root: URL) throws -> FPInventory {
    let files = try fpEnumerateFiles(root: root)
    let associations = try fpBuildSinfAssociations(files)
    var images: [FPEncryptedImage] = []
    var supfTables: [String: FPSUPF] = [:]
    for member in files.keys.sorted() {
        guard let entry = files[member] else { continue }
        let probe: FPBytes
        do {
            probe = try fpReadMachoProbe(entry.url, size: entry.size)
        } catch {
            throw mhyFairPlayError("\(member): \(error.localizedDescription)")
        }
        guard probe.count >= 4 else { continue }
        let magic = fpLe32(probe, 0)
        if magic != 0xFEEDFACE && magic != 0xFEEDFACF && !fpIsFatMacho(probe) {
            if !fpIsKnownUnsupportedMacho(probe) { continue }
            throw mhyFairPlayError("\(member): unsupported Mach-O format; cannot establish complete encryption inventory")
        }
        let slices: [FPMachoSlice]
        do {
            slices = try fpParseMachoSlices(probe, totalSize: entry.size)
        } catch {
            throw mhyFairPlayError("\(member): \(error.localizedDescription)")
        }
        let encrypted = slices.filter { $0.layout.cryptID != 0 }
        if encrypted.isEmpty { continue }
        let supfMember: String
        let table: FPSUPF
        do {
            (supfMember, table) = try fpSelectImageKeyTable(files: files, member: member, slices: slices)
        } catch {
            throw mhyFairPlayError("\(member): \(error.localizedDescription)")
        }
        do {
            try table.validateUniversalSignatureBinding(executable: probe, slices: slices)
        } catch {
            throw mhyFairPlayError("\(member): \(error.localizedDescription)")
        }
        let targetSinf = fpAdjacentSinf(member)
        var sinfMember = associations[targetSinf] ?? ""
        if sinfMember.isEmpty, files[targetSinf] != nil { sinfMember = targetSinf }
        guard !sinfMember.isEmpty else {
            throw mhyFairPlayError("encrypted Mach-O \"\(member)\" has no declared or adjacent SINF")
        }
        supfTables[supfMember] = table
        for slice in encrypted {
            let records: [FPBytes]
            do {
                records = try table.recordsFor(cpuType: slice.layout.cpuType, cpuSubtype: slice.layout.cpuSubtype)
            } catch {
                throw mhyFairPlayError("\(member): \(error.localizedDescription)")
            }
            guard records.count == slice.layout.cryptSize / fpPageBytes else {
                throw mhyFairPlayError("\(member): SUPF page count mismatch for architecture \(String(format: "%#x/%#x", slice.layout.cpuType, slice.layout.cpuSubtype))")
            }
            images.append(FPEncryptedImage(member: member, supfMember: supfMember, sinfMember: sinfMember,
                                           sliceOffset: slice.offset, sliceSize: slice.size,
                                           layout: slice.layout, supfTable: table))
        }
    }
    guard !images.isEmpty else {
        throw mhyFairPlayError("IPA contains no supported encrypted Mach-O images")
    }
    return FPInventory(root: root, files: files, images: images, supfTables: supfTables)
}

private func fpResolveLicenses(_ inventory: FPInventory, credential: FPBytes) throws -> [String: FPLicense] {
    var licenses: [String: FPLicense] = [:]
    for image in inventory.images where licenses[image.sinfMember] == nil {
        guard let entry = inventory.files[image.sinfMember] else {
            throw mhyFairPlayError("missing inventoried SINF \"\(image.sinfMember)\"")
        }
        let sinf = try fpReadFile(entry.url)
        let logical = try fpResolveLogicalKey(sinf: sinf, modelPack: credential)
        let mask = try fpAppMaskFromLogicalKey(logical)
        licenses[image.sinfMember] = FPLicense(mask: mask, deriver: FPPageKeyDeriver(appMask: mask))
    }
    return licenses
}

private func fpValidateInventoriedImages(_ blob: FPBytes, _ images: [FPEncryptedImage]) throws {
    guard !images.isEmpty else { throw mhyFairPlayError("encrypted image inventory is empty") }
    let slices = try fpParseMachoSlices(blob, totalSize: blob.count)
    let encrypted = slices.filter { $0.layout.cryptID != 0 }
    guard encrypted.count == images.count else {
        throw mhyFairPlayError("encrypted slice inventory changed")
    }
    for (index, pair) in zip(encrypted, images).enumerated() {
        let (slice, image) = pair
        guard slice.offset == image.sliceOffset, slice.size == image.sliceSize,
              slice.layout == image.layout else {
            throw mhyFairPlayError("encrypted slice \(index) changed after inventory")
        }
    }
}

private func fpDecryptPagesInPlace(_ output: inout FPBytes, image: FPEncryptedImage,
                                   records: [FPBytes], deriver: FPPageKeyDeriver) throws {
    let start = image.layout.cryptOffset
    let end = start + image.layout.cryptSize
    guard start >= 0, end >= start, end <= output.count,
          records.count * fpPageBytes == image.layout.cryptSize else {
        throw mhyFairPlayError("\(image.member): encrypted page geometry changed")
    }
    for (index, record) in records.enumerated() {
        let key = try deriver.pageKey(wrapped: Array(record[0..<16]),
                                      cryptOffset: UInt64(image.sliceOffset + image.layout.cryptOffset + index * fpPageBytes))
        let pageStart = start + index * fpPageBytes
        let page = Array(output[pageStart..<(pageStart + fpPageBytes)])
        let decrypted = try fpAesCBC(page, key: key, iv: Array(record[16..<32]), encrypt: false)
        output.replaceSubrange(pageStart..<(pageStart + fpPageBytes), with: decrypted)
    }
}

private func fpDecryptImage(_ output: inout FPBytes, image: FPEncryptedImage,
                            records: [FPBytes], mask: FPBytes, deriver: FPPageKeyDeriver) throws {
    guard image.layout.cryptID == 1 else {
        throw mhyFairPlayError("\(image.member): expected cryptid 1")
    }
    let start = image.layout.cryptOffset
    let end = start + image.layout.cryptSize
    let identOffset = image.layout.cryptIDOffset
    guard identOffset >= 0, identOffset + 4 <= start, start >= 0, end >= start, end <= output.count else {
        throw mhyFairPlayError("\(image.member): invalid FairPlay mutation ranges")
    }
    let prefixDigest = fpSha256(Array(output[0..<identOffset]))
    let headerDigest = fpSha256(Array(output[(identOffset + 4)..<start]))
    let suffixDigest = fpSha256(Array(output[end...]))
    do {
        try image.supfTable.validateSignatureBinding(executable: output, layout: image.layout)
    } catch {
        throw mhyFairPlayError("\(image.member): \(error.localizedDescription)")
    }
    let audits: [FPAuditReport]
    do {
        audits = try fpAuditCodeDirectories(output, image.layout)
    } catch {
        throw mhyFairPlayError("\(image.member): \(error.localizedDescription)")
    }
    for audit in audits where audit.matchedSlots != audit.slotCount {
        throw mhyFairPlayError("\(image.member): encrypted source fails CodeDirectory")
    }
    try fpDecryptPagesInPlace(&output, image: image, records: records, deriver: deriver)
    output[identOffset] = 0
    output[identOffset + 1] = 0
    output[identOffset + 2] = 0
    output[identOffset + 3] = 0
    let plaintextAudits: [FPAuditReport]
    do {
        plaintextAudits = try fpAuditPreEncryptionCodeDirectories(output, image.layout)
    } catch {
        throw mhyFairPlayError("\(image.member): validate plaintext hashes: \(error.localizedDescription)")
    }
    for audit in plaintextAudits where audit.matchedSlots != audit.slotCount {
        throw mhyFairPlayError("\(image.member): plaintext page hash mismatch (\(audit.matchedSlots)/\(audit.slotCount))")
    }
    guard fpSha256(Array(output[0..<identOffset])) == prefixDigest,
          fpSha256(Array(output[(identOffset + 4)..<start])) == headerDigest,
          fpSha256(Array(output[end...])) == suffixDigest else {
        throw mhyFairPlayError("\(image.member): mutation escaped FairPlay range")
    }
}

private func fpFileSHA256(_ url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var context = CC_SHA256_CTX()
    CC_SHA256_Init(&context)
    while true {
        let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
        if chunk.isEmpty { break }
        chunk.withUnsafeBytes { buffer in
            _ = CC_SHA256_Update(&context, buffer.baseAddress, CC_LONG(chunk.count))
        }
    }
    var digest = FPBytes(repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    CC_SHA256_Final(&digest, &context)
    return fpHex(digest)
}

enum mhyFairPlay {
    static func decrypt(ipa: URL, credential: FPBytes) throws -> mhyFairPlayDecryptResult {
        let input = ipa.standardizedFileURL.resolvingSymlinksInPath()
        let inputValues = try input.resourceValues(forKeys: [.isRegularFileKey])
        guard inputValues.isRegularFile == true, input.pathExtension.lowercased() == "ipa" else {
            throw mhyFairPlayError("FairPlay input must be a regular .ipa file: \(input.path)")
        }
        let output = URL(fileURLWithPath: input.deletingPathExtension().path + ".decrypted.ipa")
        if FileManager.default.fileExists(atPath: output.path) {
            let values = try output.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw mhyFairPlayError("FairPlay destination must be a regular file: \(output.path)")
            }
        }
        guard output.standardizedFileURL != input else {
            throw mhyFairPlayError("refusing to overwrite FairPlay input")
        }
        let work = mhyPaths.downloads.appendingPathComponent("mhy-ipadown-\(UUID().uuidString)", isDirectory: true)
        try mhyPaths.require(work, allowMissing: true)
        let fm = FileManager.default
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let extract = work.appendingPathComponent("Payload", isDirectory: true)
        try fm.createDirectory(at: extract, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

        try fpValidateArchiveListing(input)
        let extractResult = try fpRunTool("/usr/bin/ditto", ["-x", "-k", input.path, extract.path])
        guard extractResult.status == 0 else {
            let message = String(decoding: extractResult.stderr, as: UTF8.self)
            throw mhyFairPlayError("unpack IPA failed: \(message.suffix(300))")
        }
        let inventory = try fpOpenInventory(root: extract)
        let licenses = try fpResolveLicenses(inventory, credential: credential)

        var memberOrder: [String] = []
        var memberImages: [String: [FPEncryptedImage]] = [:]
        for image in inventory.images {
            if memberImages[image.member] == nil { memberOrder.append(image.member) }
            memberImages[image.member, default: []].append(image)
        }

        var encryptedImages = 0
        var decryptedPages = 0
        for member in memberOrder {
            guard let images = memberImages[member], let entry = inventory.files[member] else { continue }
            var blob = try fpReadFile(entry.url)
            do {
                try fpValidateInventoriedImages(blob, images)
            } catch {
                throw mhyFairPlayError("\(member): \(error.localizedDescription)")
            }
            guard let table = images.first?.supfTable else {
                throw mhyFairPlayError("\(member): inventoried SUPF is unavailable")
            }
            guard let license = licenses[images[0].sinfMember] else {
                throw mhyFairPlayError("\(member): missing license")
            }
            for image in images {
                let end = image.sliceOffset + image.sliceSize
                guard end >= image.sliceOffset, end <= blob.count else {
                    throw mhyFairPlayError("\(image.member) slice changed after inventory")
                }
                let records = try table.recordsFor(cpuType: image.layout.cpuType, cpuSubtype: image.layout.cpuSubtype)
                var slice = Array(blob[image.sliceOffset..<end])
                try fpDecryptImage(&slice, image: image, records: records, mask: license.mask, deriver: license.deriver)
                blob.replaceSubrange(image.sliceOffset..<end, with: slice)
                encryptedImages += 1
                decryptedPages += records.count
            }
            let handle = try FileHandle(forWritingTo: entry.url)
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: Data(blob))
            try handle.truncate(atOffset: UInt64(blob.count))
            try handle.close()
        }

        let temporaryOutput = input.deletingLastPathComponent()
            .appendingPathComponent(".fairplay-\(UUID().uuidString).ipa")
        defer { try? fm.removeItem(at: temporaryOutput) }
        let repackResult = try fpRunTool("/usr/bin/ditto", ["-c", "-k", "--norsrc", extract.path, temporaryOutput.path])
        guard repackResult.status == 0 else {
            let message = String(decoding: repackResult.stderr, as: UTF8.self)
            throw mhyFairPlayError("repack IPA failed: \(message.suffix(300))")
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporaryOutput.path)
        if fm.fileExists(atPath: output.path) {
            try fm.removeItem(at: output)
        }
        try fm.moveItem(at: temporaryOutput, to: output)
        let hash = try fpFileSHA256(output)
        return mhyFairPlayDecryptResult(outputURL: output, outputSHA256: hash,
                                        encryptedImages: encryptedImages, decryptedPages: decryptedPages)
    }
}
