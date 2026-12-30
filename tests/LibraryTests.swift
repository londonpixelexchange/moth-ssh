import Foundation

@main enum LibraryTests {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:directory) }
        let folderFile = directory.appendingPathComponent("folder-tests.json")
        let one = Host(address:Destination(host:"one.invalid",user:"u"),group:"Lab")
        let two = Host(address:Destination(host:"two.invalid",user:"u"),group:"Lab")
        let plain = Host(address:Destination(host:"other.invalid",user:"u"))
        try JSONEncoder().encode([one,two,plain]).write(to:folderFile)
        let olderHosts = try JSONDecoder().decode([Host].self,from:Data(contentsOf:folderFile))
        precondition(olderHosts.allSatisfy { $0.limitFingerprinting ?? true })
        var custom = one
        custom.limitFingerprinting = false
        let restored = try JSONDecoder().decode(Host.self,from:JSONEncoder().encode(custom))
        precondition(restored.limitFingerprinting == false)
        let folders = Library(storage:folderFile)
        precondition(folders.saveFolder("  Home  ") == "Home")
        precondition(folders.saveFolder("home") == nil && folders.saveFolder(" ") == nil)
        precondition(folders.saveFolder("Lab",replacing:"Home") == nil)
        let reopened = Library(storage:folderFile)
        precondition(reopened.saveFolder("Office",replacing:"Home") == "Office")
        precondition(!reopened.toggleFolder("Office"))
        precondition(reopened.toggleFolder("Lab"))
        precondition(Library(storage:folderFile).foldedFolders == ["Lab"])
        precondition(reopened.saveFolder("Work",replacing:"Lab") == "Work")
        precondition(reopened.saveFolder("Other",replacing:"Lab") == nil)
        precondition(reopened.saveFolder("Other",replacing:"") == nil)
        var firstMember = one, secondMember = two
        firstMember.group = "Work"
        secondMember.group = "Work"
        let renamed = Library(storage:folderFile)
        precondition(renamed.foldedFolders == ["Work"])
        precondition(renamed.toggleFolder("Work") && renamed.foldedFolders.isEmpty)
        precondition(renamed.toggleFolder("Work"))
        precondition(renamed.hosts == [firstMember,secondMember,plain])
        precondition(!renamed.deleteEmptyFolder("Work"))
        precondition(renamed.moveToFolder(one.id,name:"Office") == "Office")
        precondition(renamed.moveToFolder(two.id,name:"Office") == "Office")
        let emptied = Library(storage:folderFile)
        precondition(emptied.foldedFolders.isEmpty)
        precondition(emptied.groups.contains("Work") && emptied.deleteEmptyFolder("Work"))
        precondition(!Library(storage:folderFile).groups.contains("Work"))
        print("Folder creation, migration, rename, membership and empty deletion passed")
        let symbols = ["cloud.rain.circle.fill","cloud.rain.fill","icloud.fill","server.rack","wifi.router.fill"]
        func searchSymbols(_ query:String) -> [String] {
            SymbolSearch(query).results(in:symbols) { symbols.contains($0) || $0 == "new.symbol" }
        }
        precondition(searchSymbols(" \n") == symbols)
        precondition(searchSymbols(" Cloud  RAIN fill ") == ["cloud.rain.fill","cloud.rain.circle.fill"])
        precondition(searchSymbols("fill\tcircle cloud") == ["cloud.rain.circle.fill"])
        precondition(searchSymbols("wifi.router") == ["wifi.router.fill"])
        precondition(searchSymbols("server rack") == ["server.rack"])
        precondition(searchSymbols("new symbol").isEmpty && searchSymbols("missing").isEmpty)
        print("Symbol search ranking, spacing, multiword queries and catalogue boundaries passed")
        var secrets = JumpSecrets()
        let gateway = JumpHost(host:"jump.invalid",user:"demo")
        var keyed = JumpHost(host:"other.invalid",user:"ops",identityID:UUID())
        secrets[gateway] = "fixture-password"
        secrets[keyed] = "fixture-passphrase"
        for change: (inout JumpHost) -> Void in [
            { $0.host = "replacement.invalid" }, { $0.port = "2222" }, { $0.user = "other" },
            { $0.id = UUID() }, { $0.identityID = UUID() }
        ] {
            var edited = gateway
            change(&edited)
            precondition(secrets[edited].isEmpty)
        }
        var approvedGateway = gateway
        approvedGateway.pin = "approvedGateway"
        precondition(secrets[approvedGateway].isEmpty)
        let route = Destination(host:"final.invalid",user:"demo",jumps:[gateway,keyed])
        let offer = HostKeyOffer(route:route.hops + [route.target],index:0,fingerprint:approvedGateway.pin,endpoint:"gateway")
        var editedRoute = route
        editedRoute.hops[0].policy = 1
        precondition(secrets.verify(offer,for:editedRoute) == nil && secrets[approvedGateway].isEmpty)
        precondition(secrets.verify(offer,for:route)?.hops.first == approvedGateway)
        precondition(secrets[gateway].isEmpty)
        var changedPin = approvedGateway
        changedPin.pin = "changed"
        precondition(secrets[changedPin].isEmpty && secrets[editedRoute.hops[0]].isEmpty)
        secrets.retainMatching([keyed,approvedGateway])
        precondition(secrets[approvedGateway] == "fixture-password" && secrets[keyed] == "fixture-passphrase")
        let oldKeyed = keyed
        keyed.identityID = nil
        precondition(secrets[keyed].isEmpty)
        secrets.retainMatching([keyed])
        precondition(secrets[oldKeyed].isEmpty && secrets[gateway].isEmpty)
        print("Jump credentials follow their own account through verification and reorder only")
        let routeDraft = Destination(host:"app.invalid",user:"demo",jumps:[JumpHost(host:"jump.invalid",user:"demo")])
        let proposal = HostKeyOffer(route:routeDraft.hops + [routeDraft.target],index:0,fingerprint:"jump-pin",endpoint:"gateway")
        let through = proposal.verified(routeDraft)!
        precondition(through.hops[0].pin == "jump-pin" && through.pin.isEmpty)
        precondition(proposal.verified(through) == nil)
        let targetOffer = HostKeyOffer(route:through.hops + [through.target],index:1,fingerprint:"target-pin",endpoint:"target")
        let pinned = targetOffer.verified(through)!
        precondition(pinned.pin == "target-pin" && pinned.hops == through.hops)
        for edit: (inout Destination) -> Void in [
            { $0.host = "changed.invalid" }, { $0.port = "2200" }, { $0.hops = [] },
            { $0.hops[0].pin = "another" }, { $0.identityID = UUID() }, { $0.user = "changed" }
        ] {
            var changed = through
            edit(&changed)
            precondition(targetOffer.verified(changed) == nil)
        }
        print("Host key prompt binding to route, hop and unpinned destination passed")
        var input = LoginInput()
        input.password = "login fixture"
        let bytes = Data("key fixture".utf8)
        input.replaceKey(with:bytes)
        precondition(input.password.isEmpty && input.key == bytes)
        input.password = "passphrase fixture"
        input.replaceKey()
        precondition(input.password.isEmpty && input.key == nil)
        input.password = "login fixture"
        input.replaceKey()
        precondition(input.password.isEmpty && input.key == nil)
        let account = Destination(host:"server.invalid",user:"caf\u{e9}",pin:"original")
        for edit:(inout Destination) -> Void in [
            { $0.host = "other.invalid" }, { $0.port = "2222" }, { $0.user = "other" },
            { $0.user = "cafe\u{301}" }, { $0.pin = "different" }, { $0.policy = 1 },
            { $0.identityID = UUID() }, { $0.mode = .mosh }
        ] {
            var changed = account
            edit(&changed)
            precondition(!account.sameConnection(changed))
            input.replaceKey(with:bytes)
            input.password = "fixture-passphrase"
            input.prepareForEdit(from:account,to:changed)
            precondition(input.password.isEmpty && input.key == nil)
        }
        var renamedAccount = account
        renamedAccount.label = "New label"
        input.password = "fixture-password"
        input.prepareForEdit(from:account,to:renamedAccount)
        precondition(input.password == "fixture-password")
        print("Quick Connect password and one-time key reset checks passed")
        let fixture = directory.appendingPathComponent("input")
        let header = Data("-----BEGIN OPENSSH PRIVATE KEY-----\n".utf8)
        for (mode,limit) in [(KeyFileInput.stored,65535),(.temporary,131072)] {
            precondition((try? mode.read(directory)) == nil)
            for invalid in [Data(),header + Data([0]),header + Data(repeating:65,count:limit + 1 - header.count)] {
                try invalid.write(to:fixture)
                precondition((try? mode.read(fixture)) == nil)
            }
            let full = header + Data(repeating:65,count:limit - header.count)
            try full.write(to:fixture)
            precondition((try? mode.read(fixture)) == full)
            let loaded = try await mode.load(fixture)
            precondition(loaded == full)
            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await mode.load(fixture)
            }
            do {
                _ = try await cancelled.value
                preconditionFailure("Cancelled key read delivered data")
            } catch is CancellationError {}
        }
        try bytes.write(to:fixture)
        precondition((try? KeyFileInput.temporary.read(fixture)) == nil)
        print("Stored and temporary key file size and format checks passed")
        func fragmented(_ text:String, limit:Int, fail:Bool = false) throws -> Data {
            var input = text.utf8.makeIterator()
            return try ImportFile.collect(limit:limit) { buffer in
                guard let byte = input.next() else {
                    if fail { throw CocoaError(.fileReadUnknown) }
                    return 0
                }
                buffer[0] = byte
                return 1
            }
        }
        let configText = "Host demo\n  Port 2222\n"
        let parsed = try SSHConfig.parse(fragmented(configText,limit:configText.utf8.count))
        precondition(parsed.entries.first?.port == "2222")
        let routerText = "Name,IP\nLab,192.0.2.10"
        let endpoints = try DiscoveryEndpoint.routerCSV(fragmented(routerText,limit:64))
        precondition(endpoints.first?.host == "192.0.2.10")
        precondition((try? fragmented(routerText,limit:64,fail:true)) == nil)
        precondition((try? DiscoveryEndpoint.routerCSV(Data((routerText + "\0").utf8))) == nil)
        do {
            _ = try fragmented(configText,limit:configText.utf8.count - 1)
            preconditionFailure("Accepted an oversized file")
        } catch CocoaError.fileReadTooLarge {}
        print("Fragmented config and router imports, late errors and overflow passed")
        let storage = directory.appendingPathComponent("hosts.json")
        var legacy = try JSONDecoder().decode(Destination.self,from:Data(#"{"host":"server","user":"me","port":"22","pin":"fingerprint","policy":0,"label":""}"#.utf8))
        precondition(legacy.mode == .ssh && legacy.interval == 30 && legacy.autoReconnect && legacy.routeValid)
        precondition(!Destination().usesTmux && !legacy.usesTmux)
        precondition(legacy.sshSession(restoring:nil) == nil)
        precondition(legacy.sshSession(restoring:"moth-old") == nil)
        legacy.usesTmux = true
        let saved = try JSONDecoder().decode(Destination.self,from:JSONEncoder().encode(legacy))
        precondition(saved.automaticTmux)
        precondition(legacy.automaticTmux)
        let firstSession = legacy.sshSession(restoring:nil)!
        precondition(legacy.sshSession(restoring:nil) != firstSession)
        precondition(legacy.sshSession(restoring:firstSession) == firstSession)
        legacy.usesTmux = false
        precondition(legacy.sshSession(restoring:firstSession) == nil)
        legacy.usesTmux = true
        legacy.initialCommand = "date"
        precondition(!legacy.automaticTmux)
        for field: WritableKeyPath<Destination,String> in [\.host, \.port, \.user] {
            for name in [nil, "work"] as [String?] {
                var edit = legacy
                let identity = UUID()
                edit.identityID = identity
                edit.label = "Saved server"
                edit.initialCommand = nil
                edit.tmux = name
                edit.changeQuickTarget(field, to:edit[keyPath:field], inherited:true)
                precondition(edit.usesTmux && edit.identityID == identity)
                edit.initialCommand = "date"
                edit.changeQuickTarget(field, to:field == \.port ? "2222" : "other", inherited:true)
                precondition(edit.identityID == nil && edit.label.isEmpty)
                precondition(edit.initialCommand == nil && !edit.usesTmux && edit.resumeCommand == nil)
                precondition(edit.sshSession(restoring:"previous") == nil)
                var auto = legacy
                auto.initialCommand = nil
                auto.changeQuickTarget(field, to:"", inherited:true)
                precondition(!auto.usesTmux)
            }
        }
        let draftID = UUID()
        var blank = Destination(identityID:draftID)
        blank.usesTmux = true
        blank.changeQuickTarget(\.host, to:"server", inherited:false)
        blank.changeQuickTarget(\.user, to:"user", inherited:false)
        blank.changeQuickTarget(\.user, to:"user2", inherited:false)
        precondition(blank.automaticTmux && blank.identityID == draftID)
        for mode in Transport.allCases where mode != .ssh {
            var changed = Destination(host:"original.invalid",user:"dev",label:"Original",identityID:draftID,initialCommand:"date")
            changed.mode = mode
            changed.detachInheritedLogin()
            precondition(changed.identityID == nil && changed.label.isEmpty && !changed.usesTmux && changed.initialCommand == nil)
            precondition(changed.host == "original.invalid" && changed.mode == mode)
        }
        print("Quick Connect clears inherited startup actions while preserving explicit draft settings")
        var single = legacy
        single.skipInitialCommand()
        precondition(!single.usesTmux && single.sshSession(restoring:nil) == nil && single.initialCommand == nil)
        for command in ["a\nb","echo x\r","\u{1b}","a\0b",String(repeating:"é",count:2049)] {
            single.initialCommand = command
            precondition(!single.initialCommandValid)
        }
        single.initialCommand = String(repeating:"é",count:2048)
        precondition(single.initialCommandValid)
        legacy.mode = .telnet
        legacy.mode = .ssh
        precondition(!legacy.usesTmux)
        legacy.user = "me"
        legacy.initialCommand = nil
        for name in ["","-bad","bad name","a;ls","a\n","a.b",String(repeating:"x",count:65)] {
            legacy.tmux = name
            precondition(!legacy.routeValid && legacy.resumeCommand == nil)
        }
        legacy.tmux = "work-2"
        precondition(legacy.resumeCommand == "exec tmux new-session -A -s work-2")
        legacy.identityID = UUID()
        legacy.initialCommand = "date"
        for mode in [Transport.mosh,.eternal,.ssh] {
            legacy.mode = mode
            precondition(legacy.resumeCommand == "exec tmux new-session -A -s work-2")
        }
        legacy.mode = .telnet
        precondition(legacy.resumeCommand == nil)
        precondition(legacy.routeValid && legacy.port == "23" && legacy.user.isEmpty && legacy.identityID == nil && legacy.initialCommand == nil && legacy.pin.isEmpty)
        legacy.mode = .eternal
        legacy.user = "me"
        precondition(legacy.routeValid && legacy.port == "22" && legacy.servicePort == "2022")
        legacy.servicePort = "65536"
        precondition(!legacy.routeValid)
        legacy.mode = .mosh
        legacy.hops = [JumpHost(host:"relay",user:"ops")]
        precondition(!legacy.routeValid)
        let partialURL = directory.appendingPathComponent("partial.json")
        let safe = Host(address:Destination(host:"safe.invalid",user:"demo"))
        let ambiguous = Host(address:Destination(host:"ambiguous.invalid",user:"demo"))
        let objects = try JSONSerialization.jsonObject(with:JSONEncoder().encode([safe,ambiguous])) as! [Any]
        for conflict in [objects[1], ["id":ambiguous.id.uuidString] as Any] {
            let original = try JSONSerialization.data(withJSONObject:[objects[1],NSNull(),objects[0],conflict])
            try original.write(to:partialURL)
            let partial = Library(storage:partialURL)
            precondition(partial.hosts.map(\.id) == [safe.id] && !partial.issue.isEmpty)
            partial.used(safe.id,for:safe.address)
            partial.delete(safe)
            precondition(!partial.save(ambiguous) && partial.hosts.map(\.id) == [safe.id])
            let unchanged = try Data(contentsOf:partialURL)
            precondition(original == unchanged)
        }
        try Data("invalid".utf8).write(to:partialURL)
        let broken = Library(storage:partialURL)
        precondition(!broken.issue.isEmpty && !broken.save(safe))
        try JSONEncoder().encode([safe]).write(to:partialURL)
        let intact = Library(storage:partialURL)
        let aliasURL = directory.appendingPathComponent("library-alias")
        try FileManager.default.createSymbolicLink(at:aliasURL,withDestinationURL:partialURL)
        let linkedLibrary = Library(storage:aliasURL)
        precondition(!linkedLibrary.loaded && linkedLibrary.hosts.isEmpty && !linkedLibrary.save(safe))
        let sparseURL = directory.appendingPathComponent("oversized-library")
        try Data().write(to:sparseURL)
        let sparseFile = try FileHandle(forWritingTo:sparseURL)
        let oversizedLength = UInt64(LocalArchive.library.limit + 1)
        try sparseFile.truncate(atOffset:oversizedLength)
        try sparseFile.close()
        let oversizedLibrary = Library(storage:sparseURL)
        precondition(!oversizedLibrary.loaded && !oversizedLibrary.issue.isEmpty && !oversizedLibrary.save(safe))
        let attrs = try FileManager.default.attributesOfItem(atPath:sparseURL.path)
        precondition((attrs[.size] as? NSNumber)?.uint64Value == oversizedLength)
        var collision = safe
        collision.address.label = "Other"
        precondition(!intact.importHosts([collision]))
        precondition(intact.hosts.count == 1 && intact.save(ambiguous))
        print("Partial libraries remain read-only, ambiguous identifiers excluded and duplicate imports blocked")
        let copies = Library(storage:directory.appendingPathComponent("duplicates.json"))
        var source = Host(address:Destination(host:"dev.invalid",user:"demo",port:"2222",pin:"fixture",label:"Studio",
            identityID:UUID(),initialCommand:"date",jumps:[gateway]),group:"Lab",favourite:true,lastUsed:Date(),
            connections:[Date()],theme:"system",badge:ServerBadge(type:"macOS"),boardID:UUID())
        precondition(copies.save(source))
        var collisionName = source
        collisionName.id = UUID()
        collisionName.address.label = "STUDIO (2)"
        precondition(copies.save(collisionName))
        let copy = copies.duplicateDraft(source.id)!
        precondition(copy.id != source.id && copy.name == "Studio (3)" && !copy.favourite && copy.history.isEmpty)
        precondition(copies.hosts == [source,collisionName])
        var expectedCopy = source
        expectedCopy.id = copy.id
        expectedCopy.address.label = copy.name
        expectedCopy.lastUsed = nil
        expectedCopy.connections = nil
        expectedCopy.favourite = false
        precondition(copy == expectedCopy)
        source.address.hops[0].port = "2222"
        precondition(source != copies.hosts[0])
        precondition(copies.save(source) && copies.duplicateDraft(source.id)?.address.hops == source.address.hops)
        copies.delete(source)
        precondition(copies.duplicateDraft(source.id) == nil)
        print("Server duplication uses fresh settings, unique names and independent history")
        let library = Library(storage:storage)
        let jump = JumpHost(host:"gateway",user:"ops")
        let keyID = UUID()
        let routed = Host(address:Destination(host:"service",user:"dev",identityID:keyID,jumps:[jump]))
        precondition(routed.address.routeValid && library.save(routed))
        var verified = routed.address
        verified.hops[0].pin = "verified"
        library.used(routed.id,for:verified)
        precondition(Library(storage:storage).hosts.first?.address.hops.first?.pin == "verified")
        precondition(Library(storage:storage).hosts.first?.address.identityID == keyID)
        verified.pin = "target"
        library.used(routed.id,for:verified)
        var staleDraft = routed
        staleDraft.address.label = "Edited while connecting"
        let merged = library.saveDraft(staleDraft,original:routed,existing:true)!
        precondition(merged.history.count == 2 && merged.address.pin == "target")
        precondition(merged.address.hops[0].pin == "verified" && merged.address.label == staleDraft.address.label)
        precondition(Library(storage:storage).hosts[0].history == merged.history)
        precondition(library.moveToFolder(routed.id,name:"  Lab \n") == "Lab")
        precondition(library.toggleFavourite(routed.id))
        let afterMenu = Library(storage:storage).hosts[0]
        precondition(afterMenu.group == "Lab" && afterMenu.favourite)
        precondition(afterMenu.history == merged.history && afterMenu.address.label == merged.address.label)
        precondition(afterMenu.address.pin == "target" && afterMenu.address.hops[0].pin == "verified")
        let concurrent = library.saveDraft(merged,original:merged,existing:true)!
        precondition(concurrent.group == "Lab" && concurrent.favourite)
        precondition(library.toggleFavourite(routed.id) && !library.hosts[0].favourite)
        precondition(library.moveToFolder(routed.id,name:" ") == "")
        library.clearHistory(merged.id)
        var cleared = merged
        cleared.address.hops[0].pin = ""
        let reset = library.saveDraft(cleared,original:merged,existing:true)!
        precondition(reset.history.isEmpty && reset.address.hops[0].pin.isEmpty)
        library.used(routed.id,for:verified)
        var redirected = routed
        redirected.address.host = "other.invalid"
        redirected.address.hops[0].port = "2222"
        let movedDraft = library.saveDraft(redirected,original:routed,existing:true)!
        precondition(movedDraft.history.isEmpty && movedDraft.address.pin.isEmpty && movedDraft.address.hops[0].pin.isEmpty)
        print("Server edits preserve concurrent history and verification only for matching endpoints")
        verified.hops.append(jump)
        precondition(!verified.routeValid)
        precondition(!movedDraft.represents(routed.address))
        precondition(library.saveDraft(staleDraft,original:routed,existing:true) == nil)
        precondition(library.hosts[0].address.host == "other.invalid")
        library.delete(routed)
        precondition(library.saveDraft(movedDraft,original:movedDraft,existing:true) == nil)
        precondition(library.hosts.isEmpty)
        precondition(library.saveDraft(routed,original:routed,existing:false) != nil)
        precondition(library.saveDraft(staleDraft,original:routed,existing:false) == nil)
        library.delete(routed)
        print("Stale editors cannot overwrite a redirected profile or recreate a deleted server")
        precondition(!library.toggleFavourite(routed.id))
        precondition(library.moveToFolder(routed.id,name:"Stale") == nil)
        precondition(Library(storage:storage).hosts.isEmpty)
        print("Folder and favourite actions keep concurrent history and never recreate removed servers")
        let config = try SSHConfig.parse(Data("Host first second\n User dev\n HostName %h.local\n User test\n Port 2201\nHost relay\n ProxyCommand server".utf8))
        let batch = config.entries.filter { $0.blocked == nil }.map {
            Host(address:Destination(host:$0.host,user:$0.user,port:$0.port,label:$0.alias),group:"Imported")
        }
        precondition(batch.count == 2 && library.importHosts(batch))
        let first = batch[0], second = batch[1]
        precondition(!library.importHosts([Host(address:Destination(host:"third")),first]))
        let validImport = Host(address:Destination(host:"new.invalid",user:"ops"))
        for bad in [Destination(host:"bad",user:""),Destination(host:"bad",user:"ops",initialCommand:"date"),
                    Destination(host:"bad",user:"ops",jumps:[JumpHost(host:"relay",user:"bad\u{1b}user")])] {
            precondition(!library.importHosts([validImport,Host(address:bad)]))
        }
        let reloaded = Library(storage:storage)
        precondition(reloaded.hosts.map(\.id) == [first.id,second.id])
        precondition(reloaded.rearrange(second.id,group:"Work",before:first.id,startingOrder:nil))
        precondition(reloaded.rearrange(second.id,group:"Imported",before:nil,startingOrder:nil))
        precondition(reloaded.hosts.last?.id == second.id)
        precondition(reloaded.rearrange(second.id,group:"Work",before:first.id,startingOrder:nil))
        for _ in 0..<32 { reloaded.used(first.id,for:first.address) }
        let latest = Library(storage:storage)
        precondition(latest.hosts.first?.group == "Work" && latest.hosts.first?.id == second.id)
        precondition(latest.hosts.last?.history.count == 30)
        let requested = latest.profiles(for:[first.id,UUID(),second.id,first.id])
        precondition(requested.map(\.id) == [first.id,second.id])
        precondition(latest.profiles(for:[]).isEmpty)
        let stale = [first,second]
        precondition(!latest.rearrange(first.id,group:"Lost",before:UUID(),startingOrder:stale))
        precondition(!latest.rearrange(first.id,group:"Lost",before:nil,startingOrder:[first,first]))
        precondition(!latest.rearrange(first.id,group:"Lost",before:first.id,startingOrder:stale))
        precondition(latest.rearrange(second.id,group:"Moved",before:first.id,startingOrder:stale))
        let moved = Library(storage:storage)
        precondition(moved.hosts.map(\.id) == [second.id,first.id])
        precondition(moved.hosts.first?.group == "Moved" && moved.hosts.last?.history.count == 30)
        latest.clearHistory(first.id)
        precondition(Library(storage:storage).hosts.last?.history.isEmpty == true)
        precondition(latest.hosts.first?.address.pin == "")
        let service = DiscoveryEndpoint.advertised(name:"Lab Mac",host:"Lab-2.LOCAL.",port:2222)
        precondition(service?.label == "Lab Mac" && service?.host == "Lab-2.LOCAL" && service?.port == "2222")
        for invalid in [nil,".local","host.local..","lab..local","-host.local","host-.local",
                        "host.example","host.local.invalid","a b.local","a\0.local",String(repeating:"a",count:64)+".local"] {
            precondition(DiscoveryEndpoint.advertised(name:"Lab",host:invalid,port:22) == nil)
        }
        for port in [-1,0,65536] {
            precondition(DiscoveryEndpoint.advertised(name:"Lab",host:"lab.local",port:port) == nil)
        }
        print("Bonjour labels, local-only hostnames and service ports passed")
        let ipv6 = Destination(host:"[2001:0DB8:0000:0000:0000:0000:0000:0001]",user:"dev")
        let compact = Destination(host:"2001:db8::1",user:"dev")
        precondition(ipv6.target.connectionHost == compact.host)
        precondition(ipv6.sameConnection(compact))
        precondition(DiscoveryEndpoint(ipv6).id == DiscoveryEndpoint(compact).id)
        let resolvedLiteral = try DiscoveryEndpoint.resolve("[2001:db8::1]")
        precondition(resolvedLiteral == compact.host)
        var duplicateHop = ipv6
        duplicateHop.hops = [compact.target]
        precondition(!duplicateHop.routeValid)
        for input in ["[name.invalid]","[::1]:2222","[::1","::1]","::1\0bad","192.0.2.1","name.invalid"] {
            precondition(IPv6Literal.canonical(input) == nil)
            precondition(JumpHost(host:input).connectionHost == input)
        }
        let bracketCSV = try DiscoveryEndpoint.routerCSV(Data("IP\n[2001:db8::1]\n2001:db8::1\n".utf8))
        precondition(bracketCSV.map(\.host) == [compact.host])
        print("IPv6 literal routing, bracketed input, duplicate hop and profile matching passed")
        let csv = Data("MAC,IP Address,Hostname\r\n00,192.0.2.3,\"Lab, studio\"\r\n00,192.0.2.3,duplicate\r\n00,bad,broken\r\n00,2001:db8::1,IPv6\r\n".utf8)
        let devices = try DiscoveryEndpoint.routerCSV(csv)
        precondition(devices.count == 2 && devices.first?.label == "Lab, studio")
        precondition(devices.last?.host == "2001:db8::1")
        let dual = try DiscoveryEndpoint.routerCSV(Data("""
        Name,IPv4 Address,IPv6 Address
        "Lab ""two"", Wi-Fi",192.0.2.1,2001:0DB8:0000:0000:0000:0000:0000:0001
        Duplicate,,2001:db8::1
        "Bad"trailing,192.0.2.2,
        "No address",,
        """.utf8))
        precondition(dual.map(\.host) == ["192.0.2.1","2001:db8::1"])
        precondition(dual.allSatisfy { $0.label == "Lab \"two\", Wi-Fi" })
        let many = (1...260).map { "2001:db8::\($0),2001:db8:1::\($0)" }
        let limited = try DiscoveryEndpoint.routerCSV(Data((["IP,IPv6"] + many).joined(separator:"\n").utf8))
        precondition(limited.count == 512 && Set(limited.map(\.id)).count == 512)
        let marked = try DiscoveryEndpoint.routerCSV(Data("\u{FEFF}\"Name\",\"Note; device\",\"IP\"\r\n\"Desk\",\"Test\",192.0.2.55".utf8))
        precondition(marked.first?.label == "Desk" && marked.first?.host == "192.0.2.55")
        let semicolon = try DiscoveryEndpoint.routerCSV(Data("name;IP\nLab;127.0.0.1".utf8))
        precondition(semicolon.first?.host == "127.0.0.1")
        precondition((try? DiscoveryEndpoint.routerCSV(Data("name\nLab".utf8))) == nil)
        let local = try DiscoveryEndpoint.resolve("127.0.0.1")
        precondition(local == "127.0.0.1")
        precondition((try? DiscoveryEndpoint.resolve("bad host")) == nil)
        var quick = Destination(host:"console.local",user:"operator",port:"2222",pin:"fingerprint")
        quick.identityID = UUID()
        quick.initialCommand = "date"
        latest.used(nil,for:quick)
        latest.used(nil,for:quick)
        let history = Library(storage:storage)
        precondition(history.recents.count == 1)
        let draft = history.recents[0].draft(policy:1,group:"Work")
        precondition(draft.address.port == "2222" && draft.address.user.isEmpty && draft.address.pin.isEmpty)
        precondition(draft.address.identityID == nil && draft.address.initialCommand == nil)
        let endpoint = history.recents[0]
        precondition(history.save(draft) && history.savedProfiles(for:endpoint).map(\.id) == [draft.id])
        var secondProfile = Host(address:quick,group:"Other")
        secondProfile.address.host = "Console.LOCAL"
        secondProfile.address.port = "02222"
        precondition(history.save(secondProfile))
        var indirect = Host(address:quick)
        indirect.address.hops = [jump]
        precondition(history.save(indirect))
        var otherProtocol = Host(address:quick)
        otherProtocol.address.mode = .mosh
        precondition(history.save(otherProtocol))
        precondition(Library(storage:storage).savedProfiles(for:endpoint).map(\.id) == [draft.id,secondProfile.id])
        history.clearRecents()
        precondition(Library(storage:storage).recents.isEmpty)
        var et = Destination(host:"2001:db8::5",user:"demo",port:"2200")
        et.mode = .eternal
        et.servicePort = "4422"
        history.used(nil,for:et)
        var alternateET = et
        alternateET.servicePort = "5522"
        history.used(nil,for:alternateET)
        let recovered = Library(storage:storage)
        precondition(recovered.recents.count == 2)
        let restoredET = recovered.recents[1].draft(policy:0,group:"")
        precondition(restoredET.address.port == "2200" && restoredET.address.servicePort == "4422")
        precondition(restoredET.endpoint.contains("[2001:db8::5]") && restoredET.endpoint.contains("4422"))
        precondition(recovered.save(Host(address:et)))
        precondition(recovered.savedProfiles(for:recovered.recents[0]).isEmpty)
        precondition(recovered.savedProfiles(for:recovered.recents[1]).count == 1)
        alternateET.servicePort = "04422"
        precondition(et.sameRoute(alternateET) && DiscoveryEndpoint(et).id == DiscoveryEndpoint(alternateET).id)
        let oldET = try JSONDecoder().decode(DiscoveryEndpoint.self,from:Data(#"{"host":"old","port":"2222","mode":"Eternal Terminal","label":""}"#.utf8))
        precondition(oldET.draft(policy:0,group:"").address.servicePort == "2022")
        alternateET.mode = .ssh
        et.mode = .ssh
        et.servicePort = "5522"
        precondition(et.sameRoute(alternateET))
        precondition(Host(address:et).endpoint == "demo@[2001:db8::5]:2200")
        et.mode = .telnet
        et.port = "22"
        precondition(Host(address:et).endpoint == "Telnet · [2001:db8::5]:22")
        recovered.clearRecents()
        let suite = UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let localStore = directory.appendingPathComponent("history.json")
        let recentURL = localStore.appendingPathExtension("recent")
        var recentRows:[Any] = [NSNull(),["bad":true]]
        for (host,port) in [("bad host","22"),("zero","0"),("bad","65536"),("bad\0name","22"),
                            ("[2001:db8::1]","22"),("2001:0db8::1","022")] {
            recentRows.append(["host":host,"port":port,"mode":"SSH","label":"old alias"])
        }
        recentRows.append(["host":"invalid","port":"22","mode":"Eternal Terminal","eternalPort":"0","label":""])
        for n in 0..<24 { recentRows.append(["host":"server\(n)","port":"22","mode":"SSH","label":""]) }
        let raw = try JSONSerialization.data(withJSONObject:recentRows)
        try raw.write(to:recentURL)
        let recentLibrary = Library(storage:localStore,defaults:prefs)
        precondition(recentLibrary.recents.count == 20 && recentLibrary.recents.last?.host == "server18")
        precondition(recentLibrary.recents.first?.host == "[2001:db8::1]" && recentLibrary.recents.allSatisfy { $0.label.isEmpty })
        precondition((try? Data(contentsOf:recentURL)) == raw)
        prefs.set(false,forKey:"servers.rememberRecent")
        precondition(Library(storage:localStore,defaults:prefs).recents.isEmpty)
        precondition(recentLibrary.clearRecents() && recentLibrary.clearRecents())
        recentLibrary.used(nil,for:quick)
        precondition(!FileManager.default.fileExists(atPath:recentURL.path) && recentLibrary.recents.isEmpty)
        prefs.set(true,forKey:"servers.rememberRecent")
        recentLibrary.used(nil,for:quick)
        precondition(Library(storage:localStore,defaults:prefs).recents.count == 1)
        precondition(recentLibrary.clearRecents())
        try FileManager.default.createDirectory(at:recentURL,withIntermediateDirectories:false)
        precondition(!recentLibrary.clearRecents() && !recentLibrary.issue.isEmpty)
        precondition(FileManager.default.fileExists(atPath:recentURL.path))
        print("Partial recent history, canonical deduplication, privacy toggle and clearing passed")
        let searchable = Host(address:Destination(host:"studio.local",user:"dev",pin:"private-pin",
            label:"Café",initialCommand:"echo private-marker",
            jumps:[JumpHost(host:"bridge.local",user:"ops",port:"3555",pin:"private-hop")]),
            group:"Home Lab",badge:ServerBadge(type:"macOS"))
        precondition(searchable.shortcutDetail == "SSH · 22 · Home Lab")
        var otherShortcut = searchable
        otherShortcut.address.port = "3555"
        precondition(otherShortcut.shortcutDetail == "SSH · 3555 · Home Lab")
        otherShortcut.group = ""
        otherShortcut.address.mode = .telnet
        precondition(otherShortcut.shortcutDetail == "Telnet · 23")
        precondition(restoredET.shortcutDetail.contains("2200") && restoredET.shortcutDetail.contains("4422"))
        print("Shortcut order, missing IDs, alias privacy, protocol, port and folder labels passed")
        for term in ["","  ","cafe","dev@Café","dev@Studio.local:22","  home   DEV macos ",
                     "ops@bridge.local:3555","ssh 3555 café","lab\tstudio.local"] {
            precondition(ServerSearch(term).matches(searchable), "Missing search match for \(term)")
        }
        for term in ["private-marker","private-pin","private-hop","studio.local missing","telnet"] {
            precondition(!ServerSearch(term).matches(searchable))
        }
        precondition(ServerSearch("telnet 2001:db8 22").matches(Host(address:et)))
        precondition(!ServerSearch("5522").matches(Host(address:et)))
        print("Server and Shortcuts search across alias, folder, protocol and jumps passed")
        print("ET service ports, legacy history, IPv6 and Telnet endpoints passed")
        print("Discovery and recent endpoint tests passed")
        print("Import, duplicate rejection, folder moves, order, history limits and clearing passed")
    }
}
