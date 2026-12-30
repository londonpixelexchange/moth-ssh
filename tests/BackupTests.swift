import Foundation

@main enum BackupTests {
    @MainActor static func main() throws {
        let suite = UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let prefs = UserDefaults(suiteName:suite)!
        defer {
            prefs.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:folder)
        }
        let library = Library(storage:folder.appendingPathComponent("source"),defaults:prefs)
        let boards = Boards(defaults:prefs)
        var board = boards.current
        board.saveMacro(KeyMacro(name:"Demo",text:"echo example"))
        boards.save(board)
        let main = UUID(), hop = UUID(), local = UUID(), via = UUID()
        var destination = Destination(host:"example.invalid",user:"test",identityID:main,initialCommand:"echo hello")
        destination.hops = [JumpHost(host:"jump.invalid",user:"guest",identityID:hop)]
        let server = Host(address:destination,group:"Work",favourite:true,lastUsed:Date(),connections:[Date()],
                          theme:"moth-dark",limitFingerprinting:false,badge:ServerBadge(type:"Symbol",symbol:"star"),boardID:board.id)
        precondition(library.save(server) && library.toggleFolder("Work") && library.saveFolder("Empty") != nil)
        prefs.set(17,forKey:"appearance.size")
        prefs.set(ScrollbackLimit.unlimited,forKey:ScrollbackLimit.key)
        prefs.set("private",forKey:"example.unrelated")
        let key = BackupKey(id:main,name:"Test",fingerprint:"fixture",protection:"biometric",secret:Data("fixture-secret".utf8))
        let snapshot = try BackupSnapshot(library:library,boards:boards,keys:[key],defaults:prefs)
        let password = "long example password"
        let first = try BackupFile.seal(snapshot,password:password)
        let second = try BackupFile.seal(snapshot,password:password)
        precondition(first != second && first.range(of:Data("example.invalid".utf8)) == nil)
        precondition((try? BackupFile.seal(snapshot,password:"short")) == nil)
        precondition((try? BackupFile.open(first,password:"incorrect password")) == nil)
        for i in [0,12,first.count-1] {
            var edited = first
            edited[i] ^= 1
            precondition((try? BackupFile.open(edited,password:password)) == nil)
        }
        precondition((try? BackupFile.open(first.prefix(20),password:password)) == nil)
        let restored = try BackupFile.open(first,password:password)
        precondition(restored.hosts[0].history.isEmpty && restored.keys[0].secret == key.secret)
        precondition(restored.missingKeys([main:local]).count == 1)
        precondition(restored.missingKeys([main:local,hop:via]).isEmpty)
        prefs.removePersistentDomain(forName:suite)
        let target = folder.appendingPathComponent("target")
        let other = Library(storage:target,defaults:prefs)
        let profiles = Boards(defaults:prefs)
        let original = profiles.current
        var conflict = server
        conflict.address.host = "keep.invalid"
        conflict.group = "Local"
        precondition(other.save(conflict))
        prefs.set(500,forKey:ScrollbackLimit.key)
        let prior = try Data(contentsOf:target)
        var duplicateHost = restored, duplicateKey = restored, withHistory = restored
        duplicateHost.hosts.append(restored.hosts[0])
        duplicateKey.keys.append(key)
        withHistory.hosts[0].lastUsed = Date()
        var payload = try JSONSerialization.jsonObject(with:JSONEncoder().encode(restored)) as! [String:Any]
        let keyboards = payload["keyboards"] as! [Any]
        payload["keyboards"] = keyboards + [keyboards[0]]
        let duplicateBoard = try JSONDecoder().decode(BackupSnapshot.self,from:JSONSerialization.data(withJSONObject:payload))
        var invalidBackups = [duplicateHost,duplicateKey,duplicateBoard,withHistory]
        payload["keyboards"] = keyboards
        for (field,names) in [("folders",["Work","Work"]),("folders",["Work",""]),
                              ("folded",["Work","Work"]),("folded",["Missing"]),
                              ("folded",Array(repeating:"",count:5002))] {
            var damaged = payload
            damaged[field] = names
            let data = try JSONSerialization.data(withJSONObject:damaged)
            invalidBackups.append(try JSONDecoder().decode(BackupSnapshot.self,from:data))
        }
        for bad in [
            BackupKey(id:main,name:"Test",fingerprint:"",protection:"keychain"),
            BackupKey(id:main,name:"Test",fingerprint:"fixture",protection:"unknown"),
            BackupKey(id:main,name:"Test",fingerprint:"fixture",protection:"passphrase",secret:Data()),
            BackupKey(id:main,name:"Test",fingerprint:"fixture",protection:"biometric",secret:Data(count:65536))
        ] {
            var malformed = restored
            malformed.keys = [bad]
            invalidBackups.append(malformed)
        }
        for invalid in invalidBackups {
            do {
                try invalid.merge(library:other,boards:profiles,keyIDs:[:],applyPreferences:true,defaults:prefs)
                preconditionFailure("Invalid backup accepted")
            } catch CocoaError.fileReadCorruptFile {}
            let after = try Data(contentsOf:target)
            precondition(after == prior && other.hosts == [conflict] && profiles.current == original)
            precondition(prefs.integer(forKey:ScrollbackLimit.key) == 500)
        }
        for apply in [false,true] {
            try restored.merge(library:other,boards:profiles,keyIDs:[main:local,hop:via],applyPreferences:apply,defaults:prefs)
            precondition(other.hosts.count == 2 && other.hosts[0] == conflict && other.hosts[1].id != conflict.id)
            precondition(profiles.items.count == 4 && profiles.items[0] == original)
            precondition(prefs.integer(forKey:"appearance.size") == (apply ? 17 : 0))
            precondition(prefs.integer(forKey:ScrollbackLimit.key) == (apply ? ScrollbackLimit.unlimited : 500))
        }
        let loaded = Library(storage:target,defaults:prefs)
        let saved = Boards(defaults:prefs)
        let copy = loaded.hosts[1]
        precondition(loaded.groups.contains("Empty") && loaded.foldedFolders.contains("Work"))
        precondition(copy.address.identityID == local && copy.address.hops[0].identityID == via)
        precondition(copy.address.initialCommand == destination.initialCommand && copy.badge == server.badge && copy.theme == server.theme)
        precondition(copy.limitFingerprinting == false)
        precondition(copy.boardID == saved.active && saved.current.macros == board.macros)
        precondition(prefs.object(forKey:"example.unrelated") == nil)
        // An unrelated local identity with the same ID must never be selected
        // when the user restores settings without importing the jump key.
        let partial = Library(storage:folder.appendingPathComponent("partial"),defaults:prefs)
        try restored.merge(library:partial,boards:saved,keyIDs:[main:local],applyPreferences:false,defaults:prefs)
        precondition(partial.hosts.count == 1 && partial.hosts[0].address.identityID == local)
        precondition(partial.hosts[0].address.hops[0].identityID == nil)
        // A stale reference must not select a different local profile by UUID.
        var stale = restored
        stale.hosts[0].boardID = original.id
        precondition(!stale.keyboards.contains { $0.id == original.id })
        let unbound = Library(storage:folder.appendingPathComponent("unbound"),defaults:prefs)
        try stale.merge(library:unbound,boards:saved,keyIDs:[:],applyPreferences:false,defaults:prefs)
        precondition(unbound.hosts.count == 1 && unbound.hosts[0].boardID == nil)
        let broken = Library(storage:folder.appendingPathComponent("missing/file"),defaults:prefs)
        let before = saved.items
        prefs.set(10,forKey:"appearance.size")
        do {
            try restored.merge(library:broken,boards:saved,keyIDs:[:],applyPreferences:true,defaults:prefs)
            preconditionFailure()
        } catch {}
        precondition(broken.hosts.isEmpty && saved.items == before && prefs.integer(forKey:"appearance.size") == 10)
        // A full-size library must still accept a repeated restore. A new
        // profile over the limit must fail without writing any changes.
        let fullURL = folder.appendingPathComponent("full")
        let full = Library(storage:fullURL,defaults:prefs)
        var batch = restored
        batch.hosts = (0..<5000).map { Host(address:Destination(host:"host-\($0).invalid",user:"fixture")) }
        batch.hosts[1].address = batch.hosts[0].address
        // The second copy already exists. Recover the missing first copy
        // without stealing the second one's ID or resetting local history.
        let recovered = Library(storage:folder.appendingPathComponent("duplicates"),defaults:prefs)
        var pair = batch
        pair.hosts = Array(batch.hosts.prefix(2))
        var secondCopy = pair.hosts[1]
        secondCopy.lastUsed = Date()
        precondition(recovered.save(secondCopy) && recovered.toggleFolder(""))
        for _ in 0..<2 {
            try pair.merge(library:recovered,boards:saved,keyIDs:[:],applyPreferences:false,defaults:prefs)
            precondition(recovered.hosts == [secondCopy,pair.hosts[0]])
        }
        // An equivalent local server with an unrelated ID only covers one
        // copy. Reimporting must then leave both local identifiers stable.
        let equivalent = Library(storage:folder.appendingPathComponent("equivalent"),defaults:prefs)
        var localCopy = secondCopy
        localCopy.id = UUID()
        precondition(equivalent.save(localCopy))
        for _ in 0..<2 {
            try pair.merge(library:equivalent,boards:saved,keyIDs:[:],applyPreferences:false,defaults:prefs)
            precondition(equivalent.hosts == [localCopy,pair.hosts[1]])
        }
        let foldedUnfiled = try BackupSnapshot(library:recovered,boards:saved,keys:[],defaults:prefs)
        try foldedUnfiled.validate()
        precondition(foldedUnfiled.folded.contains(""))
        try batch.merge(library:full,boards:saved,keyIDs:[:],applyPreferences:false,defaults:prefs)
        precondition(full.hosts == batch.hosts)
        var used = full.hosts[0]
        used.lastUsed = Date()
        precondition(full.save(used))
        try batch.merge(library:full,boards:saved,keyIDs:[:],applyPreferences:false,defaults:prefs)
        precondition(full.hosts.count == 5000 && full.hosts[0] == used)
        let fullData = try Data(contentsOf:fullURL)
        var foldersOnly = batch
        foldersOnly.hosts = []
        let crowded = Library(storage:folder.appendingPathComponent("crowded"),defaults:prefs)
        precondition(crowded.mergeBackup(hosts:[],folders:(1...4999).map { "Group \($0)" },folded:[]))
        do {
            try foldersOnly.merge(library:crowded,boards:saved,keyIDs:[:],applyPreferences:true,defaults:prefs)
            preconditionFailure("Combined folders exceeded the export limit")
        } catch CocoaError.fileReadTooLarge {}
        precondition(crowded.groups.count == 4999 && !crowded.groups.contains("Work"))
        batch.hosts[0].address.user = "other"
        do {
            try batch.merge(library:full,boards:saved,keyIDs:[:],applyPreferences:true,defaults:prefs)
            preconditionFailure("Restore exceeded the export limit")
        } catch CocoaError.fileReadTooLarge {}
        let unchanged = try Data(contentsOf:fullURL)
        precondition(unchanged == fullData && full.hosts.count == 5000 && full.hosts[0] == used)
        precondition(prefs.integer(forKey:"appearance.size") == 10)
        // A valid name at the byte limit must stay exportable after a collision.
        var long = Board(name:"a" + String(repeating:"\u{301}",count:255))
        saved.save(long)
        let collision = try BackupSnapshot(library:partial,boards:saved,keys:[],defaults:prefs)
        long.radius = 12
        saved.save(long)
        let count = saved.items.count
        for _ in 0..<2 {
            try collision.merge(library:partial,boards:saved,keyIDs:[local:local],applyPreferences:false,defaults:prefs)
            precondition(saved.items.count == count + 1)
            let roundTrip = try BackupSnapshot(library:partial,boards:saved,keys:[],defaults:prefs)
            try roundTrip.validate()
        }
        print("Encrypted backup, tamper rejection, merge, key mapping, settings and capacity checks passed")
    }
}
