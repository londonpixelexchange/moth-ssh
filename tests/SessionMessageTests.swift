import Foundation

@main enum SessionMessageTests {
    static func main() {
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
        print("Interrupted clipboard transfers discard partial data")
        var notices = RemoteNotices()
        precondition(notices.receive(99,bytes("i=a:d=0;test")) == nil)
        let notice = notices.receive(99,bytes("i=a:p=body:e=1;aGVsbG8="))
        precondition(notice?.body == "hello" && notice?.title == "test")
        precondition(notices.receive(99,bytes("i=a:p=close;"))?.close == true)
        precondition(notices.receive(777,bytes("notify;job;done;ok"))?.body == "done;ok")
        var progress = ProgramStatus()
        progress.receive("state=working:progress=54")
        precondition(progress.summary?.contains("54%") == true)
        progress.prompt()
        precondition(progress.summary == nil)
        print("Terminal titles, links, clipboard, notices and status passed")
    }
}
