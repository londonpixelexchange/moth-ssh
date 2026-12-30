import FileProvider
import LocalAuthentication
import os
import UniformTypeIdentifiers
import Foundation

private typealias ID=NSFileProviderItemIdentifier

private final class Entry:NSObject, NSFileProviderItem {
    let path:[String]
    let info:RemoteEntry

    init(_ path:[String],_ info:RemoteEntry) {self.path=path;self.info=info}
    static func key(_ parts:[String])->ID {
        parts.isEmpty ? .rootContainer : ID("entry-"+Data(parts.joined(separator:"/").utf8).base64EncodedString())
    }
    static func components(_ id:ID) throws -> [String] {
        if id == .rootContainer {return []}
        guard id.rawValue.count<=5600,id.rawValue.hasPrefix("entry-"),
              let bytes=Data(base64Encoded:String(id.rawValue.dropFirst(6))),
              bytes.count<=4094 else {throw NSFileProviderError(.noSuchItem)}
        let parts=try bytes.split(separator:47,omittingEmptySubsequences:false).map { part -> String in
            guard let name=String(data:part,encoding:.utf8),RemoteEntry.valid(name),name.utf8.first != 46,
                  !name.utf8.contains(58) else {throw NSFileProviderError(.noSuchItem)}
            return name
        }
        guard !parts.isEmpty,key(parts)==id else {throw NSFileProviderError(.noSuchItem)}
        return parts
    }
    var itemIdentifier:ID {Self.key(path)}
    var parentItemIdentifier:ID {Self.key(Array(path.dropLast()))}
    var filename:String {info.name}
    var contentType:UTType {info.directory ? .folder : UTType(filenameExtension:(filename as NSString).pathExtension) ?? .data}
    var documentSize:NSNumber? {info.size.map { NSNumber(value:$0) }}
    var contentModificationDate:Date? {info.modified}
    var capabilities:NSFileProviderItemCapabilities {info.directory ? [.allowsContentEnumerating,.allowsReading] : [.allowsReading]}
    var itemVersion:NSFileProviderItemVersion {
        let tag=Data("\(info.directory)-\(info.size ?? UInt64.max)-\(info.modified?.timeIntervalSince1970 ?? 0)".utf8)
        return NSFileProviderItemVersion(contentVersion:tag,metadataVersion:tag)
    }
}

private final class Directory:NSObject,NSFileProviderEnumerator {
    let owner:Provider
    let container:ID
    private struct Snapshot {
        var anchor=NSFileProviderSyncAnchor(Data(UUID().uuidString.utf8))
        var versions:[ID:Data]?
        var invalidated=false
        var task:Task<Void,Never>?
    }
    private let state=OSAllocatedUnfairLock(initialState:Snapshot())
    init(_ owner:Provider,_ container:ID) { self.owner=owner;self.container=container }
    func invalidate() {
        let task=state.withLock { value in
            value.invalidated=true
            return value.task
        }
        task?.cancel()
    }
    private func start(_ action:@escaping () async -> Void) {
        state.withLock { value in
            value.task=Task {await action()}
            if value.invalidated {value.task?.cancel()}
        }
    }
    private var synthetic:Bool {container == .trashContainer}
    private func listing() async throws -> ([Entry],[ID:Data]) {
        try Task.checkCancellation()
        let children=try await owner.children(container == .workingSet ? [] : Entry.components(container))
        try Task.checkCancellation()
        var versions=[ID:Data]()
        for child in children {versions[child.itemIdentifier]=child.itemVersion.contentVersion}
        return (children,versions)
    }
    func enumerateItems(for observer:NSFileProviderEnumerationObserver,startingAt page:NSFileProviderPage) {
        start { [self] in
            do {
                if !synthetic {
                    let (children,versions)=try await listing()
                    state.withLock { $0.versions=versions }
                    observer.didEnumerate(children)
                }
                observer.finishEnumerating(upTo:nil)
            } catch {observer.finishEnumeratingWithError(error)}
        }
    }
    func currentSyncAnchor(completionHandler:@escaping(NSFileProviderSyncAnchor?)->Void) {
        if container == .workingSet {
            completionHandler(try? owner.refreshAnchor())
            return
        }
        let anchor=synthetic ? NSFileProviderSyncAnchor(Data([1])) : state.withLock { $0.anchor }
        completionHandler(anchor)
    }
    func enumerateChanges(for observer:NSFileProviderChangeObserver,from anchor:NSFileProviderSyncAnchor) {
        if container == .workingSet {
            // Replicated providers receive refresh signals on the working set.
            // Replay the root even if iOS has retained an empty directory from
            // a previous authentication failure. Only report known deletions.
            start { [self] in
                do {
                    let next=try owner.refreshAnchor()
                    let previous=state.withLock {$0.versions}
                    if anchor==next,previous != nil {
                        observer.finishEnumeratingChanges(upTo:next,moreComing:false)
                        return
                    }
                    let (items,versions)=try await listing()
                    guard try owner.refreshAnchor()==next else {throw NSFileProviderError(.syncAnchorExpired)}
                    try state.withLock { value in
                        guard !value.invalidated else {throw CancellationError()}
                        value.versions=versions
                    }
                    let removed=previous?.keys.filter {versions[$0]==nil} ?? []
                    if !removed.isEmpty {observer.didDeleteItems(withIdentifiers:removed)}
                    if !items.isEmpty {observer.didUpdate(items)}
                    observer.finishEnumeratingChanges(upTo:next,moreComing:false)
                } catch {observer.finishEnumeratingWithError(error)}
            }
            return
        }
        if synthetic {
            observer.finishEnumeratingChanges(upTo:anchor,moreComing:false)
            return
        }
        // Files asks for changes immediately after the initial listing. Only expire
        // an anchor when we no longer have the corresponding directory snapshot.
        guard let before=state.withLock({ $0.anchor == anchor ? $0.versions : nil }) else {
            observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
            return
        }
        start { [self] in
            do {
                let (children,versions)=try await listing()
                let deleted=before.keys.filter {versions[$0] == nil}
                let updated=children.filter {before[$0.itemIdentifier] != versions[$0.itemIdentifier]}
                let next=try state.withLock { value in
                    guard !value.invalidated else {throw CancellationError()}
                    guard value.anchor == anchor else {throw NSFileProviderError(.syncAnchorExpired)}
                    if before != versions {
                        value.versions=versions
                        value.anchor=NSFileProviderSyncAnchor(Data(UUID().uuidString.utf8))
                    }
                    return value.anchor
                }
                if !deleted.isEmpty {observer.didDeleteItems(withIdentifiers:deleted)}
                if !updated.isEmpty {observer.didUpdate(updated)}
                observer.finishEnumeratingChanges(upTo:next,moreComing:false)
            } catch {observer.finishEnumeratingWithError(error)}
        }
    }
}

final class Provider:NSObject, NSFileProviderReplicatedExtension {
    let unlockService=OSAllocatedUnfairLock<NSFileProviderServiceSource?>(initialState:nil)
    let domain:NSFileProviderDomain
    private let cancelled=Progress(totalUnitCount:1)
    required init(domain:NSFileProviderDomain) {
        self.domain=domain
        super.init()
    }
    func invalidate() {
        cancelled.cancel()
        unlockService.withLock {$0=nil}
    }

    fileprivate func refreshAnchor() throws -> NSFileProviderSyncAnchor {
        guard !cancelled.isCancelled,let id=UUID(uuidString:domain.identifier.rawValue) else {
            throw NSFileProviderError(.notAuthenticated)
        }
        return try FilesAccount.refreshAnchor(id)
    }
    private func account() throws -> FilesAccount {
        try Task.checkCancellation()
        guard !cancelled.isCancelled,let id=UUID(uuidString:domain.identifier.rawValue) else {
            throw NSFileProviderError(.notAuthenticated)
        }
        return try FilesAccount.load(id)
    }
    fileprivate func children(_ path:[String]) async throws -> [Entry] {
        let login=try account()
        let data=try await login.read(path,listing:true)
        guard try account()==login else {throw NSFileProviderError(.notAuthenticated)}
        return try RemoteEntry.details(data).compactMap { info in
            let child=path+[info.name]
            guard (info.directory || info.canSave),(try? Entry.components(Entry.key(child))) != nil else {return nil}
            return Entry(child,info)
        }
    }
    private func lookup(_ id:ID) async throws -> Entry {
        let path=try Entry.components(id)
        if path.isEmpty {
            _=try account()
            return Entry([],RemoteEntry(name:domain.displayName,directory:true))
        }
        guard let item=try await children(Array(path.dropLast())).first(where:{$0.itemIdentifier==id}) else {
            throw NSFileProviderError(.noSuchItem)
        }
        return item
    }
    func enumerator(for containerItemIdentifier:NSFileProviderItemIdentifier,request:NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        Directory(self,containerItemIdentifier)
    }
    func item(for identifier:NSFileProviderItemIdentifier,request:NSFileProviderRequest,completionHandler:@escaping(NSFileProviderItem?,Error?)->Void)->Progress {
        let progress=Progress(totalUnitCount:1)
        let task=Task {
            do {completionHandler(try await lookup(identifier),nil)}
            catch {completionHandler(nil,error)}
            progress.completedUnitCount=1
        }
        progress.cancellationHandler={task.cancel()}
        return progress
    }
    func fetchContents(for itemIdentifier:NSFileProviderItemIdentifier, version requestedVersion:NSFileProviderItemVersion?, request:NSFileProviderRequest, completionHandler:@escaping(URL?,NSFileProviderItem?,Error?)->Void)->Progress {
        let progress=Progress(totalUnitCount:1)
        let task=Task {
            do {
                let item=try await lookup(itemIdentifier)
                guard item.info.canSave,requestedVersion == nil || requestedVersion?.contentVersion==item.itemVersion.contentVersion else {
                    throw NSFileProviderError(.noSuchItem)
                }
                let login=try account()
                let data=try await login.read(item.path,listing:false)
                guard try account()==login,item.info.size.map({$0==UInt64(data.count)}) ?? true,
                      let manager=NSFileProviderManager(for:domain) else {throw CocoaError(.fileReadUnknown)}
                let url=try manager.temporaryDirectoryURL().appendingPathComponent(UUID().uuidString)
                try data.write(to:url,options:[.withoutOverwriting,.completeFileProtection])
                completionHandler(url,item,nil)
            } catch {completionHandler(nil,nil,error)}
            progress.completedUnitCount=1
        }
        progress.cancellationHandler={task.cancel()}
        return progress
    }
    func createItem(basedOn itemTemplate:NSFileProviderItem,fields:NSFileProviderItemFields,contents url:URL?,options:NSFileProviderCreateItemOptions,request:NSFileProviderRequest,completionHandler:@escaping(NSFileProviderItem?,NSFileProviderItemFields,Bool,Error?)->Void)->Progress {
        completionHandler(nil,fields,false,CocoaError(.fileWriteNoPermission));return Progress(totalUnitCount:0)
    }
    func modifyItem(_ item:NSFileProviderItem,baseVersion version:NSFileProviderItemVersion,changedFields:NSFileProviderItemFields,contents newContents:URL?,options:NSFileProviderModifyItemOptions,request:NSFileProviderRequest,completionHandler:@escaping(NSFileProviderItem?,NSFileProviderItemFields,Bool,Error?)->Void)->Progress {
        completionHandler(nil,changedFields,false,CocoaError(.fileWriteNoPermission));return Progress(totalUnitCount:0)
    }
    func deleteItem(identifier:NSFileProviderItemIdentifier,baseVersion version:NSFileProviderItemVersion,options:NSFileProviderDeleteItemOptions,request:NSFileProviderRequest,completionHandler:@escaping(Error?)->Void)->Progress {
        completionHandler(CocoaError(.fileWriteNoPermission));return Progress(totalUnitCount:0)
    }
}
