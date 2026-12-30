import Foundation
import FileProvider
import LocalAuthentication

// Stand in for the separate SFTP login. No network or Keychain access.
struct FilesAccount:Equatable {
    enum Unlock {case interactionUnavailable,cancelled,blocked}
    var biometric:Bool? {nil}
    var keyGrant:UUID? {nil}
    func record(_ reason:Unlock) {preconditionFailure()}
    static var revision=0
    static var generation=Data([1])
    static func refreshAnchor(_ id:UUID) throws -> NSFileProviderSyncAnchor {
        NSFileProviderSyncAnchor(generation)
    }
    static var revoked=false
    static func load(_ id:UUID) throws -> Self {
        guard !revoked else {throw NSFileProviderError(.notAuthenticated)}
        return Self()
    }
    func read(_ components:[String],listing:Bool) async throws -> Data {
        precondition(listing)
        if Self.revision==2 {Self.revoked=true}
        func row(_ name:String,_ size:Int=0,folder:Bool=false)->Data {
            var data=Data([folder ? 100 : 102])
            withUnsafeBytes(of:UInt64(size).bigEndian) {data.append(contentsOf:$0)}
            data.append(contentsOf:[0,0,0,1])
            data.append(contentsOf:name.utf8)
            data.append(0)
            return data
        }
        if components.isEmpty {return row("Desktop",folder:true)}
        precondition(components==["Desktop"])
        var data=row(".hidden",folder:true)+row(".metadata",123)+row("large.bin",RemoteEntry.limit+1)
        data+=row("Sample folder",folder:true)
        data+=row("photo.jpg",51000+Self.revision)
        data+=Self.revision==0 ? row("Example file.pdf",172000) : row("new.txt",10)
        return data
    }
}

private final class Observer:NSObject,NSFileProviderEnumerationObserver,NSFileProviderChangeObserver {
    let done=DispatchSemaphore(value:0)
    var items=[NSFileProviderItem]()
    var deleted=[NSFileProviderItemIdentifier]()
    var next:NSFileProviderSyncAnchor?
    var failure:Error?
    func didEnumerate(_ items:[NSFileProviderItem]) {self.items+=items}
    func didUpdate(_ items:[NSFileProviderItem]) {self.items+=items}
    func didDeleteItems(withIdentifiers ids:[NSFileProviderItemIdentifier]) {deleted+=ids}
    func finishEnumerating(upTo page:NSFileProviderPage?) {precondition(page==nil);done.signal()}
    func finishEnumeratingChanges(upTo anchor:NSFileProviderSyncAnchor,moreComing:Bool) {
        precondition(!moreComing)
        next=anchor
        done.signal()
    }
    func finishEnumeratingWithError(_ error:Error) {failure=error;done.signal()}
    func wait() {precondition(done.wait(timeout:.now()+5) == .success)}
}

@main enum FilesProviderTests {
    static func main() throws {
        let domain=NSFileProviderDomain(identifier:.init(rawValue:UUID().uuidString),displayName:"Test")
        let provider=Provider(domain:domain)
        let request=NSFileProviderRequest()
        let working=try provider.enumerator(for:.workingSet,request:request)
        var token:NSFileProviderSyncAnchor?
        working.currentSyncAnchor? {token=$0}
        let idle=Observer()
        working.enumerateChanges?(for:idle,from:token!)
        idle.wait()
        precondition(idle.next==token && idle.failure==nil && idle.items.map(\.filename)==["Desktop"])
        let initialSet=Observer()
        working.enumerateItems(for:initialSet,startingAt:NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data))
        initialSet.wait()
        precondition(initialSet.items.map(\.filename)==["Desktop"] && initialSet.failure==nil)
        FilesAccount.generation=Data([2])
        let refreshed=Observer()
        working.enumerateChanges?(for:refreshed,from:token!)
        refreshed.wait()
        precondition(refreshed.failure==nil && refreshed.next != token)
        precondition(refreshed.items.map(\.filename)==["Desktop"])
        working.currentSyncAnchor? {token=$0}
        let resumed=Observer()
        working.enumerateChanges?(for:resumed,from:token!)
        resumed.wait()
        precondition(resumed.next==token && resumed.failure==nil && resumed.items.isEmpty)
        working.invalidate()
        print("Working set repopulated cached empty root, advanced on refresh and skipped duplicate updates")
        let root=try provider.enumerator(for:.rootContainer,request:request)
        let home=Observer()
        root.enumerateItems(for:home,startingAt:NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data))
        home.wait()
        let folder=home.items.first!.itemIdentifier
        let directory=try provider.enumerator(for:folder,request:request)
        var anchor:NSFileProviderSyncAnchor?
        directory.currentSyncAnchor? {anchor=$0}
        let initial=Observer()
        directory.enumerateItems(for:initial,startingAt:NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data))
        initial.wait()
        precondition(Set(initial.items.map(\.filename))==["Sample folder","photo.jpg","Example file.pdf"])
        precondition(initial.items.allSatisfy {$0.parentItemIdentifier==folder})
        let unchanged=Observer()
        directory.enumerateChanges?(for:unchanged,from:anchor!)
        unchanged.wait()
        precondition(unchanged.next==anchor && unchanged.items.isEmpty && unchanged.deleted.isEmpty)
        FilesAccount.revision=1
        let changes=Observer()
        directory.enumerateChanges?(for:changes,from:anchor!)
        changes.wait()
        precondition(changes.next != nil && changes.next != anchor)
        precondition(Set(changes.items.map(\.filename))==["photo.jpg","new.txt"])
        precondition(changes.deleted==[initial.items.first {$0.filename=="Example file.pdf"}!.itemIdentifier])
        let stale=Observer()
        directory.enumerateChanges?(for:stale,from:anchor!)
        stale.wait()
        precondition((stale.failure as? NSFileProviderError)?.code == .syncAnchorExpired)
        FilesAccount.revision=2
        let revoked=Observer()
        directory.enumerateItems(for:revoked,startingAt:NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data))
        revoked.wait()
        precondition(revoked.items.isEmpty && (revoked.failure as? NSFileProviderError)?.code == .notAuthenticated)
        print("Revoking Files access during enumeration withheld all items")
        directory.invalidate()
        root.invalidate()
        provider.invalidate()
        print("Nested Files listing, unchanged refresh, updates, deletions and expired anchors passed")
    }
}
