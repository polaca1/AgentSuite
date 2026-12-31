import Foundation
@main struct Tests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("AgentSuiteTest-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let fixture = root.appendingPathComponent("demo")
        let folder = fixture.appendingPathComponent("agents")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = AgentStore(root: root)
        let stamp = "2025-01-01T12:00:00.123Z"
        try Data("""
        {"id":"demo","name":"TEST ONLY","coordinatorID":"coordinator","updatedAt":"\(stamp)"}
        """.utf8).write(to: fixture.appendingPathComponent("project.json"))
        for id in ["coordinator","worker"] {
            try Data("""
            {"id":"\(id)","projectID":"demo","displayName":"Test \(id)","model":"TEST ONLY","role":"test","status":"working","task":"test","detail":"test","progress":0.5,"updatedAt":"\(stamp)"}
            """.utf8).write(to: folder.appendingPathComponent(id + ".json"))
        }
        try Data("malformed".utf8).write(to: folder.appendingPathComponent("broken.json"))
        precondition(store.projects().count == 1)
        precondition(store.agents("demo").count == 2)
        precondition(store.agents("../demo").isEmpty)
        let a = store.agents("demo").first(where: {$0.id == "worker"})!
        let m = try store.send("Test question", to:a)
        precondition(m.coordinatorID == "coordinator")
        precondition(store.messages("demo","worker").first?.body == "Test question")
        precondition(store.deliveries("demo","worker").isEmpty)
        let receiptFolder = fixture.appendingPathComponent("delivery/worker")
        try fm.createDirectory(at: receiptFolder, withIntermediateDirectories:true)
        try Data("""
        {"id":"\(m.id)","projectID":"demo","agentID":"worker","coordinatorID":"coordinator","forwardedAt":"\(stamp)"}
        """.utf8).write(to: receiptFolder.appendingPathComponent(m.id+".json"))
        precondition(store.deliveries("demo","worker").count == 1)
        let replyID = UUID().uuidString.lowercased()
        try Data("""
        {"id":"\(replyID)","projectID":"demo","agentID":"worker","author":"agent","body":"TEST ONLY reply","createdAt":"\(stamp)","replyTo":"\(m.id)"}
        """.utf8).write(to: fixture.appendingPathComponent("messages/worker/"+replyID+".json"))
        precondition(store.messages("demo","worker").contains{$0.replyTo == m.id})
        let all = store.messages("demo","worker")
        let receipts = store.deliveries("demo","worker")
        precondition(store.visibleMessages(all, deliveries: receipts, relays: []).count == 1)
        let relayFolder = fixture.appendingPathComponent("relay/worker")
        try fm.createDirectory(at: relayFolder, withIntermediateDirectories:true)
        try Data("""
        {"id":"\(m.id)","projectID":"demo","agentID":"worker","coordinatorID":"coordinator","replyID":"\(replyID)","relayedAt":"\(stamp)"}
        """.utf8).write(to: relayFolder.appendingPathComponent(m.id+".json"))
        precondition(store.visibleMessages(all, deliveries: receipts, relays: store.relays("demo","worker")).count == 2)
        let profilesFolder = fixture.appendingPathComponent("profiles")
        try fm.createDirectory(at: profilesFolder, withIntermediateDirectories:true)
        try Data("""
        {"id":"reviewer-1","projectID":"demo","displayName":"Historical test reviewer","specialty":"test","kind":"bot","role":"reviewer","reviewVersion":"0.1","score":72,"summary":"TEST ONLY","source":"fixture","reviewedAt":"2025-01-01","status":"historical","model":null}
        """.utf8).write(to: profilesFolder.appendingPathComponent("reviewer-1.json"))
        precondition(store.profiles("demo").count == 1)
        precondition(store.agents("demo").count == 2)
        let profile = store.profiles("demo")[0]
        let question = try store.sendProfile("Historical fixture question", to: profile)
        precondition(store.profileMessages(profile).count == 1)
        precondition(store.profileTransfers(profile).isEmpty)
        precondition(store.messages("demo","worker").allSatisfy{$0.id != question.id})
        print("PASS: profile roster, distinct pending question and isolation from live agent inbox")
        print("PASS: relay gate, aligned receipt, malformed record ignored, project/agent discovery, ISO timestamp, path traversal rejected, coordinator routing, private message written, receipt/reply loaded")
    }
}
