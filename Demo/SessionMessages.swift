// Copyright (c) 2026 T E Vaughan.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import CryptoKit

final class ServerPermissions {
    private let scope: String
    private let defaults: UserDefaults?
    private var temporaryClipboard = false
    private var temporaryNotifications = false
    @MainActor private static var pending: [String: UUID] = [:]

    init(_ destination: Destination? = nil, defaults: UserDefaults = .standard) {
        // A grant without a verified route belongs to this session alone.
        if let destination, destination.mode != .telnet {
            let nodes = destination.hops + [destination.target]
            var transport = [destination.mode.rawValue]
            if destination.mode == .eternal { transport.append(destination.servicePort) }
            let fields = [transport] + nodes.map { [$0.user,$0.host,$0.port,$0.pin] }
            if nodes.allSatisfy({ $0.valid && !$0.pin.isEmpty }),
               let bytes = try? JSONEncoder().encode(fields) {
                scope = Data(SHA256.hash(data:bytes)).base64EncodedString()
                self.defaults = defaults
                return
            }
        }
        scope = UUID().uuidString
        self.defaults = nil
    }

    var clipboard: Bool {
        get { defaults?.bool(forKey:"osc52."+scope) ?? temporaryClipboard }
        set {
            if let defaults { defaults.set(newValue,forKey:"osc52."+scope) }
            else { temporaryClipboard = newValue }
        }
    }
    private(set) var notifications: Bool {
        get { defaults?.bool(forKey:"notices."+scope) ?? temporaryNotifications }
        set {
            if let defaults { defaults.set(newValue,forKey:"notices."+scope) }
            else { temporaryNotifications = newValue }
        }
    }

    // A second panel for the same route can revoke permission while the
    // first panel is still waiting for the system authorisation dialog.
    @MainActor func requestNotifications(_ enabled: Bool) -> UUID? {
        let request = enabled ? UUID() : nil
        Self.pending[scope] = request
        notifications = false
        return request
    }

    @MainActor func finishNotifications(_ request: UUID, allowed: Bool, current: Bool) -> Bool {
        guard Self.pending[scope] == request else { return false }
        Self.pending[scope] = nil
        guard current else { return false }
        notifications = allowed
        return true
    }
}

enum SessionText {
    static func clean(_ text:String,limit:Int = 128) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit).filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
                && !$0.properties.isBidiControl
        })).trimmingCharacters(in:.whitespacesAndNewlines)
    }

    // A target shown for approval must not hide characters or reorder
    // neighbouring fields. Never silently truncate a destination.
    static func canConfirm(_ endpoint:String) -> Bool {
        !endpoint.isEmpty && endpoint.utf8.count <= 1024 && clean(endpoint,limit:1024) == endpoint
    }

    static func webLink(_ text:String) -> URL? {
        guard text.utf8.count <= 4096, clean(text,limit:4096) == text,
              let url = URL(string:text), ["http","https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.host?.isEmpty == false else { return nil }
        return url
    }

    private static let detector = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.link.rawValue)

    static func tappedLink(_ text:String,_ offset:Int) -> String? {
        guard text.utf8.count <= 4096, offset >= 0, offset < text.utf16.count,
              clean(text,limit:4096) == text, let detector else { return nil }
        let range = NSRange(location:0,length:text.utf16.count)
        for match in detector.matches(in:text,range:range) where NSLocationInRange(offset,match.range) {
            guard let url = match.url, let valid = webLink(url.absoluteString) else { return nil }
            return valid.absoluteString
        }
        return nil
    }

    static func clipboard(_ bytes:ArraySlice<UInt8>) -> String? {
        guard bytes.count <= 350000, let i = bytes.firstIndex(of:59),
              i == bytes.startIndex || (i == bytes.startIndex+1 && bytes.first == 99),
              let data = Data(base64Encoded:Data(bytes[(i+1)...])), !data.isEmpty,
              data.count <= 262144, !data.contains(0) else { return nil }
        return String(data:data,encoding:.utf8)
    }
}

struct RemoteNotice {
    var id = ""
    var title = ""
    var body = ""
    var occasion = "always"
    var close = false
}

struct RemoteNotices {
    private struct Payload {
        var data = Data()
        var tail = Data()
        mutating func append(_ bytes: ArraySlice<UInt8>, encoded: Bool, limit: Int) -> Bool {
            if encoded {
                guard bytes.count <= 4096 else { return false }
                tail.append(contentsOf:bytes)
                let count = tail.count - tail.count % 4
                if count > 0 {
                    guard let chunk = Data(base64Encoded:tail.prefix(count)) else { return false }
                    data.append(chunk)
                    tail = Data(tail.dropFirst(count))
                }
            } else {
                guard bytes.count <= 2048, tail.isEmpty else { return false }
                data.append(contentsOf:bytes)
            }
            return data.count <= limit
        }
    }


    private struct Partial {
        var title = Payload(), body = Payload()
        var occasion = "always"
        var lastUpdate: TimeInterval
    }
    private var pending = [String:Partial]()
    mutating func receive(_ code:Int,_ bytes:ArraySlice<UInt8>,
                          now:TimeInterval = ProcessInfo.processInfo.systemUptime) -> RemoteNotice? {
        guard bytes.count <= 16384, let divider = bytes.firstIndex(of:59),
              divider - bytes.startIndex <= 2048,
              let header = String(bytes:bytes[..<divider],encoding:.ascii) else {
            if code == 99 { pending.removeAll() }
            return nil
        }
        let content = bytes[(divider+1)...]
        if code == 777 {
            guard header == "notify", let i = content.firstIndex(of:59) else { return nil }
            return RemoteNotice(title:String(decoding:content[..<i],as:UTF8.self),body:String(decoding:content[(i+1)...],as:UTF8.self))
        }
        guard code == 99 else { return nil }
        if !pending.isEmpty {
            pending = pending.filter { now - $0.value.lastUpdate < 30 }
        }
        var fields = [String:String]()
        for part in header.split(separator:":") {
            let pair = part.split(separator:"=",maxSplits:1,omittingEmptySubsequences:false)
            guard pair.count == 2, !pair[0].isEmpty,
                  fields[String(pair[0])] == nil else {
                // An ambiguous header cannot safely identify a pending transfer.
                pending.removeAll()
                return nil
            }
            fields[String(pair[0])] = String(pair[1])
        }
        let id = fields["i"] ?? "", kind = fields["p"] ?? "title"
        guard id.count <= 128, id.utf8.allSatisfy(token.contains) else { return nil }
        var part = pending.removeValue(forKey:id) ?? Partial(lastUpdate:now)
        guard ["0","1"].contains(fields["d"] ?? "1"),
              ["0","1"].contains(fields["e"] ?? "0") else { return nil }
        if kind == "close" {
            return id.isEmpty ? nil : RemoteNotice(id:id,close:true)
        }
        guard kind == "title" || kind == "body" else { return nil }
        part.lastUpdate = now
        if let occasion = fields["o"] { part.occasion = occasion }
        let encoded = fields["e"] == "1"
        if kind == "title" {
            guard part.title.append(content,encoded:encoded,limit:4096) else { return nil }
        } else {
            guard part.body.append(content,encoded:encoded,limit:16384) else { return nil }
        }
        if fields["d"] == "0" {
            if pending.count < 16 { pending[id] = part }
            return nil
        }
        guard part.title.tail.isEmpty, part.body.tail.isEmpty,
              let title = String(data:part.title.data,encoding:.utf8),
              let body = String(data:part.body.data,encoding:.utf8) else { return nil }
        return RemoteNotice(id:id,title:title,body:body,occasion:part.occasion)
    }
}

private func decoded(_ value: String, padded: Bool = true) -> Data? {
    var input = value
    if !padded { input += String(repeating:"=", count:(4-input.utf8.count%4)%4) }
    guard let data = Data(base64Encoded:input), data.base64EncodedString() == input else { return nil }
    return data
}

private let token = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.+-".utf8)

struct ProgramStatus {
    private struct Record {
        let id, state, app, title, message, kind, progress: String
    }
    private var records: [Record] = []
    static let capabilities = "?:states=idle,working,done,blocked,error:kinds=permission,question,auth"

    mutating func prompt() { records.removeAll { ["working","blocked"].contains($0.state) } }

    mutating func receive(_ text: String) {
        // Reserve the OSC introducer, selector, separator and two-byte ST.
        guard text.utf8.count <= 4096-9 else { return }
        var values: [String:String] = [:]
        for pair in text.split(separator:":") {
            guard let i = pair.firstIndex(of:"=") else { continue }
            let key = pair[..<i], value = pair[pair.index(after:i)...]
            guard key.utf8.count <= 16 else { return }
            switch key {
            case "id":
                let parts = value.split(separator:"/",omittingEmptySubsequences:false)
                guard value.utf8.count <= 128, parts.count <= 8,
                      parts.allSatisfy({ (1...32).contains($0.utf8.count) && $0.utf8.allSatisfy(token.contains) }) else { return }
            case "app" where value.utf8.count > 32, "msg" where value.utf8.count > 2732,
                 "title" where value.utf8.count > 256: return
            default: break
            }
            if value.utf8.allSatisfy({ token.contains($0) || [44,47,61].contains($0) }) {
                values[String(key)] = String(value)
            }
        }
        guard let state = values["state"], ["working","blocked","idle","done","error","clear"].contains(state) else { return }
        let id = values["id"] ?? ""
        func label(_ key: String, limit: Int) -> String? {
            guard let raw = values[key] else { return "" }
            guard raw.utf8.count <= (limit+2)/3*4, let bytes = decoded(raw,padded:false), bytes.count <= limit,
                  let string = String(data:bytes,encoding:.utf8),
                  !string.unicodeScalars.contains(where:{ CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else { return nil }
            return string
        }
        guard let title = label("title",limit:192), let message = label("msg",limit:2048) else { return }
        records.removeAll { $0.id == id || (state == "clear" && (id.isEmpty || $0.id.hasPrefix(id+"/"))) }
        guard state != "clear" else { return }
        let app = values["app"] ?? "", kind = values["kind"] ?? ""
        var progress = ""
        if ["working","blocked"].contains(state), let raw = values["progress"], raw.allSatisfy(\.isNumber),
           let n = Int(raw), n <= 100 { progress = "\(n)%" }
        records.append(Record(id:id,state:state,
            app:app.utf8.allSatisfy(token.contains) ? app : "",
            title:title,message:message,
            kind:state == "blocked" && ["permission","question","auth"].contains(kind) ? kind : "",progress:progress))
        if records.count > 64 { records.removeFirst() }
    }

    var suggestedTitle:String? {
        guard let record = records.last(where:{ $0.state == "working" || $0.state == "blocked" }),
              !record.title.isEmpty, record.title.unicodeScalars.count <= 48,
              !record.title.unicodeScalars.contains(where:{ $0.properties.isBidiControl }) else { return nil }
        let label = SessionText.clean(record.title,limit:48)
        return label.isEmpty ? nil : label
    }

    var percent:Int? {
        guard let current = records.last(where:{ $0.state == "working" || $0.state == "blocked" }),
              !current.progress.isEmpty else { return nil }
        return Int(current.progress.dropLast())
    }

    var summary: String? {
        let icons = ["blocked":"?","error":"✗","working":"◷","done":"✓","idle":"○"]
        for state in ["blocked","error","working","done","idle"] {
            guard let r = records.last(where: { $0.state == state }) else { continue }
            let parent = records.filter { !$0.app.isEmpty && ($0.id.isEmpty || r.id.hasPrefix($0.id+"/")) }
                .max { $0.id.count < $1.id.count }
            let app = r.app.isEmpty ? parent?.app ?? "" : r.app
            let detail = [app,r.title,r.message].filter { !$0.isEmpty }.joined(separator:" · ")
            return [icons[state]!,r.kind,r.progress,String((detail.isEmpty ? r.id : detail).prefix(80))]
                .filter { !$0.isEmpty }.joined(separator:" ")
        }
        return nil
    }
}


// OSC 5522 is write-only. Assemble a bounded UTF-8 text offer before committing.
struct RemoteClipboard {
    private var pendingID:String?
    private var payload = ""
    private var lastUpdate:TimeInterval = 0

    mutating func receive(_ bytes:ArraySlice<UInt8>,allowed:Bool,
                          now:TimeInterval = ProcessInfo.processInfo.systemUptime) -> (reply:String?,text:String?) {
        // Never complete a stale transfer with a later, possibly untagged packet.
        if pendingID != nil && now - lastUpdate >= 30 { self = Self() }
        var retainWrite = false
        defer {
            if retainWrite { lastUpdate = now }
            else { self = Self() }
        }
        guard bytes.count <= 16384, let raw = String(bytes:bytes,encoding:.ascii) else {
            return (nil,nil)
        }
        let parts = raw.split(separator:";",maxSplits:1,omittingEmptySubsequences:false)
        guard let header = parts.first else { return (nil,nil) }
        var info = [String:String]()
        for pair in header.split(separator:":") {
            guard let i = pair.firstIndex(of:"="), i != pair.startIndex else { return (nil,nil) }
            let key = String(pair[..<i])
            guard info[key] == nil else { return (nil,nil) }
            info[key] = String(pair[pair.index(after:i)...])
        }
        let id = info["id"] ?? ""
        guard info["status"] == nil, id.utf8.count <= 256, id.utf8.allSatisfy(token.contains) else { return (nil,nil) }
        let data = parts.count == 2 ? String(parts[1]) : ""
        let kind = info["type"]
        if kind == "read" { return ("type=read:status=EPERM" + (id.isEmpty ? "" : ":id="+id),nil) }
        if kind == "write" {
            pendingID = id
            payload = ""
        }
        guard let current = pendingID else { return (nil,nil) }
        let suffix = current.isEmpty ? "" : ":id="+current
        let status:String
        var result:String?
        if !allowed { status = "EPERM" }
        else if info["loc"] == "primary" { status = "ENOSYS" }
        else if kind == "write" && data.isEmpty { retainWrite = true; return (nil,nil) }
        else if kind != "wdata" || (!id.isEmpty && current != id) { status = "EINVAL" }
        else if info["mime"] == nil && data.isEmpty {
            result = SessionText.clipboard(Array(("c;" + payload).utf8)[...])
            status = result == nil ? "EINVAL" : "DONE"
        } else if info["mime"] == "dGV4dC9wbGFpbg==" {
            if payload.utf8.count + data.utf8.count <= 349528 {
                retainWrite = true
                payload += data
                return (nil,nil)
            }
            status = "EFBIG"
        } else { status = "ENOSYS" }
        return ("type=write:status="+status+suffix,result)
    }
}

struct LogoPresses {
    private var first = 0.0, last = 0.0
    private var count = 0
    mutating func tap(at time:Double) -> Bool {
        if count == 0 || time-last > 0.6 || time-first > 2 { first = time; count = 0 }
        last = time
        count += 1
        guard count == 6 else { return false }
        count = 0
        return true
    }
}

struct RemoteCommandResult:Codable {
    let stdout,stderr:String
    let exitStatus:UInt32
}

/// Linux reports aggregate CPU counters since boot. Derive usage from
/// successive samples and exclude guest counters already included in user.
struct ServerSample {
    static let command = #"LC_ALL=C; export LC_ALL; case "$(uname -s)" in Darwin) echo Darwin; sysctl -n hw.memsize; sysctl -n kern.boottime | awk -v now="$(date +%s)" '{print now-$4}'; vm_stat | awk 'NR==1{p=$8}/Pages free:|Pages inactive:|Pages speculative:/{n+=$NF}END{if(p>0)print p,n}'; top -l 2 -s 1 -n 0 | awk '/CPU usage:/{count++;i=$7}END{if(count==2) print i}'; df -Pk / ;; Linux) head -n 1 /proc/stat && grep -E '^(MemTotal|MemAvailable):' /proc/meminfo && cat /proc/uptime && df -Pk / ;; *) exit 1 ;; esac"#
    private(set) var sampledCPU:Double?
    let uptime:TimeInterval
    let memory,available,disk,used:Int64
    private let total,idle:UInt64

    init?(_ result:RemoteCommandResult) {
        guard result.exitStatus == 0, result.stdout.utf8.count <= 4096 else { return nil }
        let lines = result.stdout.split(separator:"\n").map { $0.split(whereSeparator:\.isWhitespace) }
        if lines.first?.first == "Darwin" {
            // vm_stat counts pages. Free + inactive + speculative is an
            // approximation of reclaimable memory, not memory pressure.
            guard lines.count==7,lines[0].count==1,lines[1].count==1,lines[2].count==1,
                  lines[3].count==2,lines[4].count==1,lines[6].count>=6,lines[6].last=="/",
                  let ram=Int64(lines[1][0]),ram>0,
                  let seconds=Double(lines[2][0]),(0...1e10).contains(seconds),
                  let page=Int64(lines[3][0]),page>0,
                  let pages=Int64(lines[3][1]),pages>=0,pages<=ram/page,
                  lines[4][0].last=="%",let percent=Double(lines[4][0].dropLast()),(0...100).contains(percent)
            else { return nil }
            let storage=Array(lines[6].suffix(5))
            guard let capacity=Int64(storage[0]),capacity>0,capacity<=Int64.max/1024,
                  let remaining=Int64(storage[2]),(0...capacity).contains(remaining) else { return nil }
            // APFS shares space between volumes. The root volume's own
            // block count excludes most user data on current macOS.
            disk=capacity*1024
            used=(capacity-remaining)*1024
            uptime=seconds
            memory=ram
            available=page*pages
            total=0
            idle=0
            sampledCPU=1-percent/100
            return
        }
        guard lines.count == 6, lines[0].first == "cpu", lines[0].count >= 9,
              lines[1].count == 3, lines[1][0] == "MemTotal:", lines[1][2] == "kB",
              lines[2].count == 3, lines[2][0] == "MemAvailable:", lines[2][2] == "kB",
              lines[3].count == 2, let seconds = Double(lines[3][0]), (0...1e10).contains(seconds),
              lines[5].count >= 6, lines[5].last == "/" else { return nil }
        let ticks = lines[0][1...8].compactMap { UInt64($0) }
        guard ticks.count == 8, ticks.allSatisfy({ $0 <= UInt64.max/8 }) else { return nil }
        func size(_ value:Substring) -> Int64? {
            guard let n = Int64(value), n >= 0, n <= Int64.max/1024 else { return nil }
            return n*1024
        }
        let storage = lines[5].suffix(5)
        guard let ram = size(lines[1][1]), ram > 0, let free = size(lines[2][1]), free <= ram,
              let disk = size(storage[storage.startIndex]), disk > 0,
              let used = size(storage[storage.startIndex+1]), used <= disk else { return nil }
        uptime = seconds
        total = ticks.reduce(0,+)
        idle = ticks[3]+ticks[4]
        memory = ram
        available = free
        self.disk = disk
        self.used = used
    }

    func utilization(since prior:Self) -> Double? {
        guard uptime > prior.uptime, total > prior.total, idle >= prior.idle,
              idle-prior.idle <= total-prior.total else { return nil }
        return 1 - Double(idle-prior.idle)/Double(total-prior.total)
    }
}

// Permission is local to this installation and this exact displayed name.
// Importing or renaming a server cannot opt a different label into Spotlight.
struct SearchListing:Equatable {
    let id:UUID
    let title:String

    init(_ host:Host) {
        id = host.id
        title = host.name
    }
    var token:String {
        Data(SHA256.hash(data:Data((id.uuidString + "/" + title).utf8))).base64EncodedString()
    }
}
