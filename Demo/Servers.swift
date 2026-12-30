import Foundation
import Combine
import Darwin

// Accept URI-style brackets around numeric IPv6 literals. Leave hostnames alone
// so that jump hosts still resolve names on their own network.
enum IPv6Literal {
    static func canonical(_ input:String) -> String? {
        guard input.contains(":"), !input.contains("\0") else { return nil }
        let value = input.hasPrefix("[") && input.hasSuffix("]") ? String(input.dropFirst().dropLast()) : input
        var address = in6_addr()
        guard inet_pton(AF_INET6,value,&address) == 1 else { return nil }
        var buffer = [CChar](repeating:0,count:Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6,&address,&buffer,socklen_t(buffer.count)) != nil else { return nil }
        return String(cString:buffer)
    }
}

// A damaged profile or tab can still carry a valid identifier. Retain
// that identifier so a second record with the same ID is never selected.
struct ArchiveSlot<Item:Decodable & Identifiable>: Decodable where Item.ID == UUID {
    private enum CodingKeys: CodingKey { case id }
    let item: Item?
    let id: UUID?
    init(from decoder:Decoder) {
        item = try? Item(from:decoder)
        if let item { id = item.id }
        else {
            let fields = try? decoder.container(keyedBy:CodingKeys.self)
            id = try? fields?.decode(UUID.self,forKey:.id)
        }
    }
}

struct JumpHost: Codable, Hashable, Identifiable {
    var id = UUID()
    var host = ""
    var user = ""
    var port = "22"
    var pin = ""
    var policy = 0
    var identityID: UUID?
    var title: String { "\(user)@\(host) · \(port)" }
    var connectionHost: String { IPv6Literal.canonical(host) ?? host }
    var endpoint: String { connectionHost.lowercased() + ":" + String(UInt16(port) ?? 0) }
    func sameLogin(as other:JumpHost) -> Bool {
        endpoint == other.endpoint && user.utf8.elementsEqual(other.user.utf8) &&
            pin == other.pin && policy == other.policy && identityID == other.identityID
    }
    static func validField(_ value:String) -> Bool {
        !value.isEmpty && !value.unicodeScalars.contains {
            $0.properties.isWhitespace || $0.properties.generalCategory == .control
        }
    }
    var valid: Bool {
        Self.validField(host) && Self.validField(user) && (UInt16(port) ?? 0) > 0 &&
        (0...2).contains(policy) && !pin.utf8.contains(0)
    }
}

enum Transport: String, Codable, CaseIterable {
    case ssh = "SSH", telnet = "Telnet", mosh = "Mosh", eternal = "Eternal Terminal"
    var code: UInt8 {
        switch self { case .ssh: 0; case .telnet: 1; case .mosh: 2; case .eternal: 3 }
    }
}

enum ImportFile {
    static let serverLimit = 512 * 1024

    static func read(_ url:URL, limit:Int = serverLimit) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try readRegularFile(url,limit:limit)
    }

    // Validate the opened file, not a path that can change before the read.
    // Nonblocking open also lets us reject named pipes without waiting.
    fileprivate static func readRegularFile(_ url:URL,limit:Int) throws -> Data {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path,O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        }
        guard fd >= 0 else {
            throw CocoaError(errno == ENOENT ? .fileReadNoSuchFile : .fileReadUnknown)
        }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard info.st_size <= limit else { throw CocoaError(.fileReadTooLarge) }
        let data = try readDescriptor(fd,limit:Int(info.st_size))
        guard data.count == info.st_size else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    private static func readDescriptor(_ descriptor:Int32,limit:Int) throws -> Data {
        try collect(limit:limit) { buffer in
            while true {
                let n = Darwin.read(descriptor,buffer.baseAddress!,buffer.count)
                if n < 0 && errno == EINTR { continue }
                guard n >= 0 else { throw CocoaError(.fileReadUnknown) }
                return n
            }
        }
    }

    // A provider may return short reads. Only EOF confirms that the file fits.
    static func collect(limit:Int, read:(UnsafeMutableRawBufferPointer) throws -> Int) throws -> Data {
        var bytes = Data(count:limit + 1)
        do {
            let count = try bytes.withUnsafeMutableBytes { (buffer:UnsafeMutableRawBufferPointer) -> Int in
                var offset = 0
                while offset < buffer.count {
                    let n = try read(UnsafeMutableRawBufferPointer(rebasing:buffer[offset...]))
                    if n == 0 { return offset }
                    offset += n
                }
                throw CocoaError(.fileReadTooLarge)
            }
            bytes.count = count
            return bytes
        } catch {
            bytes.resetBytes(in:bytes.indices)
            throw error
        }
    }
}

// App-owned archives are replaced atomically. Check the opened file before
// allocating storage, and never traverse a directory when clearing history.
enum LocalArchive {
    case library, history
    var limit:Int { self == .library ? 64 * 1024 * 1024 : 1024 * 1024 }

    func read(_ url:URL) throws -> Data {
        try ImportFile.readRegularFile(url,limit:limit)
    }

    private static func exists(_ url:URL) throws -> Bool {
        var info = stat()
        if lstat(url.path,&info) != 0 {
            if errno == ENOENT { return false }
            throw CocoaError(.fileReadUnknown)
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadCorruptFile) }
        return true
    }

    func write(_ data:Data,to url:URL,options:Data.WritingOptions) throws {
        guard data.count <= limit else { throw CocoaError(.fileWriteUnknown) }
        _ = try Self.exists(url)
        try data.write(to:url,options:options.union(.atomic))
    }

    static func clear(_ url:URL) throws {
        guard try exists(url) else { return }
        guard unlink(url.path) == 0 || errno == ENOENT else { throw CocoaError(.fileWriteUnknown) }
    }
}

enum KeyFileInput {
    case stored, temporary

    // Files providers may block even when reading a small key.
    func load(_ url:URL) async throws -> Data {
        try Task.checkCancellation()
        let worker = Task.detached(priority:.userInitiated) {
            try Task.checkCancellation()
            return try read(url)
        }
        return try await withTaskCancellationHandler {
            var bytes = try await worker.value
            if Task.isCancelled {
                bytes.resetBytes(in:bytes.indices)
                throw CancellationError()
            }
            return bytes
        } onCancel: { worker.cancel() }
    }

    func read(_ url:URL) throws -> Data {
        var bytes = try ImportFile.read(url,limit:self == .stored ? 65535 : 131072)
        guard !bytes.isEmpty, !bytes.contains(0),
              self == .stored || bytes.starts(with:"-----BEGIN OPENSSH PRIVATE KEY-----".utf8) else {
            bytes.resetBytes(in:bytes.indices)
            throw CocoaError(.fileReadCorruptFile)
        }
        return bytes
    }
}

// Transient Quick Connect input. Never included in saved profiles or restored tabs.
struct LoginInput {
    var password = ""
    private(set) var key: Data?

    mutating func prepareForEdit(from old:Destination,to new:Destination) {
        if old.mode != new.mode || !old.target.sameLogin(as:new.target) { replaceKey() }
    }

    mutating func replaceKey(with data: Data? = nil) {
        // A key passphrase must never become a login password, or vice versa.
        password = ""
        if let range = key?.indices { key?.resetBytes(in:range) }
        key = data
    }
}

// The jump editor can change a hop in place while the sign-in form is offscreen.
// Check the account at read time, even before SwiftUI delivers a change callback.
struct JumpSecrets {
    private struct Entry {
        let node: JumpHost
        let value: String
    }
    private var entries: [UUID:Entry] = [:]

    subscript(hop:JumpHost) -> String {
        get {
            guard let entry = entries[hop.id], entry.node.sameLogin(as:hop) else { return "" }
            return entry.value
        }
        set {
            entries[hop.id] = newValue.isEmpty ? nil :
                Entry(node:hop,value:newValue)
        }
    }

    // Only explicit approval of the current offer may carry a password
    // across a fingerprint change. Manual edits invalidate it immediately.
    mutating func verify(_ offer:HostKeyOffer, for destination:Destination) -> Destination? {
        guard let updated = offer.verified(destination) else { return nil }
        if destination.hops.indices.contains(offer.index) {
            let value = self[destination.hops[offer.index]]
            self[updated.hops[offer.index]] = value
        }
        return updated
    }

    mutating func retainMatching(_ hops:[JumpHost]) {
        entries = entries.filter { id,entry in
            hops.contains { $0.id == id && entry.node.sameLogin(as:$0) }
        }
    }
}

// Keep the displayed fingerprint paired with the route that produced it.
struct HostKeyOffer: Equatable {
    let id = UUID()
    let route: [JumpHost]
    let index: Int
    let fingerprint: String
    let endpoint: String

    func verified(_ destination:Destination) -> Destination? {
        guard destination.mode != .telnet, !fingerprint.isEmpty, route.indices.contains(index),
              route[index].pin.isEmpty, route.count == destination.hops.count + 1 else { return nil }
        let current = destination.hops + [destination.target]
        guard zip(route,current).allSatisfy({ old,new in
            old.sameLogin(as:new)
        }) else { return nil }
        var copy = destination
        if index == copy.hops.count { copy.pin = fingerprint }
        else { copy.hops[index].pin = fingerprint }
        return copy
    }
}

struct Destination: Codable, Hashable {
    var transport: Transport?
    var keepalive: Int?
    var reconnect: Bool?
    var tmux: String?
    var disableAutomaticTmux: Bool?
    var automaticTmux: Bool {
        mode == .ssh && tmux == nil && disableAutomaticTmux == false && (initialCommand ?? "").isEmpty
    }
    var usesTmux: Bool {
        get { automaticTmux || tmux != nil }
        set {
            disableAutomaticTmux = !newValue
            if !newValue { tmux = nil }
            else if !automaticTmux { tmux = "moth" }
        }
    }
    func sshSession(restoring: String?) -> String? {
        guard mode == .ssh, usesTmux, tmuxValid else { return nil }
        if let restoring {
            if let tmux { return restoring == tmux ? tmux : nil }
            // Generated tab names are distinct from user-selected named sessions.
            guard let id = UUID(uuidString:String(restoring.dropFirst(5))),
                  restoring == "moth-" + id.uuidString.lowercased() else { return nil }
            return restoring
        }
        return tmux ?? ("moth-" + UUID().uuidString.lowercased())
    }
    var eternalPort: String?
    var mode: Transport {
        get { transport ?? .ssh }
        set {
            guard mode != newValue else { return }
            if newValue == .telnet || mode == .telnet {
                port = newValue == .telnet ? "23" : "22"
                identityID = nil
                initialCommand = nil
                pin = ""
                usesTmux = false
                user = ""
            }
            transport = newValue
        }
    }
    var servicePort: String {
        get { eternalPort ?? "2022" }
        set { eternalPort = newValue }
    }
    var interval: Int {
        get { keepalive ?? 30 }
        set { keepalive = newValue }
    }
    var autoReconnect: Bool {
        get { reconnect ?? true }
        set { reconnect = newValue }
    }
    var tmuxValid: Bool {
        guard let tmux else { return true }
        return !tmux.isEmpty && !tmux.hasPrefix("-") && tmux.utf8.count <= 64 &&
            tmux.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }
    var resumeCommand: String? {
        guard let tmux, mode != .telnet, tmuxValid else { return nil }
        return "exec tmux new-session -A -s " + tmux
    }

    var host = ""
    var user = ""
    var port = "22"
    var pin = ""
    var policy = 0
    var label = ""
    var identityID: UUID?
    var initialCommand: String?
    var initialCommandValid: Bool {
        guard let initialCommand else { return true }
        return initialCommand.utf8.count <= 4096 &&
            !initialCommand.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains)
    }
    mutating func skipInitialCommand() {
        // Removing a command must not switch a plain shell into a managed session.
        if !usesTmux { disableAutomaticTmux = true }
        initialCommand = nil
    }
    // Quick Connect can start with a saved server or restored tab. Do not
    // carry its sign-in key or startup actions over to another destination.
    mutating func detachInheritedLogin() {
        identityID = nil
        usesTmux = false
        skipInitialCommand()
        label = ""
    }
    mutating func changeQuickTarget(_ field: WritableKeyPath<Destination,String>, to value: String, inherited: Bool) {
        guard !self[keyPath:field].utf8.elementsEqual(value.utf8) else { return }
        if inherited { detachInheritedLogin() }
        else { skipInitialCommand() }
        self[keyPath:field] = value
    }
    var jumps: [JumpHost]?
    var hops: [JumpHost] {
        get { jumps ?? [] }
        set { jumps = newValue.isEmpty ? nil : newValue }
    }
    var target: JumpHost {
        JumpHost(host:host,user:mode == .telnet ? "telnet" : user,port:port,pin:pin,policy:policy,identityID:identityID)
    }
    var routeValid: Bool {
        guard (mode == .ssh || hops.isEmpty), (mode == .telnet || tmuxValid),
              (mode != .eternal || (UInt16(servicePort) ?? 0) > 0), (0...3600).contains(interval) else { return false }
        let route = hops + [target]
        return hops.count <= 4 && route.allSatisfy(\.valid) &&
            Set(route.map(\.endpoint)).count == route.count && Set(hops.map(\.id)).count == hops.count
    }
    enum FilesIssue { case transport, jumpHosts, authentication, invalidSettings, missingPin }

    var filesIssue: FilesIssue? {
        guard mode == .ssh else { return .transport }
        guard hops.isEmpty else { return .jumpHosts }
        guard policy != 2 || identityID != nil else { return .authentication }
        guard routeValid else { return .invalidSettings }
        guard !pin.isEmpty else { return .missingPin }
        return nil
    }

    func sameRoute(_ other:Destination) -> Bool {
        mode == other.mode && tmux == other.tmux &&
            (mode != .eternal || UInt16(servicePort) == UInt16(other.servicePort)) &&
            hops.elementsEqual(other.hops) { $0.endpoint == $1.endpoint && $0.user == $1.user }
    }
    // A profile can be edited while its previous connection is still open.
    // Match credentials and trust settings at every hop, ignoring UI-only IDs.
    func sameConnection(_ other:Destination) -> Bool {
        guard sameRoute(other), target.endpoint == other.target.endpoint,
              user == other.user, automaticTmux == other.automaticTmux else { return false }
        if mode == .telnet { return true }
        return target.sameLogin(as:other.target) && hops.elementsEqual(other.hops) { $0.sameLogin(as:$1) }
    }
    var title: String { (mode == .telnet ? "" : user + "@") + (label.isEmpty ? host : label) }
}

struct SymbolSearch {
    private let terms: [String]
    private let exact: String

    init(_ query:String) {
        terms = query.lowercased().split(whereSeparator:\.isWhitespace).map(String.init)
        exact = terms.joined(separator:".")
    }

    func results(in names:[String], available:(String) -> Bool) -> [String] {
        guard !terms.isEmpty else { return names }
        var direct = [String](), other = [String]()
        for name in names where name != exact {
            if name.contains(exact) { direct.append(name) }
            else if terms.count > 1 && terms.allSatisfy({ name.contains($0) }) { other.append(name) }
        }
        // Exact matches must pass the same catalogue review as browsing.
        return (names.contains(exact) && available(exact) ? [exact] : []) + direct + other
    }
}

struct ServerBadge: Codable, Hashable {
    var type = "Server"
    var colour = -1
    var variant = 0
    var image: Data?
    var symbol: String?
    var foreground: Int?
    var background: Int?
    var outline: String?
    var clear: Bool?
}

struct Host: Codable, Identifiable, Hashable {
    var id = UUID()
    var address: Destination
    var group = ""
    var favourite = false
    var lastUsed: Date?
    var connections: [Date]?
    var history: [Date] { connections ?? lastUsed.map { [$0] } ?? [] }
    var theme = ""
    // Missing on older saved hosts. Quick connections also default to protection.
    var limitFingerprinting: Bool?
    var badge: ServerBadge?
    var boardID: UUID?

    // An open tab can outlive a profile being repointed in another window.
    func represents(_ destination:Destination) -> Bool {
        address.mode == destination.mode && address.target.endpoint == destination.target.endpoint &&
            address.target.user == destination.target.user
    }

    func editorDraft(destination:Destination, theme:String, boardID:UUID?, live:Bool) -> Host {
        // A live tab may predate edits made in the library.
        guard !live else { return self }
        var draft = self
        draft.address = destination
        draft.theme = theme
        draft.boardID = boardID
        return draft
    }
}

struct DiscoveryEndpoint: Codable, Hashable, Identifiable {
    let host: String
    var port = "22"
    var mode: Transport = .ssh
    var label = ""
    // Legacy recent entries only recorded the SSH bootstrap port.
    private var eternalPort: String?
    private var servicePort: String { eternalPort ?? "2022" }
    var id: String {
        let base = "\(mode.rawValue)/\(IPv6Literal.canonical(host) ?? host.lowercased())/\(UInt16(port).map(String.init) ?? port)"
        return mode == .eternal ? base + "/" + (UInt16(servicePort).map(String.init) ?? servicePort) : base
    }
    var portSummary: String {
        guard mode == .eternal else { return port }
        return "\(String(localized:"SSH port")) \(port) · \(String(localized:"ET port")) \(servicePort)"
    }

    init(host:String, label:String = "") {
        self.host = host
        self.label = label
    }
    init(_ address:Destination) {
        host = address.host
        port = address.port
        mode = address.mode
        if mode == .eternal { eternalPort = address.servicePort }
    }
    // A bad history row should not hide other usable destinations. History
    // stores endpoints only, so ignore any labels from older archives.
    private struct RecentSlot: Decodable {
        let endpoint: DiscoveryEndpoint?
        init(from decoder:Decoder) {
            guard var item = try? DiscoveryEndpoint(from:decoder),
                  JumpHost.validField(item.host), (UInt16(item.port) ?? 0) > 0,
                  item.mode != .eternal || (UInt16(item.servicePort) ?? 0) > 0 else {
                endpoint = nil
                return
            }
            item.label = ""
            if item.mode != .eternal { item.eternalPort = nil }
            endpoint = item
        }
    }
    static func recentEndpoints(_ data:Data) throws -> [DiscoveryEndpoint] {
        let rows = try JSONDecoder().decode([RecentSlot].self,from:data)
        var seen = Set<String>()
        var endpoints = [DiscoveryEndpoint]()
        for row in rows {
            guard let endpoint = row.endpoint, seen.insert(endpoint.id).inserted else { continue }
            endpoints.append(endpoint)
            if endpoints.count == 20 { break }
        }
        return endpoints
    }

    func draft(policy:Int,group:String) -> Host {
        var address = Destination(policy:policy)
        address.mode = mode
        address.host = host
        address.port = port
        if mode == .eternal { address.servicePort = servicePort }
        address.label = label
        return Host(address:address,group:group)
    }

    static func advertised(name:String, host:String?, port:Int) -> Self? {
        guard var host, (1...65535).contains(port) else { return nil }
        if host.last == "." { host.removeLast() }
        guard host.utf8.count <= 253, host.lowercased().hasSuffix(".local") else { return nil }
        for label in host.split(separator:".",omittingEmptySubsequences:false) {
            guard (1...63).contains(label.utf8.count), label.first != "-", label.last != "-",
                  label.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 })
            else { return nil }
        }
        var endpoint = Self(host:host,label:name)
        endpoint.port = String(port)
        return endpoint
    }

    static func resolve(_ name:String) throws -> String {
        guard !name.isEmpty, name.utf8.count <= 253,
              !name.contains(where:{ $0.isWhitespace || $0.isNewline || $0 == "\0" }) else {
            throw URLError(.badURL)
        }
        if let literal = IPv6Literal.canonical(name) { return literal }
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name,nil,nil,&first) == 0, let first else { throw URLError(.cannotFindHost) }
        defer { freeaddrinfo(first) }
        var buffer = [CChar](repeating:0,count:Int(NI_MAXHOST))
        guard getnameinfo(first.pointee.ai_addr,first.pointee.ai_addrlen,&buffer,socklen_t(buffer.count),nil,0,NI_NUMERICHOST) == 0 else { throw URLError(.cannotFindHost) }
        return String(cString:buffer)
    }

    static func routerCSV(_ data:Data) throws -> [Self] {
        guard data.count <= ImportFile.serverLimit, !data.contains(0), let text = String(data:data,encoding:.utf8) else { throw CocoaError(.fileReadCorruptFile) }
        var lines = text.drop(while:{ $0 == "\u{FEFF}" }).split(whereSeparator:\.isNewline).makeIterator()
        guard let header = lines.next() else { return [] }
        var inQuotes = false
        let delimiter = header.first { char in
            if char == "\"" { inQuotes.toggle() }
            return !inQuotes && (char == ";" || char == ",")
        } ?? ","
        func fields(_ line:Substring) -> [String] {
            var row = [String](), field = "", quoted = false
            var closed = false
            var index = line.startIndex
            while index < line.endIndex {
                let char = line[index]
                line.formIndex(after:&index)
                if quoted {
                    if char != "\"" { field.append(char) }
                    else if index < line.endIndex && line[index] == "\"" {
                        field.append("\"")
                        line.formIndex(after:&index)
                    } else { quoted = false; closed = true }
                } else if char == delimiter {
                    row.append(field.trimmingCharacters(in:.whitespaces))
                    field = ""
                    closed = false
                } else if closed {
                    if !char.isWhitespace { return [] }
                } else if char == "\"" {
                    guard field.allSatisfy(\.isWhitespace) else { return [] }
                    quoted = true
                } else { field.append(char) }
            }
            if quoted { return [] }
            row.append(field.trimmingCharacters(in:.whitespaces))
            return row
        }
        let keys = fields(header).map { $0.lowercased().filter(\.isLetter) }
        let columns = keys.indices.filter { ["ip","ipaddress","address","ipv","ipvaddress"].contains(keys[$0]) }
        guard !columns.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let name = keys.firstIndex { ["hostname","host","device","devicename","clientname","name"].contains($0) }
        var seen = Set<String>(), result = [Self]()
        while let line = lines.next(), result.count < 512 {
            let row = fields(line)
            guard row.count == keys.count else { continue }
            let label = name.map { String(row[$0].prefix(100)) } ?? ""
            for column in columns where result.count < 512 {
                let value = row[column]
                guard !value.contains("\0") else { continue }
                var v4 = in_addr()
                let canonical: String
                if inet_pton(AF_INET,value,&v4) == 1 {
                    canonical = value
                } else if let literal = IPv6Literal.canonical(value) {
                    canonical = literal
                } else { continue }
                if seen.insert(canonical).inserted { result.append(Self(host:canonical,label:label)) }
            }
        }
        return result
    }
}

final class Library: ObservableObject {
    @Published private(set) var recents = [DiscoveryEndpoint]()
    static var archiveWriteOptions: Data.WritingOptions {
        #if os(iOS)
        return [.atomic,.completeFileProtection]
        #else
        // Command-line model tests use a temporary directory on macOS.
        return .atomic
        #endif
    }
    private var recentFile: URL? { (try? location)?.appendingPathExtension("recent") }
    @discardableResult func clearRecents() -> Bool {
        do {
            let file = try location.appendingPathExtension("recent")
            try LocalArchive.clear(file)
            recents = []
            return true
        } catch {
            if !rememberRecent { recents = [] }
            issue = error.localizedDescription
            return false
        }
    }
    func profiles(for identifiers:[UUID]) -> [Host] {
        let byID = Dictionary(uniqueKeysWithValues:hosts.map { ($0.id,$0) })
        var seen = Set<UUID>()
        return identifiers.compactMap { seen.insert($0).inserted ? byID[$0] : nil }
    }

    func savedProfiles(for endpoint:DiscoveryEndpoint) -> [Host] {
        let key = endpoint.id
        return hosts.filter { $0.address.hops.isEmpty && DiscoveryEndpoint($0.address).id == key }
    }
    private let defaults: UserDefaults
    private var rememberRecent: Bool { defaults.object(forKey:"servers.rememberRecent") as? Bool ?? true }
    private func remember(_ address:Destination) {
        guard address.hops.isEmpty, address.routeValid, rememberRecent,
              let recentFile else { return }
        let endpoint = DiscoveryEndpoint(address)
        guard savedProfiles(for:endpoint).isEmpty else { return }
        recents = [endpoint] + recents.filter { $0.id != endpoint.id }.prefix(19)
        do { try LocalArchive.history.write(JSONEncoder().encode(recents),to:recentFile,options:Self.archiveWriteOptions) }
        catch { issue = error.localizedDescription }
    }

    // Store independent folders and server membership in one atomic write.
    private struct FolderArchive: Encodable {
        let folders: [String]
        let folded: [String]
        let hosts: [Host]
    }
    private struct FolderSnapshot: Decodable {
        let folders: [String]
        let folded: [String]
        let hosts: [ArchiveSlot<Host>]
    }
    @Published private(set) var hosts: [Host] = []
    @Published private var savedFolders = Set<String>()
    @Published private(set) var foldedFolders = Set<String>()

    @discardableResult func toggleFolder(_ group:String) -> Bool {
        guard hosts.contains(where:{ $0.group == group }) else { return false }
        return commit(hosts,folded:foldedFolders.symmetricDifference([group]))
    }

    var groups: [String] {
        savedFolders.union(hosts.map(\.group)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func folderName(_ input:String, replacing old:String? = nil) -> String? {
        let name = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, name != old, !name.contains(where:{ $0.isNewline }),
              name.localizedCaseInsensitiveCompare(String(localized:"Unfiled")) != .orderedSame,
              !groups.contains(where:{ $0 != old && $0.localizedCaseInsensitiveCompare(name) == .orderedSame })
        else { return nil }
        return name
    }

    func saveFolder(_ input:String, replacing old:String? = nil) -> String? {
        guard let name = folderName(input,replacing:old) else { return nil }
        var folders = savedFolders
        var folded = foldedFolders
        var updated = hosts
        if let old {
            guard !old.isEmpty, groups.contains(old) else { return nil }
            folders.remove(old)
            if folded.remove(old) != nil { folded.insert(name) }
            for i in updated.indices where updated[i].group == old { updated[i].group = name }
        }
        folders.insert(name)
        return commit(updated,folders:folders,folded:folded) ? name : nil
    }

    func deleteEmptyFolder(_ name:String) -> Bool {
        guard savedFolders.contains(name), !hosts.contains(where:{ $0.group == name }) else { return false }
        return commit(hosts,folders:savedFolders.subtracting([name]))
    }
    @Published var issue = ""
    private let storage: URL?
    private var location: URL {
        get throws {
            if let storage { return storage }
            let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
            return folder.appendingPathComponent("hosts-v1.json")
        }
    }
    private(set) var loaded = false
    init(storage:URL? = nil, defaults:UserDefaults = .standard) {
        self.storage = storage
        self.defaults = defaults
        if rememberRecent, let recentFile, let data = try? LocalArchive.history.read(recentFile),
           let recent = try? DiscoveryEndpoint.recentEndpoints(data) {
            recents = recent
        }
        #if DEBUG && targetEnvironment(simulator)
        if storage == nil && ProcessInfo.processInfo.arguments.contains("-ServerPreview") {
            let examples = [("Studio","Desktop","Home"),("Archive","Storage","Home"),("Edge","VM","Home"),("Gateway","Router","Home"),("Build","Linux","Work"),("Containers","Cloud","Work"),("Staging","Debian","Work"),("Metrics","Database","Work")]
            hosts = examples.enumerated().map { index,entry in
                Host(address:Destination(host:entry.0.lowercased()+".local",user:"dev",label:entry.0),
                     group:entry.2,favourite:index == 0 || index == 4,
                     lastUsed:index == 3 ? nil : Date().addingTimeInterval(-Double(360 + index*2222)),
                     badge:ServerBadge(type:entry.1))
            }
            return
        }
        #endif
        do {
            let data = try LocalArchive.library.read(location)
            let entries: [ArchiveSlot<Host>]
            let decoder = JSONDecoder()
            if let snapshot = try? decoder.decode(FolderSnapshot.self,from:data) {
                entries = snapshot.hosts
                savedFolders = Set(snapshot.folders)
                foldedFolders = Set(snapshot.folded)
            } else {
                entries = try decoder.decode([ArchiveSlot<Host>].self,from:data)
            }
            var seen = Set<UUID>()
            var conflicts = Set<UUID>()
            for entry in entries {
                if let id = entry.id, !seen.insert(id).inserted { conflicts.insert(id) }
            }
            hosts = entries.compactMap(\.item).filter { !conflicts.contains($0.id) }
            // Keep partial libraries read-only, including automatic history writes.
            guard hosts.count == entries.count else { throw CocoaError(.fileReadCorruptFile) }
            loaded = true
        } catch CocoaError.fileReadNoSuchFile {
            loaded = true
        } catch CocoaError.fileReadTooLarge {
            issue = CocoaError(.fileReadTooLarge).localizedDescription
        } catch CocoaError.fileReadCorruptFile, is DecodingError {
            issue = CocoaError(.fileReadCorruptFile).localizedDescription
        } catch { issue = String(localized:"Saved hosts could not be read. Unlock the device and reopen Moth.") }
    }
    @discardableResult func save(_ host: Host) -> Bool {
        var updated = hosts
        if let i = updated.firstIndex(where: { $0.id == host.id }) { updated[i] = host }
        else { updated.append(host) }
        return commit(updated)
    }
    func duplicateDraft(_ id:UUID) -> Host? {
        guard var copy = hosts.first(where:{ $0.id == id }) else { return nil }
        let names = Set(hosts.map { $0.name.lowercased() })
        let base = copy.name
        var number = 2
        while names.contains("\(base) (\(number))".lowercased()) { number += 1 }
        copy.id = UUID()
        copy.address.label = "\(base) (\(number))"
        copy.lastUsed = nil
        copy.connections = nil
        copy.favourite = false
        return copy
    }

    // A connection can complete while the editor is open. Keep the latest history
    // and newly verified fingerprints, without transferring them to another host.
    func saveDraft(_ draft:Host, original:Host, existing:Bool) -> Host? {
        let current = hosts.first(where:{ $0.id == draft.id })
        guard draft.id == original.id, existing == (current != nil),
              current?.represents(original.address) != false else {
            issue = String(localized:"Saved host unavailable.")
            return nil
        }
        var result = draft
        if let current {
            if draft.group == original.group { result.group = current.group }
            if draft.favourite == original.favourite { result.favourite = current.favourite }
            let old = current.address
            let next = draft.address
            let sameTarget = old.target.endpoint == next.target.endpoint
            if sameTarget && old.user == next.user && old.sameRoute(next) {
                result.lastUsed = current.lastUsed
                result.connections = current.connections
            } else {
                result.lastUsed = nil
                result.connections = nil
            }
            if sameTarget && next.mode != .telnet && original.address.pin.isEmpty && next.pin.isEmpty {
                result.address.pin = old.pin
            }
            for (index,hop) in next.hops.enumerated() where hop.pin.isEmpty {
                guard original.address.hops.contains(where:{ $0.id == hop.id && $0.endpoint == hop.endpoint && $0.pin.isEmpty }),
                      let verified = old.hops.first(where:{ $0.id == hop.id && $0.endpoint == hop.endpoint && !$0.pin.isEmpty })
                else { continue }
                result.address.hops[index].pin = verified.pin
            }
        }
        return save(result) ? result : nil
    }

    func delete(_ host: Host) { _ = commit(hosts.filter { $0.id != host.id }) }
    func used(_ id: UUID?, for address: Destination) {
        if id == nil { remember(address); return }
        guard var host = hosts.first(where: { $0.id == id }), host.address.host == address.host,
              host.address.user == address.user, host.address.port == address.port,
              host.address.sameRoute(address) else { return }
        let now = Date()
        host.connections = [now] + host.history.prefix(29)
        host.lastUsed = now
        for i in address.hops.indices where host.address.hops[i].pin.isEmpty {
            host.address.hops[i].pin = address.hops[i].pin
        }
        if host.address.pin.isEmpty { host.address.pin = address.pin }
        save(host)
    }
    func importHosts(_ incoming:[Host]) -> Bool {
        var names = Set(hosts.map { $0.name.lowercased() })
        guard !incoming.isEmpty, incoming.allSatisfy({ names.insert($0.name.lowercased()).inserted }) else {
            issue = String(localized:"A server name already exists. Review the selection again.")
            return false
        }
        guard incoming.allSatisfy({ $0.address.routeValid && $0.address.initialCommand == nil }) else {
            issue = String(localized:"Unsupported address or token")
            return false
        }
        return commit(hosts + incoming)
    }

    func rearrange(_ id:UUID, group:String, before target:UUID?, startingOrder:[Host]?) -> Bool {
        // A pending drag supplies display order only. Keep changes made since it began.
        var updated = hosts
        if let startingOrder {
            guard startingOrder.count == hosts.count else { return false }
            var current = [UUID:Host]()
            for host in hosts { current[host.id] = host }
            updated = startingOrder.compactMap { current.removeValue(forKey:$0.id) }
            guard updated.count == hosts.count else { return false }
        }
        guard id != target, let index = updated.firstIndex(where:{ $0.id == id }) else { return false }
        var host = updated.remove(at:index)
        host.group = group
        let position: Int
        if let target {
            guard let destination = updated.firstIndex(where:{ $0.id == target }) else { return false }
            position = destination
        } else { position = updated.endIndex }
        updated.insert(host,at:position)
        return commit(updated)
    }

    // A sheet or context menu can outlive the row it was opened from.
    // Merge the requested change into the current profile without recreating it.
    private func editExisting(_ id:UUID, change:(inout Host) -> Void) -> Bool {
        guard let index = hosts.firstIndex(where:{ $0.id == id }) else { return false }
        var updated = hosts
        change(&updated[index])
        return commit(updated)
    }

    func moveToFolder(_ id:UUID, name:String) -> String? {
        let group = name.trimmingCharacters(in:.whitespacesAndNewlines)
        return editExisting(id,change:{ $0.group = group }) ? group : nil
    }

    @discardableResult func toggleFavourite(_ id:UUID) -> Bool {
        editExisting(id) { $0.favourite.toggle() }
    }

    func clearHistory(_ id: UUID) {
        _ = editExisting(id) {
            $0.connections = nil
            $0.lastUsed = nil
        }
    }

    func syncRecords(_ records:[Host], folders:[String]) throws {
        let existing=Dictionary(uniqueKeysWithValues:hosts.map { ($0.id,$0) })
        let updated=records.map { record in
            var item=record
            item.lastUsed=existing[item.id]?.lastUsed
            item.connections=existing[item.id]?.connections
            return item
        }
        guard Set(existing.keys).isSubset(of:updated.map(\.id)) else {throw CocoaError(.fileWriteUnknown)}
        if hosts==updated && Set(folders).isSubset(of:groups) {return}
        guard commit(updated,folders:savedFolders.union(folders)) else {throw CocoaError(.fileWriteUnknown)}
    }

    func mergeBackup(hosts added:[Host], folders:[String], folded:[String]) -> Bool {
        let newFolds = Set(folded).subtracting(groups)
        return commit(hosts + added,folders:savedFolders.union(folders),folded:foldedFolders.union(newFolds))
    }

    private func commit(_ updated: [Host], folders: Set<String>? = nil, folded: Set<String>? = nil) -> Bool {
        guard loaded else { return false }
        guard Set(updated.map(\.id)).count == updated.count else {
            issue = String(localized:"Could not save changes on this device.")
            return false
        }
        do {
            let names = folders ?? savedFolders
            let hidden = (folded ?? foldedFolders).intersection(updated.map(\.group))
            let encoder = JSONEncoder()
            let data = try names.isEmpty && hidden.isEmpty ? encoder.encode(updated) :
                encoder.encode(FolderArchive(folders:names.sorted(),folded:hidden.sorted(),hosts:updated))
            try LocalArchive.library.write(data,to:location,options:Self.archiveWriteOptions)
            if let folders { savedFolders = folders }
            if hidden != foldedFolders { foldedFolders = hidden }
            hosts = updated
            issue = ""
            return true
        } catch {
            issue = String(localized:"Could not save changes on this device.")
            return false
        }
    }
}

extension Host {
    var name: String { address.label.isEmpty ? address.host : address.label }
    // Keep the alias in Shortcuts. Do not expose the underlying route.
    var shortcutDetail: String {
        [address.mode.rawValue,DiscoveryEndpoint(address).portSummary,group]
            .filter { !$0.isEmpty }.joined(separator:" · ")
    }
    var endpoint: String {
        let prefix = address.mode == .ssh ? "" : address.mode.rawValue + " · "
        let login = address.mode == .telnet ? "" : address.user + "@"
        let host = address.host.contains(":") && !address.host.hasPrefix("[") ? "[" + address.host + "]" : address.host
        let ports = address.mode == .eternal ? " · " + DiscoveryEndpoint(address).portSummary :
            (address.mode != .telnet && address.port == "22" ? "" : ":" + address.port)
        let target = prefix + login + host + ports
        return address.hops.isEmpty ? target : target + " via " + address.hops.map(\.host).joined(separator:" → ")
    }
}

/// Match the visible profile and route, excluding commands and key material.
struct ServerSearch {
    private let terms: [String]

    init(_ query:String) {
        terms = query.split(whereSeparator:\.isWhitespace).map(String.init)
    }

    func matches(_ host:Host) -> Bool {
        guard !terms.isEmpty else { return true }
        let address = host.address
        var fields = [host.name,host.group,host.endpoint,address.title,address.mode.rawValue,
                      address.host,address.port,host.badge?.type ?? ""]
        if address.mode != .telnet { fields.append(address.user + "@" + address.target.endpoint) }
        else { fields.append(address.target.endpoint) }
        if address.mode == .eternal { fields.append(address.servicePort) }
        for hop in address.hops {
            fields.append(hop.user + "@" + hop.endpoint)
        }
        return terms.allSatisfy { term in
            fields.contains { $0.localizedStandardContains(term) }
        }
    }
}
