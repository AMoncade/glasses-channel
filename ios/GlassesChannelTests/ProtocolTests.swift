@testable import GlassesChannel
import XCTest

/// protocol/examples.json, seen from the app: the server checks the same file
/// (server/test/protocol.test.ts), so the two sides cannot drift apart silently.
final class ProtocolTests: XCTestCase {
    private func examples() throws -> [String: [[String: Any]]] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "examples", withExtension: "json"),
                                "protocol/examples.json is missing from the test bundle")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return [
            "phoneToServer": try XCTUnwrap(json?["phoneToServer"] as? [[String: Any]]),
            "serverToPhone": try XCTUnwrap(json?["serverToPhone"] as? [[String: Any]]),
        ]
    }

    private func object<T: Encodable>(_ value: T) throws -> NSDictionary {
        let data = try JSONEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    func testEveryServerMessageDecodes() throws {
        let messages = try examples()["serverToPhone"]!
        var handled = Set<String>()
        for raw in messages {
            let data = try JSONSerialization.data(withJSONObject: raw)
            let m = try JSONDecoder().decode(ServerMessage.self, from: data)
            handled.insert(m.type)
            switch m.type {
            case "hello": XCTAssertNotNil(m.version)
            case "ack": XCTAssertNotNil(m.id)
            case "reply": XCTAssertNotNil(m.text)
            case "permission_request":
                XCTAssertNotNil(m.request_id)
                XCTAssertNotNil(m.tool_name)
                XCTAssertNotNil(m.description)
                XCTAssertNotNil(m.input_preview)
            case "permission_done":
                XCTAssertNotNil(m.request_id)
                XCTAssertNotNil(m.behavior)
            case "permission_closed": XCTAssertNotNil(m.request_id)
            case "error": XCTAssertNotNil(m.message)
            case "pong": break
            default: XCTFail("the app has no case for server message type \(m.type)")
            }
        }
        XCTAssertEqual(handled, ["hello", "ack", "reply", "permission_request", "permission_done",
                                 "permission_closed", "pong", "error"])
    }

    func testOutgoingMessagesMatchTheExamples() throws {
        let phone = try examples()["phoneToServer"]!.map { $0 as NSDictionary }

        let withPhoto = OutgoingAsk(id: "q1733330000000", text: "C'est quoi ça?", image: "/9j/4AAQSkZJRgABAQ==", device: "glasses")
        XCTAssertEqual(try object(withPhoto), phone[0])

        let textOnly = OutgoingAsk(id: "q1733330000001", text: "Quelle heure est-il?", image: nil, device: "phone")
        XCTAssertEqual(try object(textOnly), phone[1]) // no "image" key at all, not null

        XCTAssertEqual(try object(OutgoingPermission(request_id: "abcde", behavior: "allow")), phone[2])
        XCTAssertEqual(try object(OutgoingPermission(request_id: "fghij", behavior: "deny")), phone[3])
        XCTAssertEqual(try object(OutgoingPing()), phone[4])
    }
}
