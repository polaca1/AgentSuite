import Foundation
@main struct GlobalMailboxTests {
    static func main() throws {
        let data = Data("""
        {"coordinator":{"id":"fixture","displayName":"SYNTHETIC TEST","provider":"unknown","model":"unknown","status":"waiting","updatedAt":"2025-01-01T12:00:00Z","enabled":true,"cliVersion":"fixture"},"messages":[
          {"id":"q1","author":"user","body":"TEST ONLY","createdAt":"2025-01-01T12:00:00Z","replyTo":null,"status":"queued"},
          {"id":"q2","author":"user","body":"TEST ONLY","createdAt":"2025-01-01T12:01:00Z","replyTo":null,"status":"delivered"},
          {"id":"q3","author":"user","body":"TEST ONLY","createdAt":"2025-01-01T12:02:00Z","replyTo":null,"status":"answered"},
          {"id":"a3","author":"agent","body":"TEST ONLY authentic fixture","createdAt":"2025-01-01T12:03:00Z","replyTo":"q3","status":"answered"}
        ]}
        """.utf8)
        let s = try JSONDecoder().decode(GlobalChatSnapshot.self, from: data)
        precondition(s.coordinator?.id == "fixture" && s.coordinator?.stale == true)
        precondition(s.pending == 2 && s.messages[0].displayStatus?.hasPrefix("En cola") == true)
        precondition(s.messages[1].displayStatus?.hasPrefix("Reclamada") == true)
        precondition(s.messages[2].displayStatus == "Respondida")
        precondition(s.messages[3].displayStatus == nil && s.messages[3].replyTo == "q3")
        let empty = try JSONDecoder().decode(GlobalChatSnapshot.self, from: Data("{\"coordinator\":null,\"messages\":[]}".utf8))
        precondition(empty.coordinator == nil && empty.pending == 0)
        let send = try JSONDecoder().decode(GlobalSendResponse.self, from: Data("""
        {"message":{"id":"q4","author":"user","body":"TEST ONLY","createdAt":"2025-01-01T12:04:00Z","replyTo":null,"status":"queued"}}
        """.utf8))
        precondition(send.message.status == "queued" && send.message.author == "user")
        print("PASS: global mailbox envelope, independent empty state, queued/delivered/answered states and send wrapper")
    }
}
