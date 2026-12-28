import Foundation

@main enum TabTests {
    static func main() throws {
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
        func record(_ cols:UInt32,_ rows:UInt32) -> Bool { grids.append([cols,rows]); return true }
        for n in 1...200 { resize.request(40+n,24) }
        resize.request(0,0)
        resize.request(-1,Int.max)
        resize.request(Int.max,8)
        resize.flush(record)
        resize.flush(record)
        precondition(grids == [[240,24]])
        resize.request(64,12)
        resize.flush { _,_ in false }
        resize.flush(record)
        resize.request(64,12)
        resize.flush(record)
        precondition(grids == [[240,24],[64,12]])
        resize.request(120,14)
        resize.flush { _,_ in false }
        resize.request(64,12)
        resize.flush(record)
        precondition(grids.count == 2)
        resize.request(72,18)
        resize = TerminalResize()
        resize.flush(record)
        resize.request(64,12)
        resize.flush(record)
        precondition(grids.count == 3 && grids.last == [64,12])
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
