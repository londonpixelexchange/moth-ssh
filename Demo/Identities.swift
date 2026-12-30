import SwiftUI
import Security
import LocalAuthentication
import MothSSH
import UniformTypeIdentifiers

enum KeyProtection: String, Codable, Sendable, CaseIterable {
    case biometric, keychain, passphrase

    static var biometry: (available:Bool, name:String) {
        let context = LAContext()
        let available = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil)
        return (available,context.biometryType == .touchID ? "Touch ID" : "Face ID")
    }

    var title: String {
        switch self {
        case .biometric: Self.biometry.name
        case .keychain: String(localized:"Keychain only")
        case .passphrase: String(localized:"Passphrase")
        }
    }
}

struct Identity: Identifiable, Codable, Sendable {
    var id = UUID()
    let name: String
    let publicKey: String
    let fingerprint: String
    var protection: KeyProtection?
    // Existing records always contain a passphrase-encrypted OpenSSH key.
    var mode: KeyProtection { protection ?? .passphrase }
    var keyDetails: (name:String, bits:Int?) {
        let type = String(publicKey.prefix { $0 != " " })
        switch type {
        case "ssh-ed25519": return ("Ed25519",256)
        case "ecdsa-sha2-nistp256": return ("ECDSA",256)
        case "ecdsa-sha2-nistp384": return ("ECDSA",384)
        case "ecdsa-sha2-nistp521": return ("ECDSA",521)
        case "ssh-mldsa44-ed25519": return ("ML-DSA-44 + Ed25519",nil)
        case "ssh-mldsa87-p384": return ("ML-DSA-87 + P-384",nil)
        case "ssh-rsa": return ("RSA",rsaBits)
        default: return (type,nil)
        }
    }

    // Read the public modulus so imported keys and existing Keychain records
    // show their actual size without opening the private key.
    private var rsaBits: Int? {
        let fields = publicKey.split(separator:" ",maxSplits:2)
        guard fields.count >= 2, let blob = Data(base64Encoded:String(fields[1])) else { return nil }
        var rest = blob[...]
        func field() -> Data.SubSequence? {
            guard rest.count >= 4 else { return nil }
            let count = rest.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            rest = rest.dropFirst(4)
            guard count <= rest.count else { return nil }
            defer { rest = rest.dropFirst(count) }
            return rest.prefix(count)
        }
        guard let type = field(), type.elementsEqual("ssh-rsa".utf8),
              let exponent = field(), !exponent.isEmpty, let modulus = field(), rest.isEmpty else { return nil }
        let significant = modulus.drop(while:{ $0 == 0 })
        guard let first = significant.first else { return nil }
        return significant.count * 8 - first.leadingZeroBitCount
    }
}

enum Vault {
    static let formats = [String(localized:"Import OpenSSH"), "Ed25519", "ECDSA P-256", "ECDSA P-384", "ECDSA P-521",
                          "RSA 3072", "RSA 4096", "ML-DSA-44 + Ed25519", "ML-DSA-87 + P-384"]
    static func query(_ id: UUID? = nil) -> [String:Any] {
        var q: [String:Any] = [kSecClass as String:kSecClassGenericPassword,
                               kSecAttrService as String:"MothSSH.identities.v1",
                               kSecAttrSynchronizable as String:false]
        if let id { q[kSecAttrAccount as String] = id.uuidString }
        return q
    }
    static func list() throws -> [Identity] {
        var q = query()
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        q[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary,&result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let rows = result as? [[String:Any]] else { throw Failure.storage }
        return try rows.map { item in
            guard let data = item[kSecAttrGeneric as String] as? Data else { throw Failure.storage }
            return try JSONDecoder().decode(Identity.self,from:data)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    static func identity(_ id:UUID) -> Identity? {
        var q = query(id)
        q[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&result) == errSecSuccess,
              let attributes = result as? [String:Any],
              let data = attributes[kSecAttrGeneric as String] as? Data,
              let item = try? JSONDecoder().decode(Identity.self,from:data), item.id == id else { return nil }
        return item
    }

    // Keep biometric secrets separate so listing public identities never prompts.
    private static func biometricQuery(_ id: UUID) -> [String:Any] {
        var q = query(id)
        q[kSecAttrService as String] = "MothSSH.biometric.v1"
        return q
    }

    static func readPassphraseKey(_ id: UUID) -> Data? {
        guard identity(id)?.mode == .passphrase else { return nil }
        return fetch(query(id))
    }

    static func unlock(_ id:UUID) async -> Data? {
        guard !Task.isCancelled, let item = identity(id) else { return nil }
        guard item.mode == .biometric else { return fetch(query(id)) }
        let context = LAContext()
        defer { context.invalidate() }
        context.localizedFallbackTitle = ""
        let reason = String(localized:"Unlock your SSH private key.")
        guard (try? await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                 localizedReason:reason)) == true, !Task.isCancelled else { return nil }
        var q = biometricQuery(id)
        q[kSecUseAuthenticationContext as String] = context
        return fetch(q)
    }

    private static func fetch(_ query:[String:Any]) -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&result) == errSecSuccess else { return nil }
        guard let value = result as? Data, !value.isEmpty else { return nil }
        return value
    }

    static func delete(_ id: UUID) -> Bool {
        #if os(iOS)
        do {try FilesAccount.revokeKeys(id)} catch {return false}
        #endif
        if identity(id)?.mode == .biometric {
            let result = SecItemDelete(biometricQuery(id) as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { return false }
        }
        return SecItemDelete(query(id) as CFDictionary) == errSecSuccess
    }

    enum Failure: Error { case storage, invalid, unavailable }

    private static func prepare(kind:Int, input:Data, original:String, password:String) throws -> (Data,String,String) {
        guard !password.utf8.contains(0), !original.utf8.contains(0), !input.contains(0),
              input.count < 65536, formats.indices.contains(kind) else { throw Failure.invalid }
        var bytes = [UInt8](repeating:0,count:65536)
        defer { bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) } }
        var pub = [UInt8](repeating:0,count:16384)
        var fp = [UInt8](repeating:0,count:128)
        var source = input
        source.append(0)
        defer { source.resetBytes(in:source.indices) }
        let status = source.withUnsafeBytes {
            moth_prepare_identity(UInt8(kind),$0.bindMemory(to:CChar.self).baseAddress!,original,password,&bytes,&pub,&fp)
        }
        guard status == 0 else { throw Failure.invalid }
        return (Data(bytes.prefix { $0 != 0 }),String(cString:pub),String(cString:fp))
    }

    static func encryptedExport(_ item:Identity, password:String) async throws -> Data {
        guard identity(item.id)?.mode == item.mode, var secret = await unlock(item.id) else { throw Failure.storage }
        defer { secret.resetBytes(in:secret.indices) }
        try Task.checkCancellation()
        if item.mode == .passphrase { return secret }
        guard !password.isEmpty else { throw Failure.invalid }
        return try prepare(kind:0,input:secret,original:"",password:password).0
    }

    static func create(kind:Int, name:String, password:String, input:Data,
                       mode:KeyProtection = .passphrase, original:String? = nil) throws -> Identity {
        guard mode != .passphrase || !password.isEmpty else { throw Failure.invalid }
        if mode == .biometric && !KeyProtection.biometry.available { throw Failure.unavailable }
        var (secret,pub,fp) = try prepare(kind:kind,input:input,original:original ?? password,
                                         password:mode == .passphrase ? password : "")
        defer { secret.resetBytes(in:secret.indices) }
        try Task.checkCancellation()
        let item = Identity(name:name,publicKey:pub,fingerprint:fp,protection:mode)
        var q = query(item.id)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecAttrGeneric as String] = try JSONEncoder().encode(item)
        if mode == .biometric {
            guard let acl = SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           .biometryCurrentSet,nil) else { throw Failure.unavailable }
            var protected = biometricQuery(item.id)
            protected[kSecAttrAccessControl as String] = acl
            protected[kSecValueData as String] = secret
            guard SecItemAdd(protected as CFDictionary,nil) == errSecSuccess else { throw Failure.storage }
            q[kSecValueData as String] = Data()
        } else {
            q[kSecValueData as String] = secret
        }
        guard SecItemAdd(q as CFDictionary,nil) == errSecSuccess else {
            if mode == .biometric { SecItemDelete(biometricQuery(item.id) as CFDictionary) }
            throw Failure.storage
        }
        return item
    }
}

struct KeyFile: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents:data) }
}

private struct IdentitySummary: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let item: Identity
    var selected = false

    var body: some View {
        let details = item.keyDetails
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:6) {
                Text(verbatim:item.name).font(.headline).fixedSize(horizontal:false,vertical:true)
                if selected {
                    Image(systemName:"checkmark.circle.fill").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                }
            }
            Group {
                if let bits = details.bits {
                    Text(verbatim:details.name + " · ") + Text("\(bits) bits")
                } else { Text(verbatim:details.name) }
            }.font(.subheadline).foregroundStyle(.secondary)
            ViewThatFits(in:.horizontal) {
                Text(verbatim:item.fingerprint).fixedSize()
                if typeSize.isAccessibilitySize {
                    Text(verbatim:item.fingerprint).fixedSize(horizontal:false,vertical:true)
                } else {
                    VStack(alignment:.leading,spacing:2) {
                        Text(verbatim:String(item.fingerprint.prefix(27)))
                        Text(verbatim:String(item.fingerprint.dropFirst(27)))
                    }.lineLimit(1).minimumScaleFactor(0.5)
                }
            }.font(.caption.monospaced()).foregroundStyle(.secondary)
                .accessibilityElement(children:.ignore)
                .accessibilityLabel(Text(verbatim:item.fingerprint))
        }.multilineTextAlignment(.leading)
    }
}

struct IdentityPicker: View {
    @Environment(\.dismiss) var dismiss
    @State private var items: [Identity] = []
    @State private var adding = false
    @State private var problem = ""
    @State private var deleting: Identity?
    @State private var exporting: Identity?
    @State private var exportPassword = ""
    @State private var exportConfirmation = ""
    @State private var exportJob: Task<Void,Never>?
    @State private var file: KeyFile?
    @State private var fileName = ""
    @State private var saving = false
    var selectedID: UUID? = nil
    var hasTemporaryKey = false
    let choose: ((Identity?) -> Void)?

    func load() {
        do { items = try Vault.list() }
        catch { problem = String(localized:"Unlock this device to access Keychain.") }
    }
    func export(_ data: Data?, name: String) {
        guard let data else { problem = String(localized:"Could not read the key."); return }
        problem = ""
        fileName = name
        file = KeyFile(data)
        saving = true
    }
    func cancelExport() {
        exportJob?.cancel()
        exportJob = nil
        exportPassword = ""
        exportConfirmation = ""
    }
    func exportPrivate(_ item:Identity) {
        guard exportJob == nil else { return }
        let password = exportPassword
        exportPassword = ""; exportConfirmation = ""
        problem = ""
        exportJob = Task {
            let bytes = try? await Vault.encryptedExport(item,password:password)
            guard !Task.isCancelled else { return }
            exportJob = nil
            export(bytes,name:"identity.key")
        }
    }
    var body: some View {
        NavigationStack {
            List {
                if let choose {
                    let passwordSelected = selectedID == nil && !hasTemporaryKey
                    Button { choose(nil); dismiss() } label: {
                        HStack {
                            Label("Use password",systemImage:"lock")
                            Spacer()
                            if passwordSelected { Image(systemName:"checkmark").accessibilityHidden(true) }
                        }.contentShape(Rectangle())
                    }.accessibilityAddTraits(passwordSelected ? .isSelected : [])
                }
                Section("On this device") {
                    ForEach(items) { item in
                        HStack {
                            if let choose {
                                Button { choose(item); dismiss() } label: {
                                    IdentitySummary(item:item,selected:selectedID == item.id)
                                        .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                    .accessibilityAddTraits(selectedID == item.id ? .isSelected : [])
                            } else {
                                IdentitySummary(item:item)
                                Spacer(minLength:0)
                            }
                            Menu {
                                Button("Copy public key") { UIPasteboard.general.string = item.publicKey }
                                Button("Export public key") { export(Data((item.publicKey + "\n").utf8),name:"identity.pub") }
                                Button("Export encrypted private key") { exportPassword = ""; exportConfirmation = ""; exporting = item }
                                Button("Delete",role:.destructive) { deleting = item }
                            } label: {
                                Image(systemName:"ellipsis.circle").frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                            }.accessibilityLabel("Options for \(item.name)")
                        }
                    }
                    Button("Generate or import key",systemImage:"plus") { adding = true }
                }
                Text("Keys stay in this device’s Keychain. Keep an encrypted backup.").font(.footnote)
                if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
            }.disabled(exportJob != nil).navigationTitle("SSH keys")
            .toolbar {
                if exportJob != nil {
                    ToolbarItem(placement:.cancellationAction) {
                        Button("Cancel") { cancelExport() }
                    }
                    ToolbarItem(placement:.confirmationAction) {
                        ProgressView().accessibilityLabel("Preparing key…")
                    }
                } else {
                    ToolbarItem(placement:.confirmationAction) { Button("Done") { dismiss() } }
                }
            }
            .onDisappear { cancelExport() }
            .onAppear { load() }
            .sheet(isPresented:$adding,onDismiss:load) { AddIdentity() }
            .fileExporter(isPresented:$saving, document:file, contentTypes:[.data], defaultFilename:fileName) { result in
                file = nil
                if case .failure = result { problem = String(localized:"Could not export key.") }
            } onCancellation: {
                file = nil
            }
            .alert("Export encrypted private key outside Keychain?",isPresented:Binding(get:{ exporting != nil },set:{ if !$0 { exporting = nil } }),presenting:exporting) { item in
                if item.mode != .passphrase {
                    SecureField("Passphrase",text:$exportPassword)
                    SecureField("Confirm passphrase",text:$exportConfirmation)
                }
                Button("Export \(item.name)") { exportPrivate(item) }
                    .disabled(item.mode != .passphrase && (exportPassword.isEmpty || exportPassword != exportConfirmation))
                Button("Cancel",role:.cancel) { exportPassword = ""; exportConfirmation = "" }
            } message: { item in
                if item.mode != .passphrase { Text("Choose a passphrase for the exported file.") }
            }
            .alert("Delete key from this device?",isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting = nil } }),presenting:deleting) { item in
                Button("Delete",role:.destructive) {
                    if !Vault.delete(item.id) { problem = String(localized:"Could not delete key.") }
                    load()
                }
                Button("Cancel",role:.cancel) {}
            } message: { item in Text("Deleting \(item.name) cannot be undone. It does not revoke access on servers.") }
        }
    }
}

struct AddIdentity: View {
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var kind = 1
    @State private var mode = KeyProtection.biometric
    @State private var original = ""
    private var valid: Bool {
        guard !busy, !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              kind != 0 || !input.isEmpty else { return false }
        switch mode {
        case .biometric: return KeyProtection.biometry.available
        case .keychain: return true
        case .passphrase: return !password.isEmpty && password == confirmation
        }
    }
    @State private var password = ""
    @State private var confirmation = ""
    @State private var picking = false
    @State private var input = Data()
    @State private var problem = ""
    @State private var generating = false
    @State private var fileJob: Task<Void,Never>?
    private var busy: Bool { generating || fileJob != nil }
    @State private var job: Task<Identity,Error>?
    private var family: Int {
        switch kind {
        case 2...4: 2
        case 5...6: 5
        default: kind
        }
    }

    var body: some View {
        NavigationStack {
            editor
        }.interactiveDismissDisabled(busy)
        .onDisappear {
            fileJob?.cancel()
            fileJob = nil
            clearImport()
            password = ""
            confirmation = ""
        }
    }

    private func clearImport() {
        original = ""
        input.resetBytes(in:input.indices)
        input = Data()
    }

    private var editor: some View {
            Form {
                TextField("Key name",text:$name)
                Picker("Type",selection:Binding(get:{ family },set:{ kind = $0 })) {
                    ForEach([0,1,2,5,7,8],id:\.self) { i in
                        Text(verbatim:i == 2 ? "ECDSA" : i == 5 ? "RSA" : Vault.formats[i]).tag(i)
                    }
                }
                if family == 2 || family == 5 {
                    Picker("Key length",selection:$kind) {
                        ForEach(family == 2 ? [2,3,4] : [5,6],id:\.self) { i in
                            let bits = [0,256,256,384,521,3072,4096][i]
                            Text("\(bits) bits").tag(i)
                        }
                    }
                } else if kind != 0 {
                    LabeledContent("Key length") {
                        if kind == 1 { Text("\(256) bits") }
                        else { Text("Fixed by the algorithm") }
                    }
                }
                if kind == 0 {
                    Button(input.isEmpty ? "Choose OpenSSH private key" : "Change file") { picking = true }
                    SecureField("Original passphrase, if needed",text:$original)
                }
                Section {
                    Picker("Key protection",selection:$mode) {
                        ForEach(KeyProtection.allCases,id:\.self) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                    if mode == .passphrase {
                        SecureField("Passphrase",text:$password)
                        SecureField("Confirm passphrase",text:$confirmation)
                        if !confirmation.isEmpty && password != confirmation { Text("Passphrases differ.").foregroundStyle(.orange) }
                    }
                } footer: {
                    switch mode {
                    case .biometric:
                        if KeyProtection.biometry.available {
                            Text("Changing biometric enrolment can make this key inaccessible. Keep an encrypted backup.")
                        } else {
                            Text("Biometrics unavailable. Choose another protection method.").foregroundStyle(.orange)
                        }
                    case .keychain: Text("Anyone using your unlocked device can use this key.")
                    case .passphrase: Text("Private keys are encrypted with your passphrase and stored in this device’s Keychain. Keep a backup.")
                    }
                }
                .onChange(of:mode) { password = ""; confirmation = ""; problem = "" }
                .onChange(of:kind) { clearImport(); problem = "" }
                if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
            }.disabled(busy).navigationTitle("Add key")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("Cancel") {
                        if let job { job.cancel() }
                        else { fileJob?.cancel(); dismiss() }
                    }
                }
                ToolbarItem(placement:.confirmationAction) {
                    if busy {
                        if kind == 0 { Text("Preparing key…") }
                        else { Text("Generating key…") }
                    } else {
                        Button(kind == 0 ? "Import" : "Generate") {
                            generating = true
                            let work = Task.detached(priority:.userInitiated) { [kind,name,password,input,mode,original] in
                                try Vault.create(kind:kind,name:name,password:password,input:kind == 0 ? input : Data(),mode:mode,original:original)
                            }
                            job = work
                            Task {
                                defer { generating = false; job = nil }
                                do {
                                    _ = try await work.value
                                    password = ""; confirmation = ""; original = ""
                                    dismiss()
                                }
                                catch is CancellationError { dismiss() }
                                catch Vault.Failure.unavailable { problem = String(localized:"Biometrics unavailable. Choose another protection method.") }
                                catch Vault.Failure.storage { problem = String(localized:"Could not save to Keychain.") }
                                catch { problem = String(localized:"Check the key format and passphrase.") }
                            }
                        }.disabled(!valid)
                    }
                }
            }
            .fileImporter(isPresented:$picking,allowedContentTypes:[.data]) { result in
                guard let url = try? result.get() else { return }
                clearImport()
                problem = ""
                fileJob = Task { @MainActor in
                    let data = try? await KeyFileInput.stored.load(url)
                    guard !Task.isCancelled else { return }
                    fileJob = nil
                    guard kind == 0 else { return }
                    guard let data else {
                        problem = String(localized:"Choose an OpenSSH key smaller than 64 KB.")
                        return
                    }
                    input = data
                }
            }
    }
}

enum InstallStatus {
    case working, installed, present, failed
}

struct InstallPublicKey: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var wire: Wire
    @State private var items = [Identity]()
    @State private var selected: UUID?
    @State private var confirmation = false
    @State private var generation: UUID?
    @State private var adding = false
    @State private var loadFailed = false

    private func load() {
        do {
            items = try Vault.list()
            selected = items.count == 1 ? items[0].id : nil
            loadFailed = false
        } catch { loadFailed = true }
    }

    var body: some View {
        NavigationStack {
            List {
                if let host = wire.sshTarget {
                    Section("SSH host") {
                        Text(verbatim:host.title).font(.body.monospaced()).textSelection(.enabled)
                        Text(verbatim:host.pin).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                if let status = wire.installation {
                    Section {
                        switch status {
                        case .working: ProgressView("Installing public key…")
                        case .installed: Label("Public key installed.",systemImage:"checkmark.circle")
                        case .present: Label("This public key is already present.",systemImage:"checkmark.circle")
                        case .failed: Text("Could not confirm installation. Check the connection and remote file permissions.").foregroundStyle(.orange)
                        }
                    }
                }
                Section("SSH keys") {
                    if loadFailed { Text("Unlock this device to access Keychain.") }
                    ForEach(items) { item in
                        Button {
                            selected = item.id
                            wire.installation = nil
                        } label: {
                            HStack {
                                IdentitySummary(item:item)
                                Spacer()
                                Image(systemName:selected == item.id ? "checkmark.circle.fill" : "circle")
                            }
                        }.accessibilityAddTraits(selected == item.id ? .isSelected : [])
                    }
                    Button("Generate or import key",systemImage:"plus") { adding = true }
                }.disabled(wire.installation == .working)
                if let key = items.first(where:{ $0.id == selected }), let host = wire.sshTarget {
                    Button("Install public key",systemImage:"key.fill") { confirmation = true }
                        .disabled(!wire.ready || generation != wire.generation || wire.installation == .working ||
                                  wire.installation == .installed || wire.installation == .present)
                        .alert("Install public key",isPresented:$confirmation) {
                            Button("Install public key") {
                                if let generation { wire.installPublicKey(key,on:generation) }
                            }
                            Button("Cancel",role:.cancel) {}
                        } message: {
                            Text(verbatim:String(localized:"Add this public key to ~/.ssh/authorized_keys for the account below?") +
                                "\n\n\(host.title)\n\(key.name)\n\(key.fingerprint)")
                        }
                }
            }
            .navigationTitle("Install public key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.disabled(wire.installation == .working) }
            .onAppear { if generation == nil { generation = wire.generation; load() } }
            .sheet(isPresented:$adding,onDismiss:{ wire.installation = nil; load() }) { AddIdentity() }
        }
        .interactiveDismissDisabled(wire.installation == .working)
    }
}
