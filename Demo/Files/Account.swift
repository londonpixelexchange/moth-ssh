import Foundation
import Security
import LocalAuthentication
import FileProvider
import MothSSH

struct FilesAccount:Codable,Equatable {
    let id:UUID
    let host:String
    let port:UInt16
    let user:String
    let pin:String
    let policy:UInt8
    let password:String
    // Invalidate Files access when the saved authentication choice changes.
    var terminalIdentityID:UUID?
    // Only the grant identifier is encoded here. Key bytes have their own access control.
    var keyGrant:UUID?
    var filesIdentityID:UUID?
    var biometric:Bool?
    // Earlier grants used the terminal identity. Keep them readable and revocable.
    var grantedIdentity:UUID? {keyGrant == nil ? nil : (filesIdentityID ?? terminalIdentityID)}

    enum Unlock:String {
        case opened, blocked, interactionUnavailable, missing, cancelled

        init(_ status:OSStatus) {
            switch status {
            case errSecSuccess: self = .opened
            case errSecInteractionNotAllowed,errSecInteractionRequired: self = .interactionUnavailable
            case errSecItemNotFound: self = .missing
            case errSecUserCanceled: self = .cancelled
            default: self = .blocked
            }
        }
    }

    static func keyQuery(_ identity:UUID,_ grant:UUID?=nil)->[String:Any] {
        var q=query(identity)
        q[kSecAttrService as String]="MothSSH.Files.Key."+identity.uuidString
        q[kSecAttrAccount as String]=grant?.uuidString
        return q
    }
    static func revokeKeys(_ identity:UUID,_ grant:UUID?=nil) throws {
        let status=SecItemDelete(keyQuery(identity,grant) as CFDictionary)
        guard status==errSecSuccess || status==errSecItemNotFound else {throw CocoaError(.fileWriteUnknown)}
    }
    func storeKey(_ data:Data) throws {
        guard let filesIdentityID,let keyGrant else {throw NSFileProviderError(.notAuthenticated)}
        var q=Self.keyQuery(filesIdentityID,keyGrant)
        guard biometric != true else {throw NSFileProviderError(.notAuthenticated)}
        q[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecValueData as String]=data
        guard SecItemAdd(q as CFDictionary,nil)==errSecSuccess else {throw CocoaError(.fileWriteUnknown)}
    }
    private func key(_ context:LAContext) throws -> Data {
        guard let keyGrant else {return Data()}
        guard let grantedIdentity else {throw NSFileProviderError(.notAuthenticated)}
        var q=Self.keyQuery(grantedIdentity,keyGrant)
        q[kSecReturnData as String]=true
        q[kSecUseAuthenticationContext as String]=context
        var result:CFTypeRef?
        let status=SecItemCopyMatching(q as CFDictionary,&result)
        let unlocked=status==errSecSuccess && (result as? Data)?.isEmpty==false
        // Report the outcome of the extension's own Keychain request without logging paths or keys.
        let reason=Unlock(!unlocked && status==errSecSuccess ? errSecAuthFailed : status)
        record(reason)
        guard unlocked,let data=result as? Data else {throw NSFileProviderError(.notAuthenticated)}
        return data
    }

    func record(_ reason:Unlock) {
        guard let keyGrant else {return}
        let outcome=keyGrant.uuidString+"-"+reason.rawValue
        let values=[kSecAttrComment as String:outcome]
        SecItemUpdate(Self.query(id) as CFDictionary,values as CFDictionary)
    }

    static func group(_ bundle:String)->String {
        "group." + (bundle.hasSuffix(".files") ? bundle : bundle+".files")
    }
    static func query(_ id:UUID)->[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrAccessGroup as String:group(Bundle.main.bundleIdentifier!),
         kSecAttrService as String:"MothSSH.SFTP.v1",
         kSecAttrAccount as String:id.uuidString,
         kSecAttrSynchronizable as String:false]
    }
    private static func attributes(_ id:UUID) throws -> [String:Any] {
        var q=query(id)
        q[kSecReturnAttributes as String]=true
        var result:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&result)==errSecSuccess,
              let attributes=result as? [String:Any] else {throw NSFileProviderError(.notAuthenticated)}
        return attributes
    }
    static func refreshAnchor(_ id:UUID) throws -> NSFileProviderSyncAnchor {
        let attributes=try attributes(id)
        return NSFileProviderSyncAnchor(attributes[kSecAttrGeneric as String] as? Data ?? Data([1]))
    }
    func keyOutcome() -> Unlock? {
        guard let keyGrant,let attributes=try? Self.attributes(id),
              let status=attributes[kSecAttrComment as String] as? String else {return nil}
        let prefix=keyGrant.uuidString+"-"
        guard status.hasPrefix(prefix) else {return nil}
        return Unlock(rawValue:String(status.dropFirst(prefix.count)))
    }
    func save() throws {
        var q=Self.query(id)
        let values=[kSecValueData as String:try JSONEncoder().encode(self)]
        let status=SecItemUpdate(q as CFDictionary,values as CFDictionary)
        if status==errSecSuccess {return}
        guard status==errSecItemNotFound else {throw CocoaError(.fileWriteUnknown)}
        q[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q.merge(values) {_,new in new}
        guard SecItemAdd(q as CFDictionary,nil)==errSecSuccess else {throw CocoaError(.fileWriteUnknown)}
    }
    static func remove(_ id:UUID) throws {
        if let account=try? load(id),let identity=account.grantedIdentity,let grant=account.keyGrant {
            try revokeKeys(identity,grant)
        }
        let status=SecItemDelete(query(id) as CFDictionary)
        guard status==errSecSuccess || status==errSecItemNotFound else {throw CocoaError(.fileWriteUnknown)}
    }
    static func load(_ id:UUID) throws -> Self {
        guard let account=try loadIfPresent(id) else {throw NSFileProviderError(.notAuthenticated)}
        return account
    }
    static func loadIfPresent(_ id:UUID) throws -> Self? {
        var q=query(id)
        q[kSecReturnData as String]=true
        var result:CFTypeRef?
        let status=SecItemCopyMatching(q as CFDictionary,&result)
        if status==errSecItemNotFound {return nil}
        guard status==errSecSuccess,let data=result as? Data,
              let account=try? JSONDecoder().decode(Self.self,from:data),account.id==id else {
            throw NSFileProviderError(.notAuthenticated)
        }
        return account
    }

    private func connect(_ key:Data) throws -> OpaquePointer {
        guard port>0,policy<=2,!pin.isEmpty,!user.isEmpty,!host.isEmpty,
              keyGrant == nil ? (key.isEmpty && !password.isEmpty && policy<2) :
                  (grantedIdentity != nil && password.isEmpty && !key.isEmpty && key.count<65536 && !key.contains(0)),
              [host,user,pin,password].allSatisfy({!$0.utf8.contains(0)}) else {throw NSFileProviderError(.notAuthenticated)}
        let options=MothOptions(keepalive:0,et_port:0,transport:4,tmux_mode:0)
        var terminated=key
        terminated.append(0)
        defer {terminated.resetBytes(in:terminated.indices)}
        let handle:OpaquePointer?=host.withCString { h in user.withCString { u in pin.withCString { p in
            password.withCString { secret in terminated.withUnsafeBytes { raw in
                var endpoint=MothEndpoint(host:h,user:u,pin:p,password:secret,identity:raw.bindMemory(to:CChar.self).baseAddress!,port:port,policy:policy)
                return moth_open_route(&endpoint,1,options,"",80,24)
            }}
        }}}
        guard let handle else {throw NSFileProviderError(.serverUnreachable)}
        return handle
    }

    func read(_ components:[String],listing:Bool,context:LAContext=LAContext(),testingKey:Data?=nil) async throws -> Data {
        #if MOTH_FILES
        if biometric==true {
            return try await OpenSessions.shared.read(self,components,listing:listing)
        }
        #endif
        var secret=try testingKey ?? key(context)
        defer {secret.resetBytes(in:secret.indices)}
        let session=try await start(secret)
        return try await session.read(components,listing:listing)
    }

    func start(_ secret:Data) async throws -> Session {
        try Task.checkCancellation()
        let handle=try connect(secret)
        let session=Session(handle)
        let deadline=ContinuousClock.now.advanced(by:.seconds(110))
        var bytes=[UInt8](repeating:0,count:16384)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now<deadline else {throw NSFileProviderError(.serverUnreachable)}
            var length=0
            let event=moth_poll(handle,&bytes,&length)
            if event==5 {break}
            if [2,3,-3,-4,-5].contains(event) {throw NSFileProviderError(.notAuthenticated)}
            if event<0 {throw NSFileProviderError(.serverUnreachable)}
            if event==0 {try await Task.sleep(for:.milliseconds(40))}
        }
        return session
    }

    final class Session {
        private let handle:OpaquePointer
        init(_ handle:OpaquePointer) {self.handle=handle}
        deinit {moth_close(handle)}
        func read(_ components:[String],listing:Bool) async throws -> Data {
            defer {withExtendedLifetime(self) {}}
            try Task.checkCancellation()
            let deadline=ContinuousClock.now.advanced(by:.seconds(110))
            guard components.allSatisfy(RemoteEntry.valid),listing || !components.isEmpty else {
                throw NSFileProviderError(.noSuchItem)
            }
            let path=Array((components.isEmpty ? "." : "./"+components.joined(separator:"/")).utf8)
            guard path.count<=4096 else {throw NSFileProviderError(.noSuchItem)}
            guard let job=moth_sftp_start(handle,listing ? 3 : 1,path,path.count,nil,0) else {
                throw NSFileProviderError(.serverUnreachable)
            }
            defer {moth_sftp_free(job)}
            let capacity=listing ? 4096*269 : RemoteEntry.limit
            var result=Data(count:capacity)
            while ContinuousClock.now<deadline {
                try Task.checkCancellation()
                let n=result.withUnsafeMutableBytes {
                    moth_sftp_poll(job,$0.bindMemory(to:UInt8.self).baseAddress,capacity)
                }
                if n == -1 {try await Task.sleep(for:.milliseconds(50));continue}
                guard n>=0 else {throw CocoaError(.fileReadUnknown)}
                result.count=Int(n)
                return result
            }
            throw NSFileProviderError(.serverUnreachable)
        }
    }
}


// This service is restricted to the domain manager. Only a grant identifier
// and a one-time login are accepted. The endpoint comes from the saved account.
@objc(MothFilesUnlock) protocol FilesUnlock {
    func open(_ grant:String,generation:Data,key:Data,reply:@escaping (Bool)->Void)
}
let unlockName=NSFileProviderServiceName("dev.getmoth.ssh.files.unlock")

#if MOTH_FILES
private actor OpenSessions {
    static let shared=OpenSessions()
    private struct Lease {
        let grant:UUID
        let generation:Data
        let session:FilesAccount.Session
        let expiry:ContinuousClock.Instant
    }
    private var leases=[UUID:Lease]()
    private var reading=Set<UUID>()

    func open(_ login:FilesAccount,generation:Data,key:Data) async throws {
        guard let grant=login.keyGrant,login.biometric==true,
              try FilesAccount.refreshAnchor(login.id).rawValue==generation else {throw NSFileProviderError(.notAuthenticated)}
        let session=try await login.start(key)
        _=try await session.read([],listing:true)
        guard try FilesAccount.load(login.id)==login,
              try FilesAccount.refreshAnchor(login.id).rawValue==generation else {throw NSFileProviderError(.notAuthenticated)}
        let expiry=ContinuousClock.now.advanced(by:.seconds(300))
        leases[login.id]=Lease(grant:grant,generation:generation,session:session,expiry:expiry)
        Task { [id=login.id] in
            try? await Task.sleep(until:expiry,clock:.continuous)
            if leases[id]?.expiry==expiry {leases[id]=nil}
        }
    }

    func read(_ login:FilesAccount,_ path:[String],listing:Bool) async throws -> Data {
        // The Rust transport has a single pending request slot.
        while reading.contains(login.id) {try await Task.sleep(for:.milliseconds(25))}
        reading.insert(login.id)
        defer {reading.remove(login.id)}
        guard let lease=leases[login.id],lease.grant==login.keyGrant,lease.expiry > .now,
              try FilesAccount.refreshAnchor(login.id).rawValue==lease.generation else {
            throw NSFileProviderError(.notAuthenticated)
        }
        let result=try await lease.session.read(path,listing:listing)
        guard leases[login.id]?.session === lease.session,lease.expiry > .now,
              try FilesAccount.refreshAnchor(login.id).rawValue==lease.generation else {
            throw NSFileProviderError(.notAuthenticated)
        }
        return result
    }
}

private final class UnlockSource:NSObject,NSFileProviderServiceSource,NSXPCListenerDelegate,FilesUnlock {
    let serviceName=unlockName
    @objc(isRestricted) var isRestricted:Bool {true}
    private let listener=NSXPCListener.anonymous()
    let id:UUID
    init(_ id:UUID) {
        self.id=id
        super.init()
        listener.delegate=self
        listener.resume()
    }
    deinit {listener.invalidate()}
    func makeListenerEndpoint() throws -> NSXPCListenerEndpoint {listener.endpoint}
    func listener(_ listener:NSXPCListener,shouldAcceptNewConnection connection:NSXPCConnection)->Bool {
        connection.exportedInterface=NSXPCInterface(with:FilesUnlock.self)
        connection.exportedObject=self
        connection.resume()
        return true
    }
    func open(_ grant:String,generation:Data,key:Data,reply:@escaping (Bool)->Void) {
        Task {
            do {
                let login=try FilesAccount.load(id)
                guard login.keyGrant?.uuidString==grant else {reply(false);return}
                try await OpenSessions.shared.open(login,generation:generation,key:key)
                reply(true)
            } catch {reply(false)}
        }
    }
}

extension Provider:NSFileProviderServicing {
    func supportedServiceSources(for itemIdentifier:NSFileProviderItemIdentifier,
            completionHandler:@escaping ([NSFileProviderServiceSource]?,Error?)->Void)->Progress {
        let progress=Progress(totalUnitCount:1)
        if itemIdentifier == .rootContainer,let id=UUID(uuidString:domain.identifier.rawValue) {
            let service=unlockService.withLock { value -> NSFileProviderServiceSource in
                if let value {return value}
                let source=UnlockSource(id)
                value=source
                return source
            }
            completionHandler([service],nil)
        } else {completionHandler([],nil)}
        progress.completedUnitCount=1
        return progress
    }
}
#endif

#if !MOTH_FILES && os(iOS)
import SwiftUI
import UIKit

extension FilesAccount {
    init?(host item:Host,password:String,keyGrant:UUID?=nil,filesIdentityID:UUID?=nil,biometric:Bool?=nil) {
        let address=item.address
        guard address.filesIssue == nil,
              keyGrant == nil ? (!password.isEmpty && address.policy<2 && filesIdentityID == nil) : ((filesIdentityID ?? address.identityID) != nil && password.isEmpty),
              !password.utf8.contains(0),password.utf8.count<=4096,
              let port=UInt16(address.port) else {return nil}
        self.init(id:item.id,host:address.target.connectionHost,port:port,user:address.user,
                  pin:address.pin,policy:UInt8(address.policy),password:password,terminalIdentityID:address.identityID,keyGrant:keyGrant,filesIdentityID:filesIdentityID,biometric:biometric)
    }

    @MainActor static func revokeChanged(_ library:Library) async {
        guard library.loaded,let domains=try? await NSFileProviderManager.domains() else {return}
        for domain in domains {
            guard let id=UUID(uuidString:domain.identifier.rawValue),
                  let login=try? load(id) else {continue}
            if let host=library.hosts.first(where:{$0.id==id}),FilesAccount(host:host,password:login.password,keyGrant:login.keyGrant,filesIdentityID:login.filesIdentityID,biometric:login.biometric)==login,
               login.keyGrant == nil || login.grantedIdentity.flatMap(Vault.identity) != nil {continue}
            try? remove(id)
            try? await NSFileProviderManager.remove(domain)
        }
    }
}

struct FilesSettings:View {
    let host:Host
    @EnvironmentObject private var library:Library
    @Environment(\.dismiss) private var dismiss

    var body:some View {
        if let current=library.hosts.first(where:{$0.id==host.id}) {
            FilesAccessForm(host:current).id(current.address)
        } else {
            Button("Close") {dismiss()}
        }
    }
}

private struct FilesAccessForm:View {
    let host:Host
    @EnvironmentObject private var library:Library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var password=""
    @State private var domain:NSFileProviderDomain?
    @State private var busy=true
    @State private var failed=false
    @State private var openFailed=false
    @State private var operation:Task<Void,Never>?

    @State private var currentKey:UUID?
    @State private var outcome:FilesAccount.Unlock?
    @State private var keys=[Identity]()
    @State private var selectedKey:UUID?

    private func unlock(_ manager:NSFileProviderManager,login:FilesAccount,generation:Data,key:Data) async throws {
        guard let grant=login.keyGrant else {throw NSFileProviderError(.notAuthenticated)}
        let service:NSFileProviderService=try await withCheckedThrowingContinuation { continuation in
            manager.getService(named:unlockName,for:.rootContainer) { service,error in
                if let service {continuation.resume(returning:service)}
                else {continuation.resume(throwing:error ?? NSFileProviderError(.notAuthenticated))}
            }
        }
        let connection=try await service.fileProviderConnection()
        defer {connection.invalidate()}
        connection.remoteObjectInterface=NSXPCInterface(with:FilesUnlock.self)
        connection.resume()
        try Task.checkCancellation()
        guard phase == .active,library.hosts.contains(host),try FilesAccount.load(host.id)==login else {throw CancellationError()}
        let success:Bool=try await withCheckedThrowingContinuation { continuation in
            let proxy=connection.remoteObjectProxyWithErrorHandler {error in continuation.resume(throwing:error)}
            guard let service=proxy as? FilesUnlock else {
                continuation.resume(throwing:NSFileProviderError(.notAuthenticated))
                return
            }
            service.open(grant.uuidString,generation:generation,key:key) {continuation.resume(returning:$0)}
        }
        guard success else {throw NSFileProviderError(.notAuthenticated)}
    }

    private func refresh(_ domain:NSFileProviderDomain,verified:Data?=nil) async throws {
        guard let manager=NSFileProviderManager(for:domain) else {throw CocoaError(.fileReadUnknown)}
        var login=try FilesAccount.load(host.id)
        var secret=Data()
        defer {secret.resetBytes(in:secret.indices)}
        if let identity=login.grantedIdentity,Vault.identity(identity)?.mode == .biometric {
            guard let key=await (verified == nil ? Vault.unlock(identity) : verified) else {throw CancellationError()}
            secret=key
            try Task.checkCancellation()
            guard library.hosts.contains(host),phase == .active,try FilesAccount.load(host.id)==login else {throw CancellationError()}
            if login.biometric != true {
                login.filesIdentityID=identity
                login.biometric=true
                try login.save()
            }
        }
        // Advance the working set on explicit refresh or credential changes.
        let generation=Data(UUID().uuidString.utf8)
        let values=[kSecAttrGeneric as String:generation]
        guard SecItemUpdate(FilesAccount.query(host.id) as CFDictionary,values as CFDictionary)==errSecSuccess
            else {throw NSFileProviderError(.notAuthenticated)}
        if login.biometric==true {
            guard !secret.isEmpty else {throw NSFileProviderError(.notAuthenticated)}
            try await unlock(manager,login:login,generation:generation,key:secret)
        }
        try await manager.signalErrorResolved(NSFileProviderError(.notAuthenticated))
        try await manager.signalErrorResolved(NSFileProviderError(.serverUnreachable))
        try await manager.signalEnumerator(for:.workingSet)
    }

    private func openInFiles(_ domain:NSFileProviderDomain) async throws {
        if biometricLogin {try await refresh(domain)}
        try Task.checkCancellation()
        guard let manager=NSFileProviderManager(for:domain) else {throw CocoaError(.fileReadUnknown)}
        let folder=try? await manager.getUserVisibleURL(for:.rootContainer)
        try Task.checkCancellation()
        guard phase == .active,library.hosts.contains(host) else {throw CancellationError()}
        if let folder,folder.isFileURL,folder.startAccessingSecurityScopedResource() {
            defer {folder.stopAccessingSecurityScopedResource()}
            // Pass only the local folder path, never a bookmark, query or SSH address.
            var target=URLComponents()
            target.scheme="shareddocuments"
            target.host=""
            target.path=folder.path
            if let url=target.url,await UIApplication.shared.open(url) {return}
        }
        guard let files=URL(string:"shareddocuments://"),await UIApplication.shared.open(files) else {
            openFailed=true
            return
        }
    }

    private func replace(_ login:FilesAccount,previous:FilesAccount?) throws {
        guard try FilesAccount.loadIfPresent(host.id)==previous else {throw CancellationError()}
        try login.save()
        if let identity=previous?.grantedIdentity,let grant=previous?.keyGrant {
            do {try FilesAccount.revokeKeys(identity,grant)}
            catch {try previous?.save();throw error}
        }
    }

    private func authorise(_ identity:Identity?=nil) {
        let grant=identity.map {_ in UUID()}
        guard let login=FilesAccount(host:host,password:identity == nil ? password : "",keyGrant:grant,filesIdentityID:identity?.id,biometric:identity?.mode == .biometric ? true : nil) else {return}
        run {
            guard library.hosts.contains(host),phase == .active else {throw CancellationError()}
            let previous=try FilesAccount.loadIfPresent(host.id)
            var verified=Data()
            defer {verified.resetBytes(in:verified.indices)}
            if let identity,let grant {
                guard identity.mode != .passphrase,
                      let current=Vault.identity(identity.id),current.mode==identity.mode,
                      var key=await Vault.unlock(identity.id) else {throw NSFileProviderError(.notAuthenticated)}
                defer {key.resetBytes(in:key.indices)}
                _=try await login.read([],listing:true,testingKey:key)
                try Task.checkCancellation()
                guard library.hosts.contains(host),phase == .active,
                      Vault.identity(identity.id)?.mode==identity.mode else {throw CancellationError()}
                if identity.mode == .biometric {verified=key} else {try login.storeKey(key)}
                do {try replace(login,previous:previous)}
                catch {try? FilesAccount.revokeKeys(identity.id,grant);throw error}
            } else {
                _=try await login.read([],listing:true)
                try Task.checkCancellation()
                guard library.hosts.contains(host),phase == .active else {throw CancellationError()}
                try replace(login,previous:previous)
            }
            currentKey=login.grantedIdentity
            selectedKey=nil
            password=""
            outcome=nil
            if let domain {
                try await refresh(domain,verified:verified)
            } else {
                let added=NSFileProviderDomain(identifier:.init(rawValue:host.id.uuidString),displayName:host.name)
                do {try await NSFileProviderManager.add(added)}
                catch {try? FilesAccount.remove(host.id);throw error}
                self.domain=added
                if login.biometric==true {try await refresh(added,verified:verified)}
            }
            await FilesAccount.revokeChanged(library)
        }
    }

    private var biometricLogin:Bool {keys.contains {$0.id==currentKey && $0.mode == .biometric}}

    @ViewBuilder private var keyAccess:some View {
        Section("Files login") {
            if let currentKey {
                LabeledContent("SSH key",value:keys.first {$0.id==currentKey}?.name ?? "—")
                if biometricLogin {
                    Text("Face ID or Touch ID unlocks a read-only session for up to five minutes.")
                } else {
                    switch outcome {
                    case .opened: Text("Files unlocked the SSH key.")
                    case .interactionUnavailable: Text("Files couldn’t show the authentication prompt. Open SFTP in Moth to browse this server.")
                    case .missing: Text("The key is unavailable to Files. Choose another Files login.")
                    case .cancelled: Text("Authentication was cancelled.")
                    case .blocked: Text("Files couldn’t unlock this key. Choose another Files login.")
                    case nil: Text("Waiting for Files to request the SSH key.")
                    }
                }
            } else if domain != nil {
                Label("Using password",systemImage:"checkmark")
            }
            if let key=keys.first(where:{$0.id==host.address.identityID && $0.mode == .biometric && $0.id != currentKey}) {
                LabeledContent("SSH key",value:key.name)
                Text("Unlock in Moth to start a read-only session in Files for up to five minutes.")
                Button("Use terminal SSH key for Files") {authorise(key)}
            }
            let choices=keys.filter {$0.mode == .keychain && $0.id != currentKey}
            if !choices.isEmpty {
                Picker("SSH key for Files",selection:$selectedKey) {
                    Text("Choose a key").tag(nil as UUID?)
                    ForEach(choices) {key in Text(verbatim:key.name).tag(Optional(key.id))}
                }
                if let key=choices.first(where:{$0.id==selectedKey}) {
                    Text(verbatim:key.fingerprint).font(.caption.monospaced())
                    Text("Files will keep a copy of this key in the device Keychain and can use it while the device is unlocked.")
                    Button("Use SSH key for Files") {authorise(key)}
                }
            }
        }
        if host.address.policy<2 && (domain==nil || currentKey != nil) {
            Section {
                DisclosureGroup("Use password for Files") {
                    SecureField("Password",text:$password).textContentType(.password)
                    Button("Use password for Files") {authorise()}
                        .disabled(FilesAccount(host:host,password:password) == nil)
                }
            } footer:{
                Text("The password stays in this device’s Keychain. Changing the Files login leaves your terminal login unchanged.")
            }
        }
    }

    private func run(_ action:@escaping @MainActor () async throws -> Void) {
        busy=true
        operation=Task {
            defer {busy=false;operation=nil;password=""}
            do {try await action()}
            catch is CancellationError {}
            catch { if !Task.isCancelled {failed=true} }
        }
    }
    var body:some View {
        NavigationStack {
            Form {
                Section("Server") {
                    Text(verbatim:host.endpoint)
                    Text(verbatim:host.address.pin).font(.caption.monospaced())
                    if let domain {
                        Button("Open in Files",systemImage:"folder") {
                            run {try await openInFiles(domain)}
                        }
                    }
                }
                if let domain {
                    keyAccess
                    Text("In Files, open Browse and enable Moth SSH under Locations using Edit.")
                    if !biometricLogin {Button("Refresh in Files") {
                        run {
                            try await refresh(domain)
                            dismiss()
                        }
                    }
                    }
                    Button("Remove from Files",role:.destructive) {
                        run {
                            try FilesAccount.remove(host.id)
                            try await NSFileProviderManager.remove(domain)
                            self.domain=nil
                            dismiss()
                        }
                    }
                } else if let issue=host.address.filesIssue {
                    switch issue {
                    case .transport:
                        Text("Files requires a saved SSH server.")
                    case .jumpHosts:
                        Text("Files can’t connect through jump hosts. Browse files in your terminal session instead.")
                    case .authentication:
                        Text("Choose a compatible SSH key for this server to use post-quantum authentication.")
                    case .invalidSettings:
                        Text("Check the connection settings for this saved server before adding it to Files.")
                    case .missingPin:
                        Text("Open this saved server and verify its host key before adding it to Files.")
                    }
                } else {
                    keyAccess
                    Text("Files can browse your SFTP home folder and download files up to 8 MiB. Access is read-only. Files may keep local copies.")
                }
            }
            .navigationTitle("Files").navigationBarTitleDisplayMode(.inline)
            .disabled(busy)
            .overlay { if busy {ProgressView()} }
            .toolbar {ToolbarItem(placement:.cancellationAction) {Button("Cancel"){dismiss()}}}
            .task {
                defer {busy=false}
                do {
                    domain=try await NSFileProviderManager.domains().first{$0.identifier.rawValue==host.id.uuidString}
                    let login=try? FilesAccount.load(host.id)
                    keys=(try? Vault.list()) ?? []
                    currentKey=login?.grantedIdentity
                    outcome=login?.keyOutcome()
                }
                catch {failed=true}
            }
            .alert("Couldn’t open Files.",isPresented:$openFailed){Button("OK"){}}
            .alert("Couldn’t update Files access.",isPresented:$failed){Button("OK"){}}
        }
        .onChange(of:phase) {
            if phase == .background {password="";operation?.cancel()}
            if phase == .active && currentKey != nil {outcome=(try? FilesAccount.load(host.id))?.keyOutcome()}
        }
        .onDisappear {password="";operation?.cancel()}
    }
}
#endif
