import Foundation
import Darwin

@main enum RemoteFileTests {
    static func main() async throws {
        var server=Destination(host:"files.invalid",user:"user")
        precondition(server.filesIssue == .missingPin)
        server.pin="SHA256:test"
        precondition(server.filesIssue == nil)
        server.identityID=UUID()
        server.policy=1
        precondition(server.filesIssue == nil)
        server.policy=2
        precondition(server.filesIssue == nil)
        server.identityID=nil
        precondition(server.filesIssue == .authentication)
        server.policy=0
        server.hops=[JumpHost(host:"jump.invalid",user:"user")]
        precondition(server.filesIssue == .jumpHosts)
        server.hops=[]
        server.port="0"
        precondition(server.filesIssue == .invalidSettings)
        server.transport = .mosh
        precondition(server.filesIssue == .transport)

        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let bytes=Data("fa\0ddir\0fa\0f..\0f../path\0ffile\u{202e}txt\0xother\0".utf8)
        let entries=RemoteEntry.list(bytes)
        precondition(entries.map(\.name)==["dir","a"] && entries.first?.directory==true)
        for path in ["", "/", "a/", "a/.", "../a", "/a/../b", "a/\u{202E}dir/b", "a\nb/file",
                     String(repeating:"a",count:256)+"/file", String(repeating:"a/",count:2048)+"b"] {
            precondition(RemoteEntry.transferName(path)==nil)
        }
        precondition(RemoteEntry.transferName("./folder/one → two")=="one → two")
        precondition(RemoteEntry.transferName("/folder/\u{301}test")=="\u{301}test")
        precondition(RemoteEntry.transferName("/音/.config")==".config")
        let file=folder.appendingPathComponent("test")
        let record=Data([102,0,0,0,0,0,0,1,0,0,0,0,42,97,0])
        let dir=Data([100]+Array(repeating:0,count:12)+[122,0])
        let listing=try RemoteEntry.details((Data([42])+record+dir+record).dropFirst())
        precondition(listing.map(\.name)==["z","a"] && listing[0].size==nil && listing[1].size==256)
        precondition(listing[1].modified==Date(timeIntervalSince1970:42))
        for invalid in [record.dropLast(),record.prefix(13),Data([42])+record] {
            do { _=try RemoteEntry.details(invalid);preconditionFailure() } catch {}
        }
        let files=["a","b"].map { RemoteEntry(name:$0,directory:false) }
        let selected=Set(files.map(\.id))
        precondition(RemoteEntry.batch(selected,in:files)?.map(\.name)==["a","b"])
        precondition(RemoteEntry.batch(selected,in:listing)==nil)
        precondition(RemoteEntry.batch([],in:files)==nil)
        for names in [["x","X"],["é","e\u{301}"],[".hidden"],(0...32).map(String.init)] {
            let invalid=names.map {RemoteEntry(name:$0,directory:false)}
            precondition(RemoteEntry.batch(Set(invalid.map(\.id)),in:invalid)==nil)
        }
        precondition(!RemoteEntry(name:"big",directory:false,size:UInt64.max).canSave)
        precondition(!listing[0].canSave)
        precondition(RemoteEntry.canUpload([file],to:listing))
        precondition(!RemoteEntry.canUpload([file,file],to:listing))
        precondition(!RemoteEntry.canUpload([folder.appendingPathComponent("a")],to:listing))
        precondition(!RemoteEntry.canUpload((0...32).map { folder.appendingPathComponent(String($0)) },to:[]))
        precondition(!RemoteEntry.valid("a/\u{301}b"))
        precondition(RemoteEntry.valid("e\u{301}.txt"))
        let data=Data([0,1,2,255])
        try RemoteEntry.saveCopy(data,name:"test",in:folder)
        for name in ["test",".hidden","..","folder/other","/","a:b","a/\u{301}b",".\u{301}hidden","a:\u{301}b"] {
            do { try RemoteEntry.saveCopy(Data(),name:name,in:folder); preconditionFailure() }
            catch {}
        }
        let result=try await RemoteEntry.read(file)
        precondition(result==data)
        let link=folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:file)
        do { _=try await RemoteEntry.read(link);preconditionFailure() } catch {}
        let pipe=folder.appendingPathComponent("pipe")
        precondition(mkfifo(pipe.path,0o600)==0)
        for invalid in [folder,pipe,URL(string:"https://example.invalid/file")!] {
            do { _=try await RemoteEntry.read(invalid); preconditionFailure() } catch {}
        }
        try Data(count:RemoteEntry.limit).write(to:file)
        let largest=try await RemoteEntry.read(file)
        precondition(largest.count==RemoteEntry.limit)
        try Data(count:RemoteEntry.limit+1).write(to:file)
        do { _=try await RemoteEntry.read(file);preconditionFailure() } catch {}
        print("Files exports, name filtering, bounds and symlink rejection passed")
    }
}
