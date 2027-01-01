import XCTest
@testable import mhyCore

final class FairPlayTests: XCTestCase {
    private func bytes(_ hex: String) -> FPBytes {
        guard let value = fpHexBytes(hex) else {
            XCTFail("invalid hex fixture")
            return []
        }
        return value
    }

    func testCryptoPrimitivesMatchReferenceVectors() throws {
        let key = bytes("000102030405060708090a0b0c0d0e0f")
        let iv = bytes("101112131415161718191a1b1c1d1e1f")
        let block = bytes("202122232425262728292a2b2c2d2e2f")
        let data = bytes("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f")
        XCTAssertEqual(fpHex(try fpAesBlockEncrypt(block, key: key)), "5be87e2e5b447c944b21c9af7756c0d8")
        XCTAssertEqual(fpHex(try fpAesBlockDecrypt(block, key: key)), "864c427f9aee74aae03a1eba8a08fb53")
        XCTAssertEqual(fpHex(try fpAesCBC(data, key: key, iv: iv, encrypt: true)), "954f64f2e4e86e9eee82d20216684899a93b9ddb22e8ab104c61e728831d6d5a1f51afc19343249ef3b4495be12dc4f3e0b296f5c91be273a66c1216a66da5fd")
        XCTAssertEqual(fpHex(try fpAesCBC(data, key: key, iv: iv, encrypt: false)), "6746f175fd767871820f372ee930a00669390a835a0a741ae647b833088ed8f3965d506c8efb62bdf82304a19615e54cc4d32c06244ff81810e87efd7f4d4d44")
        XCTAssertEqual(fpHex(try fpPageFold(bytes("00112233445566778899aabbccddeeff"))), "21767bbe212d7bbae2b66bd11d8d4ba0")
        XCTAssertEqual(fpHex(try fpPageFold(bytes("123456789abcdef0fedcba9876543210"))), "3fa66a3cdb96cb0b6f44dda8b08843d7")

        let inner = bytes("0102030405060708090a0b0c0d0e0f10")
        let logical = try fpLogicalFromInnerKey(inner)
        XCTAssertEqual(fpHex(logical), "f92202788664b72213a66ccda0e72178")
        let mask = try fpAppMaskFromLogicalKey(logical)
        XCTAssertEqual(fpHex(mask), "f48afce58cff8ef0e8f282f287effbee")
        let deriver = FPPageKeyDeriver(appMask: mask)
        let record = bytes("ffeeddccbbaa99887766554433221100a1b2c3d4e5f60718293a4b5c6d7e8f90")
        XCTAssertEqual(fpHex(try deriver.pageKey(wrapped: Array(record[0..<16]), cryptOffset: 0x1000)), "2c17b14bd9b89e4b67b253a362b8b0de")
    }

    func testSyntheticSinfModelResolvesLogicalKey() throws {
        var model: FPBytes = fpAscii("FPSENR2\u{0}")
        model += [2, 0, 0, 0]
        model += [0x58, 0x10, 0, 0]
        model += (0..<32).map { UInt8($0) }
        model += [0x44, 0x33, 0x22, 0x11]
        model += [0x88, 0x77, 0x66, 0x55]
        model += (0..<16).map { UInt8($0) }
        model += FPBytes(repeating: 0, count: 16)
        for _ in 0..<16 {
            model += (0..<256).map { UInt8($0) }
        }
        XCTAssertEqual(model.count, 4184)
        let sinfHex = "000001e873696e66000001e0736368690000000c75736572112233440000000c6b65792055667788000001c07072697610101010101010101010101010101010c98378ffed0a41f7dd335f547261954987e21688886f7ea336f4cb12d555b7cac1fb0e07917a5f095c5d9618f337a8eed410d2740c02764395c21f9c2e0c4a4e74fe47dd03c8fde970c38676a1765b99de80b19f6d8e70816dea39033b794673eb20f5ca8a40ac75c1f777037ddea5e61ddafca1e3b188548d689c45577f5737faf2f5b1973c6b6c4c95d009246298c3b029512f6c1f875317e488f80cfb631ddc08f5c2c8994109f7360758df16b4511ad3f5575f3f1095523aa08bec435918e838304e70ccec2f5dd34dce00288f57c6680ecccaa1d812bad953af83719b5070eb526c940e83710efca7638bc2dcebf20a931caa105160ecc6a2384d695342d9052f48b4dc696159d6304044077f03294bfbf63b6a0042fcd2ae1a11e9453cc6198daf55fa14a55f81a129b8b601dbb5113a3f60c22968c09f2a491bac0cb85e7c314ed04af4d4ec67dcc109f14d12c7bb85b1b31c714f456f95b22b8f80292090fd6ff7e57a8b550e03e03dfbe76ff3cc88d0fa1fd9527daa3b7d183c3a5cfbdc8aa057ebae4a6fd0807ebf292da6e78cb289e3bf40a190b602291682154b0000000000000000"
        let sinf = bytes(sinfHex)
        let selector = try fpParseSinfSelector(sinf)
        XCTAssertEqual(selector.user, 0x11223344)
        XCTAssertEqual(selector.key, 0x55667788)
        let logical = try fpResolveLogicalKey(sinf: sinf, modelPack: model)
        XCTAssertEqual(fpHex(logical), "f92202788664b72213a66ccda0e72178")
    }

    func testParseSUPFFixture() throws {
        let blob = bytes("0500000000000074000000010000006c0100000c0000000000000003000000000000000000000000000000000000000000000000000000000000000001010101010101010101010101010101010101010101010101010101010101010202020202020202020202020202020202020202020202020202020202020202")
        let supf = try fpParseSUPF(blob)
        XCTAssertEqual(supf.variant, 5)
        XCTAssertEqual(supf.architectures.count, 1)
        XCTAssertEqual(supf.architectures[0].cpuType, 0x0100000C)
        XCTAssertEqual(supf.architectures[0].records.count, 3)
        XCTAssertEqual(supf.architectures[0].records[2], bytes(String(repeating: "02", count: 32)))
    }
}
