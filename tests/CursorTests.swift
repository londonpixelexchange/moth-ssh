import Foundation

@main enum CursorTests {
    static func main() throws {
        let legacy = Data(#"{"mode":"Blink","period":2,"radius":1.5,"thickness":2,"stops":[1,2,3],"angle":37}"#.utf8)
        var paint = CursorPaint.read(legacy)
        precondition(paint.mode == "Blink" && paint.kind == 2 && paint.stops == [1,2,3])
        paint.select(2,accent:9,secondary:8)
        precondition(paint.stops == [1,2,3])
        paint.select(1,accent:9,secondary:8)
        precondition(paint.stops == [1])
        paint.stops = [44]
        paint.select(0,accent:9,secondary:8)
        precondition(paint.stops.isEmpty)
        paint = CursorPaint.read(try JSONEncoder().encode(paint))
        paint.select(2,accent:9,secondary:8)
        precondition(paint.stops == [1,2,3] && paint.angle == 37)
        paint.stops = [4,5,6,7,8,9]
        paint.select(1,accent:9,secondary:8)
        precondition(paint.stops == [44])
        paint.select(2,accent:9,secondary:8)
        precondition(paint.stops == [4,5,6,7,8,9])
        paint = CursorPaint()
        paint.select(2,accent:9,secondary:8)
        precondition(paint.stops == [9,8])
        paint.angle = 1e30
        paint.period = -1
        paint.stops = [0,1,2,3,4,5,6]
        paint = CursorPaint.read(try JSONEncoder().encode(paint))
        precondition(paint.angle == 360 && paint.period == 0.2 && paint.stops.count == 6)
        precondition(CursorPaint.read(Data()) == CursorPaint())
        print("Cursor colour modes, legacy settings, reset and bounds passed")
    }
}
