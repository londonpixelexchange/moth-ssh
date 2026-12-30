import SwiftUI
import CoreSpotlight
import UniformTypeIdentifiers

private struct ServerSearchField: ViewModifier {
    let enabled: Bool
    @Binding var query: String
    let prompt: Text?

    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text:$query,placement:.navigationBarDrawer(displayMode:.always),prompt:prompt)
        } else {
            content
        }
    }
}

struct Hosts: View {
    @EnvironmentObject private var index:ServerIndex
    @EnvironmentObject private var sessions:SessionDirectory
    @EnvironmentObject var library: Library
    @EnvironmentObject var tabs: Tabs
    @Environment(\.dynamicTypeSize) var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.verticalSizeClass) private var verticalSize
    private var compactHeight: Bool { verticalSize == .compact }
    @AppStorage("servers.grid") var grid = true
    @AppStorage("servers.sort") private var sort = "Favourites first"
    @State private var browsing = false
    @State private var discovered: Host?
    @State private var importing = false
    @State private var history: Host?
    @State private var filesHost:Host?
    @EnvironmentObject private var boards: Boards
    @State private var editingKeyboard = false
    @State private var backups = false
    @State private var preferences = false
    @State private var managingKeys = false
    let palette: Palette
    @Binding var query: String
    @Binding var filter: String
    @Binding var folder: String?
    let close: (Tab) -> Void
    @State private var deleting: Host?
    @State private var editing: Host?
    @State private var shortcut: Host?
    @State private var moving: Host?
    @State private var newFolder = ""
    @State private var editingFolder = false
    @State private var originalFolder: String?
    @State private var folderDraft = ""
    let quickConnect: () -> Void
    var showTabs: (() -> Void)? = nil
    let select: (Host) -> Void

    private var groups: [String] { library.groups }

    @ViewBuilder private var emptyActions: some View {
        Button { add() } label: {
            Text("Add server").fontWeight(.semibold)
                .foregroundStyle(Color(UIColor(rgb:KeyColour.accentInk(base:palette.background,accent:palette.accent))))
        }.buttonStyle(.borderedProminent).tint(palette.tint).controlSize(.large)
        Button("Import SSH config",systemImage:"square.and.arrow.down") { importing = true }
    }

    private func editFolder(_ name:String? = nil) {
        originalFolder = name
        folderDraft = name ?? ""
        editingFolder = true
    }

    private func saveFolder() {
        guard let name = library.saveFolder(folderDraft,replacing:originalFolder) else { return }
        if let old = originalFolder {
            if folder == old { folder = name }
        } else {
            folder = nil
            filter = "All"
        }
        query = ""
    }

    private func folderHeading(_ group:String, count:Int) -> some View {
        let canFold = count > 0 && query.isEmpty
        let folded = canFold && library.foldedFolders.contains(group)
        let title = group.isEmpty ? String(localized:"Unfiled") : group
        return HStack(spacing:6) {
            Button {
                library.toggleFolder(group)
            } label: {
                HStack(spacing:8) {
                    if canFold {
                        Image(systemName:folded ? "chevron.forward" : "chevron.down")
                            .font(.caption.bold()).frame(width:12).foregroundStyle(.secondary)
                    }
                    Image(systemName:group.isEmpty ? "tray" : (folded ? "folder.fill" : "folder"))
                    Text(verbatim:title).font(.headline)
                    Text(String(count)).font(.caption.bold()).foregroundStyle(.secondary)
                    Spacer(minLength:0)
                }.frame(minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!canFold)
                .accessibilityRepresentation {
                    if canFold {
                        DisclosureGroup(isExpanded:Binding(get:{ !folded },set:{ expanded in
                            if expanded == folded { library.toggleFolder(group) }
                        })) { EmptyView() } label: { Text(verbatim:title) }
                    } else { Text(verbatim:title) }
                }
            if !group.isEmpty {
                Menu {
                    Button("Rename",systemImage:"pencil") { editFolder(group) }
                    if count == 0 {
                        Button("Delete",systemImage:"trash",role:.destructive) {
                            if library.deleteEmptyFolder(group), folder == group { folder = nil }
                        }
                    }
                } label: {
                    Image(systemName:"ellipsis").frame(width:44,height:44).contentShape(Rectangle())
                }.accessibilityLabel("Edit").accessibilityHint(Text(verbatim:group))
            }
            Button { add(group) } label: {
                Image(systemName:"plus").frame(width:44,height:44).contentShape(Rectangle())
            }.accessibilityLabel("Add server")
        }.padding(.top,compactHeight ? 0 : 4).contentShape(Rectangle())
            .dropDestination(for:String.self) { strings,_ in drop(strings,group:group) }
    }

    private func session(_ host: Host) -> Tab? {
        tabs.connectionTab(for:host)
    }
    private var ordered: [Host] {
        if sort == "Manual" { return library.hosts }
        return library.hosts.sorted {
            if sort == "Last connected" && $0.lastUsed != $1.lastUsed { return ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
            if sort == "Favourites first" && $0.favourite != $1.favourite { return $0.favourite }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
    private var filtered: [Host] {
        let search = ServerSearch(query)
        let matches = ordered.filter { host in
            if let folder, folder != host.group { return false }
            if filter == "Favourites" && !host.favourite { return false }
            if filter == "Recent" && host.lastUsed == nil { return false }
            if filter == "Connected" && session(host) == nil { return false }
            return search.matches(host)
        }
        return filter == "Recent" ? matches.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) } : matches
    }

    private func drop(_ values:[String], group:String, before target:UUID? = nil) -> Bool {
        guard let value = values.first, value.hasPrefix("moth-server:"),
              let id = UUID(uuidString:String(value.dropFirst("moth-server:".count))),
              let original = library.hosts.first(where:{ $0.id == id }),
              filter != "Recent" || original.group != group else { return false }
        if (original.group != group && target == nil) || filter == "Recent" {
            return move(original,to:group)
        }
        guard library.rearrange(id,group:group,before:target,startingOrder:ordered) else { return false }
        sort = "Manual"
        return true
    }

    private func tabChip(_ tab:Tab, show:@escaping () -> Void) -> some View {
        let selected = tabs.selected == tab.id
        let inactive = tab.state == .inactive
        let shape = RoundedRectangle(cornerRadius:typeSize.isAccessibilitySize ? 16 : 24,style:.continuous)
        return HStack(spacing:0) {
            Button {
                tabs.selectFromStrip(tab.id)
                show()
            } label: {
                HStack(spacing:6) {
                    if !inactive {
                        Circle().fill(tab.online ? Color.green : Color.orange)
                            .frame(width:7,height:7).accessibilityHidden(true)
                    } else if tabs.record(tab.id) != nil {
                        Image(systemName:"clock.arrow.circlepath")
                            .foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    Text(verbatim:tab.title)
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                        .truncationMode(typeSize.isAccessibilitySize ? .tail : .middle)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:typeSize.isAccessibilitySize ? 190 : 175,alignment:.leading)
                }
                .padding(.leading,12).padding(.trailing,inactive ? 0 : 12)
                .padding(.vertical,7).frame(minHeight:44).contentShape(Rectangle())
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue(inactive && tabs.record(tab.id) != nil ? Text("Disconnected.") : tab.state.accessibilityStatus)
            .contextMenu {
                Button("Close tab",systemImage:"xmark.circle",role:.destructive) { close(tab) }
            }
            if inactive {
                Button {
                    guard tabs.items.contains(where:{ $0.id == tab.id && $0.state == .inactive }) else { return }
                    close(tab)
                } label: {
                    Image(systemName:"xmark.circle.fill")
                        .font(.body).foregroundStyle(.secondary)
                        .frame(width:44,height:44).contentShape(Rectangle())
                }
                .accessibilityLabel("Close tab")
                .accessibilityValue(Text(verbatim:tab.title))
            }
        }
        .buttonStyle(.plain)
        .background(selected ? palette.tint.opacity(0.17) : Color.primary.opacity(0.06),in:shape)
        .overlay { if selected { shape.strokeBorder(palette.tint,lineWidth:1).allowsHitTesting(false) } }
    }

    private func openTabs(_ show: @escaping () -> Void) -> some View {
        HStack(spacing:10) {
            Image(systemName:"square.on.square")
                .foregroundStyle(.secondary).accessibilityLabel("Open tabs")
            ScrollViewReader { reader in
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:8) {
                        ForEach(tabs.items) { tab in
                            tabChip(tab, show:show).id(tab.id)
                        }
                    }.font(.subheadline)
                }
                .onChange(of:tabs.selected,initial:true) { reader.scrollTo(tabs.selected,anchor:.center) }
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment:.leading,spacing:compactHeight ? 6 : 16) {
                    Group {
                        if typeSize.isAccessibilitySize {
                            VStack(alignment:.leading) { entryPoints }
                        } else {
                            ViewThatFits(in:.horizontal) {
                                HStack { entryPoints }.fixedSize(horizontal:false,vertical:true)
                                VStack(alignment:.leading) { entryPoints }
                            }
                        }
                    }.font(.subheadline.weight(.semibold))
                    if let showTabs { openTabs(showTabs) }
                    if !groups.isEmpty { filters }
                    if !library.issue.isEmpty { Text(library.issue).foregroundStyle(.orange) }
                    if index.failed {
                        Button { index.refresh(library.hosts,force:true) } label: {
                            Label("Could not save changes on this device.",systemImage:"arrow.clockwise")
                        }.foregroundStyle(.orange)
                    }
                    let matches = filtered
                    let showEmpty = filter == "All" && query.isEmpty
                    if groups.isEmpty {
                        ContentUnavailableView {
                            Label("No saved servers",systemImage:"server.rack")
                        } description: {
                            Text("Save a connection with its own icon, folder and keyboard.")
                        } actions: {
                            if !typeSize.isAccessibilitySize {
                                ViewThatFits(in:.horizontal) {
                                    HStack(spacing:20) { emptyActions }.fixedSize()
                                    VStack { emptyActions }
                                }
                            } else {
                                emptyActions
                            }
                        }.padding(.top,compactHeight || typeSize.isAccessibilitySize ? 0 : 20)
                    } else if matches.isEmpty && !(showEmpty && (folder == nil || groups.contains(folder ?? ""))) {
                        ContentUnavailableView {
                            Label("No matches",systemImage:"magnifyingglass")
                        } actions: {
                            Button("Show all servers") { query = ""; filter = "All"; folder = nil }
                        }.padding(.top,40)
                    } else if filter == "Recent" {
                        collection(matches)
                    } else {
                        let buckets = Dictionary(grouping:matches,by:\.group)
                        ForEach(groups,id:\.self) { group in
                            if let items = buckets[group] {
                                folderHeading(group,count:items.count)
                                if !query.isEmpty || !library.foldedFolders.contains(group) {
                                    collection(items)
                                }
                            } else if showEmpty && (folder == nil || folder == group) {
                                folderHeading(group,count:0)
                            }
                        }
                    }
                }.padding(.horizontal,16).padding(.bottom,18)
            }
            .background(Color(uiColor:.systemGroupedBackground))
            .navigationTitle("Servers")
            .navigationBarTitleDisplayMode(groups.isEmpty ? .inline : .automatic)
            .onChange(of:library.hosts.isEmpty) {
                if library.hosts.isEmpty { query = "" }
            }
            .modifier(ServerSearchField(enabled:!library.hosts.isEmpty,query:$query,
                                        prompt:typeSize.isAccessibilitySize ? nil : Text("Server, user or folder")))
            .toolbar {
                ToolbarItem(placement:.topBarLeading) {
                    Menu {
                        NewTerminalWindow()
                        Button("Workspace",systemImage:"rectangle.3.group") { sessions.managing = true }
                        Button("Appearance & input",systemImage:"paintpalette") { preferences = true }
                        Button("SSH keys",systemImage:"key") { managingKeys = true }
                        Button("Backup & restore",systemImage:"externaldrive") { backups = true }
                    } label: { Image(systemName:"gearshape") }
                    .accessibilityLabel("Appearance & input")
                }
                ToolbarItemGroup(placement:.primaryAction) {
                    Button("Keyboards",systemImage:"keyboard") { editingKeyboard = true }.labelStyle(.iconOnly)
                    Menu {
                        Button(grid ? "List" : "Grid",systemImage:grid ? "list.bullet" : "square.grid.2x2") { grid.toggle() }
                        Picker("Sort servers",selection:$sort) {
                            ForEach(["Favourites first","Name","Last connected","Manual"],id:\.self) { order in
                                Text(LocalizedStringKey(order)).tag(order)
                            }
                        }.pickerStyle(.menu)
                        Divider()
                        Button("All folders") { folder = nil }
                        ForEach(groups,id:\.self) { name in
                            Button(name.isEmpty ? String(localized:"Unfiled") : name) { folder = name }
                        }
                    } label: { Image(systemName:folder == nil ? "line.3.horizontal.decrease" : "folder.fill") }.accessibilityLabel("Sort and filter")
                    Menu {
                        Button("New server",systemImage:"plus") { add() }
                        Button("New folder",systemImage:"folder.badge.plus") { editFolder() }
                        Button { browsing = true } label: {
                            Label("Discover Servers",systemImage:"network")
                        }
                        Button("Import SSH config",systemImage:"square.and.arrow.down") { importing = true }
                    } label: { Image(systemName:"plus") }.accessibilityLabel("Add or import servers")
                }
            }
            .keyboardDesigner(presented:$editingKeyboard) {
                KeyboardEditor(draft:boards.current,palette:palette)
                    .preferredColorScheme(palette.light ? .light : .dark)
            }
            .sheet(isPresented:$backups) {
                BackupPanel().preferredColorScheme(palette.light ? .light : .dark)
            }
            .sheet(isPresented:$preferences) {
                Preferences(palette:palette)
                    .preferredColorScheme(palette.light ? .light : .dark)
            }
            .sheet(isPresented:$managingKeys) { IdentityPicker(choose:nil).preferredColorScheme(palette.light ? .light : .dark) }
            .sheet(isPresented:$browsing,onDismiss:{
                if let discovered {
                    editing = discovered
                    self.discovered = nil
                }
            }) {
                NearbyServers(choose:{ endpoint, profile in
                    discovered = profile ?? endpoint.draft(
                        policy:UserDefaults.standard.integer(forKey:"terminal.defaultPolicy"),group:folder ?? "")
                    browsing = false
                }, imported:{ group in
                    folder = group.isEmpty ? nil : group
                    filter = "All"
                    query = ""
                    browsing = false
                })
            }
            .sheet(isPresented:$importing) {
                ConfigReview { group in
                    folder = group.isEmpty ? nil : group
                    filter = "All"
                    query = ""
                }
            }
            #if os(iOS)
            .sheet(item:$filesHost) { FilesSettings(host:$0) }
            #endif
            .sheet(item:$history) { item in ServerHistory(host:item) }
            .sheet(item:$shortcut) { HomeShortcut(host:$0) }
            .sheet(item:$editing) { item in
                SaveHost(host:item,existing:library.hosts.contains { $0.id == item.id },editable:true) { saved in
                    if folder != nil { folder = saved.group }
                    filter = "All"; query = ""
                }
            }
            .alert(originalFolder == nil ? Text("New folder") : Text("Rename"),isPresented:$editingFolder) {
                TextField("Folder name",text:$folderDraft).autocorrectionDisabled()
                Button("Save") { saveFolder() }
                    .disabled(library.folderName(folderDraft,replacing:originalFolder) == nil)
                Button("Cancel",role:.cancel) {}
            }
            .alert("Move to folder",isPresented:Binding(get:{ moving != nil },set:{ if !$0 { moving = nil } }),presenting:moving) { item in
                TextField("Folder name",text:$newFolder)
                Button("Move") { move(item,to:newFolder) }
                    .disabled(library.folderName(newFolder) == nil)
                Button("Cancel",role:.cancel) {}
            }
            .alert("Delete saved server?",isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting = nil } }),presenting:deleting) { item in
                Button("Delete",role:.destructive) { library.delete(item); folder = nil }
                Button("Cancel",role:.cancel) {}
            } message: { item in Text("Remove \(item.name) and its stored fingerprint from this device?") }
        }
    }

    @ViewBuilder private var entryPoints: some View {
        Button(action:quickConnect) {
            Label("Quick Connect",systemImage:"bolt.fill")
                .fixedSize(horizontal:false,vertical:true)
                .padding(.vertical,4)
                .frame(minHeight:44).contentShape(Rectangle())
        }
        Spacer(minLength:0)
        Button { browsing = true } label: {
            Label("Discover Servers",systemImage:"network")
                .fixedSize(horizontal:false,vertical:true)
                .padding(.vertical,4)
                .frame(minHeight:44).contentShape(Rectangle())
        }
    }

    private var filters: some View {
        VStack(alignment:.leading) {
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:7) {
                    ForEach(["All","Favourites","Recent","Connected"],id:\.self) { name in
                        Button { filter = name } label: {
                            Text(LocalizedStringKey(name)).font(.subheadline.weight(.medium))
                                .padding(.horizontal,12).padding(.vertical,6).frame(minHeight:35)
                                .foregroundStyle(filter == name ? Color(uiColor:.systemBackground) : .primary)
                                .background(filter == name ? Color.primary : Color.primary.opacity(0.08),in:Capsule())
                                .frame(minHeight:44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(filter == name ? .isSelected : [])
                    }
                }
            }
            if sort == "Manual" && filter != "Recent" {
                Text("Drop on another server to insert before it. Drop on a folder heading to move to the end.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let folder {
                Button(folder.isEmpty ? String(localized:"Unfiled") : folder,systemImage:"xmark.circle.fill") { self.folder = nil }
            }
        }
    }

    private func add(_ group: String? = nil) {
        editing = Host(address:Destination(policy:UserDefaults.standard.integer(forKey:"terminal.defaultPolicy")),group:group ?? folder ?? "")
    }
    @discardableResult private func move(_ item:Host,to name:String) -> Bool {
        guard let group = library.moveToFolder(item.id,name:name) else { return false }
        if folder != nil { folder = group }
        return true
    }
    private func open(_ item:Host) {
        if let running = tabs.connectionTab(for:item,includePending:true), let showTabs {
            tabs.selected = running.id
            showTabs()
        } else { select(item) }
    }
    private func collection(_ items:[Host]) -> some View {
        let cards = grid && !typeSize.isAccessibilitySize
        let minimum: CGFloat = compactHeight ? 304 : (horizontalSize == .regular ? 190 : 150)
        let columns = cards ? [GridItem(.adaptive(minimum:minimum, maximum:compactHeight ? .infinity : 255),spacing:12)] : [GridItem(.flexible())]
        return LazyVGrid(columns:columns,spacing:cards ? 12 : 8) {
            ForEach(items) { item in
                tile(item,cards:cards)
            }
        }
    }
    private func tile(_ item:Host,cards:Bool) -> some View {
        let badge = item.badge ?? ServerBadge()
        let online = session(item) != nil
        let actionWidth: CGFloat = cards && !compactHeight && horizontalSize != .regular ? 38 : 44
        let stacked = (cards && !compactHeight) || typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment:.leading,spacing:12)) : AnyLayout(HStackLayout(spacing:12))
        return ZStack(alignment:.topTrailing) {
            VStack(alignment:.leading,spacing:0) {
            Button { open(item) } label: {
                layout {
                    BadgeView(badge:badge,size:cards && !compactHeight ? 48 : 42)
                    VStack(alignment:.leading,spacing:4) {
                        Text(item.name).font(.headline).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        Text(item.endpoint).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 1).truncationMode(.middle)
                        if online {
                            Label("Connected",systemImage:"circle.fill").font(.caption2.bold()).foregroundStyle(.green)
                        } else if cards || filter == "Recent" {
                            if let date = item.lastUsed {
                                Text(date.formatted(.relative(presentation:.named,unitsStyle:.abbreviated))).font(.caption2).foregroundStyle(.secondary)
                            } else {
                                Text("Never connected").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.padding(.trailing,stacked ? 0 : actionWidth * 2).padding(14).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if tabs.connectionTab(for:item,includePending:true) != nil {
                Button("Open in new tab",systemImage:"plus.rectangle.on.rectangle") { select(item) }
                    .font(.subheadline.weight(.medium)).frame(minHeight:44)
                    .padding(.horizontal,14).disabled(tabs.items.count>=6)
            }
            }
            HStack(spacing:0) {
                Button { library.toggleFavourite(item.id) } label: {
                    Image(systemName:item.favourite ? "star.fill" : "star")
                        .foregroundStyle(item.favourite ? Color.yellow : Color.secondary)
                        .frame(width:actionWidth,height:44).contentShape(Rectangle())
                }.accessibilityLabel(LocalizedStringKey(item.favourite ? "Remove favourite" : "Add favourite"))
                Menu { actions(item) } label: {
                    Image(systemName:"ellipsis").foregroundStyle(.secondary).frame(width:actionWidth,height:44).contentShape(Rectangle())
                }.accessibilityLabel("Options for \(item.name)")
            }.dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .padding(.top,stacked ? 4 : 13).padding(.trailing,5)
        }.background {
            let shape = RoundedRectangle(cornerRadius:19,style:.continuous)
            shape.fill(Color(uiColor:.secondarySystemGroupedBackground))
                .overlay(shape.fill(LinearGradient(colors:[badge.tint.opacity(cards ? 0.17 : 0.08),.clear],
                                                   startPoint:.topLeading,endPoint:.bottomTrailing)))
                .overlay(shape.strokeBorder(online ? Color.green.opacity(0.55) : Color.primary.opacity(0.06),lineWidth:1))
        }.contextMenu { actions(item) }
        .draggable("moth-server:" + item.id.uuidString) { BadgeView(badge:badge,size:56) }
        .dropDestination(for:String.self) { strings,_ in drop(strings,group:item.group,before:item.id) }
    }

    @ViewBuilder private func actions(_ item: Host) -> some View {
        Button("Open in new tab",systemImage:"plus.rectangle.on.rectangle") {
            select(item)
        }.disabled(tabs.items.count >= 6)
        #if os(iOS)
        if item.address.mode == .ssh {Button("Files",systemImage:"folder"){filesHost=item}}
        #endif
        if CSSearchableIndex.isIndexingAvailable() {
            let listing = SearchListing(item)
            Toggle(isOn:Binding(get:{ index.contains(listing) },set:{ enabled in
                index.set(listing,enabled:enabled,hosts:library.hosts)
            })) {
                Label { Text(verbatim:"Spotlight · " + listing.title) } icon: { Image(systemName:"magnifyingglass") }
            }.disabled(!library.loaded)
        }
        Button("Copy address",systemImage:"doc.on.doc") { UIPasteboard.general.string = item.address.host }
        Button("Connection history",systemImage:"clock") { history = item }
        Button("Duplicate server",systemImage:"plus.square.on.square") {
            editing = library.duplicateDraft(item.id)
        }
        Button("Edit server",systemImage:"pencil") { editing = item }
        Menu("Move to folder",systemImage:"folder") {
            Button("New folder",systemImage:"folder.badge.plus") { newFolder = ""; moving = item }
            ForEach(groups.filter { !$0.isEmpty && $0 != item.group },id:\.self) { group in
                Button(group) { move(item,to:group) }
            }
            if !item.group.isEmpty { Button("Unfiled") { move(item,to:"") } }
        }
        Button("Add to Home Screen",systemImage:"plus.app") { shortcut = item }
        Button("Delete",systemImage:"trash",role:.destructive) { deleting = item }
    }
}
struct SaveHost: View {
    @EnvironmentObject private var boards: Boards
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) var dismiss
    private let original: Host
    @State private var host: Host
    @State private var choosingIdentity = false
    private var identityName: String {
        guard let id = host.address.identityID else { return String(localized:"Use password") }
        return Vault.identity(id)?.name ?? String(localized:"Key unavailable · Choose another")
    }
    let editable: Bool
    let saved: (Host) -> Void
    @State private var existing: Bool
    init(host:Host, existing:Bool, editable:Bool = false, saved:@escaping (Host) -> Void) {
        _existing = State(initialValue:existing)
        original = host
        _host = State(initialValue:host)
        self.editable = editable
        self.saved = saved
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Connection") {
                    if editable {
                        ProtocolPicker(destination:$host.address) { host.lastUsed = nil; host.connections = nil }
                        LabeledContent("Host") {
                            LiteralField(text:$host.address.host,placeholder:"Host name or IP",label:"Host",hostEntry:true,trailing:true).frame(maxWidth:.infinity)
                        }
                        .onChange(of:host.address.host) { host.address.pin = ""; host.lastUsed = nil; host.connections = nil }
                        LabeledContent(host.address.mode == .eternal ? String(localized:"SSH port") : String(localized:"Port")) {
                            TextField("Port",text:$host.address.port).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                        .onChange(of:host.address.port) { host.address.pin = ""; host.lastUsed = nil; host.connections = nil }
                        if host.address.mode != .telnet {
                            LabeledContent("Username") {
                                LiteralField(text:$host.address.user,placeholder:"",trailing:true).frame(maxWidth:.infinity)
                            }
                            .onChange(of:host.address.user) { host.lastUsed = nil; host.connections = nil }
                        }
                    } else {
                        Text(host.endpoint).font(.body.monospaced())
                    }
                }
                if host.address.mode != .telnet {
                    Section("User authentication") {
                        Button { choosingIdentity = true } label: {
                            HStack(spacing:8) {
                                Text("SSH keys").layoutPriority(1)
                                Spacer(minLength:4)
                                Text(verbatim:identityName).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                                Image(systemName:"chevron.right").font(.footnote.bold())
                                    .foregroundStyle(.tertiary).accessibilityHidden(true)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .sheet(isPresented:$choosingIdentity) {
                            IdentityPicker(selectedID:host.address.identityID) { host.address.identityID = $0?.id }
                        }
                        if editable {
                            Picker("Security",selection:$host.address.policy) {
                                Text("Automatic").tag(0)
                                Text("Require PQ exchange").tag(1)
                                Text("Require PQ authentication").tag(2)
                            }
                        }
                        if editable && host.address.mode == .ssh {
                            JumpPicker(hops:$host.address.hops,showIcon:false)
                        } else if !host.address.hops.isEmpty {
                            LabeledContent("Via",value:host.address.hops.map(\.host).joined(separator:" → "))
                        }
                    }
                }
                Section("Server") {
                    LabeledContent("Alias") {
                        TextField("Alias",text:$host.address.label,prompt:Text(verbatim:host.address.host))
                            .multilineTextAlignment(.trailing)
                    }
                    HStack(spacing:8) {
                        Text("Folder").fixedSize(horizontal:false,vertical:true).layoutPriority(1)
                        TextField("Folder",text:$host.group,prompt:Text("Unfiled"))
                            .labelsHidden().multilineTextAlignment(.trailing)
                            .autocorrectionDisabled()
                        if library.groups.contains(where:{ !$0.isEmpty }) {
                            Menu {
                                Button("Unfiled") { host.group = "" }
                                ForEach(library.groups.filter { !$0.isEmpty },id:\.self) { group in
                                    Button(group) { host.group = group }
                                }
                            } label: {
                                Image(systemName:"chevron.up.chevron.down")
                                    .font(.body.weight(.medium)).imageScale(.small)
                                    .frame(minWidth:32,minHeight:44).contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("All folders")
                        }
                    }
                    NavigationLink {
                        BadgePicker(badge: Binding(get: { host.badge ?? ServerBadge() }, set: { host.badge = $0 }))
                    } label: {
                        LabeledContent("Server icon") { BadgeView(badge:host.badge ?? ServerBadge(),size:34) }
                    }
                    Toggle("Favourite", isOn: $host.favourite)
                    Toggle("Limit terminal fingerprinting",isOn:Binding(
                        get:{ host.limitFingerprinting ?? true }, set:{ host.limitFingerprinting = $0 }))
                }
                Section("Appearance & input") {
                    Picker("Keyboard",selection:$host.boardID) {
                        Text("Default").tag(UUID?.none)
                        ForEach(boards.items) { item in Text(item.name).tag(Optional(item.id)) }
                    }.onAppear {
                        if !boards.items.contains(where:{ $0.id == host.boardID }) { host.boardID = nil }
                    }
                    Picker("Theme", selection: $host.theme) {
                        Text("Default").tag("")
                        Text("Follow system appearance").tag("system")
                        ForEach(Palette.all) { Text($0.title).tag($0.id) }
                    }
                }
                if editable { SessionSettings(destination:$host.address) }
                if host.address.mode != .telnet {
                if host.address.resumeCommand == nil {
                Section {
                    LiteralField(text: Binding(get: { host.address.initialCommand ?? "" }, set: { host.address.initialCommand = $0 }), placeholder:"tmux new-session -A -s main",label:"Initial command")
                        .font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !host.address.initialCommandValid {
                        Text("Use a single initial command up to 4096 bytes without control characters.")
                            .foregroundStyle(.orange)
                    }
                } header: { Text("Initial command") } footer: {
                    Text("Runs once after the shell opens. Stored with this host. Keep secrets out of commands.")
                }
                }
                Section("Host fingerprint") {
                    Text(host.address.pin.isEmpty ? String(localized:"Verify before first sign-in") : host.address.pin).font(.caption.monospaced())
                }
                }
                Text("Host details are stored on this device. Passwords, passphrases and private keys are excluded.").font(.footnote)
                if !library.issue.isEmpty { Text(library.issue).foregroundStyle(.orange) }
            }.navigationTitle("Save Host").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            host.group = host.group.trimmingCharacters(in:.whitespacesAndNewlines)
                            if host.badge?.type != "Custom" { host.badge?.image = nil }
                            if let result = library.saveDraft(host,original:original,existing:existing) { saved(result); dismiss() }
                        }.disabled(!host.address.routeValid || !host.address.initialCommandValid)
                    }
                }
        }.interactiveDismissDisabled(host != original)
    }
}

private struct ServerHistory: View {
    let host:Host
    @EnvironmentObject var library:Library
    @Environment(\.dismiss) var dismiss
    @State private var clearing = false
    var body: some View {
        NavigationStack {
            List {
                HStack {
                    BadgeView(badge:host.badge ?? ServerBadge())
                    VStack(alignment:.leading) {
                        Text(host.name).font(.headline)
                        Text(host.endpoint).font(.caption.monospaced())
                    }
                }
                Section("Successful connections · Last 30") {
                    if host.history.isEmpty { Text("No connections recorded").foregroundStyle(.secondary) }
                    ForEach(host.history,id:\.self) { date in
                        LabeledContent(date.formatted(date:.abbreviated,time:.omitted),
                                       value:date.formatted(date:.omitted,time:.standard))
                    }
                }
                if !host.history.isEmpty {
                    Button("Clear history",role:.destructive) { clearing = true }
                }
            }.navigationTitle("Connection history").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
                .confirmationDialog("Clear connection history for \(host.name)?",isPresented:$clearing,titleVisibility:.visible) {
                    Button("Clear history",role:.destructive) { library.clearHistory(host.id); dismiss() }
                }
        }
    }
}

struct JumpPicker: View {
    @EnvironmentObject private var library: Library
    @Binding var hops: [JumpHost]
    var showIcon = true
    @AppStorage("terminal.defaultPolicy") private var policy = 0

    var body: some View {
        NavigationLink {
            Form {
                Section {
                    ForEach($hops) { $hop in
                        NavigationLink {
                            JumpEditor(hop:$hop)
                        } label: {
                            VStack(alignment:.leading) {
                                Text(hop.host.isEmpty ? String(localized:"Set up jump host") : hop.host)
                                Text(hop.valid ? hop.title : "Enter host, user and port")
                                    .font(.caption).foregroundStyle(hop.valid ? Color.secondary : Color.orange)
                            }
                        }
                    }
                    .onDelete { hops.remove(atOffsets:$0) }
                    .onMove { hops.move(fromOffsets:$0,toOffset:$1) }
                } header: { Text("Connection order") } footer: {
                    Text("Start with the server you can reach directly. Each jump must allow TCP forwarding to the next server. Swipe to remove a jump.")
                }
                if hops.count < 4 {
                    Section {
                        Button("New jump host",systemImage:"plus") { hops.append(JumpHost(policy:policy)) }
                        if !library.hosts.isEmpty {
                            Menu("Copy from saved servers",systemImage:"server.rack") {
                                ForEach(library.hosts) { server in
                                    Button(server.name) {
                                        for var node in server.address.hops + [server.address.target] {
                                            node.id = UUID()
                                            hops.append(node)
                                        }
                                    }.disabled(server.address.mode != .ssh || hops.count + server.address.hops.count >= 4)
                                }
                            }
                        }
                    } footer: { Text("Copies include the saved route, key selection and fingerprint. Later edits stay separate.") }
                }
            }
            .navigationTitle("Jump hosts")
            .toolbar(.visible,for:.navigationBar)
            .toolbar { EditButton().disabled(hops.isEmpty) }
            .onSubmit {}
        } label: {
            LabeledContent {
                Text(hops.isEmpty ? String(localized:"Direct") : hops.map { $0.host.isEmpty ? String(localized:"Incomplete") : $0.host }.joined(separator:" → "))
            } label: {
                if showIcon { Label("Jump hosts",systemImage:"point.3.connected.trianglepath.dotted") }
                else { Text("Jump hosts") }
            }
        }
    }
}

private struct JumpEditor: View {
    @Binding var hop: JumpHost
    @State private var identities = [Identity]()
    var body: some View {
        Form {
            Section("Connection") {
                LiteralField(text:$hop.host,placeholder:"Host name or IP",label:"Host",hostEntry:true)
                    .onChange(of:hop.host) { hop.pin = "" }
                LabeledContent("Port") { TextField("Port",text:$hop.port).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    .onChange(of:hop.port) { hop.pin = "" }
                LiteralField(text:$hop.user)
                Picker("Sign in with",selection:$hop.identityID) {
                    Text("Password").tag(UUID?.none)
                    ForEach(identities) { Text($0.name).tag(Optional($0.id)) }
                    if let id = hop.identityID, !identities.contains(where:{ $0.id == id }) {
                        Text("Unavailable key").tag(Optional(id))
                    }
                }
            }
            Section {
                Picker("Security",selection:$hop.policy) {
                    Text("Automatic").tag(0)
                    Text("Require PQ exchange").tag(1)
                    Text("Require PQ authentication").tag(2)
                }
                TextField("SHA256:…",text:$hop.pin,axis:.vertical).font(.footnote.monospaced())
            } header: { Text("Host fingerprint") } footer: {
                Text("Leave blank to verify on first connection. Enter passwords and key passphrases in Quick Connect.")
            }
        }
        .navigationTitle("Jump host")
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .submitScope()
        .onAppear { identities = (try? Vault.list()) ?? [] }
    }
}

struct ProtocolPicker: View {
    @Binding var destination: Destination
    var changed: () -> Void = {}
    var body: some View {
        Picker("Protocol",selection:Binding(get:{ destination.mode },set:{ mode in
            guard mode != destination.mode, destination.hops.isEmpty else { return }
            destination.mode = mode
            changed()
        })) {
            ForEach(Transport.allCases,id:\.self) { mode in
                Text(verbatim:mode.rawValue).tag(mode)
                    .disabled(!destination.hops.isEmpty && mode != .ssh)
            }
        }.disabled(!destination.hops.isEmpty)
        if !destination.hops.isEmpty {
            Text("Remove jump hosts to change protocol.").font(.caption).foregroundStyle(.secondary)
        }
        if destination.mode == .eternal {
            LabeledContent("ET port") {
                TextField("2022",text:$destination.servicePort).multilineTextAlignment(.trailing).keyboardType(.numberPad)
            }
        }
    }
}

struct SessionSettings: View {
    @Binding var destination: Destination
    var body: some View {
        switch destination.mode {
        case .telnet:
            Section {
                Label("Telnet sends everything in plain text, including passwords. Use only on a trusted network.",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            }
        case .mosh:
            Section("Roaming") {
                Text("SSH starts mosh-server. Allow UDP to the server, usually on ports 60000–61000.")
            }
        case .eternal:
            Section("Roaming") {
                Text("Requires etterminal over SSH and a reachable etserver with challenge authentication. Recovery uses the same session while Moth is running.")
            }
        case .ssh:
            Section {
                Picker("Keepalive",selection:$destination.interval) {
                    Text("Off").tag(0)
                    ForEach([10,15,30,60,120,300],id:\.self) { seconds in
                        Text("\(seconds) seconds").tag(seconds)
                    }
                }
                Toggle("Reconnect on return",isOn:$destination.autoReconnect)
            } header: { Text("Connection recovery") } footer: {
                Text("Reconnect keeps credentials in memory for this tab. Initial commands never repeat automatically.")
            }
        }
        if destination.mode != .telnet {
            Section {
                Toggle("Use tmux",isOn:$destination.usesTmux)
                if destination.usesTmux {
                    LiteralField(text:Binding(get:{ destination.tmux ?? "" },set:{destination.tmux = $0.isEmpty && destination.mode == .ssh && (destination.initialCommand ?? "").isEmpty ? nil : $0}),placeholder:destination.automaticTmux ? "Automatic" : "Session name",label:"Session name")
                    if !destination.tmuxValid {
                        Text("Use 1–64 letters, numbers, underscores or hyphens. Start with a letter, number or underscore.").foregroundStyle(.orange)
                    }
                }
            } header: { Text("Remote session") } footer: {
                if destination.mode == .ssh && destination.hops.isEmpty && destination.policy == 0 {
                    Label {
                        Text("Use tmux") + Text(verbatim:" → ") + Text("Connect") + Text(verbatim:" → … → Handoff")
                    } icon: { Image(systemName:"macbook.and.iphone") }
                }
                if destination.automaticTmux {
                    Text("Use a separate tmux session for each tab when available. Without tmux, a dropped SSH connection ends the shell.")
                } else {
                    Text("Create or rejoin a named session on the server. Requires tmux and replaces the initial command.")
                }
            }
        }
    }
}


// The browser and its services deliver callbacks on the main run loop.
private final class SSHBrowser: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    @Published private(set) var services: [NetService] = []
    @Published private(set) var pending: NetService?
    @Published private(set) var failed = false
    @Published var resolutionFailed = false
    private var browser: NetServiceBrowser?
    @Published private(set) var resolved: DiscoveryEndpoint?

    func start() {
        guard browser == nil else { return }
        failed = false
        let browser = NetServiceBrowser()
        self.browser = browser
        browser.delegate = self
        browser.searchForServices(ofType:"_ssh._tcp.",inDomain:"local.")
    }
    func stop() {
        browser?.delegate = nil
        browser?.stop()
        browser = nil
        cancelResolution()
        services = []
        resolved = nil
        resolutionFailed = false
    }
    private func cancelResolution() {
        pending?.delegate = nil
        pending?.stop()
        pending = nil
    }
    func netServiceBrowser(_ browser:NetServiceBrowser, didFind service:NetService, moreComing:Bool) {
        guard browser === self.browser, !services.contains(service) else { return }
        services.append(service)
        services.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func netServiceBrowser(_ browser:NetServiceBrowser, didRemove service:NetService, moreComing:Bool) {
        guard browser === self.browser else { return }
        if pending == service { cancelResolution() }
        if resolved?.label == service.name { resolved = nil }
        services.removeAll { $0 == service }
    }
    func netServiceBrowser(_ browser:NetServiceBrowser, didNotSearch errorDict:[String:NSNumber]) {
        guard browser === self.browser else { return }
        stop()
        failed = true
    }
    func resolve(_ service:NetService) {
        guard services.contains(where:{ $0 === service }), service !== pending else { return }
        cancelResolution()
        pending = service
        service.delegate = self
        service.resolve(withTimeout:6)
    }
    func netServiceDidResolveAddress(_ sender:NetService) {
        guard sender === pending else { return }
        defer { cancelResolution() }
        guard let endpoint = DiscoveryEndpoint.advertised(name:sender.name,host:sender.hostName,port:sender.port)
        else { resolutionFailed = true; return }
        resolved = endpoint
    }
    func netService(_ sender:NetService, didNotResolve errorDict:[String:NSNumber]) {
        guard sender === pending else { return }
        cancelResolution()
        resolutionFailed = true
    }
}

private struct NearbyServers: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var library: Library
    @StateObject private var search = SSHBrowser()
    @AppStorage("servers.rememberRecent") private var remember = true
    @State private var name = ""
    @State private var resolved: String?
    @State private var looking = false
    @State private var importing = false
    @State private var choosingFile = false
    @State private var readingDevices = false
    @State private var devices: [DiscoveryEndpoint] = []
    @State private var errorMessage = ""
    let choose: (DiscoveryEndpoint, Host?) -> Void
    let imported: (String) -> Void

    @ViewBuilder private func result(_ endpoint:DiscoveryEndpoint, detail:String? = nil) -> some View {
        let profiles = library.savedProfiles(for:endpoint)
        let row = HStack {
            VStack(alignment:.leading,spacing:3) {
                Text(endpoint.label.isEmpty ? endpoint.host : endpoint.label).foregroundStyle(.primary)
                Text(detail ?? "\(endpoint.mode.rawValue) · \(endpoint.host) · \(endpoint.portSummary)")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            if !profiles.isEmpty {
                Text("Already saved").font(.caption).foregroundStyle(.secondary)
            }
            Image(systemName:profiles.count > 1 ? "chevron.up.chevron.down" : "chevron.right")
                .font(.caption).foregroundStyle(.tertiary)
        }.contentShape(Rectangle())
        if profiles.count > 1 {
            Menu {
                ForEach(profiles) { profile in
                    Button { choose(endpoint,profile) } label: {
                        Text(verbatim:profile.name)
                        Text(verbatim:[profile.endpoint,profile.group].filter { !$0.isEmpty }.joined(separator:" · "))
                    }
                }
            } label: { row }.buttonStyle(.plain)
        } else {
            Button { choose(endpoint,profiles.first) } label: { row }.buttonStyle(.plain)
        }
    }

    private func lookup() {
        let value = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !looking, !value.isEmpty else { return }
        name = value
        looking = true
        resolved = nil
        Task {
            defer { looking = false }
            do {
                let ip = try await Task.detached { try DiscoveryEndpoint.resolve(value) }.value
                if name == value { resolved = ip }
            } catch { if name == value { errorMessage = error.localizedDescription } }
        }
    }

    private func read(_ url:URL) {
        guard !readingDevices else { return }
        readingDevices = true
        devices = []
        Task {
            defer { readingDevices = false }
            do {
                devices = try await Task.detached {
                    return try DiscoveryEndpoint.routerCSV(ImportFile.read(url))
                }.value
                if devices.isEmpty { errorMessage = String(localized:"No matches") }
            } catch { errorMessage = String(localized:"Could not read the selected file.") }
        }
    }

    private var advertised: some View {
        Section {
            if let endpoint = search.resolved { result(endpoint) }
            if search.failed {
                if let url = URL(string:UIApplication.openSettingsURLString) {
                    Link("Open Settings",destination:url)
                }
            } else if search.services.isEmpty {
                Text("No SSH services advertised").foregroundStyle(.secondary)
            }
            ForEach(search.services,id:\.name) { service in
                if service.name != search.resolved?.label {
                    Button { search.resolve(service) } label: {
                        HStack {
                            Label(service.name,systemImage:"server.rack")
                            Spacer()
                            if service == search.pending { ProgressView() }
                        }
                    }
                }
            }
        } header: { Text(verbatim:"Bonjour · SSH") }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        LiteralField(text:$name,placeholder:"Host name",label:"Host name",hostEntry:true,submit:lookup)
                            .onChange(of:name) { resolved = nil }
                        if looking { ProgressView() }
                        else { Button("Look up",action:lookup).buttonStyle(.borderless).disabled(name.isEmpty) }
                    }
                    if let resolved { result(DiscoveryEndpoint(host:name),detail:resolved) }
                } header: { Text(verbatim:"DNS") }
                advertised
                Section("OpenSSH config") {
                    Button("Import SSH config",systemImage:"doc.text") { importing = true }
                }
                Section {
                    if readingDevices { ProgressView("Router devices") }
                    else { Button("Choose file",systemImage:"folder") { choosingFile = true } }
                    ForEach(devices) { result($0) }
                } header: { Text("Router devices") } footer: {
                    Text("Choose a CSV file with an IP address column and an optional hostname column.")
                }
                Section("Recent") {
                    Toggle("Remember recent connections",isOn:$remember)
                        .onChange(of:remember) { if !remember && !library.clearRecents() { errorMessage = library.issue } }
                    ForEach(library.recents) { result($0) }
                    if !library.recents.isEmpty {
                        Button("Clear history",role:.destructive) {
                            if !library.clearRecents() { errorMessage = library.issue }
                        }
                    }
                }
            }
            .navigationTitle("Discover Servers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented:$importing) { ConfigReview(saved:imported) }
            .fileImporter(isPresented:$choosingFile,allowedContentTypes:[.commaSeparatedText,.plainText]) { outcome in
                switch outcome {
                case .success(let url): read(url)
                case .failure(let error): errorMessage = error.localizedDescription
                }
            }
            .alert(errorMessage,isPresented:Binding(get:{ !errorMessage.isEmpty },set:{ if !$0 { errorMessage = "" } })) { Button("OK") {} }
            .onChange(of:search.resolutionFailed) {
                if search.resolutionFailed {
                    errorMessage = URLError(.cannotFindHost).localizedDescription
                    search.resolutionFailed = false
                }
            }
            .onAppear { if phase == .active { search.start() } }
            .onChange(of:phase) {
                if phase == .active { search.start() }
                if phase == .background { search.stop() }
            }
            .onDisappear { search.stop() }
        }
    }
}

// A dedicated protected index contains only opted-in display names and
// opaque identifiers. Serialize replacements so a slow add cannot win
// a race against a subsequent removal.
@MainActor final class ServerIndex:ObservableObject {
    private let key = "servers.spotlight"
    private let dirty = "servers.spotlight.pending"
    private let index = CSSearchableIndex(name:"SavedServers",protectionClass:.complete)
    @Published private var selected:Set<String>
    @Published private(set) var failed = false
    private var target:[SearchListing]?
    private var refreshing = false

    init() { selected = Set(UserDefaults.standard.stringArray(forKey:"servers.spotlight") ?? []) }

    func contains(_ listing:SearchListing) -> Bool { selected.contains(listing.token) }

    func set(_ listing:SearchListing,enabled:Bool,hosts:[Host]) {
        if enabled { selected.insert(listing.token) } else { selected.remove(listing.token) }
        refresh(hosts,force:true)
    }

    func refresh(_ hosts:[Host],force:Bool = false) {
        let defaults = UserDefaults.standard
        guard force || !selected.isEmpty || defaults.bool(forKey:dirty) else { return }
        let entries = hosts.map(SearchListing.init).filter(contains)
        guard force || target != entries else { return }
        target = entries
        defaults.set(true,forKey:dirty)
        selected = Set(entries.map(\.token))
        defaults.set(selected.sorted(),forKey:key)
        guard !refreshing else { return }
        refreshing = true
        Task {
            defer { refreshing = false }
            while let snapshot = target {
                do {
                    try await index.deleteAllSearchableItems()
                    if !snapshot.isEmpty, snapshot == target {
                        let items = snapshot.map { entry in
                            let attributes = CSSearchableItemAttributeSet(contentType:.item)
                            attributes.title = entry.title
                            let item = CSSearchableItem(uniqueIdentifier:entry.id.uuidString,
                                domainIdentifier:"servers",attributeSet:attributes)
                            item.expirationDate = .distantFuture
                            return item
                        }
                        try await index.indexSearchableItems(items)
                    }
                    if snapshot == target {
                        defaults.removeObject(forKey:dirty)
                        failed = false
                        return
                    }
                } catch {
                    if snapshot == target { failed = true; return }
                }
            }
        }
    }
}
