import Foundation
import MothSSH

@main enum RouteTests {
    static func main() throws {
        let args = CommandLine.arguments
        let env = ProcessInfo.processInfo.environment
        let host = env["TEST_INVALID_NAME"] == "1" ? String(repeating:"x",count:256) : "127.0.0.1"
        var route = [Login]()
        for i in stride(from:2,to:args.count,by:3) {
            let node = JumpHost(host:host,user:args[1],port:args[i],pin:args[i+1])
            route.append(Login(node:node,key:try Data(contentsOf:URL(fileURLWithPath:args[i+2]))))
        }
        let mode = Transport(rawValue:env["MODE"] ?? "SSH")!
        let destination = Destination(transport:mode,keepalive:1,eternalPort:env["ETPORT"])
        guard let handle = Login.open(route,destination:destination) else { exit(1) }
        defer { moth_close(handle) }
        var data = [UInt8](repeating:0,count:16384)
        var index = -1, output = ""
        var installed = false
        var waitingForRekey = false
        func sendInput() {
            let bytes = Array("route-input\r".utf8)
            precondition(moth_write(handle,bytes,bytes.count,0,0))
        }
        let install = env["INSTALL_KEY"]
        let fingerprint = env["INSTALL_FP"] ?? ""
        let start = Date()
        while Date().timeIntervalSince(start) < 15 {
            var n = 0
            let event = moth_poll(handle,&data,&n)
            let text = String(decoding:data.prefix(n),as:UTF8.self)
            switch event {
            case 0: usleep(5000)
            case 6:
                index += 1
                precondition(text == String(index))
            case 4:
                precondition(index == route.count-1)
                if waitingForRekey {
                    waitingForRekey = false
                    sendInput()
                }
            case 7,8: continue
            case 5:
                if mode == .telnet { index = 0 }
                precondition(moth_resume(handle))
                precondition(index == route.count-1)
                if env["TEST_REKEY"] == "server" {
                    waitingForRekey = true
                    continue
                }
                if env["TEST_REKEY"] == "1" {
                    waitingForRekey = true
                    precondition(moth_write(handle,nil,0,0,0))
                    continue
                }
                if let install {
                    precondition(!moth_install_public_key(handle,install+"\nextra",fingerprint))
                    precondition(!moth_install_public_key(handle,install,"wrong"))
                    precondition(moth_install_public_key(handle,install,fingerprint))
                    continue
                }
                fallthrough
            case 10,11,12:
                if let install {
                    guard let expected = env["EXPECT_INSTALL"], String(event) == (installed ? "11" : expected)
                    else { print("Unexpected install event",event); return }
                    if !installed && event != 12 {
                        installed = true
                        precondition(moth_install_public_key(handle,install,fingerprint))
                        continue
                    }
                    print("install",expected)
                }
                sendInput()
            case 1:
                output += text
                if output.contains("route-output") {
                    if env["TEST_REKEY"] == "server" {
                        precondition(!waitingForRekey && output.hasPrefix(String(repeating:"R",count:98304)))
                        precondition(output.utf8.filter { $0 == 82 }.count == 98304)
                    }
                    print(index, "shell")
                    return
                }
            default:
                print(index,event,text)
                return
            }
        }
        print("Timed out")
    }
}
