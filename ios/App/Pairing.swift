import CryptoKit
import Foundation

/// Connection details shared with the PC (from `node pair.js`).
struct Pairing: Codable, Equatable {
    var server: String
    var topic: String
    var key: String // base64url, 32 bytes

    /// agentisland://pair?s=<server>&t=<topic>&k=<key>
    init?(link: String) {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed),
              comps.scheme == "agentisland" else { return nil }
        let items = Dictionary(
            (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { a, _ in a }
        )
        guard let t = items["t"], !t.isEmpty, let k = items["k"], !k.isEmpty else { return nil }
        let s = items["s"].flatMap { $0.isEmpty ? nil : $0 } ?? "https://ntfy.sh"
        self.server = s.hasSuffix("/") ? String(s.dropLast()) : s
        self.topic = t
        self.key = k
        guard symmetricKey != nil else { return nil }
    }

    var symmetricKey: SymmetricKey? {
        var b64 = key.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64), data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    func streamURL(since: String?) -> URL? {
        var comps = URLComponents(string: "\(server)/\(topic)/json")
        if let since, !since.isEmpty {
            comps?.queryItems = [URLQueryItem(name: "since", value: since)]
        }
        return comps?.url
    }

    // MARK: persistence

    private static let defaultsKey = "pairing.v1"

    static func load() -> Pairing? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(Pairing.self, from: data)
    }

    static func save(_ p: Pairing?) {
        if let p, let data = try? JSONEncoder().encode(p) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        }
    }
}

/// One status update from the PC hook (decrypted).
struct AgentEvent: Decodable {
    var v: Int?
    var sid: String
    var ev: String // working | tool | attention | done | end
    var project: String?
    var detail: String?
    var prompt: String?
    var ts: Double

    var date: Date { Date(timeIntervalSince1970: ts / 1000) }

    static func decrypt(_ base64: String, key: SymmetricKey) -> AgentEvent? {
        guard let data = Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: key) else { return nil }
        return try? JSONDecoder().decode(AgentEvent.self, from: plain)
    }
}

/// A raw line from ntfy's /json stream.
struct NtfyMessage: Decodable {
    var id: String
    var time: Double
    var event: String
    var message: String?
}
