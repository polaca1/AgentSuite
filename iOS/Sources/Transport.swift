import Foundation
import Security

struct Pairing: Codable { let token: String; let deviceID: String; let expiresAt: String? }
struct Snapshot: Codable { let projects: [Project] }
struct Project: Codable, Identifiable {
    let id: String; let name: String; let coordinatorID: String?; let updatedAt: String?
    let agents: [Agent]; let profiles: [Profile]
}
struct Agent: Codable, Identifiable {
    let id: String; let displayName: String; let provider: String?; let model: String?; let role: String?
    let specialty: String?; let status: String; let task: String; let detail: String?
    let progress: Double?; let updatedAt: String?; let pending: Int?
    var stale: Bool { guard let raw = updatedAt else { return true }; let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime,.withFractionalSeconds]; let d = f.date(from: raw) ?? ISO8601DateFormatter().date(from: raw); return d.map { Date().timeIntervalSince($0) > 300 } ?? true }
    var statusLabel: String { if stale && !["done","offline","error"].contains(status) { return "Sin señal" }; return ["working":"Trabajando","waiting":"En espera","done":"Terminado","offline":"Desconectado","error":"Error"][status] ?? status }
}
struct Profile: Codable, Identifiable {
    let id: String; let displayName: String; let specialty: String?; let score: Double?; let summary: String?; let reviewVersion: String?; let model: String?; let pending: Int?
}
struct Message: Codable, Identifiable {
    let id: String; let author: String; let body: String; let createdAt: String; let replyTo: String?; let status: String?
    var isUser: Bool { author == "user" }
    var visible: Bool { isUser || (author == "agent" && status == "answered") }
    var globalLabel: String {
        if !isUser { return status == "answered" ? "Respuesta real del coordinador" : "Estado no confirmado" }
        return ["queued":"Pendiente de revisión en el Mac","delivered":"Aceptado localmente por el coordinador real; pendiente de respuesta","answered":"Respondido"][status ?? ""] ?? "Estado no confirmado"
    }
    var label: String { ["transferred":"Asignado a una sesión real","queued":"Pendiente del coordinador","delivered":"Entregado al agente","awaitingRelay":"Respuesta pendiente de relé","answered":"Respondido"][status ?? ""] ?? (isUser ? "Estado no confirmado" : "Respuesta real") }
}
struct Messages: Codable { let messages: [Message] }
struct GlobalCoordinator: Codable {
    let id: String; let displayName: String; let provider: String?; let model: String?; let status: String; let updatedAt: String?
    var available: Bool {
        guard ["working","waiting"].contains(status), let raw = updatedAt else { return false }
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        guard let date = iso.date(from:raw) ?? ISO8601DateFormatter().date(from:raw) else { return false }
        return abs(Date().timeIntervalSince(date)) <= 300
    }
    var availabilityLabel: String {
        if available { return status == "working" ? "Trabajando · señal reciente" : "En espera · señal reciente" }
        return "Sin señal activa"
    }
}
struct GlobalMessages: Codable { let messages: [Message]; let coordinator: GlobalCoordinator? }
struct MessageReceipt: Codable { let message: Message }
struct LogoutReceipt: Codable { let revoked: Bool }
enum BridgeError: LocalizedError {
    case invalidEndpoint, invalidCode, rejected, expired, missing, network, invalidResponse, secureStore
    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return "Introduce la dirección HTTPS .ts.net del Mac, sin rutas ni puertos."
        case .invalidCode: return "El código debe tener ocho dígitos."
        case .rejected: return "El Mac rechazó la solicitud. Comprueba el código y los permisos."
        case .expired: return "El vínculo ya no es válido. Vuelve a vincular el iPhone desde el Mac."
        case .missing: return "El proyecto o agente ya no está disponible."
        case .network: return "No se puede contactar con el Mac. Comprueba Tailscale, la conexión y la pasarela."
        case .invalidResponse: return "El Mac devolvió una respuesta incompatible."
        case .secureStore: return "No se pudo acceder al llavero del iPhone."
        }
    }
}
enum Endpoint {
    static func validate(_ raw: String) throws -> URL {
        guard let c = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
            c.scheme?.lowercased() == "https", c.user == nil, c.password == nil, c.port == nil,
            c.query == nil, c.fragment == nil, c.path.isEmpty || c.path == "/",
            let h = c.host?.lowercased(), h.hasSuffix(".ts.net"),
            h.range(of: #"^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?\.ts\.net$"#, options: .regularExpression) != nil,
            !h.contains(".."), let url = URL(string: "https://"+h) else { throw BridgeError.invalidEndpoint }
        return url
    }
    static func code(_ raw: String) -> Bool { raw.utf8.count == 8 && raw.utf8.allSatisfy { (48...57).contains($0) } }
    static func qr(_ raw: String) throws -> (URL,String) {
        guard let c = URLComponents(string: raw), c.scheme == "agentsuite", c.host == "pair", c.path.isEmpty,
              c.user == nil, c.password == nil, c.port == nil, c.fragment == nil,
              let q = c.queryItems, q.count == 2,
              let e = q.first(where: {$0.name == "endpoint"})?.value,
              let v = q.first(where: {$0.name == "code"})?.value, code(v) else { throw BridgeError.invalidCode }
        return (try validate(e),v)
    }
    static func safeID(_ id: String) -> Bool {
        !id.hasPrefix(".") && id.utf8.count <= 120 && id.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil
    }
    static func sameOrigin(_ a: URL?, _ b: URL) -> Bool {
        guard let a else { return false }; return a.scheme == "https" && a.host?.lowercased() == b.host?.lowercased() && (a.port ?? 443) == (b.port ?? 443) && a.user == nil && a.password == nil
    }
}
final class OriginDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let origin: URL
    init(_ origin: URL) { self.origin = origin }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Reject all redirects: the bridge has no redirect endpoints.
        completionHandler(nil)
    }
}
final class Bridge {
    let endpoint: URL
    let token: String?
    private let session: URLSession
    init(endpoint: URL, token: String? = nil, fixture: URLSessionConfiguration? = nil) {
        self.endpoint = endpoint; self.token = token
        let config = fixture ?? .ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config, delegate: OriginDelegate(endpoint), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    private func request<T: Decodable>(_ path: String, method: String = "GET", json: [String:String]? = nil) async throws -> T {
        let url = endpoint.appendingPathComponent(path)
        guard Endpoint.sameOrigin(url,endpoint) else { throw BridgeError.invalidEndpoint }
        var req = URLRequest(url: url); req.httpMethod = method
        req.setValue("application/json",forHTTPHeaderField:"Accept")
        if let token { req.setValue("Bearer "+token,forHTTPHeaderField:"Authorization") }
        if let json { req.httpBody = try JSONSerialization.data(withJSONObject:json); req.setValue("application/json",forHTTPHeaderField:"Content-Type") }
        let data: Data; let response: URLResponse
        do { (data,response) = try await session.data(for:req) } catch { throw BridgeError.network }
        guard let http = response as? HTTPURLResponse, Endpoint.sameOrigin(http.url,endpoint) else { throw BridgeError.invalidResponse }
        switch http.statusCode {
        case 200...299: break
        case 401,403: throw token == nil ? BridgeError.rejected : BridgeError.expired
        case 404: throw BridgeError.missing
        default: throw BridgeError.rejected
        }
        guard data.count <= 8_000_000, let result = try? JSONDecoder().decode(T.self,from:data) else { throw BridgeError.invalidResponse }
        return result
    }
    func pair(code: String, deviceName: String) async throws -> Pairing {
        guard Endpoint.code(code) else { throw BridgeError.invalidCode }
        let p: Pairing = try await request("v1/pair",method:"POST",json:["code":code,"deviceName":deviceName])
        guard !p.token.isEmpty, p.token.count < 4096, Endpoint.safeID(p.deviceID) else { throw BridgeError.invalidResponse }
        return p
    }
    func logout() async throws { let r: LogoutReceipt = try await request("v1/logout",method:"POST",json:[:]); guard r.revoked else { throw BridgeError.rejected } }
    func globalMessages() async throws -> GlobalMessages { try await request("v1/coordinator/messages") }
    func postGlobal(body: String) async throws -> MessageReceipt {
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, body.utf8.count <= 8000 else { throw BridgeError.rejected }
        return try await request("v1/coordinator/messages",method:"POST",json:["body":body])
    }
    func snapshot() async throws -> Snapshot { try await request("v1/snapshot") }
    private func channel(_ p: String,_ id: String,_ profile: Bool) throws -> String {
        guard Endpoint.safeID(p), Endpoint.safeID(id) else { throw BridgeError.missing }
        return "v1/projects/\(p)/\(profile ? "profiles" : "agents")/\(id)/messages"
    }
    func messages(project: String,id: String,profile: Bool) async throws -> Messages { try await request(channel(project,id,profile)) }
    func post(project: String,id: String,profile: Bool,body: String) async throws -> MessageReceipt {
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, body.utf8.count <= 8000 else { throw BridgeError.rejected }
        return try await request(channel(project,id,profile),method:"POST",json:["body":body])
    }
}
// A token is never loaded independently of its explicitly approved HTTPS origin.
struct BoundCredential: Codable, Equatable {
    let endpoint: String
    let token: String
    let deviceID: String
    static func validated(endpoint: String, token: String, deviceID: String) throws -> Self {
        let url = try Endpoint.validate(endpoint)
        guard url.absoluteString == endpoint,
              !token.isEmpty, token.utf8.count < 4096,
              token.utf8.allSatisfy({ (33...126).contains($0) }),
              Endpoint.safeID(deviceID) else { throw BridgeError.invalidResponse }
        return Self(endpoint:endpoint,token:token,deviceID:deviceID)
    }
    static func decode(_ data: Data) -> Self? {
        guard let value = try? JSONDecoder().decode(Self.self,from:data) else { return nil }
        return try? validated(endpoint:value.endpoint,token:value.token,deviceID:value.deviceID)
    }
    func makeBridge(fixture: URLSessionConfiguration? = nil) -> Bridge? {
        guard let valid = try? Self.validated(endpoint:endpoint,token:token,deviceID:deviceID),
              let url = try? Endpoint.validate(valid.endpoint) else { return nil }
        return Bridge(endpoint:url,token:valid.token,fixture:fixture)
    }
}
enum Vault {
    static let service = "org.agentsuite.mobile.pairing"
    static let account = "boundCredential"
    static func query() -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:account]
    }
    static func replace(_ value: BoundCredential) throws {
        let checked = try BoundCredential.validated(endpoint:value.endpoint,token:value.token,deviceID:value.deviceID)
        let data = try JSONEncoder().encode(checked)
        let attributes: [String:Any] = [kSecValueData as String:data,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let updated = SecItemUpdate(query() as CFDictionary,attributes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw BridgeError.secureStore }
        let item = query().merging(attributes) { _, rhs in rhs }
        guard SecItemAdd(item as CFDictionary,nil) == errSecSuccess else { throw BridgeError.secureStore }
    }
    static func load() -> BoundCredential? {
        var q = query(); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?; guard SecItemCopyMatching(q as CFDictionary,&item) == errSecSuccess, let d = item as? Data else { return nil }
        return BoundCredential.decode(d)
    }
    static func clear() throws {
        let result = SecItemDelete(query() as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw BridgeError.secureStore }
    }
}
