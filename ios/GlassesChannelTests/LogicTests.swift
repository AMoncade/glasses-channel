@testable import GlassesChannel
import XCTest

final class LogicTests: XCTestCase {
    func testYesOrNoUnderstandsSpokenAnswers() {
        XCTAssertEqual(Assistant.yesOrNo("Oui"), true)
        XCTAssertEqual(Assistant.yesOrNo("oui vas-y"), true)
        XCTAssertEqual(Assistant.yesOrNo("D'accord."), true)
        XCTAssertEqual(Assistant.yesOrNo("D’accord"), true) // curly apostrophe from dictation
        XCTAssertEqual(Assistant.yesOrNo("OK"), true)
        XCTAssertEqual(Assistant.yesOrNo("Non"), false)
        XCTAssertEqual(Assistant.yesOrNo("non, annule"), false)
        XCTAssertEqual(Assistant.yesOrNo("oui... non, refuse"), false) // any "no" wins
        XCTAssertNil(Assistant.yesOrNo("peut-être"))
        XCTAssertNil(Assistant.yesOrNo(""))
        XCTAssertNil(Assistant.yesOrNo("ouin")) // a word containing "oui" is not "oui"
    }

    func testSpokenTextDropsMarkdown() {
        XCTAssertEqual(Speaker.spoken("**Attention** : c'est `chaud`"), "Attention : c'est chaud")
        XCTAssertEqual(Speaker.spoken("Voir [la doc](https://example.com) ici"), "Voir la doc ici")
        XCTAssertEqual(Speaker.spoken("- un\n- deux"), "un\ndeux")
        XCTAssertEqual(Speaker.spoken("# Titre"), "Titre")
        XCTAssertEqual(Speaker.spoken("Lien : https://example.com/x"), "Lien :")
    }

    func testServerURLParsing() {
        XCTAssertNotNil(Settings.parseServerURL("wss://pc.example.ts.net/ws"))
        XCTAssertNotNil(Settings.parseServerURL("  ws://127.0.0.1:18790/ws \n"))
        XCTAssertNil(Settings.parseServerURL("https://pc.example.ts.net/ws"))
        XCTAssertNil(Settings.parseServerURL("pc.example.ts.net"))
        XCTAssertNil(Settings.parseServerURL("wss://"))
        XCTAssertNil(Settings.parseServerURL(""))
    }

    func testPairingLinkFromTheQRCode() throws {
        // Same shape as server/src/pairing.ts (checked there by protocol.test.ts).
        let token = String(repeating: "x", count: 43)
        let link = try XCTUnwrap(URL(string: "glasseschannel://pair?url=wss%3A%2F%2Fpc.example.ts.net%2Fws&token=\(token)"))
        XCTAssertTrue(Pairing.isPairingLink(link))
        XCTAssertEqual(Pairing.parse(link), Pairing.Result(serverURL: "wss://pc.example.ts.net/ws", token: token))
    }

    func testPairingRejectsBadLinks() throws {
        let short = try XCTUnwrap(URL(string: "glasseschannel://pair?url=wss%3A%2F%2Fpc%2Fws&token=abc"))
        XCTAssertNil(Pairing.parse(short))
        let http = try XCTUnwrap(URL(string: "glasseschannel://pair?url=https%3A%2F%2Fpc%2Fws&token=\(String(repeating: "y", count: 40))"))
        XCTAssertNil(Pairing.parse(http))
        // Meta AI's callback uses the same scheme but is not a pairing link.
        let meta = try XCTUnwrap(URL(string: "glasseschannel://?metaWearablesAction=register"))
        XCTAssertFalse(Pairing.isPairingLink(meta))
    }
}
