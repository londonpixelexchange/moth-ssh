import CoreLocation
import Foundation

@main enum LocationSampleTests {
    static func main() {
        let a = UUID(), b = UUID()
        let now = Date(timeIntervalSince1970:1_700_000_000)
        func sample(_ age:Double, _ latitude:Double = 10, accuracy:Double = 100) -> CLLocation {
            CLLocation(coordinate:.init(latitude:latitude,longitude:10),altitude:0,
                       horizontalAccuracy:accuracy,verticalAccuracy:-1,timestamp:now.addingTimeInterval(-age))
        }
        var samples = LocationSamples()
        samples.reset(at:now.addingTimeInterval(-120))
        precondition(!samples.accept(sample(60),for:a,now:now))
        precondition(!samples.accept(sample(-1),for:a,now:now))
        precondition(!samples.accept(sample(20,accuracy:-1),for:a,now:now))
        precondition(samples.accept(sample(20),for:a,now:now))
        precondition(!samples.accept(sample(19,10.001),for:a,now:now))
        precondition(!samples.accept(sample(21,11),for:a,now:now))
        precondition(samples.accept(sample(18,11),for:a,now:now))
        precondition(samples.accept(sample(18,11),for:b,now:now))
        samples.disconnect(a)
        precondition(samples.accept(sample(17,11),for:a,now:now))
        precondition(!samples.accept(sample(17,11),for:b,now:now))
        samples.reset(at:now.addingTimeInterval(-10))
        precondition(!samples.accept(sample(17,11),for:a,now:now))
        precondition(!samples.accept(sample(10,12),for:b,now:now))
        precondition(samples.accept(sample(9,11),for:b,now:now))
        print("Location history clearing, sample age and per-session movement passed")
    }
}
