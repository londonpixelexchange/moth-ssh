import SwiftUI
import CoreSpotlight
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

/// Live views stay owned by Client. Search and keyboard routing must never
/// keep a closed connection, its credentials or scrollback alive.
@MainActor final class SessionDirectory: ObservableObject {
    private let entries = NSMapTable<NSUUID,Wire>.strongToWeakObjects()
    func attach(_ wire:Wire,to id:UUID) { entries.setObject(wire,forKey:id as NSUUID) }
    func detach(_ id:UUID) { entries.removeObject(forKey:id as NSUUID) }
    func wire(_ id:UUID) -> Wire? { entries.object(forKey:id as NSUUID) }
    @Published var managing = false
    @Published var choosingTargets = false
    @Published var broadcast:BroadcastGroup?
    func live(_ ids:Set<UUID>) -> [UUID:UUID] {
        var valid = [UUID:UUID]()
        for id in ids {
            if let wire = wire(id), wire.readyForInput, SessionText.canConfirm(wire.endpoint) { valid[id] = wire.generation }
        }
        return valid
    }
    func route(_ data:ArraySlice<UInt8>,from id:UUID) -> Bool {
        guard let group = broadcast else { return false }
        guard group.valid(source:id,live:live(Set(group.members.keys))),
              wire(id)?.visible == true, UIApplication.shared.applicationState == .active,
              TerminalInput(count:data.count) == .send else {
            broadcast = nil
            return true
        }
        let bytes = Array(data)
        for target in group.members.keys {
            guard let receiver = wire(target), receiver.generation == group.members[target], receiver.readyForInput else {
                broadcast = nil
                return true
            }
            receiver.write(bytes)
            if !receiver.readyForInput { broadcast = nil; break }
        }
        return true
    }
    @Published var findAll = false
    @Published var jump: SearchJump?
}

struct SearchJump: Identifiable, Equatable {
    let id = UUID()
    let tab: UUID
    let generation: UUID
    let query: String
    let match: TerminalSearchMatch
}

struct Workspace: View {
    @StateObject private var route = ShortcutRoute()
    @EnvironmentObject var library: Library
    @EnvironmentObject private var boards:Boards
    @EnvironmentObject private var layouts:WorkspaceStore
    @EnvironmentObject private var serverIndex:ServerIndex
    @State private var routingError = ""
    @StateObject private var tabs:Tabs
    private let layoutID:UUID?
    @State private var openedLayout=false

    init(layoutID:UUID?=nil) {
        self.layoutID=layoutID
        _tabs=StateObject(wrappedValue:layoutID == nil ? Tabs.forWindow() : Tabs(persistent:false))
    }
    @StateObject private var sessions = SessionDirectory()
    @Environment(\.scenePhase) private var phase
    @AppStorage("privacy.hideSwitcher") private var hideSwitcher = false
    @AppStorage("session.restore") private var restore = true
    @Environment(\.colorScheme) var system
    @AppStorage("appearance.palette") var choice = "moth-dark"
    @State private var showingServers = Workspace.startsInLibrary
    @State private var sidebar = false
    @State private var splitAnchor:UUID?
    @State private var splitStacked=false
    @State private var picker:Placement?
    @State private var allowSplit=false

    private func chooseSession(_ mode:Placement,wide:Bool) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
        allowSplit=wide
        picker=mode
    }

    private func startSession(_ placement:Placement,_ host:Host?,_ existing:UUID?) {
        picker=nil
        let anchor=tabs.selected
        if existing==nil {
            guard tabs.items.count<6 else {return}
            tabs.openFromUI(host:host)
        }
        if placement != .tab {
            sidebar=false
            let target=existing ?? tabs.selected
            tabs.splitRight(target,beside:anchor,stacked:placement == .below || placement == .above)
            if placement == .above || placement == .left {tabs.place(target,replacing:anchor)}
        }
    }

    @State private var dragScope = UUID().uuidString
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @State private var mounted = !Workspace.startsInLibrary
    private static var startsInLibrary: Bool {
        #if targetEnvironment(simulator) && DEBUG
        let process = ProcessInfo.processInfo
        if process.environment["MOTH_LOCAL_PIN"] != nil || process.environment["MOTH_MODE_PREVIEW"] != nil ||
            process.arguments.contains(where:{ $0.hasSuffix("Preview") || $0 == "-KeyDesign" }) { return false }
        #endif
        return true
    }

    private func openLayout(_ layout:SavedWorkspace) { openLayout(layout,handoff:nil) }

    private func openLayout(_ layout:SavedWorkspace,handoff:String?) {
        sessions.managing = false
        sessions.broadcast = nil
        do {
            try tabs.restore(layout,hosts:library.hosts,unmounted:!mounted,handoff:handoff)
            mounted = true
            showingServers = false
        } catch Tabs.OpenError.full {
            routingError = String(localized:"Close a tab to open another connection.")
        } catch { routingError = String(localized:"Saved host unavailable.") }
    }

    private func leaveLibrary(_ host: Host?) {
        if !mounted && tabs.items.count == 1 && tabs.record(tabs.selected) == nil {
            tabs.items[0].startingHost = host
        } else {
            guard tabs.items.count < 6 else {
                routingError = String(localized:"Close a tab to open another connection.")
                return
            }
            let anchor = tabs.selected
            tabs.openFromUI(host:host)
            if showingServers, splitAnchor == anchor, tabs.pair == nil {
                tabs.splitRight(tabs.selected,beside:anchor,stacked:splitStacked)
            }
        }
        mounted = true
        showingServers = false
    }

    private func backToServers(_ id: UUID, active: Bool) {
        guard id == tabs.selected else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to:nil, from:nil, for:nil)
        splitAnchor = nil
        if !active && tabs.record(id) == nil {
            if tabs.pair?.right == id { splitAnchor = tabs.pair?.left;splitStacked=tabs.pair?.vertical==true }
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
        sessions.detach(tab.id)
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
        content(palette).environmentObject(tabs)
            .environmentObject(sessions)
            .background { WindowAnchor(route:route).frame(width:0,height:0) }
            .onAppear {
                route.tabs=tabs
                route.sessions=sessions
                route.boards=boards
                route.activate()
                if !openedLayout,let layoutID {
                    openedLayout=true
                    if let layout=layouts.items.first(where:{$0.id==layoutID}) { openLayout(layout) }
                    else { routingError=String(localized:"Saved host unavailable.") }
                }
            }
            .sheet(item:$picker) { mode in
                NewSessionPicker(hosts:library.hosts,tabs:tabs,wide:allowSplit,placement:mode,open:startSession)
            }
            .sheet(item:$route.confirmation) { CommandPreview(approval:$0) }
            .onChange(of:phase) {
                if phase == .active { route.activate() }
                else { route.cancelConfirmation(); sessions.broadcast = nil; sessions.choosingTargets = false }
            }
            .onChange(of:showingServers) {
                sessions.broadcast = nil
                if !showingServers { splitAnchor = nil }
            }
            .onChange(of:tabs.selected) { sessions.broadcast = nil; sessions.choosingTargets = false }
            .onChange(of:tabs.items.filter(\.online).map(\.id)) {
                if let group = sessions.broadcast,
                   !group.valid(source:tabs.selected,live:sessions.live(Set(group.members.keys))) { sessions.broadcast = nil }
            }
            .onChange(of:sessions.findAll) { if sessions.findAll { sessions.broadcast = nil } }
            .onChange(of:sessions.managing) { if sessions.managing { sessions.broadcast = nil } }
            .sheet(isPresented:$sessions.managing) {
                LayoutManager(store:layouts,tabs:tabs,hosts:library.hosts,open:openLayout)
            }
            .sheet(item:$route.macro) { request in
                VariablePrompt(endpoint:request.endpoint,macro:request.macro) { expanded in
                    request.reply.yield(expanded)
                    request.reply.finish()
                }.onDisappear { request.reply.finish() }
            }
            .sheet(isPresented:$sessions.choosingTargets) {
                BroadcastPicker(tabs:tabs,sessions:sessions)
            }
            .sheet(isPresented:$sessions.findAll) {
                WorkspaceSearch(tabs:tabs,sessions:sessions)
            }
            // Match UIKit presentation backgrounds to the SwiftUI palette.
            // The system theme must continue to follow device appearance.
            .preferredColorScheme(choice == "system" ? nil : (palette.light ? .light : .dark))
            .tint(palette.tint)
            .onContinueUserActivity("dev.getmoth.ssh.tmux") { activity in
                guard let info=activity.userInfo,let session=info["session"] as? String,
                      let name=info["host"] as? String,let user=info["user"] as? String,
                      let port=info["port"] as? String,session.utf8.count<=64 else {return}
                let candidates=library.hosts.filter {
                    let address=$0.address
                    return address.host==name && address.user==user && address.port==port &&
                        address.hops.isEmpty && address.sshSession(restoring:session)==session
                }
                guard candidates.count==1,let host=candidates.first else {
                    routingError=String(localized:"Saved host unavailable.")
                    return
                }
                openLayout(SavedWorkspace(name:"Handoff",hosts:[host.id],selection:0,panes:[]),handoff:session)
            }
            .onOpenURL { url in
                // A widget URL can be opened by any application. Only restore
                // an inactive draft or focus a tab. Never initiate a login.
                guard let key = FavouriteLink.key(url) else { return }
                let match = FavouriteLink.uniqueMatch(key,in:library.hosts) { $0.favourite ? $0.name : nil }
                sessions.broadcast=nil
                if let item = match {
                    openLayout(SavedWorkspace(name:"Moth",hosts:[item.id],selection:0,panes:[]))
                } else {
                    filter="Favourites"
                    folder=nil
                    query=""
                    showingServers=true
                }
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                // A search result can reveal a server, never start a login.
                guard let value = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                      let id = UUID(uuidString:value),
                      let host = library.hosts.first(where:{ $0.id == id }),
                      serverIndex.contains(SearchListing(host)) else { return }
                sessions.broadcast = nil
                filter = "All"
                folder = nil
                query = host.name
                showingServers = true
            }
            .onChange(of:restore) { tabs.persist() }
            .alert("Could not update restored tabs",isPresented:$tabs.saveError) { Button("OK") {} }
            .onChange(of: route.request, initial: true) {
                guard let request = route.request else { return }
                route.request = nil
                sessions.broadcast = nil
                route.cancelConfirmation()
                if let id = request.workspace {
                    if let layout = layouts.items.first(where:{ $0.id == id }) { openLayout(layout) }
                    else { routingError = String(localized:"Saved host unavailable.") }
                    return
                }
                let host = library.hosts.first { $0.id == request.host }
                if request.host != nil && host == nil { routingError = String(localized:"Saved host unavailable."); return }
                leaveLibrary(host)
            }
            .alert(showingServers ? "Servers" : "Shortcuts",isPresented:Binding(get:{ !routingError.isEmpty },set:{ if !$0 { routingError = "" } })) { Button("OK") {} } message: { Text(routingError) }
            .background {
                if hideSwitcher { SwitcherCover(palette:palette).frame(width:0,height:0) }
            }

    }

    private func content(_ palette:Palette) -> some View {
        ZStack {
            if mounted {
                GeometryReader { geometry in
                    let layout = WorkspaceLayout(width:geometry.size.width,regular:horizontalSize == .regular)
                    HStack(spacing:0) {
                        if layout.wide && sidebar && tabs.pair == nil && !showingServers {
                            serverSidebar.frame(width:layout.sidebarWidth)
                            Divider()
                        }
                        VStack(spacing:0) { clients(palette, layout:layout, size:geometry.size) }
                            .frame(maxWidth:.infinity,maxHeight:.infinity)
                    }
                }
                    .background(palette.paper.ignoresSafeArea())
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
        }
    }

    private var sidebarBinding: Binding<Bool> {
        Binding(get:{ sidebar }, set:{ visible in
            if visible && tabs.pair != nil { tabs.toggleSplit() }
            sidebar = visible
        })
    }

    private var serverSidebar: some View {
        let grouped = Dictionary(grouping:library.hosts,by:\.group)
        return List {
            Button("Quick Connect",systemImage:"bolt.fill") { leaveLibrary(nil) }
                .disabled(tabs.items.count >= 6)
            ForEach(grouped.keys.sorted(), id:\.self) { group in
                Section {
                    ForEach(grouped[group] ?? []) { host in
                        let existing = tabs.connectionTab(for:host,includePending:true)
                        HStack(spacing:0) {
                            Button {
                                if let existing { tabs.selectFromStrip(existing.id) }
                                else { leaveLibrary(host) }
                            } label: {
                                VStack(alignment:.leading) {
                                    Text(verbatim:host.name).font(.headline)
                                    Text(verbatim:host.endpoint).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }.lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .disabled(existing == nil && tabs.items.count >= 6)
                                .accessibilityAddTraits(existing?.id == tabs.selected ? .isSelected : [])
                            if let existing {
                                Image(systemName:existing.id == tabs.selected ? "checkmark.circle.fill" : "rectangle.on.rectangle")
                                    .padding(.leading,6)
                                    .accessibilityHidden(true)
                            }
                        }.contextMenu {
                            sessionDestinations(host)
                        }
                        if existing != nil {
                            Menu { sessionDestinations(host) } label:{
                                Label("New session",systemImage:"plus").font(.subheadline)
                                    .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                            }.disabled(tabs.items.count >= 6)
                        }
                    }
                } header: {
                    if group.isEmpty { Text("Unfiled") } else { Text(verbatim:group) }
                }
            }
        }
        .listStyle(.sidebar)
        .contentMargins(.horizontal,16,for:.scrollContent)
        .contentMargins(.top,16,for:.scrollContent)
    }

    @ViewBuilder private func sessionDestinations(_ host:Host) -> some View {
        Group {
            Button("New tab",systemImage:"plus.rectangle.on.rectangle") {startSession(.tab,host,nil)}
            splitDestinations {startSession($0,host,nil)}
        }.disabled(tabs.items.count >= 6)
    }

    @ViewBuilder private func splitDestinations(_ select:@escaping (Placement)->Void) -> some View {
        Button("Split left",systemImage:"rectangle.lefthalf.filled") {select(.left)}
        Button("Split right",systemImage:"rectangle.righthalf.filled") {select(.right)}
        Button("Split above",systemImage:"rectangle.tophalf.filled") {select(.above)}
        Button("Split below",systemImage:"rectangle.bottomhalf.filled") {select(.below)}
    }

    @ViewBuilder private func clients(_ palette:Palette, layout:WorkspaceLayout, size:CGSize) -> some View {
        let wide = layout.wide
        if let group = sessions.broadcast {
            HStack {
                Image(systemName:"antenna.radiowaves.left.and.right")
                Text("Broadcast input").bold()
                Text(verbatim:String(group.members.count))
                Spacer()
                Button("Stop") { sessions.broadcast = nil }
                    .buttonStyle(.borderedProminent).tint(.red).keyboardShortcut(.cancelAction)
            }.padding(.horizontal).frame(minHeight:48).background(.red.opacity(0.22))
        }
        // Keep tab switching available without spending a second toolbar row.
        let compactTabs = !wide && tabs.items.count > 1 && size.width > size.height && size.height < 500
            && tabs.items.contains { $0.id == tabs.selected && $0.state.reservesKeyboard }
        if wide || (tabs.items.count > 1 && !compactTabs) {
            HStack(spacing:0) {
                strip(palette,wide:wide)
                if wide, tabs.items.count < 6 {
                    Button { chooseSession(.tab,wide:true) } label: {
                        Image(systemName:"plus").frame(width:44,height:44).contentShape(Rectangle())
                    }.accessibilityLabel("New session")
                }
                if wide { layoutControls(palette) }
            }.padding(.horizontal,wide ? 12 : 0).background(palette.paper)
                .dropDestination(for:String.self) { values,_ in
                    dropOnStrip(values,target:nil)
                }
        }
        GeometryReader { area in
            let pair = layout.visiblePair(tabs.pair)
            let stacked=pair?.vertical==true
            let extent=stacked ? area.size.height : area.size.width
            let leading=pair?.leftWidth(in:extent) ?? extent
            ZStack(alignment:.topLeading) {
                ForEach(tabs.items) { item in
                    let second=pair?.right == item.id
                    let span=second ? max(0,extent-leading-2) : leading
                    let width=stacked ? area.size.width : span
                    let height=stacked ? span : area.size.height
                    let current = item.id == tabs.selected
                    let visible = current || pair?.contains(item.id) == true
                    Client(startingHost:item.startingHost,tab:item.id,current:current && !showingServers,paneVisible:visible && !showingServers,
                           systemDark:system == .dark,sidebar:wide ? sidebarBinding : nil,
                           split:pair != nil,paneToken:dragScope + "pane:" + item.id.uuidString,compactTabs:compactTabs,paneSize:CGSize(width:width,height:height),workspaceWidth:extent,newSession:{chooseSession(.tab,wide:wide)},backToServers:backToServers,closeTab:{ closeTab(item) })
                        .environment(\.horizontalSizeClass,pair == nil && area.size.width >= 600 ? horizontalSize : .compact)
                        .frame(width:max(0,width),height:max(0,height))
                        .clipped()
                        .allowsHitTesting(current)
                        .accessibilityHidden(!current)
                        .overlay {
                            if visible && !current {
                                Button { tabs.selectFromStrip(item.id) } label: {
                                    Rectangle().fill(.clear).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityLabel(Text(verbatim:item.sessionTitle ?? item.title))
                            }
                        }
                        .overlay(alignment:.top) {
                            if current && pair != nil { palette.tint.frame(height:2).allowsHitTesting(false) }
                        }
                        .dropDestination(for:String.self) { values,_ in
                            guard visible, wide, values.count == 1,
                                  let source = tabs.items.first(where:{
                                      dragScope + $0.id.uuidString == values.first ||
                                      (pair?.contains($0.id) == true && dragScope + "pane:" + $0.id.uuidString == values.first)
                                  }),
                                  source.id != item.id else { return false }
                            if pair == nil {
                                sidebar = false
                                tabs.splitRight(source.id)
                            } else { tabs.place(source.id,replacing:item.id) }
                            return true
                        }
                        .opacity(visible ? 1 : 0).allowsHitTesting(visible)
                        .accessibilityHidden(!visible)
                        .offset(x:second && !stacked ? leading+2 : 0,y:second && stacked ? leading+2 : 0)
                }
                if let pair {
                    PaneDivider(pair:pair,width:extent,palette:palette) { tabs.resize(pair,share:$0) }
                        .id(pair.left)
                }
            }
        }
    }

    private func dropOnStrip(_ values:[String],target:UUID?) -> Bool {
        guard values.count == 1, let token = values.first else { return false }
        if let source = tabs.items.first(where:{ dragScope + $0.id.uuidString == token }) {
            guard let destination = target ?? tabs.items.last?.id else { return false }
            tabs.moveTab(source.id,to:destination)
            return true
        }
        guard let pair = tabs.pair,
              let id = [pair.left,pair.right].first(where:{ dragScope + "pane:" + $0.uuidString == token }) else { return false }
        if let target { tabs.moveTab(id,to:target) }
        tabs.showAsTab(id)
        return true
    }

    @ViewBuilder private func layoutControls(_ palette:Palette) -> some View {
        if let pair = tabs.pair {
            Button {tabs.changeAxis()} label:{
                Image(systemName:pair.vertical ? "rectangle.split.2x1" : "rectangle.split.1x2")
                    .frame(width:44,height:44).contentShape(Rectangle())
            }.accessibilityLabel(pair.vertical ? Text("Split right") : Text("Split below"))
            Button {
                guard tabs.pair == pair else { return }
                tabs.place(tabs.selected,replacing:tabs.selected == pair.left ? pair.right : pair.left)
            } label: {
                Image(systemName:pair.vertical ? "arrow.up.arrow.down" : "arrow.left.arrow.right").frame(width:44,height:44).contentShape(Rectangle())
            }.accessibilityLabel("Move")
            Button {
                tabs.showAsTab(tabs.selected)
            } label: {
                Image(systemName:"arrow.up.left.and.arrow.down.right").frame(width:44,height:44).contentShape(Rectangle())
            }.accessibilityLabel("Open in new tab")
        } else {
            Button {chooseSession(.right,wide:true)} label: {
                Label("Split",systemImage:"rectangle.split.2x1")
                    .font(.subheadline.weight(.medium)).lineLimit(1).fixedSize()
                    .padding(.horizontal,12).frame(minHeight:44).contentShape(Rectangle())
            }.foregroundStyle(palette.tint)
        }
    }

    func strip(_ palette: Palette,wide:Bool) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(tabs.items) { item in
                        HStack(spacing: 0) {
                            Button {
                                tabs.selectFromStrip(item.id)
                            } label: {
                                HStack(spacing: 7) {
                                    if wide, let pair = tabs.pairedTabs, pair.contains(item.id) {
                                        Image(systemName:item.id == pair.left ? "rectangle.lefthalf.filled" : "rectangle.righthalf.filled")
                                            .foregroundStyle(palette.tint).accessibilityHidden(true)
                                    }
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
                        }.overlay {
                            if sessions.broadcast?.members[item.id] != nil {
                                RoundedRectangle(cornerRadius:9).stroke(.red,lineWidth:2).allowsHitTesting(false)
                            }
                        }.contextMenu {
                            if wide {
                                if tabs.pairedTabs?.contains(item.id) == true {
                                    Button("Move left",systemImage:"arrow.left") {tabs.movePane(item.id,stacked:false,first:true)}
                                    Button("Move right",systemImage:"arrow.right") {tabs.movePane(item.id,stacked:false,first:false)}
                                    Button("Move to top",systemImage:"arrow.up") {tabs.movePane(item.id,stacked:true,first:true)}
                                    Button("Move to bottom",systemImage:"arrow.down") {tabs.movePane(item.id,stacked:true,first:false)}
                                    Button("Open in new tab",systemImage:"rectangle.on.rectangle") {
                                        tabs.showAsTab(item.id)
                                    }
                                } else {
                                    splitDestinations { destination in
                                        if item.id == tabs.selected {chooseSession(destination,wide:true)}
                                        else {startSession(destination,nil,item.id)}
                                    }
                                }
                            }
                        }.modifier(TabDrag(enabled:tabs.items.count > 1,token:dragScope + item.id.uuidString))
                            .dropDestination(for:String.self) { values,_ in
                                dropOnStrip(values,target:item.id)
                            }
                            .id(item.id).font(.footnote.monospaced())
                            .foregroundStyle(palette.text)
                            .background((wide && tabs.pairedTabs?.contains(item.id) == true ? palette.tint : palette.text)
                                .opacity(item.id == tabs.selected ? 0.22 : 0.06), in: RoundedRectangle(cornerRadius: 9))
                    }
                }.padding(.horizontal, 8).padding(.vertical, 1)
            }.background(palette.paper)
                .onChange(of: tabs.selected, initial:true) { reader.scrollTo(tabs.selected, anchor: .center) }
        }
    }
}

struct TabDrag: ViewModifier {
    let enabled: Bool
    let token: String
    @ViewBuilder func body(content:Content) -> some View {
        if enabled { content.draggable(token) } else { content }
    }
}

struct MatchRail: View {
    let wire: Wire
    let marks: SearchMarks
    let tint: SwiftUI.Color
    var body: some View {
        if !marks.rows.isEmpty {
            TimelineView(.periodic(from:.now,by:1)) { _ in
                if let model = wire.view?.getTerminal() {
                    let top = model.historyTop, count = model.historyRows
                    Canvas { context, size in
                        guard size.height > 4 else { return }
                        func draw(_ row:Int, active:Bool) {
                            guard let fraction = marks.fraction(for:row,top:top,count:count) else { return }
                            let y = 2 + fraction * (size.height - 4)
                            let rect = CGRect(x:active ? 0 : 4,y:y - (active ? 2 : 1),
                                              width:active ? 9 : 5,height:active ? 4 : 2)
                            context.fill(Path(roundedRect:rect,cornerRadius:1),
                                         with:.color(active ? .orange : tint))
                        }
                        for row in marks.rows { draw(row,active:false) }
                        if let selected = marks.selected { draw(selected,active:true) }
                    }.frame(width:9)
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct SessionAction: Identifiable {
    let title: String
    let icon: String
    let perform: () -> Void
    var id: String { icon }
    init(_ title:String,_ icon:String,_ perform:@escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.perform = perform
    }
}

// Handle navigation on the first responder so the text field cannot swallow Escape.
private struct PaletteField: UIViewRepresentable {
    @Binding var query:String
    let cancel:() -> Void
    let move:(Bool) -> Void
    let submit:() -> Void

    final class Field: UITextField, UITextFieldDelegate {
        var actions:PaletteField?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { becomeFirstResponder() }
        }
        override var keyCommands:[UIKeyCommand]? {
            let cancel = UIKeyCommand(input:".",modifierFlags:.command,action:#selector(navigate(_:)))
            cancel.wantsPriorityOverSystemBehavior = true
            guard markedTextRange == nil else { return [cancel] }
            return [cancel] + [UIKeyCommand.inputEscape,UIKeyCommand.inputUpArrow,UIKeyCommand.inputDownArrow].map {
                let key = UIKeyCommand(input:$0,modifierFlags:[],action:#selector(navigate(_:)))
                key.wantsPriorityOverSystemBehavior = true
                return key
            }
        }
        @objc func navigate(_ key:UIKeyCommand) {
            guard isFirstResponder else { return }
            if key.input == UIKeyCommand.inputEscape || key.input == "." { actions?.cancel() }
            else if markedTextRange == nil { actions?.move(key.input == UIKeyCommand.inputUpArrow) }
        }
        override func pressesBegan(_ presses:Set<UIPress>, with event:UIPressesEvent?) {
            if markedTextRange == nil, presses.contains(where:{ $0.key?.keyCode == .keyboardEscape }) {
                actions?.cancel()
                return
            }
            super.pressesBegan(presses,with:event)
        }
        @objc func changed() { actions?.query = text ?? "" }
        func textFieldShouldReturn(_ textField:UITextField) -> Bool {
            actions?.submit()
            return false
        }
    }
    func makeUIView(context:Context) -> Field {
        let field = Field()
        field.placeholder = String(localized:"Command palette")
        field.accessibilityLabel = field.placeholder
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.font = .preferredFont(forTextStyle:.body)
        field.adjustsFontForContentSizeCategory = true
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        field.delegate = field
        field.addTarget(field,action:#selector(Field.changed),for:.editingChanged)
        return field
    }
    func updateUIView(_ field:Field,context:Context) {
        field.actions = self
        if field.text != query && field.markedTextRange == nil { field.text = query }
    }
    static func dismantleUIView(_ field:Field,coordinator:()) { field.actions = nil }
}

struct SessionPalette: View {
    let actions: [SessionAction]
    let choose: (SessionAction) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = PaletteSearch()
    private var matches: [SessionAction] { actions.filter { search.matches($0.title) } }

    var body: some View {
        NavigationStack {
            VStack(spacing:0) {
                HStack {
                    Image(systemName:"magnifyingglass").accessibilityHidden(true)
                    PaletteField(query:$search.query, cancel:{ dismiss() }, move:{ backwards in
                        search.step(backwards:backwards,count:matches.count)
                    }, submit:{
                        let results = matches
                        if results.indices.contains(search.index) { choose(results[search.index]) }
                    })
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                        .frame(minHeight:44)
                }.padding(.horizontal).padding(.top,12)
                ScrollViewReader { reader in
                    let results = matches
                    List(results) { action in
                        let selected = results.indices.contains(search.index) && results[search.index].id == action.id
                        Button { choose(action) } label: {
                            Label(action.title,systemImage:action.icon).frame(minHeight:44)
                        }
                        .listRowInsets(EdgeInsets(top:2,leading:16,bottom:2,trailing:16))
                        .listRowBackground(selected ? SwiftUI.Color.accentColor.opacity(0.14) : SwiftUI.Color.clear)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(action.id)
                    }.listStyle(.plain)
                        .overlay {
                            if results.isEmpty { Text("No matches").foregroundStyle(.secondary) }
                        }
                        .onChange(of:search.index) {
                            if results.indices.contains(search.index) { reader.scrollTo(results[search.index].id) }
                        }
                        .onChange(of:results.map(\.id)) { search = PaletteSearch(query:search.query) }
                }
            }
        }.presentationDetents([.medium,.large])
    }
}

private struct BroadcastPicker:View {
    @ObservedObject var tabs:Tabs
    @ObservedObject var sessions:SessionDirectory
    @State private var extras = Set<UUID>()
    @State private var confirmation:BroadcastGroup?
    @Environment(\.dismiss) private var dismiss

    private func name(_ tab:Tab) -> String {
        let number = (tabs.items.firstIndex { $0.id == tab.id } ?? 0) + 1
        return String(number) + " · " + (sessions.wire(tab.id)?.endpoint ?? tab.title)
    }

    var body:some View {
        let targets = extras.union([tabs.selected])
        let proposal = BroadcastGroup(source:tabs.selected,selected:targets,live:sessions.live(targets))
        NavigationStack {
            List(tabs.items.filter(\.online)) { item in
                Button {
                    if !extras.insert(item.id).inserted { extras.remove(item.id) }
                } label: {
                    HStack {
                        Text(verbatim:name(item)).font(.body.monospaced())
                        Spacer()
                        if targets.contains(item.id) { Image(systemName:"checkmark") }
                    }
                }.disabled(item.id == tabs.selected)
                    .accessibilityAddTraits(targets.contains(item.id) ? .isSelected : [])
            }
            .navigationTitle("Broadcast input").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Next") { confirmation = proposal }.disabled(proposal == nil)
                }
            }
            .alert("Broadcast input",isPresented:Binding(get:{ confirmation != nil },
                set:{ if !$0 { confirmation = nil } }),presenting:confirmation) { group in
                Button("Broadcast input",role:.destructive) {
                    guard group.valid(source:tabs.selected,live:sessions.live(Set(group.members.keys))),
                          UIApplication.shared.applicationState == .active else { return }
                    sessions.broadcast = group
                    dismiss()
                }
                Button("Cancel",role:.cancel) {}
            } message: { group in
                Text(verbatim:tabs.items.filter { group.members[$0.id] != nil }.map(name).joined(separator:"\n"))
            }
        }
    }
}

private struct WorkspaceSearch:View {
    @ObservedObject var tabs:Tabs
    @ObservedObject var sessions:SessionDirectory
    @State private var query = ""
    @State private var results = [UUID:[SearchJump]]()
    @State private var scanning = false
    @Environment(\.scenePhase) private var phase
    @FocusState private var editing:Bool

    private struct Request:Equatable {
        let query:String
        let tabs:[UUID]
        let active:Bool
    }

    var body:some View {
        NavigationStack {
            List {
                TextField("Find in scrollback",text:$query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().focused($editing)
                if scanning { ProgressView() }
                else if !query.isEmpty && results.isEmpty { Text("No matches").foregroundStyle(.secondary) }
                ForEach(tabs.items) { item in
                    if let hits = results[item.id], hits.first?.query == query {
                        Section {
                            ForEach(hits) { hit in
                                Button {
                                    guard sessions.wire(item.id)?.generation == hit.generation else { return }
                                    sessions.findAll = false
                                    tabs.selectFromStrip(item.id)
                                    sessions.jump = hit
                                } label: {
                                    HStack {
                                        Text(verbatim:String(hit.match.startRow + 1))
                                            .monospacedDigit().foregroundStyle(.secondary)
                                        Text(verbatim:sessions.wire(item.id)?.view?.getTerminal()
                                            .searchPreview(hit.match) ?? hit.query)
                                            .font(.body.monospaced()).lineLimit(2)
                                    }
                                }
                            }
                        } header: {
                            Text(verbatim:(item.sessionTitle ?? item.title) + " · " + String(hits.count))
                        }
                    }
                }
            }
            .navigationTitle("Open tabs").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { sessions.findAll = false }.keyboardShortcut(.cancelAction) }
            .onAppear { editing = true }
            .task(id:Request(query:query,tabs:tabs.items.map(\.id),active:phase == .active)) {
                results = [:]
                let needle = query
                scanning = !needle.isEmpty && phase == .active
                guard scanning else { return }
                defer { if !Task.isCancelled { scanning = false } }
                do {
                    try await Task.sleep(for:.milliseconds(180))
                    for item in tabs.items {
                        try Task.checkCancellation()
                        guard let wire = sessions.wire(item.id), let model = wire.view?.getTerminal() else { continue }
                        let generation = wire.generation
                        var snapshot = try await model.findIncrementally(needle,limit:1000,allowOutput:true)
                        if snapshot == nil {
                            try await Task.sleep(for:.milliseconds(100))
                            snapshot = try await model.findIncrementally(needle,limit:1000,allowOutput:true)
                        }
                        try Task.checkCancellation()
                        guard let snapshot, !snapshot.matches.isEmpty, generation == wire.generation,
                              wire.view?.getTerminal() === model, query == needle else { continue }
                        results[item.id] = snapshot.matches.reversed().map {
                            SearchJump(tab:item.id,generation:generation,query:needle,match:$0)
                        }
                    }
                } catch { return }
            }
        }
    }
}

struct FindBar: View {
    @Environment(\.scenePhase) private var phase
    let wire: Wire
    let current: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Binding var marks: SearchMarks
    let jump:SearchJump?
    @Environment(\.dynamicTypeSize) private var typeSize
    let close: () -> Void
    @State private var query = ""
    @State private var position = SearchPosition<TerminalSearchMatch>()
    @State private var search: Task<Void, Never>?
    @State private var pendingSteps = 0
    @State private var scanning: String?
    @FocusState private var editing: Bool
    var body: some View {
        Group {
            let stacked = horizontalSize != .regular || typeSize.isAccessibilitySize
            let layout = stacked ? AnyLayout(VStackLayout(spacing:4)) : AnyLayout(HStackLayout(spacing:12))
            layout {
                HStack(spacing:8) {
                    Image(systemName:"magnifyingglass").accessibilityHidden(true)
                    TextField("Find in scrollback", text:$query)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().focused($editing)
                        .submitLabel(.search).onSubmit { find(1) }
                        .onChange(of:current && phase == .active ? query : nil,initial:true) { find(0) }
                    if !query.isEmpty {
                        Button { query = ""; editing = true } label: {
                            Label("Clear form",systemImage:"xmark.circle.fill").frame(width:44,height:44)
                        }
                    }
                }.padding(.leading,12).frame(minHeight:44)
                    .background(.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:12))
                HStack(spacing:12) {
                    Text(verbatim:position.query == query && scanning == nil ? position.counter : "…")
                        .font(.subheadline.monospacedDigit().weight(.medium))
                        .lineLimit(1).minimumScaleFactor(0.75)
                    if stacked { Spacer(minLength:0) }
                    HStack(spacing:0) {
                        Button { find(-1) } label: {
                            Label("Previous",systemImage:"chevron.up").frame(width:48,height:44).contentShape(Rectangle())
                        }
                        Divider().frame(height:20)
                        Button { find(1) } label: {
                            Label("Next",systemImage:"chevron.down").frame(width:48,height:44).contentShape(Rectangle())
                        }
                    }.background(.primary.opacity(0.08),in:Capsule()).disabled(query.isEmpty)
                    Button(action:close) {
                        Label("Close",systemImage:"xmark").frame(width:44,height:44).contentShape(Circle())
                    }.keyboardShortcut(current ? .cancelAction : nil)
                }
            }.labelStyle(.iconOnly)
        }
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .padding(.horizontal,10).padding(.vertical,4)
            .onChange(of:current,initial:true) { editing = current }
            .onChange(of:jump,initial:true) {
                guard current, let jump, jump.generation == wire.generation else { return }
                position = SearchPosition()
                position.focus(jump.match,query:jump.query)
                if query == jump.query { find(0) } else { query = jump.query }
            }
            .onDisappear {
                cancelSearch()
                marks = SearchMarks()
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
        if position.query != needle || position.count == 0 { marks = SearchMarks(); wire.view?.selectNone() }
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
                            marks = SearchMarks(rows:result.matches.map(\.startRow), selected:match.startRow)
                            terminal.revealSearchMatch(match)
                        } else {
                            marks = SearchMarks()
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
                marks = SearchMarks()
                wire.view?.selectNone()
            }
        }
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

struct NewTerminalWindow:View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var multiple
    var body:some View {
        if multiple {
            Button("New window",systemImage:"macwindow.badge.plus") { openWindow(id:"terminal") }
        }
    }
}

private struct WindowAnchor:UIViewRepresentable {
    let route:ShortcutRoute
    final class Anchor:UIView {
        weak var route:ShortcutRoute?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { route?.window = window }
        }
    }
    func makeUIView(context:Context) -> Anchor {
        let anchor = Anchor()
        anchor.route = route
        return anchor
    }
    func updateUIView(_ view:Anchor,context:Context) {}
    static func dismantleUIView(_ view:Anchor,coordinator:()) { view.route?.window = nil }
}

// Move only the guide while dragging. Remote PTYs resize once on release.
private enum Placement:String,Identifiable {
    case tab,left,right,above,below
    var id:String {rawValue}
}

private struct NewSessionPicker:View {
    let hosts:[Host]
    @ObservedObject var tabs:Tabs
    let wide:Bool
    @State var placement:Placement
    let open:(Placement,Host?,UUID?)->Void
    @State private var search=""
    @Environment(\.dismiss) private var dismiss
    private var filtered:[Host] {
        hosts.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) ||
            $0.endpoint.localizedCaseInsensitiveContains(search) || $0.group.localizedCaseInsensitiveContains(search) }
    }
    var body:some View {
        NavigationStack {
            List {
                if wide {
                    Picker("Layout",selection:$placement) {
                        Text("New tab").tag(Placement.tab)
                        Text("Split left").tag(Placement.left)
                        Text("Split right").tag(Placement.right)
                        Text("Split above").tag(Placement.above)
                        Text("Split below").tag(Placement.below)
                    }.pickerStyle(.menu)
                }
                Section {
                    Button("Quick Connect",systemImage:"bolt.fill") {open(placement,nil,nil)}
                }.disabled(tabs.items.count>=6)
                Section("Saved servers") {
                    ForEach(filtered) { host in
                        Button {open(placement,host,nil)} label:{
                            HStack {
                                VStack(alignment:.leading,spacing:4) {
                                    Text(verbatim:host.name).font(.headline)
                                    Text(verbatim:[host.group,host.endpoint].filter{!$0.isEmpty}.joined(separator:" · "))
                                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if tabs.connectionTab(for:host,includePending:true) != nil {
                                    Text("Already open").font(.caption).foregroundStyle(.secondary)
                                }
                                Image(systemName:"plus.circle")
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(tabs.items.count>=6)
                    }
                }
                if placement != .tab && tabs.items.count>1 {
                    Section("Open tabs") {
                        ForEach(tabs.items.filter {$0.id != tabs.selected}) { tab in
                            Button {open(placement,nil,tab.id)} label:{Text(verbatim:tab.sessionTitle ?? tab.title)}
                        }
                    }
                }
            }
            .searchable(text:$search)
            .navigationTitle("New session").navigationBarTitleDisplayMode(.inline)
            .toolbar {ToolbarItem(placement:.cancellationAction) {Button("Cancel") {dismiss()}}}
        }
    }
}

private struct PaneDivider:View {
    let pair:Tabs.Pair
    let width:CGFloat
    let palette:Palette
    let commit:(Double)->Void
    @GestureState private var movement:CGFloat?
    @Environment(\.layoutDirection) private var direction

    private func position(_ delta:CGFloat)->CGFloat {
        pair.leftWidth(in:width,translation:!pair.vertical && direction == .rightToLeft ? -delta : delta)
    }

    var body:some View {
        let x=position(movement ?? 0)
        let available=max(1,width-2)
        ZStack {
            Rectangle().fill(movement == nil ? palette.text.opacity(0.22) : palette.tint)
                .frame(width:pair.vertical ? nil : 2,height:pair.vertical ? 2 : nil).allowsHitTesting(false)
            ZStack {
                Capsule().fill(palette.paper).frame(width:pair.vertical ? 54 : 10,height:pair.vertical ? 10 : 54)
                Capsule().fill(palette.tint).frame(width:pair.vertical ? 44 : 4,height:pair.vertical ? 4 : 44)
            }
            .frame(width:pair.vertical ? 76 : 44,height:pair.vertical ? 44 : 76)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:3,coordinateSpace:.global)
                .updating($movement) { value,offset,_ in offset=pair.vertical ? value.translation.height : value.translation.width }
                .onEnded { value in commit(Double(position(pair.vertical ? value.translation.height : value.translation.width)/available)) })
            .onTapGesture(count:2) { commit(0.5) }
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(pair.vertical ? Text("Height") : Text("Width"))
            .accessibilityValue(Text(Double(x/available),format:.percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { change in
                commit(pair.adjusted(in:width,step:change == .increment ? 0.05 : -0.05))
            }
            .accessibilityAction { commit(0.5) }
        }
        .frame(width:pair.vertical ? nil : 44,height:pair.vertical ? 44 : nil)
        .offset(x:pair.vertical ? 0 : x-21,y:pair.vertical ? x-21 : 0)
    }
}
