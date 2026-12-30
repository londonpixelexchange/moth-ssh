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
        terminal.historyBoundary = { [weak self,weak source] boundary in
            guard let self, let source, source === self.view else { return }
            if case .prompt = boundary { self.progress.prompt(); self.program = self.progress.summary ?? "" }
            self.shellRevision &+= 1
        }
        terminal.hostReset = { [weak self,weak source] in
            guard let self, let source, source === self.view else { return }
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
    @ObservedObject var wire:Wire
    let endpoint:String
    @Binding var title:String
    @Binding var follow:Bool
    @Environment(\.dismiss) private var dismiss
    @State private var clipboard = false
    @State private var notices = false
    @State private var denied = false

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
                        ForEach(Array(terminal.shellCommands.suffix(30).reversed().enumerated()),id:\.offset) { _,entry in
                            HStack {
                                Text(verbatim:SessionText.clean(entry.command,limit:512)).font(.body.monospaced()).textSelection(.enabled)
                                Spacer()
                                if let code = entry.exitCode {
                                    Text(verbatim:String(code)).monospacedDigit().foregroundStyle(code == 0 ? Color.green : Color.orange)
                                } else { Image(systemName:"terminal") }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Terminal title").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { clipboard = wire.permissions.clipboard; notices = wire.permissions.notifications }
            .onDisappear { title = SessionText.clean(title,limit:80) }
        }
    }
}
