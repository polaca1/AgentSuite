import Foundation
final class Fixture: URLProtocol {
    static var seen = [String]()
    static var globalSupported = true
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path, method = request.httpMethod!
        Self.seen.append(method+" "+path)
        var code = 200
        var json = "{}"
        if path == "/v1/pair" && method == "POST" {
            precondition(request.value(forHTTPHeaderField:"Authorization") == nil)
            json = #"{"token":"fixture-token","deviceID":"fixture-device","expiresAt":"2030-01-01T00:00:00Z"}"#
        } else {
            precondition(request.value(forHTTPHeaderField:"Authorization") == "Bearer fixture-token")
            if path == "/v1/snapshot" { json = #"{"projects":[{"id":"demo","name":"Demo","coordinatorID":"c","updatedAt":"2026-01-01T00:00:00Z","agents":[{"id":"c","displayName":"Coordinador de ejemplo","status":"working","task":"Ejemplo","progress":0.4}],"profiles":[{"id":"p","displayName":"Revisor de ejemplo","score":50}]}]}"# }
            else if path == "/v1/coordinator/messages" && !Self.globalSupported { code=404 }
            else if path == "/v1/coordinator/messages" && method == "GET" { json = #"{"coordinator":{"id":"fixture","displayName":"Coordinador de ejemplo","provider":"unknown","model":"unknown","status":"offline","updatedAt":"2026-01-01T00:00:00Z"},"messages":[{"id":"global-a","author":"user","body":"Crear ejemplo","createdAt":"2026-01-01T00:00:00Z","status":"queued","replyTo":null},{"id":"global-b","author":"agent","body":"Respuesta de prueba","createdAt":"2026-01-01T00:00:00Z","status":"answered","replyTo":"global-a"}]}"# }
            else if path == "/v1/coordinator/messages" && method == "POST" { code=202; json = #"{"message":{"id":"global-c","author":"user","body":"Crear proyecto","createdAt":"2026-01-01T00:00:00Z","status":"queued","replyTo":null}}"# }
            else if path == "/v1/logout" { json = #"{"revoked":true}"# }
            else if path.hasSuffix("/messages") && method == "GET" { json = #"{"messages":[{"id":"a","author":"user","body":"Ejemplo","createdAt":"2026-01-01T00:00:00Z","status":"awaitingRelay","replyTo":null}]}"# }
            else if path.hasSuffix("/messages") && method == "POST" { code=202; json = #"{"message":{"id":"b","author":"user","body":"Ejemplo","createdAt":"2026-01-01T00:00:00Z","status":"queued","replyTo":null}}"# }
            else { code=401 }
        }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:code,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"application/json"])!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(json.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
@main struct Tests {
    static func main() async throws {
        for bad in ["http://fixture.test.ts.net","https://fixture.ts.net/path","https://user@fixture.ts.net","https://fixture.ts.net:443","https://fixture.ts.net.evil.example","https://fixture.ts.net?x=1","https://fixture.ts.net#x","https://..ts.net"] {
            precondition((try? Endpoint.validate(bad)) == nil,bad)
        }
        let url = try Endpoint.validate("https://fixture.test.ts.net")
        precondition(url.host == "fixture.test.ts.net")
        let qr = try Endpoint.qr("agentsuite://pair?endpoint=https%3A%2F%2Ffixture.test.ts.net&code=12345678")
        precondition(qr.0 == url && qr.1 == "12345678")
        precondition(!Endpoint.code("١٢٣٤٥٦٧٨") && !Endpoint.code("123456789"))
        precondition(!Endpoint.sameOrigin(URL(string:"https://another.ts.net"),url))
        precondition(!Endpoint.sameOrigin(URL(string:"http://fixture.test.ts.net"),url))
        precondition(!Endpoint.safeID("../escape"))
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [Fixture.self]
        let pair = try await Bridge(endpoint:url,fixture:config).pair(code:qr.1,deviceName:"Fixture")
        let bound = try BoundCredential.validated(endpoint:url.absoluteString,token:pair.token,deviceID:pair.deviceID)
        let data = try JSONEncoder().encode(bound)
        precondition(BoundCredential.decode(data) == bound)
        precondition(BoundCredential.decode(Data(#"{"token":"fixture-token","deviceID":"fixture-device"}"#.utf8)) == nil)
        precondition(BoundCredential.decode(Data(#"{"endpoint":"http://fixture.test.ts.net","token":"fixture-token","deviceID":"fixture-device"}"#.utf8)) == nil)
        precondition(BoundCredential.decode(Data(#"{"endpoint":"https://fixture.test.ts.net/path","token":"fixture-token","deviceID":"fixture-device"}"#.utf8)) == nil)
        precondition(BoundCredential.decode(Data(#"{"endpoint":"https://fixture.test.ts.net/","token":"fixture-token","deviceID":"fixture-device"}"#.utf8)) == nil)
        let bridge = bound.makeBridge(fixture:config)!
        precondition(bridge.endpoint == url)
        let snap = try await bridge.snapshot()
        precondition(snap.projects.first?.coordinatorID == "c")
        let message = try await bridge.messages(project:"demo",id:"c",profile:false)
        precondition(message.messages.first?.status == "awaitingRelay")
        let receipt = try await bridge.post(project:"demo",id:"p",profile:true,body:"Ejemplo")
        precondition(receipt.message.status=="queued")
        let global = try await bridge.globalMessages()
        precondition(global.coordinator?.available == false)
        precondition(global.messages.first?.globalLabel.contains("revisión") == true)
        precondition(global.messages.last?.visible == true)
        let globalReceipt = try await bridge.postGlobal(body:"Crear proyecto")
        precondition(globalReceipt.message.status == "queued")
        precondition(Fixture.seen.contains("POST /v1/coordinator/messages"))
        let absent = try JSONDecoder().decode(GlobalMessages.self,from:Data(#"{"messages":[],"coordinator":null}"#.utf8))
        precondition(absent.coordinator == nil)
        let fake = try JSONDecoder().decode(Message.self,from:Data(#"{"id":"x","author":"agent","body":"No mostrado","createdAt":"2026-01-01T00:00:00Z","status":"delivered","replyTo":"z"}"#.utf8))
        precondition(!fake.visible)
        let currentCoordinator = GlobalCoordinator(id:"fixture",displayName:"Ejemplo",provider:nil,model:nil,status:"working",updatedAt:ISO8601DateFormatter().string(from:Date()))
        precondition(currentCoordinator.available)
        let delivered = try JSONDecoder().decode(Message.self,from:Data(#"{"id":"x","author":"user","body":"Pedido","createdAt":"2026-01-01T00:00:00Z","status":"delivered","replyTo":null}"#.utf8))
        precondition(delivered.globalLabel.contains("coordinador real"))
        Fixture.globalSupported = false
        do { _ = try await bridge.globalMessages(); preconditionFailure("Legacy bridge accepted") } catch BridgeError.missing {}
        Fixture.globalSupported = true
        try await bridge.logout()
        precondition(Fixture.seen.contains("POST /v1/projects/demo/profiles/p/messages"))
        let delegate = OriginDelegate(url)
        let session = URLSession(configuration:.ephemeral)
        let task = session.dataTask(with:url)
        let response = HTTPURLResponse(url:url,statusCode:302,httpVersion:nil,headerFields:nil)!
        delegate.urlSession(session,task:task,willPerformHTTPRedirection:response,newRequest:URLRequest(url:URL(string:"https://other.ts.net")!)) { precondition($0 == nil) }
        print("PASS: QR, origin-bound credential, redirect rejection, IDs, pairing, snapshot, agent/profile/global chat, coordinator approval states, logout")
    }
}
