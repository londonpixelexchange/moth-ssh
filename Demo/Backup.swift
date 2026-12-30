import Foundation
import CryptoKit
import CommonCrypto
import Security

/// Coordinated encrypted exchange through a chosen Files directory.
/// Treat each change between review and save as a conflict, including deletion.
struct SyncDocument {
    let folder:URL
    let revision:Data?

    private static func readFile(_ url:URL) throws -> Data? {
        do {
            let values=try url.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey])
            guard values.isSymbolicLink != true,values.isRegularFile == true,
                  NSFileVersion.unresolvedConflictVersionsOfItem(at:url)?.isEmpty != false
            else { throw BackupFile.invalid }
            return try ImportFile.read(url,limit:BackupFile.limit)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    private static func coordinated<T>(_ folder:URL,write:Bool,operation:(URL)throws->T) throws -> T {
        let scoped=folder.startAccessingSecurityScopedResource()
        defer { if scoped {folder.stopAccessingSecurityScopedResource()} }
        guard folder.isFileURL,try folder.resourceValues(forKeys:[.isDirectoryKey]).isDirectory==true else {
            throw BackupFile.invalid
        }
        var result:Result<T,Error>?
        var error:NSError?
        let coordinator=NSFileCoordinator()
        if write {
            coordinator.coordinate(writingItemAt:folder,options:.forMerging,error:&error) { url in
                result=Result { try operation(url.appendingPathComponent("Moth.mothsync")) }
            }
        } else {
            coordinator.coordinate(readingItemAt:folder,options:[],error:&error) { url in
                result=Result { try operation(url.appendingPathComponent("Moth.mothsync")) }
            }
        }
        if let error {throw error}
        guard let result else {throw BackupFile.invalid}
        return try result.get()
    }

    static func load(_ folder:URL,password:String) throws -> (SyncDocument,BackupSnapshot?) {
        let data=try coordinated(folder,write:false,operation:readFile)
        let snapshot=try data.map {try BackupFile.open($0,password:password)}
        guard snapshot?.keys.contains(where:{$0.secret != nil}) != true else {throw BackupFile.invalid}
        return (SyncDocument(folder:folder,revision:data.map {Data(SHA256.hash(data:$0))}),snapshot)
    }

    private func check(_ url:URL) throws {
        let current=try Self.readFile(url).map {Data(SHA256.hash(data:$0))}
        guard current==revision else {throw CocoaError(.fileWriteFileExists)}
    }

    // Reject known conflicts before touching local records. Save checks
    // again under write coordination in case a peer changed the file later.
    func preflight() throws {
        try Self.coordinated(folder,write:false,operation:check)
    }

    static func current(_ folder:URL) throws -> SyncDocument {
        let data=try coordinated(folder,write:false,operation:readFile)
        return SyncDocument(folder:folder,revision:data.map {Data(SHA256.hash(data:$0))})
    }

    @discardableResult func save(_ snapshot:BackupSnapshot,password:String) throws -> Data {
        guard snapshot.keys.allSatisfy({$0.secret == nil}) else {throw BackupFile.invalid}
        let data=try BackupFile.seal(snapshot,password:password)
        try writeEncrypted(data)
        return data
    }

    fileprivate func writeEncrypted(_ data:Data) throws {
        try Self.coordinated(folder,write:true) { url in
            try check(url)
            try Task.checkCancellation()
            try data.write(to:url,options:revision == nil ? .withoutOverwriting : .atomic)
        }
    }
}


// Reconcile portable records by identity against the last successful exchange.
// A local deletion hides that record here without deleting another device's copy.
struct SyncPlan {
    struct Conflict: Error {}
    let incoming:BackupSnapshot
    let outgoing:BackupSnapshot
    let upload:Bool

    private static func combine<T:Identifiable & Equatable>(_ old:[T],_ local:[T],_ remote:[T]) throws -> ([T],[T]) where T.ID==UUID {
        let base=Dictionary(uniqueKeysWithValues:old.map { ($0.id,$0) })
        let cloud=Dictionary(uniqueKeysWithValues:remote.map { ($0.id,$0) })
        let here=Dictionary(uniqueKeysWithValues:local.map { ($0.id,$0) })
        guard base.keys.allSatisfy({ cloud[$0] != nil }) else {throw Conflict()}
        var device=[T](), published=remote
        var indices=Dictionary(uniqueKeysWithValues:remote.enumerated().map { ($0.element.id,$0.offset) })
        for item in local {
            guard let index=indices.removeValue(forKey:item.id) else {
                device.append(item);published.append(item);continue
            }
            let other=remote[index]
            if item != other && item != base[item.id] && other != base[item.id] {throw Conflict()}
            let result=item == base[item.id] ? other : item
            device.append(result)
            published[index]=result
        }
        for item in remote where here[item.id] == nil {
            if let previous=base[item.id] {
                if previous != item {throw Conflict()}
            } else { device.append(item) }
        }
        return (device,published)
    }

    init(base:BackupSnapshot,local:BackupSnapshot,remote:BackupSnapshot) throws {
        for copy in [base,local,remote] {
            try copy.validate()
            guard copy.keys.allSatisfy({$0.secret == nil}) else {throw BackupFile.invalid}
        }
        // Convert device-specific references before comparing records.
        var cloud=remote
        var keyMap=[UUID:UUID]()
        for key in remote.keys {
            let matches=local.keys.filter { $0.fingerprint==key.fingerprint && $0.protection==key.protection }
            keyMap[key.id]=(matches.first(where:{$0.id==key.id}) ?? matches.first)?.id
        }
        guard remote.missingKeys(keyMap).isEmpty else {throw Conflict()}
        var boardMap=[UUID:UUID]()
        for index in cloud.keyboards.indices {
            let board=cloud.keyboards[index]
            if base.keyboards.contains(where:{$0.id==board.id}) ||
                local.keyboards.contains(where:{$0.id==board.id}) {continue}
            // An additive exchange may keep a peer's UUID for the same
            // keyboard. Match the baseline even if we edited our copy since.
            let candidates=base.keyboards.filter { item in
                item.name.lowercased()==board.name.lowercased() &&
                    !remote.keyboards.contains(where:{$0.id==item.id})
            }
            guard candidates.count<=1 else {throw Conflict()}
            if let match=candidates.first ?? local.keyboards.first(where:{ item in
                var other=board
                other.id=item.id
                return other==item
            }) {
                boardMap[board.id]=match.id
                cloud.keyboards[index].id=match.id
            }
        }
        guard Set(cloud.keyboards.map(\.id)).count==cloud.keyboards.count else {throw Conflict()}
        for i in cloud.hosts.indices {
            var host=cloud.hosts[i]
            if let id=host.boardID {host.boardID=boardMap[id] ?? id}
            host.address.identityID=host.address.identityID.flatMap {keyMap[$0]}
            host.address.hops=host.address.hops.map { hop in
                var h=hop; h.identityID=h.identityID.flatMap {keyMap[$0]}; return h
            }
            cloud.hosts[i]=host
        }
        // A manual merge can retain the peer's IDs for identical servers
        // and layouts. Reconcile only unambiguous baseline destinations.
        let peerIDs=Set(cloud.hosts.map(\.id))
        let reserved=Set(base.hosts.map(\.id)).union(local.hosts.map(\.id))
        // Match the full saved destination, including trust, credentials,
        // label and startup command. Presentation edits may have propagated
        // since setup. Never guess between multiple copies of a destination.
        let originals=Dictionary(grouping:base.hosts,by: \.address)
        let peers=Dictionary(grouping:cloud.hosts,by: \.address)
        var aliases=[UUID:UUID]()
        for i in cloud.hosts.indices {
            let item=cloud.hosts[i]
            guard !reserved.contains(item.id),let matches=originals[item.address],matches.count==1,
                  !peerIDs.contains(matches[0].id),peers[item.address]?.count==1 else {continue}
            aliases[item.id]=matches[0].id
            cloud.hosts[i].id=matches[0].id
        }
        let peerLayouts=Set((cloud.workspaces ?? []).map(\.id))
        let knownLayouts=Set(((base.workspaces ?? [])+(local.workspaces ?? [])).map(\.id))
        cloud.workspaces=cloud.workspaces?.map { layout in
            var copy=SavedWorkspace(id:layout.id,name:layout.name,
                hosts:layout.hosts.map { aliases[$0] ?? $0 },selection:layout.selection,
                panes:layout.panes,share:layout.share,stacked:layout.stacked)
            if !knownLayouts.contains(layout.id),let original=base.workspaces?.first(where:{$0.name==layout.name}),
               !peerLayouts.contains(original.id) {
                copy.id=original.id
                if copy != original {copy.id=layout.id}
            }
            return copy
        }
        guard Set((cloud.workspaces ?? []).map(\.id)).count==(cloud.workspaces ?? []).count else {throw Conflict()}
        var next=local, export=local
        (next.keyboards,export.keyboards)=try Self.combine(base.keyboards,local.keyboards,cloud.keyboards)
        (next.hosts,export.hosts)=try Self.combine(base.hosts,local.hosts,cloud.hosts)
        let layouts=try Self.combine(base.workspaces ?? [],local.workspaces ?? [],cloud.workspaces ?? [])
        next.workspaces=layouts.0
        export.workspaces=layouts.1
        // Never silently change trust, sign-in details or executable startup commands.
        let known=Dictionary(uniqueKeysWithValues:local.hosts.map { ($0.id,$0) })
        for host in next.hosts where known[host.id] != host {
            if let previous=known[host.id] {
                guard host.address.sameConnection(previous.address),
                      host.address.initialCommand==previous.address.initialCommand else {throw Conflict()}
            } else if !(host.address.initialCommand ?? "").isEmpty {throw Conflict()}
        }
        let folders=Set(local.folders).union(remote.folders).sorted()
        next.folders=folders
        export.folders=folders
        for snapshot in [next,export] {
            try snapshot.validate()
            let ids=Set(snapshot.keyboards.map(\.id))
            guard snapshot.hosts.allSatisfy({$0.boardID.map(ids.contains) ?? true}),
                  Set(snapshot.keyboards.map{$0.name.lowercased()}).count==snapshot.keyboards.count,
                  Set((snapshot.workspaces ?? []).map{$0.name.lowercased()}).count==(snapshot.workspaces ?? []).count
            else {throw Conflict()}
        }
        incoming=next
        outgoing=export
        upload=cloud.hosts != export.hosts || cloud.keyboards != export.keyboards ||
            (cloud.workspaces ?? []) != layouts.1 || Set(remote.folders) != Set(folders)
    }
}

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
    var folders:[String]
    let folded:[String]
    var keyboards:[Board]
    let active:UUID
    let preferences:BackupPreferences
    var keys:[BackupKey]
    var workspaces:[SavedWorkspace]?

    @MainActor init(library:Library, boards:Boards, keys:[BackupKey], defaults:UserDefaults = .standard, layouts:WorkspaceStore?=nil) throws {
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
        let ids=Set(hosts.map(\.id))
        // A layout with a deleted server cannot be opened on another device.
        workspaces=try layouts?.verifiedItems().filter { $0.hosts.allSatisfy(ids.contains) }
    }

    private static let maxHosts = 5000, maxFolders = 5000, maxBoards = 256, maxKeys = 256

    func validate() throws {
        let p = preferences
        guard hosts.count <= Self.maxHosts, folders.count <= Self.maxFolders,
              folded.count <= Self.maxFolders + 1, // Unfiled can also be folded.
              Set(folders).count == folders.count, !folders.contains(""),
              Set(folded).count == folded.count, Set(folded).isSubset(of:Set(folders).union([""])),
              keyboards.count <= Self.maxBoards, keys.count <= Self.maxKeys,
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
        if let workspaces {
            let ids=Set(hosts.map(\.id))
            guard workspaces.count<=32,Set(workspaces.map(\.id)).count==workspaces.count,
                  workspaces.allSatisfy({$0.valid && $0.hosts.allSatisfy(ids.contains)}) else {throw BackupFile.invalid}
        }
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

    struct Additions {
        let hosts:[Host]
        let keyboards:[Board]
        let folders:[String]
        let active:UUID?
        let workspaces:[SavedWorkspace]
    }

    private func layoutAdditions(_ existing:[SavedWorkspace],mapped:[UUID:UUID]) throws -> [SavedWorkspace] {
        var all=existing
        for item in workspaces ?? [] {
            let references=try item.hosts.map { id in
                guard let resolved=mapped[id] else {throw BackupFile.invalid}
                return resolved
            }
            func same(_ other:SavedWorkspace)->Bool {
                other.hosts==references && other.selection==item.selection &&
                    other.panes==item.panes && other.share==item.share && other.stacked==item.stacked
            }
            if all.contains(where:{$0.id==item.id && same($0)}) {continue}
            var name=item.name
            var index=1
            while let collision=all.first(where:{$0.name.localizedCaseInsensitiveCompare(name) == .orderedSame}) {
                if same(collision) {break}
                index+=1
                let suffix=" (\(index))"
                name=String(item.name.prefix(64-suffix.count))
                while !name.isEmpty,name.utf8.count+suffix.utf8.count>256 {name.removeLast()}
                name+=suffix
            }
            if all.contains(where:{$0.name.localizedCaseInsensitiveCompare(name) == .orderedSame}) {continue}
            guard all.count<32 else {throw CocoaError(.fileReadTooLarge)}
            let id=all.contains(where:{$0.id==item.id}) ? UUID() : item.id
            all.append(SavedWorkspace(id:id,name:name,hosts:references,selection:item.selection,panes:item.panes,share:item.share,stacked:item.stacked))
        }
        return Array(all.dropFirst(existing.count))
    }

    @MainActor func additions(library:Library,boards:Boards,keyIDs:[UUID:UUID],layouts:WorkspaceStore?=nil) throws -> Additions {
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
                board.name = Board.numberedName(name,index)
                index += 1
            }
            if mapped[source] != nil { continue }
            if all.contains(where:{ $0.id == source }) { board.id = UUID() }
            mapped[source] = board.id
            all.append(board); added.append(board)
        }
        // Compare portable content once per host, ignoring local history and IDs.
        // Match exact IDs first, then consume each remaining local match once.
        // This preserves intentional duplicates even after a partial restore.
        let comparisonID = UUID()
        func comparable(_ item:Host) -> Host {
            var copy = item
            copy.id = comparisonID
            copy.connections = nil
            copy.lastUsed = nil
            return copy
        }
        var existing = Dictionary(uniqueKeysWithValues:library.hosts.map { ($0.id,comparable($0)) })
        var ids = Set(existing.keys)
        var hostIDs=[UUID:UUID]()
        var candidates = [Host]()
        for var host in hosts {
            host.boardID = host.boardID.flatMap { mapped[$0] }
            host.address.identityID = host.address.identityID.flatMap { keyIDs[$0] }
            host.address.hops = host.address.hops.map { item in
                var hop = item
                hop.identityID = item.identityID.flatMap { keyIDs[$0] }
                return hop
            }
            if existing[host.id] == comparable(host) {
                existing.removeValue(forKey:host.id)
                hostIDs[host.id]=host.id
            } else {
                candidates.append(host)
            }
        }
        var matches=[Host:[UUID]]()
        for item in library.hosts.reversed() {
            if let profile=existing[item.id] { matches[profile,default:[]].append(item.id) }
        }
        var incoming=[Host]()
        for var host in candidates {
            let profile=comparable(host)
            let source=host.id
            if let id=matches[profile]?.popLast() {
                hostIDs[source]=id
                continue
            }
            if ids.contains(host.id) { host.id=UUID() }
            hostIDs[source]=host.id
            ids.insert(host.id)
            incoming.append(host)
        }
        // Enforce the export limits on the combined library before writing anything.
        var groups = Set(library.groups)
        groups.formUnion(folders)
        groups.formUnion(incoming.map(\.group))
        groups.remove("")
        guard ids.count <= Self.maxHosts, groups.count <= Self.maxFolders,
              all.count <= Self.maxBoards else { throw CocoaError(.fileReadTooLarge) }
        let known=Set(library.groups)
        let addedLayouts=try layoutAdditions(layouts?.verifiedItems() ?? [],mapped:hostIDs)
        return Additions(hosts:incoming,keyboards:added,folders:groups.subtracting(known).sorted(),
                         active:mapped[active],workspaces:addedLayouts)
    }

    struct WorkspaceWriteFailure:Error {}

    @MainActor func merge(library:Library, boards:Boards, keyIDs:[UUID:UUID], applyPreferences:Bool,
                          defaults:UserDefaults = .standard,layouts:WorkspaceStore?=nil) throws {
        let plan=try additions(library:library,boards:boards,keyIDs:keyIDs,layouts:layouts)
        guard plan.workspaces.isEmpty || layouts != nil else {throw BackupFile.invalid}
        guard library.mergeBackup(hosts:plan.hosts,folders:folders,folded:folded) else { throw CocoaError(.fileWriteUnknown) }
        boards.mergeBackup(plan.keyboards,activate:applyPreferences ? plan.active : nil)
        if applyPreferences { preferences.apply(defaults) }
        // Hosts now reference the imported keys. A subsequent layout write
        // failure must leave those keys available for a safe retry.
        do {try layouts?.appendRestored(plan.workspaces)} catch {throw WorkspaceWriteFailure()}
    }
}

#if os(iOS) || os(visionOS)
import SwiftUI
import UniformTypeIdentifiers

private extension BackupSnapshot {
    func matches(_ identities:[Identity]) -> [UUID:UUID] {
        var result = [UUID:UUID]()
        for key in keys {
            // The same public key can exist with different unlock requirements.
            // A matching UUID must never bypass the backup's protection choice.
            let candidates = identities.filter {
                $0.fingerprint == key.fingerprint && $0.mode.rawValue == key.protection
            }
            if let item = candidates.first(where:{ $0.id == key.id }) ?? candidates.first {
                result[key.id] = item.id
            }
        }
        return result
    }

    // Roll back only identities added by this import if a later key or the library write fails.
    @MainActor func restore(library:Library,boards:Boards,includeKeys:Bool,passwords:[UUID:String],settings:Bool,layouts:WorkspaceStore?=nil) async throws {
        try Task.checkCancellation()
        let identities = try Vault.list()
        var ids = matches(identities)
        var added = [Identity]()
        do {
            if includeKeys {
                for key in keys where ids[key.id] == nil {
                    guard let data = key.secret, let mode = KeyProtection(rawValue:key.protection) else { continue }
                    guard identities.count + added.count < Self.maxKeys else { throw CocoaError(.fileReadTooLarge) }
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
            try merge(library:library,boards:boards,keyIDs:ids,applyPreferences:settings,layouts:layouts)
        } catch let failure as WorkspaceWriteFailure { throw failure }
        catch {
            var clean = true
            for item in added where !Vault.delete(item.id) { clean = false }
            if !clean { throw Vault.Failure.storage }
            throw error
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
extension BackupSnapshot {
    // Exercise the real Keychain rollback path before the fixture attempts SSH.
    @MainActor static func checkRestoreFixture(keeping original:Identity) async throws {
        let suite = UUID().uuidString
        guard let defaults = UserDefaults(suiteName:suite) else { throw Vault.Failure.storage }
        defer { defaults.removePersistentDomain(forName:suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        let library = Library(storage:root.appendingPathComponent("library"),defaults:defaults)
        let broken = Library(storage:root.appendingPathComponent("missing/library"),defaults:defaults)
        let boards = Boards(defaults:defaults)
        let baseline = Set(try Vault.list().map(\.id))
        guard baseline.contains(original.id) else { throw Vault.Failure.storage }
        let key = try Vault.create(kind:1,name:"Restore fixture",password:"",input:Data(),mode:.keychain)
        defer { if Vault.identity(key.id) != nil { _ = Vault.delete(key.id) } }
        let password = UUID().uuidString
        let otherEncrypted = try await Vault.encryptedExport(key,password:password)
        guard var data = await Vault.unlock(key.id), Vault.delete(key.id) else { throw Vault.Failure.storage }
        defer { data.resetBytes(in:data.indices) }
        let record = BackupKey(id:key.id,name:key.name,fingerprint:key.fingerprint,protection:"keychain",secret:data)
        var snapshot = try BackupSnapshot(library:library,boards:boards,keys:[record],defaults:defaults)
        snapshot.hosts = [Host(address:Destination(host:"fixture.invalid",user:"demo",identityID:key.id))]

        // A passphrase-protected copy must remain distinct from the original
        // Keychain-only identity, even with the same fingerprint and source ID.
        let encrypted = try await Vault.encryptedExport(original,password:password)
        let protected = BackupKey(id:original.id,name:original.name,fingerprint:original.fingerprint,
                                  protection:"passphrase",secret:encrypted)
        var pair = snapshot
        pair.keys.append(protected)
        pair.hosts.append(Host(address:Destination(host:"second.invalid",user:"demo",identityID:original.id)))
        guard try pair.matches(Vault.list()).isEmpty else { throw Vault.Failure.invalid }
        let passwords = [original.id:password]
        for mismatch in [false,true] {
            var failed = pair
            if mismatch {
                failed.keys[1].secret = otherEncrypted
            }
            do {
                try await failed.restore(library:library,boards:boards,includeKeys:true,
                                         passwords:mismatch ? passwords : [original.id:UUID().uuidString],settings:false)
                throw Vault.Failure.storage
            } catch Vault.Failure.invalid where !mismatch {}
              catch CocoaError.fileReadCorruptFile where mismatch {}
            guard library.hosts.isEmpty, try Set(Vault.list().map(\.id)) == baseline else { throw Vault.Failure.storage }
        }
        do {
            try await pair.restore(library:broken,boards:boards,includeKeys:true,passwords:passwords,settings:false)
            throw Vault.Failure.invalid
        } catch CocoaError.fileWriteUnknown {}
        guard try Set(Vault.list().map(\.id)) == baseline else { throw Vault.Failure.storage }
        try await pair.restore(library:library,boards:boards,includeKeys:true,passwords:passwords,settings:false)
        guard library.hosts.count == 2, let id = library.hosts[0].address.identityID,
              let secured = library.hosts[1].address.identityID, !baseline.contains(id), !baseline.contains(secured),
              Vault.identity(id)?.fingerprint == key.fingerprint,
              Vault.identity(secured)?.fingerprint == original.fingerprint,
              Vault.identity(secured)?.mode == .passphrase else { throw Vault.Failure.invalid }
        defer { _ = Vault.delete(id); _ = Vault.delete(secured) }
        try await pair.restore(library:library,boards:boards,includeKeys:true,passwords:[:],settings:false)
        guard library.hosts.count == 2, try Set(Vault.list().map(\.id)) == baseline.union([id,secured])
        else { throw Vault.Failure.invalid }
    }
}
#endif

@MainActor final class AutomaticExchange:ObservableObject {
    static let shared=AutomaticExchange()
    @Published private(set) var enabled=false
    @Published private(set) var paused=false
    @Published private(set) var lastCheck:Date?
    @Published private(set) var running=false
    private var worker:Task<Void,Never>?
    private var revision:Data?
    private var previous:BackupSnapshot?
    private var active=false

    private struct Access:Codable {
        var bookmark:Data
        var password:String
    }
    private var file:URL { URL.applicationSupportDirectory.appendingPathComponent("exchange-base.enc") }
    private var query:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"MothSSH.automatic.v1",
         kSecAttrAccount as String:"folder", kSecAttrSynchronizable as String:false]
    }
    private func access() throws -> Access? {
        var q=query
        q[kSecReturnData as String]=true
        var result:CFTypeRef?
        let status=SecItemCopyMatching(q as CFDictionary,&result)
        if status==errSecItemNotFound {return nil}
        guard status==errSecSuccess,let data=result as? Data else {throw BackupFile.invalid}
        return try JSONDecoder().decode(Access.self,from:data)
    }

    func enable(_ folder:URL,password:String,baseline:Data) throws {
        guard !enabled,!running else {throw SyncPlan.Conflict()}
        let scoped=folder.startAccessingSecurityScopedResource()
        defer { if scoped {folder.stopAccessingSecurityScopedResource()} }
        let bookmark=try folder.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil)
        let data=try JSONEncoder().encode(Access(bookmark:bookmark,password:password))
        var q=query
        q[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecValueData as String]=data
        guard try access()==nil else {throw SyncPlan.Conflict()}
        try store(baseline)
        guard SecItemAdd(q as CFDictionary,nil)==errSecSuccess else {
            try? FileManager.default.removeItem(at:file)
            throw Vault.Failure.storage
        }
        enabled=true; paused=false;lastCheck=Date()
    }
    private func store(_ data:Data) throws {
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try data.write(to:file,options:[.atomic,.completeFileProtection])
        var values=URLResourceValues()
        values.isExcludedFromBackup=true
        var location=file
        try location.setResourceValues(values)
    }
    func stop() throws {
        guard !running else {throw SyncPlan.Conflict()}
        let code=SecItemDelete(query as CFDictionary)
        guard code==errSecSuccess || code==errSecItemNotFound else {throw Vault.Failure.storage}
        enabled=false;paused=false;revision=nil;previous=nil;lastCheck=nil
        if FileManager.default.fileExists(atPath:file.path) {try FileManager.default.removeItem(at:file)}
    }

    func scene(_ foreground:Bool,library:Library,boards:Boards,layouts:WorkspaceStore) {
        active=foreground
        worker?.cancel()
        worker=nil
        if !active {previous=nil;revision=nil;return}
        worker=Task {
            do {enabled=try access() != nil} catch {paused=true}
            while !Task.isCancelled {
                if enabled && !paused && !running && library.loaded {
                    running=true
                    do {
                        try await reconcile(library,boards,layouts)
                        lastCheck=Date()
                    } catch {
                        if !Task.isCancelled {paused=true}
                    }
                    running=false
                }
                do {try await Task.sleep(for:.seconds(30))} catch {return}
            }
        }
    }
    func retry(library:Library,boards:Boards,layouts:WorkspaceStore) {
        paused=false
        scene(active,library:library,boards:boards,layouts:layouts)
    }

    private func reconcile(_ library:Library,_ boards:Boards,_ layouts:WorkspaceStore) async throws {
        guard let access=try access() else {throw BackupFile.invalid}
        let baseline=file
        var stale=false
        let folder=try URL(resolvingBookmarkData:access.bookmark,options:.withoutUI,relativeTo:nil,bookmarkDataIsStale:&stale)
        guard !stale else {throw BackupFile.invalid}
        let doc=try await Task.detached(priority:.utility) {try SyncDocument.current(folder)}.value
        try Task.checkCancellation()
        guard doc.revision != nil else {throw SyncPlan.Conflict()}
        let local=try BackupSnapshot.portable(library,boards,layouts)
        if revision==doc.revision,let previous,previous.sameRecords(local) {return}
        let io=Task.detached(priority:.utility) { () throws -> (SyncPlan,Data,Data,SyncDocument) in
            let old=try BackupFile.open(ImportFile.read(baseline,limit:BackupFile.limit),password:access.password)
            let (latest,value)=try SyncDocument.load(folder,password:access.password)
            guard let value,let fingerprint=latest.revision else {throw SyncPlan.Conflict()}
            let plan=try SyncPlan(base:old,local:local,remote:value)
            try Task.checkCancellation()
            let encrypted=try BackupFile.seal(plan.outgoing,password:access.password)
            return (plan,encrypted,plan.upload ? Data(SHA256.hash(data:encrypted)) : fingerprint,latest)
        }
        let (plan,data,hash,latest)=try await withTaskCancellationHandler {try await io.value} onCancel:{io.cancel()}
        try Task.checkCancellation()
        guard active,enabled,try local.sameRecords(.portable(library,boards,layouts)) else {return}
        let commit=Task.detached(priority:.utility) {
            try Task.checkCancellation()
            if plan.upload {try latest.writeEncrypted(data)} else {try latest.preflight()}
        }
        try await withTaskCancellationHandler {try await commit.value} onCancel:{commit.cancel()}
        try Task.checkCancellation()
        guard active,enabled,try local.sameRecords(.portable(library,boards,layouts)) else {return}
        try boards.syncRecords(plan.incoming.keyboards)
        try library.syncRecords(plan.incoming.hosts,folders:plan.incoming.folders)
        try layouts.syncRecords(plan.incoming.workspaces ?? [])
        try store(data)
        revision=hash;previous=plan.incoming
    }
}

private extension BackupSnapshot {
    @MainActor static func portable(_ library:Library,_ boards:Boards,_ layouts:WorkspaceStore) throws -> Self {
        let keys=try Vault.list().map {BackupKey(id:$0.id,name:$0.name,fingerprint:$0.fingerprint,protection:$0.mode.rawValue)}
        return try Self(library:library,boards:boards,keys:keys,layouts:layouts)
    }
    func sameRecords(_ other:Self)->Bool {
        hosts==other.hosts && keyboards==other.keyboards && workspaces==other.workspaces &&
        Set(folders)==Set(other.folders) && keys.count==other.keys.count &&
        zip(keys,other.keys).allSatisfy { $0.id==$1.id && $0.fingerprint==$1.fingerprint && $0.protection==$1.protection }
    }
}

struct BackupPanel:View {
    @ObservedObject private var automatic=AutomaticExchange.shared
    @State private var remember=false
    @EnvironmentObject private var layouts:WorkspaceStore
    @EnvironmentObject private var library:Library
    @EnvironmentObject private var boards:Boards
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var password = ""
    @State private var repeated = ""
    @State private var includeKeys = false
    @State private var settings = false
    private enum ImportMode { case backup, syncFolder }
    @State private var importMode = ImportMode.backup
    @State private var sync:SyncDocument?
    @State private var incoming:BackupSnapshot.Additions?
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
            .fileImporter(isPresented:$choosing,allowedContentTypes:importMode == .backup ? [.data] : [.folder]) { result in
                switch result {
                case .failure(let error): message = error.localizedDescription
                case .success(let url) where importMode == .backup:
                    clear()
                    run {
                        let data = try await Task.detached { try ImportFile.read(url,limit:BackupFile.limit) }.value
                        try Task.checkCancellation()
                        guard data.count <= BackupFile.limit else { throw CocoaError(.fileReadTooLarge) }
                        encrypted = data
                    }
                case .success(let folder):
                    run {
                        let pass=password
                        let (document,remote)=try await Task.detached {
                            try SyncDocument.load(folder,password:pass)
                        }.value
                        try Task.checkCancellation()
                        if let remote {
                            matches=remote.matches(try Vault.list())
                            includeKeys=false
                            incoming=try remote.additions(library:library,boards:boards,keyIDs:matches,layouts:layouts)
                            sync=document
                            review=remote
                        } else {
                            try await writeSync(document)
                            clear()
                            dismiss()
                        }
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
        encrypted = nil; review = nil; matches = [:]; sync=nil; incoming=nil
    }

    private func run(_ operation:@escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        job = Task { @MainActor in
            defer { job = nil }
            do { try await operation() }
            catch is CancellationError { }
            catch is BackupSnapshot.WorkspaceWriteFailure { message=String(localized:"Could not update restored tabs") }
            catch Vault.Failure.unavailable {
                message = review == nil
                    ? String(localized:"Biometric authentication is unavailable on this device.")
                    : String(localized:"To restore without keys, turn off Include private keys. To restore protected keys, set up biometrics on this device first.")
            }
            catch Vault.Failure.invalid { message = String(localized:"Check the key format and passphrase.") }
            catch Vault.Failure.storage { message = String(localized:"Unlock this device to access Keychain.") }
            catch let error as CocoaError where error.code == .fileWriteFileExists { message=error.localizedDescription }
            catch let error as CocoaError where error.code == .fileWriteUnknown {
                message = String(localized:"Could not save changes on this device.")
            }
            catch let error as CocoaError where error.code == .fileReadTooLarge { message = error.localizedDescription }
            catch { message = String(localized:"Check the file and passphrase.") }
        }
    }

    @ViewBuilder private var create:some View {
        Section {
            if automatic.enabled || automatic.paused {
                if automatic.paused {
                    Label("Sync paused. Check the folder, keys and conflicting changes.",systemImage:"exclamationmark.icloud")
                    Button("Retry sync") { automatic.retry(library:library,boards:boards,layouts:layouts) }
                } else if let date=automatic.lastCheck {
                    LabeledContent("Last checked") { Text(date,style:.relative) }
                }
                Button("Stop automatic sync",role:.destructive) {
                    do {try automatic.stop()} catch {message=error.localizedDescription}
                }.disabled(automatic.running)
            } else {
                Toggle("Automatic",isOn:$remember).disabled(includeKeys)
            }
        } header:{ Text(verbatim:"iCloud Drive") } footer:{
            if automatic.enabled || remember {
                Text("Sync servers, keyboards and workspaces while Moth is open. The passphrase stays in this device’s Keychain. Private keys and deletions stay local.")
            }
        }
        Section {
            Button("Restore backup",systemImage:"square.and.arrow.down") { importMode = .backup; choosing = true }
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
            Button { importMode = .syncFolder; choosing = true } label:{
                Label { Text(verbatim:"iCloud Drive ↕ Moth.mothsync") } icon:{Image(systemName:"arrow.triangle.2.circlepath.icloud")}
            }.disabled(!validPassword || !library.loaded || includeKeys || automatic.enabled || automatic.paused)
            Button("Create backup",systemImage:"lock.doc") { run { try await exportBackup() } }
                .disabled(!validPassword || !library.loaded)
        } footer: {
            if !repeated.isEmpty && password != repeated { Text("Passphrases differ.") }
            else { Text("At least 12 characters") }
        }
    }

    private func writeSync(_ document:SyncDocument) async throws {
        let records=try Vault.list().map {BackupKey(id:$0.id,name:$0.name,fingerprint:$0.fingerprint,protection:$0.mode.rawValue)}
        let snapshot=try BackupSnapshot(library:library,boards:boards,keys:records,layouts:layouts)
        let pass=password
        let save=Task.detached {try document.save(snapshot,password:pass)}
        let encrypted=try await withTaskCancellationHandler {try await save.value} onCancel:{save.cancel()}
        try Task.checkCancellation()
        if remember {try automatic.enable(document.folder,password:pass,baseline:encrypted)}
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
        let snapshot = try BackupSnapshot(library:library,boards:boards,keys:records,layouts:layouts)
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
        let needsBiometry = includeKeys && available.contains { $0.protection == KeyProtection.biometric.rawValue }
            && !KeyProtection.biometry.available
        let locked = available.filter { $0.protection == KeyProtection.passphrase.rawValue }
        let missing = snapshot.missingKeys(includeKeys ? matches.merging(Dictionary(uniqueKeysWithValues:available.map { ($0.id,$0.id) })) { a,_ in a } : matches)
        if let incoming,let sync {
            Section {
                Text(verbatim:sync.folder.lastPathComponent+" / Moth.mothsync").font(.caption.monospaced())
                DisclosureGroup {
                    ForEach(incoming.hosts) { host in
                        VStack(alignment:.leading) {
                            Text(verbatim:host.address.title)
                            Text(verbatim:host.address.target.title).foregroundStyle(.secondary)
                            if let command=host.address.initialCommand,!command.isEmpty {
                                LabeledContent("Initial command",value:command).font(.caption.monospaced())
                            }
                        }
                    }
                    ForEach(incoming.folders,id:\.self) { name in
                        Label { Text(verbatim:name) } icon:{Image(systemName:"folder")}
                    }
                    ForEach(incoming.workspaces) { layout in
                        Label { Text(verbatim:layout.name) } icon:{Image(systemName:"rectangle.split.2x1")}
                    }
                    ForEach(incoming.keyboards) { board in
                        Label { Text(verbatim:board.name) } icon:{Image(systemName:"keyboard")}
                    }
                } label:{
                    VStack(alignment:.leading) {
                        LabeledContent("Saved servers",value:"+\(incoming.hosts.count)")
                        LabeledContent("Folder",value:"+\(incoming.folders.count)")
                        LabeledContent("Workspace",value:"+\(incoming.workspaces.count)")
                        LabeledContent("Keyboards",value:"+\(incoming.keyboards.count)")
                    }.monospacedDigit()
                }
            } header:{ Label("Import",systemImage:"icloud.and.arrow.down") }
        }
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
            if let workspaces=snapshot.workspaces,!workspaces.isEmpty {
                DisclosureGroup {
                    ForEach(workspaces) { layout in
                        VStack(alignment:.leading) {
                            Text(verbatim:layout.name)
                            ForEach(layout.hosts.indices,id:\.self) { index in
                                if let host=snapshot.hosts.first(where:{$0.id==layout.hosts[index]}) {
                                    Text(verbatim:"\(index+1) · "+host.address.title).font(.caption)
                                }
                            }
                        }
                    }
                } label:{ LabeledContent("Workspace",value:String(workspaces.count)) }
            }
            Toggle("Appearance & input",isOn:$settings)
        } footer: { Text("Existing servers and keyboards are kept.") }
        if !available.isEmpty {
            Section("SSH keys") {
                Toggle("Include private keys",isOn:$includeKeys)
                if needsBiometry {
                    Text("To restore without keys, turn off Include private keys. To restore protected keys, set up biometrics on this device first.")
                        .foregroundStyle(.orange)
                }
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
            if let sync {
                Button {
                    run {
                        try await Task.detached {try sync.preflight()}.value
                        try Task.checkCancellation()
                        guard snapshot.matches(try Vault.list())==matches else {throw BackupFile.invalid}
                        try await snapshot.restore(library:library,boards:boards,includeKeys:false,passwords:[:],settings:settings,layouts:layouts)
                        try Task.checkCancellation()
                        try await writeSync(sync)
                        clear()
                        dismiss()
                    }
                } label:{
                    Label { Text(verbatim:"iCloud Drive ↕ "+sync.folder.lastPathComponent) } icon:{Image(systemName:"arrow.triangle.2.circlepath.icloud")}
                }.disabled(!library.loaded || !missing.isEmpty)
            } else {
                Button("Restore backup",systemImage:"square.and.arrow.down") {
                run {
                    try await snapshot.restore(library:library,boards:boards,includeKeys:includeKeys,passwords:keyPasswords,settings:settings,layouts:layouts)
                    clear()
                    dismiss()
                }
            }.disabled(!library.loaded || needsBiometry || (includeKeys && locked.contains { keyPasswords[$0.id,default:""].isEmpty }))
            }
        }
    }
}
#endif
