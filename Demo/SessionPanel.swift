import SwiftUI
import SwiftTerm
import UserNotifications

final class NoticePresenter:NSObject,UNUserNotificationCenterDelegate {
    static let shared = NoticePresenter()
    func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification,
                                withCompletionHandler completionHandler:@escaping (UNNotificationPresentationOptions)->Void) {
        completionHandler([.banner,.list])
    }
}

extension Wire {
    func installMessages(_ source:TerminalView) {
        let terminal = source.getTerminal()
        source.onProgressChange = { [weak self,weak source] percent in
            guard let self, let source, source === self.view else { return }
            self.reportProgress(percent)
        }
        terminal.historyBoundary = { [weak self,weak source] boundary in
            guard let self, let source, source === self.view else { return }
            if case .prompt = boundary { self.progress.prompt(); self.program = self.progress.summary ?? "" }
            switch boundary {
            case .command:
                self.progress.prompt()
                self.program = self.progress.summary ?? ""
                self.endClock()
                self.commandStarted=Date()
            case .completion(let exit): self.commandStarted=nil; self.endClock(finished:true,exit:exit)
            case .prompt: self.commandStarted=nil; self.endClock()
            case .directory: break
            }
            if case .completion(let exit) = boundary, self.commandAlert, self.ready {
                // One shot, independent of server-authored notifications. Do
                // not put commands, URLs, paths or server names on a lock screen.
                self.commandAlert = false
                let content = UNMutableNotificationContent()
                content.title = String(localized:"Command finished")
                content.categoryIdentifier="MOTH_COMMAND_FINISHED"
                if let exit { content.body = "↳ " + String(exit) }
                UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier:self.noticeID.uuidString + ".completion",
                                          content:content,trigger:nil)) { _ in }
            }
            self.shellRevision &+= 1
        }
        terminal.hostReset = { [weak self,weak source] in
            guard let self, let source, source === self.view else { return }
            self.commandStarted=nil
            self.shellRevision &+= 1
            self.endClock()
            self.messages = RemoteNotices()
            self.clipboardOffer = RemoteClipboard()
        }
        for (code,limit) in [(7,4095),(52,350000),(99,16384),(777,16384),(5522,16384),(7501,4096)] {
            terminal.registerOscHandler(code:code,maximumPayloadBytes:limit,onOverflow:{ [weak self,weak source] in
                guard let self, let source, source === self.view else { return }
                if code == 99 { self.messages = RemoteNotices() }
                if code == 52 || code == 5522 { self.clipboardOffer = RemoteClipboard() }
            }) { [weak self,weak source] bytes in
                guard let self, let source, source === self.view, self.ready else { return }
                switch code {
                case 7:
                    // Display the reported path only. Never resolve it on this device.
                    guard bytes.count < 4096, let url = URL(string:String(decoding:bytes,as:UTF8.self)),url.isFileURL else { return }
                    self.directory = SessionText.clean(url.path,limit:512)
                case 52:
                    self.clipboardOffer = RemoteClipboard()
                    guard self.acceptsRemoteClipboard, let text = SessionText.clipboard(bytes) else { return }
                    UIPasteboard.general.setItems([["public.utf8-plain-text":text]],options:[.localOnly:true])
                case 5522:
                    let offer = self.clipboardOffer.receive(bytes,allowed:self.acceptsRemoteClipboard)
                    if let text = offer.text {
                        UIPasteboard.general.setItems([["public.utf8-plain-text":text]],options:[.localOnly:true])
                    }
                    if let reply = offer.reply { self.write(Array(("\u{1b}]5522;" + reply + "\u{1b}\\").utf8)) }
                case 7501:
                    guard bytes.count <= 4096 else { return }
                    let value = String(decoding:bytes,as:UTF8.self)
                    if value == "?" {
                        self.write(Array(("\u{1b}]7501;" + ProgramStatus.capabilities + "\u{1b}\\").utf8))
                    } else {
                        self.progress.receive(value)
                        self.program = SessionText.clean(self.progress.summary ?? "")
                    }
                default:
                    guard self.permissions.notifications, let notice = self.messages.receive(code,bytes) else { return }
                    self.deliver(notice)
                }
            }
        }
    }

    private func deliver(_ notice:RemoteNotice) {
        let id = noticeID.uuidString + "." + (notice.id.isEmpty ? UUID().uuidString : notice.id)
        let center = UNUserNotificationCenter.current()
        if notice.close {
            center.removePendingNotificationRequests(withIdentifiers:[id])
            center.removeDeliveredNotifications(withIdentifiers:[id])
            return
        }
        guard notice.occasion == "always" || (!visible && ["invisible","unfocused"].contains(notice.occasion)) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now-lastNotice >= 2 else { return }
        let text = [SessionText.clean(notice.title),SessionText.clean(notice.body,limit:1024)]
            .filter { !$0.isEmpty }.joined(separator:"\n")
        guard !text.isEmpty else { return }
        lastNotice = now
        let content = UNMutableNotificationContent()
        content.title = SessionText.clean(endpoint)
        content.body = text
        center.add(UNNotificationRequest(identifier:id,content:content,trigger:nil)) { _ in }
    }
}

struct SessionPanel:View {
    let themeID:String
    @ObservedObject var wire:Wire
    let endpoint:String
    @Binding var title:String
    @Binding var follow:Bool
    @Environment(\.dismiss) private var dismiss
    @State private var clipboard = false
    @State private var notices = false
    @State private var denied = false
    @State private var activityTitle = ""

    private func queryCount(_ name:LocalizedStringKey,_ outcome:LocalizedStringKey,_ count:UInt64) -> some View {
        LabeledContent {
            Text(verbatim:String(count)).monospacedDigit()
        } label: {
            Text(name)
            Text(outcome)
        }
    }

    var body:some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Session name",text:$title)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of:title) { title = SessionText.clean(title,limit:80) + (title.last == " " && title.count < 80 ? " " : "") }
                    Toggle("Terminal title",isOn:$follow).disabled(!title.isEmpty)
                    if !wire.shellTitle.isEmpty { Text(verbatim:wire.shellTitle).foregroundStyle(.secondary) }
                    Button("Default") { title = ""; follow = true }
                } header: { Text(verbatim:endpoint) }
                Section("Server") {
                    Toggle("Allow server to copy to clipboard",isOn:Binding(get:{ clipboard },set:{
                        wire.clipboardOffer = RemoteClipboard()
                        clipboard = $0; wire.permissions.clipboard = $0
                    }))
                    Toggle("Server notifications",isOn:Binding(get:{ notices },set:{ enabled in
                        notices = enabled
                        denied = false
                        wire.messages = RemoteNotices()
                        let permissions = wire.permissions
                        guard let request = permissions.requestNotifications(enabled) else { return }
                        let generation = wire.generation
                        Task {
                            let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.badge])) == true
                            let current = notices && generation == wire.generation && wire.permissions === permissions
                            guard permissions.finishNotifications(request, allowed: allowed, current: current) else { return }
                            notices = allowed; denied = !allowed
                        }
                    }))
                    if denied, let url = URL(string:UIApplication.openSettingsURLString) { Link("Open Settings",destination:url) }
                }
                if let terminal = wire.view?.getTerminal() {
                    Section("Terminal queries") {
                        Toggle("Limit terminal fingerprinting",isOn:$wire.limitFingerprinting)
                        TimelineView(.periodic(from:.now,by:1)) { _ in
                            let counts = terminal.queryCounts
                            VStack(alignment:.leading,spacing:8) {
                                queryCount("Screen checksum","Blocked",counts.blockedChecksums)
                                queryCount("Pixel dimensions","Blocked",counts.blockedPixels)
                                queryCount("Pixel dimensions","Allowed",counts.allowedPixels)
                                queryCount("Colours","Standardised",counts.standardisedColours)
                                queryCount("Colours","Allowed",counts.allowedColours)
                                queryCount("Cursor position","Allowed",counts.cursorPositions)
                            }.font(.subheadline)
                        }
                    }
                    Section("Shell") {
                        if !wire.directory.isEmpty { Text(verbatim:wire.directory).textSelection(.enabled) }
                        if !wire.program.isEmpty { Text(verbatim:wire.program) }
                        NavigationLink {
                            CommandLog(wire:wire)
                        } label: {
                            LabeledContent("Command History",value:String(terminal.shellCommands.count))
                        }
                        .disabled(terminal.shellCommands.isEmpty)
                        #if canImport(ActivityKit)
                        if wire.clock != nil || wire.trackingStart != nil {
                            if wire.clock == nil {
                                TextField("Command running",text:$activityTitle)
                                    .accessibilityLabel("Name")
                                    .autocorrectionDisabled()
                                    .onChange(of:activityTitle) {
                                        if activityTitle.unicodeScalars.count > 48 {
                                            activityTitle = String(activityTitle.unicodeScalars.prefix(48))
                                        }
                                    }
                                if let suggestion = wire.progress.suggestedTitle {
                                    Button { activityTitle = suggestion } label: {
                                        Label { Text(verbatim:suggestion).lineLimit(2) } icon: {
                                            Image(systemName:"arrow.up.left")
                                        }
                                    }
                                }
                            }
                            Toggle(isOn:Binding(get:{ wire.clock != nil },set:{ enabled in
                                if enabled { denied = !wire.startClock(themeID:themeID,label:activityTitle) }
                                else { wire.endClock() }
                            })) { Label("Track in Live Activity",systemImage:"timer") }
                        }
                        #endif
                        Toggle(isOn:Binding(get:{ wire.commandAlert },set:{ enabled in
                            if !enabled { wire.commandAlert = false; return }
                            let expected = wire.generation
                            Task { @MainActor in
                                let allowed = (try? await UNUserNotificationCenter.current()
                                    .requestAuthorization(options:[.alert])) == true
                                guard expected == wire.generation, wire.ready else { return }
                                denied = !allowed
                                wire.commandAlert = allowed
                            }
                        })) {
                            Label("Command finished",systemImage:"bell").accessibilityHint("Notification")
                        }.disabled(!wire.ready)
                    }
                }
            }
            .navigationTitle("Terminal title").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { clipboard = wire.permissions.clipboard; notices = wire.permissions.notifications }
            .onChange(of:wire.trackingStart) { activityTitle = "" }
            .onDisappear { title = SessionText.clean(title,limit:80) }
        }
    }
}


private struct CommandStamp:View {
    let entry:ShellCommand
    var body:some View {
        HStack {
            Text(entry.startedAt,format:.dateTime.hour().minute().second())
            if let seconds=entry.elapsed {
                Label {
                    Text(Duration.seconds(seconds),format:.units(allowed:[.hours,.minutes,.seconds,.milliseconds],width:.abbreviated,maximumUnitCount:2))
                } icon:{ Image(systemName:"stopwatch") }
            }
            Spacer()
            if let code=entry.exitCode {
                Label { Text(verbatim:String(code)) } icon:{Image(systemName:code==0 ? "checkmark.circle" : "xmark.circle")}
                    .foregroundStyle(code==0 ? Color.green : Color.orange)
            } else if entry.elapsed==nil { Image(systemName:"terminal") }
        }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
}

struct CommandLog:View {
    @ObservedObject var wire:Wire
    @State private var query=""
    @State private var hits=[UUID:String]()
    @State private var searching=false
    private struct Search:Equatable { let query:String;let revision:Int }

    var body:some View {
        let commands=wire.view?.getTerminal().shellCommands ?? []
        let request=Search(query:query,revision:wire.shellRevision)
        List {
            if searching { ProgressView() }
            ForEach(commands.reversed().filter { query.isEmpty || hits[$0.id] != nil }) { entry in
                NavigationLink {
                    CommandOutput(wire:wire,id:entry.id)
                } label: {
                    VStack(alignment:.leading,spacing:5) {
                        Text(verbatim:SessionText.clean(entry.command,limit:512))
                            .font(.body.monospaced()).lineLimit(3)
                        if let snippet=hits[entry.id],!snippet.isEmpty {
                            Text(verbatim:snippet).font(.caption.monospaced()).lineLimit(2).foregroundStyle(.secondary)
                        }
                        CommandStamp(entry:entry)
                    }.privacySensitive()
                }
            }
        }.searchable(text:$query,prompt:Text("Command History"))
            .navigationTitle("Command History")
            .task(id:request) {
                hits=[:]
                searching = !query.isEmpty
                guard searching,let terminal=wire.view?.getTerminal() else {return}
                do {try await Task.sleep(for:.milliseconds(200))} catch {return}
                var matches=[UUID:String]()
                var deadline=ContinuousClock.now.advanced(by:.milliseconds(3))
                for entry in commands.reversed() {
                    guard !Task.isCancelled else {return}
                    if entry.command.localizedStandardContains(request.query) { matches[entry.id]="" }
                    else if let folder=entry.directory,folder.localizedStandardContains(request.query) {
                        matches[entry.id]=SessionText.clean(folder,limit:256)
                    } else if let output=terminal.commandOutput(id:entry.id),
                              let range=output.localizedStandardRange(of:request.query) {
                        let start=output.index(range.lowerBound,offsetBy:-32,limitedBy:output.startIndex) ?? output.startIndex
                        matches[entry.id]=SessionText.clean(String(output[start...].prefix(160)),limit:320)
                    }
                    if ContinuousClock.now>=deadline {
                        await Task.yield()
                        deadline=ContinuousClock.now.advanced(by:.milliseconds(3))
                    }
                }
                guard !Task.isCancelled else {return}
                hits=matches
                searching=false
            }
    }
}

private struct CommandOutput:View {
    @ObservedObject var wire:Wire
    let id:UUID
    @State private var output:String?

    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                if let entry=wire.view?.getTerminal().shellCommands.last(where:{$0.id==id}) {
                    CommandStamp(entry:entry)
                    if let folder=entry.directory {
                        Label { Text(verbatim:SessionText.clean(folder,limit:512)) } icon:{ Image(systemName:"folder") }
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(verbatim:SessionText.clean(entry.command,limit:2048)).bold()
                    if let output { Text(verbatim:output) }
                    else { Text("Output unavailable").foregroundStyle(.secondary) }
                } else { Text("Output unavailable").foregroundStyle(.secondary) }
            }.font(.callout.monospaced()).textSelection(.enabled).privacySensitive()
                .frame(maxWidth:.infinity,alignment:.leading).padding()
        }
        .navigationTitle("Command History")
        .onChange(of:wire.shellRevision,initial:true) {
            output=wire.view?.getTerminal().commandOutput(id:id)
        }
    }
}

struct ServerMonitor:View {
    @ObservedObject var wire:Wire
    let target:String
    let generation:UUID
    @Environment(\.scenePhase) private var phase
    @State private var sampling = false
    @State private var sample:ServerSample?
    @State private var cpu:Double?
    @State private var failed = false

    private var available:Bool { wire.ready && wire.generation == generation && phase == .active }

    var body:some View {
        Form {
            Section {
                Text(verbatim:target).font(.body.monospaced())
                if !available { Text("Disconnected.").foregroundStyle(.secondary) }
                else if failed { Text("Output unavailable").foregroundStyle(.secondary) }
                if sampling {
                    Button("Stop",role:.destructive) { sampling = false }
                } else {
                    Button("Get Server Status") { failed = false; sampling = true }.disabled(!available)
                }
            } header: { Text(verbatim:"Linux · macOS · 5 s") }
            if let sample, sampling {
                Section {
                    if let cpu {
                        Gauge(value:cpu) { Text(verbatim:"CPU") } currentValueLabel: {
                            Text(cpu,format:.percent.precision(.fractionLength(1)))
                        }
                    } else { LabeledContent { ProgressView() } label: { Text(verbatim:"CPU") } }
                    usage(Text(verbatim:"RAM"),sample.memory - sample.available,sample.memory)
                    usage(Text("Storage") + Text(verbatim:" (/)"),sample.used,sample.disk)
                    LabeledContent("Uptime") {
                        Text(Duration.seconds(sample.uptime),format:.units(allowed:[.days,.hours,.minutes,.seconds],width:.abbreviated,maximumUnitCount:3))
                    }
                }.monospacedDigit()
            } else if sampling { ProgressView() }
            Section("Command") {
                Text(verbatim:ServerSample.command).font(.caption.monospaced()).textSelection(.enabled)
                    .environment(\.layoutDirection,.leftToRight)
            }
        }
        .navigationTitle("Get Server Status")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of:available) { if !available { sampling = false } }
        .onDisappear { sampling = false }
        .task(id:sampling) {
            guard sampling else { return }
            sample = nil
            cpu = nil
            do {
                while sampling, available, !Task.isCancelled {
                    let nextPoll=ContinuousClock.now.advanced(by:.seconds(5))
                    let result = try await wire.execute(ServerSample.command)
                    try Task.checkCancellation()
                    guard sampling, available else { return }
                    guard let next = ServerSample(result) else { throw URLError(.cannotParseResponse) }
                    cpu = next.sampledCPU ?? sample.flatMap { next.utilization(since:$0) }
                    sample = next
                    try await Task.sleep(until:nextPoll,clock:.continuous)
                }
            } catch {
                guard !Task.isCancelled else { return }
                sampling = false
                failed = true
            }
        }
    }

    private func usage(_ title:Text,_ used:Int64,_ total:Int64) -> some View {
        Gauge(value:Double(used)/Double(total)) { title } currentValueLabel: {
            Text(verbatim:ByteCountFormatter.string(fromByteCount:used,countStyle:.binary) + " / " +
                 ByteCountFormatter.string(fromByteCount:total,countStyle:.binary))
        }
    }
}

struct ForwardingPanel:View {
    @ObservedObject var wire:Wire
    @State var generation:UUID
    let endpoint:String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var input = ""
    private struct Route {
        let remote,local:UInt16
        var label:String {
            let source=local==0 ? String(localized:"Automatic") : String(local)
            return "127.0.0.1:\(source) → 127.0.0.1:\(remote)"
        }
    }
    @State private var proposed:Route?
    private func bytes(_ value:UInt64)->String {
        ByteCountFormatter.string(fromByteCount:Int64(clamping:value),countStyle:.file)
    }
    @State private var localInput=""
    @State private var traffic=[UUID:Wire.Traffic]()

    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Text(verbatim:endpoint).font(.body.monospaced())
                    HStack {
                        Text(verbatim:"127.0.0.1").foregroundStyle(.secondary)
                        TextField("Port",text:$input)
                            .keyboardType(.numberPad)
                            .onChange(of:input) {
                                input = String(input.filter { $0.isASCII && $0.isNumber }.prefix(5))
                            }
                    }.font(.body.monospaced()).environment(\.layoutDirection,.leftToRight)
                } header:{ Text("Server") }
                Section {
                    HStack {
                        Text(verbatim:"127.0.0.1").foregroundStyle(.secondary)
                        TextField("Automatic",text:$localInput)
                            .keyboardType(.numberPad)
                            .onChange(of:localInput) {
                                localInput=String(localInput.filter { $0.isASCII && $0.isNumber }.prefix(5))
                            }
                    }.font(.body.monospaced()).environment(\.layoutDirection,.leftToRight)
                    let port = UInt16(input) ?? 0
                    let local = UInt16(localInput) ?? 0
                    Button("Connect") { proposed = Route(remote:port,local:local) }
                        .disabled(!localInput.isEmpty && (local<1024 || wire.forwards.contains { $0.local==local }))
                        .disabled(port == 0 || !wire.ready || wire.generation != generation ||
                            wire.forwards.count >= 4 || wire.forwards.contains(where:{ $0.remote == port }))
                } header: { Text("On this device") } footer: {
                    Text("Other apps on this device can use this tunnel.")
                }
                if wire.forwardFailed {
                    Text("Could not forward from \(endpoint). Check TCP forwarding and reachability.")
                        .foregroundStyle(.orange)
                }
                ForEach(wire.forwards) { item in
                    Section {
                        if item.local == 0 { ProgressView() }
                        else {
                            Text(verbatim:Route(remote:item.remote,local:item.local).label)
                                .font(.body.monospaced()).textSelection(.enabled)
                                .environment(\.layoutDirection,.leftToRight)
                        }
                        if let stats=traffic[item.id] {
                            HStack {
                                Label { Text(verbatim:"\(stats.clients)/8") } icon:{Image(systemName:"cable.connector")}
                                Spacer()
                                Label { Text(verbatim:bytes(stats.sent)) } icon:{Image(systemName:"arrow.up")}
                                Label { Text(verbatim:bytes(stats.received)) } icon:{Image(systemName:"arrow.down")}
                            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        if item.local>0 {
                            Button("Copy address",systemImage:"doc.on.doc") {
                                UIPasteboard.general.setItems([["public.utf8-plain-text":"127.0.0.1:\(item.local)"]],options:[.localOnly:true])
                            }
                        }
                        Button("Stop",role:.destructive) { wire.stopForward(item.id) }
                    }
                }
            }
            .task(id:phase) {
                while phase == .active && !Task.isCancelled {
                    var latest=[UUID:Wire.Traffic]()
                    for item in wire.forwards { latest[item.id]=wire.traffic(item.id) }
                    traffic=latest
                    try? await Task.sleep(for:.seconds(1))
                }
            }
            .navigationTitle("Port forwarding")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onChange(of:phase) { if phase != .active { proposed = nil } }
            .onChange(of:wire.generation) { dismiss() }
            .alert("Port forwarding",isPresented:Binding(get:{ proposed != nil },set:{ if !$0 { proposed = nil } }),
                   presenting:proposed) { port in
                Button("Connect") {
                    guard phase == .active, generation == wire.generation else { return }
                    wire.forwardFailed = false
                    wire.forward(port.remote,local:port.local,expected:generation)
                    localInput=""
                    input = ""
                }
                Button("Cancel",role:.cancel) {}
            } message: { port in
                Text(verbatim:endpoint + "\n"+port.label+"\n\n" +
                     String(localized:"Other apps on this device can use this tunnel."))
            }
        }
    }
}
