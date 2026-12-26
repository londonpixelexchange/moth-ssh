import CoreLocation
import Foundation

// Keep only the samples needed to detect movement during live connections.
struct LocationSamples {
    private var last = [UUID:CLLocation]()
    private var cutoff = Date()

    mutating func reset(at date:Date = Date()) {
        last.removeAll()
        cutoff = date
    }

    mutating func disconnect(_ id:UUID) { last[id] = nil }

    func valid(_ location:CLLocation, now:Date = Date()) -> Bool {
        location.timestamp > cutoff && location.timestamp <= now &&
        now.timeIntervalSince(location.timestamp) < 60 &&
        CLLocationCoordinate2DIsValid(location.coordinate) && location.horizontalAccuracy >= 0
    }

    mutating func accept(_ location:CLLocation, for id:UUID, now:Date = Date()) -> Bool {
        guard valid(location,now:now) else { return false }
        if let previous = last[id] {
            guard location.timestamp > previous.timestamp,
                  previous.distance(from:location) >= 1000 else { return false }
        }
        last[id] = location
        return true
    }
}
