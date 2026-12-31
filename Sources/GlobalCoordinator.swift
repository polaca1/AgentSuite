import Foundation
import SwiftUI
import AppKit

struct GlobalCoordinatorRecord: Decodable {
    let id: String
    let displayName: String
    let provider: String
    let model: String
    let status: String
    let updatedAt: String
    let task: String?
    let detail: String?
    let enabled: Bool?
    let cliVersion: String?
    var lastSeen: Date? { GlobalCoordinatorRecord.parseDate(updatedAt) }
    var stale: Bool { lastSeen.map { Date().timeIntervalSince($0) > 300 } ?? true }
    static func parseDate(_ value: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = f.date(from: value) { return date }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: value)
    }
}
struct GlobalChatMessage: Decodable, Identifiable {
    let id: String
    let author: String
    let body: String
    let createdAt: String
    let replyTo: String?
    let status: String?
    let coordinatorID: String?
    var displayStatus: String? {
        guard author == "user" else { return nil }
        switch status {
        case "answered": return "Respondida"
        case "delivered": return "Reclamada tras revisión local"
        default: return "En cola · espera revisión local"
        }
    }
}
struct GlobalSendResponse: Decodable {
    let message: GlobalChatMessage
}
struct GlobalChatSnapshot: Decodable {
    let coordinator: GlobalCoordinatorRecord?
    let messages: [GlobalChatMessage]
    var pending: Int { messages.filter { $0.author == "user" && $0.status != "answered" }.count }
}
enum RemoteBridgeResources {
    static var stateRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Agent Suite", isDirectory: true)
            .appendingPathComponent("RemoteBridge", isDirectory: true)
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.agentsuite.desktop", isDirectory: true)
    }
    static func process(root: URL, args: [String]) throws -> Process {
        guard let bridge = Bundle.main.resourceURL?.appendingPathComponent("RemoteBridge/bridge.py"),
              bridge.standardizedFileURL.path == bridge.resolvingSymlinksInPath().path,
              (try? bridge.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw CocoaError(.fileNoSuchFile)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", bridge.path, "--root", root.path, "--state-dir", stateRoot.path] + args
        return p
    }
}
final class GlobalCoordinatorModel: ObservableObject {
    @Published private(set) var snapshot: GlobalChatSnapshot?
    @Published private(set) var busy = false
    @Published private(set) var sending = false
    @Published private(set) var error: String?
    @Published var draft = ""
    private let queue = DispatchQueue(label: "local.agentsuite.global-chat", qos: .utility)
    private var selectedRoot: URL?
    var messages: [GlobalChatMessage] { snapshot?.messages ?? [] }
    var coordinator: GlobalCoordinatorRecord? { snapshot?.coordinator }
    var pending: Int { snapshot?.pending ?? 0 }
    var localRunnerURL: URL? {
        guard let u = Bundle.main.resourceURL?.appendingPathComponent("RemoteCoordinator/global_coordinator.py"),
              u.resolvingSymlinksInPath().path == u.standardizedFileURL.path,
              (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return u
    }
    func reset(root: URL) {
        if selectedRoot != root { selectedRoot = root; snapshot = nil; error = nil; draft = "" }
    }
    private func request<T: Decodable>(root: URL, command: String, input: Data? = nil, type: T.Type, completion: @escaping (T?) -> Void) {
        queue.async {
            var value: T?
            do {
                let p = try RemoteBridgeResources.process(root: root, args: [command])
                let output = Pipe()
                p.standardOutput = output
                p.standardError = FileHandle.nullDevice
                let inputPipe = input.map { _ in Pipe() }
                p.standardInput = inputPipe ?? FileHandle.nullDevice
                try p.run()
                if let input, let inputPipe {
                    inputPipe.fileHandleForWriting.write(input)
                    try? inputPipe.fileHandleForWriting.close()
                }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus == 0 { value = try JSONDecoder().decode(T.self, from: data) }
            } catch {}
            DispatchQueue.main.async { completion(value) }
        }
    }
    func refresh(root: URL) {
        reset(root: root)
        guard !busy, !sending else { return }
        guard FileManager.default.fileExists(atPath: root.path) else { snapshot = nil; return }
        busy = true
        request(root: root, command: "global-read", type: GlobalChatSnapshot.self) { [weak self] value in
            guard let self else { return }
            self.busy = false
            guard self.selectedRoot == root else { return }
            if let value { self.snapshot = value; self.error = nil }
            else { self.error = "No se pudo leer el buzón global. Comprueba los permisos y la versión local del puente." }
        }
    }
    func send(root: URL) {
        reset(root: root)
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 8000, !sending, !busy else { return }
        guard root.standardizedFileURL.path == root.resolvingSymlinksInPath().path else {
            error = "El buzón debe estar en una carpeta local real, sin enlaces simbólicos."
            return
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let input = try JSONSerialization.data(withJSONObject: ["body": text])
            sending = true
            request(root: root, command: "global-send", input: input, type: GlobalSendResponse.self) { [weak self] message in
                guard let self else { return }
                self.sending = false
                guard self.selectedRoot == root else { return }
                if message != nil { self.draft = ""; self.error = nil; self.refresh(root: root) }
                else { self.error = "No se pudo guardar la solicitud. Puede que la cola esté llena o el buzón no sea accesible." }
            }
        } catch { self.error = "No se pudo preparar el buzón local." }
    }
    func prefill(_ text: String) { if draft.isEmpty { draft = text } }
    func copyLocalSetup() {
        guard let path = localRunnerURL?.path else { return }
        let q = String(UnicodeScalar(34)!)
        let escaped = "'" + path.replacingOccurrences(of: "'", with: "'" + q + "'" + q + "'") + "'"
        let text = """
        Configura el coordinador global real en Terminal con el modelo exacto autorizado.
        python3 -B \(escaped) enable --model 'EXACT_MODEL'
        Después, revisa individualmente una solicitud:
        python3 -B \(escaped) work-once
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
struct GlobalCoordinatorOverview: View {
    @ObservedObject var model: GlobalCoordinatorModel
    let projects: [Project]
    let select: (String) -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Coordinador global").font(.title2.weight(.semibold))
                Text("Organiza los proyectos y deja solicitudes para tu coordinador real, sin elegir un proyecto primero.").font(.callout).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    Label(model.coordinator?.displayName ?? "Coordinador sin configurar", systemImage: "person.crop.circle.badge.checkmark").font(.headline)
                    if let c = model.coordinator {
                        Text(c.provider + " · " + c.model).font(.caption).foregroundStyle(.secondary)
                        let label = c.stale ? "Sin señal reciente" : c.status == "working" ? "Trabajando" : c.status == "waiting" ? "En espera" : c.status == "configured" ? "Configurado" : c.status == "offline" ? "Desconectado" : c.status
                        Label(label, systemImage: c.stale ? "clock" : "circle.fill").font(.caption).foregroundStyle(c.stale ? .orange : .secondary)
                        if let seen = c.lastSeen { Text("Último estado: " + seen.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary) }
                        if let task = c.task { Text(task).font(.callout).textSelection(.enabled) }
                        if let detail = c.detail { Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    } else {
                        Text("Puedes dejar solicitudes en cola. Solo se responderán cuando un coordinador real las revise.").font(.caption).foregroundStyle(.secondary)
                        if model.localRunnerURL != nil { Button("Copiar guía de configuración local") { model.copyLocalSetup() }.buttonStyle(.borderless) }
                    }
                    if model.pending > 0 { Label("\(model.pending) solicitudes pendientes", systemImage: "bubble.left.fill").font(.caption).foregroundStyle(.orange) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                Divider()
                Text("Proyectos registrados · \(projects.count)").font(.headline)
                if projects.isEmpty { Text("Aún no hay proyectos registrados. Pide al coordinador que prepare uno.").font(.caption).foregroundStyle(.secondary) }
                ForEach(projects) { project in
                    Button { select(project.id) } label: {
                        HStack { Image(systemName: "folder"); Text(project.name); Spacer(); Image(systemName: "chevron.right").font(.caption) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical,4)
                    }.buttonStyle(.plain)
                }
                Text("Los proyectos y agentes aparecen al registrar trabajo real; esta vista no inventa proyectos ni lanza modelos.").font(.caption).foregroundStyle(.secondary)
            }.padding(17)
        }
    }
}
struct GlobalCoordinatorChat: View {
    @ObservedObject var model: GlobalCoordinatorModel
    let root: URL
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Chat del coordinador global").font(.largeTitle.weight(.semibold))
                    Text("Nuevos proyectos · organización · delegación").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.refresh(root: root) } label: { Image(systemName: "arrow.clockwise") }.disabled(model.busy || model.sending)
                    .help("Actualizar bandeja global")
            }.padding(24)
            HStack(spacing: 8) {
                Button("Crear proyecto") { model.prefill("Quiero crear un proyecto: ") }
                Button("Organizar") { model.prefill("Ayúdame a organizar mis proyectos: ") }
                Button("Delegar") { model.prefill("Quiero delegar esta tarea: ") }
            }.controlSize(.small).padding(.horizontal,24).padding(.bottom,12)
            Text("Una solicitud en cola no ejecuta nada automáticamente. El coordinador real debe revisar cada solicitud localmente y entregar una respuesta auténtica.").font(.caption).foregroundStyle(.secondary).padding(.horizontal,24).padding(.bottom,12)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if model.messages.isEmpty {
                            ContentUnavailableView("Empieza una conversación", systemImage: "bubble.left.and.bubble.right", description: Text("Pide crear un proyecto, planificarlo o distribuir tareas."))
                        }
                        ForEach(model.messages) { message in
                            HStack {
                                if message.author == "user" { Spacer(minLength: 40) }
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(message.author == "user" ? "Tú" : (message.coordinatorID == model.coordinator?.id && message.coordinatorID != nil ? (model.coordinator?.displayName ?? "Coordinador real") : "Coordinador de esta solicitud")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    Text(message.body).textSelection(.enabled)
                                    if let status = message.displayStatus { Text(status).font(.caption2).foregroundStyle(message.status == "answered" ? .green : .orange) }
                                }.padding(12).background(message.author == "user" ? Color.accentColor.opacity(0.13) : Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
                                if message.author != "user" { Spacer(minLength: 40) }
                            }.id(message.id)
                        }
                    }.padding(24)
                }
                .onChange(of: model.messages.last?.id) { _, id in if let id { reader.scrollTo(id, anchor: .bottom) } }
                .onAppear { if let id = model.messages.last?.id { reader.scrollTo(id, anchor: .bottom) } }
            }
            if let error = model.error { Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).padding(.horizontal,24).padding(.bottom,8) }
            Divider()
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Escribe una solicitud al coordinador…", text: $model.draft, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...5)
                Button { model.send(root: root) } label: { Image(systemName: "arrow.up.circle.fill").font(.title) }.buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor).disabled(model.sending || model.busy || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Enviar solicitud")
            }.padding(16)
        }
        .onAppear { model.refresh(root: root) }
    }
}
