// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur

import XCTest
@testable import MRCore

final class CryptoTests: XCTestCase {
    func testEncryptDecryptRoundTrip() throws {
        let sealed = try XCTUnwrap(MRNGCrypto.encrypt(plaintext: "s3cret!", password: "pass", iterations: 1000))
        XCTAssertEqual(MRNGCrypto.decrypt(base64: sealed, password: "pass", iterations: 1000), "s3cret!")
        XCTAssertNil(MRNGCrypto.decrypt(base64: sealed, password: "wrong", iterations: 1000))
    }

    func testProtectedMarker() throws {
        let blob = try XCTUnwrap(MRNGCrypto.makeProtected(password: MRNGCrypto.defaultPassword, iterations: 1000))
        XCTAssertEqual(MRNGCrypto.decrypt(base64: blob, password: MRNGCrypto.defaultPassword, iterations: 1000),
                       MRNGCrypto.unprotectedMarker)
    }
}

final class ConfConsTests: XCTestCase {
    private func fixture() throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "demo-config", withExtension: "xml",
                                                  subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testDemoParses() throws {
        let doc = try ConfConsParser.parse(data: try fixture())
        XCTAssertFalse(doc.roots.isEmpty)
        XCTAssertEqual(doc.repairedDuplicateIDs, 0)
        // Default passphrase opens the demo file.
        XCTAssertTrue(MRNGCrypto.passwordIsCorrect(protectedBase64: doc.protected,
                                                   password: MRNGCrypto.defaultPassword,
                                                   iterations: doc.kdfIterations))
    }

    /// Parse → serialize → parse again must give the same tree and attributes.
    func testRoundTripPreservesEverything() throws {
        let first = try ConfConsParser.parse(data: try fixture())
        let xml = try XCTUnwrap(ConfConsSerializer.serialize(first))
        let second = try ConfConsParser.parse(data: Data(xml.utf8))
        let a = first.allNodes(), b = second.allNodes()
        XCTAssertEqual(a.count, b.count)
        for (x, y) in zip(a, b) {
            XCTAssertEqual(x.id, y.id)
            XCTAssertEqual(x.attributes, y.attributes, "attributes differ for \(x.name)")
            XCTAssertEqual(x.children.count, y.children.count)
        }
        // And serializing again is byte-stable.
        XCTAssertEqual(ConfConsSerializer.serialize(second), xml)
    }

    func testFullFileEncryptionRoundTrip() throws {
        var doc = try ConfConsParser.parse(data: try fixture())
        doc.fullFileEncryption = true
        let xml = try XCTUnwrap(ConfConsSerializer.serialize(doc, password: "custom"))
        XCTAssertThrowsError(try ConfConsParser.parse(data: Data(xml.utf8)))
        let back = try ConfConsParser.parse(data: Data(xml.utf8), password: "custom")
        XCTAssertEqual(back.allNodes().count, doc.allNodes().count)
    }

    func testIndexAndKinds() throws {
        let doc = try ConfConsParser.parse(data: try fixture())
        let index = doc.makeIndex()
        XCTAssertEqual(index.count, doc.allNodes().count)
        XCTAssertEqual(ConnectionKind(protocolType: "SSH2"), .ssh)
        XCTAssertEqual(ConnectionKind(protocolType: "RDP"), .rdp)
        XCTAssertEqual(ConnectionKind(protocolType: "Telnet"), .unsupported)
    }

    func testEmptyDocument() throws {
        let doc = try XCTUnwrap(ConfCons.makeEmpty())
        let xml = try XCTUnwrap(ConfConsSerializer.serialize(doc))
        let back = try ConfConsParser.parse(data: Data(xml.utf8))
        XCTAssertTrue(back.roots.isEmpty)
    }
}

final class WakeOnLANTests: XCTestCase {
    func testParsesCommonMACFormats() {
        let want: [UInt8] = [0xAA, 0xBB, 0xCC, 0x01, 0x02, 0x0F]
        for text in ["AA:BB:CC:01:02:0F", "aa-bb-cc-01-02-0f", "aabb.cc01.020f", "AABBCC01020F", " aa:bb:cc:01:02:0f "] {
            XCTAssertEqual(WakeOnLAN.parseMAC(text), want, text)
        }
        for bad in ["", "AA:BB:CC:01:02", "AA:BB:CC:01:02:0G", "AA:BB:CC:01:02:0F:11"] {
            XCTAssertNil(WakeOnLAN.parseMAC(bad), bad)
        }
        XCTAssertEqual(WakeOnLAN.format(want), "AA:BB:CC:01:02:0F")
    }

    func testMagicPacketLayout() {
        let mac: [UInt8] = [1, 2, 3, 4, 5, 6]
        let packet = WakeOnLAN.magicPacket(mac)
        XCTAssertEqual(packet.count, 102)
        XCTAssertEqual(Array(packet[0..<6]), [UInt8](repeating: 0xFF, count: 6))
        for i in 0..<16 { XCTAssertEqual(Array(packet[(6 + i * 6)..<(12 + i * 6)]), mac) }
    }
}
