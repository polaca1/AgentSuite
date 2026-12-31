import SwiftUI
import AVFoundation
import UIKit

@MainActor final class Workspace: ObservableObject {
    @Published var projects: [Project] = []
    @Published private(set) var endpoint: String? = Vault.load()?.endpoint
    private var generation = UUID()
    @Published var error: String?
    @Published var busy = false
    @Published var connected = false
    var bridge: Bridge? {
        guard let bound = Vault.load(), bound.endpoint == endpoint else { return nil }
        return bound.makeBridge()
    }
    var paired: Bool { endpoint != nil }
    func connect(_ raw: String, code: String) async {
        guard !busy else { return }; busy = true; error = nil; defer { busy = false }
        do {
            let url = try Endpoint.validate(raw)
            let p = try await Bridge(endpoint:url).pair(code:code,deviceName:"iPhone")
            let bound = try BoundCredential.validated(endpoint:url.absoluteString,token:p.token,deviceID:p.deviceID)
            try Vault.replace(bound)
            generation = UUID(); endpoint = bound.endpoint
            await refresh()
        } catch { self.error = error.localizedDescription }
    }
    func refresh() async {
        guard let bridge else { return }
        let approved = generation
        do { let result = try await bridge.snapshot(); guard generation == approved, paired else { return }; projects = result.projects; connected = true; error = nil }
        catch { guard generation == approved else { return }; connected = false; self.error = error.localizedDescription }
    }
    func logout() async {
        guard !busy else { return }; guard let bridge else { self.error = BridgeError.secureStore.localizedDescription; return }; busy = true; defer { busy = false }
        do { try await bridge.logout(); unlink() } catch BridgeError.expired { unlink() } catch { self.error = "No se pudo revocar el dispositivo en el Mac. Prueba de nuevo o elimina el vínculo local y revócalo desde el Mac." }
    }
    func unlink() {
        do { try Vault.clear() } catch { self.error = error.localizedDescription; return }
        generation = UUID(); endpoint = nil
        projects = []; connected = false; error = nil
    }
}
@main struct AgentSuiteMobile: App {
    @StateObject private var workspace = Workspace()
    var body: some Scene { WindowGroup { RootView().environmentObject(workspace) } }
}
struct RootView: View {
    @EnvironmentObject var ws: Workspace
    @Environment(\.scenePhase) var phase
    @State private var showGuide = false
    var body: some View {
        NavigationStack {
            Group {
                if ws.paired {
                    List {
                        Section {
                            HStack {
                                Image(systemName:ws.connected ? "checkmark.shield.fill" : "wifi.exclamationmark").foregroundStyle(ws.connected ? .green : .orange)
                                VStack(alignment:.leading) { Text(ws.connected ? "Mac conectado" : "Conexión no disponible").font(.headline); Text(ws.endpoint ?? "").font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                Button { Task { await ws.refresh() } } label: { Image(systemName:"arrow.clockwise") }.accessibilityLabel("Reconectar")
                            }
                            if let error = ws.error { Text(error).font(.footnote).foregroundStyle(.secondary) }
                        }
                        Section("Proyectos") {
                            if ws.projects.isEmpty { ContentUnavailableView("Sin proyectos",systemImage:"square.stack.3d.up",description:Text("Registra un proyecto en Agent Suite del Mac y actualiza aquí.")) }
                            ForEach(ws.projects) { project in
                                NavigationLink { ProjectView(projectID:project.id) } label: {
                                    VStack(alignment:.leading,spacing:6) {
                                        Label(project.name,systemImage:"folder.fill").font(.headline)
                                        Text("\(project.agents.count) agentes · \(project.profiles.count) perfiles históricos").font(.subheadline).foregroundStyle(.secondary)
                                    }.padding(.vertical,6)
                                }
                            }
                        }
                        Section("Conexión") { Button(role:.destructive) { showUnlink = true } label: { Label("Desvincular este iPhone",systemImage:"link.badge.minus") } }
                    }.refreshable { await ws.refresh() }
                    .task(id:phase) { while !Task.isCancelled && phase == .active { await ws.refresh(); try? await Task.sleep(for:.seconds(5)) } }
                } else { PairView() }
            }
            .navigationTitle("Agent Suite")
            .toolbar { ToolbarItem(placement:.topBarTrailing) { Button { showGuide = true } label: { Image(systemName:"questionmark.circle") }.accessibilityLabel("Ayuda y tutorial") } }
            .sheet(isPresented:$showGuide) { Guide() }
            .confirmationDialog("¿Desvincular este iPhone?",isPresented:$showUnlink,titleVisibility:.visible) {
                Button("Revocar acceso y desvincular",role:.destructive) { Task { await ws.logout() } }
                Button("Solo borrar vínculo local",role:.destructive) { ws.unlink() }
                Button("Cancelar",role:.cancel) {}
            } message: { Text("Revocar acceso invalida el token en el Mac y lo borra del iPhone. Si el Mac está desconectado, puedes borrar el vínculo local y revocar después desde el Mac.") }
        }
    }
    @State private var showUnlink = false
}
struct PairView: View {
    @EnvironmentObject var ws: Workspace
    @State private var endpoint = ""
    @State private var code = ""
    @State private var scan = false
    @State private var cameraError = false
    @State private var scanned = false
    @State private var error: String?
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                Image(systemName:"point.3.connected.trianglepath.dotted").font(.system(size:54)).foregroundStyle(.tint).accessibilityHidden(true)
                Text("Tus agentes,\nsiempre a mano.").font(.largeTitle.bold())
                Text("Consulta proyectos y habla con los agentes reales de tu Mac. Sin cuentas de Agent Suite ni almacenamiento en la nube.").foregroundStyle(.secondary)
                GroupBox("1. Prepara tu Mac") {
                    Text("Activa la pasarela privada de Agent Suite y Tailscale Serve. Conecta el iPhone a la misma red Tailscale autorizada. El Mac mostrará un QR y un código temporal. Vincular este iPhone autoriza el acceso a todos los proyectos registrados, incluidos sus chats.").font(.subheadline).frame(maxWidth:.infinity,alignment:.leading)
                }
                Button { Task {
                    if await AVCaptureDevice.requestAccess(for:.video) { scan = true } else { cameraError = true }
                } } label: { Label("Escanear QR del Mac",systemImage:"qrcode.viewfinder").frame(maxWidth:.infinity) }.buttonStyle(.borderedProminent).controlSize(.large)
                GroupBox("2. O introduce los datos") {
                    VStack(alignment:.leading,spacing:12) {
                        Text("El código por sí solo no encuentra el Mac: introduce también su dirección HTTPS .ts.net.").font(.caption).foregroundStyle(.secondary)
                        TextField("https://mac.red.ts.net",text:$endpoint).keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel("Dirección HTTPS del Mac")
                        Divider()
                        SecureField("Código de 8 dígitos",text:$code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                    }.padding(.vertical,4)
                }
                if scanned { Text("QR leído. Comprueba que la dirección coincide con la que aparece en tu Mac antes de vincular.").font(.footnote).foregroundStyle(.secondary) }
                if let error = error ?? ws.error { Label(error,systemImage:"exclamationmark.triangle").font(.footnote).foregroundStyle(.orange) }
                Button {
                    let submitted = code
                    code = ""; error = nil; scanned = false
                    Task { await ws.connect(endpoint,code:submitted) }
                } label: {
                    HStack { Spacer(); if ws.busy { ProgressView() }; Text("Verificar y vincular").fontWeight(.semibold); Spacer() }
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(ws.busy || !Endpoint.code(code) || (try? Endpoint.validate(endpoint)) == nil)
                Text("El QR solo rellena estos campos. La conexión no empieza hasta que confirmas.").font(.caption).foregroundStyle(.secondary)
            }.padding()
        }
        .sheet(isPresented:$scan) { Scanner { raw in
            scan = false
            do { let (url,value) = try Endpoint.qr(raw); endpoint = url.absoluteString; code = value; scanned = true; error = nil }
            catch { self.error = "QR no válido. Usa el código que genera Agent Suite en el Mac." }
        } }
        .alert("Cámara no disponible",isPresented:$cameraError) { Button("OK",role:.cancel) {} } message: { Text("Permite la cámara desde Ajustes o introduce los datos manualmente.") }
    }
}
struct ProjectView: View {
    @EnvironmentObject var ws: Workspace
    let projectID: String
    @State private var counts: [String:Int] = [:]
    @State private var checkIndex = 0
    @Environment(\.scenePhase) var phase
    var body: some View {
        if let p = ws.projects.first(where:{$0.id == projectID}) {
            List {
                Section {
                    if let id = p.coordinatorID, let a = p.agents.first(where:{$0.id == id}) {
                        NavigationLink { Chat(project:p.id,id:id,title:"Chat del coordinador",profile:false) } label: {
                            VStack(alignment:.leading,spacing:8) {
                                Label("Chat del coordinador",systemImage:"bubble.left.and.bubble.right.fill").font(.headline).foregroundStyle(.tint)
                                Text(a.displayName+" · "+a.statusLabel).font(.subheadline)
                                Text("Envía instrucciones directamente al coordinador registrado.").font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical,8)
                        }
                    } else { Label("Sin coordinador registrado",systemImage:"person.crop.circle.badge.questionmark").foregroundStyle(.secondary) }
                }
                Section {
                    if p.agents.isEmpty { Text("Todavía no hay agentes registrados.").foregroundStyle(.secondary) }
                    ForEach(p.agents.sorted { (counts["a:"+$0.id] ?? 0) > (counts["a:"+$1.id] ?? 0) }) { a in
                        NavigationLink { Chat(project:p.id,id:a.id,title:a.displayName,profile:false) } label: { AgentRow(agent:a,count:counts["a:"+a.id]) }
                    }
                } header: { Text("Trabajo en curso") } footer: { Text("Las preguntas pendientes se priorizan según las comprobaciones periódicas; los recuentos pueden tardar en actualizarse.") }
                Section("Revisores históricos") {
                    if p.profiles.isEmpty { Text("No hay perfiles históricos.").foregroundStyle(.secondary) }
                    ForEach(p.profiles.sorted { (counts["p:"+$0.id] ?? 0) > (counts["p:"+$1.id] ?? 0) }) { profile in
                        NavigationLink { Chat(project:p.id,id:profile.id,title:profile.displayName,profile:true) } label: {
                            VStack(alignment:.leading,spacing:5) {
                                Label(profile.displayName,systemImage:"clock.arrow.circlepath").font(.headline)
                                Text("Histórico · "+(profile.specialty ?? "Especialidad no declarada")).font(.caption).foregroundStyle(.secondary)
                                if let score = profile.score { Text("Puntuación histórica: \(score.formatted())").font(.subheadline) }
                                if let summary = profile.summary { Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(4) }
                                if let n = counts["p:"+profile.id],n > 0 { Label("\(n) pendientes",systemImage:"tray.full").foregroundStyle(.orange).font(.caption.bold()) }
                            }.padding(.vertical,5)
                        }
                    }
                }
            }.navigationTitle(p.name).task(id:phase) {
                while !Task.isCancelled && phase == .active {
                    await ws.refresh()
                    if let current = ws.projects.first(where: { $0.id == projectID }) { await checkPending(current) }
                    try? await Task.sleep(for:.seconds(12))
                }
            }
        } else { ContentUnavailableView("Proyecto no disponible",systemImage:"folder.badge.questionmark") }
    }
    func checkPending(_ p:Project) async {
        guard let bridge = ws.bridge, ws.connected else { return }
        let targets = p.agents.map { ($0.id,false) } + p.profiles.map { ($0.id,true) }
        guard !targets.isEmpty else { return }
        // Bounded polling: rotate across the project rather than fan out.
        for _ in 0..<min(8,targets.count) {
            if Task.isCancelled { return }; let (id,profile) = targets[checkIndex % targets.count]; checkIndex += 1
            if let result = try? await bridge.messages(project:p.id,id:id,profile:profile) { counts[(profile ? "p:" : "a:")+id] = result.messages.filter { $0.isUser && $0.status != "answered" }.count }
        }
    }
}
struct AgentRow: View {
    let agent: Agent
    let count: Int?
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(agent.displayName).font(.headline)
                Spacer()
                if let n = count,n > 0 { Label("\(n) pendientes",systemImage:"tray.full").foregroundStyle(.orange).font(.caption.bold()) }
            }
            Text([agent.provider,agent.model,agent.specialty].compactMap{$0}.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
            Text(agent.statusLabel).font(.caption.bold()).foregroundStyle(agent.stale ? .secondary : .primary)
            Text(agent.task).font(.subheadline)
            if let d = agent.detail,!d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            if let p = agent.progress,p.isFinite,(0...1).contains(p) { ProgressView(value:p) { Text("Progreso \(Int(p*100)) %").font(.caption) } }
        }.padding(.vertical,6)
    }
}
struct Chat: View {
    @EnvironmentObject var ws: Workspace
    @Environment(\.scenePhase) var phase
    let project: String; let id: String; let title: String; let profile: Bool
    @State private var messages: [Message] = []
    @State private var bodyText = ""
    @State private var error: String?
    @State private var sending = false
    @State private var sendUncertain = false
    var body: some View {
        VStack(spacing:0) {
            if profile { Text("Perfil histórico. El coordinador debe asignar una sesión real; no se inicia ninguna IA automáticamente.").font(.footnote).foregroundStyle(.secondary).padding() }
            if let error { Label(error,systemImage:"wifi.exclamationmark").font(.footnote).foregroundStyle(.orange).padding() }
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:12) {
                        if messages.isEmpty { ContentUnavailableView("Sin mensajes",systemImage:"bubble.left.and.bubble.right",description:Text("Escribe una pregunta o una instrucción. La respuesta llegará solo cuando el agente real responda y se reenvíe.")) }
                        ForEach(messages.filter{$0.isUser || $0.status == "answered"}) { m in
                            VStack(alignment:m.isUser ? .trailing : .leading,spacing:5) {
                                Text(m.body).padding(12).background(m.isUser ? Color.accentColor.opacity(0.13) : Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:16))
                                Text(m.label).font(.caption2).foregroundStyle(.secondary)
                            }.frame(maxWidth:.infinity,alignment:m.isUser ? .trailing : .leading).id(m.id)
                        }
                    }.padding()
                }.onChange(of:messages.last?.id) { _, last in if let last { reader.scrollTo(last,anchor:.bottom) } }
            }
            Divider()
            HStack(alignment:.bottom) {
                TextField("Mensaje o instrucción",text:$bodyText,axis:.vertical).lineLimit(1...5).textFieldStyle(.roundedBorder)
                Button { Task { await send() } } label: { Image(systemName:"arrow.up.circle.fill").font(.system(size:32)) }.accessibilityLabel("Enviar mensaje").disabled(sending || sendUncertain || bodyText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || bodyText.utf8.count > 8000)
            }.padding()
            if sendUncertain { Button("Comprobar el chat antes de reenviar") { Task { await load(); if error == nil { sendUncertain = false } } }.font(.footnote).padding(.bottom) }
        }.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .task(id:phase) { while !Task.isCancelled && phase == .active { if !sending { await load() }; try? await Task.sleep(for:.seconds(4)) } }
    }
    func load() async {
        guard let bridge = ws.bridge else { return }
        do { let result = try await bridge.messages(project:project,id:id,profile:profile); messages = result.messages; error = nil }
        catch { self.error = error.localizedDescription }
    }
    func send() async {
        guard let bridge = ws.bridge else { return }
        sending = true; defer { sending = false }
        do { let receipt = try await bridge.post(project:project,id:id,profile:profile,body:bodyText); if !messages.contains(where:{$0.id == receipt.message.id}) { messages.append(receipt.message) }; bodyText = ""; await load() }
        catch { self.error = "No se confirmó el envío. Comprueba si el mensaje aparece antes de reenviarlo."; sendUncertain = true }
    }
}
struct Guide: View {
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("Primeros pasos") {
                    Label("Conecta el Mac y el iPhone a una red Tailscale autorizada.",systemImage:"1.circle")
                    Label("Abre Agent Suite en el Mac, habilita la pasarela y genera un código temporal.",systemImage:"2.circle")
                    Label("Escanea el QR o escribe la URL HTTPS y los ocho dígitos. Verifica la dirección y vincula.",systemImage:"3.circle")
                    Label("Abre un proyecto y entra en Chat del coordinador para enviar tu primera instrucción.",systemImage:"4.circle")
                }
                Section("Práctica: interpretar el estado") {
                    Text("Ejemplo ilustrativo · no conectado a un agente real").font(.caption.bold()).foregroundStyle(.secondary)
                    ForEach(["Pendiente del coordinador","Asignado a una sesión real (perfil histórico)","Entregado al agente","Respuesta pendiente de relé","Respondido"],id:\.self) { Label($0,systemImage:"circle") }
                    Text("Un agente sin señal no se despierta automáticamente. Los perfiles históricos conservan revisiones anteriores, no representan sesiones activas.").font(.footnote)
                }
                Section("Privacidad") {
                    Text("El iPhone usa HTTPS hacia el Mac autorizado. Guarda el token, el identificador de dispositivo y la dirección autorizada juntos en un único registro del llavero; no guarda códigos ni historiales de chat. El dispositivo vinculado puede consultar todos los proyectos registrados y sus chats. El Mac almacena los mensajes. Para retirar el acceso, revoca el dispositivo en el Mac y desvincúlalo aquí.")
                }
            }.navigationTitle("Ayuda y tutorial").toolbar { ToolbarItem(placement:.confirmationAction) { Button("Cerrar") { dismiss() } } }
        }
    }
}
struct Scanner: UIViewControllerRepresentable {
    let onCode: (String)->Void
    func makeUIViewController(context:Context) -> QRController { QRController(onCode:onCode) }
    func updateUIViewController(_ controller:QRController,context:Context) {}
}
final class QRController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let capture = AVCaptureSession()
    private let onCode: (String)->Void
    private var preview: AVCaptureVideoPreviewLayer?
    private var used = false
    init(onCode:@escaping(String)->Void) { self.onCode = onCode; super.init(nibName:nil,bundle:nil) }
    required init?(coder:NSCoder) { nil }
    override func viewDidLoad() {
        super.viewDidLoad(); view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for:.video),let input = try? AVCaptureDeviceInput(device:device),capture.canAddInput(input) else { onCode(""); return }
        capture.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard capture.canAddOutput(output) else { onCode(""); return }
        capture.addOutput(output); output.setMetadataObjectsDelegate(self,queue:.main); output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session:capture); layer.videoGravity = .resizeAspectFill; view.layer.addSublayer(layer); preview = layer
        let session = capture; DispatchQueue.global(qos:.userInitiated).async { session.startRunning() }
    }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview?.frame = view.bounds }
    override func viewWillDisappear(_ animated:Bool) { super.viewWillDisappear(animated); let session = capture; DispatchQueue.global(qos:.userInitiated).async { session.stopRunning() } }
    func metadataOutput(_ output:AVCaptureMetadataOutput,didOutput metadataObjects:[AVMetadataObject],from connection:AVCaptureConnection) {
        guard !used, let code = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }; used = true; onCode(code)
    }
}
