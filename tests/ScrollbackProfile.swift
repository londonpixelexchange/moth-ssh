import Darwin
import Foundation

private final class OutputSink: TerminalDelegate {
    func send(source:Terminal, data:ArraySlice<UInt8>) {}
}

// Run each workload in a fresh simulator process so peak RSS is independent.
@main enum ScrollbackProfile {
    static func peak() -> Int {
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF,&usage) == 0)
        return usage.ru_maxrss
    }

    static func heapBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    // Interleave output so the peak includes concurrent live sessions.
    @MainActor private static func sessions() {
        let sink = OutputSink()
        defer { withExtendedLifetime(sink) {} }
        let blocks = [
            String(repeating:"a",count:90),
            "\u{1b}[32mINFO\u{1b}[0m " + String(repeating:"b",count:85),
            String(repeating:"文字",count:21)
        ].map { Array(String(repeating:$0 + "\r\n",count:100).utf8) }
        let initial = peak()
        let baseline = heapBytes()
        for cycle in 1...3 {
            let start = ContinuousClock.now
            var tabs = (0..<6).map { _ in
                Terminal(delegate:sink,options:TerminalOptions(cols:100,rows:24,scrollback:10000))
            }
            for _ in 0..<125 {
                for (index, tab) in tabs.enumerated() {
                    tab.feed(byteArray:blocks[index % blocks.count])
                }
            }
            for (index, tab) in tabs.enumerated() {
                tab.feed(text:"session-\(index)")
                precondition(tab.buffer.lines.count == 10024)
            }
            let loaded = heapBytes()
            let elapsed = start.duration(to:.now)
            weak var closed = tabs[2]
            weak var history = tabs[2].buffer.lines[0]
            let closeStart = ContinuousClock.now
            tabs.remove(at:2)
            let close = closeStart.duration(to:.now)
            precondition(closed == nil && history == nil)
            let released = loaded - heapBytes()
            for (index, tab) in tabs.enumerated() {
                let number = index < 2 ? index : index + 1
                precondition(tab.find("session-2").matches.isEmpty)
                precondition(tab.find("session-\(number)").matches.first?.startRow == 12500)
                tab.feed(text:"\r\nnext")
                precondition(tab.find("next").matches.first?.startRow == 12501)
            }
            weak var last = tabs.last
            tabs.removeAll()
            precondition(last == nil)
            print("sessions",cycle,"feed",elapsed,"live heap growth",loaded-baseline,
                  "peak growth",peak()-initial,"middle close",close,"released",released,
                  "remaining heap growth",heapBytes()-baseline)
        }
    }

    // Rotate the history ring repeatedly, then check every retained command.
    @MainActor private static func commands() {
        let sink=OutputSink()
        defer { withExtendedLifetime(sink) {} }
        let model=Terminal(delegate:sink,options:TerminalOptions(cols:80,rows:24,scrollback:4096))
        model.growsHistory=false
        let marker="\u{1b}]133;"
        let baseline=heapBytes()
        let start=ContinuousClock.now
        for number in 1...10000 {
            let line="\(marker)A\u{7}$ \(marker)B\u{7}job \(number)\r\n\(marker)C\u{7}"
            model.feed(text:line+"result \(number) 界\r\n\(marker)D;\(number%2)\u{7}")
        }
        let loaded=ContinuousClock.now
        precondition(model.shellCommands.count==1000)
        for (index,entry) in model.shellCommands.enumerated() {
            let number=index+9001
            precondition(entry.command=="job \(number)" && entry.exitCode==number%2)
            precondition(model.commandOutput(id:entry.id)=="result \(number) 界\n")
        }
        let scanned=ContinuousClock.now
        let growth=heapBytes()-baseline
        model.feed(text:String(repeating:"old\r\n",count:5000))
        precondition(model.shellCommands.allSatisfy {model.commandOutput(id:$0.id)==nil})
        print("commands 10000 feed",loaded-start,"1000 output lookups",scanned-loaded,"heap growth",growth)
    }

    @MainActor static func main() async throws {
        setbuf(stdout,nil)
        let mode = CommandLine.arguments[1]
        if mode == "commands" { commands(); return }
        if mode == "sessions" { sessions(); return }
        precondition(["wrapped","bounded","growing"].contains(mode))
        let sink = OutputSink()
        defer { withExtendedLifetime(sink) {} }
        let model = Terminal(delegate:sink,options:TerminalOptions(cols:100,rows:24,scrollback:10000))
        model.growsHistory = mode != "bounded"
        let wrapped = mode == "wrapped"
        let line = wrapped ? String(repeating:"0123456789",count:10)
                           : "\u{1b}[32mINFO\u{1b}[0m " + String(repeating:"a",count:90) + "\r\n"
        let block = Array(String(repeating:line,count:100).utf8)
        let initial = peak()
        let start = ContinuousClock.now
        for _ in 0..<(wrapped ? 250 : 1000) { model.feed(byteArray:block) }
        model.feed(text:"END")
        let retained = model.buffer.lines.count
        precondition(retained == (wrapped ? 25001 : mode == "bounded" ? 10024 : 100001))
        print(mode, "retained rows", retained, "feed", start.duration(to:.now), "peak growth bytes", peak()-initial)

        for query in (wrapped ? ["89END"] : ["INFO","missing","END"]) {
            let before = peak()
            let tick = ContinuousClock.now
            var last = tick, longest = Duration.zero
            func recordSlice() { longest = max(longest,last.duration(to:.now)) }
            let result = try await model.findIncrementally(query,caseSensitive:false,limit:1000) {
                recordSlice()
                await Task.yield()
                last = .now
            }
            recordSlice()
            guard let result else { preconditionFailure("Unexpected input during search") }
            if wrapped {
                precondition(result.matches == [
                    TerminalSearchMatch(startRow:24999,startColumn:98,endRow:25000,endColumn:3)
                ])
            } else if query == "INFO" {
                precondition(result.matches.count == 1000 && result.truncated)
            } else if query == "missing" {
                precondition(result.matches.isEmpty && !result.truncated)
            } else {
                precondition(result.matches.count == 1 && result.matches.first?.startRow == 100000)
            }
            print(mode,query,"elapsed",tick.duration(to:.now),"longest slice",longest,"peak growth bytes",peak()-before)
        }
        if !wrapped {
            let before = peak()
            let start = ContinuousClock.now
            var last = start, longest = Duration.zero, updates = 0
            let live = try await model.findIncrementally("live",caseSensitive:false,limit:1000,allowOutput:true) {
                longest = max(longest,last.duration(to:.now))
                model.feed(text:"\r\nlive")
                updates += 1
                await Task.yield()
                last = .now
            }
            longest = max(longest,last.duration(to:.now))
            let elapsed = start.duration(to:.now)
            precondition(updates > 0 && live?.matches.count == updates)
            precondition(live?.matches == model.find("live").matches)
            print(mode,"live updates",updates,"elapsed",elapsed,"longest slice",longest,"peak growth bytes",peak()-before)
            model.feed(text:"\r\nFINAL")
        }
        // Erase saved lines without changing capacity. Check ownership in
        // addition to heap usage because allocators can retain freed pages.
        weak var oldest = model.buffer.lines[0]
        let capacity = model.buffer.lines.maxLength
        let eraseHeap = heapBytes()
        let eraseStart = ContinuousClock.now
        model.feed(text:"\u{1b}[3J")
        let eraseTime = eraseStart.duration(to:.now)
        precondition(oldest == nil && model.buffer.lines.count == 24)
        precondition(model.buffer.lines.maxLength == capacity)
        precondition(model.find(wrapped ? "END" : "FINAL").matches.count == 1)
        print(mode,"erase",eraseTime,"heap bytes released",eraseHeap-heapBytes())

        for _ in 0..<(wrapped ? 250 : 1000) { model.feed(byteArray:block) }
        model.feed(text:wrapped ? "END" : "FINAL")
        weak var beforeShrink = model.buffer.lines[0]
        let shrinkHeap = heapBytes()
        let shrinkStart = ContinuousClock.now
        model.growsHistory = false
        model.changeHistorySize(500)
        let shrinkTime = shrinkStart.duration(to:.now)
        precondition(beforeShrink == nil && model.buffer.lines.count == 524)
        print(mode,"shrink",shrinkTime,"heap bytes released",shrinkHeap-heapBytes())
        model.changeHistorySize(0)
        precondition(model.buffer.lines.count == 24 && model.find(wrapped ? "END" : "FINAL").matches.count == 1)
    }
}
