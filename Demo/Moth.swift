import SwiftUI
import Network
import UserNotifications
import CoreLocation
import SwiftTerm
import MothSSH
import UniformTypeIdentifiers


@main struct Moth: App {
    @StateObject private var library = Library()
    @StateObject private var boards = Boards()
    @Environment(\.scenePhase) private var scenePhase
    init() { TerminalFonts.prepare(); UNUserNotificationCenter.current().delegate = NoticePresenter.shared }
    var body: some Scene {
        WindowGroup { Workspace().environmentObject(library).environmentObject(boards) }
            .onChange(of:scenePhase, initial:true) { _, phase in
                if phase == .active { BellService.shared.clearBadge() }
            }
    }
}

struct Client: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject var boards: Boards
    @State private var editor = false
    @State private var sessionPanel = false
    @State private var customTitle = ""
    @State private var followTitle = true
    private var resolvedTitle:String? {
        if !customTitle.isEmpty { return customTitle }
        if followTitle && !wire.shellTitle.isEmpty { return wire.shellTitle }
        return nil
    }
    private var header:String {
        let name = resolvedTitle ?? destination.title
        return wire.program.isEmpty ? name : name + " · " + wire.program
    }
    @State private var exampleBadge = ServerBadge(type: "Desktop")
    @State private var cursorPreview = false
    @State private var iconPreview = false
    @State private var fontPreview = false
    @State private var configPreview = false
    let startingHost: Host?
    let tab: UUID
    let current: Bool
    let systemDark: Bool
    let backToServers: (UUID,Bool) -> Void
    let closeTab: () -> Void
    @AppStorage("session.keepEnded") private var keepEnded = false
    @EnvironmentObject var tabs: Tabs
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject var library: Library
    @AppStorage("appearance.palette") private var selected = "moth-dark"
    @AppStorage("appearance.size") private var size = 14
    @AppStorage("appearance.cursor") private var cursor = Cursor.block
    @AppStorage("appearance.blink") private var blink = true
    @AppStorage("terminal.defaultPolicy") private var defaultPolicy = 0
    @State private var customTheme = ""
    @State private var hostID: UUID?
    // A restored, unsaved tab loses its archive entry on failed login.
    // Keep its provenance until the user changes the target.
    @State private var restoredDraft = false
    private var inheritedLogin: Bool { restoredDraft || hostID != nil || tabs.record(tab) != nil }
    @State private var boardID: UUID?
    private func availableBoard(_ id:UUID?) -> UUID? {
        boards.items.first { $0.id == id }?.id
    }
    private var currentBoard: Board { boards.profile(for:boardID) }
    @State private var saving: Host?
    private enum Credential: Hashable { case target, hop(UUID) }
    @FocusState private var credential: Credential?
    @State private var locations = false
    @State private var installingKey = false
    @State private var appearance = false
    @State private var searching = false
    private var palette: Palette {
        Palette.named(customTheme.isEmpty ? selected : customTheme, dark: systemDark)
    }
    private var sheetStyle: ColorScheme { palette.light ? .light : .dark }
    private var valid: Bool {
        fileJob == nil && destination.routeValid
    }
    func select(_ host: Host?) {
        tabs.forget(tab)
        jumpSecrets = JumpSecrets()
        input.replaceKey()
        problem = ""
        destination = host?.address ?? Destination(policy: defaultPolicy)
        restoredDraft = false
        hostID = host?.id
        boardID = availableBoard(host?.boardID)
        customTheme = host?.theme ?? ""
    }
    var identityLabel: String {
        guard let id = destination.identityID else { return String(localized:"SSH keys") }
        return (try? Vault.list())?.first { $0.id == id }?.name ?? String(localized:"Key unavailable · Choose another")
    }
    private var savedProfile: Host? {
        library.hosts.first { $0.id == hostID && $0.represents(destination) }
    }
    func save() {
        saving = savedProfile?.editorDraft(destination:destination,theme:customTheme,boardID:boardID,live:active)
            ?? Host(address:destination,theme:customTheme,boardID:boardID)
    }
    var tools: some View {
        Menu {
            Button("Saved servers", systemImage:"server.rack") { backToServers(tab,active) }
            Button("New session", systemImage: "plus.rectangle.on.rectangle") { tabs.openFromUI() }
                .disabled(tabs.items.count >= 6)
            if active {
                if wire.ready && wire.sshTarget != nil {
                    Button("Install public key", systemImage:"key.fill") {
                        wire.installation = nil
                        installingKey = true
                    }
                }
                Button("Copy",systemImage:"doc.on.doc") { wire.view?.copy(nil) }
                    .disabled(!wire.hasSelection)
                Button("Paste",systemImage:"doc.on.clipboard") { wire.view?.paste(nil) }
                    .disabled(!wire.ready)
                Button("Terminal title",systemImage:"pencil") { sessionPanel = true }
                Button("Find in scrollback", systemImage: "magnifyingglass") { searching.toggle() }
                Button("Connection details", systemImage: "lock.shield") { inspector = true }
            } else {
                Button("Clear form", systemImage: "eraser") { select(nil) }
            }
            if active {
                Button("Save Host", systemImage: "star") { save() }.disabled(!valid || afterFixture != nil)
            }
            Button("Keyboards", systemImage: "keyboard") { editor = true }
            Button("Connection locations", systemImage:"location.circle") { locations = true }
            Button("Appearance & input", systemImage: "paintpalette") { appearance = true }
            if active {
                Button(wire.state.hasSession ? "Disconnect" : "End session", systemImage:"xmark.circle", role:.destructive) {
                    guard current, active else { return }
                    closeTab()
                }
            }
        } label: {
            if active { Image(systemName:"ellipsis.circle").frame(width:44,height:44).contentShape(Rectangle()) }
            else { Image(systemName:"ellipsis") }
        }
        .accessibilityLabel("Session menu")
    }

    @StateObject private var wire = Wire()
    @State private var destination = Destination()
    @State private var jumpSecrets = JumpSecrets()
    @State private var input = LoginInput()
    @State private var identities = false
    @State private var choosing = false
    @State private var fileJob: Task<Void,Never>?
    @State private var active = false
    @State private var started = false
    @State private var inspector = false
    @State private var keyboard = true
    @State private var systemKeys = false
    @State private var problem = ""
    @State private var local: Destination?
    @State private var checking = false
    @State private var offered: HostKeyOffer?
    @State private var afterFixture: Destination?
    @State private var sessionID = UUID()

    var body: some View {
        Group {
            if active {
                // A separate progress row would shrink the initial PTY and
                // resize the shell again as soon as the login completes.
                let inlineStatus = !wire.ready && wire.state.reservesKeyboard
                VStack(spacing: 0) {
                    HStack(spacing: 14) {
                        Button { backToServers(tab,active) } label: {
                            Image(systemName: "chevron.backward")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .padding(.horizontal, -10)
                        .accessibilityLabel("Saved servers")
                        Circle().fill(wire.ended == .shellExit ? palette.text.opacity(0.4) : wire.ready ? palette.tint : .orange).frame(width: 7, height: 7)
                        Button { sessionPanel = true } label: {
                            Text(verbatim:inlineStatus ? wire.status : header)
                            .font(.system(.subheadline, design: .monospaced))
                            .lineLimit(1).truncationMode(.middle)
                            .frame(minHeight:44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim:header))
                            .accessibilityValue(inlineStatus ? Text(verbatim:wire.status) : wire.state.accessibilityStatus)
                        Spacer()
                        HStack(spacing:2) {
                            tools
                            if wire.state.reservesKeyboard && !searching {
                                Button {
                                    if systemKeys { systemKeys = false; keyboard = true }
                                    else { keyboard.toggle() }
                                } label: {
                                    Image(systemName: keyboard ? "keyboard.chevron.compact.down" : "keyboard")
                                        .frame(width:44,height:44).contentShape(Rectangle())
                                }
                                .accessibilityLabel("Toggle terminal keyboard")
                            }
                        }
                    }.padding(.leading,14).padding(.trailing,6).frame(height:44)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    Divider()
                    if wire.ready && wire.plainFallback {
                        Text("Plain SSH · no session recovery").font(.caption).foregroundStyle(.orange)
                    }
                    if searching { FindBar(wire: wire, current: current) { searching = false }.id(sessionID) }
                    let focused = current && phase == .active && wire.state.reservesKeyboard && !locations && !installingKey && !searching && !appearance && !editor && !inspector && !sessionPanel && wire.link == nil && wire.pendingPaste == nil && saving == nil
                    let acceptsKeys = focused && wire.ready
                    Screen(wire: wire, native: systemKeys, focused: acceptsKeys,
                           palette: palette, size: size, cursor: cursor, blink: blink).id(sessionID)
                        .padding(.horizontal, 6).padding(.top, 6)
                        .overlay { BellEffect(pulse:wire.bellPulse, tint:palette.tint, current:current) }
                    if wire.state == .inactive && !wire.status.isEmpty { sessionFooter }
                    if keyboard && !searching && wire.state.reservesKeyboard {
                        let inputGeneration = wire.generation
                        Keys(board: currentBoard, palette: palette, boardSelection: $boardID, applicationMode: {
                            wire.view?.getTerminal().applicationCursor == true
                        }, configure: { editor = true }, system: {
                            keyboard = false; systemKeys = true
                        }, send: { bytes in
                            if acceptsKeys { wire.sendKeyboard(bytes,generation:inputGeneration) }
                        })
                        .disabled(!acceptsKeys)
                        // Drop held gestures and latched modifiers when the terminal loses focus.
                        .id(currentBoard.id).id(acceptsKeys).id(inputGeneration)
                    }
                }.background(palette.paper.ignoresSafeArea())
                .foregroundStyle(palette.text)
                .environment(\.colorScheme, palette.light ? .light : .dark)
                .tint(palette.tint)
                .sheet(isPresented:$sessionPanel) {
                    SessionPanel(wire:wire,endpoint:destination.target.title,title:$customTitle,follow:$followTitle)
                        .preferredColorScheme(sheetStyle)
                }
                .sheet(item:$wire.pendingPaste) { paste in
                    PasteReview(paste:paste) {
                        guard current, phase == .active, wire.pendingPaste?.id == paste.id else { return }
                        wire.commitPaste(paste)
                    }.preferredColorScheme(sheetStyle)
                }
                .alert("Open link",isPresented:Binding(get:{ current && wire.link != nil },set:{ if !$0 { wire.link = nil } }),presenting:wire.link) { url in
                    Button("Open link") { UIApplication.shared.open(url) }
                    Button("Cancel",role:.cancel) {}
                } message: { url in Text(verbatim:url.absoluteString) }
                .sheet(isPresented: $inspector) { details.preferredColorScheme(sheetStyle) }
            } else { form }
        }.onAppear { setup() }
        .onChange(of:current) { if !current { wire.clearReviews() } }
        .onChange(of:phase) { _, value in
            if value == .background { wire.clearReviews() }
            if active { wire.lifecycle(value) }
        }
        .onChange(of:boards.items.map(\.id)) { _, ids in
            if let boardID, !ids.contains(boardID) { self.boardID = nil }
        }
        .onChange(of:boardID) { tabs.updateAppearance(tab,theme:customTheme,boardID:boardID) }
        .onChange(of:customTheme) { tabs.updateAppearance(tab,theme:customTheme,boardID:boardID) }
        .onChange(of:wire.ended) { _, end in
            guard let end else { return }
            tabs.forget(tab)
            if end.closesTab(keepOpen:keepEnded) { closeTab() }
        }
        .onChange(of: wire.state) { _, state in
            tabs.update(tab, state: state, destination: destination, hostID: hostID)
            if state == .ready {
                tabs.recordUse(tab,session:sessionID,hostID:hostID,destination:destination,in:library)
                tabs.remember(tab,destination:destination,hostID:hostID,theme:customTheme,boardID:boardID,remoteSession:wire.remoteSession)
            }
        }
        .onChange(of: destination.hops) { _, hops in jumpSecrets.retainMatching(hops) }
        .onChange(of:active ? resolvedTitle : nil,initial:true) { _, value in
            if let i = tabs.items.firstIndex(where:{ $0.id == tab }), tabs.items[i].sessionTitle != value {
                tabs.items[i].sessionTitle = value
            }
        }
        .onChange(of: destination.tabTitle) { tabs.rename(tab,destination:destination) }
        .sheet(isPresented: $identities) {
            IdentityPicker(selectedID:destination.identityID,hasTemporaryKey:input.key != nil) { item in
                input.replaceKey()
                destination.identityID = item?.id
            }.preferredColorScheme(sheetStyle)
        }
        .sheet(isPresented: $cursorPreview) { NavigationStack { CursorEditor(palette:palette) }.preferredColorScheme(sheetStyle) }
        .sheet(isPresented:$fontPreview) { NavigationStack { TerminalFontPicker(palette:palette) }.preferredColorScheme(sheetStyle) }
        .sheet(isPresented:$configPreview) { ConfigReview { _ in }.preferredColorScheme(sheetStyle) }
        .sheet(isPresented: $iconPreview) { NavigationStack { BadgePicker(badge: $exampleBadge) }.preferredColorScheme(sheetStyle) }
        .keyboardDesigner(presented: $editor) {
            KeyboardEditor(draft: currentBoard, palette: palette, tabKeyboard: $boardID).preferredColorScheme(sheetStyle)
        }
        .sheet(isPresented: $appearance) { Preferences(tabTheme:$customTheme, tabKeyboard:$boardID, palette:palette).preferredColorScheme(sheetStyle) }
        .sheet(isPresented:$locations) { ConnectionLocations().preferredColorScheme(sheetStyle) }
        .sheet(isPresented:$installingKey) {
            InstallPublicKey(wire:wire).preferredColorScheme(sheetStyle)
        }
        .sheet(item: $saving) { item in
            SaveHost(host:item,existing:item.id == hostID) { saved in
                hostID = saved.id
                boardID = saved.boardID
                customTheme = saved.theme
                input.prepareForEdit(from:destination,to:saved.address)
                // Saving a key or startup command cannot change how the live shell opened.
                if !active { destination = saved.address }
                else if destination.target.endpoint == saved.address.target.endpoint && destination.user == saved.address.user {
                    destination.label = saved.address.label
                }
                if wire.ready { tabs.remember(tab,destination:destination,hostID:hostID,theme:customTheme,boardID:boardID,remoteSession:wire.remoteSession) }
                if active { tabs.update(tab, state: wire.state, destination: destination, hostID: hostID) }
            }.preferredColorScheme(sheetStyle)
        }
        .onChange(of: wire.offered) { _, value in
            guard let value, checking else { return }
            offered = value
            checking = false
            active = false
        }
        .alert(Text(verbatim:NSError(domain:NSPOSIXErrorDomain,code:Int(EMSGSIZE)).localizedDescription),
               isPresented:Binding(get:{ current && wire.rejectedInputSize != nil },
                                   set:{ if !$0 { wire.rejectedInputSize = nil } }),
               presenting:wire.rejectedInputSize) { _ in
            Button("OK") {}
        } message: { count in
            Text(verbatim:TerminalInput.sizeDescription(count))
        }
        .alert("Verify host key", isPresented: Binding(
            get: { current && offered != nil },
            set: { if !$0 && current { offered = nil } }
        ), presenting: offered) { offer in
            Button("Cancel", role: .cancel) { jumpSecrets = JumpSecrets(); input.replaceKey() }
            Button("I verified this fingerprint") {
                guard current, offer.id == wire.offered?.id,
                      let verified = jumpSecrets.verify(offer,for:destination) else { return }
                destination = verified
                connect()
            }
        } message: { offer in
            Text("Compare this SHA256 fingerprint for \(offer.endpoint) with a trusted copy before continuing.\n\n\(offer.fingerprint)")
        }
    }

    var details: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    Text(destination.host + " · " + destination.port)
                    LabeledContent("Protocol",value:destination.mode.rawValue)
                    if let session = wire.remoteSession {
                        LabeledContent("Session name", value:session).textSelection(.enabled)
                    }
                    if destination.mode != .telnet { Text(destination.pin).font(.caption.monospaced()).textSelection(.enabled) }
                }
                if !destination.hops.isEmpty {
                    Section("Jump hosts") {
                        ForEach(destination.hops) { hop in
                            Text(hop.title)
                            Text(hop.pin).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
                if destination.mode != .telnet {
                Section("Negotiated") {
                    let parts = wire.details.components(separatedBy: "\n")
                    if parts.count == 3 {
                        LabeledContent("Key exchange", value: parts[0])
                        LabeledContent("Host key", value: parts[1])
                        LabeledContent("Ciphers", value: parts[2])
                    }
                    LabeledContent("User authentication", value: wire.method)
                    if destination.mode == .ssh {
                    LabeledContent("Rekeys", value: String(max(0, wire.exchanges - 1)))
                    Button("Renew session keys") { wire.write([]) }.disabled(!wire.ready)
                    }
                }
                }
            }.navigationTitle("Connection").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { inspector = false } }
        }
    }

    var form: some View {
        NavigationStack {
            Form {
                if tabs.record(tab) != nil && !problem.isEmpty {
                    Section { Text(problem).foregroundStyle(.secondary) }
                }
                Section {
                    ProtocolPicker(destination:$destination) {
                        if inheritedLogin { destination.detachInheritedLogin() }
                        restoredDraft = false
                        input.replaceKey()
                        jumpSecrets = JumpSecrets()
                        problem = ""
                        hostID = nil
                        tabs.forget(tab)
                    }
                    LiteralField(text:address(\.host),placeholder:"Host name or IP",label:"Host",hostEntry:true)
                    if destination.mode == .eternal {
                        LabeledContent {
                            TextField("Port",text:address(\.port)).multilineTextAlignment(.trailing).keyboardType(.numberPad)
                        } label: { Text("SSH port") }
                    } else {
                        LabeledContent("Port") {
                            TextField("Port", text: address(\.port)).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                    }
                    if destination.mode != .telnet {
                    LiteralField(text: Binding(get: { destination.user }, set: { user in
                        if !user.utf8.elementsEqual(destination.user.utf8) {
                            destination.changeQuickTarget(\.user, to:user, inherited:inheritedLogin)
                            restoredDraft = false
                            hostID = nil
                            destination.label = ""
                            input.replaceKey()
                            problem = ""
                            tabs.forget(tab)
                        }
                    }))
                    Button {
                        identities = true
                    } label: {
                        Label(identityLabel, systemImage: "key")
                    }
                    if let id = destination.identityID, let identity = Vault.identity(id), identity.mode != .passphrase {
                        LabeledContent("Key protection", value:identity.mode.title)
                    } else {
                        SecureField(destination.identityID != nil ? "Key passphrase" : (input.key == nil ? "Password" : "Key passphrase, if needed"), text: $input.password)
                            .focused($credential,equals:.target).submitLabel(.go)
                    }
                    if destination.identityID == nil {
                        Button(input.key == nil ? "Use key file once…" : "Remove selected key") {
                            if input.key == nil { choosing = true } else { input.replaceKey() }
                        }
                    }
                    if destination.resumeCommand == nil, let cmd = destination.initialCommand, !cmd.isEmpty {
                        LabeledContent("Initial command") { Text(cmd).font(.caption.monospaced()) }
                        Button("Skip command") { destination.skipInitialCommand() }
                    }
                    }
                    Button {
                        save()
                    } label: {
                        if savedProfile != nil {
                            Label("Edit server",systemImage:"pencil")
                        } else {
                            Label("Save Host",systemImage:"folder.badge.plus")
                        }
                    }
                    .disabled(!valid || afterFixture != nil)
                }
                if destination.mode == .ssh {
                Section {
                    JumpPicker(hops:$destination.hops)
                    ForEach(destination.hops) { hop in
                        VStack(alignment:.leading) {
                            Text(hop.title).font(.caption.monospaced()).foregroundStyle(.secondary)
                            if let id = hop.identityID, let identity = Vault.identity(id), identity.mode != .passphrase {
                                LabeledContent(identity.name,value:identity.mode.title)
                            } else {
                                SecureField(hop.identityID == nil ? "Jump password" : "Jump key passphrase",
                                    text:Binding(get:{ jumpSecrets[hop] },set:{ jumpSecrets[hop] = $0 }))
                                    .focused($credential,equals:.hop(hop.id)).submitLabel(.go)
                            }
                        }
                    }
                    if !destination.hops.isEmpty && destination.target.valid && !valid {
                        Text("Check jump addresses, usernames and ports. Each server must be distinct.").foregroundStyle(.orange)
                    }
                }
                }
                SessionSettings(destination:$destination)
                if destination.mode != .telnet {
                Section {
                    Picker("SSH security", selection: loginSetting(\.policy)) {
                        Text("Automatic").tag(0)
                        Text("Require PQ exchange").tag(1)
                        Text("Require PQ authentication").tag(2)
                    }
                    TextField("SHA256:…", text: loginSetting(\.pin), axis: .vertical)
                        .font(.footnote.monospaced())
                } header: { Text("Host fingerprint") } footer: {
                    Text("Check this fingerprint against a trusted source. Leave it empty to inspect the server before signing in.")
                }
                }
                if tabs.record(tab) == nil && !problem.isEmpty { Text(problem).foregroundStyle(.orange).textSelection(.enabled) }
                Button("Connect") { connect() }
                    .disabled(!valid)
            }
                .contentMargins(.top,12,for:.scrollContent)
                .navigationTitle("Quick Connect")
                .navigationBarTitleDisplayMode(typeSize.isAccessibilitySize ? .large : .inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Servers",systemImage:"chevron.backward") { backToServers(tab,false) }
                            .labelStyle(.iconOnly)
                    }
                    ToolbarItem(placement:.topBarTrailing) { tools }
                    if #available(iOS 26.0, *) {
                        ToolbarSpacer(.fixed,placement:.topBarTrailing)
                    }
                    ToolbarItem(placement:.topBarTrailing) {
                        Button("Connect",action:connect)
                            .fontWeight(.semibold)
                            .disabled(!valid)
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .onSubmit { connect() }
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        }
        .disabled(fileJob != nil)
        .overlay {
            if fileJob != nil {
                VStack(spacing:16) {
                    ProgressView("Preparing key…")
                    Button("Cancel") { cancelFileRead() }
                }
                .padding(24)
                .background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
            }
        }
        .onDisappear { cancelFileRead() }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            let target = destination
            fileJob = Task { @MainActor in
                let bytes = try? await KeyFileInput.temporary.load(url)
                guard !Task.isCancelled else { return }
                fileJob = nil
                guard !active, destination == target, destination.identityID == nil else { return }
                guard let bytes else {
                    problem = String(localized:"Could not read an OpenSSH private key.")
                    return
                }
                input.replaceKey(with:bytes)
                problem = ""
            }
        }
    }
    private func cancelFileRead() {
        fileJob?.cancel()
        fileJob = nil
    }
    private func loginSetting<Value:Equatable>(_ path:WritableKeyPath<Destination,Value>) -> Binding<Value> {
        Binding(get:{ destination[keyPath:path] },set:{ value in
            guard destination[keyPath:path] != value else { return }
            input.replaceKey()
            destination[keyPath:path] = value
        })
    }

    func address(_ path: WritableKeyPath<Destination, String>) -> Binding<String> {
        Binding(get: { destination[keyPath: path] }, set: {
            guard destination[keyPath: path] != $0 else { return }
            destination.changeQuickTarget(path, to:$0, inherited:inheritedLogin)
            restoredDraft = false
            tabs.forget(tab)
            problem = ""
            hostID = nil
            boardID = nil
            destination.label = ""
            destination.pin = ""
            if destination.mode != .telnet, destination.hops.isEmpty, let local, destination.port == "22",
               ["127.0.0.1", "localhost", "::1", local.label, local.label + ".local"].contains(destination.host.lowercased()) {
                destination.pin = local.pin
                destination.label = local.label
            }
            input.replaceKey()
        })
    }
    func setup() {
        guard !started else { return }
        started = true
        destination.policy = defaultPolicy
        #if targetEnvironment(simulator) && DEBUG
        let env = ProcessInfo.processInfo.environment
        if env["MOTH_TEST_ID"] != nil || env["MOTH_MODE_PREVIEW"] != nil { tabs.forget(tab) }
        #endif
        if let restored = tabs.record(tab) {
            destination = restored.destination
            restoredDraft = true
            hostID = restored.hostID
            customTheme = restored.theme
            boardID = availableBoard(restored.boardID)
            problem = String(localized:"Restored tab. Sign in to reconnect.")
            return
        }
        if let startingHost {
            select(startingHost)
            connect()
            return
        }
        #if targetEnvironment(simulator) && DEBUG
        if let value = ProcessInfo.processInfo.environment["MOTH_MODE_PREVIEW"], let mode = Transport(rawValue:value) {
            destination.mode = mode
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-JumpPreview") {
            destination = Destination(host:"build.internal",user:"dev",jumps:[JumpHost(host:"gateway.example.org",user:"ops")])
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-FontPreview") {
            let view = TerminalView(frame:CGRect(x:0,y:0,width:360,height:180))
            for family in TerminalFamily.allCases {
                TerminalFonts.apply(to:view,size:14,family:family)
            }
            fontPreview = true
        }
        if ProcessInfo.processInfo.arguments.contains("-ConfigPreview") { configPreview = true }
        if ProcessInfo.processInfo.arguments.contains("-ServerPreview"), tabs.items.first?.id == tab { backToServers(tab,active) }
        if ProcessInfo.processInfo.arguments.contains("-ShortcutPreview"), tabs.items.first?.id == tab {
            Task { @MainActor in
                let example = Host(address:Destination(host:"example.invalid",user:"demo",initialCommand:"tmux new-session -A -s main"),badge:ServerBadge(type:"Desktop"))
                guard library.save(example) else { return }
                defer { library.delete(example) }
                guard let server = try? await ServerQuery().entities(for:[example.id]).first else { return }
                let intent = OpenServerIntent()
                intent.host = server
                _ = try? await intent.perform()
                try? await Task.sleep(for:.seconds(2))
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-CursorPreview") { cursorPreview = true }
        if ProcessInfo.processInfo.arguments.contains("-IconPreview") { iconPreview = true }
        if ProcessInfo.processInfo.arguments.contains("-TypingPreview") || ProcessInfo.processInfo.arguments.contains("-KeyDesign") || ProcessInfo.processInfo.arguments.contains("-KeyboardPreview"), tabs.items.first?.id == tab { editor = true }
        let args = ProcessInfo.processInfo.environment
        if let pin = args["MOTH_LOCAL_PIN"], let user = args["MOTH_LOCAL_USER"] {
            destination = Destination(host: "127.0.0.1", user: user, port: args["MOTH_LOCAL_PORT"] ?? "22", pin: pin, label: args["MOTH_LOCAL_NAME"] ?? "")
            local = Destination(host: "127.0.0.1", user: user, pin: args["MOTH_NORMAL_PIN"] ?? pin, label: destination.label)
            if tabs.items.first?.id != tab, let local { destination = local }
            if tabs.items.first?.id == tab, let fixture = args["MOTH_TEST_ID"], UUID(uuidString: fixture) != nil {
                let path = FileManager.default.temporaryDirectory.appendingPathComponent(fixture)
                if let data = try? Data(contentsOf: path) {
                    try? FileManager.default.removeItem(at: path)
                    afterFixture = Destination(host: "127.0.0.1", user: user,
                        pin: args["MOTH_NORMAL_PIN"] ?? "", label: destination.label)
                    if args["MOTH_TEST_TMUX"] == "auto" { destination.usesTmux = true }
                    if args["MOTH_TEST_TMUX"] == "1" {
                        destination.tmux = "moth"
                        destination.interval = 10
                    }
                    destination.policy = args["MOTH_TEST_CLASSIC"] == "1" ? 1 : 2
                    if let storage = args["MOTH_TEST_VAULT"] {
                        let protection = KeyProtection(rawValue:storage) ?? .passphrase
                        let passphrase = protection == .passphrase ? UUID().uuidString : ""
                        Task {
                            do {
                                let item = try await Task.detached {
                                    let item = try Vault.create(kind:0,name:"Temporary fixture",password:passphrase,input:data,mode:protection)
                                    if protection == .keychain {
                                        do {
                                            let backup = UUID().uuidString
                                            let file = try await Vault.encryptedExport(item,password:backup)
                                            let copy = try Vault.create(kind:0,name:"Temporary backup",password:backup,input:file)
                                            defer { _ = Vault.delete(copy.id) }
                                            guard copy.fingerprint == item.fingerprint else { throw Vault.Failure.invalid }
                                        } catch { _ = Vault.delete(item.id); throw error }
                                    }
                                    return item
                                }.value
                                defer { _ = Vault.delete(item.id) }
                                guard try Vault.list().contains(where:{ $0.id == item.id }) else { throw Vault.Failure.storage }
                                if protection == .keychain {
                                    try await BackupSnapshot.checkRestoreFixture(keeping:item)
                                }
                                destination.identityID = item.id
                                input.password = passphrase
                                destination.initialCommand = "printf x >> .moth-initial-test"
                                connect()
                                for _ in 0..<600 where !wire.ready {
                                    try await Task.sleep(for:.milliseconds(50))
                                }
                            } catch { problem = String(localized:"Fixture import failed.") }
                        }
                    } else {
                        input.replaceKey(with:data)
                        let cycles = Int(args["MOTH_TEST_MOSH"] ?? "") ?? 0
                        let moshFixture = (1...4).contains(cycles)
                        if moshFixture { destination.mode = .mosh }
                        connect()
                        if moshFixture && active { wire.checkMoshFixture(cycles:cycles) }
                    }
                }
            }
        }
        #endif
    }
    private var sessionFooter: some View {
        let message = Text(verbatim:wire.status)
            .font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth:.infinity,alignment:.leading)
            .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment:.leading,spacing:0))
            : AnyLayout(HStackLayout(spacing:12))
        return VStack(spacing:0) {
            Divider()
            layout {
                ViewThatFits(in:.vertical) {
                    message
                    ScrollView { message }.frame(height:96)
                }.frame(maxHeight:96).fixedSize(horizontal:false,vertical:true)
                Group {
                    if wire.ended == .shellExit {
                        Button("Close tab",action:closeTab)
                    } else if wire.retryable {
                        Button(LocalizedStringKey(wire.remoteSession == nil ? "New shell" : "Reconnect"), action:retryConnection)
                    } else if canReturnToForm {
                        Button("Quick Connect") {
                            guard current, active, canReturnToForm else { return }
                            finish()
                        }
                    }
                }
                .buttonStyle(.plain).foregroundStyle(palette.tint)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal:!typeSize.isAccessibilitySize,vertical:true)
                .frame(minHeight:44)
            }.padding(.horizontal,16).padding(.vertical,4)
        }
    }

    private var canReturnToForm: Bool {
        wire.state.canReturnToForm(retryable:wire.retryable,verifying:wire.offered != nil || offered != nil)
    }

    private func retryConnection() {
        guard current, active, wire.retryable else { return }
        if wire.remoteSession == nil {
            searching = false
            sessionID = UUID()
        }
        wire.retry()
    }

    func finish() {
        customTitle = ""; followTitle = true
        checking = false
        offered = nil
        problem = ""
        tabs.forget(tab)
        jumpSecrets = JumpSecrets(); input.replaceKey()
        wire.stop()
        searching = false
        if let normal = afterFixture {
            destination = normal
            afterFixture = nil
        }
        active = false
        systemKeys = false
        keyboard = true
    }
    func connect() {
        guard !active, valid else { return }
        problem = ""
        if destination.mode == .telnet {
            wire.start(destination,route:[Login(node:destination.target)],limitFingerprinting:savedProfile?.limitFingerprinting ?? true)
            checking = false; sessionID = UUID(); active = true
            return
        }
        if !destination.initialCommandValid {
            problem = String(localized:"Use a single initial command up to 4096 bytes without control characters.")
            return
        }
        var route = [Login]()
        checking = false
        for (i,node) in (destination.hops + [destination.target]).enumerated() {
            checking = checking || node.pin.isEmpty
            var login = Login(node:node)
            if !checking {
                let final = i == destination.hops.count
                login.password = final ? input.password : jumpSecrets[node]
                login.key = final ? input.key : nil
                if let id = node.identityID {
                    guard let identity = Vault.identity(id) else { problem = String(localized:"Choose an available key for \(node.title)."); return }
                    if identity.mode != .passphrase {
                        login.password = ""
                        login.key = nil
                        route.append(login)
                        continue
                    }
                    guard let stored = Vault.readPassphraseKey(id) else { problem = String(localized:"Choose an available key for \(node.title)."); return }
                    login.key = stored
                }
                if login.password.isEmpty && (node.identityID != nil || login.key == nil) {
                    credential = final ? .target : .hop(node.id)
                    problem = node.identityID == nil ? String(localized:"Enter the password for \(node.title).") : String(localized:"Enter the key passphrase for \(node.title).")
                    return
                }
            }
            route.append(login)
        }
        let previous = tabs.record(tab)
        let restored = previous.flatMap { record -> String? in
            guard record.destination.sameConnection(destination) else { return nil }
            return record.remoteSession
        }
        wire.start(destination, route:route, restoring:restored, limitFingerprinting:savedProfile?.limitFingerprinting ?? true)
        if !checking { jumpSecrets = JumpSecrets(); input.replaceKey() }
        sessionID = UUID()
        active = true
    }
}

final class Wire: NSObject, ObservableObject, TerminalViewDelegate {
    @Published var shellTitle = ""
    @Published var program = ""
    @Published var directory = ""
    @Published var link:URL?
    @Published var shellRevision = 0
    var messages = RemoteNotices()
    var progress = ProgramStatus()
    var lastNotice = -Double.infinity
    var noticeID = UUID()
    @Published var limitFingerprinting = true {
        didSet { view?.getTerminal().limitFingerprinting = limitFingerprinting }
    }
    var permissions = ServerPermissions()
    var acceptsRemoteClipboard: Bool { ready && visible && !backgrounded && permissions.clipboard }
    var clipboardOffer = RemoteClipboard()
    var visible = false { didSet { if !visible { clipboardOffer = RemoteClipboard() } } }
    @Published var hasSelection = false
    @Published var pendingPaste:TerminalPaste?
    @Published var rejectedInputSize: Int?
    @Published private(set) var ended: SessionEnd?
    @Published private(set) var offered: HostKeyOffer?
    @Published var status = ""
    @Published private(set) var state = SessionState.inactive
    var ready: Bool { state == .ready }
    @Published var details = ""
    @Published var exchanges = 0
    @Published var method = ""
    weak var view: TerminalView?
    private var connection: OpaquePointer?
    private var terminalResize = TerminalResize()
    private var timer: Timer?
    private var buffer = [UInt8](repeating: 0, count: 16384)
    private var nodes = [JumpHost]()
    private(set) var index = 0
    var endpoint: String {
        guard nodes.indices.contains(index) else { return "" }
        return index == nodes.count-1 ? nodes[index].title : String(localized:"Jump \(index+1) · \(nodes[index].title)")
    }
    private var command: String?
    private(set) var sshTarget: JumpHost?
    @Published var installation: InstallStatus?
    @Published private(set) var generation = UUID()
    func installPublicKey(_ item:Identity, on expected:UUID) {
        guard installation != .working else { return }
        guard ready, generation == expected, sshTarget != nil, let connection,
              let saved = Vault.identity(item.id), saved.publicKey == item.publicKey,
              saved.fingerprint == item.fingerprint,
              moth_install_public_key(connection,item.publicKey,item.fingerprint) else {
            installation = .failed
            return
        }
        installation = .working
    }
    @Published private(set) var remoteSession: String?
    @Published private(set) var plainFallback = false
    private var recovery: (Destination,[Login])?
    @Published private(set) var retryable = false
    private var backgrounded = false
    private var sshKeepalive = false
    private var finishOutput: (() -> Void)?

    // Let pending SSH writes and their terminal output drain across a short
    // app switch. Never renew the task or close the socket on expiration.
    @MainActor private func drainSSH() {
        finishOutput?()
        var identifier = UIBackgroundTaskIdentifier.invalid
        let finish: @MainActor @Sendable () -> Void = {
            guard identifier != .invalid else { return }
            let task = identifier
            identifier = .invalid
            UIApplication.shared.endBackgroundTask(task)
        }
        identifier = UIApplication.shared.beginBackgroundTask(withName:"SSH terminal output", expirationHandler:finish)
        finishOutput = finish
        DispatchQueue.main.asyncAfter(deadline:.now()+20, execute:finish)
    }
    private var pathMonitor: NWPathMonitor?
    private var lastPath: NWPath?

    #if targetEnvironment(simulator) && DEBUG
    // Only the disposable loopback fixture starts this task. Confirm a fresh
    // server frame in the terminal before sending each single-byte response.
    @MainActor func checkMoshFixture(cycles:Int) {
        guard (1...4).contains(cycles) else { return }
        let frames = 1 + 2 * cycles
        let expected = generation
        Task { @MainActor [weak self] in
            var round = 1
            var waited = false
            for _ in 0..<(900 * cycles + 300) {
                try await Task.sleep(for: .milliseconds(100))
                guard let self, self.generation == expected else { return }
                if self.state == .waitingForNetwork { waited = true }
                guard self.ready, !self.backgrounded, self.method == "Mosh",
                      round == 1 || waited, let model = self.view?.getTerminal(),
                      !model.find("frame-\(round)-ready", limit: 1).matches.isEmpty else { continue }
                guard self.visible else { continue }
                // A delayed key from another connection must not reach this shell.
                self.sendKeyboard([0x78],generation:UUID())
                self.sendKeyboard([UInt8(48 + round)],generation:expected)
                if round == frames { return }
                waited = false
                round += 1
            }
        }
    }
    #endif

    private func watchMoshRoute() {
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            DispatchQueue.main.async { [weak self, weak monitor] in
                guard let self, let monitor, self.pathMonitor === monitor else { return }
                let previous = self.lastPath
                self.lastPath = path
                // The initial snapshot is not a change. Foregrounding has its own probe.
                guard let previous, previous != path, path.status == .satisfied,
                      !self.backgrounded, let connection = self.connection else { return }
                _ = moth_resume(connection)
            }
        }
        monitor.start(queue: .main)
    }

    private var retryPolicy = SSHRetryPolicy()
    private var openingTask: Task<Void,Never>?
    private var retryTask: Task<Void,Never>?

    @MainActor func lifecycle(_ phase: ScenePhase) {
        if phase == .background {
            guard !backgrounded else { return }
            backgrounded = true
            view?.cancelPendingInput()
            clipboardOffer = RemoteClipboard()
            if let connection, ready, sshKeepalive {
                drainSSH()
                _ = moth_resume(connection)
            }
            retryTask?.cancel()
        } else if phase == .active && backgrounded {
            finishOutput?()
            finishOutput = nil
            backgrounded = false
            retryPolicy.foreground()
            if let connection, ready || method == "Mosh" { _ = moth_resume(connection) }
            else if retryable, retryPolicy.automaticDelay(hasRemoteSession:remoteSession != nil,
                                                           backgrounded:backgrounded,immediate:true) == 0 {
                retry()
            }
        }
    }

    func retry() {
        guard retryable, !backgrounded, let (d,route) = recovery, connection == nil else { return }
        retryTask?.cancel()
        retryable = false
        command = nil
        if remoteSession == nil {
            // New shell creates a new Screen. Leave early output queued until it mounts.
            view = nil
        } else {
            view?.getTerminal().resetFromHost()
        }
        status = String(localized:"Reconnecting…")
        details = ""; exchanges = 0; method = ""; index = 0
        open(d,route,attaching:remoteSession != nil)
    }

    private func lost() {
        closeTransport()
        retryable = true
        guard let delay = retryPolicy.automaticDelay(hasRemoteSession:remoteSession != nil,backgrounded:backgrounded) else { return }
        let expected = generation
        let failure = status
        status = String(localized:"Reconnecting…")
        retryTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self, self.generation == expected, self.remoteSession != nil else { return }
            guard self.retryPolicy.withinWindow() else {
                self.status = failure
                return
            }
            self.retry()
        }
    }


    func start(_ d: Destination, route:[Login], restoring:String? = nil, limitFingerprinting:Bool = true) {
        stop()
        clipboardOffer = RemoteClipboard()
        permissions = ServerPermissions(d)
        shellTitle = ""; directory = ""; link = nil
        progress = ProgramStatus(); program = ""
        messages = RemoteNotices(); noticeID = UUID()
        view = nil
        self.limitFingerprinting = limitFingerprinting
        ended = nil
        offered = nil
        details = ""
        method = ""
        exchanges = 0
        index = 0
        nodes = route.map(\.node)
        sshTarget = d.mode == .ssh ? route.last?.node : nil
        sshKeepalive = d.mode == .ssh && d.interval > 0
        plainFallback = false
        remoteSession = d.sshSession(restoring:restoring)
        command = d.mode == .telnet || remoteSession != nil ? nil : (d.resumeCommand ?? d.initialCommand)
        if d.mode == .ssh && d.autoReconnect && route.allSatisfy({ !$0.node.pin.isEmpty }) {
            var copy = d
            copy.skipInitialCommand()
            recovery = (copy,route)
        }
        status = String(localized:"Connecting…")
        open(d,route,attaching:restoring != nil && remoteSession != nil)
    }

    private func open(_ d:Destination,_ route:[Login],attaching:Bool) {
        state = .connecting
        // Only load managed keys for verified hops. Keep IDs, never the
        // unlocked key data, in the reconnect route.
        let pending = route.indices.prefix { !route[$0].node.pin.isEmpty }.filter {
            route[$0].node.identityID != nil && route[$0].key == nil
        }
        openingTask?.cancel()
        openingTask = Task { @MainActor [weak self] in
            var unlocked = route
            var keys = [UUID:Data]()
            for i in pending {
                guard !Task.isCancelled, let id = route[i].node.identityID else { return }
                if keys[id] == nil {
                    keys[id] = await Vault.unlock(id)
                }
                guard !Task.isCancelled else { return }
                guard let key = keys[id] else {
                    self?.status = String(localized:"Could not read the key.")
                    self?.stop()
                    return
                }
                unlocked[i].key = key
            }
            // Let the new screen mount before asking for a PTY. A background
            // tab need not have a window, so keep the startup wait bounded.
            for _ in 0..<3 {
                if self?.view?.window != nil { break }
                do { try await Task.sleep(for:.milliseconds(16)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.openingTask = nil
            self?.begin(d,unlocked,attaching:attaching)
        }
    }

    private func begin(_ d:Destination,_ route:[Login],attaching:Bool) {
        let grid = view?.window == nil ? nil : view?.getTerminal().getDims()
        connection = Login.open(route,destination:d,session:remoteSession,attaching:attaching,grid:grid)
        guard connection != nil else {
            status = String(localized:"Could not start connection.")
            stop()
            return
        }
        let tick = Timer(timeInterval: 1/90, repeats: true) { [weak self] source in
            guard let self else { source.invalidate(); return }
            self.poll()
        }
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
    }

    func stop() {
        openingTask?.cancel()
        openingTask = nil
        retryTask?.cancel()
        retryTask = nil
        retryable = false
        recovery = nil
        backgrounded = false
        retryPolicy = SSHRetryPolicy()
        closeTransport()
    }
    private func closeTransport() {
        view?.cancelPendingInput()
        clipboardOffer = RemoteClipboard()
        messages = RemoteNotices()
        pathMonitor?.cancel()
        pathMonitor = nil
        lastPath = nil
        terminalResize = TerminalResize()
        clearReviews()
        rejectedInputSize = nil
        LocationLog.shared.disconnected(generation)
        generation = UUID()
        if installation == .working { installation = .failed }
        finishOutput?()
        finishOutput = nil
        timer?.invalidate()
        timer = nil
        moth_close(connection)
        connection = nil
        state = .inactive
    }
    deinit {
        pathMonitor?.cancel()
        let id = generation
        DispatchQueue.main.async { LocationLog.shared.disconnected(id) }
        openingTask?.cancel(); timer?.invalidate(); moth_close(connection)
    }

    @Published private(set) var bellPulse = 0
    private var pendingBells = 0
    private var visualGate = BellGate()

    func bell(source:TerminalView) {
        if source === view { pendingBells += 1 }
    }

    func poll() {
        guard let view else { return }
        defer {
            // Aggregate the parser callbacks for each poll without losing badge counts.
            if pendingBells > 0 {
                let count = pendingBells
                pendingBells = 0
                MainActor.assumeIsolated {
                    let service = BellService.shared
                    service.ring(count)
                    if service.visual && visualGate.accept(ProcessInfo.processInfo.systemUptime) {
                        bellPulse &+= 1
                    }
                }
            }
        }
        flushResize()
        for _ in 0..<4 {
            guard let connection else { return }
            var n = 0
            let event = moth_poll(connection, &buffer, &n)
            if event == 0 { return }
            if event == 1 { view.feed(byteArray: buffer.prefix(n)); continue }
            let text = String(decoding: buffer.prefix(n), as: UTF8.self)
            switch event {
            case 4: details = text; exchanges += 1; continue
            case 10,11,12:
                installation = event == 10 ? .installed : event == 11 ? .present : .failed
                continue
            case 9:
                remoteSession = nil
                plainFallback = true
                continue
            case 7:
                view.cancelPendingInput()
                clipboardOffer = RemoteClipboard()
                clearReviews()
                messages = RemoteNotices()
                state = .waitingForNetwork
                status = String(localized:"Waiting for the network…")
                continue
            case 5,8:
                retryPolicy.connected()
                method = text
                if event == 5 && method == "Mosh" { watchMoshRoute() }
                state = .ready
                if let sshTarget { LocationLog.shared.connected(generation,host:sshTarget.host) }
                let size = view.getTerminal().getDims()
                terminalResize = TerminalResize()
                terminalResize.request(size.cols,size.rows)
                flushResize()
                if let command, !command.isEmpty {
                    self.command = nil
                    write(Array((command + "\r").utf8))
                }
                continue
            case 6:
                guard let i = Int(text), nodes.indices.contains(i) else { stop(); return }
                index = i
                status = String(localized:"Connecting to \(endpoint)")
                continue
            case -15:
                ended = .missingSession
                status = String(localized:"The remote session is gone. Start a new session to continue.")
            case -10: status = String(localized:"Could not start the remote helper. Check that it is installed and on the SSH path.")
            case -11: status = String(localized:"Could not open Telnet connection.")
            case -20: status = "Mosh · " + String(localized:"Could not start connection.")
            case -21: status = "Mosh · " + String(localized:"Disconnected.")
            case -12: status = String(localized:"No Mosh response. Check UDP access to the server.")
            case -13: status = String(localized:"Eternal Terminal authentication or protocol error. Check the server version.")
            case -14: status = String(localized:"Could not reach etserver. Check its port.")
            case -9: status = String(localized:"Could not forward from \(nodes[max(0,index-1)].host). Check TCP forwarding and reachability.")
            case 2: offered = HostKeyOffer(route:nodes,index:index,fingerprint:text,endpoint:endpoint)
            case 3: status = String(localized:"Host key mismatch. Connection blocked.\nExpected \(nodes[index].pin)\nReceived \(text)")
            case -1: status = String(localized:"Connection timed out.")
            case -16: status = URLError(.cannotFindHost).localizedDescription
            case -17: status = NSError(domain:NSPOSIXErrorDomain,code:Int(ECONNREFUSED)).localizedDescription
            case -18: status = NSError(domain:NSPOSIXErrorDomain,code:Int(EHOSTUNREACH)).localizedDescription
            case -19: status = URLError(.cannotConnectToHost).localizedDescription
            case -2: status = String(localized:"Could not connect or agree on SSH algorithms.")
            case -3: status = String(localized:"Key format or passphrase rejected.")
            case -4: status = String(localized:"Choose a key supported by the selected policy.")
            case -5: status = String(localized:"Authentication failed.")
            case -6: status = String(localized:"Terminal request refused.")
            case -8: ended = .shellExit; status = String(localized:"Session ended.")
            default: status = String(localized:"Disconnected.")
            }
            if (event < 0 && event != -8) || event == 3 { status = endpoint + "\n" + status }
            if recovery != nil && retryPolicy.canOfferRetry(event:event,ready:ready) {
                lost()
                return
            }
            stop()
            return
        }
    }
    func write(_ bytes: [UInt8]) {
        guard ready, let connection else { return }
        if !moth_write(connection, bytes, bytes.count, 0, 0) {
            // Let poll drain final output and handle the actual exit or recovery event.
            if moth_input_closed(connection) { return }
            status = String(localized:"Input limit reached. Session stopped.")
            stop()
        }
    }
    private func flushResize() {
        guard ready, let connection else { return }
        terminalResize.flush { cols,rows in
            moth_write(connection,nil,0,cols,rows)
        }
    }
    // A retiring view can still deliver queued callbacks during a shell change.
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard source === view, ready else { return }
        terminalResize.request(newCols,newRows)
    }
    func clearReviews() {
        if pendingPaste != nil { pendingPaste = nil }
        if link != nil { link = nil }
    }

    // A held key may still have a queued callback when its SwiftUI view
    // disappears. Terminal protocol replies use the delegate independently.
    func sendKeyboard(_ bytes:[UInt8],generation expected:UUID) {
        guard generation == expected, ready, visible, !backgrounded else { return }
        view?.send(bytes)
    }

    func requestPaste(from source:TerminalView) {
        guard source === view, ready, visible, !backgrounded, pendingPaste == nil,
              let raw = UIPasteboard.general.string, !raw.isEmpty else { return }
        guard raw.utf8.count <= TerminalInput.limit else { rejectedInputSize = raw.utf8.count; return }
        let paste = TerminalPaste(raw,generation:generation)
        if paste.multiline { pendingPaste = paste }
        else { commitPaste(paste) }
    }

    func commitPaste(_ paste:TerminalPaste) {
        guard ready, !backgrounded, generation == paste.generation, let view else { return }
        let bytes = paste.bytes(bracketed:view.getTerminal().bracketedPasteMode)
        guard bytes.count <= TerminalInput.limit else { rejectedInputSize = bytes.count; return }
        view.selectNone()
        send(source:view,data:bytes[...])
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard source === view, ready else { return }
        switch TerminalInput(count:data.count) {
        case .empty: return
        case .tooLarge: rejectedInputSize = data.count
        case .send: write(Array(data))
        }
    }
    func setTerminalTitle(source: TerminalView, title: String) {
        guard source === view else { return }
        let value = SessionText.clean(title)
        if value != shellTitle { shellTitle = value }
    }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String:String]) {
        guard source === view, !backgrounded else { return }
        self.link = SessionText.webLink(link)
    }
    func clipboardCopy(source: TerminalView, content: Data) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

private struct PasteReview:View {
    @Environment(\.dismiss) private var dismiss
    let paste:TerminalPaste
    let confirm:() -> Void

    var body:some View {
        NavigationStack {
            ScrollView {
                Text(verbatim:paste.text.replacingOccurrences(of:"\n",with:"↵\n"))
                    .font(.system(.body,design:.monospaced))
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .padding()
            }
            .navigationTitle("Paste multiple lines?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("Cancel",role:.cancel) { dismiss() }
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Paste") { confirm(); dismiss() }
                }
            }
        }.presentationDetents([.medium,.large])
    }
}

private final class RemoteTerminalView: TerminalView {
    override var accessibilityValue: String? {
        get { accessibleViewportText }
        set { super.accessibilityValue = newValue }
    }

    // SwiftTerm may request focus from a tap even when a search field owns input.
    weak var session:Wire?
    override func paste(_ sender:Any?) { session?.requestPaste(from:self) }
    override func selectionChanged(source:SwiftTerm.Terminal) {
        super.selectionChanged(source:source)
        DispatchQueue.main.async { [weak self] in
            guard let self, let session, session.view === self else { return }
            let selected = self.canPerformAction(#selector(copy(_:)),withSender:nil)
            if session.hasSelection != selected { session.hasSelection = selected }
        }
    }
    var acceptsFocus = false
    override var canBecomeFirstResponder: Bool { acceptsFocus && super.canBecomeFirstResponder }

    override func isProcessTrusted(source: SwiftTerm.Terminal) -> Bool { false }
}

struct Screen: UIViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let wire: Wire
    @AppStorage(ScrollbackLimit.key) private var scrollback = ScrollbackLimit.standard
    let native: Bool
    let focused: Bool
    let palette: Palette
    @AppStorage("terminal.family") var family = TerminalFamily.wumpus
    let size: Int
    let cursor: Cursor
    @AppStorage("cursor.paint") var paintData = Data()
    let blink: Bool
    final class Cache {
        weak var view: TerminalView?
        var palette = ""
        var family: TerminalFamily?
        var size = 0
        var cursor: Cursor?
        var paint: Data?
        var blink = false
        var animate = false
        var focused = false
    }
    func makeCoordinator() -> Cache { Cache() }
    func makeUIView(context: Context) -> TerminalView {
        let terminal = RemoteTerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 360))
        terminal.getTerminal().limitFingerprinting = wire.limitFingerprinting
        // Remote programs may send image bytes, never paths or local shared memory.
        terminal.getTerminal().options.kittyGraphics.localMediaPolicy = []
        terminal.isAccessibilityElement = true
        terminal.accessibilityLabel = NSLocalizedString("Terminal", comment:"")
        terminal.accessibilityTraits = .staticText
        terminal.session = wire
        terminal.terminalDelegate = wire
        terminal.resolveTextLink = SessionText.tappedLink
        terminal.inputAccessoryView = nil
        terminal.inputView = UIView(frame: .zero)
        wire.view = terminal
        wire.installMessages(terminal)
        updateUIView(terminal, context: context)
        return terminal
    }
    func updateUIView(_ view: TerminalView, context: Context) {
        guard wire.view === view else { return }
        wire.visible = focused
        let cache = context.coordinator
        if cache.view !== view {
            cache.view = view
            cache.size = 0
            cache.palette = ""
            cache.focused = false
            cache.cursor = nil
        }
        let limit = ScrollbackLimit.validated(scrollback)
        let terminal = view.getTerminal()
        if limit == ScrollbackLimit.unlimited {
            if !terminal.growsHistory {
                if terminal.options.scrollback < ScrollbackLimit.standard {
                    terminal.changeHistorySize(ScrollbackLimit.standard)
                }
                terminal.growsHistory = true
            }
        } else if terminal.growsHistory || terminal.options.scrollback != limit {
            terminal.growsHistory = false
            terminal.changeHistorySize(limit == 0 ? nil : limit)
        }
        if cache.size != size || cache.family != family {
            TerminalFonts.apply(to: view, size: CGFloat(size),family:family)
            cache.family = family
            cache.size = size
        }
        let paletteChanged = cache.palette != palette.id
        if paletteChanged {
            palette.apply(view)
            cache.palette = palette.id
        }
        view.allowsTextBlink = focused && !reduceMotion
        let animate = blink && !reduceMotion && focused
        if paletteChanged || cache.cursor != cursor || cache.animate != animate || cache.paint != paintData {
            CursorPaint.read(paintData).apply(view,shape:cursor,animate:animate,palette:palette)
            cache.paint = paintData
            cache.animate = animate
        }
        // Focus, motion preferences and recolouring must preserve a shell-selected cursor.
        if cache.cursor != cursor || cache.blink != blink {
            view.getTerminal().setCursorStyle(cursor.style(blink:blink))
            cache.cursor = cursor
            cache.blink = blink
        }
        (view as? RemoteTerminalView)?.acceptsFocus = focused
        if view.allowMouseReporting != focused { view.allowMouseReporting = focused }
        if cache.focused != focused {
            cache.focused = focused
            if focused {
                DispatchQueue.main.async { [weak view] in
                    guard let view, view.window != nil, cache.view === view, cache.focused,
                          (view as? RemoteTerminalView)?.session?.view === view else { return }
                    _ = view.becomeFirstResponder()
                }
            } else {
                view.cancelPendingInput()
                _ = view.resignFirstResponder()
            }
        }
        if native != (view.inputView == nil) {
            view.inputView = native ? nil : UIView(frame: .zero)
            if focused { _ = view.becomeFirstResponder() }
            view.reloadInputViews()
        }
    }
    static func dismantleUIView(_ view:TerminalView, coordinator:Cache) {
        coordinator.focused = false
        (view as? RemoteTerminalView)?.acceptsFocus = false
        view.allowMouseReporting = false
        if let wire = (view as? RemoteTerminalView)?.session, wire.view === view {
            wire.visible = false
        }
        (view as? RemoteTerminalView)?.session = nil
        view.terminalDelegate = nil
        if view.isFirstResponder { _ = view.resignFirstResponder() }
        view.updateUiClosed()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TerminalView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

struct LiteralField: UIViewRepresentable {
    @Binding var text: String
    var placeholder = "Username"
    var label = "Username"
    var hostEntry = false
    var trailing = false

    var submit: (() -> Void)?

    final class Coordinator {
        var binding: Binding<String>
        var submit: (() -> Void)?
        init(_ binding:Binding<String>) { self.binding = binding }
    }
    func makeCoordinator() -> Coordinator { Coordinator($text) }

    private func addressRow(for field: UITextField) -> UIView {
        let strip = UIView(frame:CGRect(x:0,y:0,width:390,height:60))
        strip.isOpaque = true
        strip.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white:34.0/255,alpha:1)
                : UIColor(white:229.0/255,alpha:1)
        }
        let cap = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white:68.0/255,alpha:1)
                : .white
        }
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.semanticContentAttribute = .forceLeftToRight
        row.distribution = .fillEqually
        strip.addSubview(row)
        let safe = strip.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:4),
            row.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-4),
            row.topAnchor.constraint(equalTo:strip.topAnchor),
            row.bottomAnchor.constraint(equalTo:strip.bottomAnchor)
        ])
        for symbol in "1234567890.-:" {
            let text = String(symbol)
            let key = UIButton(type:.system)
            let legend = UILabel()
            legend.textAlignment = .center
            legend.text = text
            legend.font = .systemFont(ofSize:21,weight:.regular)
            legend.textColor = .label
            legend.backgroundColor = cap
            legend.layer.cornerRadius = 10
            legend.layer.cornerCurve = .continuous
            legend.clipsToBounds = true
            legend.isAccessibilityElement = false
            legend.translatesAutoresizingMaskIntoConstraints = false
            key.addSubview(legend)
            NSLayoutConstraint.activate([
                legend.leadingAnchor.constraint(equalTo:key.leadingAnchor,constant:2.5),
                legend.trailingAnchor.constraint(equalTo:key.trailingAnchor,constant:-2.5),
                legend.topAnchor.constraint(equalTo:key.topAnchor,constant:9),
                legend.bottomAnchor.constraint(equalTo:key.bottomAnchor,constant:-9)
            ])
            key.accessibilityLabel = text
            key.accessibilityIdentifier = "host.key." + text
            key.addAction(UIAction { _ in legend.alpha = 0.45 }, for:[.touchDown,.touchDragEnter])
            key.addAction(UIAction { _ in legend.alpha = 1 }, for:[.touchUpInside,.touchUpOutside,.touchCancel,.touchDragExit])
            key.addAction(UIAction { [weak field] _ in
                field?.insertText(text)
            }, for:.primaryActionTriggered)
            row.addArrangedSubview(key)
        }
        return strip
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        if hostEntry {
            field.keyboardType = .asciiCapable
            field.inputAccessoryView = addressRow(for:field)
        }
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.smartInsertDeleteType = .no
        field.inlinePredictionType = .no
        if #available(iOS 18, *) { field.writingToolsBehavior = .none }
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let coordinator = context.coordinator
        field.addAction(UIAction { [weak field] _ in
            guard let field else { return }
            coordinator.binding.wrappedValue = field.text ?? ""
        }, for: .editingChanged)
        field.addAction(UIAction { [weak field] _ in
            field?.resignFirstResponder()
            coordinator.submit?()
        }, for: .editingDidEndOnExit)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        // SwiftUI may reuse the text field when the form changes its destination.
        context.coordinator.binding = $text
        context.coordinator.submit = submit
        field.returnKeyType = submit == nil ? .default : .search
        field.textAlignment = trailing ? (context.environment.layoutDirection == .rightToLeft ? .left : .right) : .natural
        field.placeholder = placeholder.isEmpty ? nil : NSLocalizedString(placeholder,comment:"")
        field.accessibilityLabel = NSLocalizedString(label,comment:"")
        if field.text != text { field.text = text }
    }
}

enum TerminalFamily: String, CaseIterable {
    case wumpus = "Wumpus Mono Pro"
    case system = "System Mono"
    case jetbrains = "JetBrains Mono"
    case plex = "IBM Plex Mono"
    case neon = "Monaspace Neon"
    case argon = "Monaspace Argon"
    case xenon = "Monaspace Xenon"
    case radon = "Monaspace Radon"
    case krypton = "Monaspace Krypton"

    var files: [String] {
        if self == .system { return [] }
        let stem = rawValue.replacingOccurrences(of:" ",with:"")
        return ["Regular","Bold","Italic","BoldItalic"].map { stem + "-" + $0 }
    }
    var names: [String] {
        files.map { $0 == "IBMPlexMono-Regular" ? "IBMPlexMono" : $0 }
    }
    func preview(_ size: CGFloat) -> Font {
        if self == .system { return .system(size:size, design:.monospaced) }
        TerminalFonts.register(self)
        return .custom(names[0],fixedSize:size)
    }
}

enum TerminalFonts {
    static let symbolName = "MothNerdSymbolsMono-Regular"
    private static var registered = Set<TerminalFamily>()
    static func prepare() {
        if let url = Bundle.main.url(forResource:symbolName,withExtension:"ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL,.process,nil)
        }
        register(.wumpus)
    }

    static func register(_ family:TerminalFamily) {
        guard registered.insert(family).inserted else { return }
        let ext = family.rawValue.hasPrefix("Monaspace") ? "otf" : "ttf"
        for file in family.files {
            if let url = Bundle.main.url(forResource:file,withExtension:ext,subdirectory:family == .wumpus ? nil : "Fonts") {
                CTFontManagerRegisterFontsForURL(url as CFURL,.process,nil)
            }
        }
    }

    static func apply(to terminal: TerminalView, size: CGFloat, family:TerminalFamily) {
        register(family)
        let fallback = UIFontDescriptor(name:symbolName,size:size)
        let features = ["liga","calt","dlig","hlig"].map {
            [kCTFontOpenTypeFeatureTag as String: $0, kCTFontOpenTypeFeatureValue as String: 0] as [String:Any]
        }
        let bases: [UIFont]
        if family == .system {
            let upright = [UIFont.Weight.regular, .bold].map { UIFont.monospacedSystemFont(ofSize:size,weight:$0) }
            bases = upright + upright.map { face in
                let descriptor = face.fontDescriptor
                return descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitItalic))
                    .map { UIFont(descriptor:$0,size:size) } ?? face
            }
        } else {
            bases = family.names.map { UIFont(name:$0,size:size) ?? .monospacedSystemFont(ofSize:size,weight:.regular) }
        }
        let faces = bases.map { base in
            let descriptor = base.fontDescriptor.addingAttributes([.cascadeList:[fallback],.featureSettings:features])
            return UIFont(descriptor:descriptor,size:size)
        }
        terminal.setFonts(normal: faces[0], bold: faces[1], italic: faces[2], boldItalic: faces[3])
        #if DEBUG && targetEnvironment(simulator)
        for (index, face) in faces.enumerated() {
            assert(family == .system || face.fontName == family.names[index])
            for sample in ["\u{f07b}", "\u{f120}", "\u{e0b0}", "\u{f0001}", "\u{f179}", "\u{f015}"] {
                let font = CTFontCreateForString(face, sample as CFString, CFRange(location: 0, length: sample.utf16.count))
                assert(CTFontCopyPostScriptName(font) as String == symbolName)
            }
        }
        #endif
    }
}

// All updates come from the main run loop, shared across connected SSH tabs.
private final class LocationLog: NSObject, ObservableObject, CLLocationManagerDelegate {
    typealias Entry = ConnectionLocation
    static let shared = LocationLog()
    private static let preference = "ssh.locationHistory"
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey:preference)
    @Published private(set) var entries = [Entry]()
    @Published private(set) var storedHistory = false
    @Published private(set) var denied = false
    @Published private(set) var unavailable = false
    private var active = [UUID:String]()
    private var samples = LocationSamples()
    private var manager: CLLocationManager?
    private var running = false
    private let folder = URL.applicationSupportDirectory.appendingPathComponent("ConnectionLocations",isDirectory:true)
    private var file: URL { folder.appendingPathComponent("history.json") }

    override init() {
        super.init()
        // Keep Clear available even when no stored row can be displayed.
        storedHistory = FileManager.default.fileExists(atPath:file.path)
        if let data = try? LocalArchive.history.read(file), let saved = try? Entry.restore(data) {
            entries = saved
        }
        NotificationCenter.default.addObserver(self,selector:#selector(refresh),name:UIApplication.didBecomeActiveNotification,object:nil)
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value,forKey:Self.preference)
        refresh()
        if value, manager?.authorizationStatus == .notDetermined {
            manager?.requestWhenInUseAuthorization()
        }
    }

    func connected(_ id:UUID,host:String) {
        active[id] = host
        samples.connect(id)
        refresh()
    }
    func disconnected(_ id:UUID) {
        guard active.removeValue(forKey:id) != nil else { return }
        samples.disconnect(id)
        refresh()
    }

    @objc private func refresh() {
        if enabled && manager == nil {
            let service = CLLocationManager()
            manager = service
            service.desiredAccuracy = kCLLocationAccuracyKilometer
            service.distanceFilter = 1000
            service.showsBackgroundLocationIndicator = true
            service.allowsBackgroundLocationUpdates = true
            service.delegate = self
        }
        guard let manager else { return }
        let status = manager.authorizationStatus
        denied = enabled && (status == .denied || status == .restricted)
        let shouldRun = LocationSamples.shouldRun(enabled:enabled, connected:!active.isEmpty,
            authorized:status == .authorizedAlways || status == .authorizedWhenInUse,
            foreground:UIApplication.shared.applicationState == .active, running:running)
        guard shouldRun else {
            if running { manager.stopUpdatingLocation() }
            running = false
            unavailable = false
            samples.reset()
            return
        }
        if !running {
            samples.reset()
            running = true
            manager.startUpdatingLocation()
        }
        if running, let location = manager.location { record(location) }
    }

    func locationManagerDidChangeAuthorization(_ manager:CLLocationManager) { refresh() }
    func locationManager(_ manager:CLLocationManager,didFailWithError error:Error) {
        if running { unavailable = true }
    }
    func locationManager(_ manager:CLLocationManager,didUpdateLocations locations:[CLLocation]) {
        if let location = locations.last { record(location) }
    }

    private func record(_ location:CLLocation) {
        let now = Date()
        guard running, enabled, samples.valid(location,now:now) else { return }
        unavailable = false
        var changed = false
        for (id,host) in active {
            guard samples.accept(location,for:id,now:now),
                  let entry = Entry(host:host,date:location.timestamp,coordinate:location.coordinate) else { continue }
            entries.insert(entry,at:0)
            changed = true
        }
        if changed {
            entries = Array(entries.prefix(Entry.limit))
            do {
                var directory = folder
                try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
                try LocalArchive.history.write(JSONEncoder().encode(entries),to:file,options:.completeFileProtectionUntilFirstUserAuthentication)
                storedHistory = true
            } catch { unavailable = true }
        }
    }

    func clear() {
        samples.reset()
        do {
            try LocalArchive.clear(file)
            storedHistory = false
            entries.removeAll()
        } catch { unavailable = true }
    }
}

private struct ConnectionLocations: View {
    @ObservedObject private var log = LocationLog.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var clearing = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Record SSH locations",isOn:Binding(get:{ log.enabled },set:log.setEnabled))
                } footer: {
                    Text("While SSH is connected, Moth uses location in the background to record where you connect and help keep sessions active. This uses more battery. The last 100 approximate locations, server names and times stay on this device.")
                }
                if log.denied || log.unavailable {
                    Section {
                        if log.denied { Text("Allow location access in Settings.") }
                        else { Text("Location unavailable") }
                        Button("Open Settings") {
                            if let url = URL(string:UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                }
                if log.entries.isEmpty && !log.storedHistory {
                    ContentUnavailableView("No locations recorded",systemImage:"location.slash")
                } else {
                    Button("Clear location history",role:.destructive) { clearing = true }
                        .confirmationDialog("Clear location history",isPresented:$clearing) {
                            Button("Clear location history",role:.destructive) { log.clear() }
                        }
                    ForEach(log.entries) { item in
                        VStack(alignment:.leading,spacing:5) {
                            Text(verbatim:item.host).font(.headline)
                            Text(item.date,format:.dateTime.year().month().day().hour().minute()).foregroundStyle(.secondary)
                            Text(verbatim:String(format:"%.2f°, %.2f°",item.latitude,item.longitude))
                                .font(.footnote.monospaced()).textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("Connection locations").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
