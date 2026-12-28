import SwiftUI
import SwiftTerm

extension SessionState {
    var accessibilityStatus: Text {
        switch self {
        case .inactive: Text(verbatim:"")
        case .connecting: Text("Connecting…")
        case .ready: Text("Connected")
        case .waitingForNetwork: Text("Waiting for the network…")
        }
    }
}

@MainActor extension Tabs {
    // Reselecting a visible terminal must leave its input responder intact.
    func selectFromStrip(_ id:UUID) {
        guard selected != id, items.contains(where:{ $0.id == id }) else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
        selected = id
    }

    func openFromUI(host:Host? = nil) {
        guard items.count < 6 else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
        open(host:host)
    }
}

struct Workspace: View {
    @ObservedObject private var route = ShortcutRoute.shared
    @EnvironmentObject var library: Library
    @State private var routingError = ""
    @StateObject private var tabs = Tabs()
    @AppStorage("privacy.hideSwitcher") private var hideSwitcher = false
    @AppStorage("session.restore") private var restore = true
    @Environment(\.colorScheme) var system
    @AppStorage("appearance.palette") var choice = "moth-dark"
    @State private var showingServers = Workspace.startsInLibrary
    @State private var mounted = !Workspace.startsInLibrary
    private static var startsInLibrary: Bool {
        #if targetEnvironment(simulator) && DEBUG
        let process = ProcessInfo.processInfo
        if process.environment["MOTH_LOCAL_PIN"] != nil || process.environment["MOTH_MODE_PREVIEW"] != nil ||
            process.arguments.contains(where:{ $0.hasSuffix("Preview") || $0 == "-KeyDesign" }) { return false }
        #endif
        return true
    }

    private func leaveLibrary(_ host: Host?) {
        if !mounted && tabs.items.count == 1 && tabs.record(tabs.selected) == nil {
            tabs.items[0].startingHost = host
        } else {
            guard tabs.items.count < 6 else {
                routingError = String(localized:"Close a tab to open another connection.")
                return
            }
            tabs.openFromUI(host:host)
        }
        mounted = true
        showingServers = false
    }

    private func backToServers(_ id: UUID, active: Bool) {
        guard id == tabs.selected else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to:nil, from:nil, for:nil)
        if !active && tabs.record(id) == nil {
            if tabs.items.count > 1 { tabs.remove(id) }
            else {
                mounted = false
                tabs.clearLastTab(id)
            }
        }
        showingServers = true
    }

    @State private var query = ""
    @State private var filter = "All"
    @State private var folder: String?

    private func closeTab(_ tab: Tab) {
        guard tabs.items.contains(where:{ $0.id == tab.id }) else { return }
        if tabs.items.count > 1 {
            tabs.remove(tab.id)
        } else {
            tabs.forget(tab.id)
            backToServers(tab.id,active:false)
        }
    }

    var body: some View {
        let palette = Palette.named(choice, dark: system == .dark)
        ZStack {
            if mounted {
                VStack(spacing:0) { clients(palette) }
                    .opacity(showingServers ? 0 : 1)
                    .accessibilityHidden(showingServers)
                    .allowsHitTesting(!showingServers)
            }
            if showingServers {
                Hosts(palette:palette,query:$query,filter:$filter,folder:$folder,close:closeTab,quickConnect:{ leaveLibrary(nil) },
                      showTabs:mounted || tabs.record(tabs.selected) != nil ? {
                          mounted = true
                          showingServers = false
                      } : nil, select:{ leaveLibrary($0) })
            }
        }.environmentObject(tabs)
            // Match UIKit presentation backgrounds to the SwiftUI palette.
            // The system theme must continue to follow device appearance.
            .preferredColorScheme(choice == "system" ? nil : (palette.light ? .light : .dark))
            .tint(palette.tint)
            .onChange(of:restore) { tabs.persist() }
            .alert("Could not update restored tabs",isPresented:$tabs.saveError) { Button("OK") {} }
            .onChange(of: route.request, initial: true) {
                guard let request = route.request else { return }
                route.request = nil
                let host = library.hosts.first { $0.id == request.host }
                if request.host != nil && host == nil { routingError = String(localized:"Saved host unavailable."); return }
                leaveLibrary(host)
            }
            .alert(showingServers ? "Servers" : "Shortcuts",isPresented:Binding(get:{ !routingError.isEmpty },set:{ if !$0 { routingError = "" } })) { Button("OK") {} } message: { Text(routingError) }
            .background {
                if hideSwitcher { SwitcherCover(palette:palette).frame(width:0,height:0) }
            }

    }

    @ViewBuilder private func clients(_ palette:Palette) -> some View {
        if tabs.items.count > 1 { strip(palette) }
        ZStack {
            ForEach(tabs.items) { item in
                let current = item.id == tabs.selected
                Client(startingHost: item.startingHost, tab: item.id, current: current && !showingServers, systemDark: system == .dark, backToServers:backToServers, closeTab:{ closeTab(item) })
                    .opacity(current ? 1 : 0).allowsHitTesting(current)
                    .accessibilityHidden(!current)
            }
        }
    }

    func strip(_ palette: Palette) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(tabs.items) { item in
                        HStack(spacing: 0) {
                            Button {
                                tabs.selectFromStrip(item.id)
                            } label: {
                                HStack(spacing: 7) {
                                    if item.state != .inactive { Circle().fill(item.online ? palette.tint : Color.orange).frame(width: 6, height: 6).accessibilityHidden(true) }
                                    Text(verbatim:item.sessionTitle ?? item.title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 165)
                                }.padding(.leading, 10).frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                            }
                            .accessibilityValue(item.state.accessibilityStatus)
                            .accessibilityAddTraits(item.id == tabs.selected ? .isSelected : [])
                            Button {
                                closeTab(item)
                            } label: { Image(systemName: "xmark").frame(width:44,height:44).contentShape(Rectangle()) }
                                .accessibilityLabel("Close tab")
                                .accessibilityValue(Text(verbatim:item.title))
                        }.id(item.id).font(.footnote.monospaced())
                            .foregroundStyle(palette.text)
                            .background(palette.text.opacity(item.id == tabs.selected ? 0.15 : 0.04), in: RoundedRectangle(cornerRadius: 9))
                    }
                }.padding(.horizontal, 8).padding(.vertical, 1)
            }.background(palette.paper)
                .onChange(of: tabs.selected, initial:true) { reader.scrollTo(tabs.selected, anchor: .center) }
        }
    }
}

struct FindBar: View {
    @Environment(\.scenePhase) private var phase
    let wire: Wire
    let current: Bool
    let close: () -> Void
    @State private var query = ""
    @State private var position = SearchPosition<TerminalSearchMatch>()
    @State private var search: Task<Void, Never>?
    @State private var pendingSteps = 0
    @State private var scanning: String?
    @FocusState private var editing: Bool
    var body: some View {
        HStack(spacing:0) {
            TextField("Find in scrollback", text: $query)
                .textInputAutocapitalization(.never).autocorrectionDisabled().focused($editing)
                .submitLabel(.search)
                .onSubmit { find(1) }
                .onChange(of: current && phase == .active ? query : nil, initial: true) {
                    find(0)
                }
            Text(verbatim:position.query == query && scanning == nil ? position.counter : "…")
                .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
            Group {
                Button { find(-1) } label: {
                    Label("Previous",systemImage:"chevron.up").frame(width:44,height:44).contentShape(Rectangle())
                }
                Button { find(1) } label: {
                    Label("Next",systemImage:"chevron.down").frame(width:44,height:44).contentShape(Rectangle())
                }
            }.disabled(query.isEmpty)
            Button { close() } label: {
                Label("Close",systemImage:"xmark").frame(width:44,height:44).contentShape(Rectangle())
            }
        }.labelStyle(.iconOnly).padding(.leading,12).padding(.trailing,4)
            .onChange(of:current,initial:true) { editing = current }
            .onDisappear {
                cancelSearch()
                wire.view?.selectNone()
            }
    }

    private func cancelSearch() {
        search?.cancel()
        search = nil
        scanning = nil
        pendingSteps = 0
    }

    private func find(_ delta: Int) {
        if delta != 0, scanning == query {
            pendingSteps += delta
            return
        }
        cancelSearch()
        guard current, phase == .active else { return }
        let needle = query
        if position.query != needle { wire.view?.selectNone() }
        if needle.isEmpty {
            position = SearchPosition()
            return
        }
        pendingSteps = delta
        search = Task { @MainActor in
            defer {
                // A replacement task owns the state once this one is cancelled.
                if !Task.isCancelled {
                    search = nil
                    scanning = nil
                    pendingSteps = 0
                }
            }
            do {
                if delta == 0 && position.query != needle {
                    try await Task.sleep(for: .milliseconds(140))
                }
                try Task.checkCancellation()
                guard let terminal = wire.view else { return }
                scanning = needle
                let model = terminal.getTerminal()
                var retry = false
                while !Task.isCancelled, wire.view === terminal, terminal.getTerminal() === model, query == needle {
                    if let result = try await model.findIncrementally(needle, limit: 1000, allowOutput: retry) {
                        guard !Task.isCancelled, wire.view === terminal,
                              terminal.getTerminal() === model, query == needle else { return }
                        if let match = position.move(pendingSteps, query: needle, matches: result.matches,
                                                     truncated: result.truncated) {
                            terminal.revealSearchMatch(match)
                        } else {
                            terminal.selectNone()
                        }
                        return
                    }
                    // Wait briefly for bursts. A continuously advancing log
                    // gets a validated retry without needing a quiet interval.
                    try await Task.sleep(for: .milliseconds(retry ? 750 : 140))
                    retry = true
                }
            } catch is CancellationError {
                return
            } catch {
                wire.view?.selectNone()
            }
        }
    }
}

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
    static let shared = ShortcutRoute()
    @Published var request: Request?
    struct Request: Equatable {
        let id = UUID()
        let host: UUID?
    }
}

struct OpenServerIntent: AppIntent {
    static var title: LocalizedStringResource = "Open SSH Host"
    static var openAppWhenRun = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title:"Host") var host: SavedServer
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$host)") }
    @MainActor func perform() async throws -> some IntentResult {
        ShortcutRoute.shared.request = .init(host:host.id)
        return .result()
    }
}

struct QuickConnectIntent: AppIntent {
    static var title: LocalizedStringResource = "New SSH Connection"
    static var openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        ShortcutRoute.shared.request = .init(host:nil)
        return .result()
    }
}

struct MothShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent:OpenServerIntent(),phrases:["Open a host in \(.applicationName)"],shortTitle:"Open SSH Host",systemImageName:"server.rack")
        AppShortcut(intent:QuickConnectIntent(),phrases:["New connection in \(.applicationName)"],shortTitle:"New SSH Connection",systemImageName:"terminal")
    }
}

// SwiftUI overlays sit below presented sheets. Keep a non-key window in the
// same scene so the snapshot also covers editors and connection details.
private struct SwitcherCover: UIViewRepresentable {
    let palette: Palette

    final class Anchor: UIView {
        private weak var scene: UIWindowScene?
        private var cover: UIWindow?
        var palette: Palette?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // A full-screen presentation can temporarily detach the anchor.
            guard let next = window?.windowScene, scene !== next else { return }
            stop()
            scene = next
            let center = NotificationCenter.default
            center.addObserver(self,selector:#selector(show),name:UIScene.willDeactivateNotification,object:next)
            center.addObserver(self,selector:#selector(show),name:UIScene.didEnterBackgroundNotification,object:next)
            center.addObserver(self,selector:#selector(hide),name:UIScene.didActivateNotification,object:next)
            if next.activationState != .foregroundActive { show() }
        }

        @objc private func show() {
            guard cover == nil, let scene, let palette else { return }
            let window = UIWindow(windowScene:scene)
            window.windowLevel = .alert + 1
            window.overrideUserInterfaceStyle = palette.light ? .light : .dark
            window.isUserInteractionEnabled = false
            window.accessibilityElementsHidden = true
            window.backgroundColor = UIColor(rgb:palette.background)
            window.rootViewController = UIHostingController(rootView:
                palette.paper.ignoresSafeArea().overlay(Text(verbatim:"Moth").foregroundStyle(palette.text)))
            cover = window
            window.isHidden = false
        }

        @objc private func hide() {
            cover?.isHidden = true
            cover = nil
        }

        func stop() {
            NotificationCenter.default.removeObserver(self)
            hide()
            scene = nil
        }
    }

    func makeUIView(context:Context) -> Anchor {
        let anchor = Anchor()
        anchor.palette = palette
        return anchor
    }

    func updateUIView(_ view:Anchor,context:Context) { view.palette = palette }
    static func dismantleUIView(_ view:Anchor,coordinator:()) { view.stop() }
}
