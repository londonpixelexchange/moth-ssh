import SwiftUI
import UniformTypeIdentifiers

struct ConfigReview: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("terminal.defaultPolicy") private var policy = 0
    @State private var parsed: SSHConfig?
    @State private var choosing = false
    @State private var reading = false
    @State private var message = ""
    @State private var selection = Set<String>()
    @State private var username = ""
    @State private var folder = String(localized:"Imported")
    @State private var identities: [Identity] = []
    @State private var assigned: [SSHConfig.Entry.Account:UUID] = [:]
    @State private var query = ""
    let saved: (String) -> Void

    var body: some View {
        let issues = parsed?.reviewIssues(saved:library.hosts,defaultUser:username) ?? [:]
        NavigationStack {
            Group {
                if let parsed { review(parsed,issues:issues) }
                else if reading { ProgressView("Reading config…") }
                else {
                    ContentUnavailableView {
                        Label("OpenSSH config",systemImage:"doc.text")
                    } description: {
                        Text("Choose a copy of your SSH config from Files. You’ll review the servers before saving. No keys or commands are imported.")
                    } actions: {
                        Button("Choose file",systemImage:"folder") { choosing = true }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .tint(Color(red:0.32,green:0.25,blue:0.65))
                            .foregroundStyle(.white)
                    }
                }
            }
            .frame(maxWidth:.infinity, maxHeight:.infinity)
            .background(Color(uiColor:.systemBackground))
            .navigationTitle(LocalizedStringKey(parsed == nil ? "Import servers" : "Review servers"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                if let parsed {
                    ToolbarItem(placement:.confirmationAction) {
                        let chosen = parsed.entries.filter { selection.contains($0.id) && issues[$0.id] == nil }
                        Button("Import \(chosen.count)") {
                            let group = folder.trimmingCharacters(in:.whitespacesAndNewlines)
                            let hosts = chosen.map { item in
                                Host(address:Destination(host:item.host,user:user(item),port:item.port,policy:policy,
                                    label:item.alias,identityID:assigned[item.account(defaultUser:username)], jumps:item.jumps.map { jump in
                                        JumpHost(host:jump.host,user:user(jump),port:jump.port,policy:policy,identityID:assigned[jump.account(defaultUser:username)])
                                    }),group:group)
                            }
                            if library.importHosts(hosts) { saved(group); dismiss() }
                            else { message = library.issue.isEmpty ? String(localized:"Could not save the selected servers.") : library.issue }
                        }.disabled(chosen.isEmpty)
                    }
                }
            }
            .alert("Import failed",isPresented:Binding(get:{ !message.isEmpty },set:{ if !$0 { message = "" } })) {
                Button("OK") {}
            } message: { Text(message) }
            .fileImporter(isPresented:$choosing,allowedContentTypes:[.data]) { result in
                switch result {
                case .success(let url): load(url)
                case .failure: message = String(localized:"Could not open the selected file.")
                }
            }
            .onAppear {
                identities = (try? Vault.list()) ?? []
                #if DEBUG && targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("-ConfigPreview"), parsed == nil {
                    let example = "Host studio\n HostName studio.local\n IdentityFile ~/.ssh/id_ed25519\nHost build\n HostName build.example.org\n Port 2222\nHost archive\n ProxyJump relay\nHost *\n User dev"
                    if let config = try? SSHConfig.parse(Data(example.utf8)) { prepare(config) }
                }
                #endif
            }
        }
    }

    private func load(_ url:URL) {
        reading = true
        parsed = nil
        Task {
            defer { reading = false }
            do {
                let config = try await Task.detached(priority:.userInitiated) {
                    do { return try SSHConfig.parse(ImportFile.read(url)) }
                    catch CocoaError.fileReadTooLarge { throw SSHConfig.Failure.large }
                }.value
                prepare(config)
            } catch let error as SSHConfig.Failure { message = error.localizedDescription }
            catch { message = String(localized:"Could not read the selected file.") }
        }
    }
    private func prepare(_ config:SSHConfig) {
        assigned = [:]
        query = ""
        username = ""
        selection = []
        parsed = config
    }
    private func user(_ entry:SSHConfig.Entry) -> String {
        entry.account(defaultUser:username).user
    }
    private func review(_ config:SSHConfig, issues:[String:String]) -> some View {
        let search = SSHConfig.Search(query,defaultUser:username)
        let visible = config.entries.filter(search.matches)
        let eligible = Set(visible.filter { issues[$0.id] == nil }.map(\.id))
        let selected = !eligible.isEmpty && eligible.isSubset(of:selection)
        return List {
            Section {
                HStack {
                    Image(systemName:"folder").foregroundStyle(.secondary)
                    TextField("Folder",text:$folder)
                }
                if config.entries.contains(where:{ $0.user.isEmpty || $0.jumps.contains(where:{ $0.user.isEmpty }) }) {
                    LiteralField(text:$username,placeholder:"Default username",label:"Default username")
                }
                Button("Choose another file") { choosing = true }
            } footer: {
                Text("Check each destination. Saved names are skipped. Verify host fingerprints on first connection.")
                if !config.warnings.isEmpty {
                    Text("Ignored settings: \(config.warnings.joined(separator:", ")). Check for missing settings before importing.").foregroundStyle(.orange)
                }
            }
            Section {
                ForEach(visible) { entry in row(entry,issue:issues[entry.id]) }
            } header: {
                HStack {
                    Text("\(visible.count) hosts")
                    Spacer()
                    Button(selected ? "Deselect visible" : "Select visible") {
                        if selected { selection.subtract(eligible) }
                        else { selection.formUnion(eligible) }
                    }.disabled(eligible.isEmpty).textCase(nil)
                }
            }
        }.searchable(text:$query,prompt:"Alias, address or username")
            .textInputAutocapitalization(.never).autocorrectionDisabled()
    }

    private func keyPicker(_ node:SSHConfig.Entry) -> some View {
        let account = node.account(defaultUser:username)
        return Picker("On-device key",selection:Binding<UUID?>(get:{ assigned[account] },set:{ assigned[account] = $0 })) {
            Text("Choose at sign-in").tag(UUID?.none)
            ForEach(identities) { item in Text(item.name).tag(Optional(item.id)) }
        }.font(.subheadline)
    }

    private func row(_ entry:SSHConfig.Entry, issue:String?) -> some View {
        let chosen = selection.contains(entry.id) && issue == nil
        return VStack(alignment:.leading,spacing:7) {
            Button {
                if chosen { selection.remove(entry.id) } else { selection.insert(entry.id) }
            } label: {
                HStack(spacing:12) {
                    Image(systemName:chosen ? "checkmark.circle.fill" : issue == nil ? "circle" : "minus.circle")
                        .font(.title2).foregroundStyle(chosen ? Color.accentColor : Color.secondary)
                    VStack(alignment:.leading,spacing:4) {
                        Text(entry.alias).font(.headline)
                        Text(user(entry) + "@" + entry.host + " · " + entry.port).font(.caption.monospaced()).foregroundStyle(.secondary)
                        if !chosen || identities.isEmpty {
                            ForEach(entry.jumps.indices,id:\.self) { index in
                                let hop = entry.jumps[index]
                                Text("Via \(user(hop))@\(hop.host) · \(hop.port)").font(.caption.monospaced())
                            }
                        }
                        if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(issue != nil).accessibilityAddTraits(chosen ? .isSelected : [])
            if !entry.identityNames.isEmpty {
                Label(entry.identityNames.joined(separator:", "),systemImage:"key").font(.caption).foregroundStyle(.secondary)
            }
            if chosen && !identities.isEmpty {
                keyPicker(entry)
                ForEach(entry.jumps.indices,id:\.self) { index in
                    let hop = entry.jumps[index]
                    VStack(alignment:.leading,spacing:2) {
                        Text("Via \(user(hop))@\(hop.host) · \(hop.port)")
                            .font(.caption.monospaced()).fixedSize(horizontal:false,vertical:true)
                        keyPicker(hop)
                    }.accessibilityElement(children:.contain)
                }
            }
        }
    }
}
