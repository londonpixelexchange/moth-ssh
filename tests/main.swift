import Foundation
import MothSSH

let args = CommandLine.arguments
guard args.count == 7, let port = UInt16(args[1]), let raw = UInt8(args[5]),
      let policy = Policy(rawValue: raw) else { exit(64) }
do {
    let pin = try String(contentsOfFile: args[4], encoding: .utf8)
    let (code, result) = try run(port: port, user: args[2],
        identity: URL(fileURLWithPath: args[3]), password: args[6], pin: pin, policy: policy)
    if code != 0 { print("error \(code)") }
    else {
        guard result.exchanges >= 2 else { exit(65) }
        print("ok \(result.hybrid) \(result.composite_host) \(result.composite_user)")
    }
} catch { exit(66) }
