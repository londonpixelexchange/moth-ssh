import UIKit
import Metal

/// Offscreen capture includes readback. It measures consistent drawing
/// workloads, not display refresh rates, input latency or energy consumption.
@main @MainActor enum RendererProfile {
    static func main() {
        let gpu=MTLCreateSystemDefaultDevice() == nil ? nil : MetalRenderController()
        defer { gpu?.close() }
        for size in [CGSize(width:390,height:480),CGSize(width:1024,height:768)] {
            autoreleasepool {
                let view=TerminalView(frame:CGRect(origin:.zero,size:size))
                defer { view.updateUiClosed() }
                view.contentScaleFactor=2
                view.layoutIfNeeded()
                let row="\u{1b}[32m12:34:56\u{1b}[0m  \u{1b}[1mready\u{1b}[0m  \u{1b}[4mfile.swift\u{1b}[0m  東京\r\n"
                view.feed(text:String(repeating:row,count:60))
                let format=UIGraphicsImageRendererFormat()
                format.scale=view.contentScaleFactor
                format.opaque=true
                let raster=UIGraphicsImageRenderer(size:size,format:format)
                var native=[UInt64](),metal=[UInt64]()
                for iteration in 0..<35 {
                    autoreleasepool {
                        view.feed(text:"\(iteration) "+row)
                        let now=DispatchTime.now().uptimeNanoseconds
                        let image=raster.image { _ in view.draw(view.bounds) }
                        let elapsed=DispatchTime.now().uptimeNanoseconds-now
                        if iteration>=5 {native.append(elapsed)}
                        precondition(image.cgImage?.width==Int(size.width*format.scale))
                        if let gpu {
                            let begin=DispatchTime.now().uptimeNanoseconds
                            guard let other=gpu.image(view,offscreen:true) else {preconditionFailure("Metal capture failed")}
                            let duration=DispatchTime.now().uptimeNanoseconds-begin
                            if iteration>=5 {metal.append(duration)}
                            precondition(other.width==image.cgImage?.width && other.height==image.cgImage?.height)
                        }
                    }
                }
                func printTimes(_ name:String,_ values:[UInt64]) {
                    let sorted=values.sorted()
                    guard !sorted.isEmpty else { print("\(name) unavailable");return }
                    let median=sorted[sorted.count/2]/1000
                    let p95=sorted[(sorted.count*95-1)/100]/1000
                    print("\(Int(size.width))x\(Int(size.height)) @2x \(name) offscreen p50 \(median) µs p95 \(p95) µs")
                }
                printTimes("Core Graphics",native)
                printTimes("Metal",metal)
            }
        }
    }
}
