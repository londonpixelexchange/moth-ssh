import Foundation
import Combine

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
        let cols, rows: UInt32
    }
    private var sent: Grid?
    private var pending: Grid?

    mutating func request(_ cols:Int, _ rows:Int) {
        guard cols > 0, rows > 0, let width = UInt32(exactly:cols), let height = UInt32(exactly:rows) else { return }
        let grid = Grid(cols:width,rows:height)
        pending = grid == sent ? nil : grid
    }

    mutating func flush(_ send:(UInt32,UInt32) -> Bool) {
        guard let grid = pending, send(grid.cols,grid.rows) else { return }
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

        init(records:[Record], selected:UUID) {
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
        }
    }
    private var records = [UUID:Record]()
    private let file: URL
    private let defaults: UserDefaults
    private var enabled: Bool {
        defaults.object(forKey:"session.restore") as? Bool ?? true
    }
    init(storage:URL? = nil,defaults:UserDefaults = .standard) {
        self.defaults = defaults
        file = storage ?? URL.applicationSupportDirectory.appendingPathComponent("tabs-v1.json")
        if defaults.object(forKey:"session.restore") as? Bool ?? true, let data = try? LocalArchive.history.read(file),
           let archive = try? JSONDecoder().decode(Archive.self,from:data) {
            records = Dictionary(uniqueKeysWithValues:archive.records.map { ($0.id,$0) })
            items = archive.records.map { Tab(id:$0.id,title:$0.destination.tabTitle) }
            selected = archive.selected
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
        let ordered = items.compactMap { records[$0.id] }
        do {
            if ordered.isEmpty || !enabled {
                try LocalArchive.clear(file)
            } else {
                try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
                let restoredSelection = records[selected]?.id ??
                    recent.first(where: { records[$0] != nil }) ?? ordered[0].id
                let data = try JSONEncoder().encode(Archive(records:ordered,selected:restoredSelection))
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
        items.remove(at:index)
        records[id] = nil
        recent.removeAll { $0 == id }
        if selected == id { selected = recent.first ?? items[max(0,index - 1)].id }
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
