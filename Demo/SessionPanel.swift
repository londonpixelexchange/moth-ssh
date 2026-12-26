import SwiftUI
import SwiftTerm
import UserNotifications
import CryptoKit

struct ServerPermissions {
    private var scope = UUID().uuidString
    init() {}
    init(_ destination:Destination) {
        // Bind grants to the full route and verified identities.
        let nodes = destination.hops + [destination.target]
        guard destination.mode != .telnet, nodes.allSatisfy({ !$0.pin.isEmpty }) else { return }
        let fields = [[destination.mode.rawValue]] + nodes.map { [$0.user,$0.host,$0.port,$0.pin] }
        if let bytes = try? JSONEncoder().encode(fields) {
            scope = Data(SHA256.hash(data:bytes)).base64EncodedString()
        }
    }
    var clipboard:Bool {
        get { UserDefaults.standard.bool(forKey:"osc52."+scope) }
        nonmutating set { UserDefaults.standard.set(newValue,forKey:"osc52."+scope) }
    }
    var notifications:Bool {
        get { UserDefaults.standard.bool(forKey:"notices."+scope) }
        nonmutating set { UserDefaults.standard.set(newValue,forKey:"notices."+scope) }
    }
}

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
        for code in [7,52,99,777,5522,7501] {
            terminal.registerOscHandler(code:code) { [weak self,weak source] bytes in
                guard let self, let source, source === self.view, self.ready else { return }
                switch code {
                case 7:
                    // Display the reported path only. Never resolve it on this device.
                    guard bytes.count < 4096, let url = URL(string:String(decoding:bytes,as:UTF8.self)),url.isFileURL else { return }
                    self.directory = SessionText.clean(url.path,limit:512)
                case 52:
                    self.clipboardOffer = RemoteClipboard()
                    guard self.visible, self.permissions.clipboard, let text = SessionText.clipboard(bytes) else { return }
                    UIPasteboard.general.setItems([["public.utf8-plain-text":text]],options:[.localOnly:true])
                case 5522:
                    let offer = self.clipboardOffer.receive(bytes,allowed:self.visible && self.permissions.clipboard)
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
                        wire.permissions.notifications = false
                        wire.messages = RemoteNotices()
                        guard enabled else { return }
                        let generation = wire.generation
                        Task {
                            let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.badge])) == true
                            guard notices, generation == wire.generation else { return }
                            wire.permissions.notifications = allowed
                            notices = allowed; denied = !allowed
                        }
                    }))
                    if denied, let url = URL(string:UIApplication.openSettingsURLString) { Link("Open Settings",destination:url) }
                }
                if let terminal = wire.view?.getTerminal() {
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
