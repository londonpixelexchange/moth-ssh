import Foundation

@main enum ConfigTests {
    static func main() throws {
        let result = try SSHConfig.parse(Data("""
        User default
        Host prod* !prod2
          Port=2201
          User later
        Host prod1 prod2
          HostName %h.example.org # comment
          IdentityFile "~/.ssh/a key"
          Port 2202
        Host prod1
          HostName ignored
        Host relay
          ProxyJump jump
        Host broken
          Port 65536
        Host v6
          HostName 2001:db8::1
        Match exec "false"
          User wrong
        Host *
          Port 2222
          RemoteCommand ignored
          Include extra
        """.utf8))
        let list = result.entries
        precondition(list.count == 5)
        precondition(list[0].host == "prod1.example.org" && list[0].port == "2201")
        precondition(list[1].user == "default" && list[1].port == "2202")
        precondition(list[1].identityNames == ["a key"])
        precondition(list[2].blocked == nil && list[2].jumps.first?.host == "jump" && list[3].blocked != nil)
        precondition(list[4].host == "2001:db8::1" && list[4].port == "2222")
        precondition(result.warnings.contains("Include") && result.warnings.contains("Match"))
        let aliases = try SSHConfig.parse(Data("""
        Host lab
          HostName shell.example.org
          Port 3555
          User dev
          ProxyJump relay
        Host LAB
          HostName ignored.example.org
        Host relay
          HostName bridge.example.org
          Port 2222
        Host *
          User fallback
          Port 22
        """.utf8)).entries
        precondition(aliases.count == 2)
        let lab = aliases[0]
        precondition(lab.blocked == nil && lab.alias == "lab" && lab.host == "shell.example.org")
        precondition(lab.port == "3555" && lab.user == "dev")
        precondition(lab.jumps.count == 1 && lab.jumps[0].host == "bridge.example.org")
        precondition(lab.jumps[0].user == "fallback" && lab.jumps[0].port == "2222")
        let crlf = try SSHConfig.parse(Data("Host a\r\nHostName = server.local\r\nPort 0022\r\n".utf8))
        precondition(crlf.entries[0].host == "server.local" && crlf.entries[0].port == "22")
        for bad in ["","Host *","Host a\nPort","Host a\nUser \"test","-----BEGIN OPENSSH PRIVATE KEY-----\nHost x",String(repeating:"a",count:524289)] {
            precondition((try? SSHConfig.parse(Data(bad.utf8))) == nil)
        }
        let routes = try SSHConfig.parse(Data("""
        Host inside
          ProxyJump admin@gate:2223,ops@[::1]:2224
        Host gate
          HostName gateway.example
          User test
        Host middle
          ProxyJump gate
        Host private
          ProxyJump middle
        """.utf8)).entries
        precondition(routes[0].jumps.map(\.host) == ["gateway.example","::1"])
        precondition(routes[0].jumps.map(\.user) == ["admin","ops"])
        precondition(routes[0].jumps.map(\.port) == ["2223","2224"])
        precondition(routes[3].jumps.map(\.alias) == ["gate","middle"])
        for route in ["a","a,b","a,,b","@bad","bad:0","bad:","[::1","a,b,c,d,e","b\nHost b\n ProxyCommand ssh x"] {
            let parsed = try SSHConfig.parse(Data("Host a\n ProxyJump \(route)".utf8))
            precondition(parsed.entries[0].blocked != nil)
        }
        let v6 = try SSHConfig.parse(Data("""
        Host same
          HostName 2001:0DB8:0:0:0:0:0:1
          ProxyJump [2001:db8::1]:0022
        Host chain
          ProxyJump relay,[2001:db8::1]
        Host relay
          HostName [2001:0db8::1]
        Host different
          HostName 2001:0DB8:0:0:0:0:0:1
          ProxyJump [2001:db8::1]:2222
        Host broken
          ProxyJump [not:ipv6]:22
        Host embedded
          HostName [::1]:3555
        """.utf8)).entries
        precondition(v6.count == 6)
        precondition([0,1,4,5].allSatisfy { v6[$0].blocked != nil })
        precondition(v6[2].blocked == nil && v6[3].blocked == nil)
        precondition(v6[3].jumps.count == 1 && v6[3].jumps[0].port == "2222")
        precondition(SSHConfig.Search("ops@[2001:db8::1]:22",defaultUser:"ops").matches(v6[2]))
        precondition(SSHConfig.Search("ops@2001:0DB8:0:0:0:0:0:1",defaultUser:"ops").matches(v6[3]))
        print("Config review detects equivalent IPv6 hops, invalid literals and distinct ports")
        let nodes = try SSHConfig.parse(Data("""
        Host edge
          HostName bridge.example
          User dev
        Host internal
          ProxyJump edge
        Host admin
          ProxyJump root@edge
        Host other
          ProxyJump edge:2222
        Host direct
          HostName bridge.example
          User dev
        """.utf8)).entries
        let key = UUID()
        let keys = [nodes[0].account(defaultUser:""):key]
        precondition(keys[nodes[1].jumps[0].account(defaultUser:"ops")] == key)
        precondition(keys[nodes[2].jumps[0].account(defaultUser:"ops")] == nil)
        precondition(keys[nodes[3].jumps[0].account(defaultUser:"ops")] == nil)
        precondition(keys[nodes[4].account(defaultUser:"ops")] == nil)
        precondition(nodes[1].account(defaultUser:" ops ").user == "ops")
        precondition(nodes[1].account(defaultUser:"Ops") != nodes[1].account(defaultUser:"ops"))
        func matches(_ entry:SSHConfig.Entry, _ query:String) -> Bool {
            SSHConfig.Search(query,defaultUser:" ops ").matches(entry)
        }
        precondition(matches(nodes[1],"  BRIDGE.Example "))
        precondition(matches(nodes[2],"root"))
        precondition(!matches(nodes[1],"root"))
        precondition(matches(nodes[1],"OPS@internal dev@edge:22"))
        precondition(matches(nodes[3],"other  dev@bridge.example:2222"))
        precondition(!matches(nodes[1],"internal bridge.example:2222"))
        precondition(matches(routes[0],"inside ops@[::1]:2224 admin@gate:2223"))
        precondition(matches(routes[0],"  \n  "))
        let named = SSHConfig.Entry(alias:"café",host:"internal.example",user:"a",port:"22",identityNames:["private-key"])
        precondition(matches(named,"cafe internal.example"))
        precondition(!matches(named,"private-key"))
        print("Jump search and per-account key selection passed")
        let review = try SSHConfig.parse(Data("Host demo\n User dev\n ProxyJump relay\nHost relay\nHost explicit\n User dev\nHost bad\n User a\u{1b}b".utf8))
        let saved = [Host(address:Destination(host:"other.invalid",user:"dev",label:"EXPLICIT"))]
        for invalid in ["", "a b", "a\u{7f}b"] {
            let issues = review.reviewIssues(saved:saved,defaultUser:invalid)
            precondition(Set(issues.keys) == ["demo","relay","explicit","bad"])
        }
        let resolved = review.reviewIssues(saved:saved,defaultUser:" ops ")
        precondition(Set(resolved.keys) == ["explicit","bad"])
        let large = SSHConfig(entries:(0..<500).map {
            SSHConfig.Entry(alias:"server\($0)",host:"test.invalid",user:"dev",port:"22",identityNames:[])
        })
        let existing = (0..<500).map { Host(address:Destination(host:"SERVER\($0)",user:"dev")) }
        precondition(large.reviewIssues(saved:existing,defaultUser:"").count == 500)
        print("Shared import eligibility for 500 aliases, duplicate names and missing jump accounts passed")
        print("Config parser checks passed")
    }
}
