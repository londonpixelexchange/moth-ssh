import CoreLocation
import Foundation

// Discard cached fixes from before each individual SSH connection. The
// movement threshold is relative to the last recorded point, while every
// fresh observation advances the timestamp used to reject stale callbacks.
struct LocationSamples {
    // Only an existing foreground recording may continue in the background.
    static func shouldRun(enabled:Bool, connected:Bool, authorized:Bool,
                          foreground:Bool, running:Bool) -> Bool {
        enabled && connected && authorized && (foreground || running)
    }

    private struct Session {
        var since: Date
        var point: CLLocationCoordinate2D?
    }
    private var sessions = [UUID:Session]()

    mutating func connect(_ id:UUID, at date:Date = Date()) {
        if sessions[id] == nil { sessions[id] = Session(since:date) }
    }

    mutating func reset(at date:Date = Date()) {
        for id in sessions.keys { sessions[id] = Session(since:date) }
    }

    mutating func disconnect(_ id:UUID) { sessions[id] = nil }

    func valid(_ location:CLLocation, now:Date = Date()) -> Bool {
        location.timestamp <= now && now.timeIntervalSince(location.timestamp) < 60 &&
        CLLocationCoordinate2DIsValid(location.coordinate) &&
        location.horizontalAccuracy.isFinite && location.horizontalAccuracy >= 0
    }

    mutating func accept(_ location:CLLocation, for id:UUID, now:Date = Date()) -> Bool {
        guard valid(location,now:now), let session = sessions[id],
              location.timestamp > session.since else { return false }
        sessions[id]?.since = location.timestamp
        if let point = session.point {
            let previous = CLLocation(latitude:point.latitude,longitude:point.longitude)
            guard previous.distance(from:location) >= 1000 else { return false }
        }
        sessions[id]?.point = location.coordinate
        return true
    }
}

struct ConnectionLocation: Codable, Identifiable {
    static let limit = 100
    let id: UUID
    let host: String
    let date: Date
    let latitude, longitude: Double

    init?(id:UUID = UUID(), host:String, date:Date, coordinate:CLLocationCoordinate2D) {
        guard !host.isEmpty, host.utf8.count <= 1024,
              !host.unicodeScalars.contains(where:{ $0.properties.isBidiControl || $0.properties.isWhitespace ||
                  $0.properties.generalCategory == .control }),
              date.timeIntervalSinceReferenceDate.isFinite,
              CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        self.id = id
        self.host = host
        self.date = date
        latitude = (coordinate.latitude*100).rounded()/100
        longitude = (coordinate.longitude*100).rounded()/100
    }

    private struct Slot:Decodable {
        let entry:ConnectionLocation?
        init(from decoder:Decoder) { entry = try? ConnectionLocation(from:decoder) }
    }

    static func restore(_ data:Data) throws -> [Self] {
        let rows = try JSONDecoder().decode([Slot].self,from:data)
        var seen = Set<UUID>()
        var result = [Self]()
        for row in rows {
            guard let item = row.entry,
                  let entry = Self(id:item.id,host:item.host,date:item.date,
                                   coordinate:.init(latitude:item.latitude,longitude:item.longitude)),
                  seen.insert(item.id).inserted else { continue }
            result.append(entry)
            if result.count == limit { break }
        }
        return result
    }
}
