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
                          theme:"moth-dark",badge:ServerBadge(type:"Symbol",symbol:"star"),boardID:board.id)
        precondition(library.save(server) && library.toggleFolder("Work") && library.saveFolder("Empty") != nil)
        prefs.set(17,forKey:"appearance.size")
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
        for apply in [false,true] {
            try restored.merge(library:other,boards:profiles,keyIDs:[main:local,hop:via],applyPreferences:apply,defaults:prefs)
            precondition(other.hosts.count == 2 && other.hosts[0] == conflict && other.hosts[1].id != conflict.id)
            precondition(profiles.items.count == 4 && profiles.items[0] == original)
            precondition(prefs.integer(forKey:"appearance.size") == (apply ? 17 : 0))
        }
        let loaded = Library(storage:target,defaults:prefs)
        let saved = Boards(defaults:prefs)
        let copy = loaded.hosts[1]
        precondition(loaded.groups.contains("Empty") && loaded.foldedFolders.contains("Work"))
        precondition(copy.address.identityID == local && copy.address.hops[0].identityID == via)
        precondition(copy.address.initialCommand == destination.initialCommand && copy.badge == server.badge && copy.theme == server.theme)
        precondition(copy.boardID == saved.active && saved.current.macros == board.macros)
        precondition(prefs.object(forKey:"example.unrelated") == nil)
        let broken = Library(storage:folder.appendingPathComponent("missing/file"),defaults:prefs)
        let before = saved.items
        prefs.set(10,forKey:"appearance.size")
        do {
            try restored.merge(library:broken,boards:saved,keyIDs:[:],applyPreferences:true,defaults:prefs)
            preconditionFailure()
        } catch {}
        precondition(broken.hosts.isEmpty && saved.items == before && prefs.integer(forKey:"appearance.size") == 10)
        print("Encrypted backup, tamper rejection, merge, key mapping, settings and failure checks passed")
    }
}
