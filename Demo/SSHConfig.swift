import Foundation

/// Reads connection metadata only. No shell, filesystem or network access.
struct SSHConfig {
    struct Entry: Identifiable {
        let alias: String
        let host: String
        let user: String
        let port: String
        let identityNames: [String]
        var blocked: String?
        var jumps: [Entry] = []
        var id: String { alias.lowercased() }
        var endpoint: String { (IPv6Literal.canonical(host) ?? host.lowercased()) + ":" + port }

        struct Account: Hashable {
            let alias, host, user, port: String
        }
        func account(defaultUser:String) -> Account {
            Account(alias:id,host:host.lowercased(),
                    user:user.isEmpty ? defaultUser.trimmingCharacters(in:.whitespacesAndNewlines) : user,
                    port:port)
        }
    }

    // Build one index per review, shared by the rows, selection and Import.
    func reviewIssues(saved:[Host], defaultUser:String) -> [String:String] {
        let names = Set(saved.map { $0.name.lowercased() })
        let fallback = defaultUser.trimmingCharacters(in:.whitespacesAndNewlines)
        var issues = [String:String]()
        for entry in entries {
            if let reason = entry.blocked { issues[entry.id] = reason }
            else if names.contains(entry.id) { issues[entry.id] = String(localized:"Already saved") }
            else if (entry.jumps + [entry]).contains(where:{ !JumpHost.validField($0.user.isEmpty ? fallback : $0.user) }) {
                issues[entry.id] = String(localized:"Enter a default username")
            }
        }
        return issues
    }

    struct Search {
        private let terms: [String]
        private let defaultUser: String

        init(_ query:String, defaultUser:String) {
            terms = query.split(whereSeparator:\.isWhitespace).map(String.init)
            self.defaultUser = defaultUser.trimmingCharacters(in:.whitespacesAndNewlines)
        }

        func matches(_ entry:Entry) -> Bool {
            guard !terms.isEmpty else { return true }
            var fields: [String] = []
            for node in [entry] + entry.jumps {
                let login = node.user.isEmpty ? defaultUser : node.user
                var names = Set([node.alias,node.host])
                if let literal = IPv6Literal.canonical(node.host) { names.insert(literal) }
                for name in names {
                    let endpoint = name + ":" + node.port
                    fields.append(login + "@" + endpoint)
                    if name.contains(":"), !name.hasPrefix("[") {
                        fields.append(login + "@[" + name + "]:" + node.port)
                    }
                }
            }
            return terms.allSatisfy { term in
                fields.contains { $0.localizedStandardContains(term) }
            }
        }
    }
    var entries: [Entry] = []
    var warnings: [String] = []

    enum Failure: LocalizedError {
        case invalid, large, malformed(Int)
        var errorDescription: String? {
            switch self {
            case .invalid: return String(localized:"Choose an OpenSSH config text file with named Host entries.")
            case .large: return String(localized:"Use a smaller config file (up to 512 KB and 500 named hosts).")
            case .malformed(let line): return String(localized:"Check the syntax on line \(line). No servers were saved.")
            }
        }
    }

    private struct Block {
        var patterns: [String]
        var fields: [String:String] = [:]
        var identities: [String] = []
        func matches(_ alias:String) -> Bool {
            var included = false
            for pattern in patterns {
                let exclude = pattern.hasPrefix("!")
                let test = exclude ? String(pattern.dropFirst()) : pattern
                if SSHConfig.match(test,alias) {
                    if exclude { return false }
                    included = true
                }
            }
            return included
        }
    }

    private static func match(_ pattern:String, _ alias:String) -> Bool {
        if pattern == "*" || pattern == alias { return true }
        guard pattern.contains("*") || pattern.contains("?") else { return false }
        let p = Array(pattern.utf8), s = Array(alias.utf8)
        var i = 0, j = 0, star = -1, resume = 0
        while j < s.count {
            if i < p.count && (p[i] == 63 || p[i] == s[j]) { i += 1; j += 1 }
            else if i < p.count && p[i] == 42 { star = i; resume = j; i += 1 }
            else if star >= 0 { resume += 1; j = resume; i = star + 1 }
            else { return false }
        }
        return p.dropFirst(i).allSatisfy { $0 == 42 }
    }

    private static func words(_ line:Substring, number:Int) throws -> [String] {
        var result: [String] = []
        var quote: Character?
        var escaping = false
        var token = ""
        var separator = false
        func flush() {
            if !token.isEmpty { result.append(token); token = "" }
        }
        for char in line {
            if escaping { token.append(char); escaping = false }
            else if char == "\\" && quote != "'" { escaping = true }
            else if let current = quote {
                if char == current { quote = nil } else { token.append(char) }
            } else if char == "\"" || char == "'" { quote = char }
            else if char == "#" && token.isEmpty { break }
            else if char.isWhitespace { flush() }
            else if char == "=" && !separator && (result.isEmpty || (result.count == 1 && token.isEmpty)) {
                flush()
                separator = true
            } else { token.append(char) }
        }
        guard !escaping && quote == nil else { throw Failure.malformed(number) }
        flush()
        return result
    }

    static func parse(_ data:Data) throws -> SSHConfig {
        guard data.count <= ImportFile.serverLimit else { throw Failure.large }
        guard let text = String(data:data,encoding:.utf8), !text.contains("\0"),
              !text.contains("PRIVATE KEY-----") else { throw Failure.invalid }
        var blocks = [Block(patterns:["*"])]
        var aliases: [String] = []
        var seen = Set<String>()
        var ignored = Set<String>()
        var conditional = false
        var patterns = 0
        let lines = text.trimmingCharacters(in:CharacterSet(charactersIn:"\u{FEFF}")).split(omittingEmptySubsequences:false,whereSeparator:\.isNewline)
        for (n,line) in lines.enumerated() {
            guard line.utf8.count <= 8192 else { throw Failure.large }
            let words = try words(line,number:n+1)
            guard let key = words.first?.lowercased() else { continue }
            let values = Array(words.dropFirst())
            if key == "host" {
                guard !values.isEmpty else { throw Failure.malformed(n+1) }
                conditional = false
                patterns += values.count
                guard patterns <= 2000, values.allSatisfy({ $0.utf8.count <= 255 }) else { throw Failure.large }
                blocks.append(Block(patterns:values.map { $0.lowercased() }))
                for value in values where !value.hasPrefix("!") && !value.contains("*") && !value.contains("?") {
                    if seen.insert(value.lowercased()).inserted { aliases.append(value) }
                }
                guard aliases.count <= 500 else { throw Failure.large }
                continue
            }
            if key == "match" { conditional = true; ignored.insert("Match"); continue }
            if conditional { continue }
            let index = blocks.count-1
            switch key {
            case "user","hostname","port","identityfile","proxyjump","proxycommand":
                guard let first = values.first, values.count == 1 || key == "proxycommand" else {
                    throw Failure.malformed(n+1)
                }
                if key == "identityfile" {
                    if first.lowercased() != "none", let filename = first.split(separator:"/").last {
                        blocks[index].identities.append(String(filename.prefix(96)))
                    }
                } else if blocks[index].fields[key] == nil {
                    blocks[index].fields[key] = first
                }
            case "include": ignored.insert("Include")
            case "localcommand","remotecommand": ignored.insert("Commands")
            default: ignored.insert("Other directives")
            }
        }
        guard !aliases.isEmpty else { throw Failure.invalid }
        var config = SSHConfig()
        config.warnings = ignored.sorted()
        func resolve(_ alias:String, explicitUser:String? = nil, explicitPort:String? = nil,
                     depth:Int = 0) -> Entry {
            var fields: [String:String] = [:]
            var names: [String] = []
            let lower = alias.lowercased()
            for block in blocks where block.matches(lower) {
                for (key,value) in block.fields where fields[key] == nil { fields[key] = value }
                if names.count < 5 { names += block.identities.prefix(5 - names.count) }
            }
            let host = (fields["hostname"] ?? alias).replacingOccurrences(of:"%h",with:alias)
            let user = explicitUser ?? fields["user"] ?? ""
            let port = explicitPort ?? fields["port"] ?? "22"
            var reason: String?
            if (fields["proxycommand"] ?? "none").lowercased() != "none" {
                reason = String(localized:"ProxyCommand is unsupported")
            } else if !port.utf8.allSatisfy({ (48...57).contains($0) }) || (UInt16(port) ?? 0) == 0 {
                reason = String(localized:"Invalid port")
            } else if host.isEmpty || host.hasPrefix("-") || host.utf8.count > 255 ||
                        (host.contains(where:{ "[]:".contains($0) }) && IPv6Literal.canonical(host) == nil) ||
                        [host,user,alias].contains(where:{ !$0.isEmpty && (!JumpHost.validField($0) || $0.contains(where:{ "%$@/".contains($0) })) }) {
                reason = String(localized:"Unsupported address or token")
            }
            var entry = Entry(alias:alias,host:host,user:user,port:UInt16(port).map(String.init) ?? port,
                              identityNames:names,blocked:reason)
            guard reason == nil, let proxy = fields["proxyjump"], proxy.lowercased() != "none" else { return entry }
            entry.blocked = String(localized:"Invalid, circular or unsupported jump route")
            let parts = proxy.split(separator:",",omittingEmptySubsequences:false)
            guard depth + parts.count <= 4 else { return entry }
            var seenEndpoints = Set([entry.endpoint])
            for part in parts {
                let pair = part.split(separator:"@",omittingEmptySubsequences:false)
                guard pair.count <= 2, let raw = pair.last, !raw.isEmpty, pair.first != "" else { return entry }
                let name = pair.count == 2 ? String(pair[0]) : nil
                let address:String
                let number:String?
                if raw.first == "[", let end = raw.firstIndex(of:"]") {
                    address = String(raw[..<end].dropFirst())
                    let suffix = raw[raw.index(after:end)...]
                    guard IPv6Literal.canonical(address) != nil, suffix.isEmpty || suffix.first == ":" else { return entry }
                    number = suffix.isEmpty ? nil : String(suffix.dropFirst())
                } else {
                    let fields = raw.split(separator:":",omittingEmptySubsequences:false)
                    guard fields.count <= 2 else { return entry }
                    address = String(fields[0])
                    number = fields.count == 2 ? String(fields[1]) : nil
                }
                guard !address.isEmpty, address.utf8.count <= 255,
                      !address.contains(where:{ "[]*?!".contains($0) }) else { return entry }
                var jump = resolve(address,explicitUser:name,explicitPort:number,depth:depth+parts.count)
                guard jump.blocked == nil, parts.count == 1 || jump.jumps.isEmpty else { return entry }
                let prior = jump.jumps
                jump.jumps = []
                for node in prior + [jump] {
                    guard seenEndpoints.insert(node.endpoint).inserted else { return entry }
                    entry.jumps.append(node)
                }
            }
            entry.blocked = nil
            return entry
        }
        config.entries = aliases.map { resolve($0) }
        return config
    }
}
