import Foundation

struct Project: Codable, Identifiable {
    let id: String, name: String
    let coordinatorID: String?
    let updatedAt: Date
}
struct Agent: Codable, Identifiable {
    let id: String, projectID: String, displayName: String, model: String, role: String
    let provider: String?
    let parentAgentID: String?
    let kind: String?
    let specialty: String?
    let autoRoute: Bool?
    let profileID: String?
    let status: String, task: String, detail: String
    let progress: Double?
    let updatedAt: Date
    var stale: Bool { Date().timeIntervalSince(updatedAt) > 300 }
    var providerLabel: String { provider == nil || provider?.isEmpty == true || provider == "unknown" ? "Proveedor no declarado" : provider! }
    var modelLabel: String { model.isEmpty || model == "unknown" ? "Modelo no declarado" : model }
    var isUnavailable: Bool { stale || ["offline", "done", "error"].contains(status) }
    var kindLabel: String {
        if role == "coordinator" { return "Coordinador" }
        switch kind {
        case "bot": return "Bot"
        case "model": return "Modelo"
        case "agent": return parentAgentID == nil ? "Agente" : "Subagente"
        default: return parentAgentID == nil ? "Agente" : "Subagente"
        }
    }
}
struct ReviewProfile: Codable, Identifiable {
    let id: String, projectID: String, displayName: String, specialty: String, kind: String, role: String
    let reviewVersion: String?, score: Double?, summary: String, source: String
    let reviewedAt: String?
    let status: String, model: String?
    var selectionID: String { "profile:" + id }
}
struct ProfileMessage: Codable, Identifiable {
    let id: String, projectID: String, profileID: String, author: String, body: String
    let createdAt: Date
    let coordinatorID: String?
}
struct ProfileTransfer: Codable, Identifiable {
    let id: String, projectID: String, profileID: String, agentID: String, coordinatorID: String
    let transferredAt: Date
}
struct Message: Codable, Identifiable {
    let id: String, projectID: String, agentID: String, author: String, body: String
    let createdAt: Date
    let replyTo: String?
    let coordinatorID: String?
}
struct Relay: Codable, Identifiable {
    let id: String, projectID: String, agentID: String, coordinatorID: String, replyID: String
    let relayedAt: Date
}
struct Delivery: Codable, Identifiable {
    let id: String, projectID: String, agentID: String, coordinatorID: String
    let forwardedAt: Date
}
struct Activity: Codable, Identifiable {
    let id: String, projectID: String, agentID: String, summary: String
    let createdAt: Date
}
struct AgentStore {
    let root: URL
    private let fm = FileManager.default
    static var defaultDataRoot: URL {
        if let configured = ProcessInfo.processInfo.environment["AGENT_SUITE_HOME"], !configured.isEmpty {
            return URL(fileURLWithPath: configured, isDirectory: true).standardizedFileURL
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Agent Suite", isDirectory: true).standardizedFileURL
    }
    static func configured(_ path: String) -> Self {
        let dataRoot = path.isEmpty ? defaultDataRoot : URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        return Self(root: dataRoot.appendingPathComponent("projects", isDirectory: true))
    }
    static var live: Self { configured("") }
    static func safeID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 120 && !value.hasPrefix(".") &&
        value.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
    }
    private func checked(_ url: URL) throws -> URL {
        let standardized = url.standardizedFileURL
        guard standardized.path == root.standardizedFileURL.path || standardized.path.hasPrefix(root.standardizedFileURL.path + "/"),
              standardized.resolvingSymlinksInPath().path == standardized.path
        else { throw CocoaError(.fileReadNoPermission) }
        return standardized
    }
    private func children(_ url: URL) -> [URL] {
        guard let u = try? checked(url) else { return [] }
        return ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? checked($0)) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    private func read<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        guard let safe = try? checked(url),
              let values = try? safe.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              let size = values.fileSize, size < 262144,
              let data = try? Data(contentsOf: safe) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = iso.date(from: raw) { return d }
            iso.formatOptions = [.withInternetDateTime]
            if let d = iso.date(from: raw) { return d }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid ISO 8601 date"))
        }
        return try? decoder.decode(type, from: data)
    }
    func projects() -> [Project] {
        children(root).prefix(500).compactMap { folder in
            guard Self.safeID(folder.lastPathComponent),
                  let p = read(Project.self, at: folder.appendingPathComponent("project.json")),
                  p.id == folder.lastPathComponent else { return nil }
            return p
        }.sorted { $0.updatedAt > $1.updatedAt }
    }
    func agents(_ projectID: String) -> [Agent] {
        guard Self.safeID(projectID) else { return [] }
        return children(root.appendingPathComponent(projectID).appendingPathComponent("agents")).prefix(500).compactMap { url in
            guard url.pathExtension == "json",
                  let a = read(Agent.self, at: url), a.projectID == projectID,
                  a.id == url.deletingPathExtension().lastPathComponent,
                  Self.safeID(a.id) else { return nil }
            return a
        }.sorted { $0.updatedAt > $1.updatedAt }
    }
    func profiles(_ projectID: String) -> [ReviewProfile] {
        guard Self.safeID(projectID) else { return [] }
        return children(root.appendingPathComponent(projectID).appendingPathComponent("profiles")).prefix(500).compactMap { url in
            guard url.pathExtension == "json",
                  let p = read(ReviewProfile.self, at: url), p.projectID == projectID,
                  p.id == url.deletingPathExtension().lastPathComponent,
                  Self.safeID(p.id), p.status == "historical" else { return nil }
            return p
        }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }
    func profileMessages(_ profile: ReviewProfile) -> [ProfileMessage] {
        guard let path = channel(profile.projectID, profile.id, "profile-messages") else { return [] }
        return children(path).compactMap { url in
            guard url.pathExtension == "json", let m = read(ProfileMessage.self, at: url),
                  m.projectID == profile.projectID, m.profileID == profile.id, m.author == "user",
                  m.id == url.deletingPathExtension().lastPathComponent, UUID(uuidString: m.id) != nil else { return nil }
            return m
        }.sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt }
    }
    func profileTransfers(_ profile: ReviewProfile) -> [ProfileTransfer] {
        guard let path = channel(profile.projectID, profile.id, "profile-transfers") else { return [] }
        return children(path).compactMap { url in
            guard url.pathExtension == "json", let t = read(ProfileTransfer.self, at: url),
                  t.projectID == profile.projectID, t.profileID == profile.id,
                  t.id == url.deletingPathExtension().lastPathComponent, UUID(uuidString: t.id) != nil,
                  Self.safeID(t.agentID), Self.safeID(t.coordinatorID) else { return nil }
            return t
        }
    }
    func profileReply(_ question: ProfileMessage, transfer: ProfileTransfer) -> Message? {
        guard transfer.id == question.id, transfer.projectID == question.projectID,
              transfer.profileID == question.profileID else { return nil }
        let all = messages(question.projectID, transfer.agentID)
        guard all.contains(where: { $0.id == question.id && $0.author == "user" &&
            $0.coordinatorID == transfer.coordinatorID && $0.body == question.body }) else { return nil }
        return visibleMessages(all, deliveries: deliveries(question.projectID, transfer.agentID), relays: relays(question.projectID, transfer.agentID))
            .first { $0.author == "agent" && $0.replyTo == question.id }
    }
    @discardableResult func sendProfile(_ body: String, to profile: ReviewProfile) throws -> ProfileMessage {
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, body.utf8.count <= 8000, profiles(profile.projectID).contains(where: { $0.id == profile.id }),
              let dir = channel(profile.projectID, profile.id, "profile-messages") else { throw CocoaError(.fileWriteInvalidFileName) }
        let c = projects().first(where: { $0.id == profile.projectID })?.coordinatorID
        let question = ProfileMessage(id: UUID().uuidString.lowercased(), projectID: profile.projectID, profileID: profile.id, author: "user", body: body, createdAt: Date(), coordinatorID: c)
        try writeImmutable(question, id: question.id, into: dir)
        return question
    }
    private func writeImmutable<T: Encodable>(_ value: T, id: String, into dir: URL) throws {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let url = try checked(dir.appendingPathComponent(id + ".json"))
        let temp = dir.appendingPathComponent(".tmp-" + UUID().uuidString)
        let data = try encoder.encode(value)
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? fm.removeItem(at: temp) }
        try fm.moveItem(at: temp, to: url)
    }
    private func channel(_ projectID: String, _ agentID: String, _ kind: String) -> URL? {
        guard Self.safeID(projectID), Self.safeID(agentID) else { return nil }
        return try? checked(root.appendingPathComponent(projectID).appendingPathComponent(kind).appendingPathComponent(agentID))
    }
    func messages(_ projectID: String, _ agentID: String) -> [Message] {
        guard let path = channel(projectID, agentID, "messages") else { return [] }
        return children(path).compactMap { url in
            guard url.pathExtension == "json", let m = read(Message.self, at: url), m.projectID == projectID, m.agentID == agentID,
                  m.id == url.deletingPathExtension().lastPathComponent, UUID(uuidString: m.id) != nil,
                  ["agent", "user"].contains(m.author) else { return nil }
            return m
        }.sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt }
    }
    func activity(_ projectID: String, _ agentID: String) -> [Activity] {
        guard let path = channel(projectID, agentID, "activity") else { return [] }
        return children(path).compactMap { url in
            guard url.pathExtension == "json", let a = read(Activity.self, at: url), a.projectID == projectID, a.agentID == agentID,
                  a.id == url.deletingPathExtension().lastPathComponent else { return nil }
            return a
        }.sorted { $0.createdAt > $1.createdAt }
    }
    func deliveries(_ projectID: String, _ agentID: String) -> [Delivery] {
        guard let path = channel(projectID, agentID, "delivery") else { return [] }
        return children(path).compactMap { url in
            guard url.pathExtension == "json", let d = read(Delivery.self, at: url), d.projectID == projectID, d.agentID == agentID,
                  d.id == url.deletingPathExtension().lastPathComponent else { return nil }
            return d
        }
    }
    func relays(_ projectID: String, _ agentID: String) -> [Relay] {
        guard let path = channel(projectID, agentID, "relay") else { return [] }
        return children(path).compactMap { url in
            guard url.pathExtension == "json", let r = read(Relay.self, at: url), r.projectID == projectID, r.agentID == agentID,
                  r.id == url.deletingPathExtension().lastPathComponent else { return nil }
            return r
        }
    }
    func visibleMessages(_ all: [Message], deliveries: [Delivery], relays: [Relay]) -> [Message] {
        return all.filter { m in
            if m.author == "user" { return true }
            guard let request = all.first(where: { $0.author == "user" && $0.id == m.replyTo }),
                  let c = request.coordinatorID else { return false }
            return deliveries.contains { $0.id == request.id && $0.coordinatorID == c } &&
                relays.contains { $0.id == request.id && $0.coordinatorID == c && $0.replyID == m.id }
        }
    }
    @discardableResult func send(_ body: String, to agent: Agent) throws -> Message {
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, body.utf8.count <= 8000,
              let coordinatorID = projects().first(where: { $0.id == agent.projectID })?.coordinatorID,
              agents(agent.projectID).contains(where: { $0.id == coordinatorID }),
              agents(agent.projectID).contains(where: { $0.id == agent.id }),
              let dir = channel(agent.projectID, agent.id, "messages") else { throw CocoaError(.fileWriteInvalidFileName) }
        let m = Message(id: UUID().uuidString.lowercased(), projectID: agent.projectID, agentID: agent.id, author: "user", body: body, createdAt: Date(), replyTo: nil, coordinatorID: coordinatorID)
        try writeImmutable(m, id: m.id, into: dir)
        return m
    }
}
