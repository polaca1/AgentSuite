import SwiftUI
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Combine

struct RemotePairCode: Decodable {
    let code: String
    let expiresAt: String
    var expiry: Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = f.date(from: expiresAt) { return date }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: expiresAt)
    }
}
struct RemoteDevice: Decodable, Identifiable {
    let deviceID: String
    let deviceName: String
    let createdAt: String
    let expiresAt: String
    let revoked: Bool
    var id: String { deviceID }
    var name: String { deviceName }
}
struct RemoteCoordinatorStatus: Decodable {
    let enabled: Bool
    let state: String
    let connected: Bool
    let projectID: String?
    let agentID: String?
}
final class RemoteAdminModel: ObservableObject {
    @Published var endpointText = ""
    @Published private(set) var pairCode: RemotePairCode?
    @Published private(set) var devices: [RemoteDevice] = []
    @Published private(set) var running = false
    @Published private(set) var busy = false
    @Published private(set) var status = "Servicio detenido"
    @Published private(set) var error: String?
    @Published private(set) var coordinatorStatus: RemoteCoordinatorStatus?
    @Published private(set) var coordinatorBusy = false
    @Published private(set) var coordinatorNotice = "Consulta el estado del cliente local."
    private var service: Process?
    private var serviceHost: String?
    private var activeRoot: URL?
    private let queue = DispatchQueue(label: "local.agentsuite.remote-admin", qos: .utility)
    private let runnerQueue = DispatchQueue(label: "local.agentsuite.local-coordinator", qos: .utility)
    var runnerScript: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("RemoteCoordinator/coordinator.py"),
              url.standardizedFileURL.path == url.resolvingSymlinksInPath().path,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return url
    }
    private var terminationObserver: NSObjectProtocol?

    init() {
        terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.stop()
        }
    }
    deinit {
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        if service?.isRunning == true { service?.terminate() }
    }
    var endpoint: RemoteEndpoint? { RemoteEndpoint(endpointText) }
    var pairingURI: String? {
        guard running, let pair = pairCode, let expiry = pair.expiry, expiry > Date(), let host = serviceHost else { return nil }
        let code = pair.code
        return RemoteEndpoint("https://" + host)?.pairingURI(code: code)
    }
    private var stateRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Agent Suite", isDirectory: true)
            .appendingPathComponent("RemoteBridge", isDirectory: true)
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.agentsuite.desktop", isDirectory: true)
    }
    private func runner<T: Decodable>(_ action: String, as type: T.Type, completion: @escaping (T?) -> Void) {
        guard !coordinatorBusy, let script = runnerScript, action == "status" else { return }
        coordinatorBusy = true
        runnerQueue.async {
            var result: T?
            do {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                p.arguments = ["-I", "-B", script.path, action]
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                try p.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus == 0 { result = try JSONDecoder().decode(T.self, from: data) }
            } catch {}
            DispatchQueue.main.async {
                self.coordinatorBusy = false
                completion(result)
            }
        }
    }
    func refreshCoordinator() {
        guard runnerScript != nil else { coordinatorNotice = "Cliente de desarrollo local no incluido en esta compilación."; return }
        runner("status", as: RemoteCoordinatorStatus.self) { [weak self] value in
            self?.coordinatorStatus = value
            self?.coordinatorNotice = value?.enabled == true ? "Configurado; no implica una sesión de IA activa." : "Cliente no configurado. Requiere autorización local en Terminal."
        }
    }
    func canWork(projectID: String?, coordinatorID: String?) -> Bool {
        guard let c = coordinatorStatus, c.enabled, let projectID, let coordinatorID else { return false }
        return c.projectID == projectID && c.agentID == coordinatorID
    }
    private func process(root: URL, args: [String]) throws -> Process {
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
    func start(root: URL) {
        guard !running, !busy, let endpoint else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            error = "Registra primero un proyecto real para crear el buzón local."
            return
        }
        error = nil
        pairCode = nil
        do {
            let p = try process(root: root, args: ["serve", "--port", "8765", "--host", endpoint.host])
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            service = p
            serviceHost = endpoint.host
            activeRoot = root
            status = "Iniciando servicio local…"
            busy = true
            p.terminationHandler = { [weak self, weak p] _ in
                DispatchQueue.main.async {
                    guard let self, self.service === p else { return }
                    self.service = nil; self.running = false; self.busy = false; self.pairCode = nil
                    self.status = "Servicio detenido"
                    if p?.terminationStatus != 0 { self.error = "No se pudo mantener el servicio local. Comprueba que el puerto 8765 esté libre y la configuración sea válida." }
                }
            }
            try p.run()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak p] in
                guard let self, let p, self.service === p, p.isRunning else { return }
                self.checkHealth(process: p, root: root)
            }
        } catch {
            service = nil; serviceHost = nil; activeRoot = nil
            busy = false; running = false; status = "Servicio detenido"
            self.error = "No se pudo iniciar el puente local. Comprueba que el recurso esté instalado."
        }
    }
    private func checkHealth(process p: Process, root: URL) {
        guard let url = URL(string: "http://127.0.0.1:8765/v1/health") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        session.dataTask(with: request) { [weak self, weak p] data, response, _ in
            defer { session.finishTasksAndInvalidate() }
            let valid = (response as? HTTPURLResponse)?.statusCode == 200 &&
                (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String:Any] }?["ok"] as? Bool) == true
            DispatchQueue.main.async {
                guard let self, let p, self.service === p else { return }
                if valid && p.isRunning {
                    self.running = true
                    self.busy = false
                    self.status = "Servicio local verificado · 127.0.0.1:8765"
                    self.refreshDevices(root: root)
                } else {
                    self.stop()
                    self.error = "El proceso no respondió a la comprobación local; no se ha habilitado el emparejamiento."
                }
            }
        }.resume()
    }
    func stop() {
        let p = service
        service = nil; running = false; busy = false; pairCode = nil; serviceHost = nil; activeRoot = nil
        status = "Servicio detenido"
        if p?.isRunning == true { p?.terminate() }
    }
    private func command<T: Decodable>(root: URL, args: [String], type: T.Type, completion: @escaping (T?) -> Void) {
        guard !busy else { return }
        busy = true; error = nil
        queue.async { [weak self] in
            guard let self else { return }
            var result: T?
            do {
                let p = try self.process(root: root, args: args)
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                try p.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus == 0 { result = try JSONDecoder().decode(T.self, from: data) }
            } catch {}
            DispatchQueue.main.async {
                self.busy = false
                if result == nil { self.error = "No se pudo completar la operación del puente local." }
                completion(result)
            }
        }
    }
    func generateCode(root: URL) {
        guard running, activeRoot == root else { return }
        command(root: root, args: ["pair-code"], type: RemotePairCode.self) { [weak self] result in
            guard let self, self.running, self.activeRoot == root else { return }
            if let result, let expiry = result.expiry, expiry > Date(),
               result.code.range(of: "^[0-9]{8}$", options: .regularExpression) != nil {
                self.pairCode = result
                DispatchQueue.main.asyncAfter(deadline: .now() + max(expiry.timeIntervalSinceNow, 0)) { [weak self] in
                    guard self?.pairCode?.expiresAt == result.expiresAt else { return }
                    self?.pairCode = nil
                }
            }
        }
    }
    func refreshDevices(root: URL) {
        command(root: root, args: ["devices"], type: [RemoteDevice].self) { [weak self] result in
            if let result { self?.devices = result }
        }
    }
    func revoke(_ device: RemoteDevice, root: URL) {
        guard AgentStore.safeID(device.id) else { return }
        command(root: root, args: ["revoke", "--device", device.id], type: RemoteRevokeResult.self) { [weak self] result in
            guard result?.revoked == true else { return }
            self?.refreshDevices(root: root)
        }
    }
}
struct RemoteRevokeResult: Decodable {
    let revoked: Bool
}
struct RemoteAdminView: View {
    @ObservedObject var model: RemoteAdminModel
    let root: URL
    let project: Project?
    let coordinator: Agent?
    @Environment(\.dismiss) private var dismiss
    @State private var revokeTarget: RemoteDevice?
    @State private var confirmPairing = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "iphone.and.arrow.forward").font(.system(size: 30, weight: .light)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Administración").font(.title.weight(.semibold))
                    Text("Vincular iPhone · conexión privada sin cuentas").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(24)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Conexión privada", systemImage: "lock.shield").font(.headline)
                        Text("Utiliza una dirección HTTPS de Tailscale Serve dentro de tu red privada. Configura Serve por separado para 127.0.0.1:8765. No actives Funnel ni expongas el puerto a Internet. La app no cambia la configuración de Tailscale.").font(.callout).foregroundStyle(.secondary)
                        TextField("https://equipo.red.ts.net", text: $model.endpointText).textFieldStyle(.roundedBorder).disabled(model.running || model.busy)
                            .accessibilityLabel("Dirección HTTPS de Tailscale Serve")
                        if !model.endpointText.isEmpty {
                            Label(model.endpoint != nil ? "Formato HTTPS válido; la conexión debe probarse desde el iPhone." : "Introduce solo un host HTTPS exacto terminado en .ts.net.", systemImage: model.endpoint != nil ? "checkmark.circle" : "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(model.endpoint != nil ? Color.secondary : .orange)
                        }
                        HStack {
                            Circle().fill(model.running ? .green : .secondary).frame(width: 8, height: 8)
                            Text(model.status).font(.callout)
                            Spacer()
                            if model.running || model.busy {
                                Button("Detener", role: .destructive) { model.stop() }
                            } else {
                                Button("Iniciar servicio local") { model.start(root: root) }.buttonStyle(.borderedProminent).disabled(model.endpoint == nil)
                            }
                        }.padding(.top, 5)
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Emparejar un iPhone").font(.headline)
                            Spacer()
                            Button(model.pairCode == nil ? "Generar código" : "Renovar código") { confirmPairing = true }.disabled(!model.running || model.busy)
                        }
                        Label("Un iPhone vinculado podrá ver todos los proyectos de este buzón y sus conversaciones recientes (hasta 100 registros por destinatario). El emparejamiento no limita el acceso a un solo proyecto.", systemImage: "lock.shield")
                            .font(.caption).foregroundStyle(.secondary)
                        if let code = model.pairCode, let uri = model.pairingURI, let qr = qrImage(uri) {
                            HStack(alignment: .center, spacing: 20) {
                                Image(decorative: qr, scale: 1).resizable().interpolation(.none).frame(width: 152, height: 152).padding(10).background(.white, in: RoundedRectangle(cornerRadius: 12))
                                    .accessibilityLabel("Código QR de emparejamiento")
                                VStack(alignment: .leading, spacing: 9) {
                                    Text(code.code).font(.system(size: 30, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                                    Text("Caduca: " + (code.expiry?.formatted(date: .omitted, time: .standard) ?? code.expiresAt)).font(.caption).foregroundStyle(.secondary)
                                    Text("Abre Agent Suite en el iPhone, escanea el QR o introduce la dirección y los ocho dígitos. No compartas este código.").font(.callout).foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            Text("Inicia el servicio local y genera un código temporal de ocho dígitos cuando tengas el iPhone listo.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                    HStack {
                        Text("Dispositivos vinculados").font(.headline)
                        Spacer()
                        Button { model.refreshDevices(root: root) } label: { Label("Actualizar", systemImage: "arrow.clockwise") }.disabled(model.busy)
                    }
                    if model.devices.isEmpty { Text("No hay dispositivos registrados en esta vista. Actualiza para consultar el almacenamiento local.").font(.callout).foregroundStyle(.secondary) }
                    ForEach(model.devices) { device in
                        HStack {
                            Image(systemName: "iphone").font(.title2).foregroundStyle(.secondary)
                            VStack(alignment: .leading) {
                                Text(device.name).fontWeight(.medium)
                                Text(device.revoked ? "Revocado" : "Vinculado: " + device.createdAt).font(.caption).foregroundStyle(.secondary)
                                Text("Caduca: " + device.expiresAt).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Revocar", role: .destructive) { revokeTarget = device }.disabled(model.busy || device.revoked)
                        }.padding(.vertical, 6)
                    }
                    if let error = model.error { Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("Coordinador de desarrollo", systemImage: "terminal").font(.headline)
                            Spacer()
                            Button("Actualizar estado") { model.refreshCoordinator() }.disabled(model.coordinatorBusy || model.runnerScript == nil)
                        }
                        Text(model.coordinatorNotice).font(.callout).foregroundStyle(.secondary)
                        if let project, let coordinator {
                            Text("Proyecto seleccionado: " + project.name + " · " + coordinator.displayName).font(.caption)
                        } else {
                            Text("Selecciona un proyecto con coordinador real.").font(.caption).foregroundStyle(.secondary)
                        }
                        if let status = model.coordinatorStatus, status.enabled {
                            Text("Proyecto autorizado: " + (status.projectID ?? "No declarado")).font(.caption).foregroundStyle(.secondary)
                        }
                        if model.canWork(projectID: project?.id, coordinatorID: coordinator?.id) {
                            Text("El cliente está preparado para el proyecto seleccionado. La ejecución requiere revisión local de la solicitud en Terminal; la app no arranca modelos automáticamente.").font(.caption).foregroundStyle(.secondary)
                            Button("Copiar instrucción de procesamiento") { copyRunnerGuide(workOnce: true) }
                        } else if model.runnerScript != nil {
                            Text("Autoriza un coordinador CLI dedicado y un único proyecto desde Terminal. El botón de copiar prepara una guía, no ejecuta nada.").font(.caption).foregroundStyle(.secondary)
                            Button("Copiar instrucciones de configuración") { copyRunnerGuide() }
                        }
                        Text("El emparejamiento del iPhone no autoriza por sí solo cambios de código ni llamadas a modelos. El cliente de desarrollo usa únicamente la sesión y alcance aprobados localmente.").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("La pasarela es solo un buzón. No ejecuta modelos ni despierta agentes cerrados. No necesita cuenta de Google ni acceso público.").font(.caption).foregroundStyle(.secondary)
                }.padding(24)
            }
        }.frame(width: 610, height: 650)
        .onAppear { model.refreshDevices(root: root); model.refreshCoordinator() }
        .confirmationDialog("¿Generar código de acceso privado?", isPresented: $confirmPairing) {
            Button("Generar código de ocho dígitos") { model.generateCode(root: root) }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("Vincula solo un iPhone que controles. Tendrá acceso a todos los proyectos y conversaciones recientes del buzón seleccionado hasta que lo revoques o caduque el acceso.") }
        .confirmationDialog("¿Revocar este iPhone?", isPresented: Binding(get: { revokeTarget != nil }, set: { if !$0 { revokeTarget = nil } })) {
            Button("Revocar dispositivo", role: .destructive) {
                if let target = revokeTarget { model.revoke(target, root: root) }
                revokeTarget = nil
            }
            Button("Cancelar", role: .cancel) { revokeTarget = nil }
        } message: { Text("El dispositivo perderá el acceso hasta que lo emparejes otra vez.") }
    }
    func copyRunnerGuide(workOnce: Bool = false) {
        guard let path = model.runnerScript?.path else { return }
        func quote(_ s: String) -> String {
            let d = String(UnicodeScalar(34)!)
            return "'" + s.replacingOccurrences(of: "'", with: "'" + d + "'" + d + "'") + "'"
        }
        let projectID = project?.id ?? "PROJECT_ID"
        let agentID = coordinator?.id ?? "COORDINATOR_ID"
        let actualModel = coordinator?.model ?? "EXACT_REGISTERED_MODEL"
        let setupText = """
        Usa solamente un coordinador CLI dedicado, registrado en Agent Suite. Sustituye la ruta por el directorio absoluto del proyecto aprobado.
        python3 -B \(quote(path)) enable --project \(quote(projectID)) --agent \(quote(agentID)) --workspace 'ABSOLUTE_APPROVED_PROJECT_DIRECTORY' --model \(quote(actualModel))
        """
        NSPasteboard.general.clearContents()
        let text = workOnce ? "Revisa la solicitud pendiente y autoriza localmente cada operación antes de ejecutarla.\npython3 -B " + quote(path) + " work-once" : setupText
        NSPasteboard.general.setString(text, forType: .string)
    }
    func qrImage(_ uri: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(uri.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}
