import CoreLocation
import Foundation

@main enum LocationSampleTests {
    static func main() throws {
        let a = UUID(), b = UUID()
        let now = Date(timeIntervalSince1970:1_700_000_000)
        func sample(_ age:Double, _ latitude:Double = 10, accuracy:Double = 100) -> CLLocation {
            CLLocation(coordinate:.init(latitude:latitude,longitude:10),altitude:0,
                       horizontalAccuracy:accuracy,verticalAccuracy:-1,timestamp:now.addingTimeInterval(-age))
        }
        for authorised in [false,true] {
            for flags in 0..<16 {
                let run = LocationSamples.shouldRun(enabled:flags & 1 != 0, connected:flags & 2 != 0,
                    authorized:authorised, foreground:flags & 4 != 0, running:flags & 8 != 0)
                precondition(run == (authorised && [7,11,15].contains(flags)))
            }
        }
        print("32 location permission, connection and background state combinations passed")
        var samples = LocationSamples()
        precondition(!samples.accept(sample(20),for:a,now:now))
        samples.connect(a,at:now.addingTimeInterval(-120))
        samples.connect(b,at:now.addingTimeInterval(-19))
        precondition(!samples.accept(sample(20),for:b,now:now))
        precondition(!samples.accept(sample(19),for:b,now:now))
        precondition(!samples.accept(sample(20,accuracy:.infinity),for:a,now:now))
        precondition(!samples.accept(sample(60),for:a,now:now))
        precondition(!samples.accept(sample(-1),for:a,now:now))
        precondition(!samples.accept(sample(20,accuracy:-1),for:a,now:now))
        precondition(samples.accept(sample(20),for:a,now:now))
        precondition(!samples.accept(sample(19,10.001),for:a,now:now))
        precondition(!samples.accept(sample(21,11),for:a,now:now))
        precondition(!samples.accept(sample(19.5,11),for:a,now:now))
        samples.connect(a,at:now)
        precondition(samples.accept(sample(18,11),for:a,now:now))
        precondition(samples.accept(sample(18,11),for:b,now:now))
        samples.disconnect(a)
        precondition(!samples.accept(sample(17,11),for:a,now:now))
        samples.connect(a,at:now.addingTimeInterval(-17.5))
        precondition(!samples.accept(sample(18,11),for:a,now:now))
        precondition(samples.accept(sample(17,11),for:a,now:now))
        precondition(!samples.accept(sample(17,11),for:b,now:now))
        samples.reset(at:now.addingTimeInterval(-10))
        precondition(!samples.accept(sample(17,11),for:a,now:now))
        precondition(!samples.accept(sample(10,12),for:b,now:now))
        precondition(samples.accept(sample(9,11),for:b,now:now))
        print("Location history clearing, session start, out-of-order fixes and movement passed")
        let entry = ConnectionLocation(id:a,host:"example.invalid",date:now,
                                       coordinate:.init(latitude:-12.34567,longitude:34.56789))!
        precondition(entry.latitude == -12.35 && entry.longitude == 34.57)
        let archived = try JSONEncoder().encode([entry])
        let original = try ConnectionLocation.restore(archived)
        precondition(original.count == 1 && original.first?.id == a && original.first?.date == now)
        func row(_ id:UUID,host:String = "example.invalid",latitude:Double = 1.2345) -> [String:Any] {
            ["id":id.uuidString,"host":host,"date":now.timeIntervalSinceReferenceDate,
             "latitude":latitude,"longitude":-4.5678]
        }
        var rows:[Any] = [NSNull(),["host":"placeholder"],row(a,latitude:91),
                          row(a,host:"a\u{202e}b"),row(a),row(a),row(b)]
        for _ in 0..<120 { rows.append(row(UUID())) }
        let restored = try ConnectionLocation.restore(JSONSerialization.data(withJSONObject:rows))
        precondition(restored.count == 100 && Set(restored.map(\.id)).count == 100)
        precondition(restored[0].id == a && restored[1].id == b)
        precondition(restored.allSatisfy { $0.host == "example.invalid" && $0.latitude == 1.23 && $0.longitude == -4.57 })
        print("Location history compatibility, rounding, partial recovery and retention passed")
    }
}
