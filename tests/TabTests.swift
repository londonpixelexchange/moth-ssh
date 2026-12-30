import Foundation

@main enum TabTests {
    static func main() throws {
        let name = "Café"
        let url = FavouriteLink.url(name)
        let key = FavouriteLink.key(url)!
        precondition(!url.absoluteString.contains("Caf"))
        let equivalent = name.decomposedStringWithCanonicalMapping
        precondition(FavouriteLink.uniqueMatch(key,in:[equivalent],name:{ $0 }) == name)
        precondition(FavouriteLink.uniqueMatch(key,in:[name,equivalent],name:{ $0 }) == nil)
        precondition(FavouriteLink.uniqueMatch(key,in:[name],name:{ _ in nil }) == nil)
        precondition(FavouriteLink.uniqueMatch(FavouriteLink.token(""),in:[""],name:{ $0 }) == nil)
        for bad in [url.absoluteString+"?query",url.absoluteString+"#fragment",
                    "mothssh://user@favourites/"+key,"mothssh://favourites/"+String(repeating:"g",count:64)] {
            precondition(FavouriteLink.key(URL(string:bad)!) == nil)
        }
        print("Favourite widget URLs, removed and ambiguous aliases passed")
        let marks = SearchMarks(rows:[8,9,10],selected:10)
        precondition(marks.fraction(for:8,top:9,count:3) == nil)
        precondition(marks.fraction(for:10,top:9,count:3) == 0.5)
        precondition(marks.fraction(for:12,top:9,count:3) == nil)
        precondition(marks.fraction(for:9,top:9,count:0) == nil)
        let sourceID = UUID(), targetID = UUID(), outsider = UUID()
        let live = [sourceID:UUID(), targetID:UUID(), outsider:UUID()]
        precondition(BroadcastGroup(source:sourceID,selected:[targetID,outsider],live:live) == nil)
        precondition(BroadcastGroup(source:sourceID,selected:[sourceID,UUID()],live:live) == nil)
        let group = BroadcastGroup(source:sourceID,selected:[sourceID,targetID],live:live)!
        precondition(group.members[outsider] == nil && group.valid(source:sourceID,live:live))
        precondition(!group.valid(source:targetID,live:live))
        var replaced = live
        replaced[targetID] = UUID()
        precondition(!group.valid(source:sourceID,live:replaced))
        replaced[targetID] = nil
        precondition(!group.valid(source:sourceID,live:replaced))
        var filter = PaletteSearch()
        filter.step(backwards:true,count:3)
        precondition(filter.index == 2)
        filter.step(backwards:false,count:3)
        precondition(filter.index == 0)
        filter.step(backwards:false,count:3)
        filter.query = "  SCROLL   find "
        precondition(filter.index == 0 && filter.matches("Find in scrollback"))
        precondition(!filter.matches("Find"))
        filter.step(backwards:true,count:0)
        precondition(filter.index == 0)
        precondition(ConnectionCheck.checks(for:-16) == [.address])
        precondition(ConnectionCheck.checks(for:-5) == [.login])
        precondition(ConnectionCheck.checks(for:3) == [.fingerprint])
        precondition(ConnectionCheck.checks(for:-8).isEmpty)
        precondition(SessionEnd(rawValue:-8)?.closesTab(keepOpen:false) == true)
        precondition(SessionEnd(rawValue:-8)?.closesTab(keepOpen:true) == false)
        precondition(SessionEnd(rawValue:-15)?.closesTab(keepOpen:false) == false)
        for event:Int32 in [-1,-5,-7,-16,2,3] { precondition(SessionEnd(rawValue:event) == nil) }
        precondition(ScrollbackLimit.standard == 10_000)
        for value in ScrollbackLimit.choices { precondition(ScrollbackLimit.validated(value) == value) }
        for value in [-2,100_001,Int.max] { precondition(ScrollbackLimit.validated(value) == ScrollbackLimit.standard) }
        print("Scrollback choices, default and invalid stored values passed")
        var resize = TerminalResize()
        var grids = [[UInt32]]()
        func record(_ cols:UInt32,_ rows:UInt32,_ width:UInt32,_ height:UInt32) -> Bool { grids.append([cols,rows]); return true }
        for n in 1...200 { resize.request(40+n,24) }
        resize.request(0,0)
        resize.request(-1,Int.max)
        resize.request(Int.max,8)
        resize.flush(record)
        resize.flush(record)
        precondition(grids == [[240,24]])
        resize.request(64,12)
        resize.flush { _,_,_,_ in false }
        resize.flush(record)
        resize.request(64,12)
        resize.flush(record)
        precondition(grids == [[240,24],[64,12]])
        resize.request(120,14)
        resize.flush { _,_,_,_ in false }
        resize.request(64,12)
        resize.flush(record)
        precondition(grids.count == 2)
        resize.request(72,18)
        resize = TerminalResize()
        resize.flush(record)
        resize.request(64,12)
        resize.flush(record)
        precondition(grids.count == 3 && grids.last == [64,12])
        resize.request(64,12,pixels:(1024,480))
        var pixels = [UInt32]()
        resize.flush { _,_,w,h in pixels = [w,h]; return true }
        precondition(pixels == [1024,480])
        print("Resize bursts, queue retry, duplicate suppression and fresh connections passed")
        let epoch = UUID()
        func paste(_ text:String) -> TerminalPaste { TerminalPaste(text,generation:epoch) }
        let plain = paste("café 🙂\t")
        precondition(plain.generation == epoch && !plain.multiline && plain.bytes(bracketed:false) == Array(plain.text.utf8))
        for end in ["\r","\n","\r\n","\u{2028}","\u{0085}"] {
            let item = paste("a"+end+"b"+end)
            precondition(item.multiline && item.text == "a\nb\n")
            precondition(item.bytes(bracketed:false) == Array("a\rb\r".utf8))
            precondition(item.bytes(bracketed:true) == Array("\u{1b}[200~a\nb\n\u{1b}[201~".utf8))
            precondition(paste("one"+end).multiline)
        }
        let escaped = paste("\u{1b}[201~\u{009b}201~\u{0003}\u{202e}")
        precondition(escaped.bytes(bracketed:true).filter { $0 == 27 }.count == 2)
        precondition(!escaped.bytes(bracketed:false).contains(3))
        precondition(paste("").bytes(bracketed:true).isEmpty)
        let full = paste(String(repeating:"x",count:TerminalInput.limit))
        precondition(TerminalInput(count:full.bytes(bracketed:true).count) == .tooLarge)
        print("Terminal paste line endings, controls, Unicode and bracket overhead passed")
        precondition(TerminalInput(count:0) == .empty)
        precondition(TerminalInput(count:1) == .send)
        precondition(TerminalInput(count:65536) == .send)
        precondition(TerminalInput(count:65537) == .tooLarge)
        let unicodePaste = String(repeating:"🌍",count:16385)
        precondition(TerminalInput(count:unicodePaste.utf8.count) == .tooLarge)
        let sizes = TerminalInput.sizeDescription(65537).components(separatedBy:" > ")
        precondition(sizes.count == 2 && sizes[0] != sizes[1])
        print("Terminal empty, maximum, oversized and Unicode byte counts passed")
        precondition(!SessionState.inactive.reservesKeyboard)
        precondition(SessionState.connecting.reservesKeyboard && !SessionState.connecting.hasSession)
        precondition(SessionState.ready.reservesKeyboard && SessionState.waitingForNetwork.reservesKeyboard)
        for state in [SessionState.inactive,.connecting,.waitingForNetwork,.ready] {
            precondition(!state.canReturnToForm(retryable:true,verifying:false))
            precondition(!state.canReturnToForm(retryable:false,verifying:true))
            precondition(state.canReturnToForm(retryable:false,verifying:false) == (state == .inactive))
        }
        print("Stopped terminal offers Quick Connect without replacing retry or host verification")
        var retry = SSHRetryPolicy()
        let now = ContinuousClock.now
        let transientEvents: [Int32] = [-1,-2,-7,-9,-16,-17,-18,-19]
        precondition(transientEvents.allSatisfy { !retry.canOfferRetry(event:$0,ready:false) })
        retry.connected()
        precondition(retry.canOfferRetry(event:-7,ready:true))
        precondition(retry.automaticDelay(hasRemoteSession:true,backgrounded:false,now:now) == nil)
        retry.foreground(now:now)
        precondition(transientEvents.allSatisfy { retry.canOfferRetry(event:$0,ready:false) })
        for event: Int32 in [-3,-4,-5,-6,-8,-15,2,3] {
            precondition(!retry.canOfferRetry(event:event,ready:false))
        }
        precondition(retry.automaticDelay(hasRemoteSession:false,backgrounded:false,now:now) == nil)
        precondition(retry.automaticDelay(hasRemoteSession:true,backgrounded:true,now:now) == nil)
        for delay in 1...3 {
            precondition(retry.automaticDelay(hasRemoteSession:true,backgrounded:false,now:now) == delay)
        }
        precondition(retry.automaticDelay(hasRemoteSession:true,backgrounded:false,now:now) == nil)
        retry.connected()
        precondition(retry.automaticDelay(hasRemoteSession:true,backgrounded:false,now:now) == nil)
        retry.foreground(now:now)
        for index in 0..<3 {
            let delay = retry.automaticDelay(hasRemoteSession:true,backgrounded:false,immediate:index == 0,now:now)
            precondition(delay == (index == 0 ? 0 : index + 1))
            retry.connected()
        }
        precondition(retry.automaticDelay(hasRemoteSession:true,backgrounded:false,now:now) == nil)
        precondition(retry.canOfferRetry(event:-7,ready:true))
        retry.foreground(now:now)
        precondition(retry.automaticDelay(hasRemoteSession:true,backgrounded:false,now:now.advanced(by:.seconds(119))) == nil)
        precondition(!retry.withinWindow(now:now.advanced(by:.seconds(120))))
        precondition(retry.automaticDelay(hasRemoteSession:true,backgrounded:false,now:now) == 1)
        print("Brief reconnections share one monotonic foreground retry window")
        print("Manual retry after transient loss, permanent errors and bounded remote recovery passed")
        var search = SearchPosition<Int>()
        precondition(search.move(0,query:"one",matches:[10,20,30],truncated:true) == 30)
        precondition(search.counter == "3/3+")
        precondition(search.move(1,query:"one",matches:[20,30,40],truncated:false) == 40)
        precondition(search.move(1,query:"one",matches:[20,30,40],truncated:false) == 20)
        precondition(search.move(-1,query:"one",matches:[20,30,40],truncated:false) == 40)
        precondition(search.move(1,query:"two",matches:[10,40],truncated:false) == 40)
        precondition(search.counter == "2/2")
        precondition(search.move(-1,query:"two",matches:[50,60],truncated:false) == 60)
        precondition(search.move(0,query:"",matches:[],truncated:false) == nil && search.counter == "0")
        precondition(search.move(0,query:"log",matches:[],truncated:false) == nil)
        precondition(search.move(1,query:"log",matches:[10,20],truncated:false) == 20)
        precondition(search.move(0,query:"log",matches:[20,30,40],truncated:true) == 20)
        precondition(search.counter == "1/3+")
        precondition(search.move(1,query:"log",matches:[20,30,40],truncated:false) == 30)
        precondition(search.move(0,query:"log",matches:[40,50],truncated:false) == 50)
        precondition(search.move(0,query:"new",matches:[50,60],truncated:false) == 60)
        precondition(search.move(4,query:"new",matches:[50,60,70],truncated:false) == 70)
        precondition(search.move(-5,query:"new",matches:[50,60,70],truncated:false) == 50)
        print("Scrollback refresh after new output, tab changes and eviction passed")
        print("Scrollback search wrap, advancing history, truncation and reset passed")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:directory) }
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let file = directory.appendingPathComponent("tabs.json")
        let library = Library(storage:directory.appendingPathComponent("hosts.json"))
        let address = Destination(host:"test.invalid",user:"demo",initialCommand:"echo test-marker")
        let server = Host(address:address)
        precondition(library.save(server))
        func read() -> Tabs { Tabs(storage:file,defaults:defaults) }
        let tabs = read()
        let first = tabs.selected, session = UUID()
        let emptyTitle = tabs.items[0].title
        tabs.rename(first,destination:Destination(user:"demo"))
        precondition(tabs.items[0].title == emptyTitle)
        tabs.rename(first,destination:Destination(host:"demo.invalid"))
        precondition(tabs.items[0].title == "demo.invalid")
        tabs.rename(first,destination:address)
        precondition(tabs.items[0].title == "demo@test.invalid" && tabs.record(first) == nil)
        precondition(!FileManager.default.fileExists(atPath:file.path))
        precondition(Destination(host:"::1",user:"demo",port:"2222").tabTitle == "demo@[::1]:2222")
        precondition(Destination(transport:.telnet,host:"local",user:"unused",port:"23").tabTitle == "local")
        precondition(Destination(host:"demo.invalid",user:"demo",label:"Lab").tabTitle == "demo@Lab")
        tabs.rename(first,destination:Destination())
        precondition(tabs.items[0].title == emptyTitle)
        print("Draft tab titles, reset, aliases, IPv6 and non-persistence passed")
        func ready(_ id:UUID,_ session:UUID) {
            tabs.update(id,state:.ready,destination:address,hostID:server.id)
            tabs.recordUse(id,session:session,hostID:server.id,destination:address,in:library)
            tabs.remember(id,destination:address,hostID:server.id,theme:"",boardID:nil,remoteSession:nil)
        }
        tabs.update(first,state:.connecting,destination:address,hostID:server.id)
        precondition(tabs.connectionTab(for:server) == nil)
        precondition(tabs.connectionTab(for:server,includePending:true)?.id == first)
        precondition(tabs.connectionTab(for:Host(address:address),includePending:true) == nil)
        var changed = server
        changed.address.user = "other"
        precondition(tabs.connectionTab(for:changed,includePending:true) == nil)
        precondition(tabs.record(first) == nil && library.hosts[0].history.isEmpty)
        tabs.update(first,state:.inactive,destination:address,hostID:server.id)
        precondition(tabs.connectionTab(for:server,includePending:true) == nil)
        ready(first,session)
        do {
            let extra = Tabs(storage:file,defaults:defaults,persistent:false)
            precondition(extra.record(extra.selected) == nil)
            extra.remember(extra.selected,destination:address,hostID:server.id,theme:"",boardID:nil,remoteSession:nil)
            extra.open()
            extra.persist()
            precondition(read().selected == first && read().items.count == 1)
            print("Additional windows neither inherit nor overwrite primary tabs")
            let url = directory.appendingPathComponent("layouts.json")
            let store = WorkspaceStore(url:url)
            let single = tabs.layout(named:"  Lab  ")!
            store.save(single)
            precondition(WorkspaceStore(url:url).items == [single] && single.name == "Lab")
            let continuation=Tabs(storage:directory.appendingPathComponent("continuation.json"),defaults:defaults)
            var peer=server
            peer.address.tmux="notes"
            peer.address.mode = .ssh
            let target=SavedWorkspace(name:"Lab",hosts:[peer.id],selection:0,panes:[])
            try continuation.restore(target,hosts:[peer],unmounted:true,handoff:"notes")
            precondition(continuation.record(continuation.selected)?.remoteSession=="notes")
            do { try continuation.restore(target,hosts:[peer],unmounted:false,handoff:"other");preconditionFailure() }
            catch Tabs.OpenError.unavailable {}
            let original=continuation.selected
            try continuation.restore(target,hosts:[peer],unmounted:false,handoff:"notes")
            precondition(continuation.selected==original && continuation.items.count==1)
            peer.address.tmux=nil
            peer.address.disableAutomaticTmux=false
            peer.address.initialCommand=nil
            let generatedSession=peer.address.sshSession(restoring:nil)!
            try continuation.restore(target,hosts:[peer],unmounted:false,handoff:generatedSession)
            precondition(continuation.selected != original && continuation.items.count==2)
            precondition(continuation.record(continuation.selected)?.remoteSession==generatedSession)
            peer.address.hops=[JumpHost(host:"jump.invalid",user:"test")]
            do {try continuation.restore(target,hosts:[peer],unmounted:false,handoff:generatedSession);preconditionFailure()}
            catch Tabs.OpenError.unavailable {}
            precondition(continuation.items.count==2)
            print("Handoff reuses the exact session, separates generated sessions and rejects jumps")
            let triple=SavedWorkspace(name:"Three",hosts:[server.id,server.id,server.id],
                                      selection:1,panes:[2,0],share:0.62)
            let restoredTriple=Tabs(persistent:false)
            try restoredTriple.restore(triple,hosts:[server],unmounted:true)
            precondition(restoredTriple.pair==nil && restoredTriple.pairedTabs?.share==0.62)
            let snapshot=restoredTriple.layout(named:"Three")!
            restoredTriple.selected=restoredTriple.items[0].id
            restoredTriple.changeAxis()
            let stacked=restoredTriple.layout(named:"Stack")!
            precondition(stacked.stacked==true && stacked.share==0.62)
            let again=Tabs(persistent:false)
            try again.restore(stacked,hosts:[server],unmounted:true)
            precondition(again.pair?.vertical==true && again.pair?.leftWidth(in:502)==290)
            again.place(again.selected,replacing:again.pair!.left)
            precondition(again.pair?.vertical==true && again.pair?.share==0.62)
            let moved=again.selected
            for axis in [false,true] {
                for first in [true,false] {
                    again.movePane(moved,stacked:axis,first:first)
                    precondition(again.pair?.vertical==axis && again.selected==moved)
                    precondition((again.pair?.left==moved)==first && again.pair?.share==0.62)
                }
            }
            var draftStack=WorkspaceDraft(stacked)
            draftStack.place(draftStack.pair!.left,onRight:true)
            precondition(draftStack.layout?.stacked==true)
            draftStack.setStacked(false)
            precondition(draftStack.layout?.stacked==nil)
            precondition(snapshot.selection==1 && snapshot.panes==[2,0] && snapshot.share==0.62)
            var edit=WorkspaceDraft(snapshot)
            edit.slots.swapAt(1,2)
            precondition(edit.layout?.selection==2 && edit.layout?.panes==[1,0])
            edit.place(edit.slots[0].id,onRight:false)
            precondition(edit.layout?.panes==[0,1] && edit.layout?.share==0.62)
            edit.place(edit.focus,onRight:true)
            precondition(edit.layout?.panes==[0,2])
            edit.remove(edit.slots[1].id)
            precondition(edit.layout?.panes==[0,1] && edit.layout?.selection==1)
            edit.setSplit(false)
            precondition(edit.layout?.panes==[] && edit.layout?.share==nil)
            edit.setSplit(true)
            edit.resize(0.65)
            precondition(edit.layout?.panes==[1,0] && edit.layout?.share==0.65)
            let double = SavedWorkspace(name:"Pair",hosts:[server.id,server.id],selection:1,panes:[1,0])
            store.save(double)
            var draft=WorkspaceDraft(double)
            precondition(draft.layout==double)
            draft.name="lab"
            precondition(!store.canEdit(draft.layout!))
            draft.name="Test"
            draft.slots.swapAt(0,1)
            precondition(draft.layout?.selection==0 && draft.layout?.panes==[0,1])
            draft.select(draft.slots[1].id)
            precondition(draft.layout?.selection==1 && draft.layout?.panes==[0,1])
            draft.remove(draft.focus)
            precondition(draft.layout?.panes==[] && draft.layout?.selection==0)
            store.update(draft)
            precondition(WorkspaceStore(url:url).items.last==draft.layout && draft.layout?.id==double.id)
            draft.name="Stale"
            store.update(draft)
            precondition(store.failed && store.items.last?.name=="Test")
            store.failed=false
            print("Workspace edits preserve shortcut IDs and reject stale changes")
            let isolated = Tabs(storage:directory.appendingPathComponent("pair.json"),defaults:defaults)
            var withCommand = server
            withCommand.address.initialCommand = "echo login"
            try isolated.restore(double,hosts:[withCommand],unmounted:true)
            precondition(isolated.record(isolated.selected)?.destination.initialCommand == nil)
            try isolated.restore(double,hosts:[withCommand],unmounted:false)
            let ids = isolated.items.map(\.id)
            precondition(ids.count == 2 && Set(ids).count == 2 && isolated.selected == ids[1])
            precondition(isolated.pair == Tabs.Pair(left:ids[1],right:ids[0]))
            precondition(isolated.layout(named:"Pair")?.hosts == double.hosts)
            let panes=isolated.pair!
            precondition(panes.adjusted(in:1002,step:0.05)==0.55 && panes.adjusted(in:642,step:-0.05)==0.5)
            isolated.moveAdjacent(ids[1],backwards:true)
            precondition(isolated.items.map(\.id)==ids.reversed() && isolated.pair==panes)
            isolated.moveAdjacent(ids[1],backwards:true)
            isolated.moveAdjacent(ids[0],backwards:true)
            precondition(isolated.items.map(\.id)==ids.reversed())
            isolated.moveAdjacent(ids[1],backwards:false)
            precondition(isolated.items.map(\.id)==ids)
            isolated.resize(panes,share:0.65)
            let resized=isolated.layout(named:"Wide")!
            precondition(resized.share==0.65 && isolated.pair?.leftWidth(in:1002)==650)
            precondition(isolated.pair?.leftWidth(in:702)==380 && isolated.pair?.leftWidth(in:642)==320)
            precondition(isolated.pair?.leftWidth(in:1002,translation:-700)==320)
            isolated.resize(panes,share:0.25)
            precondition(isolated.pair?.share==0.65)
            isolated.place(ids[0],replacing:ids[1])
            precondition(isolated.pair?.share==0.65)
            let encoded=try JSONEncoder().encode(resized)
            let decoded=try JSONDecoder().decode(SavedWorkspace.self,from:encoded)
            try isolated.restore(decoded,hosts:[server],unmounted:false)
            precondition(isolated.pair?.share==0.65)
            for value in [Double.nan,-1,0,1,2] {
                var bad=resized
                bad.share=value
                precondition(!bad.valid)
            }
            print("Split sizing, minimum pane width, stale gestures and workspace round trip passed")
            try isolated.restore(double,hosts:[server],unmounted:false)
            precondition(isolated.items.map(\.id) == ids)
            do { try isolated.restore(double,hosts:[],unmounted:false); preconditionFailure() }
            catch Tabs.OpenError.unavailable {}
            for _ in 0..<4 { isolated.open() }
            let before = isolated.items.map(\.id)
            do { try isolated.restore(double,hosts:[changed],unmounted:false); preconditionFailure() }
            catch Tabs.OpenError.full {}
            precondition(isolated.items.map(\.id) == before)
            precondition(!SavedWorkspace(name:"Bad",hosts:[server.id],selection:0,panes:[0,1]).valid)
            try Data("bad".utf8).write(to:url)
            store.remove(single.id)
            let bytes = try Data(contentsOf:url)
            precondition(store.failed && bytes == Data("bad".utf8))
            print("Named layouts, repeated hosts, missing profiles, capacity and corrupt storage passed")
        }
        tabs.open(host:server)
        let attempt = tabs.selected
        tabs.update(attempt,state:.connecting,destination:address,hostID:server.id)
        precondition(tabs.connectionTab(for:server,includePending:true)?.id == first)
        precondition(read().items.count == 1)
        tabs.remove(attempt)
        print("Pending connection reuse, profile isolation and ready priority passed")
        precondition(tabs.connectionTab(for:server)?.id == first)
        var other = Host(address:address)
        other.address.label = "Other profile"
        other.address.identityID = UUID()
        precondition(tabs.connectionTab(for:other) == nil)
        var edited = server
        edited.address.port = "2222"
        precondition(tabs.connectionTab(for:edited) == nil)
        edited = server
        edited.address.label = "Renamed"
        edited.address.host = "TEST.INVALID"
        edited.address.keepalive = 15
        precondition(tabs.connectionTab(for:edited)?.id == first)
        for change: (inout Destination) -> Void in [
            { $0.identityID = UUID() }, { $0.pin = "replacement" },
            { $0.policy = 1 }, { $0.user = "another" }
        ] {
            edited = server
            change(&edited.address)
            precondition(tabs.connectionTab(for:edited) == nil)
        }
        edited = server
        edited.address.identityID = UUID()
        edited.address.initialCommand = "echo changed"
        edited.theme = "custom"
        edited.boardID = UUID()
        let liveDraft = edited.editorDraft(destination:address,theme:"",boardID:nil,live:true)
        precondition(liveDraft.address.identityID == edited.address.identityID && liveDraft.address.initialCommand == "echo changed")
        precondition(liveDraft.theme == edited.theme && liveDraft.boardID == edited.boardID)
        let formDraft = edited.editorDraft(destination:address,theme:"",boardID:nil,live:false)
        precondition(formDraft.id == server.id && formDraft.address.identityID == nil && formDraft.address.initialCommand == address.initialCommand)
        precondition(formDraft.theme.isEmpty && formDraft.boardID == nil)
        var routed = address
        routed.hops = [JumpHost(host:"jump.invalid",user:"demo",pin:"original")]
        var comparison = routed
        comparison.hops[0].id = UUID()
        precondition(routed.sameConnection(comparison))
        for change: (inout JumpHost) -> Void in [
            { $0.identityID = UUID() }, { $0.pin = "replacement" }, { $0.policy = 1 }
        ] {
            comparison = routed
            change(&comparison.hops[0])
            precondition(!routed.sameConnection(comparison))
        }
        print("Saved server edits, jump credentials and connection matching passed")
        tabs.update(first,state:.waitingForNetwork,destination:address,hostID:server.id)
        precondition(tabs.items[0].state.hasSession && !tabs.items[0].online)
        precondition(tabs.connectionTab(for:server) == nil)
        precondition(tabs.connectionTab(for:server,includePending:true)?.id == first)
        precondition(!read().items[0].state.hasSession)
        tabs.update(first,state:.inactive,destination:address,hostID:server.id)
        precondition(!tabs.items[0].state.hasSession)
        precondition(tabs.connectionTab(for:server,includePending:true) == nil)
        print("Waiting connections remain open and restored tabs start inactive")
        precondition(tabs.connectionTab(for:server) == nil)
        ready(first,session)
        precondition(library.hosts[0].history.count == 1)
        ready(first,UUID())
        precondition(library.hosts[0].history.count == 2)
        let keyboard = UUID()
        tabs.updateAppearance(first,theme:"sepia",boardID:keyboard)
        let styled = read().record(first)
        precondition(styled?.theme == "sepia" && styled?.boardID == keyboard)
        precondition(styled?.hostID == server.id && styled?.destination.host == address.host)
        precondition(styled?.destination.initialCommand == nil)
        tabs.open()
        let transient = tabs.selected
        tabs.updateAppearance(transient,theme:"temporary",boardID:keyboard)
        precondition(read().items.count == 1 && tabs.record(transient) == nil)
        tabs.remove(transient)
        tabs.updateAppearance(first,theme:"",boardID:nil)
        let cleared = read().record(first)
        precondition(cleared?.theme == "" && cleared?.boardID == nil)
        precondition(library.hosts[0].boardID == nil && library.hosts[0].history.count == 2)
        print("Per-tab appearance restoration, default reset and draft exclusion passed")
        let bytes = try Data(contentsOf:file)
        precondition(!String(decoding:bytes,as:UTF8.self).contains("test-marker"))
        for _ in 1..<6 {
            tabs.open(host:server)
            ready(tabs.selected,UUID())
        }
        let last = tabs.selected
        precondition(tabs.connectionTab(for:server)?.id == last)
        tabs.open()
        precondition(tabs.items.count == 6 && tabs.selected == last)
        let restored = read()
        precondition(restored.items.count == 6 && restored.selected == last)
        precondition(restored.items.allSatisfy { !$0.online && $0.startingHost == nil })
        precondition(restored.record(first)?.destination.initialCommand == nil)
        precondition(restored.connectionTab(for:server) == nil)
        let single = Tabs(persistent:false)
        let original = single.selected
        single.toggleSplit()
        let splitDraft = single.selected
        precondition(single.items.count == 2 && single.pair == Tabs.Pair(left:original,right:splitDraft))
        single.showAsTab(original)
        precondition(single.selected == original && single.pair == nil)
        single.splitRight(splitDraft)
        precondition(single.selected == splitDraft && single.pair == Tabs.Pair(left:original,right:splitDraft))
        single.remove(splitDraft)
        single.open()
        single.splitRight(single.selected,beside:original)
        precondition(single.pair == Tabs.Pair(left:original,right:single.selected))
        let split = read()
        let separate = Tabs(persistent:false)
        separate.toggleSplit()
        let originalPair = separate.pair!
        separate.resize(originalPair,share:0.6)
        separate.open()
        let extra = separate.selected
        precondition(separate.pair == nil && separate.pairedTabs?.share == 0.6)
        separate.selected = originalPair.left
        precondition(separate.pair?.right == originalPair.right && separate.pair?.share == 0.6)
        separate.selected = extra
        separate.remove(originalPair.right)
        precondition(separate.pairedTabs == nil && separate.selected == extra)
        split.toggleSplit()
        precondition(split.pair == Tabs.Pair(left:last,right:first))
        let order = split.items.map(\.id)
        split.showAsTab(first)
        precondition(split.selected == first && read().pair == nil)
        split.selected = last
        split.splitRight(first)
        precondition(split.items.map(\.id) == order && split.selected == first)
        precondition(read().pair == Tabs.Pair(left:last,right:first))
        split.selected = last
        let panes = split.pair
        split.moveTab(first,to:last)
        precondition(split.items.last?.id == first && split.selected == last && split.pair == panes)
        precondition(read().items.map(\.id) == Array(order.dropFirst()) + [first])
        split.moveTab(first,to:order[1])
        precondition(split.items.map(\.id) == order && read().pair == panes)
        for (height,preferred,expected) in [(188,14,11),(240,14,14),(190,16,16),(96,14,10),(0,14,14)] {
            let result = WorkspaceLayout.terminalSize(preferred,height:CGFloat(height)) { ceil(CGFloat($0)*1.35) }
            precondition(result == expected)
        }
        for (width, regular, wide) in [(951.0,true,true),(466,false,false),(382,false,false),
                                       (951,true,true),(744,true,true),(844,false,false),
                                       (641,true,false),(642,true,true),(1024,true,true)] {
            let layout = WorkspaceLayout(width:width,regular:regular)
            precondition(layout.wide == wide)
            precondition(layout.visiblePair(split.pair) == (wide ? panes : nil))
            precondition(wide ? width - layout.sidebarWidth >= 400 : layout.sidebarWidth == 0)
        }
        precondition(split.pair == panes && split.selected == last)
        split.place(last,replacing:first)
        precondition(split.selected == last && split.pair == Tabs.Pair(left:first,right:last))
        precondition(read().pair == split.pair)
        let middle = split.items[2].id
        split.place(middle,replacing:first)
        precondition(split.pair == Tabs.Pair(left:middle,right:last) && split.selected == middle)
        let savedPair = split.pair
        split.selected = first
        precondition(split.pair == nil && split.pairedTabs == savedPair)
        let dormant=read()
        precondition(dormant.selected==first && dormant.pair==nil && dormant.pairedTabs==savedPair)
        dormant.selected=last
        precondition(dormant.pair==savedPair)
        split.selected = last
        precondition(split.pair == savedPair)
        split.selected = middle
        split.remove(middle)
        precondition(split.selected == last && split.pair == nil && read().pair == nil)
        precondition(!Tabs.Pair(left:last,right:last).valid(in:[last],selection:last))
        precondition(!Tabs.Pair(left:first,right:last).valid(in:[last],selection:last))
        tabs.persist()
        print("Split, swap, replace, restore, missing panes and close passed")
        tabs.remove(last)
        ready(last,UUID())
        precondition(tabs.record(last) == nil && read().items.count == 5)
        precondition(library.hosts[0].history.count == 7)
        tabs.remove(first)
        precondition(read().selected == tabs.selected && read().record(first) == nil)
        let origin = tabs.items[1].id
        tabs.selected = origin
        tabs.open()
        let draft = tabs.selected
        tabs.open(host:server)
        let shortcut = tabs.selected
        precondition(tabs.items.first(where:{ $0.id == draft })?.startingHost == nil)
        precondition(tabs.items.last?.startingHost?.id == server.id)
        print("Saved shortcut opens with a host and Quick Connect stays blank")
        let duringDraft = read()
        precondition(duringDraft.items.count == 4 && duringDraft.selected == origin)
        precondition(duringDraft.record(draft) == nil && duringDraft.record(shortcut) == nil)
        tabs.remove(shortcut)
        precondition(tabs.selected == draft && read().selected == origin)
        tabs.remove(draft)
        precondition(tabs.selected == origin)
        tabs.open()
        let nextDraft = tabs.selected
        tabs.open()
        tabs.remove(nextDraft)
        tabs.remove(tabs.selected)
        precondition(tabs.selected == origin && tabs.items.count == 4)
        defaults.set(false,forKey:"session.restore")
        tabs.persist()
        precondition(!FileManager.default.fileExists(atPath:file.path))
        precondition(read().items.count == 1 && tabs.items.count == 4)
        defaults.set(true,forKey:"session.restore")
        tabs.persist()
        precondition(read().items.count == 4)
        while tabs.items.count > 1 { tabs.remove(tabs.selected) }
        let only = tabs.selected
        tabs.clearLastTab(only)
        precondition(tabs.selected != only && tabs.record(only) == nil && tabs.items.count == 1)
        precondition(!FileManager.default.fileExists(atPath:file.path))
        let good = restored.record(first)!
        let second = restored.record(last)!
        func json(_ record:Tabs.Record) throws -> Any {
            try JSONSerialization.jsonObject(with:JSONEncoder().encode(record))
        }
        var invalid = Tabs.Record(id:UUID(),destination:address,hostID:nil,theme:"",boardID:nil,remoteSession:nil)
        let command = try json(invalid)
        invalid = Tabs.Record(id:UUID(),destination:Destination(host:"bad",user:"demo",port:"0"),hostID:nil,theme:"",boardID:nil,remoteSession:nil)
        let mixed: [Any] = try [NSNull(),json(good),command,["unknown":1],json(invalid),json(second)]
        func checkRestoration(_ slots:[Any], selected:String, expected:[UUID], active:UUID?) throws {
            let data = try JSONSerialization.data(withJSONObject:["records":slots,"selected":selected])
            try data.write(to:file)
            let result = read()
            precondition(result.items.compactMap { result.record($0.id)?.id } == expected)
            if let active { precondition(result.selected == active) }
            else { precondition(result.items.count == 1 && result.record(result.selected) == nil) }
            precondition(result.items.allSatisfy { $0.startingHost == nil && !$0.state.hasSession })
            let untouched = try Data(contentsOf:file)
            precondition(untouched == data)
        }
        var managed = good
        managed.destination.usesTmux = true
        let generated = managed.destination.sshSession(restoring:nil)!
        managed.remoteSession = generated
        try checkRestoration([json(managed)],selected:first.uuidString,expected:[first],active:first)
        precondition(read().record(first)?.remoteSession == generated)
        for bad in ["", "work", "moth-short", generated + " ", generated + "\0"] {
            managed.remoteSession = bad
            try checkRestoration([json(managed),json(second)],selected:first.uuidString,expected:[last],active:last)
        }
        managed.destination.tmux = "work"
        managed.remoteSession = "other"
        try checkRestoration([json(managed)],selected:first.uuidString,expected:[],active:nil)
        managed.remoteSession = "work"
        try checkRestoration([json(managed)],selected:first.uuidString,expected:[first],active:first)
        managed.destination.usesTmux = false
        try checkRestoration([json(managed)],selected:first.uuidString,expected:[],active:nil)
        print("Restored session names match the selected mode and named session")
        try checkRestoration(mixed,selected:last.uuidString,expected:[first,last],active:last)
        try checkRestoration(mixed,selected:"bad",expected:[first,last],active:first)
        try checkRestoration([json(good),json(second),json(good)],selected:first.uuidString,expected:[last],active:last)
        let damagedID = ["id":first.uuidString,"destination":"broken"]
        try checkRestoration([damagedID,json(good),json(second)],selected:first.uuidString,expected:[last],active:last)
        try checkRestoration([json(good),json(second),damagedID],selected:first.uuidString,expected:[last],active:last)
        for edit: (inout Destination) -> Void in [
            { $0.policy = -1 }, { $0.policy = 3 }, { $0.pin = "prefix\0suffix" },
            { $0.host = "bad\u{1b}host" }, { $0.user = "bad\u{7f}user" },
            { $0.hops = [JumpHost(host:"relay.invalid",user:"ops",policy:99)] }
        ] {
            var malformed = good
            edit(&malformed.destination)
            try checkRestoration([json(malformed),json(second)],selected:first.uuidString,expected:[last],active:last)
        }
        print("Malformed duplicate IDs, invalid route policies and control characters excluded from restoration")
        try checkRestoration([command,NSNull()],selected:"bad",expected:[],active:nil)
        try checkRestoration(mixed + [NSNull()],selected:last.uuidString,expected:[],active:nil)
        print("Partial restore, selection fallback, conflicting IDs and archive bounds passed")
        // A misplaced directory or symlink must survive both saving and clearing.
        let target = directory.appendingPathComponent("other.json")
        let targetData = try JSONSerialization.data(withJSONObject:["records":[json(good)],"selected":first.uuidString])
        try targetData.write(to:target)
        let link = directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:target)
        let nested = directory.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at:nested,withIntermediateDirectories:false)
        let sentinel = nested.appendingPathComponent("keep")
        try targetData.write(to:sentinel)
        for path in [link,nested] {
            let isolated = Tabs(storage:path,defaults:defaults)
            precondition(isolated.record(first) == nil)
            isolated.persist()
            precondition(isolated.saveError)
            isolated.saveError = false
            isolated.remember(isolated.selected,destination:address,hostID:nil,theme:"",boardID:nil,remoteSession:nil)
            precondition(isolated.saveError)
            precondition((try? Data(contentsOf:target)) == targetData && (try? Data(contentsOf:sentinel)) == targetData)
            precondition((try? FileManager.default.destinationOfSymbolicLink(atPath:link.path)) == target.path)
        }
        let archive = LocalArchive.history
        let archiveBytes = Data(repeating:65,count:archive.limit)
        try archive.write(archiveBytes,to:file,options:.atomic)
        precondition((try? archive.read(file)) == archiveBytes)
        do {
            try archive.write(archiveBytes + Data([66]),to:file,options:.atomic)
            preconditionFailure("Oversized history replaced an existing archive")
        } catch CocoaError.fileWriteUnknown {}
        precondition((try? archive.read(file)) == archiveBytes)
        try (archiveBytes + Data([66])).write(to:file)
        do {
            _ = try archive.read(file)
            preconditionFailure("Oversized history loaded")
        } catch CocoaError.fileReadTooLarge {}
        try LocalArchive.clear(file)
        try LocalArchive.clear(file)
        print("Non-regular archives preserved, history bounds and repeated clearing passed")
        print("Tab history, resume, capacity, command exclusion, closure and restore settings passed")
    }
}
