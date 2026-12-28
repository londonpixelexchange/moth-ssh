import MothSSH
import Foundation

@main enum IdentityTests {
    static func main() {
        let pass = UUID().uuidString
        for kind in UInt8(1)...8 {
            print("Checking identity type",kind)
            fflush(stdout)
            var key = [UInt8](repeating:0,count:65536)
            var pub = [UInt8](repeating:0,count:16384)
            var fp = [UInt8](repeating:0,count:128)
            func checkCleared() {
                precondition(key.allSatisfy { $0 == 0 } && pub.allSatisfy { $0 == 0 } && fp.allSatisfy { $0 == 0 })
            }
            precondition(moth_identity(kind,"",pass,&key,&pub,&fp) == 0, "Generation failed for \(kind)")
            let encrypted = String(cString:key)
            let expected = fp
            let original = pub
            precondition(moth_identity(0,encrypted,"wrong",&key,&pub,&fp) != 0)
            checkCleared()
            precondition(moth_identity(0,encrypted,pass,&key,&pub,&fp) == 0)
            precondition(expected == fp && pub == original)
            // An import passphrase does not have to become the storage passphrase.
            precondition(moth_prepare_identity(0,encrypted,pass,"",&key,&pub,&fp) == 0)
            let deviceKey = String(cString:key)
            precondition(key.dropFirst(deviceKey.utf8.count).allSatisfy { $0 == 0 })
            let exportPass = UUID().uuidString
            precondition(moth_prepare_identity(0,deviceKey,"",exportPass,&key,&pub,&fp) == 0)
            let exported = String(cString:key)
            precondition(moth_prepare_identity(0,exported,pass,"",&key,&pub,&fp) != 0)
            checkCleared()
            precondition(moth_prepare_identity(0,exported,exportPass,"",&key,&pub,&fp) == 0)
            precondition(expected == fp && pub == original)
            precondition(moth_prepare_identity(kind,"","","",&key,&pub,&fp) == 0)
            let generated = String(cString:key)
            precondition(moth_prepare_identity(0,generated,"",exportPass,&key,&pub,&fp) == 0)
            let algorithm = String(cString:pub).prefix { $0 != " " }
            precondition(moth_identity(0,generated,"",&key,&pub,&fp) != 0)
            checkCleared()
            print(algorithm, "encrypted round trip OK")
        }
    }
}
