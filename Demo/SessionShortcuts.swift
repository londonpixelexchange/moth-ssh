import SwiftUI
import Network
import AppIntents

struct SavedServer: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "SSH host"
    static var defaultQuery = ServerQuery()
    let id: UUID
    let title: String
    let detail: String
    init(_ host:Host) {
        id = host.id
        title = host.address.title
        detail = host.shortcutDetail
    }
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title:"\(title)",subtitle:"\(detail)")
    }
}

struct ServerQuery: EntityStringQuery {
    func suggestedEntities() async throws -> [SavedServer] {
        Library().hosts.map(SavedServer.init)
    }
    func entities(for identifiers:[UUID]) async throws -> [SavedServer] {
        Library().profiles(for:identifiers).map(SavedServer.init)
    }
    func entities(matching string:String) async throws -> [SavedServer] {
        let search = ServerSearch(string)
        return Library().hosts.filter(search.matches).map(SavedServer.init)
    }
}

@MainActor final class ShortcutRoute: ObservableObject {
    // A single intent must never fan out to multiple iPad windows. During
    // cold launch, hold one navigation request until a scene becomes active.
    private static let routes = NSHashTable<ShortcutRoute>.weakObjects()
    private static var pending:(Request,ContinuousClock.Instant)?
    weak var window:UIWindow? {
        didSet {
            guard window != nil else { Self.routes.remove(self); return }
            Self.routes.add(self)
            Task { @MainActor [weak self] in self?.activate() }
        }
    }
    static var active:ShortcutRoute? {
        let visible = routes.allObjects.filter { $0.window?.windowScene?.activationState == .foregroundActive }
        let keyed = visible.filter { $0.window?.isKeyWindow == true }
        return keyed.count == 1 ? keyed.first : (visible.count == 1 ? visible.first : nil)
    }
    static func open(_ request:Request) throws {
        pending = nil
        if let target = active { target.request = request }
        else if routes.allObjects.contains(where:{ $0.window?.windowScene?.activationState == .foregroundActive }) {
            throw URLError(.cannotLoadFromNetwork)
        } else {
            pending = (request,ContinuousClock.now.advanced(by:.seconds(15)))
        }
    }
    func activate() {
        guard let (next,expiry) = Self.pending, Self.active === self, tabs != nil else { return }
        Self.pending = nil
        if ContinuousClock.now < expiry { request = next }
    }
    @Published var request: Request?
    @Published var confirmation:CommandApproval?
    @Published var macro:MacroRequest?
    weak var boards:Boards?
    weak var sessions:SessionDirectory?
    weak var tabs:Tabs?

    private func answer<Value:Sendable>(_ responses:AsyncStream<Value>,
        _ reply:AsyncStream<Value>.Continuation) async throws -> Value {
        let timer = Task {
            try await Task.sleep(for:.seconds(60))
            reply.finish()
        }
        defer { timer.cancel(); reply.finish() }
        var reader = responses.makeAsyncIterator()
        guard let value = await reader.next() else { throw CancellationError() }
        try Task.checkCancellation()
        guard Self.active === self, UIApplication.shared.applicationState == .active else {
            throw CancellationError()
        }
        return value
    }

    func runMacro(_ key:String) async throws {
        guard macro == nil, confirmation == nil, let tabs, let sessions, let boards,
              let wire = sessions.wire(tabs.selected), wire.visible, wire.readyForInput,
              let address = tabs.items.first(where:{ $0.id == tabs.selected })?.destination,
              SessionText.canConfirm(address.target.title),
              let original = SavedMacro.lookup(key,in:boards.items) else { throw URLError(.notConnectedToInternet) }
        let (responses,reply) = AsyncStream<KeyMacro>.makeStream(bufferingPolicy:.bufferingOldest(1))
        let proposal = MacroRequest(macro:original,tab:tabs.selected,generation:wire.generation,
            endpoint:address.target.title,reply:reply)
        sessions.broadcast = nil
        macro = proposal
        defer { if macro?.id == proposal.id { macro = nil } }
        let expanded = try await answer(responses,reply)
        guard tabs.selected == proposal.tab, sessions.broadcast == nil,
              sessions.wire(proposal.tab) === wire, wire.generation == proposal.generation,
              wire.visible, wire.readyForInput, !expanded.bytes.isEmpty,
              SavedMacro.lookup(key,in:boards.items) == original else { throw URLError(.networkConnectionLost) }
        wire.write(expanded.bytes)
        guard wire.readyForInput else { throw URLError(.networkConnectionLost) }
    }

    func approve(host:UUID,text:String,transfer:CommandApproval.Transfer?=nil) async throws -> Wire {
        guard CommandApproval.valid(text) else { throw URLError(.badURL) }
        guard confirmation == nil, macro == nil, let sessions, let tabs,
              let profile = Library().profiles(for:[host]).first, profile.address.mode == .ssh,
              SessionText.canConfirm(profile.address.target.title),
              let tab = tabs.connectionTab(for:profile),
              let wire = sessions.wire(tab.id), wire.readyForInput else {
            throw URLError(.notConnectedToInternet)
        }
        let address = profile.address
        let generation = wire.generation
        let (responses,reply) = AsyncStream<Bool>.makeStream(bufferingPolicy:.bufferingOldest(1))
        let approval = CommandApproval(endpoint:address.target.title,
                                       text:text,reply:reply,transfer:transfer)
        sessions.broadcast = nil
        confirmation = approval
        defer { if confirmation?.id == approval.id { confirmation = nil } }
        guard try await answer(responses,reply), wire.generation == generation,
              sessions.wire(tab.id) === wire, wire.readyForInput,
              tabs.record(tab.id)?.hostID == host,
              let current = Library().profiles(for:[host]).first, current.address.sameConnection(address)
        else { throw URLError(.networkConnectionLost) }
        return wire
    }

    func execute(host:UUID,text:String) async throws -> String {
        let wire=try await approve(host:host,text:text)
        let result = try await wire.execute(text)
        return String(decoding:try JSONEncoder().encode(result),as:UTF8.self)
    }

    func cancelConfirmation() {
        macro?.reply.finish()
        macro = nil
        confirmation?.reply.finish()
        confirmation = nil
    }

    struct Request: Equatable {
        let id = UUID()
        let host: UUID?
        var workspace:UUID? = nil
    }
}

struct OpenServerIntent: AppIntent {
    static var title: LocalizedStringResource = "Open SSH Host"
    static var openAppWhenRun = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title:"Host") var host: SavedServer
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$host)") }
    @MainActor func perform() async throws -> some IntentResult {
        try ShortcutRoute.open(.init(host:host.id))
        return .result()
    }
}

struct QuickConnectIntent: AppIntent {
    static var title: LocalizedStringResource = "New SSH Connection"
    static var openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        try ShortcutRoute.open(.init(host:nil))
        return .result()
    }
}

struct MothShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent:OpenServerIntent(),phrases:["Open a host in \(.applicationName)"],shortTitle:"Open SSH Host",systemImageName:"server.rack")
        AppShortcut(intent:QuickConnectIntent(),phrases:["New connection in \(.applicationName)"],shortTitle:"New SSH Connection",systemImageName:"terminal")
    }
}

private struct WorkspaceEditor:View {
    @ObservedObject var store:WorkspaceStore
    let hosts:[Host]
    @State var draft:WorkspaceDraft
    @Environment(\.dismiss) private var dismiss
    let names:[UUID:String]
    private var ready:Bool {
        guard let layout=draft.layout,layout != draft.original,store.canEdit(layout) else {return false}
        let saved=names
        return layout.hosts.allSatisfy {saved[$0] != nil}
    }
    private func panePicker(_ pair:Tabs.Pair,onRight:Bool)->some View {
        Picker(selection:Binding(get:{
            let current=draft.pair ?? pair
            return onRight ? current.right : current.left
        },set:{draft.place($0,onRight:onRight)})) {
            ForEach(draft.slots) { slot in Text(verbatim:label(slot)).tag(slot.id) }
        } label:{
            Label {
                HStack { Text("Layout"); Text(verbatim:onRight ? "2" : "1") }
            } icon:{
                Image(systemName:pair.vertical ? (onRight ? "rectangle.bottomhalf.filled" : "rectangle.tophalf.filled") :
                      (onRight ? "rectangle.righthalf.filled" : "rectangle.lefthalf.filled"))
            }
        }
    }

    private func label(_ slot:WorkspaceDraft.Slot)->String {
        let index=draft.slots.firstIndex { $0.id==slot.id } ?? 0
        return "\(index+1) · "+(names[slot.host] ?? String(localized:"Saved host unavailable."))
    }
    var body:some View {
        NavigationStack {
            Form {
                Section("Workspace") { TextField("Name",text:$draft.name) }
                Section {
                    ForEach($draft.slots) { $slot in
                        Picker(selection:$slot.host) {
                            if names[slot.host]==nil { Text("Saved host unavailable.").tag(slot.host) }
                            ForEach(hosts) { host in
                                Text(verbatim:host.address.title+" · "+host.address.target.title).tag(host.id)
                            }
                        } label:{
                            Image(systemName:slot.id==draft.focus ? "rectangle.fill" : "rectangle")
                                .accessibilityLabel(Text("Server"))
                        }
                    }
                    .onMove { draft.slots.move(fromOffsets:$0,toOffset:$1) }
                    .onDelete { indices in
                        for id in indices.map({draft.slots[$0].id}) { draft.remove(id) }
                    }
                    Menu {
                        ForEach(hosts) { host in
                            Button { draft.slots.append(.init(host:host.id)) } label:{
                                Text(verbatim:host.address.title+" · "+host.address.target.title)
                            }
                        }
                    } label:{ Label("Add server",systemImage:"plus") }
                        .disabled(draft.slots.count>=6 || hosts.isEmpty)
                } header: {
                    HStack {
                        Text("Open tabs")
                        Spacer()
                        #if os(iOS)
                        EditButton().textCase(nil)
                        #endif
                    }
                }
                Section("Layout") {
                    Picker("Default",selection:Binding(get:{draft.focus},set:{draft.select($0)})) {
                        ForEach(draft.slots) { slot in Text(verbatim:label(slot)).tag(slot.id) }
                    }
                    if draft.slots.count>1 {
                        Toggle("Split on wide screens",isOn:Binding(get:{draft.pair != nil},set:{draft.setSplit($0)}))
                    }
                    if let pair=draft.pair {
                        Toggle("Stack vertically",isOn:Binding(get:{draft.pair?.vertical == true},set:{draft.setStacked($0)}))
                        panePicker(pair,onRight:false)
                        panePicker(pair,onRight:true)
                        HStack {
                            Button { draft.place(pair.left,onRight:true) } label:{ Image(systemName:pair.vertical ? "arrow.up.arrow.down" : "arrow.left.arrow.right") }
                                .buttonStyle(.bordered).accessibilityLabel(Text("Move"))
                            Slider(value:Binding(get:{draft.pair?.share ?? 0.5},set:{draft.resize($0)}),in:0.15...0.85,step:0.05)
                                .accessibilityLabel(pair.vertical ? Text("Height") : Text("Width"))
                            Text(pair.share ?? 0.5,format:.percent.precision(.fractionLength(0))).monospacedDigit()
                        }
                    }
                }
            }
            .navigationTitle("Edit").navigationBarTitleDisplayMode(.inline)
            .alert("Could not update restored tabs",isPresented:$store.failed) { Button("OK") {} }
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Save") { store.update(draft);if !store.failed {dismiss()} }.disabled(!ready)
                }
            }
        }
    }
}

struct LayoutManager:View {
    @State private var editing:SavedWorkspace?
    @Environment(\.supportsMultipleWindows) private var multiple
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var store:WorkspaceStore
    @ObservedObject var tabs:Tabs
    let hosts:[Host]
    let open:(SavedWorkspace)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body:some View {
        NavigationStack {
            List {
                Section("Save") {
                    TextField("Name",text:$name)
                    let layout = tabs.layout(named:name)
                    Button("Save") {
                        if let layout { store.save(layout); if !store.failed { name = "" } }
                    }.disabled(layout.map { store.canSave($0) && $0.hosts.allSatisfy(names.keys.contains) } != true)
                    if tabs.layout(named:"-")?.hosts.allSatisfy(names.keys.contains) != true {
                        Label("Saved host unavailable.",systemImage:"info.circle").foregroundStyle(.secondary)
                    }
                }
                Section("Open Workspace") {
                    ForEach(store.items) { item in
                        Button { open(item) } label: {
                            VStack(alignment:.leading) {
                                Label(item.name,systemImage:item.panes.isEmpty ? "square.stack" : "rectangle.split.2x1")
                                Text(verbatim:item.hosts.map { names[$0] ?? String(localized:"Saved host unavailable.") }
                                    .joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .contextMenu {
                            Button("Edit",systemImage:"pencil") { editing=item }
                            if multiple {
                                Button("New window",systemImage:"macwindow.badge.plus") {
                                    openWindow(id:"saved-terminal",value:item.id)
                                }
                            }
                        }
                        .swipeActions(edge:.leading) {
                            Button("Edit",systemImage:"pencil") { editing=item }
                        }
                        .swipeActions {
                            Button("Delete",role:.destructive) { store.remove(item.id) }
                        }
                    }
                }
            }
            .navigationTitle("Workspace")
            .sheet(item:$editing) { layout in
                WorkspaceEditor(store:store,hosts:hosts,draft:WorkspaceDraft(layout),names:names)
            }
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("Could not update restored tabs",isPresented:Binding(
                get:{ editing==nil && store.failed },set:{ if !$0 && editing==nil {store.failed=false} })) { Button("OK") {} }
        }
    }
    private var names:[UUID:String] { Dictionary(hosts.map { ($0.id,$0.address.title) },uniquingKeysWith:{ a,_ in a }) }
}

struct WorkspaceEntity:AppEntity {
    static var typeDisplayRepresentation:TypeDisplayRepresentation = "Workspace"
    static var defaultQuery = LayoutQuery()
    let id:UUID
    let name:String
    var displayRepresentation:DisplayRepresentation { DisplayRepresentation(title:"\(name)") }
}

struct LayoutQuery:EntityQuery {
    func suggestedEntities() async throws -> [WorkspaceEntity] {
        WorkspaceStore().items.map { WorkspaceEntity(id:$0.id,name:$0.name) }
    }
    func entities(for identifiers:[UUID]) async throws -> [WorkspaceEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }
}

struct OpenWorkspaceIntent:AppIntent {
    static var title:LocalizedStringResource = "Open Workspace"
    static var openAppWhenRun = true
    static var authenticationPolicy:IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title:"Workspace") var workspace:WorkspaceEntity
    @MainActor func perform() async throws -> some IntentResult {
        try ShortcutRoute.open(.init(host:nil,workspace:workspace.id))
        return .result()
    }
}

struct MacroRequest:Identifiable {
    let id = UUID()
    let macro:KeyMacro
    let tab:UUID
    let generation:UUID
    let endpoint:String
    let reply:AsyncStream<KeyMacro>.Continuation
}

struct SavedMacro:AppEntity {
    static var typeDisplayRepresentation:TypeDisplayRepresentation = "Keyboard macro"
    static var defaultQuery = MacroQuery()
    let id:String
    let name:String
    let board:String
    var displayRepresentation:DisplayRepresentation { DisplayRepresentation(title:"\(name)",subtitle:"\(board)") }

    // Never export command bodies to the Shortcuts catalogue.
    static func lookup(_ key:String,in boards:[Board]) -> KeyMacro? {
        let matches = boards.flatMap { board in
            (board.macros ?? []).filter { board.id.uuidString + "/" + $0.id.uuidString == key }
        }
        guard matches.count == 1, let macro = matches.first, macro.valid,
              !macro.text.unicodeScalars.contains(where:{ $0.properties.isBidiControl }) else { return nil }
        return macro
    }
}

struct MacroQuery:EntityQuery {
    func suggestedEntities() async throws -> [SavedMacro] {
        let items = Boards.savedBoards()
        return items.flatMap { board in
            (board.macros ?? []).compactMap { macro -> SavedMacro? in
                let key = board.id.uuidString + "/" + macro.id.uuidString
                guard SavedMacro.lookup(key,in:items) != nil else { return nil }
                return SavedMacro(id:key,name:macro.name,board:board.name)
            }
        }
    }
    func entities(for identifiers:[String]) async throws -> [SavedMacro] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }
}

struct RunSavedMacroIntent:AppIntent {
    static var title:LocalizedStringResource = "Run Saved Macro"
    static var openAppWhenRun = true
    static var authenticationPolicy:IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title:"Keyboard macro") var macro:SavedMacro
    @MainActor func perform() async throws -> some IntentResult {
        guard let route = ShortcutRoute.active else { throw URLError(.notConnectedToInternet) }
        try await route.runMacro(macro.id)
        return .result()
    }
}

// Probe only the saved TCP endpoint. Never authenticate, send user data or
// resolve a jump-only destination directly on the local network.
struct ServerStatusIntent:AppIntent {
    static var title:LocalizedStringResource = "Get Server Status"
    static var authenticationPolicy:IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title:"Host") var host:SavedServer
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard let address = Library().profiles(for:[host.id]).first?.address else { throw URLError(.badURL) }
        return .result(value:try await Self.probe(address))
    }

    static func probe(_ address:Destination) async throws -> Bool {
        guard address.routeValid, address.hops.isEmpty, let port = UInt16(address.port),
              let endpoint = NWEndpoint.Port(rawValue:port) else { throw URLError(.badURL) }
        let connection = NWConnection(host:NWEndpoint.Host(address.target.connectionHost),port:endpoint,using:.tcp)
        let (states,stream) = AsyncStream<Bool>.makeStream(bufferingPolicy:.bufferingOldest(1))
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: stream.yield(true); stream.finish()
            case .failed, .cancelled: stream.finish()
            default: break
            }
        }
        let timeout = Task {
            try await Task.sleep(for:.seconds(5))
            stream.finish()
        }
        defer { timeout.cancel(); connection.cancel(); stream.finish() }
        try Task.checkCancellation()
        connection.start(queue:.global(qos:.utility))
        var reader = states.makeAsyncIterator()
        let reachable = await reader.next() ?? false
        try Task.checkCancellation()
        return reachable
    }
}

struct CommandApproval:Identifiable {
    let id = UUID()
    let endpoint:String
    let text:String
    let reply:AsyncStream<Bool>.Continuation

    enum Transfer {
        case upload(String)
        case download
    }
    var transfer:Transfer?=nil
    static func valid(_ text:String) -> Bool {
        text.utf8.count <= 4096 && !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
        !text.unicodeScalars.contains { $0.properties.isBidiControl ||
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
    }
}

struct CommandPreview:View {
    let approval:CommandApproval
    @Environment(\.dismiss) private var dismiss

    var body:some View {
        NavigationStack {
            List {
                Section("Host") { Text(verbatim:approval.endpoint) }
                switch approval.transfer {
                case .upload(let filename):
                    Section("Upload") { Text(verbatim:filename) }
                    Section("Remote path") { Text(verbatim:approval.text) }
                case .download:
                    Section("Download") { Text(verbatim:approval.text) }
                case nil:
                    Section("Command") { Text(verbatim:approval.text) }
                }
            }
            .font(.body.monospaced())
            .environment(\.layoutDirection,.leftToRight)
            .navigationTitle(Text(verbatim:approval.transfer == nil ? String(localized:"Run SSH Command") : String(localized:"Transfer File")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Send") { approval.reply.yield(true); approval.reply.finish(); dismiss() }
                }
            }
        }.onDisappear { approval.reply.finish() }
    }
}

struct RunSSHCommandIntent:AppIntent {
    static var title:LocalizedStringResource = "Run SSH Command"
    static var openAppWhenRun = true
    static var authenticationPolicy:IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title:"Host") var host:SavedServer
    @Parameter(title:"Command") var command:String

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let route = ShortcutRoute.active else { throw URLError(.notConnectedToInternet) }
        let json = try await route.execute(host:host.id,text:command)
        return .result(value:json)
    }
}
