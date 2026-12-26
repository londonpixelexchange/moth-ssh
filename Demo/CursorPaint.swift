import Foundation

struct CursorPaint: Codable, Equatable {
    var mode = "Breathe"
    var period = 1.4
    var radius = 0.0
    var thickness = 2.0
    var stops: [Int] = []
    var angle = 90.0
    private var savedSolid: Int?
    private var savedGradient: [Int]?

    var kind: Int { min(2,stops.count) }

    mutating func select(_ kind:Int, accent:Int, secondary:Int) {
        guard (0...2).contains(kind), kind != self.kind else { return }
        if self.kind == 1 { savedSolid = stops.first }
        if self.kind == 2 { savedGradient = stops }
        let first = stops.first ?? savedSolid ?? accent
        switch kind {
        case 0: stops = []
        case 1: stops = [savedSolid ?? first]
        default: stops = savedGradient ?? [first,secondary]
        }
    }

    static func read(_ data:Data) -> Self {
        guard var paint = try? JSONDecoder().decode(Self.self,from:data) else { return Self() }
        if !["Breathe","Blink"].contains(paint.mode) { paint.mode = "Breathe" }
        paint.angle = min(360,max(0,paint.angle))
        paint.period = min(5,max(0.2,paint.period))
        paint.radius = min(16,max(0,paint.radius))
        paint.thickness = min(8,max(0.5,paint.thickness))
        let rgb = 0...0xFFFFFF
        paint.stops = Array(paint.stops.prefix(6).filter(rgb.contains))
        if let solid = paint.savedSolid, !rgb.contains(solid) { paint.savedSolid = nil }
        if let gradient = paint.savedGradient,
           !(2...6).contains(gradient.count) || !gradient.allSatisfy(rgb.contains) {
            paint.savedGradient = nil
        }
        return paint
    }
}
