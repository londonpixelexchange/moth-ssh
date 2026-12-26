import Foundation
import CryptoKit
import CommonCrypto
import Security

enum BackupFile {
    static let limit = 32 * 1024 * 1024
    static let invalid = CocoaError(.fileReadCorruptFile)
    // Version 1: authenticated magic and salt, followed by combined nonce, ciphertext and tag.
    private static let magic = Data("MothSSH\u{0}1".utf8)
    private static func derive(_ passphrase:String, salt:Data) throws -> SymmetricKey {
        var password = Array(passphrase.precomposedStringWithCanonicalMapping.utf8)
        guard !password.isEmpty, password.count <= 4096 else { throw invalid }
        defer { password.resetBytes(in:password.indices) }
        var bytes = Data(count:32)
        defer { bytes.resetBytes(in:bytes.indices) }
        let status = bytes.withUnsafeMutableBytes { output in
            password.withUnsafeBytes { input in
                salt.withUnsafeBytes { source in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),input.bindMemory(to:Int8.self).baseAddress,input.count,
                        source.bindMemory(to:UInt8.self).baseAddress,source.count,CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        600_000,output.bindMemory(to:UInt8.self).baseAddress,output.count)
                }
            }
        }
        guard status == kCCSuccess else { throw invalid }
        return SymmetricKey(data:bytes)
    }

    static func seal(_ snapshot:BackupSnapshot, password:String) throws -> Data {
        guard password.count >= 12 else { throw invalid }
        try snapshot.validate()
        var clear = try JSONEncoder().encode(snapshot)
        defer { clear.resetBytes(in:clear.indices) }
        guard clear.count <= limit - magic.count - 44 else { throw CocoaError(.fileReadTooLarge) }
        var salt = Data(count:16)
        guard salt.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault,$0.count,$0.baseAddress!) }) == errSecSuccess else { throw invalid }
        let header = magic + salt
        let key = try derive(password,salt:salt)
        guard let sealed = try AES.GCM.seal(clear,using:key,authenticating:header).combined else { throw invalid }
        return header + sealed
    }

    static func open(_ data:Data, password:String) throws -> BackupSnapshot {
        guard data.count <= limit, data.count > magic.count + 44, data.starts(with:magic) else { throw invalid }
        let header = data.prefix(magic.count+16)
        let key = try derive(password,salt:Data(header.suffix(16)))
        let box = try AES.GCM.SealedBox(combined:data.dropFirst(header.count))
        var clear = try AES.GCM.open(box,using:key,authenticating:header)
        defer { clear.resetBytes(in:clear.indices) }
        let snapshot = try JSONDecoder().decode(BackupSnapshot.self,from:clear)
        try snapshot.validate()
        return snapshot
    }
}

// Only portable display and input preferences. Never restore permission grants or device identifiers.
struct BackupPreferences:Codable {
    static let flags = ["appearance.blink","bell.audible","bell.flash","bell.visual","servers.grid","session.keepEnded"]
    static let strings = ["appearance.cursor","appearance.palette","terminal.family","bell.sound","servers.sort"]
    var flags:[String:Bool]
    var strings:[String:String]
    var volume:Double?
    var size:Int?
    var history:Int?
    var paint:Data?

    init(_ defaults:UserDefaults) {
        flags = [:]; strings = [:]
        for key in Self.flags { flags[key] = defaults.object(forKey:key) as? Bool }
        for key in Self.strings { strings[key] = defaults.string(forKey:key) }
        volume = defaults.object(forKey:"bell.volume") as? Double
        size = defaults.object(forKey:"appearance.size") as? Int
        history = defaults.object(forKey:ScrollbackLimit.key) as? Int
        paint = defaults.data(forKey:"cursor.paint")
    }

    func apply(_ defaults:UserDefaults) {
        for key in Self.flags { defaults.set(flags[key],forKey:key) }
        for key in Self.strings { defaults.set(strings[key],forKey:key) }
        defaults.set(volume,forKey:"bell.volume")
        defaults.set(size,forKey:"appearance.size")
        defaults.set(history,forKey:ScrollbackLimit.key)
        defaults.set(paint,forKey:"cursor.paint")
    }
}

struct BackupKey:Codable,Identifiable {
    let id:UUID
    let name:String
    let fingerprint:String
    let protection:String
    var secret:Data?
}

struct BackupSnapshot:Codable {
    let date:Date
    var hosts:[Host]
    let folders:[String]
    let folded:[String]
    let keyboards:[Board]
    let active:UUID
    let preferences:BackupPreferences
    var keys:[BackupKey]

    @MainActor init(library:Library, boards:Boards, keys:[BackupKey], defaults:UserDefaults = .standard) throws {
        guard library.loaded else { throw BackupFile.invalid }
        date = Date()
        hosts = library.hosts.map { item in
            var host = item
            host.lastUsed = nil; host.connections = nil
            return host
        }
        folders = library.groups.filter { !$0.isEmpty }
        folded = Array(library.foldedFolders)
        keyboards = boards.items
        active = boards.active
        preferences = BackupPreferences(defaults)
        self.keys = keys
    }

    func validate() throws {
        let p = preferences
        guard hosts.count <= 5000, folders.count <= 5000, keyboards.count <= 256, keys.count <= 256,
              Set(hosts.map(\.id)).count == hosts.count, Set(keys.map(\.id)).count == keys.count,
              Set(keyboards.map(\.id)).count == keyboards.count, keyboards.contains(where:{ $0.id == active }),
              (10...26).contains(p.size ?? 14), (0...1).contains(p.volume ?? 0.5),
              p.history.map({ ScrollbackLimit.validated($0) == $0 }) ?? true,
              p.strings.values.allSatisfy({ $0.utf8.count < 256 }), (p.paint?.count ?? 0) < 65536,
              keys.allSatisfy({ !$0.fingerprint.isEmpty && ["passphrase","keychain","biometric"].contains($0.protection)
                    && ($0.secret.map { (1..<65536).contains($0.count) } ?? true) }),
              hosts.allSatisfy({ $0.address.routeValid && $0.address.initialCommandValid &&
                $0.connections == nil && $0.lastUsed == nil && (0...2).contains($0.badge?.variant ?? 0) })
        else { throw BackupFile.invalid }
        for board in keyboards {
            let macros = board.macros ?? []
            guard macros.allSatisfy(\.valid), Set(macros.map(\.id)).count == macros.count else { throw BackupFile.invalid }
            _ = try KeyboardTransfer.encode(board)
        }
    }

    func missingKeys(_ mapping:[UUID:UUID]) -> [Host] {
        hosts.filter { host in
            (host.address.hops + [host.address.target]).contains { node in
                node.identityID.map { mapping[$0] == nil } ?? false
            }
        }
    }

    @MainActor func merge(library:Library, boards:Boards, keyIDs:[UUID:UUID], applyPreferences:Bool,
                          defaults:UserDefaults = .standard) throws {
        try validate()
        var mapped = [UUID:UUID]()
        var all = boards.items
        var added = [Board]()
        for var board in keyboards {
            let source = board.id
            let name = board.name
            var index = 2
            while let existing = all.first(where:{ $0.name.lowercased() == board.name.lowercased() }) {
                var candidate = board
                candidate.id = existing.id
                if candidate == existing {
                    mapped[source] = existing.id
                    break
                }
                let suffix = " " + String(index)
                board.name = String(name.prefix(32-suffix.count)) + suffix
                index += 1
            }
            if mapped[source] != nil { continue }
            if all.contains(where:{ $0.id == source }) { board.id = UUID() }
            mapped[source] = board.id
            all.append(board); added.append(board)
        }
        var incoming = [Host]()
        var ids = Set(library.hosts.map(\.id))
        for var host in hosts {
            host.boardID = host.boardID.flatMap { mapped[$0] }
            host.address.identityID = host.address.identityID.flatMap { keyIDs[$0] }
            host.address.hops = host.address.hops.map { item in
                var hop = item
                hop.identityID = item.identityID.flatMap { keyIDs[$0] }
                return hop
            }
            if library.hosts.contains(where:{ existing in
                var copy = existing
                copy.lastUsed = nil; copy.connections = nil; copy.id = host.id
                return copy == host
            }) { continue }
            if ids.contains(host.id) { host.id = UUID() }
            ids.insert(host.id)
            incoming.append(host)
        }
        guard library.mergeBackup(hosts:incoming,folders:folders,folded:folded) else { throw CocoaError(.fileWriteUnknown) }
        boards.mergeBackup(added,activate:applyPreferences ? mapped[active] : nil)
        if applyPreferences { preferences.apply(defaults) }
    }
}

#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

private extension BackupSnapshot {
    func matches(_ identities:[Identity]) -> [UUID:UUID] {
        var result = [UUID:UUID]()
        for key in keys {
            let candidates = identities.filter { $0.fingerprint == key.fingerprint }
            if let item = candidates.first(where:{ $0.id == key.id }) ?? candidates.first(where:{ $0.mode.rawValue == key.protection }) ?? candidates.first {
                result[key.id] = item.id
            }
        }
        return result
    }

    // Roll back only identities added by this import if a later key or the library write fails.
    @MainActor func restore(library:Library,boards:Boards,includeKeys:Bool,passwords:[UUID:String],settings:Bool) async throws {
        var ids = matches(try Vault.list())
        var added = [Identity]()
        do {
            if includeKeys {
                for key in keys where ids[key.id] == nil {
                    guard let data = key.secret, let mode = KeyProtection(rawValue:key.protection) else { continue }
                    try Task.checkCancellation()
                    let pass = passwords[key.id] ?? ""
                    let item = try await Task.detached(priority:.userInitiated) {
                        try Vault.create(kind:0,name:key.name,password:pass,input:data,mode:mode)
                    }.value
                    added.append(item)
                    guard item.fingerprint == key.fingerprint else { throw BackupFile.invalid }
                    ids[key.id] = item.id
                }
            }
            try Task.checkCancellation()
            try merge(library:library,boards:boards,keyIDs:ids,applyPreferences:settings)
        } catch {
            var clean = true
            for item in added where !Vault.delete(item.id) { clean = false }
            if !clean { throw Vault.Failure.storage }
            throw error
        }
    }
}

struct BackupPanel:View {
    @EnvironmentObject private var library:Library
    @EnvironmentObject private var boards:Boards
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var password = ""
    @State private var repeated = ""
    @State private var includeKeys = false
    @State private var settings = false
    @State private var choosing = false
    @State private var exporting = false
    @State private var file:KeyFile?
    @State private var encrypted:Data?
    @State private var review:BackupSnapshot?
    @State private var matches = [UUID:UUID]()
    @State private var keyPasswords = [UUID:String]()
    @State private var job:Task<Void,Never>?
    @State private var message = ""

    private var busy:Bool { job != nil }
    private var validPassword:Bool {
        password.trimmingCharacters(in:.whitespacesAndNewlines).count >= 12 &&
        password.utf8.count <= 4096 && password == repeated
    }

    var body:some View {
        NavigationStack {
            Form {
                if let review { preview(review) }
                else if encrypted != nil { unlock }
                else { create }
            }
            .navigationTitle("Backup & restore")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("Cancel") {
                        if review != nil || encrypted != nil { clear() }
                        else { dismiss() }
                    }
                }
            }
            .disabled(busy)
            .overlay { if busy { ProgressView().padding().background(.regularMaterial,in:RoundedRectangle(cornerRadius:14)) } }
            .fileImporter(isPresented:$choosing,allowedContentTypes:[.data]) { result in
                switch result {
                case .failure(let error): message = error.localizedDescription
                case .success(let url):
                    clear()
                    run {
                        let data = try await Task.detached { try ImportFile.read(url,limit:BackupFile.limit) }.value
                        try Task.checkCancellation()
                        guard data.count <= BackupFile.limit else { throw CocoaError(.fileReadTooLarge) }
                        encrypted = data
                    }
                }
            }
            .fileExporter(isPresented:$exporting,document:file,contentType:.data,defaultFilename:"Moth.mothbackup") { result in
                file = nil
                switch result {
                case .success: dismiss()
                case .failure(let error): message = error.localizedDescription
                }
            }
            .alert("Backup & restore",isPresented:Binding(get:{ !message.isEmpty },set:{ if !$0 { message = "" } })) {
                Button("OK") {}
            } message: { Text(verbatim:message) }
        }
        .interactiveDismissDisabled(busy)
        .onChange(of:phase) { if phase == .background { job?.cancel(); clear() } }
        .onDisappear { job?.cancel(); clear() }
    }

    private func clear() {
        password = ""; repeated = ""; keyPasswords = [:]
        includeKeys = false; settings = false
        encrypted = nil; review = nil; matches = [:]
    }

    private func run(_ operation:@escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        job = Task { @MainActor in
            defer { job = nil }
            do { try await operation() }
            catch is CancellationError { }
            catch Vault.Failure.unavailable { message = String(localized:"Biometrics unavailable. Choose another protection method.") }
            catch Vault.Failure.invalid { message = String(localized:"Check the key format and passphrase.") }
            catch Vault.Failure.storage { message = String(localized:"Unlock this device to access Keychain.") }
            catch let error as CocoaError where error.code == .fileWriteUnknown {
                message = String(localized:"Could not save changes on this device.")
            }
            catch let error as CocoaError where error.code == .fileReadTooLarge { message = error.localizedDescription }
            catch { message = String(localized:"Check the file and passphrase.") }
        }
    }

    @ViewBuilder private var create:some View {
        Section {
            Button("Restore backup",systemImage:"square.and.arrow.down") { choosing = true }
        }
        Section("Create backup") {
            LabeledContent("Saved servers",value:String(library.hosts.count))
            LabeledContent("Keyboards",value:String(boards.items.count))
            LabeledContent("Keyboard macro",value:String(boards.items.reduce(0) { $0 + ($1.macros?.count ?? 0) }))
            LabeledContent("Initial command",value:String(library.hosts.filter { !($0.address.initialCommand ?? "").isEmpty }.count))
            Label("Appearance & input",systemImage:"paintpalette")
            Toggle("Include private keys",isOn:$includeKeys)
        }
        Section {
            SecureField("Passphrase",text:$password).textContentType(.newPassword)
            SecureField("Confirm passphrase",text:$repeated).textContentType(.newPassword)
            Button("Create backup",systemImage:"lock.doc") { run { try await exportBackup() } }
                .disabled(!validPassword || !library.loaded)
        } footer: {
            if !repeated.isEmpty && password != repeated { Text("Passphrases differ.") }
            else { Text("At least 12 characters") }
        }
    }

    private func exportBackup() async throws {
        var records = [BackupKey]()
        for item in try Vault.list() {
            try Task.checkCancellation()
            var key = BackupKey(id:item.id,name:item.name,fingerprint:item.fingerprint,protection:item.mode.rawValue)
            if includeKeys {
                guard let secret = await Vault.unlock(item.id) else { throw Vault.Failure.storage }
                key.secret = secret
            }
            records.append(key)
        }
        try Task.checkCancellation()
        let snapshot = try BackupSnapshot(library:library,boards:boards,keys:records)
        let pass = password
        let data = try await Task.detached(priority:.userInitiated) { try BackupFile.seal(snapshot,password:pass) }.value
        try Task.checkCancellation()
        clear()
        file = KeyFile(data)
        exporting = true
    }

    private var unlock:some View {
        Section("Restore backup") {
            SecureField("Passphrase",text:$password).textContentType(.password)
            Button("Next") {
                guard let encrypted else { return }
                let pass = password
                run {
                    let snapshot = try await Task.detached(priority:.userInitiated) {
                        try BackupFile.open(encrypted,password:pass)
                    }.value
                    try Task.checkCancellation()
                    matches = snapshot.matches(try Vault.list())
                    password = ""; self.encrypted = nil
                    review = snapshot
                }
            }.disabled(password.isEmpty)
            Button("Choose another file") { choosing = true }
        }
    }

    @ViewBuilder private func preview(_ snapshot:BackupSnapshot) -> some View {
        let available = snapshot.keys.filter { $0.secret != nil && matches[$0.id] == nil }
        let locked = available.filter { $0.protection == KeyProtection.passphrase.rawValue }
        let missing = snapshot.missingKeys(includeKeys ? matches.merging(Dictionary(uniqueKeysWithValues:available.map { ($0.id,$0.id) })) { a,_ in a } : matches)
        Section {
            Text(snapshot.date.formatted(date:.long,time:.shortened))
            DisclosureGroup {
                ForEach(snapshot.hosts) { host in
                    VStack(alignment:.leading) {
                        Text(verbatim:host.address.title)
                        Text(verbatim:host.address.target.title).font(.caption).foregroundStyle(.secondary)
                        if let command = host.address.initialCommand, !command.isEmpty {
                            LabeledContent("Initial command",value:command).font(.caption.monospaced())
                        }
                    }
                }
            } label: { LabeledContent("Saved servers",value:String(snapshot.hosts.count)) }
            LabeledContent("Folder",value:String(snapshot.folders.count))
            DisclosureGroup {
                ForEach(snapshot.keyboards) { board in
                    LabeledContent(board.name,value:board.layout.rawValue)
                    ForEach(board.macros ?? []) { macro in LabeledContent(macro.name,value:macro.text).font(.caption.monospaced()) }
                }
            } label: { LabeledContent("Keyboards",value:String(snapshot.keyboards.count)) }
            Toggle("Appearance & input",isOn:$settings)
        } footer: { Text("Existing servers and keyboards are kept.") }
        if !available.isEmpty {
            Section("SSH keys") {
                Toggle("Include private keys",isOn:$includeKeys)
                if includeKeys {
                    ForEach(available) { key in
                        VStack(alignment:.leading) {
                            LabeledContent(key.name,value:KeyProtection(rawValue:key.protection)?.title ?? "")
                            Text(verbatim:key.fingerprint).font(.caption.monospaced()).foregroundStyle(.secondary)
                            if key.protection == KeyProtection.passphrase.rawValue {
                                SecureField("Key passphrase",text:Binding(get:{ keyPasswords[key.id] ?? "" },set:{ keyPasswords[key.id] = $0 }))
                            }
                        }
                    }
                }
            }
        }
        if !missing.isEmpty {
            Section {
                ForEach(missing) { host in
                    Label(String(localized:"Choose an available key for \(host.address.title)."),systemImage:"exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
        }
        Section {
            Button("Restore backup",systemImage:"square.and.arrow.down") {
                run {
                    try await snapshot.restore(library:library,boards:boards,includeKeys:includeKeys,passwords:keyPasswords,settings:settings)
                    clear()
                    dismiss()
                }
            }.disabled(!library.loaded || (includeKeys && locked.contains { keyPasswords[$0.id,default:""].isEmpty }))
        }
    }
}
#endif
