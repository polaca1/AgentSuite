import SwiftUI
import AppKit
import Combine

@main struct AgentSuiteApp: App {
    var body: some Scene {
        WindowGroup("Agent Suite") { SuiteView().frame(minWidth: 950, minHeight: 610) }
            .defaultSize(width: 1170, height: 760)
            .windowStyle(.titleBar)
    }
}
struct SuiteView: View {
    @AppStorage("dataRootPath") private var dataRootPath = ""
    @AppStorage("didSeeWelcome") private var didSeeWelcome = false
    @State private var showWelcome = false
    private var store: AgentStore { AgentStore.configured(dataRootPath) }
    private var dataRoot: URL { store.root.deletingLastPathComponent() }
    private var skillRoot: URL? { Bundle.main.resourceURL?.appendingPathComponent("AgentSuiteSkill", isDirectory: true) }
    @State private var projects: [Project] = []
    @State private var agents: [Agent] = []
    @State private var profiles: [ReviewProfile] = []
    @State private var pendingCounts: [String:Int] = [:]
    @State private var profileQuestions: [ProfileMessage] = []
    @State private var profileTransfers: [ProfileTransfer] = []
    @State private var profileReplies: [String:Message] = [:]
    private var profile: ReviewProfile? { profiles.first { $0.selectionID == agentID } }
    @State private var messages: [Message] = []
    @State private var activities: [Activity] = []
    @State private var deliveries: [Delivery] = []
    @State private var relays: [Relay] = []
    private var visibleMessages: [Message] { store.visibleMessages(messages, deliveries: deliveries, relays: relays) }
    private let globalSelectionID = "agent-suite:global"
    @StateObject private var globalCoordinator = GlobalCoordinatorModel()
    private var globalSelected: Bool { projectID == globalSelectionID }
    @State private var projectID: String?
    @State private var agentID: String?
    @State private var draft = ""
    @State private var error: String?
    @State private var tab = 0
    @State private var updatedAt = Date()
    @State private var showClients = false
    @State private var showAdministration = false
    @StateObject private var remoteAdmin = RemoteAdminModel()
    @State private var routingInFlight = false
    @State private var gatewayResults: [String: Bool] = [:]
    private var gatewayAvailable: Bool { coordinator?.autoRoute == true && gatewayResults[projectID ?? ""] == true }
    private var project: Project? { projects.first { $0.id == projectID } }
    private var agent: Agent? { agents.first { $0.id == agentID } }
    private var coordinator: Agent? { agents.first { $0.id == project?.coordinatorID } }
    private var modelGroups: [ModelGroup] {
        Dictionary(grouping: agents, by: { ModelKey(provider: $0.providerLabel, model: $0.modelLabel) })
            .map { ModelGroup(key: $0.key, agents: $0.value) }
            .sorted {
                let left = $0.agents.contains { $0.id == project?.coordinatorID }
                let right = $1.agents.contains { $0.id == project?.coordinatorID }
                if left != right { return left }
                return $0.key.provider + $0.key.model < $1.key.provider + $1.key.model
            }
    }
    private var activeCount: Int { agents.filter { !$0.stale && $0.status == "working" }.count }
    private let timer = Timer.publish(every: 3, on: .main, in: .common).autoconnect()
    var body: some View {
        NavigationSplitView {
            List(selection: $projectID) {
                Section("General") {
                    Label("Coordinador global", systemImage: "person.crop.circle.badge.checkmark")
                        .tag(globalSelectionID)
                }
                Section("Proyectos") {
                    ForEach(projects) { p in
                        Label(p.name, systemImage: p.id == projectID ? "folder.fill" : "folder")
                            .tag(p.id)
                    }
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Divider()
                    Button {
                        if let coordinator { agentID = coordinator.id; tab = 1 }
                    } label: { Label("Chat del coordinador", systemImage: "bubble.left.and.bubble.right") }
                        .buttonStyle(.borderless).disabled(coordinator == nil)
                    Button { showAdministration = true } label: { Label("Administración", systemImage: "iphone.and.arrow.forward") }
                        .buttonStyle(.borderless)
                    Label("Conexión local", systemImage: "externaldrive.connected.to.line.below").font(.caption).foregroundStyle(.secondary)
                    Button { openSkill() } label: { Label("Guía de integración", systemImage: "book.closed") }
                        .buttonStyle(.borderless)
                    Button { chooseDataRoot() } label: { Label("Elegir carpeta de datos", systemImage: "folder") }
                        .buttonStyle(.borderless)
                    Button { copyDataPath() } label: { Label("Copiar ruta de datos", systemImage: "doc.on.doc") }
                        .buttonStyle(.borderless)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
            .navigationTitle("Agent Suite")
            .navigationSplitViewColumnWidth(min: 190, ideal: 220)
        } content: {
            if globalSelected {
                GlobalCoordinatorOverview(model: globalCoordinator, projects: projects) { projectID = $0 }
                    .navigationSplitViewColumnWidth(min: 300, ideal: 340)
            } else if let project {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(project.name).font(.title2.weight(.semibold))
                            Spacer()
                            Text("\(modelGroups.count) \(modelGroups.count == 1 ? "grupo" : "grupos")").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 12) {
                            Label("\(activeCount) \(activeCount == 1 ? "activo" : "activos")", systemImage: "circle.fill").foregroundStyle(.green)
                            Label("\(agents.count) \(agents.count == 1 ? "registrado" : "registrados")", systemImage: "person.2")
                        }.font(.caption)
                        CoordinatorCard(coordinator: coordinator, project: project, gatewayAvailable: gatewayAvailable) {
                            if let coordinator { agentID = coordinator.id; tab = 1 }
                        }
                        if coordinator != nil {
                            Button {
                                if let coordinator { agentID = coordinator.id; tab = 1 }
                            } label: { Label("Chat del coordinador", systemImage: "bubble.left.and.bubble.right").frame(maxWidth: .infinity) }
                                .buttonStyle(.borderedProminent)
                        }
                    }.padding(16)
                    Divider()
                    List(selection: $agentID) {
                        ForEach(modelGroups) { group in
                            Section {
                                ForEach(group.rows) { row in
                                    AgentRow(agent: row.agent, depth: row.depth, parent: agents.first(where: { $0.id == row.agent.parentAgentID }), pending: pendingCounts[row.agent.id, default: 0])
                                        .tag(row.agent.id)
                                }
                            } header: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Image(systemName: "cpu")
                                        Text(group.key.model).fontWeight(.semibold)
                                        Spacer()
                                        Text("\(group.agents.count)").monospacedDigit()
                                    }
                                    Text(group.key.provider).font(.caption2).foregroundStyle(.secondary)
                                }.textCase(nil)
                            }
                        }
                        if !profiles.isEmpty {
                            Section("Revisores históricos") {
                                ForEach(profiles) { p in
                                    HStack(alignment: .top, spacing: 10) {
                                        Image(systemName: "person.crop.circle.badge.clock").font(.system(size: 20)).foregroundStyle(.secondary)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(p.displayName).font(.headline)
                                            Text(p.specialty).font(.caption).foregroundStyle(.secondary)
                                            Text("Histórico · sin sesión").font(.caption2).foregroundStyle(.secondary)
                                            if let n = pendingCounts[p.selectionID], n > 0 {
                                                Label("\(n) \(n == 1 ? "pregunta" : "preguntas") en cola", systemImage: "bubble.left.fill").font(.caption2).foregroundStyle(.orange)
                                            }
                                        }
                                        Spacer()
                                        if let score = p.score { Text(score.formatted(.number.precision(.fractionLength(0...1))) + "/100").font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                                    }.padding(.vertical, 7).tag(p.selectionID)
                                }
                            }
                        }
                    }.listStyle(.sidebar)
                    .overlay { if agents.isEmpty && profiles.isEmpty { ContentUnavailableView("Sin agentes", systemImage: "person.2", description: Text("El skill aún no ha registrado ningún modelo o agente.")) } }
                }.navigationSplitViewColumnWidth(min: 300, ideal: 340)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    Image(systemName: "folder.badge.plus").font(.system(size: 42, weight: .light)).foregroundStyle(.secondary)
                    Text("Conecta tu primer proyecto").font(.title2.weight(.semibold))
                    Text("Agent Suite muestra el trabajo de los agentes que tú conectas. Empieza por elegir una carpeta local y compartir la guía con tu coordinador.").font(.callout).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 12) {
                        Label("1. Elige la carpeta de datos", systemImage: "folder")
                        Label("2. Comparte el skill con tus agentes", systemImage: "book.closed")
                        Label("3. Registra el coordinador y sus agentes", systemImage: "person.2")
                    }.font(.callout)
                    Button("Elegir carpeta de datos", action: chooseDataRoot).buttonStyle(.borderedProminent)
                    Button("Abrir guía de integración", action: openSkill).buttonStyle(.bordered)
                    Button("Copiar ruta de datos", action: copyDataPath).buttonStyle(.borderless)
                    Text(dataRoot.path).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                    Text("Usa una carpeta privada de tu usuario. No se requieren permisos de accesibilidad ni credenciales. No uses una carpeta compartida o sincronizada.").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).padding(24)
                    .navigationSplitViewColumnWidth(min: 300, ideal: 340)
            }
        } detail: {
            if globalSelected {
                GlobalCoordinatorChat(model: globalCoordinator, root: store.root)
            } else if let profile {
                profilePanel(profile)
            } else if let agent {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(agent.displayName).font(.largeTitle.weight(.semibold))
                            Text("\(agent.kindLabel)\(agent.specialty.map { " · " + $0 } ?? "") · \(agent.providerLabel) · \(agent.modelLabel)").font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        StatusBadge(agent: agent)
                    }.padding(.horizontal,24).padding(.top,22).padding(.bottom,16)
                    if pendingCounts[agent.id, default: 0] > 0 {
                        Button {
                            tab = 1
                        } label: {
                            Label("\(pendingCounts[agent.id, default: 0]) \(pendingCounts[agent.id, default: 0] == 1 ? "pregunta pendiente" : "preguntas pendientes") · prioridad", systemImage: "bubble.left.fill")
                                .font(.callout).foregroundStyle(.orange)
                        }.buttonStyle(.plain).padding(.horizontal, 24).padding(.bottom, 12)
                    }
                    Picker("Vista", selection: $tab) {
                        Text("Actividad").tag(0)
                        Text("Chat").tag(1)
                    }.pickerStyle(.segmented).padding(.horizontal,20).padding(.bottom,12)
                    Divider()
                    if tab == 0 { activityPanel(agent) } else { chatPanel(agent) }
                }
            } else {
                if projects.isEmpty {
                    ContentUnavailableView("Un espacio para tu equipo de IA", systemImage: "person.3.sequence", description: Text("Consulta tareas y avances, y deja preguntas en el buzón. Los modelos cooperativos responden desde su propia sesión; la app no ejecuta modelos ni solicita permisos privilegiados."))
                } else {
                    ContentUnavailableView("Selecciona un agente", systemImage: "person.2.wave.2", description: Text("Consulta su tarea, sus avances y conversa con el agente real cuando esté disponible."))
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button { showAdministration = true } label: { Label("Administración", systemImage: "iphone.and.arrow.forward") }
                    .help("Vincular y administrar iPhone")
            }
            ToolbarItem(placement: .automatic) {
                Button { showClients.toggle() } label: { Label("Clientes", systemImage: "point.3.connected.trianglepath.dotted") }
                    .help("Estado de las conexiones y clientes")
                    .popover(isPresented: $showClients) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Conexiones de agentes").font(.headline)
                            Text("Agent Suite usa un buzón local. La propia app no necesita ventanas de clientes abiertas, pero cada modelo debe estar ejecutándose y consultar su buzón para responder.")
                                .font(.callout).foregroundStyle(.secondary)
                            Divider()
                            ForEach(modelGroups) { group in
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(group.key.model).font(.callout.weight(.medium))
                                        Text(group.key.provider).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(group.agents.filter { !$0.isUnavailable }.count)/\(group.agents.count) disponibles").font(.caption).monospacedDigit()
                                }
                            }
                            if modelGroups.isEmpty { Text("Ningún cliente registrado en este proyecto.").font(.caption).foregroundStyle(.secondary) }
                            Divider()
                            if coordinator?.autoRoute == true {
                                Label(gatewayAvailable ? "Pasarela local operativa" : "Pasarela local pendiente de comprobación", systemImage: gatewayAvailable ? "checkmark.circle.fill" : "clock")
                                    .font(.caption).foregroundStyle(gatewayAvailable ? .green : .secondary)
                            }
                            Text("Adaptadores de modelos en segundo plano: no configurados. La pasarela local, si fue autorizada, mueve mensajes y respuestas reales sin iniciar modelos ni hacer peticiones de red.")
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(18).frame(width: 350)
                    }
            }
            ToolbarItem(placement: .automatic) {
                Button { showWelcome = true } label: { Label("Ayuda", systemImage: "questionmark.circle") }
                    .help("Volver a ver la bienvenida")
            }
            ToolbarItem(placement: .automatic) {
                Button(action: reload) { Label("Actualizar", systemImage: "arrow.clockwise") }.help("Actualizar ahora")
            }
        }
        .onAppear {
            reload(); runGateway()
            if !didSeeWelcome { showWelcome = true }
        }
        .sheet(isPresented: $showWelcome, onDismiss: { didSeeWelcome = true }) {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 12) {
                    Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 42, weight: .light)).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Bienvenido a Agent Suite").font(.title.weight(.semibold))
                        Text("Un lugar para seguir el trabajo de tus agentes.").foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 18) {
                    welcomeStep("1", title: "Elige un espacio privado", detail: "La app utiliza un buzón local. Puedes usar la carpeta predeterminada o elegir otra carpeta privada.", symbol: "folder")
                    welcomeStep("2", title: "Conecta tus agentes reales", detail: "Comparte la guía con el coordinador y sus agentes. Cada uno se registra con su propia identidad y publica su progreso.", symbol: "person.2")
                    welcomeStep("3", title: "Pregunta sin inventar respuestas", detail: "El coordinador entrega las preguntas y devuelve las respuestas auténticas. Las sesiones cerradas quedan pendientes; la app no ejecuta modelos automáticamente.", symbol: "bubble.left.and.bubble.right")
                    welcomeStep("4", title: "Vincula tu iPhone (opcional)", detail: "En Administración, inicia el puente privado y genera un código temporal. No necesitas una cuenta; la conexión requiere HTTPS privado de Tailscale Serve.", symbol: "iphone.and.arrow.forward")
                }
                Text("No se necesitan claves API ni permisos privilegiados para el buzón local. Evita carpetas públicas o compartidas.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Omitir") { didSeeWelcome = true; showWelcome = false }
                    Spacer()
                    Button("Abrir guía") { openSkill() }
                    Button("Empezar") { didSeeWelcome = true; showWelcome = false }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }.padding(28).frame(width: 520)
            .accessibilityLabel("Bienvenida a Agent Suite")
        }
        .onReceive(timer) { _ in reload(); runGateway(); if globalSelected { globalCoordinator.refresh(root: store.root) } }
        .onChange(of: dataRootPath) { _,_ in remoteAdmin.stop(); globalCoordinator.reset(root: store.root); projectID = nil; agentID = nil; gatewayResults = [:]; reload() }
        .onChange(of: projectID) { _,_ in agentID = nil; draft = ""; reload(); if globalSelected { globalCoordinator.refresh(root: store.root) } }
        .onChange(of: agentID) { _,_ in draft = ""; reload() }
        .sheet(isPresented: $showAdministration) { RemoteAdminView(model: remoteAdmin, root: store.root, project: project, coordinator: coordinator) }
        .alert("No se pudo enviar", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("Aceptar") { error = nil } } message: { Text(error ?? "") }
    }
    func welcomeStep(_ number: String, title: String, detail: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 23)).foregroundStyle(.secondary).frame(width: 35)
            VStack(alignment: .leading, spacing: 4) {
                Text(number + ". " + title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
    func chooseDataRoot() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.allowsMultipleSelection = false
        picker.message = "Selecciona una carpeta privada y local para los buzones de Agent Suite."
        picker.prompt = "Elegir"
        if picker.runModal() == .OK, let url = picker.url {
            let path = url.standardizedFileURL.path
            guard url.resolvingSymlinksInPath().path == path, path != "/" else {
                error = "Elige una carpeta real y privada, no un enlace simbólico ni la raíz del sistema."
                return
            }
            dataRootPath = path
        }
    }
    func openSkill() {
        guard let guide = skillRoot?.appendingPathComponent("SKILL.md") else {
            error = "No se encontró la guía local."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([guide])
    }
    func copyDataPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(dataRoot.path, forType: .string)
    }
    func reload() {
        projects = store.projects()
        if projectID != globalSelectionID && !projects.contains(where: {$0.id == projectID}) {
            projectID = projects.first?.id ?? globalSelectionID
        }
        agents = globalSelected ? [] : projectID.map { store.agents($0) } ?? []
        profiles = globalSelected ? [] : projectID.map { store.profiles($0) } ?? []
        if !agents.contains(where: {$0.id == agentID}) && !profiles.contains(where: {$0.selectionID == agentID}) {
            agentID = agents.first?.id ?? profiles.first?.selectionID
        }
        var counts: [String:Int] = [:]
        for a in agents {
            let all = store.messages(a.projectID, a.id)
            let shown = store.visibleMessages(all, deliveries: store.deliveries(a.projectID, a.id), relays: store.relays(a.projectID, a.id))
            let replied = Set(shown.compactMap { $0.author == "agent" ? $0.replyTo : nil })
            counts[a.id] = all.filter { $0.author == "user" && !replied.contains($0.id) }.count
        }
        for p in profiles {
            let qs = store.profileMessages(p), ts = store.profileTransfers(p)
            counts[p.selectionID] = qs.filter { q in
                guard let t = ts.first(where: { $0.id == q.id }) else { return true }
                return store.profileReply(q, transfer: t) == nil
            }.count
        }
        pendingCounts = counts
        if let p = projectID, let a = agent?.id {
            messages = store.messages(p, a); activities = store.activity(p, a); deliveries = store.deliveries(p, a); relays = store.relays(p, a)
        } else { messages = []; activities = []; deliveries = []; relays = [] }
        if let profile {
            profileQuestions = store.profileMessages(profile)
            profileTransfers = store.profileTransfers(profile)
            profileReplies = [:]
            for q in profileQuestions {
                if let t = profileTransfers.first(where: { $0.id == q.id }), let reply = store.profileReply(q, transfer: t) {
                    profileReplies[q.id] = reply
                }
            }
        } else { profileQuestions = []; profileTransfers = []; profileReplies = [:] }
        updatedAt = Date()
    }
    func profilePanel(_ profile: ReviewProfile) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(profile.displayName).font(.largeTitle.weight(.semibold))
                    Text(profile.specialty + " · Perfil histórico").foregroundStyle(.secondary)
                }
                Spacer()
                Label("Sin sesión", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
            }.padding(24)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Contexto de la revisión").font(.headline)
                            Spacer()
                            if let score = profile.score { Text(score.formatted(.number.precision(.fractionLength(0...1))) + "/100").font(.title2.monospacedDigit().weight(.medium)) }
                        }
                        if let version = profile.reviewVersion { Text("Versión revisada: " + version).font(.caption).foregroundStyle(.secondary) }
                        Text(profile.summary).textSelection(.enabled)
                        Text("Evidencia: " + profile.source).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                        if let date = profile.reviewedAt { Text(date).font(.caption2).foregroundStyle(.secondary) }
                    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                    Label("Conversación personal", systemImage: "bubble.left.and.bubble.right").font(.headline)
                    Text("Este perfil conserva una revisión anterior, no una sesión activa. Puedes dejar una pregunta en cola. Solo un revisor real que retome este perfil, con la aprobación del coordinador, podrá responder.").font(.callout).foregroundStyle(.secondary)
                    if let linked = agents.first(where: { $0.profileID == profile.id && !$0.isUnavailable }) {
                        Button { agentID = linked.id; tab = 1 } label: { Label("Abrir sesión actual: " + linked.displayName, systemImage: "arrow.right.circle") }
                    }
                    ForEach(profileQuestions) { q in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Tú").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(q.body).textSelection(.enabled)
                            if let reply = profileReplies[q.id] {
                                Divider()
                                Text("Respuesta de una sesión real").font(.caption.weight(.semibold)).foregroundStyle(.green)
                                Text(reply.body).textSelection(.enabled)
                            } else if let transfer = profileTransfers.first(where: { $0.id == q.id }) {
                                Label("Asignada a " + (agents.first(where: { $0.id == transfer.agentID })?.displayName ?? "sesión registrada") + " · esperando respuesta", systemImage: "clock")
                                    .font(.caption).foregroundStyle(.orange)
                            } else {
                                Label("En cola · espera una sesión real y la asignación del coordinador", systemImage: "clock").font(.caption).foregroundStyle(.orange)
                            }
                        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                    }
                }.padding(.horizontal,24).padding(.bottom,20)
            }
            Divider()
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Dejar una pregunta para este perfil…", text: $draft, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
                Button {
                    do { try store.sendProfile(draft, to: profile); draft = ""; reload() }
                    catch { self.error = "No se pudo guardar la pregunta: " + error.localizedDescription }
                } label: { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Guardar pregunta pendiente")
            }.padding(16)
        }
    }
    func runGateway() {
        guard !routingInFlight else { return }
        let optedIn: [(String,String)] = projects.compactMap { p in
            guard let c = store.agents(p.id).first(where: { $0.id == p.coordinatorID }), c.autoRoute == true,
                  AgentStore.safeID(p.id), AgentStore.safeID(c.id) else { return nil }
            return (p.id, c.id)
        }
        guard let helper = skillRoot?.appendingPathComponent("scripts/agent_suite.py") else { gatewayResults = [:]; return }
        let rootPath = dataRoot.path
        guard !optedIn.isEmpty, helper.resolvingSymlinksInPath().path == helper.standardizedFileURL.path,
              (try? helper.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { gatewayResults = [:]; return }
        routingInFlight = true
        DispatchQueue.global(qos: .utility).async {
            var results: [String: Bool] = [:]
            for (p, c) in optedIn {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                process.arguments = ["-I", helper.path, "--root", rootPath, "route", "--project", p, "--agent", c]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do { try process.run(); process.waitUntilExit(); results[p] = process.terminationStatus == 0 }
                catch { results[p] = false }
            }
            DispatchQueue.main.async {
                routingInFlight = false
                if dataRoot.path == rootPath {
                    gatewayResults = results
                    reload()
                }
            }
        }
    }
    func chatExplanation(_ target: Agent) -> String {
        guard let c = coordinator else { return "Registra el coordinador antes de enviar una pregunta." }
        if c.isUnavailable {
            if gatewayAvailable { return "La pasarela local está operativa. El coordinador IA no tiene señal reciente; los agentes todavía necesitan su sesión real para responder." }
            return "El coordinador no está disponible. Las preguntas quedan en cola hasta que vuelva a consultar su buzón."
        }
        if target.isUnavailable { return "Este agente no está disponible. El coordinador puede reenviar, pero la respuesta requiere que el agente vuelva a trabajar." }
        return c.id == target.id ? "Chat general del coordinador: puedes pedir desarrollo o coordinación. Debe consultar y responder desde su sesión real; no se despierta automáticamente." : "El coordinador entrega la pregunta y devuelve la respuesta del agente real."
    }
    func messageState(_ m: Message, agent: Agent) -> String {
        if visibleMessages.contains(where: { $0.author == "agent" && $0.replyTo == m.id }) { return "Respondido" }
        let c = agents.first(where: { $0.id == m.coordinatorID })
        if deliveries.contains(where: { $0.id == m.id && $0.coordinatorID == m.coordinatorID }) {
            if messages.contains(where: { $0.author == "agent" && $0.replyTo == m.id }) { return c?.isUnavailable != false ? "Respuesta en cola · coordinador no disponible" : "Respuesta pendiente de reenvío" }
            return agent.isUnavailable ? "Enviado · agente no disponible" : "Enviado · esperando respuesta"
        }
        return gatewayAvailable ? "En cola · pasarela local" : c?.isUnavailable != false ? "En cola · coordinador no disponible" : "Pendiente del coordinador"
    }
    func activityPanel(_ agent: Agent) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if agent.stale && !["done","offline","error"].contains(agent.status) {
                    Label("Sin señal reciente. Estos son los últimos datos comunicados.", systemImage: "clock.badge.exclamationmark")
                        .font(.callout).foregroundStyle(.orange).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(agent.status == "done" ? "Última tarea" : "Tarea actual").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(agent.task).font(.title3.weight(.medium)).textSelection(.enabled)
                    Text(agent.detail).font(.body).textSelection(.enabled)
                    if let p = agent.progress, p.isFinite {
                        HStack { ProgressView(value: min(max(p,0),1)).tint(.teal); Text("\(Int(min(max(p,0),1)*100))%").monospacedDigit().foregroundStyle(.secondary) }
                    }
                    Text("Último estado: \(agent.updatedAt.formatted(date: .abbreviated, time: .standard))").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
                Text("Historial de actividad").font(.headline)
                if activities.isEmpty { Text("El agente todavía no ha publicado eventos.").foregroundStyle(.secondary) }
                ForEach(activities) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.teal).padding(.top,6)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.summary).textSelection(.enabled)
                            Text(item.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    Divider()
                }
            }.padding(20)
        }
    }
    func chatPanel(_ agent: Agent) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle")
                    Text("Tú").fontWeight(.medium)
                    Image(systemName: "chevron.right").font(.caption2)
                    Text(coordinator?.displayName ?? "Sin coordinador").fontWeight(.medium)
                    if coordinator?.id != agent.id {
                        Image(systemName: "chevron.right").font(.caption2)
                        Text(agent.displayName).fontWeight(.medium)
                    }
                    Spacer()
                }.font(.caption).foregroundStyle(.secondary)
                Text(chatExplanation(agent)).font(.caption).foregroundStyle(coordinator?.isUnavailable == true || agent.isUnavailable ? .orange : .secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            if !agents.contains(where: { $0.id == project?.coordinatorID }) {
                Label("No hay coordinador registrado; no se pueden enviar preguntas todavía.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).padding(.horizontal, 14).padding(.bottom, 10)
            }
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 15) {
                        if messages.isEmpty {
                            ContentUnavailableView("Empieza una conversación", systemImage: "bubble.left.and.bubble.right", description: Text("Pregunta por su tarea, sus avances o un problema concreto."))
                        }
                        ForEach(visibleMessages) { m in
                            HStack {
                                if m.author == "user" { Spacer(minLength: 50) }
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(m.author == "user" ? "Tú" : agent.displayName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    Text(m.body).textSelection(.enabled)
                                    HStack {
                                        Text(m.createdAt.formatted(date: .omitted, time: .shortened))
                                        if m.author == "user" {
                                            Text(messageState(m, agent: agent))
                                            if let coordID = m.coordinatorID {
                                                Text("Vía " + (agents.first(where: { $0.id == coordID })?.displayName ?? coordID))
                                            }
                                        }
                                    }.font(.caption2).foregroundStyle(.secondary)
                                }.padding(12).background(m.author == "user" ? Color.accentColor.opacity(0.13) : Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
                                if m.author == "agent" { Spacer(minLength: 50) }
                            }.id(m.id)
                        }
                    }.padding(20)
                }.onChange(of: visibleMessages.last?.id) { _, id in if let id { reader.scrollTo(id, anchor: .bottom) } }
                .onAppear { if let id = visibleMessages.last?.id { reader.scrollTo(id, anchor: .bottom) } }
            }
            Divider()
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Mensaje para \(agent.displayName)…", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...5)
                Button {
                    do { try store.send(draft, to: agent); draft = ""; reload() }
                    catch { self.error = "No se pudo guardar el mensaje. Comprueba los permisos del buzón local. \(error.localizedDescription)" }
                } label: { Image(systemName: "arrow.up.circle.fill").font(.title) }.buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !agents.contains(where: { $0.id == project?.coordinatorID }))
                    .help("Enviar pregunta")
            }.padding(15)
        }
    }
}
struct StatusBadge: View {
    let agent: Agent
    private var info: (String,Color) {
        if agent.stale && !["done", "offline", "error"].contains(agent.status) { return ("Sin señal", .secondary) }
        switch agent.status {
        case "working": return ("Trabajando", .green)
        case "waiting": return ("En espera", .orange)
        case "done": return ("Finalizado", .blue)
        case "error": return ("Error", .red)
        case "offline": return ("Desconectado", .secondary)
        default: return ("Desconocido", .secondary)
        }
    }
    var body: some View {
        HStack(spacing: 5) { Circle().fill(info.1).frame(width: 7,height: 7); Text(info.0).font(.caption2.weight(.medium)) }
            .padding(.horizontal,8).padding(.vertical,5).foregroundStyle(info.1)
            .background(info.1.opacity(0.11), in: Capsule())
    }
}

struct ModelKey: Hashable {
    let provider: String, model: String
}
struct ModelGroup: Identifiable {
    let key: ModelKey
    let agents: [Agent]
    var id: ModelKey { key }
    struct Row: Identifiable {
        let agent: Agent
        let depth: Int
        var id: String { agent.id }
    }
    var rows: [Row] {
        let ordered = agents.sorted {
            if ($0.role == "coordinator") != ($1.role == "coordinator") { return $0.role == "coordinator" }
            return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        let ids = Set(ordered.map(\.id))
        var seen = Set<String>(), result: [Row] = []
        func visit(_ a: Agent, depth: Int) {
            guard seen.insert(a.id).inserted else { return }
            result.append(Row(agent: a, depth: min(depth, 4)))
            for child in ordered where child.parentAgentID == a.id { visit(child, depth: depth + 1) }
        }
        for a in ordered where a.parentAgentID == nil || !ids.contains(a.parentAgentID!) { visit(a, depth: 0) }
        for a in ordered { visit(a, depth: 0) }
        return result
    }
}
struct AgentRow: View {
    let agent: Agent
    let depth: Int
    let parent: Agent?
    let pending: Int
    private var symbol: String {
        if agent.role == "coordinator" { return "person.crop.circle.badge.checkmark" }
        if agent.kind == "bot" { return "gearshape.2" }
        if agent.kind == "model" { return "cpu" }
        return "person.crop.circle"
    }
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if depth > 0 { Image(systemName: "arrow.turn.down.right").foregroundStyle(.tertiary).font(.caption) }
            Image(systemName: symbol).font(.system(size: 19, weight: .medium)).foregroundStyle(.secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(agent.displayName).font(.headline).lineLimit(1)
                HStack(spacing: 5) {
                    Text(agent.kindLabel + (agent.specialty.map { " · " + $0 } ?? "")).font(.caption).foregroundStyle(.secondary)
                    StatusBadge(agent: agent)
                }
                if pending > 0 { Label("\(pending) \(pending == 1 ? "pregunta" : "preguntas") pendientes", systemImage: "bubble.left.fill").font(.caption2).foregroundStyle(.orange) }
                if let parent { Text("De \(parent.displayName)").font(.caption2).foregroundStyle(.secondary) }
                Text(agent.task).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if let p = agent.progress, p.isFinite {
                    ProgressView(value: min(max(p,0),1)).controlSize(.small).tint(Color.accentColor)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.leading, CGFloat(depth)*10).padding(.vertical, 7)
    }
}
struct CoordinatorCard: View {
    let coordinator: Agent?
    let project: Project
    let gatewayAvailable: Bool
    let select: () -> Void
    var body: some View {
        Button(action: select) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "person.crop.circle.badge.checkmark").font(.system(size: 26, weight: .light)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Coordinador").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(coordinator?.displayName ?? (project.coordinatorID == nil ? "Sin asignar" : "Registro no disponible")).font(.headline)
                    if let c = coordinator {
                        Text(c.modelLabel).font(.caption).foregroundStyle(.secondary)
                        StatusBadge(agent: c)
                        if c.autoRoute == true {
                            Label(gatewayAvailable ? "Pasarela local operativa" : "Pasarela local pendiente", systemImage: gatewayAvailable ? "checkmark.circle" : "clock")
                                .font(.caption2).foregroundStyle(gatewayAvailable ? .green : .secondary)
                        }
                        Text("Última señal: \(c.updatedAt.formatted(date: .omitted, time: .shortened))").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if coordinator != nil { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
            }.padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary) }
        }.buttonStyle(.plain)
        .disabled(coordinator == nil)
        .accessibilityLabel("Coordinador del proyecto")
    }
}
