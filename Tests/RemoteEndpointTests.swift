import Foundation
@main struct RemoteTests {
    static func main() {
        let endpoint = RemoteEndpoint("https://machine.private.ts.net")!
        precondition(endpoint.host == "machine.private.ts.net")
        precondition(endpoint.url == "https://machine.private.ts.net")
        let uri = endpoint.pairingURI(code: "01234567")!
        let c = URLComponents(string: uri)!
        precondition(c.scheme == "agentsuite" && c.host == "pair")
        precondition(c.queryItems?.first(where: {$0.name == "endpoint"})?.value == endpoint.url)
        precondition(c.queryItems?.first(where: {$0.name == "code"})?.value == "01234567")
        for bad in ["http://machine.private.ts.net","https://example.com","https://machine.private.ts.net.evil.com","https://user@machine.private.ts.net","https://machine.private.ts.net:8765","https://machine.private.ts.net/path","https://machine.private.ts.net?q=1","https://machine.private.ts.net#x","https://.ts.net","https://evil-.ts.net"] {
            precondition(RemoteEndpoint(bad) == nil, bad)
        }
        precondition(endpoint.pairingURI(code: "1234") == nil)
        print("PASS: private HTTPS Tailscale endpoint syntax, QR URI round-trip and eight-digit code")
    }
}
