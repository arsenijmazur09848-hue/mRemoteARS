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
