import Foundation
import MothSSH

// Disposable fixtures only. Keep key bytes out of Swift strings.
enum Policy: UInt8 { case automatic, hybrid, composite }

func run(port: UInt16, user: String, identity: URL, password: String,
         pin: String, policy: Policy) throws -> (Int32, MothReport) {
    var secret = try Data(contentsOf: identity)
    defer { secret.resetBytes(in: secret.indices) }
    guard !secret.contains(0), !pin.utf8.contains(0), !password.utf8.contains(0),
          !user.utf8.contains(0) else { throw CocoaError(.fileReadCorruptFile) }
    secret.append(0)
    var report = MothReport()
    let status = secret.withUnsafeBytes { bytes in
        moth_probe(port, user, bytes.bindMemory(to: CChar.self).baseAddress,
                   password, pin, policy.rawValue, &report)
    }
    return (status, report)
}
