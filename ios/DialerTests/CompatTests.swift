import XCTest
import CryptoKit
@testable import Dialer

/// Checks the iPhone code against values made by the Android app's own crypto and OTP rules
/// (ios/tools/GenVectors.java), so both phones are proven to compute the same keys, codes and signatures.
final class CompatTests: XCTestCase {
    private var v: [String: Any] = [:]

    override func setUpWithError() throws {
        let url = try XCTUnwrap(Bundle(for: CompatTests.self).url(forResource: "vectors", withExtension: "json"))
        v = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func d(_ k: String) throws -> Data { try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(v[k] as? String)), k) }
    private func s(_ k: String) throws -> String { try XCTUnwrap(v[k] as? String, k) }

    func testPublicKeyEncodingMatchesJava() throws {
        let priv = try P256.KeyAgreement.PrivateKey(rawRepresentation: try d("ctrlPrivRaw"))
        XCTAssertEqual(priv.publicKey.derRepresentation, try d("ctrlPub"), "iPhone public key DER must equal Java's X.509 encoding")
    }

    func testPairingMatchesJava() throws {
        let priv = try P256.KeyAgreement.PrivateKey(rawRepresentation: try d("ctrlPrivRaw"))
        let hostPub = try d("hostPub"), ctrlPub = try d("ctrlPub")
        let peer = try P256.KeyAgreement.PublicKey(derRepresentation: hostPub)
        let secret = try priv.sharedSecretFromKeyAgreement(with: peer).withUnsafeBytes { Data($0) }
        XCTAssertEqual(secret, try d("secret"))
        XCTAssertEqual(DCrypto.pairingKey(secret: secret, hostPub: hostPub, ctrlPub: ctrlPub), try d("pairingKey"))
        XCTAssertEqual(DCrypto.pairingCode(secret: secret, hostPub: hostPub, ctrlPub: ctrlPub), try s("pairingCode"))
    }

    func testAuthAndSessionMatchJava() throws {
        let key = try d("pairingKey"), hn = try d("hn"), cn = try d("cn")
        XCTAssertEqual(DCrypto.hmac(key, Data("C".utf8), hn, cn), try d("authC"))
        XCTAssertEqual(DCrypto.hmac(key, Data("H".utf8), hn, cn), try d("authH"))
        let session = DCrypto.hmac(key, Data("S".utf8), hn, cn)
        XCTAssertEqual(session, try d("session"))
        let body = try s("frameBody")
        XCTAssertEqual(DCrypto.hmac(session, Data("H".utf8), Data("7".utf8), Data(body.utf8)), try d("frameH7"))
        XCTAssertEqual(DCrypto.hmac(session, Data("C".utf8), Data("1".utf8), Data(body.utf8)), try d("frameC1"))
        XCTAssertTrue(DCrypto.same(try d("authC"), try d("authC")))
        XCTAssertFalse(DCrypto.same(try d("authC"), try d("authH")))
    }

    func testOtpMatchesAndroid() throws {
        let cases = try XCTUnwrap(v["otp"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let text = try XCTUnwrap(c["text"] as? String)
            XCTAssertEqual(Otp.find(text), c["code"] as? String, text)
        }
    }

    func testThreadKey() {
        XCTAssertEqual(threadKey("+92 300 1234567"), threadKey("03001234567"))
        XCTAssertNotEqual(threadKey("03001234567"), threadKey("03001234568"))
        XCTAssertEqual(threadKey("JAZZ"), "jazz")
    }

    /// Frames: 4-byte big-endian length + JSON, split across reads, two frames in one read.
    func testFramePipeParsesSplitFrames() throws {
        let frames = [["t": "hello", "v": 1] as [String: Any], ["t": "x", "s": String(repeating: "é", count: 3000)]]
        var wire = Data()
        for f in frames {
            let j = try JSONSerialization.data(withJSONObject: f)
            var n = UInt32(j.count).bigEndian
            wire.append(Data(bytes: &n, count: 4))
            wire.append(j)
        }
        var got: [[String: Any]] = []
        let pipe = FramePipe(input: InputStream(data: Data()), output: OutputStream(toMemory: ()),
                             onFrame: { got.append($0) }, onClose: { XCTFail("closed: \($0)") })
        // Feed in awkward chunks.
        var i = 0
        for size in [1, 2, 5, 3, 700, 100_000] where i < wire.count {
            let end = min(wire.count, i + size)
            pipe.feedForTesting(wire.subdata(in: i..<end))
            i = end
        }
        XCTAssertEqual(got.count, 2)
        XCTAssertEqual(got.first?["t"] as? String, "hello")
        XCTAssertEqual((got.last?["s"] as? String)?.count, 3000)
    }

    func testKeypadSearch() {
        func score(_ n: String, _ q: String, _ nums: [String] = []) -> Int? { KeypadSearch.score(name: n, numbers: nums, digits: q) }
        XCTAssertEqual(score("Moto", "6686"), 0)
        XCTAssertEqual(score("Motors Isl", "6686"), 1)
        XCTAssertEqual(score("Zee Motors", "6686"), 2)
        XCTAssertEqual(score("Ali", "6686", ["0300 6686123"]), 3)
        XCTAssertEqual(score("Remotor", "6686"), 4)
        XCTAssertEqual(score("M\u{00F3}to", "6686"), 0)
        XCTAssertNil(score("Baba", "6686", ["0300 1234567"]))
    }
}
