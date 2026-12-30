import CryptoKit
import Foundation

#if canImport(ActivityKit) && !os(macOS)
import ActivityKit
struct CommandClock:ActivityAttributes {
    struct ContentState:Codable,Hashable {
        var ended:Date?
        var exit:Int?
        var percent:Int?
        var finished:Bool { ended != nil }
        var failed:Bool { finished && (exit ?? 0) != 0 }
    }
    let started:Date
    var themeID:String?
    var title:String?
}

#endif

enum FavouriteLink {
    static func url(_ name:String)->URL {
        // The token contains hex digits only.
        URL(string:"mothssh://favourites/"+token(name))!
    }
    static func key(_ url:URL) -> String? {
        let prefix = "mothssh://favourites/"
        let value = url.absoluteString
        guard value.hasPrefix(prefix), value.utf8.count == prefix.utf8.count + 64 else { return nil }
        let digest = value.dropFirst(prefix.count)
        guard digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return String(digest)
    }

    static func uniqueMatch<T>(_ key:String, in candidates:[T], name:(T)->String?) -> T? {
        guard key != token("") else { return nil }
        var result:T?
        for candidate in candidates {
            guard let label = name(candidate), token(label) == key else { continue }
            guard result == nil else { return nil }
            result = candidate
        }
        return result
    }

    static func token(_ name:String)->String {
        SHA256.hash(data:Data(name.precomposedStringWithCanonicalMapping.utf8))
            .map { String(format:"%02x",$0) }.joined()
    }
}
