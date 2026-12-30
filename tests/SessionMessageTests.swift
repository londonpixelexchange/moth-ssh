import Foundation
import CryptoKit

@main enum SessionMessageTests {
    @MainActor static func checkPermissions() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let destination = Destination(host:"host.example", user:"guest", pin:"target")
        func grants(_ d: Destination) -> ServerPermissions { ServerPermissions(d, defaults: defaults) }

        for d in [Destination(), Destination(transport:.telnet,host:"host.example",port:"23"),
                  Destination(host:"host.example",user:"guest"),
                  Destination(host:"host.example",user:"guest",pin:"target",
                              jumps:[JumpHost(host:"jump.example",user:"guest")])] {
            let temporary = grants(d)
            temporary.clipboard = true
            let ticket = temporary.requestNotifications(true)!
            precondition(temporary.finishNotifications(ticket,allowed:true,current:true))
            precondition(temporary.clipboard && temporary.notifications)
            precondition(!grants(d).clipboard && !grants(d).notifications)
        }
        precondition(defaults.persistentDomain(forName:suite)?.isEmpty ?? true)
        let first = grants(destination), other = grants(destination)
        // Existing verified SSH grants should continue to use their original scope.
        let fields = [["SSH"],["guest","host.example","22","target"]]
        let key = Data(SHA256.hash(data:try! JSONEncoder().encode(fields))).base64EncodedString()
        defaults.set(true,forKey:"osc52."+key)
        precondition(first.clipboard && other.clipboard)
        other.clipboard = false
        precondition(!first.clipboard)
        first.clipboard = true
        precondition(other.clipboard)
        let revoked = first.requestNotifications(true)!
        precondition(other.requestNotifications(false) == nil)
        precondition(!first.finishNotifications(revoked,allowed:true,current:true))
        precondition(!other.notifications)
        let old = first.requestNotifications(true)!
        let latest = other.requestNotifications(true)!
        precondition(!first.finishNotifications(old,allowed:true,current:true))
        precondition(other.finishNotifications(latest,allowed:true,current:true))
        precondition(first.notifications)
        precondition(!first.finishNotifications(old,allowed:false,current:true))
        precondition(first.notifications)
        for field in [\Destination.host, \.user, \.port, \.pin] {
            var changed = destination
            changed[keyPath:field] = field == \Destination.port ? "2222" : "changed"
            precondition(!grants(changed).clipboard && !grants(changed).notifications)
        }
        var routed = destination
        routed.hops = [JumpHost(host:"jump.example",user:"guest",pin:"jump")]
        precondition(!grants(routed).clipboard)
        grants(routed).clipboard = true
        routed.jumps?[0].pin = "different"
        precondition(!grants(routed).clipboard)
        var et = destination
        et.mode = .eternal
        precondition(!grants(et).clipboard)
        grants(et).clipboard = true
        et.servicePort = "2121"
        precondition(!grants(et).clipboard)
        let closed = first.requestNotifications(true)!
        precondition(!first.finishNotifications(closed,allowed:true,current:false))
        precondition(!other.notifications)
        print("Temporary grants, verified routes and concurrent notification revocation passed")
    }

    private static func serverSamples() {
        let text = """
        cpu 10 0 1 100 3 0 0 0 5 0
        MemTotal: 1024 kB
        MemAvailable: 100 kB
        123.00 200.5
        Filesystem 1024-blocks Used Available Capacity Mounted on
        /dev/root 1000 125 875 13% /
        """
        func sample(_ text:String) -> ServerSample? {
            ServerSample(RemoteCommandResult(stdout:text,stderr:"",exitStatus:0))
        }
        let darwin="Darwin\n16777216\n3600\n16384 32\n25.00%\nFilesystem\n/dev/disk 1000 25 400 4% /\n"
        let mac=sample(darwin)!
        precondition(mac.sampledCPU==0.75 && mac.used==614400 && mac.available==524288)
        for invalid in ["nan%","-1%","101%","30"] {
            precondition(sample(darwin.replacingOccurrences(of:"25.00%",with:invalid))==nil)
        }
        precondition(sample(darwin.replacingOccurrences(of:"16384",with:"9223372036854775807"))==nil)
        precondition(sample(darwin.replacingOccurrences(of:"400 ",with:"1001 "))==nil)
        let first = sample(text)!
        let next = sample(text.replacingOccurrences(of:"10 0 1 100",with:"20 0 1 130")
            .replacingOccurrences(of:"123.00",with:"128.00"))!
        precondition(next.utilization(since:first) == 0.25 && first.utilization(since:next) == nil)
        precondition(first.memory == 1048576 && first.available == 102400 && first.used == 128000)
        for invalid in ["",text+" extra",text.replacingOccurrences(of:"123.00",with:"nan"),
            text.replacingOccurrences(of:"1024 kB",with:"9223372036854775807 kB"),
            text.replacingOccurrences(of:"cpu 10",with:"cpu 18446744073709551615")] {
            precondition(sample(invalid) == nil)
        }
        print("Server CPU deltas, resource counters, resets and hostile output bounds passed")
    }

    @MainActor static func main() {
        var profile = Host(address:Destination(host:"private.example",user:"user",label:"Build"))
        let listing = SearchListing(profile)
        precondition(listing.title == "Build" && !listing.token.contains("private.example"))
        profile.address.label = ""
        precondition(listing.token != SearchListing(profile).token)
        precondition(listing.token != SearchListing(Host(address:Destination(label:"Build"))).token)
        precondition(SessionText.canConfirm("dev@example.org · 22"))
        precondition(!SessionText.canConfirm("dev@\u{202e}example.org · 22"))
        precondition(!SessionText.canConfirm(String(repeating:"a",count:1025)))
        serverSamples()
        checkPermissions()
        func bytes(_ value:String) -> ArraySlice<UInt8> { Array(("xx"+value).utf8).dropFirst(2) }
        precondition(SessionText.clean("title\u{202e}\n") == "title")
        precondition(SessionText.webLink("https://example.org/a;b") != nil)
        for value in ["file:///tmp/x","javascript:alert(1)","http://a@b","https://a\nb"] {
            precondition(SessionText.webLink(value) == nil)
        }
        let token = "(https://example.org/a?q=1#part)."
        for offset in [1,10,token.utf16.count-3] {
            precondition(SessionText.tappedLink(token,offset) == "https://example.org/a?q=1#part")
        }
        for offset in [-1,0,token.utf16.count-2,token.utf16.count-1,token.utf16.count] {
            precondition(SessionText.tappedLink(token,offset) == nil)
        }
        precondition(SessionText.tappedLink("www.example.org",5) != nil)
        precondition(SessionText.tappedLink("https://example.org:7777/abc",20) == "https://example.org:7777/abc")
        for text in ["plain", "file:///tmp/x", "mailto:test@example.org","https://example.org/\u{202e}abc",String(repeating:"a",count:4097)] {
            precondition(SessionText.tappedLink(text,2) == nil)
        }
        precondition(SessionText.clipboard(bytes("c;aGVsbG8=")) == "hello")
        precondition(SessionText.clipboard(bytes(";aGVsbG8=")) == "hello")
        for value in ["c;?", "p;aA==","c;AA==","c;/w=="] { precondition(SessionText.clipboard(bytes(value)) == nil) }
        var taps = LogoPresses()
        for time in [0.0,0.2,0.4,1.6,1.8,2.0,2.2,2.4] { precondition(!taps.tap(at:time)) }
        precondition(taps.tap(at:2.6) && !taps.tap(at:2.8))
        print("Logo gesture, timeout and reset passed")
        var clip = RemoteClipboard()
        precondition(clip.receive(bytes("type=read"),allowed:true).reply == "type=read:status=EPERM")
        precondition(clip.receive(bytes("type=write"),allowed:false).reply == "type=write:status=EPERM")
        precondition(clip.receive(bytes("type=write:id=x"),allowed:true).reply == nil)
        precondition(clip.receive(bytes("type=wdata:mime=dGV4dC9wbGFpbg==;aGVsbG8="),allowed:true).reply == nil)
        let offer = clip.receive(bytes("type=wdata"),allowed:true)
        precondition(offer.text == "hello" && offer.reply == "type=write:status=DONE:id=x")
        for invalid in ["type=read","type=wdata:id=bad id", "type=wdata:id=y:id=x", "type=wdata:broken", "type=wdata:status=DONE"] {
            _ = clip.receive(bytes("type=write:id=x"),allowed:true)
            _ = clip.receive(bytes("type=wdata:mime=dGV4dC9wbGFpbg==;aGVsbG8="),allowed:true)
            precondition(clip.receive(bytes(invalid),allowed:true).text == nil)
            precondition(clip.receive(bytes("type=wdata"),allowed:true).text == nil)
        }
        _ = clip.receive(bytes("type=write:id=x"),allowed:true)
        _ = clip.receive(bytes("type=wdata:mime=dGV4dC9wbGFpbg==;aGVsbG8="),allowed:true)
        precondition(clip.receive(bytes("type=read"),allowed:false).reply == "type=read:status=EPERM")
        precondition(clip.receive(bytes("type=wdata"),allowed:true).text == nil)
        let chunk = bytes("type=wdata:mime=dGV4dC9wbGFpbg==;aGVsbG8=")
        _ = clip.receive(bytes("type=write:id=x"),allowed:true,now:0)
        _ = clip.receive(chunk,allowed:true,now:29)
        precondition(clip.receive(bytes("type=wdata"),allowed:true,now:59).text == nil)
        _ = clip.receive(bytes("type=write"),allowed:true,now:60)
        _ = clip.receive(chunk,allowed:true,now:90)
        precondition(clip.receive(bytes("type=wdata"),allowed:true,now:91).text == nil)
        _ = clip.receive(bytes("type=write:id=x"),allowed:true,now:92)
        _ = clip.receive(chunk,allowed:true,now:121)
        precondition(clip.receive(bytes("type=wdata"),allowed:true,now:150).text == "hello")
        print("Interrupted and idle clipboard transfers discard partial data")
        var notices = RemoteNotices()
        precondition(notices.receive(99,bytes("i=a:d=0;test")) == nil)
        let notice = notices.receive(99,bytes("i=a:p=body:e=1;aGVsbG8="))
        precondition(notice?.body == "hello" && notice?.title == "test")
        precondition(notices.receive(99,bytes("i=a:p=close;"))?.close == true)
        precondition(notices.receive(777,bytes("notify;job;done;ok"))?.body == "done;ok")
        // Identical message IDs are local to a terminal, including partial data.
        for invalid in ["i=a:d=2;bad","i=a:e=x;bad","i=a:i=b;bad","i=a:p=unknown;bad",
                        "i=a:broken;bad","i=a;" + String(repeating:"x",count:16384)] {
            precondition(notices.receive(99,bytes("i=a:d=0;old")) == nil)
            precondition(notices.receive(99,bytes(invalid)) == nil)
            precondition(notices.receive(99,bytes("i=a;new"))?.title == "new")
        }
        var timed = RemoteNotices()
        for id in 0..<16 {
            precondition(timed.receive(99,bytes("i=\(id):d=0;old"),now:0) == nil)
        }
        precondition(timed.receive(99,bytes("i=1:d=0;!"),now:25) == nil)
        precondition(timed.receive(99,bytes("i=fresh:d=0:e=1;aGV"),now:30) == nil)
        precondition(timed.receive(99,bytes("i=fresh:e=1;sbG8="),now:31)?.title == "hello")
        precondition(timed.receive(99,bytes("i=1:p=body;done"),now:32)?.title == "old!")
        precondition(timed.receive(99,bytes("i=2;new"),now:33)?.title == "new")
        var second = RemoteNotices()
        precondition(notices.receive(99,bytes("i=shared:d=0;first")) == nil)
        precondition(second.receive(99,bytes("i=shared:d=0;second")) == nil)
        precondition(notices.receive(99,bytes("i=shared:p=close;"))?.close == true)
        precondition(second.receive(99,bytes("i=shared:p=body;done"))?.title == "second")
        precondition(notices.receive(99,bytes("i=shared:p=body;done"))?.title == "")
        var otherClip = RemoteClipboard()
        for start in ["type=write:id=shared","type=wdata:mime=dGV4dC9wbGFpbg==;aGVsbG8="] {
            _ = clip.receive(bytes(start),allowed:true)
            _ = otherClip.receive(bytes(start),allowed:true)
        }
        precondition(clip.receive(bytes("type=wdata"),allowed:false).text == nil)
        precondition(clip.receive(bytes("type=wdata"),allowed:true).text == nil)
        precondition(otherClip.receive(bytes("type=wdata"),allowed:true).text == "hello")
        print("Concurrent clipboard transfers and notice IDs remain isolated")
        var titles = ProgramStatus()
        titles.receive("state=working:title=QnVpbGQ=")
        precondition(titles.suggestedTitle == "Build")
        titles.receive("state=working:id=b:progress=20")
        precondition(titles.suggestedTitle == nil)
        titles.receive("state=working:id=b:title=" + Data("a\u{202e}b".utf8).base64EncodedString())
        precondition(titles.suggestedTitle == nil)
        titles.prompt()
        precondition(titles.suggestedTitle == nil)
        var progress = ProgramStatus()
        progress.receive("state=working:progress=54")
        precondition(progress.summary?.contains("54%") == true)
        precondition(progress.percent == 54)
        progress.receive("state=working:progress=101")
        precondition(progress.percent == nil)
        progress.receive("state=working:progress=0")
        precondition(progress.percent == 0)
        progress.receive("state=blocked:progress=100")
        precondition(progress.percent == 100)
        progress.prompt()
        precondition(progress.summary == nil && progress.percent == nil)
        print("Terminal titles, links, clipboard, notices and status passed")
    }
}
