import Foundation
import Combine

struct WorkspaceLayout {
    // Short PTYs can leave full-screen tools with only headers, or no output.
    // Respect deliberately enlarged type and never go below the settings minimum.
    static func terminalSize(_ preferred:Int, height:CGFloat, rowHeight:(Int)->CGFloat) -> Int {
        guard height > 0, preferred <= 14 else { return preferred }
        var size = preferred
        while size > 10 && 12 * rowHeight(size) > height { size -= 1 }
        return size
    }

    let wide: Bool
    let sidebarWidth: CGFloat

    func visiblePair(_ pair: Tabs.Pair?) -> Tabs.Pair? { wide ? pair : nil }

    init(width: CGFloat, regular: Bool) {
        // Leave at least 320 points per session, including after a live resize.
        wide = regular && width >= 2 * 320 + 2
        sidebarWidth = wide ? min(340, max(240, width * 0.36)) : 0
    }
}

enum ScrollbackLimit {
    static let key = "terminal.scrollbackLines"
    static let standard = 10_000
    static let unlimited = -1
    static let choices = [0, 500, 1_000, 2_500, 5_000, standard, 20_000, 50_000, 100_000, unlimited]

    static func validated(_ value:Int) -> Int {
        choices.contains(value) ? value : standard
    }
}

struct SSHRetryPolicy {
    private var returningUntil: ContinuousClock.Instant?
    private var attempts = 0
    private var hadShell = false

    mutating func foreground(now:ContinuousClock.Instant = .now) {
        returningUntil = now.advanced(by:.seconds(120))
        attempts = 0
    }

    mutating func connected() {
        // A briefly restored connection must not replenish the foreground budget.
        hadShell = true
    }

    // Keep manual retry available after a transient failure opening the
    // replacement shell. An initial login or authentication failure ends it.
    func canOfferRetry(event:Int32,ready:Bool) -> Bool {
        guard hadShell else { return false }
        if ready { return event == -7 }
        return [-1,-2,-7,-9,-16,-17,-18,-19].contains(event)
    }

    func withinWindow(now:ContinuousClock.Instant = .now) -> Bool {
        guard let returningUntil else { return false }
        return now < returningUntil
    }

    mutating func automaticDelay(hasRemoteSession:Bool,backgrounded:Bool,immediate:Bool = false,
                                 now:ContinuousClock.Instant = .now) -> Int? {
        guard hadShell, hasRemoteSession, !backgrounded, attempts < 3 else { return nil }
        let delay = immediate ? 0 : attempts + 1
        guard withinWindow(now:now.advanced(by:.seconds(delay))) else { return nil }
        attempts += 1
        return delay
    }
}

// Layout can change several times in a frame while the keyboard animates.
// Only the final grid matters. Retry that grid if the native queue is full.
struct TerminalResize {
    private struct Grid: Equatable {
        let cols, rows, pixelWidth, pixelHeight: UInt32
    }
    private var sent: Grid?
    private var pending: Grid?

    mutating func request(_ cols:Int, _ rows:Int, pixels:(width:UInt32,height:UInt32) = (0,0)) {
        guard cols > 0, rows > 0, let width = UInt32(exactly:cols), let height = UInt32(exactly:rows) else { return }
        let grid = Grid(cols:width,rows:height,pixelWidth:pixels.width,pixelHeight:pixels.height)
        pending = grid == sent ? nil : grid
    }

    mutating func flush(_ send:(UInt32,UInt32,UInt32,UInt32) -> Bool) {
        guard let grid = pending, send(grid.cols,grid.rows,grid.pixelWidth,grid.pixelHeight) else { return }
        sent = grid
        pending = nil
    }
}

// A zero-length native write means rekey. Oversized writes fail before
// enqueueing, so reject the entire input locally and keep the shell alive.
struct TerminalPaste:Identifiable {
    let id = UUID()
    let text:String
    let generation:UUID
    var multiline:Bool { text.contains("\n") }

    init(_ raw:String,generation:UUID) {
        self.generation = generation
        let normal = raw.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
        var safe = ""
        for scalar in normal.unicodeScalars {
            if scalar == "\t" || scalar == "\n" { safe.unicodeScalars.append(scalar) }
            else if CharacterSet.newlines.contains(scalar) { safe.append("\n") }
            else if scalar.value < 32 { safe.unicodeScalars.append(UnicodeScalar(0x2400 + scalar.value)!) }
            else if (127...159).contains(scalar.value) || scalar.properties.isBidiControl { safe.append("�") }
            else { safe.unicodeScalars.append(scalar) }
        }
        text = safe
    }

    func bytes(bracketed:Bool) -> [UInt8] {
        if text.isEmpty { return [] }
        if bracketed { return Array(("\u{1b}[200~"+text+"\u{1b}[201~").utf8) }
        return Array(text.replacingOccurrences(of:"\n",with:"\r").utf8)
    }
}

enum TerminalInput: Equatable {
    static let limit = 65_536
    case empty, send, tooLarge

    init(count:Int) {
        self = count <= 0 ? .empty : count <= Self.limit ? .send : .tooLarge
    }

    static func sizeDescription(_ count:Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = .useBytes
        return formatter.string(fromByteCount:Int64(count)) + " > " + formatter.string(fromByteCount:Int64(limit))
    }
}

enum SessionEnd: Int32 {
    case shellExit = -8
    case missingSession = -15

    func closesTab(keepOpen:Bool) -> Bool {
        self == .shellExit && !keepOpen
    }
}

enum SessionState {
    case inactive, connecting, ready, waitingForNetwork

    var hasSession: Bool { self == .ready || self == .waitingForNetwork }
    var reservesKeyboard: Bool { self != .inactive }

    func canReturnToForm(retryable:Bool, verifying:Bool) -> Bool {
        self == .inactive && !retryable && !verifying
    }
}

extension Destination {
    var tabTitle: String {
        let name = (label.isEmpty ? host : label).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty else { return String(localized:"Quick Connect") }
        let login = mode == .telnet || user.isEmpty ? "" : user + "@"
        let standard = mode == .telnet ? "23" : "22"
        guard !port.isEmpty, port != standard else { return login + name }
        let bracket = label.isEmpty && name.contains(":") && !name.hasPrefix("[")
        return login + (bracket ? "[" + name + "]" : name) + ":" + port
    }
}

struct Tab: Identifiable {
    var id = UUID()
    var title = String(localized:"Quick Connect")
    var sessionTitle:String?
    var state = SessionState.inactive
    var online: Bool { state == .ready }
    var destination: Destination?
    var startingHost: Host?
    fileprivate var connectingHostID: UUID?
    fileprivate var lastSession: UUID?
}

final class Tabs: ObservableObject {
    @Published var items: [Tab]
    // Keep draft navigation in memory. Only a restorable tab can be selected on disk.
    private var recent: [UUID] = []
    struct Pair: Codable, Equatable {
        var left: UUID
        var right: UUID
        // Missing in early archives. Half width is the default.
        var share:Double? = nil
        var stacked:Bool? = nil

        var vertical:Bool { stacked == true }
        func leftWidth(in width:CGFloat,translation:CGFloat=0)->CGFloat {
            let available=max(0,width-2)
            let minimum=min(vertical ? 210 : 320,available/2)
            return min(available-minimum,max(minimum,(available*CGFloat(share ?? 0.5)+translation).rounded()))
        }

        func adjusted(in width:CGFloat,step:Double)->Double {
            let available=max(1,width-2)
            let target=leftWidth(in:width)+CGFloat(step)*available
            let delta=target-CGFloat(share ?? 0.5)*available
            return Double(leftWidth(in:width,translation:delta)/available)
        }

        static func validShare(_ share:Double?)->Bool {
            guard let share else {return true}
            return share.isFinite && share>0 && share<1
        }

        func contains(_ id: UUID) -> Bool { left == id || right == id }

        func valid(in ids:Set<UUID>, selection:UUID) -> Bool {
            Self.validShare(share) && left != right && ids.contains(selection) && ids.contains(left) && ids.contains(right)
        }
    }

    // A different tab opens on its own. Returning to either member restores
    // the split. Only an explicit split or drop changes the two members.
    @Published private(set) var pairedTabs: Pair?
    private(set) var pair: Pair? {
        get { pairedTabs?.contains(selected) == true ? pairedTabs : nil }
        set { pairedTabs = newValue }
    }

    func resize(_ original:Pair,share:Double) {
        guard var next=pair,next==original,Pair.validShare(share) else {return}
        next.share=share==0.5 ? nil : share
        guard next != original else {return}
        pair=next
        persist()
    }

    func toggleSplit(stacked:Bool=false) {
        if pair != nil { pair = nil }
        else if items.count == 1 {
            let left = selected
            open()
            pair = Pair(left:left,right:selected,stacked:stacked ? true : nil)
        }
        else if let other = recent.first(where:{ id in items.contains { $0.id == id } && id != selected })
            ?? items.first(where:{ $0.id != selected })?.id {
            pair = Pair(left:selected,right:other,stacked:stacked ? true : nil)
        }
        persist()
    }

    // Layout changes reuse the existing clients, including at the tab limit.
    func movePane(_ id:UUID,stacked:Bool,first:Bool) {
        guard var panes=pairedTabs,panes.contains(id) else {return}
        if (panes.left==id) != first {
            let other=panes.left
            panes.left=panes.right
            panes.right=other
        }
        panes.stacked=stacked ? true : nil
        pair=panes
        if selected==id {persist()} else {selected=id}
    }

    func changeAxis() {
        guard var panes=pair else { return }
        panes.stacked=panes.vertical ? nil : true
        pair=panes
        persist()
    }

    func splitRight(_ id:UUID, beside anchor:UUID? = nil, stacked:Bool=false) {
        guard items.contains(where:{ $0.id == id }) else { return }
        let left = anchor ?? selected
        guard items.contains(where:{ $0.id == left }) else { return }
        if id == left {
            if pair == nil && id == selected { toggleSplit(stacked:stacked) }
            return
        }
        pair = Pair(left:left,right:id,share:pair?.share,stacked:stacked ? true : nil)
        if selected == id { persist() } else { selected = id }
    }

    func showAsTab(_ id:UUID) {
        guard pairedTabs?.contains(id) == true else { return }
        pair = nil
        if selected == id { persist() } else { selected = id }
    }

    func moveAdjacent(_ source:UUID,backwards:Bool) {
        guard selected==source,let index=items.firstIndex(where:{$0.id==source}) else {return}
        let target=index+(backwards ? -1 : 1)
        guard items.indices.contains(target) else {return}
        moveTab(source,to:items[target].id)
    }

    func moveTab(_ source:UUID, to target:UUID) {
        guard source != target, let from = items.firstIndex(where:{ $0.id == source }),
              let to = items.firstIndex(where:{ $0.id == target }) else { return }
        var ordered = items
        let item = ordered.remove(at:from)
        ordered.insert(item,at:to)
        items = ordered
        persist()
    }

    // Moving a visible tab swaps the panes. An unopened tab replaces just
    // the drop target. Never remove or recreate a live terminal to move it.
    func place(_ id:UUID, replacing target:UUID) {
        guard var panes = pair, panes.contains(target), items.contains(where:{ $0.id == id }) else { return }
        if panes.contains(id) && target != id {
            panes = Pair(left:panes.right,right:panes.left,share:panes.share,stacked:panes.stacked)
        } else if target == panes.left { panes.left = id }
        else { panes.right = id }
        pair = panes
        if selected == id { persist() } else { selected = id }
    }

    @Published var selected: UUID {
        didSet {
            guard oldValue != selected else { return }
            recent.removeAll { $0 == oldValue || $0 == selected }
            if items.contains(where: { $0.id == oldValue }) { recent.insert(oldValue,at:0) }
            persist()
        }
    }
    struct Record: Codable, Identifiable {
        let id: UUID
        var destination: Destination
        var hostID: UUID?
        var theme: String
        var boardID: UUID?
        var remoteSession: String?
    }
    struct Archive: Codable {
        var records: [Record]
        var selected: UUID

        var pair: Pair?
        init(records:[Record], selected:UUID, pair:Pair? = nil) {
            self.pair = pair
            self.records = records
            self.selected = selected
        }

        // A malformed tab must not prevent unrelated tabs from reopening.
        init(from decoder:Decoder) throws {
            let container = try decoder.container(keyedBy:CodingKeys.self)
            var slots = try container.nestedUnkeyedContainer(forKey:.records)
            var valid = [Record]()
            var seen = Set<UUID>()
            var conflicts = Set<UUID>()
            while !slots.isAtEnd {
                guard slots.currentIndex < 6 else {
                    throw DecodingError.dataCorruptedError(in:slots,debugDescription:"Too many saved tabs")
                }
                let slot = try slots.decode(ArchiveSlot<Record>.self)
                guard let id = slot.id else { continue }
                guard seen.insert(id).inserted else { conflicts.insert(id); continue }
                guard let record = slot.item else { continue }
                guard record.destination.routeValid, record.destination.initialCommand == nil else { continue }
                if let session = record.remoteSession,
                   record.destination.sshSession(restoring:session) != session { continue }
                valid.append(record)
            }
            records = valid.filter { !conflicts.contains($0.id) }
            guard let first = records.first else {
                throw DecodingError.dataCorruptedError(forKey:.records,in:container,debugDescription:"No usable saved tabs")
            }
            let preferred = try? container.decode(UUID.self,forKey:.selected)
            selected = records.first { $0.id == preferred }?.id ?? first.id
            if let panes = try? container.decode(Pair.self,forKey:.pair),
               panes.valid(in:Set(records.map(\.id)),selection:selected) { pair = panes }
        }
    }
    private var records = [UUID:Record]()
    private let file: URL
    private let persistent:Bool
    private let defaults: UserDefaults
    private var enabled: Bool {
        defaults.object(forKey:"session.restore") as? Bool ?? true
    }
    // Only the first open window owns automatic tab restoration. Other
    // windows can explicitly save a named layout, but never inherit or
    // overwrite another window's session metadata.
    @MainActor private static weak var primary:Tabs?
    @MainActor static func forWindow() -> Tabs {
        if primary != nil { return Tabs(persistent:false) }
        let tabs = Tabs()
        primary = tabs
        return tabs
    }

    init(storage:URL? = nil,defaults:UserDefaults = .standard,persistent:Bool = true) {
        self.persistent = persistent
        self.defaults = defaults
        file = storage ?? URL.applicationSupportDirectory.appendingPathComponent("tabs-v1.json")
        if persistent, defaults.object(forKey:"session.restore") as? Bool ?? true, let data = try? LocalArchive.history.read(file),
           let archive = try? JSONDecoder().decode(Archive.self,from:data) {
            records = Dictionary(uniqueKeysWithValues:archive.records.map { ($0.id,$0) })
            items = archive.records.map { Tab(id:$0.id,title:$0.destination.tabTitle) }
            selected = archive.selected
            pair = archive.pair
            return
        }
        let first = Tab()
        items = [first]
        selected = first.id
    }
    // A network recovery can make a tab ready repeatedly without a new login.
    func recordUse(_ id:UUID, session:UUID, hostID:UUID?, destination:Destination, in library:Library) {
        guard let index = items.firstIndex(where:{ $0.id == id }),
              items[index].lastSession != session else { return }
        items[index].lastSession = session
        library.used(hostID,for:destination)
    }

    func remember(_ id:UUID,destination:Destination,hostID:UUID?,theme:String,boardID:UUID?,remoteSession:String?) {
        guard items.contains(where:{ $0.id == id }) else { return }
        var copy = destination
        copy.skipInitialCommand()
        records[id] = Record(id:id,destination:copy,hostID:hostID,theme:theme,boardID:boardID,remoteSession:remoteSession)
        persist()
    }
    func record(_ id:UUID) -> Record? { records[id] }

    // Preference changes must not snapshot a partially edited sign-in form.
    func updateAppearance(_ id:UUID, theme:String, boardID:UUID?) {
        guard var record = records[id], record.theme != theme || record.boardID != boardID else { return }
        record.theme = theme
        record.boardID = boardID
        records[id] = record
        persist()
    }
    // Different profiles may share a socket address but use different keys or commands.
    func connectionTab(for host:Host, includePending:Bool = false) -> Tab? {
        // A second tap during sign-in should reveal that attempt. Never archive
        // an attempt or count it as a successful connection.
        func match(_ state:SessionState) -> Tab? {
            let matches = items.filter { tab in
                guard tab.state == state, let address = tab.destination else { return false }
                let id = state == .connecting ? tab.connectingHostID : records[tab.id]?.hostID
                return id == host.id && address.sameConnection(host.address)
            }
            return matches.first { $0.id == selected } ?? matches.first
        }
        if let ready = match(.ready) { return ready }
        guard includePending else { return nil }
        return match(.waitingForNetwork) ?? match(.connecting)
    }
    func forget(_ id:UUID) {
        if records.removeValue(forKey:id) != nil { persist() }
    }
    @Published var saveError = false
    func persist() {
        guard persistent else { return }
        let ordered = items.compactMap { records[$0.id] }
        do {
            if ordered.isEmpty || !enabled {
                try LocalArchive.clear(file)
            } else {
                try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
                let restoredSelection = records[selected]?.id ??
                    recent.first(where: { records[$0] != nil }) ?? ordered[0].id
                let layout = pairedTabs?.valid(in:Set(ordered.map(\.id)),selection:restoredSelection) == true ? pairedTabs : nil
                let data = try JSONEncoder().encode(Archive(records:ordered,selected:restoredSelection,pair:layout))
                try LocalArchive.history.write(data,to:file,options:Library.archiveWriteOptions)
            }
        } catch { saveError = true }
    }

    func open(host: Host? = nil) {
        guard items.count < 6 else { return }
        let item = Tab(title:host?.address.tabTitle ?? String(localized:"Quick Connect"), startingHost:host)
        items.append(item)
        selected = item.id
    }
    func rename(_ id:UUID, destination:Destination) {
        guard let index = items.firstIndex(where:{ $0.id == id }),
              items[index].title != destination.tabTitle else { return }
        items[index].title = destination.tabTitle
    }

    func update(_ id: UUID, state: SessionState, destination: Destination, hostID: UUID?) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        item.title = destination.tabTitle
        item.state = state
        item.connectingHostID = state == .connecting ? hostID : nil
        item.destination = state == .inactive ? nil : destination
        items[index] = item
    }
    func clearLastTab(_ id:UUID) {
        guard items.count == 1, items.first?.id == id else { return }
        records[id] = nil
        recent.removeAll()
        let blank = Tab()
        items = [blank]
        selected = blank.id
    }
    func remove(_ id: UUID) {
        guard items.count > 1, let index = items.firstIndex(where: { $0.id == id }) else { return }
        var neighbour: UUID?
        if let panes = pairedTabs, panes.contains(id) {
            neighbour = panes.left == id ? panes.right : panes.left
            pair = nil
        }
        items.remove(at:index)
        records[id] = nil
        recent.removeAll { $0 == id }
        if selected == id { selected = neighbour ?? recent.first ?? items[max(0,index - 1)].id }
        else { persist() }
    }
}

// Scrollback can advance between taps. Keep the last match, not the whole buffer.
struct SearchPosition<Match: Equatable> {
    private(set) var query = ""
    private(set) var count = 0
    private var index = 0
    private var match: Match?
    private var truncated = false

    var counter: String { count == 0 ? "0" : "\(index + 1)/\(count)" + (truncated ? "+" : "") }

    // A cross-tab jump is revalidated by the next live scan.
    mutating func focus(_ target:Match,query:String) {
        self.query = query
        self.match = target
    }

    mutating func move(_ delta: Int, query: String, matches: [Match], truncated: Bool) -> Match? {
        let anchor = self.query == query ? match : nil
        self.query = query
        self.truncated = truncated
        count = matches.count
        guard count > 0 else { match = nil; return nil }
        // A zero delta refreshes a returning tab without advancing its selection.
        if let anchor, let previous = matches.firstIndex(of:anchor) {
            index = (previous + delta % count + count) % count
        } else {
            index = count - 1
        }
        match = matches[index]
        return match
    }
}

// Matches use stable history coordinates. Discard rows that have scrolled
// out of the buffer, and draw the active mark last when rows share a pixel.
struct SearchMarks {
    var rows: [Int] = []
    var selected: Int?

    func fraction(for row:Int, top:Int, count:Int) -> Double? {
        guard count > 0, row >= top, row - top < count else { return nil }
        return (Double(row - top) + 0.5) / Double(count)
    }
}

enum ConnectionCheck: Equatable {
    case address, port, login, key, policy, fingerprint
    static func checks(for event:Int32) -> [Self] {
        switch event {
        case -16: return [.address]
        case -17: return [.port]
        case -1, -11, -18, -19: return [.address,.port]
        case -2: return [.port,.policy]
        case -3: return [.key]
        case -4: return [.key,.policy]
        case -5: return [.login]
        case 3: return [.fingerprint]
        default: return []
        }
    }
}

struct PaletteSearch {
    var query = "" { didSet { if query != oldValue { index = 0 } } }
    private(set) var index = 0

    func matches(_ title:String) -> Bool {
        query.split(whereSeparator:\.isWhitespace).allSatisfy {
            title.localizedStandardContains(String($0))
        }
    }

    mutating func step(backwards:Bool, count:Int) {
        guard count > 0 else { index = 0; return }
        index = (index + (backwards ? count - 1 : 1)) % count
    }
}

/// A reconnect invalidates the whole selection. Never silently shrink it
/// or allow a replacement connection to inherit an input grant.
struct BroadcastGroup:Equatable,Identifiable {
    let id = UUID()
    let source:UUID
    let members:[UUID:UUID]

    init?(source:UUID,selected:Set<UUID>,live:[UUID:UUID]) {
        guard selected.contains(source), (2...6).contains(selected.count),
              selected.isSubset(of:Set(live.keys)) else { return nil }
        self.source = source
        members = live.filter { selected.contains($0.key) }
    }
    func valid(source:UUID,live:[UUID:UUID]) -> Bool {
        self.source == source && members.allSatisfy { live[$0.key] == $0.value }
    }
}

// A named layout contains references only. Resolve the current profiles on
// every open, including changes to login, jump hosts and key policies.
struct SavedWorkspace:Codable,Identifiable,Equatable {
    var id = UUID()
    let name:String
    let hosts:[UUID]
    let selection:Int
    let panes:[Int]
    var share:Double? = nil
    var stacked:Bool? = nil

    var valid:Bool {
        !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && name.count <= 64 &&
        name.utf8.count <= 256 && !name.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl
        } && (1...6).contains(hosts.count) && hosts.indices.contains(selection) &&
        ((panes.isEmpty && share==nil && stacked != true) || (panes.count == 2 && Tabs.Pair.validShare(share) && panes[0] != panes[1] &&
            panes.allSatisfy(hosts.indices.contains)))
    }
}

// A slot represents a tab, even when several tabs point at the same server.
// Keep focus and pane placement attached to slots across edits and reordering.
struct WorkspaceDraft {
    struct Slot:Identifiable {
        let id=UUID()
        var host:UUID
    }
    let original:SavedWorkspace
    var name:String
    var slots:[Slot]
    var focus:UUID
    private(set) var pair:Tabs.Pair?

    init(_ layout:SavedWorkspace) {
        original=layout
        name=layout.name
        let tabs=layout.hosts.map { Slot(host:$0) }
        slots=tabs
        focus=tabs[layout.selection].id
        if layout.panes.count == 2 {
            pair=Tabs.Pair(left:tabs[layout.panes[0]].id,right:tabs[layout.panes[1]].id,share:layout.share,stacked:layout.stacked)
        }
    }

    mutating func select(_ id:UUID) {
        if slots.contains(where:{$0.id==id}) { focus=id }
    }

    mutating func setSplit(_ enabled:Bool) {
        guard enabled else { pair=nil; return }
        guard pair==nil,let other=slots.first(where:{$0.id != focus}) else {return}
        pair=Tabs.Pair(left:focus,right:other.id)
    }

    mutating func place(_ id:UUID, onRight:Bool) {
        guard var next=pair,slots.contains(where:{$0.id==id}) else {return}
        if next.contains(id) {
            if (next.right==id) != onRight { next=Tabs.Pair(left:next.right,right:next.left,share:next.share,stacked:next.stacked) }
        } else if onRight { next.right=id }
        else { next.left=id }
        pair=next
    }

    mutating func setStacked(_ value:Bool) {
        pair?.stacked=value ? true : nil
    }

    mutating func resize(_ share:Double) {
        if Tabs.Pair.validShare(share) { pair?.share=share }
    }

    mutating func remove(_ id:UUID) {
        guard slots.count>1,let index=slots.firstIndex(where:{$0.id==id}) else {return}
        slots.remove(at:index)
        if focus==id {
            if let pair,pair.contains(id) { focus=pair.left==id ? pair.right : pair.left }
            else { focus=slots[0].id }
        }
        if pair?.contains(id)==true {pair=nil}
    }

    var layout:SavedWorkspace? {
        let ids=slots.map(\.id)
        guard let selection=ids.firstIndex(of:focus) else {return nil}
        var panes=[Int]()
        if let pair {
            guard let left=ids.firstIndex(of:pair.left),let right=ids.firstIndex(of:pair.right) else {return nil}
            panes=[left,right]
        }
        let result=SavedWorkspace(id:original.id,name:name.trimmingCharacters(in:.whitespacesAndNewlines),
            hosts:slots.map(\.host),selection:selection,panes:panes,share:pair?.share,stacked:pair?.stacked)
        return result.valid ? result : nil
    }
}

final class WorkspaceStore:ObservableObject {
    @Published private(set) var items = [SavedWorkspace]()
    @Published var failed = false
    private let url:URL

    init(url:URL = URL.applicationSupportDirectory.appendingPathComponent("workspaces-v1.json")) {
        self.url = url
        do { items = try read() } catch { failed = true }
    }

    private func read() throws -> [SavedWorkspace] {
        do {
            let list = try JSONDecoder().decode([SavedWorkspace].self,from:LocalArchive.history.read(url))
            guard list.count <= 32, Set(list.map(\.id)).count == list.count,
                  list.allSatisfy(\.valid) else { throw CocoaError(.fileReadCorruptFile) }
            return list
        } catch CocoaError.fileReadNoSuchFile { return [] }
    }

    func canSave(_ layout:SavedWorkspace) -> Bool {
        items.count < 32 && layout.valid &&
            !items.contains { $0.id == layout.id || $0.name.localizedCaseInsensitiveCompare(layout.name) == .orderedSame }
    }
    func save(_ layout:SavedWorkspace) {
        guard canSave(layout) else { return }
        replace(items + [layout])
    }
    func canEdit(_ layout:SavedWorkspace)->Bool {
        layout.valid && !items.contains {
            $0.id != layout.id && $0.name.localizedCaseInsensitiveCompare(layout.name) == .orderedSame
        }
    }
    func update(_ draft:WorkspaceDraft) {
        guard let layout=draft.layout,canEdit(layout),let index=items.firstIndex(of:draft.original) else {
            failed=true
            return
        }
        var next=items
        next[index]=layout
        replace(next)
    }
    func remove(_ id:UUID) { replace(items.filter { $0.id != id }) }
    func verifiedItems() throws -> [SavedWorkspace] {
        guard try read()==items else { throw CocoaError(.fileWriteUnknown) }
        return items
    }

    private func commit(_ list:[SavedWorkspace]) throws {
        _=try verifiedItems()
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try LocalArchive.history.write(JSONEncoder().encode(list),to:url,options:Library.archiveWriteOptions)
        items=list
    }

    func syncRecords(_ updated:[SavedWorkspace]) throws {
        guard Set(items.map(\.id)).isSubset(of:updated.map(\.id)) else {throw CocoaError(.fileWriteUnknown)}
        if items != updated {try commit(updated)}
    }

    func appendRestored(_ added:[SavedWorkspace]) throws {
        guard !added.isEmpty else {return}
        let list=items+added
        guard list.count<=32,Set(list.map(\.id)).count==list.count,list.allSatisfy(\.valid) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try commit(list)
    }

    private func replace(_ list:[SavedWorkspace]) {
        do { try commit(list); failed=false } catch { failed=true }
    }
}

extension Tabs {
    func layout(named name:String) -> SavedWorkspace? {
        let ids = items.map(\.id)
        let hosts = ids.compactMap { records[$0]?.hostID }
        guard hosts.count == ids.count, let index = ids.firstIndex(of:selected) else { return nil }
        let panes = pairedTabs.map { [$0.left,$0.right].compactMap { ids.firstIndex(of:$0) } } ?? []
        let result = SavedWorkspace(name:name.trimmingCharacters(in:.whitespacesAndNewlines),
                                  hosts:hosts,selection:index,panes:panes,share:pairedTabs?.share,stacked:pairedTabs?.stacked)
        return result.valid ? result : nil
    }

    enum OpenError:Error { case unavailable, full }

    // Plan the entire operation before changing a single live tab. A repeated
    // host in the layout must occupy distinct tabs even when already connected.
    func restore(_ layout:SavedWorkspace,hosts:[Host],unmounted:Bool,handoff:String?=nil) throws {
        if let handoff {
            guard layout.hosts.count==1, let host=hosts.first(where:{$0.id==layout.hosts.first}),
                  host.address.hops.isEmpty, host.address.sshSession(restoring:handoff)==handoff
            else {throw OpenError.unavailable}
        }
        guard layout.valid else { throw OpenError.unavailable }
        var remaining = items
        if unmounted, remaining.count == 1, records.isEmpty, remaining[0].state == .inactive,
           remaining[0].startingHost == nil { remaining.removeAll() }
        var ordered = [Tab]()
        var next = records
        for id in layout.hosts {
            guard let profile = hosts.first(where:{ $0.id == id }), profile.address.routeValid else {
                throw OpenError.unavailable
            }
            var destination = profile.address
            destination.skipInitialCommand()
            if let index = remaining.firstIndex(where:{ item in
                guard let record = records[item.id], record.hostID == id, item.state != .connecting,
                      handoff == nil || record.remoteSession == handoff else { return false }
                if let live = item.destination { return live.sameConnection(profile.address) }
                return record.destination.sameConnection(destination)
            }) {
                ordered.append(remaining.remove(at:index))
            } else {
                let tab = Tab(title:destination.tabTitle)
                ordered.append(tab)
                next[tab.id] = Record(id:tab.id,destination:destination,hostID:id,
                    theme:profile.theme,boardID:profile.boardID,remoteSession:handoff)
            }
        }
        guard ordered.count + remaining.count <= 6 else { throw OpenError.full }
        records = next
        items = ordered + remaining
        pair = layout.panes.isEmpty ? nil :
            Pair(left:ordered[layout.panes[0]].id,right:ordered[layout.panes[1]].id,share:layout.share,stacked:layout.stacked)
        let focus = ordered[layout.selection].id
        if selected == focus { persist() } else { selected = focus }
    }
}
