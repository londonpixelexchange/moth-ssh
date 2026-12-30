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
        let exchange=folder.appendingPathComponent("exchange")
        try FileManager.default.createDirectory(at:exchange,withIntermediateDirectories:true)
        let (fresh,blank)=try SyncDocument.load(exchange,password:password)
        precondition(blank==nil)
        do {try fresh.save(snapshot,password:password);preconditionFailure()} catch {}
        var portable=snapshot
        portable.keys[0].secret=nil
        do {
            var base=portable
            base.hosts[0].address.hops=[]
            base.hosts[0].address.initialCommand=nil
            // Simulate two independent vaults exchanging the same key by fingerprint.
            let shared=folder.appendingPathComponent("shared")
            try FileManager.default.createDirectory(at:shared,withIntermediateDirectories:true)
            let initial=try SyncDocument.current(shared)
            try initial.save(base,password:password)
            let (firstView,firstCopy)=try SyncDocument.load(shared,password:password)
            let (secondView,secondCopy)=try SyncDocument.load(shared,password:password)
            let secondID=UUID()
            var secondBase=base
            secondBase.keys[0]=BackupKey(id:secondID,name:key.name,fingerprint:key.fingerprint,protection:key.protection)
            secondBase.hosts[0].address.identityID=secondID
            var phone=firstCopy!,tablet=secondBase
            phone.folders.append("Phone")
            tablet.hosts[0].theme="tablet"
            let update=try SyncPlan(base:secondBase,local:tablet,remote:secondCopy!)
            precondition(update.upload)
            try secondView.save(update.outgoing,password:password)
            do {try firstView.save(phone,password:password);preconditionFailure()} catch CocoaError.fileWriteFileExists {}
            let (latest,latestCopy)=try SyncDocument.load(shared,password:password)
            let reply=try SyncPlan(base:base,local:phone,remote:latestCopy!)
            precondition(reply.upload && reply.incoming.hosts[0].theme=="tablet")
            precondition(reply.incoming.hosts[0].address.identityID==main)
            try latest.save(reply.outgoing,password:password)
            let (_,response)=try SyncDocument.load(shared,password:password)
            let settled=try SyncPlan(base:update.outgoing,local:update.incoming,remote:response!)
            precondition(!settled.upload && settled.incoming.folders.contains("Phone"))
            precondition(settled.incoming.hosts[0].address.identityID==secondID)
            print("Two-device encrypted exchange preserved local keys and rejected a stale writer")
            var here=base,there=base
            here.hosts[0].theme="local"
            let remote=Host(address:Destination(host:"new.invalid",user:"user"))
            there.hosts.append(remote)
            let merge=try SyncPlan(base:base,local:here,remote:there)
            precondition(merge.upload && merge.incoming.hosts==here.hosts+[remote])
            let converged=try SyncPlan(base:merge.outgoing,local:merge.incoming,remote:merge.outgoing)
            precondition(!converged.upload)
            there.hosts[0].theme="remote"
            do {_=try SyncPlan(base:base,local:here,remote:there);preconditionFailure()} catch is SyncPlan.Conflict {}
            let incoming=try SyncPlan(base:base,local:base,remote:there)
            precondition(incoming.incoming.hosts==there.hosts && !incoming.upload)
            // A manual merge on another device can keep its own identifiers
            // for equivalent records, including repeated workspace slots.
            var origin=base
            let sourceID=origin.hosts[0].id
            origin.workspaces=[SavedWorkspace(name:"Pair",hosts:[sourceID,sourceID],selection:1,panes:[0,1])]
            var equivalent=origin
            let alternate=UUID()
            equivalent.hosts[0].id=alternate
            equivalent.workspaces=[SavedWorkspace(name:"Pair",hosts:[alternate,alternate],selection:1,panes:[0,1])]
            var edited=origin
            edited.hosts[0].favourite.toggle()
            let rebased=try SyncPlan(base:origin,local:edited,remote:equivalent)
            precondition(rebased.incoming.hosts==edited.hosts && rebased.incoming.workspaces==origin.workspaces && rebased.upload)
            let back=try SyncPlan(base:equivalent,local:equivalent,remote:rebased.outgoing)
            precondition(!back.upload && back.incoming.hosts[0].id==alternate)
            precondition(back.incoming.hosts[0].favourite==edited.hosts[0].favourite)
            precondition(back.incoming.workspaces==equivalent.workspaces)
            var duplicate=equivalent.hosts[0]
            duplicate.id=UUID()
            var ambiguous=equivalent
            ambiguous.hosts.append(duplicate)
            do {_=try SyncPlan(base:origin,local:edited,remote:ambiguous);preconditionFailure()} catch is SyncPlan.Conflict {}
            equivalent.hosts[0].address.pin="different"
            do {_=try SyncPlan(base:origin,local:edited,remote:equivalent);preconditionFailure()} catch is SyncPlan.Conflict {}
            print("Equivalent server and workspace IDs reconcile without accepting a trust change")
            let originalID=base.keyboards[0].id
            let encoded=String(decoding:try JSONEncoder().encode(base),as:UTF8.self)
            let remapped=encoded.replacingOccurrences(of:originalID.uuidString,with:UUID().uuidString)
            var peer=try JSONDecoder().decode(BackupSnapshot.self,from:Data(remapped.utf8))
            var changed=base
            changed.keyboards[0].radius=7
            let localEdit=try SyncPlan(base:base,local:changed,remote:peer)
            precondition(localEdit.upload && localEdit.incoming.keyboards==changed.keyboards)
            peer.keyboards[0].radius=6
            let remoteEdit=try SyncPlan(base:base,local:base,remote:peer)
            precondition(remoteEdit.incoming.keyboards[0].radius==6 && remoteEdit.incoming.hosts[0].boardID==originalID)
            do {_=try SyncPlan(base:base,local:changed,remote:peer);preconditionFailure()} catch is SyncPlan.Conflict {}
            var removed=base
            removed.hosts=[]
            let kept=try SyncPlan(base:base,local:removed,remote:base)
            precondition(kept.incoming.hosts.isEmpty && kept.outgoing.hosts==base.hosts)
            there.hosts[0].address.pin="different"
            do {_=try SyncPlan(base:base,local:base,remote:there);preconditionFailure()} catch is SyncPlan.Conflict {}
            here.keys=[]
            do {_=try SyncPlan(base:base,local:here,remote:base);preconditionFailure()} catch is SyncPlan.Conflict {}
            print("Automatic exchange merges, conflict detection, local deletion, missing keys and trust checks passed")
        }
        try fresh.save(portable,password:password)
        let (exchangeFile,remoteSnapshot)=try SyncDocument.load(exchange,password:password)
        precondition(remoteSnapshot?.hosts==portable.hosts && remoteSnapshot?.keys.first?.secret==nil)
        try exchangeFile.preflight()
        try exchangeFile.save(portable,password:password)
        do {try exchangeFile.preflight();preconditionFailure()} catch CocoaError.fileWriteFileExists {}
        do {try exchangeFile.save(portable,password:password);preconditionFailure()} catch CocoaError.fileWriteFileExists {}
        do {_=try SyncDocument.load(exchange,password:"wrong");preconditionFailure()} catch {}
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
        let beforePreview=profiles.items
        let plan=try restored.additions(library:other,boards:profiles,keyIDs:[main:local,hop:via])
        precondition(plan.hosts.count==1 && plan.keyboards.count==4-beforePreview.count)
        precondition(other.hosts==[conflict] && profiles.items==beforePreview)
        for apply in [false,true] {
            try restored.merge(library:other,boards:profiles,keyIDs:[main:local,hop:via],applyPreferences:apply,defaults:prefs)
            precondition(other.hosts.count == 2 && other.hosts[0] == conflict && other.hosts[1].id != conflict.id)
            precondition(profiles.items.count == 4 && profiles.items[0] == original)
            precondition(prefs.integer(forKey:"appearance.size") == (apply ? 17 : 0))
            precondition(prefs.integer(forKey:ScrollbackLimit.key) == (apply ? ScrollbackLimit.unlimited : 500))
        }
        let repeatPlan=try restored.additions(library:other,boards:profiles,keyIDs:[main:local,hop:via])
        precondition(repeatPlan.hosts.isEmpty && repeatPlan.keyboards.isEmpty && repeatPlan.folders.isEmpty)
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
        // Workspace slots refer to profiles, including repeated slots and
        // equivalent profiles whose local identifiers have changed.
        let sourceLayouts=WorkspaceStore(url:folder.appendingPathComponent("layouts"))
        let layout=SavedWorkspace(name:"Work",hosts:[pair.hosts[0].id,secondCopy.id,secondCopy.id],
                                  selection:1,panes:[2,0],share:0.62,stacked:true)
        sourceLayouts.save(layout)
        sourceLayouts.save(SavedWorkspace(name:"Unavailable",hosts:[UUID()],selection:0,panes:[]))
        let export=try BackupSnapshot(library:recovered,boards:saved,keys:[],defaults:prefs,layouts:sourceLayouts)
        precondition(export.workspaces==[layout] && restored.workspaces==nil)
        let bundle=try BackupFile.open(BackupFile.seal(export,password:password),password:password)
        precondition(bundle.workspaces==[layout])
        let targetLayouts=WorkspaceStore(url:folder.appendingPathComponent("other-layouts"))
        let remapped=Library(storage:folder.appendingPathComponent("other-hosts"),defaults:prefs)
        var unrelated=pair.hosts[0]
        unrelated.address.host="other.invalid"
        precondition(remapped.save(unrelated))
        let layoutConflict=SavedWorkspace(id:layout.id,name:"Work",hosts:[unrelated.id],selection:0,panes:[])
        targetLayouts.save(layoutConflict)
        for _ in 0..<2 {
            try bundle.merge(library:remapped,boards:saved,keyIDs:[:],applyPreferences:false,defaults:prefs,layouts:targetLayouts)
            precondition(remapped.hosts.count==3 && targetLayouts.items.count==2)
            let copy=targetLayouts.items[1]
            precondition(targetLayouts.items.first==layoutConflict && copy.id != layoutConflict.id && copy.name=="Work (2)")
            precondition(copy.hosts==[remapped.hosts[2].id,secondCopy.id,secondCopy.id])
            precondition(copy.selection==1 && copy.panes==[2,0] && copy.share==0.62 && copy.stacked==true)
        }
        let reloadedLayouts=WorkspaceStore(url:folder.appendingPathComponent("other-layouts"))
        precondition(reloadedLayouts.items==targetLayouts.items)
        var badLayout=bundle
        for invalid in [[layout,layout],[SavedWorkspace(name:"Missing",hosts:[UUID()],selection:0,panes:[])]] {
            badLayout.workspaces=invalid
            do {try badLayout.validate();preconditionFailure()} catch {}
        }
        let overflow=Library(storage:folder.appendingPathComponent("over-limit"),defaults:prefs)
        let crowdedLayouts=WorkspaceStore(url:folder.appendingPathComponent("full-layouts"))
        try crowdedLayouts.appendRestored((0..<32).map {
            SavedWorkspace(name:"slot-\($0)",hosts:[UUID()],selection:0,panes:[])
        })
        do {
            try bundle.merge(library:overflow,boards:saved,keyIDs:[:],applyPreferences:false,defaults:prefs,layouts:crowdedLayouts)
            preconditionFailure()
        } catch CocoaError.fileReadTooLarge {}
        precondition(overflow.hosts.isEmpty && crowdedLayouts.items.count==32)
        targetLayouts.remove(layoutConflict.id)
        do { _=try reloadedLayouts.verifiedItems();preconditionFailure() } catch CocoaError.fileWriteUnknown {}
        print("Encrypted workspace round trip, remapping, repeated slots, collisions, stale writes and capacity passed")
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
