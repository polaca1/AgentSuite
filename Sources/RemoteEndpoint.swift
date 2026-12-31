import Foundation

struct RemoteEndpoint: Equatable {
    let host: String
    var url: String { "https://" + host }

    init?(_ raw: String) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: cleaned), c.scheme?.lowercased() == "https",
              let h = c.host?.lowercased(), c.user == nil, c.password == nil, c.port == nil,
              c.query == nil, c.fragment == nil, ["", "/"].contains(c.path),
              h.count <= 253, h.hasSuffix(".ts.net") else { return nil }
        let labels = h.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 3, labels.allSatisfy({ label in
            !label.isEmpty && label.count <= 63 &&
            label.range(of: "^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$", options: .regularExpression) != nil
        }) else { return nil }
        host = h
    }

    func pairingURI(code: String) -> String? {
        guard code.range(of: "^[0-9]{8}$", options: .regularExpression) != nil else { return nil }
        var c = URLComponents()
        c.scheme = "agentsuite"
        c.host = "pair"
        c.queryItems = [URLQueryItem(name: "endpoint", value: url), URLQueryItem(name: "code", value: code)]
        return c.string
    }
}
