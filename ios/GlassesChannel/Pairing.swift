import Foundation

/// The link inside the QR code that `npm run pair` prints on the PC:
/// glasseschannel://pair?url=wss%3A%2F%2F...%2Fws&token=...
/// (server/src/pairing.ts builds it.)
enum Pairing {
    struct Result: Equatable {
        let serverURL: String
        let token: String
    }

    static func isPairingLink(_ url: URL) -> Bool {
        url.scheme == "glasseschannel" && url.host == "pair"
    }

    static func parse(_ url: URL) -> Result? {
        guard isPairingLink(url),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let server = items.first(where: { $0.name == "url" })?.value,
              let token = items.first(where: { $0.name == "token" })?.value?.trimmingCharacters(in: .whitespaces),
              Settings.parseServerURL(server) != nil,
              token.count >= 32
        else { return nil }
        return Result(serverURL: server, token: token)
    }
}
