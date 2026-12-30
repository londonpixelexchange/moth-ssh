import Testing
import UIKit
import Metal
@testable import SwiftTerm

@MainActor
struct TerminalViewSecurityTests {
    private func makeView() -> TerminalView {
        TerminalView(frame: CGRect(x: 0, y: 0, width: 390, height: 480))
    }

    @Test func progressReportsWithoutShellIntegration() {
        let view = makeView()
        let terminal = view.getTerminal()
        var values = [UInt8?]()
        view.onProgressChange = { values.append($0) }
        view.feed(text:"\u{1b}]133;C\u{7}\u{1b}]9;4;1;2")
        #expect(terminal.shellCommands.isEmpty)
        #expect(values.isEmpty)
        view.feed(text:"5\u{7}\u{1b}]9;4;1;50\u{7}\u{1b}]9;4;0\u{7}")
        #expect(values == [25,50,nil])
        view.feed(text:"\u{1b}]133;B\u{7}test\u{1b}]133;C\u{7}\r\n")
        #expect(terminal.shellState == .running)
        view.feed(text:"\u{1b}]9;4;1;75\u{7}\u{1b}]133;D;7\u{7}")
        #expect(terminal.shellCommands.last?.exitCode == 7)
        #expect(values == [25,50,nil,75])
    }

    private final class CellTap: UITapGestureRecognizer {
        var hit = CGPoint.zero
        override func location(in view: UIView?) -> CGPoint { hit }
    }

    @Test(arguments: [8, 14, 32])
    func selectWrappedPathAtBothHalvesOfWideGlyph(points: Int) throws {
        let view = makeView()
        view.font = .monospacedSystemFont(ofSize: CGFloat(points), weight: .regular)
        view.layoutIfNeeded()
        let columns = view.getTerminal().cols
        try #require(columns >= 12)
        let path = "/tmp/" + String(repeating: "a", count: columns - 6) + "界/e\u{301}.txt"
        view.feed(text: path + "\r\n/next")
        let tap = CellTap()
        let cell = try #require(view.cellDimension)
        for col in [0, 1, 2, 3] {
            tap.hit = CGPoint(x: (CGFloat(col) + 0.5) * cell.width, y: 1.5 * cell.height)
            let position = view.calculateTapHit(gesture: tap).grid
            view.selection.selectDisplayWord(at: position)
            #expect(view.getSelection() == path)
        }
    }

    @Test func broadcastOnlyReceivesLocalInput() {
        let view = makeView()
        var sent = [[UInt8]]()
        view.routeLocalInput = { sent.append(Array($0)); return true }
        view.feed(text:"\u{1b}[6n")
        #expect(sent.isEmpty)
        view.send(txt:"hello")
        #expect(sent == [Array("hello".utf8)])
    }

    @Test func visibleTextCaptureAndFallback() throws {
        let view = makeView()
        #expect(!view.useMetalRenderer)
        view.feed(text:"\u{1b}[31mMoth\u{1b}[0m 界\r\nnext")
        let capture = MetalRenderFrameCapture()
        let frame = try #require(capture.capture(view))
        #expect(frame.rows.first?.sourceRow == 0)
        #expect(frame.estimatedBytes <= MetalRenderFrame.maximumTextBytes)
        #expect(frame.geometry.pixelWidth == Int(ceil(view.bounds.width*view.contentScaleFactor)))
        if MTLCreateSystemDefaultDevice() != nil {
            let controller = try #require(MetalRenderController())
            defer { controller.close() }
            let output = try #require(controller.image(view,offscreen:true))
            #expect(output.width == frame.geometry.pixelWidth)
            #expect(output.height == frame.geometry.pixelHeight)
            #expect(controller.statistics.shapedSegments > 0)
        }
        view.selectAll(nil)
        #expect(capture.capture(view) == nil)
        view.selectNone()
        #expect(capture.capture(view) != nil)
        view.bounds.origin.y = 0.5
        #expect(capture.capture(view) == nil)
        view.bounds.origin.y = 0
        view.feed(text:"\r\n\u{1b}#6double")
        #expect(capture.capture(view) == nil)
    }

    @Test func rendererPreservesCellColoursAcrossHiddenUpdates() throws {
        guard MTLCreateSystemDefaultDevice() != nil else {return}
        let view=makeView()
        defer {view.updateUiClosed()}
        let controller=try #require(MetalRenderController())
        defer {controller.close()}
        func sample(_ image:CGImage,_ col:Int,_ row:Int) throws -> [UInt8] {
            let x=Int((CGFloat(col)+0.5)*view.cellDimension.width*view.contentScaleFactor)
            let y=Int((CGFloat(row)+0.5)*view.cellDimension.height*view.contentScaleFactor)
            let pixel=try #require(image.cropping(to:CGRect(x:x,y:y,width:1,height:1)))
            let space=try #require(CGColorSpace(name:CGColorSpace.sRGB))
            let context=try #require(CGContext(data:nil,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,
                                               space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(pixel,in:CGRect(x:0,y:0,width:1,height:1))
            let data=try #require(context.data)
            return Array(UnsafeBufferPointer(start:data.assumingMemoryBound(to:UInt8.self),count:3))
        }
        for scale in [CGFloat(2),3] {
            view.contentScaleFactor=scale
            view.layoutIfNeeded()
            let format=UIGraphicsImageRendererFormat()
            format.scale=scale
            let renderer=UIGraphicsImageRenderer(size:view.bounds.size,format:format)
            for channel in 0..<3 {
                view.displaySuspended=true
                for row in 0..<3 {
                    let colour=(row+channel)%3
                    let rgb=["255;0;0","0;255;0","0;0;255"][colour]
                    view.feed(text:"\u{1b}[\(row+1);1H\u{1b}[48;2;\(rgb)m        \u{1b}[0m")
                }
                view.displaySuspended=false
                let rendered=renderer.image { _ in view.draw(view.bounds) }
                let native=try #require(rendered.cgImage)
                let metal=try #require(controller.image(view,offscreen:true))
                for row in 0..<3 {
                    for image in [native,metal] {
                        let pixel=try sample(image,3,row)
                        #expect(pixel[(row+channel)%3]>220)
                        #expect(pixel[(row+channel+1)%3]<48)
                    }
                }
            }
        }
    }

    @Test func hiddenOutputKeepsParsingWithoutDisplayWork() {
        let view=makeView()
        defer {view.updateUiClosed()}
        view.feed(text:"start\r\n")
        view.displaySuspended=true
        for _ in 0..<100 {view.feed(text:"one\r\n")}
        view.feed(text:"ready")
        #expect(view.link.isPaused)
        #expect(!view.pendingDisplay)
        #expect(!view.getTerminal().find("ready").matches.isEmpty)
        view.displaySuspended=false
        #expect(view.pendingDisplay)
        view.updateDisplay()
        #expect(!view.pendingDisplay)
    }

    @Test func displayLinkDoesNotRunWhileIdle() {
        let view = makeView()
        #expect(view.link.isPaused)
        view.feed(text:"idle")
        #expect(view.link.isPaused)
        view.updateUiClosed()
    }

    private func hasImages(_ view: TerminalView) -> Bool {
        let lines = view.getTerminal().buffer.lines
        return (0..<lines.count).contains { (lines[$0].images?.count ?? 0) > 0 }
    }

    @Test func privacyIncludesDynamicColoursAndUIKitGeometry() {
        let view = makeView()
        let terminal = view.getTerminal()
        terminal.limitFingerprinting = true
        view.feed(text:"\u{1b}]21;selection_foreground=?;cursor_text=?;99=?\u{7}\u{1b}[16t")
        #expect(terminal.queryCounts.standardisedColours == 3)
        #expect(terminal.queryCounts.blockedPixels == 1)
        #expect(terminal.queryCounts.allowedColours == 0)
    }

    @Test func accessibleOutputFollowsTheViewport() {
        let view = makeView()
        view.feed(text:"hello 界\r\n\u{1b}[8msecret\u{1b}[28mvisible")
        #expect(view.accessibleViewportText == "hello 界\nvisible")
        view.feed(text:"\u{1b}[2J\u{1b}[Hnew")
        #expect(view.accessibleViewportText == "new")
        view.feed(text:String(repeating:"\r\nnext",count:80))
        view.contentOffset.y = max(0,view.contentSize.height - view.bounds.height)
        #expect(!view.accessibleViewportText.contains("new"))
        #expect(view.accessibleViewportText.contains("next"))
    }

    @Test func inlineImageLimitsAndRecovery() {
        let view = makeView()
        let terminal = view.getTerminal()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16), format: format)
        let png = renderer.pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let sequence = "\u{1b}]1337;File=inline=1:\(png.base64EncodedString())\u{7}"
        let original = terminal.options.inlineImages
        terminal.options.inlineImages = InlineImageConfiguration(maximumPixelDimension: 8)
        view.feed(text: sequence)
        #expect(!hasImages(view))
        terminal.options.inlineImages = InlineImageConfiguration(maximumDecodedBytes: 0)
        view.feed(text: sequence)
        #expect(!hasImages(view))
        terminal.options.inlineImages = original
        view.feed(text: sequence)
        #expect(hasImages(view))
    }

    @Test func kittyDirectGraphicsWorkWithoutLocalMedia() {
        let view = makeView()
        let terminal = view.getTerminal()
        #expect(terminal.options.kittyGraphics.localMediaPolicy.isEmpty)
        let pixels = Data(repeating: 255, count: 16 * 16 * 4)
        view.feed(text: "\u{1b}_Ga=T,f=32,s=16,v=16,i=1;\(pixels.base64EncodedString())\u{1b}\\")
        #expect(hasImages(view))
    }

    @Test func searchSelectionSurvivesBatchingAndRejectsEvictedMatches() async throws {
        let view = makeView()
        let terminal = view.getTerminal()
        terminal.changeHistorySize(2000)
        view.feed(text: String(repeating: "row\r\n", count: 511))
        view.feed(text: String(repeating: "x", count: terminal.cols - 2) + "Go界42\r\n")
        view.feed(text: String(repeating: "tail\r\n", count: 560))
        let results = try await terminal.findIncrementally("go界42", limit: 1000)
        let match = try #require(results?.matches.first)
        #expect(view.revealSearchMatch(match))
        #expect(view.getSelection() == "Go界42")
        view.selectNone()
        let interrupted = try await terminal.findIncrementally("tail", caseSensitive: false, limit: 1000) {
            terminal.changeHistorySize(10)
        }
        #expect(interrupted == nil)
        #expect(!view.revealSearchMatch(match))
        #expect(view.getSelection() == nil)
    }

    @Test func liveSearchTracksOutputUntilSelection() async throws {
        let view = makeView()
        let terminal = view.getTerminal()
        terminal.changeHistorySize(1500)
        view.feed(text:String(repeating:"log\r\n",count:2000))
        var updates = 0
        let result = try await terminal.findIncrementally("update",caseSensitive:false,limit:1000,allowOutput:true) {
            updates += 1
            view.feed(text:"update\r\n")
        }
        let match = try #require(result?.matches.last)
        #expect(updates >= 2)
        #expect(result?.matches == terminal.find("update").matches)
        #expect(view.revealSearchMatch(match))
        #expect(view.getSelection() == "update")
    }

    @Test func interruptedSessionDropsCompositionAndModifiers() {
        let view = makeView()
        defer { view.updateUiClosed() }
        view.setMarkedText("待",selectedRange:NSRange(location:1,length:0))
        #expect(view.markedTextRange != nil)
        let repeatTimer = Timer(timeInterval:60,repeats:true) { _ in }
        view.keyRepeat = repeatTimer
        view.pendingAutoPeriodDeleteWasSpace = true
        view.metaModifier = true
        view.controlModifier = true
        view.cancelPendingInput()
        view.cancelPendingInput()
        #expect(!repeatTimer.isValid && view.keyRepeat == nil)
        #expect(!view.controlModifier && !view.metaModifier)
        #expect(!view.pendingAutoPeriodDeleteWasSpace)
        #expect(view.markedTextRange == nil && view.textInputStorage.isEmpty)
        view.unmarkText()
        view.insertText("a")
        #expect(view.textInputStorage == "a")
    }

    @Test func interruptedInputAndViewRemovalStopRepeatingWork() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 480))
        let view = makeView()
        window.addSubview(view)
        let cancelled = Timer(timeInterval: 60, repeats: true) { _ in }
        view.keyRepeat = cancelled
        view.pressesCancelled([], with: nil)
        #expect(!cancelled.isValid && view.keyRepeat == nil)

        let detached = Timer(timeInterval: 60, repeats: true) { _ in }
        view.keyRepeat = detached
        view.startSelectionTimer {}
        let first = try #require(view.panTask)
        view.startSelectionTimer {}
        let second = try #require(view.panTask)
        #expect(first.isCancelled)
        view.removeFromSuperview()
        #expect(second.isCancelled && view.panTask == nil)
        #expect(!detached.isValid && view.keyRepeat == nil)
    }

    @Test func displayLinkForwardsFramesWhileViewIsAlive() async throws {
        let view = makeView()
        defer { view.updateUiClosed() }
        view.pendingDisplay = true
        view.startDisplayUpdates()
        for _ in 0..<100 {
            if !view.pendingDisplay { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!view.pendingDisplay)
        view.suspendDisplayUpdates()
        #expect(view.link.isPaused)
    }

    @Test func terminalBuffersAreReleasedAfterClosingViews() async throws {
        final class Reference {
            weak var view: TerminalView?
            weak var terminal: Terminal?
        }
        let references = (0..<8).map { _ in Reference() }
        for reference in references {
            autoreleasepool {
                let view = makeView()
                reference.view = view
                reference.terminal = view.getTerminal()
                view.feed(text: String(repeating: "line with history\r\n", count: 600))
                _ = view.getTerminal().find("history", limit: 10)
            }
        }
        for _ in 0..<50 {
            if references.allSatisfy({ $0.view == nil && $0.terminal == nil }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(references.compactMap(\.view).isEmpty)
        #expect(references.compactMap(\.terminal).isEmpty)
    }

    @Test func remoteResizeKeepsDeviceGrid() {
        let view = makeView()
        let terminal = view.getTerminal()
        let cols = terminal.cols, rows = terminal.rows
        view.feed(text: "\u{1b}[8;24;80tOK")
        #expect(terminal.cols == cols && terminal.rows == rows)
        #expect(terminal.getCursorLocation().x == 2)
        #expect(view.windowCommand(source: terminal, command: .resizeTo(lines: 24)) == nil)
        #expect(view.windowCommand(source: terminal, command: .resizeTo(cols: 80, rows: 24)) == nil)
    }
}
