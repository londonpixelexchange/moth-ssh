import Foundation
import AVFAudio

@main enum BellTests {
    static func main() throws {
        let directory = URL(fileURLWithPath:"../moth-app/Moth/Resources/Bell Sounds",isDirectory:true)
        let sounds = try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
            .filter { $0.pathExtension == "wav" }
        precondition(sounds.count == 54)
        for sound in sounds {
            let player = try AVAudioPlayer(contentsOf:sound)
            precondition(player.duration > 0)
        }
        print("All 54 Moth bells opened with AVAudioPlayer")
        var flash = BellGate(interval:0.65)
        precondition(flash.accept(0))
        for tick in 1...64 { precondition(!flash.accept(Double(tick)/100)) }
        precondition(flash.accept(0.65))
        print("Full-screen flash burst suppression passed")
        var gate = BellGate()
        var count = BellCounter()
        count.receive(4)
        precondition(gate.accept(0))
        count.receive(2)
        precondition(!gate.accept(0.15) && count.value == 6)
        precondition(gate.accept(0.21))
        count.receive(Int.max)
        precondition(count.value == Int(Int32.max))
        count.clear()
        precondition(count.value == 0)
        print("Bell burst counting, rate limiting and clearing passed")
    }
}
